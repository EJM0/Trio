import Foundation

/// Boost V5: the meal hypothesis that adds insulin for an unannounced meal (github.com/Diabettech/Boost, AGPL-3.0:
/// `openAPSBoostV5/` `DetermineBasalBoostV5.decide`, `MealHypothesis.kt`, `MealSignalScore.kt`,
/// `AggressionBudget.kt`, `MealActionMultiplier.kt`, `SafetyGates.kt`). Stage 4 runs it in the shadow: what V5 would
/// dose is logged next to oref's SMB, never given.
///
/// The composed floor, velocity-budget floor and primer are off by default, in Boost and here; the confirm tranches
/// live at the dosing seam (`BoostV6.Tranche`).
enum BoostV5 {
    // MARK: - Constants (Boost's, calibrated on its shadow data)

    static let enterObservingScore = 0.44
    static let confirmScore = 0.55
    static let confirmEventualOffset = 30.0
    static let ageTick: TimeInterval = 4 * 60
    static let confirmMinObservingAge = 2
    static let fallBackToIdleScore = 0.36
    static let fallBackToIdleAge = 2
    static let confirmedToCommittedAge = 0
    static let recoveringDecelThreshold = -5.0
    static let recoveringEntryMaxDelta = 3.0
    static let recoveringToIdleScore = 0.18
    static let recoveringReengageAccl = 10.0
    static let recoveringReengageDelta = 3.0
    static let recoveringReengageOffset = 20.0
    static let recoveringReengageMinAge = 1
    static let recoveringReengageRiseDelta = 8.0
    static let fastConfirmDelta = 6.0
    static let fastConfirmAccl = 10.0
    static let fastConfirmScore = 0.65
    static let fastConfirmMinRecentLow = 80.0
    static let timeJumpResetMinutes = 30.0
    static let sessionLock: TimeInterval = 90 * 60
    static let sessionEndNonPositive: TimeInterval = 30 * 60
    static let confirmPeakWindow: TimeInterval = 30 * 60
    static let mealAnnouncedBolusWindow: TimeInterval = 120 * 60
    /// Boost's defaults for its caps, in units.
    static let confirmedCap = 2.5
    static let committedCap = 0.5
    static let composedFloorFraction = 0.25
    static let composedFloorMinBg = 160.0
    static let composedFloorMinEventualOffset = 20.0
    static let velocityBudgetMinBg = 180.0
    static let velocityBudgetMaxBudget = 0.01
    static let velocityBudgetTier = 0.5
    static let primerIobTauMinutes = 90.0

    enum MealState: String, Codable { case idle, observing, confirmed, committed, recovering }

    struct Hypothesis: Codable, Equatable {
        var state: MealState = .idle
        var ageCycles = 0
        var maxScoreInObserving = 0.0
        var maxEventualOffsetInObserving = 0.0
        var committedInSession = false
        var lastAge: Date?
        var lastCommit: Date?
        var nonPositiveRunStart: Date?
        var maxScoreAt: Date?
        var maxOffsetAt: Date?
    }

    /// Kept between loops.
    struct Persisted: Codable, Equatable {
        var meal = Hypothesis()
        var mealLikelyNullStreak = 0
        var mealLikelyNullAt: Date?
        var lastCycleScore: Double?
        var scoreReadySince: Date?
        /// Trio's override percentage on the last loop; a change is Boost's profile switch.
        var profilePercent: Int?
        /// The primer given in this meal session, the primer insulin still active, and what of it later doses net out.
        var primerAppliedU = 0.0
        var primerNettingResidualU = 0.0
        var primerIobU = 0.0
        var primerIobUpdatedAt: Date?
    }

    struct Inputs {
        var delta: Double
        var shortAvgDelta: Double
        var longAvgDelta: Double
        var bg: Double
        var eventualBg: Double
        var targetBg: Double
        var minGuardBg: Double
        var minGuardThreshold: Double
        var iob: Double
        var maxIob: Double
        var baseInsulinReq: Double
        var roundSmbTo: Double
        var mlHypoRisk: Double?
        var mlMealLikely: Double?
        var riskAtProjectedIob: ((Double) -> Double)?
        var recentLowBg: Double
        var hour: Int
        var exerciseActive = false
        var inPostExerciseWindow = false
        var asleep = false
        var fastCarbConfirm = true
        /// Confirms a cycle sooner on a sustained score; auto-config turns it on for low hypo exposure.
        var aggressiveEarlyConfirm = false
        var sensorQualityOk = true
        /// Boost's shadow runs with the SMB pre-checks open.
        var enableSmbPreChecks = true
        var profileSwitched = false
        /// The pump is suspended (Boost's "pump disconnected" and "suspended by pump"). Trio has no paused loop like
        /// AAPS's running mode, so Boost's "loop suspended" has no counterpart.
        var pumpSuspended = false
        var mealAnnounced = false
        var aggression = 1.0
        var hypoCaution = 1.0
        var sensitivity = 1.0
        var confirmedCapU = BoostV5.confirmedCap
        var committedCapU = BoostV5.committedCap
        /// Insulin-adding extras, off by default as in Boost.
        var composedFloorActive = false
        var velocityBudgetActive = false
        /// 0 is off.
        var primerCapU = 0.0
        var primerUseTempBasal = false
        /// A low under 75 mg/dL in the last 45 minutes.
        var postRescueWindow = false
        /// The base engine's dose (oref's SMB here).
        var v1WouldDoseU: Double?
        var now: Date

        var deltaAccl: Double { 100 * (delta - shortAvgDelta) / max(abs(shortAvgDelta), 2) }
        var deltaHistory: [Double] { [longAvgDelta, shortAvgDelta, delta] }
        var cumulativeRise30min: Double { max(0, shortAvgDelta * 6) }
        var maxDelta: Double { max(abs(delta), shortAvgDelta, longAvgDelta) }
    }

    struct Decision {
        var finalDose: Double
        var score: Double
        var state: MealState
        var age: Int
        var reset: Bool
        var budget: Double
        var actionMultiplier: Double
        var velocityFactor: Double
        var insulinToDeliver: Double
        var hardGate: String?
        var confirmGate: String
        var sessionStarted: Bool
        var persisted: Persisted
        /// With the floor off, what it would have added; with it on, what it added.
        var floorWouldAdd: Double?
        var velocityBudgetWouldAdd: Double?
        var velocityBudgetExempt = false
        var primerBolusU = 0.0
        var primerUseTempBasal = false
    }

    // MARK: - Meal signal score

    static func clipNormalize(_ value: Double, _ lo: Double, _ hi: Double) -> Double {
        guard hi > lo else { return 0 }
        return min(1, max(0, (value - lo) / (hi - lo)))
    }

    static func mealTimeOfDay(_ hour: Int) -> Double {
        [8, 13, 19].map { exp(-pow(Double(hour - $0), 2) / (2 * 2 * 2)) }.max() ?? 0
    }

    static func mealSignalScore(
        delta: Double,
        deltaAccl: Double,
        mlMealLikely: Double?,
        recentLowBg: Double,
        hour: Int,
        exerciseActive: Bool,
        cumulativeRise30min: Double,
        nullStreak: Int
    ) -> Double {
        let terms = 0.30 * clipNormalize(delta, 0, 20)
            + 0.16 * clipNormalize(deltaAccl, 0, 30)
            + 0.12 * max(0.4, clipNormalize(recentLowBg, 70, 100))
            + 0.10 * mealTimeOfDay(hour)
            + 0.04 * (exerciseActive ? 0 : 1)
            + 0.15 * clipNormalize(cumulativeRise30min, 20, 60)
        let total = 0.30 + 0.16 + 0.20 + 0.12 + 0.10 + 0.04 + 0.15
        // without the meal model for three cycles, the other weights stand in for it
        let raw = mlMealLikely == nil && nullStreak >= 3
            ? total / (total - 0.20) * terms
            : terms + 0.20 * (mlMealLikely ?? 0)
        return min(1, max(0, raw))
    }

    // MARK: - Aggression budget

    static func hypoRiskScale(_ risk: Double?, caution: Double) -> Double {
        guard let risk, risk > 0.30 else { return 1 }
        let knob = max(caution, 1)
        let reduction = min(1, max(0, (risk - 0.30) / 0.70 * knob))
        return max(0.50 / knob, 1 - reduction)
    }

    static func aggressionBudget(_ i: Inputs) -> Double {
        let modifier = hypoRiskScale(i.mlHypoRisk, caution: i.hypoCaution) * (i.inPostExerciseWindow ? 0.5 : 1)
            * min(1.2, max(0.8, i.sensitivity))
        return max(0.30 / max(i.hypoCaution, 1) * i.baseInsulinReq, i.baseInsulinReq * modifier)
    }

    static func actionMultiplier(_ state: MealState, aggression: Double) -> Double {
        switch state {
        case .idle: 1.0
        case .observing: 0.3
        case .confirmed: 1.8 * aggression
        case .committed: 1.0
        case .recovering: 0.4
        }
    }

    static func velocityFactor(_ cumulativeRise30min: Double) -> Double {
        if cumulativeRise30min >= 50 { return 1 }
        if cumulativeRise30min <= 25 { return 0.4 }
        return 0.4 + 0.6 * (cumulativeRise30min - 25) / 25
    }

    static func stateCap(_ state: MealState, dose: Double, confirmedCap: Double, committedCap: Double) -> Double {
        switch state {
        case .confirmed: min(dose, confirmedCap)
        case .committed,
             .recovering: min(dose, committedCap)
        default: dose
        }
    }

    // MARK: - Hypothesis transitions

    static func windowedPeak(_ peak: Double, at peakAt: Date?, value: Double, now: Date) -> (Double, Date?) {
        if value >= peak || peakAt.map({ now.timeIntervalSince($0) > confirmPeakWindow }) ?? true { return (value, now) }
        return (peak, peakAt)
    }

    static func releaseEndedSessionLock(_ s: Hypothesis, now: Date, delta: Double) -> Hypothesis {
        guard s.committedInSession, s.state != .confirmed, s.state != .committed else { return s }
        var s = s
        guard let lastCommit = s.lastCommit else {
            s.lastCommit = now
            return s
        }
        let expired = now.timeIntervalSince(lastCommit) >= sessionLock
        let sustainedFall = delta <= 0 && s.nonPositiveRunStart.map {
            now.timeIntervalSince(max($0, lastCommit)) >= sessionEndNonPositive
        } == true
        if expired || sustainedFall { s.committedInSession = false }
        return s
    }

    static func observingFallsBack(_ s: Hypothesis, score: Double) -> Bool {
        score < fallBackToIdleScore && s.ageCycles >= fallBackToIdleAge
    }

    static func confirmEligibleExceptDoseGate(
        _ s: Hypothesis,
        score: Double,
        eventualBg: Double,
        targetBg: Double,
        scoreReadyStreak: Bool,
        aggressiveEarlyConfirm: Bool,
        now: Date
    ) -> Bool {
        guard s.state == .observing, !s.committedInSession, !observingFallsBack(s, score: score) else { return false }
        let maxScore = windowedPeak(s.maxScoreInObserving, at: s.maxScoreAt, value: score, now: now).0
        let maxOffset = windowedPeak(s.maxEventualOffsetInObserving, at: s.maxOffsetAt, value: eventualBg - targetBg, now: now).0
        let ageEligible = s.ageCycles >= confirmMinObservingAge
            ||
            (
                s
                    .ageCycles >= confirmMinObservingAge - (aggressiveEarlyConfirm ? 2 : 1) && score >= confirmScore &&
                    scoreReadyStreak
            )
        return ageEligible && maxScore >= confirmScore && maxOffset >= confirmEventualOffset
    }

    static func deltaDeclining(_ history: [Double]) -> Bool {
        guard history.count >= 3 else { return false }
        let tail = Array(history.suffix(3))
        return zip(tail, tail.dropFirst()).allSatisfy { $0 > $1 }
    }

    static func step(
        _ current: Hypothesis,
        score: Double,
        eventualBg: Double,
        targetBg: Double,
        delta: Double,
        deltaAccl: Double,
        deltaDeclining: Bool,
        asleep: Bool,
        exerciseActive: Bool,
        fastConfirmEnabled: Bool,
        confirmDoseAdequate: Bool,
        scoreReadyStreak: Bool,
        aggressiveEarlyConfirm: Bool,
        mealAnnounced: Bool,
        now: Date
    ) -> Hypothesis {
        let cur = releaseEndedSessionLock(current, now: now, delta: delta)
        let tick = cur.lastAge.map { now.timeIntervalSince($0) >= ageTick } ?? true
        let bumped = tick ? 1 : 0
        let tickAt = tick ? now : cur.lastAge
        let age = cur.ageCycles
        let committedInSession = cur.committedInSession
        let offset = eventualBg - targetBg
        let fastConfirm = fastConfirmEnabled && !asleep && !exerciseActive && !committedInSession
            && delta >= fastConfirmDelta && deltaAccl >= fastConfirmAccl && score >= fastConfirmScore
        func fresh(_ state: MealState, committed: Bool) -> Hypothesis {
            Hypothesis(state: state, committedInSession: committed, lastAge: now)
        }
        let commitEntry = fresh(mealAnnounced ? .committed : .confirmed, committed: true)
        func stay(_ state: MealState, committed: Bool) -> Hypothesis {
            Hypothesis(state: state, ageCycles: age + bumped, committedInSession: committed, lastAge: tickAt)
        }

        var next: Hypothesis
        switch cur.state {
        case .idle:
            if fastConfirm {
                next = commitEntry
            } else if score >= enterObservingScore {
                next = Hypothesis(
                    state: .observing,
                    maxScoreInObserving: score,
                    maxEventualOffsetInObserving: offset,
                    committedInSession: committedInSession,
                    lastAge: now,
                    maxScoreAt: now,
                    maxOffsetAt: now
                )
            } else {
                next = stay(.idle, committed: committedInSession)
            }
        case .observing:
            let (maxScore, maxScoreAt) = windowedPeak(cur.maxScoreInObserving, at: cur.maxScoreAt, value: score, now: now)
            let (maxOffset, maxOffsetAt) = windowedPeak(
                cur.maxEventualOffsetInObserving, at: cur.maxOffsetAt, value: offset, now: now
            )
            let eligible = confirmEligibleExceptDoseGate(
                cur, score: score, eventualBg: eventualBg, targetBg: targetBg, scoreReadyStreak: scoreReadyStreak,
                aggressiveEarlyConfirm: aggressiveEarlyConfirm, now: now
            ) && confirmDoseAdequate
            var unlocked = cur
            unlocked.committedInSession = false
            let reEngage = committedInSession && confirmDoseAdequate && confirmEligibleExceptDoseGate(
                unlocked, score: score, eventualBg: eventualBg, targetBg: targetBg, scoreReadyStreak: scoreReadyStreak,
                aggressiveEarlyConfirm: aggressiveEarlyConfirm, now: now
            )
            if observingFallsBack(cur, score: score) {
                next = fresh(.idle, committed: committedInSession)
            } else if fastConfirm || eligible {
                next = commitEntry
            } else if reEngage {
                next = fresh(.committed, committed: true)
            } else {
                next = Hypothesis(
                    state: .observing,
                    ageCycles: age + bumped,
                    maxScoreInObserving: maxScore,
                    maxEventualOffsetInObserving: maxOffset,
                    committedInSession: committedInSession,
                    lastAge: tickAt,
                    maxScoreAt: maxScoreAt,
                    maxOffsetAt: maxOffsetAt
                )
            }
        case .confirmed:
            next = age >= confirmedToCommittedAge ? fresh(.committed, committed: true) : stay(.confirmed, committed: true)
        case .committed:
            let backOff = deltaAccl < recoveringDecelThreshold && deltaDeclining && delta < recoveringEntryMaxDelta
            next = backOff ? fresh(.recovering, committed: true) : stay(.committed, committed: true)
        case .recovering:
            let reEngage = age >= recoveringReengageMinAge && offset > recoveringReengageOffset
                &&
                (
                    (deltaAccl > recoveringReengageAccl && delta > recoveringReengageDelta) || delta >
                        recoveringReengageRiseDelta
                )
            if reEngage {
                next = fresh(.committed, committed: true)
            } else if delta < 0 || score < recoveringToIdleScore {
                next = fresh(.idle, committed: committedInSession)
            } else {
                next = stay(.recovering, committed: true)
            }
        }
        let inCommit = next.state == .confirmed || next.state == .committed
        next.lastCommit = inCommit ? now : cur.lastCommit
        next.nonPositiveRunStart = delta > 0 ? nil : cur.nonPositiveRunStart ?? now
        return next
    }

    // MARK: - Phase 3 safety gates

    static func iobHeadroomBrake(iob: Double, maxIob: Double) -> Double {
        guard maxIob > 0 else { return 1 }
        switch iob / maxIob {
        case ..<0.50: return 1
        case ..<0.70: return 0.85
        case ..<0.85: return 0.60
        default: return 0.40
        }
    }

    static func decelerationBrake(deltaAccl: Double, delta: Double) -> Double {
        if delta > 8 || deltaAccl >= 0 { return 1 }
        return 0.30 + 0.70 * min(1, max(0, (deltaAccl + 15) / 15))
    }

    static func postActionRiskCheck(dose: Double, risk: Double?, iob: Double, riskAt: ((Double) -> Double)?) -> Double {
        guard let riskAt, let risk else { return 1 }
        let projected = riskAt(iob + dose)
        guard projected > risk + 0.15, projected > 0.40 else { return 1 }
        return max(0.30, 1 - (projected - 0.40) / 0.60)
    }

    /// The dose after the hard gates and brakes, and the hard gate that zeroed it.
    static func phase3(_ dose: Double, _ i: Inputs) -> (dose: Double, hardGate: String?) {
        if !i.enableSmbPreChecks { return (0, "enable_smb_pre_checks") }
        if i.minGuardBg < i.minGuardThreshold { return (0, "min_guard_bg") }
        if i.maxDelta > 0.30 * i.bg { return (0, "max_delta") }
        var dose = min(dose, max(0, i.maxIob - i.iob))
        dose *= iobHeadroomBrake(iob: i.iob, maxIob: i.maxIob)
        dose *= postActionRiskCheck(dose: dose, risk: i.mlHypoRisk, iob: i.iob, riskAt: i.riskAtProjectedIob)
        dose *= decelerationBrake(deltaAccl: i.deltaAccl, delta: i.delta)
        dose *= i.sensorQualityOk ? 1 : 0.7
        if i.roundSmbTo > 0 { dose = (dose / i.roundSmbTo + 1E-9).rounded(.down) * i.roundSmbTo }
        dose = min(dose, 2.5 * i.baseInsulinReq)
        return (max(0, dose), nil)
    }

    // MARK: - Floors and primer

    static func composedFloorTarget(_ state: MealState, _ i: Inputs, budget: Double, hardGateFired: Bool) -> Double? {
        let mealSession = state == .confirmed || state == .committed || state == .recovering
        guard mealSession, i.bg > composedFloorMinBg, i.eventualBg > i.targetBg + composedFloorMinEventualOffset, !i.asleep,
              !i.postRescueWindow, budget > 0
        else { return nil }
        if hardGateFired { return 0 }
        let floored = min(budget * composedFloorFraction, i.committedCapU)
        if state == .recovering, let v1 = i.v1WouldDoseU { return min(floored, v1) }
        return floored
    }

    static func velocityBudgetTarget(_ state: MealState, _ i: Inputs, budget: Double, hardGateFired: Bool) -> Double? {
        guard state != .recovering, i.bg > velocityBudgetMinBg, budget <= velocityBudgetMaxBudget, !i.asleep,
              !i.postRescueWindow
        else { return nil }
        if hardGateFired { return 0 }
        return min(velocityBudgetTier, i.committedCapU)
    }

    static func roundDown(_ dose: Double, _ step: Double) -> Double {
        step > 0 ? (dose / step + 1E-9).rounded(.down) * step : dose
    }

    /// Boost's V1-acceleration primer: a small early dose while OBSERVING a confirm-strength rise.
    static func primer(
        _ i: Inputs,
        state: MealState,
        alreadyPrimedU: Double,
        hypoScale: Double,
        hardGateFired: Bool,
        sessionLocked: Bool
    ) -> Double {
        guard i.primerCapU > 0, state == .observing, alreadyPrimedU <= 0, i.delta >= 3, i.shortAvgDelta >= 3,
              i.recentLowBg >= 80, !i.asleep, !i.exerciseActive, !i.postRescueWindow, !i.mealAnnounced, !hardGateFired,
              !sessionLocked
        else { return 0 }
        let rise = min(1, max(0, (i.delta - 1.5) / (8 - 1.5)))
        let bgRoom = min(1, max(0, (i.bg - 90) / 20)) * min(1, max(0, (220 - i.bg) / 40))
        let iobRoom = i.maxIob > 0 ? min(1, max(0, 1 - i.iob / i.maxIob)) : 0
        let target = i.primerCapU * rise * bgRoom * iobRoom * min(1, max(0, hypoScale))
        let amount = min(roundDown(min(target, max(0, i.maxIob - i.iob)), i.roundSmbTo), target)
        return max(0, amount)
    }

    // MARK: - One cycle

    static func decide(_ i: Inputs, _ persisted: Persisted) -> Decision {
        let now = i.now
        let stale = persisted.meal.lastAge.map { abs(now.timeIntervalSince($0)) / 60 } ?? 0
        let reset = i.profileSwitched || i.pumpSuspended || stale > timeJumpResetMinutes
        let resetState = reset
            ? Hypothesis(committedInSession: persisted.meal.committedInSession, lastCommit: persisted.meal.lastCommit)
            : persisted.meal
        let lockState = releaseEndedSessionLock(resetState, now: now, delta: i.delta)

        let nullTick = persisted.mealLikelyNullAt.map { now.timeIntervalSince($0) >= ageTick } ?? true
        let nullStreak = i.mlMealLikely == nil ? persisted.mealLikelyNullStreak + (nullTick ? 1 : 0) : 0
        let nullAt = i.mlMealLikely == nil && nullTick ? now : persisted.mealLikelyNullAt

        let score = mealSignalScore(
            delta: i.delta,
            deltaAccl: i.deltaAccl,
            mlMealLikely: i.mlMealLikely,
            recentLowBg: i.recentLowBg,
            hour: i.hour,
            exerciseActive: i.exerciseActive,
            cumulativeRise30min: i.cumulativeRise30min,
            nullStreak: nullStreak
        )
        let budget = aggressionBudget(i)
        let velocity = velocityFactor(i.cumulativeRise30min)
        let prospectiveConfirmShot = budget * actionMultiplier(.confirmed, aggression: i.aggression) * velocity
        let confirmDoseFloor = min(min(i.committedCapU, 0.5), 0.8 * i.confirmedCapU)
        let confirmDoseAdequate = prospectiveConfirmShot > confirmDoseFloor
        let scoreReadyStreak = !reset && persisted.scoreReadySince.map { now.timeIntervalSince($0) >= ageTick } == true
        let scoreReadySince = score < confirmScore ? nil : (!reset ? persisted.scoreReadySince : nil) ?? now

        let confirmGate = !confirmEligibleExceptDoseGate(
            lockState, score: score, eventualBg: i.eventualBg, targetBg: i.targetBg, scoreReadyStreak: scoreReadyStreak,
            aggressiveEarlyConfirm: i.aggressiveEarlyConfirm, now: now
        ) ? "n/a" : confirmDoseAdequate ? "pass" : "blocked"

        let next = step(
            resetState,
            score: score,
            eventualBg: i.eventualBg,
            targetBg: i.targetBg,
            delta: i.delta,
            deltaAccl: i.deltaAccl,
            deltaDeclining: deltaDeclining(i.deltaHistory),
            asleep: i.asleep,
            exerciseActive: i.exerciseActive,
            fastConfirmEnabled: i.fastCarbConfirm && i.recentLowBg >= fastConfirmMinRecentLow,
            confirmDoseAdequate: confirmDoseAdequate,
            scoreReadyStreak: scoreReadyStreak,
            aggressiveEarlyConfirm: i.aggressiveEarlyConfirm,
            mealAnnounced: i.mealAnnounced,
            now: now
        )
        let sessionStarted = (next.state == .confirmed && lockState.state != .confirmed)
            ||
            (
                next.state == .committed && !lockState
                    .committedInSession && (lockState.state == .idle || lockState.state == .observing)
            )

        let multiplier = actionMultiplier(next.state, aggression: i.aggression)
        let insulinToDeliver = stateCap(
            next.state,
            dose: budget * multiplier * velocity,
            confirmedCap: i.confirmedCapU,
            committedCap: i.committedCapU
        )
        let gated = phase3(insulinToDeliver, i)
        let hardGateFired = gated.hardGate != nil
        var finalDose = gated.dose

        // primer insulin decays with a 90-minute time constant, and a session nets out what was primed beyond the cap
        var primerAppliedU = next.state == .idle ? 0 : persisted.primerAppliedU
        var primerIobU = persisted.primerIobU
        if let updated = persisted.primerIobUpdatedAt, now > updated {
            primerIobU *= exp(-now.timeIntervalSince(updated) / 60 / primerIobTauMinutes)
        }
        var primerNettingResidualU = next.state == .idle ? 0 : persisted.primerNettingResidualU
        if sessionStarted {
            primerNettingResidualU = max(0, primerIobU - i.primerCapU)
            primerIobU = min(primerIobU, i.primerCapU)
        }

        let floorTarget = composedFloorTarget(next.state, i, budget: budget, hardGateFired: hardGateFired)
        let floorWouldAdd: Double?
        if i.composedFloorActive {
            let deliverable = floorTarget.map { target in
                max(0, roundDown(min(target, max(0, i.maxIob - i.iob), 2.5 * i.baseInsulinReq), i.roundSmbTo))
            } ?? 0
            finalDose = max(gated.dose, deliverable)
            floorWouldAdd = floorTarget.map { _ in finalDose - gated.dose }
        } else {
            floorWouldAdd = floorTarget.map { max(0, $0 - gated.dose) }
        }

        let vbTarget = velocityBudgetTarget(next.state, i, budget: budget, hardGateFired: hardGateFired)
        let velocityBudgetWouldAdd: Double?
        var velocityBudgetExempt = false
        if i.velocityBudgetActive {
            let deliverable = vbTarget.map { max(0, roundDown(min($0, max(0, i.maxIob - i.iob)), i.roundSmbTo)) } ?? 0
            let lifted = max(finalDose, deliverable)
            velocityBudgetExempt = vbTarget != nil && lifted > finalDose
            finalDose = lifted
            velocityBudgetWouldAdd = vbTarget.map { _ in finalDose - gated.dose }
        } else {
            velocityBudgetWouldAdd = vbTarget.map { max(0, $0 - gated.dose) }
        }

        let primerBolus = primer(
            i,
            state: next.state,
            alreadyPrimedU: primerAppliedU,
            hypoScale: hypoRiskScale(i.mlHypoRisk, caution: i.hypoCaution),
            hardGateFired: hardGateFired,
            sessionLocked: next.committedInSession
        )
        if primerBolus > 0 {
            primerAppliedU = primerBolus
            primerIobU += primerBolus
            if !i.primerUseTempBasal {
                let nonPrimer = next.state == .confirmed || next.state == .committed || velocityBudgetExempt
                    || i.v1WouldDoseU == nil ? finalDose : min(finalDose, max(0, i.v1WouldDoseU ?? 0))
                finalDose = min(nonPrimer + primerBolus, max(0, i.maxIob - i.iob))
            }
        }
        if next.state == .confirmed || next.state == .committed, primerNettingResidualU > 0 {
            let net = min(primerNettingResidualU, finalDose)
            finalDose = max(0, finalDose - net)
            primerNettingResidualU -= net
        }

        var persistedNext = persisted
        persistedNext.meal = next
        persistedNext.mealLikelyNullStreak = nullStreak
        persistedNext.mealLikelyNullAt = nullAt
        persistedNext.lastCycleScore = score
        persistedNext.scoreReadySince = scoreReadySince
        persistedNext.primerAppliedU = primerAppliedU
        persistedNext.primerNettingResidualU = primerNettingResidualU
        persistedNext.primerIobU = primerIobU
        persistedNext.primerIobUpdatedAt = now
        return Decision(
            finalDose: finalDose,
            score: score,
            state: next.state,
            age: next.ageCycles,
            reset: reset,
            budget: budget,
            actionMultiplier: multiplier,
            velocityFactor: velocity,
            insulinToDeliver: insulinToDeliver,
            hardGate: gated.hardGate,
            confirmGate: confirmGate,
            sessionStarted: sessionStarted,
            persisted: persistedNext,
            floorWouldAdd: floorWouldAdd,
            velocityBudgetWouldAdd: velocityBudgetWouldAdd,
            velocityBudgetExempt: velocityBudgetExempt,
            primerBolusU: primerBolus,
            primerUseTempBasal: i.primerUseTempBasal
        )
    }

    /// What the shadow logs for a loop.
    struct Shadow: Codable, Equatable {
        var state: MealState
        var age: Int
        var score: Double
        var budget: Double
        /// After the state's multiplier and cap, before the safety gates.
        var insulinToDeliver: Double
        /// What V5 would give instead of oref's SMB.
        var wouldDose: Double
        var hardGate: String?
        var confirmGate: String
        /// A meal session began this loop (its first confirmed cycle): what Boost's tranche deriver labels.
        var sessionStarted: Bool
        var floorWouldAdd: Double?
        var velocityBudgetWouldAdd: Double?
        var velocityBudgetExempt: Bool?
        var primerBolusU: Double?
        var primerUseTempBasal: Bool?

        init(_ decision: Decision) {
            state = decision.state
            age = decision.age
            score = decision.score
            budget = decision.budget
            insulinToDeliver = decision.insulinToDeliver
            wouldDose = decision.finalDose
            hardGate = decision.hardGate
            confirmGate = decision.confirmGate
            sessionStarted = decision.sessionStarted
            floorWouldAdd = decision.floorWouldAdd
            velocityBudgetWouldAdd = decision.velocityBudgetWouldAdd
            velocityBudgetExempt = decision.velocityBudgetExempt
            primerBolusU = decision.primerBolusU
            primerUseTempBasal = decision.primerUseTempBasal
        }
    }
}
