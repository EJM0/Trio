import SwiftUI

/// Boost overview and entry point to its focused settings and diagnostics pages.
struct BoostShadowView: View {
    @AppStorage(BoostShadow.enabledKey) private var enabled = true
    @AppStorage(BoostShadow.brakeKey) private var brake = false
    @AppStorage(BoostAdaptive.Key.nightMode) private var nightMode = false
    @AppStorage(BoostAdaptive.Key.rebound) private var rebound = false
    @AppStorage(BoostAdaptive.Key.recovery) private var recovery = false
    @AppStorage(BoostActivity.Settings.Key.enabled) private var activityEnabled = false
    @AppStorage(BoostV6.Knobs.Key.dosing) private var activeDosing = false

    @State private var entries: [BoostShadow.Entry] = []
    @State private var logSize = 0
    @State private var autoConfig: BoostAutoConfig.Operative?

    private static let day = 288

    var body: some View {
        BoostSettingsForm("Boost") {
            Section {
                Toggle("Boost", isOn: $enabled)
            } footer: {
                Text("Boost scores each loop and records its results. Dosing options below are off unless enabled.")
            }
            .listRowBackground(Color.chart)

            Section {
                if let latest = entries.last {
                    row("Latest", latest.date.formatted(date: .omitted, time: .shortened))
                    row("Hypo Risk", BoostShadow.Scores.percent(latest.scores.hypoRisk))
                    row(
                        brake ? "SMB Scaled To" : "SMB Would Be Scaled To",
                        BoostShadow.Scores.percent(latest.scores.smbScale)
                    )
                } else {
                    Text("No Loop Data")
                        .foregroundStyle(.secondary)
                }
                row("Loops", "\(entries.count)")
            } header: {
                Text("Last 24 Hours")
            }
            .listRowBackground(Color.chart)

            Section {
                navigationRow("Dosing", onOff(brake || nightMode || rebound || recovery), to: .boostDosing)
                navigationRow("Activity and Sleep", onOff(activityEnabled), to: .boostActivity)
                navigationRow("Advanced Settings", "", to: .boostAdvanced)
            } header: {
                Text("Settings")
            }
            .listRowBackground(Color.chart)

            Section {
                navigationRow("Active Dosing", onOff(activeDosing), to: .boostV5)
                navigationRow(
                    "V5 Auto-Config",
                    autoConfig?.updatedAt.formatted(date: .abbreviated, time: .omitted) ?? "–",
                    to: .boostAutoConfig
                )
            } header: {
                Text("V5")
            }
            .listRowBackground(Color.chart)

            Section {
                navigationRow(
                    "Log",
                    logSize.formatted(.byteCount(style: .file)),
                    to: .boostDiagnostics
                )
            } header: {
                Text("Data")
            }
            .listRowBackground(Color.chart)
        }
        .task { await load() }
        .refreshable { await load() }
    }

    private func navigationRow(_ title: LocalizedStringKey, _ value: String, to screen: Screen) -> some View {
        NavigationLink(value: screen) {
            HStack {
                Text(title)
                Spacer(minLength: 12)
                Text(value)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
        }
    }

    private func row(_ title: LocalizedStringKey, _ value: String) -> some View {
        HStack {
            Text(title)
            Spacer()
            Text(value).foregroundStyle(.secondary)
        }
    }

    private func onOff(_ value: Bool) -> String {
        value ? String(localized: "On") : String(localized: "Off")
    }

    private func load() async {
        let since = Date().addingTimeInterval(-24 * 60 * 60)
        entries = await BoostShadow.shared.entries(limit: Self.day * 2).filter { $0.date >= since }
        logSize = await BoostShadow.shared.logSize()
        autoConfig = await BoostAutoConfigStore.shared.operative
    }
}
