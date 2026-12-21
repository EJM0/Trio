import Foundation

/// Boost's second pass, shared by the phone's loop and the watch's loan loop.
enum BoostSecondPass {
    /// Confirm-tranche state, held across cycles. In memory only, matching the Kotlin singleton: a
    /// restart drops any pending hold, which fails safe, because a withheld remainder that is never
    /// released is insulin not given.
    static let confirmTranche = ConfirmTranche()

    /// The second pass on oref's determination: V5 in shadow, or V5/V6 driving the SMB in active mode. A real cycle
    /// (not a simulation) also stamps Boost's state, so a watch loan hands over the newer state.
    static func apply(
        _ rawDetermination: Determination?,
        glucose: [BloodGlucose],
        currentTemp: TempBasal,
        iob: [IobResult],
        profile: Profile,
        autosens: Autosens?,
        meal: ComputedCarbs?,
        preferences: Preferences,
        hasSufficientTDD: Bool,
        trioCustomOrefVariables: TrioCustomOrefVariables,
        pumpHistory: [PumpHistoryEvent],
        boostV1Context: BoostV1CycleContext,
        simulation: Bool,
        clock: Date,
        microBolusAllowed: Bool = true
    ) -> (determination: Determination?, log: BoostCycleLog.Entry?) {
        var rawDetermination = rawDetermination
        let base = rawDetermination
        var log: BoostCycleLog.Entry?

        // ── Boost V5 second pass (off | shadow | active). Same engine, two wirings:
        // shadow logs what V5 would do; active overrides the SMB (units), exactly as AAPS
        // V5-active overrides Boost-V1's SMB. baseInsulinReq = the stock determination's
        // insulinReq — V5 adds no sensitivity logic of its own. ──
        // Skip the Boost V5 SECOND PASS for what-if simulations (bolus-calculator previews run
        // this repeatedly). The critical reason is state safety: the adapter writes the ML ring
        // buffer, V5 hypothesis state, meal-time history, and lastRunMs — a simulation snapshot
        // would corrupt the next real cycle's lags / state machine. Skipping it also drops the
        // V5 SMB override + night-mode suppression from the preview, which is correct (a what-if
        // shouldn't assume a hypothetical SMB). Note: the FIRST pass (DeterminationGenerator)
        // still applies the user's active Boost model — the activity-scaled ISF and the
        // V6 pre-meal target — so the preview reflects the model they actually run on; it is NOT
        // a pure stock-oref determination for an active user.
        let boostMode = preferences.boostMode
        if !simulation, boostMode != .off { BoostLoanState.touch(clock) }
        if !simulation,
           boostMode != .off,
           var det = rawDetermination,
           let glucoseStatus = try? DeterminationGenerator.getGlucoseStatus(glucoseReadings: glucose)
        {
            // v12 ML features: cumulative SMB volume over the last 60 min and minutes since the
            // last SMB (AAPS recentSmbVolume60Min / timeSinceLastSmbMin — type==SMB, valid; sum
            // amount over 60 min; tSince = min(720, …), default 720 when none).
            let recentSmb60 = boostV1Context.recentSmbVolume60Min
            let timeSinceSmb = boostV1Context.timeSinceLastSmbMin

            // M2 fidelity: in SHADOW the first pass above is stock oref, so the determination
            // fed to the engine (eventualBG / insulinReq / predictions / minGuard) is NOT what
            // ACTIVE would compute under the activity-scaled ISF + the V6 pre-meal target —
            // the logged `wouldSMB` (and its budget / spikeCap) would systematically mis-estimate
            // the active dose. Run a second, Boost-flavoured determination (boostMode forced
            // active) purely as the engine input so shadow predicts active faithfully. The real
            // `det` returned to the pump stays the STOCK determination — shadow never changes
            // dosing. `generate` reads the Boost stores and, as the Active pass does, leaves the meal
            // score and glucose cadence for the sleep detector; on any failure we fall back to the stock det. Active already has a
            // Boost-flavoured det; off never reaches this block.
            var engineDet = det
            if boostMode == .shadow {
                var activePrefs = preferences
                activePrefs.boostMode = .active
                if let boostDet = try? OrefRun.determine(
                    glucose: glucose,
                    currentTemp: currentTemp,
                    iob: iob,
                    profile: profile,
                    autosens: autosens,
                    meal: meal,
                    preferences: activePrefs,
                    hasSufficientTDD: hasSufficientTDD,
                    microBolusAllowed: microBolusAllowed,
                    trioCustomOrefVariables: trioCustomOrefVariables,
                    currentTime: clock,
                    timeZone: TimeZone.current,
                    boostV1Context: boostV1Context
                ) {
                    engineDet = boostDet
                }
            }

            let result = BoostV5Adapter.run(
                determination: engineDet,
                glucoseStatus: glucoseStatus,
                glucose: glucose,
                iobData: iob,
                maxIob: (preferences.maxIOB as NSDecimalNumber).doubleValue,
                // Pump bolus increment (AAPS rounds SMB to the pump step); fall back to 0.05.
                roundSmbTo: preferences.bolusIncrement > 0
                    ? (preferences.bolusIncrement as NSDecimalNumber).doubleValue
                    : 0.05,
                // AAPS gives V6 the same permission V1 had (enable_smb_pre_checks): off with SMBs switched
                // off, in night mode and inside the calibration block, so its dose, floors and primer are
                // zero then. Until 16 December 2026 Trio always passed true and removed the dose at the seam.
                microBolusAllowed: engineDet.boostV1?.smbPermission ?? microBolusAllowed,
                mode: boostMode,
                knobs: BoostV5Adapter.V5Knobs(
                    aggression: (preferences.boostV5Aggression as NSDecimalNumber).doubleValue,
                    hypoCaution: (preferences.boostV5HypoCaution as NSDecimalNumber).doubleValue,
                    sensitivity: (preferences.boostV5Sensitivity as NSDecimalNumber).doubleValue,
                    confirmedCapU: (preferences.boostV5ConfirmedCapU as NSDecimalNumber).doubleValue,
                    committedCapU: (preferences.boostV5CommittedCapU as NSDecimalNumber).doubleValue,
                    fastCarbConfirm: preferences.boostV5FastCarbConfirm,
                    composedFloorActive: preferences.boostV5ComposedFloorActive,
                    aggressiveEarlyConfirm: preferences.boostV5AggressiveEarlyConfirm,
                    velocityBudgetActive: preferences.boostV5VelocityBudgetActive,
                    primerCapU: (preferences.boostV5PrimerCapU as NSDecimalNumber).doubleValue,
                    // The recommended routing is the temp basal unless the user has forced a bolus.
                    // The override is always honoured, and recorded in the reason when it applies.
                    primerUseTempBasal: preferences.boostV5PrimerTbrFallback
                        && !preferences.boostV5PrimerBolusMode,
                    nightStartMinute: BoostV5Adapter.nightWindowMinutes(preferences).start,
                    nightEndMinute: BoostV5Adapter.nightWindowMinutes(preferences).end
                ),
                clock: clock,
                recentSmbUnits60m: recentSmb60,
                timeSinceLastSmbMin: timeSinceSmb,
                manualBolusWithinWindow: BoostV5Adapter.manualBolusWithinWindow(pumpHistory, clock: clock),
                pumpSuspended: BoostV5Adapter.pumpSuspended(pumpHistory, clock: clock),
                profileSwitchKey: BoostV5Adapter.profileSwitchKey(trioCustomOrefVariables),
                v1: engineDet.boostV1
            )
            // The Nightscout record of this cycle (BoostRecord): what decided the dose, set where it is
            // decided. V1's units and reason are taken before V6 or Boost's own tokens change them.
            let v1Units = det.units
            let v1Reason = det.reason
            var recLimit = BoostLimit.none
            var recBrake: String?
            var recLimitU: Double?
            var recRaises: [BoostRaise] = []
            var recDoser = boostMode == .active ? "v1" : "oref"
            var recGateOpen = false
            var recClosedBy: BoostLimit?
            var recLieIn = false
            var recReleasedU: Double?
            var recFromDose = false // the limit came from sizing V6's dose, so a tranche hold can replace it
            det.reason += " " + result.reason
            // Set when the confirm tranche ran inside the override block this cycle. A hold left
            // over on any other cycle is dropped after the override chain (AAPS a33752c9aa, #1).
            var trancheRan = false
            if boostMode == .active {
                // Sleep gate — faithful port of Boost-V6 OpenAPSBoostPlugin.kt:1239: V5 drives the
                // SMB only when a microbolus is allowed AND not SLEEPING. While asleep the override
                // backs off and the base (V1-equivalent) SMB stands, which night mode then suppresses.
                // `asleep` = SleepStateDetector SLEEPING via the activity snapshot (staleness-guarded).
                let asleep = BoostActivityStore.shared.flags(now: clock).asleep
                // Boost-inactive gate (2026-07-02, faithful port of OpenAPSBoostPlugin.kt c94c5c72d6):
                // the V6 override may replace the SMB ONLY when Boost is active this cycle. Boost is
                // active only OUTSIDE the night/sleep period (night window OR HR/step sleep, EXCLUDING
                // night mode's BG/COB/TT gates so a nocturnal high can't re-enable an amplified V6 dose
                // while asleep) and outside a step-based morning lie-in. Otherwise fall back to V1's
                // base oref1 SMB (which respects night mode + its own hypo/minGuard gates) — because
                // `asleep` reflects ONLY the HR sleep-state machine, never the boost-window gate.
                // 2026-10-08 (AAPS 47a815aedf): the gate also closes inside the configured night
                // window whatever the night-mode toggle says, and while the detector reads SLEEPING
                // (held for one hysteresis period after a boundary exit, a33752c9aa #18), and under a
                // high temp target unless allowed. The V1 engine evaluated the same gate this cycle
                // (BoostV1Determination.boostActive); its value is used so the two cannot disagree.
                let v1Gate = det.boostV1.map { ($0.boostActive, $0.sleepInActive, $0.gateClosedBy) }
                    ?? BoostV1Determination.boostActive(
                        profile: profile,
                        preferences: preferences,
                        trioCustomOrefVariables: trioCustomOrefVariables,
                        clock: clock
                    )
                let sleepInActive = v1Gate.1
                let boostActive = v1Gate.0
                // V1 zero-temped for a low this cycle: leave the cycle to it, so no meal-state SMB
                // lands on a suspend (AAPS OpenAPSBoostPlugin, Boost 6.3.0, 10c1c01306).
                let v1LowSuspend = det.reason.contains(BoostV1Engine.lowSuspendTag)
                recGateOpen = boostActive
                recLieIn = sleepInActive
                recClosedBy = v1Gate.2
                let smbPermission = det.boostV1?.smbPermission ?? microBolusAllowed
                if smbPermission, !asleep, boostActive, !v1LowSuspend {
                    recDoser = "v6"
                    // Anti-stacking hard gate — faithful port of OpenAPSBoostPlugin.kt:1262. The
                    // rolling-60-min cumulative-SMB cap bounds dose FREQUENCY (per-shot caps don't);
                    // suppress the V6 SMB this cycle once the last hour's SMB volume reaches it.
                    // recentSmb60 is computed above; 0 disables. Auto-config sets the per-user value.
                    let cumulativeCap = (preferences.boostCumulativeSmbCap60Min as NSDecimalNumber).doubleValue
                    let cumulativeCapReached = cumulativeCap > 0 && recentSmb60 >= cumulativeCap
                    var boostDose = Decimal(result.decision.finalDose)

                    // Non-meal-state cap (2026-07-02, faithful port of OpenAPSBoostPlugin.kt
                    // 5b5026e10b): V6 may only OUT-dose V1 when it holds a meal hypothesis
                    // (CONFIRMED/COMMITTED). In IDLE/OBSERVING/RECOVERING the V5 state caps don't
                    // apply and IDLE's 1.0× multiplier can front a multi-unit correction that
                    // bypasses V1's per-SMB sizing (cohort shadow: ~1,430U cumulative IDLE excess,
                    // worst 3.7U vs V1 0.45U, incl. 2.0U where V1 dosed 0). Capping at V1's
                    // would-dose makes IDLE match its spec ("standard oref dose"); genuine meal
                    // rises still get full V6 dosing via OBSERVING→CONFIRMED.
                    let v1WouldDose = det.units ?? 0
                    // 2026-07-17 velocity-budget exemption (AAPS 3ea7479572): when the active
                    // velocity-budget floor lifted this cycle's dose, treat it as a meal state so the
                    // floored hold can out-dose the base engine on the budget-near-zero high tail,
                    // where the base engine doses about zero. Bounded by construction: the exempt
                    // dose is capped at the committed cap and the remaining IOB headroom, the floor
                    // requires the person to be awake and outside the post-rescue window, and the
                    // cumulative 60-minute, boost-active and sleep gates below all still run.
                    // 2026-07-20 primer, bolus route: the OBSERVING primer is already folded into
                    // the final dose and netted in the engine, so it must be exempt from the
                    // non-meal cap. It has to out-dose the base engine's OBSERVING dose, because
                    // that is the reclaimed early insulin. Its own floors ran in the engine and the
                    // cumulative, sleep and boost-active guards below still apply.
                    let inMealState = result.decision.mealHypothesis == .confirmed
                        || result.decision.mealHypothesis == .committed
                        || result.decision.velocityBudgetExempt
                        || (result.decision.primerBolusU > 0 && !result.decision.primerUseTempBasal)

                    // Post-rescue meal-state cap (2026-07-04, faithful port of AAPS
                    // c306241a35 / OpenAPSBoostPlugin.applyV6OverrideCaps): inside the
                    // post-rescue window (rolling 45-min CGM low < 75 mg/dL — the shared
                    // SafetyGateConstants.postRescueLowThresholdMgdl, same value as AAPS's
                    // V1 tier-guard constant) the meal-state exemption above is SUPPRESSED,
                    // so CONFIRMED/COMMITTED are also capped at the base engine's would-dose.
                    // Incident 2026-07-03 (AAPS): nadir-40 hypo → unannounced rescue carbs →
                    // rebound; V6 CONFIRMED at BG 119 delivered 2.7U while the hypo-restrained
                    // base engine would give 1.05U. DB backtest 2026-07-04: 27% of the insulin
                    // this cap removes sits directly ahead of a second low <70 (vs 14-19% for
                    // every other lever); cost 10% genuine post-hypo meals at 0.15U median
                    // under-delivery. See SafetyGates.applyV6OverrideCaps (unit-tested).
                    let recentLow45 = BoostV5Adapter.recentLowBg45Min(glucose, now: clock)
                    let inPostRescueWindow = recentLow45 < SafetyGateConstants.postRescueLowThresholdMgdl
                    let preCapDose = boostDose
                    let caps = SafetyGates.applyV6OverrideCaps(
                        inMealState: inMealState,
                        inPostRescueWindow: inPostRescueWindow,
                        v5FinalDose: (preCapDose as NSDecimalNumber).doubleValue,
                        orefWouldDose: (v1WouldDose as NSDecimalNumber).doubleValue
                    )
                    // Apply the binding cap in Decimal (min can only reduce) so no Double
                    // round-trip touches the delivered value.
                    if caps.cap != .none { boostDose = min(boostDose, v1WouldDose) }

                    // 2026-08-27 confirm tranche (AAPS dad3f3a63b + 73c5febb8d). The confirm shot is
                    // otherwise the same size whether the excursion reaches 20 mg/dL or 100, and it
                    // carries 61.7% of the insulin delivered in the following ninety minutes. This
                    // gives a fraction now and holds the rest for ten minutes, releasing it only if
                    // a rule on quantities the loop already holds clears the threshold. It can only
                    // ever deliver less than the engine would without it.
                    //
                    // Since 2026-10-08 (AAPS a33752c9aa, audit item 1) the release is held to the
                    // same bounds as the rest of the dose: released only in COMMITTED (a CONFIRMED
                    // cycle replaces the hold), never when a phase-3 hard gate fired or inside the
                    // post-rescue window, and clamped to the maxIOB headroom and the CONFIRMED cap
                    // left after this cycle's dose. It runs only on cycles where V6 drives the SMB,
                    // which in AAPS excludes the rolling cumulative cap; any other cycle drops the
                    // hold (after the override chain), so a hold never outlives a cycle on which
                    // the engine decided against V6.
                    if preferences.boostV5ConfirmTranche, !cumulativeCapReached {
                        trancheRan = true
                        let tranche = Self.confirmTranche
                        tranche.immediateFraction = (preferences.boostV5TrancheFraction as NSDecimalNumber).doubleValue
                        tranche.releaseThreshold = (preferences.boostV5TrancheThreshold as NSDecimalNumber).doubleValue
                        let sized = boostDose
                        var trancheGateNote = ""
                        let nowMs = clock.timeIntervalSince1970 * 1000.0
                        let bgNow = (glucoseStatus.glucose as NSDecimalNumber).doubleValue
                        if result.decision.mealHypothesis == .confirmed {
                            boostDose = Decimal(tranche.onConfirm(
                                nowMs: nowMs, bg: bgNow,
                                sizedDose: (sized as NSDecimalNumber).doubleValue
                            ))
                        } else {
                            let release = tranche.onCycleBounded(
                                nowMs: nowMs, bg: bgNow,
                                bounds: ConfirmTranche.ReleaseBounds(
                                    inMealState: result.decision.mealHypothesis == .committed,
                                    hardGateFired: result.decision.phase3.reductions.hardGateFired != nil,
                                    postRescueWindow: inPostRescueWindow,
                                    // AAPS min(boost_maxIOB, max_iob).
                                    ceilingU: ConfirmTranche.releaseCeiling(
                                        cycleDoseU: (sized as NSDecimalNumber).doubleValue,
                                        maxIobU: det.boostV1?.v6MaxIob ?? (preferences.maxIOB as NSDecimalNumber).doubleValue,
                                        iobU: (iob.first?.iob as NSDecimalNumber?)?.doubleValue ?? 0,
                                        confirmedCapU: (preferences.boostV5ConfirmedCapU as NSDecimalNumber).doubleValue
                                    )
                                )
                            )
                            trancheGateNote = release.note
                            if release.units > 0 { recReleasedU = release.units }
                            boostDose = sized + Decimal(release.units)
                        }
                        // Sized and delivered together, so the withheld amount is priced without
                        // needing a counterfactual.
                        det.reason += " tranche=\(String(format: "%.3f", (sized as NSDecimalNumber).doubleValue))," +
                            "\(String(format: "%.3f", (boostDose as NSDecimalNumber).doubleValue))," +
                            "held=\(String(format: "%.3f", tranche.heldU));"
                        if !trancheGateNote.isEmpty { det.reason += " trancheGate=\(trancheGateNote);" }
                    } else if result.decision.mealHypothesis == .idle {
                        // Drop any hold once the engine has left the meal state entirely, so a
                        // remainder cannot survive a toggle-off and a later session.
                        Self.confirmTranche.reset()
                    }

                    // The composed post-rescue rebound guard (AAPS 0eb4a65b39) scales the V1 tier dose
                    // inside the engine, as in AAPS; the V6 dose is not scaled again here.
                    let nonMealCapped = caps.cap == .nonMeal
                    let postRescueCapped = caps.cap == .postRescue

                    // Honour the user's explicit "no SMB" levers even in active mode: master
                    // SMB-off, the scheduled SMB-off window, and a high temp target with "Allow
                    // SMB with high temp target" off (the exercise/illness back-off). The active
                    // override otherwise bypasses the stock smbIsEnabled gate, so without this a
                    // raised temp target or scheduled off-window would still get a Boost SMB.
                    // Boost still doses detected meals where stock's enableSMB_* would not.
                    // current_target mirrors the first pass's adjustedTargetGlucose. try? → false
                    // (don't suppress) on a calendar error so this can never fail the loop cycle.
                    let smbUserDisabled = (try? DosingEngine.smbHardDisabledByUserLevers(
                        profile: profile,
                        adjustedTargetGlucose: det.current_target ?? 100,
                        trioCustomOrefVariables: trioCustomOrefVariables,
                        clock: clock
                    )) ?? false

                    // No re-clamp to the basal-derived per-SMB limit (maxSMBBasalMinutes /
                    // maxUAMSMBBasalMinutes). AAPS applies that limit only inside its V1 tier engine
                    // and lets the V6 override replace the dose without it; the override is bounded
                    // by the engine's state caps, maxIOB, the cumulative 60-min cap and pump Max
                    // Bolus. Trio clamped here from 2026-06-28 (audit D1) until the 2026-10 soak
                    // showed it held every Boost dose to 0.27-0.40 U against AAPS SMBs up to 3.9 U.

                    // The SMB interval is not checked here. AAPS replaces the SMB unconditionally at
                    // this point and enforces the interval once, in LoopPlugin, on whatever SMB the
                    // determination carries (the check after night mode below). A second check here
                    // that held V6 aside let V1's dose through on loops a few seconds short of the
                    // interval (round 4 soak, 2026-10-22: 1.4 U delivered where V6 sized 0.20 U).
                    if smbUserDisabled {
                        det.units = 0
                        recLimit = .smbOff
                        det.reason += " V6 suppressed (SMB off: temp target / schedule);"
                    } else if cumulativeCapReached {
                        det.units = 0
                        recLimit = .cumulative60m
                        recLimitU = cumulativeCap
                        det
                            .reason +=
                            " V6 suppressed (cumulative SMB cap \(String(format: "%.2f", recentSmb60))U/\(String(format: "%.2f", cumulativeCap))U reached);"
                    } else {
                        det.units = boostDose
                        recFromDose = true
                        if postRescueCapped {
                            recLimit = .postRescue
                        } else if nonMealCapped {
                            recLimit = .nonMealCap
                        } else {
                            (recLimit, recBrake, recLimitU) = BoostRecord.engineLimit(
                                state: result.decision.mealHypothesis,
                                insulinToDeliver: result.decision.insulinToDeliver,
                                reductions: result.decision.phase3.reductions,
                                confirmedCapU: (preferences.boostV5ConfirmedCapU as NSDecimalNumber).doubleValue,
                                committedCapU: (preferences.boostV5CommittedCapU as NSDecimalNumber).doubleValue
                            )
                        }
                        if result.decision.velocityBudgetExempt { recRaises.append(.velocityBudget) }
                        // 2026-07 composed brake-floor breadcrumb (AAPS 730b3dcb2c): when the
                        // toggle is ON, decision.floorWouldAdd carries the uplift the floor
                        // actually APPLIED inside decide(). On a floored cycle the seam caps don't
                        // bind (post-rescue is a floor pre-condition; RECOVERING is v1-bounded
                        // inside the target), so decision.finalDose is the delivered truth. Log
                        // the un-floored → floored dose so a floored cycle is auditable.
                        let floorUplift = preferences.boostV5ComposedFloorActive
                            ? (result.decision.floorWouldAdd ?? 0) : 0
                        if floorUplift > 0 {
                            recRaises.append(.brakeFloor)
                            det.reason += " brake-floor applied: " +
                                "\(String(format: "%.3f", result.decision.finalDose - floorUplift))→" +
                                "\(String(format: "%.3f", result.decision.finalDose)) U;"
                        }
                        if postRescueCapped {
                            det.reason += " V6 post-rescue-capped to V1 base " +
                                "\(String(format: "%.3f", (v1WouldDose as NSDecimalNumber).doubleValue))U (from " +
                                "\(String(format: "%.3f", (preCapDose as NSDecimalNumber).doubleValue))U, " +
                                "45-min low \(String(format: "%.0f", recentLow45)));"
                        } else if nonMealCapped {
                            det.reason += " V6 non-meal-capped to V1 base " +
                                "\(String(format: "%.3f", (v1WouldDose as NSDecimalNumber).doubleValue))U (from " +
                                "\(String(format: "%.3f", (preCapDose as NSDecimalNumber).doubleValue))U, " +
                                "state=\(result.decision.mealHypothesis.rawValue));"
                        }
                    }

                    // 2026-07-20 early-primer delivery. Skipped once the rolling cumulative cap is
                    // reached, matching the Kotlin, which excludes the whole block in that case.
                    // Not under the SMB-off levers either: the high temp target lever is Trio's own and is
                    // not part of the permission the engine was given, so the seam holds the primer back.
                    if !cumulativeCapReached, !smbUserDisabled, result.decision.primerBolusU > 0 {
                        let primerU = result.decision.primerBolusU
                        if result.decision.primerUseTempBasal {
                            // Retractable temp basal: deliver roughly the primer over a short window
                            // as a raise above scheduled basal, additive only. It never fires while
                            // the base engine is suspending or reducing, so a protective low or zero
                            // temp always wins; it never lowers what the base engine planned, and
                            // never shortens its duration. If the meal fades it simply expires.
                            let durationMin: Decimal = 30
                            // The basal V1 was given, override and activity profile applied (AAPS
                            // current_basal), so a neutral V1 temp does not read as protective or raised.
                            // Six places on both sides drops the noise of the Double to Decimal conversion,
                            // so a V1 temp equal to the basal compares equal, as AAPS's doubles do.
                            let currentBasal = det.boostV1.map { Decimal($0.currentBasal).rounded(toPlaces: 6) }
                                ?? profile.currentBasal ?? 0
                            let extraRate = Decimal(primerU) * (60 / durationMin)
                            let primerRate = currentBasal + extraRate
                            // 2026-10-08 (AAPS a33752c9aa, audit item 10): when the base engine
                            // returns no rate it leaves the running temp in place, which can be a
                            // protective zero or low temp. The decision reads that running temp, not
                            // only the returned rate, so the primer cannot replace it.
                            let baseRate = PrimerTempBasal.effectiveBaseTempRate(
                                det.rate, runningRate: currentTemp.rate, runningDurationMin: currentTemp.duration
                            )?.rounded(toPlaces: 6) // V1's rate is a converted Double too
                            let running = det.rate == nil && baseRate != nil ? ",running" : ""
                            let base = (baseRate ?? 0) as NSDecimalNumber
                            switch PrimerTempBasal.action(
                                effectiveBaseRate: baseRate, currentBasal: currentBasal, primerRate: primerRate
                            ) {
                            case .skipProtective:
                                det.reason += " primer=tbr-skipped(base temp " +
                                    "\(String(format: "%.3f", base.doubleValue)) < basal " +
                                    "\(String(format: "%.3f", (currentBasal as NSDecimalNumber).doubleValue))\(running));"
                            case .subsumed:
                                // The base engine already delivers at or above the primer rate, so
                                // the primer adds nothing. Its rate and duration are left alone:
                                // extending a high base temp would over-deliver.
                                det.reason += " primer=tbr-subsumed(base " +
                                    "\(String(format: "%.3f", base.doubleValue)) >= primer " +
                                    "\(String(format: "%.3f", (primerRate as NSDecimalNumber).doubleValue))U/h\(running));"
                            case .apply:
                                det.rate = primerRate
                                det.duration = max(det.duration ?? 0, durationMin)
                                recRaises.append(.primerTemp)
                                det.reason += " primer=tbr,\(String(format: "%.3f", primerU))U→" +
                                    "\(String(format: "%.3f", (primerRate as NSDecimalNumber).doubleValue))U/h" +
                                    "×\(det.duration ?? durationMin)m;"
                            }
                        } else {
                            // Bolus route: already folded into the dose above and exempted from the
                            // non-meal cap. When auto-config recommended the temp basal and the user
                            // has overridden to a bolus, say so: the override is always honoured,
                            // but it must be visible in the data, because it is the difference
                            // between a primer the loop can unwind and one it cannot.
                            let routeOverridden = preferences.boostV5PrimerTbrFallback
                                && preferences.boostV5PrimerBolusMode
                            recRaises.append(.primerBolus)
                            det.reason += " primer=bolus,\(String(format: "%.3f", primerU))U"
                                + (routeOverridden ? ";primerRoute=bolus-USER-OVERRIDE(recommended=tbr)" : "") + ";"
                        }
                    }
                    // Sizing telemetry, emitted whenever the gate opened, including when the state
                    // factors sized the primer to nothing and it rounded away. Without it a reader
                    // cannot tell "the gate never opened" from "the gate opened and correctly sized
                    // to zero", which is the point of the rework.
                    if !result.decision.primerScaleDebug.isEmpty {
                        det.reason += " primerScale[\(result.decision.primerScaleDebug)];"
                    }
                } else if v1LowSuspend {
                    // Named before sleep: a low suspend zeroes the temp, which sleep alone never does (AAPS 6.4.3).
                    recLimit = BoostRecord.lowSuspendLimit(reason: det.reason)
                    det.reason += " V6 override skipped (V1 low suspend);"
                } else if asleep {
                    recLimit = .sleep
                    det.reason += " V6 suppressed (SLEEPING) — base SMB stands;"
                } else if !boostActive {
                    recLimit = recClosedBy ?? .nightWindow
                    det.reason += recClosedBy == .highTt
                        ? " V6 override skipped (Boost inactive: high temp or override target) — base SMB stands;"
                        : sleepInActive
                        ? " V6 override skipped (Boost inactive: morning lie-in) — base SMB stands;"
                        : " V6 override skipped (Boost inactive: night/sleep period) — base SMB stands;"
                } else {
                    recLimit = .smbOff // the only case left: no microbolus allowed (named below)
                }
                // A tranche hold survives only on cycles where V6 drove the SMB with the tranche on.
                // Any other cycle (asleep, Boost inactive, no SMB allowed, the cumulative cap, or the
                // tranche switched off) is the engine deciding against V6's dose, so the hold goes
                // with it rather than being released later on stale evidence. (AAPS a33752c9aa, #1)
                if !trancheRan, Self.confirmTranche.heldU > 0 {
                    det.reason += " trancheGate=dropped:seam-skipped," +
                        "\(String(format: "%.3f", Self.confirmTranche.heldU));"
                    Self.confirmTranche.reset()
                }
                // AAPS night mode compares against the BASE profile target (pre-TT) and
                // disables on an active low temp target clamped to LIMIT_TEMP_TARGET_BG (72–200).
                let baseTarget = (profile.boostBaseTargetMgdl as NSDecimalNumber?)?.doubleValue
                    ?? (det.current_target as NSDecimalNumber?)?.doubleValue ?? 100
                let activeTt: Double? = (profile.temptargetSet ?? false)
                    ? (profile.minBg as NSDecimalNumber?).map { min(200, max(72, $0.doubleValue)) }
                    : nil
                // Night mode removed the SMB permission before V1 ran (BoostV1Determination); the same
                // evaluation is read here so the two cannot disagree. AAPS's record names night mode whenever
                // it took the permission away with the SMB setting on, unless V1 suspended for a low.
                let nightSuppress = det.boostV1?.nightModeSuppressed ?? BoostV5Adapter.nightMode(
                    bg: (glucoseStatus.glucose as NSDecimalNumber).doubleValue,
                    cob: ((meal?.mealCOB ?? 0) as NSDecimalNumber).doubleValue,
                    preferences: preferences,
                    baseProfileTargetMgdl: baseTarget,
                    activeTempTargetMgdl: activeTt,
                    sleepInActive: sleepInActive,
                    clock: clock
                ).suppress
                // With the permission removed AAPS's record names night mode or SMB off ahead of the gate's
                // reason (BoostDoseTrace.v1), a low suspend excepted.
                if !smbPermission, recLimit != .lowSuspend, recLimit != .lgsThreshold {
                    let switchedOff = (try? DosingEngine.smbSwitchedOff(
                        trioCustomOrefVariables: trioCustomOrefVariables, clock: clock
                    )) ?? false
                    recLimit = nightSuppress && !switchedOff ? .nightMode : .smbOff
                }
                if det.boostV1?.calibrationBlocked == true { det.reason += " calibration(SMB blocked 15m);" }
                if nightSuppress {
                    det.units = 0
                    det.reason += " nightMode(SMB suppressed)"
                }
                // Boost's own post-exercise recovery target (AAPS 6.4.0 recoveryTtSmbCap and recoveryTtRateCap):
                // every SMB, V1 tiers and V6 alike, is held to the Standard dose cap times the recovery scale, and
                // the part of a temp basal above the current basal is scaled, which covers Boost's high temp
                // and the primer given as a temp basal.
                if BoostV1Determination.boostRecoveryTtActive(profile: profile, preferences: preferences, clock: clock),
                   let scale = BoostActivityStore.shared.snapshot?.recoveryState?.activeRecoveryScale
                {
                    det.reason += " recTT=1;"
                    let capU = RecoveryTarget.smbCapU(
                        boostBolusU: (preferences.boostBolus as NSDecimalNumber).doubleValue, recoveryScale: scale,
                        bolusIncrement: (profile.bolusIncrement as NSDecimalNumber).doubleValue
                    )
                    if let units = det.units, (units as NSDecimalNumber).doubleValue > capU {
                        det.reason += " recTTcap=\(units)>\(String(format: "%.3f", capU));"
                        recLimit = .recoveryTt
                        recLimitU = capU
                        // capU is already floored to the bolus step; three places keep a 0.025 U step exact.
                        det.units = Decimal(capU).rounded(toPlaces: 3)
                    }
                    // Measured from the basal V1 was given, override and activity profile applied (AAPS current_basal).
                    if let rate = det.rate, let basal = det.boostV1?.currentBasal {
                        let scaled = RecoveryTarget.rate(
                            (rate as NSDecimalNumber).doubleValue, currentBasal: basal, recoveryScale: scale
                        )
                        if abs(scaled - (rate as NSDecimalNumber).doubleValue) > 1E-9 {
                            det.reason += " recTTrate=\(String(format: "%.2f", (rate as NSDecimalNumber).doubleValue))" +
                                ">\(String(format: "%.2f", scaled));"
                            det.rate = Decimal(scaled).rounded(toPlaces: 2)
                            // A capped temp with no SMB is named too (AAPS limit("recovery_tt")).
                            if (det.units ?? 0) <= 0 {
                                recLimit = .recoveryTt
                                recLimitU = nil
                            }
                        }
                    }
                }
                // AAPS LoopPlugin's check for multiple SMBs, applied last as AAPS applies it after the
                // APS returns: withhold any SMB while the newest bolus is younger than the interval
                // (clamped 1...10 min as stock clamps it). The stock path keeps its own check.
                var smbInterval = Decimal(3)
                if !profile.smbInterval.isNaN { smbInterval = min(10, max(1, profile.smbInterval)) }
                if let units = det.units, units > 0,
                   BoostV1Determination.smbFrequencyExceeded(
                       lastBolusTimeMs: iob.first?.lastBolusTime, now: clock, smbIntervalMin: smbInterval
                   )
                {
                    det.units = 0
                    recLimit = .smbInterval
                    det.reason += " SMB \(units)U withheld (still in \(smbInterval) min SMB interval);"
                }
                recLimit = BoostRecord.withTrancheHold(
                    recLimit, fromDose: recFromDose, trancheRan: trancheRan,
                    confirmed: result.decision.mealHypothesis == .confirmed, heldU: Self.confirmTranche.heldU
                )
                // V1's figure is no longer the dose when V6 replaced it; say so where it is stated.
                if recDoser == "v6", let range = det.reason.range(of: "Microbolusing ") {
                    det.reason.replaceSubrange(range, with: "Standard dose ")
                }
            }
            BoostRecordStore.shared.put(
                Self.boostRecord(
                    det: det, v1Units: v1Units, v1Reason: v1Reason, result: result, mode: boostMode,
                    glucoseStatus: glucoseStatus, glucose: glucose, profile: profile, preferences: preferences,
                    trioCustomOrefVariables: trioCustomOrefVariables, recentSmb60: recentSmb60, clock: clock,
                    dose: (recDoser, recLimit, recBrake, recLimitU, recRaises),
                    gate: (recGateOpen, recClosedBy, recLieIn),
                    heldU: Self.confirmTranche.heldU,
                    releasedU: recReleasedU,
                    announced: BoostV5Adapter.manualBolusWithinWindow(pumpHistory, clock: clock) || (meal?.mealCOB ?? 0) > 0
                ),
                deliverAt: det.deliverAt ?? clock,
                suspend: BoostRecord.suspendLevels(reason: det.reason)
            )
            if let base {
                let activity = BoostActivityStore.shared.snapshot
                let ml = engineDet.boostV1
                log = BoostCycleLog.Entry(
                    t: clock,
                    device: "",
                    mode: boostMode.rawValue,
                    bg: BoostCycleLog.double(glucoseStatus.glucose) ?? 0,
                    delta: BoostCycleLog.double(glucoseStatus.delta) ?? 0,
                    iob: BoostCycleLog.double(iob.first?.iob) ?? 0,
                    cob: BoostCycleLog.double(det.cob),
                    eventualBG: det.eventualBG.map(Double.init),
                    target: BoostCycleLog.double(det.current_target),
                    baseSMB: BoostCycleLog.double(base.units) ?? 0,
                    baseRate: BoostCycleLog.double(base.rate),
                    smb: BoostCycleLog.double(det.units) ?? 0,
                    rate: BoostCycleLog.double(det.rate),
                    v5Dose: result.decision.finalDose,
                    v5State: result.decision.mealHypothesis.rawValue,
                    v5Score: result.decision.score,
                    hardGate: result.decision.phase3.reductions.hardGateFired,
                    gate: boostMode == .active ? (recGateOpen ? "open" : recClosedBy?.rawValue ?? "closed") : nil,
                    hypoRisk: ml?.mlHypoRisk,
                    mealLikely: ml?.mlMealLikely,
                    asleep: activity?.asleep,
                    sleepState: activity?.sleepState.map { "\($0.state)" },
                    exercise: activity?.exerciseState,
                    exerciseName: activity?.customName,
                    activityProfilePercent: activity?.profilePercent,
                    activityTarget: activity?.targetBgMgdl,
                    postExercise: activity?.inPostExerciseWindow,
                    preWorkout: ml?.preWorkout == true ? true : nil,
                    heartRate: activity?.latestHeartRate,
                    steps30: activity?.steps30min,
                    stepSource: activity?.stepSource,
                    hrSource: activity?.hrSource,
                    boost: String(det.reason.dropFirst(base.reason.count)).trimmingCharacters(in: .whitespaces)
                )
            }
            rawDetermination = det
        }

        return (rawDetermination, log)
    }
}
