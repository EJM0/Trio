import CoreMotion
import Foundation
import HealthKit

/// Boost's activity and sleep sensing (Diabettech's `BoostActivityMonitor`), shared by the phone and the watch. It reads
/// steps and heart rate from Health and publishes a `BoostActivitySnapshot` for the Boost V5 engine's context (exercise /
/// post-exercise / asleep). Diabettech's step feeds come in from the phone's monitor
/// (`BoostStepFeeds`). Trio adds motion from Core Motion and the night window from Health's recorded sleep. On the watch it
/// runs during a loan.
///
/// Each refresh runs the ported sensing modules: ActivityClassifier (step buckets + HR),
/// SleepStateDetector, and PostExerciseRecovery — advancing the latter two machines from the
/// previous snapshot's persisted state.
final class BoostActivitySensor: @unchecked Sendable {
    private let healthKitStore: HKHealthStore
    private let motionManager = CMMotionActivityManager()
    /// The night window from Health's recorded sleep, read once a day.
    private var healthNight: (day: Date, night: HealthNight?)?

    private var observers: [HKObserverQuery] = []

    // Serialize refreshes. The step + HR observer callbacks (plus the launch refresh) each
    // fire refresh() on their own Task; without serialization two concurrent runs read the
    // same previous snapshot, advance the sleep/recovery state machines independently, and
    // the last writer wins — silently dropping a machine transition. Chaining each refresh
    // after the previous one makes the prev-read → step → snapshot-write atomic. The lock
    // only guards the brief chain swap, never an `await`.
    private let refreshLock = NSLock()
    private var refreshChain: Task<Void, Never>?
    // Whether any valid HR arrived in the last day (AAPS Boost 6.3.3). Touched only inside the
    // serialized performRefresh; the day's query runs at most every 30 min.
    private var hrFeedCheckedAt: Date = .distantPast
    private var hrFeedPresentCached = true

    private var stepType: HKQuantityType? { HKObjectType.quantityType(forIdentifier: .stepCount) }
    private var hrType: HKQuantityType? { HKObjectType.quantityType(forIdentifier: .heartRate) }
    private var restingHRType: HKQuantityType? { HKObjectType.quantityType(forIdentifier: .restingHeartRate) }
    private var bpmUnit: HKUnit { HKUnit.count().unitDivided(by: .minute()) }

    private func d(_ v: Decimal) -> Double { (v as NSDecimalNumber).doubleValue }

    /// Clamp a learned minute-of-day to within the band around the configured minute-of-day.
    /// Delegates to `SleepHistoryTracker`, which owns the learned aggregate and is where the
    /// behaviour is unit-tested.
    static func clampToConfiguredBand(
        _ learned: Int?,
        _ configured: Int,
        bandMin: Int = SleepHistoryTracker.learnedWindowBandMin,
        allowEarlier: Bool = true
    ) -> Int {
        SleepHistoryTracker.clampToConfiguredBand(
            learned: learned, configured: configured, bandMin: bandMin, allowEarlier: allowEarlier
        )
    }

    init(healthStore: HKHealthStore) {
        healthKitStore = healthStore
    }

    /// The phone's observers: a refresh on new steps or heart rate.
    func startObserving(_ onChange: @escaping @Sendable() async -> Void) {
        for type in [stepType, hrType].compactMap({ $0 }) {
            let query = HKObserverQuery(sampleType: type, predicate: nil) { _, completion, _ in
                Task {
                    await onChange()
                    completion()
                }
            }
            healthKitStore.execute(query)
            observers.append(query)
            healthKitStore.enableBackgroundDelivery(for: type, frequency: .hourly) { _, _ in }
        }
    }

    /// Request HealthKit READ access for Boost's activity inputs (steps, heart rate, resting HR).
    /// The observers are registered at launch but stay inert until read access is granted, and the
    /// app otherwise only requests Health access via the separate Apple Health integration toggle —
    /// so without this, enabling Boost leaves activity / sleep / post-exercise sensing silently off.
    /// Called when the user enables Boost. Idempotent: iOS shows the prompt only until the user has
    /// made a choice, then calls back immediately. Refreshes on completion so sensing engages.
    /// Steps, heart rate, resting heart rate and sleep; Motion & Fitness is asked on the first motion read.
    func requestAuthorization() async -> Bool {
        guard HKHealthStore.isHealthDataAvailable() else { return false }
        let readTypes = Set(
            [stepType, hrType, restingHRType, HKObjectType.categoryType(forIdentifier: .sleepAnalysis)].compactMap { $0 }
        )
        return (try? await healthKitStore.requestAuthorization(toShare: [], read: readTypes)) != nil
    }

    /// `feeds` are the phone's extra step and heart-rate sources, nil on the watch. `stepHistoryDays` feeds the
    /// activity-load telemetry; the watch reads today only.
    func refresh(
        preferences: Preferences,
        feeds: BoostStepFeeds? = nil,
        stepHistoryDays: Int = ActivityLoadTracker.Const.windowDays
    ) async {
        refreshLock.lock()
        let previous = refreshChain
        let task = Task { [weak self] in
            await previous?.value
            await self?.performRefresh(prefs: preferences, feeds: feeds ?? BoostStepFeeds(), stepHistoryDays: stepHistoryDays)
        }
        refreshChain = task
        refreshLock.unlock()
        await task.value
    }

    private func performRefresh(prefs: Preferences, feeds: BoostStepFeeds, stepHistoryDays: Int) async {
        let now = Date()
        let nowMs = now.timeIntervalSince1970 * 1000.0

        async let steps5Task = sumSteps(since: now.addingTimeInterval(-300), now: now)
        async let steps15Task = sumSteps(since: now.addingTimeInterval(-900), now: now)
        async let steps30Task = sumSteps(since: now.addingTimeInterval(-1800), now: now)
        async let steps60Task = sumSteps(since: now.addingTimeInterval(-3600), now: now)
        async let hrAvgTask = avgQuantity(hrType, unit: bpmUnit, since: now.addingTimeInterval(-900), now: now)
        async let latestHrTask = latestQuantity(hrType, unit: bpmUnit, since: now.addingTimeInterval(-900), now: now)
        async let restingTask = latestQuantity(restingHRType, unit: bpmUnit, since: now.addingTimeInterval(-7 * 86400), now: now)
        // Raw HR samples for the sleep detector: it computes its own duration-weighted average
        // AND freshness/drought from per-sample timestamps. ~16 min covers the 5-min average
        // window, the 10-min freshness cutoff, and the 15-min fresh-sample count. Drought beyond
        // this window is carried by the persisted lastFreshHrSampleMs.
        async let hrReadingsTask = fetchHrReadings(since: now.addingTimeInterval(-16 * 60), now: now)

        let stepSums = await [steps5Task, steps15Task, steps30Task, steps60Task]
        // A failed read is what HealthKit returns while the iPhone is locked. The windows then read 0,
        // which is not evidence of rest, so the inactivity raise is withheld (AAPS StepFeed).
        let healthRead = !stepSums.contains(nil)
        // Four step sources, blended as AAPS blends its phone and wear feeds: each window is the largest of them, so
        // a source can only add movement, and the steps count as available when any of them was read (StepFeed).
        // shortcut: the pedometer, the watch and the Garmin face are shadow-only (logged, not used) until the device
        // test shows what they read on a locked phone; set extraStepFeedsDose true to let them dose.
        let extraFeedsDose = Self.extraStepFeedsDose
        let blend = Self.blendSteps(
            health: stepSums,
            pedometer: feeds.pedometerWindows.map { $0.map(Double.init) },
            watch: feeds.watchWindows.map { $0.map(Double.init) },
            garmin: feeds.garminWindows,
            extraFeedsDose: extraFeedsDose,
            pedometerLive: feeds.pedometerLive,
            watchReliable: feeds.watchReliable,
            garminUsable: feeds.garminUsable
        )
        let stepsAvailable = blend.available
        let steps5 = Int(blend.windows[0])
        let steps15 = Int(blend.windows[1])
        let steps30 = blend.windows[2]
        let steps60 = Int(blend.windows[3])
        var avgHr = await hrAvgTask ?? 0
        var latestHr = await latestHrTask ?? 0
        var restingHr = await restingTask ?? 0
        var hrReadings = await hrReadingsTask
        // Heart rate from the watch or the Garmin face while Health has none (locked): each sample carries the time it
        // was measured, so stale values leave the windows by themselves.
        let watchHr = feeds.watchHeartRates.filter { $0.date <= now }
        if extraFeedsDose, hrReadings.isEmpty, !watchHr.isEmpty {
            let last15 = watchHr.filter { $0.date >= now.addingTimeInterval(-15 * 60) }
            avgHr = last15.isEmpty ? 0 : last15.reduce(0) { $0 + $1.bpm } / Double(last15.count)
            latestHr = last15.last?.bpm ?? 0
            hrReadings = watchHr.map {
                SleepHrReading(timestampMs: $0.date.timeIntervalSince1970 * 1000.0, beatsPerMinute: $0.bpm, durationMs: 1000.0)
            }
        }
        if extraFeedsDose, hrReadings.isEmpty, !feeds.garminHeartRates.isEmpty {
            let last15 = feeds.garminHeartRates.filter { $0.endMs >= nowMs - 900_000 }
            avgHr = last15.isEmpty ? 0 : last15.reduce(0) { $0 + $1.bpm } / Double(last15.count)
            latestHr = last15.last?.bpm ?? 0
            hrReadings = feeds.garminHeartRates.map {
                SleepHrReading(timestampMs: $0.endMs, beatsPerMinute: $0.bpm, durationMs: 1000.0)
            }
        }
        if extraFeedsDose, restingHr == 0, let watchResting = feeds.watchResting,
           now.timeIntervalSince(watchResting.date) <= 7 * 86400
        {
            restingHr = watchResting.bpm
        }
        let motion = await currentMotion(now: now)
        let night = await healthSleepNight(now: now)
        let restingForCalc = restingHr > 0 ? restingHr : 60

        let prev = BoostActivityStore.shared.snapshot

        // 1) Activity classification — thresholds from user settings.
        // Prefer the measured HealthKit resting HR; fall back to the configured value.
        let resting = restingHr > 0 ? restingHr : d(prefs.boostHrRestingBpm)
        _ = restingForCalc
        let thresholds = ActivityThresholds(
            steps5: Int(d(prefs.boostActivitySteps5)),
            steps15: Int(d(prefs.boostActivitySteps15)),
            steps30: Int(d(prefs.boostActivitySteps30)),
            steps60: Int(d(prefs.boostActivitySteps60)),
            activityPct: d(prefs.boostActivityPct),
            inactivitySteps: Int(d(prefs.boostInactivitySteps)),
            inactivityPct: d(prefs.boostInactivityPct),
            hrMaxBpm: Int(d(prefs.boostHrMaxBpm)),
            hrRestingBpm: Int(resting),
            hrStressDetection: prefs.boostHrStressDetection,
            hrIntegrationEnabled: prefs.boostHrIntegrationEnabled
        )
        // 2) Sleep state machine — uses the LEARNED night window + resting HR once enough
        // sessions exist (AAPS SleepHistoryTracker.aggregate → effective values feed the
        // detector; the night-mode clock window itself stays configured). Below the learning
        // threshold these fall back to the configured night window / measured resting HR.
        let history = BoostSleepHistoryStore.load()
        let agg = SleepHistoryTracker.aggregate(history, offsetAt: { ms in
            Double(TimeZone.current.secondsFromGMT(for: Date(timeIntervalSince1970: ms / 1000))) * 1000.0
        })
        let configNightStart = Int(d(prefs.boostNightModeStartHour) * 60)
        let configNightEnd = Int(d(prefs.boostNightModeEndHour) * 60)
        // The learned window may only nudge the configured night start/end by ±BAND, and the wake
        // side trains on genuine wakes only (see SleepHistoryTracker). Together these anchor the
        // hard sleep/wake bounds to the configured times and cap how far learning can move them —
        // preventing the self-reinforcing earlier-every-night collapse. No/insufficient data →
        // effective == configured.
        // Without an HR feed the learned start may move later but not earlier: those sessions began on
        // the clock fallback, about 80 min before the configured start (AAPS Boost 6.3.3).
        let hrFeed = await hrFeedPresent(now: now, recent: hrReadings)
        // Health's recorded sleep, when it holds enough nights, comes before the detector's own sessions: those are
        // real nights, so the start may move earlier too.
        let effectiveNightStart = SleepHistoryTracker.effectiveNightStartMin(
            learned: night?.startMinute ?? agg.sleepStartMinAvg,
            configured: configNightStart,
            hrFeedPresent: night != nil || hrFeed
        )
        // Wake side is one-sided: learning may push the night end later than configured, never
        // earlier, so protection is never lifted before the configured wake. See the clamp's note.
        let effectiveNightEnd = Self.clampToConfiguredBand(
            night?.wakeMinute ?? agg.wakeMinAvg,
            configNightEnd,
            allowEarlier: false
        )
        let effectiveResting = agg.restingHrBpm.map(Double.init) ?? resting
        BoostNightWindow.save(BoostNightWindow(
            startMinute: effectiveNightStart,
            endMinute: effectiveNightEnd,
            source: night.map { "Health, \($0.nights) nights" }
                ?? (agg.sleepStartMinAvg != nil || agg.wakeMinAvg != nil ? "Sleep detector" : "Settings"),
            restingHr: effectiveResting
        ))

        let nowMinute = Calendar.current.component(.hour, from: now) * 60
            + Calendar.current.component(.minute, from: now)
        // Per-source step history + today's cumulative counts. Fetched here (ahead of the sleep
        // detector) so the lump-tolerant genuine-wake evidence (2026-07-03, AAPS 5f7a481f28) can see
        // today's cumulative steps; also reused by the activity-load section below.
        let (multi, todayBySource, todayIndex) = await fetchStepsBySource(days: stepHistoryDays, now: now)
        // stepsToday = highest cumulative today count across all sources (AAPS: max(wear, phone)) —
        // -1 when no source reported, so the detector falls back to the legacy 15-min bucket.
        let stepsTodayCumulative = todayBySource.values.max() ?? -1
        // The detector's watch series has one source at a time: the Apple Watch's day total while it is recent, else
        // the Garmin face's daily counter, else Health's. When the source changes its trailing samples start empty,
        // so a jump between two running totals never reads as movement.
        let watchSeries = !extraFeedsDose ? "health" : feeds.watchToday != nil ? "watch"
            : feeds.garminToday != nil ? "garmin" : "health"
        var prevSleep = prev?.sleepState ?? SleepDetectorState(state: .awake, enteredAtMs: nowMs)
        // A snapshot from before the field held Health's samples.
        if (prev?.detectorWatchSeries ?? "health") != watchSeries { prevSleep.stepSamples = [] }
        let sleep = SleepStateDetector.step(
            SleepDetectorInputs(
                hrReadings: hrReadings,
                hrWindowMinutes: 5,
                restingHeartRate: effectiveResting,
                steps15min: steps15,
                nowMinuteOfDay: nowMinute,
                nightStartMinute: effectiveNightStart,
                nightEndMinute: effectiveNightEnd,
                preSleepLeadMin: 60,
                sleepHysteresisMin: 10,
                wakeHrHysteresisMin: 5,
                mlMealLikely: nil,
                nowMs: nowMs,
                autoBySleep: prefs.boostNightModeAutoBySleep,
                // The watch's own day total (AAPS passes the wear total here), else Health's.
                stepsToday: watchSeries == "watch" ? feeds.watchToday ?? -1
                    : watchSeries == "garmin" ? feeds.garminToday ?? -1 : stepsTodayCumulative,
                stepsTodayPhone: extraFeedsDose ? feeds.pedometerToday ?? -1 : -1,
                // The lie-in hold, as AAPS passes it since Boost 6.3.2.
                sleepInStepsThreshold: Int(d(prefs.boostSleepInSteps)),
                sleepInWindowMin: Int(d(prefs.boostSleepInHours) * 60),
                hrFeedPresent: hrFeed,
                // As AAPS StepFeed.availableForLieIn (bb8c3305ea): a feed counts for 30 minutes after its last read,
                // since sleep cannot restart after night end, so one dark cycle would end the lie-in for good.
                stepsAvailable: healthRead ||
                    (extraFeedsDose && (feeds.pedometerRecentlyRead || feeds.watchToday != nil || feeds.garminToday != nil))
            ),
            prevSleep
        )
        let asleep = sleep.state == .sleeping
        if sleep.resumeBurstIgnored {
            // AAPS 5a1c852a57: a batched-upload burst after a drought, with no steps, in the core night.
            debug(.healthKit, "Boost sleep: resume-burst-ignored (no steps)")
        }
        // A boundary exit this refresh starts the hold; otherwise carry the last one forward.
        let lastBoundaryExitMs: Double? = sleep.wakeReason == "boundary" ? nowMs : prev?.lastSleepBoundaryExitMs
        if let reason = sleep.wakeReason, BoostActivityStore.genuineStepWakes.contains(reason) {
            BoostActivityStore.lastGenuineWakeMs = nowMs
        }

        // Activity classification runs AFTER the sleep detector because its inactivity branch is
        // excluded during sleep (AAPS 37a79aac83 / 483d2fec20) and needs this cycle's state. The
        // exclusions use the CONFIGURED night window rather than the learned one, matching the
        // Kotlin, and read it whether or not night mode is enabled. `inBed` here is SLEEPING or
        // PRE_SLEEP (the person is in bed for both), held for one hysteresis period after the
        // detector leaves SLEEPING by its clock boundary (AAPS a33752c9aa #18).
        let inNightWindow = NightMode.minuteInWindow(
            now: nowMinute, start: configNightStart, end: configNightEnd
        )
        let sleepSignals = BoostGate.sleepSignals(
            state: sleep.state,
            nightSleepPeriodRaw: BoostV5Adapter.nightSleepPeriod(
                preferences: prefs, minuteOfDay: nowMinute, sleepState: sleep.state
            ),
            nightModeEnabled: prefs.boostNightModeEnabled,
            autoBySleep: prefs.boostNightModeAutoBySleep,
            nowMs: nowMs,
            lastBoundaryExitMs: lastBoundaryExitMs,
            holdMin: BoostV5Adapter.sleepBoundaryHoldMin
        )
        let inBed = sleepSignals.detectorAsleep
        // Morning lie-in, computed locally from this cycle's steps rather than from the stored
        // snapshot (which is the previous cycle's). Window is [nightEnd, nightEnd + sleepInHours),
        // from the detector's effective night end since Boost 6.3.0 (AAPS 290348d59a).
        let sleepInMinutes = Int(d(prefs.boostSleepInHours) * 60)
        let lieIn: Bool = {
            // Unread steps are not a person in bed (AAPS StepFeed.sleepInActive).
            guard sleepInMinutes > 0, stepsAvailable else { return false }
            let windowEnd = (effectiveNightEnd + sleepInMinutes) % 1440
            guard NightMode.minuteInWindow(now: nowMinute, start: effectiveNightEnd, end: windowEnd)
            else { return false }
            return Double(steps60) < d(prefs.boostSleepInSteps)
        }()
        // Frozen-HR guard (AAPS 220d747d4d). A run of bit-identical readings across the 15-minute
        // averaging window is a stuck sensor value, not a heartbeat. Trusting a stuck elevated value
        // mis-fires resistance every cycle. Pass 0, which the classifier reads as no HR signal: no
        // HR-driven modifier, and with HR integration on the inactivity raise is withheld, since a
        // stuck value is not evidence of rest (AAPS a33752c9aa #12).
        let hrFrozen = ActivityClassifier.isHrWindowFrozen(
            readings: hrReadings, nowMs: nowMs, windowMinutes: 15
        )
        if hrFrozen {
            debug(.healthKit, "Boost activity: HR window frozen at \(avgHr) bpm — treating HR as unavailable")
        }
        // The Boost gate as the loop will see it (AAPS a33752c9aa #11). Classification runs whatever
        // it says; only the inactivity raise, which adds insulin, needs it open.
        let raiseGateOpen = BoostGate.isOpen(
            nightSleepPeriod: sleepSignals.nightSleepPeriod,
            inNightWindow: inNightWindow,
            v6Active: prefs.boostMode == .active,
            detectorSleeping: sleepSignals.detectorSleeping
        ) && !lieIn
        let classified = ActivityClassifier.classify(ActivityInputs(
            steps5: steps5, steps15: steps15, steps30: Int(steps30), steps60: steps60,
            avgHeartRate: hrFrozen ? 0 : avgHr,
            inNightWindow: inNightWindow, asleep: inBed, sleepInActive: lieIn,
            raiseGateOpen: raiseGateOpen,
            stepsAvailable: stepsAvailable,
            thresholds: thresholds
        ))
        let activity = Self.withMotion(classified, motion: motion, activityPct: thresholds.activityPct, inBed: inBed)

        // Record sleep/wake transitions into the rolling history (AAPS: onSleepStart on any
        // non-SLEEPING→SLEEPING; onWake on SLEEPING→non-SLEEPING, with HR p10 over the sleep
        // period + the preceding awake period). The learned aggregate then shapes future cycles.
        let prevSleepState = prev?.sleepState?.state ?? .awake
        if prevSleepState != .sleeping, sleep.state == .sleeping {
            BoostSleepHistoryStore.save(SleepHistoryTracker.onSleepStart(history, sleepStartMs: nowMs))
        } else if prevSleepState == .sleeping, sleep.state != .sleeping, let openStart = history.openSleepStartMs {
            let sleepHr = await fetchHrBpms(since: Date(timeIntervalSince1970: openStart / 1000.0), to: now)
            let daytimeHr: [Double]
            if let lastWake = SleepHistoryTracker.lastWakeMs(history), lastWake < openStart {
                daytimeHr = await fetchHrBpms(
                    since: Date(timeIntervalSince1970: lastWake / 1000.0),
                    to: Date(timeIntervalSince1970: openStart / 1000.0)
                )
            } else {
                daytimeHr = []
            }
            BoostSleepHistoryStore.save(SleepHistoryTracker.onWake(
                history, wakeMs: nowMs, sleepHrBpms: sleepHr, daytimeHrBpms: daytimeHr,
                wakeReason: sleep.wakeReason
            ))
        }

        // 3) Post-exercise recovery — config from settings.
        let recovery = PostExerciseRecovery.step(
            nowMs: nowMs,
            exerciseActive: activity.exerciseActive,
            exerciseType: activity.state.rawValue,
            config: PostExerciseConfig(
                recoveryHours: d(prefs.boostPostExerciseHours),
                recoveryTargetMgdl: d(prefs.boostPostExerciseTarget),
                recoveryScale: d(prefs.boostPostExerciseScale),
                minDurationMin: Int(d(prefs.boostPostExerciseMinDuration)),
                enabled: prefs.boostPostExerciseEnabled
            ),
            state: prev?.recoveryState ?? RecoveryState()
        )

        // 4) Activity-load source abstraction (SHADOW): pick the active step source across ALL
        // HealthKit writers (Apple Watch > Garmin > other > iPhone), build the per-source history,
        // and compute the bridged baseline + would-ΔISF. Telemetry only — not applied to dosing.
        // (multi/todayBySource/todayIndex fetched above, ahead of the sleep detector.)
        let freshSources = await freshStepSources(minutes: 20, now: now)
        let candidateSources = Set(multi.sources.keys).union(todayBySource.keys)
        let states = candidateSources.map { src in
            StepSourceResolver.SourceState(
                source: src,
                fresh: freshSources.contains(src),
                coverageDays: multi.sources[src]?.days.count ?? 0,
                stepsToday: todayBySource[src] ?? 0
            )
        }
        let stepRes = StepSourceResolver.resolve(states)
        // Baseline from the PHONE-ANCHORED rolling window — the iPhone runs continuously across watch
        // SWAPS (one watch ceases as the next starts → they never overlap), so it is the calibration
        // frame; worn sources are scaled into phone units. Replaces watch-to-watch bridging, which
        // could never calibrate a swap. (2026-07-02, AAPS a3bb4afc2a.)
        let bridged = ActivityLoadTracker.phoneAnchoredWindow(multi, todayIndex: todayIndex)
        let load = ActivityLoadTracker.compute(bridged.history, todayIndex: todayIndex)
        // Intraday "running hot?" — today's count converted to PHONE units so it matches the
        // phone-anchored baseline (worn-source today × phone/worn calibration).
        let stepsTodayPhone = ActivityLoadTracker.toPhoneUnits(
            steps: stepRes.stepsToday, activeSource: stepRes.active, multi: multi
        )
        let intraday = ActivityLoadTracker.intradayLoad(
            stepsToday: stepsTodayPhone,
            baseline: load.baselineSteps,
            hourOfDay: Calendar.current.component(.hour, from: now)
        )
        let bridgeNote = bridged.donorsUsed.isEmpty
            ? "phone"
            : "phone<-" + bridged.donorsUsed.joined(separator: "+") + (bridged.calibrated ? "" : "(raw)")

        // 5) HR source visibility (SHADOW) — which device feeds HR + silent-death detection.
        let hrSourceReadings = await fetchHrSourceReadings(since: now.addingTimeInterval(-16 * 60), now: now)
        let hrRes = HrSourceResolver.resolve(hrSourceReadings, now: now)

        let snap = BoostActivitySnapshot(
            steps30min: steps30,
            steps60min: Double(steps60),
            latestHeartRate: latestHr,
            restingHeartRate: restingHr,
            exerciseActive: activity.exerciseActive,
            inPostExerciseWindow: recovery.inRecoveryWindow,
            asleep: asleep,
            exerciseState: activity.state.rawValue,
            profilePercent: activity.profilePercent,
            targetBgMgdl: activity.targetBgMgdl,
            lastExerciseAt: activity.exerciseActive ? now : prev?.lastExerciseAt,
            sleepState: sleep,
            recoveryState: recovery.newState,
            stepSource: stepRes.active,
            stepSourceStates: stepRes.note,
            activityBaselineSteps: load.baselineSteps,
            activityRatio: load.ratio,
            activityWouldDeltaIsfPct: load.wouldDeltaIsfPct,
            activityIntradayDeltaIsfPct: intraday,
            activityBridge: bridgeNote,
            hrSource: hrRes.active,
            hrSourceStates: hrRes.note,
            lastSleepBoundaryExitMs: lastBoundaryExitMs,
            effectiveNightEndMin: effectiveNightEnd,
            stepsAvailable: stepsAvailable,
            detectorWatchSeries: watchSeries,
            updatedAt: now
        )
        BoostActivityStore.shared.snapshot = snap

        debug(
            .healthKit,
            "BoostActivitySensor: steps5/15/30/60=\(steps5)/\(steps15)/\(Int(steps30))/\(steps60) motion=\(motion) night=\(night.map { "health \($0.startMinute)-\($0.wakeMinute)" } ?? "detector") hr=\(Int(latestHr)) rhr=\(Int(restingHr)) state=\(activity.state.rawValue) asleep=\(asleep) postEx=\(recovery.inRecoveryWindow) gate=\(raiseGateOpen)\(sleepSignals.boundaryHold ? " boundaryHold" : "")\(stepsAvailable ? "" : " steps:UNAVAILABLE") health=\(healthRead ? "read" : "locked") feeds=\(extraFeedsDose ? "dose" : "shadow") hk60=\(stepSums[3].map { String(Int($0)) } ?? "-") \(feeds.note)"
        )
        debug(
            .healthKit,
            "BoostActivitySource: step=\(stepRes.active ?? "none") [\(stepRes.note)] base=\(load.baselineSteps.map { String(Int($0)) } ?? "nil") ratio=\(load.ratio.map { String(format: "%.2f", $0) } ?? "nil") wouldΔISF=\(load.wouldDeltaIsfPct.map { String(format: "%.1f", $0) } ?? "nil")% bridge=\(bridgeNote) hr=\(hrRes.active ?? "none") [\(hrRes.note)]"
        )
    }

    /// Whether the phone pedometer, the watch and the Garmin face reach dosing (see the shortcut where it is read).
    static let extraStepFeedsDose = false

    /// The step windows Boost reads (5, 15, 30, 60 min) blended from its sources as AAPS blends phone and wear: each
    /// the largest of them, so a source can only add movement; a window a source could not read adds nothing. The
    /// steps are available, which allows the inactivity raise, when Health was read whole or, with the extra feeds
    /// dosing, the pedometer was read, the watch is current and worn on its motion chip, or the Garmin face is usable.
    /// Pure, so the rule is tested without HealthKit.
    static func blendSteps(
        health: [Double?], pedometer: [Double?], watch: [Double?], garmin: [Double?], extraFeedsDose: Bool,
        pedometerLive: Bool, watchReliable: Bool, garminUsable: Bool
    ) -> (windows: [Double], available: Bool) {
        let windows = (0 ..< 4).map { i in
            max(
                health[i] ?? 0,
                extraFeedsDose ? (pedometer[i] ?? 0) : 0,
                extraFeedsDose ? (watch[i] ?? 0) : 0,
                extraFeedsDose ? (garmin[i] ?? 0) : 0
            )
        }
        let healthRead = !health.contains(nil)
        return (windows, healthRead || (extraFeedsDose && (pedometerLive || watchReliable || garminUsable)))
    }

    /// Any error but `errorNoData`, which is how HealthKit reports a window with no samples (0 steps).
    /// A locked iPhone gives `errorDatabaseInaccessible`. `HealthKit.` because Trio has its own HKError.
    static func stepReadFailed(_ error: Error?) -> Bool {
        guard let error = error as NSError? else { return false }
        return error.domain != HKErrorDomain || error.code != HealthKit.HKError.Code.errorNoData.rawValue
    }

    /// nil when the read failed.
    private func sumSteps(since: Date, now: Date) async -> Double? {
        guard let stepType else { return 0 }
        return await withCheckedContinuation { continuation in
            let predicate = HKQuery.predicateForSamples(withStart: since, end: now)
            let query = HKStatisticsQuery(
                quantityType: stepType,
                quantitySamplePredicate: predicate,
                options: .cumulativeSum
            ) { _, stats, error in
                if Self.stepReadFailed(error) {
                    continuation.resume(returning: nil)
                } else {
                    continuation.resume(returning: stats?.sumQuantity()?.doubleValue(for: .count()) ?? 0)
                }
            }
            healthKitStore.execute(query)
        }
    }

    /// Any valid HR in the last `SleepStateConstants.hrFeedLookbackHours`. A failed query, which is
    /// what HealthKit returns while the phone is locked, keeps the cached answer.
    private func hrFeedPresent(now: Date, recent: [SleepHrReading]) async -> Bool {
        if recent.contains(where: \.isValid) {
            hrFeedPresentCached = true
            hrFeedCheckedAt = now
        } else if now.timeIntervalSince(hrFeedCheckedAt) >= 30 * 60,
                  let any = await anyHrSample(
                      since: now.addingTimeInterval(-Double(SleepStateConstants.hrFeedLookbackHours) * 3600),
                      now: now
                  )
        {
            hrFeedPresentCached = any
            hrFeedCheckedAt = now
        }
        return hrFeedPresentCached
    }

    /// Whether HealthKit holds at least one HR sample in [since, now]; nil when the query failed.
    private func anyHrSample(since: Date, now: Date) async -> Bool? {
        guard let hrType else { return false }
        return await withCheckedContinuation { continuation in
            let query = HKSampleQuery(
                sampleType: hrType,
                predicate: HKQuery.predicateForSamples(withStart: since, end: now),
                limit: 1,
                sortDescriptors: nil
            ) { _, samples, error in
                continuation.resume(returning: error == nil ? !(samples ?? []).isEmpty : nil)
            }
            healthKitStore.execute(query)
        }
    }

    /// Raw HR samples in the window, mapped to `SleepHrReading` for the sleep detector. Each
    /// sample's `timestampMs` is its end date; `durationMs` is the sample span floored at a 1 s
    /// nominal so HealthKit's (typically instantaneous) samples make the detector's duration-
    /// weighted average degrade to a simple mean rather than divide-by-zero.
    private func fetchHrReadings(since: Date, now: Date) async -> [SleepHrReading] {
        guard let hrType else { return [] }
        return await withCheckedContinuation { continuation in
            let predicate = HKQuery.predicateForSamples(withStart: since, end: now)
            let sort = NSSortDescriptor(key: HKSampleSortIdentifierEndDate, ascending: true)
            let query = HKSampleQuery(
                sampleType: hrType,
                predicate: predicate,
                limit: HKObjectQueryNoLimit,
                sortDescriptors: [sort]
            ) { _, samples, _ in
                let readings = (samples as? [HKQuantitySample] ?? []).map { s in
                    SleepHrReading(
                        timestampMs: s.endDate.timeIntervalSince1970 * 1000.0,
                        beatsPerMinute: s.quantity.doubleValue(for: self.bpmUnit),
                        durationMs: max(s.endDate.timeIntervalSince(s.startDate) * 1000.0, 1000.0),
                        isValid: true
                    )
                }
                continuation.resume(returning: readings)
            }
            healthKitStore.execute(query)
        }
    }

    /// HR sample BPM values over an arbitrary [since, to] window — used at a SLEEPING→AWAKE
    /// transition to summarise the just-ended sleep period (and the preceding awake period) into
    /// p10s for SleepHistoryTracker. Empty if no HR access / no samples.
    private func fetchHrBpms(since: Date, to: Date) async -> [Double] {
        guard let hrType, to > since else { return [] }
        return await withCheckedContinuation { continuation in
            let predicate = HKQuery.predicateForSamples(withStart: since, end: to)
            let query = HKSampleQuery(
                sampleType: hrType, predicate: predicate,
                limit: HKObjectQueryNoLimit, sortDescriptors: nil
            ) { _, samples, _ in
                let bpms = (samples as? [HKQuantitySample] ?? []).map { $0.quantity.doubleValue(for: self.bpmUnit) }
                continuation.resume(returning: bpms)
            }
            healthKitStore.execute(query)
        }
    }

    private func avgQuantity(_ type: HKQuantityType?, unit: HKUnit, since: Date, now: Date) async -> Double? {
        guard let type else { return nil }
        return await withCheckedContinuation { continuation in
            let predicate = HKQuery.predicateForSamples(withStart: since, end: now)
            let query = HKStatisticsQuery(
                quantityType: type,
                quantitySamplePredicate: predicate,
                options: .discreteAverage
            ) { _, stats, _ in
                continuation.resume(returning: stats?.averageQuantity()?.doubleValue(for: unit))
            }
            healthKitStore.execute(query)
        }
    }

    private func latestQuantity(_ type: HKQuantityType?, unit: HKUnit, since: Date, now: Date) async -> Double? {
        guard let type else { return nil }
        return await withCheckedContinuation { continuation in
            let predicate = HKQuery.predicateForSamples(withStart: since, end: now)
            let sort = NSSortDescriptor(key: HKSampleSortIdentifierEndDate, ascending: false)
            let query = HKSampleQuery(
                sampleType: type,
                predicate: predicate,
                limit: 1,
                sortDescriptors: [sort]
            ) { _, samples, _ in
                let value = (samples?.first as? HKQuantitySample)?.quantity.doubleValue(for: unit)
                continuation.resume(returning: value)
            }
            healthKitStore.execute(query)
        }
    }

    // MARK: - Activity-load source abstraction (2026-06-28, SHADOW)

    /// Local epoch-day index — mirrors AAPS `DailyStepHistoryTracker.dayIndex`.
    private func dayIndex(_ date: Date, _ offsetMs: Double) -> Int {
        Int((date.timeIntervalSince1970 * 1000.0 + offsetMs) / 86_400_000.0)
    }

    /// Canonical source id for an `HKSource` — prefer its name (Apple Watch / iPhone carry the device
    /// name; Garmin's name "Garmin Connect" and bundle both contain "garmin").
    private func canonicalId(_ source: HKSource) -> String {
        StepSourceResolver.canonical(source.name.isEmpty ? source.bundleIdentifier : source.name)
    }

    /// Per-source COMPLETED-day step totals over `days` days + today-by-source, via one
    /// statistics-collection query split by source. HealthKit is the persistent per-source store, so
    /// the multi-source history is rebuilt each refresh (no app-side persistence needed).
    private func fetchStepsBySource(days: Int, now: Date)
    async -> (multi: ActivityLoadTracker.MultiSourceHistory, todayBySource: [String: Int], todayIndex: Int)
    {
        guard let stepType else { return (.init(), [:], 0) }
        let cal = Calendar.current
        let offsetMs = Double(cal.timeZone.secondsFromGMT(for: now)) * 1000.0
        let todayIndex = dayIndex(now, offsetMs)
        let anchor = cal.startOfDay(for: now)
        let start = cal.date(byAdding: .day, value: -days, to: anchor) ?? anchor
        var interval = DateComponents()
        interval.day = 1
        return await withCheckedContinuation { continuation in
            let predicate = HKQuery.predicateForSamples(withStart: start, end: now)
            let query = HKStatisticsCollectionQuery(
                quantityType: stepType,
                quantitySamplePredicate: predicate,
                options: [.cumulativeSum, .separateBySource],
                anchorDate: anchor,
                intervalComponents: interval
            )
            query.initialResultsHandler = { _, collection, _ in
                var perSource: [String: [ActivityLoadTracker.DailyStepTotal]] = [:]
                var todayBySource: [String: Int] = [:]
                collection?.enumerateStatistics(from: start, to: now) { stats, _ in
                    let di = self.dayIndex(stats.startDate, offsetMs)
                    for src in stats.sources ?? [] {
                        guard let qty = stats.sumQuantity(for: src) else { continue }
                        let steps = Int(qty.doubleValue(for: .count()))
                        if steps <= 0 { continue }
                        let canon = self.canonicalId(src)
                        if di < todayIndex {
                            perSource[canon, default: []].append(.init(dayIndex: di, steps: steps, source: canon))
                        } else {
                            todayBySource[canon, default: 0] += steps
                        }
                    }
                }
                var multi = ActivityLoadTracker.MultiSourceHistory()
                for (src, totals) in perSource {
                    multi = ActivityLoadTracker.mergeSource(multi, source: src, totals: totals, todayIndex: todayIndex)
                }
                continuation.resume(returning: (multi, todayBySource, todayIndex))
            }
            healthKitStore.execute(query)
        }
    }

    /// Canonical step sources that produced steps in the last `minutes` minutes — the "fresh" set.
    private func freshStepSources(minutes: Double, now: Date) async -> Set<String> {
        guard let stepType else { return [] }
        return await withCheckedContinuation { continuation in
            let predicate = HKQuery.predicateForSamples(withStart: now.addingTimeInterval(-minutes * 60), end: now)
            let query = HKStatisticsQuery(
                quantityType: stepType,
                quantitySamplePredicate: predicate,
                options: [.cumulativeSum, .separateBySource]
            ) { _, stats, _ in
                var fresh = Set<String>()
                for src in stats?.sources ?? [] {
                    if let qty = stats?.sumQuantity(for: src), qty.doubleValue(for: .count()) > 0 {
                        fresh.insert(self.canonicalId(src))
                    }
                }
                continuation.resume(returning: fresh)
            }
            healthKitStore.execute(query)
        }
    }

    /// Recent HR samples tagged with their source, for `HrSourceResolver` (visibility only).
    private func fetchHrSourceReadings(since: Date, now: Date) async -> [HrSourceResolver.Reading] {
        guard let hrType else { return [] }
        return await withCheckedContinuation { continuation in
            let predicate = HKQuery.predicateForSamples(withStart: since, end: now)
            let query = HKSampleQuery(
                sampleType: hrType, predicate: predicate,
                limit: HKObjectQueryNoLimit, sortDescriptors: nil
            ) { _, samples, _ in
                let readings = (samples as? [HKQuantitySample] ?? []).map { s in
                    HrSourceResolver.Reading(device: s.sourceRevision.source.name, timestamp: s.endDate)
                }
                continuation.resume(returning: readings)
            }
            healthKitStore.execute(query)
        }
    }

    // MARK: - Motion, and the night from Health's sleep (Trio additions)

    /// Movement the step counts miss, and stillness they can't prove: running or cycling is exercise without its steps
    /// (a bike shows almost none), and any movement holds the inactivity raise off, as a car ride is not rest.
    static func withMotion(_ result: ActivityResult, motion: BoostMotion, activityPct: Double, inBed: Bool) -> ActivityResult {
        if motion >= .cycling, !result.exerciseActive, !inBed {
            return ActivityResult(state: .active, profilePercent: activityPct, targetBgMgdl: 150, exerciseActive: true)
        }
        if motion >= .automotive, result.state == .inactive {
            return ActivityResult(state: .normal, profilePercent: 100, targetBgMgdl: nil, exerciseActive: false)
        }
        return result
    }

    /// The current activity and anything more active that began in the last 10 minutes.
    private func currentMotion(now: Date) async -> BoostMotion {
        guard CMMotionActivityManager.isActivityAvailable(), CMMotionActivityManager.authorizationStatus() != .denied else {
            return .unknown
        }
        return await withCheckedContinuation { continuation in
            motionManager.queryActivityStarting(from: now.addingTimeInterval(-60 * 60), to: now, to: .main) { activities, _ in
                continuation.resume(returning: BoostMotion.latest(activities ?? [], now: now))
            }
        }
    }

    struct HealthNight: Equatable {
        var startMinute: Int
        var wakeMinute: Int
        var nights: Int
    }

    /// The last 28 nights of Health sleep, read once a day while Health is readable (kept while it is not).
    private func healthSleepNight(now: Date) async -> HealthNight? {
        let today = Calendar.current.startOfDay(for: now)
        if let cached = healthNight, cached.day == today { return cached.night }
        guard let sleepType = HKObjectType.categoryType(forIdentifier: .sleepAnalysis) else { return nil }
        let asleep: Set<Int> = [
            HKCategoryValueSleepAnalysis.asleepUnspecified.rawValue, HKCategoryValueSleepAnalysis.asleepCore.rawValue,
            HKCategoryValueSleepAnalysis.asleepDeep.rawValue, HKCategoryValueSleepAnalysis.asleepREM.rawValue
        ]
        let samples: [HKCategorySample]? = await withCheckedContinuation { continuation in
            let query = HKSampleQuery(
                sampleType: sleepType,
                predicate: HKQuery.predicateForSamples(withStart: today.addingTimeInterval(-28 * 86400), end: now),
                limit: HKObjectQueryNoLimit,
                sortDescriptors: nil
            ) { _, samples, error in
                continuation.resume(returning: error == nil ? samples as? [HKCategorySample] ?? [] : nil)
            }
            healthKitStore.execute(query)
        }
        guard let samples else { return healthNight?.night }
        let night = Self.healthNight(samples.filter { asleep.contains($0.value) }.map { ($0.startDate, $0.endDate) })
        healthNight = (today, night)
        return night
    }

    /// Asleep periods merged across gaps under 90 minutes; each night's longest block of 3 hours or more; the circular
    /// mean of their starts and ends, from 7 nights on (as many as the detector's own learning needs).
    static func healthNight(_ periods: [(start: Date, end: Date)], calendar: Calendar = .current) -> HealthNight? {
        var blocks: [(start: Date, end: Date)] = []
        for period in periods.sorted(by: { $0.start < $1.start }) {
            if let last = blocks.last, period.start.timeIntervalSince(last.end) < 90 * 60 {
                blocks[blocks.count - 1].end = max(last.end, period.end)
            } else {
                blocks.append(period)
            }
        }
        // a night runs from noon to noon
        let byNight = Dictionary(grouping: blocks.filter { $0.end.timeIntervalSince($0.start) >= 3 * 3600 }) {
            calendar.startOfDay(for: $0.start.addingTimeInterval(-12 * 3600))
        }
        let nights = byNight.values
            .compactMap { $0.max { $0.end.timeIntervalSince($0.start) < $1.end.timeIntervalSince($1.start) } }
        guard nights.count >= SleepHistoryTracker.minSessionsForLearned else { return nil }
        func minute(_ date: Date) -> Int {
            let parts = calendar.dateComponents([.hour, .minute], from: date)
            return (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
        }
        guard let start = SleepHistoryTracker.circularMean(nights.map { minute($0.start) }),
              let wake = SleepHistoryTracker.circularMean(nights.map { minute($0.end) })
        else { return nil }
        return HealthNight(startMinute: start, wakeMinute: wake, nights: nights.count)
    }
}

extension BoostMotion {
    init(_ activity: CMMotionActivity) {
        self = activity.running ? .running : activity.cycling ? .cycling : activity.walking ? .walking
            : activity.automotive ? .automotive : activity.stationary ? .stationary : .unknown
    }

    /// The current activity, or anything more active that began in the last 10 minutes.
    static func latest(_ activities: [CMMotionActivity], now: Date) -> BoostMotion {
        let confident = activities.filter { $0.confidence != .low }
        let recent = confident.filter { now.timeIntervalSince($0.startDate) <= 10 * 60 }
        return ([confident.last].compactMap { $0 } + recent).map(BoostMotion.init).max() ?? .unknown
    }
}
