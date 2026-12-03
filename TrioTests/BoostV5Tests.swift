import Foundation
import Testing

@testable import Trio

@Suite("Boost V5 meal hypothesis, stage 4 shadow") struct BoostV5Tests {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    private func inputs(
        at minute: Int,
        delta: Double,
        shortAvgDelta: Double,
        bg: Double,
        eventualBg: Double,
        insulinReq: Double = 1,
        iob: Double = 0.5,
        minGuardBg: Double = 120,
        mealLikely: Double? = 0.5
    ) -> BoostV5.Inputs {
        BoostV5.Inputs(
            delta: delta,
            shortAvgDelta: shortAvgDelta,
            longAvgDelta: shortAvgDelta / 2,
            bg: bg,
            eventualBg: eventualBg,
            targetBg: 100,
            minGuardBg: minGuardBg,
            minGuardThreshold: 70,
            iob: iob,
            maxIob: 6,
            baseInsulinReq: insulinReq,
            roundSmbTo: 0.05,
            mlHypoRisk: 0.05,
            mlMealLikely: mealLikely,
            recentLowBg: 100,
            hour: 13,
            now: start.addingTimeInterval(Double(minute) * 60)
        )
    }

    @Test("The meal score weighs its seven terms as Boost does") func score() {
        let score = BoostV5.mealSignalScore(
            delta: 10, deltaAccl: 20, mlMealLikely: 0.5, recentLowBg: 100, hour: 13, exerciseActive: false,
            cumulativeRise30min: 40, nullStreak: 0
        )
        #expect(abs(score - 0.691666666666667) < 1E-9)
        // without the meal model for three cycles the other weights fill in
        let renormalized = BoostV5.mealSignalScore(
            delta: 10, deltaAccl: 20, mlMealLikely: nil, recentLowBg: 100, hour: 13, exerciseActive: false,
            cumulativeRise30min: 40, nullStreak: 3
        )
        #expect(abs(renormalized - (0.591666666666667 * 1.07 / 0.87)) < 1E-9)
    }

    @Test("Budget and brakes") func budget() {
        #expect(BoostV5.hypoRiskScale(0.2, caution: 1) == 1)
        #expect(abs(BoostV5.hypoRiskScale(0.65, caution: 1) - 0.5) < 1E-12)
        #expect(BoostV5.iobHeadroomBrake(iob: 3.6, maxIob: 6) == 0.85)
        #expect(BoostV5.decelerationBrake(deltaAccl: -15, delta: 2) == 0.3)
        #expect(BoostV5.decelerationBrake(deltaAccl: -15, delta: 9) == 1)
        #expect(BoostV5.velocityFactor(37.5) == 0.7)
    }

    @Test("A sharp unannounced rise confirms once, commits, and the session lock holds") func meal() {
        var state = BoostV5.Persisted()
        var states: [BoostV5.MealState] = []
        var doses: [Double] = []
        var sessions = 0
        // flat, then rising 9 mg/dL per 5 min with eventual BG far above target
        for cycle in 0 ..< 12 {
            let rising = cycle >= 2
            let decision = BoostV5.decide(
                inputs(
                    at: cycle * 5,
                    delta: rising ? 9 : 0,
                    shortAvgDelta: rising ? 6 : 0,
                    bg: 110 + Double(max(0, cycle - 1)) * 9,
                    eventualBg: rising ? 200 : 110,
                    insulinReq: rising ? 1.2 : 0
                ),
                state
            )
            state = decision.persisted
            states.append(decision.state)
            doses.append(decision.finalDose)
            if decision.sessionStarted { sessions += 1 }
        }
        #expect(states.prefix(2).allSatisfy { $0 == .idle })
        #expect(states.contains(.confirmed))
        #expect(states.last == .committed)
        #expect(sessions == 1)
        let confirmIndex = states.firstIndex(of: .confirmed)!
        // the confirm shot is the budget × 1.8, within the 2.5 U cap; committed cycles hold to 0.5 U
        #expect(doses[confirmIndex] > 0.5 && doses[confirmIndex] <= BoostV5.confirmedCap)
        #expect(doses.suffix(from: confirmIndex + 1).allSatisfy { $0 <= BoostV5.committedCap + 1E-9 })
    }

    @Test("A predicted low zeroes the dose") func hardGate() {
        let decision = BoostV5.decide(
            inputs(at: 0, delta: 9, shortAvgDelta: 6, bg: 140, eventualBg: 200, insulinReq: 1.2, minGuardBg: 60),
            .init()
        )
        #expect(decision.finalDose == 0 && decision.hardGate == "min_guard_bg")
    }

    @Test("A gap of more than 30 minutes resets the hypothesis") func reset() {
        var state = BoostV5.Persisted()
        state.meal = BoostV5.Hypothesis(state: .committed, ageCycles: 3, committedInSession: true, lastAge: start)
        let decision = BoostV5.decide(inputs(at: 45, delta: 0, shortAvgDelta: 0, bg: 120, eventualBg: 120, insulinReq: 0), state)
        #expect(decision.reset && decision.state == .idle)

        // a suspended pump resets it too, keeping the session lock
        var suspended = inputs(at: 5, delta: 0, shortAvgDelta: 0, bg: 120, eventualBg: 120, insulinReq: 0)
        suspended.pumpSuspended = true
        let afterSuspend = BoostV5.decide(suspended, state)
        #expect(afterSuspend.reset && afterSuspend.state == .idle && afterSuspend.persisted.meal.committedInSession)
    }

    @Test("Auto-config sets V5's knobs from the history") func autoConfig() {
        var history = BoostAutoConfig.History(
            days: 14, readings: 4000, tddMedian: 40, manualBoluses: (1 ... 12).map(Double.init),
            smbs: [0.1, 0.2, 0.3, 0.4], below70: 5, below54: 0.5
        )
        let suggestion = BoostAutoConfig.compute(history, now: start, lookbackDays: 14)!
        #expect(suggestion.hypoCaution == 1.3)
        #expect(suggestion.aggression == 0.92)
        #expect(suggestion.confirmedCapU == 7.5)
        #expect(suggestion.committedCapU == 1)
        #expect(suggestion.cumulativeSmbCap60MinU == 9.5)
        #expect(suggestion.fastCarbConfirm && !suggestion.aggressiveEarlyConfirm)

        history.below70 = 7
        #expect(BoostAutoConfig.compute(history, now: start, lookbackDays: 14)?.aggression == 0.85)
        history.days = 6
        #expect(BoostAutoConfig.compute(history, now: start, lookbackDays: 14) == nil)
    }
}
