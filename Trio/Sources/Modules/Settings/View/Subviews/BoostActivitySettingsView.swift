import SwiftUI

struct BoostActivitySettingsView: View {
    @AppStorage(BoostActivity.Settings.Key.enabled) private var activityEnabled = false
    @AppStorage(BoostActivity.Settings.Key.useHeartRate) private var useHeartRate = false
    @AppStorage(BoostActivity.Settings.Key.nightStart) private var nightStart = BoostActivity.Settings().nightStartMinute
    @AppStorage(BoostActivity.Settings.Key.nightEnd) private var nightEnd = BoostActivity.Settings().nightEndMinute
    @AppStorage(BoostActivity.Settings.Key.hrResting) private var hrResting = BoostActivity.Settings().hrResting
    @AppStorage(BoostActivity.Settings.Key.hrMax) private var hrMax = BoostActivity.Settings().hrMax
    @AppStorage(BoostAdaptive.Key.activityDosing) private var activityDosing = false
    @AppStorage(BoostAdaptive.Key.recoveryTargetDosing) private var recoveryTargetDosing = false
    @AppStorage(BoostAdaptive.Key.inactivityDosing) private var inactivityDosing = false
    @AppStorage(BoostAdaptive.Key.preMealDosing) private var preMealDosing = false
    @State private var confirming: String?

    var body: some View {
        BoostSettingsForm("Activity and Sleep") {
            Section {
                Toggle("Activity and Sleep", isOn: $activityEnabled)
                    .onChange(of: activityEnabled) { _, on in
                        if on { Task { await BoostSensors.shared.requestAuthorization() } }
                    }
                if activityEnabled {
                    Toggle("Classify by Heart Rate", isOn: $useHeartRate)
                    DatePicker("Night Starts", selection: clock($nightStart), displayedComponents: .hourAndMinute)
                    DatePicker("Night Ends", selection: clock($nightEnd), displayedComponents: .hourAndMinute)
                    Stepper("Resting Heart Rate: \(hrResting) bpm", value: $hrResting, in: 30 ... 100)
                    Stepper("Maximum Heart Rate: \(hrMax) bpm", value: $hrMax, in: 150 ... 220)
                }
            } footer: {
                Text(
                    "Boost uses steps, motion, heart rate, and sleep to classify activity. The phone and watch share steps and motion; heart rate comes from the watch. When the phone is locked, Health data may be unavailable."
                )
            }
            .listRowBackground(Color.chart)

            Section {
                Toggle("Activity Profile and Target", isOn: $activityDosing)
                Toggle("Recovery Target", isOn: $recoveryTargetDosing)
                Toggle("Inactivity Raise", isOn: adding($inactivityDosing, "inactivity"))
                Toggle("Pre-Meal Target", isOn: adding($preMealDosing, "pre-meal"))
            } header: {
                Text("Dosing From Activity")
            } footer: {
                Text(
                    "These change oref's inputs as an override: a profile percentage (basal, ISF and carb ratio) and a target. Your own override always wins, and a temp target comes before Boost's targets. They need Activity and Sleep. Activity: profile 80 % (70 % when vigorous) and target 150, strength or stress target 160, less insulin. Recovery target: 144 for the window after exercise, less insulin. Inactivity raise: profile 130 % after an hour with few steps, awake and outside the night window, more insulin. Pre-meal target: 72 before a learned meal time, more insulin. The loop popup shows what applied as \"Boost profile\" and \"Boost target\"."
                )
            }
            .listRowBackground(Color.chart)
            .confirmationDialog(
                "Turn on a switch that adds insulin?",
                isPresented: Binding(get: { confirming != nil }, set: { if !$0 { confirming = nil } }),
                titleVisibility: .visible
            ) {
                Button("Turn On", role: .destructive) {
                    if confirming == "inactivity" { inactivityDosing = true } else { preMealDosing = true }
                    confirming = nil
                }
            } message: {
                Text("Check its shadow in the log first: how often it would have applied, and whether lows followed.")
            }
        }
        .task {
            if activityEnabled { await BoostSensors.shared.requestAuthorization() }
        }
    }

    /// Off at once; on only after a confirmation.
    private func adding(_ value: Binding<Bool>, _ name: String) -> Binding<Bool> {
        Binding(get: { value.wrappedValue }, set: { on in if on { confirming = name } else { value.wrappedValue = false } })
    }

    /// Minutes after midnight represented as today's date for the time picker.
    private func clock(_ minutes: Binding<Int>) -> Binding<Date> {
        Binding(
            get: { Calendar.current.startOfDay(for: Date()).addingTimeInterval(Double(minutes.wrappedValue) * 60) },
            set: {
                let parts = Calendar.current.dateComponents([.hour, .minute], from: $0)
                minutes.wrappedValue = (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
            }
        )
    }
}
