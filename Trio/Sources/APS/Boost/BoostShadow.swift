import Foundation

/// Boost on every loop, phone and watch: scores Boost's hypo-risk and meal models on the loop's determination,
/// adds the result to its reason and, with the brake on (stage 2), scales its SMB down. The phone keeps one line
/// per loop in `BoostShadow.jsonl`; the watch sends its lines with its determinations.
actor BoostShadow {
    static let shared = BoostShadow()

    /// The main switch on the Boost page: off, Boost doesn't run at all (no scores, log or dosing changes).
    static let enabledKey = "BoostShadow.enabled"
    static var isEnabled: Bool { UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true }

    /// Stage 2's switch on the Boost page. Off: the scores are only shown and logged.
    static let brakeKey = "BoostShadow.brake"
    static var brakeIsOn: Bool { UserDefaults.standard.bool(forKey: brakeKey) }

    struct Scores: Codable, Equatable {
        /// P(below 70 mg/dL for 15 min or more within 90 min), the model Boost doses with.
        let hypoRisk: Double
        /// Boost's refit, logged next to it there too. Calibrated to a different base rate, so its
        /// level is not comparable to `hypoRisk`, only its ranking.
        let hypoRiskV13: Double?
        let mealLikely: Double?

        /// What Boost V1 multiplies the SMB by: 1 up to 30 % risk, falling to 0 at 100 %.
        var smbScale: Double { hypoRisk > 0.3 ? max(0, 1 - (hypoRisk - 0.3) / 0.7) : 1 }
        /// Above 60 % Boost V1 skips its aggressive tiers.
        var downgradesTiers: Bool { hypoRisk > 0.6 }

        static func percent(_ value: Double) -> String {
            String(format: "%.0f%%", value * 100)
        }
    }

    /// Trio's dosing settings for a loop, so a report can separate them.
    struct TrioRun: Codable, Equatable {
        /// "off", "logarithmic" or "sigmoid".
        var dynamicISF: String
        var adjustmentFactor: Double
        var weightedAverage: Bool
        var autosensRatio: Double?
        /// Trio's ISF this loop and the profile's.
        var isf: Double?
        var profileISF: Double?
        /// Boost's ISF on the same loop: its default (profile ISF on Boost's BG curve) and its TDD mode.
        var boostISF: Double?
        var boostISFTdd: Double?
    }

    /// One line of `BoostShadow.jsonl`.
    struct Entry: Codable, Equatable {
        let date: Date
        let scores: Scores
        let features: [String: Double]
        /// oref's SMB and the one given after the brake; nil when oref gave none.
        var orefSMB: Decimal? = nil
        var smb: Decimal? = nil
        /// "watch" for a loop on the watch during a loan, nil on the phone.
        var device: String? = nil
        /// Stage 3: what Boost's activity and sleep logic made of the loop, with activity on.
        var activity: BoostActivity.Shadow? = nil
        /// Stage 4: what V5's meal hypothesis would dose; phone loops only.
        var v5: BoostV5.Shadow? = nil
        /// Stage 6, with V5 dosing on: why V6 gave `smb` in place of oref's SMB.
        var v6: String? = nil
        /// The Trio settings the loop ran with, and Boost's own ISF next to Trio's (phone loops).
        var trio: TrioRun? = nil
        /// Stage 7 shadows: what Boost's other adaptive parts would do (phone loops).
        var adaptive: BoostAdaptive.Shadow? = nil
        /// Stages 3 and 7 in oref's inputs: the profile percentage and target Boost set for this loop, as an override.
        var adjustment: BoostAdaptive.Adjustment? = nil

        /// The reason parts, one pill each in the loop popup: short "name: value" parts without "; ", which ends the
        /// parts, and joined by ", ", which separates them.
        var reasonTag: String {
            let smb = if let orefSMB, let smb, smb != orefSMB {
                "\(orefSMB)→\(smb) U"
            } else {
                "×\(String(format: "%.2f", scores.smbScale))"
            }
            var parts = ["Boost hypo: \(Scores.percent(scores.hypoRisk))", "Boost SMB: \(smb)"]
            if let meal = scores.mealLikely { parts.append("Boost meal: \(Scores.percent(meal))") }
            if let v5, v5.state != .idle || v5.wouldDose > 0 {
                parts.append("V5: \(v5.state.rawValue) \(String(format: "%.2f", v5.wouldDose)) U")
            }
            if let v6 { parts.append("V6: " + v6.replacingOccurrences(of: ", ", with: " + ")) }
            if let adjustment {
                if adjustment.percent != 100 { parts.append("Boost profile: \(adjustment.percent) %") }
                if let target = adjustment.target { parts.append("Boost target: \(Int(target))") }
            }
            return parts.joined(separator: ", ")
        }
    }

    /// Next to Trio's own log store.
    static let logURL = (
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first ?? FileManager.default
            .temporaryDirectory
    )
    .appendingPathComponent("logs", isDirectory: true)
    .appendingPathComponent("BoostShadow.jsonl")

    private static let ringKey = "BoostShadow.ring"
    private static let activityKey = "BoostShadow.activityMemory"
    private static let v5Key = "BoostShadow.v5"

    private lazy var hypo = BoostTreeModel.bundled("hypo_risk_model")
    private lazy var hypoV13 = BoostTreeModel.bundled("hypo_risk_model_v13_shadow")
    private lazy var meal = BoostTreeModel.bundled("meal_likelihood_model")
    @BoostStored(ringKey) private var ring = BoostFeatures.RingBuffer()

    /// Scores this loop and adds it to the lag history; nil without glucose, target or eventual BG.
    func score(
        determination: Determination,
        iob: IobResult?,
        glucose: [BloodGlucose],
        pumpHistory: [PumpHistoryEvent],
        tdd: Decimal?,
        now: Date
    ) -> Entry? {
        guard let hypo else { return nil }
        guard let iob,
              let status = try? DeterminationGenerator.getGlucoseStatus(glucoseReadings: glucose),
              let inputs = Self.inputs(
                  determination: determination,
                  iob: iob,
                  delta: status.delta.double,
                  shortAvgDelta: status.shortAvgDelta.double,
                  tdd: tdd?.double,
                  smb: BoostFeatures.smbHistory(pumpHistory, now: now),
                  now: now
              )
        else {
            debug(.algorithm, "Boost: not scored, the loop gave no glucose, target or eventual BG")
            return nil
        }

        ring.push(inputs.snapshot)
        let ring = ring
        func vector(_ model: BoostTreeModel) -> [Double] {
            BoostFeatures.vector(names: model.featureNames, current: inputs.snapshot, ring: ring, statics: inputs.statics)
        }
        let features = vector(hypo)
        guard let risk = hypo.probability(features) else { return nil }
        lastFeatures = features
        let scores = Scores(
            hypoRisk: risk,
            hypoRiskV13: hypoV13?.probability(features),
            mealLikely: meal.flatMap { $0.probability(vector($0)) }
        )
        info(
            .algorithm,
            "Boost: hypo risk \(Scores.percent(scores.hypoRisk)), SMB scale \(Scores.percent(scores.smbScale))"
                + (scores.downgradesTiers ? ", aggressive tiers off" : "")
                + "; v13 \(scores.hypoRiskV13.map(Scores.percent) ?? "-"), meal \(scores.mealLikely.map(Scores.percent) ?? "-")"
        )
        return Entry(date: now, scores: scores, features: Dictionary(uniqueKeysWithValues: zip(hypo.featureNames, features)))
    }

    /// Stage 2: with `brake` on, scales oref's SMB the way Boost V1 does, rounded down to the pump's step and never
    /// above oref's. The temp basal stays oref's. Adds the tag to the reason either way.
    nonisolated static func apply(
        _ entry: Entry,
        to determination: inout Determination,
        brake: Bool,
        increment: Decimal,
        tagging: Bool = true
    ) -> Entry {
        var entry = entry
        if let units = determination.units, units > 0 {
            entry.orefSMB = units
            let braked = brake ? braked(units, scale: entry.scores.smbScale, increment: increment) : units
            entry.smb = braked
            if braked < units {
                determination.units = braked
                info(
                    .algorithm,
                    "Boost brake: SMB \(units) U → \(braked) U at hypo risk \(Scores.percent(entry.scores.hypoRisk))"
                )
            }
        }
        if tagging { determination.reason = reason(determination.reason, adding: entry.reasonTag) }
        return entry
    }

    nonisolated static func braked(_ units: Decimal, scale: Double, increment: Decimal) -> Decimal {
        guard scale < 1, increment > 0 else { return units }
        // four places keep the binary noise of `scale` out of the step count
        let steps = (units * Decimal(max(0, scale)).rounded(scale: 4) / increment).floor()
        return min(units, steps * increment)
    }

    @BoostStored(activityKey) private var activityMemory = BoostActivity.Memory()

    func activityMemorySnapshot() -> BoostActivity.Memory { activityMemory }

    @BoostStored("BoostShadow.activityEpoch") private var activityEpoch: Int64? = nil

    /// On the watch, once per loan: goes on from the phone's sleep state.
    func adoptActivityMemory(_ memory: BoostActivity.Memory?, epoch: Int64) {
        guard activityEpoch != epoch else { return }
        activityEpoch = epoch
        if let memory { activityMemory = memory }
    }

    /// Stage 3 for this loop: steps, heart rate and sleep as Boost would use them. Changes nothing.
    func activity(
        readings: BoostActivity.Readings,
        mealLikely: Double?,
        tempTargetSet: Bool,
        profilePercent: Int,
        now: Date,
        settings: BoostActivity.Settings = .stored
    ) -> BoostActivity.Shadow {
        var memory = activityMemory
        let shadow = BoostActivity.evaluate(
            readings: readings,
            memory: &memory,
            settings: settings,
            mealLikely: mealLikely,
            tempTargetSet: tempTargetSet,
            profilePercent: profilePercent,
            now: now
        )
        activityMemory = memory
        info(
            .algorithm,
            "Boost activity (shadow): \(shadow.classification.state), profile \(shadow.classification.profilePercent) %"
                + (shadow.classification.target.map { ", target \(Int($0))" } ?? "")
                + ", sleep \(shadow.sleep.rawValue), gate \(shadow.gateOpen ? "open" : "closed"), steps 15/60 min "
                + "\(shadow.steps15.map(String.init) ?? "-")/\(shadow.steps60.map(String.init) ?? "-") (\(shadow.stepsFeed))"
                + ", heart rate \(shadow.heartRate.map { "\(Int($0))" } ?? "-")"
        )
        return shadow
    }

    private static let trancheKey = "BoostShadow.tranche"
    @BoostStored(trancheKey) private var tranche = BoostV6.Tranche()

    func trancheConfirm(now: Date, bg: Double, dose: Double, fraction: Double) -> Double {
        tranche.confirm(now: now, bg: bg, dose: dose, fraction: fraction)
    }

    func trancheRelease(
        now: Date,
        bg: Double,
        threshold: Double,
        inMeal: Bool,
        hardGateFired: Bool,
        postRescue: Bool,
        ceiling: Double
    ) -> (units: Double, note: String) {
        tranche.release(
            now: now, bg: bg, threshold: threshold, inMeal: inMeal, hardGateFired: hardGateFired, postRescue: postRescue,
            ceiling: ceiling
        )
    }

    func trancheReset() {
        if tranche.pending != nil { tranche.pending = nil }
    }

    // MARK: - Stage 7

    private lazy var fourColumnSustained = BoostTreeModel.bundled("hypo_four_column_sustained")
    private lazy var fourColumnNear = BoostTreeModel.bundled("hypo_four_column_near")

    /// Boost's 4-feature hypo models on glucose and its deltas.
    func fourColumn(
        cgm: Double,
        delta: Double,
        shortAvgDelta: Double,
        longAvgDelta: Double
    ) -> (sustained: Double, near: Double)? {
        guard (20 ... 500).contains(cgm), let sustained = fourColumnSustained, let near = fourColumnNear,
              let s = sustained.probability([cgm, delta, shortAvgDelta, longAvgDelta]),
              let n = near.probability([cgm, delta, shortAvgDelta, longAvgDelta])
        else { return nil }
        return (s, n)
    }

    private static let mealTimesKey = "BoostShadow.mealTimes"
    @BoostStored(mealTimesKey) private var mealTimes = BoostAdaptive.MealTimes()

    /// A meal session that started awake and outside the night window.
    func recordMealSession(at now: Date) {
        BoostAdaptive.record(&mealTimes, at: now)
    }

    /// The learned meal 45 minutes to `leadMinutes` ahead, if any.
    func mealAhead(nowMinute: Int, leadMinutes: Int) -> (minutes: Int, days: Int)? {
        BoostAdaptive.preMeal(mealTimes, nowMinute: nowMinute, leadMinutes: leadMinutes).map { ($0.ahead, $0.mode.days) }
    }

    /// The previous loop's meal score: the sleep detector reads it before this loop is scored, as in Boost. Nil
    /// outside oref's high branch, where Boost has none.
    private(set) var lastMealLikely: Double?

    func noteMealForSleep(_ mealLikely: Double?) { lastMealLikely = mealLikely }

    /// The last adjustment made before oref, for the bolus calculator's simulated loops (which mustn't move the sleep
    /// detector on).
    private var lastAdjustment: (at: Date, adjustment: BoostAdaptive.Adjustment?)?

    func noteAdjustment(_ adjustment: BoostAdaptive.Adjustment?, at now: Date) { lastAdjustment = (now, adjustment) }

    func currentAdjustment(now: Date) -> BoostAdaptive.Adjustment? {
        guard let last = lastAdjustment, now.timeIntervalSince(last.at) < 10 * 60 else { return nil }
        return last.adjustment
    }

    func learnedMealTimes() -> [BoostAdaptive.MealMode] { BoostAdaptive.modes(mealTimes) }

    private static let recoveryKey = "BoostShadow.recovery"
    @BoostStored(recoveryKey) private var recovery = BoostAdaptive.Recovery()

    func recovery(state: String, now: Date, recentLow: Double, bg: Double, settings: BoostAdaptive.Settings) -> BoostAdaptive
        .Recovery
    {
        BoostAdaptive.updateRecovery(
            &recovery, state: state, now: now, recentLow: recentLow, bg: bg, hours: settings.recoveryHours,
            baseTarget: settings.recoveryTarget, minMinutes: settings.recoveryMinMinutes
        )
        return recovery
    }

    private var lastFeatures: [Double]?
    @BoostStored(v5Key) private var v5State = BoostV5.Persisted()

    /// Stage 4 for this loop, after `score`: what V5 would dose. Gives nothing.
    func v5(_ inputs: BoostV5.Inputs, profilePercent: Int) -> BoostV5.Shadow {
        var inputs = inputs
        inputs.profileSwitched = v5State.profilePercent.map { $0 != profilePercent } ?? false
        if let hypo, let features = lastFeatures {
            let fallback = inputs.mlHypoRisk ?? 0
            inputs.riskAtProjectedIob = { Self.risk(hypo, features, atIob: $0) ?? fallback }
        }
        let decision = BoostV5.decide(inputs, v5State)
        var next = decision.persisted
        next.profilePercent = profilePercent
        v5State = next
        let shadow = BoostV5.Shadow(decision)
        info(
            .algorithm,
            "Boost V5 (shadow): \(shadow.state.rawValue) age \(shadow.age), score \(String(format: "%.2f", shadow.score)), "
                + "budget \(String(format: "%.2f", shadow.budget)) U, would give \(String(format: "%.2f", shadow.wouldDose)) U"
                + (shadow.hardGate.map { " (\($0))" } ?? "") + ", confirm \(shadow.confirmGate)"
                + (decision.reset ? ", state reset" : "") + (shadow.sessionStarted ? ", meal session started" : "")
        )
        return shadow
    }

    /// The hypo model again with the IOB after a planned dose, as Boost's `predictAtProjectedIob`.
    static func risk(_ model: BoostTreeModel, _ features: [Double], atIob projected: Double) -> Double? {
        let names = model.featureNames
        guard let iobIndex = names.firstIndex(of: "iob_iob"), features.indices.contains(iobIndex) else { return nil }
        var f = features
        let added = projected - f[iobIndex]
        f[iobIndex] = projected
        func set(_ name: String, _ change: (Double) -> Double) {
            if let i = names.firstIndex(of: name), f.indices.contains(i) { f[i] = change(f[i]) }
        }
        set("iob_iob_lag0") { _ in projected }
        set("iob_bolusiob") { max(0, $0 + added) }
        set("recent_smb_units_60m") { max(0, $0 + added) }
        set("recent_smb_units_60m_lag0") { max(0, $0 + added) }
        set("time_since_last_smb_min") { _ in 0 }
        return model.probability(f)
    }

    // MARK: - The lag history across devices

    func ringBuffer() -> BoostFeatures.RingBuffer { ring }

    /// The phone's history at a loan's start, on the watch.
    func merge(_ other: BoostFeatures.RingBuffer) {
        ring.merge(other)
    }

    // MARK: - The log file (phone)

    /// Appends the lines and continues the lag history from the watch's.
    func record(_ entries: [Entry]) {
        guard !entries.isEmpty else { return }
        var handedOver = BoostFeatures.RingBuffer()
        for entry in entries.sorted(by: { $0.date < $1.date }) {
            if let snapshot = BoostFeatures.snapshot(date: entry.date, features: entry.features) { handedOver.push(snapshot) }
        }
        ring.merge(handedOver)

        var lines = Data()
        for entry in entries {
            guard let line = try? Self.encoder.encode(entry) else { continue }
            lines.append(line)
            lines.append(UInt8(ascii: "\n"))
        }
        do {
            if let handle = try? FileHandle(forWritingTo: Self.logURL) {
                defer { try? handle.close() }
                try handle.seekToEnd()
                try handle.write(contentsOf: lines)
            } else {
                try FileManager.default.createDirectory(
                    at: Self.logURL.deletingLastPathComponent(),
                    withIntermediateDirectories: true
                )
                try lines.write(to: Self.logURL)
            }
        } catch {
            warning(.algorithm, "Boost log not written", error: error)
        }
    }

    /// The newest `limit` entries by date, oldest first.
    func entries(limit: Int) -> [Entry] {
        guard let data = try? Data(contentsOf: Self.logURL) else { return [] }
        let decoder = Self.decoder
        // watch lines arrive after the loan, so the file isn't strictly in order
        return Array(
            data.split(separator: UInt8(ascii: "\n")).suffix(limit + 300)
                .compactMap { try? decoder.decode(Entry.self, from: Data($0)) }
                .sorted { $0.date < $1.date }
                .suffix(limit)
        )
    }

    func logSize() -> Int {
        (try? FileManager.default.attributesOfItem(atPath: Self.logURL.path)[.size] as? Int) ?? 0
    }

    func resetLog() {
        try? FileManager.default.removeItem(at: Self.logURL)
        info(.algorithm, "Boost log reset")
    }

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = .sortedKeys
        return encoder
    }()

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()

    // MARK: - Inputs

    /// This cycle's values as Boost reads them; nil without glucose, target or eventual BG.
    static func inputs(
        determination: Determination,
        iob: IobResult,
        delta: Double,
        shortAvgDelta: Double,
        tdd: Double?,
        smb: (units60: Double, minutesSinceLast: Double),
        now: Date,
        calendar: Calendar = .current
    ) -> (snapshot: BoostFeatures.Snapshot, statics: [String: Double])? {
        guard let bg = determination.bg?.double,
              let target = determination.current_target?.double,
              let eventualBG = determination.eventualBG.map(Double.init)
        else { return nil }

        // Trio's Swift oref leaves the determination's minDelta and TDD empty (the JavaScript oref uploaded both):
        // oref's own definitions, and the TDD its Dynamic ISF uses
        let minDelta = determination.minDelta?.double ?? min(delta, shortAvgDelta)
        let snapshot = BoostFeatures.Snapshot(
            date: now,
            cgm: bg,
            iob: iob.iob.double,
            activity: iob.activity.double,
            eventualBG: eventualBG,
            recentSMB60: smb.units60,
            minDelta: minDelta
        )
        let statics: [String: Double] = [
            "cgm_mgdl": bg,
            "iob_iob": iob.iob.double,
            "iob_basaliob": iob.basaliob.double,
            "bg_above_target": bg - target,
            "direction_num": BoostFeatures.directionNum(shortAvgDelta: shortAvgDelta),
            "hour": Double(calendar.component(.hour, from: now)),
            "iob_activity": iob.activity.double,
            "sug_insulinReq": determination.insulinReq?.double ?? 0,
            "sug_COB": determination.cob?.double ?? 0,
            "sug_eventualBG": eventualBG,
            "sug_expectedDelta": determination.expectedDelta?.double ?? 0,
            "sug_minDelta": minDelta,
            "sug_TDD": max(0, determination.tdd?.double ?? tdd ?? 0),
            // Boost's own definition, not oref's bolusiob: what it uploads and was validated with
            "iob_bolusiob": max(0, iob.iob.double - iob.basaliob.double),
            "iob_netbasalinsulin": iob.netbasalinsulin.double,
            "recent_smb_units_60m": smb.units60,
            "time_since_last_smb_min": smb.minutesSinceLast
        ]
        return (snapshot, statics)
    }

    /// `tag` as the last of the reason's parts, which come before its first "; ".
    static func reason(_ reason: String, adding tag: String) -> String {
        guard !reason.isEmpty else { return tag }
        guard let separator = reason.range(of: "; ") else { return reason + ", " + tag }
        return reason.replacingCharacters(in: separator.lowerBound ..< separator.lowerBound, with: ", " + tag)
    }
}

extension Decimal {
    var double: Double { (self as NSDecimalNumber).doubleValue }
}

/// A Boost state kept in UserDefaults as JSON: read once, saved on every change. An unreadable value (an older shape)
/// starts from the default.
@propertyWrapper struct BoostStored<Value: Codable> {
    let key: String
    var wrappedValue: Value {
        didSet { UserDefaults.standard.set(try? JSONEncoder().encode(wrappedValue), forKey: key) }
    }

    init(wrappedValue: Value, _ key: String) {
        self.key = key
        self.wrappedValue = UserDefaults.standard.data(forKey: key)
            .flatMap { try? JSONDecoder().decode(Value.self, from: $0) } ?? wrappedValue
    }

    /// For an optional state, which a formatter may leave without `= nil`.
    init(_ key: String) where Value: ExpressibleByNilLiteral {
        self.init(wrappedValue: nil, key)
    }
}
