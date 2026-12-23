import CoreData
import SwiftUI
import Swinject

extension Adjustments {
    @MainActor struct RootView: BaseView {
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
        @State var watchRequests: WatchRequestCenter?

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
                        if let request = watchRequests?.latest(state.selectedTab == .overrides ? .override : .tempTarget) {
                            Section { WatchRequestRow(request: request) }.listRowBackground(Color.chart)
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
                    watchRequests = resolver.resolve(WatchRequestCenter.self)
                    watchHasPump = resolver.resolve(WatchLoanGate.self)?.phoneMayCommandPump == false
                    #if DEBUG
                        if TrioOnWatchPhoneFixture.showsBlockedNotes { watchHasPump = true }
                    #endif
                }
                .navigationBarTitle("Adjustments")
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
                                    await watchRequests?.send(.cancelOverride, presetName: state.activeOverrideName)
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
                                    await watchRequests?.send(.cancelTempTarget, presetName: state.activeTempTargetName)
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
                        if !watchHasPump {
                            Image(systemName: "square.and.pencil")
                                .foregroundStyle(Color.primary)
                                .accessibilityHidden(true)
                        }
                    }
                    .contentShape(Rectangle())
                    .onTapGesture {
                        editActiveOverride()
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityHint(
                        watchHasPump ? Text(verbatim: "")
                            : Text(String(localized: "Double tap to edit", comment: "Accessibility hint"))
                    )
                    .accessibilityAddTraits(.isButton)
                    .accessibilityAction { editActiveOverride() }
                }
                .listRowBackground(Color.purple.opacity(0.8))
            case .tempTargets:
                Section {
                    HStack {
                        Text("\(state.activeTempTargetName) is running")

                        Spacer()
                        if !watchHasPump {
                            Image(systemName: "square.and.pencil")
                                .foregroundStyle(Color.primary)
                                .accessibilityHidden(true)
                        }
                    }
                    .contentShape(Rectangle())
                    .onTapGesture {
                        editActiveTempTarget()
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityHint(
                        watchHasPump ? Text(verbatim: "")
                            : Text(String(localized: "Double tap to edit", comment: "Accessibility hint"))
                    )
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
            // the watch runs it: an edit here would never reach it
            guard !watchHasPump else { return }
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
            // the watch runs it: an edit here would never reach it
            guard !watchHasPump else { return }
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

    /// The row shows a spinner until the watch answers, then the same checkmark as without the watch.
    @MainActor private func startOnWatch(_ kind: WatchLoanAdjustmentChange.Kind, presetID: String?, name: String) async {
        state.shouldDisplayPresetStartConfirmDialog = false
        pendingPresetActivation = nil
        let result = await watchRequests?.send(.startAdjustment(kind, presetID: presetID ?? ""), presetName: name)
        guard result == .answered(.done) else { return }
        switch kind {
        case .override:
            selectedOverridePresetID = presetID
            showOverrideCheckmark = true
        case .tempTarget:
            selectedTempTargetPresetID = presetID
            showTempTargetCheckmark = true
        }
        try? await Task.sleep(for: .seconds(3))
        switch kind {
        case .override: showOverrideCheckmark = false
        case .tempTarget: showTempTargetCheckmark = false
        }
    }

    /// The watch was asked to start this preset and hasn't answered yet.
    func isStartingOnWatch(_ kind: WatchLoanAdjustmentChange.Kind, presetID: String?) -> Bool {
        guard let presetID, let request = watchRequests?.latest(kind), request.isRunning else { return false }
        return request.treatment == .startAdjustment(kind, presetID: presetID)
    }

    func activatePreset(_ activation: PendingPresetActivation) {
        Task {
            switch activation {
            case let .override(objectID, presetID, name):
                if watchHasPump {
                    return await startOnWatch(.override, presetID: presetID, name: name)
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

            case let .tempTarget(objectID, presetID, name):
                if watchHasPump {
                    return await startOnWatch(.tempTarget, presetID: presetID, name: name)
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
