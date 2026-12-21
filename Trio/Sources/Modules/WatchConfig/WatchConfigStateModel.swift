import Combine
import ConnectIQ
import LoopKit
import SwiftUI

extension WatchConfig {
    final class StateModel: BaseStateModel<Provider> {
        @Injected() private var garmin: GarminManager!
        @Injected() private var fetchGlucoseManager: FetchGlucoseManager!
        @Injected() private var watchActivityStorage: WatchActivityStorage! // swiftlint:disable:this implicitly_unwrapped_optional - Swinject @Injected, as every injected property here

        @Published var units: GlucoseUnits = .mgdL
        @Published var devices: [IQDevice] = []
        @Published var confirmBolusFaster = false
        @Published var showForecastWatch = false
        @Published var watchUsageMode: WatchUsageMode = .companion
        @Published var useCriticalAlertsWatch = false
        @Published var trioOnWatchEnabled = false
        @Published var trioOnWatchWithoutPhone = false
        @Published var trioOnWatchFallback = false
        @Published var watchBatteryToNightscout = false
        /// The CGM can pass its configuration to the watch, which then reads it itself.
        @Published var cgmSharesWithWatch = false
        @Published var cgmName = ""
        @Published var watchReadsSensor = false
        @Published var uploadWatchReadingsToNightscout = false
        @Published var complicationCornerValue: WatchComplicationValue = WatchComplicationDefaults.cornerValue
        @Published var complicationSecondaryValue: WatchComplicationValue = WatchComplicationDefaults.secondaryValue
        @Published var complicationStaleMinutes: Int = WatchComplicationDefaults.staleMinutes
        @Published var complicationColorMode: WatchComplicationColorMode = WatchComplicationDefaults.colorMode
        @Published var complicationRingStops: [ComplicationRingStop] = []

        @Published var watchActivityEnabled = false

        /// Latest values received directly from the Apple Watch (not via HealthKit)
        @Published var latestHeartRate: WatchHeartRateSample?
        /// nil when the step data is outdated or has gaps
        @Published var recentSteps: WatchRecentSteps?
        @Published var watchStatus: WatchActivityStatus?
        @Published var stepsToday: Int = 0
        @Published var lastStepUpdate: Date?

        /// nil until the first value; the subscription also delivers the stored value when the screen opens
        private var lastWatchActivityEnabled: Bool?

        /// Garmin watch settings containing all watch-related configuration
        @Published var garminSettings = GarminWatchSettings()

        private(set) var preferences = Preferences()

        override func subscribe() {
            preferences = provider.preferences
            units = settingsManager.settings.units

            // Subscribe to the entire garminSettings struct from TrioSettings
            subscribeSetting(\.garminSettings, on: $garminSettings) { garminSettings = $0 }
            subscribeSetting(\.confirmBolusFaster, on: $confirmBolusFaster) { confirmBolusFaster = $0 }
            subscribeSetting(\.showForecastWatch, on: $showForecastWatch) { showForecastWatch = $0 }
            subscribeSetting(\.watchUsageMode, on: $watchUsageMode) { watchUsageMode = $0 }
            subscribeSetting(\.useCriticalAlertsWatch, on: $useCriticalAlertsWatch) { useCriticalAlertsWatch = $0 }
            subscribeSetting(\.trioOnWatchEnabled, on: $trioOnWatchEnabled) { trioOnWatchEnabled = $0 }
            subscribeSetting(\.trioOnWatchWithoutPhone, on: $trioOnWatchWithoutPhone) { trioOnWatchWithoutPhone = $0 }
            subscribeSetting(\.trioOnWatchFallback, on: $trioOnWatchFallback) { trioOnWatchFallback = $0 }
            subscribeSetting(\.uploadWatchReadingsToNightscout, on: $uploadWatchReadingsToNightscout) {
                uploadWatchReadingsToNightscout = $0
            }
            subscribeSetting(\.watchBatteryToNightscout, on: $watchBatteryToNightscout) { watchBatteryToNightscout = $0 }
            subscribeSetting(\.watchComplicationCornerValue, on: $complicationCornerValue) { complicationCornerValue = $0 }
            subscribeSetting(\.watchComplicationSecondaryValue, on: $complicationSecondaryValue) {
                complicationSecondaryValue = $0
            }
            subscribeSetting(\.watchComplicationStaleMinutes, on: $complicationStaleMinutes) { complicationStaleMinutes = $0 }
            subscribeSetting(\.watchComplicationColorMode, on: $complicationColorMode) { complicationColorMode = $0 }
            complicationRingStops = Self.previewRingStops(for: settingsManager.settings)

            subscribeSetting(\.watchActivityEnabled, on: $watchActivityEnabled) { watchActivityEnabled = $0 } didSet: {
                [weak self] enabled in
                guard let self else { return }
                let previous = self.lastWatchActivityEnabled
                self.lastWatchActivityEnabled = enabled
                // React only to a real change by the user
                guard let previous, previous != enabled, !enabled else { return }
                // Turning the feature off deletes what the watch sent
                self.watchActivityStorage.removeAll()
            }

            watchActivityStorage.updatePublisher
                .receive(on: DispatchQueue.main)
                .sink { [weak self] in self?.refreshWatchActivity() }
                .store(in: &lifetime)
            refreshWatchActivity()

            devices = garmin.devices
            refreshWatchSensor()
        }

        /// The CGM manager's own Read on Apple Watch is the source; this only shows it.
        func refreshWatchSensor() {
            let cgm = fetchGlucoseManager.cgmManager
            cgmSharesWithWatch = cgm is DeviceConfigurationSharing
            cgmName = cgm?.localizedTitle ?? ""
            watchReadsSensor = (cgm as? DeviceConfigurationSharing)?.isConfigurationSharingEnabled ?? false
        }

        static func previewRingStops(for settings: TrioSettings) -> [ComplicationRingStop] {
            let isDynamic = settings.glucoseColorScheme == .dynamicColor
            return Trio.complicationRingStops(
                highGlucoseColorValue: isDynamic ? Decimal(220) : settings.high,
                lowGlucoseColorValue: isDynamic ? Decimal(55) : settings.low,
                targetGlucose: Decimal(100),
                glucoseColorScheme: settings.glucoseColorScheme
            )
        }

        func refreshWatchActivity() {
            let now = Date()
            latestHeartRate = watchActivityStorage.latestHeartRate()
            recentSteps = watchActivityStorage.recentSteps(now: now, maxAge: BaseWatchActivityStorage.maxAge)
            stepsToday = watchActivityStorage.stepCount(since: Calendar.current.startOfDay(for: now))
            lastStepUpdate = watchActivityStorage.lastStepUpdate()
            watchStatus = watchActivityStorage.latestStatus()
        }

        /// Data older than 5 minutes is shown as outdated.
        func isOutdated(_ date: Date?, now: Date = Date()) -> Bool {
            guard let date else { return true }
            return now.timeIntervalSince(date) > BaseWatchActivityStorage.maxAge
        }

        /// Prompts the user to select Garmin devices and updates the device list
        func selectGarminDevices() {
            garmin.selectDevices()
                .receive(on: DispatchQueue.main)
                .weakAssign(to: \.devices, on: self)
                .store(in: &lifetime)
        }

        /// Updates the Garmin manager with the current device list
        func deleteGarminDevice() {
            garmin.updateDeviceList(devices)
        }

        /// Handles watchface selection changes by automatically disabling data transmission
        /// to allow the user to switch watchfaces on their Garmin device without data conflicts
        func handleWatchfaceChange() {
            garminSettings.isWatchfaceDataEnabled = false
        }

        /// Resumes data transmission after user confirms they have switched watchface on their device
        func resumeDataTransmission() {
            garminSettings.isWatchfaceDataEnabled = true
        }
    }
}

extension WatchConfig.StateModel: SettingsObserver {
    func settingsDidChange(_ settings: TrioSettings) {
        units = settings.units
        complicationRingStops = Self.previewRingStops(for: settings)
    }
}
