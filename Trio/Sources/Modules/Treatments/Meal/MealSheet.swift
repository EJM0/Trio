import SwiftUI

/// The meal sheet opened from the Treatments toolbar: the meal being entered, and the saved presets.
struct MealSheet: View {
    @Bindable var meal: MealModel
    let showsFatAndProtein: Bool

    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(AppState.self) private var appState

    var body: some View {
        NavigationStack {
            VStack(spacing: 16) {
                Picker(String(localized: "Mode"), selection: $meal.tab) {
                    Text("Meal").tag(MealModel.Tab.meal)
                    Text("Presets").tag(MealModel.Tab.presets)
                }
                .pickerStyle(.segmented)
                .padding(.horizontal)

                switch meal.tab {
                case .meal:
                    MealListView(meal: meal, showsFatAndProtein: showsFatAndProtein)
                case .presets:
                    MealPresetListView(meal: meal, showsFatAndProtein: showsFatAndProtein)
                }
            }
            .padding(.top)
            .background(appState.trioBackgroundColor(for: colorScheme).ignoresSafeArea())
            .navigationTitle(meal.tab == .meal ? String(localized: "Meal") : String(localized: "Meal Presets"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    // "Done", not "Close": items are in the meal as soon as they are added.
                    Button(String(localized: "Done")) { dismiss() }
                }
            }
        }
    }
}

/// The Meal tab: search, the items in the meal and their total.
struct MealListView: View {
    @Bindable var meal: MealModel
    let showsFatAndProtein: Bool

    @FocusState private var isSearchFocused: Bool
    @State private var editingItem: FoodItem?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            MealSearchBar(query: $meal.searchQuery, isFocused: $isSearchFocused)
                .padding(10)
                .background(Color.secondary.opacity(0.1), in: RoundedRectangle(cornerRadius: 10))
                .padding(.horizontal)

            if !meal.items.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("^[\(meal.items.count) item](inflect: true)")
                        .font(.title2.bold())
                    Text("Total \(meal.carbs.formatted(.macro)) g carbs")
                        .font(.subheadline)
                        .foregroundStyle(.blue)
                    if showsFatAndProtein {
                        Text("\(meal.fat.formatted(.macro)) g fat · \(meal.protein.formatted(.macro)) g protein")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.horizontal)
            }

            List {
                if !meal.searchQuery.isEmpty {
                    Section {
                        MealSearchResults(meal: meal, isFocused: $isSearchFocused)
                    }
                    .listRowBackground(Color.chart)
                }

                Section {
                    ForEach($meal.items) { $item in
                        MealItemRow(item: $item)
                            .contextMenu {
                                editButton(for: item)
                                deleteButton(for: item)
                            }
                            .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                                deleteButton(for: item)
                                editButton(for: item)
                            }
                    }
                }
                .listRowBackground(Color.chart)
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .contentMargins(.top, 0, for: .scrollContent)
            .overlay {
                if meal.items.isEmpty, meal.searchQuery.isEmpty {
                    ContentUnavailableView(
                        String(localized: "No items yet"),
                        systemImage: "fork.knife",
                        description: Text("Search your meal presets to add items.")
                    )
                }
            }
        }
        .sheet(item: $editingItem) { item in
            FoodItemEditor(
                item: item,
                mode: .mealItem,
                showsFatAndProtein: showsFatAndProtein,
                onSave: meal.update
            )
        }
    }

    private func editButton(for item: FoodItem) -> some View {
        Button { editingItem = item } label: {
            Label("Edit", systemImage: "pencil")
        }
        .tint(.blue)
    }

    private func deleteButton(for item: FoodItem) -> some View {
        Button(role: .destructive) {
            withAnimation { meal.remove(item) }
        } label: {
            Label("Delete", systemImage: "trash")
        }
    }
}
