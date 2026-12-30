import Foundation

private let maxWindow: UInt64 = 3_000_000_000
private func interval(_ from: Origin, _ to: Origin) -> UInt64? {
    guard from.session == to.session, from.epoch == to.epoch, from.readID < to.readID,
          to.at.monoNS > from.at.monoNS else { return nil }
    let delta = to.at.monoNS - from.at.monoNS
    return delta <= maxWindow ? delta : nil
}
private func checkedSum(_ values: [UInt64]) throws -> UInt64 {
    try values.reduce(0) {
        let (sum, overflow) = $0.addingReportingOverflow($1)
        guard !overflow else { throw Reason.invalid }
        return sum
    }
}

private struct RateBaseline {
    var previous: (Origin, [UInt64: UInt64])?
    mutating func accept(_ counters: [UInt64: Result<UInt64, Reason>], _ origin: Origin) -> Reading<Fraction> {
        do {
            let values = try counters.mapValues { try $0.get() }
            let old = previous
            previous = (origin, values)
            guard let (before, previousValues) = old, let nanos = interval(before, origin),
                  values.keys == previousValues.keys else { return .warming }
            let differences = try values.map { key, value -> UInt64 in
                guard let prior = previousValues[key], value >= prior else { throw Reason.counterReset }
                return value - prior
            }
            return .value(Fraction(try checkedSum(differences), over: nanos, times: 1_000_000_000,
                                   previous: before.readID), origin)
        } catch let reason as Reason {
            if reason != .counterReset { previous = nil }
            return .unavailable(reason, origin.at)
        } catch { previous = nil; return .unavailable(.invalid, origin.at) }
    }
}

// Value semantics keep already-published history immutable across subsequent updates.
private struct PointRing {
    private var storage = [Point?](repeating: nil, count: 128)
    private var head = 0
    private var count = 0
    private var segment: UInt64 = 0
    mutating func append(time: UInt64, sequence: UInt64, raw: Fraction?) -> [Point] {
        while count > 0, let first = storage[head],
              count == storage.count || (time >= first.timeNS && time - first.timeNS > 60_000_000_000) {
            storage[head] = nil
            head = (head + 1) % storage.count
            count -= 1
        }
        if raw == nil { segment &+= 1 }
        storage[(head + count) % storage.count] = Point(timeNS: time, sequence: sequence, segment: segment, raw: raw)
        count += 1
        return (0..<count).compactMap { storage[(head + $0) % storage.count] }
    }
}

struct Metrics {
    var cpuPct: Reading<Fraction> = .warming, memoryPct: Reading<Fraction> = .warming
    var diskRead: Reading<Fraction> = .warming, diskWrite: Reading<Fraction> = .warming
    var netRx: Reading<Fraction> = .warming, netTx: Reading<Fraction> = .warming
    var memoryTotalB: Reading<UInt64> = .warming, memoryUsedB: Reading<UInt64> = .warming
    var capacity: Reading<Capacity> = .warming
    private var previousCPU: (Origin, RawCPU)?
    private var diskIn = RateBaseline(), diskOut = RateBaseline(), rx = RateBaseline(), tx = RateBaseline()
    private var diskID: [UInt64] = []
    private var rings: [Series: PointRing] = [:]
    private var lastReply: [SourceKind: Origin] = [:]

    mutating func reset() {
        let history = rings
        self = Metrics()
        rings = history
    }
    mutating func fail(_ kind: SourceKind, _ reason: Reason, _ at: Stamp) {
        switch kind {
        case .topology: break
        case .cpu: previousCPU = nil; cpuPct = .unavailable(reason, at)
        case .memory: memoryTotalB = .unavailable(reason, at); memoryUsedB = .unavailable(reason, at); memoryPct = .unavailable(reason, at)
        case .disk: diskIn = RateBaseline(); diskOut = RateBaseline(); diskRead = .unavailable(reason, at); diskWrite = .unavailable(reason, at)
        case .links: rx = RateBaseline(); tx = RateBaseline(); netRx = .unavailable(reason, at); netTx = .unavailable(reason, at)
        case .capacity: capacity = .unavailable(reason, at)
        }
    }
    mutating func accept(_ reply: SourceReply) {
        let o = reply.origin
        if let old = lastReply[reply.kind], old.epoch == o.epoch, old.session == o.session,
           o.readID <= old.readID { return }
        lastReply[reply.kind] = o
        do {
            switch (reply.kind, try reply.result.get()) {
            case (.topology, .topology): break
            case let (.cpu, .cpu(raw)):
                defer { previousCPU = (o, raw) }
                guard let (before, p) = previousCPU, interval(before, o) != nil else { cpuPct = .warming; return }
                guard raw.user >= p.user, raw.system >= p.system, raw.nice >= p.nice, raw.idle >= p.idle else {
                    cpuPct = .unavailable(.counterReset, o.at); return
                }
                let busy = try checkedSum([raw.user-p.user, raw.system-p.system, raw.nice-p.nice])
                let all = try checkedSum([busy, raw.idle-p.idle])
                guard all > 0 else { cpuPct = .unavailable(.invalid, o.at); return }
                cpuPct = .value(Fraction(busy, over: all, times: 100, previous: before.readID), o)
            case let (.memory, .memory(vm)):
                let total = try vm.totalB.get()
                guard total > 0 else { throw Reason.invalid }
                memoryTotalB = .value(total, o)
                do {
                    let pages = try vm.pages.get()
                    let availablePages = try checkedSum([pages.free, pages.inactive])
                    let (available, overflow) = availablePages.multipliedReportingOverflow(by: pages.bytes)
                    guard !overflow, pages.bytes > 0, available <= total else { throw Reason.invalid }
                    memoryUsedB = .value(total - available, o)
                    memoryPct = .value(Fraction(total - available, over: total, times: 100), o)
                } catch {
                    let reason = error as? Reason ?? .invalid
                    memoryUsedB = .unavailable(reason, o.at); memoryPct = .unavailable(reason, o.at)
                }
            case let (.capacity, .capacity(c)):
                guard c.totalB > 0, c.unallocatedB <= c.totalB else { throw Reason.invalid }
                capacity = .value(Capacity(totalB: c.totalB, usedB: c.totalB-c.unallocatedB, availableB: c.unallocatedB), o)
            case let (.disk, .disk(d)):
                let identity = [d.wholeToken, d.driverToken]
                if identity != diskID { diskIn = RateBaseline(); diskOut = RateBaseline(); diskID = identity }
                diskRead = diskIn.accept([d.driverToken: d.bytes.incoming], o)
                diskWrite = diskOut.accept([d.driverToken: d.bytes.outgoing], o)
            case let (.links, .links(links)):
                guard !links.isEmpty else {
                    rx = RateBaseline(); tx = RateBaseline(); netRx = .noActiveLink(o.at); netTx = .noActiveLink(o.at); return
                }
                netRx = rx.accept(links.mapValues(\.incoming), o)
                netTx = tx.accept(links.mapValues(\.outgoing), o)
            default: throw Reason.invalid
            }
        } catch { fail(reply.kind, error as? Reason ?? .io, o.at) }
    }
    mutating func snapshot(_ session: UUID, _ epoch: UInt64, _ sequence: UInt64, _ time: Stamp) -> MetricSnapshot {
        let values: [Series: Reading<Fraction>] = [.cpu: cpuPct, .memory: memoryPct, .diskRead: diskRead,
                                                  .diskWrite: diskWrite, .netRx: netRx, .netTx: netTx]
        var points: [Series: [Point]] = [:]
        for (key, reading) in values {
            points[key] = rings[key, default: PointRing()].append(time: time.monoNS, sequence: sequence, raw: reading.value)
        }
        return MetricSnapshot(session: session, epoch: epoch, sequence: sequence, published: time, cpuPct: cpuPct,
            memoryPct: memoryPct, diskRead: diskRead, diskWrite: diskWrite, netRx: netRx, netTx: netTx,
            memoryUsedB: memoryUsedB, memoryTotalB: memoryTotalB, capacity: capacity,
            history: HistoryWindow(series: points))
    }
}
