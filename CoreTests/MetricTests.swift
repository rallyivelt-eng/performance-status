import Darwin
import SystemConfiguration
import XCTest
@testable import PerformanceStatusCore

final class MetricTests: XCTestCase {
    let session = UUID()
    func reply(_ kind: SourceKind, _ id: UInt64, _ ns: UInt64, _ value: RawValue) -> SourceReply {
        SourceReply(kind, Origin(session: session, epoch: 1, readID: id, at: Stamp(ns)), .success(value))
    }
    func testBackingDiskDeduplicationAndUncertainMapping() throws {
        XCTAssertEqual(try uniqueWholeDisk([[1,2],[1,2]]) { $0 }, [1,2])
        for candidates: [[UInt64]] in [[],[[1,2],[3,4]],[[1,2],[1,3]]] {
            XCTAssertThrowsError(try uniqueWholeDisk(candidates) { $0 }) { XCTAssertEqual($0 as? Reason,.ambiguousMapping) }
        }
    }
    func testHardwareInventoryReenumeratesOnRemovalOrInstanceReplacement() {
        var inventory = PortInventory<Int>()
        var lookups = 0
        func poll(_ names: Set<String>, attached: Bool = true) -> [Int] {
            inventory = inventory.refreshed(names: names, stillAttached: { _ in attached }) { _ in
                lookups += 1
                return lookups
            }
            return Array(inventory.ports)
        }
        XCTAssertEqual(poll(["en1"]), [1])
        XCTAssertEqual(poll(["en1"]), [1])
        XCTAssertEqual(poll(["en1"], attached: false), [2])
        XCTAssertEqual(poll([]), [])
        XCTAssertEqual(poll(["en1"]), [3])
    }

    func testLatePhysicalPortAfterRouteTableSettles() {
        for oldPortPresent in [true, false] {
            var inventory = PortInventory<UInt64>()
            var metrics = Metrics()
            var newPortLookups = 0
            // Both route rows already exist. Discovery first misses en2, then exposes
            // its name several samples before its physical registry entry is usable.
            for tick: UInt64 in 1...8 {
                let table = [
                    UInt64(1): DirectionCounters(.success(tick * 10), .success(tick * 20)),
                    UInt64(2): DirectionCounters(.success(9_000_000 + tick * 70), .success(7_000_000 + tick * 90))
                ]
                var names: Set<String> = oldPortPresent ? ["en1"] : []
                if tick >= 4 { names.insert("en2") }
                inventory = inventory.refreshed(names: names, stillAttached: { _ in true }) { name in
                    if name == "en1" { return 1 }
                    newPortLookups += 1
                    return tick >= 7 ? 2 : nil
                }
                var active: RawLinks = [:]
                for port in inventory.ports { active[port] = table[port] }
                metrics.accept(reply(.links, tick, tick * 1_000_000_000, .links(active)))
                if tick == 6 {
                    if oldPortPresent {
                        XCTAssertEqual(metrics.netRx.value?.decimal, 10)
                        XCTAssertEqual(metrics.netTx.value?.decimal, 20)
                    } else {
                        guard case .noActiveLink = metrics.netRx, case .noActiveLink = metrics.netTx else {
                            XCTFail("Empty inventory must report no active link"); return
                        }
                    }
                }
                if tick == 7 {
                    guard case .warming = metrics.netRx, case .warming = metrics.netTx else {
                        XCTFail("Both directions need a new baseline on membership change"); return
                    }
                }
            }
            XCTAssertEqual(newPortLookups, 4)
            XCTAssertEqual(metrics.netRx.value?.decimal, oldPortPresent ? 80 : 70)
            XCTAssertEqual(metrics.netTx.value?.decimal, oldPortPresent ? 110 : 90)
        }
    }
    func testDiscoveryCachesOnlyCompleteLiveInterfaces() throws {
        var cache = PortDiscovery()
        var scans = 0
        func poll(_ now: UInt64, _ routes: Set<UInt32>, _ active: Set<UInt32>,
                  _ attached: Set<UInt32>, _ names: Set<String>) -> Set<String> {
            cache.resolve(at: now, routes: routes, activeCandidates: active, attached: attached) {
                scans += 1
                return names
            }
        }
        XCTAssertEqual(poll(1, [1], [1], [], []), [])
        XCTAssertEqual(poll(2, [1], [1], [], ["en1"]), ["en1"])
        XCTAssertEqual(poll(3, [1], [1], [1], []), ["en1"])
        XCTAssertEqual(scans, 2)
        // First enumeration misses the new physical interface. Retry even
        // when the route table no longer changes and the old port is valid.
        XCTAssertEqual(poll(4, [1,2], [1,2], [1], ["en1"]), ["en1"])
        XCTAssertEqual(poll(5, [1,2], [1,2], [1], ["en1","en2"]), ["en1","en2"])
        XCTAssertEqual(poll(6, [1,2], [1,2], [1,2], []), ["en1","en2"])
        XCTAssertEqual(scans, 4)
        XCTAssertEqual(poll(10_000_000_005, [1,2], [1,2], [1,2], ["en2"]), ["en2"])
        XCTAssertEqual(scans, 5)
    }

    func testChartSelectionPreservesReadingsAndFullHistory() throws {
        var m = Metrics()
        for i in 0...60 as ClosedRange<UInt64> {
            let t = i * 1_000_000_000
            let bytes = DirectionCounters(.success(i * 999_994_000), .success(i * 999_995_000))
            m.accept(reply(.disk, i, t, .disk(RawDisk(whole: 7, driver: 9, bytes: bytes))))
            let snapshot = m.snapshot(session, 1, i, Stamp(t))
            let compact = MetricFormat.render(snapshot, nowNS: t, chartGroups: [])
            XCTAssertTrue(compact.charts.isEmpty)
            if i == 60 {
                let readOnly = MetricFormat.render(snapshot, nowNS: t, chartGroups: [], fields: [.diskRead])
                XCTAssertEqual(Set(readOnly.fields.keys), [.diskRead])
                XCTAssertEqual(readOnly.fields[.diskRead]?.currentText, compact.fields[.diskRead]?.currentText)
                XCTAssertEqual(readOnly.nextDeadlineNS, t + 3_000_000_001)
                let eco = MetricFormat.render(snapshot, nowNS: t, chartGroups: [.disk],
                                              fields: [.diskRead], chartIntervalNS: 2_000_000_000)
                XCTAssertEqual(eco.nextDeadlineNS, t + 2_300_000_000)
                let delayed = MetricFormat.render(snapshot, nowNS: t + 1_000_000_000, chartGroups: [.disk],
                                                  fields: [.diskRead], chartIntervalNS: 2_000_000_000)
                XCTAssertEqual(delayed.nextDeadlineNS, t + 3_000_000_001)
                let full = MetricFormat.render(snapshot, nowNS: t)
                let partial = MetricFormat.render(snapshot, nowNS: t, chartGroups: [.disk])
                XCTAssertEqual(Set(partial.charts.keys), [.disk])
                XCTAssertEqual(full.fields[.diskRead]?.currentText, compact.fields[.diskRead]?.currentText)
                XCTAssertEqual(full.fields[.diskWrite]?.currentUnit, compact.fields[.diskWrite]?.currentUnit)
                XCTAssertEqual(partial.charts[.disk]?.chartUnit, "GB/s")
                XCTAssertEqual(full.charts[.disk]?.series[.diskWrite]?.count, 61)
                XCTAssertEqual(partial.charts[.disk]?.series[.diskRead]?.last?.value ?? 0, 0.999994, accuracy: 1e-9)
                XCTAssertGreaterThan(try XCTUnwrap(full.nextDeadlineNS), t + 1_000_000_000)
            }
        }
    }

    func testLinkRowNameRequiresMatchingIndexAndCompleteAddress() {
        var link = sockaddr_dl()
        link.sdl_family = UInt8(AF_LINK)
        link.sdl_index = 9
        link.sdl_len = UInt8(MemoryLayout<sockaddr_dl>.size)
        link.sdl_nlen = 3
        link.sdl_data.0 = 101
        link.sdl_data.1 = 110
        link.sdl_data.2 = 48
        withUnsafeBytes(of: link) { bytes in
            XCTAssertEqual(LinkRow.interfaceName(bytes, index: 9), "en0")
            XCTAssertNil(LinkRow.interfaceName(bytes, index: 8))
            XCTAssertNil(LinkRow.interfaceName(UnsafeRawBufferPointer(rebasing: bytes[..<6]), index: 9))
        }
        link.sdl_len = 8
        withUnsafeBytes(of: link) { XCTAssertNil(LinkRow.interfaceName($0, index: 9)) }
        link.sdl_nlen = 255
        withUnsafeBytes(of: link) { XCTAssertNil(LinkRow.interfaceName($0, index: 9)) }
    }

    func testPhysicalLinkEligibility() {
        for name in ["awdl0", "llw0", "anpi2"] {
            XCTAssertFalse(HardwarePort.needsImmediateDiscovery(name))
        }
        for name in ["en0", "en9", "other", "anpi", "awdl8x"] {
            XCTAssertTrue(HardwarePort.needsImmediateDiscovery(name))
        }
        let wifi = kSCNetworkInterfaceTypeIEEE80211 as String, ethernet = kSCNetworkInterfaceTypeEthernet as String
        for kind in [wifi,ethernet] {
            XCTAssertTrue(HardwarePort.isHardware(kind:kind,hasUnderlyingInterface:false))
        }
        for kind in ["Bridge","VPN","PPP","Loopback","VLAN","Bond"] {
            XCTAssertFalse(HardwarePort.isHardware(kind:kind,hasUnderlyingInterface:false))
        }
        XCTAssertFalse(HardwarePort.isHardware(kind:ethernet,hasUnderlyingInterface:true))
        for flags: Int32 in [0, IFF_UP|IFF_LOOPBACK,IFF_UP|IFF_POINTOPOINT] {
            XCTAssertFalse(HardwarePort.isUp(flags:flags))
        }
    }
    func testByteSumOverflowAndCounterWrap() {
        var m = Metrics()
        func links(_ id: UInt64, _ a: UInt64, _ b: UInt64) {
            let raw: RawLinks = [1:DirectionCounters(.success(a),.success(id)),2:DirectionCounters(.success(b),.success(0))]
            m.accept(reply(.links,id,id*1_000_000_000,.links(raw)))
        }
        links(1,0,0); links(2,.max,1)
        XCTAssertNil(m.netRx.value); XCTAssertEqual(m.netTx.value?.numerator,1)
        links(3,.max,0); links(4,0,0)
        XCTAssertNil(m.netRx.value); XCTAssertEqual(m.netTx.value?.numerator,1)
        links(5,1,0); XCTAssertEqual(m.netRx.value?.numerator,1)
    }
    func testCPUDifferenceAndReset() {
        var metrics = Metrics()
        func sample(_ id: UInt64, _ time: UInt64, _ raw: RawCPU) {
            metrics.accept(reply(.cpu,id,time,.cpu(raw)))
        }
        sample(1,0,RawCPU(0,0,0,0))
        XCTAssertNil(metrics.cpuPct.value)
        sample(2,1_000_000_000,RawCPU(287,214,423,0))
        XCTAssertEqual(metrics.cpuPct.value?.numerator, 501)
        XCTAssertEqual(metrics.cpuPct.value?.denominator, 924)
        sample(3,2_000_000_000,RawCPU(287,214,424,0))
        XCTAssertEqual(metrics.cpuPct.value?.numerator, 0)
        sample(3,2_300_000_000,RawCPU(888,888,888,8))
        XCTAssertEqual(metrics.cpuPct.origin?.at.monoNS, 2_000_000_000)
        sample(4,3_000_000_000,RawCPU(0,0,0,0))
        XCTAssertNil(metrics.cpuPct.value)
        sample(5,4_000_000_000,RawCPU(1,1,0,0))
        XCTAssertEqual(metrics.cpuPct.value?.decimal,100)
        sample(6,5_000_000_000,RawCPU(1,1,0,0))
        XCTAssertNil(metrics.cpuPct.value)
    }
    func testMemoryIndependentTotalAndOverflow() {
        var m = Metrics()
        func set(_ pages: Result<Pages,Reason>, total: UInt64 = 17_179_869_184) {
            m.accept(reply(.memory, (m.memoryTotalB.origin?.readID ?? 0)+1, 0, .memory(RawVM(totalB:.success(total),pages:pages))))
        }
        set(.success(Pages(free:10870,inactive:222599,bytes:16384)))
        XCTAssertEqual(m.memoryUsedB.value, 13_354_713_088)
        for pages: Result<Pages,Reason> in [.failure(.denied), .success(Pages(free:.max,inactive:1,bytes:1)),
                                           .success(Pages(free:UInt64.max/2,inactive:0,bytes:4)), .success(Pages(free:0,inactive:0,bytes:0))] {
            set(pages); XCTAssertEqual(m.memoryTotalB.value,17_179_869_184); XCTAssertNil(m.memoryUsedB.value)
        }
        set(.success(Pages(free:0,inactive:0,bytes:4096)))
        XCTAssertEqual(m.memoryPct.value?.decimal,100)
    }
    func testCapacityAndIndependentExpiry() {
        var m = Metrics()
        m.accept(reply(.capacity,1,0,.capacity(RawCapacity(token:1,total:100,free:40))))
        m.accept(reply(.cpu,2,0,.cpu(RawCPU(0,0,0,0))))
        m.accept(reply(.cpu,3,1,.cpu(RawCPU(1,2,2,0))))
        let snap = m.snapshot(session,1,1,Stamp(1))
        func read(_ field: Field,_ t: UInt64) -> String { MetricFormat.render(snap,nowNS:t).fields[field]!.currentText }
        XCTAssertNotEqual(read(.cpu,3_000_000_001),"更新中断")
        XCTAssertEqual(read(.cpu,3_000_000_002),"更新中断")
        XCTAssertEqual(snap.capacity.value?.usedB,60)
        XCTAssertNotEqual(read(.capacityFree,9_999_999_999),"不可用")
        XCTAssertEqual(read(.capacityFree,10_000_000_000),"不可用")
        m.accept(reply(.capacity,4,2,.capacity(RawCapacity(token:1,total:100,free:101))))
        XCTAssertNil(m.capacity.value)
    }
    func testDiskDirectionalFailureIdentityPrecisionAndWindow() {
        var m = Metrics()
        func disk(_ id: UInt64, _ ns: UInt64, _ value: Result<UInt64,Reason>, driver: UInt64 = 5) {
            m.accept(reply(.disk,id,ns,.disk(RawDisk(whole:7,driver:driver,bytes:DirectionCounters(value,.success(id))))))
        }
        disk(1,0,.success(.max-1)); disk(2,3_000_000_000,.success(.max))
        XCTAssertEqual(m.diskRead.value?.numerator,1)
        XCTAssertEqual(m.diskRead.value?.denominator,3_000_000_000)
        disk(3,4_000_000_000,.failure(.denied))
        XCTAssertNil(m.diskRead.value); XCTAssertNotNil(m.diskWrite.value)
        disk(4,5_000_000_000,.success(1)); XCTAssertNil(m.diskRead.value)
        disk(5,6_000_000_000,.success(1)); XCTAssertEqual(m.diskRead.value?.decimal,0)
        disk(6,6_000_000_000,.success(2)); XCTAssertNil(m.diskRead.value)
        disk(7,5_000_000_000,.success(5)); XCTAssertNil(m.diskRead.value)
        disk(8,8_000_000_001,.success(8)); XCTAssertNil(m.diskRead.value)
        disk(9,9_000_000_000,.success(9),driver:10); XCTAssertNil(m.diskWrite.value)
    }
    func testNetworkMembershipAndErrors() {
        var m = Metrics()
        let valid = DirectionCounters(.success(10),.success(20))
        func set(_ id: UInt64, _ links: RawLinks) { m.accept(reply(.links,id,id*1_000_000_000,.links(links))) }
        set(1,[:]); if case .noActiveLink = m.netTx {} else { XCTFail() }
        set(2,[1:valid, 2:valid]); XCTAssertNil(m.netRx.value)
        set(3,[1:valid, 2:DirectionCounters(.success(15),.failure(.invalid))])
        XCTAssertEqual(m.netRx.value?.decimal,5); XCTAssertNil(m.netTx.value)
        set(4,[1:valid]); XCTAssertNil(m.netRx.value)
        set(5,[1:valid]); XCTAssertEqual(m.netRx.value?.decimal,0)
        set(6,[1:DirectionCounters(.success(0),.success(21))]); XCTAssertNil(m.netRx.value); XCTAssertEqual(m.netTx.value?.decimal,1)
        m.fail(.links,.io,Stamp(7_000_000_000))
        if case .unavailable(.io, _) = m.netRx {} else { XCTFail() }
    }
    func testFormatPrecisionScalesAndHistory() {
        let locale = Locale(identifier:"en_US_POSIX")
        func check(_ input: Decimal, _ field: Field, _ expected: String) {
            let v = MetricFormat.value(input,field:field,locale:locale)
            XCTAssertEqual(v.currentText + " " + v.currentUnit,expected)
        }
        check(0,.diskRead,"0 B/s"); check(0.4,.netRx,"<1 B/s"); check(999_994_000,.diskRead,"999.99 MB/s")
        check(999_995_000,.diskRead,"1.00 GB/s"); check(1,.capacityFree,"<0.01 GB")
        check(0.01,.cpu,"<0.1 %"); check(1,.memoryUsed,"<0.01 GiB"); check(12_340_000_000_000,.capacityUsed,"12.34 TB")
        var m = Metrics()
        for id in 0...65 as ClosedRange<UInt64> {
            let time = id*1_000_000_000
            let bytes = DirectionCounters(.success(id*999_990_000),.success(id*12_340_000_000))
            m.accept(reply(.disk,id,time,.disk(RawDisk(whole:1,driver:2,bytes:bytes))))
            if id == 30 { m.fail(.disk,.io,Stamp(time)) }
            let snap = m.snapshot(session,0,id,Stamp(time))
            if id == 65 {
                let frame = MetricFormat.render(snap,nowNS:time,locale:locale)
                XCTAssertEqual(frame.fields[.diskRead]?.currentUnit,"MB/s")
                XCTAssertEqual(frame.fields[.diskWrite]?.currentUnit,"GB/s")
                let chart = frame.charts[.disk]!
                XCTAssertEqual(chart.chartUnit,"GB/s")
                let points = chart.series[.diskRead]!
                XCTAssertEqual(points.first?.sequence,5)
                XCTAssertEqual(points[0].value ?? 0,0.99999,accuracy:0.000001)
                XCTAssertNil(points.first { $0.sequence == 30 }?.value)
                XCTAssertNotEqual(points.first?.segment,points.last?.segment)
            }
        }
    }
}
