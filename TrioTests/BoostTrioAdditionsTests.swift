import Foundation
import Testing

@testable import Trio

/// Trio's additions on Diabettech's Boost: motion, the night from Health's sleep, the watch's feed, the shared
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

    @Test("The phone keeps the newest watch feed") func feed() throws {
        let older = BoostWatchFeed(at: Date(timeIntervalSince1970: 1000), heartRates: [], steps15: 10, motion: .walking)
        let newer = BoostWatchFeed(at: Date(timeIntervalSince1970: 2000), heartRates: [], steps15: 20, motion: .stationary)
        #expect(BoostWatchFeed.receive(try #require(newer.payload())))
        #expect(BoostWatchFeed.receive(try #require(older.payload())))
        #expect(BoostWatchFeed.latest?.steps15 == 20)
        #expect(!BoostWatchFeed.receive(["other": 1]))
        #expect(BoostMotion.running > .cycling && BoostMotion.walking > .automotive)
    }

    @Test("Adaptive Smoothing gives every reading a whole value of at least 39") func smoothing() {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let readings = (0 ..< 60).map { (date: start.addingTimeInterval(Double($0) * 300), glucose: Int16(100 + ($0 % 7) * 3)) }
        let smoothed = AdaptiveGlucoseSmoothing.smoothed(readings, smoother: AdaptiveGlucoseSmoothing.smoother(state: nil))
        #expect(smoothed.count == readings.count)
        #expect(smoothed.compactMap { $0 }.allSatisfy { $0 >= 39 && $0 == $0.rounded(toPlaces: 0) })
        #expect(AdaptiveGlucoseSmoothing.smoothed([], smoother: AdaptiveGlucoseSmoothing.smoother(state: nil)).isEmpty)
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
}
