import CoreMotion
import Foundation
import HealthKit
import WatchConnectivity

/// Boost on the watch. At every CGM reading (the watch holds the sensor, so it wakes for each one) it sends its own heart
/// rate, steps and motion to the phone, whose activity sensing counts the more active of the two. During a loan it runs
/// Boost's activity and sleep sensing itself, for the watch's loop.
actor WatchBoostSensors {
    static let shared = WatchBoostSensors()

    private let health = HKHealthStore()
    private let pedometer = CMPedometer()
    private let motionManager = CMMotionActivityManager()
    private lazy var sensor = BoostActivitySensor(healthStore: health)
    private var askedAuthorization = false

    /// Health and Motion & Fitness, asked once Boost is on; the prompts show only while the app is in front.
    func requestAuthorization() async {
        guard !askedAuthorization else { return }
        askedAuthorization = true
        _ = await sensor.requestAuthorization()
        if CMPedometer.isStepCountingAvailable(), CMPedometer.authorizationStatus() == .notDetermined {
            _ = await steps(from: Date().addingTimeInterval(-60), to: Date())
        }
    }

    /// Activity and sleep for the watch loop's next determination, from the watch's own Health store.
    func refreshForLoop(preferences: Preferences) async {
        await sensor.refresh(preferences: preferences, stepHistoryDays: 0)
    }

    func feed(now: Date) async -> BoostWatchFeed {
        let starts = [5.0, 15, 30, 60].map { now.addingTimeInterval(-$0 * 60) } + [Calendar.current.startOfDay(for: now)]
        async let s5 = steps(from: starts[0], to: now)
        async let s15 = steps(from: starts[1], to: now)
        async let s30 = steps(from: starts[2], to: now)
        async let s60 = steps(from: starts[3], to: now)
        async let today = steps(from: starts[4], to: now)
        async let rates = heartRates(from: starts[2], to: now)
        async let moving = motion(now: now)
        return await BoostWatchFeed(
            at: now,
            heartRates: rates,
            steps5: s5,
            steps15: s15,
            steps30: s30,
            steps60: s60,
            stepsToday: today,
            motion: moving
        )
    }

    /// Live when the phone is reachable, else as the newest application context, which replaces an older one waiting.
    func send(now: Date) async {
        let session = WCSession.default
        guard UserDefaults.standard.bool(forKey: WatchMessageKeys.boostSensing), session.activationState == .activated
        else { return }
        let feed = await feed(now: now)
        guard let payload = feed.payload() else { return }
        if session.isReachable {
            session.sendMessage(payload, replyHandler: nil) { _ in try? session.updateApplicationContext(payload) }
        } else {
            try? session.updateApplicationContext(payload)
        }
        WatchLogger.shared.debug(
            .data,
            "Boost feed: \(feed.heartRates.count) heart rates, steps 15 min \(feed.steps15.map(String.init) ?? "-"), motion \(feed.motion.map { "\($0)" } ?? "-")"
        )
    }

    private func steps(from start: Date, to end: Date) async -> Int? {
        guard CMPedometer.isStepCountingAvailable(), CMPedometer.authorizationStatus() != .denied else { return nil }
        return await withCheckedContinuation { continuation in
            pedometer.queryPedometerData(from: start, to: end) { data, _ in
                continuation.resume(returning: data?.numberOfSteps.intValue)
            }
        }
    }

    /// One value a minute (the minute's mean), so a workout's samples every few seconds stay a small message.
    private func heartRates(from start: Date, to end: Date) async -> [SleepHrReading] {
        guard HKHealthStore.isHealthDataAvailable() else { return [] }
        let query = HKSampleQueryDescriptor(
            predicates: [.quantitySample(
                type: HKQuantityType(.heartRate),
                predicate: HKQuery.predicateForSamples(withStart: start, end: end)
            )],
            sortDescriptors: [SortDescriptor(\.endDate)]
        )
        guard let samples = try? await query.result(for: health) else { return [] }
        let perMinute = HKUnit.count().unitDivided(by: .minute())
        let byMinute = Dictionary(grouping: samples) { Int($0.endDate.timeIntervalSince1970 / 60) }
        return byMinute.keys.sorted().compactMap { minute in
            guard let group = byMinute[minute], let last = group.last else { return nil }
            let mean = group.map { $0.quantity.doubleValue(for: perMinute) }.reduce(0, +) / Double(group.count)
            return SleepHrReading(
                timestampMs: last.endDate.timeIntervalSince1970 * 1000,
                beatsPerMinute: mean,
                durationMs: 60000,
                isValid: true
            )
        }
    }

    private func motion(now: Date) async -> BoostMotion? {
        guard CMMotionActivityManager.isActivityAvailable(), CMMotionActivityManager.authorizationStatus() != .denied else {
            return nil
        }
        return await withCheckedContinuation { continuation in
            motionManager.queryActivityStarting(from: now.addingTimeInterval(-60 * 60), to: now, to: .main) { activities, _ in
                continuation.resume(returning: BoostMotion.latest(activities ?? [], now: now))
            }
        }
    }
}
