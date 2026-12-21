import SwiftUI

/// Auto-config: when it ran, what it manages, and the four ways to run it by hand or start it over.
struct BoostAutoConfigPage: View {
    @ObservedObject var state: Settings.StateModel

    private enum Action: String, Identifiable {
        case update
        case reset
        case rerun
        var id: String { rawValue }
    }

    @State private var action: Action?
    @State private var confirmingRedo = false
    @State private var redoResult: [String] = []

    /// The last weekly check or check by hand, or a Set from history when that is newer.
    static var lastRun: Date? {
        let ms = max(BoostRedriveStore.lastRedriveMs, BoostRedriveStore.lastRerunMs)
        return ms > 0 ? Date(timeIntervalSince1970: ms / 1000) : nil
    }

    var body: some View {
        BoostPageForm(title: "Auto-Config") {
            Section {
                LabeledContent("Last run", value: Self.lastRun.map {
                    $0.formatted(date: .abbreviated, time: .shortened)
                } ?? String(localized: "Not run yet"))
                LabeledContent("Next run", value: nextRun)
                DisclosureGroup("Managed settings") { managed }
                DisclosureGroup {
                    let entries = BoostAutoConfigHistory.entries
                    if entries.isEmpty {
                        Text("Nothing recorded yet. From now on, every run is listed with what it changed.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    ForEach(entries) { BoostAutoConfigHistoryRow(entry: $0) }
                } label: { Text("Adjustment history") }
                    .boostSearchTarget("Adjustment history", true)
            }

            Section(header: Text("Update")) {
                row("Update now", BoostSettingInfo.runAutoConfig) { action = .update }
            }

            Section(header: Text("Start Over")) {
                row("Reset raised values", BoostSettingInfo.resetAutoConfig) { action = .reset }
                row("Set from history", BoostSettingInfo.rerunAutoConfig) { action = .rerun }
                row("Redo first set-up", BoostSettingInfo.redoFirstSetup, role: .destructive) { confirmingRedo = true }
                    .confirmationDialog(
                        "Redo Boost's first set-up?", isPresented: $confirmingRedo, titleVisibility: .visible
                    ) {
                        Button("Redo first set-up", role: .destructive) { redoResult = state.redoBoostFirstSetup() }
                    } message: {
                        Text(
                            "Boost's auto-config settings go back to their factory defaults until the next loop sets them from your history."
                        )
                    }
                ForEach(redoResult, id: \.self) { Text($0).font(.footnote) }
            }
        }
        .sheet(item: $action) { action in
            switch action {
            case .update: BoostAutoConfigRunView(state: state)
            case .reset: BoostAutoConfigActionView(texts: .reset) { await state.boostAutoConfigReset(apply: $0) }
            case .rerun: BoostAutoConfigActionView(texts: .rerun) { await state.boostAutoConfigRerun(apply: $0) }
            }
        }
    }

    /// The weekly check counts from the last check, not from a Set from history.
    private var nextRun: String {
        guard state.boostMode == .active else { return String(localized: "Only with Boost Active") }
        let last = BoostRedriveStore.lastRedriveMs
        let next = Date(timeIntervalSince1970: last / 1000).addingTimeInterval(BoostRedriveStore.interval)
        return last > 0 && next > Date()
            ? next.formatted(date: .abbreviated, time: .omitted) : String(localized: "With the next loop")
    }

    private func row(
        _ title: LocalizedStringResource, _ info: LocalizedStringResource, role: ButtonRole? = nil,
        _ run: @escaping () -> Void
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Button(role: role, action: run) { Text(title).frame(maxWidth: .infinity, alignment: .leading) }
                .buttonStyle(.borderless)
            BoostInfoText(info)
        }
        .boostSearchTarget(title, true)
    }

    @ViewBuilder private var managed: some View {
        value("Aggression", state.boostV5Aggression.rounded(toPlaces: 2).formatted())
        value("Hypo Caution", state.boostV5HypoCaution.rounded(toPlaces: 2).formatted())
        value("Meal dose cap, confirmed", units(state.boostV5ConfirmedCapU))
        value("Meal dose cap, committed", units(state.boostV5CommittedCapU))
        value("Hourly SMB cap", units(state.boostCumulativeSmbCap60Min))
        value("Standard dose cap", units(state.boostBolus))
        value("Early primer ceiling", units(state.boostV5PrimerCapU))
        value("Fast-carb confirm", onOff(state.boostV5FastCarbConfirm))
        value("Confirm sooner", onOff(state.boostV5AggressiveEarlyConfirm))
        value("High-glucose hold", onOff(state.boostV5VelocityBudgetActive))
    }

    private func value(_ title: LocalizedStringKey, _ value: String) -> some View {
        LabeledContent(title, value: value).font(.footnote).monospacedDigit()
    }

    private func units(_ amount: Decimal) -> String {
        "\(amount.rounded(toPlaces: 2).formatted(.insulin)) " + String(localized: "U", comment: "Insulin unit abbreviation")
    }

    private func onOff(_ isOn: Bool) -> String { isOn ? String(localized: "On") : String(localized: "Off") }
}

/// One run: when, what started it, and each setting's old and new value.
private struct BoostAutoConfigHistoryRow: View {
    let entry: BoostAutoConfigHistory.Entry

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(source).fontWeight(.semibold)
                Spacer()
                Text(entry.date.formatted(date: .abbreviated, time: .shortened)).foregroundStyle(.secondary)
            }
            if entry.changes.isEmpty { Text("No change").foregroundStyle(.secondary) }
            ForEach(entry.changes, id: \.setting) { change in
                LabeledContent(title(change), value: "\(value(change, change.old)) → \(value(change, change.new))")
            }
        }
        .font(.footnote)
        .monospacedDigit()
    }

    private var source: LocalizedStringResource {
        switch entry.source {
        case .firstSetup: "First set-up"
        case .weekly: "Weekly check"
        case .updateNow: "Update now"
        case .reset: "Reset raised values"
        case .setFromHistory: "Set from history"
        case .redoFirstSetup: "Redo first set-up"
        }
    }

    private func title(_ change: BoostAutoConfigHistory.Change) -> String {
        BoostAutoConfigKnob(rawValue: change.setting).map(BaseAPSManager.boostKnobTitle)
            ?? String(localized: "Split meal dose: release above")
    }

    private func value(_ change: BoostAutoConfigHistory.Change, _ value: Double) -> String {
        guard let knob = BoostAutoConfigKnob(rawValue: change.setting) else { return value.formatted(.wholePercent) }
        if BoostAutoConfigKnob.booleanKnobs.contains(knob) {
            return value > 0.5 ? String(localized: "On") : String(localized: "Off")
        }
        let number = value.formatted(.number.precision(.fractionLength(2)))
        return knob == .aggression || knob == .hypoCaution
            ? number : number + " " + String(localized: "U", comment: "Insulin unit abbreviation")
    }
}

/// Reset raised values and Set from history (AAPS 6.3.4 AutoConfigActionScreen): every managed setting now and
/// after, written only once the person confirms.
private struct BoostAutoConfigActionView: View {
    struct Texts {
        let title: LocalizedStringResource
        let intro: LocalizedStringResource
        let apply: LocalizedStringResource
        let confirmTitle: LocalizedStringResource
        let confirm: LocalizedStringResource
        let done: LocalizedStringResource

        static let reset = Texts(
            title: "Reset raised values",
            intro: "Every managed setting that gives more insulin than its default, raised by you or by auto-config, goes back to its default. Lowered settings stay. Nothing changes until you tap Reset. Export your settings first if you may want your current values back.",
            apply: "Reset",
            confirmTitle: "Reset raised values to the defaults?",
            confirm: "Every raised value goes back to its default. Boost doses with these values from the next loop.",
            done: "Done. Raised values are back at their defaults; the old values are in the Now column. You can now use Set from history."
        )
        static let rerun = Texts(
            title: "Set from history",
            intro: "Every managed setting that is at its default is set from your last 14 days. The others stay, except an Hourly SMB cap that auto-config set, which follows the new caps. While you go low more often than auto-config's limit, the meal caps and the Hourly SMB cap are not raised from their defaults; the Standard dose cap and the primer are. Max IOB and Boost max IOB do not change. Nothing changes until you tap Apply.",
            apply: "Apply",
            confirmTitle: "Set these from your history?",
            confirm: "The settings at their default are replaced by the new values. Boost doses with them from the next loop.",
            done: "Done. Boost now uses the new values; the old values are in the Now column."
        )
    }

    let texts: Texts
    let run: (Bool) async -> BoostAutoConfigAction

    @Environment(\.dismiss) private var dismiss
    @State private var result: BoostAutoConfigAction?
    @State private var working = false
    @State private var confirming = false

    private var rows: [BoostAutoConfigRow] {
        switch result {
        case let .nothingToReset(rows),
             let .ready(rows, _): return rows
        default: return []
        }
    }

    private var applied: Bool { if case .ready(_, applied: true) = result { return true } else { return false } }

    private var canApply: Bool {
        switch result {
        case .nothingToReset,
             .ready(_, applied: false): return !working
        default: return false
        }
    }

    private var message: String? {
        switch result {
        case nil: return String(localized: "Reading your settings…")
        case .nothingToReset: return String(
                localized: "No setting is above its default, so Reset changes no value. Tapping Reset still records a reset, which lets you use Set from history straight away."
            )
        case let .notAllowedYet(days): return String(
                localized: "Set from history is allowed straight after Reset raised values, while no setting is above its default, or 5 days after auto-config last ran. Days since it last ran: \(days)."
            )
        case .notActive: return String(localized: "Auto-config runs only with Boost Active.")
        case let .tooLittleHistory(days, readings): return String(
                localized: "There is not enough history yet: \(days) of \(BoostV5AutoConfig.minDays) days and \(readings) of \(BoostV5AutoConfig.minBgReadings) glucose readings. Nothing was changed."
            )
        case .busy: return String(localized: "Auto-config is running now. Try again in a minute. Nothing was changed.")
        case .failed: return String(localized: "This did not finish. Check the managed settings on the Auto-Config page.")
        case .ready(_, applied: true): return String(localized: texts.done)
        case .ready: return nil
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section(footer: Text(texts.intro)) {
                    if let message { Text(message).font(.footnote) }
                    Button { confirming = true } label: { working ? Text("Working…") : Text(texts.apply) }
                        .disabled(!canApply)
                }
                if !rows.isEmpty {
                    Section(
                        header: HStack { Text("Setting")
                            Spacer()
                            Text("Now")
                            Text("New").frame(width: 56, alignment: .trailing) },
                        footer: rows
                            .contains(where: \.held) ? Text("* Not raised, because of time low in the last 14 days.") : nil
                    ) {
                        ForEach(rows, id: \.title) { row in
                            HStack {
                                Text(row.title).font(.footnote)
                                Spacer()
                                Text(row.now).font(.footnote).foregroundStyle(.secondary)
                                Text(row.held ? row.new + " *" : row.new).font(.footnote)
                                    .fontWeight(row.now == row.new ? .regular : .semibold)
                                    .frame(width: 56, alignment: .trailing)
                            }
                        }
                    }
                }
            }
            .navigationTitle(Text(texts.title))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(applied ? "Done" : "Close") { dismiss() } }
            }
            .alert(Text(texts.confirmTitle), isPresented: $confirming) {
                Button("Cancel", role: .cancel) {}
                Button {
                    working = true
                    Task {
                        result = await run(true)
                        working = false
                    }
                } label: { Text(texts.apply) }
            } message: { Text(texts.confirm) }
            .task { result = await run(false) }
        }
    }
}

/// Update now. The override is off each time the sheet opens and applies to that run only.
private struct BoostAutoConfigRunView: View {
    @ObservedObject var state: Settings.StateModel

    @Environment(\.dismiss) private var dismiss
    @State private var overrideHypoProtections = false
    @State private var running = false
    @State private var result: [String]?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    BoostToggleRow(
                        title: "Override hypo protections", info: BoostSettingInfo.overrideHypoProtections,
                        isOn: $overrideHypoProtections, searchable: false
                    )
                    .disabled(running)
                    Button(running ? "Running…" : "Update now") {
                        running = true
                        Task {
                            result = await state.runBoostAutoConfigNow(overrideHypoProtections: overrideHypoProtections)
                            running = false
                        }
                    }
                    .disabled(running)
                }
                if let result {
                    Section(header: Text("Result")) {
                        ForEach(Array(result.enumerated()), id: \.offset) { _, line in
                            Text(line).font(.footnote)
                        }
                    }
                }
            }
            .navigationTitle("Auto-Config")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } }
            }
        }
    }
}
