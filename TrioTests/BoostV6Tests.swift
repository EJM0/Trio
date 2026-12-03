import Foundation
import Testing

@testable import Trio

@Suite("Boost V6: V5 doses in place of oref's SMB") struct BoostV6Tests {
    private func inputs(
        v5: Double,
        state: BoostV5.MealState,
        oref: Double = 0.3,
        recentLow45: Double = 110,
        gateOpen: Bool = true,
        asleep: Bool = false,
        smbLast60: Double = 0,
        maxBolus: Double? = 5
    ) -> BoostV6.Inputs {
        BoostV6.Inputs(
            v5Dose: v5, state: state, orefSMB: oref, recentLow45: recentLow45, gateOpen: gateOpen, asleep: asleep,
            smbLast60: smbLast60, cumulativeCap60: 3.5, maxBolus: maxBolus, increment: 0.05
        )
    }

    @Test("In a meal V5's dose stands; outside one it never exceeds oref's") func caps() {
        #expect(BoostV6.dose(inputs(v5: 1.23, state: .confirmed)) == .init(dose: 1.2, note: "meal"))
        #expect(BoostV6.dose(inputs(v5: 1.2, state: .observing)) == .init(dose: 0.3, note: "no-meal cap"))
        // V5 may also give less than oref
        #expect(BoostV6.dose(inputs(v5: 0.1, state: .idle)).dose == 0.1)
        #expect(BoostV6.dose(inputs(v5: 1.2, state: .committed, recentLow45: 70)) == .init(dose: 0.3, note: "post-rescue cap"))
    }

    @Test("Sleep and the night window leave oref's SMB") func standsDown() {
        #expect(BoostV6.dose(inputs(v5: 1.2, state: .confirmed, asleep: true)).dose == 0.3)
        #expect(BoostV6.dose(inputs(v5: 1.2, state: .confirmed, gateOpen: false)).dose == 0.3)
    }

    @Test("The 60-minute total limits only what V6 adds; max bolus caps everything") func totals() {
        #expect(BoostV6.dose(inputs(v5: 2, state: .confirmed, smbLast60: 3)).dose == 0.5)
        #expect(BoostV6.dose(inputs(v5: 2, state: .confirmed, smbLast60: 3.5)).dose == 0.3)
        #expect(BoostV6.dose(inputs(v5: 2, state: .confirmed, maxBolus: 1)).dose == 1)
    }

    @Test("The page's knobs win over auto-config, within Boost's bounds") func knobs() {
        let defaults = UserDefaults(suiteName: "BoostV6Tests")!
        defaults.removePersistentDomain(forName: "BoostV6Tests")
        let config = BoostAutoConfig.Operative(BoostAutoConfig.Suggestion(
            hypoCaution: 1.3, aggression: 0.92, confirmedCapU: 3, committedCapU: 0.6, cumulativeSmbCap60MinU: 4.2,
            fastCarbConfirm: true, aggressiveEarlyConfirm: false, velocityBudgetFloor: false, primerFrac: 0.6,
            primerCapU: 0.36, primerTbrFallback: true, trancheThreshold: nil, wellControlled: false, below70: 3,
            below54: 0.5, readings: 4000, derivedAt: Date(), lookbackDays: 14, rationale: []
        ))
        #expect(BoostV6.Knobs.effective(autoConfig: config, defaults: defaults).aggression == 0.92)
        defaults.set(9.0, forKey: BoostV6.Knobs.Key.aggression)
        defaults.set(2.0, forKey: BoostV6.Knobs.Key.confirmedCap)
        let knobs = BoostV6.Knobs.effective(autoConfig: config, defaults: defaults)
        #expect(knobs.aggression == 1.6 && knobs.confirmedCapU == 2 && knobs.hypoCaution == 1.3)
        #expect(knobs.cumulativeCap60 == 3.2)
    }

    @Test("Five equal readings over 20 minutes are a stuck sensor") func flat() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let stuck = (0 ..< 5).map { (date: now.addingTimeInterval(-Double($0) * 300), glucose: 120) }
        #expect(BoostV6.flat(stuck))
        var moving = stuck
        moving[2].glucose = 121
        #expect(!BoostV6.flat(moving))
    }

    @Test("Boost's scores exist only in oref's eventual-BG-above-max branch") func highBranch() {
        #expect(BoostV6.orefInHighBranch(reason: "COB: 0, Dev: 4; Eventual BG 180 >= 120,  insulinReq 0.8. "))
        #expect(!BoostV6.orefInHighBranch(reason: "COB: 0, Dev: -2; Eventual BG 84 < 100, setting 0.2U/hr. "))
    }
}
