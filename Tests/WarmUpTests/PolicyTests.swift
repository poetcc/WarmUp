import XCTest
@testable import WarmUp
final class PolicyTests: XCTestCase {
    func testSwapProtectionBoundaries() {
        XCTAssertEqual(SafetyPolicy.evaluate(SafetyInput(swapGrowthMB: 127)), .normal)
        guard case .reduce = SafetyPolicy.evaluate(SafetyInput(swapGrowthMB: 128)) else { return XCTFail("Must reduce at 128 MB") }
        guard case .stop = SafetyPolicy.evaluate(SafetyInput(swapGrowthMB: 512)) else { return XCTFail("Must stop at 512 MB") }
        guard case .stop = SafetyPolicy.evaluate(SafetyInput(swapRateMB: 64)) else { return XCTFail("Must stop rapid swap") }
    }
    func testThermalAndMemoryFailuresStop() {
        for input in [SafetyInput(thermal: 2), SafetyInput(thermal: 3), SafetyInput(pressure: 2), SafetyInput(metricsAvailable: false)] {
            guard case .stop = SafetyPolicy.evaluate(input) else { return XCTFail("Unsafe state must stop") }
        }
    }
    func testHoldingBacksOffOtherWorkAndChangesSmoothly() {
        let quiet = SafetyPolicy.holdDuty(target: 0.8, manual: false, externalCPU: 0, previous: 0.7, limit: 1)
        let busy = SafetyPolicy.holdDuty(target: 0.8, manual: false, externalCPU: 0.8, previous: 0.7, limit: 1)
        XCTAssertGreaterThan(quiet, busy)
        XCTAssertLessThanOrEqual(quiet - 0.7, 0.10 + 1e-9)
        XCTAssertEqual(SafetyPolicy.holdDuty(target: 0.8, manual: false, externalCPU: 0, previous: 0.98, limit: 0.08), 0.08)
    }
    func testManualStrengthHasExactEndpointsAndIgnoresBackgroundBackoff() {
        for strength in [0.0, 0.005, 0.37, 0.8, 1.0] {
            let duty = SafetyPolicy.holdDuty(target: strength, manual: true, externalCPU: 0.9, previous: 0.5, limit: 1)
            XCTAssertEqual(duty, strength)
            XCTAssertEqual(SafetyPolicy.gpuDuty(cpuDuty: duty, manual: true, externalGPU: 0.9), strength)
        }
        XCTAssertEqual(SafetyPolicy.holdDuty(target: 1, manual: true, externalCPU: 0, previous: 1, limit: 0.08), 0.08)
        XCTAssertEqual(SafetyPolicy.holdDuty(target: 1, manual: true, externalCPU: 0, previous: 1, limit: 0), 0)
    }
    func testThermalBackoffDoesNotShrinkWorkersLikeMemoryProtection() {
        let fair = SafetyInput(thermal: 1)
        XCTAssertFalse(SafetyPolicy.memoryLimited(fair))
        XCTAssertEqual(SafetyPolicy.dutyLimit(fair), 0.60)
        let memory = SafetyInput(thermal: 1, pressure: 1)
        XCTAssertTrue(SafetyPolicy.memoryLimited(memory))
        XCTAssertEqual(SafetyPolicy.dutyLimit(memory), 0.08)
        XCTAssertEqual(SafetyPolicy.dutyLimit(SafetyInput(thermal: 2)), 0)
    }
    func testWarmToHoldAndCompletionUseAbsoluteElapsedTime() {
        let timeline = SessionTimeline(warmDuration: 30, holdDuration: 900)
        XCTAssertEqual(timeline.stage(elapsed: 0, holdAfter: true), .heating(remaining: 30, progress: 0))
        XCTAssertEqual(timeline.stage(elapsed: 30, holdAfter: false), .complete)
        XCTAssertEqual(timeline.stage(elapsed: 30, holdAfter: true), .holding(remaining: 900, progress: 0))
        XCTAssertEqual(timeline.stage(elapsed: 480, holdAfter: true), .holding(remaining: 450, progress: 0.5))
        XCTAssertEqual(timeline.stage(elapsed: 930, holdAfter: true), .complete)
        XCTAssertEqual(timeline.stage(elapsed: 3000, holdAfter: true), .complete)
    }
}
