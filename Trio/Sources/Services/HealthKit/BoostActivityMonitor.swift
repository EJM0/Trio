import Foundation
import HealthKit
import Swinject

/// Reads step + heart-rate activity from HealthKit and publishes a `BoostActivitySnapshot`
/// for the Boost V5 engine's context (exercise / post-exercise / asleep). The loop refreshes it
/// once per cycle, as AAPS runs its detector on each loop, and an initial refresh runs at launch.
/// Inert until the user grants Health read access (queries silently return nothing).
///
/// Until 17 December 2026 HealthKit observer queries on steps and heart rate also called `refresh`.
/// In a tester's log of 16 December they called it 3,273 times in two minutes while the iPhone was
/// locked, and a loop waiting behind queued refreshes took 255 s (REVIEW.md).
///
/// Each refresh runs the ported sensing modules: ActivityClassifier (step buckets + HR),
/// SleepStateDetector, and PostExerciseRecovery — advancing the latter two machines from the
/// previous snapshot's persisted state. Thresholds/windows use AAPS defaults until the Boost
/// settings tree lands. Sleep + post-exercise are enabled here (they steer V5 conservatively:
/// no fast-carb overnight, reduced budget post-exercise); both become user settings later.
protocol BoostActivityMonitor {
    /// Returns when the snapshot is written. A caller that must not wait bounds it with `answer(within:else:_:)`.
    func refresh() async
    func requestAuthorization()
}

/// The phone's monitor: `BoostActivitySensor` on the app's Health store and preferences, with the phone's extra step
/// and heart-rate sources (the iPhone pedometer, the Apple Watch's own data, the Boost Garmin face).
final class BaseBoostActivityMonitor: BoostActivityMonitor, Injectable {
    @Injected() private var healthKitStore: HKHealthStore!
    @Injected() private var storage: FileStorage!
    @Injected() private var settingsManager: SettingsManager!
    @Injected() private var watchActivityStorage: WatchActivityStorage! // swiftlint:disable:this implicitly_unwrapped_optional - Swinject @Injected, as every injected property here
    @Injected() private var tempTargetsStorage: TempTargetsStorage! // swiftlint:disable:this implicitly_unwrapped_optional - Swinject @Injected, as every injected property here
    @Injected() private var overrideStorage: OverrideStorage! // swiftlint:disable:this implicitly_unwrapped_optional - Swinject @Injected, as every injected property here
    @Injected() private var watchLoanGate: WatchLoanGate!

    /// Watch steps whose newest minute is older than this are unavailable, as a locked iPhone is for
    /// Health. The G7 sensor wakes the watch about every 5 minutes and the newest complete minute is up
    /// to 1 minute old then, so this allows one missed wake.
    static let watchMaxStepAge: TimeInterval = 10 * 60
    /// How long the watch keeps the sleep detector's watch series and counts for the lie-in after its
    /// newest minute (AAPS WearStepSource.RESOLVE_GRACE_MS and StepFeed.availableForLieIn).
    static let watchResolveGrace: TimeInterval = 30 * 60

    private lazy var sensor = BoostActivitySensor(healthStore: healthKitStore)
    private let calibrationLock = NSLock()
    private var calibrating = false

    init(resolver: Resolver) {
        injectServices(resolver)
        guard HKHealthStore.isHealthDataAvailable() else { return }
        sensor.stopBackgroundDelivery()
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
        var preferences = storage.retrieve(OpenAPS.Settings.preferences, as: Preferences.self) ?? Preferences()
        let now = Date()
        let stepsDue = preferences.boostHealthStepThresholds && BoostStepCalibration.isDue(now: now)
        let heartRateDue = preferences.boostHealthHeartRate && BoostStepCalibration.isHeartRateDue(now: now)
        if stepsDue || heartRateDue, await calibrate(steps: stepsDue, heartRate: heartRateDue) {
            preferences = settingsManager.preferences
        }
        if preferences.boostMode != .off {
            let own = Set(preferences.boostCustomActivities.filter(\.isExercise).map(\.name))
            // on its own, so reading the log never holds up the loop that awaits this refresh
            Task.detached(priority: .utility) { BoostWorkoutTimes.refreshIfDue(ownExercise: own) }
        }
        let recovery = await sensor.refresh(
            preferences: preferences,
            feeds: await stepFeeds(now: Date(), hrWindowMin: Int(truncating: preferences.boostHrWindowMinutes as NSNumber)),
            targets: { [weak self] in await self?.boostTargets() ?? BoostTargets(tempTargets: [], overrideRunning: false) }
        )
        // during a loan the watch's loop sets its own
        guard let recovery, watchLoanGate.phoneMayCommandPump else { return }
        do {
            try await tempTargetsStorage.startBoostRecovery(recovery, running: true)
            debug(
                .healthKit,
                "Boost post-exercise: recovery temp target \(recovery.targetMgdl) mg/dL for \(recovery.minutes) min"
            )
        } catch {
            debug(.healthKit, "Boost post-exercise: failed to set the recovery temp target: \(error)")
        }
    }

    /// The running override's target as the loop reads it (the newest enabled override; 0 and 6 mean it sets no target).
    /// A failed read counts as no override, which leaves the raise to the other rules.
    private func boostTargets() async -> BoostTargets {
        var targets = BoostTargets(tempTargets: tempTargetsStorage.recent(), overrideRunning: false)
        guard let id = (try? await overrideStorage.fetchLatestActiveOverride()) ?? nil else { return targets }
        targets.overrideRunning = true
        let context = CoreDataStack.shared.newTaskContext()
        targets.overrideTargetMgdl = await context.perform {
            guard let override = try? context.existingObject(with: id) as? OverrideStored, override.enabled,
                  let target = override.target?.doubleValue, target != 0, target != 6 else { return nil }
            return target
        }
        return targets
    }

    /// Boost's step thresholds and heart-rate values from the last 28 days of Health (`BoostStepCalibration`), written
    /// to the preferences like auto-config's values. Waits for an unlocked iPhone; true when it changed a value.
    private func calibrate(steps: Bool, heartRate: Bool) async -> Bool {
        calibrationLock.lock()
        guard !calibrating else { calibrationLock.unlock()
            return false }
        calibrating = true
        calibrationLock.unlock()
        defer { calibrationLock.lock()
            calibrating = false
            calibrationLock.unlock() }

        let now = Date()
        var prefs = settingsManager.preferences
        let hypoGuardTripped = await hypoGuardTripped(now: now) ?? true
        var changed = false
        if steps, let bins = await sensor.stepBins(days: BoostStepCalibration.windowDays, now: now) {
            changed = calibrateSteps(bins: bins, prefs: &prefs, hypoGuardTripped: hypoGuardTripped, now: now)
        }
        if heartRate, let history = await sensor.heartRateHistory(days: BoostStepCalibration.windowDays, now: now) {
            changed = calibrateHeartRate(history, prefs: &prefs, hypoGuardTripped: hypoGuardTripped, now: now) || changed
        }
        if changed { settingsManager.preferences = prefs }
        return changed
    }

    private func calibrateSteps(bins: [Double], prefs: inout Preferences, hypoGuardTripped: Bool, now: Date) -> Bool {
        let night = BoostNightWindow.last.map { ($0.startMinute, $0.endMinute) }
            ?? (
                prefs.boostNightStartMinute,
                prefs.boostNightEndMinute
            )
        let awake = bins.indices
            .map { !NightMode.minuteInWindow(now: ($0 % BoostStepCalibration.binsPerDay) * 5, start: night.0, end: night.1) }
        let current = BoostStepCalibration.Values(prefs)
        guard let derived = BoostStepCalibration.derive(bins: bins, awake: awake, wakeBin: night.1 / 5) else {
            BoostStepCalibration.last = .init(values: current, days: 0, at: now)
            debug(
                .healthKit,
                "Boost step calibration: fewer than \(BoostStepCalibration.minDays) days of steps, kept the settings"
            )
            return false
        }
        let next = BoostStepCalibration.next(
            current: current, target: derived.values, firstRun: BoostStepCalibration.last == nil,
            hypoGuardTripped: hypoGuardTripped
        )
        BoostStepCalibration.last = .init(values: next, days: derived.days, at: now)
        debug(.healthKit, "Boost step calibration over \(derived.days) days: target \(derived.values), set \(next)")
        guard next != current else { return false }
        next.apply(to: &prefs)
        return true
    }

    private func calibrateHeartRate(
        _ history: (resting: [Double], dailyMax: [Double]),
        prefs: inout Preferences,
        hypoGuardTripped: Bool,
        now: Date
    ) -> Bool {
        let current = BoostStepCalibration.HeartRate(prefs)
        guard let derived = BoostStepCalibration.deriveHeartRate(resting: history.resting, dailyMax: history.dailyMax) else {
            BoostStepCalibration.lastHeartRate = .init(values: current, days: 0, at: now)
            debug(.healthKit, "Boost heart-rate calibration: too few days in Health, kept the settings")
            return false
        }
        let next = BoostStepCalibration.nextHeartRate(
            current: current, target: derived.values, firstRun: BoostStepCalibration.lastHeartRate == nil,
            hypoGuardTripped: hypoGuardTripped
        )
        BoostStepCalibration.lastHeartRate = .init(values: next, days: derived.days, at: now)
        debug(.healthKit, "Boost heart-rate calibration over \(derived.days) days: target \(derived.values), set \(next)")
        guard next != current else { return false }
        next.apply(to: &prefs)
        return true
    }

    /// Auto-config's hypo guard over its window (more than 4 % below 70, or 1 % below 54); nil without glucose.
    private func hypoGuardTripped(now: Date) async -> Bool? {
        let context = CoreDataStack.shared.newTaskContext()
        let since = now.addingTimeInterval(-Double(BoostRedriveStore.windowDays) * 86400)
        let values: [Int] = await context.perform {
            let request = GlucoseStored.fetchRequest()
            request.predicate = NSPredicate(format: "date >= %@", since as NSDate)
            return ((try? context.fetch(request)) ?? []).map { Int($0.glucose) }.filter { (20 ... 600).contains($0) }
        }
        guard !values.isEmpty else { return nil }
        let pct = { (limit: Int) in 100.0 * Double(values.filter { $0 < limit }.count) / Double(values.count) }
        return BoostV5AutoConfigApply.raiseGuardTripped(tbrBelow70Pct: pct(70), timeBelow54Pct: pct(54))
    }

    /// The three extra sources as Diabettech reads them.
    private func stepFeeds(now: Date, hrWindowMin: Int) async -> BoostStepFeeds {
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
        // the longest any reader of these needs: the detector's 30 minutes or the averaging window
        let hrFetchMin = Double(max(30, hrWindowMin) + 1)
        let watchHr = watchActivityStorage.heartRates(since: now.addingTimeInterval(-hrFetchMin * 60))
        // The Boost Garmin face, which wakes every 5 minutes whatever the iPhone does. Its steps count once
        // it is live, worn and has covered the whole hour (GarminActivityStore).
        let garmin = GarminActivityStore.shared
        let garminWindows: [Double?] = [5, 15, 30, 60].map { garmin.steps(lastMinutes: $0, nowMs: nowMs) }
        let garminHr = garmin.heartRate(sinceMs: nowMs - hrFetchMin * 60000, nowMs: nowMs)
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
            watchLastReading: [watchActivityStorage.lastStepUpdate(), watchActivityStorage.latestHeartRate()?.date]
                .compactMap { $0 }.max(),
            watchStepsEndAt: watchActivityStorage.lastStepUpdate(),
            pedometerLastRead: PhonePedometerFeed.shared.lastLiveAt,
            garminWindows: garminWindows,
            garminUsable: !garminWindows.contains(nil),
            garminAgeMs: garmin.ageMs(nowMs: nowMs),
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

extension TempTargetsStorage {
    /// Starts Boost's recovery temp target through the store and file the Adjustments screen uses, and keeps its start so
    /// the loop can tell it from one the person sets later. `running` is false for one that is already over.
    func startBoostRecovery(_ recovery: BoostRecoveryTarget, running: Bool) async throws {
        let target = TempTarget(
            name: BoostRecoveryTarget.name,
            createdAt: recovery.start,
            targetTop: recovery.targetMgdl,
            targetBottom: recovery.targetMgdl,
            duration: recovery.minutes,
            enteredBy: TempTarget.local,
            reason: BoostRecoveryTarget.name,
            isPreset: false,
            enabled: running,
            halfBasalTarget: nil
        )
        try await storeTempTarget(tempTarget: target)
        saveTempTargetsToStorage([target])
        BoostActivityStore.boostRecoveryTtStartMs = recovery.start.timeIntervalSince1970 * 1000
    }
}
