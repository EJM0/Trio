import SwiftUI

struct BoostAutoConfigSettingsView: View {
    @State private var autoConfig: BoostAutoConfig.Operative?
    @State private var suggestion: BoostAutoConfig.Suggestion?
    @State private var need: BoostAdaptive.Need?
    @State private var mealTimes: [BoostAdaptive.MealMode] = []
    @State private var deriving = false

    var body: some View {
        BoostSettingsForm("V5 Auto-Config") {
            autoConfigSection

            Section {
                if let need {
                    row(
                        "Insulin Need",
                        BoostAdaptive.needText(need.status)
                            + (need.percent.map { String(format: ", %+.0f %%", $0) } ?? "")
                    )
                    if let recent = need.recentMean, let baseline = need.baselineMean {
                        row("Last 5 Days / Month Before", units(recent) + " / " + units(baseline))
                    }
                } else {
                    Text("Checked once a day, after 25 days of TDD.")
                        .foregroundStyle(.secondary)
                }
                ForEach(Array(mealTimes.enumerated()), id: \.offset) { _, mode in
                    row("Learned Meal", "\(clockText(mode.centreMinute)), \(mode.days) days")
                }
            } header: {
                Text("Learned")
            } footer: {
                Text(
                    "Insulin need and meal times are learned from Trio's history. These values are informational and do not dose on their own."
                )
            }
            .listRowBackground(Color.chart)
        }
        .task { await load() }
        .refreshable { await load() }
    }

    private var autoConfigSection: some View {
        Section {
            if let autoConfig {
                row("Hypo Caution", String(format: "%.1f", autoConfig.hypoCaution))
                row("Aggression", String(format: "%.2f", autoConfig.aggression))
                row("Confirmed Dose Cap", units(autoConfig.confirmedCapU))
                row("Committed Dose Cap", units(autoConfig.committedCapU))
                row("Cumulative SMB Cap (60 min)", units(autoConfig.cumulativeSmbCap60MinU))
                row(
                    "Acceleration Primer",
                    units(autoConfig.primerCapU)
                        + (autoConfig.primerTbrFallback ? String(localized: ", temp basal") : String(localized: ", bolus"))
                )
                row("Fast-Carb Fast-Path", onOff(autoConfig.fastCarbConfirm))
                row("Aggressive Early Confirm", onOff(autoConfig.aggressiveEarlyConfirm))
                row("Velocity-Budget Floor (High Tail)", onOff(autoConfig.velocityBudgetFloor))
                row("Tranche Release Threshold", autoConfig.trancheThreshold.map { String(format: "%.2f", $0) } ?? "–")
                row("Updated", autoConfig.updatedAt.formatted(date: .abbreviated, time: .shortened))
                if let suggestion {
                    row(
                        "Last Window",
                        String(format: "below 70 %.1f %%, below 54 %.1f %%", suggestion.below70, suggestion.below54)
                    )
                }
                if !autoConfig.history.isEmpty {
                    DisclosureGroup("Changes") {
                        ForEach(Array(autoConfig.history.reversed().enumerated()), id: \.offset) { _, line in
                            Text(line).font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                }
            } else {
                Text("Needs 7 days with a total daily dose and 1500 readings.")
                    .foregroundStyle(.secondary)
            }
            Button(deriving ? "Deriving…" : "Derive Now") {
                Task {
                    deriving = true
                    autoConfig = await BoostAutoConfigStore.shared.derive(now: Date())
                    suggestion = await BoostAutoConfigStore.shared.suggestion
                    deriving = false
                }
            }
            .disabled(deriving)
        } header: {
            Text("V5 Auto-Config")
        } footer: {
            Text(
                "Values are derived from your history: initially 14 days, then re-evaluated weekly from 28 days. Insulin-adding options require two qualifying windows; safety limits can delay changes. Manual values under Active Dosing take precedence."
            )
        }
        .listRowBackground(Color.chart)
    }

    private func row(_ title: LocalizedStringKey, _ value: String) -> some View {
        HStack {
            Text(title)
            Spacer()
            Text(value).foregroundStyle(.secondary)
        }
    }

    private func onOff(_ on: Bool) -> String {
        on ? String(localized: "On") : String(localized: "Off")
    }

    private func units(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(2))) + " U"
    }

    private func clockText(_ minute: Int) -> String {
        Calendar.current.startOfDay(for: Date()).addingTimeInterval(Double(minute) * 60)
            .formatted(date: .omitted, time: .shortened)
    }

    private func load() async {
        autoConfig = await BoostAutoConfigStore.shared.operative
        suggestion = await BoostAutoConfigStore.shared.suggestion
        need = await BoostAutoConfigStore.shared.need
        mealTimes = await BoostShadow.shared.learnedMealTimes()
    }
}
