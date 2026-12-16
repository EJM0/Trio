import SwiftUI

/// The override and temp target picker, shared by Trio on Watch (`LoanAdjustmentSheet`) and the companion mode
/// (`PhoneAdjustmentSheet`): what runs, a button to stop it, and the presets to start. Both ask before acting.
struct AdjustmentPickerView: View {
    enum Kind {
        case override
        case tempTarget
    }

    struct Running {
        var name: String
        var detail: String
    }

    let kind: Kind
    let running: Running?
    let presets: [TrioOnWatchStatus.Preset]
    var note: String?
    /// The result to show, or nil when the caller shows the outcome itself.
    let stop: @MainActor() async -> ActionResult?
    let start: @MainActor(TrioOnWatchStatus.Preset) async -> ActionResult?

    @State private var showingStopConfirmation = false
    @State private var presetToStart: TrioOnWatchStatus.Preset?
    @State private var result: ActionResult?

    private static let runningGradient = LinearGradient(
        colors: [
            Color(red: 0.262745098, green: 0.7333333333, blue: 0.9137254902), // #43BBE9
            Color(red: 0.3411764706, green: 0.6666666667, blue: 0.9254901961) // #57AAEC
        ],
        startPoint: .leading,
        endPoint: .trailing
    )

    /// The running preset has its own row on top.
    private var startablePresets: [TrioOnWatchStatus.Preset] {
        presets.filter { $0.name != running?.name }
    }

    var body: some View {
        List {
            if let running {
                VStack(alignment: .leading) {
                    Text(running.name).font(.headline)
                    Text(running.detail).font(.footnote)
                }
                .accessibilityElement(children: .combine)
                .listRowBackground(rowBackground(Self.runningGradient))

                Button(kind == .override ? String(localized: "Stop Override") : String(localized: "Stop Temp Target")) {
                    showingStopConfirmation = true
                }
                .listRowBackground(rowBackground(Color.loopRed))
                .confirmationDialog(
                    kind == .override
                        ? String(localized: "Override to Stop")
                        : String(localized: "Temp Target to Stop"),
                    isPresented: $showingStopConfirmation,
                    titleVisibility: .visible
                ) {
                    Button(String(localized: "Stop"), role: .destructive) {
                        Task { result = await stop() }
                    }
                    Button(String(localized: "Cancel", comment: "Cancel button"), role: .cancel) {}
                } message: {
                    Text(
                        kind == .override
                            ? "Stop the Override \"\(running.name)\"?"
                            : "Stop the Temp Target \"\(running.name)\"?"
                    )
                }
            } else {
                Text(
                    kind == .override
                        ? String(localized: "No override is running.", comment: "Watch: nothing running")
                        : String(localized: "No temp target is running.", comment: "Watch: nothing running")
                )
                .font(.footnote)
            }

            if !startablePresets.isEmpty {
                Section {
                    ForEach(startablePresets) { preset in
                        Button(preset.name) { presetToStart = preset }
                    }
                } header: {
                    Text(kind == .override ? String(localized: "Start an Override") : String(localized: "Start a Temp Target"))
                }
            }

            if let note {
                Text(note)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .confirmationDialog(
            presetToStart.map {
                kind == .override ? String(localized: "Start the Override \"\($0.name)\"?")
                    : String(localized: "Start the Temp Target \"\($0.name)\"?")
            } ?? "",
            isPresented: Binding(get: { presetToStart != nil }, set: { if !$0 { presetToStart = nil } }),
            titleVisibility: .visible,
            presenting: presetToStart
        ) { preset in
            Button(String(localized: "Start")) {
                Task { result = await start(preset) }
            }
            Button(String(localized: "Cancel", comment: "Cancel button"), role: .cancel) {}
        }
        .fullScreenCover(item: $result) { shown in
            ActionResultView(result: shown) { result = nil }
        }
    }

    private func rowBackground(_ fill: some ShapeStyle) -> some View {
        RoundedRectangle(cornerRadius: 8).fill(fill.opacity(0.35))
    }
}

/// The picker in companion mode: the phone starts and stops, and its answer shows on the acknowledgement screen.
struct PhoneAdjustmentSheet: View {
    let kind: AdjustmentPickerView.Kind
    let state: WatchState
    /// Called after a request is sent: dismisses the sheet and shows the acknowledgement screen.
    let onRequestSent: () -> Void

    private var presets: [(name: String, isEnabled: Bool)] {
        kind == .override
            ? state.overridePresets.map { ($0.name, $0.isEnabled) }
            : state.tempTargetPresets.map { ($0.name, $0.isEnabled) }
    }

    private var emptyNote: String {
        kind == .override ? String(localized: "No Override Presets") : String(localized: "No Temp Target Presets")
    }

    var body: some View {
        AdjustmentPickerView(
            kind: kind,
            running: presets.first { $0.isEnabled }.map { .init(name: $0.name, detail: String(localized: "is running")) },
            presets: presets.map { .init(id: $0.name, name: $0.name) },
            note: presets.isEmpty ? emptyNote : nil,
            stop: {
                if kind == .override { state.sendCancelOverrideRequest() } else { state.sendCancelTempTargetRequest() }
                onRequestSent()
                return nil
            },
            start: { preset in
                if kind == .override {
                    state.sendActivateOverrideRequest(presetName: preset.name)
                } else {
                    state.sendActivateTempTargetRequest(presetName: preset.name)
                }
                onRequestSent()
                return nil
            }
        )
    }
}
