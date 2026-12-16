import SwiftUI
import Swinject

/// Boost's settings, under Algorithm: the mode, what the last loop did, the two settings that change its strength,
/// and a page for each part of it. The line under a link shows that part's current state.
struct BoostSettingsView: BaseView {
    let resolver: Resolver

    @ObservedObject var state: Settings.StateModel

    var body: some View {
        BoostPageForm(title: "Boost") {
            Section(footer: Text(modeFooter)) {
                Picker("Boost Mode", selection: $state.boostMode) {
                    ForEach(BoostMode.allCases) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                .boostSearchTarget("Boost Mode", true)
            }

            if state.boostMode != .off {
                Section {
                    link("Last Boost Run", "waveform.path.ecg", lastRun) { BoostLastRunView(state: state) }
                        .boostSearchTarget("Last Boost Run", true)
                }

                Section(header: Text("Strength")) {
                    BoostSliderRow(
                        title: "Aggression", info: BoostSettingInfo.aggression,
                        value: $state.boostV5Aggression, range: 0.7 ... 1.6, defaultValue: 1,
                        low: "Gentler", high: "Stronger", badge: .autoConfig
                    )
                    BoostSliderRow(
                        title: "Hypo Caution", info: BoostSettingInfo.hypoCaution,
                        value: $state.boostV5HypoCaution, range: 1 ... 2, defaultValue: 1,
                        low: "Normal", high: "More careful", badge: .autoConfig
                    )
                }

                Section(header: Text("Daily Life")) {
                    page(.meals, meals)
                    page(.exercise, exercise)
                    page(.night, night)
                }

                Section(header: Text("Set-Up")) {
                    page(.doseLimits, doseLimits)
                    page(.stepsAndHeartRate, stepsAndHeartRate)
                    page(.autoConfig, autoConfig)
                    page(.expert, String(localized: "Sensitivity, base engine, brakes"))
                }
            }
        }
        // Wire the StateModel to the resolver so subscribe() runs and the Boost bindings persist to preferences.
        // Without it, edits update the in-memory values but are never written back and revert on navigation.
        .onAppear(perform: configureView)
    }

    private func page(_ page: BoostPage, _ summary: String) -> some View {
        link(page.title, page.icon, summary) { page.view(state) }
    }

    private func link(
        _ title: LocalizedStringResource, _ icon: String, _ summary: String, @ViewBuilder to destination: () -> some View
    ) -> some View {
        NavigationLink(destination: destination()) {
            Label {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                    Text(summary).font(.caption).foregroundStyle(.secondary)
                }
            } icon: { Image(systemName: icon) }
        }
    }

    private var modeFooter: String {
        switch state.boostMode {
        case .off: String(localized: "Off: stock Trio only.")
        case .shadow: String(localized: "Shadow: Boost runs and logs what it would dose without changing dosing.")
        case .active: String(localized: "Active: Boost drives the SMB.")
        }
    }

    // MARK: Summaries

    private func joined(_ parts: String?...) -> String { parts.compactMap { $0 }.joined(separator: " · ") }

    private func units(_ amount: Decimal) -> String {
        "\(amount.rounded(toPlaces: 2).formatted(.insulin)) " + String(localized: "U", comment: "Insulin unit abbreviation")
    }

    private var lastRun: String {
        guard let entry = BoostCycleLog.last else { return String(localized: "No run yet") }
        return joined(
            entry.t.formatted(date: Calendar.current.isDateInToday(entry.t) ? .omitted : .abbreviated, time: .shortened),
            BoostRecord.phaseWords(state: entry.v5State, gateOpen: entry.gate ?? "open" == "open", closedBy: entry.gate),
            entry.mode == "active" ? units(Decimal(entry.smb)) : nil
        )
    }

    private var meals: String {
        joined(
            state.boostV6PreMealEnabled
                ? String(localized: "Pre-meal target \(state.boostV6PreMealTargetMgdl.formatted(for: state.units))")
                : String(localized: "Pre-meal target off"),
            state.boostV5PrimerCapU > 0
                ? String(localized: "Primer up to \(units(state.boostV5PrimerCapU))") : String(localized: "Primer off")
        )
    }

    private var exercise: String {
        joined(
            state.boostPreWorkoutEnabled
                ? String(localized: "Pre-workout target \(state.boostPreWorkoutTarget.formatted(for: state.units))")
                : String(localized: "Pre-workout target off"),
            state.boostPostExerciseEnabled ? String(localized: "Recovery on") : String(localized: "Recovery off")
        )
    }

    private var night: String {
        joined(
            BoostClock.text(BoostClock.minutes(state.boostNightModeStartHour)) + "–" +
                BoostClock.text(BoostClock.minutes(state.boostNightModeEndHour)),
            state.boostNightModeEnabled ? String(localized: "No SMBs near target") : nil
        )
    }

    private var doseLimits: String {
        joined(
            String(localized: "Max IOB \(units(state.boostMaxIOB))"),
            state.boostCumulativeSmbCap60Min > 0
                ? String(localized: "\(units(state.boostCumulativeSmbCap60Min)) per hour") : String(localized: "No hourly cap")
        )
    }

    private var stepsAndHeartRate: String {
        joined(
            state.boostHealthStepThresholds
                ? String(localized: "Steps from Apple Health") : String(localized: "Steps set by hand"),
            state.boostHrIntegrationEnabled ? String(localized: "Heart rate on") : String(localized: "Heart rate off")
        )
    }

    private var autoConfig: String {
        guard let last = BoostAutoConfigPage.lastRun else { return String(localized: "Not run yet") }
        return String(localized: "Last run \(last.formatted(date: .abbreviated, time: .omitted))")
    }
}

/// The pages behind the Boost screen.
enum BoostPage: Hashable {
    case meals
    case exercise
    case night
    case doseLimits
    case stepsAndHeartRate
    case autoConfig
    case expert

    var title: LocalizedStringResource {
        switch self {
        case .meals: "Meals"
        case .exercise: "Exercise"
        case .night: "Night & Sleep"
        case .doseLimits: "Dose Limits"
        case .stepsAndHeartRate: "Steps & Heart Rate"
        case .autoConfig: "Auto-Config"
        case .expert: "Expert"
        }
    }

    var icon: String {
        switch self {
        case .meals: "fork.knife"
        case .exercise: "figure.run"
        case .night: "moon.zzz"
        case .doseLimits: "gauge.with.dots.needle.67percent"
        case .stepsAndHeartRate: "heart.text.square"
        case .autoConfig: "wand.and.stars"
        case .expert: "slider.horizontal.3"
        }
    }

    /// Views of their own that observe the state model: a destination built inline in the link is not redrawn when
    /// the model changes.
    @ViewBuilder func view(_ state: Settings.StateModel) -> some View {
        switch self {
        case .meals: BoostMealsPage(state: state)
        case .exercise: BoostExercisePage(state: state)
        case .night: BoostNightPage(state: state)
        case .doseLimits: BoostDoseLimitsPage(state: state)
        case .stepsAndHeartRate: BoostStepsAndHeartRatePage(state: state)
        case .autoConfig: BoostAutoConfigPage(state: state)
        case .expert: BoostExpertPage(state: state)
        }
    }
}

/// A page opened from the settings search, with a state model of its own.
struct BoostPageRootView: BaseView {
    let resolver: Resolver
    let page: BoostPage
    @StateObject var state = Settings.StateModel()

    var body: some View {
        page.view(state).onAppear(perform: configureView)
    }
}

/// The look of every Boost page, and the scroll to a searched setting.
struct BoostPageForm<Content: View>: View {
    let title: LocalizedStringResource
    @ViewBuilder let content: Content

    @Environment(\.colorScheme) private var colorScheme
    @Environment(AppState.self) private var appState

    var body: some View {
        Form {
            Group { content }.listRowBackground(Color.chart)
        }
        .settingsHighlightScroll()
        .scrollContentBackground(.hidden)
        .background(appState.trioBackgroundColor(for: colorScheme).ignoresSafeArea())
        .navigationTitle(Text(title))
        .navigationBarTitleDisplayMode(.automatic)
    }
}
