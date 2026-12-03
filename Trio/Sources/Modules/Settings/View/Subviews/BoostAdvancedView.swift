import SwiftUI

/// Settings › Algorithm › Boost › Advanced Settings: the rest of Boost's settings, grouped as Boost groups them, with
/// Boost's defaults and ranges. Glucose in mg/dL, as Boost's defaults are given.
struct BoostAdvancedView: View {
    private typealias A = BoostActivity.Settings.Key
    private typealias N = BoostAdaptive.Key
    private typealias V = BoostV6.Knobs.Key
    private static let defaults = BoostActivity.Settings()
    private static let adaptive = BoostAdaptive.Settings()

    @AppStorage(A.activitySteps5) private var activitySteps5 = defaults.activitySteps5
    @AppStorage(A.activitySteps15) private var activitySteps15 = defaults.activitySteps15
    @AppStorage(A.activitySteps30) private var activitySteps30 = defaults.activitySteps30
    @AppStorage(A.activitySteps60) private var activitySteps60 = defaults.activitySteps60
    @AppStorage(A.activityPct) private var activityPct = defaults.activityPct
    @AppStorage(A.inactivitySteps) private var inactivitySteps = defaults.inactivitySteps
    @AppStorage(A.inactivityPct) private var inactivityPct = defaults.inactivityPct
    @AppStorage(A.hrWindowMinutes) private var hrWindowMinutes = defaults.hrWindowMinutes
    @AppStorage(A.stressDetection) private var stressDetection = false
    @AppStorage(A.preSleepLeadMinutes) private var preSleepLead = defaults.preSleepLeadMinutes
    @AppStorage(A.sleepHysteresisMinutes) private var sleepHysteresis = defaults.sleepHysteresisMinutes
    @AppStorage(A.wakeHysteresisMinutes) private var wakeHysteresis = defaults.wakeHysteresisMinutes
    @AppStorage(A.sleepInMinutes) private var sleepInMinutes = defaults.sleepInMinutes
    @AppStorage(A.sleepInSteps) private var sleepInSteps = defaults.sleepInSteps
    @AppStorage(N.nightModeAutoBySleep) private var nightModeAutoBySleep = false
    @AppStorage(N.nightModeDisableWithCob) private var nightModeDisableWithCob = false
    @AppStorage(N.nightModeDisableWithLowTt) private var nightModeDisableWithLowTt = false
    @AppStorage(N.recoveryHours) private var recoveryHours = adaptive.recoveryHours
    @AppStorage(N.recoveryTarget) private var recoveryTarget = adaptive.recoveryTarget
    @AppStorage(N.recoveryMinMinutes) private var recoveryMinMinutes = adaptive.recoveryMinMinutes
    @AppStorage(N.preMealTarget) private var preMealTarget = adaptive.preMealTarget
    @AppStorage(N.preMealLeadMinutes) private var preMealLead = adaptive.preMealLeadMinutes
    @AppStorage(V.fastCarbConfirm) private var fastCarbConfirm: Bool?
    @AppStorage(V.aggressiveEarlyConfirm) private var aggressiveEarlyConfirm: Bool?
    @AppStorage(V.cumulativeCap) private var cumulativeCap: Double?

    @State private var automatic = BoostV6.Knobs()

    var body: some View {
        BoostSettingsForm("Advanced Settings") {
            Section {
                Stepper("Steps in 5 min: \(activitySteps5)", value: $activitySteps5, in: 0 ... 5000, step: 20)
                Stepper("Steps in 15 min: \(activitySteps15)", value: $activitySteps15, in: 0 ... 10000, step: 50)
                Stepper("Steps in 30 min: \(activitySteps30)", value: $activitySteps30, in: 0 ... 10000, step: 50)
                Stepper("Steps in 60 min: \(activitySteps60)", value: $activitySteps60, in: 0 ... 10000, step: 100)
                Stepper("Activity Profile: \(Int(activityPct)) %", value: $activityPct, in: 30 ... 150, step: 5)
                Stepper("Inactivity Steps (60 min): \(inactivitySteps)", value: $inactivitySteps, in: 0 ... 1000, step: 50)
                Stepper("Inactivity Profile: \(Int(inactivityPct)) %", value: $inactivityPct, in: 100 ... 200, step: 5)
                Stepper("Heart Rate Window: \(hrWindowMinutes) min", value: $hrWindowMinutes, in: 5 ... 60, step: 5)
                Toggle("Stress Detection", isOn: $stressDetection)
            } header: {
                Text("Steps and Heart Rate")
            } footer: {
                Text(
                    "More steps than any of these counts is activity: profile at the activity percentage (10 % lower when vigorous by heart rate) and target 150. Fewer steps than the inactivity count in an hour, awake and outside the night window, raises the profile to the inactivity percentage. Stress detection: a raised heart rate without movement raises the target to 160."
                )
            }
            .listRowBackground(Color.chart)

            Section {
                Stepper("Pre-Sleep Lead: \(preSleepLead) min", value: $preSleepLead, in: 0 ... 180, step: 15)
                Stepper("Sleep Hysteresis: \(sleepHysteresis) min", value: $sleepHysteresis, in: 5 ... 30)
                Stepper("Wake Hysteresis: \(wakeHysteresis) min", value: $wakeHysteresis, in: 2 ... 15)
                Stepper(
                    "Sleep-In Window: \(sleepInMinutes / 60) h \(sleepInMinutes % 60) min",
                    value: $sleepInMinutes,
                    in: 0 ... 1080,
                    step: 30
                )
                Stepper("Sleep-In Steps: \(sleepInSteps)", value: $sleepInSteps, in: 0 ... 1000, step: 50)
            } header: {
                Text("Sleep")
            } footer: {
                Text(
                    "Pre-sleep starts this long before the night window. Sleep and wake must hold this long before the state changes. After the night window ends, fewer steps than the sleep-in count in the last hour still counts as sleeping in."
                )
            }
            .listRowBackground(Color.chart)

            Section {
                Toggle("Night Mode by Sleep", isOn: $nightModeAutoBySleep)
                Toggle("Not With COB", isOn: $nightModeDisableWithCob)
                Toggle("Not With a Low Temp Target", isOn: $nightModeDisableWithLowTt)
            } header: {
                Text("Night Mode")
            } footer: {
                Text(
                    "By sleep: night mode also applies while the sleep detector shows you asleep outside the night window. Not with COB, not with a low temp target: those lift night mode, so a late meal or a deliberate low target still gets its SMBs."
                )
            }
            .listRowBackground(Color.chart)

            Section {
                Stepper(String(format: "Recovery Window: %.1f h", recoveryHours), value: $recoveryHours, in: 0.5 ... 8, step: 0.5)
                Stepper("Recovery Target: \(Int(recoveryTarget)) mg/dL", value: $recoveryTarget, in: 90 ... 200, step: 2)
                Stepper("Minimum Exercise: \(recoveryMinMinutes) min", value: $recoveryMinMinutes, in: 1 ... 120)
            } header: {
                Text("Post-Exercise Recovery")
            } footer: {
                Text(
                    "After at least the minimum exercise: the window (×1.25 after vigorous, ×1.5 after strength, ×0.5 after light exercise) and its target (+10 after strength). A rebound after a low ends it."
                )
            }
            .listRowBackground(Color.chart)

            Section {
                Stepper("Pre-Meal Target: \(Int(preMealTarget)) mg/dL", value: $preMealTarget, in: 65 ... 90)
                Stepper("Lead Time: up to \(preMealLead) min", value: $preMealLead, in: 30 ... 90, step: 5)
            } header: {
                Text("Pre-Meal Target")
            } footer: {
                Text("From 45 minutes up to the lead time before a learned meal.")
            }
            .listRowBackground(Color.chart)

            Section {
                optionalToggle("Fast-Carb Fast-Path", $fastCarbConfirm, automatic.fastCarbConfirm)
                optionalToggle("Aggressive Early Confirm", $aggressiveEarlyConfirm, automatic.aggressiveEarlyConfirm)
                Stepper(
                    value: Binding(get: { cumulativeCap ?? automatic.cumulativeCap60 }, set: { cumulativeCap = $0 }),
                    in: 1 ... 10,
                    step: 0.5
                ) {
                    HStack {
                        Text("Cumulative SMB Cap (60 min)")
                        Spacer()
                        Text(String(format: "%.1f U", cumulativeCap ?? automatic.cumulativeCap60))
                            .foregroundStyle(cumulativeCap == nil ? .secondary : .primary)
                    }
                }
            } header: {
                Text("V5 Meal Detection")
            } footer: {
                Text(
                    "Fast-carb fast-path: a sharp rise with a high meal score confirms at once. Aggressive early confirm: a sustained high score confirms a cycle sooner; it runs only while 14 days stay under 2 % below 63 and 3.5 % below 70. Grey: auto-config's value."
                )
            }
            .listRowBackground(Color.chart)

            Section {
                Button("Reset to Boost's Defaults", role: .destructive) {
                    let keys = [
                        A.activitySteps5, A.activitySteps15, A.activitySteps30, A.activitySteps60, A.activityPct,
                        A.inactivitySteps, A.inactivityPct, A.hrWindowMinutes, A.stressDetection, A.preSleepLeadMinutes,
                        A.sleepHysteresisMinutes, A.wakeHysteresisMinutes, A.sleepInMinutes, A.sleepInSteps,
                        N.nightModeAutoBySleep, N.nightModeDisableWithCob, N.nightModeDisableWithLowTt, N.recoveryHours,
                        N.recoveryTarget, N.recoveryMinMinutes, N.preMealTarget, N.preMealLeadMinutes,
                        V.fastCarbConfirm, V.aggressiveEarlyConfirm, V.cumulativeCap
                    ]
                    keys.forEach(UserDefaults.standard.removeObject(forKey:))
                }
            }
            .listRowBackground(Color.chart)
        }
        .task { automatic = BoostV6.Knobs.automatic(await BoostAutoConfigStore.shared.operative) }
    }

    private func optionalToggle(_ title: LocalizedStringKey, _ value: Binding<Bool?>, _ automatic: Bool) -> some View {
        Toggle(isOn: Binding(get: { value.wrappedValue ?? automatic }, set: { value.wrappedValue = $0 })) {
            Text(title).foregroundStyle(value.wrappedValue == nil ? .secondary : .primary)
        }
    }
}
