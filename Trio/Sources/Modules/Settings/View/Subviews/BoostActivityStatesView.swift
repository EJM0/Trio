import SwiftUI

/// What Boost's activity states do to insulin and the target, and the person's own states.
struct BoostActivityStatesView: View {
    @ObservedObject var state: Settings.StateModel

    @Environment(\.colorScheme) var colorScheme
    @Environment(AppState.self) var appState

    var body: some View {
        Form {
            Section {
                BoostToggleRow(
                    title: "Use activity targets",
                    info: "On, a state raises Boost's glucose target to the one set for it, on top of its percentage. It only raises, and a temp or override target you set stands. Off, only the percentages change insulin. Boost Active only.",
                    isOn: $state.boostActivityTargetsEnabled
                )
            }
            .listRowBackground(Color.chart)

            Section(
                header: Text("Your States"),
                footer: Text(
                    "The first one that fits replaces the built-in state. Drag to change the order, swipe to delete. They can lower insulin, not raise it."
                )
            ) {
                ForEach(state.boostCustomActivities) { activity in
                    NavigationLink {
                        BoostCustomActivityView(state: state, id: activity.id)
                    } label: {
                        row(
                            activity.name.isEmpty ? String(localized: "Unnamed") : activity.name,
                            activity.percent,
                            activity.target,
                            note: activity.hasCondition ? nil : String(localized: "Never applies: no condition set")
                        )
                    }
                }
                .onDelete { state.boostCustomActivities.remove(atOffsets: $0) }
                .onMove { state.boostCustomActivities.move(fromOffsets: $0, toOffset: $1) }
                Menu {
                    Button("Walking") { add(String(localized: "Walking"), .walking) }
                    Button("Cycling") { add(String(localized: "Cycling"), .cycling) }
                    Button("Running") { add(String(localized: "Running"), .running) }
                    Button("Other") { add(String(localized: "New state"), nil) }
                } label: { Label("Add State", systemImage: "plus") }
            }
            .listRowBackground(Color.chart)

            Section(header: Text("Built-In States")) {
                builtIn(
                    "Active", "Many steps, or running or cycling.",
                    $state.boostActivityPct, 30 ... 150, $state.boostActivityTarget
                )
                builtIn(
                    "Vigorous exercise", "Active with a high heart rate. Needs HR integration.",
                    $state.boostVigorousPct, 30 ... 150, $state.boostVigorousTarget
                )
                builtIn(
                    "Strength training", "High heart rate with few steps. Needs HR integration.",
                    $state.boostStrengthPct, 30 ... 100, $state.boostStrengthTarget
                )
                builtIn(
                    "Inactive", "Few steps in the last hour. Above 100 % adds insulin.",
                    $state.boostInactivityPct, 100 ... 200, nil
                )
            }
            .listRowBackground(Color.chart)
        }
        .scrollContentBackground(.hidden)
        .background(appState.trioBackgroundColor(for: colorScheme))
        .navigationTitle("Activity States")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { if !state.boostCustomActivities.isEmpty { EditButton() } }
    }

    private func add(_ name: String, _ motion: BoostMotion?) {
        state.boostCustomActivities.append(CustomActivity(name: name, motion: motion))
    }

    private func builtIn(
        _ title: LocalizedStringKey, _ info: LocalizedStringKey, _ percent: Binding<Decimal>,
        _ range: ClosedRange<Double>, _ target: Binding<Decimal>?
    ) -> some View {
        DisclosureGroup {
            Text(info).font(.footnote).foregroundStyle(.secondary)
            BoostSliderRow(
                title: String(localized: "Profile %"), info: "Below 100 lowers insulin, above raises it.",
                value: percent, range: range, step: 5
            )
            if let target {
                BoostGlucoseSliderRow(
                    title: String(localized: "Target"), info: targetInfo, valueMgdl: target, rangeMgdl: 80 ... 200,
                    units: state.units
                )
                .disabled(!state.boostActivityTargetsEnabled)
            }
        } label: { row(title, percent.wrappedValue, target?.wrappedValue ?? 0) }
    }

    private var targetInfo: String {
        state.boostActivityTargetsEnabled
            ? String(localized: "Used when it is above your normal target.")
            : String(localized: "Not used while activity targets are off.")
    }

    private func row(_ title: LocalizedStringKey, _ percent: Decimal, _ target: Decimal) -> some View {
        row(Text(title), percent, target, note: nil)
    }

    private func row(_ title: String, _ percent: Decimal, _ target: Decimal, note: String?) -> some View {
        row(Text(verbatim: title), percent, target, note: note)
    }

    private func row(_ title: Text, _ percent: Decimal, _ target: Decimal, note: String?) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                title
                Spacer()
                Text(effect(percent, target)).foregroundStyle(.secondary).monospacedDigit()
            }
            if let note { Text(note).font(.caption).foregroundStyle(.orange) }
        }
    }

    private func effect(_ percent: Decimal, _ target: Decimal) -> String {
        let share = "\(Int(truncating: percent as NSDecimalNumber)) %"
        guard state.boostActivityTargetsEnabled, target > 0 else { return share }
        return share + " · " + (state.units == .mmolL ? "\(target.asMmolL)" : "\(Int(truncating: target as NSDecimalNumber))")
    }
}

/// One of the person's own states: when it applies and what it does.
private struct BoostCustomActivityView: View {
    @ObservedObject var state: Settings.StateModel
    let id: UUID

    @Environment(\.colorScheme) var colorScheme
    @Environment(AppState.self) var appState

    /// By id, not by index: the list can change while this is open.
    private var activity: Binding<CustomActivity> {
        Binding(
            get: { state.boostCustomActivities.first { $0.id == id } ?? CustomActivity(name: "") },
            set: { new in
                guard let index = state.boostCustomActivities.firstIndex(where: { $0.id == id }) else { return }
                state.boostCustomActivities[index] = new
            }
        )
    }

    var body: some View {
        Form {
            Section { TextField("Name", text: activity.name) }
                .listRowBackground(Color.chart)

            Section(
                header: Text("Applies When"),
                footer: Text(
                    activity.wrappedValue.hasCondition
                        ? "All of these must hold. Never while asleep."
                        : "Set a motion, steps or a lowest heart rate, or this state never applies."
                )
            ) {
                Picker("Motion", selection: activity.motion) {
                    Text("Any").tag(BoostMotion?.none)
                    Text("Walking").tag(BoostMotion?.some(.walking))
                    Text("Running").tag(BoostMotion?.some(.running))
                    Text("Cycling").tag(BoostMotion?.some(.cycling))
                    Text("Driving").tag(BoostMotion?.some(.automotive))
                }
                BoostSliderRow(
                    title: String(localized: "Steps / 15 min, at least"), info: "0: any.",
                    value: activity.minSteps15, range: 0 ... 2000, step: 25
                )
                BoostSliderRow(
                    title: String(localized: "Heart rate, at least"), info: "Average of the last 15 min. 0: any.",
                    value: activity.minHr, range: 0 ... 200, step: 5
                )
                BoostSliderRow(
                    title: String(localized: "Heart rate, at most"),
                    info: "0: any. Above it the built-in states apply, so a hard walk still counts as exercise.",
                    value: activity.maxHr, range: 0 ... 200, step: 5
                )
            }
            .listRowBackground(Color.chart)

            Section(header: Text("Effect")) {
                BoostSliderRow(
                    title: String(localized: "Profile %"), info: "Below 100 lowers insulin.",
                    value: activity.percent, range: 30 ... 100, step: 5
                )
                BoostGlucoseSliderRow(
                    title: String(localized: "Target"),
                    info: state.boostActivityTargetsEnabled
                        ? String(localized: "Used when it is above your normal target.")
                        : String(localized: "Not used while activity targets are off."),
                    valueMgdl: activity.target, rangeMgdl: 80 ... 200, units: state.units
                )
                .disabled(!state.boostActivityTargetsEnabled)
                BoostToggleRow(
                    title: String(localized: "Counts as exercise"),
                    info: "Holds back meal detection and the pre-meal target, and starts the recovery after exercise when it ends.",
                    isOn: activity.isExercise
                )
            }
            .listRowBackground(Color.chart)
        }
        .scrollContentBackground(.hidden)
        .background(appState.trioBackgroundColor(for: colorScheme))
        .navigationTitle(activity.wrappedValue.name)
        .navigationBarTitleDisplayMode(.inline)
    }
}
