import CoreMotion
import Foundation
import HealthKit

/// Steps and heart rate for Boost's activity shadow, read on the phone each loop. Steps are the larger of the phone's
/// pedometer and Health (which has the watch's), as Boost takes the larger of phone and watch. Health can't be read
/// while the phone is locked, so heart rate is often missing; Boost then classifies from steps and the sleep
/// detector falls back to its no-heart-rate rules.
actor BoostSensors {
    static let shared = BoostSensors()

    private let pedometer = CMPedometer()
    private let motionManager = CMMotionActivityManager()
    private let health = HKHealthStore()
    /// The watch's last heart rate, steps and motion; it sends them with every CGM reading it receives.
    private var watch: BoostActivity.WatchSensors?

    func receive(_ sensors: BoostActivity.WatchSensors) {
        if sensors.at > (watch?.at ?? .distantPast) { watch = sensors }
    }
    private var heartRateFeed: (checkedAt: Date, present: Bool)?

    private static let stepType = HKQuantityType(.stepCount)
    private static let heartRateType = HKQuantityType(.heartRate)
    private static let sleepType = HKCategoryType(.sleepAnalysis)
    /// The night learned from Health, refreshed by the first loop each day that can read Health (an unlocked phone).
    private var healthNight: (day: Date, night: BoostAdaptive.HealthNight?)?

    /// Asks for Motion & Fitness and for reading steps and heart rate from Health. The prompts show only while the
    /// app is in front, so the Boost page calls this when activity is switched on.
    func requestAuthorization() async {
        if CMPedometer.isStepCountingAvailable() {
            _ = await phoneSteps(from: Date().addingTimeInterval(-60), to: Date())
        }
        if HKHealthStore.isHealthDataAvailable() {
            do {
                try await health.requestAuthorization(toShare: [], read: [Self.stepType, Self.heartRateType, Self.sleepType])
            } catch {
                warning(.healthKit, "Boost: Health read access not granted", error: error)
            }
        }
    }

    func readings(now: Date) async -> BoostActivity.Readings {
        let starts = [5.0, 15, 30, 60].map { now.addingTimeInterval(-$0 * 60) } + [Calendar.current.startOfDay(for: now)]
        async let phone = (
            phoneSteps(from: starts[0], to: now), phoneSteps(from: starts[1], to: now),
            phoneSteps(from: starts[2], to: now), phoneSteps(from: starts[3], to: now),
            phoneSteps(from: starts[4], to: now)
        )
        async let healthSteps = (
            healthSteps(from: starts[0], to: now), healthSteps(from: starts[1], to: now),
            healthSteps(from: starts[2], to: now), healthSteps(from: starts[3], to: now),
            healthSteps(from: starts[4], to: now)
        )
        async let heartRates = heartRates(from: starts[2], to: now)
        async let motion = motion(now: now)
        let (p, h, rates, moving) = await (phone, healthSteps, heartRates, motion)

        func larger(_ a: Int?, _ b: Int?) -> Int? { [a, b].compactMap { $0 }.max() }
        var readings = BoostActivity.Readings(
            steps5: larger(p.0, h.0),
            steps15: larger(p.1, h.1),
            steps30: larger(p.2, h.2),
            steps60: larger(p.3, h.3),
            stepsTodayPhone: p.4,
            stepsTodayHealth: h.4,
            heartRates: rates ?? [],
            heartRateFeed: await hasHeartRateFeed(now: now, recent: rates ?? []),
            motion: moving
        )
        // the more active of phone and watch wins
        readings.merge(watch, now: now)
        readings.healthNight = await learnedNight(now: now)
        return readings
    }

    /// The phone's current activity and anything more active that began in the last 10 minutes; readable while locked.
    private func motion(now: Date) async -> BoostActivity.Motion? {
        guard CMMotionActivityManager.isActivityAvailable(), CMMotionActivityManager.authorizationStatus() != .denied else {
            return nil
        }
        return await withCheckedContinuation { continuation in
            motionManager.queryActivityStarting(from: now.addingTimeInterval(-60 * 60), to: now, to: .main) { activities, _ in
                let confident = (activities ?? []).filter { $0.confidence != .low }
                let recent = confident.filter { now.timeIntervalSince($0.startDate) <= 10 * 60 }
                continuation.resume(returning: ([confident.last].compactMap { $0 } + recent).map(BoostActivity.Motion.init).max())
            }
        }
    }

    private func phoneSteps(from start: Date, to end: Date) async -> Int? {
        guard CMPedometer.isStepCountingAvailable(), CMPedometer.authorizationStatus() != .denied else { return nil }
        return await withCheckedContinuation { continuation in
            pedometer.queryPedometerData(from: start, to: end) { data, _ in
                continuation.resume(returning: data?.numberOfSteps.intValue)
            }
        }
    }

    /// Nil when Health can't be read (locked phone, no access).
    private func healthSteps(from start: Date, to end: Date) async -> Int? {
        guard HKHealthStore.isHealthDataAvailable() else { return nil }
        let query = HKStatisticsQueryDescriptor(
            predicate: .quantitySample(
                type: Self.stepType,
                predicate: HKQuery.predicateForSamples(withStart: start, end: end)
            ),
            options: .cumulativeSum
        )
        do {
            let statistics = try await query.result(for: health)
            return Int(statistics?.sumQuantity()?.doubleValue(for: .count()) ?? 0)
        } catch {
            return nil
        }
    }

    private func heartRates(from start: Date, to end: Date, limit: Int? = nil) async -> [BoostActivity.HeartRate]? {
        guard HKHealthStore.isHealthDataAvailable() else { return nil }
        let query = HKSampleQueryDescriptor(
            predicates: [.quantitySample(
                type: Self.heartRateType,
                predicate: HKQuery.predicateForSamples(withStart: start, end: end)
            )],
            sortDescriptors: [SortDescriptor(\.endDate)],
            limit: limit
        )
        let perMinute = HKUnit.count().unitDivided(by: .minute())
        return try? await query.result(for: health).map {
            BoostActivity.HeartRate(date: $0.endDate, bpm: $0.quantity.doubleValue(for: perMinute))
        }
    }

    private var dailySteps: (day: Date, totals: [Date: Int])?

    /// The last 28 complete days' step totals from Health, read once a day; empty when Health can't be read.
    func dailyStepTotals(now: Date) async -> [Date: Int] {
        let today = Calendar.current.startOfDay(for: now)
        if let cached = dailySteps, cached.day == today, !cached.totals.isEmpty { return cached.totals }
        guard HKHealthStore.isHealthDataAvailable(),
              let start = Calendar.current.date(byAdding: .day, value: -28, to: today)
        else {
            return [:]
        }
        let query = HKStatisticsCollectionQueryDescriptor(
            predicate: .quantitySample(type: Self.stepType, predicate: HKQuery.predicateForSamples(withStart: start, end: today)),
            options: .cumulativeSum,
            anchorDate: today,
            intervalComponents: DateComponents(day: 1)
        )
        guard let collection = try? await query.result(for: health) else { return [:] }
        var totals: [Date: Int] = [:]
        collection.enumerateStatistics(from: start, to: today) { statistics, _ in
            if let sum = statistics.sumQuantity() { totals[statistics.startDate] = Int(sum.doubleValue(for: .count())) }
        }
        dailySteps = (today, totals)
        return totals
    }

    /// The watch's last 28 nights of sleep: read again each day once Health is readable, kept until then.
    private func learnedNight(now: Date) async -> BoostAdaptive.HealthNight? {
        let today = Calendar.current.startOfDay(for: now)
        if let cached = healthNight, cached.day == today { return cached.night }
        guard HKHealthStore.isHealthDataAvailable() else { return nil }
        let asleep: Set<Int> = [
            HKCategoryValueSleepAnalysis.asleepUnspecified.rawValue, HKCategoryValueSleepAnalysis.asleepCore.rawValue,
            HKCategoryValueSleepAnalysis.asleepDeep.rawValue, HKCategoryValueSleepAnalysis.asleepREM.rawValue
        ]
        let query = HKSampleQueryDescriptor(
            predicates: [.categorySample(
                type: Self.sleepType,
                predicate: HKQuery.predicateForSamples(withStart: today.addingTimeInterval(-28 * 24 * 3600), end: now)
            )],
            sortDescriptors: [SortDescriptor(\.startDate)]
        )
        // locked: keep yesterday's and try again next loop
        guard let samples = try? await query.result(for: health) else { return healthNight?.night }
        let night = BoostAdaptive.healthNight(samples.filter { asleep.contains($0.value) }.map { ($0.startDate, $0.endDate) })
        healthNight = (today, night)
        return night
    }

    /// Any heart rate in the last day; looked up at most every 30 minutes.
    private func hasHeartRateFeed(now: Date, recent: [BoostActivity.HeartRate]) async -> Bool {
        if !recent.isEmpty { return true }
        if let feed = heartRateFeed, now.timeIntervalSince(feed.checkedAt) < 30 * 60 { return feed.present }
        let present = await heartRates(from: now.addingTimeInterval(-24 * 60 * 60), to: now, limit: 1)?.isEmpty == false
        heartRateFeed = (now, present)
        return present
    }
}

extension BoostActivity.Motion {
    init(_ activity: CMMotionActivity) {
        self = activity.running ? .running : activity.cycling ? .cycling : activity.walking ? .walking
            : activity.automotive ? .automotive : activity.stationary ? .stationary : .unknown
    }
}
