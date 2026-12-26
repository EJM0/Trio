import AppIntents
import Foundation

/// The deep link of the "Meal & Bolus" complication.
enum WatchShortcut {
    /// Must match the URL the "Meal & Bolus" complication opens (Trio Watch Complication extension).
    static let mealBolusURL = URL(string: "trio-watch://meal-bolus")!

    @MainActor static func handle(_ url: URL) {
        guard url.scheme == mealBolusURL.scheme, url.host == mealBolusURL.host else { return }
        WatchState.shared.requestMealBolusEntry()
    }
}

/// Offers "Meal & Bolus" to the Shortcuts app, Siri and, as a shortcut, the Action button of an Apple Watch Ultra.
struct WatchShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: OpenMealBolusIntent(),
            phrases: [
                "\(.applicationName) meal and bolus",
                "Log a meal in \(.applicationName)",
                "\(.applicationName) Mahlzeit und Bolus",
                "\(.applicationName) Mahlzeit"
            ],
            shortTitle: "Meal & Bolus",
            systemImageName: "fork.knife"
        )
    }
}
