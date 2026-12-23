import Combine
import CoreData
import DanaKit
import EversenseKit
import Foundation
import LoopKit
import LoopKitUI
import MedtrumKit
import Observation
import OmnipodKit
import SwiftDate
import SwiftUI
import SyaiKit

extension Home {
    @Observable final class StateModel: BaseStateModel<Provider> {
        @ObservationIgnored @Injected() var broadcaster: Broadcaster!
        @ObservationIgnored @Injected() var apsManager: APSManager!
        @ObservationIgnored @Injected() var pluginCGMManager: PluginManager!
        @ObservationIgnored @Injected() var fetchGlucoseManager: FetchGlucoseManager!
        @ObservationIgnored @Injected() var nightscoutManager: NightscoutManager!
        @ObservationIgnored @Injected() var tidepoolManager: TidepoolManager!
        @ObservationIgnored @Injected() var determinationStorage: DeterminationStorage!
        @ObservationIgnored @Injected() var glucoseStorage: GlucoseStorage!
        @ObservationIgnored @Injected() var carbsStorage: CarbsStorage!
        @ObservationIgnored @Injected() var tempTargetStorage: TempTargetsStorage!
        @ObservationIgnored @Injected() var overrideStorage: OverrideStorage!
        @ObservationIgnored @Injected() var bluetoothManager: BluetoothStateManager!
        @ObservationIgnored @Injected() var therapyProfileManager: TherapyProfileManager!
        @ObservationIgnored @Injected() var iobService: IOBService!
        @ObservationIgnored @Injected() var mealTimeReminderService: MealTimeReminderService!
        @ObservationIgnored @Injected() var fileStorage: FileStorage!
        @ObservationIgnored @Injected() var unlockmanager: UnlockManager!

        var cgmStateModel: CGMSettings.StateModel {
            CGMSettings.StateModel.shared
        }

        @MainActor var pendingMealTimeReminder: PendingMealTimeReminder? {
            guard resolver != nil else { return nil }
            return mealTimeReminderService.pendingReminder
        }

        @MainActor func cancelMealTimeReminder() {
            guard resolver != nil else { return }
            mealTimeReminderService.cancelPendingReminders()
        }

        private let timer = DispatchTimer(timeInterval: 30)
        private(set) var filteredHours = 24
        var startMarker = Date(timeIntervalSinceNow: -MainChartHelper.Config.chartHistorySeconds)
        /// Span of history the chart arrays are fetched over; grows once to
        /// `maxChartHistorySeconds` when the user pans near the domain start.
        var endMarker = Date(timeIntervalSinceNow: TimeInterval(hours: 3))
        var manualGlucose: [BloodGlucose] = []
        var recentGlucose: BloodGlucose?
        var maxBasal: Decimal = 2
        var basalProfile: [BasalProfileEntry] = []
        var bgTargets = BGTargets(from: OpenAPS.defaults(for: OpenAPS.Settings.bgTargets))
            ?? BGTargets(units: .mgdL, userPreferredUnits: .mgdL, targets: [])
        var targetProfiles: [TargetProfile] = []
        var timerDate = Date()
        /// When Apple Watch had the pump, for the chart's band.
        var watchLoopSpans: [WatchLoanLedger.Span] = []
        /// Boost's mode over the last two days, for the band under the glucose chart; shown in active mode only.
        var boostModeSpans: [BoostModeBand.Span<BoostBandMode>] = []
        /// V5's meal phase over the same time, the band's second row.
        var boostMealSpans: [BoostModeBand.Span<BoostBandMeal>] = []
        var showsBoostModeBand = false
        var alarmsSnoozeUntil: Date = UserDefaults.standard
            .object(forKey: "UserNotificationsManager.snoozeUntilDate") as? Date ?? .distantPast
        var dosingMode: DosingMode = .open
        var isLooping = false
        var statusTitle = ""
        var lastLoopDate: Date = .distantPast
        var battery: Battery?
        var reservoir: Decimal?
        var pumpName = ""
        var pumpExpiresAtDate: Date?
        var pumpActivatedAtDate: Date?
        var highTTraisesSens: Bool = false
        var lowTTlowersSens: Bool = false
        var isExerciseModeActive: Bool = false
        var settingHalfBasalTarget: Decimal = 160
        var percentage: Int = 100
        var shouldDisplayPumpSetupSheet = false
        var shouldDisplayCGMSetupSheet = false
        var errorMessage: String?
        var errorDate: Date?
        var bolusProgress: Decimal?
        var eventualBG: Int?
        var units: GlucoseUnits = .mgdL
        var pumpDisplayState: PumpDisplayState?
        /// The pump's state has come at least once, so a nil `pumpDisplayState` means no pump rather than not yet known.
        var isPumpStateKnown = false
        var alarm: GlucoseAlarm?
        var manualTempBasal = false
        /// Nil while Default is the only profile.
        var activeTherapyProfileName: String?
        var isSmoothingEnabled = false
        var maxIOB: Decimal = 0.0
        var currentIOB: Decimal = 0.0
        var iobProjection: [ProjectionPoint] = []
        var cobProjection: [ProjectionPoint] = []
        var autosensMax: Decimal = 1.2
        var lowGlucose: Decimal = 70
        var highGlucose: Decimal = 180
        var currentGlucoseTarget: Decimal = 100
        var glucoseColorScheme: GlucoseColorScheme = .staticColor
        var eA1cDisplayUnit: EstimatedA1cDisplayUnit = .percent
        var displayXgridLines: Bool = false
        var displayYgridLines: Bool = false
        var showGlucoseEpisodes: Bool = true
        var thresholdLines: Bool = false
        var bolusDisplayThreshold: BolusDisplayThreshold = .allUnits
        var bolusDisplayThresholdMultiplier: Decimal = 1.3
        var hours: Int16 = 6
        var totalBolus: Decimal = 0
        var isLoopStatusPresented: Bool = false
        var isLegendPresented: Bool = false
        var roundedTotalBolus: String = ""
        var selectedTab: Int = 0
        var waitForSuggestion: Bool = false
        var showGlucosePeaks: Bool = false
        var glucosePeaks: [(date: Date, glucose: Int16, type: ExtremumType)] = []
        /// What the current `glucosePeaks` were derived from, so a zoom commit that changes
        /// neither the readings nor the picker's granularity can skip the whole pass — see
        /// `updateGlucosePeaks()`.
        @ObservationIgnored var lastPeakInputs: PeakInputs?
        /// Committed pinch-zoom window in hours, fed back by the chart shell so the
        /// peak picker granularity follows the zoom (successor of the time buttons).
        var chartVisibleHours: Double = MainChartHelper.Config.defaultVisibleSeconds / 3600
        /// Apple Watch has the pump: the phone's own IOB/COB projection stopped at the hand-off.
        var watchHoldsPump = false
        /// The manual bolus Apple Watch is giving while it has the pump.
        var watchBolus: WatchLoanBolusProgress?
        var watchBolusCancelFailure: String?
        var isStoppingWatchBolus = false
        var glucoseFromPersistence: [GlucoseStored] = []
        /// The same readings, resolved for drawing — display-unit value, dynamic colour and
        /// smoothed value all pre-computed. Rebuilt only when the readings or one of the
        /// colour inputs move (`rebuildGlucoseDots()`), so the chart's per-frame draw loop
        /// never touches Core Data. See `GlucoseDot`.
        var glucoseDots: [GlucoseDot] = []
        /// Sustained highs and lows to mark on the chart, refreshed on every glucose update.
        var glucoseEpisodes: [GlucoseEpisode] = []
        /// Finds them, and keeps them in Core Data across updates and relaunches until they
        /// age out of the chart's 72 h history.
        @ObservationIgnored let episodeStore = GlucoseEpisodeStore()
        var latestTwoGlucoseValues: [GlucoseStored] = []
        var carbsFromPersistence: [CarbEntryStored] = []
        var fpusFromPersistence: [CarbEntryStored] = []
        var determinationsFromPersistence: [OrefDetermination] = []
        var enactedAndNonEnactedDeterminations: [OrefDetermination] = []
        var fetchedTDDs: [TDD] = []
        var homeStatsPanelRange: HomeStatsPanelRange = .today
        /// Stats panel figures for ranges longer than the chart's glucose window, tagged with
        /// the range they were computed for; see `refreshExtendedStatsPanel(force:)`.
        var extendedStatsPanel: (range: HomeStatsPanelRange, stats: HomeStatsPanelStats)?
        var insulinFromPersistence: [PumpEventStored] = []
        var tempBasals: [PumpEventStored] = []
        var suspendAndResumeEvents: [PumpEventStored] = []
        var batteryFromPersistence: [OpenAPS_Battery] = []
        var bolusStatus: BolusStatus = .noBolus
        var lastPumpBolus: PumpEventStored?
        var overrides: [OverrideStored] = []
        var overrideRunStored: [OverrideRunStored] = []
        var tempTargetStored: [TempTargetStored] = []
        var tempTargetRunStored: [TempTargetRunStored] = []
        var isOverrideCancelled: Bool = false
        var preprocessedData: [(id: UUID, forecast: Forecast, forecastValue: ForecastValue)] = []
        var pumpStatusHighlightMessage: String?
        /// The same highlight for the Trio Bar's badge: the pump's own symbol and plain message.
        var pumpStatusHighlight: PumpView.Highlight?
        var pumpStatusBadgeImage: UIImage?
        var pumpStatusBadgeColor: Color?
        var tidepoolLoginRequired = false
        var cgmAvailable: Bool = false
        var cgmDisplayState: CgmDisplayState?
        var cgmProgressHighlight: DeviceLifecycleProgress?
        var cgmSensorExpiresAt: Date?
        var cgmWarmupEndsAt: Date?
        var listOfCGM: [CGMModel] = []
        var cgmCurrent = cgmDefaultModel
        var pumpInitialSettings = PumpConfig.PumpInitialSettings.default
        var shouldRunDeleteOnSettingsChange = true

        /// Newest CGM reading. `glucoseFromPersistence` is ascending, so the last entry is the newest.
        var lastGlucoseDate: Date? { glucoseFromPersistence.last?.date }

        /// Last time the pump reported status; the battery row is restamped on every status update.
        var lastPumpCommsDate: Date? { batteryFromPersistence.first?.date }

        /// A device has stopped reporting: the pump raised a status highlight, or readings have dried up.
        var hasDeviceIssue: Bool {
            if pumpStatusHighlightMessage != nil { return true }
            return timerDate.timeIntervalSince(lastGlucoseDate ?? .distantPast) > MultiUsePanelState.cgmStaleAfter
        }

        /// What the pump is delivering right now.
        var activeBasalDelivery: ScheduledBasalInference.Delivery? {
            // no pump, no delivery to report
            guard !pumpName.isEmpty else { return nil }

            // the tick only drives re-evaluation; the real clock decides
            let now = max(timerDate, Date())

            return ScheduledBasalInference.delivery(
                events: tempBasals.map { event in
                    let start = event.timestamp ?? .distantPast
                    // stored duration is whole minutes, rounded
                    let end = event.tempBasal?.endDate
                        ?? start.addingTimeInterval(Double(event.tempBasal?.duration ?? 0) * 60)
                    return ScheduledBasalInference.BasalEvent(
                        start: start,
                        end: end,
                        rate: event.tempBasal?.rate?.decimalValue ?? 0,
                        isScheduled: event.tempBasal?.isScheduledBasal ?? false
                    )
                },
                suspensions: suspendAndResumeEvents.compactMap { event in
                    event.timestamp.map { ($0, event.type == EventType.pumpSuspend.rawValue) }
                },
                profile: basalProfile,
                now: now,
                timeZone: TimeZone.current
            )
        }

        var showCarbsRequiredBadge: Bool = true
        var enableQuickPickTreatments: Bool = false
        var quickPickBolusSuggestions: [Decimal] = []
        var quickPickCarbSuggestions: [Decimal] = []
        private(set) var setupPumpEntry: PumpCatalogEntry?
        var minForecast: [Int] = []
        var maxForecast: [Int] = []
        var minCount: Int = 12 // count of Forecasts drawn in 5 min distances, i.e. 12 means a min of 1 hour
        /// Highest `index` across every stored forecast curve — the horizon of the longest
        /// prediction, in 5-minute steps. Sets how far right the chart reaches in `.lines`
        /// mode, where whole curves are drawn rather than the shortest-curve band.
        var maxForecastIndex: Int = 0
        var forecastDisplayType: ForecastDisplayType = .cone

        var minYAxisValue: Decimal = 39
        var maxYAxisValue: Decimal = 200

        var minValueCobChart: Decimal = 0
        var maxValueCobChart: Decimal = 20

        var minValueIobChart: Decimal = 0
        var maxValueIobChart: Decimal = 5

        // ISF shares the COB/IOB axis. Buffered like the bounds above so neither the chart
        // nor the selection overlay ever walks the determinations (and faults Core Data)
        // while rendering; 0...0 means "no ISF data" and leaves the domain untouched.
        var minValueIsfChart: Decimal = 0
        var maxValueIsfChart: Decimal = 0

        /// Bolus amount a label must exceed in `.aboveAverageSMBFactor` mode (average SMB ×
        /// multiplier). `nil` means "no cutoff" — either another threshold mode is active or
        /// there are no SMBs to average. Recomputed only when pump history or the setting
        /// changes, never while drawing.
        var smbBolusDisplayCutoff: Decimal?

        let viewContext = CoreDataStack.shared.persistentContainer.viewContext

        // MARK: - NSFetchedResultsControllers

        //
        // Each Core Data backed array on this state model is driven by an NSFetchedResultsController
        // bound to the viewContext. The controllers keep their `fetchedObjects` continuously in sync
        // with the viewContext (which in turn is fed by the persistent history merge in CoreDataStack)
        // and notify us via their delegate's `onContentChange` closure. This replaces the previous
        // hand-rolled `changedObjectsOnManagedObjectContextDidSavePublisher` + re-fetch approach.

        @ObservationIgnored let glucoseControllerDelegate = FetchedResultsControllerDelegate()
        @ObservationIgnored private(set) lazy var glucoseController: NSFetchedResultsController<GlucoseStored> = {
            let request = NSFetchRequest<GlucoseStored>(entityName: "GlucoseStored")
            request.sortDescriptors = [NSSortDescriptor(keyPath: \GlucoseStored.date, ascending: true)]
            request.predicate = NSPredicate.glucose(since: chartHistoryStartDate)
            request.fetchBatchSize = 50
            let controller = NSFetchedResultsController(
                fetchRequest: request,
                managedObjectContext: viewContext,
                sectionNameKeyPath: nil,
                cacheName: nil
            )
            controller.delegate = glucoseControllerDelegate
            return controller
        }()

        @ObservationIgnored let carbsControllerDelegate = FetchedResultsControllerDelegate()
        @ObservationIgnored private(set) lazy var carbsController: NSFetchedResultsController<CarbEntryStored> = {
            let request = NSFetchRequest<CarbEntryStored>(entityName: "CarbEntryStored")
            request.sortDescriptors = [NSSortDescriptor(keyPath: \CarbEntryStored.date, ascending: false)]
            request.predicate = NSPredicate.carbsForChart(since: chartHistoryStartDate)
            request.fetchBatchSize = 5
            let controller = NSFetchedResultsController(
                fetchRequest: request,
                managedObjectContext: viewContext,
                sectionNameKeyPath: nil,
                cacheName: nil
            )
            controller.delegate = carbsControllerDelegate
            return controller
        }()

        @ObservationIgnored let fpuControllerDelegate = FetchedResultsControllerDelegate()
        @ObservationIgnored private(set) lazy var fpuController: NSFetchedResultsController<CarbEntryStored> = {
            let request = NSFetchRequest<CarbEntryStored>(entityName: "CarbEntryStored")
            request.sortDescriptors = [NSSortDescriptor(keyPath: \CarbEntryStored.date, ascending: false)]
            request.predicate = NSPredicate.fpusForChart(since: chartHistoryStartDate)
            let controller = NSFetchedResultsController(
                fetchRequest: request,
                managedObjectContext: viewContext,
                sectionNameKeyPath: nil,
                cacheName: nil
            )
            controller.delegate = fpuControllerDelegate
            return controller
        }()

        @ObservationIgnored let enactedDeterminationControllerDelegate = FetchedResultsControllerDelegate()
        @ObservationIgnored private(set) lazy var enactedDeterminationController: NSFetchedResultsController<OrefDetermination> =
            {
                let request = NSFetchRequest<OrefDetermination>(entityName: "OrefDetermination")
                request.sortDescriptors = [NSSortDescriptor(keyPath: \OrefDetermination.deliverAt, ascending: false)]
                request.predicate = NSPredicate.enactedDetermination
                request.fetchLimit = 1
                let controller = NSFetchedResultsController(
                    fetchRequest: request,
                    managedObjectContext: viewContext,
                    sectionNameKeyPath: nil,
                    cacheName: nil
                )
                controller.delegate = enactedDeterminationControllerDelegate
                return controller
            }()

        @ObservationIgnored let determinationControllerDelegate = FetchedResultsControllerDelegate()
        @ObservationIgnored private(set) lazy var determinationController: NSFetchedResultsController<OrefDetermination> = {
            let request = NSFetchRequest<OrefDetermination>(entityName: "OrefDetermination")
            request.sortDescriptors = [NSSortDescriptor(keyPath: \OrefDetermination.deliverAt, ascending: false)]
            request.predicate = NSPredicate.determinationsForCobIobCharts(since: chartHistoryStartDate)
            request.fetchBatchSize = 50
            let controller = NSFetchedResultsController(
                fetchRequest: request,
                managedObjectContext: viewContext,
                sectionNameKeyPath: nil,
                cacheName: nil
            )
            controller.delegate = determinationControllerDelegate
            return controller
        }()

        @ObservationIgnored let insulinControllerDelegate = FetchedResultsControllerDelegate()
        @ObservationIgnored private(set) lazy var insulinController: NSFetchedResultsController<PumpEventStored> = {
            let request = NSFetchRequest<PumpEventStored>(entityName: "PumpEventStored")
            request.sortDescriptors = [NSSortDescriptor(keyPath: \PumpEventStored.timestamp, ascending: true)]
            request.predicate = NSPredicate.pumpHistory(since: chartHistoryStartDate)
            request.fetchBatchSize = 30
            let controller = NSFetchedResultsController(
                fetchRequest: request,
                managedObjectContext: viewContext,
                sectionNameKeyPath: nil,
                cacheName: nil
            )
            controller.delegate = insulinControllerDelegate
            return controller
        }()

        @ObservationIgnored let lastBolusControllerDelegate = FetchedResultsControllerDelegate()
        @ObservationIgnored private(set) lazy var lastBolusController: NSFetchedResultsController<PumpEventStored> = {
            let request = NSFetchRequest<PumpEventStored>(entityName: "PumpEventStored")
            request.sortDescriptors = [NSSortDescriptor(keyPath: \PumpEventStored.timestamp, ascending: false)]
            request.predicate = NSPredicate.lastPumpBolus
            request.fetchLimit = 1
            let controller = NSFetchedResultsController(
                fetchRequest: request,
                managedObjectContext: viewContext,
                sectionNameKeyPath: nil,
                cacheName: nil
            )
            controller.delegate = lastBolusControllerDelegate
            return controller
        }()

        @ObservationIgnored let overrideControllerDelegate = FetchedResultsControllerDelegate()
        @ObservationIgnored private(set) lazy var overrideController: NSFetchedResultsController<OverrideStored> = {
            let request = NSFetchRequest<OverrideStored>(entityName: "OverrideStored")
            request.sortDescriptors = [NSSortDescriptor(keyPath: \OverrideStored.date, ascending: false)]
            request.predicate = NSPredicate.lastActiveOverride
            let controller = NSFetchedResultsController(
                fetchRequest: request,
                managedObjectContext: viewContext,
                sectionNameKeyPath: nil,
                cacheName: nil
            )
            controller.delegate = overrideControllerDelegate
            return controller
        }()

        @ObservationIgnored let overrideRunControllerDelegate = FetchedResultsControllerDelegate()
        @ObservationIgnored private(set) lazy var overrideRunController: NSFetchedResultsController<OverrideRunStored> = {
            let request = NSFetchRequest<OverrideRunStored>(entityName: "OverrideRunStored")
            request.sortDescriptors = [NSSortDescriptor(keyPath: \OverrideRunStored.startDate, ascending: false)]
            request.predicate = NSPredicate.predicateForStartDate(since: chartHistoryStartDate)
            let controller = NSFetchedResultsController(
                fetchRequest: request,
                managedObjectContext: viewContext,
                sectionNameKeyPath: nil,
                cacheName: nil
            )
            controller.delegate = overrideRunControllerDelegate
            return controller
        }()

        @ObservationIgnored let tempTargetControllerDelegate = FetchedResultsControllerDelegate()
        @ObservationIgnored private(set) lazy var tempTargetController: NSFetchedResultsController<TempTargetStored> = {
            let request = NSFetchRequest<TempTargetStored>(entityName: "TempTargetStored")
            request.sortDescriptors = [NSSortDescriptor(keyPath: \TempTargetStored.date, ascending: false)]
            request.predicate = NSPredicate.tempTargetsForMainChart(since: chartHistoryStartDate)
            let controller = NSFetchedResultsController(
                fetchRequest: request,
                managedObjectContext: viewContext,
                sectionNameKeyPath: nil,
                cacheName: nil
            )
            controller.delegate = tempTargetControllerDelegate
            return controller
        }()

        @ObservationIgnored let tempTargetRunControllerDelegate = FetchedResultsControllerDelegate()
        @ObservationIgnored private(set) lazy var tempTargetRunController: NSFetchedResultsController<TempTargetRunStored> = {
            let request = NSFetchRequest<TempTargetRunStored>(entityName: "TempTargetRunStored")
            request.sortDescriptors = [NSSortDescriptor(keyPath: \TempTargetRunStored.startDate, ascending: false)]
            request.predicate = NSPredicate.predicateForStartDate(since: chartHistoryStartDate)
            let controller = NSFetchedResultsController(
                fetchRequest: request,
                managedObjectContext: viewContext,
                sectionNameKeyPath: nil,
                cacheName: nil
            )
            controller.delegate = tempTargetRunControllerDelegate
            return controller
        }()

        @ObservationIgnored let batteryControllerDelegate = FetchedResultsControllerDelegate()
        @ObservationIgnored private(set) lazy var batteryController: NSFetchedResultsController<OpenAPS_Battery> = {
            let request = NSFetchRequest<OpenAPS_Battery>(entityName: "OpenAPS_Battery")
            request.sortDescriptors = [NSSortDescriptor(keyPath: \OpenAPS_Battery.date, ascending: false)]
            request.predicate = NSPredicate.predicateFor30MinAgo
            let controller = NSFetchedResultsController(
                fetchRequest: request,
                managedObjectContext: viewContext,
                sectionNameKeyPath: nil,
                cacheName: nil
            )
            controller.delegate = batteryControllerDelegate
            return controller
        }()

        @ObservationIgnored let tddControllerDelegate = FetchedResultsControllerDelegate()
        @ObservationIgnored private(set) lazy var tddController: NSFetchedResultsController<TDDStored> = {
            let request = NSFetchRequest<TDDStored>(entityName: "TDDStored")
            request.sortDescriptors = [NSSortDescriptor(keyPath: \TDDStored.date, ascending: false)]
            request.predicate = NSPredicate.predicateForOneDayAgo
            request.fetchLimit = 1
            let controller = NSFetchedResultsController(
                fetchRequest: request,
                managedObjectContext: viewContext,
                sectionNameKeyPath: nil,
                cacheName: nil
            )
            controller.delegate = tddControllerDelegate
            return controller
        }()

        // MARK: - Fetch window re-anchoring

        //
        // Window predicates freeze their anchor at build time, so the unbounded controllers
        // are re-anchored to "now" on foreground. fetchLimit-1 and override controllers keep
        // the launch anchor on purpose; temp targets must re-anchor ("date >= now" disjunct).

        /// Called on `willEnterForegroundNotification`; idempotent at launch.
        @MainActor func reanchorFetchWindows() {
            reanchor(glucoseController, with: NSPredicate.glucose(since: chartHistoryStartDate)) {
                self.updateGlucoseFromController()
                // Re-sync the chart domain even if no new reading arrived while backgrounded.
                self.updateStartEndMarkers()
            }
            reanchor(carbsController, with: NSPredicate.carbsForChart(since: chartHistoryStartDate)) {
                self.updateCarbsFromController() }
            reanchor(fpuController, with: NSPredicate.fpusForChart(since: chartHistoryStartDate)) {
                self.updateFPUsFromController() }
            reanchor(determinationController, with: NSPredicate.determinationsForCobIobCharts(since: chartHistoryStartDate)) {
                self.updateDeterminationsFromController()
            }
            reanchor(insulinController, with: NSPredicate.pumpHistory(since: chartHistoryStartDate)) {
                self.updateInsulinFromController() }
            reanchor(overrideRunController, with: NSPredicate.predicateForStartDate(since: chartHistoryStartDate)) {
                self.updateOverrideRunsFromController()
            }
            reanchor(tempTargetController, with: NSPredicate.tempTargetsForMainChart(since: chartHistoryStartDate)) {
                self.updateTempTargetsFromController()
            }
            reanchor(tempTargetRunController, with: NSPredicate.predicateForStartDate(since: chartHistoryStartDate)) {
                self.updateTempTargetRunsFromController()
            }
            reanchor(batteryController, with: NSPredicate.predicateFor30MinAgo) { self.updateBatteryFromController() }
        }

        @MainActor private func reanchor<T: NSFetchRequestResult>(
            _ controller: NSFetchedResultsController<T>,
            with predicate: NSPredicate,
            republish: () -> Void
        ) {
            controller.fetchRequest.predicate = predicate
            do {
                try controller.performFetch()
                republish()
            } catch {
                warning(.ui, "Moving home fetch window for \(T.self) failed", error: error)
            }
        }

        private var subscriptions = Set<AnyCancellable>()

        /// Debounces the forecast recompute — the most expensive `onContentChange` callback,
        /// which a manual re-determine fires twice in quick succession.
        @ObservationIgnored var forecastUpdateTask: Task<Void, Never>?

        /// In-flight fetch for `extendedStatsPanel`; a newer refresh cancels it so results land in order.
        @ObservationIgnored var extendedStatsPanelTask: Task<Void, Never>?
        @ObservationIgnored var extendedStatsPanelRefreshedAt: Date?

        typealias PumpEvent = PumpEventStored.EventType

        override init() {
            super.init()
        }

        override func subscribe() {
            registerSubscribers()

            // Parallelize Setup functions
            setupHomeViewConcurrently()
        }

        private func setupHomeViewConcurrently() {
            Task {
                // We need to initialize settings and observers first
                await self.setupSettings()
                await self.setupPumpSettings()
                await self.setupCGMSettings()
                self.registerObservers()
                // After registering, so a change made meanwhile is not missed. This task is not on
                // the main actor, and SwiftUI reads the name on the main thread.
                await self.updateActiveTherapyProfileName()

                // Set up the NSFetchedResultsControllers. These are bound to the viewContext,
                // so `performFetch` and the initial population must run on the main actor.
                await self.setupGlucoseController()
                await self.setupCarbsController()
                await self.setupFPUController()
                await self.setupEnactedDeterminationController()
                await self.setupDeterminationController()
                await self.setupInsulinController()
                await self.setupLastBolusController()
                await self.setupOverrideController()
                await self.setupOverrideRunController()
                await self.setupTempTargetController()
                await self.setupTempTargetRunController()
                await self.setupBatteryController()
                await self.setupTDDController()

                // The rest can be initialized concurrently
                await withTaskGroup(of: Void.self) { group in
                    group.addTask {
                        await self.setupBasalProfile()
                    }
                    group.addTask {
                        await self.setupGlucoseTargets()
                    }
                    group.addTask {
                        self.setupReservoir()
                    }
                    group.addTask {
                        self.iobService.updateIOB()
                    }
                }
            }
        }

        private func registerSubscribers() {
            iobService.iobPublisher
                .receive(on: DispatchQueue.main)
                .sink { [weak self] _ in
                    guard let self = self else { return }
                    self.currentIOB = self.iobService.currentIOB ?? 0
                    self.iobProjection = self.iobService.iobProjection.compactMap { entry in
                        entry.time.map { ProjectionPoint(date: $0, value: NSDecimalNumber(decimal: entry.iob).doubleValue) }
                    }
                }
                .store(in: &subscriptions)

            // core-data-fixes drives Core Data updates via NSFetchedResultsController delegates,
            // so dev's glucose/carbs updatePublisher sinks and the coreDataPublisher-based
            // registerHandlers() are obsolete here. Only the bolus-status subscription (a genuinely
            // new feature, consumed by HomeRootView) is carried over, wired in our subscriber style.
            provider.deviceManager.bolusTrigger
                .receive(on: DispatchQueue.main)
                .weakAssign(to: \.bolusStatus, on: self)
                .store(in: &subscriptions)
        }

        /// Main actor because SwiftUI reads `activeTherapyProfileName` while drawing the chart.
        @MainActor func updateActiveTherapyProfileName() {
            activeTherapyProfileName = therapyProfileManager.profiles().count > 1 ? therapyProfileManager.activeProfileName : nil
        }

        private func registerObservers() {
            broadcaster.register(TherapyProfilesObserver.self, observer: self)
            broadcaster.register(DeterminationObserver.self, observer: self)
            broadcaster.register(SettingsObserver.self, observer: self)
            broadcaster.register(PreferencesObserver.self, observer: self)
            broadcaster.register(PumpSettingsObserver.self, observer: self)
            broadcaster.register(BasalProfileObserver.self, observer: self)
            broadcaster.register(BGTargetsObserver.self, observer: self)
            broadcaster.register(PumpReservoirObserver.self, observer: self)
            broadcaster.register(PumpDeactivatedObserver.self, observer: self)
            broadcaster.register(SnoozeObserver.self, observer: self)

            timer.eventHandler = { [weak self] in
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    self.timerDate = Date()
                    // pump status is not observable; a status-only change writes no event
                    if self.manualTempBasal != self.apsManager.isManualTempBasal {
                        self.manualTempBasal = self.apsManager.isManualTempBasal
                    }
                    // The publisher only re-emits on state changes; re-pull
                    // so the arc + countdowns + status text advance during
                    // warmup / stabilizing / expiry. Simulator has no
                    // CGMManager, so fall back to reading its synthetic
                    // lifecycle / highlight so the bobble sees the same
                    // data shape a real CGM would deliver. Other non-manager
                    // sources publish their own state through `GlucoseSource`.
                    let manager = self.fetchGlucoseManager.cgmManager
                    let source = self.fetchGlucoseManager.glucoseSource
                    // Recalculate bridge countdowns and freshness without another glucose fetch.
                    (source as? AppGroupSource)?.refreshCGMStatus(at: self.timerDate)
                    let progress: DeviceLifecycleProgress?
                    let displayState: CgmDisplayState?
                    if let manager {
                        progress = manager.cgmLifecycleProgress
                        displayState = manager.cgmStatusHighlight.map {
                            CgmDisplayState(
                                localizedMessage: $0.localizedMessage,
                                imageName: $0.imageName,
                                status: CgmDisplayStatus.from($0.state)
                            )
                        }
                    } else if let sim = source as? GlucoseSimulatorSource {
                        progress = sim.cgmLifecycleProgress
                        displayState = sim.cgmStatusHighlight.map {
                            CgmDisplayState(
                                localizedMessage: $0.localizedMessage,
                                imageName: $0.imageName,
                                status: CgmDisplayStatus.from($0.state)
                            )
                        }
                    } else {
                        progress = source?.cgmProgressHighlight.value
                        displayState = source?.cgmDisplayState.value
                    }
                    self.cgmProgressHighlight = progress
                    self.cgmDisplayState = displayState
                    self.cgmSensorExpiresAt = CGMSensorLifecycle.resolveSensorExpiresAt(
                        manager: manager,
                        glucoseSource: source
                    )
                    self.cgmWarmupEndsAt = CGMSensorLifecycle.resolveWarmupEndsAt(manager: manager, glucoseSource: source)
                }
            }
            timer.resume()

            Foundation.NotificationCenter.default.publisher(for: UIApplication.willEnterForegroundNotification)
                .sink { [weak self] _ in
                    Task { @MainActor in
                        (self?.fetchGlucoseManager.glucoseSource as? AppGroupSource)?.refreshCGMStatus()
                        self?.reanchorFetchWindows()
                    }
                }
                .store(in: &lifetime)

            fetchGlucoseManager.cgmDisplayState
                .receive(on: DispatchQueue.main)
                .sink { [weak self] state in self?.cgmDisplayState = state }
                .store(in: &lifetime)
            fetchGlucoseManager.cgmProgressHighlight
                .receive(on: DispatchQueue.main)
                .sink { [weak self] progress in
                    guard let self else { return }
                    self.cgmProgressHighlight = progress
                    self.cgmSensorExpiresAt = CGMSensorLifecycle.resolveSensorExpiresAt(
                        manager: self.fetchGlucoseManager.cgmManager,
                        glucoseSource: self.fetchGlucoseManager.glucoseSource
                    )
                    self.cgmWarmupEndsAt = CGMSensorLifecycle.resolveWarmupEndsAt(
                        manager: self.fetchGlucoseManager.cgmManager,
                        glucoseSource: self.fetchGlucoseManager.glucoseSource
                    )
                }
                .store(in: &lifetime)

            apsManager.isLooping
                .receive(on: DispatchQueue.main)
                .weakAssign(to: \.isLooping, on: self)
                .store(in: &lifetime)

            apsManager.lastLoopDateSubject
                .receive(on: DispatchQueue.main)
                .weakAssign(to: \.lastLoopDate, on: self)
                .store(in: &lifetime)

            tidepoolManager.tidepoolLoginRequired
                .receive(on: DispatchQueue.main)
                .weakAssign(to: \.tidepoolLoginRequired, on: self)
                .store(in: &lifetime)

            apsManager.pumpName
                .receive(on: DispatchQueue.main)
                .weakAssign(to: \.pumpName, on: self)
                .store(in: &lifetime)

            apsManager.pumpExpiresAtDate
                .receive(on: DispatchQueue.main)
                .weakAssign(to: \.pumpExpiresAtDate, on: self)
                .store(in: &lifetime)

            apsManager.pumpActivatedAtDate
                .receive(on: DispatchQueue.main)
                .weakAssign(to: \.pumpActivatedAtDate, on: self)
                .store(in: &lifetime)

            apsManager.lastError
                .receive(on: DispatchQueue.main)
                .map { [weak self] error in
                    self?.errorDate = error == nil ? nil : Date()
                    return error?.localizedDescription
                }
                .weakAssign(to: \.errorMessage, on: self)
                .store(in: &lifetime)

            apsManager.bolusProgress
                .receive(on: DispatchQueue.main)
                .weakAssign(to: \.bolusProgress, on: self)
                .store(in: &lifetime)

            apsManager.pumpDisplayState
                .receive(on: DispatchQueue.main)
                .sink { [weak self] state in
                    guard let self = self else { return }
                    self.pumpDisplayState = state
                    self.isPumpStateKnown = true
                    if state == nil {
                        self.reservoirKind = nil
                        self.reservoir = nil
                        self.battery = nil
                        self.pumpName = ""
                        self.pumpExpiresAtDate = nil
                        self.shouldDisplayPumpSetupSheet = false
                    } else {
                        self.setupReservoir()
                        self.displayPumpStatusHighlightMessage()
                        self.displayPumpStatusBadge()
                        self.setupBatteryArray()
                    }
                }
                .store(in: &lifetime)
        }

        private enum SettingType {
            case basal
            case carbRatio
            case bgTarget
            case isf
        }

        @MainActor private func setupSettings() async {
            units = settingsManager.settings.units
            dosingMode = settingsManager.settings.dosingMode
            lastLoopDate = apsManager.lastLoopDate
            alarm = provider.glucoseStorage.alarm
            manualTempBasal = apsManager.isManualTempBasal
            isSmoothingEnabled = settingsManager.settings.smoothGlucose
            glucoseColorScheme = settingsManager.settings.glucoseColorScheme
            autosensMax = settingsManager.preferences.autosensMax
            lowGlucose = settingsManager.settings.low
            highGlucose = settingsManager.settings.high
            eA1cDisplayUnit = settingsManager.settings.eA1cDisplayUnit
            displayXgridLines = settingsManager.settings.xGridLines
            displayYgridLines = settingsManager.settings.yGridLines
            showGlucoseEpisodes = settingsManager.settings.showGlucoseEpisodes
            bolusDisplayThreshold = settingsManager.settings.bolusDisplayThreshold
            bolusDisplayThresholdMultiplier = settingsManager.settings.bolusDisplayThresholdMultiplier
            // the insulin fetch may have run before the setting was loaded
            updateSMBBolusDisplayCutoff()
            showGlucosePeaks = settingsManager.settings.showGlucosePeaks
            thresholdLines = settingsManager.settings.rulerMarks
            showCarbsRequiredBadge = settingsManager.settings.showCarbsRequiredBadge
            enableQuickPickTreatments = settingsManager.settings.enableQuickPickTreatments
            forecastDisplayType = settingsManager.settings.forecastDisplayType
            isExerciseModeActive = settingsManager.preferences.exerciseMode
            highTTraisesSens = settingsManager.preferences.highTemptargetRaisesSensitivity
            lowTTlowersSens = settingsManager.preferences.lowTemptargetLowersSensitivity
            settingHalfBasalTarget = settingsManager.preferences.halfBasalExerciseTarget
            maxIOB = settingsManager.preferences.maxIOB
            homeStatsPanelRange = settingsManager.settings.homeStatsPanelRange
        }

        @MainActor private func setupCGMSettings() async {
            cgmAvailable = fetchGlucoseManager.cgmGlucoseSourceType != CGMType.none

            listOfCGM = DeviceCatalog.cgmModels

            switch settingsManager.settings.cgm {
            case .plugin:
                if let cgmPluginInfo = listOfCGM.first(where: { $0.id == settingsManager.settings.cgmPluginIdentifier }) {
                    cgmCurrent = CGMModel(
                        id: settingsManager.settings.cgmPluginIdentifier,
                        type: .plugin,
                        displayName: cgmPluginInfo.displayName,
                        subtitle: cgmPluginInfo.subtitle
                    )
                } else {
                    // no more type of plugin available - fallback to default
                    cgmCurrent = cgmDefaultModel
                }
            default:
                cgmCurrent = CGMModel(
                    id: settingsManager.settings.cgm.id,
                    type: settingsManager.settings.cgm,
                    displayName: settingsManager.settings.cgm.displayName,
                    subtitle: settingsManager.settings.cgm.subtitle
                )
            }
        }

        func addPump(_ entry: PumpCatalogEntry) {
            setupPumpEntry = entry
            shouldDisplayPumpSetupSheet = true
        }

        func addCGM(cgm: CGMModel) {
            cgmCurrent = cgm
            switch cgmCurrent.type {
            case .plugin:
                shouldDisplayCGMSetupSheet = true
            default:
                shouldDisplayCGMSetupSheet = true
                settingsManager.settings.cgm = cgmCurrent.type
                settingsManager.settings.cgmPluginIdentifier = ""
                fetchGlucoseManager.updateGlucoseSource(cgmGlucoseSourceType: cgmCurrent.type, cgmGlucosePluginId: cgmCurrent.id)
                broadcaster.notify(GlucoseObserver.self, on: .main) {
                    $0.glucoseDidUpdate([])
                }
            }
        }

        func deleteCGM() {
            fetchGlucoseManager.performOnCGMManagerQueue {
                // Call plugin functionality on the manager queue (or at least attempt to)
                Task {
                    await self.fetchGlucoseManager?.deleteGlucoseSource()

                    // UI updates go back to Main
                    await MainActor.run {
                        self.shouldDisplayCGMSetupSheet = false
                        self.broadcaster.notify(GlucoseObserver.self, on: .main) {
                            $0.glucoseDidUpdate([])
                        }
                    }
                }
            }
        }

        /// Display the eventual status message provided by the manager of the pump
        /// Only display if state is warning or critical message else return nil
        func displayPumpStatusHighlightMessage(_ didDeactivate: Bool = false) {
            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                if let statusHighlight = self.provider.deviceManager.pumpManager?.pumpStatusHighlight,
                   statusHighlight.state == .warning || statusHighlight.state == .critical, !didDeactivate
                {
                    pumpStatusHighlightMessage = (statusHighlight.state == .warning ? "⚠️\n" : "‼️\n") + statusHighlight
                        .localizedMessage
                    // Omnipod's lost or uncertain connection shows "!?" instead of the "!" every other critical message has;
                    // the kit's own strings, looked up as it does, so the match holds in any language
                    let connectionLost = self.provider.deviceManager.pumpManager is OmniPumpManager
                        && ["Signal Loss", "Comms Issue"].contains {
                            NSLocalizedString($0, bundle: Bundle(for: OmniPumpManager.self), comment: "")
                                == statusHighlight.localizedMessage
                        }
                    pumpStatusHighlight = PumpView.Highlight(
                        symbol: connectionLost ? "exclamationmark.questionmark" : statusHighlight.imageName,
                        message: statusHighlight.localizedMessage,
                        isCritical: statusHighlight.state == .critical
                    )
                } else {
                    pumpStatusHighlightMessage = nil
                    pumpStatusHighlight = nil
                }
            }
        }

        func displayPumpStatusBadge(_ didDeactivate: Bool = false) {
            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                if let statusBadge = self.provider.deviceManager.pumpManager?.pumpStatusBadge,
                   let image = statusBadge.image, !didDeactivate
                {
                    pumpStatusBadgeImage = image
                    pumpStatusBadgeColor = statusBadge.state == .critical ? .critical : .warning

                } else {
                    pumpStatusBadgeImage = nil
                    pumpStatusBadgeColor = nil
                }
            }
        }

        func runLoop() {
            provider.heartbeatNow()
        }

        /// The phone has no pump while Apple Watch has it: the watch stops its bolus.
        private func cancelWatchBolus(_ bolus: WatchLoanBolusProgress) {
            isStoppingWatchBolus = true
            Task { @MainActor in
                // a lost request must not block another try; a second cancel names the same bolus
                try? await Task.sleep(for: .seconds(WatchRequest.slowAfter))
                self.isStoppingWatchBolus = false
            }
            Task {
                let result = await resolver?.resolve(WatchLoanCoordinator.self)?
                    .cancelWatchBolus(startedAt: bolus.startedAt) ?? .notSent
                await MainActor.run {
                    self.isStoppingWatchBolus = false
                    if result == .answered(.done) {
                        self.watchBolus = nil
                    } else {
                        self.watchBolusCancelFailure = result.text(for: .cancelBolus(startedAt: bolus.startedAt))
                    }
                }
            }
        }

        func showProgressView() {
            glucoseStorage
                .isGlucoseDataFresh(glucoseFromPersistence.first?.date) ? (waitForSuggestion = true) : (waitForSuggestion = false)
        }

        func cancelBolus() {
            if let watchBolus {
                return cancelWatchBolus(watchBolus)
            }
            Task {
                await apsManager.cancelBolus(nil)

                // perform determine basal sync, otherwise you have could end up with too much iob when opening the calculator again
                try await apsManager.determineBasalSync()
            }
        }

        private func setupPumpSettings() async {
            let settings = await provider.pumpSettings()
            await MainActor.run {
                self.maxBasal = settings.maxBasal
                self.pumpInitialSettings.maxBasalRateUnitsPerHour = Double(settings.maxBasal)
                self.pumpInitialSettings.maxBolusUnits = Double(settings.maxBolus)
            }
        }

        private func setupBasalProfile() async {
            let basalProfile = await provider.getBasalProfile()
            await MainActor.run {
                self.basalProfile = basalProfile

                if let schedule = BasalRateSchedule(
                    dailyItems: basalProfile
                        .map {
                            RepeatingScheduleValue(
                                startTime: TimeInterval($0.minutes * 60),
                                value: Double($0.rate).roundedDouble(toPlaces: 3)
                            ) }
                ) {
                    self.pumpInitialSettings.basalSchedule = schedule
                }
            }
        }

        func setupGlucoseTargets() async {
            let bgTargets = await provider.getBGTargets()
            let targetProfiles = processFetchedTargets(bgTargets, startMarker: startMarker)
            let currentTarget = bgTargets.currentTarget()
            await MainActor.run {
                self.bgTargets = bgTargets
                self.targetProfiles = targetProfiles
                if let currentTarget {
                    self.currentGlucoseTarget = currentTarget
                    // The target is one of the dynamic colour's inputs.
                    self.rebuildGlucoseDots()
                }
            }
        }

        /// Which reservoir the header draws, from the pump's type, so a pump between pods keeps its own graphic. nil
        /// until the pump manager is known (the header draws before the view is configured) or without a pump.
        var reservoirKind: ReservoirGraphic.Kind?

        private func updateReservoirKind() {
            reservoirKind = switch provider?.deviceManager.pumpManager {
            case is OmniPumpManager: .pod
            case let medtrum as MedtrumPumpManager: .medtrum(capacity: medtrum.pumpReservoirCapacity)
            case is DanaKitPumpManager: .dana
            case let pump?: .tube(capacity: pump.pumpReservoirCapacity)
            case nil: nil
            }
        }

        private func setupReservoir() {
            Task {
                let reservoir = await provider.pumpReservoir()
                await MainActor.run {
                    self.updateReservoirKind()
                    // UI only: the stored value stays "50+", so nothing estimated gets uploaded
                    if reservoir == 0xDEAD_BEEF,
                       let estimate = (self.provider.deviceManager.pumpManager as? OmniPumpManager)?.state.estimatedReservoirLevel
                    {
                        self.reservoir = Decimal(estimate)
                    } else {
                        self.reservoir = reservoir
                    }
                }
            }
        }
    }
}

extension Home.StateModel:
    DeterminationObserver,
    SettingsObserver,
    PreferencesObserver,
    PumpSettingsObserver,
    BasalProfileObserver,
    BGTargetsObserver,
    PumpReservoirObserver,
    PumpDeactivatedObserver,
    SnoozeObserver,
    TherapyProfilesObserver
{
    @MainActor func snoozeDidChange(_ untilDate: Date) {
        alarmsSnoozeUntil = untilDate
    }

    func determinationDidUpdate(_: Determination) {
        waitForSuggestion = false
    }

    func settingsDidChange(_ settings: TrioSettings) {
        dosingMode = settings.dosingMode
        units = settingsManager.settings.units
        manualTempBasal = apsManager.isManualTempBasal
        isSmoothingEnabled = settingsManager.settings.smoothGlucose
        lowGlucose = settingsManager.settings.low
        highGlucose = settingsManager.settings.high
        Task {
            await setupGlucoseTargets()
        }
        eA1cDisplayUnit = settingsManager.settings.eA1cDisplayUnit
        glucoseColorScheme = settingsManager.settings.glucoseColorScheme
        displayXgridLines = settingsManager.settings.xGridLines
        displayYgridLines = settingsManager.settings.yGridLines
        showGlucoseEpisodes = settingsManager.settings.showGlucoseEpisodes
        thresholdLines = settingsManager.settings.rulerMarks
        showGlucosePeaks = settingsManager.settings.showGlucosePeaks
        updateGlucosePeaks()
        // the user interface settings' switch for the Boost band
        if (settingsManager.preferences.boostMode == .active && settings.showBoostBand) != showsBoostModeBand {
            Task { @MainActor in self.refreshBoostModeBand() }
        }
        bolusDisplayThreshold = settingsManager.settings.bolusDisplayThreshold
        bolusDisplayThresholdMultiplier = settingsManager.settings.bolusDisplayThresholdMultiplier
        Task { @MainActor in
            updateSMBBolusDisplayCutoff()
            // The thresholds above define what counts as an excursion.
            updateGlucoseEpisodes()
            // The display unit and all four dynamic-colour inputs are settings, so the
            // pre-resolved points have to be derived again from here.
            rebuildGlucoseDots()
        }
        showCarbsRequiredBadge = settingsManager.settings.showCarbsRequiredBadge
        enableQuickPickTreatments = settingsManager.settings.enableQuickPickTreatments
        forecastDisplayType = settingsManager.settings.forecastDisplayType
        homeStatsPanelRange = settingsManager.settings.homeStatsPanelRange
        // range, face or time-in-range type may have changed
        Task { @MainActor in
            refreshExtendedStatsPanel(force: true)
        }
        cgmAvailable = (fetchGlucoseManager.cgmGlucoseSourceType != CGMType.none)
        displayPumpStatusHighlightMessage()
        displayPumpStatusBadge()
        setupBatteryArray()
        Task {
            await setupCGMSettings()
        }
        if settingsManager.settings.cgm == .none, shouldRunDeleteOnSettingsChange {
            shouldRunDeleteOnSettingsChange = false
            cgmCurrent = cgmDefaultModel
            DispatchQueue.main.async {
                self.broadcaster.notify(GlucoseObserver.self, on: .main) {
                    $0.glucoseDidUpdate([])
                }
            }
        } else {
            shouldRunDeleteOnSettingsChange = true
        }
    }

    func preferencesDidChange(_: Preferences) {
        autosensMax = settingsManager.preferences.autosensMax
        settingHalfBasalTarget = settingsManager.preferences.halfBasalExerciseTarget
        highTTraisesSens = settingsManager.preferences.highTemptargetRaisesSensitivity
        isExerciseModeActive = settingsManager.preferences.exerciseMode
        lowTTlowersSens = settingsManager.preferences.lowTemptargetLowersSensitivity
        maxIOB = settingsManager.preferences.maxIOB
        Task { @MainActor in self.refreshBoostModeBand() }
    }

    /// Reloads the mode band from Boost's cycle log, off the main actor. Shown only while Boost doses (active mode), and
    /// only if the user interface settings show it.
    @MainActor func refreshBoostModeBand() {
        showsBoostModeBand = settingsManager.preferences.boostMode == .active && settingsManager.settings.showBoostBand
        guard showsBoostModeBand else {
            boostModeSpans = []
            boostMealSpans = []
            return
        }
        Task.detached(priority: .utility) { [weak self] in
            let rows = BoostModeBand.load()
            await MainActor.run {
                if self?.boostModeSpans != rows.modes { self?.boostModeSpans = rows.modes }
                if self?.boostMealSpans != rows.meals { self?.boostMealSpans = rows.meals }
            }
        }
    }

    func pumpSettingsDidChange(_: PumpSettings) {
        Task {
            await setupPumpSettings()
            setupBatteryArray()
        }
    }

    func therapyProfilesDidChange() {
        // TherapyProfileManager notifies on the main queue.
        MainActor.assumeIsolated {
            updateActiveTherapyProfileName()
        }
    }

    func basalProfileDidChange(_: [BasalProfileEntry]) {
        Task {
            await setupBasalProfile()
        }
    }

    func bgTargetsDidChange(_: BGTargets) {
        Task {
            await setupGlucoseTargets()
        }
    }

    func pumpReservoirDidChange(_: Decimal?) {
        setupReservoir()
        displayPumpStatusHighlightMessage()
        displayPumpStatusBadge()
    }

    func pumpDeactivatedDidChange() {
        displayPumpStatusHighlightMessage(true)
        displayPumpStatusBadge(true)
        batteryFromPersistence = []
    }
}

extension Home.StateModel: PumpManagerOnboardingDelegate {
    func pumpManagerOnboarding(didCreatePumpManager pumpManager: PumpManagerUI) {
        provider.apsManager.pumpManager = pumpManager
        if let insulinType = pumpManager.status.insulinType {
            settingsManager.updateInsulinCurve(insulinType)
        }
    }

    func pumpManagerOnboarding(didOnboardPumpManager _: PumpManagerUI) {
        // nothing to do
    }

    func pumpManagerOnboarding(didPauseOnboarding _: PumpManagerUI) {
        // nothing to do
    }
}
