import CoreData
import Foundation
import Testing

@testable import Trio

@Suite("Meal: food items and presets") struct FoodItemTests {
    @Test("Macros scale with the portion") func totalsScale() {
        let item = FoodItem(carbsPerBasis: 10, fatPerBasis: 4, proteinPerBasis: 2, amount: 250)
        #expect(item.carbs == 25)
        #expect(item.fat == 10)
        #expect(item.protein == 5)
    }

    @Test("Per portion, the macros count once per portion") func perPortion() {
        var item = FoodItem(basis: .portion, carbsPerBasis: 60)
        #expect(item.carbs == 60)
        item.amount = 1.5
        #expect(item.carbs == 90)
    }

    @Test("Portions show the typed amount, not a rounded count") func portionCount() {
        var item = FoodItem(carbsPerBasis: 10, amount: 100)
        item.amount = 130
        #expect(item.portions == 1.3)
    }

    @Test("Changing what the macros refer to keeps the total") func changeBasisKeepsTotal() {
        var item = FoodItem(carbsPerBasis: 10, fatPerBasis: 4, proteinPerBasis: 2, amount: 250)

        item.changeBasis(to: .portion)
        #expect(item.carbsPerBasis == 25)
        #expect(item.amount == 1)
        #expect(item.carbs == 25)
        #expect(item.portions == 1)

        item.amount = 2
        item.changeBasis(to: .milliliters)
        #expect(item.amount == 100)
        #expect(item.carbs == 50)
        #expect(item.fat == 20)
        #expect(item.protein == 10)
    }

    @Test("The meal adds up its items") func mealTotals() {
        let meal = MealModel()
        meal.items = [
            FoodItem(carbsPerBasis: 10, amount: 250),
            FoodItem(carbsPerBasis: 60, amount: 50)
        ]
        #expect(meal.carbs == 55)
    }

    @Test("Adding ends the search; update and remove find the item by id") func editMeal() {
        let meal = MealModel()
        meal.searchQuery = "piz"
        meal.tab = .presets
        var pizza = FoodItem(name: "Pizza", basis: .portion, carbsPerBasis: 60)
        meal.add(pizza)
        meal.add(FoodItem(name: "Cola", basis: .portion, carbsPerBasis: 35))
        #expect(meal.searchQuery.isEmpty)
        #expect(meal.tab == .meal)

        pizza.amount = 2
        meal.update(pizza)
        #expect(meal.carbs == 155)

        meal.remove(pizza)
        #expect(meal.items.map(\.name) == ["Cola"])
    }

    @Test("A meal's fat and protein only count with FPU conversion on") func hiddenFatAndProtein() {
        let state = Treatments.StateModel()
        state.meal.add(FoodItem(basis: .portion, carbsPerBasis: 60, fatPerBasis: 20, proteinPerBasis: 10))

        state.useFPUconversion = false
        #expect(state.totalCarbs == 60)
        #expect(state.totalFat == 0)
        #expect(state.totalProtein == 0)

        state.useFPUconversion = true
        #expect(state.totalFat == 20)
        #expect(state.totalProtein == 10)
    }

    @Test(
        "Number fields write 1000 without a separator, which they could not read back",
        arguments: ["en_US", "de_DE"]
    ) @MainActor func noGroupingInNumberFields(locale: String) {
        let formatter = NumberFormatter()
        formatter.locale = Locale(identifier: locale)
        _ = TextFieldWithToolBar(text: .constant(1000), placeholder: "0", numberFormatter: formatter)
        #expect(formatter.string(from: 1000) == "1000")
    }

    @Test("A preset saved before amounts existed is read per portion and adds what it always did") func legacyPreset() async throws {
        let stack = try await CoreDataStack.createForTests()
        let context = stack.newTaskContext()
        try await context.perform {
            let preset = MealPresetStored(context: context)
            preset.dish = "Pizza"
            preset.carbs = NSDecimalNumber(value: 60)
            try context.save()

            // The migration may fill the model's default or leave nil.
            for amount in [NSDecimalNumber(value: 100), nil] {
                preset.amount = amount
                #expect(preset.foodItem.basis == .portion)
                #expect(preset.foodItem.carbs == 60)
            }
        }
    }

    @Test(
        "A preset round-trips through FoodItem",
        arguments: FoodItem.Basis.allCases
    ) func roundTrip(basis: FoodItem.Basis) async throws {
        let stack = try await CoreDataStack.createForTests()
        let context = stack.newTaskContext()
        let item = FoodItem(
            name: " Coffee ",
            basis: basis,
            carbsPerBasis: 10,
            fatPerBasis: 1,
            proteinPerBasis: 2
        )
        try await context.perform {
            let preset = MealPresetStored(context: context)
            preset.update(from: item)
            try context.save()

            let loaded = preset.foodItem
            #expect(loaded.name == "Coffee")
            #expect(loaded.basis == basis)
            #expect(loaded.carbsPerBasis == 10)
            #expect(loaded.fatPerBasis == 1)
            #expect(loaded.proteinPerBasis == 2)
            #expect(loaded.amount == item.amount)
            #expect(loaded.carbs == item.carbs)
        }
    }

    @Test("A preset keeps its portion size") func portionSize() async throws {
        let stack = try await CoreDataStack.createForTests()
        let context = stack.newTaskContext()
        try await context.perform {
            let preset = MealPresetStored(context: context)
            preset.update(from: FoodItem(basis: .milliliters, carbsPerBasis: 10, amount: 333))
            try context.save()

            #expect(preset.foodItem.amount == 333)
            #expect(preset.foodItem.servingSize == 333)
            #expect(preset.foodItem.carbs == Decimal(string: "33.3"))
        }
    }
}
