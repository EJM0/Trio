import CoreMotion
import Foundation
import HealthKit
import WatchConnectivity

/// Boost on the watch: its own heart rate, steps and motion, read at every CGM reading (the watch holds the sensor, so
/// it wakes for each one) and sent to the phone, which counts the more active of the two. Health is readable here
/// while the watch is worn and unlocked; the phone can't read it while locked.
actor WatchBoostSensors {
    static let shared = WatchBoostSensors()

    private let health = HKHealthStore()
    private let pedometer = CMPedometer()
    private let motionManager = CMMotionActivityManager()
    private static let heartRateType = HKQuantityType(.heartRate)

    /// Asks for Health (heart rate) and Motion & Fitness once; the prompts show only while the app is in front.
    func requestAuthorization() async {
        if HKHealthStore.isHealthDataAvailable(),
           health.authorizationStatus(for: Self.heartRateType) == .notDetermined
        {
            try? await health.requestAuthorization(toShare: [], read: [Self.heartRateType])
        }
        if CMPedometer.isStepCountingAvailable(), CMPedometer.authorizationStatus() == .notDetermined {
            _ = await steps(from: Date().addingTimeInterval(-60), to: Date())
        }
    }

    func readings(now: Date) async -> BoostActivity.WatchSensors {
        let starts = [5.0, 15, 30, 60].map { now.addingTimeInterval(-$0 * 60) } + [Calendar.current.startOfDay(for: now)]
        async let s5 = steps(from: starts[0], to: now)
        async let s15 = steps(from: starts[1], to: now)
        async let s30 = steps(from: starts[2], to: now)
        async let s60 = steps(from: starts[3], to: now)
        async let today = steps(from: starts[4], to: now)
        async let rates = heartRates(from: starts[2], to: now)
        async let moving = motion(now: now)
        return await BoostActivity.WatchSensors(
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

    /// At each CGM reading: live when the phone is reachable, else as the newest application context, which replaces
    /// any older one still waiting.
    func send(now: Date) async {
        let sensors = await readings(now: now)
        guard let data = try? JSONEncoder().encode(sensors) else { return }
        let payload: [String: Any] = [BoostActivity.WatchSensors.messageKey: data]
        let session = WCSession.default
        guard session.activationState == .activated else { return }
        if session.isReachable {
            session.sendMessage(payload, replyHandler: nil) { _ in try? session.updateApplicationContext(payload) }
        } else {
            try? session.updateApplicationContext(payload)
        }
        WatchLogger.shared.debug(
            .data,
            "Boost sensors: \(sensors.heartRates.count) heart rates, steps 15 min \(sensors.steps15.map(String.init) ?? "-"), motion \(sensors.motion.map { "\($0)" } ?? "-")"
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
    private func heartRates(from start: Date, to end: Date) async -> [BoostActivity.HeartRate] {
        guard HKHealthStore.isHealthDataAvailable() else { return [] }
        let query = HKSampleQueryDescriptor(
            predicates: [.quantitySample(
                type: Self.heartRateType,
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
            return BoostActivity.HeartRate(date: last.endDate, bpm: mean)
        }
    }

    /// The current activity and anything more active that began in the last 10 minutes.
    private func motion(now: Date) async -> BoostActivity.Motion? {
        guard CMMotionActivityManager.isActivityAvailable(), CMMotionActivityManager.authorizationStatus() != .denied else {
            return nil
        }
        return await withCheckedContinuation { continuation in
            motionManager.queryActivityStarting(from: now.addingTimeInterval(-60 * 60), to: now, to: .main) { activities, _ in
                continuation.resume(returning: Self.motion(activities ?? [], now: now))
            }
        }
    }

    static func motion(_ activities: [CMMotionActivity], now: Date) -> BoostActivity.Motion? {
        let confident = activities.filter { $0.confidence != .low }
        let recent = confident.filter { now.timeIntervalSince($0.startDate) <= 10 * 60 }
        return ([confident.last].compactMap { $0 } + recent).map(BoostActivity.Motion.init).max()
    }
}

extension BoostActivity.Motion {
    init(_ activity: CMMotionActivity) {
        self = activity.running ? .running : activity.cycling ? .cycling : activity.walking ? .walking
            : activity.automotive ? .automotive : activity.stationary ? .stationary : .unknown
    }
}
