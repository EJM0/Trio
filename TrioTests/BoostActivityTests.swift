import Foundation
import Testing

@testable import Trio

@Suite("Boost activity and sleep, stage 3 shadow") struct BoostActivityTests {
    private var calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Berlin")!
        return calendar
    }()

    private func at(_ hour: Int, _ minute: Int = 0, day: Int = 2) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 11, day: day, hour: hour, minute: minute))!
    }

    private func heartRates(_ bpm: Double, until end: Date, minutes: Int = 30) -> [BoostActivity.HeartRate] {
        stride(from: minutes, through: 0, by: -2).map {
            BoostActivity.HeartRate(date: end.addingTimeInterval(-Double($0) * 60), bpm: bpm + Double($0 % 3))
        }
    }

    @Test("Heart rate zones follow the Karvonen reserve") func zones() {
        #expect(BoostActivity.zone(bpm: 70, hrMax: 180, hrResting: 60) == .veryLight)
        #expect(BoostActivity.zone(bpm: 110, hrMax: 180, hrResting: 60) == .moderate)
        #expect(BoostActivity.zone(bpm: 150, hrMax: 180, hrResting: 60) == .hard)
        let now = at(12)
        let vigorous = BoostActivity.classifyHeartRate(
            heartRates(130, until: now), now: now, windowMinutes: 15, hrMax: 180, hrResting: 60, steps15: 400,
            stressDetection: false
        )
        #expect(vigorous.exerciseState == .vigorousAerobic && vigorous.confidence == .high)
        let stuck = (0 ..< 6).map { BoostActivity.HeartRate(date: now.addingTimeInterval(-Double($0) * 60), bpm: 72) }
        #expect(BoostActivity.classifyHeartRate(
            stuck, now: now, windowMinutes: 15, hrMax: 180, hrResting: 60, steps15: 0, stressDetection: false
        ).zone == .none)
    }

    @Test("The night window wraps past midnight") func nightWindow() {
        #expect(BoostActivity.minuteInWrappedRange(23 * 60, start: 22 * 60, end: 7 * 60))
        #expect(BoostActivity.minuteInWrappedRange(6 * 60, start: 22 * 60, end: 7 * 60))
        #expect(!BoostActivity.minuteInWrappedRange(7 * 60, start: 22 * 60, end: 7 * 60))
        #expect(!BoostActivity.minuteInWrappedRange(5, start: 5, end: 5))
    }

    /// Runs the detector every five minutes from `start` to `end`.
    private func night(
        from start: Date,
        to end: Date,
        memory: BoostActivity.SleepMemory = .init(),
        heartRate: Double?,
        steps15: (Date) -> Int = { _ in 0 },
        stepsToday: (Date) -> Int = { _ in 4000 }
    ) -> (memory: BoostActivity.SleepMemory, wakes: [String]) {
        var memory = memory
        var wakes: [String] = []
        var now = start
        while now <= end {
            let parts = calendar.dateComponents([.hour, .minute], from: now)
            let result = BoostActivity.evaluateSleep(memory, BoostActivity.SleepInputs(
                now: now,
                minuteOfDay: parts.hour! * 60 + parts.minute!,
                heartRates: heartRate.map { heartRates($0, until: now) } ?? [],
                hrResting: 60,
                steps15: steps15(now),
                mealLikely: 0.05,
                nightStartMinute: 22 * 60,
                nightEndMinute: 7 * 60,
                stepsToday: stepsToday(now),
                stepsTodayPhone: nil,
                heartRateFeed: heartRate != nil
            ))
            memory = result.memory
            if let reason = result.wakeReason { wakes.append(reason) }
            now = now.addingTimeInterval(300)
        }
        return (memory, wakes)
    }

    @Test("Low heart rate and no steps in the evening is sleep after the hysteresis") func fallsAsleep() {
        let evening = night(from: at(21, 0), to: at(21, 5), heartRate: 64)
        #expect(evening.memory.state == .preSleep)
        let asleep = night(from: at(21, 0), to: at(22, 0), heartRate: 64)
        #expect(asleep.memory.state == .sleeping)
        // a high heart rate keeps it awake (pre-sleep until the window)
        #expect(night(from: at(21, 0), to: at(23, 0), heartRate: 95).memory.state == .preSleep)
    }

    @Test("Without heart rate the detector sleeps on time and stillness") func noHeartRate() {
        let result = night(from: at(21, 0), to: at(23, 0), heartRate: nil)
        #expect(result.memory.state == .sleeping)
    }

    @Test("Steps in the morning wake it; the lie-in end is a boundary exit") func wakes() {
        let asleep = night(from: at(21, 0), to: at(23, 0), heartRate: nil).memory
        // up at 06:40 and walking
        let walked = night(
            from: at(6, 0, day: 3), to: at(7, 30, day: 3), memory: asleep, heartRate: nil,
            steps15: { $0 >= at(6, 40, day: 3) ? 300 : 0 },
            stepsToday: { now in
                now >= at(6, 40, day: 3) ? 4000 + Int(now.timeIntervalSince(at(6, 40, day: 3)) / 60) * 40 : 4000 }
        )
        #expect(walked.memory.state == .awake)
        #expect(walked.wakes.first == "steps")

        let stayedIn = night(from: at(6, 0, day: 3), to: at(9, 5, day: 3), memory: asleep, heartRate: nil)
        #expect(stayedIn.wakes == ["boundary"])
    }

    private func shadow(
        _ readings: BoostActivity.Readings,
        at now: Date,
        settings: BoostActivity.Settings = .init(),
        memory: BoostActivity.Memory = .init()
    ) -> BoostActivity.Shadow {
        var memory = memory
        return BoostActivity.evaluate(
            readings: readings, memory: &memory, settings: settings, mealLikely: 0.05, tempTargetSet: false,
            profilePercent: 100, now: now, calendar: calendar
        )
    }

    @Test("Steps drive the activity state, the night window holds INACTIVE off") func activity() {
        let walking = shadow(.init(steps5: 300, steps15: 900, steps30: 1000, steps60: 1500, stepsTodayPhone: 5000), at: at(15))
        #expect(walking.classification == .init(state: "ACTIVE", profilePercent: 80, target: 150))
        #expect(walking.exerciseActive)

        let still = BoostActivity.Readings(steps5: 0, steps15: 10, steps30: 40, steps60: 120, stepsTodayPhone: 5000)
        #expect(shadow(still, at: at(15)).classification == .init(state: "INACTIVE", profilePercent: 130, target: nil))
        let night = shadow(still, at: at(23))
        #expect(night.classification.state == "normal" && night.classification.profilePercent == 100 && !night.gateOpen)

        #expect(shadow(.init(), at: at(15)).classification.state == "steps-unknown")

        // with heart rate on, no usable heart rate withholds the raise
        var withHeartRate = BoostActivity.Settings()
        withHeartRate.useHeartRate = true
        #expect(shadow(still, at: at(15), settings: withHeartRate).classification.state == "HR_UNAVAILABLE")
    }

    @Test("The more active of phone and watch wins; a stale watch doesn't count") func phoneAndWatch() {
        let now = at(15)
        var phone = BoostActivity.Readings(
            steps5: 0,
            steps15: 10,
            steps30: 20,
            steps60: 100,
            stepsTodayPhone: 3000,
            motion: .stationary
        )
        let watch = BoostActivity.WatchSensors(
            at: now.addingTimeInterval(-120),
            heartRates: [BoostActivity.HeartRate(date: now.addingTimeInterval(-180), bpm: 120)],
            steps5: 500, steps15: 900, steps30: 1000, steps60: 1300, stepsToday: 6000, motion: .walking
        )
        var stale = phone
        stale.merge(BoostActivity.WatchSensors(at: now.addingTimeInterval(-11 * 60), heartRates: [], motion: .running), now: now)
        #expect(stale.motion == .stationary && !stale.fromWatch)

        phone.merge(watch, now: now)
        #expect(phone.steps15 == 900 && phone.motion == .walking && phone.heartRates.count == 1 && phone.heartRateFeed)
        #expect(phone.stepsFeed == "phone+health+watch")
        #expect(shadow(phone, at: now).classification.state == "ACTIVE")
    }

    @Test("Cycling counts as exercise without steps; any movement holds the inactivity raise off") func motion() {
        let still = BoostActivity.Readings(steps5: 0, steps15: 10, steps30: 20, steps60: 100, stepsTodayPhone: 3000)
        var cycling = still
        cycling.motion = .cycling
        #expect(shadow(cycling, at: at(15)).classification.state == "ACTIVE")
        var driving = still
        driving.motion = .automotive
        #expect(shadow(driving, at: at(15)).classification.state == "normal")
        var stationary = still
        stationary.motion = .stationary
        #expect(shadow(stationary, at: at(15)).classification.state == "INACTIVE")
    }
}
