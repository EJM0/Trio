import Foundation

/// Boost's V5 auto-configuration (github.com/Diabettech/Boost, AGPL-3.0: `BoostV5AutoConfig.compute`,
/// `BoostV5AutoConfigApply`, `TrancheThresholdDeriver`): V5's knobs from the user's own history. Boost derives once
/// from 14 days and applies it, then every 7 days re-derives from 28 and moves each knob only as far as its rules
/// allow (`redrive`). The result is what V5 runs with (`Operative`); a value set on the Boost page wins over it.
///
/// Left out: the bolus cap (Trio's max bolus applies) and the SMB-minutes seeding (oref's own settings stay).
enum BoostAutoConfig {
    static let minDays = 7
    static let minReadings = 1500
    static let firstLookbackDays = 14
    static let lookbackDays = 28
    static let interval: TimeInterval = 7 * 24 * 60 * 60

    struct History: Equatable {
        /// Days with a total daily dose.
        var days: Int
        var readings: Int
        var tddMedian: Double
        var manualBoluses: [Double]
        var smbs: [Double]
        /// Percent of readings below 70 and 54 mg/dL.
        var below70: Double
        var below54: Double
    }

    struct Suggestion: Codable, Equatable {
        var hypoCaution: Double
        var aggression: Double
        var confirmedCapU: Double
        var committedCapU: Double
        var cumulativeSmbCap60MinU: Double
        var fastCarbConfirm: Bool
        var aggressiveEarlyConfirm: Bool
        var velocityBudgetFloor: Bool
        var primerFrac: Double
        var primerCapU: Double
        var primerTbrFallback: Bool
        var trancheThreshold: Double?
        var wellControlled: Bool
        var below70: Double
        var below54: Double
        var readings: Int
        var derivedAt: Date
        var lookbackDays: Int
        var rationale: [String]
    }

    static func percentile(_ values: [Double], _ p: Double) -> Double {
        let v = values.filter { $0.isFinite && $0 > 0 }.sorted()
        guard let first = v.first else { return 0 }
        guard v.count > 1 else { return first }
        let rank = p / 100 * Double(v.count - 1)
        let lo = Int(rank)
        let hi = min(lo + 1, v.count - 1)
        return v[lo] + (v[hi] - v[lo]) * (rank - Double(lo))
    }

    private static func round(_ x: Double, _ places: Double) -> Double {
        let f = pow(10, places)
        return (x * f).rounded() / f
    }

    private static func clamp(_ x: Double, _ lo: Double, _ hi: Double) -> Double { min(hi, max(lo, x)) }

    /// Nil with less than a week of data.
    static func compute(_ h: History, now: Date, lookbackDays: Int, tranche: Tranche.Derivation? = nil) -> Suggestion? {
        guard h.days >= minDays, h.readings >= minReadings else { return nil }
        func pct(_ x: Double) -> String { "\(round(x, 1)) %" }
        var reasons: [String] = []
        let hypoProne = h.below54 > 1.5 || h.below70 > 6
        let hypoCaution = round(clamp(1 + max(0, h.below70 - 4) / 4 + max(0, h.below54 - 1) * 0.5, 1, 2), 1)
        reasons.append("Hypo caution \(hypoCaution): below 70 \(pct(h.below70)), below 54 \(pct(h.below54)), targets 4 % and 1 %")
        let aggression = hypoProne ? 0.85 : h.below70 > 4 ? 0.92 : 1.0
        reasons.append("Aggression \(aggression)" + (aggression < 1 ? ", gentle for the hypo history" : ""))
        let manualP90 = h.manualBoluses.count >= 10 ? percentile(h.manualBoluses, 90) : 0
        let confirmedCap = round(clamp(max(manualP90, percentile(h.smbs, 95)), 1.5, 7.5), 2)
        reasons.append("Confirmed cap \(confirmedCap) U, about the largest typical single dose")
        let committedCap = round(clamp(max(percentile(h.smbs, 75), h.tddMedian / 40), 0.25, 5), 2)
        reasons.append("Committed cap \(committedCap) U, the larger of a routine SMB and TDD/40")
        let cumulativeCap = round(clamp(confirmedCap + 2 * committedCap, 1, 10), 1)
        if hypoProne { reasons.append("Fast-carb confirm off for the hypo history") }
        let wellControlled = h.below70 < 1.5 && h.below54 < 0.3
        reasons.append("Aggressive early confirm and velocity-budget floor \(wellControlled ? "on" : "off")")
        let primerFrac = hypoProne ? 0.375 : wellControlled ? 0.75 : 0.6
        let primerCap = round(clamp(committedCap * primerFrac, 0, min(committedCap, 2.5)), 2)
        reasons.append("Primer ceiling \(primerCap) U " + (wellControlled ? "as a bolus" : "by temp basal"))
        let trancheThreshold = tranche?.threshold.map { round(clamp($0, 0.2, 0.8), 2) }
        reasons
            .append(
                trancheThreshold
                    .map { "Tranche threshold \($0) from \(tranche?.small ?? 0) small and \(tranche?.large ?? 0) large confirms" }
                    ??
                    "Tranche threshold not derived (\(tranche?.small ?? 0) small, \(tranche?.large ?? 0) large confirms; needs 15 with 5 of each)"
            )
        return Suggestion(
            hypoCaution: hypoCaution,
            aggression: aggression,
            confirmedCapU: confirmedCap,
            committedCapU: committedCap,
            cumulativeSmbCap60MinU: cumulativeCap,
            fastCarbConfirm: !hypoProne,
            aggressiveEarlyConfirm: wellControlled,
            velocityBudgetFloor: wellControlled,
            primerFrac: primerFrac,
            primerCapU: primerCap,
            primerTbrFallback: !wellControlled,
            trancheThreshold: trancheThreshold,
            wellControlled: wellControlled,
            below70: h.below70,
            below54: h.below54,
            readings: h.readings,
            derivedAt: now,
            lookbackDays: lookbackDays,
            rationale: reasons
        )
    }

    // MARK: - What V5 runs with, and Boost's rules for moving it

    struct Operative: Codable, Equatable {
        var aggression: Double
        var hypoCaution: Double
        var confirmedCapU: Double
        var committedCapU: Double
        var cumulativeSmbCap60MinU: Double
        var primerCapU: Double
        var fastCarbConfirm: Bool
        var aggressiveEarlyConfirm: Bool
        var velocityBudgetFloor: Bool
        var primerTbrFallback: Bool
        var trancheThreshold: Double?
        /// Where each tracked knob's derivation stood when it was last written, and moves waiting to repeat.
        var baselines: [String: Double] = [:]
        var pending: [String: Double] = [:]
        /// Each switch's verdict last window, and whether last window was well controlled.
        var previousAllows: [String: Bool] = [:]
        var previousWellControlled: Bool?
        var updatedAt: Date
        var history: [String] = []

        init(_ s: Suggestion) {
            aggression = s.aggression
            hypoCaution = s.hypoCaution
            confirmedCapU = s.confirmedCapU
            committedCapU = s.committedCapU
            cumulativeSmbCap60MinU = s.cumulativeSmbCap60MinU
            primerCapU = s.primerCapU
            fastCarbConfirm = s.fastCarbConfirm
            aggressiveEarlyConfirm = s.aggressiveEarlyConfirm
            velocityBudgetFloor = s.velocityBudgetFloor
            primerTbrFallback = s.primerTbrFallback
            trancheThreshold = s.trancheThreshold
            updatedAt = s.derivedAt
            previousWellControlled = s.wellControlled
            previousAllows = ["aggressiveEarlyConfirm": s.aggressiveEarlyConfirm, "velocityBudgetFloor": s.velocityBudgetFloor]
        }
    }

    static let maxStepRatio = 0.25
    static let aggressionCeiling = 1.0
    static let deadband = ["committedCapU": 0.07, "confirmedCapU": 0.47]

    /// Boost's re-derivation: moves the operative knobs after a new 28-day suggestion. Returns what changed.
    static func redrive(_ operative: inout Operative, with s: Suggestion) -> [String] {
        var changes: [String] = []
        // anything that loosens waits while time below range is high
        let raiseGuard = s.below70 > 4 || s.below54 >= 1
        func r2(_ x: Double) -> Double { round(x, 2) }

        let tracked: [(
            name: String,
            keyPath: WritableKeyPath<Operative, Double>,
            derived: Double,
            ratio: Bool,
            range: ClosedRange<Double>
        )] = [
            ("committedCapU", \.committedCapU, s.committedCapU, true, 0 ... 5),
            ("confirmedCapU", \.confirmedCapU, s.confirmedCapU, true, 0 ... 7.5),
            ("aggression", \.aggression, s.aggression, false, 0.7 ... 1.6),
            ("hypoCaution", \.hypoCaution, s.hypoCaution, false, 1 ... 2)
        ]
        for knob in tracked {
            let current = operative[keyPath: knob.keyPath]
            guard let baseline = operative.baselines[knob.name], baseline > 0 else {
                operative.baselines[knob.name] = knob.derived
                continue
            }
            let raw = knob.ratio ? current * (knob.derived / baseline) : current + (knob.derived - baseline)
            let step = abs(current) * maxStepRatio
            var proposed = r2(clamp(min(current + step, max(current - step, raw)), knob.range.lowerBound, knob.range.upperBound))
            if knob.name == "aggression", proposed > current + 1E-4 {
                let ceiling = max(current, aggressionCeiling)
                if abs(ceiling - current) <= 1E-4, proposed > ceiling { operative.pending[knob.name] = nil
                    continue }
                proposed = min(proposed, ceiling)
            }
            let delta = proposed - current
            guard abs(delta) > 1E-4 else { operative.pending[knob.name] = nil
                continue }
            let loosening = knob.name == "hypoCaution" ? delta < 0 : delta > 0
            if loosening, raiseGuard {
                operative.pending[knob.name] = nil
                changes.append("\(knob.name) \(current) → \(proposed) held: time below range")
                continue
            }
            if knob.ratio {
                if abs(delta) <= deadband[knob.name] ?? 0 { continue }
            } else if operative.pending[knob.name].map({ abs($0 - proposed) > 1E-4 }) ?? true {
                operative.pending[knob.name] = proposed
                changes.append("\(knob.name) \(current) → \(proposed) waits for the next run")
                continue
            }
            operative[keyPath: knob.keyPath] = proposed
            operative.baselines[knob.name] = knob.ratio
                ? (abs(current) > 1E-4 ? baseline * (proposed / current) : knob.derived)
                : baseline + (proposed - current)
            operative.pending[knob.name] = nil
            changes.append("\(knob.name) \(current) → \(proposed)")
        }

        let cumulative = round(clamp(operative.confirmedCapU + 2 * operative.committedCapU, 1, 10), 1)
        if abs(cumulative - operative.cumulativeSmbCap60MinU) > 1E-4 {
            if cumulative > operative.cumulativeSmbCap60MinU, raiseGuard {
                changes.append("60 min SMB cap \(operative.cumulativeSmbCap60MinU) → \(cumulative) held: time below range")
            } else {
                changes.append("60 min SMB cap \(operative.cumulativeSmbCap60MinU) → \(cumulative)")
                operative.cumulativeSmbCap60MinU = cumulative
            }
        }
        let primer = r2(clamp(operative.committedCapU * s.primerFrac, 0, min(operative.committedCapU, 2.5)))
        if abs(primer - operative.primerCapU) > 0.056 {
            changes.append("primer ceiling \(operative.primerCapU) → \(primer) U")
            operative.primerCapU = primer
        }
        if operative.fastCarbConfirm != s.fastCarbConfirm {
            changes.append("fast-carb confirm \(s.fastCarbConfirm ? "on" : "off")")
            operative.fastCarbConfirm = s.fastCarbConfirm
        }

        // insulin-adding switches: off at once, on only after two windows in a row allow it
        func resolve(_ name: String, _ keyPath: WritableKeyPath<Operative, Bool>, allows: Bool) {
            let current = operative[keyPath: keyPath]
            let countsTowardOn = allows && !raiseGuard
            let previous = operative.previousAllows[name]
            operative.previousAllows[name] = countsTowardOn
            if !allows, current {
                operative[keyPath: keyPath] = false
                changes.append("\(name) off")
            } else if countsTowardOn, !current, previous == true {
                operative[keyPath: keyPath] = true
                changes.append("\(name) on: two windows in a row allow it")
            }
        }
        if s.readings >= minReadings {
            resolve("aggressiveEarlyConfirm", \.aggressiveEarlyConfirm, allows: s.aggressiveEarlyConfirm)
            resolve("velocityBudgetFloor", \.velocityBudgetFloor, allows: s.velocityBudgetFloor)
            // the primer moves to a bolus only after two well-controlled windows; back to temp basal at once
            if !s.wellControlled, !operative.primerTbrFallback {
                operative.primerTbrFallback = true
                changes.append("primer by temp basal")
            } else if s.wellControlled, operative.primerTbrFallback, operative.previousWellControlled == true {
                operative.primerTbrFallback = false
                changes.append("primer as a bolus: two well-controlled windows")
            }
            operative.previousWellControlled = s.wellControlled
        }
        // the tranche threshold is only raised; lowering it would release more
        if let derived = s.trancheThreshold, derived > (operative.trancheThreshold ?? 0.48) + 1E-4 {
            changes.append("tranche threshold \(operative.trancheThreshold ?? 0.48) → \(derived)")
            operative.trancheThreshold = derived
        }
        operative.updatedAt = s.derivedAt
        return changes
    }

    // MARK: - Tranche threshold (TrancheThresholdDeriver)

    enum Tranche {
        static let lookbackDays = 45
        static let offset: TimeInterval = 10 * 60
        static let forward: TimeInterval = 180 * 60
        static let grid = (0 ... 12).map { ((0.20 + 0.05 * Double($0)) * 100).rounded() / 100 }

        struct Episode: Equatable {
            var probability: Double
            /// true: rose 75 mg/dL or more within 3 hours; false: under 30; nil: in between.
            var large: Bool?
        }

        struct Derivation: Equatable {
            var small: Int
            var large: Int
            var threshold: Double?
            var youdenJ: Double?
        }

        /// The first CONFIRMED loop of each run.
        static func confirmOnsets(_ cycles: [(date: Date, confirmed: Bool)]) -> [Date] {
            let sorted = cycles.sorted { $0.date < $1.date }
            return zip(sorted, sorted.dropFirst()).compactMap { previous, cycle in
                cycle.confirmed && !previous.confirmed ? cycle.date : nil
            }
        }

        static func episodes(confirms: [Date], glucose: [(date: Date, glucose: Double)]) -> [Episode] {
            let g = glucose.filter { $0.glucose > 0 }.sorted { $0.date < $1.date }
            func bisectRight(_ t: Date) -> Int { g.firstIndex { $0.date > t } ?? g.count }
            return confirms.compactMap { t0 in
                let j = bisectRight(t0) - 1
                let m = bisectRight(t0.addingTimeInterval(offset)) - 1
                guard j >= 1, m > j, m < g.count - 12 else { return nil }
                let b = bisectRight(t0.addingTimeInterval(forward))
                guard b - j >= 14 else { return nil }
                let bgConfirm = g[j].glucose
                let bgNow = g[m].glucose
                let peak = g[j ..< b].map(\.glucose).max()! - bgConfirm
                let probability = BoostV6.Tranche.releaseProbability(
                    bgConfirm: bgConfirm,
                    riseSince: bgNow - bgConfirm,
                    maxRiseSince: g[j ... m].map(\.glucose).max()! - bgConfirm,
                    slopeNow: bgNow - g[m - 1].glucose,
                    bgNow: bgNow
                )
                return Episode(probability: probability, large: peak >= 75 ? true : peak < 30 ? false : nil)
            }
        }

        static func derive(_ episodes: [Episode]) -> Derivation {
            let small = episodes.filter { $0.large == false }
            let large = episodes.filter { $0.large == true }
            guard small.count + large.count >= 15, small.count >= 5, large.count >= 5 else {
                return Derivation(small: small.count, large: large.count)
            }
            var best = (t: grid[0], j: -Double.infinity)
            for t in grid {
                let j = Double(small.filter { $0.probability <= t }.count) / Double(small.count)
                    - Double(large.filter { $0.probability <= t }.count) / Double(large.count)
                if j > best.j { best = (t, j) }
            }
            return Derivation(small: small.count, large: large.count, threshold: best.t, youdenJ: best.j)
        }
    }
}
