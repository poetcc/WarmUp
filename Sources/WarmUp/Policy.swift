import Foundation

enum HeatLevel: String, CaseIterable, Identifiable {
    case gentle = "微暖", balanced = "舒适", warm = "暖手"
    var id: String { rawValue }
    var duty: Double { switch self { case .gentle: return 0.30; case .balanced: return 0.55; case .warm: return 0.80 } }
    var detail: String { switch self { case .gentle: return "轻柔持续 · 优先响应"; case .balanced: return "均衡产热 · 平滑调节"; case .warm: return "更高产热 · 更多耗电" } }
}
enum RunPhase: String { case idle = "准备暖机", heating = "快速暖机", holding = "持续保温", finished = "本轮已结束", paused = "保护已停止" }
struct SafetyInput {
    var thermal: Int = 0
    var pressure: Int = 0
    var swapGrowthMB: Double = 0
    var swapRateMB: Double = 0
    var metricsAvailable = true
}
enum SafetyAction: Equatable { case normal, reduce(String), stop(String) }
struct SafetyPolicy {
    // System-wide conservative thresholds; never attribute all swap to this application.
    static func evaluate(_ s: SafetyInput) -> SafetyAction {
        if !s.metricsAvailable { return .stop("内存监测不可用，已停止计算") }
        if s.thermal >= 2 { return .stop("系统热压力较高，已停止计算") }
        if s.pressure >= 2 { return .stop("系统内存压力严重，已停止计算") }
        if s.swapGrowthMB >= 512 { return .stop("本轮系统交换新增达到 512 MB，已停止计算") }
        if s.swapRateMB >= 64 { return .stop("系统持续大量换出，已停止计算") }
        if s.pressure == 1 || s.swapGrowthMB >= 128 || s.swapRateMB >= 8 {
            return .reduce("内存保护：已缩减计算规模与负载")
        }
        if s.thermal == 1 { return .reduce("热状态升高：已降低负载") }
        return .normal
    }
    static func memoryLimited(_ s: SafetyInput) -> Bool {
        s.pressure >= 1 || s.swapGrowthMB >= 128 || s.swapRateMB >= 8
    }
    static func dutyLimit(_ s: SafetyInput) -> Double {
        if case .stop = evaluate(s) { return 0 }
        if memoryLimited(s) { return 0.08 }
        return s.thermal == 1 ? 0.60 : 1
    }
    static func holdDuty(target: Double, manual: Bool, externalCPU: Double, previous: Double, limit: Double) -> Double {
        let requested = min(1, max(0, target))
        // Manual mode is a direct workload setting; only safety limits override it.
        if manual { return min(requested, limit) }
        let adjusted = max(0.05, requested - max(0, externalCPU) * 0.2)
        let capped = min(adjusted, limit)
        if previous > limit { return capped }
        if abs(capped - previous) < 0.01 { return min(previous, limit) }
        return min(limit, previous + min(0.10, max(-0.10, capped - previous)))
    }
    static func gpuDuty(cpuDuty: Double, manual: Bool, externalGPU: Double) -> Double {
        manual ? cpuDuty : max(0, cpuDuty - max(0, externalGPU) * 0.2)
    }

}
struct SessionTimeline {
    enum Stage: Equatable { case heating(remaining: Int, progress: Double), holding(remaining: Int, progress: Double), complete }
    let warmDuration: Int
    let holdDuration: Int
    func stage(elapsed: Double, holdAfter: Bool) -> Stage {
        let elapsed = max(0, elapsed)
        if elapsed < Double(warmDuration) {
            return .heating(remaining: Int(ceil(Double(warmDuration) - elapsed)), progress: elapsed / Double(max(1, warmDuration)))
        }
        guard holdAfter, holdDuration > 0 else { return .complete }
        let held = elapsed - Double(warmDuration)
        guard held < Double(holdDuration) else { return .complete }
        return .holding(remaining: Int(ceil(Double(holdDuration) - held)), progress: held / Double(holdDuration))
    }
}
struct WorkerConfig: Codable {
    var cpu: Double
    var gpu: Double
    var reduced: Bool
    var lifetime: Double
}
struct WorkerReport: Codable {
    var gpuBusy: Double
    var cpuBusy: Double
    var batches: UInt64
    var gpuAvailable: Bool
    var error: String?
}
