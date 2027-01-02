import SwiftUI

extension TreatmentLayoutConfig {
    final class StateModel: BaseStateModel<Provider> {
        @Published var layout: TreatmentLayout = .default
        @Published private(set) var available: Set<TreatmentLayoutItem> = []

        var rows: [TreatmentLayoutRow] { layout.rows(from: layout.placedItems(available: available)) }
        var removedItems: [TreatmentLayoutItem] { layout.removedItems(available: available) }
        var combinablePairs: [TreatmentLayoutPair] { layout.combinablePairs(available: available) }

        override func subscribe() {
            available = TreatmentLayoutItem.available(in: settingsManager.settings)
            subscribeSetting(\.treatmentLayout, on: $layout) { layout = $0 }
        }

        /// `destination` counts the moved row too, as `onMove` gives it
        func moveRows(from source: IndexSet, to destination: Int) {
            guard let index = source.first else { return }
            layout.move(rows[index].items, to: destination > index ? destination - 1 : destination, available: available)
        }

        func removeRows(at offsets: IndexSet) {
            var changed = layout
            offsets.flatMap { rows[$0].items }.forEach { changed.remove($0) }
            layout = changed
        }
    }
}
