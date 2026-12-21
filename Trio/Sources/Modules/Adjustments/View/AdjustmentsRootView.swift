import CoreData
import SwiftUI
import Swinject

extension Adjustments {
    struct RootView: BaseView {
        let resolver: Resolver
        @State var state = StateModel()
        @State var isEditing = false
        @State var watchHasPump = false
        @State var showOverrideCreationSheet = false
        @State var showTempTargetCreationSheet = false
        @State var showingDetail = false
        @State var showOverrideCheckmark: Bool = false
        @State var showTempTargetCheckmark: Bool = false
        @State var selectedOverridePresetID: String?
        @State var selectedTempTargetPresetID: String?
        @State var selectedOverride: OverrideStored?
        @State var selectedTempTarget: TempTargetStored?
        @State var overrideToDelete: OverrideStored?
        @State var tempTargetToDelete: TempTargetStored?
        @State var isPromptPresented = false
        @State var isRemoveAlertPresented = false
        @State var removeAlert: Alert?
        @State var isEditingTT = false
        @State var showCancelOverrideConfirmDialog = false
        @State var showCancelTempTargetConfirmDialog = false
        @State var pendingPresetActivation: PendingPresetActivation?
        @State private var watchResult: String?

        private var shouldDisplayStickyOverrideStopButton: Bool {
            // while Apple Watch loops, only the watch stops an adjustment
            !watchHasPump && state.isOverrideEnabled && state.activeOverrideName.isNotEmpty
        }

        private var shouldDisplayStickyTempTargetStopButton: Bool {
            !watchHasPump && state.isTempTargetEnabled && state.activeTempTargetName.isNotEmpty
        }

        @Environment(\.colorScheme) var colorScheme
        @Environment(AppState.self) var appState

        var body: some View {
            tempTargetDeleteConfirmation(overrideDeleteConfirmation(mainContent))
        }

        private var mainContent: some View {
            ZStack(alignment: .center, content: {
                VStack {
                    Picker("Adjustment Tabs", selection: $state.selectedTab) {
                        ForEach(Adjustments.Tab.allCases, id: \.self) { tab in
                            Text(tab.name).tag(tab)
                        }
                    }
                    .pickerStyle(SegmentedPickerStyle())
                    .padding(.horizontal)

                    List {
                        if watchHasPump {
                            TrioOnWatchBlockedNote(message: TrioOnWatchBlockedNote.adjustments)
                        }
                        Group {
                            switch state.selectedTab {
                            case .overrides: overrides()
                            case .tempTargets: tempTargets() }
                        }
                    }
                    .scrollContentBackground(.hidden)
                    .safeAreaInset(edge: .bottom) {
                        if state.selectedTab == .overrides, shouldDisplayStickyOverrideStopButton {
                            stickyStopOverrideButton
                        } else if state.selectedTab == .tempTargets, shouldDisplayStickyTempTargetStopButton {
                            stickyStopTempTargetButton
                        }
                    }
                }
                .listSectionSpacing(10)
                .scrollContentBackground(.hidden)
                .background(appState.trioBackgroundColor(for: colorScheme).ignoresSafeArea())
                .onAppear(perform: configureView)
                .onAppear {
                    watchHasPump = resolver.resolve(WatchLoanGate.self)?.phoneMayCommandPump == false
                    #if DEBUG
                        if TrioOnWatchPhoneFixture.showsBlockedNotes { watchHasPump = true }
                    #endif
                }
                .navigationBarTitle("Adjustments")
                .alert(
                    String(localized: "Apple Watch", comment: "Adjustments during Trio on Watch: title of the watch's answer"),
                    isPresented: Binding(get: { watchResult != nil }, set: { if !$0 { watchResult = nil } }),
                    actions: { Button("OK") {} },
                    message: { Text(watchResult ?? "") }
                )
                .navigationBarTitleDisplayMode(.large)
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Group {
                            switch state.selectedTab {
                            case .overrides:
                                Button(action: {
                                    showOverrideCreationSheet = true
                                }, label: {
                                    HStack {
                                        Text("Add Override")
                                        Image(systemName: "plus")
                                    }
                                })
                            case .tempTargets:
                                Button(action: {
                                    showTempTargetCreationSheet = true
                                }, label: {
                                    HStack {
                                        Text("Add Temp Target")
                                        Image(systemName: "plus")
                                    }
                                })
                            }
                        }
                        .disabled(watchHasPump)
                    }
                }
                .sheet(isPresented: $state.showOverrideEditSheet, onDismiss: {
                    Task {
                        await state.resetStateVariables()
                        state.showOverrideEditSheet = false
                    }

                }) {
                    if let override = selectedOverride {
                        EditOverrideForm(overrideToEdit: override, state: state)
                    }
                }
                .sheet(isPresented: $showOverrideCreationSheet, onDismiss: {
                    Task {
                        await state.resetStateVariables()
                        showOverrideCreationSheet = false
                    }
                }) {
                    AddOverrideForm(state: state)
                }
                .sheet(isPresented: $showTempTargetCreationSheet, onDismiss: {
                    Task {
                        await state.resetTempTargetState()
                        showTempTargetCreationSheet = false
                    }
                }) {
                    AddTempTargetForm(state: state)
                }
                .sheet(isPresented: $state.showTempTargetEditSheet, onDismiss: {
                    Task {
                        await state.resetTempTargetState()
                        state.showTempTargetEditSheet = false
                    }

                }) {
                    if let tempTarget = selectedTempTarget {
                        EditTempTargetForm(tempTargetToEdit: tempTarget, state: state)
                    }
                }
                .glassActionSheet(
                    "Override to Stop",
                    message: Text("Stop the Override \"\(state.currentActiveOverride?.name ?? "")\"?"),
                    isPresented: $showCancelOverrideConfirmDialog,
                    actions: [
                        GlassSheetAction("Stop", role: .destructive) {
                            Task {
                                if watchHasPump {
                                    watchResult = await relayToWatch(.cancelOverride).failureText(for: .cancelOverride)
                                    return
                                }
                                // Save cancelled Override in OverrideRunStored Entity
                                // Cancel ALL active Override
                                info(.treatments, "Override stopped")
                                await state.disableAllActiveOverrides(createOverrideRunEntry: true)
                            }
                        }
                    ]
                )
                .glassActionSheet(
                    "Temp Target to Stop",
                    message: Text("Stop the Temp Target \"\(state.currentActiveTempTarget?.name ?? "")\"?"),
                    isPresented: $showCancelTempTargetConfirmDialog,
                    actions: [
                        GlassSheetAction("Stop", role: .destructive) {
                            Task {
                                if watchHasPump {
                                    watchResult = await relayToWatch(.cancelTempTarget).failureText(for: .cancelTempTarget)
                                    return
                                }
                                // Save cancelled Temp Targets in TempTargetRunStored Entity
                                // Cancel ALL active Temp Targets
                                info(.treatments, "Temp target stopped")
                                await state.disableAllActiveTempTargets(createTempTargetRunEntry: true)
                                // Update View
                                state.updateLatestTempTargetConfiguration()
                            }
                        }
                    ]
                )
                .glassActionSheet(
                    "Activate Preset",
                    message: pendingPresetActivation.map { Text($0.confirmationMessage) },
                    isPresented: presetActivationConfirmationBinding,
                    actions: [
                        GlassSheetAction("Activate") {
                            if let activation = pendingPresetActivation {
                                activatePreset(activation)
                            }
                        }
                    ],
                    onCancel: {
                        state.shouldDisplayPresetStartConfirmDialog = false
                        pendingPresetActivation = nil
                    }
                )
            }).background(appState.trioBackgroundColor(for: colorScheme))
        }

        var defaultText: some View {
            switch state.selectedTab {
            case .overrides:
                Section {} header: {
                    Text("Add Preset or Override by tapping 'Add Override +' in the top right-hand corner of the screen.")
                        .textCase(nil)
                        .foregroundStyle(.secondary)
                }
            case .tempTargets:
                Section {} header: {
                    Text(
                        "Add Preset or Temp Target by tapping 'Add Temp Target +' in the top right-hand corner of the screen."
                    )
                    .textCase(nil)
                    .foregroundStyle(.secondary)
                }
            }
        }

        var currentActiveAdjustment: some View {
            switch state.selectedTab {
            case .overrides:
                Section {
                    HStack {
                        Text("\(state.activeOverrideName) is running")

                        Spacer()
                        Image(systemName: "square.and.pencil")
                            .foregroundStyle(Color.primary)
                            .accessibilityHidden(true)
                    }
                    .contentShape(Rectangle())
                    .onTapGesture {
                        editActiveOverride()
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityHint(Text(String(localized: "Double tap to edit", comment: "Accessibility hint")))
                    .accessibilityAddTraits(.isButton)
                    .accessibilityAction { editActiveOverride() }
                }
                .listRowBackground(Color.purple.opacity(0.8))
            case .tempTargets:
                Section {
                    HStack {
                        Text("\(state.activeTempTargetName) is running")

                        Spacer()
                        Image(systemName: "square.and.pencil")
                            .foregroundStyle(Color.primary)
                            .accessibilityHidden(true)
                    }
                    .contentShape(Rectangle())
                    .onTapGesture {
                        editActiveTempTarget()
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityHint(Text(String(localized: "Double tap to edit", comment: "Accessibility hint")))
                    .accessibilityAddTraits(.isButton)
                    .accessibilityAction { editActiveTempTarget() }
                }
                .listRowBackground(Color.loopGreen.opacity(0.8))
            }
        }

        @ViewBuilder var stopAdjustmentButton: some View {
            switch state.selectedTab {
            case .overrides:
                Section {
                    Button(action: {
                        showCancelOverrideConfirmDialog = true
                    }, label: {
                        Text("Stop Override")
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                            .background(Color.red)
                            .clipShape(RoundedRectangle(cornerRadius: 10))
                    })
                        .buttonStyle(.plain)
                }
                .listRowBackground(Color.clear)
            case .tempTargets:
                Section {
                    Button(action: {
                        showCancelTempTargetConfirmDialog = true
                    }, label: {
                        Text("Stop Temp Target")
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                            .background(Color.red)
                            .clipShape(RoundedRectangle(cornerRadius: 10))
                    })
                        .buttonStyle(.plain)
                }
                .listRowBackground(Color.clear)
            }
        }

        private func editActiveOverride() {
            Task {
                /// To avoid editing the Preset when a Preset-Override is running we first duplicate the Preset-Override as a non-Preset Override
                /// The currentActiveOverride variable in the State will update automatically via MOC notification
                await state.duplicateOverridePresetAndCancelPreviousOverride()

                /// selectedOverride is used for passing the chosen Override to the EditSheet so we have to set the updated currentActiveOverride to be the selectedOverride
                selectedOverride = state.currentActiveOverride

                /// Now we can show the Edit sheet
                state.showOverrideEditSheet = true
            }
        }

        private func editActiveTempTarget() {
            Task {
                /// To avoid editing the Preset when a Preset-TempTarget is running we first duplicate it as a non-Preset TempTarget
                await state.duplicateTempTargetPresetAndCancelPreviousTempTarget()

                selectedTempTarget = state.currentActiveTempTarget

                /// Now we can show the Edit sheet
                state.showTempTargetEditSheet = true
            }
        }

        var cancelAdjustmentButton: some View {
            switch state.selectedTab {
            case .overrides:
                Button(action: {
                    showCancelOverrideConfirmDialog = true
                }, label: {
                    Text("Stop Override")

                })
                    .frame(maxWidth: .infinity, alignment: .center)
                    .disabled(!state.isOverrideEnabled)
                    .listRowBackground(!state.isOverrideEnabled ? Color(.systemGray4) : Color(.systemRed))
                    .tint(.white)
            case .tempTargets:
                Button(action: {
                    showCancelTempTargetConfirmDialog = true
                }, label: {
                    Text("Stop Temp Target")

                })
                    .frame(maxWidth: .infinity, alignment: .center)
                    .disabled(!state.isTempTargetEnabled)
                    .listRowBackground(!state.isTempTargetEnabled ? Color(.systemGray4) : Color(.systemRed))
                    .tint(.white)
            }
        }
    }
}

// MARK: Preset Activation Handling

extension Adjustments.RootView: View {
    enum PendingPresetActivation {
        case override(objectID: NSManagedObjectID, presetID: String?, name: String)
        case tempTarget(objectID: NSManagedObjectID, presetID: String?, name: String)

        var name: String {
            switch self {
            case let .override(_, _, name),
                 let .tempTarget(_, _, name):
                return name
            }
        }

        var adjustmentType: String {
            switch self {
            case .override:
                return String(localized: "Override")
            case .tempTarget:
                return String(localized: "Temp Target")
            }
        }

        var confirmationMessage: String {
            String(localized: "Start the \(adjustmentType) \"\(name)\"?", comment: "Confirmation message for starting a preset")
        }
    }

    private var presetActivationConfirmationBinding: Binding<Bool> {
        Binding(
            get: {
                state.requireAdjustmentsConfirmation &&
                    state.shouldDisplayPresetStartConfirmDialog &&
                    pendingPresetActivation != nil
            },
            set: { isPresented in
                if !isPresented {
                    state.shouldDisplayPresetStartConfirmDialog = false
                    pendingPresetActivation = nil
                }
            }
        )
    }

    func requestPresetActivation(_ activation: PendingPresetActivation) {
        if state.requireAdjustmentsConfirmation {
            pendingPresetActivation = activation
            state.shouldDisplayPresetStartConfirmDialog = true
        } else {
            activatePreset(activation)
        }
    }

    func relayToWatch(_ treatment: WatchLoanTreatment) async -> WatchLoanCoordinator.TreatmentRelayResult {
        await resolver.resolve(WatchLoanCoordinator.self)!.relay(treatment)
    }

    private func startOnWatch(_ kind: WatchLoanAdjustmentChange.Kind, presetID: String?) async {
        let treatment = WatchLoanTreatment.startAdjustment(kind, presetID: presetID ?? "")
        let result = await relayToWatch(treatment)
        await MainActor.run {
            state.shouldDisplayPresetStartConfirmDialog = false
            pendingPresetActivation = nil
            watchResult = result.failureText(for: treatment)
        }
    }

    func activatePreset(_ activation: PendingPresetActivation) {
        Task {
            switch activation {
            case let .override(objectID, presetID, _):
                if watchHasPump {
                    return await startOnWatch(.override, presetID: presetID)
                }
                await state.enactOverridePreset(withID: objectID)

                await MainActor.run {
                    state.hideModal()
                    selectedOverridePresetID = presetID
                    showOverrideCheckmark = true
                    state.shouldDisplayPresetStartConfirmDialog = false
                    pendingPresetActivation = nil
                }

                DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                    showOverrideCheckmark = false
                }

            case let .tempTarget(objectID, presetID, _):
                if watchHasPump {
                    return await startOnWatch(.tempTarget, presetID: presetID)
                }
                await state.enactTempTargetPreset(withID: objectID)

                await MainActor.run {
                    selectedTempTargetPresetID = presetID
                    showTempTargetCheckmark = true
                    state.shouldDisplayPresetStartConfirmDialog = false
                    pendingPresetActivation = nil
                }

                DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                    showTempTargetCheckmark = false
                }
            }
        }
    }
}
