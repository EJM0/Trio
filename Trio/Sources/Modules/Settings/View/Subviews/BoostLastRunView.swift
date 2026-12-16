import SwiftUI

/// Everything Boost saw and decided on its last run, phone or watch, with its activity, sleep and night window.
/// Each fact appears once: the activity block is the loop status sheet's, and the reason shows only what the
/// rows above do not already say.
struct BoostLastRunView: View {
    let state: Settings.StateModel

    @State private var decision: (at: Date, lines: [String])?
    @State private var entry = BoostCycleLog.last
    @State private var activity = BoostActivityStore.shared.snapshot
    @State private var night = BoostNightWindow.last
    @State private var need = Self.loadNeed()

    var body: some View {
        List {
            if let e = entry {
                Section {
                    grid {
                        row("Glucose", glucose(e.bg) + String(format: " (%+.0f)", e.delta))
                        row("Eventual BG", e.eventualBG.map(glucose))
                        row("Target", e.target.map(glucose))
                        row("IOB", insulin(e.iob))
                        row("COB", e.cob.map { String(format: "%.0f g", $0) })
                    }
                } header: {
                    Text(
                        "\(e.t.formatted(date: .abbreviated, time: .shortened)) · \(e.device == "watch" ? "Apple Watch" : "iPhone") · \(e.mode)"
                    )
                }

                if let decision {
                    Section {
                        ForEach(Array(decision.lines.enumerated()), id: \.offset) { _, line in Text(line).font(.footnote) }
                    } header: { Text("Decision of the loop at \(decision.at.formatted(date: .omitted, time: .shortened))") }
                }

                Section {
                    Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 16, verticalSpacing: 8) {
                        GridRow {
                            Text("")
                            Text("SMB").foregroundStyle(.secondary).gridColumnAlignment(.trailing)
                            Text("Temp basal").foregroundStyle(.secondary).gridColumnAlignment(.trailing)
                        }
                        GridRow {
                            Text("First pass")
                            Text(insulin(e.baseSMB))
                            Text(e.baseRate.map(rate) ?? "–")
                        }
                        GridRow {
                            Text("Delivered").bold()
                            Text(insulin(e.smb)).bold()
                            Text(e.rate.map(rate) ?? "–").bold()
                        }
                    }
                    .monospacedDigit()
                    // in Active mode V5's dose is the delivered SMB above
                    if e.mode != "active" { grid { row("V5 would give", insulin(e.v5Dose)) } }
                } header: { Text("Dosing") } footer: {
                    Text("The first pass is stock oref, or Boost's V1 engine in Active mode.")
                }

                Section {
                    grid {
                        row("Meal state", "\(e.v5State) · " + String(format: "%.2f", e.v5Score))
                        row("Hard gate", e.hardGate ?? String(localized: "none"))
                        row("Hypo risk", e.hypoRisk.map(percent))
                        row("Meal likely", e.mealLikely.map(percent))
                    }
                    ForEach(Self.notes(e.boost), id: \.self) { note in
                        Text(note).font(.footnote).foregroundStyle(.secondary).textSelection(.enabled)
                    }
                } header: { Text("V5 and ML") }
            } else {
                Section {
                    Text("No Boost run yet. Boost runs while Boost Mode is Shadow or Active.")
                }
            }

            if let activity {
                Section {
                    BoostActivityStatusView(snapshot: activity, units: units, showsTitle: false, expandsReasoning: true)
                    if let n = night {
                        grid {
                            row(
                                "Night window",
                                "\(clock(n.startMinute))–\(clock(n.endMinute)) · \(n.source) · " +
                                    String(localized: "resting \(Int(n.restingHr))")
                            )
                        }
                    }
                } header: { Text("Activity and Sleep") } footer: {
                    Text(
                        "Learned times move the configured night by at most 90 minutes, the end only later. The Apple Watch (Settings › Watch › Apple Watch) fills in for Health while the iPhone is locked; the iPhone pedometer and a Boost Garmin face are only logged."
                    )
                }
            }

            if let need {
                Section {
                    grid {
                        row("Status", need.status.rawValue)
                        row("Last 5 days", need.recentMean.map { String(format: "%.1f U", $0) })
                        row("30 days before", need.baselineMean.map { String(format: "%.1f U", $0) })
                        row("Change", need.percent.map { String(format: "%+.0f %%", $0) })
                    }
                } header: { Text("Insulin Need") }
            }
        }
        .navigationTitle("Last Boost Run")
        .refreshable { await reload() }
        // Again each minute: a loop can mark its dose given after the screen opens, and new loops arrive.
        .task {
            while !Task.isCancelled {
                await reload()
                try? await Task.sleep(for: .seconds(60))
            }
        }
    }

    private var units: GlucoseUnits { state.units }

    /// Boost's reason without what the rows above already show: the V5 header and the ML scores.
    static func notes(_ boost: String) -> [String] {
        boost
            .replacingOccurrences(
                of: #"boostV5\[\w+\]: state=\w+ score=[0-9.]+ wouldSMB=[0-9.]+U;?"#, with: "", options: .regularExpression
            )
            .replacingOccurrences(of: #"ml\(hypo=[0-9.n/a]+ meal=[0-9.n/a]+\)"#, with: "", options: .regularExpression)
            .split(separator: ";")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    private static func loadNeed() -> BoostInsulinNeed.Result? {
        UserDefaults.standard.data(forKey: BoostInsulinNeed.resultKey)
            .flatMap { try? JSONDecoder().decode(BoostInsulinNeed.Result.self, from: $0) }
    }

    private func reload() async {
        decision = await state.latestBoostCycle()
        entry = BoostCycleLog.last
        activity = BoostActivityStore.shared.snapshot
        night = BoostNightWindow.last
        need = Self.loadNeed()
    }

    private func grid(@ViewBuilder _ rows: () -> some View) -> some View {
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 16, verticalSpacing: 8) { rows() }
            .monospacedDigit()
    }

    private func row(_ title: LocalizedStringKey, _ value: String?) -> some View {
        GridRow {
            Text(title).foregroundStyle(.secondary)
            Text(value ?? "–").frame(maxWidth: .infinity, alignment: .trailing).multilineTextAlignment(.trailing)
        }
    }

    private func glucose(_ mgdl: Double) -> String {
        units == .mmolL ? "\(Decimal(mgdl).asMmolL) mmol/L" : String(format: "%.0f mg/dL", mgdl)
    }

    private func insulin(_ value: Double) -> String { String(format: "%.2f U", value) }
    private func rate(_ value: Double) -> String { String(format: "%.2f U/h", value) }
    private func percent(_ value: Double) -> String { String(format: "%.0f %%", value * 100) }
    private func clock(_ minute: Int) -> String { String(format: "%02d:%02d", minute / 60, minute % 60) }
}
