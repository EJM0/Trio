import Foundation

/// A part of the treatment screen that the user can move.
///
/// The low glucose warning and the treatment button, which also shows the limits, are not parts:
/// they always come last and cannot be moved or removed.
enum TreatmentLayoutItem: String, CaseIterable, Identifiable, Codable, Hashable {
    case chart
    case carbs
    case fatAndProtein
    case time
    case note
    case bolusModifiers
    case recommendation
    case bolus
    case mealTimeReminder
    case externalInsulin

    /// Neighbors of the same group share one card on the treatment screen
    enum Group: String {
        case chart
        case meal
        case insulin
    }

    var id: String { rawValue }

    /// Required parts can be moved, but not removed: they are what a dose needs at least.
    var isRequired: Bool {
        switch self {
        case .bolus,
             .carbs,
             .recommendation:
            return true
        case .bolusModifiers,
             .chart,
             .externalInsulin,
             .fatAndProtein,
             .mealTimeReminder,
             .note,
             .time:
            return false
        }
    }

    var group: Group {
        switch self {
        case .chart:
            return .chart
        case .carbs,
             .fatAndProtein,
             .note,
             .time:
            return .meal
        case .bolus,
             .bolusModifiers,
             .externalInsulin,
             .mealTimeReminder,
             .recommendation:
            return .insulin
        }
    }

    var displayName: String {
        switch self {
        case .chart: return String(localized: "Chart, IOB and COB", comment: "Treatment layout part")
        case .carbs: return String(localized: "Carbs", comment: "Treatment layout part")
        case .fatAndProtein: return String(localized: "Fat and Protein", comment: "Treatment layout part")
        case .time: return String(localized: "Time", comment: "Treatment layout part")
        case .note: return String(localized: "Note", comment: "Treatment layout part")
        case .bolusModifiers: return String(localized: "Reduced and Super Bolus", comment: "Treatment layout part")
        case .recommendation: return String(localized: "Recommendation", comment: "Treatment layout part")
        case .bolus: return String(localized: "Bolus", comment: "Treatment layout part")
        case .mealTimeReminder: return String(localized: "Remind Me to Eat", comment: "Treatment layout part")
        case .externalInsulin: return String(localized: "External Insulin", comment: "Treatment layout part")
        }
    }

    var systemImage: String {
        switch self {
        case .chart: return "chart.xyaxis.line"
        case .carbs: return "fork.knife"
        case .fatAndProtein: return "fish"
        case .time: return "clock"
        case .note: return "square.and.pencil"
        case .bolusModifiers: return "slider.horizontal.3"
        case .recommendation: return "plus.forwardslash.minus"
        case .bolus: return "syringe"
        case .mealTimeReminder: return "bell"
        case .externalInsulin: return "cross.vial"
        }
    }

    /// The parts whose feature is switched on. The others are neither shown nor offered,
    /// and keep their place for when the feature is switched on.
    static func available(in settings: TrioSettings) -> Set<TreatmentLayoutItem> {
        available(
            useFPUconversion: settings.useFPUconversion,
            hasBolusModifiers: settings.fattyMeals || settings.sweetMeals,
            mealTimeReminderEnabled: settings.mealTimeReminderEnabled
        )
    }

    static func available(
        useFPUconversion: Bool,
        hasBolusModifiers: Bool,
        mealTimeReminderEnabled: Bool
    ) -> Set<TreatmentLayoutItem> {
        var items = Set(allCases)
        if !useFPUconversion { items.remove(.fatAndProtein) }
        if !hasBolusModifiers { items.remove(.bolusModifiers) }
        if !mealTimeReminderEnabled { items.remove(.mealTimeReminder) }
        return items
    }
}

/// Two parts that are small enough to share one row, if the user wants that.
enum TreatmentLayoutPair: String, CaseIterable, Identifiable {
    case timeAndNote
    case mealTimeReminderAndExternalInsulin

    var id: String { rawValue }

    var items: [TreatmentLayoutItem] {
        switch self {
        case .timeAndNote: return [.time, .note]
        case .mealTimeReminderAndExternalInsulin: return [.mealTimeReminder, .externalInsulin]
        }
    }

    var displayName: String { items.map(\.displayName).joined(separator: " + ") }
}

/// A row on the treatment screen: one part, or a combined pair in the order the user gave it
struct TreatmentLayoutRow: Identifiable, Equatable {
    let items: [TreatmentLayoutItem]
    let pair: TreatmentLayoutPair?

    var id: String { pair?.rawValue ?? items[0].rawValue }
    var isRemovable: Bool { !items.contains(where: \.isRequired) }
}

/// The order of the parts on the treatment screen, which ones the user removed, and which share a row.
struct TreatmentLayout: Equatable {
    /// Every part exactly once, removed ones included, so a part comes back where it was
    private(set) var order: [TreatmentLayoutItem]
    private(set) var hidden: Set<TreatmentLayoutItem>
    private(set) var combined: Set<TreatmentLayoutPair>

    static let `default` = TreatmentLayout(order: TreatmentLayoutItem.allCases, hidden: [])

    /// Repairs whatever it is given: duplicates are dropped, required parts are never hidden, and a
    /// missing part (one added in a later version of Trio) is put after the part it follows by default.
    init(order: [TreatmentLayoutItem], hidden: Set<TreatmentLayoutItem>, combined: Set<TreatmentLayoutPair> = []) {
        var repaired: [TreatmentLayoutItem] = []
        for item in order where !repaired.contains(item) {
            repaired.append(item)
        }

        for (defaultIndex, item) in TreatmentLayoutItem.allCases.enumerated() where !repaired.contains(item) {
            let predecessor = defaultIndex > 0 ? TreatmentLayoutItem.allCases[defaultIndex - 1] : nil
            let index = predecessor.flatMap { repaired.firstIndex(of: $0) }.map { $0 + 1 } ?? 0
            repaired.insert(item, at: index)
        }

        self.order = repaired
        self.hidden = hidden.filter { !$0.isRequired }
        self.combined = combined
    }

    // MARK: - Reading

    func placedItems(available: Set<TreatmentLayoutItem>) -> [TreatmentLayoutItem] {
        order.filter { available.contains($0) && !hidden.contains($0) }
    }

    func removedItems(available: Set<TreatmentLayoutItem>) -> [TreatmentLayoutItem] {
        TreatmentLayoutItem.allCases.filter { available.contains($0) && hidden.contains($0) }
    }

    /// The parts to show on the treatment screen.
    ///
    /// - Parameter holdingValue: parts with something entered. A removed one is shown all the same, last,
    ///   so nothing is ever logged that the user cannot see (a meal preset can fill in fat and protein).
    func visibleItems(
        available: Set<TreatmentLayoutItem>,
        holdingValue: Set<TreatmentLayoutItem>
    ) -> [TreatmentLayoutItem] {
        placedItems(available: available)
            + removedItems(available: available).filter { holdingValue.contains($0) }
    }

    /// Groups `items` into rows. A combined pair shares a row only where its parts are next to each other.
    func rows(from items: [TreatmentLayoutItem]) -> [TreatmentLayoutRow] {
        var rows: [TreatmentLayoutRow] = []
        var remaining = items[...]
        while let first = remaining.first {
            let neighbors = Array(remaining.prefix(2))
            let pair = neighbors.count == 2 ? combined.first { Set($0.items) == Set(neighbors) } : nil
            rows.append(TreatmentLayoutRow(items: pair == nil ? [first] : neighbors, pair: pair))
            remaining = remaining.dropFirst(pair == nil ? 1 : 2)
        }
        return rows
    }

    /// The pairs that can be combined now: both parts are in the layout
    func combinablePairs(available: Set<TreatmentLayoutItem>) -> [TreatmentLayoutPair] {
        let placed = placedItems(available: available)
        return TreatmentLayoutPair.allCases.filter { $0.items.allSatisfy(placed.contains) }
    }

    // MARK: - Changing

    /// Combining moves the lower part up to the other one, so the two are next to each other.
    mutating func setCombined(_ pair: TreatmentLayoutPair, _ isCombined: Bool) {
        guard isCombined else {
            combined.remove(pair)
            return
        }
        let parts = order.filter(pair.items.contains)
        order.removeAll { $0 == parts[1] }
        if let index = order.firstIndex(of: parts[0]) { order.insert(parts[1], at: index + 1) }
        combined.insert(pair)
    }

    /// Puts `item` where `target` is; the parts in between move over by one.
    mutating func place(_ item: TreatmentLayoutItem, on target: TreatmentLayoutItem) {
        guard item != target,
              let itemIndex = order.firstIndex(of: item),
              let targetIndex = order.firstIndex(of: target)
        else { return }

        let isMovingDown = !hidden.contains(item) && itemIndex < targetIndex
        order.remove(at: itemIndex)
        let newTargetIndex = order.firstIndex(of: target) ?? order.endIndex
        order.insert(item, at: isMovingDown ? newTargetIndex + 1 : newTargetIndex)
        hidden.remove(item)
    }

    /// Puts a row's parts at `index` among the other rows, after the last one if `index` is past the end
    mutating func move(_ items: [TreatmentLayoutItem], to index: Int, available: Set<TreatmentLayoutItem>) {
        let placed = placedItems(available: available)
        let others = rows(from: placed.filter { !items.contains($0) })
        let isPlaced = items.allSatisfy(placed.contains)
        if isPlaced, rows(from: placed).firstIndex(where: { $0.items == items }) == min(index, others.count) { return }

        order.removeAll(where: items.contains)
        let target = others.indices.contains(index) ? order.firstIndex(of: others[index].items[0]) : nil
        order.insert(contentsOf: items, at: target ?? order.endIndex)
        hidden.subtract(items)
    }

    mutating func placeLast(_ item: TreatmentLayoutItem) {
        order.removeAll { $0 == item }
        order.append(item)
        hidden.remove(item)
    }

    /// - Returns: `false` for a required part, which stays
    @discardableResult mutating func remove(_ item: TreatmentLayoutItem) -> Bool {
        guard !item.isRequired else { return false }
        hidden.insert(item)
        combined = combined.filter { !$0.items.contains(item) }
        return true
    }
}

extension TreatmentLayout: Codable {
    private enum CodingKeys: String, CodingKey {
        case order
        case hidden
        case combined
    }

    /// Decodes names, not items, so a part this version does not know is skipped
    /// instead of failing the whole layout.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let order = try container.decode([String].self, forKey: .order)
        let hidden = try container.decodeIfPresent([String].self, forKey: .hidden) ?? []
        let combined = (try? container.decodeIfPresent([String].self, forKey: .combined)) ?? []
        self.init(
            order: order.compactMap(TreatmentLayoutItem.init(rawValue:)),
            hidden: Set(hidden.compactMap(TreatmentLayoutItem.init(rawValue:))),
            combined: Set(combined.compactMap(TreatmentLayoutPair.init(rawValue:)))
        )
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(order.map(\.rawValue), forKey: .order)
        try container.encode(order.filter(hidden.contains).map(\.rawValue), forKey: .hidden)
        try container.encode(TreatmentLayoutPair.allCases.filter(combined.contains).map(\.rawValue), forKey: .combined)
    }
}

/// A card on the treatment screen: neighboring parts of the same group
struct TreatmentLayoutSection: Identifiable, Equatable {
    /// Group and occurrence, not the first part: the card stays the same view when its parts change
    let id: String
    let items: [TreatmentLayoutItem]

    static func sections(from items: [TreatmentLayoutItem]) -> [TreatmentLayoutSection] {
        var runs: [(group: TreatmentLayoutItem.Group, items: [TreatmentLayoutItem])] = []
        for item in items {
            if let last = runs.last, last.group == item.group {
                runs[runs.count - 1].items.append(item)
            } else {
                runs.append((item.group, [item]))
            }
        }

        var occurrences: [TreatmentLayoutItem.Group: Int] = [:]
        return runs.map { run in
            let occurrence = occurrences[run.group, default: 0]
            occurrences[run.group] = occurrence + 1
            return TreatmentLayoutSection(id: "\(run.group.rawValue)-\(occurrence)", items: run.items)
        }
    }
}
