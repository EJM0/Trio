import Foundation
import LoopKit

/// Treatments on the watch while it holds the pump: bolus and carbs, suspend and resume, and cancelling the
/// override or temp target the loan started with, and start one of the phone's presets.
extension WatchLoanHost {
    /// The calculator's recommendation from a determination run now on the records as they are, so carbs entered
    /// since the last cycle count even when that cycle didn't reach the pump; the last cycle's when that run fails.
    func recommendBolus(carbs: Decimal) async -> CalculationResult? {
        guard let snapshot, let pump else { return nil }
        let now = env.now()
        let preferences = snapshot.oref.preferences ?? Preferences()
        var inputs = WatchLoopInputs.orefInputs(
            snapshot: snapshot,
            records: records.loopRecords(bolusIncrement: preferences.bolusIncrement),
            now: now,
            currentTemp: currentTemp(pump.status.basalDeliveryState, now: now),
            autosens: cycleInfo.autosens,
            microBolusAllowed: false
        )
        inputs.autosens = inputs.autosens ?? lastOutputs?.autosens
        let fresh = try? await Self.runOref(inputs)
        guard let outputs = fresh ?? lastOutputs, let determination = outputs.determination,
              let isf = determination.isf ?? outputs.profile.sens,
              let carbRatio = outputs.profile.carbRatio,
              let target = determination.current_target
        else { return nil }
        let readings = (snapshot.oref.glucose + records.snapshot.glucose)
            .sorted { $0.dateString > $1.dateString }
            .map { (date: Optional($0.dateString), glucose: Int16($0.glucose ?? $0.sgv ?? 0)) }
        let glucose = BolusCalculator.glucoseVariables(readings: readings, now: now)
        let input = CalculationInput(
            carbs: carbs,
            currentBG: glucose.currentBG,
            deltaBG: glucose.deltaBG,
            target: target,
            isf: isf,
            carbRatio: carbRatio,
            iob: outputs.iob.first?.iob ?? 0,
            cob: Int16((outputs.meal?.mealCOB ?? 0).nearestDouble.rounded()),
            useFattyMealCorrectionFactor: false,
            fattyMealFactor: snapshot.bolusCalculator.fattyMealFactor,
            useSuperBolus: false,
            sweetMealFactor: snapshot.bolusCalculator.sweetMealFactor,
            basal: outputs.profile.currentBasal ?? 0,
            fraction: snapshot.bolusCalculator.fraction,
            maxBolus: snapshot.oref.pumpSettings.maxBolus,
            maxIOB: preferences.maxIOB,
            maxCOB: preferences.maxCOB,
            minPredBG: determination.minPredBG ?? 0,
            lastLoopDate: cycleInfo.lastConfirmedCycleAt ?? .distantPast
        )
        return BolusCalculator.calculate(input, now: now) {
            Decimal(pump.roundToSupportedBolusVolume(units: $0.nearestDouble))
        }
    }

    /// A manual bolus, with optional carbs recorded first. Checked against max bolus and max IOB (recomputed now),
    /// as on the phone's bolus screen, then written down before it is sent. An unconfirmed bolus is never retried.
    /// - Parameter overriding: checks the user dialed the crown to bolus through; max bolus always runs.
    func requestBolus(units: Decimal, carbs: Decimal = 0, overriding: Set<BolusSafetyCheck> = []) async {
        var accepted: LoanPump?
        let entry = carbs > 0 ? Self.carbsEntry(carbs, at: env.now()) : nil
        await serially {
            accepted = await self.bolusNow(
                units: units,
                storeMeal: entry.map { entry in { try $0.storeCarbs(entry) } },
                overriding: overriding
            )
        }
        await finishBolus(accepted)
    }

    /// Follows an accepted bolus until it is delivered, then the phone hears of it.
    private func finishBolus(_ accepted: LoanPump?) async {
        if let accepted {
            await followDelivery(accepted)
            if cycleSkippedForBolus, accepted.status.bolusState == .noBolus {
                await runCycle(trigger: .bolusFinished)
                return
            }
        }
        await serially { await self.sendRecordsIfReachable() }
    }

    /// A bolus from the phone's Treatments screen, live: given as one entered here, or not at all. Answers as soon as
    /// the pump took it. Each ask counts once and only while it is fresh.
    func bolusAskedByPhone(_ ask: WatchLoanBolusAsk) async -> WatchLoanBolusAnswer {
        await loaded.value
        let held = env.beginActivity("Trio phone bolus")
        var accepted: LoanPump?
        var answer = WatchLoanBolusAnswer.uncertain
        await serially {
            self.activity = held
            defer { self.activity = nil }
            if let refusal = await self.refusal(of: ask) {
                WatchLogger.shared.warning(.bolus, "Bolus of \(ask.units) U from the iPhone refused: \(refusal)")
                answer = .refused(refusal)
                return
            }
            WatchLogger.shared.info(.bolus, "Bolus of \(ask.units) U asked by the iPhone")
            // the phone has the meal already: stored as acknowledged, and only once when the ask comes again
            accepted = await self.bolusNow(
                units: ask.units,
                storeMeal: ask.meal.isEmpty ? nil : { try $0.apply(WatchLoanPhoneChanges(carbs: ask.meal)) },
                overriding: BolusSafetyCheck.overridden(
                    ask.confirmedChecks,
                    issuedAt: ask.confirmationAskedAt?.timeIntervalSince1970,
                    now: self.env.now()
                ),
                phoneIOB: ask.phoneIOB
            )
            switch self.bolus {
            case .accepted: answer = .accepted
            case let .failed(reason): answer = .refused(reason)
            case let .needsConfirmation(reason):
                let pending = self.pendingBolus
                answer = .needsConfirmation(
                    reason,
                    checks: (pending?.checks ?? []).map(\.rawValue),
                    askedAt: pending?.issuedAt ?? self.env.now()
                )
            default: answer = .uncertain
            }
            // the phone shows these; the watch has nothing to confirm or dismiss
            switch answer {
            case .needsConfirmation,
                 .refused:
                self.pendingBolus = nil
                self.bolus = .idle
            case .accepted,
                 .uncertain: break
            }
        }
        let pump = accepted
        Task {
            await self.finishBolus(pump)
            held.end()
        }
        return answer
    }

    /// Why a phone's ask isn't even tried; nil when it may go. Marks it seen, on disk, before anything is sent.
    private func refusal(of ask: WatchLoanBolusAsk) async -> String? {
        guard case let .holding(epoch) = state, epoch == ask.epoch, let pump else {
            return String(localized: "Trio on Watch doesn't control the pump.", comment: "Watch bolus failure")
        }
        guard abs(env.now().timeIntervalSince(ask.sentAt)) <= WatchLoanBolusAsk.lifetime else {
            return String(
                localized: "Your watch was busy for too long, so nothing was given. Try again.",
                comment: "Bolus from the iPhone refused by the watch: the request is too old"
            )
        }
        guard pump.status.bolusState == .noBolus else {
            return String(localized: "A bolus is running. Try again when it's finished.", comment: "Bolus refusal")
        }
        guard inbox.accept(ask.id) else {
            return String(
                localized: "Your watch already handled this bolus. Check recent doses before trying again.",
                comment: "Bolus from the iPhone refused by the watch: it came twice"
            )
        }
        let (files, inbox) = (env.files, inbox)
        do {
            try await WatchLoanFiles.io { try files.save(inbox, to: .inbox) }
        } catch {
            WatchLogger.shared.error(.treatments, "Saving the loan inbox failed; no bolus sent", error: error)
            return String(localized: "Trio on Watch couldn't save. Nothing was sent.", comment: "Watch bolus failure")
        }
        return nil
    }

    /// Sends the bolus waiting for confirmation. After `BolusSafetyCheck.overrideLifetimeMinutes` every check runs
    /// again on current IOB and asks again if one still fails.
    func confirmBolus() async {
        guard let pending = pendingBolus else { return }
        pendingBolus = nil
        let overriding = BolusSafetyCheck.overridden(
            pending.checks.map(\.rawValue),
            issuedAt: pending.issuedAt.timeIntervalSince1970,
            now: env.now()
        )
        await requestBolus(units: pending.units, overriding: overriding)
    }

    /// The phone's IOB may be this much lower than the watch's before the user is asked: the pump audit's tolerance.
    static let phoneIOBTolerance: Decimal = 0.2

    /// The pump when it accepted the bolus.
    /// - Parameter phoneIOB: what the phone showed, for a bolus entered there. It hears of the watch's doses late.
    private func bolusNow(
        units: Decimal,
        storeMeal: ((WatchLoanRecordStore) throws -> Void)?,
        overriding: Set<BolusSafetyCheck>,
        phoneIOB: Decimal? = nil
    ) async -> LoanPump? {
        bolus = .requested
        pendingBolus = nil
        guard case .holding = state, let pump, let snapshot, units > 0 else {
            bolus = .failed(String(localized: "Trio on Watch doesn't control the pump.", comment: "Watch bolus failure"))
            return nil
        }
        if !intents.isEmpty { await resolveIntents() }
        guard intents.isEmpty, !pump.status.deliveryIsUncertain else {
            bolus = .failed(String(
                localized: "The pump hasn't confirmed the last command. Check recent doses before trying again.",
                comment: "Watch bolus failure"
            ))
            return nil
        }
        let now = env.now()
        // the carbs stay saved if the bolus is refused or waits for confirmation, as on the phone
        if let storeMeal {
            do {
                let records = records
                try await WatchLoanFiles.io { try storeMeal(records) }
            } catch {
                WatchLogger.shared.error(.treatments, "Storing carbs failed; no bolus sent", error: error)
                alerts.postNotSaved()
                bolus =
                    .failed(String(localized: "Trio on Watch couldn't save. Nothing was sent.", comment: "Watch bolus failure"))
                return nil
            }
        }

        let preferences = snapshot.oref.preferences ?? Preferences()
        let bolusIncrement = preferences.bolusIncrement
        var inputs = WatchLoopInputs.orefInputs(
            snapshot: snapshot,
            records: records.loopRecords(bolusIncrement: bolusIncrement),
            now: now,
            currentTemp: currentTemp(pump.status.basalDeliveryState, now: now),
            autosens: cycleInfo.autosens,
            microBolusAllowed: false
        )
        inputs.autosens = inputs.autosens ?? lastOutputs?.autosens
        let currentIOB = try? await Self.runOref(inputs).iob.first?.iob
        let safety = BolusSafetyEvaluator.evaluateLimits(
            bolusAmount: units,
            maxBolus: snapshot.oref.pumpSettings.maxBolus,
            maxIOB: preferences.maxIOB,
            currentIOB: currentIOB,
            overriding: overriding
        )
        if case let .rejected(reason) = safety {
            guard reason.check.canBeOverridden else {
                WatchLogger.shared.warning(.bolus, "Watch bolus of \(units) U refused: \(reason)")
                bolus = .failed(Self.text(for: reason))
                return nil
            }
            WatchLogger.shared.info(
                .bolus,
                "Watch bolus of \(units) U needs confirmation past the \(reason.check.rawValue) check"
            )
            pendingBolus = (units, overriding.union([reason.check]), now)
            bolus = .needsConfirmation(Self.text(for: reason))
            return nil
        }
        if let phoneIOB, let currentIOB, currentIOB - phoneIOB > Self.phoneIOBTolerance, !overriding.contains(.phoneIOB) {
            WatchLogger.shared.info(.bolus, "Bolus of \(units) U needs confirmation: IOB \(currentIOB) U, iPhone \(phoneIOB) U")
            pendingBolus = (units, overriding.union([.phoneIOB]), now)
            bolus = .needsConfirmation(String(
                localized: "Your watch counts \(WatchLoanAlerts.insulin(currentIOB, maxFractionDigits: 2)) on board. Your iPhone showed \(WatchLoanAlerts.insulin(phoneIOB, maxFractionDigits: 2)).",
                comment: "Bolus from the iPhone: the watch knows of more insulin on board; both values are amounts of insulin with their unit"
            ))
            return nil
        }
        if !overriding.isEmpty {
            WatchLogger.shared.info(.bolus, "Watch bolus of \(units) U confirmed past \(overriding.map(\.rawValue).sorted())")
        }

        WatchLogger.shared.info(.bolus, "Watch bolus of \(units) U requested, IOB \(currentIOB.map { "\($0) U" } ?? "unknown")")
        let outcome = await command(.bolus(units: units, automatic: false))
        if outcome == .confirmed {
            bolus = .accepted
            return pump
        }
        if outcome == .uncertain {
            bolus = .uncertain
        } else {
            bolus =
                .failed(String(localized: "The pump didn't take the bolus. Nothing was given.", comment: "Watch bolus failure"))
        }
        return nil
    }

    /// Accepted, then delivering until the pump reports no bolus running.
    private func followDelivery(_ pump: LoanPump) async {
        bolus = .delivering
        for _ in 0 ..< 600 {
            guard pump.status.bolusState != .noBolus else { break }
            if bolus == .cancelled { return }
            try? await Task.sleep(nanoseconds: 1_000_000_000)
        }
        if bolus == .delivering {
            bolus = .done
            WatchLogger.shared.info(.bolus, "Watch bolus delivered")
        }
    }

    func cancelBolus() async {
        // Cancel any bolus the pump is giving — a manual one the status model tracks, or an SMB the loop started
        // (which only the pump knows about). `bolusWindow` reads the pump's own in-progress state.
        guard let pump, bolus == .delivering || bolus == .accepted || bolusWindow() != nil else { return }
        do {
            _ = try await pump.cancelBolus()
            bolus = .cancelled
            WatchLogger.shared.info(.bolus, "Watch bolus cancelled")
        } catch {
            WatchLogger.shared.warning(.bolus, "Cancelling the bolus failed", error: error)
        }
    }

    /// Carbs alone; the next cycle reads them.
    func addCarbs(_ grams: Decimal) async {
        await serially {
            guard case .holding = self.state, grams > 0 else { return }
            do {
                let (records, entry) = (self.records, Self.carbsEntry(grams, at: self.env.now()))
                try await WatchLoanFiles.io { try records.storeCarbs(entry) }
                WatchLogger.shared.info(.treatments, "Carbs entered on the watch: \(grams) g")
            } catch {
                WatchLogger.shared.error(.treatments, "Storing carbs failed", error: error)
                self.alerts.postNotSaved()
            }
        }
        await runCycle(trigger: .user)
    }

    static func carbsEntry(_ grams: Decimal, at date: Date) -> CarbsEntry {
        OrefInputs.carbsEntry(id: UUID(), date: date, carbs: grams.nearestDouble, fat: 0, protein: 0, isFPU: false)
    }

    func suspendInsulin() async {
        await serially {
            let outcome = await self.command(.suspend)
            WatchLogger.shared.info(.treatments, "Insulin suspend from the watch: \(outcome)")
            await self.sendRecordsIfReachable()
        }
    }

    func resumeInsulin() async {
        await serially {
            let outcome = await self.command(.resume)
            WatchLogger.shared.info(.treatments, "Insulin resume from the watch: \(outcome)")
        }
        await runCycle(trigger: .user)
    }

    func cancelOverride() async {
        await serially {
            guard case .holding = self.state else { return }
            let (records, now) = (self.records, self.env.now())
            do { try await WatchLoanFiles.io { try records.cancelOverride(at: now) } } catch {
                WatchLogger.shared.error(.treatments, "Cancelling the override failed", error: error)
                self.alerts.postNotSaved()
                return
            }
            WatchLogger.shared.info(.treatments, "Override cancelled on the watch")
        }
        await runCycle(trigger: .user)
    }

    /// Starts one of the phone's presets in place of whatever runs; false when it couldn't be saved.
    func startAdjustmentConfirmed(_ kind: WatchLoanAdjustmentChange.Kind, presetID: String) async -> Bool {
        var saved = false
        await serially {
            guard case .holding = self.state, let snapshot = self.snapshot else { return }
            let name: String?
            switch kind {
            case .tempTarget: name = snapshot.tempTargetPresets.first { $0.id == presetID }?.name
            case .override: name = snapshot.overridePresets.first { $0.id == presetID }?.name
            }
            guard let name else { return }
            let (records, now) = (self.records, self.env.now())
            do {
                try await WatchLoanFiles.io { try records.startAdjustment(kind, presetID: presetID, name: name, at: now) }
                saved = true
                WatchLogger.shared.info(.treatments, "\(kind.rawValue) \(name) started on the watch")
            } catch {
                WatchLogger.shared.error(.treatments, "Starting the \(kind.rawValue) failed", error: error)
                self.alerts.postNotSaved()
            }
        }
        if saved { await runCycle(trigger: .user) }
        return saved
    }

    func cancelTempTarget() async {
        await serially {
            guard case .holding = self.state else { return }
            let (records, now) = (self.records, self.env.now())
            do { try await WatchLoanFiles.io { try records.cancelTempTarget(at: now) } } catch {
                WatchLogger.shared.error(.treatments, "Cancelling the temp target failed", error: error)
                self.alerts.postNotSaved()
                return
            }
            WatchLogger.shared.info(.treatments, "Temp target cancelled on the watch")
        }
        await runCycle(trigger: .user)
    }

    static func text(for rejection: BolusSafetyRejection) -> String {
        switch rejection {
        case let .exceedsMaxBolus(maxBolus):
            return String(
                localized: "More than your max bolus of \(WatchLoanAlerts.insulin(maxBolus)).",
                comment: "Watch bolus refusal; the value is an amount of insulin with its unit"
            )
        case .iobUnavailable:
            return String(localized: "Insulin on board can't be worked out right now.", comment: "Watch bolus refusal")
        case let .exceedsMaxIOB(_, maxIOB):
            return String(
                localized: "This would go over your max IOB of \(WatchLoanAlerts.insulin(maxIOB)).",
                comment: "Watch bolus refusal; the value is an amount of insulin with its unit"
            )
        case .recentBolusWithinWindow:
            return String(localized: "A bolus was given in the last few minutes.", comment: "Watch bolus refusal")
        }
    }
}

extension PumpManager {
    func suspendDelivery() async throws {
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
            suspendDelivery { error in error.map { done.resume(throwing: $0) } ?? done.resume() }
        }
    }

    func resumeDelivery() async throws {
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
            resumeDelivery { error in error.map { done.resume(throwing: $0) } ?? done.resume() }
        }
    }
}
