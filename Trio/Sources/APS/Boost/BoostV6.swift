import Foundation

/// Boost's V6: V5's decision replaces the SMB (github.com/Diabettech/Boost, AGPL-3.0: `applyV6OverrideCaps`,
/// `boostGateOpen`, `ConfirmTrancheController`, `primerTbrAction` and the engine seam in `OpenAPSBoostPlugin.kt`). In
/// Trio oref takes the place of Boost's V1: V6 acts only on loops where oref may give an SMB
/// (`orefMayBolus`), so oref's own permissions (SMB settings, schedule, override, threshold, low-glucose suspend,
/// SMB interval) all still hold, and outside a meal it never gives more than oref.
enum BoostV6 {
    /// Boost's post-rescue window: a low under 75 mg/dL in the last 45 minutes.
    static let postRescueLow = 75.0
    static let postRescueWindow: TimeInterval = 45 * 60

    /// V5's knobs: what the Boost page sets, else auto-config, else Boost's defaults.
    struct Knobs: Equatable {
        var aggression = 1.0
        var hypoCaution = 1.0
        var sensitivity = 1.0
        var confirmedCapU = BoostV5.confirmedCap
        var committedCapU = BoostV5.committedCap
        var fastCarbConfirm = true
        var aggressiveEarlyConfirm = false
        /// Insulin-adding extras, off unless set here or switched on by auto-config.
        var composedFloor = false
        var velocityBudget = false
        var primerCapU = 0.0
        var primerUseTempBasal = true
        var tranche = false
        var trancheFraction = 0.5
        var trancheThreshold = 0.48

        /// Boost's 60-minute SMB total: auto-config's, else from the caps.
        var cumulativeCap: Double?
        var cumulativeCap60: Double {
            cumulativeCap ?? (min(10, max(1, confirmedCapU + 2 * committedCapU)) * 10).rounded() / 10
        }

        enum Key {
            static let dosing = "BoostShadow.v6"
            static let aggression = "BoostShadow.v5.aggression"
            static let hypoCaution = "BoostShadow.v5.hypoCaution"
            static let sensitivity = "BoostShadow.v5.sensitivity"
            static let confirmedCap = "BoostShadow.v5.confirmedCap"
            static let committedCap = "BoostShadow.v5.committedCap"
            static let primerCap = "BoostShadow.v5.primerCap"
            static let trancheFraction = "BoostShadow.v5.trancheFraction"
            static let trancheThreshold = "BoostShadow.v5.trancheThreshold"
            static let composedFloor = "BoostShadow.v5.composedFloor"
            static let velocityBudget = "BoostShadow.v5.velocityBudget"
            static let primerUseTempBasal = "BoostShadow.v5.primerUseTempBasal"
            static let tranche = "BoostShadow.v5.tranche"
            static let fastCarbConfirm = "BoostShadow.v5.fastCarbConfirm"
            static let aggressiveEarlyConfirm = "BoostShadow.v5.aggressiveEarlyConfirm"
            static let cumulativeCap = "BoostShadow.v5.cumulativeCap"
            static let all = [
                aggression, hypoCaution, sensitivity, confirmedCap, committedCap, primerCap, trancheFraction,
                trancheThreshold, composedFloor, velocityBudget, primerUseTempBasal, tranche, fastCarbConfirm,
                aggressiveEarlyConfirm, cumulativeCap
            ]
        }

        static let ranges: [String: ClosedRange<Double>] = [
            Key.aggression: 0.7 ... 1.6,
            Key.hypoCaution: 1.0 ... 2.0,
            Key.sensitivity: 0.8 ... 1.2,
            Key.confirmedCap: 0 ... 7.5,
            Key.committedCap: 0 ... 5,
            Key.primerCap: 0 ... 2.5,
            Key.trancheFraction: 0.3 ... 1,
            Key.trancheThreshold: 0.2 ... 0.8,
            Key.cumulativeCap: 1 ... 10
        ]

        /// Auto-config's values, else Boost's defaults.
        static func automatic(_ autoConfig: BoostAutoConfig.Operative?) -> Knobs {
            var knobs = Knobs()
            if let autoConfig {
                knobs.aggression = autoConfig.aggression
                knobs.hypoCaution = autoConfig.hypoCaution
                knobs.confirmedCapU = autoConfig.confirmedCapU
                knobs.committedCapU = autoConfig.committedCapU
                knobs.cumulativeCap = autoConfig.cumulativeSmbCap60MinU
                knobs.fastCarbConfirm = autoConfig.fastCarbConfirm
                knobs.aggressiveEarlyConfirm = autoConfig.aggressiveEarlyConfirm
                knobs.velocityBudget = autoConfig.velocityBudgetFloor
                knobs.primerCapU = autoConfig.primerCapU
                knobs.primerUseTempBasal = autoConfig.primerTbrFallback
                knobs.trancheThreshold = autoConfig.trancheThreshold ?? knobs.trancheThreshold
            }
            return knobs
        }

        static func effective(autoConfig: BoostAutoConfig.Operative?, defaults: UserDefaults = .standard) -> Knobs {
            var knobs = automatic(autoConfig)
            func user(_ key: String, _ value: inout Double) {
                guard let set = defaults.object(forKey: key) as? Double, let range = ranges[key] else { return }
                value = min(range.upperBound, max(range.lowerBound, set))
            }
            user(Key.aggression, &knobs.aggression)
            user(Key.hypoCaution, &knobs.hypoCaution)
            user(Key.sensitivity, &knobs.sensitivity)
            user(Key.confirmedCap, &knobs.confirmedCapU)
            user(Key.committedCap, &knobs.committedCapU)
            if defaults.object(forKey: Key.confirmedCap) != nil || defaults.object(forKey: Key.committedCap) != nil {
                knobs.cumulativeCap = nil
            }
            user(Key.primerCap, &knobs.primerCapU)
            user(Key.trancheFraction, &knobs.trancheFraction)
            user(Key.trancheThreshold, &knobs.trancheThreshold)
            func user(_ key: String, _ value: inout Bool) {
                if let set = defaults.object(forKey: key) as? Bool { value = set }
            }
            user(Key.composedFloor, &knobs.composedFloor)
            user(Key.velocityBudget, &knobs.velocityBudget)
            user(Key.primerUseTempBasal, &knobs.primerUseTempBasal)
            user(Key.tranche, &knobs.tranche)
            user(Key.fastCarbConfirm, &knobs.fastCarbConfirm)
            user(Key.aggressiveEarlyConfirm, &knobs.aggressiveEarlyConfirm)
            if let cap = defaults.object(forKey: Key.cumulativeCap) as? Double { knobs.cumulativeCap = min(10, max(1, cap)) }
            return knobs
        }

        func apply(to inputs: inout BoostV5.Inputs) {
            inputs.aggression = aggression
            inputs.hypoCaution = hypoCaution
            inputs.sensitivity = sensitivity
            inputs.confirmedCapU = confirmedCapU
            inputs.committedCapU = committedCapU
            inputs.fastCarbConfirm = fastCarbConfirm
            inputs.aggressiveEarlyConfirm = aggressiveEarlyConfirm
        }

        /// The extras dose only while V5 doses; the composed floor also needs a low hypo exposure.
        func applyExtras(to inputs: inout BoostV5.Inputs, composedFloorAllowed: Bool) {
            inputs.composedFloorActive = composedFloor && composedFloorAllowed
            inputs.velocityBudgetActive = velocityBudget
            inputs.primerCapU = primerCapU
            inputs.primerUseTempBasal = primerUseTempBasal
        }
    }

    static var isOn: Bool { UserDefaults.standard.bool(forKey: Knobs.Key.dosing) }

    /// oref's "eventual BG at or above max BG" branch, the only place Boost computes its ML scores: outside it Boost has
    /// no hypo or meal score, so the sleep detector and V5 get none either (they're still logged every loop).
    static func orefInHighBranch(reason: String) -> Bool {
        reason.range(of: #"Eventual BG -?\d+ >= -?\d+"#, options: .regularExpression) != nil
    }

    /// oref reached its SMB step this loop (SMB enabled and allowed, above threshold, past its low and max-IOB checks)
    /// and its SMB interval has run out. Both from the reason `DosingEngine.determineSMBDelivery` writes.
    static func orefMayBolus(reason: String) -> Bool {
        reason.contains(" insulinReq ") && !reason.contains("to microbolus again")
    }

    struct Inputs {
        var v5Dose: Double
        var state: BoostV5.MealState
        /// oref's SMB after the hypo brake, the dose V6 replaces.
        var orefSMB: Double
        var recentLow45: Double
        /// Boost's gate: closed in the night window, while sleeping and while sleeping in.
        var gateOpen: Bool
        var asleep: Bool
        var smbLast60: Double
        var cumulativeCap60: Double
        var maxBolus: Double?
        var increment: Double
        /// V5's velocity-budget floor or bolus primer lifted the dose: treated as a meal, as Boost does.
        var exempt = false
    }

    struct Outcome: Equatable {
        var dose: Double
        /// Why V6 gave what it gave, for the reason and the log.
        var note: String
    }

    static func dose(_ i: Inputs) -> Outcome {
        if i.asleep { return Outcome(dose: i.orefSMB, note: "asleep, oref's SMB") }
        if !i.gateOpen { return Outcome(dose: i.orefSMB, note: "night or high target, oref's SMB") }
        if i.cumulativeCap60 > 0, i.smbLast60 >= i.cumulativeCap60 {
            return Outcome(dose: i.orefSMB, note: "60 min total reached, oref's SMB")
        }

        let inMeal = i.state == .confirmed || i.state == .committed || i.exempt
        let postRescue = i.recentLow45 < postRescueLow
        var dose = i.v5Dose
        var note = inMeal ? "meal" : "no meal"
        if !inMeal || postRescue, dose > i.orefSMB {
            dose = i.orefSMB
            note = postRescue ? "post-rescue cap" : "no-meal cap"
        }
        // the 60-minute total limits only what V6 adds above oref
        if dose > i.orefSMB {
            let room = max(0, i.cumulativeCap60 - i.smbLast60)
            if dose > room {
                dose = max(i.orefSMB, room)
                note += ", 60 min cap"
            }
        }
        if let maxBolus = i.maxBolus, dose > maxBolus {
            dose = maxBolus
            note += ", max bolus"
        }
        if i.increment > 0 {
            // three places drop the binary noise of steps × increment
            dose = ((dose / i.increment + 1E-9).rounded(.down) * i.increment * 1000).rounded() / 1000
        }
        return Outcome(dose: max(0, dose), note: note)
    }

    // MARK: - Confirm tranches (ConfirmTrancheController)

    /// Splits the confirm shot: part now, the rest about ten minutes later only if the rise goes on, judged by
    /// Boost's fitted release probability.
    struct Tranche: Codable, Equatable {
        struct Pending: Codable, Equatable {
            var heldU: Double
            var bgAtConfirm: Double
            var confirmAt: Date
            var maxBgSince: Double
        }

        var pending: Pending?
        var lastBg: Double?

        static let holdMinutes = 10.0
        static let expiryMinutes = 30.0
        static let holdSlackMinutes = 2.5

        static func releaseProbability(
            bgConfirm: Double,
            riseSince: Double,
            maxRiseSince: Double,
            slopeNow: Double,
            bgNow: Double
        ) -> Double {
            let z = 2.48631 - 0.014480 * bgConfirm - 0.003822 * riseSince + 0.138821 * maxRiseSince + 0.072499 * slopeNow
                - 0.018302 * bgNow
            return 1 / (1 + exp(-z))
        }

        /// The part given now; the rest is held.
        mutating func confirm(now: Date, bg: Double, dose: Double, fraction: Double) -> Double {
            guard dose > 0, bg.isFinite else { return dose }
            let immediate = dose * min(1, max(0, fraction))
            let held = max(0, dose - immediate)
            pending = held > 0 ? Pending(heldU: held, bgAtConfirm: bg, confirmAt: now, maxBgSince: bg) : nil
            lastBg = bg
            return immediate
        }

        /// What to add this loop, and why when it's dropped or clamped.
        mutating func release(
            now: Date,
            bg: Double,
            threshold: Double,
            inMeal: Bool,
            hardGateFired: Bool,
            postRescue: Bool,
            ceiling: Double
        ) -> (units: Double, note: String) {
            guard var p = pending else { return (0, "") }
            if !inMeal || hardGateFired || postRescue {
                pending = nil
                return (0, "tranche dropped (\(!inMeal ? "state" : hardGateFired ? "hard gate" : "post-rescue"))")
            }
            p.maxBgSince = max(p.maxBgSince, bg)
            let slope = lastBg.map { bg - $0 } ?? 0
            lastBg = bg
            let minutes = now.timeIntervalSince(p.confirmAt) / 60
            if minutes < Self.holdMinutes - Self.holdSlackMinutes {
                pending = p
                return (0, "")
            }
            pending = nil
            if minutes > Self.expiryMinutes { return (0, "") }
            let probability = Self.releaseProbability(
                bgConfirm: p.bgAtConfirm, riseSince: bg - p.bgAtConfirm, maxRiseSince: p.maxBgSince - p.bgAtConfirm,
                slopeNow: slope, bgNow: bg
            )
            guard probability > threshold else { return (0, "tranche withheld (p \(String(format: "%.2f", probability)))") }
            let limit = max(0, ceiling)
            return p.heldU > limit ? (limit, "tranche clamped") : (p.heldU, "tranche released")
        }

        /// What a release may add on top of this loop's dose.
        static func ceiling(dose: Double, maxIob: Double, iob: Double, confirmedCap: Double) -> Double {
            max(0, min(maxIob - iob - dose, confirmedCap - dose))
        }
    }

    // MARK: - Primer by temp basal

    enum PrimerTemp: Equatable { case skipProtective, subsumed, apply }

    /// A protective low or zero temp always wins; a base temp already at the primer's rate needs nothing.
    static func primerTemp(baseRate: Double?, currentBasal: Double, primerRate: Double) -> PrimerTemp {
        if let baseRate, baseRate < currentBasal { return .skipProtective }
        if let baseRate, baseRate >= primerRate { return .subsumed }
        return .apply
    }

    /// Flat CGM values, Boost's sign of a sensor fault: the last five readings over 20 minutes or more all equal.
    static func flat(_ readings: [(date: Date, glucose: Int)]) -> Bool {
        let last = readings.sorted { $0.date < $1.date }.suffix(5)
        guard last.count == 5, let first = last.first, let newest = last.last,
              newest.date.timeIntervalSince(first.date) >= 20 * 60
        else { return false }
        return Set(last.map(\.glucose)).count == 1
    }
}
