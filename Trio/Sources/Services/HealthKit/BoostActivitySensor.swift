import CoreMotion
import Foundation
import HealthKit
import os

/// How long one Health or Core Motion read may take before it counts as failed. Below the 5 s the loop waits for the
/// whole refresh, so one silent read does not cost the loop its snapshot.
let boundedReadLimit: TimeInterval = 3

/// One Health or Core Motion read. Their callback sometimes never comes, and the loop waits for it, so after `limit`
/// the read counts as failed and returns `fallback`, what a locked iPhone gives. A later answer is ignored.
func boundedRead<T>(
    _ name: String,
    orElse fallback: T,
    limit: TimeInterval = boundedReadLimit,
    _ start: (@escaping (T) -> Void) -> Void
) async -> T {
    await withCheckedContinuation { continuation in
        let answered = OSAllocatedUnfairLock(initialState: false)
        let isFirst = { answered.withLock { done in
            defer { done = true }
            return !done
        } }
        DispatchQueue.global().asyncAfter(deadline: .now() + limit) {
            guard isFirst() else { return }
            warning(.healthKit, "Boost activity: no answer in \(Int(limit)) s from the read of \(name), went on without it")
            continuation.resume(returning: fallback)
        }
        start { value in
            if isFirst() { continuation.resume(returning: value) }
        }
    }
}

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

    // Serialize refreshes. The launch, Health-permission and loop refreshes each
    // call refresh() on their own Task; without serialization two concurrent runs read the
    // same previous snapshot, advance the sleep/recovery state machines independently, and
    // the last writer wins — silently dropping a machine transition. Chaining each refresh
    // after the previous one makes the prev-read → step → snapshot-write atomic. The lock
    // only guards the brief chain swap, never an `await`.
    private let refreshLock = NSLock()
    private var refreshChain: Task<BoostRecoveryTarget?, Never>?
    // Whether any valid HR arrived in the last day (AAPS Boost 6.3.3). Touched only inside the
    // serialized performRefresh; the day's query runs at most every 30 min.
    private var hrFeedCheckedAt: Date = .distantPast
    private var hrFeedPresentCached = true
    /// The last activity state read from data rather than a gap, for `heldOverGap`. In memory, so a restart falls
    /// back at once.
    private var lastKnownActivity: (result: ActivityResult, at: Date)?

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

    /// Builds before 17 December 2026 registered hourly background delivery for step and heart-rate observers; it
    /// persists across launches until disabled.
    func stopBackgroundDelivery() {
        for type in [stepType, hrType].compactMap({ $0 }) {
            healthKitStore.disableBackgroundDelivery(for: type) { _, _ in }
        }
    }

    /// Request HealthKit READ access for Boost's activity inputs (steps, heart rate, resting HR).
    /// The reads return nothing until read access is granted, and the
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
    /// activity-load telemetry; the watch reads today only. `targets` is read when it is needed, after the Health reads.
    /// Returns the recovery temp target to start when exercise has just ended; starting it is the caller's.
    func refresh(
        preferences: Preferences,
        feeds: BoostStepFeeds? = nil,
        stepHistoryDays: Int = ActivityLoadTracker.Const.windowDays,
        targets: @escaping @Sendable() async -> BoostTargets
    ) async -> BoostRecoveryTarget? {
        refreshLock.lock()
        let previous = refreshChain
        let task = Task { [weak self] () -> BoostRecoveryTarget? in
            _ = await previous?.value
            return await self?.performRefresh(
                prefs: preferences, feeds: feeds ?? BoostStepFeeds(), stepHistoryDays: stepHistoryDays, targets: targets
            )
        }
        refreshChain = task
        refreshLock.unlock()
        return await task.value
    }

    private func performRefresh(
        prefs: Preferences,
        feeds: BoostStepFeeds,
        stepHistoryDays: Int,
        targets: @Sendable() async -> BoostTargets
    ) async -> BoostRecoveryTarget? {
        let now = Date()
        let nowMs = now.timeIntervalSince1970 * 1000.0
        // Minutes of heart rate averaged for exercise classification (AAPS ApsBoostHrWindowMinutes).
        let hrWindow = Int(d(prefs.boostHrWindowMinutes))

        async let steps5Task = sumSteps(since: now.addingTimeInterval(-300), now: now)
        async let steps15Task = sumSteps(since: now.addingTimeInterval(-900), now: now)
        async let steps30Task = sumSteps(since: now.addingTimeInterval(-1800), now: now)
        async let steps60Task = sumSteps(since: now.addingTimeInterval(-3600), now: now)
        async let restingTask = latestQuantity(restingHRType, unit: bpmUnit, since: now.addingTimeInterval(-7 * 86400), now: now)
        // Raw HR samples for the sleep detector: it computes its own duration-weighted average
        // AND freshness/drought from per-sample timestamps, filtering to its own windows. The fetch reaches back
        // restHrWindowMin, or the averaging window where that is longer, for the classifier's heart rate. Drought
        // beyond it is carried by lastFreshHrSampleMs.
        async let hrReadingsTask = fetchHrReadings(
            since: now.addingTimeInterval(-Double(max(Self.restHrWindowMin, hrWindow) + 1) * 60), now: now
        )

        let stepSums = await [steps5Task, steps15Task, steps30Task, steps60Task]
        // A failed read is what HealthKit returns while the iPhone is locked. The windows then read 0,
        // which is not evidence of rest, so the inactivity raise is withheld (AAPS StepFeed).
        let healthRead = !stepSums.contains(nil)
        // Four step sources, blended as AAPS blends its phone and wear feeds: each window is the largest of them, so
        // a source can only add movement, and the steps count as available when any of them was read (StepFeed).
        // The extra feeds dose since the 3 Dec 2026 device log: the pedometer read on all 53 locked refreshes
        // and, where Health was also read, usually agreed with it (largest gaps 65 against 47 and 176 against
        // 699, Health's coarse samples falling across the window edge). That log had no watch or Garmin data.
        let extraFeedsDose = Self.extraStepFeedsDose
        let watchDoses = extraFeedsDose || Self.watchFeedDoses
        let blend = Self.blendSteps(
            health: stepSums,
            pedometer: feeds.pedometerWindows.map { $0.map(Double.init) },
            watch: feeds.watchWindows.map { $0.map(Double.init) },
            garmin: feeds.garminWindows,
            extraFeedsDose: extraFeedsDose,
            pedometerLive: feeds.pedometerLive,
            watchReliable: feeds.watchReliable,
            garminUsable: feeds.garminUsable,
            watchDoses: watchDoses
        )
        let stepsAvailable = blend.available
        let steps5 = Int(blend.windows[0])
        let steps15 = Int(blend.windows[1])
        let steps30 = blend.windows[2]
        let steps60 = Int(blend.windows[3])
        var restingHr = await restingTask ?? 0
        var hrReadings = await hrReadingsTask
        let healthHr15 = hrReadings.filter { $0.timestampMs > nowMs - 15 * 60000 }.count
        let healthNewest = hrReadings.map(\.timestampMs).max().map { Date(timeIntervalSince1970: $0 / 1000) }
        // The watch's heart rates, sent over the watch connection, joined to Health's: the same samples once the phone
        // syncs, so deduplicated, but the only ones while the iPhone is locked. Each carries the time it was measured,
        // so stale values leave the windows by themselves.
        if watchDoses {
            hrReadings = Self.mergeHr(hrReadings, feeds.watchHeartRates.filter { $0.date <= now }.map {
                SleepHrReading(timestampMs: $0.date.timeIntervalSince1970 * 1000.0, beatsPerMinute: $0.bpm, durationMs: 1000.0)
            })
        }
        // Dark with nothing in the last 30 minutes, whatever the averaging window.
        if extraFeedsDose, !hrReadings.contains(where: { $0.timestampMs >= nowMs - 30 * 60000 }),
           !feeds.garminHeartRates.isEmpty
        {
            hrReadings = feeds.garminHeartRates.map {
                SleepHrReading(timestampMs: $0.endMs, beatsPerMinute: $0.bpm, durationMs: 1000.0)
            }
        }
        let classifierHr = Self.restHr(hrReadings, nowMs: nowMs, windowMin: hrWindow)
        let avgHr = classifierHr.avg
        let latestHr = classifierHr.latest
        if watchDoses, restingHr == 0, let watchResting = feeds.watchResting,
           now.timeIntervalSince(watchResting.date) <= 7 * 86400
        {
            restingHr = watchResting.bpm
        }
        let motion = await currentMotion(now: now)
        // Health's recorded sleep moves the night window only when that setting is on.
        let night = prefs.boostHealthNightWindow ? await healthSleepNight(now: now) : nil

        let prev = BoostActivityStore.shared.snapshot

        // 1) Activity classification — thresholds from user settings.
        // With "Heart-rate values from Health" the resting heart rate is the 28-day median of Health's
        // (BoostStepCalibration), so one day's reading does not move the zones. Off, the learned daytime value, else
        // the setting, as in AAPS (hrLearnedDaytimeBpmCached ?: hrRestingBpm).
        let history = BoostSleepHistoryStore.load()
        let agg = SleepHistoryTracker.aggregate(history, offsetAt: { ms in
            Double(TimeZone.current.secondsFromGMT(for: Date(timeIntervalSince1970: ms / 1000))) * 1000.0
        })
        let settingResting = d(prefs.boostHrRestingBpm)
        let resting = prefs.boostHealthHeartRate ? settingResting : agg.daytimeHrBpm.map(Double.init) ?? settingResting
        var thresholds = ActivityThresholds(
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
        // With activity targets off every state's target is 0, none, so neither dosing nor the status sheet has one.
        let targetsOn = prefs.boostActivityTargetsEnabled
        thresholds.activeTarget = targetsOn ? d(prefs.boostActivityTarget) : 0
        thresholds.vigorousPct = d(prefs.boostVigorousPct)
        thresholds.vigorousTarget = targetsOn ? d(prefs.boostVigorousTarget) : 0
        thresholds.strengthPct = d(prefs.boostStrengthPct)
        thresholds.strengthTarget = targetsOn ? d(prefs.boostStrengthTarget) : 0
        thresholds.custom = prefs.boostCustomActivities.map {
            var state = $0
            if !targetsOn { state.target = 0 }
            return state
        }
        // 2) Sleep state machine — uses the LEARNED night window + resting HR once enough
        // sessions exist (AAPS SleepHistoryTracker.aggregate → effective values feed the
        // detector; the night-mode clock window itself stays configured). Below the learning
        // threshold these fall back to the configured night window and resting HR setting.
        let configNightStart = prefs.boostNightStartMinute
        let configNightEnd = prefs.boostNightEndMinute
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
        let effectiveResting = agg.restingHrBpm.map(Double.init) ?? settingResting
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
                preSleepLeadMin: Int(d(prefs.boostPreSleepLeadMin)),
                sleepHysteresisMin: Int(d(prefs.boostSleepHysteresisMin)),
                wakeHrHysteresisMin: Int(d(prefs.boostWakeHrHysteresisMin)),
                freshHrWindowMin: Self.hrFreshWindowMin,
                mlMealLikely: BoostActivityStore.shared.loopSignals.mlMealLikely,
                nowMs: nowMs,
                autoBySleep: prefs.boostNightModeAutoBySleep,
                // The watch's own day total (AAPS passes the wear total here), else Health's.
                stepsToday: watchSeries == "watch" ? feeds.watchToday ?? -1
                    : watchSeries == "garmin" ? feeds.garminToday ?? -1 : stepsTodayCumulative,
                // The iPhone's pedometer reads on a locked phone (2026-12-06: read all night, 0 steps), so it serves the
                // sleep detector: without it a night with no watch feed and Health locked had no step source, the
                // lie-in was off, and sleep ended at night end while still asleep.
                stepsTodayPhone: feeds.pedometerToday ?? -1,
                // The lie-in hold, as AAPS passes it since Boost 6.3.2.
                sleepInStepsThreshold: Int(d(prefs.boostSleepInSteps)),
                sleepInWindowMin: Int(d(prefs.boostSleepInHours) * 60),
                hrFeedPresent: hrFeed,
                // As AAPS StepFeed.availableForLieIn (bb8c3305ea): a feed counts for 30 minutes after its last read,
                // since sleep cannot restart after night end, so one dark cycle would end the lie-in for good.
                stepsAvailable: healthRead || feeds.pedometerRecentlyRead ||
                    (extraFeedsDose && feeds.garminToday != nil) ||
                    (watchDoses && feeds.watchToday != nil),
                cycleSpacingMinutes: BoostActivityStore.shared.loopSignals.cadenceMinutes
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
            holdMin: BoostV5Adapter.sleepBoundaryHoldMin(prefs)
        )
        let inBed = sleepSignals.detectorAsleep
        // Morning lie-in, computed locally from this cycle's steps rather than from the stored
        // snapshot (which is the previous cycle's). The window runs from the configured night end to
        // sleepInHours after the learned one (AAPS 6.4.1, LieIn.window).
        let lieInWindow = LieIn.window(
            configuredEnd: configNightEnd, learnedEnd: effectiveNightEnd, sleepInMin: Int(d(prefs.boostSleepInHours) * 60)
        )
        // Steps taken inside the window that reach the lie-in setting end the failsafe for the morning
        // (AAPS 6.4.1). Each source is judged at the time its windows end: Health and the pedometer now,
        // the Garmin face at its newest counter reading (up to 12 min old), the watch at its newest minute.
        let pedo = feeds.pedometerWindows
        var lieInCounts = [LieIn.StepCount(
            endMs: nowMs,
            steps15: max(stepSums[1] ?? 0, extraFeedsDose ? Double(pedo[1] ?? 0) : 0),
            steps60: max(stepSums[3] ?? 0, extraFeedsDose ? Double(pedo[3] ?? 0) : 0)
        )]
        if extraFeedsDose, let age = feeds.garminAgeMs {
            // The face's own clock stamps its readings, so a clock ahead of the phone can shift the windows later
            // by up to that error (isLive bounds it at 12 min); capping at now keeps them out of the future.
            lieInCounts.append(LieIn.StepCount(
                endMs: min(nowMs, nowMs - age), steps15: feeds.garminWindows[1] ?? 0, steps60: feeds.garminWindows[3] ?? 0
            ))
        }
        // the watch doses here with watchFeedDoses, so its steps can clear the lie-in too
        if watchDoses, let watchEnd = feeds.watchStepsEndAt {
            lieInCounts.append(LieIn.StepCount(
                endMs: watchEnd.timeIntervalSince1970 * 1000,
                steps15: Double(feeds.watchWindows[1] ?? 0),
                steps60: Double(feeds.watchWindows[3] ?? 0)
            ))
        }
        // The first steps that clear it set the wake time; later steps do not move it (AAPS 6.4.3).
        if !LieIn.wokeThisMorning(
            nowMs: nowMs, nowMinuteOfDay: nowMinute, learnedEnd: effectiveNightEnd,
            lastWakeMs: BoostActivityStore.lastGenuineWakeMs
        ), LieIn.clearedBySteps(
            stepsAvailable: stepsAvailable, nowMs: nowMs, nowMinuteOfDay: nowMinute, window: lieInWindow,
            sleepInSteps: d(prefs.boostSleepInSteps), counts: lieInCounts
        ) {
            BoostActivityStore.lastGenuineWakeMs = nowMs
        }
        // The lie-in as the inactivity hold reads it, ended by a genuine wake as for the gate (AAPS 6.4.3).
        let lieIn = LieIn.active(
            stepsAvailable: stepsAvailable, nowMs: nowMs, nowMinuteOfDay: nowMinute, window: lieInWindow,
            learnedEnd: effectiveNightEnd, steps60: Double(steps60), sleepInSteps: d(prefs.boostSleepInSteps),
            lastWakeMs: BoostActivityStore.lastGenuineWakeMs
        )
        // Frozen-HR guard (AAPS 220d747d4d). A run of bit-identical readings across the
        // averaging window is a stuck sensor value, not a heartbeat. Trusting a stuck elevated value
        // mis-fires resistance every cycle. Pass 0, which the classifier reads as no HR signal: no
        // HR-driven modifier, and with HR integration on the inactivity raise is withheld, since a
        // stuck value is not evidence of rest (AAPS a33752c9aa #12).
        let hrFrozen = ActivityClassifier.isHrWindowFrozen(
            readings: hrReadings, nowMs: nowMs, windowMinutes: hrWindow
        )
        if hrFrozen {
            debug(.healthKit, "Boost activity: HR window frozen at \(avgHr) bpm — treating HR as unavailable")
        }
        // The Boost gate as the loop will see it (AAPS a33752c9aa #11). Classification runs whatever
        // it says; only the inactivity raise, which adds insulin, needs it open.
        // The raise stays closed under Boost's own recovery target (AAPS 6.4.0) and, since 6.4.4, for the whole
        // recovery window and on the cycle an exercise bout ends, read from the last cycle's state.
        // The target as the loop applies it, which can be an older one that was replaced without a cancel
        // (loopTempTarget). Read on the clock of this moment, not the refresh's start: a target set while the
        // HealthKit reads above were in flight must count, as it will for the determination that follows.
        let boostTargets = await targets()
        let runningTempTarget = BoostV5Adapter.loopTempTarget(boostTargets.tempTargets, now: Date())
        let ownRecoveryTt = RecoveryTarget.boostOwnActive(
            recoveryEnabled: prefs.boostPostExerciseEnabled, nowMs: nowMs,
            windowEndMs: prev?.recoveryState?.recoveryWindowEndMs ?? 0,
            activeTtStartMs: runningTempTarget.map { $0.createdAt.timeIntervalSince1970 * 1000 },
            boostTtStartMs: BoostActivityStore.boostRecoveryTtStartMs
        )
        // A high temp or override target switches Boost off, and with it the raise, as AAPS closes boostActive
        // before the classifier. Until 15 December 2026 the monitor did not apply the high-target rule, so the
        // raise could apply under a person's own high target while Boost's tiers were off.
        let highTarget = BoostGate.highTargetClosesBoost(
            allowWithHighTt: prefs.boostAllowWithHighTt,
            tempTargetMgdl: runningTempTarget.flatMap { tt in
                tt.targetTop.map { d(($0 + (tt.targetBottom ?? $0)) / 2) }
            },
            overrideTargetMgdl: boostTargets.overrideTargetMgdl,
            normalTargetMgdl: d(prefs.boostDynIsfNormalTarget),
            boostRecoveryTt: ownRecoveryTt
        )
        let raiseGateOpen = RecoveryTarget.inactivityRaiseGateOpen(
            boostActive: BoostGate.isOpen(
                nightSleepPeriod: sleepSignals.nightSleepPeriod,
                inNightWindow: inNightWindow,
                v6Active: prefs.boostMode == .active,
                detectorSleeping: sleepSignals.detectorSleeping
            ) && !lieIn && !highTarget,
            boostRecoveryTt: ownRecoveryTt,
            recoveryEnabled: prefs.boostPostExerciseEnabled,
            recoveryWindowEndMs: prev?.recoveryState?.recoveryWindowEndMs ?? 0,
            boutRunning: prev?.recoveryState?.wasExerciseActive ?? false,
            nowMs: nowMs
        )
        let activityInputs = ActivityInputs(
            steps5: steps5, steps15: steps15, steps30: Int(steps30), steps60: steps60,
            avgHeartRate: hrFrozen ? 0 : avgHr,
            inNightWindow: inNightWindow, asleep: inBed, sleepInActive: lieIn,
            raiseGateOpen: raiseGateOpen,
            stepsAvailable: stepsAvailable,
            thresholds: thresholds
        )
        let classified = ActivityClassifier.classify(activityInputs)
        let previousDebounce = prev.flatMap { now.timeIntervalSince($0.updatedAt) <= 900 ? $0.activityDebounce : nil }
        let read = ActivityClassifier.withCustom(
            Self.withMotion(
                classified, motion: motion, activityPct: thresholds.activityPct, target: thresholds.activeTarget, inBed: inBed
            ),
            inputs: activityInputs, motion: motion, previous: previousDebounce?.shown
        )
        // Steadied across refreshes (ActivityDebouncer): states that add insulin are confirmed first and end at once,
        // exercise ends slowly. A snapshot over 15 minutes old starts the timers afresh.
        let debounce = ActivityDebouncer.step(
            raw: read,
            steps15: steps15,
            thresholds: thresholds,
            previous: previousDebounce,
            nowMs: nowMs
        )
        let steadied = debounce.shown
        let activity = Self.heldOverGap(
            steadied, lastKnown: lastKnownActivity, now: now,
            raiseAllowed: raiseGateOpen && !inBed && !inNightWindow
        )
        if !Self.isDataGap(steadied.state) { lastKnownActivity = (steadied, now) }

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
            // On the cycle exercise ends the state is no longer an exercise state, so the type that sizes the
            // window, scale and target offset is the last active one (AAPS lastExerciseStateAtTransition).
            exerciseType: activity.exerciseActive ? activity.state.rawValue : prev?.exerciseState ?? activity.state.rawValue,
            config: PostExerciseConfig(
                recoveryHours: d(prefs.boostPostExerciseHours),
                recoveryTargetMgdl: d(prefs.boostPostExerciseTarget),
                recoveryScale: d(prefs.boostPostExerciseScale),
                minDurationMin: Int(d(prefs.boostPostExerciseMinDuration)),
                enabled: prefs.boostPostExerciseEnabled
            ),
            state: prev?.recoveryState ?? RecoveryState()
        )

        // 3b) Boost's own recovery temp target (AAPS 6.4.0), asked for when a recovery window opens, unless the person
        // has a temp target or an override running: their decision overrides Boost's (owner, 15 Dec 2026).
        // The previous snapshot must be recent: after the app was killed mid-exercise, the first refresh hours
        // later reads the stored "was exercising" flag and opens a window, and a target set then is not for
        // exercise that has just ended.
        var recoveryTarget: BoostRecoveryTarget?
        if prefs.boostMode == .active, prev?.isFresh(at: now) ?? false,
           recovery.newState.recoveryWindowEndMs > (prev?.recoveryState?.recoveryWindowEndMs ?? 0),
           recovery.newState.recoveryWindowEndMs > nowMs
        {
            let current = await targets()
            if RecoveryTarget.shouldSet(
                tempTargetRunning: BoostV5Adapter.loopTempTarget(current.tempTargets, now: Date()) != nil,
                overrideRunning: current.overrideRunning
            ) {
                recoveryTarget = BoostRecoveryTarget(
                    startMs: nowMs, endMs: recovery.newState.recoveryWindowEndMs,
                    targetMgdl: d(prefs.boostPostExerciseTarget) + recovery.newState.activeRecoveryTargetOffset
                )
            } else {
                debug(.healthKit, "Boost post-exercise: a temp target or override is running, so Boost sets none")
            }
        }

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

        var snap = BoostActivitySnapshot(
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
        snap.reasoning = Self.reasoning(
            thresholds: thresholds, steps: [steps5, steps15, Int(steps30), steps60], stepSums: stepSums,
            stepsAvailable: stepsAvailable, avgHr: avgHr, hrFrozen: hrFrozen, hrReadings: hrReadings, nowMs: nowMs,
            exclusion: inNightWindow ? "night window" : inBed ? "in bed" : lieIn ? "morning lie-in" : nil,
            raiseGateOpen: raiseGateOpen, motion: read == classified ? nil : motion,
            heldFrom: activity == steadied ? nil : steadied.state,
            night: (configNightStart, configNightEnd, nowMinute), sleepCap: effectiveResting * SleepStateConstants
                .sleepHrMultiplier, sleep: sleep,
            sources: [
                .init(
                    name: "iPhone (Health)", steps60: stepSums[3], heartRates: healthRead ? healthHr15 : nil, doses: true,
                    updated: healthRead ? healthNewest : nil
                ),
                .init(
                    name: "iPhone pedometer", steps60: feeds.pedometerWindows[3].map(Double.init), heartRates: nil,
                    doses: extraFeedsDose, updated: feeds.pedometerLastRead
                ),
                .init(
                    name: "Apple Watch", steps60: feeds.watchWindows[3].map(Double.init),
                    heartRates: feeds.watchHeartRates.filter { $0.date > now.addingTimeInterval(-15 * 60) }.count,
                    doses: watchDoses, updated: feeds.watchLastReading
                )
            ]
        )
        // The Apple Watch keeps the night window open while it reads the person awake; without its data the window wins.
        // One refresh's reading opens the gate only once it has held for BoostGate.watchAwakeHoldMin.
        let watchHr15 = watchDoses
            ? feeds.watchHeartRates.filter {
                $0.date > now.addingTimeInterval(-Double(BoostGate.watchAwakeWindowMin) * 60) && $0.date <= now
            }.map(\.bpm)
            : []
        let watchSteps15 = watchDoses ? feeds.watchWindows[1] : nil
        let watchReading = BoostGate.watchAwake(heartRates: watchHr15, restingBpm: effectiveResting, steps15: watchSteps15)
        let held = BoostGate.watchAwakeHeld(
            reading: watchReading,
            since: prev?.watchAwakeSince.map { $0.timeIntervalSince1970 * 1000 },
            previousRefreshMs: prev.map { $0.updatedAt.timeIntervalSince1970 * 1000 },
            nowMs: nowMs
        )
        let watchAwake = held.awake
        snap.watchAwake = watchAwake
        snap.watchAwakeSince = held.since.map { Date(timeIntervalSince1970: $0 / 1000) }
        snap.customName = activity.customName
        snap.activityInputs = activityInputs
        snap.activityDebounce = debounce
        if let wait = Self.steadiedNote(read: read, shown: steadied, debounce: debounce, thresholds: thresholds, nowMs: nowMs) {
            snap.reasoning?.activity.append(BoostActivityReasoning.Check(title: "Steadied", detail: wait, met: true))
        }
        snap.motion = motion
        if inNightWindow {
            let hr = watchHr15.isEmpty ? "no heart rate" : "\(Int(watchHr15.reduce(0, +) / Double(watchHr15.count))) bpm"
            snap.reasoning?.sleep.append(BoostActivityReasoning.Check(
                title: "Apple Watch reads awake",
                detail: "\(hr), awake above \(Int(effectiveResting * SleepStateConstants.wakeHrMultiplier)) · "
                    + "\(watchSteps15.map(String.init) ?? "no") steps in 15 min, awake from \(SleepStateConstants.wakeStepFloor)"
                    + (watchReading && !watchAwake ? " · held \(BoostGate.watchAwakeHoldMin) min before it counts" : ""),
                met: watchAwake
            ))
        }
        BoostActivityStore.shared.snapshot = snap

        debug(
            .healthKit,
            "BoostActivitySensor: steps5/15/30/60=\(steps5)/\(steps15)/\(Int(steps30))/\(steps60) motion=\(motion) night=\(night.map { "health \($0.startMinute)-\($0.wakeMinute)" } ?? "detector") hr=\(Int(latestHr)) rhr=\(Int(restingHr)) state=\(activity.customName ?? activity.state.rawValue)\(activity == read ? "" : " held(\(read.state.rawValue))") asleep=\(asleep) postEx=\(recovery.inRecoveryWindow) gate=\(raiseGateOpen)\(watchAwake ? " watchAwake" : watchReading ? " watchAwake(holding)" : "")\(sleepSignals.boundaryHold ? " boundaryHold" : "")\(stepsAvailable ? "" : " steps:UNAVAILABLE") health=\(healthRead ? "read" : "locked") feeds=\(extraFeedsDose ? "dose" : watchDoses ? "watch" : "shadow") hk60=\(stepSums[3].map { String(Int($0)) } ?? "-") \(feeds.note)"
        )
        debug(
            .healthKit,
            "BoostActivitySource: step=\(stepRes.active ?? "none") [\(stepRes.note)] base=\(load.baselineSteps.map { String(Int($0)) } ?? "nil") ratio=\(load.ratio.map { String(format: "%.2f", $0) } ?? "nil") wouldΔISF=\(load.wouldDeltaIsfPct.map { String(format: "%.1f", $0) } ?? "nil")% bridge=\(bridgeNote) hr=\(hrRes.active ?? "none") [\(hrRes.note)]"
        )
        return recoveryTarget
    }

    /// Whether the phone pedometer, the Apple Watch and the Garmin face reach dosing (steps and heart rate).
    static let extraStepFeedsDose = true

    /// The Apple Watch's own feed (steps and heart rate over the watch connection) doses even with
    /// `extraStepFeedsDose` off. Health's readings come from the same watch, so on a locked iPhone it fills the
    /// windows Health cannot.
    static let watchFeedDoses = true

    /// Heart rate this old still counts when the last 15 min hold none: an Apple Watch at rest writes one every 5 to
    /// 20 min, and with HR integration on a gap read as no evidence of rest, so the inactivity raise flapped.
    static let restHrWindowMin = 30

    /// How long a data gap (`stepsUnknown`, `hrUnavailable`) keeps the last state read from data: two loops.
    static let gapHoldMin = 10

    /// Health's heart rates with the watch's added, one per second, in time order.
    static func mergeHr(_ health: [SleepHrReading], _ watch: [SleepHrReading]) -> [SleepHrReading] {
        var seen = Set(health.map { Int64(($0.timestampMs / 1000).rounded()) })
        let added = watch.filter { seen.insert(Int64(($0.timestampMs / 1000).rounded())).inserted }
        return (health + added).sorted { $0.timestampMs < $1.timestampMs }
    }

    /// The heart rate the classifier reads: the mean and latest of the last `windowMin` min, else the latest within
    /// `restHrWindowMin`, else 0, which it reads as none. A fresh elevated value still ends the inactivity raise at once.
    static func restHr(_ readings: [SleepHrReading], nowMs: Double, windowMin: Int = 15) -> (avg: Double, latest: Double) {
        let valid = readings.filter { $0.isValid && $0.timestampMs <= nowMs }.sorted { $0.timestampMs < $1.timestampMs }
        if let last = valid.last, let avg = SleepStateDetector.averageHr(valid, nowMs: nowMs, windowMinutes: windowMin) {
            return (avg, last.beatsPerMinute)
        }
        guard let last = valid.last, last.timestampMs > nowMs - Double(restHrWindowMin) * 60000 else { return (0, 0) }
        return (last.beatsPerMinute, last.beatsPerMinute)
    }

    /// The checks behind this refresh's states, in the order the classifier and the detector make them.
    static func reasoning(
        thresholds t: ActivityThresholds, steps: [Int], stepSums: [Double?], stepsAvailable: Bool, avgHr: Double,
        hrFrozen: Bool, hrReadings: [SleepHrReading], nowMs: Double, exclusion: String?, raiseGateOpen: Bool,
        motion: BoostMotion?, heldFrom: ExerciseState?, night: (start: Int, end: Int, now: Int), sleepCap: Double,
        sleep: SleepDetectorState, sources: [BoostActivityReasoning.Source]
    ) -> BoostActivityReasoning {
        typealias Check = BoostActivityReasoning.Check
        let windows = zip([5, 15, 30, 60], zip(steps, [t.steps5, t.steps15, t.steps30, t.steps60])).map {
            (minutes: $0, steps: $1.0, threshold: $1.1)
        }.filter { $0.threshold > 0 }
        let nearest = windows.max { Double($0.steps) / Double($0.threshold) < Double($1.steps) / Double($1.threshold) }
        let zone = avgHr > 0 ? ActivityClassifier.karvonenZone(hr: avgHr, rest: t.hrRestingBpm, max: t.hrMaxBpm) : nil
        let fresh = hrReadings.filter {
            $0.isValid && $0.timestampMs > nowMs - Double(hrFreshWindowMin) * 60000 && $0.timestampMs <= nowMs
        }.count
        func clock(_ minute: Int) -> String { String(format: "%02d:%02d", minute / 60, minute % 60) }

        var activity = [
            Check(
                title: "Steps readable",
                detail: !stepSums.contains(nil) ? "Health" : stepsAvailable ? "Apple Watch, iPhone locked" : "iPhone locked",
                met: stepsAvailable
            ),
            Check(
                title: "Exercise",
                detail: nearest.map { "\($0.steps) of \($0.threshold) steps in \($0.minutes) min" } ?? "off",
                met: windows.contains { $0.steps > $0.threshold }
            ),
            Check(
                title: "Little movement",
                detail: "\(steps[3]) steps in 60 min, inactive below \(t.inactivitySteps)",
                met: stepsAvailable && steps[3] < t.inactivitySteps
            ),
            Check(title: "Daytime and up", detail: exclusion ?? "", met: exclusion == nil)
        ]
        if t.hrIntegrationEnabled {
            activity.append(Check(
                title: "Heart rate at rest",
                detail: hrFrozen ? "stuck at \(Int(avgHr)) bpm"
                    : zone.map { "\(Int(avgHr)) bpm, resting \(t.hrRestingBpm), zone \($0)" } ?? "none in \(restHrWindowMin) min",
                met: !hrFrozen && (zone ?? 99) < 2
            ))
        }
        activity.append(Check(title: "Boost gate open", detail: raiseGateOpen ? "" : "closed", met: raiseGateOpen))
        if let motion { activity.append(Check(title: "Motion", detail: "\(motion)", met: true)) }
        if let heldFrom {
            activity.append(Check(
                title: "Data gap bridged", detail: "\(heldFrom.rawValue), kept up to \(gapHoldMin) min", met: true
            ))
        }

        // The configured window: the one Boost's gate, night mode and the inactivity exclusion read. The detector's
        // learned times only shift when it may call sleep, so they are left out here.
        let sleepChecks = [
            Check(
                title: "Night window",
                detail: "\(clock(night.start))–\(clock(night.end))",
                met: NightMode.minuteInWindow(now: night.now, start: night.start, end: night.end)
            ),
            Check(
                title: "Heart rate low",
                detail: avgHr > 0 ? "\(Int(avgHr)) bpm, asleep below \(Int(sleepCap))" : "none",
                met: avgHr > 0 && avgHr <= sleepCap
            ),
            Check(
                title: "Heart-rate feed",
                detail: "\(fresh) of \(SleepStateConstants.hrReliableMinSamples) readings in \(hrFreshWindowMin) min",
                met: fresh >= SleepStateConstants.hrReliableMinSamples
            ),
            Check(
                title: "Still",
                detail: "\(steps[1]) steps in 15 min, still below \(SleepStateConstants.sleepStepCeiling)",
                met: steps[1] < SleepStateConstants.sleepStepCeiling
            )
        ]
        #if os(watchOS)
            let device = "watch"
        #else
            let device = "phone"
        #endif
        return BoostActivityReasoning(
            activity: activity, sleep: sleepChecks, sleepEntry: sleep.state == .sleeping ? sleep.sleepEntryReason : nil,
            sources: sources, device: device
        )
    }

    /// What the debouncer holds back this refresh, for the loop status sheet; nil when the reading stands.
    static func steadiedNote(
        read: ActivityResult,
        shown: ActivityResult,
        debounce: ActivityDebouncer.State,
        thresholds: ActivityThresholds,
        nowMs: Double
    ) -> String? {
        guard read.state != shown.state, !isDataGap(read.state) else { return nil }
        let elapsed = Int((nowMs - debounce.rawSinceMs) / 60000)
        if ActivityDebouncer.isExerciseState(shown.state) {
            return "exercise holds until \(ActivityDebouncer.exerciseExitMin) min under \(thresholds.steps15 / 2) steps in 15 min"
        }
        switch read.state {
        case .inactive: return "inactive after \(max(ActivityDebouncer.inactiveEntryMin - elapsed, 1)) more min still"
        case .resistance: return "strength training after \(max(ActivityDebouncer.strengthEntryMin - elapsed, 1)) more min"
        default: return nil
        }
    }

    static func isDataGap(_ state: ExerciseState) -> Bool { state == .stepsUnknown || state == .hrUnavailable }

    /// A state that only says data is missing keeps the last state read from data for `gapHoldMin`, then falls back
    /// (AAPS falls back at once, so each missing sample flipped the inactivity raise and the ISF). Any state read
    /// from data replaces it at once, and the inactivity raise is not carried where it is no longer allowed.
    static func heldOverGap(
        _ result: ActivityResult, lastKnown: (result: ActivityResult, at: Date)?, now: Date, raiseAllowed: Bool
    ) -> ActivityResult {
        guard isDataGap(result.state), let lastKnown, now.timeIntervalSince(lastKnown.at) <= Double(gapHoldMin) * 60,
              raiseAllowed || lastKnown.result.state != .inactive
        else { return result }
        return lastKnown.result
    }

    /// The detector counts its 3 reliable heart rates over the last 3 loops (AAPS: 10 min). An Apple Watch at rest
    /// writes one about every 5 min, so in 10 min it rarely reached 3, and sitting still from 90 min before night
    /// start read as sleep whatever the heart rate.
    static let hrFreshWindowMin = 15

    /// The step windows Boost reads (5, 15, 30, 60 min) blended from its sources as AAPS blends phone and wear: each
    /// the largest of them, so a source can only add movement; a window a source could not read adds nothing. The
    /// steps are available, which allows the inactivity raise, when Health was read whole or, with the extra feeds
    /// dosing, the pedometer was read, the watch is current and worn on its motion chip, or the Garmin face is usable.
    /// Pure, so the rule is tested without HealthKit.
    static func blendSteps(
        health: [Double?], pedometer: [Double?], watch: [Double?], garmin: [Double?], extraFeedsDose: Bool,
        pedometerLive: Bool, watchReliable: Bool, garminUsable: Bool, watchDoses: Bool = false
    ) -> (windows: [Double], available: Bool) {
        let watchIn = extraFeedsDose || watchDoses
        let windows = (0 ..< 4).map { i in
            max(
                health[i] ?? 0,
                extraFeedsDose ? (pedometer[i] ?? 0) : 0,
                watchIn ? (watch[i] ?? 0) : 0,
                extraFeedsDose ? (garmin[i] ?? 0) : 0
            )
        }
        let healthRead = !health.contains(nil)
        return (
            windows,
            healthRead || (extraFeedsDose && (pedometerLive || garminUsable)) || (watchIn && watchReliable)
        )
    }

    /// Any error but `errorNoData`, which is how HealthKit reports a window with no samples (0 steps).
    /// A locked iPhone gives `errorDatabaseInaccessible`. `HealthKit.` because Trio has its own HKError.
    static func stepReadFailed(_ error: Error?) -> Bool {
        guard let error = error as NSError? else { return false }
        return error.domain != HKErrorDomain || error.code != HealthKit.HKError.Code.errorNoData.rawValue
    }

    /// Apple's daily resting heart rates and each day's highest heart rate over the `days` days to the last midnight,
    /// for `BoostStepCalibration`; nil when the read failed (a locked iPhone).
    func heartRateHistory(days: Int, now: Date) async -> (resting: [Double], dailyMax: [Double])? {
        guard let hrType, let restingHRType else { return nil }
        let end = Calendar.current.startOfDay(for: now)
        guard let start = Calendar.current.date(byAdding: .day, value: -days, to: end) else { return nil }
        let predicate = HKQuery.predicateForSamples(withStart: start, end: end)
        let resting: [Double]? = await boundedRead("resting heart rates", orElse: nil, limit: 5) { finish in
            healthKitStore.execute(HKSampleQuery(
                sampleType: restingHRType, predicate: predicate, limit: HKObjectQueryNoLimit, sortDescriptors: nil
            ) { _, samples, error in
                finish(
                    error == nil
                        ? (samples as? [HKQuantitySample] ?? []).map { $0.quantity.doubleValue(for: self.bpmUnit) } : nil
                )
            })
        }
        let dailyMax: [Double]? = await boundedRead("daily highest heart rates", orElse: nil, limit: 5) { finish in
            let query = HKStatisticsCollectionQuery(
                quantityType: hrType, quantitySamplePredicate: predicate, options: .discreteMax,
                anchorDate: start, intervalComponents: DateComponents(day: 1)
            )
            query.initialResultsHandler = { _, collection, error in
                guard let collection, error == nil else { return finish(nil) }
                var maxima: [Double] = []
                collection.enumerateStatistics(from: start, to: end) { stats, _ in
                    if let top = stats.maximumQuantity()?.doubleValue(for: self.bpmUnit) { maxima.append(top) }
                }
                finish(maxima)
            }
            healthKitStore.execute(query)
        }
        guard let resting, let dailyMax else { return nil }
        return (resting, dailyMax)
    }

    /// Health's steps in 5-minute bins from local midnight `days` days ago to the last midnight, for
    /// `BoostStepCalibration`; nil when the read failed (a locked iPhone).
    /// ponytail: a day is 288 bins, so the two days a year with a clock change shift by an hour; harmless for percentiles.
    func stepBins(days: Int, now: Date) async -> [Double]? {
        guard let stepType else { return nil }
        let end = Calendar.current.startOfDay(for: now)
        guard let start = Calendar.current.date(byAdding: .day, value: -days, to: end) else { return nil }
        return await boundedRead("step bins", orElse: nil, limit: 5) { finish in
            let query = HKStatisticsCollectionQuery(
                quantityType: stepType,
                quantitySamplePredicate: HKQuery.predicateForSamples(withStart: start, end: end),
                options: .cumulativeSum,
                anchorDate: start,
                intervalComponents: DateComponents(minute: 5)
            )
            query.initialResultsHandler = { _, collection, error in
                guard let collection, !Self.stepReadFailed(error) else { return finish(nil) }
                var bins = [Double](repeating: 0, count: days * 288)
                collection.enumerateStatistics(from: start, to: end) { stats, _ in
                    let i = Int(stats.startDate.timeIntervalSince(start) / 300)
                    if bins.indices.contains(i) { bins[i] = stats.sumQuantity()?.doubleValue(for: .count()) ?? 0 }
                }
                finish(bins)
            }
            healthKitStore.execute(query)
        }
    }

    /// nil when the read failed.
    private func sumSteps(since: Date, now: Date) async -> Double? {
        guard let stepType else { return 0 }
        return await boundedRead("steps", orElse: nil) { finish in
            let predicate = HKQuery.predicateForSamples(withStart: since, end: now)
            let query = HKStatisticsQuery(
                quantityType: stepType,
                quantitySamplePredicate: predicate,
                options: .cumulativeSum
            ) { _, stats, error in
                if Self.stepReadFailed(error) {
                    finish(nil)
                } else {
                    finish(stats?.sumQuantity()?.doubleValue(for: .count()) ?? 0)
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
        return await boundedRead("heart rate feed", orElse: nil) { finish in
            let query = HKSampleQuery(
                sampleType: hrType,
                predicate: HKQuery.predicateForSamples(withStart: since, end: now),
                limit: 1,
                sortDescriptors: nil
            ) { _, samples, error in
                finish(error == nil ? !(samples ?? []).isEmpty : nil)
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
        return await boundedRead("heart rates", orElse: []) { finish in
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
                finish(readings)
            }
            healthKitStore.execute(query)
        }
    }

    /// HR sample BPM values over an arbitrary [since, to] window — used at a SLEEPING→AWAKE
    /// transition to summarise the just-ended sleep period (and the preceding awake period) into
    /// p10s for SleepHistoryTracker. Empty if no HR access / no samples.
    private func fetchHrBpms(since: Date, to: Date) async -> [Double] {
        guard let hrType, to > since else { return [] }
        return await boundedRead("sleep heart rates", orElse: []) { finish in
            let predicate = HKQuery.predicateForSamples(withStart: since, end: to)
            let query = HKSampleQuery(
                sampleType: hrType, predicate: predicate,
                limit: HKObjectQueryNoLimit, sortDescriptors: nil
            ) { _, samples, _ in
                let bpms = (samples as? [HKQuantitySample] ?? []).map { $0.quantity.doubleValue(for: self.bpmUnit) }
                finish(bpms)
            }
            healthKitStore.execute(query)
        }
    }

    private func latestQuantity(_ type: HKQuantityType?, unit: HKUnit, since: Date, now: Date) async -> Double? {
        guard let type else { return nil }
        return await boundedRead("latest value", orElse: nil) { finish in
            let predicate = HKQuery.predicateForSamples(withStart: since, end: now)
            let sort = NSSortDescriptor(key: HKSampleSortIdentifierEndDate, ascending: false)
            let query = HKSampleQuery(
                sampleType: type,
                predicate: predicate,
                limit: 1,
                sortDescriptors: [sort]
            ) { _, samples, _ in
                let value = (samples?.first as? HKQuantitySample)?.quantity.doubleValue(for: unit)
                finish(value)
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
        return await boundedRead("steps by source", orElse: (.init(), [:], todayIndex)) { finish in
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
                finish((multi, todayBySource, todayIndex))
            }
            healthKitStore.execute(query)
        }
    }

    /// Canonical step sources that produced steps in the last `minutes` minutes — the "fresh" set.
    private func freshStepSources(minutes: Double, now: Date) async -> Set<String> {
        guard let stepType else { return [] }
        return await boundedRead("fresh step sources", orElse: []) { finish in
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
                finish(fresh)
            }
            healthKitStore.execute(query)
        }
    }

    /// Recent HR samples tagged with their source, for `HrSourceResolver` (visibility only).
    private func fetchHrSourceReadings(since: Date, now: Date) async -> [HrSourceResolver.Reading] {
        guard let hrType else { return [] }
        return await boundedRead("heart rate sources", orElse: []) { finish in
            let predicate = HKQuery.predicateForSamples(withStart: since, end: now)
            let query = HKSampleQuery(
                sampleType: hrType, predicate: predicate,
                limit: HKObjectQueryNoLimit, sortDescriptors: nil
            ) { _, samples, _ in
                let readings = (samples as? [HKQuantitySample] ?? []).map { s in
                    HrSourceResolver.Reading(device: s.sourceRevision.source.name, timestamp: s.endDate)
                }
                finish(readings)
            }
            healthKitStore.execute(query)
        }
    }

    // MARK: - Motion, and the night from Health's sleep (Trio additions)

    /// Movement the step counts miss, and stillness they can't prove: running or cycling is exercise without its steps
    /// (a bike shows almost none), and any movement holds the inactivity raise off, as a car ride is not rest.
    static func withMotion(
        _ result: ActivityResult, motion: BoostMotion, activityPct: Double, target: Double? = nil, inBed: Bool
    ) -> ActivityResult {
        if motion >= .cycling, !result.exerciseActive, !inBed {
            return ActivityResult(
                state: .active, profilePercent: activityPct, targetBgMgdl: target == 0 ? nil : target ?? 150, exerciseActive: true
            )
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
        return await boundedRead("motion", orElse: .unknown) { finish in
            motionManager.queryActivityStarting(from: now.addingTimeInterval(-60 * 60), to: now, to: .main) { activities, _ in
                finish(BoostMotion.latest(activities ?? [], now: now))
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
        let samples: [HKCategorySample]? = await boundedRead("sleep", orElse: nil) { finish in
            let query = HKSampleQuery(
                sampleType: sleepType,
                predicate: HKQuery.predicateForSamples(withStart: today.addingTimeInterval(-28 * 86400), end: now),
                limit: HKObjectQueryNoLimit,
                sortDescriptors: nil
            ) { _, samples, error in
                finish(error == nil ? samples as? [HKCategorySample] ?? [] : nil)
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
