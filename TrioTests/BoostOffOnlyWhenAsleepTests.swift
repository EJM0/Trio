import Foundation
import Testing
@testable import Trio

/// Boost › Night & Sleep › Pause Boost, Only when asleep: inside the night window Boost stays on until the detector reads sleep, and a
/// stale reading leaves the window in charge.
@Suite("BoostOffOnlyWhenAsleepTests", .serialized) struct BoostOffOnlyWhenAsleepTests {
    private func closedBy(_ state: SleepState, offOnlyWhenAsleep: Bool, readingAgeMin: Double = 2) -> BoostLimit? {
        let now = Date()
        let minute = Calendar.current.component(.hour, from: now) * 60 + Calendar.current.component(.minute, from: now)
        var prefs = Preferences()
        // a window from an hour ago to an hour from now
        prefs.boostNightModeStartHour = Decimal((minute - 60 + 1440) % 1440) / 60
        prefs.boostNightModeEndHour = Decimal((minute + 60) % 1440) / 60
        prefs.boostOffOnlyWhenAsleep = offOnlyWhenAsleep
        let saved = BoostActivityStore.shared.snapshot
        defer { BoostActivityStore.shared.snapshot = saved }
        var snapshot = BoostActivitySnapshot(
            steps30min: 0, steps60min: 0, latestHeartRate: 55, restingHeartRate: 49,
            exerciseActive: false, inPostExerciseWindow: false, asleep: state == .sleeping,
            exerciseState: "normal", profilePercent: 100, targetBgMgdl: nil,
            updatedAt: now.addingTimeInterval(-readingAgeMin * 60)
        )
        snapshot.sleepState = SleepDetectorState(state: state)
        BoostActivityStore.shared.snapshot = snapshot
        return BoostV5Adapter.boostGateClosedBy(preferences: prefs, clock: now)
    }

    @Test("Off, the window closes Boost while winding down") func windowCloses() {
        #expect(closedBy(.preSleep, offOnlyWhenAsleep: false) == .nightWindow)
    }

    @Test("On, winding down in the window keeps Boost on") func windingDownStaysOn() {
        #expect(closedBy(.preSleep, offOnlyWhenAsleep: true) == nil)
    }

    @Test("On, sleep closes Boost") func sleepCloses() {
        #expect(closedBy(.sleeping, offOnlyWhenAsleep: true) == .sleep)
    }

    @Test("On, a stale reading leaves the window in charge") func staleReadingFallsBack() {
        #expect(closedBy(.preSleep, offOnlyWhenAsleep: true, readingAgeMin: 40) == .nightWindow)
    }
}
