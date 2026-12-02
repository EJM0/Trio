import Foundation
import Testing

@testable import Trio

/// Boost's step thresholds from Health's steps: the person's own percentiles inside fixed bounds, moved weekly by at
/// most a quarter, never toward more insulin while the hypo guard is tripped.
@Suite("BoostStepCalibrationTests") struct BoostStepCalibrationTests {
    typealias Values = BoostStepCalibration.Values

    /// `days` days: asleep 23:00 to 07:00, 300 steps in the first hour up, 60 an hour while sitting, and a 30-minute
    /// walk of 600 steps every 5 minutes at noon.
    private func bins(days: Int) -> (bins: [Double], awake: [Bool]) {
        var bins: [Double] = []
        var awake: [Bool] = []
        for _ in 0 ..< days {
            for b in 0 ..< 288 {
                let up = b >= 84 && b < 276
                awake.append(up)
                bins.append(!up ? 0 : b < 96 ? 25 : (144 ..< 150).contains(b) ? 600 : 5)
            }
        }
        return (bins, awake)
    }

    @Test("Thresholds come from the person's own days, inside the bounds") func derive() throws {
        let data = bins(days: 14)
        let result = try #require(BoostStepCalibration.derive(bins: data.bins, awake: data.awake, wakeBin: 84))
        #expect(result.days == 14)
        #expect(result.values.inactivity == 100) // 60 an hour sitting, raised to the floor
        #expect(result.values.sleepIn == 150) // half the 300-step first hour
        #expect(result.values.steps30 >= 900 && result.values.steps30 <= 2400)
    }

    @Test("Under a week of steps calibrates nothing") func tooFewDays() {
        let data = bins(days: 6)
        #expect(BoostStepCalibration.derive(bins: data.bins, awake: data.awake, wakeBin: 84) == nil)
    }

    @Test("The first run applies the target, later runs move a quarter at most") func steps() {
        let current = Values(steps5: 420, steps15: 800, steps30: 1200, steps60: 1800, inactivity: 500, sleepIn: 250)
        var target = current
        target.inactivity = 100
        #expect(
            BoostStepCalibration.next(current: current, target: target, firstRun: true, hypoGuardTripped: false)
                .inactivity == 100
        )
        #expect(
            BoostStepCalibration.next(current: current, target: target, firstRun: false, hypoGuardTripped: false)
                .inactivity == 375
        )
    }

    @Test("While the hypo guard is tripped only moves that take insulin away are made") func hypoGuard() {
        let current = Values(steps5: 420, steps15: 800, steps30: 1200, steps60: 1800, inactivity: 200, sleepIn: 250)
        var target = current
        target.inactivity = 300 // more inactivity raise: more insulin
        target.steps30 = 1000 // more exercise: less insulin
        target.sleepIn = 150 // fewer lie-ins: more insulin
        let next = BoostStepCalibration.next(current: current, target: target, firstRun: true, hypoGuardTripped: true)
        #expect(next.inactivity == 200)
        #expect(next.steps30 == 1000)
        #expect(next.sleepIn == 250)
    }

    @Test("Heart rate: the median resting and a top-decile daily maximum, so one artefact does not set it") func heartRate()
        throws
    {
        let resting = [44.0, 46, 48, 47, 45, 49, 50, 46, 48, 47]
        let maxima = [120.0, 130, 125, 160, 135, 128, 140, 132, 138, 240]
        let result = try #require(BoostStepCalibration.deriveHeartRate(resting: resting, dailyMax: maxima))
        #expect(result.values == .init(resting: 47, max: 160)) // 240 is one day's artefact and is never taken
        #expect(BoostStepCalibration.deriveHeartRate(resting: Array(resting.prefix(6)), dailyMax: maxima) == nil)
        let robust = try #require(
            BoostStepCalibration
                .deriveHeartRate(resting: resting + resting, dailyMax: maxima + maxima.dropLast())
        )
        #expect(robust.values.max == 160)
    }

    @Test("Heart rate: a higher resting or max waits while the hypo guard is tripped") func heartRateGuard() {
        let current = BoostStepCalibration.HeartRate(resting: 48, max: 190)
        let next = BoostStepCalibration.nextHeartRate(
            current: current, target: .init(resting: 52, max: 170), firstRun: false, hypoGuardTripped: true
        )
        #expect(next == .init(resting: 48, max: 170))
    }
}
