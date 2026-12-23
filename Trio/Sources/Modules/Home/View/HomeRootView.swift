import CoreData
import SpriteKit
import SwiftDate
import SwiftUI
import Swinject

extension Home {
    struct RootView: BaseView {
        let resolver: Resolver

        @Environment(\.managedObjectContext) var moc
        @Environment(\.colorScheme) var colorScheme
        @Environment(\.verticalSizeClass) var verticalSizeClass
        @Environment(\.layoutDirection) var layoutDirection
        @Environment(AppState.self) var appState

        @State var state = StateModel()

        @State var settingsPath = NavigationPath()
        /// When the user last left the settings tab with a screen pushed, or `nil` while they are
        /// on it — wall clock, so time spent with the app backgrounded counts.
        @State private var settingsLeftAt: Date?
        @State var settingsSearchHighlight = SettingsSearchHighlight()
        @State var isStatusPopupPresented = false
        @State var showCancelAlert = false
        @State var showCancelConfirmDialog = false
        @State var isConfirmStopOverrideShown = false
        @State var isConfirmStopOverridePresented = false
        @State var isConfirmStopTempTargetShown = false
        @State var isMenuPresented = false
        @State var showTreatments = false
        @State var selectedTab: Int = 0
        static let treatmentTabTag = 4

        /// How long the settings tab keeps the screen the user was on after they leave it.
        /// A hop to the home screen to check a number and straight back lands where they were;
        /// coming back later starts at the settings root, as before.
        static let settingsPathRetention: TimeInterval = 30
        @State var showQuickPickTreatmentsPicker = false
        @State var showQuickPickTreatmentsNoHistory = false
        @State var showPumpSelection: Bool = false
        @State var showCGMSelection: Bool = false
        @State var pendingPump: PumpCatalogEntry?
        @State var pendingCGM: CGMCatalogEntry?
        @State var showSnoozeSheet: Bool = false
        @State var showManualGlucose: Bool = false
        @State var showReleaseNotes: Bool = false
        @State var trioOnWatch = TrioOnWatchPhoneModel()
        @State var showTrioOnWatch = false
        @State var watchRequests: WatchRequestCenter?
        @State var showWatchRequestProblem = false
        @State var watchStartDrag = TrioOnWatchStartDrag()
        /// True while a touch holds the glucose; resets on its own when the system cancels the touch.
        @GestureState var glucoseTouched = false
        @ObservedObject var releaseNotesService = ReleaseNotesService.shared
        // Pull-down-to-force-loop (see HomeRootView+Refresh.swift)
        @State var pullOffset: CGFloat = 0
        @State var isRefreshArmed = false
        @State var isForcingLoop = false
        @State var notificationsDisabled = false
        /// Date under the finger while the main chart is being scrubbed, else nil. Owned
        /// here because the readout lives in the meal slot, outside the chart.
        @State var chartSelection: Date? = nil
        /// Last scrub position that resolved to a glucose reading / to a determination. The
        /// readout renders from these, not from `chartSelection`, so holes in either series
        /// decay instead of flickering the slot (see `updateChartReadout`).
        /// They outlive the readout itself — it needs values to fade out with.
        @State var chartReadoutDate: Date? = nil
        @State var chartReadoutDeterminationDate: Date? = nil
        /// Whether the readout owns the meal slot. The one thing the fade is keyed on.
        @State var isChartReadoutVisible = false
        /// Where the display cutout sits, and how wide it is. Re-read on every rotation
        /// (see `HousingInsetsReader`); zero in portrait.
        @State var housingInsets = HousingInsets()

        @FetchRequest(fetchRequest: OverrideStored.fetch(
            NSPredicate.lastActiveOverride,
            ascending: false,
            fetchLimit: 1
        )) var latestOverride: FetchedResults<OverrideStored>

        @FetchRequest(fetchRequest: TempTargetStored.fetch(
            NSPredicate.lastActiveTempTarget,
            ascending: false,
            fetchLimit: 1
        )) var latestTempTarget: FetchedResults<TempTargetStored>

        /// iPhone held sideways. A compact height is the phone-landscape signal specifically:
        /// iPad stays regular in both orientations, so it keeps the full dashboard.
        ///
        /// Gates the whole landscape treatment — chart-only layout, no tab bar, no treatment
        /// button (see `HomeRootView+Landscape`).
        var isLandscapeChart: Bool { verticalSizeClass == .compact }

        var historySFSymbol: String {
            if #available(iOS 17.0, *) {
                return "book.pages"
            } else {
                return "book"
            }
        }

        @ViewBuilder func mainChart(geo: GeometryProxy) -> some View {
            // the chart is the only flexible zone: it takes what the fixed slots leave over
            let chartHeight = max(
                geo.size.height - HomeLayout.headerTopInset - HomeLayout.headerHeight - HomeLayout.mealSlotHeight
                    - HomeLayout.bottomZoneHeight,
                HomeLayout.chartMinHeight
            )
            ZStack {
                MainChartView(
                    geo: geo,
                    chartHeight: chartHeight,
                    units: state.units,
                    highGlucose: state.highGlucose,
                    lowGlucose: state.lowGlucose,
                    currentGlucoseTarget: state.currentGlucoseTarget,
                    glucoseColorScheme: state.glucoseColorScheme,
                    displayXgridLines: state.displayXgridLines,
                    displayYgridLines: state.displayYgridLines,
                    showGlucoseEpisodes: state.showGlucoseEpisodes,
                    thresholdLines: state.thresholdLines,
                    state: state,
                    selection: $chartSelection
                )
            }
            // enforce the zone budget; panes flex within it
            .frame(height: chartHeight)
            .overlay(alignment: .bottomTrailing) {
                chartInfoButton
                    .offset(x: 0, y: -10)
            }
            .overlay(alignment: .topLeading) {
                if let profileName = state.activeTherapyProfileName {
                    HStack(spacing: 3) {
                        Image(systemName: "person.crop.circle")
                            .font(.system(size: 11, weight: .semibold))
                        Text(profileName)
                            .font(.system(size: 13, weight: .semibold))
                            .fontDesign(.rounded)
                            .lineLimit(1)
                    }
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .glassMaterialFill(Capsule())
                    .frame(height: chartHeight * 0.10)
                    .padding(.leading, 16)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(Text("Active profile \(profileName)"))
                }
            }
            .overlay(alignment: .topTrailing) {
                // borderless capsule (not a control); centered in the basal
                // pane band so it clears the y-axis labels on every device size
                if let basal = currentBasalReadout {
                    HStack(spacing: 3) {
                        if basal.isManual {
                            Image(systemName: "hand.raised.fill")
                                .font(.system(size: 11, weight: .semibold))
                        }
                        Text(basal.label)
                            .font(.system(size: 14, weight: .semibold))
                            .fontDesign(.rounded)
                    }
                    .foregroundStyle(basal.isManual ? Color.loopManualTemp : Color.insulin)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .glassMaterialFill(Capsule())
                    .frame(height: chartHeight * 0.10)
                    .padding(.trailing, 16)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(Text(basal.accessibilityLabel))
                }
            }
        }

        @ViewBuilder private var chartInfoButton: some View {
            ChartOverlayButton(systemImage: "info") {
                state.isLegendPresented.toggle()
            }
            .accessibilityLabel(Text("Chart legend"))
            .padding(.bottom, 6)
            // same trailing inset as the meal row
            .padding(.trailing, 16)
        }

        @ViewBuilder func mainViewElements(_ geo: GeometryProxy) -> some View {
            if isLandscapeChart {
                // Sideways the chart claims the whole display, safe area included: it runs
                // under the sensor housing behind a frost rather than stopping short of it,
                // and flush to every other edge, none of which has hardware to protect. All
                // edges, not just the horizontal ones — leaving the bottom inset in place
                // left the home-indicator strip standing there as a black band under the
                // chart, which reads as a border rather than as a margin.
                //
                // The reader below therefore reports the full size — and, having had the safe
                // area taken off it, no insets at all, which is why the housing is measured
                // off the window instead (`HousingInsets`).
                GeometryReader { fullGeo in
                    landscapeChart(geo: fullGeo, housing: housingInsets)
                }
                .ignoresSafeArea()
                .modifier(HousingInsetsReader(insets: $housingInsets))
                .background(appState.trioBackgroundColor(for: colorScheme).ignoresSafeArea())
            } else {
                portraitDashboard(geo)
            }
        }

        /// The dashboard proper: header, meal slot, chart, bottom zone, pull-to-loop.
        @ViewBuilder private func portraitDashboard(_ geo: GeometryProxy) -> some View {
            // viewport-sized content: rubber-bands for the pull-down, never scrolls
            ScrollView(.vertical, showsIndicators: false) {
                dashboardContent(geo)
                    .background(
                        GeometryReader { g in
                            Color.clear.preference(
                                key: HomePullOffsetKey.self,
                                value: g.frame(in: .named("homeScroll")).minY
                            )
                        }
                    )
            }
            .coordinateSpace(name: "homeScroll")
            .scrollBounceBehavior(.always, axes: [.vertical])
            .modifier(HomePullOffsetReader(onChange: handlePullChange))
            .onPreferenceChange(HomePullOffsetKey.self) { handlePullChange($0) }
            .overlay(alignment: .top) { pullToRefreshIndicator }
            // safe-area anchor: the tab bar can never cover the bottom controls
            .safeAreaInset(edge: .bottom, spacing: 0) {
                bottomControls()
            }
            .background(appState.trioBackgroundColor(for: colorScheme))
            .onReceive(
                resolver.resolve(AlertPermissionsChecker.self)!.$notificationsDisabled,
                perform: {
                    if notificationsDisabled != $0 {
                        notificationsDisabled = $0
                        if notificationsDisabled {
                            debug(.alerts, "Notifications are disabled in iOS settings")
                        }
                    }
                }
            )
        }

        @ViewBuilder private func dashboardContent(_ geo: GeometryProxy) -> some View {
            VStack(spacing: 0) {
                ZStack {
                    if let apsManager = state.apsManager, let bluetoothManager = apsManager.bluetoothManager,
                       bluetoothManager.bluetoothAuthorization != .authorized
                    {
                        BluetoothRequiredView()
                    } else {
                        // the bar's pill starts right of the glucose, clear of its trend arrow when it points right
                        HStack(alignment: .center, spacing: 30) {
                            glucoseView
                                .frame(width: 112)
                                .zIndex(1)

                            trioBar
                                .frame(maxWidth: .infinity)
                        }
                        .padding(.horizontal, 20)
                    }
                }
                // fixed slot: header state changes never reflow the zones below
                .frame(height: HomeLayout.headerHeight)
                .padding(.top, HomeLayout.headerTopInset)

                mealPanel()
                    .frame(height: HomeLayout.mealSlotHeight)
                    // No `.animation(_:value:)` here: the fade is driven from the mutation
                    // site, in `updateChartReadout`. See `ChartSelectionLookup.readoutFade`
                    // — the container form animated the arrival but dropped the departure,
                    // because by the time the slot empties the view carrying the modifier is
                    // already on its way out.
                    .task(id: chartSelection) { await updateChartReadout() }

                mainChart(geo: geo)
            }
            .frame(maxWidth: .infinity)
        }

        @ViewBuilder func mainView() -> some View {
            GeometryReader { geo in
                mainViewElements(geo)
                    // fixed zones bust beyond XXL; cap dashboard type size
                    .dynamicTypeSize(...DynamicTypeSize.xxLarge)
            }
            // no inline text input here; a stale keyboard inset must never shrink the zone budget
            .ignoresSafeArea(.keyboard, edges: .bottom)
            .onAppear {
                configureView()
            }
            .task {
                await releaseNotesService.load()
            }
            .task {
                trioOnWatch.attach(resolver)
                watchRequests = resolver.resolve(WatchRequestCenter.self)
                #if DEBUG
                    if let fixture = TrioOnWatchPhoneFixture.current, let stage = fixture.requestStage {
                        let treatment: WatchLoanTreatment = fixture.opens == "adjustments"
                            ? .startAdjustment(.override, presetID: "") : .bolus(units: 1.5, carbs: 20)
                        watchRequests?.show(WatchRequest(treatment: treatment, presetName: "Exercise", stage: stage))
                    }
                    if TrioOnWatchPhoneFixture.current?.opensSheet == true { showTrioOnWatch = true }
                    switch TrioOnWatchPhoneFixture.current?.opens {
                    case "treatments": state.showModal(for: .treatmentView)
                    case "adjustments": selectedTab = 2
                    case "settings": selectedTab = 3
                    default: break
                    }
                #endif
                while !Task.isCancelled {
                    await trioOnWatch.refresh()
                    if state.watchLoopSpans != trioOnWatch.spans { state.watchLoopSpans = trioOnWatch.spans }
                    try? await Task.sleep(nanoseconds: 5_000_000_000)
                }
            }
            .onChange(of: trioOnWatch.status.replacesLoopRing, initial: true) { _, watchHasPump in
                state.watchHoldsPump = watchHasPump
            }
            .onChange(of: trioOnWatch.status.watchBolus, initial: true) { _, bolus in
                state.watchBolus = bolus
            }
            .onReceive(Foundation.NotificationCenter.default.publisher(for: .trioOnWatchBolusDidChange)) { _ in
                Task { await trioOnWatch.refresh() }
            }
            .onChange(of: watchRequests?.shown) {
                // the bolus bar follows the watch's answer without waiting for the next poll
                Task { await trioOnWatch.refresh() }
            }
            .alert(
                String(localized: "Bolus not cancelled", comment: "Alert title when Apple Watch did not cancel a bolus"),
                isPresented: Binding(
                    get: { state.watchBolusCancelFailure != nil },
                    set: { if !$0 { state.watchBolusCancelFailure = nil } }
                )
            ) {
                Button(String(localized: "OK"), role: .cancel) {}
            } message: {
                Text(state.watchBolusCancelFailure ?? "")
            }
            .sheet(isPresented: $showTrioOnWatch) {
                #if DEBUG
                    TrioOnWatchSheet(model: trioOnWatch, presents: TrioOnWatchPhoneFixture.current?.dialog)
                #else
                    TrioOnWatchSheet(model: trioOnWatch)
                #endif
            }
            .navigationTitle("Home")
            .navigationBarHidden(true)
            // sideways the chart owns the screen; the bar would spend a fifth of its height
            .toolbar(isLandscapeChart ? .hidden : .visible, for: .tabBar)
            .blur(radius: state.isLoopStatusPresented ? 3 : 0)
            .sheet(isPresented: $state.isLoopStatusPresented) {
                LoopStatusView(state: state)
            }
            .sheet(isPresented: $state.isLegendPresented) {
                ChartLegendView(state: state)
            }
            .sheet(isPresented: $showSnoozeSheet) {
                SnoozeAlertsSheetView(resolver: resolver, isPresented: $showSnoozeSheet)
            }
            .sheet(isPresented: $showReleaseNotes) {
                if let notes = releaseNotesService.notes {
                    ReleaseNotesSheetView(notes: notes) {
                        releaseNotesService.acknowledge()
                    }
                }
            }
            .sheet(isPresented: $showManualGlucose) {
                ManualGlucoseEntryView(units: state.units, isPresented: $showManualGlucose) { amount in
                    state.addManualGlucose(amount)
                }
            }
            // DEVICE SELECTION (pump + CGM)
            .devicePickers(
                showPumpSelection: $showPumpSelection,
                showCGMSelection: $showCGMSelection,
                pendingPump: $pendingPump,
                pendingCGM: $pendingCGM,
                state: state
            )
            .sheet(isPresented: $state.shouldDisplayPumpSetupSheet) {
                if let pumpManager = state.provider.apsManager.pumpManager {
                    PumpConfig.PumpSettingsView(
                        pumpManager: pumpManager,
                        bluetoothManager: state.provider.apsManager.bluetoothManager!,
                        watchLoanGate: resolver.resolve(WatchLoanGate.self)!,
                        completionDelegate: state,
                        setupDelegate: state
                    )
                    .ignoresSafeArea(.keyboard, edges: .bottom)
                    .ignoresSafeArea(.all, edges: .bottom)
                } else if let pumpEntry = state.setupPumpEntry {
                    PumpConfig.PumpSetupView(
                        pumpEntry: pumpEntry,
                        pumpInitialSettings: state.pumpInitialSettings,
                        bluetoothManager: state.provider.apsManager.bluetoothManager!,
                        watchLoanGate: resolver.resolve(WatchLoanGate.self)!,
                        completionDelegate: state,
                        setupDelegate: state
                    )
                    .ignoresSafeArea(.keyboard, edges: .bottom)
                    .ignoresSafeArea(.all, edges: .bottom)
                }
            }
            // CGM RELATED
            .sheet(isPresented: $state.shouldDisplayCGMSetupSheet) {
                Group {
                    switch state.cgmCurrent.type {
                    case .nightscout,
                         .none,
                         .simulator,
                         .xdrip:
                        CGMSettings.CustomCGMOptionsView(
                            resolver: self.resolver,
                            state: state.cgmStateModel,
                            cgmCurrent: state.cgmCurrent,
                            deleteCGM: state.deleteCGM
                        )
                        .environment(settingsSearchHighlight)
                    case .plugin:
                        if let fetchGlucoseManager = state.fetchGlucoseManager,
                           let cgmManager = fetchGlucoseManager.cgmManager,
                           state.cgmCurrent.type == fetchGlucoseManager.cgmGlucoseSourceType,
                           state.cgmCurrent.id == fetchGlucoseManager.cgmGlucosePluginId
                        {
                            CGMSettings.CGMSettingsView(
                                cgmManager: cgmManager,
                                bluetoothManager: state.provider.apsManager.bluetoothManager!,
                                unit: state.settingsManager.settings.units,
                                completionDelegate: state
                            )
                            .ignoresSafeArea(.keyboard, edges: .bottom)
                            .ignoresSafeArea(.all, edges: .bottom)
                        } else {
                            CGMSettings.CGMSetupView(
                                CGMType: state.cgmCurrent,
                                bluetoothManager: state.provider.apsManager.bluetoothManager!,
                                unit: state.settingsManager.settings.units,
                                completionDelegate: state,
                                setupDelegate: state,
                                pluginCGMManager: self.state.pluginCGMManager
                            )
                            .ignoresSafeArea(.keyboard, edges: .bottom)
                            .ignoresSafeArea(.all, edges: .bottom)
                        }
                    }
                }
            }
        }

        /// iOS 26 with UIDesignRequiresCompatibility draws the classic tab bar, not glass;
        /// iOS 27 ignores the key
        private static let designRequiresCompatibility: Bool = {
            if #available(iOS 27.0, *) { return false }
            return Bundle.main.object(forInfoDictionaryKey: "UIDesignRequiresCompatibility") as? Bool ?? false
        }()

        @ViewBuilder func tabBar() -> some View {
            if #available(iOS 26.0, *), !RootView.designRequiresCompatibility {
                modernTabBar()
            } else {
                legacyTabBar()
            }
        }

        /// Legacy layout on the glass bar: a dead middle slot with the
        /// treatment button overlaid; the slot's selection is swallowed.
        @available(iOS 26.0, *)
        @ViewBuilder private func modernTabBar() -> some View {
            ZStack(alignment: .bottom) {
                TabView(selection: modernTabSelection) {
                    let carbsRequiredBadge: String? = carbsRequiredBadgeValue

                    NavigationStack { mainView() }
                        .tabItem { Label("", systemImage: "chart.xyaxis.line") }
                        .badge(carbsRequiredBadge).tag(0)
                        .accessibilityLabel(Text("Main"))

                    NavigationStack { History.RootView(resolver: resolver) }
                        .tabItem { Label("", systemImage: historySFSymbol) }.tag(1)
                        .accessibilityLabel(Text("History"))

                    Spacer()
                        // nbsp title + empty image: invisible item that still
                        // holds a full-width slot for the overlaid button
                        .tabItem { Label {
                            Text(String(repeating: "\u{00A0}", count: 12))
                        } icon: {
                            Image(uiImage: UIImage())
                        } }
                        .tag(RootView.treatmentTabTag)

                    NavigationStack { Adjustments.RootView(resolver: resolver) }
                        .tabItem {
                            Label(
                                "",
                                systemImage: "slider.horizontal.2.gobackward"
                            ) }.tag(2)
                        .accessibilityLabel(Text("Adjustments"))

                    NavigationStack(path: self.$settingsPath) {
                        Settings.RootView(resolver: resolver) }
                        .environment(settingsSearchHighlight)
                        .tabItem { Label(
                            "",
                            systemImage: "gear"
                        ) }.tag(3)
                        .accessibilityLabel(Text("Settings"))
                }
                .tint(Color.tabBar)

                // fixed distance from the physical screen bottom; immune to
                // safe-area changes (keyboard, accessories)
                if !isLandscapeChart {
                    GeometryReader { geo in
                        treatmentButton
                            .position(treatmentButtonPosition(in: geo))
                    }
                    .ignoresSafeArea(.all, edges: .bottom)
                }
            }
            .ignoresSafeArea(.container, edges: .bottom)
            .ignoresSafeArea(.keyboard, edges: .bottom)
            .blur(radius: state.waitForSuggestion ? 8 : 0)
            .onChange(of: selectedTab) { syncSettingsPath() }
        }

        /// Drops the settings navigation stack once the user has been away from that tab for
        /// longer than `settingsPathRetention`. Resetting on the way back rather than on the way
        /// out is what makes the short hop away free; programmatic pushes survive either way.
        private func syncSettingsPath() {
            if selectedTab == 3 {
                if let leftAt = settingsLeftAt, Date().timeIntervalSince(leftAt) > Self.settingsPathRetention {
                    settingsPath = NavigationPath()
                }
                settingsLeftAt = nil
            } else if settingsLeftAt == nil, !settingsPath.isEmpty {
                settingsLeftAt = Date()
            }
        }

        /// System bars laid out vertically (the tab bar on iPhone Duo) add side safe-area
        /// insets instead of a bottom one; the button then takes the rail's dead slot
        /// rather than floating over the content. Trio's iPhone layout is otherwise
        /// portrait-only, so other iPhones have no side insets and keep the bottom bar.
        private func treatmentButtonPosition(in geo: GeometryProxy) -> CGPoint {
            let insets = geo.safeAreaInsets
            guard UIDevice.current.userInterfaceIdiom == .phone, insets.leading + insets.trailing > 0 else {
                return CGPoint(x: geo.size.width / 2, y: geo.size.height - 52)
            }
            // rail centre is 48 pt in from the screen edge, the dead slot 156 pt up
            let x = insets.trailing > 0 ? geo.size.width + insets.trailing - 48 : 48 - insets.leading
            return CGPoint(x: x, y: geo.size.height - 156)
        }

        private var modernTabSelection: Binding<Int> {
            Binding(
                get: { selectedTab },
                set: { newValue in
                    if newValue == RootView.treatmentTabTag {
                        let previous = selectedTab
                        selectedTab = newValue
                        DispatchQueue.main.async {
                            selectedTab = previous
                        }
                    } else {
                        selectedTab = newValue
                    }
                }
            )
        }

        private var treatmentButton: some View {
            Image(systemName: "plus.circle.fill")
                .font(.system(size: 40))
                .foregroundStyle(Color.tabBar)
                .padding(.vertical, 2)
                .padding(.horizontal, 24)
                .contentShape(Rectangle())
                .onTapGesture {
                    state.showModal(for: .treatmentView)
                }
                .onLongPressGesture(minimumDuration: 0.5) {
                    guard !trioOnWatch.status.replacesLoopRing, state.enableQuickPickTreatments else { return }
                    let impactHeavy = UIImpactFeedbackGenerator(style: .heavy)
                    impactHeavy.impactOccurred()
                    Task {
                        await state.loadQuickPickTreatmentSuggestions()
                        if state.quickPickBolusSuggestions.isEmpty, state.quickPickCarbSuggestions.isEmpty {
                            showQuickPickTreatmentsNoHistory = true
                        } else {
                            showQuickPickTreatmentsPicker = true
                        }
                    }
                }
                .accessibilityLabel(Text("Add Treatment"))
                .accessibilityAddTraits(.isButton)
                // the tap/long-press gestures are invisible to VoiceOver; expose both
                .accessibilityAction {
                    state.showModal(for: .treatmentView)
                }
                .accessibilityAction(named: Text("Quick Pick Treatments")) {
                    guard !trioOnWatch.status.replacesLoopRing, state.enableQuickPickTreatments else { return }
                    Task {
                        await state.loadQuickPickTreatmentSuggestions()
                        if state.quickPickBolusSuggestions.isEmpty, state.quickPickCarbSuggestions.isEmpty {
                            showQuickPickTreatmentsNoHistory = true
                        } else {
                            showQuickPickTreatmentsPicker = true
                        }
                    }
                }
        }

        private var carbsRequiredBadgeValue: String? {
            guard let carbsRequired = state.enactedAndNonEnactedDeterminations.first?.carbsRequired,
                  state.showCarbsRequiredBadge
            else {
                return nil
            }
            let carbsRequiredDecimal = Decimal(carbsRequired)
            if carbsRequiredDecimal > state.settingsManager.settings.carbsRequiredThreshold {
                let numberAsNSNumber = NSDecimalNumber(decimal: carbsRequiredDecimal)
                return (Formatter.decimalFormatterWithTwoFractionDigits.string(from: numberAsNSNumber) ?? "") + " g"
            }
            return nil
        }

        @ViewBuilder private func legacyTabBar() -> some View {
            ZStack(alignment: .bottom) {
                TabView(selection: $selectedTab) {
                    let carbsRequiredBadge: String? = {
                        guard let carbsRequired = state.enactedAndNonEnactedDeterminations.first?.carbsRequired,
                              state.showCarbsRequiredBadge
                        else {
                            return nil
                        }
                        let carbsRequiredDecimal = Decimal(carbsRequired)
                        if carbsRequiredDecimal > state.settingsManager.settings.carbsRequiredThreshold {
                            let numberAsNSNumber = NSDecimalNumber(decimal: carbsRequiredDecimal)
                            return (Formatter.decimalFormatterWithTwoFractionDigits.string(from: numberAsNSNumber) ?? "") + " g"
                        }
                        return nil
                    }()

                    NavigationStack { mainView() }
                        .tabItem { Label("Main", systemImage: "chart.xyaxis.line") }
                        .badge(carbsRequiredBadge).tag(0)

                    NavigationStack { History.RootView(resolver: resolver) }
                        .tabItem { Label("History", systemImage: historySFSymbol) }.tag(1)

                    Spacer()

                    NavigationStack { Adjustments.RootView(resolver: resolver) }
                        .tabItem {
                            Label(
                                "Adjustments",
                                systemImage: "slider.horizontal.2.gobackward"
                            ) }.tag(2)

                    NavigationStack(path: self.$settingsPath) {
                        Settings.RootView(resolver: resolver) }
                        .environment(settingsSearchHighlight)
                        .tabItem { Label(
                            "Settings",
                            systemImage: "gear"
                        ) }.tag(3)
                }
                .tint(Color.tabBar)

                if !isLandscapeChart {
                    treatmentButton
                }
            }.ignoresSafeArea(.keyboard, edges: .bottom).blur(radius: state.waitForSuggestion ? 8 : 0)
                .onChange(of: selectedTab) { syncSettingsPath() }
        }

        var body: some View {
            ZStack(alignment: .center) {
                tabBar()

                if state.waitForSuggestion {
                    CustomProgressView(text: String(localized: "Updating IOB...", comment: "Progress text when updating IOB"))
                }

                if watchStartDrag.isActive {
                    TrioOnWatchStartOverlay(
                        drag: watchStartDrag,
                        model: trioOnWatch,
                        ring: { glucoseRing },
                        onEnd: { showTrioOnWatch = true }
                    )
                }
            }
            // Landscape exists for the Home chart alone; every other tab is portrait-only
            // (see `OrientationGate`).
            .onAppear { OrientationGate.setAllowsLandscape(selectedTab == 0) }
            .onChange(of: selectedTab) { _, newValue in
                // The treatment tag is a transient bounce, not a destination (see
                // `modernTabSelection`); acting on it would flip the app to portrait and back.
                guard newValue != RootView.treatmentTabTag else { return }
                OrientationGate.setAllowsLandscape(newValue == 0)
            }
            .onChange(of: watchRequests?.requests.last?.id) {
                // a bolus or carbs just went to the watch: Home shows how far they got
                if let request = watchRequests?.requests.last, request.isRunning,
                   request.adjustmentKind == nil { selectedTab = 0 }
            }
            .onChange(of: watchRequests?.problem?.id) { _, id in showWatchRequestProblem = id != nil }
            .alert(
                watchRequests?.problem?.title ?? "",
                isPresented: $showWatchRequestProblem,
                presenting: watchRequests?.problem
            ) { request in
                Button(String(localized: "OK"), role: .cancel) { watchRequests?.dismiss(request.id) }
            } message: { request in
                Text(request.problem ?? "")
            }
            .sheet(isPresented: $showQuickPickTreatmentsPicker) {
                QuickPickTreatmentsView(
                    bolusSuggestions: state.quickPickBolusSuggestions,
                    carbSuggestions: state.quickPickCarbSuggestions,
                    onEnact: { bolusAmount, carbAmount in
                        await state.enactQuickPickTreatment(bolusAmount: bolusAmount, carbAmount: carbAmount)
                    },
                    isPresented: $showQuickPickTreatmentsPicker
                )
            }
            .alert(
                String(localized: "Start Trio on Watch?", comment: "Drag-to-watch Start confirmation title"),
                isPresented: $watchStartDrag.isConfirming
            ) {
                Button(String(localized: "Start", comment: "Drag-to-watch Start confirmation button")) {
                    Task { await watchStartDrag.handOff(model: trioOnWatch) }
                }
                Button(String(localized: "Cancel"), role: .cancel) {
                    withAnimation(.spring(duration: 0.3)) { watchStartDrag.reset() }
                }
            } message: {
                Text(TrioOnWatchStartDrag.confirmationText(kind: trioOnWatch.status.pumpKind))
            }
            .alert(
                String(
                    localized: "No treatment history yet",
                    comment: "Alert title when no quick-pick treatments history exists"
                ),
                isPresented: $showQuickPickTreatmentsNoHistory
            ) {
                Button(String(localized: "OK"), role: .cancel) {}
            } message: {
                Text(String(
                    localized: "Quick-Pick Treatments learns from your manual boluses and carb entries over time. Once you've logged a few, it will suggest amounts based on what you typically enter at this time of day.",
                    comment: "Alert body explaining that quick-pick treatments history is empty"
                ))
            }
        }
    }
}
