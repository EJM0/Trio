import Foundation
import Observation

/// The meal being put together on the Treatments screen, shared with the meal sheet.
@Observable final class MealModel {
    enum Tab: Hashable {
        case meal
        case presets
    }

    var items: [FoodItem] = []
    var searchQuery = ""
    var tab: Tab = .meal

    var carbs: Decimal { items.reduce(0) { $0 + $1.carbs } }
    var fat: Decimal { items.reduce(0) { $0 + $1.fat } }
    var protein: Decimal { items.reduce(0) { $0 + $1.protein } }

    /// Adds the item, ends the search it came from and shows the meal.
    func add(_ item: FoodItem) {
        items.append(item)
        searchQuery = ""
        tab = .meal
    }

    func update(_ item: FoodItem) {
        guard let index = items.firstIndex(where: { $0.id == item.id }) else { return }
        items[index] = item
    }

    func remove(_ item: FoodItem) {
        items.removeAll { $0.id == item.id }
    }
}
