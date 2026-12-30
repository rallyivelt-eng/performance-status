import Darwin
import Foundation
import IOKit.ps

/// Compile with App/AdditionalMetrics.swift. Output contains no process names.
@main
struct AdditionalMetricsTests {
    @MainActor static func main() async throws {
        let before = ProcessSample(time: 1_000, counters: [
            1: counter(10, 0), 2: counter(10, 100), 3: counter(40, 5),
            4: counter(10, 600), 5: counter(10, 10), 6: counter(10, 20), 7: counter(10, 30), 8: counter(10, 40)
        ])
        let after = ProcessSample(time: 1_100, counters: [
            1: counter(10, 250), 2: counter(10, 200), 3: counter(99, 8_000),
            4: counter(10, 5), 5: counter(10, 50), 6: counter(10, 50), 7: counter(10, 50), 8: counter(10, 50)
        ])
        guard case .loading = before.top(since: nil), case let .value(ranked) = after.top(since: before) else {
            fatalError("Missing initial baseline or ranking")
        }
        precondition(ranked.map(\.pid) == [1, 2, 5, 6, 7])
        precondition(ranked.map(\.cpuPercent) == [250, 100, 40, 30, 20])
        print("前五排序、单核百分比、PID 复用、计数器回退通过")

        guard case let .value(desktop) = LocalResources.battery(provider: kIOPMACPowerKey, descriptions: []) else {
            fatalError("Missing power source on a Mac without a battery")
        }
        precondition(!desktop.hasBattery && desktop.percent == nil && desktop.source == "外接电源")
        let charging: [String: Any] = [kIOPSTypeKey: kIOPSInternalBatteryType, kIOPSIsPresentKey: true,
            kIOPSIsChargingKey: true, kIOPSCurrentCapacityKey: 80, kIOPSMaxCapacityKey: 160]
        guard case let .value(half) = LocalResources.battery(provider: kIOPMACPowerKey, descriptions: [charging]) else {
            fatalError("Missing battery")
        }
        precondition(half.percent == 50 && half.charging)
        print("无电池及充电状态注入通过")

        guard case let .value(usage) = LocalResources.swap(), case let .value(power) = LocalResources.battery() else {
            fatalError("This Mac did not return its swap or power information")
        }
        precondition(usage.usedBytes <= usage.totalBytes)
        if let percent = power.percent { precondition((0...100).contains(percent)) }
        print("真机 Swap 已用/分配字节", usage.usedBytes, usage.totalBytes)
        print("真机供电", power.source, "电量", power.percent.map(String.init) ?? "无读数", "充电中", power.charging)

        let live = AdditionalMetrics()
        live.setEnabled(swap: true, battery: true, processes: true)
        let limit = ContinuousClock.now + .seconds(8)
        var haveRanking = false
        while ContinuousClock.now < limit {
            if case let .value(rows) = live.processes, !rows.isEmpty {
                precondition(rows.count <= 5 && Set(rows.map(\.pid)).count == rows.count)
                precondition(rows.map(\.cpuPercent) == rows.map(\.cpuPercent).sorted(by: >))
                print("真机进程榜条数", rows.count, "最高单核百分比", rows[0].cpuPercent)
                haveRanking = true
                break
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        precondition(haveRanking)
        live.setEnabled(swap: false, battery: false, processes: false)
        live.suspend()
        live.resume()
        try await Task.sleep(for: .milliseconds(100))
        guard case .loading = live.processes, case .loading = live.swap, case .loading = live.battery else {
            fatalError("A hidden reading was republished")
        }
        live.stop()
        print("关闭采集及睡醒生命周期通过")
    }

    private static func counter(_ start: UInt64, _ ticks: UInt64) -> ProcessCounter {
        ProcessCounter(startSeconds: start, startMicroseconds: 0, cpuTicks: ticks, name: "fixture")
    }
}
