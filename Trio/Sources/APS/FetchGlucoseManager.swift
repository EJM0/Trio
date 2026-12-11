import Combine
import CoreData
import Foundation
import LoopKit
import LoopKitUI
import SwiftDate
import Swinject
import UIKit

protocol FetchGlucoseManager: SourceInfoProvider {
    func updateGlucoseSource(cgmGlucoseSourceType: CGMType, cgmGlucosePluginId: String, newManager: CGMManagerUI?)
    func deleteGlucoseSource() async
    func removeCalibrations()
    func newGlucoseFromCgmManager(newGlucose: [BloodGlucose])
    /// Notes to Nightscout a sensor state without reliable glucose, once per
    /// state; see `CGMSensorStateLog`. Call on every reading.
    func reportCGMSensorObservation(_ observation: CGMSensorObservation)
    func startCGMSensorSession(startedAt: Date)
    /// The readings the next smoothing pass reads, raw: what a watch loan needs to smooth as the phone does.
    func smoothingWindow() async throws -> [WatchLoanSnapshot.RawReading]
    var glucoseSource: GlucoseSource? { get }
    var cgmManager: CGMManagerUI? { get }
    var cgmGlucoseSourceType: CGMType { get set }
    var cgmGlucosePluginId: String { get }
    var settingsManager: SettingsManager! { get }
    var shouldSyncToRemoteService: Bool { get }
    var cgmDisplayState: CurrentValueSubject<CgmDisplayState?, Never> { get }
    var xDrip4iOSCGMState: CurrentValueSubject<XDrip4iOSCGMState?, Never> { get }
    var cgmProgressHighlight: CurrentValueSubject<DeviceLifecycleProgress?, Never> { get }
    /// Routes CGMManager-issued alerts (sensor failure, signal loss, expiry,
    /// etc.) into the unified `TrioAlertManager` pipeline. Read by
    /// `PluginSource.issueAlert` / `retractAlert`.
    var trioAlertManager: TrioAlertManager! { get }
}

extension FetchGlucoseManager {
    func updateGlucoseSource(cgmGlucoseSourceType: CGMType, cgmGlucosePluginId: String) {
        updateGlucoseSource(cgmGlucoseSourceType: cgmGlucoseSourceType, cgmGlucosePluginId: cgmGlucosePluginId, newManager: nil)
    }
}

final class BaseFetchGlucoseManager: FetchGlucoseManager, Injectable {
    private let processQueue = DispatchQueue(label: "BaseGlucoseManager.processQueue")

    @Injected() var broadcaster: Broadcaster!
    @Injected() var glucoseStorage: GlucoseStorage!
    @Injected() var nightscoutManager: NightscoutManager!
    @Injected() var settingsManager: SettingsManager!
    @Injected() var healthKitManager: HealthKitManager!
    @Injected() var deviceDataManager: DeviceDataManager!
    @Injected() var pluginCGMManager: PluginManager!
    @Injected() var calibrationService: CalibrationService!
    @Injected() var trioAlertManager: TrioAlertManager!
    @Injected() private var deviceLogStore: DeviceLogStore!

    /// Guarded by `sensorStateLock`.
    @Persisted(key: "cgmSensorStateLog") private var sensorStateLog = CGMSensorStateLog()
    private let sensorStateLock = NSRecursiveLock()

    private var lifetime = Lifetime()
    private let timer = DispatchTimer(timeInterval: 1.minutes.timeInterval)
    var cgmGlucoseSourceType: CGMType = .none
    var cgmGlucosePluginId: String = ""
    var cgmManager: CGMManagerUI? {
        didSet {
            rawCGMManager = cgmManager?.rawValue
            UserDefaults.standard.clearLegacyCGMManagerRawValue()
        }
    }

    @PersistedProperty(key: "CGMManagerState") var rawCGMManager: CGMManager.RawValue?

    private lazy var simulatorSource = GlucoseSimulatorSource()

    /// Enforce mutual exclusion on calls to glucoseStoreAndHeartDecision
    private let glucoseStoreAndHeartLock = DispatchSemaphore(value: 1)

    var shouldSyncToRemoteService: Bool {
        guard let cgmManager = cgmManager else {
            return true
        }
        return cgmManager.shouldSyncToRemoteService
    }

    var shouldSmoothGlucose: Bool = false

    init(resolver: Resolver) {
        injectServices(resolver)
        // init at the start of the app
        cgmGlucoseSourceType = settingsManager.settings.cgm
        cgmGlucosePluginId = settingsManager.settings.cgmPluginIdentifier
        // load cgmManager
        updateGlucoseSource(
            cgmGlucoseSourceType: settingsManager.settings.cgm,
            cgmGlucosePluginId: settingsManager.settings.cgmPluginIdentifier
        )
        shouldSmoothGlucose = settingsManager.settings.smoothGlucose
        subscribe()
    }

    /// The function used to start the timer sync - Function of the variable defined in config
    private func subscribe() {
        timer.publisher
            .receive(on: processQueue)
            .flatMap { [self] _ -> AnyPublisher<[BloodGlucose], Never> in
                if let glucoseSource = self.glucoseSource {
                    return glucoseSource.fetch(self.timer).eraseToAnyPublisher()
                } else {
                    return Empty(completeImmediately: false).eraseToAnyPublisher()
                }
            }
            .sink { glucose in
                debug(.cgm, "Glucose source returned \(glucose.count) readings")
                Publishers.CombineLatest(
                    Just(glucose),
                    Just(self.glucoseStorage.syncDate())
                )
                .eraseToAnyPublisher()
                .sink { newGlucose, syncDate in
                    self.glucoseStoreAndHeartLock.wait()
                    Task {
                        do {
                            try await self.glucoseStoreAndHeartDecision(
                                syncDate: syncDate,
                                glucose: newGlucose
                            )
                        } catch {
                            warning(.cgm, "Storing glucose failed", error: error)
                        }
                        self.glucoseStoreAndHeartLock.signal()
                    }
                }
                .store(in: &self.lifetime)
            }
            .store(in: &lifetime)
        timer.fire()
        timer.resume()

        broadcaster.register(SettingsObserver.self, observer: self)
    }

    /// Store new glucose readings from the CGM manager
    ///
    /// This function enables plugin CGM managers to send new glucose readings directly
    /// to the FetchGlucoseManager, bypassing the Combine pipeline. By bypassing the
    /// Combine pipeline CGM managers can send backfill glucose readings, which come
    /// right after a new glucose reading, typically.
    func newGlucoseFromCgmManager(newGlucose: [BloodGlucose]) {
        glucoseStoreAndHeartLock.wait()
        let syncDate = glucoseStorage.syncDate()
        Task {
            do {
                try await glucoseStoreAndHeartDecision(
                    syncDate: syncDate,
                    glucose: newGlucose
                )
            } catch {
                warning(.cgm, "Storing glucose from the CGM failed", error: error)
            }
            glucoseStoreAndHeartLock.signal()
        }
    }

    let cgmDisplayState = CurrentValueSubject<CgmDisplayState?, Never>(nil)
    let xDrip4iOSCGMState = CurrentValueSubject<XDrip4iOSCGMState?, Never>(nil)
    let cgmProgressHighlight = CurrentValueSubject<DeviceLifecycleProgress?, Never>(nil)
    private var cgmStatusSubscriptions = Set<AnyCancellable>()

    var glucoseSource: GlucoseSource? {
        didSet {
            // Drop prior subscriptions so source swaps don't dupe emissions.
            cgmStatusSubscriptions.removeAll()
            let appGroupSource = glucoseSource as? AppGroupSource
            // Clear bridge metadata immediately when switching away from the app group.
            xDrip4iOSCGMState.value = appGroupSource?.xDrip4iOSCGMState.value
            appGroupSource?.xDrip4iOSCGMState
                .receive(on: DispatchQueue.main)
                .sink { [weak self] state in self?.xDrip4iOSCGMState.value = state }
                .store(in: &cgmStatusSubscriptions)
            cgmDisplayState.value = glucoseSource?.cgmDisplayState.value
            cgmProgressHighlight.value = glucoseSource?.cgmProgressHighlight.value
            guard let glucoseSource else { return }
            glucoseSource.cgmDisplayState
                .receive(on: DispatchQueue.main)
                .sink { [weak self] state in self?.cgmDisplayState.value = state }
                .store(in: &cgmStatusSubscriptions)
            glucoseSource.cgmProgressHighlight
                .receive(on: DispatchQueue.main)
                .sink { [weak self] progress in self?.cgmProgressHighlight.value = progress }
                .store(in: &cgmStatusSubscriptions)
        }
    }

    func removeCalibrations() {
        calibrationService.removeAllCalibrations()
    }

    func reportCGMSensorObservation(_ observation: CGMSensorObservation) {
        let settings = settingsManager.settings
        guard settings.isUploadEnabled, settings.uploadCGMSensorStates else { return }
        let pending = sensorStateLock.perform { sensorStateLog.observe(observation) }
        guard let pending else { return }

        Task {
            let note = "CGM: " + pending
            if await nightscoutManager.uploadNoteTreatment(note: note) {
                debug(.nightscout, "CGM sensor state uploaded: \(note)")
            } else {
                self.sensorStateLock.perform { self.sensorStateLog.uploadFailed(pending) }
                warning(.nightscout, "CGM sensor state upload failed, will retry: \(note)")
            }
        }
    }

    func startCGMSensorSession(startedAt: Date) {
        sensorStateLock.perform { sensorStateLog.startSensor(startedAt: startedAt) }
    }

    @MainActor func deleteGlucoseSource() async {
        cgmManager = nil
        glucoseSource = nil
        settingsManager.settings.cgm = cgmDefaultModel.type
        settingsManager.settings.cgmPluginIdentifier = cgmDefaultModel.id
        updateGlucoseSource(
            cgmGlucoseSourceType: cgmDefaultModel.type,
            cgmGlucosePluginId: cgmDefaultModel.id
        )
    }

    func saveConfigManager() {
        guard let cgmM = cgmManager else {
            return
        }
        // save the config in rawCGMManager
        rawCGMManager = cgmM.rawValue

        // sync with upload glucose
        settingsManager.settings.uploadGlucose = cgmM.shouldSyncToRemoteService
    }

    private func updateManagerUnits(_ manager: CGMManagerUI?) {
        let units = settingsManager.settings.units
        let managerName = cgmManager.map { "\(type(of: $0))" } ?? "nil"
        let loopkitUnits: LoopUnit = units == .mgdL ? .milligramsPerDeciliter : .millimolesPerLiter
        debug(.cgm, "\(managerName) units set to \(loopkitUnits.unitString)")
        manager?.unitDidChange(to: loopkitUnits)
    }

    func updateGlucoseSource(cgmGlucoseSourceType: CGMType, cgmGlucosePluginId: String, newManager: CGMManagerUI?) {
        // if changed, remove all calibrations
        if self.cgmGlucoseSourceType != cgmGlucoseSourceType || self.cgmGlucosePluginId != cgmGlucosePluginId {
            info(
                .cgm,
                "Glucose source changed to \(cgmGlucoseSourceType.rawValue)\(cgmGlucosePluginId.isEmpty ? "" : ", \(cgmGlucosePluginId)")"
            )
            removeCalibrations()
            cgmManager = nil
            glucoseSource = nil
        }

        self.cgmGlucoseSourceType = cgmGlucoseSourceType
        self.cgmGlucosePluginId = cgmGlucosePluginId

        // if not plugin, manager is not changed and stay with the "old" value if the user come back to previous cgmtype
        // if plugin, if the same pluginID, no change required because the manager is available
        // if plugin, if not the same pluginID, need to reset the cgmManager
        // if plugin and newManager provides, update cgmManager
        if let manager = newManager {
            cgmManager = manager
            removeCalibrations()
        } else if self.cgmGlucoseSourceType == .plugin, cgmManager == nil, let rawCGMManager = rawCGMManager {
            cgmManager = cgmManagerFromRawValue(rawCGMManager)
            updateManagerUnits(cgmManager)

        } else {
            saveConfigManager()
        }

        if glucoseSource == nil {
            switch self.cgmGlucoseSourceType {
            case .none:
                glucoseSource = nil
            case .xdrip:
                glucoseSource = AppGroupSource(from: "xDrip", cgmType: .xdrip)
            case .nightscout:
                glucoseSource = nightscoutManager
            case .simulator:
                glucoseSource = simulatorSource
            case .plugin:
                glucoseSource = PluginSource(
                    glucoseStorage: glucoseStorage,
                    glucoseManager: self,
                    deviceLogStore: deviceLogStore
                )
            }
        }

        // Only an active plugin CGM with its own BLE connection can wake the app; otherwise the pump must heartbeat
        let cgmProvidesHeartbeat = cgmGlucoseSourceType == .plugin && (cgmManager?.providesBLEHeartbeat ?? false)
        deviceDataManager.updateCGMHeartbeatCapability(providesBLEHeartbeat: cgmProvidesHeartbeat)
    }

    /// Upload cgmManager from raw value
    func cgmManagerFromRawValue(_ rawValue: [String: Any]) -> CGMManagerUI? {
        guard let rawState = rawValue["state"] as? CGMManager.RawStateValue,
              let Manager = pluginCGMManager.getCGMManagerTypeByIdentifier(cgmGlucosePluginId)
        else {
            return nil
        }
        return Manager.init(rawState: rawState)
    }

    private func glucoseStoreAndHeartDecision(syncDate: Date, glucose: [BloodGlucose]) async throws {
        // calibration add if required only for sensor
        let newGlucose = overcalibrate(entries: glucose.filter { $0.sgv != nil })

        var filteredByDate: [BloodGlucose] = []
        var filtered: [BloodGlucose] = []

        // Start background task
        var backgroundTaskID: UIBackgroundTaskIdentifier = .invalid
        backgroundTaskID = startBackgroundTask(withName: "Glucose Store and Heartbeat Decision")

        // Check if sensor emitted calibrations
        let calibrations = glucose.filter { $0.mbg != nil }
        if calibrations.isNotEmpty {
            debug(.cgm, "Storing \(calibrations.count) calibrations")
            try await glucoseStorage.storeGlucose(calibrations)
        }

        let backfillGlucose = newGlucose.filter { $0.dateString <= syncDate }
        if backfillGlucose.isNotEmpty {
            debug(.cgm, "Backfilling \(backfillGlucose.count) glucose readings")
            do {
                try await glucoseStorage.backfillGlucose(backfillGlucose)
            } catch {
                warning(.cgm, "Backfilling glucose failed", error: error)
            }
        }

        filteredByDate = newGlucose.filter { $0.dateString > syncDate }
        filtered = glucoseStorage.filterTooFrequentGlucose(filteredByDate, at: syncDate)
        if filtered.count < filteredByDate.count {
            debug(
                .cgm,
                "Skipped \(filteredByDate.count - filtered.count) glucose readings too close to last CGM reading at \(syncDate)"
            )
        }

        if filtered.isNotEmpty {
            debug(.cgm, "Storing \(filtered.count) new glucose readings")
            try await glucoseStorage.storeGlucose(filtered)
        }

        // Smooth after calibrations and backfill too, not only after new readings. Adaptive Smoothing (UKF) is the
        // phone's smoother (it replaced the exponential one); a fresh task context per call.
        if settingsManager.settings.smoothGlucose, calibrations.isNotEmpty || newGlucose.isNotEmpty {
            let smoothingContext = CoreDataStack.shared.newTaskContext()
            smoothingContext.name = "adaptiveSmoothingGlucose"
            await applyGlucoseSmoothing(context: smoothingContext)
        }

        guard filtered.isNotEmpty else {
            endBackgroundTaskSafely(&backgroundTaskID, taskName: "Glucose Store and Heartbeat Decision")
            return
        }

        // Push the fresh reading schedule so the pump can align its BLE heartbeat
        deviceDataManager.updatePumpBLEHeartbeat(
            lastCGMReadingDate: filtered.map(\.dateString).max(),
            expectedCGMReadingInterval: cgmManager?.expectedGlucoseSampleInterval
        )

        deviceDataManager.heartbeat(date: Date())

        TelemetryClient.shared.checkAndSendIfOverdueInBackground()

        endBackgroundTaskSafely(&backgroundTaskID, taskName: "Glucose Store and Heartbeat Decision")
    }

    func sourceInfo() -> [String: Any]? {
        glucoseSource?.sourceInfo()
    }

    private func overcalibrate(entries: [BloodGlucose]) -> [BloodGlucose] {
        // overcalibrate
        var overcalibration: ((Int) -> (Double))?

        if let cal = calibrationService {
            overcalibration = cal.calibrate
        }

        if let overcalibration = overcalibration {
            return entries.map { entry in
                var entry = entry
                guard entry.glucose != nil else { return entry }
                entry.glucose = Int(overcalibration(entry.glucose!))
                entry.sgv = Int(overcalibration(entry.sgv!))
                return entry
            }
        } else {
            return entries
        }
    }
}

extension FetchGlucoseManager {
    /// Dispatches given `functionToInvoke` to the CGM manager's queue (if any).
    func performOnCGMManagerQueue(_ functionToInvoke: @escaping () -> Void) {
        // If a CGM manager exists and it defines a delegate queue, use it
        if let cgmManager = self.cgmManager,
           let managerQueue = cgmManager.delegateQueue
        {
            managerQueue.async {
                functionToInvoke()
            }
        } else {
            // If there's no cgmManager or no queue, just run the block immediately
            // This possibly executes `functionToInvoke` on main thread
            functionToInvoke()
        }
    }
}

extension CGMManager {
    typealias RawValue = [String: Any]

    var rawValue: [String: Any] {
        [
            "managerIdentifier": pluginIdentifier,
            "state": rawState
        ]
    }
}

extension BaseFetchGlucoseManager: SettingsObserver {
    /// Smooth glucose data when smoothing is turned on.
    func settingsDidChange(_: TrioSettings) {
        let smoothingWasEnabled = shouldSmoothGlucose
        let smoothingIsEnabled = settingsManager.settings.smoothGlucose
        shouldSmoothGlucose = smoothingIsEnabled

        guard smoothingIsEnabled, !smoothingWasEnabled else { return }

        processQueue.async { [weak self] in
            guard let self else { return }

            self.glucoseStoreAndHeartLock.wait()
            Task {
                let smoothingContext = CoreDataStack.shared.newTaskContext()
                smoothingContext.name = "adaptiveSmoothingGlucose"
                await self.applyGlucoseSmoothing(context: smoothingContext)
                self.glucoseStoreAndHeartLock.signal()
            }
        }
    }
}

extension BaseFetchGlucoseManager {
    /// The readings Adaptive Smoothing reads: the last 34 h of CGM readings, oldest first, as AndroidAPS feeds its
    /// smoother (24 h + 10 h max DIA). The limit caps smoothing cost (34 h at 5-min spacing is about 408 readings).
    /// The watch smooths its loan readings over the same window. `now` is a seam for tests.
    static func fetchSmoothingWindow(context: NSManagedObjectContext, now: Date) async throws -> [NSManagedObjectID] {
        let compoundPredicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
            NSPredicate(format: "date >= %@", now.addingTimeInterval(-AdaptiveGlucoseSmoothing.windowHours * 3600) as NSDate),
            NSPredicate.cgmGlucose,
            NSPredicate(format: "date != nil")
        ])
        let results = try await CoreDataStack.shared.fetchEntitiesAsync(
            ofType: GlucoseStored.self,
            onContext: context,
            // newest first, so the limit keeps the most recent; reversed to oldest first
            predicate: compoundPredicate,
            key: "date",
            ascending: false,
            fetchLimit: AdaptiveGlucoseSmoothing.windowLimit
        )
        guard let glucoseArray = results as? [GlucoseStored] else {
            throw CoreDataError.fetchError(function: #function, file: #file)
        }
        return Array(glucoseArray.map(\.objectID).reversed())
    }

    /// The smoothing pass on the stored readings, with the shared smoother. `now` is a seam for tests.
    static func smoothStoredGlucose(context: NSManagedObjectContext, now: Date) async throws {
        let objectIDs = try await fetchSmoothingWindow(context: context, now: now)
        try await context.perform {
            let glucoseReadings = objectIDs.compactMap { context.object(with: $0) as? GlucoseStored }
            guard !glucoseReadings.isEmpty else { return }
            Self.applyAdaptiveSmoothingAndStore(glucoseReadings: glucoseReadings)
            try context.save()
        }
    }

    /// The smoothing window for a loan: the watch smooths its own readings with it.
    func smoothingWindow() async throws -> [WatchLoanSnapshot.RawReading] {
        let context = CoreDataStack.shared.newTaskContext()
        context.name = "smoothingWindow"
        let objectIDs = try await fetchGlucose(context: context)
        return await context.perform {
            objectIDs.compactMap { context.object(with: $0) as? GlucoseStored }.compactMap { reading in
                guard let id = reading.id, let date = reading.date else { return nil }
                return WatchLoanSnapshot.RawReading(id: id, date: date, glucose: reading.glucose)
            }
        }
    }

    func fetchGlucose(context: NSManagedObjectContext) async throws -> [NSManagedObjectID] {
        try await Self.fetchSmoothingWindow(context: context, now: Date())
    }

    /// The smoother's learned state, for the watch to start a loan's smoothing from.
    static var smootherState: Data? {
        smootherLock.lock()
        defer { smootherLock.unlock() }
        return UserDefaults.standard.data(forKey: ukfStateKey)
    }

    /// CoreData-friendly Adaptive Smoothing + storage. Gated by the `smoothGlucose` setting in the
    /// caller. Adaptive Smoothing is the sole smoother (it replaced the previous double-exponential
    /// one); it fail-safes internally — every returned point is floored at 39, and any point it can't
    /// model is filled with the raw value — so no separate fallback pass is needed.
    /// - Important: Only stores `smoothedGlucose`. UI/alerts should still use `glucose`.
    ///
    func applyGlucoseSmoothing(context: NSManagedObjectContext) async {
        let startTime = Date()
        do {
            // get objectIDs
            let objectIDs = try await fetchGlucose(context: context)

            try await context.perform {
                // Load managed objects from object IDs
                // Filtering (isManual, date) already done at DB level in fetchGlucose
                let glucoseReadings = objectIDs.compactMap {
                    context.object(with: $0) as? GlucoseStored
                }

                guard !glucoseReadings.isEmpty else { return }

                // Static method call to avoid self-capture
                Self.applyAdaptiveSmoothingAndStore(glucoseReadings: glucoseReadings)

                try context.save()
            }

            let duration = Date().timeIntervalSince(startTime)
            debug(.cgm, String(format: "Glucose smoothing took %.3f s", duration))
        } catch {
            warning(.cgm, "Glucose smoothing failed", error: error)
        }
    }

    /// Persistent smoother instance, reused across fetch cycles so the learned measurement-noise state
    /// (`learnedR`, innovation windows, session counters) carries forward between calls. This matches
    /// AndroidAPS — whose smoothing plugin is a singleton that persists `learnedR` across cycles — and
    /// the Python reference, which keeps the same state as instance members. Constructing a fresh
    /// `UnscentedKalmanFilter()` each cycle (the previous behaviour) left `lastProcessedTimestamp` at 0
    /// every call, so `shouldResetLearning` took the clean-start path every cycle and the filter never
    /// persisted — diverging from AAPS by up to ~15 mg/dL on real data. The core is documented as
    /// "one instance carries the learned state across calls"; it is not thread-safe, so access is
    /// serialised by `smootherLock` (fetch cycles are already serialised via `glucoseStoreAndHeartLock`
    /// and the Core Data context queue — the lock is belt-and-braces).
    private static let smootherLock = NSLock()
    /// UserDefaults key for the smoother's learned state — mirrors AAPS persisting `learnedR` etc. to
    /// preferences so learning survives an app restart.
    private static let ukfStateKey = "adaptiveSmoothing.ukfPersistedState"
    /// Set by `notifySensorChange()` (from the CGM sensor-start event), consumed on the next smooth —
    /// the Trio analogue of AAPS's SENSOR_CHANGE therapy-event reset.
    private static var pendingSensorChange = false
    /// Persisted state is reloaded from UserDefaults exactly once, on the first smooth after launch.
    private static var didRestoreUkfState = false
    private static var sharedSmoother = makeSharedSmoother()

    /// Build a smoother wired to the sensor-change signal. The closure is consumed once per `smooth()`
    /// call (inside `smootherLock`), so a sensor change scheduled between cycles resets learning on the
    /// next pass, exactly as AAPS's `checkForSensorChange` does.
    private static func makeSharedSmoother() -> UnscentedKalmanFilter {
        UnscentedKalmanFilter(sensorChangedSinceLastCall: {
            let changed = pendingSensorChange
            pendingSensorChange = false
            return changed
        })
    }

    /// Signal that the CGM sensor was replaced, so the next smoothing pass resets learned state (matches
    /// AAPS resetting on a SENSOR_CHANGE therapy event). Wired from the CGM sensor-start path.
    static func notifySensorChange() {
        smootherLock.lock()
        pendingSensorChange = true
        smootherLock.unlock()
    }

    /// Reset the persistent smoother to a clean-start instance and clear its persisted state. Used by
    /// tests for isolation; `didRestoreUkfState = true` so the fresh instance is not re-seeded from disk.
    static func resetSharedSmoother() {
        smootherLock.lock()
        sharedSmoother = makeSharedSmoother()
        pendingSensorChange = false
        didRestoreUkfState = true
        UserDefaults.standard.removeObject(forKey: ukfStateKey)
        smootherLock.unlock()
    }

    /// Adaptive Smoothing — the sole glucose smoother (it replaced the double-exponential one). Runs
    /// the engine (an Unscented Kalman Filter core) over the window (reversed to the newest-first order
    /// it requires) and writes `smoothedGlucose`. The engine fail-safes internally: `smooth()` floors
    /// every point at 39 and fills any point it can't model with the raw value, so there's no separate
    /// fallback pass — a reading it leaves unset simply falls back to `glucose` in oref.
    /// Runs on the context queue. Static to avoid self-capture.
    static func applyAdaptiveSmoothingAndStore(glucoseReadings data: [GlucoseStored]) {
        let readings = data.compactMap { g in g.date.map { (object: g, date: $0, glucose: g.glucose) } }
        guard !readings.isEmpty else { return }

        // Reuse the persistent smoother (see `sharedSmoother`) so learned state carries across cycles,
        // as it does in AAPS. Serialised because the core is not thread-safe.
        smootherLock.lock()
        // Once per launch, re-seed from the last saved state so learning survives an app restart
        // (mirrors AAPS `loadPersistedParameters`). Fail-safe: a missing/corrupt store just starts clean.
        if !didRestoreUkfState {
            if let saved = UserDefaults.standard.data(forKey: ukfStateKey),
               let state = try? JSONDecoder().decode(UnscentedKalmanFilter.PersistedState.self, from: saved)
            {
                sharedSmoother.restore(state)
            }
            didRestoreUkfState = true
        }
        let smoothed = AdaptiveGlucoseSmoothing.smoothed(readings.map { ($0.date, $0.glucose) }, smoother: sharedSmoother)
        // Persist the updated learned state (mirrors AAPS saving after each smooth).
        if let encoded = try? JSONEncoder().encode(sharedSmoother.persistedState) {
            UserDefaults.standard.set(encoded, forKey: ukfStateKey)
        }
        smootherLock.unlock()

        // A reading the smoother can't place keeps its stored value.
        for (reading, value) in zip(readings, smoothed) {
            if let value { reading.object.smoothedGlucose = value as NSDecimalNumber }
        }

        if let newest = readings.last, let value = smoothed.last ?? nil {
            debug(.cgm, "Adaptive smoothing (n=\(readings.count)): raw=\(newest.glucose) stored=\(value)")
        }
    }
}
