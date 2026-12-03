import Foundation
import Testing

@testable import Trio

@Suite("Boost stages 5–7: auto-config rules, V6 extras, adaptive parts") struct BoostAdaptiveTests {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    private let day: TimeInterval = 24 * 60 * 60

    @Test("V6 acts only where oref reached its SMB step and the interval ran out") func orefMayBolus() {
        #expect(BoostV6.orefMayBolus(reason: "COB: 0, Dev: 4; Eventual BG 180 >= 120,  insulinReq 0.8. Microbolusing 0.4U. "))
        #expect(
            !BoostV6
                .orefMayBolus(reason: "COB: 0; Eventual BG 180 >= 120,  insulinReq 0.8. Waiting 1m 30s to microbolus again. ")
        )
        #expect(!BoostV6.orefMayBolus(reason: "COB: 0; BG 65 < 70, setting 0U/hr. "))
    }

    @Test("A tranche holds the rest of the confirm shot and releases it on a continuing rise") func tranche() {
        var tranche = BoostV6.Tranche()
        #expect(tranche.confirm(now: start, bg: 140, dose: 1.2, fraction: 0.5) == 0.6)
        // too early
        #expect(tranche.release(
            now: start.addingTimeInterval(300),
            bg: 150,
            threshold: 0.48,
            inMeal: true,
            hardGateFired: false,
            postRescue: false,
            ceiling: 2
        ).units == 0)
        #expect(tranche.pending != nil)
        let released = tranche.release(
            now: start.addingTimeInterval(600),
            bg: 165,
            threshold: 0.48,
            inMeal: true,
            hardGateFired: false,
            postRescue: false,
            ceiling: 0.4
        )
        #expect(released.units == 0.4 && released.note == "tranche clamped" && tranche.pending == nil)

        _ = tranche.confirm(now: start, bg: 140, dose: 1, fraction: 0.5)
        #expect(tranche.release(
            now: start.addingTimeInterval(600),
            bg: 150,
            threshold: 0.48,
            inMeal: false,
            hardGateFired: false,
            postRescue: false,
            ceiling: 2
        ).units == 0)
        #expect(tranche.pending == nil)
        #expect(BoostV6.Tranche.ceiling(dose: 0.5, maxIob: 6, iob: 2, confirmedCap: 2.5) == 2)
    }

    @Test("A protective temp always wins over the primer") func primerTemp() {
        #expect(BoostV6.primerTemp(baseRate: 0, currentBasal: 1, primerRate: 1.6) == .skipProtective)
        #expect(BoostV6.primerTemp(baseRate: 2, currentBasal: 1, primerRate: 1.6) == .subsumed)
        #expect(BoostV6.primerTemp(baseRate: nil, currentBasal: 1, primerRate: 1.6) == .apply)
    }

    private func suggestion(
        below70: Double = 2,
        below54: Double = 0.5,
        confirmed: Double = 3,
        aggression: Double = 1,
        wellControlled: Bool = false
    ) -> BoostAutoConfig.Suggestion {
        BoostAutoConfig.Suggestion(
            hypoCaution: 1, aggression: aggression, confirmedCapU: confirmed, committedCapU: 0.5, cumulativeSmbCap60MinU: 4,
            fastCarbConfirm: true, aggressiveEarlyConfirm: wellControlled, velocityBudgetFloor: wellControlled, primerFrac: 0.6,
            primerCapU: 0.3, primerTbrFallback: !wellControlled, trancheThreshold: nil, wellControlled: wellControlled,
            below70: below70, below54: below54, readings: 8000, derivedAt: start, lookbackDays: 28, rationale: []
        )
    }

    @Test("Re-derivation tracks from a baseline, steps at most 25 % and holds loosening on time below range") func redrive() {
        var operative = BoostAutoConfig.Operative(suggestion())
        // first run records baselines only
        #expect(BoostAutoConfig.redrive(&operative, with: suggestion()).isEmpty)
        #expect(operative.baselines["confirmedCapU"] == 3)
        // the derivation doubles: the cap moves by at most 25 %
        _ = BoostAutoConfig.redrive(&operative, with: suggestion(confirmed: 6))
        #expect(operative.confirmedCapU == 3.75)
        // the same raise with time below range high is held
        var held = BoostAutoConfig.Operative(suggestion())
        _ = BoostAutoConfig.redrive(&held, with: suggestion())
        _ = BoostAutoConfig.redrive(&held, with: suggestion(below70: 5, confirmed: 6))
        #expect(held.confirmedCapU == 3)
        // aggression must repeat once and is never auto-raised above 1.0
        var aggressive = BoostAutoConfig.Operative(suggestion(aggression: 0.85))
        _ = BoostAutoConfig.redrive(&aggressive, with: suggestion(aggression: 0.85))
        _ = BoostAutoConfig.redrive(&aggressive, with: suggestion(aggression: 1))
        #expect(aggressive.aggression == 0.85)
        _ = BoostAutoConfig.redrive(&aggressive, with: suggestion(aggression: 1))
        #expect(aggressive.aggression == 1)
    }

    @Test("An insulin-adding switch turns on only after two windows in a row allow it") func switches() {
        var operative = BoostAutoConfig.Operative(suggestion())
        #expect(!operative.velocityBudgetFloor)
        _ = BoostAutoConfig.redrive(&operative, with: suggestion(below70: 1, below54: 0.1, wellControlled: true))
        #expect(!operative.velocityBudgetFloor)
        _ = BoostAutoConfig.redrive(&operative, with: suggestion(below70: 1, below54: 0.1, wellControlled: true))
        #expect(operative.velocityBudgetFloor && !operative.primerTbrFallback)
        _ = BoostAutoConfig.redrive(&operative, with: suggestion())
        #expect(!operative.velocityBudgetFloor && operative.primerTbrFallback)
    }

    @Test("The tranche threshold comes from labelled confirm episodes") func trancheThreshold() {
        #expect(BoostAutoConfig.Tranche.grid.first == 0.2 && BoostAutoConfig.Tranche.grid.last == 0.8)
        let few = Array(repeating: BoostAutoConfig.Tranche.Episode(probability: 0.5, large: true), count: 10)
        #expect(BoostAutoConfig.Tranche.derive(few).threshold == nil)
        let episodes = (0 ..< 8).map { _ in BoostAutoConfig.Tranche.Episode(probability: 0.3, large: false) }
            + (0 ..< 8).map { _ in BoostAutoConfig.Tranche.Episode(probability: 0.7, large: true) }
        let derived = BoostAutoConfig.Tranche.derive(episodes)
        #expect(derived.threshold == 0.3 && derived.youdenJ == 1)
        let onsets = BoostAutoConfig.Tranche.confirmOnsets([
            (start, false), (start.addingTimeInterval(300), true), (start.addingTimeInterval(600), true),
            (start.addingTimeInterval(900), false), (start.addingTimeInterval(1200), true)
        ])
        #expect(onsets == [start.addingTimeInterval(300), start.addingTimeInterval(1200)])
    }

    @Test(
        "Boost's ISF: the profile's by default, its TDD log curve in TDD mode, guarded against an implausible TDD"
    ) func boostISF() {
        // Boost's default (TDD off): the profile's ISF whatever the glucose
        #expect(BoostAdaptive.boostISF(profileSens: 50, bg: 99, insulinPeak: 75, tdd: nil) == 50)
        #expect(BoostAdaptive.boostISF(profileSens: 50, bg: 180, insulinPeak: 75, tdd: nil) == 50)
        // TDD mode: lower ISF (stronger insulin) as glucose rises
        let tdd40 = BoostAdaptive.TDD(sevenDay: 40, lastDay: 40, last24h: 40)
        let at99 = BoostAdaptive.boostISF(profileSens: 50, bg: 99, insulinPeak: 75, tdd: tdd40)!
        #expect(abs(at99 - 1800 / (40 * log(99.0 / 55 + 1))) < 1E-9)
        #expect(BoostAdaptive.boostISF(profileSens: 50, bg: 180, insulinPeak: 75, tdd: tdd40)! < at99)
        let low = BoostAdaptive.TDD(sevenDay: 3, lastDay: 3, last24h: 3)
        #expect(abs(BoostAdaptive.boostISF(profileSens: 50, bg: 99, insulinPeak: 75, tdd: low)! - 50) < 1E-9)
        let real = BoostAdaptive.TDD(sevenDay: 40, lastDay: 40, last24h: 40)
        #expect(BoostAdaptive.boostISF(profileSens: 50, bg: 99, insulinPeak: 75, tdd: real)! != 50)
    }

    @Test("A learned time moves the configured one by at most 90 minutes, the wake only later") func band() {
        #expect(BoostAdaptive.clampToBand(23 * 60 + 30, configured: 22 * 60) == 23 * 60 + 30)
        #expect(BoostAdaptive.clampToBand(1 * 60, configured: 22 * 60) == 23 * 60 + 30)
        #expect(BoostAdaptive.clampToBand(6 * 60, configured: 7 * 60, allowEarlier: false) == 7 * 60)
        #expect(BoostAdaptive.circularMean([23 * 60 + 50, 10]) == 0)
    }

    @Test("Meal times cluster over several days and announce the meal ahead") func mealTimes() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        var meals = BoostAdaptive.MealTimes()
        for d in 0 ..< 6 { BoostAdaptive.record(&meals, at: start.addingTimeInterval(Double(d) * day)) }
        let minute = calendar.component(.hour, from: start) * 60 + calendar.component(.minute, from: start)
        #expect(BoostAdaptive.modes(meals, calendar: calendar).count == 1)
        #expect(BoostAdaptive.preMeal(meals, nowMinute: (minute - 50 + 1440) % 1440, calendar: calendar)?.ahead == 50)
        #expect(BoostAdaptive.preMeal(meals, nowMinute: (minute - 20 + 1440) % 1440, calendar: calendar) == nil)
    }

    @Test("Recovery opens after ten minutes of exercise and a rebound after a low closes it") func recovery() {
        var r = BoostAdaptive.Recovery()
        BoostAdaptive.updateRecovery(&r, state: "VIGOROUS_AEROBIC", now: start, recentLow: 120, bg: 130)
        BoostAdaptive.updateRecovery(&r, state: "normal", now: start.addingTimeInterval(20 * 60), recentLow: 120, bg: 130)
        #expect(r.until == start.addingTimeInterval(20 * 60 + 2.5 * 3600) && r.target == 144 && r.scale == 0.4)
        BoostAdaptive.updateRecovery(&r, state: "normal", now: start.addingTimeInterval(40 * 60), recentLow: 65, bg: 90)
        #expect(r.until == nil)
    }

    @Test("Night mode and the rebound scale") func reductions() {
        #expect(BoostAdaptive.nightModeBlocksSMB(inNight: true, bg: 120, target: 100))
        #expect(!BoostAdaptive.nightModeBlocksSMB(inNight: true, bg: 130, target: 100))
        #expect(BoostAdaptive.reboundScale(bg: 100) == 0.3 && abs(BoostAdaptive.reboundScale(bg: 145) - 0.65) < 1E-12)
    }

    @Test("The insulin-need watch flags a sustained change in the daily dose") func insulinNeed() {
        let baseline = (0 ..< 30)
            .map {
                BoostAdaptive
                    .NeedDay(start: start.addingTimeInterval(Double($0) * day), tdd: 40 + Double($0 % 3), scheduledBasal: 20) }
        let higher = (30 ..< 35)
            .map { BoostAdaptive.NeedDay(start: start.addingTimeInterval(Double($0) * day), tdd: 48, scheduledBasal: 20) }
        #expect(BoostAdaptive.insulinNeed(baseline + higher).status == .above)
        let same = (30 ..< 35)
            .map { BoostAdaptive.NeedDay(start: start.addingTimeInterval(Double($0) * day), tdd: 41, scheduledBasal: 20) }
        #expect(BoostAdaptive.insulinNeed(baseline + same).status == .within)
        var changed = baseline + same
        changed[33].scheduledBasal = 25
        #expect(BoostAdaptive.insulinNeed(changed).status == .profileChanged)
        #expect(BoostAdaptive.insulinNeed(Array(same.prefix(3))).status == .fewDays)
    }

    @Test("Activity load against the personal step baseline") func activityLoad() {
        #expect(BoostAdaptive.activityLoad(yesterday: 16000, dayBefore: 16000, baseline: 8000) == 15)
        #expect(BoostAdaptive.activityLoad(yesterday: 3200, dayBefore: 3200, baseline: 8000) == -8)
        #expect(BoostAdaptive.activityLoad(yesterday: nil, dayBefore: nil, baseline: 8000) == nil)
        #expect(BoostAdaptive.intradayLoad(stepsToday: 8000, baseline: 8000, hour: 12)! == 15)
    }

    @Test("The night from the watch's sleep records: merged blocks, each night's longest, from 7 nights") func healthNight() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let midnight = calendar.startOfDay(for: start)
        var periods: [(start: Date, end: Date)] = []
        for night in 0 ..< 8 {
            let base = midnight.addingTimeInterval(Double(night) * day)
            // 23:30–03:00, a 20-minute wake, 03:20–07:00, and a short nap in the afternoon
            periods.append((base.addingTimeInterval(23.5 * 3600), base.addingTimeInterval(27 * 3600)))
            periods.append((base.addingTimeInterval(27.33 * 3600), base.addingTimeInterval(31 * 3600)))
            periods.append((base.addingTimeInterval(15 * 3600), base.addingTimeInterval(15.5 * 3600)))
        }
        let night = BoostAdaptive.healthNight(periods, calendar: calendar)
        #expect(night == BoostAdaptive.HealthNight(startMinute: 23 * 60 + 30, wakeMinute: 7 * 60, nights: 8))
        #expect(BoostAdaptive.healthNight(Array(periods.prefix(6 * 3)), calendar: calendar) == nil)
    }

    @Test("The basal profile's daily total, which tells a profile change from a change in need") func dailyBasal() {
        #expect(BoostAdaptive.dailyBasal([(0, 0.8), (360, 1.2), (1320, 0.8)]) == 0.8 * 6 + 1.2 * 16 + 0.8 * 2)
        #expect(BoostAdaptive.dailyBasal([]) == nil)
    }

    private func activity(_ state: String, percent: Int, target: Double?) -> BoostActivity.Shadow {
        BoostActivity.Shadow(
            classification: .init(state: state, profilePercent: percent, target: target), sleep: .awake, gateOpen: true,
            steps15: 0, steps60: 0, stepsFeed: "phone"
        )
    }

    @Test("Stages 3 and 7 in oref: each part only with its switch, the user's override and temp target win") func adjustment() {
        let walking = activity("ACTIVE", percent: 80, target: 150)
        let all = BoostAdaptive.Switches(activity: true, inactivity: true, recoveryTarget: true, preMeal: true)
        #expect(BoostAdaptive.adjustment(
            activity: walking,
            recoveryTarget: nil,
            preMealTarget: nil,
            userOverride: false,
            tempTarget: false,
            switches: .init()
        ) == nil)
        let active = BoostAdaptive.adjustment(
            activity: walking,
            recoveryTarget: nil,
            preMealTarget: nil,
            userOverride: false,
            tempTarget: false,
            switches: all
        )
        #expect(active?.percent == 80 && active?.target == 150)
        // the user's override wins over all of it
        #expect(BoostAdaptive.adjustment(
            activity: walking,
            recoveryTarget: 144,
            preMealTarget: nil,
            userOverride: true,
            tempTarget: false,
            switches: all
        ) == nil)
        // a temp target keeps the percentage but no target
        let underTempTarget = BoostAdaptive.adjustment(
            activity: walking,
            recoveryTarget: nil,
            preMealTarget: nil,
            userOverride: false,
            tempTarget: true,
            switches: all
        )
        #expect(underTempTarget?.percent == 80 && underTempTarget?.target == nil)
        // recovery comes before the activity target; the inactivity raise needs its own switch
        #expect(BoostAdaptive.adjustment(
            activity: walking,
            recoveryTarget: 144,
            preMealTarget: nil,
            userOverride: false,
            tempTarget: false,
            switches: all
        )?.target == 144)
        let still = activity("INACTIVE", percent: 130, target: nil)
        var noRaise = all
        noRaise.inactivity = false
        #expect(BoostAdaptive.adjustment(
            activity: still,
            recoveryTarget: nil,
            preMealTarget: nil,
            userOverride: false,
            tempTarget: false,
            switches: noRaise
        ) == nil)
        #expect(BoostAdaptive.adjustment(
            activity: still,
            recoveryTarget: nil,
            preMealTarget: 72,
            userOverride: false,
            tempTarget: false,
            switches: all
        ) == BoostAdaptive.Adjustment(
            percent: 130, target: 72, reason: "inactive 130 % + pre-meal target 72"
        ))
    }
}
