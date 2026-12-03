import Foundation

extension BoostShadow {
    /// Before oref runs: this loop's activity, sleep, recovery window and pre-meal target, and what of it goes into
    /// oref's inputs with the stage 3 and 7 switches on.
    struct PreLoop {
        var activity: BoostActivity.Shadow?
        var recovery: BoostAdaptive.Recovery?
        var preMeal: (target: Double, minutes: Int)?
        var adjustment: BoostAdaptive.Adjustment?
    }

    static func preLoop(
        glucose: [BloodGlucose],
        profile: Profile,
        trioCustomOrefVariables: TrioCustomOrefVariables,
        now: Date
    ) async -> PreLoop {
        guard isEnabled else { return PreLoop() }
        var pre = PreLoop()
        let userOverride = trioCustomOrefVariables.useOverride
        let profilePercent = userOverride ? NSDecimalNumber(decimal: trioCustomOrefVariables.overridePercentage).intValue : 100
        if BoostActivity.Settings.isEnabled {
            let readings = await BoostSensors.shared.readings(now: now)
            pre.activity = await shared.activity(
                readings: readings,
                mealLikely: await shared.lastMealLikely,
                tempTargetSet: profile.temptargetSet ?? false,
                profilePercent: profilePercent,
                now: now
            )
        }

        let settings = BoostAdaptive.Settings.stored
        let recent = glucose.filter { $0.dateString <= now && now.timeIntervalSince($0.dateString) <= 60 * 60 }
            .sorted { $0.dateString < $1.dateString }
            .compactMap { reading in (reading.glucose ?? reading.sgv).map { (date: reading.dateString, glucose: Double($0)) } }
        let bg = recent.last?.glucose ?? 0
        let recentLow = recent.map(\.glucose).min() ?? 999
        let recentLow45 = recent.filter { now.timeIntervalSince($0.date) <= BoostV6.postRescueWindow }.map(\.glucose).min() ?? 999

        var inRecovery = false
        if let activity = pre.activity {
            let recovery = await shared.recovery(
                state: activity.classification.state, now: now, recentLow: recentLow, bg: bg, settings: settings
            )
            pre.recovery = recovery
            inRecovery = recovery.until.map { now < $0 } ?? false
            pre.activity?.inPostExerciseWindow = inRecovery && BoostAdaptive.isOn(BoostAdaptive.Key.recovery)
        }

        // the pre-meal target: a learned meal ahead, awake, outside the night window, exercise, recovery, a temp target
        // and the 45 minutes after a low, and only lower than the profile's target
        let minuteNow = Calendar.current.component(.hour, from: now) * 60 + Calendar.current.component(.minute, from: now)
        let inNight = BoostActivity.minuteInWrappedRange(
            minuteNow,
            start: pre.activity?.nightStartMinute ?? BoostActivity.Settings.stored.nightStartMinute,
            end: pre.activity?.nightEndMinute ?? BoostActivity.Settings.stored.nightEndMinute
        )
        let awake = pre.activity.map { $0.sleep == .awake } ?? true
        if let meal = await shared.mealAhead(nowMinute: minuteNow, leadMinutes: settings.preMealLeadMinutes),
           !inNight, awake, pre.activity?.exerciseActive != true, !inRecovery, profile.temptargetSet != true,
           recentLow45 >= BoostV6.postRescueLow, settings.preMealTarget < profile.minBg?.double ?? 0
        {
            pre.preMeal = (settings.preMealTarget, meal.minutes)
        }

        pre.adjustment = BoostAdaptive.adjustment(
            activity: pre.activity,
            recoveryTarget: inRecovery ? pre.recovery?.target : nil,
            preMealTarget: pre.preMeal?.target,
            userOverride: userOverride,
            tempTarget: profile.temptargetSet == true,
            switches: .stored
        )
        await shared.noteAdjustment(pre.adjustment, at: now)
        if let adjustment = pre.adjustment {
            info(.algorithm, "Boost before oref: \(adjustment.reason)")
        }
        return pre
    }

    /// One phone loop: scores, reads activity when it is on, runs V5, brakes the SMB when the brake is on, lets V5 dose in
    /// its place when V5 dosing is on (V6), logs the line.
    static func phoneLoop(
        _ determination: Determination,
        iob: IobResult?,
        glucose: [BloodGlucose],
        pumpHistory: [PumpHistoryEvent],
        profile: Profile,
        trioCustomOrefVariables: TrioCustomOrefVariables,
        preferences: Preferences,
        currentTemp: TempBasal,
        maxBolus: Decimal?,
        pre: PreLoop,
        now: Date
    ) async -> Determination {
        guard isEnabled else { return determination }
        let increment = preferences.bolusIncrement
        let dosing = BoostV6.isOn
        let orefSMB = determination.units ?? 0
        // before Boost adds to the reason
        let mayBolus = BoostV6.orefMayBolus(reason: determination.reason)
        let highBranch = BoostV6.orefInHighBranch(reason: determination.reason)
        guard var entry = await shared.score(
            determination: determination,
            iob: iob,
            glucose: glucose,
            pumpHistory: pumpHistory,
            tdd: trioCustomOrefVariables.tdd(profile: profile),
            now: now
        ) else { return determination }
        entry.trio = TrioRun(
            preferences: preferences,
            profile: profile,
            determination: determination,
            trioCustomOrefVariables: trioCustomOrefVariables
        )

        let profilePercent = trioCustomOrefVariables.useOverride
            ? NSDecimalNumber(decimal: trioCustomOrefVariables.overridePercentage).intValue : 100
        entry.activity = pre.activity
        entry.adjustment = pre.adjustment
        await shared.noteMealForSleep(highBranch ? entry.scores.mealLikely : nil)

        let hourAgo = now.addingTimeInterval(-60 * 60)
        let lastHour = glucose.filter { $0.dateString >= hourAgo && $0.dateString <= now }
            .compactMap { reading in (reading.glucose ?? reading.sgv).map { (date: reading.dateString, glucose: $0) } }
        let recentLow45 = lastHour.filter { now.timeIntervalSince($0.date) <= BoostV6.postRescueWindow }
            .map(\.glucose).min().map(Double.init) ?? 999
        let bgNow = entry.features["cgm_mgdl"] ?? 0
        let minuteNow = Calendar.current.component(.hour, from: now) * 60 + Calendar.current.component(.minute, from: now)
        let inNightWindow = BoostActivity.minuteInWrappedRange(
            minuteNow,
            start: entry.activity?.nightStartMinute ?? BoostActivity.Settings.stored.nightStartMinute,
            end: entry.activity?.nightEndMinute ?? BoostActivity.Settings.stored.nightEndMinute
        )

        // Stage 7: post-exercise recovery, night mode and the post-rescue rebound scale
        var adaptive = BoostAdaptive.Shadow()
        if let recovery = pre.recovery, let until = recovery.until, now < until {
            adaptive.recoveryTarget = recovery.target
            adaptive.recoveryUntil = until
        }
        adaptive.preMealTarget = pre.preMeal?.target
        adaptive.preMealMinutes = pre.preMeal?.minutes
        // Boost's night mode: the night window (and sleep, with "automatically by sleep"), lifted by COB or a temp
        // target under the profile's with those options on
        let settings = BoostAdaptive.Settings.stored
        let asleepNow = entry.activity?.sleep == .sleeping || entry.activity?.sleep == .preSleep
        let profileTarget = profile.minBg?.double ?? determination.current_target?.double ?? 100
        // oref's profile carries a running temp target as its own, so a low one is one under oref's usual 100 mg/dL
        let lowTempTarget = profile.temptargetSet == true && (determination.current_target?.double ?? 100) < 100
        let nightBlocks = BoostAdaptive.nightModeBlocksSMB(
            inNight: inNightWindow || (settings.nightModeAutoBySleep && asleepNow),
            bg: bgNow,
            target: profileTarget,
            offset: settings.nightModeOffset
        ) && !(settings.nightModeDisableWithCob && (determination.cob?.double ?? 0) > 0)
            && !(settings.nightModeDisableWithLowTt && lowTempTarget)
        adaptive.nightModeBlocked = orefSMB > 0 && nightBlocks ? true : nil
        let rebound = recentLow45 < BoostV6.postRescueLow && (determination.cob?.double ?? 0) <= 0 && bgNow < 170 && orefSMB > 0
            ? BoostAdaptive.reboundScale(bg: bgNow) : nil
        adaptive.reboundScale = rebound
        let nightModeOn = BoostAdaptive.isOn(BoostAdaptive.Key.nightMode) && nightBlocks
        let reboundOn = BoostAdaptive.isOn(BoostAdaptive.Key.rebound) ? rebound : nil

        // oref's SMB as the brake, the rebound scale and night mode will leave it: the base dose V6 replaces
        var baseSMB = brakeIsOn ? braked(orefSMB, scale: entry.scores.smbScale, increment: increment) : orefSMB
        if let reboundOn { baseSMB = min(baseSMB, braked(orefSMB, scale: reboundOn, increment: increment)) }
        if nightModeOn { baseSMB = 0 }
        let knobs = BoostV6.Knobs.effective(autoConfig: await BoostAutoConfigStore.shared.current(now: now))

        if let status = try? DeterminationGenerator.getGlucoseStatus(glucoseReadings: glucose),
           let bg = determination.bg?.double, let target = determination.current_target?.double
        {
            let bolusWindowStart = now.addingTimeInterval(-BoostV5.mealAnnouncedBolusWindow)
            let announcedByBolus = pumpHistory.contains {
                $0.type == .bolus && $0.isSMB != true && ($0.amount ?? 0) > 0 && $0.timestamp >= bolusWindowStart
            }
            // the first 30 minutes of every forecast, its lowest point
            let predictions = determination.predictions
            let shortHorizonLow = [predictions?.iob, predictions?.uam, predictions?.zt, predictions?.cob]
                .compactMap { $0?.prefix(6).min() }.min()
            var inputs = BoostV5.Inputs(
                delta: status.delta.double,
                shortAvgDelta: status.shortAvgDelta.double,
                longAvgDelta: status.longAvgDelta.double,
                bg: bg,
                eventualBg: determination.eventualBG.map(Double.init) ?? bg,
                targetBg: target,
                minGuardBg: shortHorizonLow.map(Double.init) ?? determination.minGuardBG?.double ?? bg,
                minGuardThreshold: determination.threshold?.double ?? 80,
                iob: iob?.iob.double ?? 0,
                maxIob: profile.maxIob.double,
                baseInsulinReq: max(0, determination.insulinReq?.double ?? 0),
                roundSmbTo: increment.double,
                // Boost's V5 gets the scores only from oref's high branch
                mlHypoRisk: highBranch ? entry.scores.hypoRisk : nil,
                mlMealLikely: highBranch ? entry.scores.mealLikely : nil,
                recentLowBg: lastHour.map(\.glucose).min().map(Double.init) ?? 999,
                hour: Calendar.current.component(.hour, from: now),
                exerciseActive: entry.activity?.exerciseActive ?? false,
                inPostExerciseWindow: entry.activity?.inPostExerciseWindow ?? false,
                asleep: entry.activity?.asleep ?? false,
                mealAnnounced: (determination.cob?.double ?? 0) > 0 || announcedByBolus,
                postRescueWindow: recentLow45 < BoostV6.postRescueLow,
                v1WouldDoseU: baseSMB.double,
                now: now
            )
            knobs.apply(to: &inputs)
            // suspended when the newest suspend or resume is a suspend
            inputs.pumpSuspended = pumpHistory.filter { $0.type == .pumpSuspend || $0.type == .pumpResume }
                .max { $0.timestamp < $1.timestamp }?.type == .pumpSuspend
            // as Boost: aggressive early confirm only while 14 days stay under 2 % below 63 and 3.5 % below 70
            if inputs.aggressiveEarlyConfirm {
                inputs.aggressiveEarlyConfirm = await BoostAutoConfigStore.shared.composedFloorAllowed(now: now)
            }
            if dosing {
                // as Boost's active mode: V5 may act only where oref may give an SMB, on a sensor that isn't stuck
                inputs.enableSmbPreChecks = mayBolus
                inputs.sensorQualityOk = !BoostV6.flat(lastHour)
                knobs.applyExtras(
                    to: &inputs,
                    composedFloorAllowed: await BoostAutoConfigStore.shared.composedFloorAllowed(now: now)
                )
            }
            if dosing, nightModeOn { inputs.enableSmbPreChecks = false }
            entry.v5 = await shared.v5(inputs, profilePercent: profilePercent)

            // Stage 7 shadows
            if let four = await shared.fourColumn(
                cgm: bg, delta: status.delta.double, shortAvgDelta: status.shortAvgDelta.double,
                longAvgDelta: status.longAvgDelta.double
            ) {
                adaptive.fourColumnSustained = four.sustained
                adaptive.fourColumnNear = four.near
            }
            // meal times are learned from V5's sessions that start awake and outside the night window
            if entry.v5?.sessionStarted == true, entry.activity.map({ $0.sleep == .awake }) ?? true, !inNightWindow {
                await shared.recordMealSession(at: now)
            }
        }
        if BoostActivity.Settings.isEnabled {
            let daily = await BoostSensors.shared.dailyStepTotals(now: now)
            let today = Calendar.current.startOfDay(for: now)
            let baseline = BoostAdaptive.stepBaseline(daily, today: now)
            func day(_ offset: Int) -> Int? { Calendar.current.date(byAdding: .day, value: -offset, to: today)
                .flatMap { daily[$0] } }
            adaptive.activityLoadPercent = BoostAdaptive.activityLoad(yesterday: day(1), dayBefore: day(2), baseline: baseline)
            if let stepsToday = entry.activity?.stepsToday {
                adaptive.intradayLoadPercent = BoostAdaptive.intradayLoad(
                    stepsToday: stepsToday, baseline: baseline, hour: Calendar.current.component(.hour, from: now)
                )
            }
        }
        entry.adaptive = adaptive
        await BoostAutoConfigStore.shared.checkInsulinNeed(
            now: now,
            profileDailyBasal: BoostAdaptive.dailyBasal((profile.basalprofile ?? []).map { ($0.minutes, $0.rate.double) })
        )

        var determination = determination
        var applied = apply(entry, to: &determination, brake: brakeIsOn, increment: increment, tagging: false)
        // the two stage-7 switches that only take insulin away
        if let units = determination.units, units > 0, units > baseSMB {
            determination.units = baseSMB
            applied.smb = baseSMB
            info(
                .algorithm,
                "Boost: SMB \(units) U → \(baseSMB) U" + (nightModeOn ? " (night mode)" : " (post-rescue rebound scale)")
            )
        }

        // Stage 6: V5's dose in place of oref's (braked) SMB
        if dosing, mayBolus, !nightModeOn, let v5 = applied.v5 {
            let base = determination.units ?? 0
            let gateOpen = applied.activity?.gateOpen ?? !BoostActivity.minuteInWrappedRange(
                Calendar.current.component(.hour, from: now) * 60 + Calendar.current.component(.minute, from: now),
                start: BoostActivity.Settings.stored.nightStartMinute,
                end: BoostActivity.Settings.stored.nightEndMinute
            )
            let asleep = applied.activity?.asleep ?? false
            // Boost closes its gate under a temp target above its normal target (99 mg/dL), unless allowed (off by
            // default); in Trio an override with a high target marks exercise the same way
            let normalTarget: Decimal = 99
            let highTarget = (profile.temptargetSet == true && (determination.current_target ?? 0) > normalTarget)
                || (trioCustomOrefVariables.useOverride && trioCustomOrefVariables.overrideTarget > normalTarget)
            var outcome = BoostV6.dose(BoostV6.Inputs(
                v5Dose: v5.wouldDose,
                state: v5.state,
                orefSMB: base.double,
                recentLow45: recentLow45,
                gateOpen: gateOpen && !highTarget,
                asleep: asleep,
                smbLast60: applied.features["recent_smb_units_60m"] ?? 0,
                cumulativeCap60: knobs.cumulativeCap60,
                maxBolus: maxBolus?.double,
                increment: increment.double,
                exempt: v5.velocityBudgetExempt == true || ((v5.primerBolusU ?? 0) > 0 && v5.primerUseTempBasal != true)
            ))
            let stoodDown = outcome.note.hasSuffix("oref's SMB")

            // confirm tranches: part of the confirm shot now, the rest ten minutes on if the rise continues
            if knobs.tranche, !stoodDown, let bg = applied.features["cgm_mgdl"] {
                if v5.state == .confirmed {
                    outcome.dose = await shared.trancheConfirm(
                        now: now,
                        bg: bg,
                        dose: outcome.dose,
                        fraction: knobs.trancheFraction
                    )
                    outcome.note += ", tranche held"
                } else {
                    let release = await shared.trancheRelease(
                        now: now,
                        bg: bg,
                        threshold: knobs.trancheThreshold,
                        inMeal: v5.state == .committed,
                        hardGateFired: v5.hardGate != nil,
                        postRescue: recentLow45 < BoostV6.postRescueLow,
                        ceiling: BoostV6.Tranche.ceiling(
                            dose: outcome.dose,
                            maxIob: profile.maxIob.double,
                            iob: iob?.iob.double ?? 0,
                            confirmedCap: knobs.confirmedCapU
                        )
                    )
                    outcome.dose += release.units
                    if !release.note.isEmpty { outcome.note += ", \(release.note)" }
                }
                if let maxBolus { outcome.dose = min(outcome.dose, maxBolus.double) }
                outcome.dose = BoostV5.roundDown(outcome.dose, increment.double)
            } else {
                // a hold doesn't outlive a loop on which V6 didn't decide
                await shared.trancheReset()
            }

            // the primer by temp basal: a raise above scheduled basal for 30 minutes, never over a protective temp
            if !stoodDown, let primer = v5.primerBolusU, primer > 0, v5.primerUseTempBasal == true,
               let basal = profile.currentBasal?.double
            {
                let baseRate = determination.rate?.double ?? (currentTemp.duration > 0 ? currentTemp.rate.double : nil)
                let primerRate = basal + primer * 2
                switch BoostV6.primerTemp(baseRate: baseRate, currentBasal: basal, primerRate: primerRate) {
                case .apply:
                    determination.rate = Decimal(primerRate).rounded(scale: 2)
                    determination.duration = max(determination.duration ?? 0, 30)
                    outcome.note += ", primer \(String(format: "%.2f", primerRate)) U/h for 30 min"
                case .skipProtective: outcome.note += ", primer skipped (protective temp)"
                case .subsumed: outcome.note += ", primer in oref's temp"
                }
            }

            let dose = Decimal(outcome.dose).rounded(scale: 3)
            determination.units = dose
            applied.smb = dose
            applied.v6 = outcome.note
            info(
                .algorithm,
                "Boost V6: SMB \(orefSMB) U from oref\(base != orefSMB ? " (\(base) U braked)" : ""), \(dose) U given: \(outcome.note)"
            )
        } else {
            await shared.trancheReset()
        }

        determination.reason = reason(determination.reason, adding: applied.reasonTag)
        await shared.record([applied])
        return determination
    }
}

extension BoostShadow.TrioRun {
    init(
        preferences: Preferences,
        profile: Profile,
        determination: Determination,
        trioCustomOrefVariables: TrioCustomOrefVariables
    ) {
        dynamicISF = !preferences.useNewFormula ? "off" : preferences.sigmoid ? "sigmoid" : "logarithmic"
        adjustmentFactor = (preferences.sigmoid ? preferences.adjustmentFactorSigmoid : preferences.adjustmentFactor).double
        weightedAverage = preferences.useWeightedAverage
        autosensRatio = determination.sensitivityRatio?.double
        isf = determination.isf?.double
        profileISF = profile.sens?.double
        let peak = IobCalculation.lookupPeak(
            curve: profile.curve, useCustomPeakTime: profile.useCustomPeakTime, insulinPeakTime: profile.insulinPeakTime
        ) ?? 75
        let bg = determination.bg?.double ?? 0
        boostISF = profileISF.flatMap { BoostAdaptive.boostISF(profileSens: $0, bg: bg, insulinPeak: peak, tdd: nil) }
        let tdd = BoostAdaptive.TDD(
            sevenDay: trioCustomOrefVariables.average_total_data.double,
            lastDay: trioCustomOrefVariables.currentTDD.double,
            last24h: trioCustomOrefVariables.currentTDD.double
        )
        boostISFTdd = profileISF.flatMap { BoostAdaptive.boostISF(profileSens: $0, bg: bg, insulinPeak: peak, tdd: tdd) }
    }
}

extension TrioCustomOrefVariables {
    /// Boost's adjustment as an override for oref: the percentage scales basal, ISF and carb ratio (as Boost's profile
    /// switch), the target replaces the profile's (a temp target still comes first). Only without the user's override.
    func boosted(_ adjustment: BoostAdaptive.Adjustment) -> TrioCustomOrefVariables {
        var boosted = self
        boosted.useOverride = true
        boosted.overridePercentage = Decimal(adjustment.percent)
        boosted.overrideTarget = adjustment.target.map { Decimal($0) } ?? 0
        boosted.isfAndCr = true
        boosted.isf = true
        boosted.cr = true
        boosted.smbIsOff = false
        boosted.advancedSettings = false
        boosted.unlimited = true
        return boosted
    }
}
