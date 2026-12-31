import Foundation
import LoopKit

/// Treatments on the watch while it holds the pump: bolus and carbs, suspend and resume, and cancelling the
/// override or temp target the loan started with, and start one of the phone's presets.
extension WatchLoanHost {
    /// Glucose for a bolus, newest first, as the loop reads it (smoothed when smoothing is on), and the newest one's
    /// unsmoothed value.
    func bolusGlucose(
        _ snapshot: WatchLoanSnapshot,
        now: Date
    ) -> (readings: [(date: Date?, glucose: Int16)], newestRaw: Int16?) {
        let own = records.snapshot.glucose
        let all = snapshot.oref.glucose + own
        let newestID = all.max { $0.dateString < $1.dateString }?.id
        let glucose = WatchLoopInputs.smoothed(
            all,
            snapshot: snapshot,
            ownReadings: own,
            now: now,
            smoother: bolusSmoother(for: snapshot, newestID: newestID)
        ).sorted { $0.dateString > $1.dateString }
        let readings = glucose.map { (date: Optional($0.dateString), glucose: Int16($0.glucose ?? $0.sgv ?? 0)) }
        let raw = glucose.first.flatMap { WatchLoopInputs.rawGlucose(snapshot: snapshot, ownReadings: own)[$0.id] }
        return (readings, raw ?? readings.first?.glucose)
    }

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
            microBolusAllowed: false,
            smoother: glucoseSmoother(for: snapshot)
        )
        inputs.autosens = inputs.autosens ?? lastOutputs?.autosens
        let fresh = try? await Self.runOref(inputs)
        guard let outputs = fresh ?? lastOutputs, let determination = outputs.determination,
              let isf = determination.isf ?? outputs.profile.sens,
              let carbRatio = outputs.profile.carbRatio,
              let target = determination.current_target
        else { return nil }
        let (readings, newestRaw) = bolusGlucose(snapshot, now: now)
        let glucose = BolusCalculator.glucoseVariables(readings: readings, rawGlucose: newestRaw, now: now)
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
            rawBG: glucose.rawBG,
            lastLoopDate: cycleInfo.lastConfirmedCycleAt ?? .distantPast
        )
        return BolusCalculator.calculate(input, now: now) {
            Decimal(pump.roundToSupportedBolusVolume(units: $0.nearestDouble))
        }
    }

    /// A manual bolus, with optional carbs recorded first. Checked against max bolus and max IOB (recomputed now),
    /// as on the phone's bolus screen, then written down before it is sent. An unconfirmed bolus is never retried.
    /// - Parameter overriding: checks the user dialed the crown to bolus through; max bolus always runs.
    /// - Parameter refusedWhileBolusing: for a bolus from the phone, which may not show the watch's bolus yet: called
    ///   instead of giving it while a manual bolus runs. An SMB is still waited out.
    /// - Parameter decided: runs once `bolus` says whether the pump took it, before the delivery is followed; true when
    ///   the carbs were saved.
    func requestBolus(
        units: Decimal,
        carbs: Decimal = 0,
        overriding: Set<BolusSafetyCheck> = [],
        refusedWhileBolusing: (() -> Void)? = nil,
        decided: ((Bool) -> Void)? = nil
    ) async {
        var accepted: LoanPump?
        var carbsSaved = false
        var refused = false
        await serially {
            // `bolus` belongs to the running bolus: a refusal must not touch it
            if refusedWhileBolusing != nil, self.isGivingManualBolus {
                refused = true
                return
            }
            accepted = await self.bolusNow(units: units, carbs: carbs, overriding: overriding, carbsSaved: &carbsSaved)
        }
        if refused {
            WatchLogger.shared.info(.bolus, "Bolus of \(units) U from the iPhone refused: a manual bolus is running")
            refusedWhileBolusing?()
            return
        }
        decided?(carbsSaved)
        if let accepted {
            await followDelivery(accepted, units: units)
            switch bolus {
            case .done,
                 .stoppedEarly,
                 .uncertain: bolusAnswer = .init(units: units, carbsSaved: carbsSaved, at: env.now())
            default: break
            }
            // the phone shows the bolus until it hears it ended
            await serially { await self.sendRecordsWhileHolding() }
            if cycleSkippedForBolus, accepted.status.bolusState == .noBolus { await runCycle(trigger: .bolusFinished) }
            return
        }
        bolusAnswer = .init(units: units, carbsSaved: carbsSaved, at: env.now())
        await serially { await self.sendRecordsIfReachable() }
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

    /// The pump when it accepted the bolus.
    private func bolusNow(
        units: Decimal,
        carbs: Decimal,
        overriding: Set<BolusSafetyCheck>,
        carbsSaved: inout Bool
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
        if pump.status.bolusState != .noBolus {
            WatchLogger.shared.info(.bolus, "Watch bolus of \(units) U waits for the running bolus to finish")
            for second in 0 ..< Int(WatchLoanTreatmentRequest.bolusWaitLimit) where pump.status.bolusState != .noBolus {
                if second % 30 == 0 { await settleFinishedBolus(pump) }
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
            guard pump.status.bolusState == .noBolus else {
                if isPastBolusEnd(pump) {
                    bolus = .failed(String(
                        localized: "The pump hasn't confirmed the last command. Check recent doses before trying again.",
                        comment: "Watch bolus failure"
                    ))
                    return nil
                }
                bolus = .failed(String(
                    localized: "A bolus is still running. Nothing was given. Try again when it has finished.",
                    comment: "Watch bolus failure"
                ))
                return nil
            }
        }
        let now = env.now()
        // the carbs stay saved if the bolus is refused or waits for confirmation, as on the phone
        if carbs > 0 {
            do {
                let (records, entry) = (records, Self.carbsEntry(carbs, at: now))
                try await WatchLoanFiles.io { try records.storeCarbs(entry) }
                carbsSaved = true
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
            microBolusAllowed: false,
            smoother: glucoseSmoother(for: snapshot)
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

    private var isGivingManualBolus: Bool { bolusDelivery != nil || bolus == .accepted || bolus == .delivering }

    private func isPastBolusEnd(_ pump: LoanPump) -> Bool {
        guard case let .inProgress(dose) = pump.status.bolusState else { return false }
        return env.now().timeIntervalSince(dose.endDate) >= WatchLoopPolicy.bolusEndMargin
    }

    /// Asks the pump about a bolus that should be over: once the link was cut, the kit shows it running until the next
    /// status read. False when the pump didn't answer.
    @discardableResult func settleFinishedBolus(_ pump: LoanPump) async -> Bool {
        guard isPastBolusEnd(pump) else { return true }
        let before = pump.lastSync
        let synced = await withCheckedContinuation { (continuation: CheckedContinuation<Date?, Never>) in
            pump.readStatusIfOlder(than: 0) { continuation.resume(returning: $0) }
        }
        let finished = pump.status.bolusState == .noBolus
        WatchLogger.shared.info(.bolus, "Bolus past its end: \(finished ? "the pump says it finished" : "not confirmed yet")")
        return finished || synced != before
    }

    /// Accepted, then delivering until the pump reports no bolus running. The phone hears of the start and the end; in
    /// between it counts by the clock.
    private func followDelivery(_ pump: LoanPump, units: Decimal) async {
        bolus = .delivering
        let duration = pump.estimatedDuration(toBolus: units.nearestDouble)
        let delivery = WatchLoanBolusProgress(units: units, delivered: 0, startedAt: env.now(), duration: duration)
        bolusDelivery = delivery
        sendBolusReport()
        await sendRecordsWhileHolding()
        let reporter = pump.createBolusProgressReporter(reportingOn: .main)
        // a large bolus takes longer than ten minutes, and its end must not be reported before
        for second in 0 ..< max(600, Int(duration + WatchLoanBolusProgress.endReportGrace)) {
            if isBolusOver(pump) { break }
            if bolusDelivery?.isAwaitingPump(at: env.now()) == true {
                bolusDelivery?.delivered = units
                if second % 30 == 0 { await settleFinishedBolus(pump) }
            } else if let delivered = reporter?.progress.deliveredUnits {
                bolusDelivery?.delivered = Decimal(delivered)
            }
            try? await Task.sleep(nanoseconds: 1_000_000_000)
        }
        let dose = recordedDose(of: delivery)
        endBolusDelivery()
        guard bolus == .delivering else { return }
        guard isBolusOver(pump) else {
            bolus = .uncertain
            WatchLogger.shared.warning(.bolus, "Watch bolus not confirmed finished")
            return
        }
        let given: Double? = dose?.deliveredUnits
        let tolerance: Double = pump.deliveryPulseUnits / 2
        let isShort: Bool? = dose.map { (dose: DoseEntry) -> Bool in dose.programmedUnits - (given ?? 0) > tolerance }
        if isShort ?? pump.deliveredUnitsAreFinal {
            bolus = .stoppedEarly(given: given.map { Decimal($0) })
            WatchLogger.shared.warning(.bolus, "Watch bolus stopped early: \(given.map { "\($0) U" } ?? "unknown") of \(units) U")
        } else {
            bolus = .done
            WatchLogger.shared.info(.bolus, "Watch bolus delivered")
        }
    }

    /// What the kit recorded for a manual bolus that is over; nil while its record still says it runs. The kit dates it
    /// when it was sent, a little before `delivery` starts.
    private func recordedDose(of delivery: WatchLoanBolusProgress) -> DoseEntry? {
        let earliest = delivery.startedAt.addingTimeInterval(-120)
        var newest: DoseEntry?
        for event in records.snapshot.pumpEvents.values where !event.bookedIntent {
            let dose = event.record.dose
            guard dose.type == .bolus, dose.automatic == false, dose.startDate > earliest else { continue }
            if let newest, newest.startDate >= dose.startDate { continue }
            newest = dose
        }
        guard let newest, !newest.isMutable else { return nil }
        return newest
    }

    func isBolusOver(_ pump: LoanPump) -> Bool {
        pump.status.bolusState == .noBolus || pump.deliveredUnitsAreFinal || bolus == .cancelled
    }

    /// Tells the phone at once, not with the next batch: a cycle skipped for the bolus runs before that one.
    func endBolusDelivery() {
        guard bolusDelivery != nil else { return }
        bolusDelivery = nil
        sendBolusReport()
    }

    /// Queued when the phone is out of reach: without the end it counts a stopped bolus on.
    private func sendBolusReport() {
        guard case let .holding(epoch) = state else { return }
        let report = WatchLoanBolusReport(epoch: epoch, sentAt: env.now(), progress: bolusDelivery)
        guard let data = try? JSONEncoder().encode(report) else { return }
        env.transport.sendNewest([WatchLoanWireKey.bolusReport: data], key: WatchLoanWireKey.bolusReport)
    }

    func sendRecordsWhileHolding() async {
        guard case let .holding(epoch) = state else { return }
        await sendRecords(epoch: epoch)
    }

    /// True once the pump stopped it. Cancels any bolus the pump is giving: a manual one the status model tracks, or an
    /// SMB the loop started (which only the pump knows about). `bolusWindow` reads the pump's own in-progress state.
    @discardableResult func cancelBolus() async -> Bool {
        guard let pump, bolus == .delivering || bolus == .accepted || bolusWindow() != nil else { return false }
        do {
            _ = try await pump.cancelBolus()
            bolus = .cancelled
            bolusAnswer = .init(units: bolusDelivery?.units ?? 0, at: env.now())
            WatchLogger.shared.info(.bolus, "Watch bolus cancelled")
            return true
        } catch where pump.deliveredUnitsAreFinal {
            // the cancel met the pump's error: nothing runs anymore, and `followDelivery` ends a manual bolus
            WatchLogger.shared.warning(.bolus, "Nothing to cancel: the pump had stopped with an error", error: error)
            return false
        } catch {
            bolusAnswer = .init(units: bolusDelivery?.units ?? 0, stopFailed: true, at: env.now())
            WatchLogger.shared.warning(.bolus, "Cancelling the bolus failed", error: error)
            return false
        }
    }

    /// Carbs alone, at `date` or now; the next cycle reads them. False when they couldn't be saved.
    /// `decided` hears that before the cycle, which can take a while; so does the phone. Same for the presets below.
    @discardableResult func addCarbs(
        _ grams: Decimal,
        at date: Date? = nil,
        decided: ((Bool) -> Void)? = nil
    ) async -> Bool {
        var saved = false
        await serially {
            guard case .holding = self.state, grams > 0 else { return }
            do {
                let (records, entry) = (self.records, Self.carbsEntry(grams, at: date ?? self.env.now()))
                try await WatchLoanFiles.io { try records.storeCarbs(entry) }
                saved = true
                WatchLogger.shared.info(.treatments, "Carbs entered on the watch: \(grams) g")
                await self.sendRecordsWhileHolding()
            } catch {
                WatchLogger.shared.error(.treatments, "Storing carbs failed", error: error)
                self.alerts.postNotSaved()
            }
        }
        decided?(saved)
        await runCycle(trigger: .user)
        return saved
    }

    struct ExternalInsulinOutcome: Equatable {
        let id: UUID
        /// Nil once saved.
        let problem: String?
    }

    /// Insulin the pump didn't give, with optional carbs: counted from the next cycle on, never sent to the pump.
    /// Nil when saved, else why not. `decided` hears it before the cycle.
    @discardableResult func addExternalInsulin(
        _ units: Decimal,
        carbs: Decimal = 0,
        at date: Date? = nil,
        id: UUID = UUID(),
        decided: ((String?) -> Void)? = nil
    ) async -> String? {
        var problem: String? = String(
            localized: "Trio on Watch could not save it. Nothing was done.",
            comment: "Refusal of a request from iPhone during Trio on Watch"
        )
        await serially {
            guard case .holding = self.state, let snapshot = self.snapshot, units > 0 else { return }
            let limit = snapshot.oref.pumpSettings.maxBolus * PumpSettings.maxExternalFactor
            guard units <= limit else {
                problem = String(
                    localized: "More than the limit of \(WatchLoanAlerts.insulin(limit)) for external insulin. Nothing was saved.",
                    comment: "Refusal of an external insulin entry during Trio on Watch; the value is insulin with its unit"
                )
                return
            }
            let now = self.env.now()
            let at = min(date ?? now, now)
            let (records, entry) = (self.records, carbs > 0 ? Self.carbsEntry(carbs, at: date ?? now) : nil)
            do {
                try await WatchLoanFiles.io {
                    try records.storeExternalInsulin(
                        units: units, at: at, id: id, carbs: entry, now: now
                    )
                }
                problem = nil
                WatchLogger.shared.info(
                    .treatments,
                    "External insulin of \(units) U logged, carbs \(carbs) g"
                )
                await self.sendRecordsWhileHolding()
            } catch {
                WatchLogger.shared.error(.treatments, "Storing external insulin failed", error: error)
                self.alerts.postNotSaved()
            }
        }
        externalInsulinOutcome = .init(id: id, problem: problem)
        decided?(problem)
        if problem == nil { await runCycle(trigger: .user) }
        return problem
    }

    static func carbsEntry(_ grams: Decimal, at date: Date) -> CarbsEntry {
        OrefInputs.carbsEntry(id: UUID(), date: date, carbs: grams.nearestDouble, fat: 0, protein: 0, isFPU: false)
    }

    @discardableResult func suspendInsulin() async -> CommandOutcome {
        var outcome = CommandOutcome.notSent
        await serially {
            outcome = await self.command(.suspend)
            WatchLogger.shared.info(.treatments, "Insulin suspend from the watch: \(outcome)")
            await self.sendRecordsIfReachable()
        }
        return outcome
    }

    @discardableResult func resumeInsulin() async -> CommandOutcome {
        var outcome = CommandOutcome.notSent
        await serially {
            outcome = await self.command(.resume)
            WatchLogger.shared.info(.treatments, "Insulin resume from the watch: \(outcome)")
        }
        await runCycle(trigger: .user)
        return outcome
    }

    /// False when it couldn't be saved.
    @discardableResult func cancelOverride(decided: ((Bool) -> Void)? = nil) async -> Bool {
        var saved = false
        await serially {
            guard case .holding = self.state else { return }
            let (records, now) = (self.records, self.env.now())
            do { try await WatchLoanFiles.io { try records.cancelOverride(at: now) } } catch {
                WatchLogger.shared.error(.treatments, "Cancelling the override failed", error: error)
                self.alerts.postNotSaved()
                return
            }
            saved = true
            WatchLogger.shared.info(.treatments, "Override cancelled on the watch")
            await self.sendRecordsWhileHolding()
        }
        decided?(saved)
        await runCycle(trigger: .user)
        return saved
    }

    /// Starts one of the phone's presets in place of whatever runs; false when it couldn't be saved.
    @discardableResult func startAdjustmentConfirmed(
        _ kind: WatchLoanAdjustmentChange.Kind,
        presetID: String,
        decided: ((Bool) -> Void)? = nil
    ) async -> Bool {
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
                await self.sendRecordsWhileHolding()
            } catch {
                WatchLogger.shared.error(.treatments, "Starting the \(kind.rawValue) failed", error: error)
                self.alerts.postNotSaved()
            }
        }
        decided?(saved)
        if saved { await runCycle(trigger: .user) }
        return saved
    }

    /// False when it couldn't be saved.
    @discardableResult func cancelTempTarget(decided: ((Bool) -> Void)? = nil) async -> Bool {
        var saved = false
        await serially {
            guard case .holding = self.state else { return }
            let (records, now) = (self.records, self.env.now())
            do { try await WatchLoanFiles.io { try records.cancelTempTarget(at: now) } } catch {
                WatchLogger.shared.error(.treatments, "Cancelling the temp target failed", error: error)
                self.alerts.postNotSaved()
                return
            }
            saved = true
            WatchLogger.shared.info(.treatments, "Temp target cancelled on the watch")
            await self.sendRecordsWhileHolding()
        }
        decided?(saved)
        await runCycle(trigger: .user)
        return saved
    }

    // MARK: - Treatments asked for on the phone

    /// Runs a treatment the phone asks for through the same path and checks as the watch's own buttons, and answers
    /// with what happened. One for another loan or one that arrived too late is never run; the inbox drops copies.
    func handleTreatmentRequest(_ request: WatchLoanTreatmentRequest, epoch: Int64) async {
        let held = env.beginActivity("Trio phone request")
        defer { held.end() }
        var answered = false
        await run(request, epoch: epoch) { outcome in
            guard !answered else { return }
            answered = true
            WatchLogger.shared.info(.treatments, "Phone request \(Self.name(request.treatment)): \(outcome)")
            self.send(WatchLoanMessage(epoch: epoch, kind: .treatmentResult(requestID: request.requestID, outcome: outcome)))
        }
    }

    private func run(
        _ request: WatchLoanTreatmentRequest,
        epoch: Int64,
        answer: @escaping (WatchLoanTreatmentOutcome) -> Void
    ) async {
        guard case let .holding(holding) = state, holding == epoch else {
            return answer(.refused(reason: String(
                localized: "Apple Watch does not control your pump right now. Nothing was done.",
                comment: "Refusal of a request from iPhone during Trio on Watch"
            )))
        }
        guard !request.isExpired(at: env.now()) else {
            return answer(.refused(reason: String(
                localized: "The request reached Apple Watch too late. Nothing was done.",
                comment: "Refusal of a request from iPhone during Trio on Watch"
            )))
        }
        send(WatchLoanMessage(epoch: epoch, kind: .treatmentReceived(requestID: request.requestID)))
        let notSaved = String(
            localized: "Trio on Watch could not save it. Nothing was done.",
            comment: "Refusal of a request from iPhone during Trio on Watch"
        )
        switch request.treatment {
        case let .bolus(units, carbs):
            // the forecast warning was the phone's to ask: its forecast includes these carbs and this bolus
            if let low = lowGlucoseBolusWarning(includingForecast: false), low.shouldConfirm {
                return answer(.refused(reason: String(
                    localized: "\(low.message) Nothing was saved or given. To go ahead anyway, use your watch.",
                    comment: "Refusal of a bolus from iPhone; the value is the low-glucose warning"
                )))
            }
            // typed on the phone, not dialed in the pump's steps
            let rounded = pump.map { Decimal($0.roundToSupportedBolusVolume(units: units.nearestDouble)) } ?? units
            await requestBolus(
                units: rounded,
                carbs: carbs,
                refusedWhileBolusing: {
                    answer(.refused(reason: String(
                        localized: "Your watch is still giving a bolus. Nothing was saved or given. Try again when it has finished.",
                        comment: "Refusal of a bolus from iPhone during Trio on Watch"
                    )))
                },
                decided: { answer(self.bolusOutcomeForPhone(carbsSaved: $0)) }
            )
        case let .carbs(grams, at):
            await addCarbs(grams, at: at) { answer($0 ? .done : .refused(reason: notSaved)) }
        case let .externalInsulin(units, carbs, at):
            await addExternalInsulin(units, carbs: carbs, at: at, id: request.requestID) { problem in
                answer(problem.map { .refused(reason: $0) } ?? .done)
            }
        case let .startAdjustment(kind, presetID):
            let notStarted = String(
                localized: "Apple Watch could not start it. Only presets that existed when Trio on Watch started can be used.",
                comment: "Refusal of a request from iPhone during Trio on Watch"
            )
            await startAdjustmentConfirmed(kind, presetID: presetID) { answer($0 ? .done : .refused(reason: notStarted)) }
        case .cancelOverride:
            await cancelOverride { answer($0 ? .done : .refused(reason: notSaved)) }
        case .cancelTempTarget:
            await cancelTempTarget { answer($0 ? .done : .refused(reason: notSaved)) }
        case .suspend:
            answer(Self.phoneOutcome(await suspendInsulin()))
        case .resume:
            answer(Self.phoneOutcome(await resumeInsulin()))
        case let .cancelBolus(startedAt):
            guard bolusDelivery?.isSame(startedAt: startedAt) == true else {
                // the phone still shows it: tell it what runs now
                sendBolusReport()
                return answer(.refused(reason: String(
                    localized: "That bolus is no longer running on Apple Watch. Nothing was done.",
                    comment: "Refusal of a bolus cancel from iPhone during Trio on Watch"
                )))
            }
            if await cancelBolus() { return answer(.done) }
            if pump?.deliveredUnitsAreFinal == true {
                return answer(.refused(reason: String(
                    localized: "The pump had already stopped with an error. Part of the bolus may have been given. Check your watch.",
                    comment: "Refusal of a bolus cancel from iPhone during Trio on Watch"
                )))
            }
            answer(.refused(reason: String(
                localized: "The pump did not stop the bolus. It may still be running. Check your watch.",
                comment: "Refusal of a bolus cancel from iPhone during Trio on Watch"
            )))
        }
    }

    /// Once the watch decided. A bolus the watch would ask to confirm is refused, as is one at very low glucose when the
    /// watch would ask there: the user confirmed on the phone only what the phone knew, so no prompt is left waiting on
    /// the watch.
    private func bolusOutcomeForPhone(carbsSaved: Bool) -> WatchLoanTreatmentOutcome {
        let reason: String
        switch bolus {
        case .accepted,
             .delivering,
             .done,
             .stoppedEarly:
            return .done
        case .uncertain:
            return .unconfirmed
        case let .failed(text):
            reason = text
        case let .needsConfirmation(text):
            pendingBolus = nil
            bolus = .failed(text)
            reason = text
        case .cancelled,
             .idle,
             .requested:
            reason = String(localized: "The pump didn't take the bolus. Nothing was given.", comment: "Watch bolus failure")
        }
        guard carbsSaved else { return .refused(reason: reason) }
        return .refused(reason: String(
            localized: "Your carbs were saved, but no insulin was given. \(reason)",
            comment: "Refusal of a meal bolus from iPhone; the value is why the bolus was refused"
        ))
    }

    private static func phoneOutcome(_ outcome: CommandOutcome) -> WatchLoanTreatmentOutcome {
        switch outcome {
        case .confirmed: return .done
        case .uncertain: return .unconfirmed
        case .failed,
             .notSent:
            return .refused(reason: String(
                localized: "The pump didn't take the command. Nothing changed.",
                comment: "Refusal of a request from iPhone during Trio on Watch"
            ))
        }
    }

    private static func name(_ treatment: WatchLoanTreatment) -> String {
        switch treatment {
        case let .bolus(units, carbs): return "bolus \(units) U, carbs \(carbs) g"
        case let .carbs(grams, _): return "carbs \(grams) g"
        case let .externalInsulin(units, carbs, _): return "external \(units) U, carbs \(carbs) g"
        case let .startAdjustment(kind, _): return "start \(kind.rawValue)"
        case .cancelOverride: return "cancel override"
        case .cancelTempTarget: return "cancel temp target"
        case .suspend: return "suspend"
        case .resume: return "resume"
        case .cancelBolus: return "cancel bolus"
        }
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
