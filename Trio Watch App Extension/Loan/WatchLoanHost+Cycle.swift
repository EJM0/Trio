import Foundation
import LoopKit

extension WatchLoanHost {
    enum CycleTrigger: String {
        case reading
        case phoneReading = "phone reading"
        case user
        case bolusFinished = "bolus finished"
    }

    /// How old a phone reading gets before it is used: the watch's own arrives within this. One that comes later is
    /// dropped as a copy.
    static let phoneReadingWait: TimeInterval = 25

    /// The phone's readings. One the watch's sensor also delivered is dropped; one it missed is used after
    /// `phoneReadingWait`, counted and logged, and loops like the watch's own.
    func receivePhoneReadings(_ readings: [BloodGlucose]) async {
        await loaded.value
        let known = Set(pendingPhoneReadings.map(\.dateString))
        pendingPhoneReadings += readings.filter { !known.contains($0.dateString) }
        await usePhoneReadings()
    }

    func usePhoneReadings() async {
        phoneReadingTimer?.cancel()
        guard let snapshot, readsGlucose else {
            pendingPhoneReadings = []
            return
        }
        let now = env.now()
        let known = (snapshot.oref.glucose + records.snapshot.glucose).map(\.dateString)
        // the watch's own reading already covers these
        pendingPhoneReadings.removeAll { reading in
            known.contains { abs($0.timeIntervalSince(reading.dateString)) < WatchLoopPolicy.glucoseFilterTime }
        }
        let due = pendingPhoneReadings.filter { now.timeIntervalSince($0.dateString) >= Self.phoneReadingWait }
        pendingPhoneReadings.removeAll { reading in due.contains { $0.dateString == reading.dateString } }

        if !due.isEmpty {
            let kept: [BloodGlucose]
            do {
                let records = records
                kept = try await WatchLoanFiles.io { try records.storeGlucose(due, known: known) }
            } catch {
                WatchLogger.shared.error(.loop, "Storing the phone's glucose failed", error: error)
                return
            }
            if let latest = kept.max(by: { $0.dateString < $1.dateString }) {
                cycleInfo.phoneReadings = (cycleInfo.phoneReadings ?? 0) + kept.count
                saveCycleInfo()
                let times = kept.map { $0.dateString.formatted(date: .omitted, time: .shortened) }.joined(separator: ", ")
                WatchLogger.shared.warning(
                    .loop,
                    "The watch's sensor missed the reading at \(times): used the phone's (\(cycleInfo.phoneReadings ?? 0) in this loan)"
                )
                // one behind the newest only fills a gap: no alarm on it
                if latest.dateString > known.max() ?? .distantPast { evaluateGlucoseAlarms(latest: latest, now: now) }
                // an old one only fills the gap: the glucose check would stop a cycle on it
                if await !ownReadingFollows(latest.dateString),
                   env.now().timeIntervalSince(latest.dateString) < 6 * 60
                {
                    await runCycle(trigger: .phoneReading)
                }
            }
        }

        guard let next = pendingPhoneReadings.map(\.dateString).min() else { return }
        let wait = max(1, next.addingTimeInterval(Self.phoneReadingWait).timeIntervalSince(now))
        phoneReadingTimer = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
            guard !Task.isCancelled else { return }
            // no longer the timer: `usePhoneReadings` would cancel this task, and every wait in its loop with it
            self?.phoneReadingTimer = nil
            await self?.usePhoneReadings()
        }
    }

    /// True once the watch has a reading newer than `date`, which gets its own loop. In the background a phone reading
    /// is mostly used a wake late, seconds before the watch's next own one: that came within 3.4 s in 7 of 12 cases
    /// (21 to 25 December 2026), after a loop on the old one had started. A wait in vain is the last until the sensor
    /// is back, so a silent sensor delays one loop at most.
    private func ownReadingFollows(_ date: Date) async -> Bool {
        func hasNewer() -> Bool { records.snapshot.glucose.contains { $0.dateString > date } }
        guard !hasNewer() else { return true }
        guard waitsForOwnReading, !env.isForeground(), env.now().timeIntervalSince(date) > 4.5 * 60 else { return false }
        waitsForOwnReading = false // until `receiveReadings`
        let held = env.beginActivity("Trio phone reading")
        defer { held.end() }
        for _ in 0 ..< Int(env.ownReadingWait * 10) where !hasNewer() {
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        WatchLogger.shared.info(.loop, "The watch's own next reading \(hasNewer() ? "came" : "didn't come") in time")
        return hasNewer()
    }

    /// The CGM manager's new readings: store, check glucose alarms, then loop once.
    func receiveReadings(_ readings: [BloodGlucose]) async {
        await loaded.value
        // the lent sensor's readings: a loan the Fallback Loop started goes back once the phone is back
        ownReadingsArrived(readings, sensorProblem: false)
        guard let snapshot, readsGlucose else { return }
        let known = snapshot.oref.glucose.map(\.dateString)
        let previous = (known + records.snapshot.glucose.map(\.dateString)).max()
        let kept: [BloodGlucose]
        do {
            let records = records
            kept = try await WatchLoanFiles.io { try records.storeGlucose(readings, known: known) }
        } catch {
            WatchLogger.shared.error(.loop, "Storing glucose failed", error: error)
            alerts.postNotSaved()
            return
        }
        let backfilled = kept.filter { $0.dateString < previous ?? .distantPast }
        if !backfilled.isEmpty {
            let times = backfilled.map { $0.dateString.formatted(date: .omitted, time: .shortened) }.joined(separator: ", ")
            WatchLogger.shared.info(.loop, "Backfill: \(backfilled.count) reading(s) for the gap at \(times)")
        }
        // only a new newest reading is live: alarms and the loop don't run on a gap filled behind it
        guard let latest = kept.max(by: { $0.dateString < $1.dateString }),
              latest.dateString > previous ?? .distantPast else { return }
        waitsForOwnReading = true
        let now = env.now()
        noteSummary { summary in
            summary.readings += kept.count
            if let previous {
                summary.longestGapSeconds = max(summary.longestGapSeconds, Int64(latest.dateString.timeIntervalSince(previous)))
            }
        }
        if awaitingFirstReading {
            awaitingFirstReading = false
            WatchLogger.shared.info(
                .loop,
                "First watch CGM reading \(adoptedAt.map { "\(Self.seconds(since: $0, now: now)) s" } ?? "") after the adopt"
            )
        }
        let gap = previous.map { Int(latest.dateString.timeIntervalSince($0) / 60) }
        WatchLogger.shared.info(
            .loop,
            "CGM reading after \(Int(now.timeIntervalSince(latest.dateString))) s, gap \(gap.map { "\($0) min" } ?? "none")"
        )
        evaluateGlucoseAlarms(latest: latest, now: now)
        await runCycle(trigger: .reading)
    }

    /// The watch keeps the sensor, and its glucose alarms, until the loan is over: a stopped watch's user may be far
    /// from the phone. A superseded one isn't: the phone has the pod and its own alarms.
    var readsGlucose: Bool {
        switch state {
        case .holding,
             .returning:
            return true
        case let .stopped(_, reason):
            return reason != .superseded
        case .idle,
             .requesting:
            return false
        }
    }

    /// Holds background time for the whole cycle and gives it back on every path.
    func runCycle(trigger: CycleTrigger) async {
        let held = env.beginActivity("Trio loop cycle")
        await serially {
            self.activity = held
            let sent = self.batchesSent
            await self.cycle(trigger: trigger)
            if self.batchesSent == sent { await self.sendRecordsIfReachable() }
            self.activity = nil
        }
        // a suspended watch app leaves a queued batch until its next wake, and the phone's loop status goes stale
        await env.transport.awaitQueuedTransfers(upTo: 10)
        held.end()
        onCycleFinished?()
    }

    /// The algorithm runs off the main thread.
    /// `boost` only for the loop's own run: previews and the autosens refresh leave Boost's state alone.
    nonisolated static func runOref(_ inputs: OrefInputs, boost: Bool = false) async throws -> OrefRun.Outputs {
        try await Task.detached(priority: .userInitiated) { try OrefRun.run(inputs, boost: boost) }.value
    }

    /// One loop: restore checks, pump status, oref, gate, write-ahead, enact, record, alerts.
    private func cycle(trigger: CycleTrigger) async {
        guard case let .holding(epoch) = state, let pump, let snapshot else {
            WatchLogger.shared.debug(.loop, "Cycle skipped: not holding the pump")
            return
        }
        guard cycleInfo.podDeactivatedAt == nil else {
            WatchLogger.shared.debug(.loop, "Cycle skipped: the pod was deactivated")
            return
        }
        let start = env.now()
        isCycleRunning = true
        defer { isCycleRunning = false }
        WatchLogger.shared.info(.loop, "Cycle started (\(trigger.rawValue)), foreground \(env.isForeground())")

        // the kit refuses every session after another controller used the pod
        if pump.refusesSessions || pump.foreignSessionDetectedAt != nil {
            await process(.foreignPodSession)
            return
        }

        // watchOS ends the app past 2 s of CPU in a phone message's wake. The pod's connection brings a Bluetooth wake with
        // more time, so the loop goes on only once the pod has answered in this one
        let needsPodWake = trigger == .phoneReading && !env.isForeground()
        let lastSync = needsPodWake ? await readStatus(pump, olderThan: 0) : await pump.ensureCurrentPumpData()
        // the kit connects but reads nothing new within 2 min of the pod's last answer
        let maxAge = needsPodWake ? WatchLoopPolicy.quietWakeStatusAge : WatchLoopPolicy.pumpStatusMaxAge
        let statusRead = env.now()
        guard let lastSync, statusRead.timeIntervalSince(lastSync) <= maxAge else {
            WatchLogger.shared.warning(.loop, "Cycle stopped: no fresh pump status")
            noPodContact(now: statusRead)
            finish(
                start: start,
                confirmed: false,
                result: TrioOnWatchStatus.CycleResult.noPumpStatus(kind: Self.pumpKind(snapshot))
            )
            return
        }
        if pump.refusesSessions {
            await process(.foreignPodSession)
            return
        }
        // as on the phone: the pump refuses a temp basal while it delivers a bolus. Not a failed cycle: the pump answered.
        if pump.status.bolusState != .noBolus {
            WatchLogger.shared.info(.loop, "Cycle skipped: a bolus is running")
            cycleSkippedForBolus = true
            cycleInfo.lastResult = TrioOnWatchStatus.CycleResult.bolusRunning
            saveCycleInfo()
            return
        }
        cycleSkippedForBolus = false

        if !intents.isEmpty {
            await resolveIntents()
        }
        let uncertain = pump.status.deliveryIsUncertain || !intents.isEmpty

        if cycleInfo.startedWithoutPhone == true, cycleInfo.copyChecked != true,
           await !checkCopyAgainstPump(pump, copy: snapshot)
        {
            WatchLogger.shared.warning(.loop, "Cycle stopped: the pod's total isn't checked against the copy yet")
            finish(start: start, confirmed: false, result: TrioOnWatchStatus.CycleResult.copyUnchecked)
            return
        }
        // a status read this cycle left its link up: oref's time and the commands on top would run it past 5 s
        await dropPodLink(pump, for: "commands")

        let glucoseDates = (snapshot.oref.glucose + records.snapshot.glucose).map(\.dateString)
        if let failure = LoopGlucoseGuard.check(
            lastHour: LoopGlucoseGuard.lastHour(glucoseDates, now: statusRead),
            now: statusRead
        ) {
            WatchLogger.shared.warning(.loop, "Cycle stopped: glucose check failed (\(failure))")
            finish(start: start, confirmed: false, result: TrioOnWatchStatus.CycleResult.glucose(failure))
            return
        }

        let now = env.now()
        let microBolusAllowed = WatchLoopPolicy.microBolusAllowed(inForeground: env.isForeground()) && !uncertain
        let bolusIncrement = snapshot.oref.preferences?.bolusIncrement ?? Preferences().bolusIncrement
        var inputs = WatchLoopInputs.orefInputs(
            snapshot: snapshot,
            records: records.loopRecords(bolusIncrement: bolusIncrement),
            now: now,
            currentTemp: currentTemp(pump.status.basalDeliveryState, now: now),
            autosens: cycleInfo.autosens,
            microBolusAllowed: microBolusAllowed,
            smoother: glucoseSmoother(for: snapshot)
        )
        // the phone books today's insulin before each determination
        let tdd = WatchLoopInputs.tddRow(inputs, roundToSupportedBasalRate: pump.roundToSupportedBasalRate)
        do {
            let records = records
            try await WatchLoanFiles.io { try records.storeTDD(tdd) }
        } catch {
            WatchLogger.shared.warning(.loop, "Storing the TDD row failed", error: error)
        }
        inputs.tddHistory = OrefInputs.tddHistory(inputs.tddHistory + [tdd], now: now)

        // Boost goes on from the phone's state at the grant, then from the watch's own
        let runsBoost = (inputs.preferences?.boostMode ?? .off) != .off
        if runsBoost, BoostLoanState.adopt(snapshot.boostState) {
            WatchLogger.shared.info(.loop, "Boost state taken from the grant")
        }

        let orefStart = env.now()
        let outputs: OrefRun.Outputs
        do {
            outputs = try await Self.runOref(inputs, boost: runsBoost)
        } catch {
            WatchLogger.shared.error(.loop, "Cycle stopped: oref failed", error: error)
            finish(start: start, confirmed: false, result: TrioOnWatchStatus.CycleResult.algorithmFailed)
            return
        }
        guard let determination = outputs.determination else {
            WatchLogger.shared.error(.loop, "Cycle stopped: no determination")
            finish(start: start, confirmed: false, result: TrioOnWatchStatus.CycleResult.algorithmFailed)
            return
        }
        lastOutputs = outputs
        if cycleInfo.autosens == nil { cycleInfo.autosens = outputs.autosens }
        WatchLogger.shared.info(
            .loop,
            "Determination in \(Self.seconds(since: orefStart, now: env.now())) s, SMB \(microBolusAllowed ? "allowed" : "off"): eventual BG \(determination.eventualBG.map { "\($0) mg/dL" } ?? "none"), temp basal \(determination.rate.map { "\($0) U/h for \(determination.duration ?? 0) min" } ?? "none"), SMB \(determination.units ?? 0) U"
        )
        logMeal(outputs.meal, inputs: inputs, now: now)
        evaluateDeterminationAlarms(determination, now: now)

        var plan = WatchDosingGate.plan(
            automation: inputs.dosingMode.automation,
            rate: determination.rate,
            durationMinutes: determination.duration,
            units: determination.units,
            scheduledBasal: outputs.profile.currentBasal ?? 0,
            suspended: pump.status.basalDeliveryState?.isSuspended ?? false,
            deliveryUncertain: uncertain
        )
        if !uncertain, let temp = plan.tempBasal, case let .tempBasal(running) = pump.status.basalDeliveryState,
           WatchDosingGate.isAlreadyRunning(
               temp,
               runningRate: Decimal(running.unitsPerHour),
               endsAt: running.endDate,
               now: now,
               round: { Decimal(pump.roundToSupportedBasalRate(unitsPerHour: $0.nearestDouble)) }
           )
        {
            WatchLogger.shared.info(.loop, "Temp basal \(temp.unitsPerHour) U/h not sent: the pod already runs it")
            plan.tempBasal = nil
        }
        var confirmed = plan.heldBack.allSatisfy { $0 == .pumpSuspended }
        if !plan.heldBack.isEmpty {
            WatchLogger.shared.warning(.loop, "Held back: \(plan.heldBack.map { "\($0)" }.joined(separator: ", "))")
        }
        var tempOutcome: CommandOutcome?
        var bolusOutcome: CommandOutcome?
        if let temp = plan.tempBasal {
            WatchLogger.shared.info(.loop, "Command starts \(Self.seconds(since: start, now: env.now())) s after the wake")
            tempOutcome = await command(.tempBasal(unitsPerHour: temp.unitsPerHour, minutes: temp.minutes))
            confirmed = tempOutcome == .confirmed && confirmed
        }
        // as on the phone: the SMB was sized with this temp basal, so without it none is sent
        let tempFailed = tempOutcome.map { $0 != .confirmed } ?? false
        if plan.bolus != nil, tempFailed {
            WatchLogger.shared.warning(.loop, "SMB not sent: the temp basal before it wasn't confirmed")
        }
        if let units = plan.bolus, !tempFailed {
            if tempOutcome == .confirmed { await dropPodLink(pump, for: "SMB") }
            bolusOutcome = await command(.bolus(units: units, automatic: true))
            confirmed = bolusOutcome == .confirmed && confirmed
        }
        if plan.tempBasal == nil, plan.bolus == nil {
            await readPodAheadOfNextWake(pump)
        }
        if let link = pump.podLink { notePodLink(link) }
        releasePodLinkInBackground(pump)

        updateLoopStatus(outputs, pump: pump)
        finish(start: start, confirmed: confirmed, result: TrioOnWatchStatus.CycleResult.enacted(
            plan,
            tempConfirmed: tempOutcome.map { $0 == .confirmed },
            bolusConfirmed: bolusOutcome.map { $0 == .confirmed }
        ))
        checkBattery()
        let deviceStatus = self.deviceStatus(determination, enacted: confirmed, inputs: inputs, outputs: outputs, pump: pump)
        do {
            let records = records
            let boostLog = outputs.boostLog
            // stored as unclear first: a wake or a restart that ends the upload leaves the phone to look, then send
            try await WatchLoanFiles.io {
                try records.storeDetermination(
                    determination,
                    enacted: confirmed,
                    boostLog: boostLog,
                    deviceStatus: deviceStatus,
                    nightscout: deviceStatus == nil ? nil : .unclear
                )
            }
            if let deviceStatus, let id = determination.id {
                let upload = await WatchNightscoutUploader.shared.uploadDeviceStatus(deviceStatus)
                if upload != .unclear { try await WatchLoanFiles.io { try records.markDeviceStatus(id, upload) } }
            }
        } catch {
            WatchLogger.shared.warning(.loop, "Storing the determination failed", error: error)
        }
        await sendRecords(epoch: epoch)

        // Boost's activity and sleep for the next loop: Health reads after the commands, so they never hold one back
        if runsBoost, let preferences = inputs.preferences {
            let override = inputs.activeOverride.flatMap { $0.enabled ? $0 : nil }
            let recovery = await WatchBoostSensors.shared.refreshForLoop(
                preferences: preferences,
                targets: BoostTargets(
                    tempTargets: inputs.tempTargets,
                    overrideRunning: override != nil,
                    overrideTargetMgdl: override?.target.flatMap { $0 == 0 || $0 == 6 ? nil : $0.nearestDouble }
                )
            )
            if let recovery, case .holding = state { await startBoostRecovery(recovery) }
        }

        // the heaviest stage runs after the commands, on its 30-minute cadence
        if !OrefRun.isAutosensFresh(cycleInfo.autosens, now: now) {
            var fresh = inputs
            fresh.autosens = nil
            if let computed = try? await Self.runOref(fresh).autosens {
                cycleInfo.autosens = computed
                saveCycleInfo()
                WatchLogger.shared.info(.loop, "Autosens updated after enactment, ratio \(computed.ratio)")
            }
        }
    }

    /// Boost's recovery temp target, from the next loop on; the phone stores it with the next record batch.
    private func startBoostRecovery(_ recovery: BoostRecoveryTarget) async {
        let records = records
        do { try await WatchLoanFiles.io { try records.startBoostRecovery(recovery) } } catch {
            WatchLogger.shared.error(.loop, "Starting Boost's recovery temp target failed", error: error)
            return
        }
        BoostActivityStore.boostRecoveryTtStartMs = recovery.start.timeIntervalSince1970 * 1000
        BoostLoanState.touch(env.now())
        WatchLogger.shared.info(
            .loop,
            "Boost recovery temp target \(recovery.targetMgdl) mg/dL for \(recovery.minutes) min"
        )
    }

    /// The phone's current-temp rule (`APSManager.fetchCurrentTempBasal`) on the pump's own state; between states,
    /// the newest temp basal in the history.
    func currentTemp(_ state: PumpManagerStatus.BasalDeliveryState?, now: Date) -> TempBasal {
        switch state {
        case let .tempBasal(dose):
            let minutes = max(0, Int((dose.endDate.timeIntervalSince1970 - now.timeIntervalSince1970) / 60))
            return TempBasal(duration: minutes, rate: Decimal(dose.unitsPerHour), temp: .absolute, timestamp: now)
        case .active,
             .pumpInoperable:
            return TempBasal(duration: 0, rate: 0, temp: .absolute, timestamp: now)
        default:
            let bolusIncrement = snapshot?.oref.preferences?.bolusIncrement ?? Preferences().bolusIncrement
            let history = (snapshot?.oref.pumpHistory ?? []) + records.loopRecords(bolusIncrement: bolusIncrement).pumpHistory
            return WatchLoopInputs.fallbackTemp(history, now: now)
        }
    }

    /// Read the pod in a background wake that sent nothing, so the next temp change needs no status read first.
    /// Long wakes count toward the watchOS limit that cuts the app's Bluetooth links.
    private func readPodAheadOfNextWake(_ pump: LoanPump) async {
        guard !env.isForeground(), activity?.isExpired != true, case .holding = state,
              !pump.refusesSessions, pump.foreignSessionDetectedAt == nil
        else { return }
        let before = pump.lastSync
        if await readStatus(pump, olderThan: WatchLoopPolicy.quietWakeStatusAge) != before {
            WatchLogger.shared.info(.loop, "Quiet wake: pod status read ahead of the next wake")
        }
    }

    private func readStatus(_ pump: LoanPump, olderThan age: TimeInterval) async -> Date? {
        await withCheckedContinuation { (continuation: CheckedContinuation<Date?, Never>) in
            pump.readStatusIfOlder(than: age) { continuation.resume(returning: $0) }
        }
    }

    /// Nothing more goes to the pod this wake, so in the background drop its link instead of idling through the kit's hold.
    private func releasePodLinkInBackground(_ pump: LoanPump) {
        guard !env.isForeground() else { return }
        pump.releaseLink()
    }

    /// A status read, a temp basal and an SMB each go in a pod connection of their own. watchOS counts the packets sent
    /// more than about 5 s into a background connection and cuts the app's links near 200; on one link the temp is done
    /// after about 4.3 s and the SMB after 5.7 s, and a status read first adds about 2 s to both. The kit keeps a link
    /// whose session is still ending, so ask until it is down. A weak link stays: the new connect may fail. So does one
    /// that already ran too long: a new link would count from its start, login included.
    private func dropPodLink(_ pump: LoanPump, for next: String) async {
        guard !env.isForeground(), activity?.isExpired != true, let link = pump.podLink else { return }
        guard let signal = link.signal, signal > WatchLoopPolicy.weakPodSignal else {
            WatchLogger.shared.info(.loop, "Pod link kept for the \(next): signal \(link.signal.map { "\($0) dBm" } ?? "unknown")")
            return
        }
        guard podLinkCost(link) == 0 else {
            WatchLogger.shared.info(.loop, "Pod link kept for the \(next): it already counts toward the watchOS limit")
            return
        }
        for _ in 0 ..< 20 where pump.podLink?.since == link.since {
            pump.releaseLink()
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        guard pump.podLink?.since != link.since else {
            WatchLogger.shared.warning(.loop, "Pod link still up after 2 s; the \(next) on it too")
            return
        }
        WatchLogger.shared.info(.loop, "Pod link dropped for the \(next), \(signal) dBm")
    }

    /// What a background pod link has added to the estimate of watchOS's count by now.
    private func podLinkCost(_ link: (pod: String, since: Date, signal: Int?)) -> Int {
        PodLinkCount.added(
            linkRan: env.now().timeIntervalSince(link.since),
            afterLongLink: podLinkRanLongAt.map {
                (0 ..< PodLinkCount.sameWake).contains(link.since.timeIntervalSince($0))
            } ?? false
        )
    }

    /// Estimates watchOS's count from how long a background pod link ran until its last command, and warns once.
    private func notePodLink(_ link: (pod: String, since: Date, signal: Int?)) {
        guard !env.isForeground() else { return }
        let added = podLinkCost(link)
        guard added > 0 else { return }
        let now = env.now()
        let ran = now.timeIntervalSince(link.since)
        podLinkRanLongAt = now
        let before = PodLinkCount.load(pod: link.pod, bootedAt: PodLinkCount.systemBootedAt)
        var after = before
        after.total += added
        after.save()
        WatchLogger.shared.info(
            .loop,
            "Pod link ran \(String(format: "%.1f", ran)) s: about \(added) more toward the watchOS limit, about \(after.total) of 200"
        )
        if before.total < PodLinkCount.warnAt, after.total >= PodLinkCount.warnAt { alerts.postPodLinkLimitNear() }
    }

    /// Past its limit watchOS cuts every background pod link within half a second, and the kit has no reason to log.
    /// None of 337 disconnects before the first such night (25 December 2026) looked like that. A link that worked, in
    /// front too, starts the run over, so the next run tells the user again.
    /// ponytail: reads the kit's log line; let OmnipodKit report the cut if that wording ever changes.
    func podLinkEnded(_ event: String) {
        guard event.contains("no reason recorded"), !env.isForeground() else {
            if event.contains("setup ok") { podLinksCut = 0 }
            return
        }
        podLinksCut += 1
        if podLinksCut == WatchLoopPolicy.podLinksCutNotice { alerts.postPodLinksCut() }
    }

    private func finish(start: Date, confirmed: Bool, result: String) {
        noteSummary { summary in
            summary.cycles += 1
            if confirmed { summary.confirmed += 1 }
        }
        let now = env.now()
        cycleInfo.lastCycleAt = now
        cycleInfo.lastResult = result
        if confirmed, now.timeIntervalSince(cycleInfo.lastCountedLoopAt ?? .distantPast) >= Self.countedSpacing {
            cycleInfo.confirmedLoops = (cycleInfo.confirmedLoops ?? 0) + 1
            cycleInfo.lastCountedLoopAt = now
        }
        if confirmed {
            cycleInfo.lastConfirmedCycleAt = now
            cycleInfo.podContactFailures = 0
            cycleInfo.podLinkNoticeShown = false
            alerts.armNotLooping(after: now, now: now)
        }
        saveCycleInfo()
        loop.lastCycleAt = cycleInfo.lastCycleAt
        loop.lastConfirmedCycleAt = cycleInfo.lastConfirmedCycleAt
        WatchLogger.shared.info(
            .loop,
            "Cycle finished in \(Self.seconds(since: start, now: now)) s, \(confirmed ? "pump state confirmed" : "not confirmed")"
        )
    }

    /// Two cycles in a row without the pod and 5 minutes without a confirmed cycle: tell the user once.
    private func noPodContact(now: Date) {
        // Before the watch's first reading it isn't looping or dosing yet (the "Waiting for first reading" screen),
        // so a missing pump status in that window is not a pod problem to raise — and must not hide that screen.
        guard !awaitingFirstReading else { return }
        cycleInfo.podContactFailures += 1
        let since = cycleInfo.lastConfirmedCycleAt ?? cycleInfo.holdingSince ?? now
        guard cycleInfo.podContactFailures >= 2, now.timeIntervalSince(since) >= WatchLoopPolicy.podLinkNoticeDelay,
              !cycleInfo.podLinkNoticeShown
        else { return }
        cycleInfo.podLinkNoticeShown = true
        alerts.postPodUnreachable(phoneReachable: env.transport.isReachable)
    }

    /// Before the first dose of a loan started from the copy: the pod's total since the copy against the copy's records.
    /// What they don't explain (the phone's doses since the copy) is booked as a bolus. False without a fresh total.
    private func checkCopyAgainstPump(_ pump: LoanPump, copy: WatchLoanSnapshot) async -> Bool {
        guard let reading = pump.deliveredUnits, reading.at >= copy.releaseReading.at else { return false }
        // a bolus the phone started may still be under way: the pod's status says how much is left, whoever started it
        let secondsPerUnit = pump.estimatedDuration(toBolus: 1)
        let bolusEndsAt = pump.bolusUnderWayEndsAt.flatMap { $0 > reading.at ? $0 : nil }
        let remainder = bolusEndsAt.map { endsAt in
            secondsPerUnit > 0 ? (endsAt.timeIntervalSince(reading.at) / secondsPerUnit / copy.deliveryPulseUnits)
                .rounded() * copy.deliveryPulseUnits : 0
        } ?? 0
        let result = WatchLoanAudit.evaluate(WatchLoanAudit.Input(
            start: copy.releaseReading.at,
            startUnits: copy.releaseReading.units,
            end: reading.at,
            endUnits: reading.units,
            bolusRemainder: remainder,
            basalProfile: copy.oref.basalProfile,
            timeZone: copy.timeZone ?? copy.oref.timeZone,
            pulse: copy.deliveryPulseUnits,
            dropsPartialPulses: pump.dropsPartialPulses,
            events: copy.oref.pumpHistory,
            ownBolusID: ""
        ))
        if result.unexplained > 0 {
            // under way: back-dated to the bolus's estimated start, so IOB decays as the pod delivers it; otherwise at
            // the reading, which counts it as recent and so errs high
            let bookedAt = bolusEndsAt.map { endsAt in
                min(reading.at, max(copy.releaseReading.at, endsAt.addingTimeInterval(-result.unexplained * secondsPerUnit)))
            } ?? reading.at
            foreignBolusStartedAt = bolusEndsAt == nil ? nil : bookedAt
            do {
                let records = records
                let units = result.unexplained
                try await WatchLoanFiles.io { try records.bookUnexplained(units, at: bookedAt) }
            } catch {
                WatchLogger.shared.error(.loop, "Booking insulin the copy doesn't explain failed; no dose", error: error)
                return false
            }
            alerts.postCopyInsulinBooked(units: result.unexplained)
        }
        WatchLogger.shared.info(
            .loop,
            "Pod total checked against the copy: delivered \(result.actual) U incl. \(remainder) U still under way, the copy explains \(result.expected) U, booked \(result.unexplained) U"
        )
        cycleInfo.copyChecked = true
        saveCycleInfo()
        return true
    }

    func saveCycleInfo() {
        let (files, info) = (env.files, cycleInfo)
        WatchLoanFiles.later("the cycle info") { try files.save(info, to: .cycle) }
    }

    private func updateLoopStatus(_ outputs: OrefRun.Outputs, pump: LoanPump) {
        loop.iob = outputs.iob.first?.iob
        loop.cob = outputs.meal?.mealCOB
        loop.eventualGlucose = outputs.determination?.eventualBG
        loop.reason = outputs.determination?.reason
        if let iob = loop.iob {
            let date = outputs.determination?.deliverAt ?? env.now()
            loop.iobCobHistory = loop.iobCobHistory.filter { date.timeIntervalSince($0.date) < 24 * 60 * 60 } + [
                WatchIobCobPoint(
                    date: date,
                    iob: Double(truncating: iob as NSNumber),
                    cob: Double(truncating: (loop.cob ?? 0) as NSNumber)
                )
            ]
        }
        loop.forecast = outputs.determination?.predictions.map { predictions in
            TrioOnWatchStatus.Forecast(
                start: outputs.determination?.deliverAt ?? env.now(),
                lines: ["iob": predictions.iob, "zt": predictions.zt, "cob": predictions.cob, "uam": predictions.uam]
                    .compactMapValues { $0.map { Array($0.prefix(24)) } }
                    .filter { !$0.value.isEmpty }
            )
        }
        if case let .tempBasal(dose) = pump.status.basalDeliveryState {
            loop.tempBasalRate = Decimal(dose.unitsPerHour)
            loop.tempBasalEndsAt = dose.endDate
        } else {
            loop.tempBasalRate = nil
            loop.tempBasalEndsAt = nil
        }
        loop.pumpSuspended = pump.status.basalDeliveryState?.isSuspended ?? false
        if !loop.pumpSuspended { cancelSuspendReminders() }

        // Publish the watch's own forecast so the chart's lines/cone update each loop, not only from the phone.
        if let determination = outputs.determination {
            let predictions = determination.predictions
            let anchor = determination.deliverAt ?? determination.timestamp ?? env.now()
            WatchState.shared.applyOwnForecast(
                iob: predictions?.iob,
                zt: predictions?.zt,
                cob: predictions?.cob,
                uam: predictions?.uam,
                anchor: anchor,
                isMmol: WatchState.shared.glucoseRange.isMmol
            )
            // and this loop's IOB and COB, so the chart's scrub line has them during a loan too
            WatchState.shared.applyOwnIobCob(
                iob: outputs.iob.first?.iob.nearestDouble ?? 0,
                cob: outputs.meal?.mealCOB.nearestDouble ?? 0,
                at: anchor
            )
        }
    }

    /// Why COB is what it is: oref's COB is 0 without carbs in its window, or without deviations from the last 45 min
    /// of readings (its zombie-carb rule).
    private func logMeal(_ meal: ComputedCarbs?, inputs: OrefInputs, now: Date) {
        let newest = inputs.carbs.first
            .map { "\($0.carbs) g at \(Int(now.timeIntervalSince($0.createdAt) / 60)) min ago" } ?? "none"
        let recentReadings = inputs.glucose.filter { now.timeIntervalSince($0.dateString) <= 45 * 60 }.count
        WatchLogger.shared.info(
            .loop,
            "Meal: \(inputs.carbs.count) carb entries (newest \(newest)), COB \(meal.map { "\($0.mealCOB) g of \($0.carbs) g" } ?? "none"), \(meal?.allDeviations.count ?? 0) deviations, \(recentReadings) readings in the last 45 min"
        )
    }

    /// The boluses, SMBs and carbs of the last 24 hours, the copy's and the watch's own, for the chart's markers.
    func publishChartMarkers() {
        let recent = history(since: env.now().addingTimeInterval(-24 * 60 * 60))
        let insulin = recent.insulin.compactMap { event -> WatchTreatmentMarker? in
            guard event.type == .bolus || event.type == .smb else { return nil }
            let kind: WatchTreatmentMarker.Kind = event.type == .smb || event.isSMB == true ? .smb : .bolus
            return WatchTreatmentMarker(
                date: event.timestamp,
                kind: kind,
                amount: event.amount.map { Double(truncating: $0 as NSNumber) }
            )
        }
        let carbs = recent.carbs.map { entry -> WatchTreatmentMarker in
            let date = entry.actualDate ?? entry.createdAt
            return WatchTreatmentMarker(date: date, kind: .carbs, amount: Double(truncating: entry.carbs as NSNumber))
        }
        WatchState.shared.treatmentMarkers = insulin + carbs
    }

    static func seconds(since start: Date, now: Date) -> String {
        String(format: "%.1f", now.timeIntervalSince(start))
    }

    // MARK: - Commands

    enum CommandOutcome: Equatable {
        case confirmed
        /// Refused before anything was written or sent.
        case notSent
        /// The pump refused it; nothing was given.
        case failed
        /// The pump didn't confirm; its intent stays until it settles.
        case uncertain
    }

    /// Writes an intent, then sends. A failed write sends nothing. Each command adds its own intent; while one is
    /// unresolved, nothing that adds insulin is sent.
    @discardableResult func command(_ kind: WatchDoseIntent.Kind) async -> CommandOutcome {
        // End cancels the temp after `returning` is saved and before the release; nothing else runs then
        let epoch: Int64
        switch state {
        case let .holding(holding): epoch = holding
        case let .returning(returning) where kind == .tempBasal(unitsPerHour: 0, minutes: 0): epoch = returning
        default: return .notSent
        }
        guard let pump else { return .notSent }
        if activity?.isExpired == true {
            WatchLogger.shared.warning(.loop, "Command \(Self.name(kind)) not started: the wake ran out of time")
            return .notSent
        }
        let addsInsulin = addsInsulin(kind)
        if addsInsulin, !intents.isEmpty {
            WatchLogger.shared.warning(.loop, "Command \(Self.name(kind)) not sent: an earlier command is unconfirmed")
            return .notSent
        }
        let pending = WatchDoseIntent(
            id: UUID(),
            kind: kind,
            createdAt: env.now(),
            epoch: epoch,
            addsInsulin: addsInsulin,
            deliveredBefore: pump.deliveredUnits?.units
        )
        // the command waits for the write: nothing is sent before its intent is on disk
        guard await saveIntents(intents + [pending]) else {
            WatchLogger.shared.error(.loop, "Command \(Self.name(kind)) not sent: saving its intent failed")
            alerts.postNotSaved()
            return .notSent
        }
        let sentAt = env.now()
        do {
            switch kind {
            case let .tempBasal(rate, minutes):
                try await pump.enactTempBasal(
                    decisionId: nil,
                    unitsPerHour: rate.nearestDouble,
                    for: TimeInterval(minutes * 60)
                )
            case let .bolus(units, automatic):
                try await pump.enactBolus(
                    decisionId: nil,
                    units: units.nearestDouble,
                    activationType: automatic ? .automatic : .manualRecommendationAccepted
                )
            case .suspend:
                try await pump.suspendDelivery()
            case .resume:
                try await pump.resumeDelivery()
            }
        } catch {
            if pump.status.deliveryIsUncertain {
                WatchLogger.shared.error(.loop, "Command \(Self.name(kind)) unconfirmed; kept for the next cycle", error: error)
                return .uncertain
            }
            WatchLogger.shared.warning(.loop, "Command \(Self.name(kind)) failed", error: error)
            await settle([pending.id])
            return .failed
        }
        WatchLogger.shared.info(.loop, "Command \(Self.name(kind)) confirmed in \(Self.seconds(since: sentAt, now: env.now())) s")
        await settle([pending.id])
        return .confirmed
    }

    private func addsInsulin(_ kind: WatchDoseIntent.Kind) -> Bool {
        switch kind {
        case .bolus: return true
        case let .tempBasal(rate, _): return rate > (lastOutputs?.profile.currentBasal ?? 0)
        // resume restores the scheduled basal: a pending intent must never keep the pump suspended
        case .resume,
             .suspend: return false
        }
    }

    /// Saves the whole list; the in-memory list follows only once it is on disk.
    private func saveIntents(_ list: [WatchDoseIntent]) async -> Bool {
        let files = env.files
        do {
            try await WatchLoanFiles.io {
                if list.isEmpty { try files.remove(.intent) } else { try files.save(list, to: .intent) }
            }
            intents = list
            return true
        } catch {
            WatchLogger.shared.error(.loop, "Saving the command intents failed", error: error)
            return false
        }
    }

    /// A failed save keeps them, so the next cycle settles them again.
    private func settle(_ ids: Set<UUID>) async {
        _ = await saveIntents(intents.filter { !ids.contains($0.id) })
    }

    /// Settles commands left from earlier wakes: by the kit, by the odometer, or booked as delivered. The kit's own
    /// dose records arrive on its delegate queue, so that queue is drained first.
    func resolveIntents() async {
        guard !intents.isEmpty, let pump else { return }
        await drainDelegateQueue(of: pump)
        let uncertain = pump.status.deliveryIsUncertain
        if !uncertain, intents.contains(where: { $0.deliveredBefore != nil }) {
            _ = await pump.refreshDeliveredUnits()
            await drainDelegateQueue(of: pump)
        }
        var settled = Set<UUID>()
        for pending in intents {
            let resolution = pending.resolve(
                kitUncertain: uncertain,
                kitBookedIt: records.kitRecorded(pending),
                deliveredNow: pump.deliveredUnits?.units,
                pulseUnits: pump.deliveryPulseUnits
            )
            switch resolution {
            case nil:
                WatchLogger.shared.warning(.loop, "Earlier command \(Self.name(pending.kind)) still unconfirmed")
            case .notDelivered,
                 .settledByKit:
                WatchLogger.shared.info(.loop, "Earlier command \(Self.name(pending.kind)) settled: \(resolution!)")
                settled.insert(pending.id)
            case .bookAsDelivered:
                do {
                    let records = records
                    try await WatchLoanFiles.io { try records.book(pending) }
                } catch {
                    WatchLogger.shared.error(.loop, "Booking the unconfirmed command failed; kept", error: error)
                    alerts.postNotSaved()
                    continue
                }
                WatchLogger.shared.warning(.loop, "Earlier command \(Self.name(pending.kind)) booked as delivered")
                alerts.postBookedIntent()
                settled.insert(pending.id)
            }
        }
        if !settled.isEmpty { await settle(settled) }
    }

    /// Returns once every callback the kit queued before now has run.
    private func drainDelegateQueue(of pump: LoanPump) async {
        guard let queue = pump.delegateQueue else { return }
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            queue.async { done.resume() }
        }
    }

    static func name(_ kind: WatchDoseIntent.Kind) -> String {
        switch kind {
        case let .tempBasal(rate, minutes): return "temp basal \(rate) U/h for \(minutes) min"
        case let .bolus(units, automatic): return "\(automatic ? "SMB" : "bolus") \(units) U"
        case .suspend: return "suspend"
        case .resume: return "resume"
        }
    }

    // MARK: - Glucose alarms

    private func evaluateGlucoseAlarms(latest: BloodGlucose, now: Date) {
        guard let snapshot, let value = latest.glucose ?? latest.sgv else { return }
        var firing = cycleInfo.firingGlucoseAlarms
        // the phone's readings and the watch's own can share a date; one per date
        let byDate = (snapshot.oref.glucose + records.snapshot.glucose).reduce(into: [Date: Int]()) { result, reading in
            if let mgDL = reading.glucose ?? reading.sgv { result[reading.dateString] = mgDL }
        }
        let recent = byDate.map { (date: $0.key, glucose: Decimal($0.value)) }.sorted { $0.date > $1.date }
        let actions = GlucoseAlarmEvaluation.evaluateReading(
            latestMgDL: Decimal(value),
            rateMgDLPer5Minutes: GlucoseAlarmEvaluation.rateMgDLPer5Minutes(readings: recent),
            alarms: alarmsHonoringSnooze(snapshot.glucoseAlarms),
            configuration: snapshot.glucoseAlarmConfiguration,
            firing: &firing,
            now: now,
            timeZone: snapshot.timeZone ?? env.timeZone()
        )
        cycleInfo.firingGlucoseAlarms = firing
        alerts.apply(actions, units: snapshot.bolusCalculator.units)
        saveCycleInfo()
    }

    private func deviceStatus(
        _ determination: Determination,
        enacted: Bool,
        inputs: OrefInputs,
        outputs: OrefRun.Outputs,
        pump: LoanPump
    ) -> Data? {
        guard let snapshot else { return nil }
        let loop = loopStatusForPhone()
        do {
            return try WatchNightscoutStatus.encoded(
                determination,
                enacted: enacted,
                iob: outputs.iob.first,
                dosingMode: inputs.dosingMode,
                units: snapshot.bolusCalculator.units,
                preferences: inputs.preferences ?? Preferences(),
                reservoir: loop.flatMap { $0.reservoirAboveReadingLimit ? nil : $0.reservoir.map { Decimal($0) } },
                suspended: loop?.insulinSuspended ?? false,
                bolusing: pump.status.bolusState != .noBolus,
                battery: env.batteryLevel(),
                now: env.now()
            )
        } catch {
            WatchLogger.shared.warning(.data, "Building the Nightscout loop status failed", error: error)
            return nil
        }
    }

    private func evaluateDeterminationAlarms(_ determination: Determination, now: Date) {
        guard let snapshot else { return }
        var firing = cycleInfo.firingGlucoseAlarms
        let zone = snapshot.timeZone ?? env.timeZone()
        var actions = GlucoseAlarmEvaluation.evaluateForecast(
            determination,
            alarms: alarmsHonoringSnooze(snapshot.glucoseAlarms),
            configuration: snapshot.glucoseAlarmConfiguration,
            firing: &firing,
            now: now,
            timeZone: zone
        )
        actions += GlucoseAlarmEvaluation.evaluateCarbsRequired(
            determination.carbsReq,
            alarms: alarmsHonoringSnooze(snapshot.glucoseAlarms),
            configuration: snapshot.glucoseAlarmConfiguration,
            firing: &firing,
            now: now,
            timeZone: zone
        )
        cycleInfo.firingGlucoseAlarms = firing
        alerts.apply(actions, units: snapshot.bolusCalculator.units)
    }

    // MARK: - Battery, records

    private func checkBattery() {
        guard let level = env.batteryLevel() else { return }
        cycleInfo.batteryNotice = alerts.postBattery(level: level, previousNotice: cycleInfo.batteryNotice)
        saveCycleInfo()
    }

    /// Queues what wasn't sent yet, and again what a reachable phone left unacknowledged. `everything` before a hand-back
    /// or stop: sent live, those would overtake batches still queued.
    func sendRecords(epoch: Int64, everything: Bool = false) async {
        publishChartMarkers()
        do {
            let (records, now) = (records, env.now())
            let resend: WatchLoanRecordStore.Resend = everything ? .all : env.transport.isReachable ? .stale : .none
            let batches = try await WatchLoanFiles.io { try records.nextBatches(epoch: epoch, now: now, resend: resend) }
            for (index, var batch) in batches.enumerated() {
                batch.lastLoopAt = cycleInfo.lastConfirmedCycleAt
                batch.podDeactivatedAt = cycleInfo.podDeactivatedAt
                // once per send, on the last batch: the phone takes it if it is newer than its own
                if index == batches.count - 1 { batch.boostState = BoostLoanState.export() }
                batch.loopStatus = loopStatusForPhone()
                batch.smootherState = smootherState
                batch.bolus = bolusDelivery
                let data = try batch.encoded()
                env.transport.send([WatchLoanWireKey.records: data])
                batchesSent += 1
                WatchLogger.shared.info(
                    .connectivity,
                    "Record batch queued: \(batch.pumpEvents.count) pump events, \(batch.glucose.count) readings, \(batch.determinations?.count ?? 0) determinations, \(data.count) bytes"
                )
            }
        } catch {
            WatchLogger.shared.warning(.connectivity, "Record batch not sent", error: error)
        }
    }

    /// Between cycles, and after a cycle that stopped early: a reachable phone gets what changed right away.
    func sendRecordsIfReachable() async {
        guard case let .holding(epoch) = state, env.transport.isReachable else { return }
        await sendRecords(epoch: epoch)
    }

    /// After a loan nothing else sends: what the phone hasn't acknowledged goes again once it is in reach.
    func phoneBecameReachable() async {
        await serially {
            switch self.state {
            case .idle,
                 .stopped:
                guard self.records.hasStaleBatch(at: self.env.now()) else { return }
                await self.sendRecords(epoch: self.records.snapshot.epoch)
            case .holding,
                 .requesting,
                 .returning:
                return
            }
        }
    }
}
