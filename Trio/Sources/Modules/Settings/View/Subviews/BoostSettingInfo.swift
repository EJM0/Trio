import Foundation

/// The description under each Boost setting, in one place: two lines show, so the first sentence says what it does.
/// Based on the AAPS Boost 6.4 preference summaries (core/keys strings.xml, `pref_summary_boost_*`), with Trio's names
/// and sources, so an upstream change can be carried over setting by setting.
enum BoostSettingInfo {
    // MARK: Boost

    static let aggression: LocalizedStringResource =
        "Scales the catch-up dose when a meal is confirmed. Lower is gentler, higher gives more. Range 0.7 to 1.6."
    static let hypoCaution: LocalizedStringResource =
        "How strongly Boost holds back when it expects a low. Raise it towards 2.0 for hypo unawareness or after a recent severe low. Range 1.0 to 2.0."

    // MARK: Meals

    static let preMeal: LocalizedStringResource =
        "Experimental: learns your usual meal times from the meals Boost detects and lowers the target shortly before them, so insulin is working when the carbs arrive. Exercise, the recovery after it, the night and a temp or override target of yours go first. Boost Active only."
    static let preMealTarget: LocalizedStringResource =
        "The target before a usual meal. Lower gives more insulin in advance. Default: 72 mg/dL (4.0 mmol/L)."
    static let preMealLead: LocalizedStringResource =
        "How long before a usual meal the lower target begins. It ends 45 minutes before the meal. Default: 60 minutes."
    static let usualMeals: LocalizedStringResource =
        "Learned from the meals Boost detected outside the night in the last 60 days. A time needs at least 6 meals on 4 days."
    static let fastCarbConfirm: LocalizedStringResource =
        "Confirms a meal in one loop when glucose rises fast and keeps speeding up, so fast carbs are covered about 15 minutes earlier. Only while you are awake and not exercising. Off, Boost watches first, then confirms."
    static let aggressiveEarlyConfirm: LocalizedStringResource =
        "Confirms a meal one loop sooner when its signal is strong twice in a row. The dose is the same, only earlier. It sometimes doses for a rise that would have faded, so auto-config turns it on only if you rarely go low. Default: off."
    static let primerCap: LocalizedStringResource =
        "The most insulin Boost gives early, while it is still watching a rise. 0 turns it off. Anything above this that a fast rise adds is taken off the confirmed meal dose. Auto-config works out a value for you."
    static let primerBolusMode: LocalizedStringResource =
        "Automatic: auto-config chooses a temp basal, which can be withdrawn if the rise fades, if you go low more often, and otherwise a bolus. Always bolus: never a temp basal. Default: automatic."

    // MARK: Exercise

    static let preWorkout: LocalizedStringResource =
        "Raises the target before your usual workouts. Starts only while glucose is under it and the carbs and insulin on board would not take you there. A meal you enter suspends it while that meal and its insulin reach the target; a snack that does not leaves it on. A temp or override target you set stands. Boost Active only."
    static let preWorkoutTarget: LocalizedStringResource =
        "Where you want to be when the workout starts. Default: 140 mg/dL (7.8 mmol/L)."
    static let preWorkoutLead: LocalizedStringResource =
        "The earliest time before your usual workout that the target may be raised. With 90 and a workout at 18:00, from 16:30. Default: 90."
    static let preWorkoutMax: LocalizedStringResource =
        "The longest the target stays raised, counted from when it began. With 120 and a start at 16:30, until 18:30. It always ends 30 minutes after the usual workout time. Default: 120."
    static let preWorkoutMaxTooShort: LocalizedStringResource =
        "Shorter than the start time above: your normal target can be back before the workout begins, and Boost may then give insulin. Set it at least as long."
    static let usualWorkouts: LocalizedStringResource =
        "Learned from the last 60 days, updated twice a day. A day needs 3 workouts at a similar time, the last within 3 weeks. Only workouts with vigorous exercise or an own state that counts as exercise are used."
    static let postExercise: LocalizedStringResource =
        "Lowers Boost's doses and raises the target for a while after exercise, against delayed lows. It sets a temp target unless you have a temp target or override running. Boost stays on under it, with every SMB held to the Standard dose cap times the SMB scale. Boost Active only."
    static let postExerciseHours: LocalizedStringResource =
        "How long the recovery lasts after exercise ends. Evidence supports 1 to 4 hours; 2 hours cover the time of highest risk (Riddell et al.). Default: 2 hours."
    static let postExerciseTarget: LocalizedStringResource =
        "The temp target Boost sets for the recovery, 10 mg/dL higher after strength training. Default: 144 mg/dL (8.0 mmol/L)."
    static let postExerciseScale: LocalizedStringResource =
        "How much of the Standard dose cap and Standard dose scale is left during the recovery. Default: half."
    static let postExerciseMinDuration: LocalizedStringResource =
        "Shorter exercise starts no recovery, so a brief burst of activity does not. Default: 10 minutes."

    // MARK: Night and sleep

    static let nightWindow: LocalizedStringResource =
        "Your night, in the iPhone's time zone. Boost pauses in it, and the limit near target below applies in it. Default: 22:00 to 07:00."
    static let healthNightWindow: LocalizedStringResource =
        "Times the sleep detection and the lie-in by the sleep Health recorded, up to 90 minutes away from the hours above. When Boost pauses for the night window itself stays at the hours above."
    static let offOnlyWhenAsleep: LocalizedStringResource =
        "In the night window: Boost is off for all of it, and outside it while you are read as asleep. Only when asleep: the window just tells the sleep detection when to look, from 90 minutes before its start. You are read as asleep with a heart rate near resting, or none for 30 minutes, and under 50 steps in 15 minutes, once that holds for 10 minutes. Sitting still over a late meal can count as sleep. Default: in the night window."
    static let nightModeEnabled: LocalizedStringResource =
        "Stops all SMBs at night while glucose is near or below the target, Trio's own too. Boost Active only."
    static let nightModeBgOffset: LocalizedStringResource =
        "SMBs stop below your target plus this. The target itself does not change. Default: 27 mg/dL (1.5 mmol/L)."
    static let disableWithCob: LocalizedStringResource =
        "SMBs go on at night while there are carbs on board."
    static let disableWithLowTt: LocalizedStringResource =
        "SMBs go on at night while a temp target below your normal target runs."
    static let autoBySleep: LocalizedStringResource =
        "Applies the limit near target while you sleep too, not only in the night window. It begins with the winding down before the window and lasts past its end while you are still asleep. Waking takes a higher heart rate and steps. Needs a heart-rate source such as a watch."
    static let preSleepLead: LocalizedStringResource =
        "How long before the night window sleep detection may start. With \"Follow sleep detection\" the limit near target applies from then. Default: 60 min."
    static let sleepHysteresis: LocalizedStringResource =
        "How long heart rate and steps must look like sleep before it counts as sleep. Default: 10 min."
    static let wakeHysteresis: LocalizedStringResource =
        "How long a raised heart rate and steps must last before it counts as waking. Default: 5 min."
    static let sleepInHours: LocalizedStringResource =
        "How long after the night window Boost stays paused while you are still in bed. With an end of 07:00 and 2 hours, until 09:00 at the latest. 0 turns it off; sleep detection can still extend the night. Default: 2 hours."
    static let sleepInSteps: LocalizedStringResource =
        "The lie-in ends once you walked this many steps in the last hour. Default: 250."

    // MARK: Dose limits

    static let boostMaxIob: LocalizedStringResource =
        "The most insulin on board at which Boost may still add an SMB. Boost uses this or your max IOB, whichever is lower, so at 12 U it follows your max IOB. Default: 12 U."
    static let confirmedCap: LocalizedStringResource =
        "The largest SMB when a meal is confirmed. Default: 2.5 U."
    static let committedCap: LocalizedStringResource =
        "The largest SMB per loop while a meal is under way. Auto-config goes above 2.5 U only when your daily dose is above about 100 U or a quarter or more of your SMBs are above 2.5 U. Default: 0.5 U."
    static let cumulativeCap: LocalizedStringResource =
        "The most SMB insulin in any 60 minutes, against stacking during a long climb. 0 turns it off. Default: 10 U; auto-config sets the confirmed meal dose cap plus twice the committed one."
    static let boostBolus: LocalizedStringResource =
        "The largest single dose from a Boost tier. Meal doses have their own caps. Auto-config sets it from your pump's max bolus. Default: 2.5 U."
    static let allowWithHighTt: LocalizedStringResource =
        "Boost keeps dosing under a high temp or override target, for example for exercise. Off, such a target pauses Boost and Trio's standard SMBs continue. Default: off."
    static let normalTarget: LocalizedStringResource =
        "A temp or override target above this pauses Boost. Default: 99 mg/dL (5.5 mmol/L)."

    // MARK: Steps and heart rate

    static let healthSteps: LocalizedStringResource =
        "From Apple Health, the active, inactive and lie-in steps come from your last 28 days and are worked out again each week."
    static let healthHeartRate: LocalizedStringResource =
        "From Apple Health, these come from your last 28 days: the median resting heart rate and the 90th percentile of the daily maxima, worked out again each week."
    static func activitySteps(_ minutes: Int, _ defaultSteps: Int) -> LocalizedStringResource {
        "From this many steps in \(minutes) minutes you count as active. Default: \(defaultSteps)."
    }

    static let inactivitySteps: LocalizedStringResource =
        "Below this many steps in an hour you count as inactive. Default: 500."
    static let hrResting: LocalizedStringResource =
        "Measured on waking, before getting up. The exercise zones and the sleep detection use it; with the learned one on, only until yours is learned. Default: 60 bpm."
    static let learnedRestingHr: LocalizedStringResource =
        "Learned from your heart rate: awake for the exercise zones, asleep for the sleep detection. Each is used after 7 nights with enough readings, until then the resting heart rate above, from Apple Health or set by hand. Off, that one is always used. Default: on."
    static let hrIntegration: LocalizedStringResource =
        "Uses heart rate to tell kinds of exercise apart and to confirm steps. Needs heart rate in Apple Health, for example from a watch. Without a recent reading, steps decide alone."
    static let hrMax: LocalizedStringResource =
        "For the exercise zones. A common estimate is 220 minus your age. Default: 180 bpm."
    static let hrWindow: LocalizedStringResource =
        "The minutes of heart rate averaged to tell kinds of exercise apart. Longer is steadier and slower. Default: 15 min."
    static let hrStress: LocalizedStringResource =
        "Reads a raised heart rate without movement as stress or illness and raises the target. Turn it off if it is often wrong."

    // MARK: Auto-config

    static let runAutoConfig: LocalizedStringResource =
        "Works out the managed settings again from your last 28 days. It runs by itself every 7 days; this runs it now and shows what it did. It needs Boost Active, a finished first set-up and 24 hours since the last run. Raises wait while you are below 70 mg/dL too often (over 4.0 % of the time, or 1.0 % below 54 mg/dL)."
    static let overrideHypoProtections: LocalizedStringResource =
        "Lets this one run give more insulin although you go low more often than its limit allows: higher caps and aggression, lower hypo caution, Confirm sooner and Fast-carb confirm. Every value stays inside its own limits, and the automatic runs keep the protection."
    static let resetAutoConfig: LocalizedStringResource =
        "Puts every managed setting that gives more insulin than its default back to the default. Lowered ones stay."
    static let rerunAutoConfig: LocalizedStringResource =
        "Sets the managed settings that are at their default from your last 14 days; the others stay. Allowed after a reset, or 5 days after auto-config last ran. Needs Boost Active."
    static let redoFirstSetup: LocalizedStringResource =
        "Puts every managed setting back to its default, lowered ones and those you set yourself too, and sets them again from your history on the next loop. Raises still wait while you go low too often."

    // MARK: Expert

    static let sensitivity: LocalizedStringResource =
        "Scales how much insulin Boost may use per loop. Below 1.0 if you are sensitive to insulin, above if you are resistant. Range 0.8 to 1.2."
    static let boostInsulinReqPct: LocalizedStringResource =
        "How much of the insulin required Boost's base engine gives as an SMB. Default: 50."
    static let boostScale: LocalizedStringResource =
        "Multiplies the doses of Boost's base engine, together with the activity percentage. From 3 on, its tiers for unannounced meals (3 and 4) are off. Default: 1.0."
    static let composedFloor: LocalizedStringResource =
        "Keeps Boost's brakes together from cutting a meal dose below a quarter while glucose is above 160 mg/dL and expected to stay above target. The caps and hard stops still apply. It adds insulin, so it works only while your last 14 days were below 63 mg/dL for under 2.0 % and below 70 mg/dL for under 3.5 % of the time. Default: off."
    static let velocityBudget: LocalizedStringResource =
        "Gives a small dose, up to 0.5 U and within the committed meal dose cap, while you are above 180 mg/dL and oref sees no need for more insulin. Not while the high is already easing, while you sleep or after a low. It works under the same time-below-range limits as the Brake floor. Default: off."
    static let confirmTranche: LocalizedStringResource =
        "Experimental: gives part of the confirmed meal dose at once and holds the rest for ten minutes, released only if the rise goes on. It can only give less insulin, never more. Default: off."
    static let trancheFraction: LocalizedStringResource =
        "How much of the meal dose is given at once. The rest is held."
    static let trancheThreshold: LocalizedStringResource =
        "The rest is released when the chance that the rise goes on is above this. Higher holds back more. Auto-config raises it when your meal rises of the last 45 days support that, and keeps a value you set. Default: 48 %."
}
