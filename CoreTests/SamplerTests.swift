import Foundation
import XCTest
@testable import PerformanceStatusCore

private final class Events: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [Observation] = []
    func add(_ event: Observation) { lock.withLock { storage.append(event) } }
    var all: [Observation] { lock.withLock { storage } }
    var snapshots: [MetricSnapshot] { all.compactMap { if case let .published(s) = $0 { return s }; return nil } }
}
private final class ManualTime: @unchecked Sendable {
    private let lock = NSLock()
    private var ns: UInt64 = 0
    var now: Stamp { lock.withLock { Stamp(ns) } }
    func set(_ t: UInt64) { lock.withLock { ns = t } }
    var clock: SamplingClock {
        SamplingClock(now: { self.now }, sleepUntil: { deadline in
            while self.now.monoNS < deadline { try await Task.sleep(for: .milliseconds(1)) }
        })
    }
}
private final class TestSource: MetricSource, @unchecked Sendable {
    let time: ManualTime
    let gate = DispatchSemaphore(value: 0)
    private let lock = NSLock()
    private var capacityReads = 0
    private var firstRequest: ReadRequest?
    var oldRequest: ReadRequest? { lock.withLock { firstRequest } }
    init(_ time: ManualTime) { self.time = time }
    func reset() {}
    func read(_ request: ReadRequest) -> SourceReply {
        let id = request.requestID
        let raw: RawValue
        switch request.kind {
        case .cpu: raw = .cpu(RawCPU(id,id,id,0))
        case .memory: raw = .memory(RawVM(totalB:.success(100),pages:.success(Pages(free:2,inactive:1,bytes:10))))
        case .disk: raw = .disk(RawDisk(whole:1,driver:1,bytes:DirectionCounters(.success(id),.success(id))))
        case .links: raw = .links([1:DirectionCounters(.success(id),.success(id))])
        case .topology: raw = .topology
        case .capacity:
            let count = lock.withLock {
                capacityReads += 1
                if firstRequest == nil { firstRequest = request }
                return capacityReads
            }
            if count == 1 { _ = gate.wait(timeout: .now() + 5) }
            raw = .capacity(RawCapacity(token:1,total:100,free:UInt64(count)))
        }
        return request.reply(.success(raw),at:time.now)
    }
}

final class SamplerTests: XCTestCase {
    func waitFor(_ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        let limit = ContinuousClock.now + .seconds(2)
        while !condition(), ContinuousClock.now < limit { try await Task.sleep(for:.milliseconds(2)) }
        XCTAssertTrue(condition(),file:file,line:line)
    }
    func testSingleFlightSubscriptionWakeAndStoppedPublisher() async throws {
        let time = ManualTime(), log = Events()
        let source = TestSource(time), billion: UInt64 = 1_000_000_000
        let sampler = Sampler(source:source,clock:time.clock,observe:log.add)
        let stream = await sampler.updates()
        let subscriber = Task { for await _ in stream {} }
        _ = await sampler.updates()
        await sampler.start(); await sampler.start()
        var cpuCount = 0
        func tick(_ second: UInt64) async throws {
            time.set(second*billion)
            cpuCount += 1
            try await waitFor { log.all.filter {
                if case let .endpoint(r) = $0 { return r.kind == .disk || r.kind == .cpu || r.kind == .links || r.kind == .memory }; return false
            }.count >= cpuCount * 4 }
            let count = log.snapshots.count
            time.set(second*billion+700_000_000)
            try await waitFor { log.snapshots.count > count }
        }
        for i in 0...5 { try await tick(UInt64(i)) }
        XCTAssertEqual(log.snapshots.count,6)
        XCTAssertTrue(log.snapshots.dropFirst().allSatisfy { $0.cpuPct.value != nil && $0.diskWrite.value != nil })
        if case .unavailable(.timeout, _) = log.snapshots.last!.capacity {} else { XCTFail("容量应超时") }
        XCTAssertEqual(log.all.filter { if case .attempted(.capacity, _, _) = $0 { return true }; return false }.count,1)
        XCTAssertTrue(log.all.contains { if case .busy(.capacity, _) = $0 { return true }; return false })
        source.gate.signal()
        subscriber.cancel()
        for i in 6...10 { try await tick(UInt64(i)) }
        XCTAssertEqual(log.snapshots.last?.capacity.value?.availableB,2)
        XCTAssertEqual(log.all.filter { if case .attempted(.cpu, _, _) = $0 { return true }; return false }.count,11)
        let expired = try XCTUnwrap(source.oldRequest)
        let stale = expired.reply(.success(.capacity(RawCapacity(token:1,total:100,free:99))), at:time.now)
        await sampler.receive(stale,for:expired)
        try await tick(11)
        XCTAssertEqual(log.snapshots.last?.capacity.value?.availableB,2)
        let previous = log.snapshots.last!
        // Hold the publisher's schedule, project at a future time, then release it.
        let frozen = MetricFormat.render(previous,nowNS:previous.published.monoNS+10*billion)
        XCTAssertEqual(frozen.sequence,previous.sequence)
        XCTAssertEqual(frozen.fields[.cpu]?.currentText,"更新中断")
        XCTAssertEqual(frozen.fields[.capacityUsed]?.currentText,"不可用")
        time.set(21*billion)
        try await waitFor { log.snapshots.contains { $0.epoch > previous.epoch } }
        try await tick(21)
        XCTAssertNil(log.snapshots.last?.cpuPct.value)
        try await tick(22); XCTAssertNotNil(log.snapshots.last?.cpuPct.value)
        await sampler.willSleep(); await sampler.willSleep()
        let asleep = log.snapshots.last!
        XCTAssertNil(asleep.cpuPct.value)
        await sampler.didWake(); await sampler.didWake()
        let awake = log.snapshots.last!
        XCTAssertGreaterThan(awake.epoch,asleep.epoch); XCTAssertNil(awake.capacity.value)
        await sampler.stop(); let lastCount = log.snapshots.count
        await sampler.start(); time.set(30*billion)
        try await Task.sleep(for:.milliseconds(20))
        XCTAssertEqual(log.snapshots.count,lastCount)
        var ended = await sampler.updates().makeAsyncIterator()
        let final = await ended.next(); XCTAssertNil(final)
    }
    func testCapacityPausesWithoutStoppingDiskAndResumesOnce() async throws {
        let time = ManualTime(), source = TestSource(time), log = Events()
        let sampler = Sampler(source: source, clock: time.clock, observe: log.add)
        let second: UInt64 = 1_000_000_000
        func attempts(_ kind: SourceKind) -> Int {
            log.all.filter { if case let .attempted(actual, _, _) = $0 { return actual == kind }; return false }.count
        }
        await sampler.setCapacityVisible(false)
        await sampler.start()
        for tick: UInt64 in 0...6 {
            time.set(tick * second)
            try await waitFor { log.all.filter { if case let .endpoint(r) = $0 { return r.kind == .disk }; return false }.count > Int(tick) }
            time.set(tick * second + 700_000_000)
            try await waitFor { log.snapshots.count > Int(tick) }
        }
        XCTAssertEqual(attempts(.capacity), 0)
        XCTAssertEqual(attempts(.disk), 7)
        XCTAssertNotNil(log.snapshots.last?.diskRead.value)
        await sampler.setCapacityVisible(true)
        await sampler.setCapacityVisible(false)
        await sampler.setCapacityVisible(true)
        XCTAssertEqual(attempts(.capacity), 1)
        source.gate.signal()
        try await waitFor { log.all.contains { if case let .endpoint(r) = $0 { return r.kind == .capacity }; return false } }
        time.set(7 * second)
        try await waitFor { attempts(.disk) == 8 }
        time.set(7 * second + 700_000_000)
        try await waitFor { log.snapshots.count == 8 }
        // The fixture reports its request count as free bytes. No reads
        // happened in the background, so this is the first successful read.
        XCTAssertEqual(log.snapshots.last?.capacity.value?.availableB, 1)
        XCTAssertEqual(attempts(.capacity), 1)
        await sampler.stop()
    }

    func testNativeChildDeadlineAndCancellation() throws {
        let local = LocalMetricSource()
        let now = Stamp.now.monoNS
        let expired = ReadRequest(.capacity,UUID(),0,1,now,now)
        let reply = local.read(expired)
        if case .failure(.timeout) = reply.result {} else { XCTFail("子进程必须超时并回收") }
        let cancelled = ReadRequest(.capacity,UUID(),0,2,now,now+1_000_000_000)
        cancelled.cancel()
        if case .failure(.timeout) = local.read(cancelled).result {} else { XCTFail("已取消请求不应采集") }
    }
    func testLiveShortCapture() async throws {
        let log = Events()
        // The observation tap is opt-in; keep raw endpoints in memory only.
        let observed = Sampler(observe:log.add)
        let before = try ProcessUsage.capture()
        await observed.start()
        try await Task.sleep(for:.seconds(13))
        await observed.stop()
        let after = try ProcessUsage.capture()
        let own = after.ownCPUSeconds - before.ownCPUSeconds
        let children = after.reapedChildCPUSeconds - before.reapedChildCPUSeconds
        print("测试宿主采样期 CPU秒=\(own) 已回收子进程CPU秒=\(children) 末次footprint字节=\(after.physicalFootprintB)")
        XCTAssertGreaterThan(children,0)
        let frames = log.snapshots
        XCTAssertGreaterThanOrEqual(frames.count,12)
        let last = try XCTUnwrap(frames.last)
        let frame = MetricFormat.render(last,nowNS:last.published.monoNS,locale:Locale(identifier:"en_US_POSIX"))
        for key in [Field.cpu,.memoryTotal,.memoryUsed,.capacityFree,.capacityUsed,.diskRead,.diskWrite] {
            XCTAssertNotNil(frame.fields[key]?.origin,"真机缺少 \(key)")
        }
        if case .noActiveLink = last.netRx {
            guard case .noActiveLink = last.netTx else { return XCTFail("无活动链路时收发状态应相同") }
        } else {
            XCTAssertNotNil(last.netRx.value,"活动网络接收读取失败")
            XCTAssertNotNil(last.netTx.value,"活动网络发送读取失败")
        }
        let intervals = zip(frames,frames.dropFirst()).map { Double($1.published.monoNS-$0.published.monoNS)/1e9 }
        print("本机短采样 帧数=\(frames.count) 间隔秒=\(intervals.min()!)...\(intervals.max()!) 序号=\(last.sequence)")
        for key in Field.allCases {
            let v = frame.fields[key]!; print("样本 \(key.rawValue)=\(v.currentText) \(v.currentUnit)")
        }
        let endpoints = log.all.compactMap { if case let .endpoint(r) = $0 { return r }; return nil }
        for kind in SourceKind.allCases {
            print("源 \(kind.rawValue) 已验收端点=\(endpoints.filter { $0.kind == kind }.count)")
        }
        let byID = Dictionary(uniqueKeysWithValues:endpoints.map { ($0.origin.readID, $0) })
        let attempts = log.all.filter { if case .attempted(.capacity, _, _) = $0 { return true }; return false }.count
        XCTAssertEqual(attempts,3)
        print("容量尝试=\(attempts)")
        var runs: [SourceKind:Int] = [:], longest: [SourceKind:Int] = [:]
        var positives: [Series:Int] = [:]
        for snap in frames {
            verifyInstantaneous(snap, endpoints:byID)
            for kind: SourceKind in [.cpu,.disk,.links] {
                let values: [(Series, Reading<Fraction>)]
                switch kind {
                case .cpu: values = [(.cpu,snap.cpuPct)]
                case .disk: values = [(.diskRead,snap.diskRead),(.diskWrite,snap.diskWrite)]
                default: values = [(.netRx,snap.netRx),(.netTx,snap.netTx)]
                }
                var valid = true
                for (series, reading) in values {
                    guard let fraction = reading.value, let previous = fraction.previousReadID, let origin = reading.origin,
                          let a = byID[previous], let b = byID[origin.readID] else { valid = false; continue }
                    XCTAssertEqual(a.origin.session,snap.session); XCTAssertEqual(b.origin.epoch,snap.epoch)
                    XCTAssertEqual(a.kind,kind); XCTAssertEqual(b.kind,kind)
                    let lhs = try a.result.get(), rhs = try b.result.get()
                    switch (lhs,rhs) {
                    case let (.cpu(p),.cpu(q)):
                        let busy = q.user-p.user + (q.system-p.system) + (q.nice-p.nice)
                        XCTAssertEqual(fraction.numerator,busy); XCTAssertEqual(fraction.denominator,busy+(q.idle-p.idle))
                    case let (.disk(p),.disk(q)):
                        XCTAssertEqual(p.wholeToken,q.wholeToken); XCTAssertEqual(p.driverToken,q.driverToken)
                        let x = try (series == .diskRead ? p.bytes.incoming : p.bytes.outgoing).get()
                        let y = try (series == .diskRead ? q.bytes.incoming : q.bytes.outgoing).get()
                        XCTAssertEqual(fraction.numerator,y-x)
                        XCTAssertEqual(fraction.denominator,b.origin.at.monoNS-a.origin.at.monoNS)
                    case let (.links(p),.links(q)):
                        XCTAssertEqual(p.keys,q.keys)
                        var sum: UInt64 = 0
                        for (id, earlier) in p {
                            let later = try XCTUnwrap(q[id])
                            let x = try (series == .netRx ? earlier.incoming : earlier.outgoing).get()
                            let y = try (series == .netRx ? later.incoming : later.outgoing).get()
                            sum += y-x
                        }
                        XCTAssertEqual(fraction.numerator,sum)
                        XCTAssertEqual(fraction.denominator,b.origin.at.monoNS-a.origin.at.monoNS)
                    default: XCTFail("端点类型错误")
                    }
                    if fraction.numerator > 0 { positives[series,default:0] += 1 }
                }
                runs[kind] = valid ? runs[kind,default:0]+1 : 0
                longest[kind] = max(longest[kind,default:0],runs[kind]!)
            }
        }
        for kind: SourceKind in [.cpu,.disk,.links] {
            print("同窗复算 \(kind.rawValue) 最长连续有效窗=\(longest[kind,default:0])")
            if kind == .links, case .noActiveLink = last.netRx { continue }
            XCTAssertGreaterThanOrEqual(longest[kind,default:0],10)
        }
        for series: Series in [.diskRead,.diskWrite,.netRx,.netTx] {
            print("方向 \(series.rawValue) 非零窗=\(positives[series,default:0])")
        }
        if let rate = last.diskRead.value { print("整盘读 ΔB=\(rate.numerator) Δns=\(rate.denominator) 前端点=\(rate.previousReadID!) 后端点=\(last.diskRead.origin!.readID)") }
    }

    private func verifyInstantaneous(_ snap: MetricSnapshot, endpoints: [UInt64:SourceReply]) {
        if let origin = snap.memoryUsedB.origin, let reply = endpoints[origin.readID],
           case let .success(.memory(vm)) = reply.result,
           let pages = try? vm.pages.get(), let total = try? vm.totalB.get() {
            XCTAssertEqual(snap.memoryUsedB.value, total-(pages.free+pages.inactive)*pages.bytes)
            XCTAssertEqual(snap.memoryTotalB.value,total)
        }
        if let origin = snap.capacity.origin, let reply = endpoints[origin.readID],
           case let .success(.capacity(raw)) = reply.result {
            XCTAssertEqual(snap.capacity.value?.usedB, raw.totalB-raw.unallocatedB)
            XCTAssertEqual(snap.capacity.value?.availableB,raw.unallocatedB)
        }
    }
}
