import PhotosUI
import SwiftUI
import UIKit

/// Edits a copy of a `FoodItem` and hands it back on save; Cancel simply drops the copy.
/// Used for meal presets (name and photo editable) and for items already in the meal.
struct FoodItemEditor: View {
    enum Mode {
        case newPreset
        case editPreset
        case mealItem

        var isPreset: Bool { self != .mealItem }

        var title: String {
            switch self {
            case .newPreset: String(localized: "New Preset")
            case .editPreset: String(localized: "Edit Preset")
            case .mealItem: String(localized: "Edit Item")
            }
        }
    }

    let mode: Mode
    let showsFatAndProtein: Bool
    let onSave: (FoodItem) -> Void

    private enum Field { case carbs, fat, protein }

    @FocusState private var focusedField: Field?
    @State private var draft: FoodItem
    @State private var photoSelection: PhotosPickerItem?
    @State private var showsPhotoPicker = false
    @State private var showsCamera = false
    @State private var showsImagePlayground = false

    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(AppState.self) private var appState

    init(
        item: FoodItem,
        mode: Mode,
        showsFatAndProtein: Bool,
        onSave: @escaping (FoodItem) -> Void
    ) {
        _draft = State(initialValue: item)
        self.mode = mode
        self.showsFatAndProtein = showsFatAndProtein
        self.onSave = onSave
    }

    private var trimmedName: String {
        draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var quickPortions: [(label: String, amount: Decimal)] {
        switch draft.basis {
        case .grams:
            [("50g", 50), ("100g", 100), ("150g", 150), ("200g", 200)]
        case .milliliters:
            Locale.current.measurementSystem == .us
                // Whole US fluid ounces, stored in ml like every other amount.
                ? [("8 fl oz", 237), ("12 fl oz", 355), ("16 fl oz", 473), ("32 fl oz", 946)]
                : [("0.25l", 250), ("0.33l", 333), ("0.5l", 500), ("1l", 1000)]
        case .portion:
            []
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    header
                    nutrition
                    // A portion has no size to enter.
                    if draft.basis != .portion {
                        portion
                    }
                }
                .padding()
            }
            .scrollDismissesKeyboard(.interactively)
            .background(appState.trioBackgroundColor(for: colorScheme).ignoresSafeArea())
            .navigationTitle(mode.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button(String(localized: "Cancel")) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(String(localized: "Save")) {
                        onSave(draft)
                        dismiss()
                    }
                    .disabled(mode.isPreset && (trimmedName.isEmpty || draft.amount <= 0))
                }
            }
            .photosPicker(isPresented: $showsPhotoPicker, selection: $photoSelection, matching: .images)
            .onChange(of: photoSelection) { _, item in
                guard let item else { return }
                Task {
                    if let data = try? await item.loadTransferable(type: Data.self), let image = UIImage(data: data) {
                        draft.imageData = FoodItem.imageData(from: image)
                    }
                    photoSelection = nil
                }
            }
            .fullScreenCover(isPresented: $showsCamera) {
                CameraPicker { draft.imageData = FoodItem.imageData(from: $0) }
                    .ignoresSafeArea()
            }
            .modifier(
                MealPhotoGenerationSheet(
                    isPresented: $showsImagePlayground,
                    concept: String(localized: "A plate of \(trimmedName), food photography"),
                    onImage: { draft.imageData = FoodItem.imageData(from: $0) }
                )
            )
        }
    }

    // MARK: - Sections

    private var header: some View {
        HStack(alignment: .top, spacing: 12) {
            if mode.isPreset {
                photoMenu
            } else {
                FoodThumbnail(imageData: draft.imageData, size: 70)
            }

            VStack(alignment: .leading, spacing: 4) {
                if mode.isPreset {
                    TextField(String(localized: "Name"), text: $draft.name)
                        .font(.headline)
                        .textFieldStyle(.roundedBorder)
                    Text("Preset")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                } else {
                    Text(draft.name)
                        .font(.headline)
                        .lineLimit(2)
                }
            }
        }
    }

    private var photoMenu: some View {
        Menu {
            if UIImagePickerController.isSourceTypeAvailable(.camera) {
                Button { showsCamera = true } label: {
                    Label("Take Picture", systemImage: "camera")
                }
            }
            Button { showsPhotoPicker = true } label: {
                Label("Choose Photo", systemImage: "photo.on.rectangle")
            }
            if MealPhotoGeneration.isAvailable {
                Button { showsImagePlayground = true } label: {
                    Label("Generate Image", systemImage: "apple.image.playground")
                }
                .disabled(trimmedName.isEmpty)
            }
            if draft.imageData != nil {
                Button(role: .destructive) { draft.imageData = nil } label: {
                    Label("Remove Photo", systemImage: "trash")
                }
            }
        } label: {
            FoodThumbnail(imageData: draft.imageData, size: 70)
                .overlay(alignment: .bottomTrailing) {
                    Image(systemName: "pencil.circle.fill")
                        .font(.title3)
                        .foregroundStyle(.white, .blue)
                        .offset(x: 6, y: 6)
                }
        }
        .accessibilityLabel(String(localized: "Edit photo"))
    }

    private var nutrition: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Nutrition")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.secondary)

            Picker(
                String(localized: "Nutrition"),
                selection: Binding(get: { draft.basis }, set: { draft.changeBasis(to: $0) })
            ) {
                Text("Per 100 g").tag(FoodItem.Basis.grams)
                Text("Per 100 ml").tag(FoodItem.Basis.milliliters)
                Text("Per portion").tag(FoodItem.Basis.portion)
            }
            .pickerStyle(.segmented)

            VStack(spacing: 0) {
                macroField(String(localized: "Carbs"), value: $draft.carbsPerBasis, field: .carbs)
                if showsFatAndProtein {
                    Divider().padding(.leading)
                    macroField(String(localized: "Fat"), value: $draft.fatPerBasis, field: .fat)
                    Divider().padding(.leading)
                    macroField(String(localized: "Protein"), value: $draft.proteinPerBasis, field: .protein)
                }
            }
            .background(Color.chart, in: RoundedRectangle(cornerRadius: 12))
        }
    }

    private func macroField(_ label: String, value: Binding<Decimal>, field: Field) -> some View {
        HStack {
            Text(label)
            Spacer()
            TextFieldWithToolBar(
                text: value,
                placeholder: "0",
                numberFormatter: Formatter.macroInput,
                unitsText: String(localized: "g", comment: "Units for carbs"),
                cursorAtEnd: true
            )
            .focused($focusedField, equals: field)
        }
        .padding()
        .contentShape(Rectangle())
        .onTapGesture { focusedField = field }
    }

    private var portion: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(mode.isPreset ? "Default portion" : "Amount you're eating")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.secondary)

            TextFieldWithToolBar(
                text: $draft.amount,
                placeholder: "0",
                numberFormatter: Formatter.macroInput,
                unitsText: draft.basis.unit,
                cursorAtEnd: true
            )
            .font(.title2.weight(.semibold))
            .padding()
            .background(Color.chart, in: RoundedRectangle(cornerRadius: 12))

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ForEach(quickPortions, id: \.amount) { portion in
                        let isSelected = draft.amount == portion.amount
                        Button { draft.amount = portion.amount } label: {
                            Text(portion.label)
                                .font(.subheadline.weight(isSelected ? .bold : .medium))
                                .padding(.horizontal, 16)
                                .padding(.vertical, 8)
                                .background(isSelected ? Color.blue : Color.secondary.opacity(0.15), in: Capsule())
                                .foregroundStyle(isSelected ? .white : .primary)
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(isSelected ? .isSelected : [])
                    }
                }
                .padding(.vertical, 4)
            }

            Text("Total \(draft.carbs.formatted(.macro)) g carbs")
                .font(.footnote)
                .foregroundStyle(.blue)
        }
    }
}
