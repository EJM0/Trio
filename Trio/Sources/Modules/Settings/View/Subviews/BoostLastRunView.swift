import SwiftUI

/// Everything Boost saw and decided on its last run, phone or watch, with its activity, sleep and night window.
struct BoostLastRunView: View {
    @State private var entry = BoostCycleLog.last
    @State private var activity = BoostActivityStore.shared.snapshot
    @State private var night = BoostNightWindow.last
    @State private var need = UserDefaults.standard.data(forKey: BoostInsulinNeed.resultKey)
        .flatMap { try? JSONDecoder().decode(BoostInsulinNeed.Result.self, from: $0) }

    var body: some View {
        List {
            if let e = entry {
                Section {
                    row("Time", e.t.formatted(date: .abbreviated, time: .shortened))
                    row("Loop", e.device == "watch" ? "Apple Watch" : "iPhone")
                    row("Mode", e.mode)
                    row("Glucose", mgdl(e.bg) + String(format: " (%+.0f)", e.delta))
                    row("IOB", units(e.iob))
                    row("COB", e.cob.map { String(format: "%.0f g", $0) })
                    row("Eventual BG", e.eventualBG.map(mgdl))
                    row("Target", e.target.map(mgdl))
                } header: { Text("Last Run") }

                Section {
                    row("First pass SMB", units(e.baseSMB))
                    row("First pass temp basal", e.baseRate.map { String(format: "%.2f U/h", $0) })
                    row("Delivered SMB", units(e.smb))
                    row("Delivered temp basal", e.rate.map { String(format: "%.2f U/h", $0) })
                    row(e.mode == "active" ? "V5 dose" : "V5 would give", units(e.v5Dose))
                } header: { Text("Dosing") } footer: {
                    Text("The first pass is stock oref, or Boost's V1 engine in Active mode.")
                }

                Section {
                    row("Meal state", e.v5State)
                    row("Meal score", String(format: "%.2f", e.v5Score))
                    row("Hard gate", e.hardGate ?? "none")
                    row("Hypo risk", e.hypoRisk.map(percent))
                    row("Meal likely", e.mealLikely.map(percent))
                } header: { Text("V5 and ML") }

                if !e.boost.isEmpty {
                    Section {
                        Text(e.boost).font(.footnote).textSelection(.enabled)
                    } header: { Text("Boost's Reason") }
                }
            } else {
                Section {
                    Text("No Boost run yet. Boost runs while Boost Mode is Shadow or Active.")
                }
            }

            if let a = activity {
                Section {
                    row("Updated", a.updatedAt.formatted(date: .omitted, time: .shortened))
                    row("Activity", a.exerciseState)
                    row("Sleep", a.sleepState.map { "\($0.state)" } ?? (a.asleep ? "asleep" : "awake"))
                    row("Profile", String(format: "%.0f %%", a.profilePercent))
                    row("Activity target", a.targetBgMgdl.map(mgdl))
                    row("After exercise", a.inPostExerciseWindow ? "yes" : "no")
                    row("Heart rate", a.latestHeartRate > 0 ? String(format: "%.0f bpm", a.latestHeartRate) : nil)
                    row("Steps, 30 min", String(format: "%.0f", a.steps30min))
                    row("Step source", a.stepSource)
                    row("Heart rate source", a.hrSource)
                } header: { Text("Activity and Sleep") }
            }

            if let n = night {
                Section {
                    row("Night", "\(clock(n.startMinute)) to \(clock(n.endMinute))")
                    row("From", n.source)
                    row("Resting heart rate", String(format: "%.0f bpm", n.restingHr))
                } header: { Text("Night Window") } footer: {
                    Text("Learned times move the configured night by at most 90 minutes, the end only later.")
                }
            }

            if let a = activity {
                Section {
                    row("Steps readable", a.stepsAvailable == false ? "no" : "yes")
                    row("Sleep detector's steps", a.detectorWatchSeries)
                    row("Extra sources", BoostActivitySensor.extraStepFeedsDose ? "dose" : "logged only")
                } header: { Text("Step Sources") } footer: {
                    Text(
                        "The iPhone pedometer, the Apple Watch (Settings › Watch › Apple Watch) and a Boost Garmin face are logged next to Health until they are switched on to dose."
                    )
                }
            }

            if let need {
                Section {
                    row("Status", need.status.rawValue)
                    row("Last 5 days", need.recentMean.map { String(format: "%.1f U", $0) })
                    row("30 days before", need.baselineMean.map { String(format: "%.1f U", $0) })
                    row("Change", need.percent.map { String(format: "%+.0f %%", $0) })
                } header: { Text("Insulin Need") }
            }
        }
        .navigationTitle("Last Boost Run")
        .refreshable { reload() }
        .onAppear { reload() }
    }

    private func reload() {
        entry = BoostCycleLog.last
        activity = BoostActivityStore.shared.snapshot
        night = BoostNightWindow.last
    }

    private func row(_ title: LocalizedStringKey, _ value: String?) -> some View {
        HStack {
            Text(title)
            Spacer()
            Text(value ?? "–").foregroundStyle(.secondary).multilineTextAlignment(.trailing)
        }
    }

    private func mgdl(_ value: Double) -> String { String(format: "%.0f mg/dL", value) }
    private func units(_ value: Double) -> String { String(format: "%.2f U", value) }
    private func percent(_ value: Double) -> String { String(format: "%.0f %%", value * 100) }
    private func clock(_ minute: Int) -> String { String(format: "%02d:%02d", minute / 60, minute % 60) }
}
