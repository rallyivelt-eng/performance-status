import Foundation
import PerformanceStatusCore
@main struct BudgetProbe {
    static func main() async throws {
        let sampler = Sampler()
        await sampler.start()
        try await Task.sleep(for: .seconds(30))
        let a = try ProcessUsage.capture()
        try await Task.sleep(for: .seconds(30))
        let b = try ProcessUsage.capture()
        await sampler.stop()
        let seconds = Double(b.stamp.monoNS-a.stamp.monoNS)/1e9
        let own = b.ownCPUSeconds-a.ownCPUSeconds, child = b.reapedChildCPUSeconds-a.reapedChildCPUSeconds
        print("测量秒=\(seconds) 自身CPU秒=\(own) 子进程CPU秒=\(child) 合计单核%=\(100*(own+child)/seconds) 首末footprintB=\(a.physicalFootprintB)/\(b.physicalFootprintB)")
    }
}
