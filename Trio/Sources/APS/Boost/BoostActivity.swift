import Foundation

/// Boost's plugin layer before the algorithm: steps, heart rate and sleep turned into an activity state, a profile
/// percentage and a target (github.com/Diabettech/Boost, AGPL-3.0: `HrActivityCalculator.kt`, `StepFeed.kt`,
/// `NightWindow.kt`, `SleepStateDetector.kt`, `classifyBoostActivity` in `OpenAPSBoostPlugin.kt`).
/// Stage 3 runs it in the shadow: logged and shown, never applied.
///
/// Left out: the learned sleep window and resting rate (`SleepHistoryTracker`, configured values instead), the
/// pre-window shadow, night mode (off by default in Boost) and post-exercise recovery (off by default).
enum BoostActivity {
    /// Boost's defaults, the ones the page doesn't change.
    enum Defaults {
        static let inactivitySteps = 500
        static let inactivityPct = 130.0
        static let activityPct = 80.0
        static let activitySteps = (m5: 420, m15: 800, m30: 1200, m60: 1800)
        static let sleepInSteps = 250
        static let sleepInMinutes = 120
        static let hrWindowMinutes = 15
        static let sleepHysteresisMinutes = 10
        static let wakeHysteresisMinutes = 5
        static let preSleepLeadMinutes = 60
    }

    struct Settings: Codable, Equatable {
        var nightStartMinute = 22 * 60
        var nightEndMinute = 7 * 60
        var hrResting = 60
        var hrMax = 180
        /// Boost's "heart rate integration": classifies exercise from heart rate as well as steps. The sleep
        /// detector reads heart rate either way.
        var useHeartRate = false
        var stressDetection = false
        var hrWindowMinutes = Defaults.hrWindowMinutes
        var inactivitySteps = Defaults.inactivitySteps
        var inactivityPct = Defaults.inactivityPct
        var activityPct = Defaults.activityPct
        var activitySteps5 = Defaults.activitySteps.m5
        var activitySteps15 = Defaults.activitySteps.m15
        var activitySteps30 = Defaults.activitySteps.m30
        var activitySteps60 = Defaults.activitySteps.m60
        var sleepInMinutes = Defaults.sleepInMinutes
        var sleepInSteps = Defaults.sleepInSteps
        var preSleepLeadMinutes = Defaults.preSleepLeadMinutes
        var sleepHysteresisMinutes = Defaults.sleepHysteresisMinutes
        var wakeHysteresisMinutes = Defaults.wakeHysteresisMinutes

        init() {}

        /// Travels in the loan snapshot the watch keeps on disk: a field it doesn't have keeps Boost's default.
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            func read<T: Decodable>(_ key: CodingKeys, _ value: inout T) {
                if let decoded = try? c.decodeIfPresent(T.self, forKey: key) { value = decoded }
            }
            read(.nightStartMinute, &nightStartMinute)
            read(.nightEndMinute, &nightEndMinute)
            read(.hrResting, &hrResting)
            read(.hrMax, &hrMax)
            read(.useHeartRate, &useHeartRate)
            read(.stressDetection, &stressDetection)
            read(.hrWindowMinutes, &hrWindowMinutes)
            read(.inactivitySteps, &inactivitySteps)
            read(.inactivityPct, &inactivityPct)
            read(.activityPct, &activityPct)
            read(.activitySteps5, &activitySteps5)
            read(.activitySteps15, &activitySteps15)
            read(.activitySteps30, &activitySteps30)
            read(.activitySteps60, &activitySteps60)
            read(.sleepInMinutes, &sleepInMinutes)
            read(.sleepInSteps, &sleepInSteps)
            read(.preSleepLeadMinutes, &preSleepLeadMinutes)
            read(.sleepHysteresisMinutes, &sleepHysteresisMinutes)
            read(.wakeHysteresisMinutes, &wakeHysteresisMinutes)
        }

        /// The Boost page's keys; a missing key is Boost's default.
        enum Key {
            static let enabled = "BoostShadow.activity"
            static let nightStart = "BoostShadow.nightStart"
            static let nightEnd = "BoostShadow.nightEnd"
            static let hrResting = "BoostShadow.hrResting"
            static let hrMax = "BoostShadow.hrMax"
            static let useHeartRate = "BoostShadow.useHeartRate"
            static let stressDetection = "BoostShadow.stressDetection"
            static let hrWindowMinutes = "BoostShadow.hrWindowMinutes"
            static let inactivitySteps = "BoostShadow.inactivitySteps"
            static let inactivityPct = "BoostShadow.inactivityPct"
            static let activityPct = "BoostShadow.activityPct"
            static let activitySteps5 = "BoostShadow.activitySteps5"
            static let activitySteps15 = "BoostShadow.activitySteps15"
            static let activitySteps30 = "BoostShadow.activitySteps30"
            static let activitySteps60 = "BoostShadow.activitySteps60"
            static let sleepInMinutes = "BoostShadow.sleepInMinutes"
            static let sleepInSteps = "BoostShadow.sleepInSteps"
            static let preSleepLeadMinutes = "BoostShadow.preSleepLeadMinutes"
            static let sleepHysteresisMinutes = "BoostShadow.sleepHysteresisMinutes"
            static let wakeHysteresisMinutes = "BoostShadow.wakeHysteresisMinutes"
        }

        static var isEnabled: Bool { UserDefaults.standard.bool(forKey: Key.enabled) }

        static var stored: Settings {
            let d = UserDefaults.standard
            var s = Settings()
            func read(_ key: String, _ value: inout Int) { value = d.object(forKey: key) as? Int ?? value }
            func read(_ key: String, _ value: inout Double) { value = d.object(forKey: key) as? Double ?? value }
            read(Key.nightStart, &s.nightStartMinute)
            read(Key.nightEnd, &s.nightEndMinute)
            read(Key.hrResting, &s.hrResting)
            read(Key.hrMax, &s.hrMax)
            s.useHeartRate = d.bool(forKey: Key.useHeartRate)
            s.stressDetection = d.bool(forKey: Key.stressDetection)
            read(Key.hrWindowMinutes, &s.hrWindowMinutes)
            read(Key.inactivitySteps, &s.inactivitySteps)
            read(Key.inactivityPct, &s.inactivityPct)
            read(Key.activityPct, &s.activityPct)
            read(Key.activitySteps5, &s.activitySteps5)
            read(Key.activitySteps15, &s.activitySteps15)
            read(Key.activitySteps30, &s.activitySteps30)
            read(Key.activitySteps60, &s.activitySteps60)
            read(Key.sleepInMinutes, &s.sleepInMinutes)
            read(Key.sleepInSteps, &s.sleepInSteps)
            read(Key.preSleepLeadMinutes, &s.preSleepLeadMinutes)
            read(Key.sleepHysteresisMinutes, &s.sleepHysteresisMinutes)
            read(Key.wakeHysteresisMinutes, &s.wakeHysteresisMinutes)
            return s
        }
    }

    struct HeartRate: Codable, Equatable {
        var date: Date
        var bpm: Double
    }

    /// Core Motion's classification, ranked so the more active of two devices wins.
    enum Motion: Int, Codable, Comparable {
        case unknown
        case stationary
        case automotive
        case walking
        case cycling
        case running
        static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }
        /// Moving under one's own power.
        var isExercise: Bool { self == .walking || self == .cycling || self == .running }
    }

    /// What the watch sends with every CGM reading: its heart rate (one value a minute), steps and motion.
    struct WatchSensors: Codable, Equatable {
        static let messageKey = "boostWatchSensors"
        /// Older than this, the watch doesn't count.
        static let freshFor: TimeInterval = 10 * 60

        var at: Date
        var heartRates: [HeartRate]
        var steps5: Int?
        var steps15: Int?
        var steps30: Int?
        var steps60: Int?
        var stepsToday: Int?
        var motion: Motion?
    }

    /// One loop's sensor readings; nil where the source gave nothing.
    struct Readings: Equatable {
        var steps5: Int?
        var steps15: Int?
        var steps30: Int?
        var steps60: Int?
        /// Today's totals: the phone's pedometer, and Health (which includes the watch's steps).
        var stepsTodayPhone: Int?
        var stepsTodayHealth: Int?
        /// The last 30 minutes.
        var heartRates: [HeartRate] = []
        /// Any heart rate in the last 24 hours.
        var heartRateFeed = false
        /// The most active of the devices' motion classifications.
        var motion: Motion?
        /// The watch's numbers were fresh and taken in.
        var fromWatch = false
        /// The usual night from the watch's sleep records in Health; it takes the place of the detector's own.
        var healthNight: BoostAdaptive.HealthNight?

        /// The more active device wins: the larger step counts, every heart rate, the more active motion. The watch
        /// counts only while fresh.
        mutating func merge(_ watch: WatchSensors?, now: Date) {
            guard let watch, now.timeIntervalSince(watch.at) <= WatchSensors.freshFor else { return }
            func larger(_ a: Int?, _ b: Int?) -> Int? { [a, b].compactMap { $0 }.max() }
            steps5 = larger(steps5, watch.steps5)
            steps15 = larger(steps15, watch.steps15)
            steps30 = larger(steps30, watch.steps30)
            steps60 = larger(steps60, watch.steps60)
            stepsTodayHealth = larger(stepsTodayHealth, watch.stepsToday)
            let known = Set(heartRates.map { Int($0.date.timeIntervalSince1970 / 60) })
            heartRates = (heartRates + watch.heartRates.filter { !known.contains(Int($0.date.timeIntervalSince1970 / 60)) })
                .sorted { $0.date < $1.date }
            if !watch.heartRates.isEmpty { heartRateFeed = true }
            motion = [motion, watch.motion].compactMap { $0 }.max()
            fromWatch = true
        }

        var stepsAvailable: Bool { steps15 != nil }
        var stepsFeed: String {
            let sources = switch (stepsTodayPhone != nil, stepsTodayHealth != nil) {
            case (true, true): "phone+health"
            case (true, false): "phone"
            case (false, true): "health"
            case (false, false): "none"
            }
            return sources + (fromWatch ? "+watch" : "")
        }
    }

    // MARK: - Heart rate (HrActivityCalculator)

    enum HrZone: Int, Codable, Comparable {
        case none
        case veryLight
        case light
        case moderate
        case hard
        case max
        static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }
    }

    enum Confidence: String, Codable { case high, medium, low }

    enum ExerciseState: String, Codable {
        case vigorousAerobic
        case moderateAerobic
        case lightAerobic
        case resistance
        case stress
        case resting
        case inactive
    }

    struct HrResult: Equatable {
        var exerciseState: ExerciseState
        var zone: HrZone
        var averageBpm: Double?
        var confidence: Confidence
    }

    /// Heart rate samples in Health are instants, so each counts once (Boost weights by duration).
    static func averageHeartRate(_ readings: [HeartRate], now: Date, windowMinutes: Int) -> Double? {
        let cutoff = now.addingTimeInterval(-Double(windowMinutes) * 60)
        let window = readings.filter { $0.date > cutoff && $0.date <= now }
        guard !window.isEmpty else { return nil }
        return window.map(\.bpm).reduce(0, +) / Double(window.count)
    }

    static func zone(bpm: Double, hrMax: Int, hrResting: Int) -> HrZone {
        let reserve = Double(max(hrMax - hrResting, 1))
        switch (bpm - Double(hrResting)) / reserve * 100 {
        case ..<30: return .veryLight
        case ..<40: return .light
        case ..<60: return .moderate
        case ..<80: return .hard
        default: return .max
        }
    }

    static func classifyHeartRate(
        _ readings: [HeartRate],
        now: Date,
        windowMinutes: Int,
        hrMax: Int,
        hrResting: Int,
        steps15: Int,
        stressDetection: Bool
    ) -> HrResult {
        let unavailable = HrResult(exerciseState: .resting, zone: .none, averageBpm: nil, confidence: .low)
        guard let average = averageHeartRate(readings, now: now, windowMinutes: windowMinutes) else { return unavailable }
        let cutoff = now.addingTimeInterval(-Double(windowMinutes) * 60)
        let window = readings.filter { $0.date > cutoff && $0.date <= now }
        // a stuck sensor repeats one value
        if window.count >= 4, window.map(\.bpm).min() == window.map(\.bpm).max() { return unavailable }

        let zone = zone(bpm: average, hrMax: hrMax, hrResting: hrResting)
        let highSteps = steps15 >= 300
        let moderateSteps = steps15 >= 100
        let lowSteps = steps15 < 30
        let (state, confidence): (ExerciseState, Confidence) = switch true {
        case highSteps && zone >= .moderate: (.vigorousAerobic, .high)
        case moderateSteps && zone >= .light: (.moderateAerobic, highSteps || zone >= .moderate ? .high : .medium)
        case !lowSteps && zone <= .light: (.lightAerobic, .medium)
        case !moderateSteps && zone >= .moderate && zone <= .hard: (.resistance, .medium)
        case stressDetection && lowSteps && zone >= .light && zone <= .moderate: (.stress, .low)
        case lowSteps && zone == .veryLight: (.inactive, .high)
        default: (.resting, .medium)
        }
        return HrResult(exerciseState: state, zone: zone, averageBpm: average, confidence: confidence)
    }

    // MARK: - Night window

    /// Whether `minute` (of the day) is in [start, end), wrapping past midnight.
    static func minuteInWrappedRange(_ minute: Int, start: Int, end: Int) -> Bool {
        guard start != end else { return false }
        return end > start ? (start ..< end).contains(minute) : minute >= start || minute < end
    }

    // MARK: - Sleep (SleepStateDetector)

    enum SleepState: String, Codable { case awake, preSleep, sleeping }

    struct StepSample: Codable, Equatable {
        var date: Date
        var steps: Int
    }

    struct SleepMemory: Codable, Equatable {
        var state: SleepState = .awake
        var sleepCandidateSince: Date?
        var wakeCandidateSince: Date?
        var enteredAt: Date = .distantPast
        var lastFreshHeartRate: Date?
        var stepSamples: [StepSample] = []
        var hrHighStreak = 0
        var phoneStepSamples: [StepSample] = []
    }

    struct SleepInputs {
        var now: Date
        var minuteOfDay: Int
        var heartRates: [HeartRate]
        var hrResting: Int
        var steps15: Int
        var mealLikely: Double?
        var nightStartMinute: Int
        var nightEndMinute: Int
        var stepsToday: Int?
        var stepsTodayPhone: Int?
        var heartRateFeed: Bool
        var hrWindowMinutes = 5
        var preSleepLeadMinutes = Defaults.preSleepLeadMinutes
        var sleepHysteresisMinutes = Defaults.sleepHysteresisMinutes
        var wakeHysteresisMinutes = Defaults.wakeHysteresisMinutes
        var droughtMinutes = 30
        var freshHrWindowMinutes = 10
        var sleepInSteps = Defaults.sleepInSteps
        var sleepInMinutes = Defaults.sleepInMinutes
    }

    struct SleepResult: Equatable {
        var memory: SleepMemory
        var transitioned: Bool
        /// "boundary" when the night window ended it; "steps", "hr_steps", "pw_steps", "pw_hr_steps" or "resume"
        /// for a genuine wake.
        var wakeReason: String?
    }

    static let wakeStepLookbackMinutes = 60
    static let scheduleToleranceMinutes = 90

    private static func minutes(_ from: Date, _ to: Date) -> Int { Int(to.timeIntervalSince(from) / 60) }

    private static func record(_ samples: inout [StepSample], now: Date, steps: Int) {
        samples.append(StepSample(date: now, steps: steps))
        let cutoff = now.addingTimeInterval(-Double(wakeStepLookbackMinutes) * 60)
        while samples.count >= 2, samples[1].date <= cutoff { samples.removeFirst() }
    }

    /// Steps added across the samples newer than `lookbackMinutes`; a day total that fell (midnight) adds nothing.
    static func stepGrowth(_ samples: [StepSample], now: Date, lookbackMinutes: Int) -> Int {
        let cutoff = now.addingTimeInterval(-Double(lookbackMinutes) * 60)
        var sum = 0
        for i in samples.indices.dropFirst() where samples[i].date > cutoff {
            sum += max(0, samples[i].steps - samples[i - 1].steps)
        }
        return sum
    }

    static func evaluateSleep(_ previous: SleepMemory, _ inputs: SleepInputs) -> SleepResult {
        let minute = inputs.minuteOfDay
        let now = inputs.now
        let averageHr = averageHeartRate(inputs.heartRates, now: now, windowMinutes: inputs.hrWindowMinutes)
        let sleepCap = Double(inputs.hrResting) * 1.15
        let wakeFloor = Double(inputs.hrResting) * 1.25
        let start = inputs.nightStartMinute
        let end = inputs.nightEndMinute
        func wrap(_ m: Int) -> Int { (m % 1440 + 1440) % 1440 }

        let inOuterWindow = minuteInWrappedRange(minute, start: start, end: end)
        let preSleepStart = wrap(start - inputs.preSleepLeadMinutes)
        let inPreSleep = minuteInWrappedRange(minute, start: preSleepStart, end: start)
        let sleepCandidateStart = inputs.heartRateFeed ? wrap(start - scheduleToleranceMinutes) : start
        let inSleepCandidateWindow = minuteInWrappedRange(minute, start: sleepCandidateStart, end: end)
        let nearScheduledWake = minuteInWrappedRange(minute, start: wrap(end - scheduleToleranceMinutes), end: end)
        let lieInEnd = inputs.sleepInMinutes > 0 ? wrap(end + inputs.sleepInMinutes) : end
        let inHoldWindow = minuteInWrappedRange(minute, start: sleepCandidateStart, end: lieInEnd)
        let inPreWindow = minuteInWrappedRange(minute, start: sleepCandidateStart, end: start)
        let inLieIn = inputs.sleepInMinutes > 0 && minuteInWrappedRange(minute, start: end, end: lieInEnd)

        var memory = previous
        var transitioned = false
        var wakeReason: String?

        let freshCutoff = now.addingTimeInterval(-Double(inputs.freshHrWindowMinutes) * 60)
        let fifteenMinutesAgo = now.addingTimeInterval(-15 * 60)
        let fresh = inputs.heartRates.filter { $0.date > freshCutoff && $0.date <= now }
        let freshIn15 = fresh.filter { $0.date >= fifteenMinutesAgo }.count
        let transmitting = freshIn15 >= 3
        if let newest = fresh.map(\.date).max(), newest > (memory.lastFreshHeartRate ?? .distantPast), transmitting {
            memory.lastFreshHeartRate = newest
        }
        let drought = memory.lastFreshHeartRate.map { minutes($0, now) } ?? Int.max
        let droughtEstablished = drought >= inputs.droughtMinutes

        if let steps = inputs.stepsToday { record(&memory.stepSamples, now: now, steps: steps) }
        if let steps = inputs.stepsTodayPhone { record(&memory.phoneStepSamples, now: now, steps: steps) }
        let stepsInLookback = max(
            stepGrowth(memory.stepSamples, now: now, lookbackMinutes: wakeStepLookbackMinutes),
            stepGrowth(memory.phoneStepSamples, now: now, lookbackMinutes: wakeStepLookbackMinutes)
        )
        let strongSteps = inputs.sleepInSteps > 0 ? inputs.sleepInSteps : 250
        memory.hrHighStreak = averageHr.map { $0 > wakeFloor } == true ? memory.hrHighStreak + 1 : 0

        let droughtQualifies = freshIn15 < 3 && droughtEstablished && inputs.steps15 < 50 && (inputs.mealLikely ?? 0) < 0.30
        let hrQualifies = averageHr.map { $0 <= sleepCap } == true && inputs.steps15 < 50 && (inputs.mealLikely ?? 0) < 0.30
        let qualifies = hrQualifies || droughtQualifies

        let priorDrought = previous.lastFreshHeartRate.map { minutes($0, now) } ?? Int.max
        let resumeBurst = freshIn15 >= 3 && priorDrought >= inputs.droughtMinutes
        let resumeCorroborated = nearScheduledWake || inLieIn || inputs.steps15 >= 20 || stepsInLookback >= 20

        func enter(_ state: SleepState, keepingSamples: Bool = true) {
            memory = SleepMemory(
                state: state,
                enteredAt: now,
                lastFreshHeartRate: memory.lastFreshHeartRate,
                stepSamples: keepingSamples ? memory.stepSamples : [],
                hrHighStreak: keepingSamples ? memory.hrHighStreak : 0,
                phoneStepSamples: keepingSamples ? memory.phoneStepSamples : []
            )
            transitioned = true
        }

        func trackSleepCandidate() {
            if let since = memory.sleepCandidateSince {
                if minutes(since, now) >= inputs.sleepHysteresisMinutes { enter(.sleeping) }
            } else {
                memory.sleepCandidateSince = now
            }
        }

        switch previous.state {
        case .awake:
            if inSleepCandidateWindow, qualifies {
                trackSleepCandidate()
            } else {
                memory.sleepCandidateSince = nil
            }
            if !transitioned, inPreSleep { enter(.preSleep) }

        case .preSleep:
            if stepsInLookback >= strongSteps {
                enter(.awake)
            } else if !inOuterWindow, !inPreSleep {
                enter(.awake)
            } else if qualifies, inputs.heartRateFeed || inSleepCandidateWindow {
                trackSleepCandidate()
            } else {
                memory.sleepCandidateSince = nil
            }

        case .sleeping:
            if !inHoldWindow {
                enter(.awake)
                wakeReason = "boundary"
            } else if resumeBurst, resumeCorroborated {
                enter(.awake)
                wakeReason = "resume"
            } else {
                let stepsConfirmWake = inputs.steps15 >= 100 || stepsInLookback >= 100
                let hrAboveWakeFloor = averageHr.map { $0 > wakeFloor } == true && memory.hrHighStreak >= 2
                let gentleWake = stepsConfirmWake && hrAboveWakeFloor && (nearScheduledWake || inLieIn)
                let strongStepsWake = stepsInLookback >= strongSteps
                    && (droughtEstablished || inLieIn || (nearScheduledWake && inputs.steps15 >= 100))
                let stepsSinceEntry = inPreWindow
                    ? stepGrowth(
                        memory.stepSamples,
                        now: now,
                        lookbackMinutes: min(max(minutes(memory.enteredAt, now), 0), wakeStepLookbackMinutes)
                    )
                    : 0
                let preWindowStepsWake = inPreWindow && stepsSinceEntry >= strongSteps
                let preWindowHrWake = inPreWindow && hrAboveWakeFloor && (inputs.steps15 >= 100 || stepsSinceEntry >= 100)
                if gentleWake || strongStepsWake || preWindowStepsWake || preWindowHrWake {
                    if let since = memory.wakeCandidateSince {
                        if minutes(since, now) >= inputs.wakeHysteresisMinutes {
                            enter(.awake, keepingSamples: false)
                            wakeReason = gentleWake ? "hr_steps" : strongStepsWake ? "steps" : preWindowHrWake ? "pw_hr_steps" :
                                "pw_steps"
                        }
                    } else {
                        memory.wakeCandidateSince = now
                    }
                } else {
                    memory.wakeCandidateSince = nil
                }
            }
        }
        return SleepResult(memory: memory, transitioned: transitioned, wakeReason: wakeReason)
    }

    // MARK: - Activity (classifyBoostActivity)

    struct Classification: Codable, Equatable {
        /// "ACTIVE", "VIGOROUS_AEROBIC", "RESISTANCE", "STRESS", "INACTIVE", "HR_UNAVAILABLE", "HR_ELEVATED",
        /// "steps-unknown" or "normal", as Boost logs them.
        var state: String
        var profilePercent: Int
        /// The target Boost would set, mg/dL; nil when it leaves oref's.
        var target: Double?
    }

    struct ClassificationInputs {
        var raiseGateOpen: Bool
        var isActive: Bool
        var hr: HrResult?
        var useHeartRate: Bool
        var stressDetection: Bool
        var inactivityEligible: Bool
        var stepsAvailable: Bool
        var tempTargetSet: Bool
        var profilePercent: Int
        var activityPct = Defaults.activityPct
        var inactivityPct = Defaults.inactivityPct
    }

    static func classify(_ i: ClassificationInputs) -> Classification {
        var profile = i.profilePercent
        var target: Double?
        func raiseTarget(_ value: Double) { if !i.tempTargetSet { target = value } }
        let activityTarget = 150.0
        let raisedTarget = 160.0
        let hr = i.hr
        let state: String

        if i.isActive {
            switch hr?.exerciseState {
            case .vigorousAerobic:
                state = "VIGOROUS_AEROBIC"
                if profile == 100 { profile = Int(max(i.activityPct - 10, 50)) }
                raiseTarget(activityTarget)
            case .resistance:
                state = "RESISTANCE"
                raiseTarget(raisedTarget)
            default:
                state = "ACTIVE"
                if profile == 100 { profile = Int(i.activityPct) }
                raiseTarget(activityTarget)
            }
        } else if i.inactivityEligible {
            if i.useHeartRate, (hr?.zone ?? .none) >= .moderate {
                state = "RESISTANCE"
                raiseTarget(raisedTarget)
            } else if i.stressDetection, hr?.exerciseState == .stress, hr?.confidence != .low {
                state = "STRESS"
                raiseTarget(raisedTarget)
            } else if i.useHeartRate, hr == nil || hr?.zone == HrZone.none || (hr?.zone ?? .none) >= .light {
                state = hr == nil ? "HR_UNAVAILABLE" : "HR_ELEVATED"
            } else if !i.raiseGateOpen {
                state = "normal"
            } else {
                state = "INACTIVE"
                profile = Int(i.inactivityPct)
            }
        } else if i.useHeartRate, hr?.exerciseState == .resistance, hr?.confidence != .low {
            state = "RESISTANCE"
            raiseTarget(raisedTarget)
        } else if i.stressDetection, hr?.exerciseState == .stress, hr?.confidence != .low {
            state = "STRESS"
            raiseTarget(raisedTarget)
        } else if !i.stepsAvailable {
            state = "steps-unknown"
        } else {
            state = "normal"
        }
        return Classification(state: state, profilePercent: profile, target: target)
    }

    /// The states V5 counts as exercising.
    static let exerciseStates: Set<String> = [
        "ACTIVE",
        "VIGOROUS_AEROBIC",
        "MODERATE_AEROBIC",
        "LIGHT_AEROBIC",
        "RESISTANCE",
        "STRESS"
    ]

    // MARK: - One loop

    /// What the shadow logs for a loop.
    struct Shadow: Codable, Equatable {
        var classification: Classification
        var sleep: SleepState
        /// Boost's gate: closed in the night window and while sleeping in.
        var gateOpen: Bool
        var steps15: Int?
        var steps60: Int?
        var stepsFeed: String
        var heartRate: Double?
        var hrZone: HrZone?
        /// Stage 7: the post-exercise recovery window is open (with recovery on).
        var inPostExerciseWindow: Bool?
        /// Stage 7: the night window and resting rate the detector used, learned within ±90 minutes of the
        /// configured window and from a week of nights.
        var nightStartMinute: Int?
        var nightEndMinute: Int?
        var restingHr: Int?
        /// "health" (the watch's sleep records), "learned" (the detector's own nights) or nil (the configured window).
        var nightSource: String?
        /// The larger of the phone's and Health's day total.
        var stepsToday: Int?
        var motion: Motion?

        var exerciseActive: Bool { exerciseStates.contains(classification.state) }
        var asleep: Bool { sleep == .sleeping }
    }

    /// The detector's state and the wakes the gate needs, kept between loops.
    struct Memory: Codable, Equatable {
        var sleep = SleepMemory()
        var lastBoundaryExit: Date?
        var lastGenuineWake: Date?
        /// Stage 7: the nights it learns the window and resting rate from.
        var history: BoostAdaptive.SleepHistory?
    }

    static func evaluate(
        readings: Readings,
        memory: inout Memory,
        settings: Settings,
        mealLikely: Double?,
        tempTargetSet: Bool,
        profilePercent: Int,
        now: Date,
        calendar: Calendar = .current
    ) -> Shadow {
        let parts = calendar.dateComponents([.hour, .minute], from: now)
        let minute = (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
        let steps15 = readings.steps15 ?? 0
        let steps60 = readings.steps60 ?? 0
        // Boost moves the window towards learned sleep: the start either way, the end only later
        let learned = BoostAdaptive.learned(memory.history ?? .init(), calendar: calendar)
        var settings = settings
        settings.nightStartMinute = BoostAdaptive.clampToBand(
            readings.healthNight?.startMinute ?? learned.nightStartMinute,
            configured: settings.nightStartMinute,
            allowEarlier: readings.heartRateFeed || readings.healthNight != nil
        )
        settings.nightEndMinute = BoostAdaptive.clampToBand(
            readings.healthNight?.wakeMinute ?? learned.wakeMinute,
            configured: settings.nightEndMinute,
            allowEarlier: false
        )
        let sleepResting = learned.restingHr ?? settings.hrResting
        let zoneResting = learned.daytimeHr ?? settings.hrResting
        let previousSleep = memory.sleep.state

        let sleep = evaluateSleep(memory.sleep, SleepInputs(
            now: now,
            minuteOfDay: minute,
            heartRates: readings.heartRates,
            hrResting: sleepResting,
            steps15: steps15,
            mealLikely: mealLikely,
            nightStartMinute: settings.nightStartMinute,
            nightEndMinute: settings.nightEndMinute,
            stepsToday: readings.stepsTodayHealth,
            stepsTodayPhone: readings.stepsTodayPhone,
            heartRateFeed: readings.heartRateFeed,
            preSleepLeadMinutes: settings.preSleepLeadMinutes,
            sleepHysteresisMinutes: settings.sleepHysteresisMinutes,
            wakeHysteresisMinutes: settings.wakeHysteresisMinutes,
            sleepInSteps: settings.sleepInSteps,
            sleepInMinutes: settings.sleepInMinutes
        ))
        memory.sleep = sleep.memory
        var history = memory.history ?? .init()
        BoostAdaptive.track(
            &history, previous: previousSleep, next: sleep.memory.state, wakeReason: sleep.wakeReason,
            heartRates: readings.heartRates, now: now
        )
        memory.history = history
        if sleep.wakeReason == "boundary" { memory.lastBoundaryExit = now }
        if ["steps", "hr_steps", "pw_steps", "pw_hr_steps"].contains(sleep.wakeReason) { memory.lastGenuineWake = now }

        // for one hysteresis period after the night window ended sleep, it still counts as sleep
        let hold = sleep.memory.state != .sleeping && memory.lastBoundaryExit.map {
            now >= $0 && now.timeIntervalSince($0) < Double(settings.sleepHysteresisMinutes + 5) * 60
        } == true
        let detectorAsleep = sleep.memory.state != .awake || hold
        let inNightWindow = minuteInWrappedRange(minute, start: settings.nightStartMinute, end: settings.nightEndMinute)

        let startOfDay = calendar.startOfDay(for: now)
        let nightEnd = startOfDay.addingTimeInterval(Double(settings.nightEndMinute) * 60)
        let sleepInActive = readings.stepsAvailable && now >= nightEnd
            && now < nightEnd.addingTimeInterval(Double(settings.sleepInMinutes) * 60) && steps60 < settings.sleepInSteps
        let genuineWakeThisMorning = memory.lastGenuineWake.map {
            $0 >= nightEnd.addingTimeInterval(-Double(scheduleToleranceMinutes) * 60)
        } == true
        let gateOpen = !inNightWindow && !(sleepInActive && !genuineWakeThisMorning)

        let hr = settings.useHeartRate
            ? classifyHeartRate(
                readings.heartRates,
                now: now,
                windowMinutes: settings.hrWindowMinutes,
                hrMax: settings.hrMax,
                hrResting: zoneResting,
                steps15: steps15,
                stressDetection: settings.stressDetection
            )
            : nil
        let usableHr = hr?.zone == HrZone.none ? nil : hr
        // running or cycling counts as exercise on any device, even with few steps (a bike)
        let isActive = (readings.steps5 ?? 0) > settings.activitySteps5 || steps15 > settings.activitySteps15
            || (readings.steps30 ?? 0) > settings.activitySteps30 || steps60 > settings.activitySteps60
            || readings.motion == .running || readings.motion == .cycling
        // the inactivity raise adds insulin: only when no device shows movement, in a car included
        let deviceMoving = readings.motion.map { $0 > .stationary } ?? false
        let inactivityEligible = readings.stepsAvailable && profilePercent == 100 && steps60 < settings.inactivitySteps
            && !sleepInActive && !detectorAsleep && !inNightWindow && !deviceMoving

        let classification = classify(ClassificationInputs(
            raiseGateOpen: gateOpen,
            isActive: isActive,
            hr: usableHr,
            useHeartRate: settings.useHeartRate,
            stressDetection: settings.stressDetection,
            inactivityEligible: inactivityEligible,
            stepsAvailable: readings.stepsAvailable,
            tempTargetSet: tempTargetSet,
            profilePercent: profilePercent,
            activityPct: settings.activityPct,
            inactivityPct: settings.inactivityPct
        ))
        return Shadow(
            classification: classification,
            sleep: sleep.memory.state,
            gateOpen: gateOpen,
            steps15: readings.steps15,
            steps60: readings.steps60,
            stepsFeed: readings.stepsFeed,
            heartRate: averageHeartRate(readings.heartRates, now: now, windowMinutes: settings.hrWindowMinutes),
            hrZone: usableHr?.zone,
            nightStartMinute: settings.nightStartMinute,
            nightEndMinute: settings.nightEndMinute,
            restingHr: sleepResting,
            nightSource: readings.healthNight != nil ? "health"
                : learned.nightStartMinute != nil || learned.wakeMinute != nil ? "learned" : nil,
            stepsToday: [readings.stepsTodayPhone, readings.stepsTodayHealth].compactMap { $0 }.max(),
            motion: readings.motion
        )
    }
}
