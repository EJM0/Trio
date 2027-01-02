import Foundation
import Testing
@testable import Trio

@Suite("Treatment Layout") struct TreatmentLayoutTests {
    private let everything = Set(TreatmentLayoutItem.allCases)

    private func roundTrip(_ settings: TrioSettings) throws -> TrioSettings {
        try JSONDecoder().decode(TrioSettings.self, from: JSONEncoder().encode(settings))
    }

    // MARK: - Default

    @Test("The default is the screen as it was before the layout could be changed") func defaultOrder() {
        #expect(TreatmentLayout.default.order == [
            .chart, .carbs, .fatAndProtein, .time, .note,
            .bolusModifiers, .recommendation, .bolus, .mealTimeReminder, .externalInsulin
        ])
        #expect(TreatmentLayout.default.hidden.isEmpty)

        let sections = TreatmentLayoutSection.sections(from: TreatmentLayout.default.order)
        #expect(sections.map(\.id) == ["chart-0", "meal-0", "insulin-0"])
    }

    @Test("Settings without a layout get the default") func missingInSettings() throws {
        let settings = try JSONDecoder().decode(TrioSettings.self, from: Data("{}".utf8))
        #expect(settings.treatmentLayout == .default)
    }

    // MARK: - Saving

    @Test("A changed layout survives saving") func savesLayout() throws {
        var settings = TrioSettings()
        settings.treatmentLayout.place(.bolus, on: .chart)
        settings.treatmentLayout.remove(.note)
        #expect(try roundTrip(settings).treatmentLayout == settings.treatmentLayout)
    }

    @Test("Unknown names are skipped and missing parts are put back") func repairsSavedLayout() throws {
        let json =
            #"{"order": ["bolus", "somethingNew", "carbs", "bolus", "chart"], "hidden": ["bolus", "somethingNew", "time"]}"#
        let layout = try JSONDecoder().decode(TreatmentLayout.self, from: Data(json.utf8))

        #expect(Set(layout.order) == everything)
        #expect(layout.order.count == TreatmentLayoutItem.allCases.count)
        #expect(layout.order.filter { [.bolus, .carbs, .chart].contains($0) } == [.bolus, .carbs, .chart])
        // a required part cannot be hidden, whatever the file says
        #expect(layout.hidden == [.time])
    }

    // MARK: - Moving

    @Test("Dropping a part on another puts it in that place") func movesParts() {
        var layout = TreatmentLayout.default
        layout.place(.bolus, on: .chart)
        #expect(Array(layout.order.prefix(3)) == [.bolus, .chart, .carbs])

        layout = .default
        layout.place(.chart, on: .fatAndProtein)
        #expect(Array(layout.order.prefix(4)) == [.carbs, .fatAndProtein, .chart, .time])

        layout = .default
        layout.placeLast(.carbs)
        #expect(layout.order.last == .carbs)
        #expect(Set(layout.order) == everything)
    }

    @Test("A dragged part goes to the position under it") func movesToPosition() {
        let all = Set(TreatmentLayoutItem.allCases)
        var layout = TreatmentLayout.default

        layout.move([.chart], to: 2, available: all)
        #expect(layout.placedItems(available: all).firstIndex(of: .chart) == 2)
        layout.move([.chart], to: 0, available: all)
        #expect(layout == .default)
        layout.move([.carbs], to: all.count, available: all)
        #expect(layout.placedItems(available: all).last == .carbs)

        layout.remove(.note)
        layout.move([.note], to: 1, available: all)
        #expect(layout.placedItems(available: all)[1] == .note)
    }

    @Test("A removed part comes back where it is dropped") func addsPart() {
        var layout = TreatmentLayout.default
        layout.remove(.note)
        layout.place(.note, on: .externalInsulin)
        #expect(Array(layout.order.suffix(2)) == [.note, .externalInsulin])
        #expect(layout.hidden.isEmpty)
    }

    // MARK: - Combined rows

    private func rowItems(_ layout: TreatmentLayout) -> [[TreatmentLayoutItem]] {
        layout.rows(from: layout.placedItems(available: everything)).map(\.items)
    }

    @Test("Nothing is combined by default") func nothingCombined() {
        #expect(rowItems(.default).allSatisfy { $0.count == 1 })
    }

    @Test("Combining brings the two parts together and is saved") func combines() throws {
        var settings = TrioSettings()
        settings.treatmentLayout.place(.externalInsulin, on: .chart)
        settings.treatmentLayout.setCombined(.mealTimeReminderAndExternalInsulin, true)
        #expect(rowItems(settings.treatmentLayout).first == [.externalInsulin, .mealTimeReminder])
        #expect(Set(settings.treatmentLayout.order) == everything)
        #expect(try roundTrip(settings).treatmentLayout == settings.treatmentLayout)

        settings.treatmentLayout.setCombined(.mealTimeReminderAndExternalInsulin, false)
        #expect(rowItems(settings.treatmentLayout).allSatisfy { $0.count == 1 })
    }

    @Test("A combined row moves as one, and no other row gets between") func movesCombinedRow() {
        var layout = TreatmentLayout.default
        layout.setCombined(.timeAndNote, true)
        layout.move([.time, .note], to: 0, available: everything)
        #expect(rowItems(layout).first == [.time, .note])

        layout.move([.chart], to: 0, available: everything)
        layout.move([.chart], to: 1, available: everything)
        #expect(Array(rowItems(layout).prefix(2)) == [[.time, .note], [.chart]])
    }

    @Test("A saved pair that no longer exists is skipped") func unknownPair() throws {
        let json = #"{"order": ["bolus"], "hidden": [], "combined": ["recommendationAndBolus", "timeAndNote"]}"#
        let layout = try JSONDecoder().decode(TreatmentLayout.self, from: Data(json.utf8))
        #expect(layout.combined == [.timeAndNote])
    }

    @Test("Removing a part separates its row") func removingSeparates() {
        var layout = TreatmentLayout.default
        layout.setCombined(.timeAndNote, true)
        layout.remove(.note)
        #expect(layout.combined.isEmpty)
        #expect(!layout.combinablePairs(available: everything).contains(.timeAndNote))
    }

    // MARK: - Safety

    @Test(
        "Parts a dose is based on cannot be removed",
        arguments: [TreatmentLayoutItem.carbs, .recommendation, .bolus]
    ) func requiredPartsStay(item: TreatmentLayoutItem) {
        var layout = TreatmentLayout.default
        let removed = layout.remove(item)
        #expect(!removed)
        #expect(layout.placedItems(available: everything).contains(item))
        #expect(!TreatmentLayout(order: [], hidden: [item]).hidden.contains(item))
    }

    @Test("The chart can be removed and added again") func chartIsOptional() {
        var layout = TreatmentLayout.default
        let removed = layout.remove(.chart)
        #expect(removed)
        #expect(!layout.visibleItems(available: everything, holdingValue: []).contains(.chart))
        layout.move([.chart], to: 0, available: everything)
        #expect(layout == .default)
    }

    @Test("A removed part with a value is shown last") func removedPartWithValueIsShown() {
        var layout = TreatmentLayout.default
        layout.remove(.fatAndProtein)
        #expect(!layout.visibleItems(available: everything, holdingValue: []).contains(.fatAndProtein))
        #expect(layout.visibleItems(available: everything, holdingValue: [.fatAndProtein, .carbs]).last == .fatAndProtein)
    }

    @Test("Every value on the screen counts as held") func valuesAreHeld() {
        let state = Treatments.StateModel()
        #expect(state.layoutItemsHoldingValue.isEmpty)

        state.protein = 5
        state.note = "Pizza"
        state.date = state.defaultDate.addingTimeInterval(-900)
        state.useSuperBolus = true
        state.mealTimeReminderMinutes = 15
        state.externalInsulin = true
        // the chart has nothing to enter
        let removable = everything.filter { !$0.isRequired && $0 != .chart }
        #expect(state.layoutItemsHoldingValue.isSuperset(of: removable))
    }

    @Test("Scanned fat and protein count as held, unless only carbs are used") func scannedValuesAreHeld() {
        let state = Treatments.StateModel()
        state.mealManagerOnlyCarbs = false
        state.scannedFat = 5
        #expect(state.layoutItemsHoldingValue == [.fatAndProtein])

        state.mealManagerOnlyCarbs = true
        #expect(state.layoutItemsHoldingValue.isEmpty)
    }

    // MARK: - Cards

    @Test("Parts whose feature is off are left out and keep their place") func unavailableParts() {
        let available = TreatmentLayoutItem.available(in: TrioSettings())
        #expect(available == everything.subtracting([.fatAndProtein, .bolusModifiers, .mealTimeReminder]))

        var layout = TreatmentLayout.default
        layout.placeLast(.chart)
        #expect(layout.placedItems(available: available) == [
            .carbs, .time, .note, .recommendation, .bolus, .externalInsulin, .chart
        ])
        #expect(layout.placedItems(available: everything).contains(.fatAndProtein))
    }

    @Test("Neighbors of one group share a card") func cards() {
        let sections = TreatmentLayoutSection.sections(from: [.bolus, .carbs, .time, .externalInsulin, .chart])
        #expect(sections.map(\.id) == ["insulin-0", "meal-0", "insulin-1", "chart-0"])
        #expect(sections.map(\.items) == [[.bolus], [.carbs, .time], [.externalInsulin], [.chart]])
    }
}
