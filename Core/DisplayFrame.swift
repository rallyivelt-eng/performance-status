import Foundation

public enum Field: String, CaseIterable, Sendable {
    case cpu, memoryPct, memoryUsed, memoryTotal, capacityUsed, capacityFree, diskRead, diskWrite, netRx, netTx
}
public enum ReadoutState: Sendable {
    case value, warming, unavailable(Reason), noActiveLink, interrupted
}
public struct Readout: Sendable {
    public let currentText, currentUnit, accessibilityValue: String
    public let state: ReadoutState
    public let origin: Origin?
}
public enum ChartGroup: String, CaseIterable, Sendable { case cpu, memory, disk, network }
public struct ChartPoint: Sendable {
    public let timeNS, segment, sequence: UInt64
    public let value: Double?
}
public struct Chart: Sendable {
    public let chartUnit: String
    public let series: [Series: [ChartPoint]]
}
public struct DisplayFrame: Sendable {
    public let sequence: UInt64
    public let published: Stamp
    public let fields: [Field: Readout]
    public let charts: [ChartGroup: Chart]
    // UI schedules its own common-mode/main-queue projection at this absolute time.
    public let nextDeadlineNS: UInt64?
}

public enum MetricFormat {
    private struct Scale {
        let divisor: Decimal
        let plotDivisor: Double
        let unit: String
        let digits: Int
        init(_ divisor: Int, _ unit: String, _ digits: Int) {
            self.divisor = Decimal(divisor); self.plotDivisor = Double(divisor)
            self.unit = unit; self.digits = digits
        }
    }
    private static let rates = [Scale(1,"B/s",0), Scale(1000,"kB/s",2), Scale(1_000_000,"MB/s",2), Scale(1_000_000_000,"GB/s",2)]
    private static let capacities = [Scale(1_000_000_000,"GB",2), Scale(1_000_000_000_000,"TB",2)]
    private static let percent = [Scale(1,"%",1)], gib = [Scale(1 << 30,"GiB",2)]
    private static func rounded(_ x: Decimal, _ places: Int) -> Decimal {
        var input = x, result = Decimal()
        NSDecimalRound(&result, &input, places, .plain)
        return result
    }
    private static func scale(_ value: Decimal, _ choices: [Scale]) -> Scale {
        for item in choices.dropLast() where rounded(value/item.divisor, item.digits) < 1000 { return item }
        return choices.last!
    }
    public static func value(_ value: Decimal, field: Field, locale: Locale = .current) -> Readout {
        let choices: [Scale]
        switch field {
        case .cpu, .memoryPct: choices = percent
        case .memoryTotal, .memoryUsed: choices = gib
        case .capacityFree, .capacityUsed: choices = capacities
        default: choices = rates
        }
        let item = scale(value, choices)
        let number = value / item.divisor
        let step = Decimal(sign: .plus, exponent: -item.digits, significand: 1)
        let small = number > 0 && number < step
        let display = rounded(small ? step : number, item.digits)
        let text = display.formatted(.number.locale(locale).grouping(.never).precision(.fractionLength(item.digits)))
        return Readout(currentText: (small ? "<" : "") + text, currentUnit: item.unit,
                       accessibilityValue: (small ? "小于" : "") + text + " " + item.unit, state: .value, origin: nil)
    }

    private static let groups: [ChartGroup: [Series]] = [
        .cpu: [.cpu], .memory: [.memory], .disk: [.diskRead,.diskWrite], .network: [.netRx,.netTx]
    ]

    // Rates all have the same 10^9 multiplier. Compare the raw fractions exactly
    // without allocating Decimal values for every historical sample.
    private static func rateLess(_ a: Fraction, _ b: Fraction) -> Bool {
        let left = a.numerator.multipliedFullWidth(by: b.denominator)
        let right = b.numerator.multipliedFullWidth(by: a.denominator)
        return (left.high, left.low) < (right.high, right.low)
    }

    public static func render(_ snapshot: MetricSnapshot, nowNS: UInt64, locale: Locale = .current,
                              chartGroups: Set<ChartGroup> = Set(ChartGroup.allCases),
                              fields selection: Set<Field>? = nil,
                              chartIntervalNS: UInt64 = 1_000_000_000) -> DisplayFrame {
        var deadlines: [UInt64] = []
        func deadline(_ start: UInt64, _ offset: UInt64) -> UInt64 {
            let (result, overflow) = start.addingReportingOverflow(offset)
            return overflow ? UInt64.max : result
        }
        let streamExpires = deadline(snapshot.published.monoNS, 3_000_000_001)
        func read<T>(_ reading: Reading<T>, _ field: Field, _ convert: (T) -> Decimal) -> Readout {
            func status(_ name: String, _ state: ReadoutState) -> Readout {
                Readout(currentText: name, currentUnit: "", accessibilityValue: name, state: state, origin: nil)
            }
            let slow = field == .capacityUsed || field == .capacityFree
            if !slow {
                if nowNS >= streamExpires { return status("更新中断", .interrupted) }
                deadlines.append(streamExpires)
            }
            switch reading {
            case let .value(number, origin):
                let expiry = deadline(origin.at.monoNS, slow ? 10_000_000_000 : 3_000_000_001)
                guard nowNS < expiry else { return slow ? status("不可用", .unavailable(.expired)) : status("更新中断", .interrupted) }
                deadlines.append(expiry)
                let v = value(convert(number), field: field, locale: locale)
                return Readout(currentText: v.currentText, currentUnit: v.currentUnit, accessibilityValue: v.accessibilityValue,
                               state: .value, origin: origin)
            case .warming:
                if slow {
                    let firstDeadline = deadline(snapshot.published.monoNS, 10_000_000_000)
                    guard nowNS < firstDeadline else { return status("不可用", .unavailable(.expired)) }
                    deadlines.append(firstDeadline)
                }
                return status("采样中", .warming)
            case let .unavailable(reason, _): return status("不可用", .unavailable(reason))
            case .noActiveLink: return status("无活动链路", .noActiveLink)
            case .interrupted: return status("更新中断", .interrupted)
            }
        }
        var fields: [Field: Readout] = [:]
        for field in Field.allCases where selection?.contains(field) ?? true {
            fields[field] = switch field {
            case .cpu: read(snapshot.cpuPct, field, { $0.decimal })
            case .memoryPct: read(snapshot.memoryPct, field, { $0.decimal })
            case .memoryUsed: read(snapshot.memoryUsedB, field, { Decimal($0) })
            case .memoryTotal: read(snapshot.memoryTotalB, field, { Decimal($0) })
            case .capacityUsed: read(snapshot.capacity, field, { Decimal($0.usedB) })
            case .capacityFree: read(snapshot.capacity, field, { Decimal($0.availableB) })
            case .diskRead: read(snapshot.diskRead, field, { $0.decimal })
            case .diskWrite: read(snapshot.diskWrite, field, { $0.decimal })
            case .netRx: read(snapshot.netRx, field, { $0.decimal })
            case .netTx: read(snapshot.netTx, field, { $0.decimal })
            }
        }
        let start = nowNS > 60_000_000_000 ? nowNS - 60_000_000_000 : 0
        var charts: [ChartGroup: Chart] = [:]
        for (group, keys) in groups where chartGroups.contains(group) {
            let isRate = group == .disk || group == .network
            var visible: [Series: ArraySlice<Point>] = [:]
            var peak: Fraction?
            for key in keys {
                guard let history = snapshot.history.series[key] else { continue }
                let points = history.drop(while: { $0.timeNS < start }).prefix(while: { $0.timeNS <= nowNS })
                visible[key] = points
                if isRate {
                    for point in points {
                        if let raw = point.raw, peak.map({ rateLess($0, raw) }) ?? true { peak = raw }
                    }
                }
            }
            let unit = isRate ? scale(peak?.decimal ?? 0, rates) : percent[0]
            // Only plot geometry uses floating point. Text and unit boundaries
            // retain decimal half-up rounding and the original counters.
            charts[group] = Chart(chartUnit: unit.unit, series: visible.mapValues { points in
                points.map { point in
                    let value = point.raw.map {
                        Double($0.numerator) * Double($0.multiplier) / Double($0.denominator) / unit.plotDivisor
                    }
                    return ChartPoint(timeNS: point.timeNS, segment: point.segment, sequence: point.sequence, value: value)
                }
            })
            if let first = visible.values.compactMap({ $0.first?.timeNS }).min() {
                // Let the next regular frame retire old points. Do not wake the UI
                // again a few milliseconds after a regular frame just for chart aging.
                // Reading expiry deadlines above remain independent and exact.
                deadlines.append(max(deadline(first, 60_000_000_001), deadline(deadline(nowNS, chartIntervalNS), 300_000_000)))
            }
        }
        return DisplayFrame(sequence: snapshot.sequence, published: snapshot.published, fields: fields,
                            charts: charts, nextDeadlineNS: deadlines.filter { $0 > nowNS }.min())
    }
}
