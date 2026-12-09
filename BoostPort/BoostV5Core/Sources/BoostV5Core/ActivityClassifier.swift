import Foundation

/// Boost step + heart-rate activity classification.
///
/// Faithful port of AAPS Boost's activity detection, fusing two sources:
///
/// 1. `HrActivityCalculator` (`plugins/aps/.../openAPSBoost/HrActivityCalculator.kt`)
///    — Karvonen Heart Rate Reserve (HRR%) zones 1–5.
/// 2. `OpenAPSBoostPlugin.calculateBoostActivity()` (~lines 468–693)
///    — step-threshold ACTIVE / INACTIVE / normal detection plus the
///      HR-fused exercise states and their resulting profile% / target BG.
///
/// ## Karvonen zones (from `classifyZone`)
/// HRR% = (bpm − rest) / max(max − rest, 1) × 100
///   - Zone 1 (very light):  HRR% < 30
///   - Zone 2 (light):       30 ≤ HRR% < 40
///   - Zone 3 (moderate):    40 ≤ HRR% < 60
///   - Zone 4 (hard):        60 ≤ HRR% < 80
///   - Zone 5 (max):         HRR% ≥ 80
///
/// ## HR-fusion step thresholds (15-minute window, from `HrActivityCalculator`)
///   - high steps:     steps15 ≥ 300
///   - moderate steps: steps15 ≥ 100
///   - low steps:      steps15 < 30
///
/// ## Fused state → effect (from `calculateBoostActivity`)
///   - VIGOROUS_AEROBIC: profile → max(activityPct − 10, 50), target 150
///   - MODERATE / LIGHT aerobic (or no HR): step-only ACTIVE → profile activityPct, target 150
///   - RESISTANCE: profile unchanged, target 160
///   - STRESS: profile unchanged, target 160 (only when `hrStressDetection`)
///   - ACTIVE (step-only): profile activityPct, target 150
///   - INACTIVE (step-only): profile inactivityPct, no activity target. With HR integration on it
///     needs HR in zone 1; zone 2 and above gives HR_ELEVATED and no usable HR gives
///     HR_UNAVAILABLE, both without adjustment. It also needs the Boost gate open.
///   - normal / resting: no adjustment
///
/// Pure, stateless, Foundation-only.

/// Combined exercise / activity state.
public enum ExerciseState: String, Codable, Sendable {
    case normal
    case active
    case inactive
    case vigorousAerobic
    case moderateAerobic
    case lightAerobic
    case resistance
    case stress
    case resting
    /// HR in zone 2 or above with low steps: the inactivity raise is withheld, target and profile
    /// unchanged, and it is not exercise (AAPS 477e649338, "HR_ELEVATED").
    case hrElevated
    /// HR integration on but no usable HR (none in the window, or a frozen value): the inactivity
    /// raise is withheld, since a missing heart rate is not evidence of rest (AAPS a33752c9aa #12,
    /// "HR_UNAVAILABLE").
    case hrUnavailable
    /// The step feed is not delivering, so 0 steps is not evidence of rest: no INACTIVE raise and
    /// the profile stays at 100% (AAPS StepFeed, "steps-unknown"). In Trio this is a locked iPhone,
    /// whose Health store cannot be read.
    case stepsUnknown
    /// One of the person's own states (`CustomActivity`), named by the result's `customName` (Trio).
    case custom
}

/// Core Motion's activity, ordered from still to most active: of phone and watch the more active counts.
public enum BoostMotion: Int, Codable, Comparable, Sendable {
    case unknown
    case stationary
    case automotive
    case walking
    case cycling
    case running

    public static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
}

/// A state the person added (Trio), such as walking. It applies while every condition it sets holds and takes the
/// place of what the classifier read. It can lower insulin or raise the target, never add insulin: the percentage
/// ends at 100, so it needs none of the inactivity raise's exclusions.
public struct CustomActivity: Codable, Equatable, Identifiable, Sendable {
    public static let percentRange: ClosedRange<Decimal> = 30 ... 100
    public static let targetRange: ClosedRange<Decimal> = 80 ... 200

    public var id = UUID()
    public var name: String
    /// nil: any motion.
    public var motion: BoostMotion?
    /// Steps in the last 15 minutes from which it applies; 0: any.
    public var minSteps15: Decimal = 0
    /// Average heart rate it applies from and up to; 0: any. A missing heart rate fails the lower limit only.
    public var minHr: Decimal = 0
    public var maxHr: Decimal = 0
    public var percent: Decimal = 90
    /// mg/dL; 0: none.
    public var target: Decimal = 120
    /// Holds meal detection back and starts the recovery after exercise, as the built-in exercise states do.
    public var isExercise = false

    public init(name: String, motion: BoostMotion? = nil) {
        self.name = name
        self.motion = motion
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func number(_ key: CodingKeys, _ fallback: Decimal) -> Decimal {
            (try? c.decodeIfPresent(Decimal.self, forKey: key)) ?? fallback
        }
        id = (try? c.decodeIfPresent(UUID.self, forKey: .id)) ?? UUID()
        name = (try? c.decodeIfPresent(String.self, forKey: .name)) ?? ""
        motion = (try? c.decodeIfPresent(BoostMotion.self, forKey: .motion)) ?? nil
        minSteps15 = number(.minSteps15, 0)
        minHr = number(.minHr, 0)
        maxHr = number(.maxHr, 0)
        percent = min(max(number(.percent, 100), Self.percentRange.lowerBound), Self.percentRange.upperBound)
        target = min(max(number(.target, 0), 0), Self.targetRange.upperBound)
        isExercise = (try? c.decodeIfPresent(Bool.self, forKey: .isExercise)) ?? false
    }

    /// Without one of these it would always apply, so it never does.
    public var hasCondition: Bool { motion != nil || minSteps15 > 0 || minHr > 0 }

    func matches(steps15: Int, avgHr: Double, motion now: BoostMotion) -> Bool {
        let hr = Decimal(avgHr)
        return hasCondition
            && (motion == nil || motion == now)
            && Decimal(steps15) >= minSteps15
            && (minHr == 0 || hr >= minHr)
            && (maxHr == 0 || hr <= maxHr)
    }

    var result: ActivityResult {
        ActivityResult(
            state: .custom,
            profilePercent: (percent as NSDecimalNumber).doubleValue,
            targetBgMgdl: target > 0 ? (target as NSDecimalNumber).doubleValue : nil,
            exerciseActive: isExercise,
            customName: name
        )
    }
}

/// Configurable thresholds. Defaults match the AAPS Boost preference defaults.
public struct ActivityThresholds: Codable, Equatable, Sendable {
    /// `ApsBoostActivitySteps5` — steps in last 5 min that trigger ACTIVE.
    public var steps5: Int
    /// `ApsBoostActivitySteps15` — steps in last 15 min that trigger ACTIVE.
    public var steps15: Int
    /// `ApsBoostActivitySteps30` — steps in last 30 min that trigger ACTIVE.
    public var steps30: Int
    /// `ApsBoostActivitySteps60` — steps in last 60 min that trigger ACTIVE.
    public var steps60: Int
    /// `ApsBoostActivityPct` — profile % applied when ACTIVE.
    public var activityPct: Double
    /// `ApsBoostInactivitySteps` — 60-min step count below which INACTIVE applies.
    public var inactivitySteps: Int
    /// `ApsBoostInactivityPct` — profile % applied when INACTIVE.
    public var inactivityPct: Double
    /// `ApsBoostHrMaxBpm` — Karvonen HRmax.
    public var hrMaxBpm: Int
    /// `ApsBoostHrRestingBpm` — Karvonen resting HR.
    public var hrRestingBpm: Int
    /// `ApsBoostHrStressDetection` — opt-in STRESS classification.
    public var hrStressDetection: Bool
    /// `ApsBoostHrIntegrationEnabled` — gate for the HR-fused path.
    public var hrIntegrationEnabled: Bool
    /// What the exercise states do, editable in Trio. nil is AAPS's value (and an older snapshot's), a target of 0 none.
    public var activeTarget: Double?
    public var vigorousPct: Double?
    public var vigorousTarget: Double?
    public var strengthPct: Double?
    public var strengthTarget: Double?
    /// The person's own states, the first that matches first.
    public var custom: [CustomActivity]?

    public init(
        steps5: Int = 420,
        steps15: Int = 800,
        steps30: Int = 1200,
        steps60: Int = 1800,
        activityPct: Double = 80,
        inactivitySteps: Int = 500,
        inactivityPct: Double = 130,
        hrMaxBpm: Int = 180,
        hrRestingBpm: Int = 60,
        hrStressDetection: Bool = false,
        hrIntegrationEnabled: Bool = false
    ) {
        self.steps5 = steps5
        self.steps15 = steps15
        self.steps30 = steps30
        self.steps60 = steps60
        self.activityPct = activityPct
        self.inactivitySteps = inactivitySteps
        self.inactivityPct = inactivityPct
        self.hrMaxBpm = hrMaxBpm
        self.hrRestingBpm = hrRestingBpm
        self.hrStressDetection = hrStressDetection
        self.hrIntegrationEnabled = hrIntegrationEnabled
    }
}

/// Inputs to a single classification.
public struct ActivityInputs: Codable, Equatable, Sendable {
    public var steps5: Int
    public var steps15: Int
    public var steps30: Int
    public var steps60: Int
    /// Duration-weighted average HR over the HR window. `0` (or any value when
    /// HR integration is disabled) means "no HR signal".
    public var avgHeartRate: Double
    /// Inside the CONFIGURED night window, read regardless of the night-mode enable flag
    /// (AAPS `NightWindow.contains`, 2026-07-31). The start and end times state when this person
    /// is overnight, which is a fact about them; the enable flag states whether Boost should dose
    /// overnight, which is a policy. The inactivity branch adds insulin and needs the fact.
    /// Needs no sensor, so it is the exclusion that holds by default rather than by configuration.
    public var inNightWindow: Bool
    /// Sleep detector reports SLEEPING or PRE_SLEEP. Covers sleep outside the configured window,
    /// on the cycles where the detector has data.
    public var asleep: Bool
    /// Steps-based morning lie-in. Covers oversleeping past the configured night end.
    public var sleepInActive: Bool
    /// The Boost gate (`BoostGate.isOpen`, AAPS `boostActive`). Gates only the INACTIVE raise,
    /// the one outcome of the classification that adds insulin; exercise, resistance and the
    /// elevated-HR handling lower the profile or raise the target and run whatever it says
    /// (AAPS a33752c9aa #11).
    public var raiseGateOpen: Bool
    /// The step counts were read (AAPS `StepFeed.available`). False when the feed is dark, where the
    /// windows read 0 without meaning the person is still.
    public var stepsAvailable: Bool
    public var thresholds: ActivityThresholds

    public init(
        steps5: Int,
        steps15: Int,
        steps30: Int,
        steps60: Int,
        avgHeartRate: Double,
        inNightWindow: Bool,
        asleep: Bool,
        sleepInActive: Bool,
        raiseGateOpen: Bool,
        stepsAvailable: Bool,
        thresholds: ActivityThresholds
    ) {
        self.steps5 = steps5
        self.steps15 = steps15
        self.steps30 = steps30
        self.steps60 = steps60
        self.avgHeartRate = avgHeartRate
        self.inNightWindow = inNightWindow
        self.asleep = asleep
        self.sleepInActive = sleepInActive
        self.raiseGateOpen = raiseGateOpen
        self.stepsAvailable = stepsAvailable
        self.thresholds = thresholds
    }
}

/// Result of a classification.
public struct ActivityResult: Codable, Equatable, Sendable {
    public let state: ExerciseState
    /// Resulting profile percentage (starting from a baseline of 100%).
    public let profilePercent: Double
    /// Target BG in mg/dL, or `nil` when the state imposes no activity target.
    public let targetBgMgdl: Double?
    /// `true` when `state` is one of the exercise states.
    public let exerciseActive: Bool
    /// The name of the person's own state when `state` is `custom`.
    public let customName: String?

    public init(
        state: ExerciseState,
        profilePercent: Double,
        targetBgMgdl: Double?,
        exerciseActive: Bool,
        customName: String? = nil
    ) {
        self.customName = customName
        self.state = state
        self.profilePercent = profilePercent
        self.targetBgMgdl = targetBgMgdl
        self.exerciseActive = exerciseActive
    }
}

public enum ActivityClassifier {
    // MARK: - Constants (from source)

    /// Activity / resistance / stress aerobic target (from `activityBgTarget = 150.0`).
    private static let aerobicTargetBg: Double = 150.0
    /// Resistance & stress target (from `resistanceBgTarget` / `stressBgTarget = 160.0`).
    private static let resistanceStressTargetBg: Double = 160.0
    /// Baseline profile percentage (the source only adjusts when `currentProfileSwitch == 100`).
    private static let baselineProfilePercent: Double = 100.0

    /// Minimum readings in the window before a zero-variance run is judged frozen. Below this a
    /// stuck value cannot be told apart from merely sparse data, so nothing is suppressed.
    private static let frozenMinReadings = 4

    /// Whether the HR window holds enough readings that are all bit-identical, which is the
    /// signature of a stuck sensor value rather than a heartbeat: a genuine averaged heart rate
    /// always has some spread across a fifteen-minute window. Observed as a value pinned at 124 bpm
    /// all night, which mis-fired resistance on every cycle. (AAPS `isHrWindowFrozen`, 2026-07-16.)
    ///
    /// The caller treats a frozen window as no HR signal, which withholds every HR-driven activity
    /// and target modifier. It is not read as rest: with HR integration on, the inactivity raise
    /// needs positive HR evidence of rest and is withheld when there is none (AAPS a33752c9aa #12,
    /// which corrected the earlier note that the step-only fallback was safe-side).
    public static func isHrWindowFrozen(
        readings: [SleepHrReading],
        nowMs: Double,
        windowMinutes: Int
    ) -> Bool {
        let cutoff = nowMs - Double(windowMinutes) * 60000
        let inWindow = readings.filter { $0.isValid && $0.timestampMs > cutoff && $0.timestampMs <= nowMs }
        guard inWindow.count >= frozenMinReadings else { return false }
        guard let lo = inWindow.map(\.beatsPerMinute).min(),
              let hi = inWindow.map(\.beatsPerMinute).max() else { return false }
        return lo == hi
    }

    // HR-fusion step thresholds (15-min window), from `HrActivityCalculator`.
    private static let steps15HighThreshold = 300 // brisk walk
    private static let steps15ModerateThreshold = 100 // slow walk
    private static let steps15LowThreshold = 30 // near-stationary

    // MARK: - Karvonen zone

    /// Karvonen HR zone (1–5).
    ///
    /// Mirrors `HrActivityCalculator.classifyZone`. `reserve` is coerced to at
    /// least 1 to avoid division by zero.
    public static func karvonenZone(hr: Double, rest: Int, max: Int) -> Int {
        let reserve = Swift.max(max - rest, 1)
        let hrrPct = ((hr - Double(rest)) / Double(reserve)) * 100.0
        switch hrrPct {
        case ..<30.0: return 1
        case ..<40.0: return 2
        case ..<60.0: return 3
        case ..<80.0: return 4
        default: return 5
        }
    }

    // MARK: - Classification

    public static func classify(_ inputs: ActivityInputs) -> ActivityResult {
        let t = inputs.thresholds

        // Step-only ACTIVE detection (mirrors `isActive` in calculateBoostActivity).
        let isActive =
            (t.steps5 > 0 && inputs.steps5 > t.steps5)
                || (t.steps15 > 0 && inputs.steps15 > t.steps15)
                || (t.steps30 > 0 && inputs.steps30 > t.steps30)
                || (t.steps60 > 0 && inputs.steps60 > t.steps60)

        // HR-fused exercise state (nil when HR integration disabled — step-only path).
        let hrState: ExerciseState? = t.hrIntegrationEnabled
            ? fuseHrState(avgHr: inputs.avgHeartRate, steps15: inputs.steps15, thresholds: t)
            : nil

        if isActive {
            return resolveActive(hrState: hrState, thresholds: t)
        }

        // Not step-active. Inactivity branch (mirrors `currentProfileSwitch == 100
        // && recentSteps60Min < inactivitySteps`).
        //
        // Sleep exclusion (AAPS 37a79aac83 then 483d2fec20, ported into the predicate rather than
        // the gate above it because that gate has several defeat paths). A sleeping person has
        // near-zero steps by definition, so the step test is satisfied every night and the branch
        // reads "asleep" as "sedentary". It then raises the profile, which scales DynISF by
        // 100/inactivityPct and lifts basal: it adds insulin. Reported live at 06:09, profile 130%
        // with glucose at 71 and falling. Three independent exclusions, none of which covers every
        // case alone: the configured clock window, the detector, and the morning lie-in.
        // A dark step feed reads 0 too, so the branch also needs the feed (AAPS StepFeed.inactivityStepsMet).
        if inputs.stepsAvailable, inputs.steps60 < t.inactivitySteps,
           !inputs.inNightWindow, !inputs.asleep, !inputs.sleepInActive
        {
            // 2026-07-21 safety guard (AAPS 45f17cca5a), the companion to the dead-zone fix in
            // `fuseHrState`. The inactivity branch adds insulin on the assumption the person is
            // sedentary, and an elevated heart rate contradicts that assumption whatever the step
            // count says. Keyed on the Karvonen zone directly rather than the fused state, so it
            // still holds when the fusion is wrong. Suppresses the profile raise and raises the
            // target instead.
            if t.hrIntegrationEnabled,
               inactivitySuppressedByElevatedHr(avgHr: inputs.avgHeartRate, thresholds: t)
            {
                return strength(t)
            }
            // Stress takes precedence over INACTIVE when detection enabled.
            if t.hrStressDetection, hrState == .stress {
                return result(.stress, profile: baselineProfilePercent, target: t.strengthTarget ?? resistanceStressTargetBg)
            }
            // 2026-09-28 (AAPS 477e649338): zone 2 with low steps is easy cycling or rowing, not
            // sedentary, so the raise is withheld and nothing else changes. Zone 2 is also reached
            // by ordinary daily HR, so it starts no exercise handling. 2026-10-08 (AAPS a33752c9aa
            // #12): with HR integration on, no usable HR withholds the raise as well. The user chose
            // HR as part of the evidence that they are sedentary, so its absence is unknown rather
            // than rest. Fails closed: it can only withhold insulin.
            if t.hrIntegrationEnabled,
               inactivityRaiseBlockedByHr(avgHr: inputs.avgHeartRate, thresholds: t)
            {
                let state: ExerciseState = inputs.avgHeartRate > 0 ? .hrElevated : .hrUnavailable
                return result(state, profile: baselineProfilePercent, target: nil)
            }
            // 2026-10-08 (AAPS a33752c9aa #11): the raise also needs the Boost gate open.
            guard inputs.raiseGateOpen else {
                return result(.normal, profile: baselineProfilePercent, target: nil)
            }
            return result(.inactive, profile: t.inactivityPct, target: nil)
        }

        // HR-only resistance detection (steps don't detect this).
        if t.hrIntegrationEnabled, hrState == .resistance {
            return strength(t)
        }

        // HR-only stress detection.
        if t.hrStressDetection, hrState == .stress {
            return result(.stress, profile: baselineProfilePercent, target: t.strengthTarget ?? resistanceStressTargetBg)
        }

        return result(inputs.stepsAvailable ? .normal : .stepsUnknown, profile: baselineProfilePercent, target: nil)
    }

    /// The person's own states over what the classifier and motion read (Trio): the first that matches, not in bed.
    /// Once they stop, the long step windows still read ACTIVE for up to an hour; that keeps the own state shown
    /// before instead of turning a walk into exercise when it ends.
    public static func withCustom(
        _ read: ActivityResult, inputs: ActivityInputs, motion: BoostMotion, previous: ActivityResult?
    ) -> ActivityResult {
        guard !inputs.asleep, let states = inputs.thresholds.custom else { return read }
        if let match = states.first(where: {
            $0.matches(steps15: inputs.steps15, avgHr: inputs.avgHeartRate, motion: motion)
        }) { return match.result }
        if read.state == .active, motion < .walking, previous?.state == .custom,
           let kept = states.first(where: { $0.name == previous?.customName }) { return kept.result }
        return read
    }

    // MARK: - Helpers

    private static func strength(_ t: ActivityThresholds) -> ActivityResult {
        result(
            .resistance, profile: t.strengthPct ?? baselineProfilePercent,
            target: t.strengthTarget ?? resistanceStressTargetBg
        )
    }

    /// Resolves the effect of a step-only ACTIVE detection, refined by HR.
    private static func resolveActive(hrState: ExerciseState?, thresholds t: ActivityThresholds) -> ActivityResult {
        switch hrState {
        case .vigorousAerobic:
            let profile = t.vigorousPct ?? Swift.max(t.activityPct - 10.0, 50.0)
            return result(.vigorousAerobic, profile: profile, target: t.vigorousTarget ?? aerobicTargetBg)
        case .resistance:
            // Raise target, do NOT reduce profile.
            return strength(t)
        case .lightAerobic,
             .moderateAerobic,
             nil:
            // Step-only ACTIVE behaviour.
            return result(.active, profile: t.activityPct, target: t.activeTarget ?? aerobicTargetBg)
        default:
            // HR signal contradicts steps (e.g. resting/stress) — fall back to ACTIVE.
            return result(.active, profile: t.activityPct, target: t.activeTarget ?? aerobicTargetBg)
        }
    }

    /// Whether the inactivity profile raise must be suppressed because the heart rate says
    /// exercise (mirrors `HrActivityCalculator.inactivitySuppressedByElevatedHr`). Zone 3 is
    /// HRR >= 40%, which is exercise range. No HR signal returns false, matching the Kotlin
    /// null check, so a dark HR feed never suppresses on its own.
    public static func inactivitySuppressedByElevatedHr(avgHr: Double, thresholds t: ActivityThresholds) -> Bool {
        guard avgHr > 0 else { return false }
        return karvonenZone(hr: avgHr, rest: t.hrRestingBpm, max: t.hrMaxBpm) >= 3
    }

    /// Whether the inactivity raise is withheld on HR grounds (mirrors
    /// `HrActivityCalculator.inactivityRaiseBlockedByHr`). True from zone 2 (HRR >= 30%) upward
    /// (AAPS 477e649338), and true with no usable HR (AAPS a33752c9aa #12): the host passes 0 for
    /// no reading in the window and for a frozen value, which is the Kotlin null classification.
    /// Callers consult it only with HR integration on; with it off the raise stays step-only.
    public static func inactivityRaiseBlockedByHr(avgHr: Double, thresholds t: ActivityThresholds) -> Bool {
        guard avgHr > 0 else { return true }
        return karvonenZone(hr: avgHr, rest: t.hrRestingBpm, max: t.hrMaxBpm) >= 2
    }

    /// HR + step fusion (mirrors `HrActivityCalculator.classify`).
    private static func fuseHrState(avgHr: Double, steps15: Int, thresholds t: ActivityThresholds) -> ExerciseState? {
        // No HR signal → no fused classification.
        guard avgHr > 0 else { return nil }

        let zone = karvonenZone(hr: avgHr, rest: t.hrRestingBpm, max: t.hrMaxBpm)

        let highSteps = steps15 >= steps15HighThreshold
        let moderateSteps = steps15 >= steps15ModerateThreshold
        let lowSteps = steps15 < steps15LowThreshold

        // Vigorous aerobic: high steps + zone ≥ 3.
        if highSteps, zone >= 3 {
            return .vigorousAerobic
        }
        // Moderate aerobic: moderate steps + zone ≥ 2.
        if moderateSteps, zone >= 2 {
            return .moderateAerobic
        }
        // Light aerobic: above-sedentary steps + zone ≤ 2.
        if !lowSteps, zone <= 2 {
            return .lightAerobic
        }
        // Resistance / non-step exercise: HR clearly elevated (zone 3–4) with steps below the
        // MODERATE-aerobic threshold. 2026-07-21 fix (AAPS 45f17cca5a): the condition was
        // `lowSteps` (< 30), which left a dead zone. 30 to 99 steps at zone 3 or 4 matched no
        // branch and fell through to resting, so non-step exercise with incidental stepping
        // classified as resting and the inactivity branch then added insulin. Reported incident:
        // profile raised to 130% at zone 3 while glucose fell 12 mg/dL per 5 min.
        if !moderateSteps, zone >= 3, zone <= 4 {
            return .resistance
        }
        // STRESS is intentionally NOT classified — it is dead code in AAPS (the classifier only
        // ever tags STRESS with LOW confidence, and the plugin gates it behind `confidence != LOW`,
        // so it never reaches activityState or raises the target). We mirror that: low-steps + zone
        // 2–3 falls through to resting/inactive, never STRESS. (The `hrStressDetection` toggle is
        // kept for parity but, like AAPS, has no effect until STRESS is deliberately enabled.)
        // Inactive: low steps + zone 1.
        if lowSteps, zone == 1 {
            return .inactive
        }
        return .resting
    }

    /// Builds a result, deriving `exerciseActive` from the state.
    private static func result(_ state: ExerciseState, profile: Double, target: Double?) -> ActivityResult {
        ActivityResult(
            state: state,
            profilePercent: profile,
            targetBgMgdl: target.flatMap { $0 > 0 ? $0 : nil },
            exerciseActive: isExerciseState(state)
        )
    }

    /// `true` when the state represents detected exercise (not normal/inactive/resting).
    private static func isExerciseState(_ state: ExerciseState) -> Bool {
        switch state {
        case .active,
             .lightAerobic,
             .moderateAerobic,
             .resistance,
             .vigorousAerobic:
            return true
        case .custom, // built by CustomActivity.result, which sets it itself
             .hrElevated,
             .hrUnavailable,
             .inactive,
             .normal,
             .resting,
             .stepsUnknown,
             .stress: // STRESS is inert (AAPS dead code) — never an exercise state
            return false
        }
    }
}

/// The classifier over a range of steps and heart rates, everything else as it is now, for the state map on the loop
/// status sheet (Trio). Steps are the count in the last 15 minutes, the minutes before them as they were, so each point
/// answers "what if the last 15 minutes had held this many steps": it moves the 15-minute count the heart-rate fusion
/// reads, and the longer windows by as much.
public enum ActivityStateMap {
    /// The 5, 15, 30 and 60-minute counts had the last 15 minutes held `steps15` steps, the change spread evenly over
    /// those 15 minutes. Each window keeps at least the shorter ones.
    public static func windows(_ inputs: ActivityInputs, steps15: Double) -> [Int] {
        let change = steps15 - Double(inputs.steps15)
        let s5 = min(max(Double(inputs.steps5) + change / 3, 0), steps15)
        let s30 = max(Double(inputs.steps30) + change, steps15)
        let s60 = max(Double(inputs.steps60) + change, s30)
        return [s5, steps15, s30, s60].map { Int($0.rounded()) }
    }

    /// What the classifier reads at `steps15` steps in the last 15 minutes and `avgHr` (0 for no heart rate).
    public static func classify(_ inputs: ActivityInputs, steps15: Double, avgHr: Double) -> ActivityResult {
        ActivityClassifier.classify(scenario(inputs, steps15: steps15, avgHr: avgHr))
    }

    public static func scenario(_ inputs: ActivityInputs, steps15: Double, avgHr: Double) -> ActivityInputs {
        let steps = windows(inputs, steps15: steps15)
        var scenario = inputs
        (scenario.steps5, scenario.steps15, scenario.steps30, scenario.steps60) = (steps[0], steps[1], steps[2], steps[3])
        scenario.avgHeartRate = avgHr
        return scenario
    }

    /// The 15-minute steps from which some window passes its exercise threshold; nil with none set or none in reach.
    public static func exerciseSteps15(_ inputs: ActivityInputs, upTo limit: Double = 5000) -> Double? {
        let t = inputs.thresholds
        let limits = [t.steps5, t.steps15, t.steps30, t.steps60]
        return first(in: limit) { x in zip(windows(inputs, steps15: x), limits).contains { $0.1 > 0 && $0.0 > $0.1 } }
    }

    /// The 15-minute steps from which the hour holds too many for inactivity; nil when it already does at none.
    public static func inactivityEnds15(_ inputs: ActivityInputs, upTo limit: Double = 5000) -> Double? {
        let ends = first(in: limit) { windows(inputs, steps15: $0)[3] >= inputs.thresholds.inactivitySteps }
        return ends == 0 ? nil : ends
    }

    /// The smallest whole count in 0...limit where `holds` turns true, for a predicate that stays true once it is.
    static func first(in limit: Double, where holds: (Double) -> Bool) -> Double? {
        guard holds(limit) else { return nil }
        var (low, high) = (-1.0, limit) // holds(high), not holds(low)
        while high - low > 1 {
            let mid = ((low + high) / 2).rounded(.down)
            if mid >= 0, holds(mid) { high = mid } else { low = mid }
        }
        return high
    }
}

/// Steadies the classifier's state from one refresh to the next (Trio). The classifier reads one moment, so a value at
/// a threshold or a heart rate that lags the steps flips it every few minutes. The rule follows the insulin: a state
/// that adds insulin needs confirming and ends at once, a state that takes insulin away starts at once and ends slowly.
/// - Inactive (raises the profile) starts after `inactiveEntryMin` of inactive readings in a row with little stepping,
///   and ends at the first reading that is not inactive, or at `clearMovementSteps15` steps in 15 minutes.
/// - Exercise (lowers the profile) starts at once and ends only after `exerciseExitMin` with the 15-minute steps under
///   half the exercise threshold. Within `recoveryMin` of that drop a high heart rate is the exercise's recovery, not
///   strength training, so the exercise holds.
/// - The person's own states start and end as exercise does.
/// - Strength training starts after `strengthEntryMin` of strength readings in a row and ends at once.
/// Readings that only say data is missing pass through and keep the timers, as before; the host's gap hold handles
/// them. While a change waits, the shown state is the previous one, or the plain state where that added insulin.
public enum ActivityDebouncer {
    public static let inactiveEntryMin = 30
    public static let exerciseExitMin = 10
    public static let recoveryMin = 15
    public static let strengthEntryMin = 5
    public static let clearMovementSteps15 = 100

    public struct State: Codable, Equatable, Sendable {
        /// The state in effect.
        public var shown: ActivityResult
        /// The classifier's latest reading other than missing data, and since when it has read that.
        public var rawState: ExerciseState
        public var rawSinceMs: Double
        /// While exercise is shown: since when the 15-minute steps have been under half the threshold.
        public var lowStepsSinceMs: Double?
    }

    static let plain = ActivityResult(state: .normal, profilePercent: 100, targetBgMgdl: nil, exerciseActive: false)

    public static func isExerciseState(_ state: ExerciseState) -> Bool {
        [.active, .custom, .lightAerobic, .moderateAerobic, .vigorousAerobic].contains(state)
    }

    static func isExercise(_ state: ExerciseState) -> Bool { isExerciseState(state) }

    static func isDataGap(_ state: ExerciseState) -> Bool { state == .hrUnavailable || state == .stepsUnknown }

    public static func step(
        raw: ActivityResult,
        steps15: Int,
        thresholds t: ActivityThresholds,
        previous: State?,
        nowMs: Double
    ) -> State {
        var s = previous ?? State(shown: raw, rawState: raw.state, rawSinceMs: nowMs, lowStepsSinceMs: nil)
        if isDataGap(raw.state) {
            s.shown = raw
            return s
        }
        if previous == nil || s.rawState != raw.state {
            s.rawState = raw.state
            s.rawSinceMs = nowMs
        }
        // clear movement restarts the wait for inactivity
        if raw.state == .inactive, steps15 >= clearMovementSteps15 { s.rawSinceMs = nowMs }
        let minute = 60000.0

        if isExercise(raw.state) {
            s.shown = raw
            s.lowStepsSinceMs = nil
            return s
        }
        if isExercise(s.shown.state) {
            if t.steps15 > 0, steps15 >= t.steps15 / 2 {
                s.lowStepsSinceMs = nil
                return s
            }
            let low = s.lowStepsSinceMs ?? nowMs
            s.lowStepsSinceMs = low
            let holdMin = raw.state == .resistance ? recoveryMin : exerciseExitMin
            if nowMs - low < Double(holdMin) * minute { return s }
            s.lowStepsSinceMs = nil
            // what was read while the exercise held does not count towards confirming what follows it
            s.rawSinceMs = nowMs
        }

        switch raw.state {
        case .inactive:
            s.shown = nowMs - s.rawSinceMs >= Double(inactiveEntryMin) * minute ? raw : plain
        case .resistance:
            s.shown = s.shown.state == .resistance || nowMs - s.rawSinceMs >= Double(strengthEntryMin) * minute
                ? raw : (s.shown.state == .inactive || isExercise(s.shown.state) ? plain : s.shown)
        default:
            s.shown = raw
        }
        return s
    }
}
