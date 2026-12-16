import Foundation
import Testing

@testable import Trio

/// Trio's additions on Diabettech's Boost: motion, the night from Health's sleep, the shared
/// Adaptive Smoothing pass and the insulin-need watch.
@Suite("Boost: Trio's additions") struct BoostTrioAdditionsTests {
    private var calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Berlin")!
        return calendar
    }()

    private func at(day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 11, day: day, hour: hour, minute: minute))!
    }

    @Test("Running or cycling is exercise without steps; any movement holds the inactivity raise off") func motion() {
        let resting = ActivityResult(state: .resting, profilePercent: 100, targetBgMgdl: nil, exerciseActive: false)
        let cycling = BoostActivitySensor.withMotion(resting, motion: .cycling, activityPct: 80, inBed: false)
        #expect(cycling.state == .active && cycling.profilePercent == 80 && cycling.targetBgMgdl == 150)
        #expect(BoostActivitySensor.withMotion(resting, motion: .cycling, activityPct: 80, inBed: true) == resting)

        let inactive = ActivityResult(state: .inactive, profilePercent: 130, targetBgMgdl: nil, exerciseActive: false)
        #expect(
            BoostActivitySensor.withMotion(inactive, motion: .automotive, activityPct: 80, inBed: false)
                .profilePercent == 100
        )
        #expect(BoostActivitySensor.withMotion(inactive, motion: .stationary, activityPct: 80, inBed: false) == inactive)
    }

    @Test("Health's nights: merged across short wakes, each night's longest block, from 7 nights on") func healthNight() {
        func nights(_ count: Int) -> [(start: Date, end: Date)] {
            (1 ... count).flatMap { day in
                [(at(day: day, 23, 10), at(day: day + 1, 3, 0)), (at(day: day + 1, 3, 20), at(day: day + 1, 6, 50))]
            }
        }
        #expect(BoostActivitySensor.healthNight(nights(6), calendar: calendar) == nil)
        let night = BoostActivitySensor.healthNight(nights(8), calendar: calendar)
        #expect(night?.nights == 8)
        #expect(night.map { abs($0.startMinute - (23 * 60 + 10)) <= 1 } == true)
        #expect(night.map { abs($0.wakeMinute - (6 * 60 + 50)) <= 1 } == true)
    }

    @Test("Motion is ordered from still to most active") func motionOrder() {
        #expect(BoostMotion.running > .cycling && BoostMotion.walking > .automotive)
    }

    @Test(
        "Both smoothers give every reading a whole value of at least 39, and a 38 none",
        arguments: [false, true]
    ) func smoothing(useUKF: Bool) {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        var readings = (0 ..< 60).map { (date: start.addingTimeInterval(Double($0) * 300), glucose: Int16(100 + ($0 % 7) * 3)) }
        readings[30].glucose = 38
        let smoothed = AdaptiveGlucoseSmoothing.smoothed(
            readings,
            useUKF: useUKF,
            smoother: AdaptiveGlucoseSmoothing.smoother(state: nil)
        )
        #expect(smoothed.count == readings.count)
        #expect(smoothed[30] == nil)
        #expect(smoothed.last != nil)
        #expect(smoothed.compactMap { $0 }.allSatisfy { $0 >= 39 && $0 == $0.rounded(toPlaces: 0) })
        #expect(
            AdaptiveGlucoseSmoothing.smoothed([], useUKF: useUKF, smoother: AdaptiveGlucoseSmoothing.smoother(state: nil))
                .isEmpty
        )
    }

    @Test("Insulin need: a lasting rise is reported, a basal profile change is reported as that") func insulinNeed() {
        func days(recent: Double, basal: (Int) -> Double? = { _ in 20 }) -> [BoostInsulinNeed.Day] {
            (0 ..< 35).map { i in
                BoostInsulinNeed.Day(
                    start: at(day: 1, 0).addingTimeInterval(Double(i) * 86400),
                    tdd: i >= 30 ? recent : 40 + Double(i % 3),
                    profileBasal: basal(i)
                )
            }
        }
        #expect(BoostInsulinNeed.evaluate(days(recent: 41)).status == .within)
        let above = BoostInsulinNeed.evaluate(days(recent: 50))
        #expect(above.status == .above && (above.percent ?? 0) > 20)
        #expect(BoostInsulinNeed.evaluate(days(recent: 30)).status == .below)
        #expect(BoostInsulinNeed.evaluate(days(recent: 50, basal: { $0 >= 30 ? 25 : 20 })).status == .profileChanged)
        #expect(BoostInsulinNeed.evaluate(Array(days(recent: 50).suffix(10))).status == .fewDays)
        #expect(BoostInsulinNeed.dailyBasal([
            BasalProfileEntry(start: "00:00", minutes: 0, rate: 1),
            BasalProfileEntry(start: "12:00", minutes: 720, rate: 0.5)
        ]) == 18)
    }

    @Test("An Apple Watch heart rate every 5 min above resting keeps a still evening awake") func watchHrCadenceIsAFeed() {
        func run(_ window: Int) -> SleepState {
            let start = 1_800_000_000_000.0
            var state = SleepDetectorState(state: .awake, enteredAtMs: start)
            for cycle in 0 ..< 8 {
                let now = start + Double(cycle) * 300_000
                let hr = (0 ..< 4).map {
                    SleepHrReading(timestampMs: now - 60000 - Double($0) * 300_000, beatsPerMinute: 72, durationMs: 1000)
                }
                state = SleepStateDetector.step(SleepDetectorInputs(
                    hrReadings: hr, restingHeartRate: 49, steps15min: 0, nowMinuteOfDay: 21 * 60 + cycle * 5,
                    nightStartMinute: 22 * 60, nightEndMinute: 7 * 60, preSleepLeadMin: 60, sleepHysteresisMin: 10,
                    wakeHrHysteresisMin: 5, freshHrWindowMin: window, mlMealLikely: nil, nowMs: now, autoBySleep: true,
                    hrFeedPresent: true, stepsAvailable: true
                ), state)
            }
            return state.state
        }
        #expect(run(10) == .sleeping) // AAPS's window: two samples, so the drought rule ignores the 72 bpm
        #expect(run(BoostActivitySensor.hrFreshWindowMin) != .sleeping)
    }

    private func hr(_ minutesAgo: Double, _ bpm: Double, now: Double) -> SleepHrReading {
        SleepHrReading(timestampMs: now - minutesAgo * 60000, beatsPerMinute: bpm, durationMs: 1000)
    }

    @Test("The watch's heart rates join Health's once each") func watchHrMerged() {
        let now = 1_800_000_000_000.0
        let merged = BoostActivitySensor.mergeHr([hr(10, 60, now: now)], [hr(10, 60, now: now), hr(3, 62, now: now)])
        #expect(merged.map(\.beatsPerMinute) == [60, 62])
    }

    @Test("Heart rate up to 30 min old counts when the last 15 min hold none") func restHrWindow() {
        let now = 1_800_000_000_000.0
        #expect(
            BoostActivitySensor.restHr([hr(20, 50, now: now), hr(4, 60, now: now), hr(2, 70, now: now)], nowMs: now)
                == (65, 70)
        )
        #expect(BoostActivitySensor.restHr([hr(22, 50, now: now)], nowMs: now) == (50, 50))
        #expect(BoostActivitySensor.restHr([hr(31, 50, now: now)], nowMs: now) == (0, 0))
    }

    @Test("A data gap keeps the last state read from data for two loops, never past what data says") func gapHold() {
        let at = Date(timeIntervalSince1970: 1_800_000_000)
        let inactive = ActivityResult(state: .inactive, profilePercent: 130, targetBgMgdl: nil, exerciseActive: false)
        let gap = ActivityResult(state: .hrUnavailable, profilePercent: 100, targetBgMgdl: nil, exerciseActive: false)
        let elevated = ActivityResult(state: .hrElevated, profilePercent: 100, targetBgMgdl: nil, exerciseActive: false)
        func held(_ r: ActivityResult, after minutes: Double, raiseAllowed: Bool = true) -> ActivityResult {
            BoostActivitySensor.heldOverGap(
                r, lastKnown: (inactive, at), now: at.addingTimeInterval(minutes * 60), raiseAllowed: raiseAllowed
            )
        }
        #expect(held(gap, after: 10) == inactive)
        #expect(held(gap, after: 11) == gap)
        #expect(held(elevated, after: 5) == elevated)
        #expect(held(gap, after: 5, raiseAllowed: false) == gap)
    }

    @Test("The Apple Watch's steps dose on a locked iPhone; the pedometer stays logged only") func watchStepsDose() {
        let none: [Double?] = [nil, nil, nil, nil]
        let b = BoostActivitySensor.blendSteps(
            health: none, pedometer: [500, 500, 500, 500], watch: [0, 10, 20, 30], garmin: none, extraFeedsDose: false,
            pedometerLive: true, watchReliable: true, garminUsable: false, watchDoses: true
        )
        #expect(b.windows == [0, 10, 20, 30])
        #expect(b.available)
    }

    @Test("An activity target only raises Boost's targets") func activityTargetRaisesOnly() {
        #expect(BoostV1Determination.raisedTargets(minBg: 100, maxBg: 110, activityTarget: 150) == (150, 150))
        #expect(BoostV1Determination.raisedTargets(minBg: 100, maxBg: 110, activityTarget: 90) == (100, 110))
        #expect(BoostV1Determination.raisedTargets(minBg: 100, maxBg: 110, activityTarget: nil) == (100, 110))
    }

    @Test("Preferences from before the state editor keep their effect") func activityStatePreferences() throws {
        let old = try JSONDecoder().decode(Preferences.self, from: Data(#"{"boostActivityPct":85}"#.utf8))
        #expect(old.boostVigorousPct == 75 && !old.boostActivityTargetsEnabled && old.boostCustomActivities.isEmpty)
        var edited = old
        edited.boostVigorousPct = 60
        edited.boostCustomActivities = [CustomActivity(name: "Walking", motion: .walking)]
        #expect(try JSONDecoder().decode(Preferences.self, from: JSONEncoder().encode(edited)) == edited)
    }

    @Test("Fat and protein equivalents are no meal; a meal dated later counts as planned") func mealsForTheWorkoutTarget() {
        func entry(_ date: Date, _ carbs: Decimal, fpu: Bool = false) -> CarbsEntry {
            CarbsEntry(
                id: nil, createdAt: date, actualDate: date, carbs: carbs, fat: 0, protein: 0, note: nil, enteredBy: nil,
                isFPU: fpu, fpuID: nil
            )
        }
        let now = at(day: 4, 18)
        func context(_ carbs: [CarbsEntry]) -> BoostV1CycleContext {
            .from(pumpHistory: [], carbs: carbs, clock: now, persistState: false)
        }
        let lunch = now.addingTimeInterval(-5 * 3600), soon = now.addingTimeInterval(900)
        let quiet = context([entry(lunch, 60), entry(now, 8, fpu: true), entry(soon, 8, fpu: true)])
        #expect(quiet.lastMeal == lunch && quiet.plannedCarbs == 0)
        let planned = context([entry(lunch, 60), entry(soon, 30)])
        #expect(planned.lastMeal == soon && planned.plannedCarbs == 30)
    }
}
