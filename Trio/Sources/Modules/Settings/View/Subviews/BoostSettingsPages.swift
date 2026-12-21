import SwiftUI

/// What Boost does before and at the start of a meal.
struct BoostMealsPage: View {
    @ObservedObject var state: Settings.StateModel

    var body: some View {
        BoostPageForm(title: "Meals") {
            Section(header: Text("Pre-Meal Target")) {
                BoostToggleRow(
                    title: "Lower target before meals", info: BoostSettingInfo.preMeal, isOn: $state.boostV6PreMealEnabled
                )
                if state.boostV6PreMealEnabled {
                    BoostValueRow(
                        title: "Pre-meal target", info: BoostSettingInfo.preMealTarget,
                        value: $state.boostV6PreMealTargetMgdl, setting: BoostPicker.preMealTarget, units: state.units
                    )
                    BoostValueRow(
                        title: "Start before meal", info: BoostSettingInfo.preMealLead,
                        value: $state.boostV6PreMealLeadMin, setting: BoostPicker.preMealLead
                    )
                }
                VStack(alignment: .leading, spacing: 4) {
                    LabeledContent("Usual meals", value: usualMeals).monospacedDigit()
                    BoostInfoText(BoostSettingInfo.usualMeals)
                }
                .boostSearchTarget("Usual meals", true)
            }

            Section(header: Text("Meal Detection")) {
                BoostToggleRow(
                    title: "Fast-carb confirm", info: BoostSettingInfo.fastCarbConfirm,
                    isOn: $state.boostV5FastCarbConfirm, badge: .autoConfig
                )
                BoostToggleRow(
                    title: "Confirm sooner", info: BoostSettingInfo.aggressiveEarlyConfirm,
                    isOn: $state.boostV5AggressiveEarlyConfirm, badge: .autoConfig
                )
            }

            Section(header: Text("Early Primer")) {
                BoostValueRow(
                    title: "Early primer ceiling", info: BoostSettingInfo.primerCap,
                    value: $state.boostV5PrimerCapU, setting: BoostPicker.primerCap, badge: .autoConfig
                )
                if state.boostV5PrimerCapU > 0 {
                    BoostChoiceRow(
                        title: "Primer delivery", info: BoostSettingInfo.primerBolusMode,
                        isOn: $state.boostV5PrimerBolusMode, off: "Automatic", on: "Always bolus"
                    )
                }
            }
        }
    }

    /// As the loop reads them: without sessions inside the night window.
    private var usualMeals: String {
        let offsetMs = Double(TimeZone.current.secondsFromGMT()) * 1000
        let history = MealTimeLearner.withoutNightEvents(
            BoostMealTimeStore.shared.history,
            nightStartMin: BoostClock.minutes(state.boostNightModeStartHour),
            nightEndMin: BoostClock.minutes(state.boostNightModeEndHour),
            localOffsetMs: offsetMs
        )
        let meals = MealTimeLearner.modes(history, localOffsetMs: offsetMs).map(\.centreMin).sorted()
        return meals.isEmpty ? String(localized: "None yet") : meals.map(BoostClock.text).joined(separator: " · ")
    }
}

/// What Boost does before, during and after exercise.
struct BoostExercisePage: View {
    @ObservedObject var state: Settings.StateModel

    var body: some View {
        BoostPageForm(title: "Exercise") {
            Section {
                NavigationLink(destination: BoostActivityStatesView(state: state)) {
                    Label {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Activity States")
                            Text("What each state does, and your own ones").font(.caption).foregroundStyle(.secondary)
                        }
                    } icon: { Image(systemName: "figure.walk") }
                }
                .boostSearchTarget("Activity States", true)
            }

            Section(header: Text("Pre-Workout Target")) {
                BoostToggleRow(
                    title: "Raise target before workouts", info: BoostSettingInfo.preWorkout,
                    isOn: $state.boostPreWorkoutEnabled
                )
                if state.boostPreWorkoutEnabled {
                    if !state.boostHrIntegrationEnabled, !state.boostCustomActivities.contains(where: \.isExercise) {
                        Text(
                            "No workouts can be learned: turn on HR integration under Steps & Heart Rate, or add a state of your own that counts as exercise."
                        )
                        .font(.footnote).foregroundStyle(.orange)
                    }
                    BoostValueRow(
                        title: "Pre-workout target", info: BoostSettingInfo.preWorkoutTarget,
                        value: $state.boostPreWorkoutTarget, setting: BoostPicker.preWorkoutTarget, units: state.units
                    )
                    BoostValueRow(
                        title: "Start before workout", info: BoostSettingInfo.preWorkoutLead,
                        value: $state.boostPreWorkoutLeadMin, setting: BoostPicker.preWorkoutLead
                    )
                    BoostValueRow(
                        title: "Stop after",
                        info: state.boostPreWorkoutMaxMin < state.boostPreWorkoutLeadMin
                            ? BoostSettingInfo.preWorkoutMaxTooShort : BoostSettingInfo.preWorkoutMax,
                        value: $state.boostPreWorkoutMaxMin, setting: BoostPicker.preWorkoutMax
                    )
                }
                BoostWorkoutWeek(leadMin: state.boostPreWorkoutEnabled ? state.boostPreWorkoutLeadMin : nil)
                    .boostSearchTarget("Usual workouts", true)
            }

            Section(header: Text("After Exercise")) {
                BoostToggleRow(
                    title: "Recover after exercise", info: BoostSettingInfo.postExercise,
                    isOn: $state.boostPostExerciseEnabled
                )
                if state.boostPostExerciseEnabled {
                    BoostValueRow(
                        title: "Recovery window", info: BoostSettingInfo.postExerciseHours,
                        value: $state.boostPostExerciseHours, setting: BoostPicker.recoveryHours
                    )
                    BoostValueRow(
                        title: "Recovery target", info: BoostSettingInfo.postExerciseTarget,
                        value: $state.boostPostExerciseTarget, setting: BoostPicker.recoveryTarget, units: state.units
                    )
                    BoostValueRow(
                        title: "SMB scale", info: BoostSettingInfo.postExerciseScale,
                        value: $state.boostPostExerciseScale, setting: BoostPicker.recoveryScale
                    )
                    BoostValueRow(
                        title: "Minimum duration", info: BoostSettingInfo.postExerciseMinDuration,
                        value: $state.boostPostExerciseMinDuration, setting: BoostPicker.recoveryMinDuration
                    )
                }
            }
        }
    }
}

/// The usual workouts on one row; opened, each weekday's with when the target before it would start, or how far
/// learning it has come.
private struct BoostWorkoutWeek: View {
    /// Nil while the target before workouts is off.
    let leadMin: Decimal?

    var body: some View {
        let calendar = Calendar.current
        let habits = BoostWorkoutTimes.habits
        let seen = BoostWorkoutTimes.starts.map {
            calendar.component(.weekday, from: Date(timeIntervalSince1970: $0 / 1000))
        }
        let week = (0 ..< 7).map { (calendar.firstWeekday - 1 + $0) % 7 + 1 }.map { weekday in
            (weekday: weekday, usual: habits.filter { $0.weekday == weekday }.sorted { $0.minute < $1.minute })
        }
        let summary: [String] = week.flatMap { day in
            day.usual.map { "\(calendar.shortWeekdaySymbols[day.weekday - 1]) \(BoostClock.text($0.minute))" }
        }
        DisclosureGroup {
            ForEach(week, id: \.weekday) { day in
                HStack(alignment: .firstTextBaseline) {
                    Text(calendar.weekdaySymbols[day.weekday - 1])
                    Spacer()
                    VStack(alignment: .trailing, spacing: 2) {
                        if day.usual.isEmpty {
                            Text(progress(seen.filter { $0 == day.weekday }.count)).foregroundStyle(.secondary)
                        }
                        ForEach(day.usual, id: \.minute) { habit in
                            Text("Workout \(BoostClock.text(habit.minute))")
                            if let leadMin {
                                Text("Target raised from \(BoostClock.text(habit.minute - Int(leadMin.nearestDouble)))")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                    .monospacedDigit()
                }
            }
            BoostInfoText(BoostSettingInfo.usualWorkouts)
        } label: {
            LabeledContent("Usual workouts") {
                Text(summary.isEmpty ? String(localized: "None yet") : summary.joined(separator: " · ")).monospacedDigit()
            }
        }
    }

    private func progress(_ count: Int) -> String {
        if count == 0 { return String(localized: "None") }
        return count < WorkoutTimeLearner.minDays
            ? String(localized: "Learning, \(count) of \(WorkoutTimeLearner.minDays)")
            : String(localized: "No usual time")
    }
}

/// When Boost pauses for the night, the limit near target then, and the lie-in. The window, the pause and the lie-in
/// work whether or not that limit is on.
struct BoostNightPage: View {
    @ObservedObject var state: Settings.StateModel

    var body: some View {
        BoostPageForm(title: "Night & Sleep") {
            Section(header: Text("Night Window"), footer: Text(healthFooter)) {
                BoostNightWindowRow(start: $state.boostNightModeStartHour, end: $state.boostNightModeEndHour)
                BoostToggleRow(
                    title: "Learn sleep times from Health", info: BoostSettingInfo.healthNightWindow,
                    isOn: $state.boostHealthNightWindow
                )
            }

            Section(
                header: Text("Boost at Night"), footer: Text("Trio's standard SMBs continue while Boost is paused.")
            ) {
                BoostChoiceRow(
                    title: "Pause Boost", info: BoostSettingInfo.offOnlyWhenAsleep, isOn: $state.boostOffOnlyWhenAsleep,
                    off: "In the night window", on: "Only when asleep"
                )
            }

            Section(header: Text("Night Mode")) {
                BoostToggleRow(
                    title: "No SMBs near target", info: BoostSettingInfo.nightModeEnabled, isOn: $state.boostNightModeEnabled
                )
                if state.boostNightModeEnabled {
                    BoostValueRow(
                        title: "Below target plus", info: BoostSettingInfo.nightModeBgOffset,
                        value: $state.boostNightModeBgOffset, setting: BoostPicker.nightOffset, units: state.units
                    )
                    BoostToggleRow(
                        title: "Allow with carbs on board", info: BoostSettingInfo.disableWithCob,
                        isOn: $state.boostNightModeDisableWithCob
                    )
                    BoostToggleRow(
                        title: "Allow with a low temp target", info: BoostSettingInfo.disableWithLowTt,
                        isOn: $state.boostNightModeDisableWithLowTt
                    )
                    BoostToggleRow(
                        title: "Follow sleep detection", info: BoostSettingInfo.autoBySleep,
                        isOn: $state.boostNightModeAutoBySleep
                    )
                }
            }

            Section(header: Text("Sleep Detection")) {
                BoostValueRow(
                    title: "Winding down before the night", info: BoostSettingInfo.preSleepLead,
                    value: $state.boostPreSleepLeadMin, setting: BoostPicker.preSleepLead
                )
                BoostValueRow(
                    title: "Asleep after", info: BoostSettingInfo.sleepHysteresis,
                    value: $state.boostSleepHysteresisMin, setting: BoostPicker.sleepConfirm
                )
                BoostValueRow(
                    title: "Awake after", info: BoostSettingInfo.wakeHysteresis,
                    value: $state.boostWakeHrHysteresisMin, setting: BoostPicker.wakeConfirm
                )
            }

            Section(header: Text("Lie-In")) {
                BoostValueRow(
                    title: "Lie-in up to", info: BoostSettingInfo.sleepInHours,
                    value: $state.boostSleepInHours, setting: BoostPicker.lieInHours
                )
                if state.boostHealthStepThresholds {
                    BoostFixedRow(
                        title: "Lie-in ends at", value: String(localized: "\(state.boostSleepInSteps.formatted()) steps"),
                        badge: .health
                    )
                } else {
                    BoostValueRow(
                        title: "Lie-in ends at", info: BoostSettingInfo.sleepInSteps,
                        value: $state.boostSleepInSteps, setting: BoostPicker.lieInSteps
                    )
                }
            }
        }
    }

    private var healthFooter: String {
        guard state.boostHealthNightWindow else { return "" }
        guard let night = BoostNightWindow.last, night.source.hasPrefix("Health") else {
            return String(localized: "Health has too few nights yet, so sleep detection uses the hours above.")
        }
        return String(
            localized: "Sleep detection expects \(BoostClock.text(night.startMinute))–\(BoostClock.text(night.endMinute)), from \(night.source)."
        )
    }
}

/// The limits on Boost's doses, and the targets that pause it.
struct BoostDoseLimitsPage: View {
    @ObservedObject var state: Settings.StateModel

    var body: some View {
        BoostPageForm(title: "Dose Limits") {
            Section {
                BoostValueRow(
                    title: "Boost max IOB", info: BoostSettingInfo.boostMaxIob,
                    value: $state.boostMaxIOB, setting: BoostPicker.maxIob
                )
                BoostValueRow(
                    title: "Meal dose cap, confirmed", info: BoostSettingInfo.confirmedCap,
                    value: $state.boostV5ConfirmedCapU, setting: BoostPicker.confirmedCap, badge: .autoConfig,
                    onUserEdit: state.markBoostV5ConfirmedCapUserSet
                )
                BoostValueRow(
                    title: "Meal dose cap, committed", info: BoostSettingInfo.committedCap,
                    value: $state.boostV5CommittedCapU, setting: BoostPicker.committedCap, badge: .autoConfig,
                    onUserEdit: state.markBoostV5CommittedCapUserSet
                )
                BoostValueRow(
                    title: "Hourly SMB cap", info: BoostSettingInfo.cumulativeCap,
                    value: $state.boostCumulativeSmbCap60Min, setting: BoostPicker.hourlyCap, badge: .autoConfig,
                    onUserEdit: state.markBoostCumulativeSmbCap60MinUserSet
                )
                BoostValueRow(
                    title: "Standard dose cap", info: BoostSettingInfo.boostBolus,
                    value: $state.boostBolus, setting: BoostPicker.bolusCap, badge: .autoConfig
                )
            }

            Section(header: Text("High Targets")) {
                BoostToggleRow(
                    title: "Keep Boost on with high targets", info: BoostSettingInfo.allowWithHighTt,
                    isOn: $state.boostAllowWithHighTt
                )
                if !state.boostAllowWithHighTt {
                    BoostValueRow(
                        title: "High target starts above", info: BoostSettingInfo.normalTarget,
                        value: $state.boostDynIsfNormalTarget, setting: BoostPicker.highTarget, units: state.units
                    )
                }
            }
        }
    }
}

/// When steps and heart rate count as activity. From Apple Health the values are shown, set by hand they are edited.
struct BoostStepsAndHeartRatePage: View {
    @ObservedObject var state: Settings.StateModel

    var body: some View {
        BoostPageForm(title: "Steps & Heart Rate") {
            Section(header: Text("Steps"), footer: Text(stepsFooter)) {
                BoostChoiceRow(
                    title: "Step thresholds", info: BoostSettingInfo.healthSteps, isOn: $state.boostHealthStepThresholds,
                    off: "Set by hand", on: "From Apple Health"
                )
                if state.boostHealthStepThresholds {
                    fixedSteps("Active in 5 min", state.boostActivitySteps5)
                    fixedSteps("Active in 15 min", state.boostActivitySteps15)
                    fixedSteps("Active in 30 min", state.boostActivitySteps30)
                    fixedSteps("Active in 60 min", state.boostActivitySteps60)
                    fixedSteps("Inactive in 60 min", state.boostInactivitySteps)
                } else {
                    BoostValueRow(
                        title: "Active in 5 min", info: BoostSettingInfo.activitySteps(5, 420),
                        value: $state.boostActivitySteps5, setting: BoostPicker.steps5
                    )
                    BoostValueRow(
                        title: "Active in 15 min", info: BoostSettingInfo.activitySteps(15, 800),
                        value: $state.boostActivitySteps15, setting: BoostPicker.steps15
                    )
                    BoostValueRow(
                        title: "Active in 30 min", info: BoostSettingInfo.activitySteps(30, 1200),
                        value: $state.boostActivitySteps30, setting: BoostPicker.steps30
                    )
                    BoostValueRow(
                        title: "Active in 60 min", info: BoostSettingInfo.activitySteps(60, 1800),
                        value: $state.boostActivitySteps60, setting: BoostPicker.steps60
                    )
                    BoostValueRow(
                        title: "Inactive in 60 min", info: BoostSettingInfo.inactivitySteps,
                        value: $state.boostInactivitySteps, setting: BoostPicker.inactiveSteps
                    )
                }
            }

            Section(header: Text("Heart Rate"), footer: Text(heartRateFooter)) {
                BoostChoiceRow(
                    title: "Heart-rate values", info: BoostSettingInfo.healthHeartRate, isOn: $state.boostHealthHeartRate,
                    off: "Set by hand", on: "From Apple Health"
                )
                if state.boostHealthHeartRate {
                    fixedHeartRate("Resting heart rate", state.boostHrRestingBpm)
                } else {
                    BoostValueRow(
                        title: "Resting heart rate", info: BoostSettingInfo.hrResting,
                        value: $state.boostHrRestingBpm, setting: BoostPicker.restingHr
                    )
                }
                BoostToggleRow(
                    title: "Learned resting heart rate", info: BoostSettingInfo.learnedRestingHr,
                    isOn: $state.boostLearnedRestingHr
                )
                if state.boostLearnedRestingHr {
                    let learned = SleepHistoryTracker.aggregate(BoostSleepHistoryStore.load(), localOffsetMs: 0)
                    learnedHeartRate(
                        "Awake, for the exercise zones", learned.daytimeHrBpm, nights: learned.daytimeHrSampleCount
                    )
                    learnedHeartRate(
                        "Asleep, for the sleep detection", learned.restingHrBpm, nights: learned.restingHrSampleCount
                    )
                }
                BoostToggleRow(
                    title: "HR integration", info: BoostSettingInfo.hrIntegration, isOn: $state.boostHrIntegrationEnabled
                )
                if state.boostHrIntegrationEnabled {
                    BoostValueRow(
                        title: "Average heart rate over", info: BoostSettingInfo.hrWindow,
                        value: $state.boostHrWindowMinutes, setting: BoostPicker.hrWindow
                    )
                    if state.boostHealthHeartRate {
                        fixedHeartRate("Maximum heart rate", state.boostHrMaxBpm)
                    } else {
                        BoostValueRow(
                            title: "Maximum heart rate", info: BoostSettingInfo.hrMax,
                            value: $state.boostHrMaxBpm, setting: BoostPicker.maxHr
                        )
                    }
                    BoostToggleRow(
                        title: "Stress detection", info: BoostSettingInfo.hrStress, isOn: $state.boostHrStressDetection
                    )
                }
            }
        }
    }

    private func fixedSteps(_ title: LocalizedStringResource, _ steps: Decimal) -> some View {
        BoostFixedRow(title: title, value: String(localized: "\(steps.formatted()) steps"), badge: .health)
    }

    private func fixedHeartRate(_ title: LocalizedStringResource, _ bpm: Decimal) -> some View {
        BoostFixedRow(title: title, value: String(localized: "\(bpm.formatted()) bpm"), badge: .health)
    }

    /// The learned value once it is in use, else how many of the nights it needs are recorded.
    private func learnedHeartRate(_ title: LocalizedStringResource, _ bpm: Int?, nights: Int) -> some View {
        BoostFixedRow(
            title: title,
            value: bpm.map { String(localized: "\($0) bpm, \(nights) nights") }
                ?? String(localized: "\(nights) of \(SleepHistoryTracker.minSessionsForLearned) nights")
        )
    }

    private var stepsFooter: String {
        guard state.boostHealthStepThresholds else { return "" }
        guard let last = BoostStepCalibration.last else {
            return String(localized: "Steps: calibrated the next time the iPhone is unlocked.")
        }
        return last.days >= BoostStepCalibration.minDays
            ? String(
                localized: "Steps calibrated \(last.at.formatted(date: .abbreviated, time: .shortened)) from \(last.days) days; a change that adds insulin waits while you have too many lows."
            )
            : String(
                localized: "Steps: fewer than \(BoostStepCalibration.minDays) days in Health yet, so the values stay as they are."
            )
    }

    private var heartRateFooter: String {
        guard state.boostHealthHeartRate else { return "" }
        guard let last = BoostStepCalibration.lastHeartRate else {
            return String(localized: "Heart rate: calibrated the next time the iPhone is unlocked.")
        }
        return last.days >= BoostStepCalibration.minDays
            ? String(
                localized: "Heart rate calibrated \(last.at.formatted(date: .abbreviated, time: .shortened)) from \(last.days) days: resting \(Int(last.values.resting)), max \(Int(last.values.max))."
            )
            : String(
                localized: "Heart rate: fewer than \(BoostStepCalibration.minDays) days in Health yet, so the values stay as they are."
            )
    }
}

/// How Boost's base engine sizes a dose, its brakes and the split meal dose: rarely changed.
struct BoostExpertPage: View {
    @ObservedObject var state: Settings.StateModel

    var body: some View {
        BoostPageForm(title: "Expert") {
            Section {
                BoostSliderRow(
                    title: "Sensitivity", info: BoostSettingInfo.sensitivity,
                    value: $state.boostV5Sensitivity, range: 0.8 ... 1.2, defaultValue: 1,
                    low: "Less insulin", high: "More insulin"
                )
            }

            Section(header: Text("Base Engine")) {
                BoostValueRow(
                    title: "Insulin required", info: BoostSettingInfo.boostInsulinReqPct,
                    value: $state.boostInsulinReqPct, setting: BoostPicker.insulinReqPct
                )
                BoostValueRow(
                    title: "Standard dose scale", info: BoostSettingInfo.boostScale,
                    value: $state.boostScale, setting: BoostPicker.boostScale
                )
            }

            Section(header: Text("Brakes")) {
                BoostToggleRow(
                    title: "Brake floor", info: BoostSettingInfo.composedFloor, isOn: $state.boostV5ComposedFloorActive
                )
                BoostToggleRow(
                    title: "High-glucose hold", info: BoostSettingInfo.velocityBudget,
                    isOn: $state.boostV5VelocityBudgetActive, badge: .autoConfig
                )
            }

            Section(header: Text("Split Meal Dose")) {
                BoostToggleRow(
                    title: "Split meal dose", info: BoostSettingInfo.confirmTranche, isOn: $state.boostV5ConfirmTranche
                )
                if state.boostV5ConfirmTranche {
                    BoostValueRow(
                        title: "First part", info: BoostSettingInfo.trancheFraction,
                        value: $state.boostV5TrancheFraction, setting: BoostPicker.trancheFraction
                    )
                    BoostValueRow(
                        title: "Release above", info: BoostSettingInfo.trancheThreshold,
                        value: $state.boostV5TrancheThreshold, setting: BoostPicker.trancheThreshold, badge: .autoConfig
                    )
                }
            }
        }
    }
}
