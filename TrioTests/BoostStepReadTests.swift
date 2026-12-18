import Foundation
import HealthKit
import Testing
@testable import Trio

/// Which HealthKit step-read errors mean the step feed is unavailable (AAPS StepFeed, 2026-11-20). A
/// locked iPhone fails every read with errorDatabaseInaccessible, and the windows must then read as
/// unknown, not 0 steps. A window with no samples fails with errorNoData, which is 0 steps.
@Suite("BoostStepReadTests") struct BoostStepReadTests {
    private func hk(_ code: HealthKit.HKError.Code) -> Error {
        NSError(domain: HKErrorDomain, code: code.rawValue)
    }

    @Test("A locked phone's read failure makes the steps unavailable") func lockedIsUnavailable() {
        #expect(BoostActivitySensor.stepReadFailed(hk(.errorDatabaseInaccessible)))
    }

    @Test("An empty window and a successful read are 0 steps, not unavailable") func emptyIsZero() {
        #expect(!BoostActivitySensor.stepReadFailed(hk(.errorNoData)))
        #expect(!BoostActivitySensor.stepReadFailed(nil as Error?))
    }

    @Test("Any other error is unavailable, which can only withhold the raise") func otherErrors() {
        #expect(BoostActivitySensor.stepReadFailed(hk(.errorAuthorizationNotDetermined)))
        #expect(
            BoostActivitySensor
                .stepReadFailed(NSError(domain: NSCocoaErrorDomain, code: HealthKit.HKError.Code.errorNoData.rawValue))
        )
    }

    @Test("A read that never answers gives the fallback instead of hanging the loop") func silentReadEnds() async {
        let steps: Double? = await boundedRead("test", orElse: nil, limit: 0.05) { _ in }
        #expect(steps == nil)
    }

    @Test("An answer after the limit is dropped") func lateAnswerDropped() async {
        let steps: Double? = await boundedRead("test", orElse: nil, limit: 0.05) { finish in
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.1) { finish(42) }
        }
        #expect(steps == nil)
        try? await Task.sleep(for: .milliseconds(150))
    }

    @Test("An answer in time counts, and a second one is ignored") func answerCounts() async {
        let steps: Double? = await boundedRead("test", orElse: nil, limit: 0.05) { finish in
            finish(42)
            finish(7)
        }
        #expect(steps == 42)
        // past the limit: the timer must not resume the continuation again
        try? await Task.sleep(for: .milliseconds(150))
    }
}
