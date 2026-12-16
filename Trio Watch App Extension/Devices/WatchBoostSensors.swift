import Foundation
import HealthKit

/// Boost during a loan: the watch runs Boost's activity and sleep sensing itself, from its own Health store and motion,
/// for its own loop. Heart rate and steps for the phone are `WatchActivityMonitor`'s.
actor WatchBoostSensors {
    static let shared = WatchBoostSensors()

    private let health = HKHealthStore()
    private lazy var sensor = BoostActivitySensor(healthStore: health)
    private var askedAuthorization = false

    /// Health (steps, heart rate, resting heart rate, sleep), asked once; the prompt shows only while the app is in front.
    func requestAuthorization() async {
        guard !askedAuthorization else { return }
        askedAuthorization = true
        _ = await sensor.requestAuthorization()
    }

    /// Activity and sleep for the watch loop's next determination. Returns the recovery temp target to start.
    func refreshForLoop(preferences: Preferences, targets: BoostTargets) async -> BoostRecoveryTarget? {
        await sensor.refresh(preferences: preferences, stepHistoryDays: 0, targets: { targets })
    }
}
