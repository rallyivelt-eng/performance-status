import Darwin
import Foundation
import IOKit
import SystemConfiguration
@_implementationOnly import PerformanceNative

private func sourceError(_ error: Int32) -> Reason {
    switch error {
    case EACCES, EPERM: return .denied
    case ETIMEDOUT, ECANCELED: return .timeout
    default: return .io
    }
}
private func plist(_ physical: Bool, _ request: ReadRequest) throws -> [String: Any] {
    guard !request.isCancelled else { throw Reason.timeout }
    var data = Data(count: 512 * 1024)
    var count = 0
    let code = data.withUnsafeMutableBytes { bytes in
        ps_disk_plist(physical ? 1 : 0, bytes.bindMemory(to: UInt8.self).baseAddress, bytes.count,
                      &count, request.deadlineNS, { context in
                          Unmanaged<ReadRequest>.fromOpaque(context!).takeUnretainedValue().isCancelled ? 1 : 0
                      }, Unmanaged.passUnretained(request).toOpaque())
    }
    guard code == 0 else { throw sourceError(code) }
    data.count = count
    guard let result = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else { throw Reason.invalid }
    return result
}
private func unsigned(_ value: Any?) -> UInt64? {
    guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
          number.compare(0) != .orderedAscending else { return nil }
    return number.uint64Value
}
// Registry IDs and BSD names remain private. Endpoints carry only process-scoped aliases.
private func token<T: Hashable>(_ id: T) -> UInt64 { UInt64(bitPattern: Int64(id.hashValue)) }

private final class Entry {
    let handle: io_registry_entry_t
    init(_ owned: io_registry_entry_t) { handle = owned }
    deinit { IOObjectRelease(handle) }
    static func named(_ name: String) throws -> Entry {
        let object = IOServiceGetMatchingService(kIOMainPortDefault, IOBSDNameMatching(kIOMainPortDefault, 0, name))
        guard object != 0 else { throw Reason.ambiguousMapping }
        return Entry(object)
    }
    func property(_ key: String) -> Any? {
        IORegistryEntryCreateCFProperty(handle, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
    }
    func parent() throws -> Entry {
        var parent: io_registry_entry_t = 0
        guard IORegistryEntryGetParentEntry(handle, kIOServicePlane, &parent) == KERN_SUCCESS else { throw Reason.ambiguousMapping }
        return Entry(parent)
    }
    var alias: UInt64? {
        var id: UInt64 = 0
        return IORegistryEntryGetRegistryEntryID(handle, &id) == KERN_SUCCESS ? token(id) : nil
    }
}
// Multiple APFS stores may refer to the same whole disk and driver. A mixed
// or empty identity set has no valid interpretation as a single whole disk.
func uniqueWholeDisk<T>(_ candidates: [T], identity: (T) -> [UInt64]) throws -> T {
    guard let first = candidates.first, candidates.dropFirst().allSatisfy({ identity($0) == identity(first) }) else {
        throw Reason.ambiguousMapping
    }
    return first
}

enum HardwarePort {
    static func isHardware(kind: String?, hasUnderlyingInterface: Bool) -> Bool {
        let hardwareType = kind == kSCNetworkInterfaceTypeIEEE80211 as String || kind == kSCNetworkInterfaceTypeEthernet as String
        return hardwareType && !hasUnderlyingInterface
    }
    static func isUp(flags: Int32) -> Bool {
        flags & IFF_UP != 0 && flags & (IFF_LOOPBACK | IFF_POINTOPOINT) == 0
    }
}

private struct PhysicalPort {
    let name: String
    let index: UInt32
    let alias: UInt64
    let entry: Entry
}
struct PortInventory<Port> {
    private var byName: [String: Port] = [:]
    var ports: Dictionary<String, Port>.Values { byName.values }

    // Route indexes can settle before SystemConfiguration and IOKit agree on a new port.
    // Reconcile fresh BSD names on every read. Only a positive, live registry match is reusable.
    func refreshed(names: Set<String>, stillAttached: (Port) -> Bool,
                   resolve: (String) throws -> Port?) rethrows -> Self {
        var current = Self()
        for name in names {
            if let port = byName[name], stillAttached(port) {
                current.byName[name] = port
            } else {
                current.byName[name] = try resolve(name)
            }
        }
        return current
    }
}

private struct DiskDevice {
    let whole, driver: Entry
    let wholeID, driverID: UInt64
    var attached: Bool {
        IORegistryEntryInPlane(whole.handle,kIOServicePlane) != 0 && IORegistryEntryInPlane(driver.handle,kIOServicePlane) != 0
    }
    static func resolve(_ stores: Set<String>, physical: Set<String>) throws -> DiskDevice {
        guard !stores.isEmpty else { throw Reason.ambiguousMapping }
        let candidates = try stores.map { name -> DiskDevice in
            var entry = try Entry.named(name)
            // A partition's IOService ancestors lead to its backing whole IOMedia.
            while !(IOObjectConformsTo(entry.handle,"IOMedia") != 0 && entry.property("Whole") as? Bool == true) {
                entry = try entry.parent()
            }
            guard let bsd = entry.property("BSD Name") as? String, physical.contains(bsd),
                  let wholeID = entry.alias else { throw Reason.ambiguousMapping }
            let driver = try entry.parent()
            guard IOObjectConformsTo(driver.handle,"IOBlockStorageDriver") != 0,
                  let driverID = driver.alias else { throw Reason.ambiguousMapping }
            return DiskDevice(whole: entry, driver: driver, wholeID: wholeID, driverID: driverID)
        }
        return try uniqueWholeDisk(candidates) { [$0.wholeID, $0.driverID] }
    }
}

private func stores(_ info: [String: Any]) throws -> Set<String> {
    guard info["FilesystemType"] as? String == "apfs", let list = info["APFSPhysicalStores"] as? [[String: Any]],
          !list.isEmpty else { throw Reason.ambiguousMapping }
    return Set(try list.map {
        guard let name = $0["APFSPhysicalStore"] as? String, !name.isEmpty else { throw Reason.ambiguousMapping }
        return name
    })
}

public final class LocalMetricSource: MetricSource, @unchecked Sendable {
    private let lock = NSLock()
    private var device: DiskDevice?
    private var inventory = PortInventory<PhysicalPort>()
    private var mappedStores: Set<String>?
    private var revision: UInt64 = 0
    public init() {}
    public func reset() { lock.withLock { revision &+= 1; device = nil; mappedStores = nil; inventory = PortInventory() } }
    public func read(_ request: ReadRequest) -> SourceReply {
        var observed: Stamp?
        let result: Result<RawValue, Reason>
        do {
            guard !request.isCancelled else { throw Reason.timeout }
            switch request.kind {
            case .cpu: result = .success(.cpu(try cpu()))
            case .memory: result = .success(.memory(memory()))
            case .links:
                let (rows, stamp) = try links(request); observed = stamp; result = .success(.links(rows))
            case .disk: result = .success(.disk(try disk()))
            case .capacity: result = .success(.capacity(try capacity(request)))
            case .topology: try resolve(request); result = .success(.topology)
            }
        } catch { result = .failure(error as? Reason ?? .io) }
        return request.reply(result, at: observed ?? .now)
    }

    private func cpu() throws -> RawCPU {
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        var info = host_cpu_load_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout.size(ofValue: info)/4)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { host_statistics(host, HOST_CPU_LOAD_INFO, $0, &count) }
        }
        guard result == KERN_SUCCESS, count >= 4 else { throw Reason.io }
        let t = info.cpu_ticks
        return RawCPU(UInt64(t.0), UInt64(t.1), UInt64(t.2), UInt64(t.3))
    }
    private func memory() -> RawVM {
        var total: UInt64 = 0, size = MemoryLayout<UInt64>.size
        let totalOK = sysctlbyname("hw.memsize", &total, &size, nil, 0) == 0 && size == 8
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        var page: vm_size_t = 0
        var vm = vm_statistics64_data_t()
        var count = mach_msg_type_number_t(MemoryLayout.size(ofValue: vm)/4)
        let code = withUnsafeMutablePointer(to: &vm) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { host_statistics64(host, HOST_VM_INFO64, $0, &count) }
        }
        let ok = code == KERN_SUCCESS && count >= 3 && host_page_size(host, &page) == KERN_SUCCESS
        return RawVM(totalB: totalOK ? .success(total) : .failure(.io),
                     pages: ok ? .success(Pages(free: UInt64(vm.free_count), inactive: UInt64(vm.inactive_count), bytes: UInt64(page))) : .failure(.io))
    }
    private func capacity(_ request: ReadRequest) throws -> RawCapacity {
        let info = try plist(false, request)
        let names = try? stores(info)
        lock.withLock {
            if !request.isCancelled, names != mappedStores {
                mappedStores = names; device = nil; revision &+= 1
            }
        }
        guard info["FilesystemType"] as? String == "apfs", let id = info["APFSContainerReference"] as? String,
              !id.isEmpty, let total = unsigned(info["APFSContainerSize"]), let free = unsigned(info["APFSContainerFree"]) else {
            throw Reason.ambiguousMapping
        }
        return RawCapacity(token: token(id), total: total, free: free)
    }
    private func resolve(_ request: ReadRequest) throws {
        let (cached, names, generation) = lock.withLock { (device, mappedStores, revision) }
        if let cached, cached.attached { return }
        let observed = try names ?? stores(plist(false, request))
        guard let wholeDisks = try plist(true, request)["WholeDisks"] as? [String] else { throw Reason.ambiguousMapping }
        let match = try DiskDevice.resolve(observed, physical: Set(wholeDisks))
        try lock.withLock {
            guard !request.isCancelled, generation == revision || (device == nil && mappedStores == observed) else { throw Reason.ambiguousMapping }
            mappedStores = observed; device = match
        }
    }
    private func disk() throws -> RawDisk {
        guard let current = lock.withLock({ device }) else { throw Reason.ambiguousMapping }
        guard current.attached, let stats = current.driver.property("Statistics") as? [String: Any] else {
            lock.withLock { if device?.driverID == current.driverID { device = nil; revision &+= 1 } }
            throw Reason.io
        }
        func counter(_ name: String) -> Result<UInt64, Reason> { unsigned(stats[name]).map { .success($0) } ?? .failure(.io) }
        return RawDisk(whole: current.wholeID, driver: current.driverID, bytes: DirectionCounters(counter("Bytes (Read)"), counter("Bytes (Write)")))
    }
    private func links(_ request: ReadRequest) throws -> (RawLinks, Stamp) {
        let cached = lock.withLock { inventory }
        let current = try cached.refreshed(names: physicalPortNames(), stillAttached: { port in
            IORegistryEntryInPlane(port.entry.handle, kIOServicePlane) != 0 && if_nametoindex(port.name) == port.index
        }, resolve: physicalPort(named:))
        lock.withLock { if !request.isCancelled { inventory = current } }
        let (table, stamp) = try linkTable()
        var active: RawLinks = [:]
        for port in current.ports {
            guard let row = table[port.index] else { throw Reason.io }
            guard HardwarePort.isUp(flags:row.ifm_flags) else { continue }
            var connected: Int32 = 0
            let code = ps_media_active(port.name, &connected)
            guard code == 0 else { throw sourceError(code) }
            if connected != 0 {
                active[port.alias] = DirectionCounters(.success(row.ifm_data.ifi_ibytes), .success(row.ifm_data.ifi_obytes))
            }
        }
        return (active, stamp)
    }
    private func physicalPortNames() throws -> Set<String> {
        guard let interfaces = SCNetworkInterfaceCopyAll() as? [SCNetworkInterface] else { throw Reason.io }
        var names: Set<String> = []
        for interface in interfaces {
            let kind = SCNetworkInterfaceGetInterfaceType(interface) as String?
            if HardwarePort.isHardware(kind: kind, hasUnderlyingInterface: SCNetworkInterfaceGetInterface(interface) != nil),
               let name = SCNetworkInterfaceGetBSDName(interface) as String? {
                names.insert(name)
            }
        }
        return names
    }
    private func physicalPort(named name: String) throws -> PhysicalPort? {
        let index = if_nametoindex(name)
        guard index != 0 else { return nil }
        let entry = try Entry.named(name)
        guard IOObjectConformsTo(entry.handle, "IOEthernetInterface") != 0 else { return nil }
        guard let id = entry.alias else { throw Reason.io }
        var hasher = Hasher()
        hasher.combine(id)
        hasher.combine(index)
        let alias = UInt64(bitPattern: Int64(hasher.finalize()))
        return PhysicalPort(name: name, index: index, alias: alias, entry: entry)
    }
    private func linkTable() throws -> ([UInt32: if_msghdr2], Stamp) {
        var mib = [CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, 0]
        var size = 0
        guard sysctl(&mib, 6, nil, &size, nil, 0) == 0, size > 0, size <= 16 * 1024 * 1024 else { throw Reason.io }
        var data = Data(count: size)
        let ok = data.withUnsafeMutableBytes { sysctl(&mib, 6, $0.baseAddress, &size, nil, 0) }
        guard ok == 0 else { throw sourceError(errno) }
        let sampled = Stamp.now
        return try data.withUnsafeBytes { bytes in
            var offset = 0, rows: [UInt32: if_msghdr2] = [:]
            while offset < size {
                guard size - offset >= 4 else { throw Reason.invalid }
                let length = Int(bytes.loadUnaligned(fromByteOffset: offset, as: UInt16.self))
                guard length >= 4, length <= size-offset else { throw Reason.invalid }
                if bytes[offset+3] == RTM_IFINFO2 {
                    guard length >= MemoryLayout<if_msghdr2>.size else { throw Reason.invalid }
                    let m = bytes.loadUnaligned(fromByteOffset: offset, as: if_msghdr2.self)
                    rows[UInt32(m.ifm_index)] = m
                }
                offset += length
            }
            return (rows, sampled)
        }
    }
}
