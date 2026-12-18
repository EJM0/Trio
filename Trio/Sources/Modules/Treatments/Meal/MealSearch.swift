import CoreData
import SwiftUI

/// The meal search field, used on the Treatments screen and in the meal sheet.
struct MealSearchBar: View {
    @Binding var query: String
    var isFocused: FocusState<Bool>.Binding

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)

            TextField(String(localized: "Search foods..."), text: $query)
                .focused(isFocused)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .submitLabel(.search)
                .toolbar {
                    if isFocused.wrappedValue {
                        ToolbarItemGroup(placement: .keyboard) {
                            Button { query = "" } label: { Image(systemName: "trash") }
                                .accessibilityLabel(Text("Clear"))
                            Spacer()
                            Button { isFocused.wrappedValue = false } label: {
                                Image(systemName: "keyboard.chevron.compact.down")
                            }
                            .accessibilityLabel(Text("Dismiss keyboard"))
                        }
                    }
                }

            if !query.isEmpty {
                Button {
                    query = ""
                    isFocused.wrappedValue = false
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(String(localized: "Clear search"))
            }
        }
    }
}

/// Saved meal presets whose name matches the meal's search, as list rows. Tapping one adds it to the meal.
struct MealSearchResults: View {
    let meal: MealModel
    var isFocused: FocusState<Bool>.Binding

    @FetchRequest(
        entity: MealPresetStored.entity(),
        sortDescriptors: [NSSortDescriptor(key: "dish", ascending: true)]
    ) private var presets: FetchedResults<MealPresetStored>

    private var query: String { meal.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var matches: [MealPresetStored] {
        guard !query.isEmpty else { return [] }
        return presets.filter { ($0.dish ?? "").localizedCaseInsensitiveContains(query) }
    }

    var body: some View {
        ForEach(matches) { preset in
            MealPresetRow(preset: preset) { item in
                meal.add(item)
                isFocused.wrappedValue = false
            }
        }

        if matches.isEmpty, !query.isEmpty {
            Text("No matching presets")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }
}

/// A saved preset in the search results or the Presets tab. Tapping it hands back a new `FoodItem` for it.
struct MealPresetRow: View {
    @ObservedObject var preset: MealPresetStored
    let onAdd: (FoodItem) -> Void

    var body: some View {
        let item = preset.foodItem
        Button { onAdd(preset.foodItem) } label: {
            HStack(spacing: 12) {
                FoodThumbnail(imageData: item.imageData)
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.name)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(2)
                    Text(item.summary)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName: "plus.circle.fill")
                    .font(.title3)
                    .foregroundStyle(.blue)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(String(localized: "Add \(item.name)"))
        .accessibilityValue(item.summary)
    }
}

extension FoodItem {
    /// "333 ml · 33.3 g carbs": the portion and what it adds. Just the carbs when a portion has no size.
    var summary: String {
        let carbs = "\(carbs.formatted(.macro)) \(String(localized: "g carbs"))"
        return basis == .portion ? carbs : "\(amount.formatted(.macro)) \(basis.unit) · \(carbs)"
    }
}
