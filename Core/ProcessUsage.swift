import Darwin

/// QA can sample this on demand in the monitored process. No recorder runs by default.
public struct ProcessUsage: Sendable {
    public let stamp: Stamp
    public let ownCPUSeconds, reapedChildCPUSeconds: Double
    public let physicalFootprintB: UInt64

    public static func capture() throws -> ProcessUsage {
        func cpu(_ who: Int32) throws -> Double {
            var usage = rusage()
            guard getrusage(who, &usage) == 0 else { throw Reason.io }
            func seconds(_ t: timeval) -> Double { Double(t.tv_sec) + Double(t.tv_usec) / 1_000_000 }
            return seconds(usage.ru_utime) + seconds(usage.ru_stime)
        }
        var vm = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout.size(ofValue: vm) / 4)
        let result = withUnsafeMutablePointer(to: &vm) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { throw Reason.io }
        return ProcessUsage(stamp: .now, ownCPUSeconds: try cpu(RUSAGE_SELF),
                            reapedChildCPUSeconds: try cpu(RUSAGE_CHILDREN), physicalFootprintB: vm.phys_footprint)
    }
}
