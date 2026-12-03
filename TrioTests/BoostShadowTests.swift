import Foundation
import Testing

@testable import Trio

@Suite("Boost shadow: models, features and the lag buffer") struct BoostShadowTests {
    private let hypo = BoostTreeModel.bundled("hypo_risk_model")!
    private let hypoV13 = BoostTreeModel.bundled("hypo_risk_model_v13_shadow")!
    private let meal = BoostTreeModel.bundled("meal_likelihood_model")!
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    /// Six cycles five minutes apart ending at `cgm`, glucose 3 mg/dL higher per cycle back.
    private func ring(cgm: Double, current: BoostFeatures.Snapshot) -> BoostFeatures.RingBuffer {
        var ring = BoostFeatures.RingBuffer()
        for back in (0 ..< 6).reversed() {
            var snapshot = current
            snapshot.date = current.date.addingTimeInterval(-Double(back) * 300)
            snapshot.cgm = cgm + Double(back) * 3
            ring.push(snapshot)
        }
        return ring
    }

    // Reference values from an independent Python scorer over the same JSON files.
    @Test("Scores match the reference implementation") func parity() {
        let falling: [String: Double] = [
            "cgm_mgdl": 82, "iob_iob": 2.4, "iob_basaliob": 0.3, "bg_above_target": -18, "direction_num": -1, "hour": 14,
            "iob_activity": 0.035, "sug_insulinReq": 0, "sug_COB": 0, "sug_eventualBG": 55, "sug_expectedDelta": -4.2,
            "sug_minDelta": -6.5, "sug_TDD": 42, "iob_bolusiob": 2.1, "iob_netbasalinsulin": 0.4,
            "recent_smb_units_60m": 1.6, "time_since_last_smb_min": 12
        ]
        let current = BoostFeatures.Snapshot(
            date: start, cgm: 82, iob: 2.4, activity: 0.035, eventualBG: 55, recentSMB60: 1.6, minDelta: -6.5
        )
        let ring = ring(cgm: 82, current: current)
        let features = BoostFeatures.vector(names: hypo.featureNames, current: current, ring: ring, statics: falling)
        #expect(features.count == 53)
        #expect(abs(hypo.probability(features)! - 0.389772886234262) < 1E-12)
        #expect(abs(hypoV13.probability(features)! - 0.7499998622825795) < 1E-12)
        let mealFeatures = BoostFeatures.vector(names: meal.featureNames, current: current, ring: ring, statics: falling)
        #expect(abs(meal.probability(mealFeatures)! - 0.752239776363427) < 1E-12)

        #expect(abs(hypo.probability(Array(repeating: 0, count: 53))! - 0.8617392627434369) < 1E-12)
        #expect(hypo.probability([0, 0]) == nil)
    }

    @Test("Extra loops replace the newest cycle; the buffer keeps five-minute steps") func spacing() {
        var ring = BoostFeatures.RingBuffer()
        let snapshot = BoostFeatures.Snapshot(
            date: start,
            cgm: 100,
            iob: 0,
            activity: 0,
            eventualBG: 100,
            recentSMB60: 0,
            minDelta: 0
        )
        ring.push(snapshot)
        var early = snapshot
        early.date = start.addingTimeInterval(120)
        early.cgm = 104
        ring.push(early)
        #expect(ring.snapshots.count == 1)
        #expect(ring.lagged(0)?.cgm == 104)

        var next = snapshot
        next.date = early.date.addingTimeInterval(4 * 60 + 40) // within the 30 s tolerance
        ring.push(next)
        #expect(ring.snapshots.count == 2)
        let second = next.date
        for step in 1 ... 8 {
            next.date = second.addingTimeInterval(Double(step) * 300)
            ring.push(next)
        }
        #expect(ring.snapshots.count == 6)
        #expect(ring.lagged(6) == nil)
    }

    @Test("A gap drops the history from before it") func stale() {
        var ring = BoostFeatures.RingBuffer()
        let snapshot = BoostFeatures.Snapshot(
            date: start,
            cgm: 100,
            iob: 0,
            activity: 0,
            eventualBG: 100,
            recentSMB60: 0,
            minDelta: 0
        )
        ring.push(snapshot)
        var later = snapshot
        later.date = start.addingTimeInterval(36 * 60)
        ring.push(later)
        #expect(ring.snapshots == [later])
        // lags the buffer can't fill fall back to the current cycle
        let vector = BoostFeatures.vector(names: ["cgm_mgdl_lag3"], current: later, ring: ring, statics: [:])
        #expect(vector == [100])
    }

    @Test("Trend encoding matches the training data") func direction() {
        #expect(BoostFeatures.directionNum(shortAvgDelta: 16) == 2)
        #expect(BoostFeatures.directionNum(shortAvgDelta: 15) == 1.5)
        #expect(BoostFeatures.directionNum(shortAvgDelta: 5) == 0)
        #expect(BoostFeatures.directionNum(shortAvgDelta: -5) == -1)
        #expect(BoostFeatures.directionNum(shortAvgDelta: -15) == -2)
    }

    @Test("The tag joins the reason's parts and leaves its conclusion last") func reason() {
        let tag = BoostShadow.Entry(
            date: start,
            scores: BoostShadow.Scores(hypoRisk: 0.123, hypoRiskV13: nil, mealLikely: 0.08),
            features: [:]
        ).reasonTag
        #expect(tag == "Boost hypo: 12%, Boost SMB: ×1.00, Boost meal: 8%")
        let reason = "COB: 0, Dev: -4, ISF: 50; Eventual BG 98 < 100, setting 0.5U/hr. "
        // split the way Determination.reasonParts and reasonConclusion do
        let sections = BoostShadow.reason(reason, adding: tag).components(separatedBy: "; ")
        #expect(sections.first?.components(separatedBy: ", ").suffix(3).joined(separator: ", ") == tag)
        #expect(sections.last == "Eventual BG 98 < 100, setting 0.5U/hr. ")
        #expect(BoostShadow.reason("COB: 0", adding: tag) == "COB: 0, " + tag)
    }

    @Test("What Boost V1 would do with the SMB") func smbScale() {
        #expect(BoostShadow.Scores(hypoRisk: 0.3, hypoRiskV13: nil, mealLikely: nil).smbScale == 1)
        #expect(abs(BoostShadow.Scores(hypoRisk: 0.65, hypoRiskV13: nil, mealLikely: nil).smbScale - 0.5) < 1E-12)
        #expect(BoostShadow.Scores(hypoRisk: 1, hypoRiskV13: nil, mealLikely: nil).smbScale == 0)
        #expect(!BoostShadow.Scores(hypoRisk: 0.6, hypoRiskV13: nil, mealLikely: nil).downgradesTiers)
        #expect(BoostShadow.Scores(hypoRisk: 0.61, hypoRiskV13: nil, mealLikely: nil).downgradesTiers)
    }

    @Test("The brake rounds down to the pump's step and never adds insulin") func brake() {
        #expect(BoostShadow.braked(0.6, scale: 0.5, increment: 0.05) == 0.3)
        #expect(BoostShadow.braked(0.6, scale: 0.49, increment: 0.05) == 0.25)
        #expect(BoostShadow.braked(0.6, scale: 1, increment: 0.05) == 0.6)
        #expect(BoostShadow.braked(0.6, scale: 0, increment: 0.05) == 0)
        #expect(BoostShadow.braked(0.1, scale: 0.4, increment: 0.1) == 0)

        let risky = BoostShadow.Entry(
            date: start,
            scores: BoostShadow.Scores(hypoRisk: 0.65, hypoRiskV13: nil, mealLikely: nil),
            features: [:]
        )
        var determination = Determination(
            id: nil, reason: "COB: 0; Microbolusing 0.6U. ", units: 0.6, insulinReq: 1.2, eventualBG: 90,
            sensitivityRatio: nil, rate: 0.5, duration: 30, iob: nil, cob: nil, predictions: nil, deliverAt: start,
            carbsReq: nil, temp: nil, bg: 90, reservoir: nil, isf: nil, timestamp: start, tdd: nil, current_target: 100,
            minDelta: nil, expectedDelta: nil, minGuardBG: nil, minPredBG: nil, threshold: nil, carbRatio: nil,
            received: nil
        )
        var off = determination
        let shadow = BoostShadow.apply(risky, to: &off, brake: false, increment: 0.05)
        #expect(off.units == 0.6 && shadow.smb == 0.6 && shadow.orefSMB == 0.6)
        #expect(off.reason.contains("Boost SMB: ×0.50"))

        let applied = BoostShadow.apply(risky, to: &determination, brake: true, increment: 0.05)
        #expect(determination.units == 0.3 && applied.smb == 0.3 && applied.orefSMB == 0.6)
        #expect(determination.rate == 0.5)
        #expect(determination.reason.contains("Boost hypo: 65%, Boost SMB: 0.6→0.3 U"))
    }

    @Test("The lag history continues across devices") func handOver() {
        var phone = BoostFeatures.RingBuffer()
        var snapshot = BoostFeatures.Snapshot(
            date: start, cgm: 100, iob: 1, activity: 0.01, eventualBG: 110, recentSMB60: 0, minDelta: 1
        )
        for step in 0 ..< 3 {
            snapshot.date = start.addingTimeInterval(Double(step) * 300)
            phone.push(snapshot)
        }
        var watch = BoostFeatures.RingBuffer()
        watch.merge(phone)
        #expect(watch == phone)
        watch.merge(phone)
        #expect(watch.snapshots.count == 3)

        let logged = BoostFeatures.snapshot(date: snapshot.date, features: [
            "cgm_mgdl": 100, "iob_iob": 1, "iob_activity": 0.01, "sug_eventualBG": 110,
            "recent_smb_units_60m": 0, "sug_minDelta": 1
        ])
        #expect(logged == snapshot)
    }

    @Test("Trio's oref leaves minDelta and TDD empty; Boost fills them as oref defines them") func emptyDeterminationFields() {
        let determination = Determination(
            id: nil, reason: "", units: nil, insulinReq: 0, eventualBG: 120, sensitivityRatio: nil, rate: nil,
            duration: nil, iob: nil, cob: nil, predictions: nil, deliverAt: start, carbsReq: nil, temp: nil, bg: 110,
            reservoir: nil, isf: nil, timestamp: start, tdd: nil, current_target: 100, minDelta: nil, expectedDelta: nil,
            minGuardBG: nil, minPredBG: nil, threshold: nil, carbRatio: nil, received: nil
        )
        let iob = IobResult(
            iob: 1, activity: 0.01, basaliob: 0.2, bolusiob: 0.8, netbasalinsulin: 0.2, bolusinsulin: 0.8, time: start,
            iobWithZeroTemp: .init(
                iob: 1, activity: 0.01, basaliob: 0.2, bolusiob: 0.8, netbasalinsulin: 0.2, bolusinsulin: 0.8, time: start
            )
        )
        let inputs = BoostShadow.inputs(
            determination: determination, iob: iob, delta: 4, shortAvgDelta: 2.5, tdd: 41.3, smb: (0, 720), now: start
        )!
        #expect(inputs.statics["sug_minDelta"] == 2.5)
        #expect(inputs.snapshot.minDelta == 2.5)
        #expect(inputs.statics["sug_TDD"] == 41.3)
    }
}
