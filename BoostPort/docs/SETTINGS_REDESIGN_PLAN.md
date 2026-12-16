# Boost settings redesign

Status: written 16 December 2026 against `d81cfb015`; all seven steps written the same day, not yet built or tested.

Changed while writing it:

- **The Health night window does not move Boost's pause.** It moves only the sleep detection and the lie-in
  (`BoostV5Adapter.nightWindowMinutes` reads the configured hours). The switch is called "Learn sleep times from
  Health" and says so, instead of "Adjust to Apple Health sleep" with "Now 22:40–07:20".
- Titles are unique on a page, because the search scrolls to a row by its title: "Lower target before meals" and
  "Pre-meal target" instead of "Enabled" and "Target", and so on.
- "Set by hand | From Apple Health" instead of "Manual | Automatic".
- The slider shows its default as text, not as a mark.
- Activity states: the target rows show only while "Use activity targets" is on.

Scope: the screens only. No new, renamed or removed `Preferences` key, no changed default, no changed dosing.

## What is wrong today

64 settings plus the person's own activity states, on Boost, Biomarkers, Activity States and Advanced. 40 of the 64
are sliders.

1. **Night is split over two screens.** The Night Mode switch and BG offset are on Boost, the hours and six more
   settings under Biomarkers. "Disable with COB", "Disable with low TT" and "Auto by sleep" do nothing while Night Mode
   is off, and nothing says so. The night window does the opposite: it pauses Boost whatever the switch says
   (`BoostV5Adapter.boostGateClosedBy`), and the screen does not say that either.
2. **Names that say the reverse.** "Disable with COB" *allows* SMBs when there are carbs on board.
3. **Settings far from what they belong to.** "Allow Boost with High Temp Targets" is on Boost, the glucose value it
   depends on is at the end of Advanced.
4. **Sliders for exact numbers.** A dose cap has 150 steps on one slider width. Each step is saved while the finger is
   still moving, so a loop can run on a value that was only passed through. Scrolling can also catch a slider.
5. **Rows that cannot be used.** Step values come from Apple Health by default, which leaves six disabled sliders.
6. **Resting HR is hidden when HR integration is off**, but the sleep detector still falls back to it.
7. **Pre-meal lead time under 55 min does nothing.** `MealTimeLearner.preMealWindow` opens at least 55 min before the
   meal; the slider offers 30.
8. **Duplicates.** "Latest Boost cycle" in Advanced repeats "Last Boost Run". Auto-config has four actions with similar
   names, one of them hidden inside the sheet of another, and shows neither the last nor the next run.
9. **Long texts.** Every row shows its full AAPS description, some over 80 words.
10. **Search and translation.** Settings search knows four Boost terms. Row titles and descriptions are plain
    `String`, so they never reach the string catalog and stay English.
11. **Stale texts.** "its own dynamic ISF" (Algorithm screen) and "dynamic ISF" (Advanced subtitle): removed on
    8 December. "Night mode itself ... under General": it is not. BOOST.md still describes Settings → Features.

## New structure

```
Boost
├─ Boost Mode                                  Active ⌄
├─ Last Boost Run           › 14:35 · Meal under way · 0.40 U
│
├─ STRENGTH
│   ├─ Aggression             slider
│   └─ Hypo Caution           slider
│
├─ DAILY LIFE
│   ├─ Meals                › Pre-meal target 72 · primer 0.30 U
│   ├─ Exercise             › After exercise on · pre-workout off
│   └─ Night & Sleep        › 22:00–07:00 · Night Mode on
│
└─ SET-UP
    ├─ Dose Limits          › Max IOB 12 U · 4 U per hour
    ├─ Steps & Heart Rate   › Apple Health · HR on
    ├─ Auto-Config          › Last 12 Dec · next 19 Dec
    └─ Expert               › 8 settings
```

11 rows instead of up to 24. The line under each link shows the current state, so most visits need no second tap.

### Meals

```
PRE-MEAL TARGET
  Enabled                                  [on]
  Target                               72 mg/dL
  Start before meal                      60 min
  Usual meals               07:50 · 12:40 · 19:05
MEAL DETECTION
  Fast-carb confirm                   Auto [on]
  Confirm sooner                     Auto [off]
EARLY PRIMER
  Ceiling                           Auto 0.30 U
  Delivery              Automatic | Always bolus     (only with a ceiling above 0)
```

"Usual meals" is new: Boost learns these times today but shows them nowhere. Read-only, from `MealTimeLearner.modes`.

### Exercise

```
  Activity States                             ›
PRE-WORKOUT TARGET
  Enabled                                  [on]
  Target                              140 mg/dL
  Start before workout                   90 min
  Stop after                            120 min
  Usual workouts          Mon 18:00 · Thu 18:15     (tap: all weekdays with learning progress)
AFTER EXERCISE
  Enabled                                  [on]
  Recovery window                          2 hr
  Target                              144 mg/dL
  SMB scale                                50 %
  Minimum duration                       10 min
```

With pre-workout on, HR integration off and no own exercise state, an orange line says that no workout can be learned.

### Night & Sleep

```
NIGHT WINDOW
  22:00  –  07:00
  Adjust to Apple Health sleep             [on]
  Now 22:40–07:20, from Health
BOOST AT NIGHT
  Pause Boost        In the night window | Only when asleep
  "Trio's standard SMBs continue while Boost is paused."
NIGHT MODE
  No SMBs near target                      [on]
  Below target plus                    27 mg/dL  ┐
  Allow with carbs on board               [off]  │ only while
  Allow with a low temp target            [off]  │ Night Mode is on
  Follow sleep detection                  [off]  ┘
LIE-IN
  Up to                                    2 hr     (0 = off)
  Ends at                       250 steps in 1 h    ♥ Health
```

The window, "Pause Boost" and the lie-in stay visible with Night Mode off, because they work without it.

### Dose Limits

```
  Boost max IOB                            12 U
  Confirmed cap                      Auto 2.5 U
  Committed cap                      Auto 0.5 U
  Hourly SMB cap                       Auto 4 U     (0 = off)
  Boost bolus cap                    Auto 2.5 U
HIGH TARGETS
  Keep Boost on with high targets         [off]
  High target starts above             99 mg/dL     (only while the switch is off)
```

### Steps & Heart Rate

```
STEPS
  Thresholds                Automatic | Manual
  Active     420 / 800 / 1200 / 1800             (5 / 15 / 30 / 60 min)
  Inactive          under 500 steps in 1 h
HEART RATE
  Values                    Automatic | Manual
  Resting                                60 bpm     (always shown: the sleep detector uses it)
  HR integration                           [on]
  Maximum                               180 bpm  ┐ only while HR integration
  Stress detection                        [off]  ┘ is on
```

Automatic shows the Health values as text. Manual turns them into rows that can be edited.

### Auto-Config

```
STATUS
  Last run                     12 Dec, 08:10
  Next run                            19 Dec
  Manages 10 settings                         ›     (list with current values)
UPDATE
  Update now                                        (was: Run auto-config now, with its override switch)
START OVER
  Reset raised values                               (lowered ones stay)
  Set from history                                  (was: Re-run; only settings at their default)
  Redo first set-up                                 (everything, lowered and hand-set values too)
```

All four actions stay, since each does something the others do not. They sit side by side with one line each.

### Expert

Sensitivity, Insulin Required %, Boost Scale, Brake floor, High-glucose hold, and the split meal dose (switch; first
part and release threshold only while it is on).

## Controls

| Value | Control |
|---|---|
| Dose, glucose, minutes, hours, steps, bpm, percent | Value row, tap opens the wheel: `PickerSettingRow`, as in the rest of Trio |
| Aggression, Hypo Caution, Sensitivity | Slider, with words at both ends, a mark at the default, saved on release |
| One of two behaviours | Segmented or menu picker instead of a switch that needs explaining |
| Clock | Two time pickers on one row |
| Managed by auto-config / from Apple Health | Badge before the value: "Auto" or the existing Health badge |
| Description | Two lines, tap to read the rest |

The sliders go from 40 to 3.

## Every setting

Ranges and steps stay as they are unless noted.

| Setting today | New page, name | Control | Shown |
|---|---|---|---|
| Boost Mode | Boost | menu picker, as before | always |
| Aggression | Boost | slider | Boost on |
| Hypo Caution | Boost | slider | Boost on |
| Boost max IOB (U) | Dose Limits, Boost max IOB | wheel | always |
| Confirmed cap (U) | Dose Limits, Confirmed cap | wheel, Auto | always |
| Committed cap (U) | Dose Limits, Committed cap | wheel, Auto | always |
| Cumulative SMB cap / 60 min (U) | Dose Limits, Hourly SMB cap | wheel, Auto | always |
| Boost Bolus Cap (U) | Dose Limits, Boost bolus cap | wheel, Auto | always |
| Allow Boost with High Temp Targets | Dose Limits, Keep Boost on with high targets | switch | always |
| High temp target above | Dose Limits, High target starts above | wheel | switch above off |
| Pre-meal: Enabled, target | Meals | switch, wheel | target: while on |
| Pre-meal: Lead time (min) | Meals, Start before meal | wheel, 55 … 90 | while on |
| Fast-carb confirm, Confirm sooner | Meals | switch, Auto | always |
| Early primer ceiling (U) | Meals, Ceiling | wheel, Auto | always |
| Force primer as bolus | Meals, Delivery | picker | ceiling above 0 |
| Pre-workout: Enabled, target, start, stop | Exercise | switch, 3 wheels | values: while on |
| Activity States (8 settings and own states) | Exercise, own page as today | switch, wheels | always |
| After Exercise (5) | Exercise | switch, 4 wheels | values: while on |
| Night start, end | Night & Sleep | time pickers, one row | always |
| Night window from sleep | Night & Sleep, Adjust to Apple Health sleep | switch | always |
| Boost off only when asleep | Night & Sleep, Pause Boost | picker | always |
| Night Mode: Enabled | Night & Sleep, No SMBs near target | switch | always |
| BG offset | Night & Sleep, Below target plus | wheel | Night Mode on |
| Disable with COB | Night & Sleep, Allow with carbs on board | switch | Night Mode on |
| Disable with low TT | Night & Sleep, Allow with a low temp target | switch | Night Mode on |
| Auto by sleep | Night & Sleep, Follow sleep detection | switch | Night Mode on |
| Sleep-in hours, steps (60m) | Night & Sleep, Lie-in: Up to, Ends at | wheels | always |
| Step thresholds from steps | Steps & Heart Rate, Thresholds | picker | always |
| Active steps 5/15/30/60, Inactive steps | Steps & Heart Rate | text, or wheels when Manual | always |
| Heart-rate values from heart rate | Steps & Heart Rate, Values | picker | always |
| Resting HR (bpm) | Steps & Heart Rate | text or wheel | always (today: HR on) |
| HR integration | Steps & Heart Rate | switch | always |
| Max HR (bpm), Stress detection | Steps & Heart Rate | wheel, switch | HR integration on |
| Sensitivity | Expert | slider | always |
| Boost Insulin Required %, Boost Scale Value | Expert | wheels | always |
| Phase-3 composed brake floor | Expert, Brake floor | switch | always |
| Velocity-budget floor | Expert, High-glucose hold | switch, Auto | always |
| Confirm tranche | Expert, Split meal dose | switch | always |
| Tranche immediate fraction, release threshold | Expert, First part, Release above | wheels | split on |

`boostPercentScale`, `boostEnablePercentScale` and `boostV5PrimerTbrFallback` stay off the screen, as today.

"Brake floor" and "High-glucose hold" are the words Boost's own status text already uses. Units leave the titles because
the value shows them.

## Rules the implementation must keep

1. **Caps set by hand stay marked.** The wheel calls `markBoostV5…UserSet` in its binding's setter, which runs only
   when the person picks a value. Without the mark auto-config overwrites the cap at first set-up.
2. **The wheel always contains the current value.** Auto-config writes caps to 0.01 U, off the 0.05 U grid. Without the
   value in the list the wheel shows the first row and a small turn would save a wrong dose. Old slider values carry
   floating-point noise, so a value within 0.0005 of a grid step counts as that step.
3. **Wheel ranges lie inside the clamps** of `Preferences` decoding and the table in `BoostSettingsAapsTests`, so no
   value changes on the next launch.
4. **Whole-number percentages need their own picker type.** `.factor` multiplies by 100: activity 80 would read 8000 %.
5. **Every page is its own `View` struct observing the state model.** A destination written inline does not redraw.
6. **Renames reach every place that names a setting:** `BoostLimit.settingWords` (also "Boost Night Mode", which is
   wrong today), the inactivity text in `BoostRecord` ("Inactivity profile %", also wrong today), `boostKnobTitle`,
   four strings in `BoostRecordTests`, cross-references in the descriptions, `SettingItems`, BOOST.md.
7. **`BoostSettingInfo` stays the one place for descriptions,** one row per setting, so Diabettech's changes can still
   be carried over setting by setting.

## Steps

Each step builds on its own and can go on the phone.

1. **Row components.** Three picker types (whole percent, bpm, steps), current value in the wheel, Auto badge,
   two-line description, slider that saves on release. One test: the wheel contains the current value without a double,
   and every Boost range lies inside the AAPS table.
2. **Pages.** One `BoostPage` enum for the links; move the rows; summaries on the main screen; Biomarkers and Advanced
   go away. `BoostSettingsView.swift` (1,022 lines) is split into main screen, pages, rows and descriptions.
3. **Auto-Config page and Last Boost Run.** Status from `BoostRedriveStore`; "Latest Boost cycle" moves into Last Boost
   Run.
4. **Names and texts.** The renames above with their tests, the stale texts, BOOST.md.
5. **Usual meals** on the Meals page.
6. **Search.** Every row title as a search entry that opens its page and highlights the row.
7. **Translation.** Titles and descriptions into the string catalog, then German.

## Left out

- Boost settings are missing from Trio's settings export. Worth doing, but not part of this.
- A second confirmation for raised dose caps: the wheel removes the accidental change it would guard against.
