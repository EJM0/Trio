import SwiftUI

extension BolusCalculatorConfig {
    final class StateModel: BaseStateModel<Provider> {
        @Injected() var mealTimeReminderService: MealTimeReminderService!

        @Published var units: GlucoseUnits = .mgdL
        @Published var overrideFactor: Decimal = 0
        @Published var fattyMeals: Bool = false
        @Published var fattyMealFactor: Decimal = 0
        @Published var sweetMeals: Bool = false
        @Published var sweetMealFactor: Decimal = 0
        @Published var mealTimeReminderEnabled: Bool = false
        @Published var mealTimeReminderPresets: [Decimal] = [15, 30]
        @Published var displayPresets: Bool = true
        @Published var confirmBolusWhenVeryLowGlucose: Bool = false
        @Published var bolusFollowsRecommendation: Bool = true
        @Published var mealManagerScannerEnabled: Bool = false
        @Published var mealManagerOnlyCarbs: Bool = false
        @Published var openFoodFactsUsername: String = ""
        @Published var openFoodFactsPassword: String = ""
        @Published var isOpenFoodFactsLoginSuccessful: Bool = false
        @Published var isOpenFoodFactsLoginInProgress: Bool = false
        @Published var openFoodFactsLoginError: String?
        @Published var scaleID: String = ""
        @Published var scaleName: String = ""
        @Published var scaleCandidates: [ScaleCandidate] = []
        @Published var calibrationWeight: Decimal = 100

        func tareScale() {
            provider.scaleManager.tare()
        }

        func calibrateScale() {
            provider.scaleManager.calibrate(weight: calibrationWeight)
        }

        func startScaleScan() {
            scaleCandidates = []
            provider.scaleManager.startPairingScan { [weak self] candidate in
                guard let self else { return }
                self.scaleCandidates.removeAll { $0.id == candidate.id }
                self.scaleCandidates.append(candidate)
                // Closest first: the scale on the counter in front of you is the one you mean.
                self.scaleCandidates.sort { $0.rssi > $1.rssi }
            }
        }

        func stopScaleScan() {
            provider.scaleManager.stopPairingScan()
        }

        func pairScale(_ candidate: ScaleCandidate) {
            scaleName = candidate.name
            scaleID = candidate.id.uuidString
        }

        func forgetScale() {
            scaleID = ""
            scaleName = ""
        }

        func loginToOpenFoodFacts() {
            let trimmedUsername = openFoodFactsUsername.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedUsername.isEmpty, !openFoodFactsPassword.isEmpty else {
                isOpenFoodFactsLoginSuccessful = false
                openFoodFactsLoginError = String(localized: "Please enter username and password.")
                return
            }

            isOpenFoodFactsLoginInProgress = true
            openFoodFactsLoginError = nil

            Task { @MainActor in
                await provider.openFoodFacts.setCredentials(username: trimmedUsername, password: openFoodFactsPassword)

                do {
                    let loginSuccessful = try await provider.openFoodFacts.login()
                    isOpenFoodFactsLoginSuccessful = loginSuccessful
                    if !loginSuccessful {
                        openFoodFactsLoginError = String(localized: "Login failed. Check username/password.")
                    }
                } catch {
                    isOpenFoodFactsLoginSuccessful = false
                    openFoodFactsLoginError = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                }

                isOpenFoodFactsLoginInProgress = false
            }
        }

        func disconnectAndRemoveOpenFoodFacts() {
            openFoodFactsUsername = ""
            openFoodFactsPassword = ""
            settingsManager.settings.openFoodFactsUsername = ""
            settingsManager.settings.openFoodFactsPassword = ""
            isOpenFoodFactsLoginSuccessful = false
            isOpenFoodFactsLoginInProgress = false
            openFoodFactsLoginError = nil

            Task { @MainActor in
                await provider.openFoodFacts.setCredentials(username: "", password: "")
            }
        }

        override func subscribe() {
            units = settingsManager.settings.units

            subscribeSetting(\.overrideFactor, on: $overrideFactor) { overrideFactor = $0 }
            subscribeSetting(\.fattyMeals, on: $fattyMeals) { fattyMeals = $0 }
            subscribeSetting(\.displayPresets, on: $displayPresets) { displayPresets = $0 }
            subscribeSetting(\.fattyMealFactor, on: $fattyMealFactor) { fattyMealFactor = $0 }
            subscribeSetting(\.sweetMeals, on: $sweetMeals) { sweetMeals = $0 }
            subscribeSetting(\.sweetMealFactor, on: $sweetMealFactor) { sweetMealFactor = $0 }
            subscribeSetting(\.confirmBolus, on: $confirmBolusWhenVeryLowGlucose) {
                confirmBolusWhenVeryLowGlucose = $0
            }
            subscribeSetting(\.bolusFollowsRecommendation, on: $bolusFollowsRecommendation) {
                bolusFollowsRecommendation = $0
            }
            subscribeSetting(\.mealManagerScannerEnabled, on: $mealManagerScannerEnabled) {
                mealManagerScannerEnabled = $0
            }
            subscribeSetting(\.mealManagerOnlyCarbs, on: $mealManagerOnlyCarbs) {
                mealManagerOnlyCarbs = $0
            }
            subscribeSetting(\.openFoodFactsUsername, on: $openFoodFactsUsername) {
                openFoodFactsUsername = $0
            }
            subscribeSetting(\.openFoodFactsPassword, on: $openFoodFactsPassword) {
                openFoodFactsPassword = $0
            }
            subscribeSetting(\.scaleName, on: $scaleName) { scaleName = $0 }
            subscribeSetting(\.scaleID, on: $scaleID) { scaleID = $0 }

            Task { @MainActor in
                await self.provider.openFoodFacts.setCredentials(
                    username: self.openFoodFactsUsername,
                    password: self.openFoodFactsPassword
                )
                self.isOpenFoodFactsLoginSuccessful = await self.provider.openFoodFacts.hasValidSessionCookie()
            }
            subscribeSetting(\.mealTimeReminderEnabled, on: $mealTimeReminderEnabled) { mealTimeReminderEnabled = $0
            } didSet: { [weak self] enabled in
                guard enabled, let self else { return }
                Task { await self.mealTimeReminderService.requestAuthorization() }
            }
            subscribeSetting(\.mealTimeReminderPresets, on: $mealTimeReminderPresets) { mealTimeReminderPresets = $0 }
        }
    }
}

extension BolusCalculatorConfig.StateModel: SettingsObserver {
    func settingsDidChange(_: TrioSettings) {
        units = settingsManager.settings.units
    }
}
