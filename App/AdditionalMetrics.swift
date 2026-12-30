import Combine
import Darwin
import Foundation
import IOKit.ps

enum ExtraReading<Value: Sendable>: Sendable {
    case loading, value(Value), unavailable
}

struct SwapUsage: Sendable {
    let totalBytes, usedBytes: UInt64
}

struct BatteryStatus: Sendable {
    let percent: Int?
    let source: String
    let charging, hasBattery: Bool
}

struct BusyProcess: Sendable {
    let pid: Int32
    let name: String
    let cpuPercent: Double
}

enum LocalResources {
    static func swap() -> ExtraReading<SwapUsage> {
        var usage = xsw_usage()
        var size = MemoryLayout.size(ofValue: usage)
        guard sysctlbyname("vm.swapusage", &usage, &size, nil, 0) == 0,
              size == MemoryLayout.size(ofValue: usage), usage.xsu_used <= usage.xsu_total else { return .unavailable }
        return .value(SwapUsage(totalBytes: usage.xsu_total, usedBytes: usage.xsu_used))
    }

    static func battery() -> ExtraReading<BatteryStatus> {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue(),
              let provider = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() else { return .unavailable }
        var descriptions: [[String: Any]] = []
        for item in list as [AnyObject] {
            guard let data = IOPSGetPowerSourceDescription(info, item)?.takeUnretainedValue() as? [String: Any] else {
                return .unavailable
            }
            descriptions.append(data)
        }
        return battery(provider: provider as String, descriptions: descriptions)
    }

    static func battery(provider: String, descriptions: [[String: Any]]) -> ExtraReading<BatteryStatus> {
        let source: String
        switch provider {
        case kIOPMACPowerKey: source = "外接电源"
        case kIOPMBatteryPowerKey: source = "电池供电"
        case kIOPMUPSPowerKey: source = "UPS 供电"
        default: source = "供电来源未知"
        }
        for data in descriptions {
            guard data[kIOPSTypeKey] as? String == kIOPSInternalBatteryType,
                  (data[kIOPSIsPresentKey] as? Bool) != false else { continue }
            guard let charging = data[kIOPSIsChargingKey] as? Bool else { return .unavailable }
            var percent: Int?
            if let amount = data[kIOPSCurrentCapacityKey] as? Int, let max = data[kIOPSMaxCapacityKey] as? Int,
               max > 0, (0...max).contains(amount) {
                percent = Int((100 * Double(amount) / Double(max)).rounded())
            }
            return .value(BatteryStatus(percent: percent, source: source, charging: charging, hasBattery: true))
        }
        return .value(BatteryStatus(percent: nil, source: source, charging: false, hasBattery: false))
    }
}

struct ProcessCounter: Sendable {
    let startSeconds, startMicroseconds, cpuTicks: UInt64
    let name: String
}

struct ProcessSample: Sendable {
    let time: UInt64
    let counters: [Int32: ProcessCounter]

    static func read() -> Self? {
        let count = proc_listallpids(nil, 0)
        guard count > 0 else { return nil }
        var capacity = Int(count) + 64
        // The list may grow between sizing and reading, even on an idle system.
        for _ in 0..<3 {
            var ids = [Int32](repeating: 0, count: capacity)
            let n = ids.withUnsafeMutableBytes { proc_listallpids($0.baseAddress, Int32($0.count)) }
            guard n > 0 else { return nil }
            if n >= capacity { capacity *= 2; continue }
            let began = mach_absolute_time()
            var result: [Int32: ProcessCounter] = [:]
            for pid in ids.prefix(Int(n)) where pid > 0 {
                guard !Task.isCancelled else { return nil }
                var info = proc_taskallinfo()
                let size = Int32(MemoryLayout.size(ofValue: info))
                guard proc_pidinfo(pid, PROC_PIDTASKALLINFO, 0, &info, size) == size,
                      info.pbsd.pbi_pid == UInt32(pid) else { continue }
                let (ticks, overflow) = info.ptinfo.pti_total_user.addingReportingOverflow(info.ptinfo.pti_total_system)
                guard !overflow else { continue }
                var name = withUnsafeBytes(of: info.pbsd.pbi_name) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
                if name.isEmpty {
                    name = withUnsafeBytes(of: info.pbsd.pbi_comm) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
                }
                result[pid] = ProcessCounter(startSeconds: info.pbsd.pbi_start_tvsec, startMicroseconds: info.pbsd.pbi_start_tvusec,
                    cpuTicks: ticks, name: name.isEmpty ? "PID \(pid)" : name)
            }
            guard !result.isEmpty else { return nil }
            return Self(time: began + (mach_absolute_time() - began) / 2, counters: result)
        }
        return nil
    }

    func top(since previous: Self?) -> ExtraReading<[BusyProcess]> {
        guard let previous, time > previous.time else { return .loading }
        let elapsed = Double(time - previous.time)
        // Both PROC_PIDTASKALLINFO CPU time and mach_absolute_time use Mach ticks.
        let rows = counters.compactMap { pid, now -> BusyProcess? in
            guard let old = previous.counters[pid], now.startSeconds == old.startSeconds,
                  now.startMicroseconds == old.startMicroseconds, now.cpuTicks >= old.cpuTicks else { return nil }
            let percent = 100 * Double(now.cpuTicks - old.cpuTicks) / elapsed
            return BusyProcess(pid: pid, name: now.name, cpuPercent: percent)
        }.sorted {
            $0.cpuPercent == $1.cpuPercent ? $0.pid < $1.pid : $0.cpuPercent > $1.cpuPercent
        }
        return rows.isEmpty ? .loading : .value(Array(rows.prefix(5)))
    }
}

@MainActor
final class AdditionalMetrics: ObservableObject {
    @Published private(set) var swap: ExtraReading<SwapUsage> = .loading
    @Published private(set) var battery: ExtraReading<BatteryStatus> = .loading
    @Published private(set) var processes: ExtraReading<[BusyProcess]> = .loading
    private struct Selection: Equatable, Sendable {
        var swap = false, battery = false, processes = false
    }
    private var enabled = Selection()
    private var suspended = false
    private var stopped = false
    private var generation: UInt64 = 0
    private var worker: Task<Void, Never>?
    private let fixtures: Bool

    init(fixtures: Bool = false) { self.fixtures = fixtures }
    deinit { worker?.cancel() }

    func setEnabled(swap: Bool, battery: Bool, processes: Bool) {
        let next = Selection(swap: swap, battery: battery, processes: processes)
        guard !stopped, next != enabled else { return }
        enabled = next
        restart()
    }
    func suspend() {
        guard !stopped, !suspended else { return }
        suspended = true
        restart()
    }
    func resume() {
        guard !stopped, suspended else { return }
        suspended = false
        restart()
    }
    func stop() {
        guard !stopped else { return }
        stopped = true
        restart()
    }

    private func restart() {
        generation &+= 1
        worker?.cancel()
        worker = nil
        swap = .loading; battery = .loading; processes = .loading
        let selection = enabled
        guard !stopped, !suspended, selection != Selection() else { return }
        if fixtures {
            if selection.swap { swap = .value(SwapUsage(totalBytes: 4 << 30, usedBytes: 1 << 30)) }
            if selection.battery { battery = .value(BatteryStatus(percent: 82, source: "外接电源", charging: true, hasBattery: true)) }
            if selection.processes {
                let names = ["示例渲染", "示例导出", "示例浏览器", "示例预览", "示例编辑器"]
                processes = .value(zip(names, [123.5, 18.2, 8.7, 5.1, 1.3]).enumerated().map { index, item in
                    BusyProcess(pid: Int32(index + 10), name: item.0, cpuPercent: item.1)
                })
            }
            return
        }
        let token = generation
        worker = Task.detached(priority: .utility) { [weak self] in
            let clock = ContinuousClock()
            var nextSlow = clock.now
            var lastProcessTime: ContinuousClock.Instant?
            var previous: ProcessSample?
            while !Task.isCancelled {
                let now = clock.now
                let slowDue = now >= nextSlow
                if slowDue { nextSlow = now.advanced(by: .seconds(10)) }
                let swap = selection.swap && slowDue ? LocalResources.swap() : nil
                let battery = selection.battery && slowDue ? LocalResources.battery() : nil
                var ranking: ExtraReading<[BusyProcess]>?
                if selection.processes {
                    if let lastProcessTime, lastProcessTime.duration(to: now) > .seconds(6) { previous = nil }
                    let current = ProcessSample.read()
                    ranking = current?.top(since: previous) ?? .unavailable
                    previous = current
                    lastProcessTime = now
                }
                guard !Task.isCancelled else { return }
                await self?.publish(token: token, swap: swap, battery: battery, processes: ranking)
                let deadline = selection.processes ? min(nextSlow, now.advanced(by: .seconds(2))) : nextSlow
                do { try await clock.sleep(until: deadline) } catch { return }
            }
        }
    }

    private func publish(token: UInt64, swap: ExtraReading<SwapUsage>?, battery: ExtraReading<BatteryStatus>?,
                         processes: ExtraReading<[BusyProcess]>?) {
        guard generation == token else { return }
        if let swap { self.swap = swap }
        if let battery { self.battery = battery }
        if let processes { self.processes = processes }
    }
}
