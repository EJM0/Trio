import Foundation
import HealthKit
import Swinject

/// Reads step + heart-rate activity from HealthKit and publishes a `BoostActivitySnapshot`
/// for the Boost V5 engine's context (exercise / post-exercise / asleep). Observer queries
/// (with background delivery) refresh on new data; an initial refresh runs at launch. Inert
/// until the user grants Health read access (queries silently return nothing).
///
/// Each refresh runs the ported sensing modules: ActivityClassifier (step buckets + HR),
/// SleepStateDetector, and PostExerciseRecovery — advancing the latter two machines from the
/// previous snapshot's persisted state. Thresholds/windows use AAPS defaults until the Boost
/// settings tree lands. Sleep + post-exercise are enabled here (they steer V5 conservatively:
/// no fast-carb overnight, reduced budget post-exercise); both become user settings later.
protocol BoostActivityMonitor {
    func refresh() async
    func requestAuthorization()
}

/// The phone's monitor: `BoostActivitySensor` on the app's Health store and preferences, with the watch's readings.
final class BaseBoostActivityMonitor: BoostActivityMonitor, Injectable {
    @Injected() private var healthKitStore: HKHealthStore!
    @Injected() private var storage: FileStorage!

    private lazy var sensor = BoostActivitySensor(healthStore: healthKitStore)

    init(resolver: Resolver) {
        injectServices(resolver)
        guard HKHealthStore.isHealthDataAvailable() else { return }
        sensor.startObserving { [weak self] in await self?.refresh() }
        Task { await refresh() }
        debug(.healthKit, "BoostActivityMonitor did create")
    }

    func requestAuthorization() {
        Task {
            if await sensor.requestAuthorization() { await refresh() }
        }
    }

    func refresh() async {
        let preferences = storage.retrieve(OpenAPS.Settings.preferences, as: Preferences.self) ?? Preferences()
        await sensor.refresh(preferences: preferences, watch: BoostWatchFeed.latest)
    }
}
