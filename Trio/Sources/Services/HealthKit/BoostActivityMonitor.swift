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

/// The phone's monitor: `BoostActivitySensor` on the app's Health store and preferences, with the phone's extra step
/// and heart-rate sources (the iPhone pedometer, the Apple Watch's own data, the Boost Garmin face).
final class BaseBoostActivityMonitor: BoostActivityMonitor, Injectable {
    @Injected() private var healthKitStore: HKHealthStore!
    @Injected() private var storage: FileStorage!
    @Injected() private var watchActivityStorage: WatchActivityStorage! // swiftlint:disable:this implicitly_unwrapped_optional - Swinject @Injected, as every injected property here

    /// Watch steps whose newest minute is older than this are unavailable, as a locked iPhone is for
    /// Health. The G7 sensor wakes the watch about every 5 minutes and the newest complete minute is up
    /// to 1 minute old then, so this allows one missed wake.
    static let watchMaxStepAge: TimeInterval = 10 * 60
    /// How long the watch keeps the sleep detector's watch series and counts for the lie-in after its
    /// newest minute (AAPS WearStepSource.RESOLVE_GRACE_MS and StepFeed.availableForLieIn).
    static let watchResolveGrace: TimeInterval = 30 * 60

    private lazy var sensor = BoostActivitySensor(healthStore: healthKitStore)

    init(resolver: Resolver) {
        injectServices(resolver)
        guard HKHealthStore.isHealthDataAvailable() else { return }
        sensor.startObserving { [weak self] in await self?.refresh() }
        Task { await refresh() }
        debug(.healthKit, "BoostActivityMonitor did create")
    }

    func requestAuthorization() {
        // Asks for Motion & Fitness while the app is in front, where the prompt can show.
        Task { _ = await PhonePedometerFeed.shared.read() }
        Task {
            if await sensor.requestAuthorization() { await refresh() }
        }
    }

    func refresh() async {
        let preferences = storage.retrieve(OpenAPS.Settings.preferences, as: Preferences.self) ?? Preferences()
        await sensor.refresh(preferences: preferences, feeds: await stepFeeds(now: Date()))
    }

    /// The three extra sources as Diabettech reads them.
    private func stepFeeds(now: Date) async -> BoostStepFeeds {
        let nowMs = now.timeIntervalSince1970 * 1000.0
        let pedometer = await PhonePedometerFeed.shared.read(now: now)
        // Watch windows end at its newest minute, since the minutes since the last wake are still on the
        // watch and would read as 0; a window with a missing minute or an old newest minute is nil.
        let watch: [Int?] = [5, 15, 30, 60].map {
            watchActivityStorage.stepCount(minutesEndingAtNewest: $0, now: now, maxAge: Self.watchMaxStepAge)
        }
        // Counted from the motion chip, the watch's steps are current; from its Health store (Motion &
        // Fitness off there) or an unknown source, the newest minutes can read low. They then still detect
        // activity but do not make the steps available, so a low count never raises insulin for inactivity.
        // Worn as well: a watch on its charger still wakes for the sensor and counts 0 steps.
        let watchWorn = watchActivityStorage.heartRates(since: now.addingTimeInterval(-12 * 60)).contains { $0.date <= now }
        let watchReliable = !watch.contains(nil) && watchWorn && watchActivityStorage.latestStatus()?.stepSource == "motion"
        let watchHr = watchActivityStorage.heartRates(since: now.addingTimeInterval(-16 * 60))
        // The Boost Garmin face, which wakes every 5 minutes whatever the iPhone does. Its steps count once
        // it is live, worn and has covered the whole hour (GarminActivityStore).
        let garmin = GarminActivityStore.shared
        let garminWindows: [Double?] = [5, 15, 30, 60].map { garmin.steps(lastMinutes: $0, nowMs: nowMs) }
        let garminHr = garmin.heartRate(sinceMs: nowMs - 16 * 60000, nowMs: nowMs)
        let resting = watchActivityStorage.latestRestingHeartRate()
        return BoostStepFeeds(
            pedometerWindows: pedometer.windows,
            pedometerLive: pedometer.live,
            pedometerToday: pedometer.today,
            pedometerRecentlyRead: PhonePedometerFeed.shared.lastLiveAt.map { now.timeIntervalSince($0) <= 30 * 60 } ?? false,
            watchWindows: watch,
            watchReliable: watchReliable,
            watchHeartRates: watchHr.map { ($0.date, $0.bpm) },
            watchResting: resting.map { ($0.date, $0.bpm) },
            watchToday: watchActivityStorage.stepsToday(now: now, maxAge: Self.watchResolveGrace),
            garminWindows: garminWindows,
            garminUsable: !garminWindows.contains(nil),
            garminHeartRates: garminHr.map { ($0.endMs, $0.value) },
            garminToday: garmin.dayTotal(nowMs: nowMs, maxAgeMs: Self.watchResolveGrace * 1000),
            note: "pedometer=\(PhonePedometerFeed.authorization),\(pedometer.live ? "read" : "failed")"
                + (pedometer.error.map { ",err=\($0)" } ?? "")
                + " p60=\(pedometer.windows[3].map(String.init) ?? "-") w60=\(watch[3].map(String.init) ?? "-")"
                + (watchReliable ? "" : "(activityOnly)")
                + " whr=\(watchHr.count) g60=\(garminWindows[3].map { String(Int($0)) } ?? "-") ghr=\(garminHr.count)"
        )
    }
}
