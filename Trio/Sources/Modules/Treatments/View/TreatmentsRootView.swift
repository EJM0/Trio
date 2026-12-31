import CoreData
import LoopKitUI
import MetalCharts
import SwiftUI
import Swinject
import UIKit

extension Treatments {
    struct RootView: BaseView {
        enum FocusedField {
            case carbs
            case fat
            case protein
            case note
            case bolus
        }

        @FocusState private var focusedField: FocusedField?
        @ScaledMetric(relativeTo: .body) private var nutrientInputSize: CGFloat = 19
        @State private var noteExpanded = false
        @State private var landscapeWasAllowed = false
        @State private var noteRowWidth: CGFloat = 0
        @State private var timeControlsWidth: CGFloat = 0
        @ScaledMetric(relativeTo: .body) private var noteMinWidth: CGFloat = 140
        /// The time row shows "Now" until tapped, then the −15 / time / +15 controls.
        @State private var pushed: Bool = false

        let resolver: Resolver
        /// Set by the `.treatmentWithScanner` route (the Siri shortcut). Which tab opens is
        /// decided here, not by the caller, because it depends on the feature settings.
        var opensMealManagerOnAppear: Bool = false

        @State var state = StateModel()

        @State private var showPresetSheet = false
        @State private var autofocus: Bool = true
        @State private var calculatorDetent = PresentationDetent.large
        @State private var debounce: DispatchWorkItem?
        @State private var showFatProteinOrderBanner = false

        // Meal search state lives on MealManager.StateModel, which this screen shares with the
        // Meal Manager sheet -- it used to be duplicated here as a second, independent copy.
        @FocusState private var isSearchFocused: Bool
        /// Queued scroll target, consumed once the keyboard is up.
        @State private var pendingScrollTarget: TreatmentLayoutItem?

        /// Parts that held a value since the sheet opened. A removed one that came back stays,
        /// so its row does not vanish while the user clears it to type another amount.
        @State private var revealedItems: Set<TreatmentLayoutItem> = []

        private enum Config {
            static let dividerHeight: CGFloat = 2
            static let spacing: CGFloat = 3
        }

        @Environment(\.colorScheme) var colorScheme
        @Environment(\.dynamicTypeSize) private var dynamicTypeSize
        @Environment(AppState.self) var appState

        private var formatter: NumberFormatter {
            let formatter = NumberFormatter()
            formatter.numberStyle = .decimal
            formatter.maximumIntegerDigits = 2
            formatter.maximumFractionDigits = 3
            return formatter
        }

        private var bolusProgressFormatter: NumberFormatter {
            let fractionDigits: Int = switch state.settingsManager.preferences.bolusIncrement {
            case 0.1: 1
            case 0.025: 3
            default: 2
            }

            let formatter = NumberFormatter()
            formatter.numberStyle = .decimal
            formatter.minimum = 0
            formatter.maximumFractionDigits = fractionDigits
            formatter.minimumFractionDigits = fractionDigits
            formatter.allowsFloats = true
            formatter.roundingIncrement = Double(state.settingsManager.preferences.bolusIncrement) as NSNumber
            return formatter
        }

        private var mealFormatter: NumberFormatter {
            let formatter = NumberFormatter()
            formatter.numberStyle = .decimal
            formatter.maximumIntegerDigits = 3
            formatter.maximumFractionDigits = 0
            return formatter
        }

        private var fractionDigits: Int {
            if state.units == .mmolL {
                return 1
            } else {
                return 0
            }
        }

        @ViewBuilder private func scannedNutrientDeltaText(value: Decimal, onTint: Bool = false) -> some View {
            Text("+ \(Double(truncating: value as NSNumber), specifier: "%.1f")g")
                .font(.caption)
                .foregroundStyle(onTint ? Color.white : Color.blue)
                .monospacedDigit()
                .lineLimit(1)
        }

        /// Handles macro input (carb, fat, protein) in a debounced fashion.
        ///
        /// The Bolus field uses this too, with `followingAcceptedRecommendation: false`: its edits
        /// change the forecast the chart draws, but must not rewrite the amount being typed.
        func handleDebouncedInput(followingAcceptedRecommendation: Bool = true) {
            if followingAcceptedRecommendation { state.holdAcceptedRecommendation() }
            debounce?.cancel()
            debounce = DispatchWorkItem { [self] in
                Task { @MainActor in
                    state.refreshInsulinRecommendation(
                        updatingForecasts: true,
                        followsAcceptedAmount: followingAcceptedRecommendation
                    )
                }
            }
            if let debounce = debounce {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: debounce)
            }
        }

        /// Meal search: saved presets, plus OpenFoodFacts when the barcode scanner is enabled.
        ///
        /// The two settings are independent. `displayPresets` governs local meal presets and
        /// `mealManagerScannerEnabled` governs the barcode scanner and OpenFoodFacts, so either
        /// one on is enough to show this section, and turning the scanner off no longer takes
        /// offline preset search down with it.
        private var showsFoodSearch: Bool { mealManager.displayPresets || mealManager.isScannerEnabled }

        @ViewBuilder var foodSearch: some View {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    MealManager.MealSearchBar(state: mealManager, isFocused: $isSearchFocused, background: Color.chart)

                    if mealManager.isScannerEnabled {
                        Button {
                            openMealManager(at: .scanner)
                        } label: {
                            Image(systemName: "barcode.viewfinder")
                                .font(.title3)
                                .foregroundStyle(.blue)
                                .frame(width: 40, height: 40)
                                .background(Color.chart, in: RoundedRectangle(cornerRadius: 10))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(Text("Open Barcode Scanner"))
                    }
                }

                if !mealManager.searchQuery.isEmpty {
                    MealManager.SearchResults(state: mealManager, layout: .stack) { item in
                        addSearchResultToMeal(item)
                    }
                }
            }
        }

        private var reminderMinutesBinding: Binding<Int> {
            Binding(
                get: { min(max(Int(state.mealTimeReminderMinutes), 0), 60) },
                set: { state.mealTimeReminderMinutes = Decimal($0) }
            )
        }

        /// Checking the box arms the reminder at the first preset; unchecking it is the "off"
        /// state (minutes = 0), which all the downstream scheduling logic keys off.
        private var remindMeToEatBinding: Binding<Bool> {
            Binding(
                get: { state.mealTimeReminderMinutes > 0 },
                set: { isOn in
                    if isOn, state.mealTimeReminderMinutes <= 0 {
                        state.mealTimeReminderMinutes = state.mealTimeReminderPresets.first ?? 15
                    } else if !isOn {
                        state.mealTimeReminderMinutes = 0
                    }
                }
            )
        }

        /// The checkbox starts unchecked every time the calculator opens.
        private var remindToggle: some View {
            Toggle(isOn: remindMeToEatBinding) { Text("Remind Me to Eat") }
                .toggleStyle(CheckboxToggleStyle())
        }

        @ViewBuilder private func mealTimeReminderRow(withExternalInsulin: Bool) -> some View {
            Group {
                if withExternalInsulin {
                    // subheadline in one row: at body size both labels need ~330 pt, a 6.1" iPhone row has ~321 pt
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 0) {
                            externalInsulinToggle
                            Spacer(minLength: 8)
                            Divider().frame(height: 22)
                            Spacer(minLength: 8)
                            remindToggle
                        }
                        .font(.subheadline)
                        VStack(alignment: .leading, spacing: 12) {
                            externalInsulinToggle
                            remindToggle
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                } else {
                    remindToggle
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .onChange(of: state.mealTimeReminderMinutes) {
                // Ask for the alarm permission only when the user actually arms a reminder.
                if state.mealTimeReminderMinutes > 0 {
                    Task { await state.mealTimeReminderService.requestAuthorization() }
                }
            }

            if state.mealTimeReminderMinutes > 0 {
                HStack(alignment: .center, spacing: 12) {
                    VStack(spacing: 8) {
                        ForEach(state.mealTimeReminderPresets, id: \.self) { preset in
                            reminderPresetPill(
                                minutes: Int(preset),
                                label: "\(Int(preset)) " +
                                    String(localized: "min", comment: "Units for meal-time reminder lead time")
                            )
                        }
                    }

                    Picker(
                        selection: reminderMinutesBinding,
                        label: Text("Remind Me to Eat")
                    ) {
                        ForEach(1 ... 60, id: \.self) { minute in
                            Text("\(minute) " + String(localized: "min", comment: "Units for meal-time reminder lead time"))
                                .tag(minute)
                        }
                    }
                    .pickerStyle(.wheel)
                    .frame(maxWidth: .infinity)
                    .clipped()
                }
            }
        }

        private func reminderPresetPill(minutes: Int, label: String) -> some View {
            let isSelected = Int(state.mealTimeReminderMinutes) == minutes

            return Button {
                state.mealTimeReminderMinutes = Decimal(minutes)
            } label: {
                Text(label)
                    .font(.headline)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                    .padding(.vertical, 8)
                    .padding(.horizontal, 12)
                    .frame(minWidth: 72, minHeight: 36)
                    .background(isSelected ? Color.accentColor : Color(.secondarySystemFill))
                    .foregroundStyle(isSelected ? Color.white : Color.primary)
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .overlay {
                        if isSelected {
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .strokeBorder(Color.accentColor, lineWidth: 2)
                        }
                    }
            }
            .buttonStyle(.plain)
            .animation(.easeInOut(duration: 0.15), value: isSelected)
            .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        }

        /// The meal list (scanned items and presets), with the number of items in the meal.
        private var mealListButton: some View {
            Button {
                openMealManager(at: .scanned)
            } label: {
                Image(systemName: "list.bullet")
                    .overlay(alignment: .topTrailing) {
                        if !mealManager.scannedProducts.isEmpty {
                            Text("\(mealManager.scannedProducts.count)")
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(.white)
                                .padding(4)
                                .background(Circle().fill(Color.red))
                                .offset(x: 10, y: -10)
                        }
                    }
            }
        }

        private var visibleItems: [TreatmentLayoutItem] {
            state.treatmentLayout.visibleItems(
                available: state.availableLayoutItems,
                holdingValue: state.layoutItemsHoldingValue.union(revealedItems)
            )
        }

        private func fields(in item: TreatmentLayoutItem) -> [FocusedField] {
            switch item {
            case .carbs: return [.carbs]
            case .fatAndProtein: return [.fat, .protein]
            case .note: return [.note]
            case .bolus: return [.bolus]
            case .bolusModifiers,
                 .chart,
                 .externalInsulin,
                 .mealTimeReminder,
                 .recommendation,
                 .time: return []
            }
        }

        /// The fields in the order they have on screen, which the keyboard's arrows follow
        private var visibleFields: [FocusedField] {
            visibleItems.flatMap(fields(in:))
        }

        /// Determines the next field to focus on based on the current focused field.
        private func nextField(from current: FocusedField) -> FocusedField? {
            field(from: current, offset: 1)
        }

        /// Determines the previous field to focus on based on the current focused field.
        private func previousField(from current: FocusedField) -> FocusedField? {
            field(from: current, offset: -1)
        }

        private func field(from current: FocusedField, offset: Int) -> FocusedField? {
            let fields = visibleFields
            guard let index = fields.firstIndex(of: current) else { return fields.first }
            return fields[(index + offset + fields.count) % fields.count]
        }

        /// The row to scroll to for a field; Fat and Protein share one, and so can Time and Note
        private func rowID(containing field: FocusedField) -> TreatmentLayoutItem? {
            TreatmentLayoutSection.sections(from: visibleItems)
                .flatMap { TreatmentLayoutRow.rows(from: $0.items) }
                .first { $0.items.contains { fields(in: $0).contains(field) } }?
                .id
        }

        @ViewBuilder private func proteinAndFat() -> some View {
            HStack {
                HStack {
                    Text("Fat").font(.body).accessibilityHidden(true)
                    if state.effectiveScannedFat > 0 { scannedNutrientDeltaText(value: state.effectiveScannedFat) }
                    TextFieldWithToolBar(
                        text: $state.fat,
                        placeholder: "0",
                        keyboardType: .numberPad,
                        numberFormatter: mealFormatter,
                        showArrows: true,
                        previousTextField: { focusedField = previousField(from: .fat) },
                        nextTextField: { focusedField = nextField(from: .fat) },
                        unitsText: String(localized: "g", comment: "Units for carbs"),
                        spokenLabel: String(localized: "Fat"),
                        cursorStartsAtEnd: true
                    )
                    .focused($focusedField, equals: .fat)
                }
                .modifier(EntryFieldAccessibility(
                    name: String(localized: "Fat"),
                    amount: state.fat,
                    scanned: state.effectiveScannedFat,
                    isEditing: focusedField == .fat,
                    leading: 20,
                    trailing: 13,
                    edit: { focusedField = .fat }
                ))
                .onTapGesture { focusedField = .fat }

                Divider().foregroundStyle(.primary).fontWeight(.bold).frame(width: 10)

                HStack {
                    Text("Protein").font(.body).accessibilityHidden(true)
                    if state.effectiveScannedProtein > 0 { scannedNutrientDeltaText(value: state.effectiveScannedProtein) }
                    TextFieldWithToolBar(
                        text: $state.protein,
                        placeholder: "0",
                        keyboardType: .numberPad,
                        numberFormatter: mealFormatter,
                        showArrows: true,
                        previousTextField: { focusedField = previousField(from: .protein) },
                        nextTextField: { focusedField = nextField(from: .protein) },
                        unitsText: String(localized: "g", comment: "Units for carbs"),
                        spokenLabel: String(localized: "Protein"),
                        cursorStartsAtEnd: true
                    )
                    .focused($focusedField, equals: .protein)
                }
                .modifier(EntryFieldAccessibility(
                    name: String(localized: "Protein"),
                    amount: state.protein,
                    scanned: state.effectiveScannedProtein,
                    isEditing: focusedField == .protein,
                    leading: 13,
                    trailing: 20,
                    edit: { focusedField = .protein }
                ))
                .onTapGesture { focusedField = .protein }
            }
            .font(.system(size: nutrientInputSize))
        }

        @ViewBuilder private func carbsTextField() -> some View {
            HStack {
                Text("Carbs").font(.body).accessibilityHidden(true)
                // what the scanned and searched items add on top of the typed amount
                if state.scannedCarbs > 0 { scannedNutrientDeltaText(value: state.scannedCarbs) }
                Spacer()
                TextFieldWithToolBar(
                    text: $state.carbs,
                    placeholder: "0",
                    keyboardType: .numberPad,
                    numberFormatter: mealFormatter,
                    showArrows: true,
                    previousTextField: { focusedField = previousField(from: .carbs) },
                    nextTextField: { focusedField = nextField(from: .carbs) },
                    unitsText: String(localized: "g", comment: "Units for carbs"),
                    spokenLabel: String(localized: "Carbs"),
                    cursorStartsAtEnd: true
                )
                .focused($focusedField, equals: .carbs)
            }
            .font(.system(size: nutrientInputSize))
            .modifier(EntryFieldAccessibility(
                name: String(localized: "Carbs"),
                amount: state.carbs,
                scanned: state.scannedCarbs,
                isEditing: focusedField == .carbs,
                leading: 20,
                trailing: 20,
                edit: { focusedField = .carbs }
            ))
            .onTapGesture { focusedField = .carbs }
        }

        private static let noteMaxLength = 25

        @ViewBuilder private func timeAndNoteRow() -> some View {
            // AnyLayout keeps the note field's identity, so switching layouts doesn't end an edit
            let stacked = noteRowWidth > 0 && noteMinWidth + 21 + timeControlsWidth > noteRowWidth
            let layout = stacked
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10))
                : AnyLayout(HStackLayout(spacing: 10))
            layout {
                noteField

                if stacked {
                    Divider()
                    timeControls
                        .fixedSize()
                        .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { timeControlsWidth = $0 }
                } else if !noteExpanded {
                    Divider().frame(height: 22)

                    timeControls
                        .fixedSize()
                        .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { timeControlsWidth = $0 }
                        // the time picker reaches into the row's own margins, so opening it doesn't make the row taller
                        .padding(.vertical, -7)
                        .transition(.move(edge: .trailing).combined(with: .opacity))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { noteRowWidth = $0 }
            .animation(.snappy, value: stacked)
            .onChange(of: focusedField) { _, field in
                let expanded = field == .note
                if expanded != noteExpanded {
                    withAnimation(.snappy) { noteExpanded = expanded }
                }
            }
        }

        private var noteField: some View {
            HStack(spacing: 6) {
                Image(systemName: "square.and.pencil")
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                TextField(String(localized: "Note..."), text: $state.note)
                    .focused($focusedField, equals: .note)
                    .onChange(of: state.note) { _, note in
                        if note.count > Self.noteMaxLength { state.note = String(note.prefix(Self.noteMaxLength)) }
                    }
                    .toolbar {
                        if focusedField == .note {
                            ToolbarItemGroup(placement: .keyboard) {
                                Button { state.note = "" } label: { Image(systemName: "trash") }
                                    .accessibilityLabel(Text("Clear"))
                                Button { focusedField = previousField(from: .note) } label: {
                                    Image(systemName: "chevron.up")
                                }
                                .accessibilityLabel(Text("Previous field"))
                                Button { focusedField = nextField(from: .note) } label: {
                                    Image(systemName: "chevron.down")
                                }
                                .accessibilityLabel(Text("Next field"))
                                Spacer()
                                Button { focusedField = nil } label: {
                                    Image(systemName: "keyboard.chevron.compact.down")
                                }
                                .accessibilityLabel(Text("Dismiss keyboard"))
                            }
                        }
                    }
            }
            .contentShape(Rectangle())
            .onTapGesture { focusedField = .note }
        }

        /// Time in a row of its own, when the layout does not have it next to the note
        private var timeRow: some View {
            HStack {
                Text("Time").accessibilityHidden(true)
                Spacer()
                timeControls
                    .fixedSize()
                    .padding(.vertical, -7)
            }
        }

        private var isCustomTime: Bool { abs(state.date.timeIntervalSince(state.defaultDate)) > 1.0 }

        @ViewBuilder private var timeControls: some View {
            HStack(spacing: 6) {
                if !pushed, !isCustomTime {
                    Button {
                        withAnimation(.snappy) { pushed = true }
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "clock")
                            Text("Now")
                        }
                        .foregroundStyle(Color.secondary)
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel(Text("Time"))
                    .accessibilityValue(Text("Now"))
                    .transition(.opacity)
                } else {
                    Button {
                        withAnimation(.snappy) {
                            state.date = state.defaultDate
                            pushed = false
                        }
                    } label: {
                        Image(systemName: "arrow.uturn.backward.circle.fill")
                            .foregroundStyle(Color.blue)
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel(Text("Reset time to now"))
                    .transition(.scale.combined(with: .opacity))

                    HStack(spacing: 4) {
                        Button { state.date = state.date.addingTimeInterval(-15.minutes.timeInterval) }
                        label: { Image(systemName: "minus.circle") }.tint(.blue).buttonStyle(.borderless)
                            .accessibilityLabel(Text("15 minutes earlier"))

                        DatePicker(
                            "Time",
                            selection: $state.date,
                            displayedComponents: [.hourAndMinute]
                        ).controlSize(.mini)
                            .labelsHidden()

                        Button {
                            state.date = state.date.addingTimeInterval(15.minutes.timeInterval)
                        }
                        label: { Image(systemName: "plus.circle") }.tint(.blue).buttonStyle(.borderless)
                            .accessibilityLabel(Text("15 minutes later"))
                    }
                    .transition(.opacity)
                }
            }
            .animation(.snappy, value: isCustomTime)
            // On the whole element rather than the picker: reset removes the picker in the same change.
            // Trigger simulation when date changes to update forecasts for backdated carbs.
            .onChange(of: state.date) { _, _ in
                // `updateForecasts()` updates the `simulatedDetermination` of type `Determination?`
                // on the main thread, so its cob value feeds the bolus calc manager.
                state.refreshInsulinRecommendation(updatingForecasts: true)
            }
        }

        /// Scrolls the currently focused input row so it stays visible above the on-screen keyboard.
        private func scrollFocusedFieldIntoView(_ field: FocusedField?, proxy: ScrollViewProxy) {
            guard let field else {
                // drop any queued target so it can't be acted on later by an unrelated keyboard appearance.
                pendingScrollTarget = nil
                return
            }

            guard let targetID = rowID(containing: field) else { return }

            if state.isKeyboardVisible {
                // The keyboard is already on screen (e.g. the user is tabbing between fields with the
                // arrow buttons) - there's no animation to wait for, so scroll right away.
                withAnimation {
                    proxy.scrollTo(targetID, anchor: .center)
                }
            } else {
                // Queue the target
                pendingScrollTarget = targetID
            }

            // Going from the note to a number field swaps keyboards, which can undo or skip the scroll
            // above, so it is repeated once the new keyboard has settled.
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(600))
                guard focusedField.flatMap(rowID(containing:)) == targetID else { return }
                withAnimation {
                    proxy.scrollTo(targetID, anchor: .center)
                }
            }
        }

        /// Performs the scroll queued by `scrollFocusedFieldIntoView`
        private func handleKeyboardWillShow(_ notification: Notification, proxy: ScrollViewProxy) {
            state.isKeyboardVisible = true

            guard let target = pendingScrollTarget else { return }
            pendingScrollTarget = nil

            // Confirm queued target is still in focus
            guard focusedField.flatMap(rowID(containing:)) == target else { return }

            let duration = (notification.userInfo?[UIResponder.keyboardAnimationDurationUserInfoKey] as? Double) ?? 0.25
            withAnimation(.easeInOut(duration: duration)) {
                proxy.scrollTo(target, anchor: .center)
            }
        }

        private var bolusModifiersRow: some View {
            HStack(spacing: 10) {
                if state.fattyMeals {
                    Toggle(isOn: $state.useFattyMealCorrectionFactor) {
                        Text("Reduced Bolus")
                    }
                    .toggleStyle(RadioButtonToggleStyle())
                    .font(.subheadline)
                    .onChange(of: state.useFattyMealCorrectionFactor) {
                        // reduced and super bolus exclude each other; every change recalculates
                        if state.useFattyMealCorrectionFactor { state.useSuperBolus = false }
                        state.refreshInsulinRecommendation()
                    }
                }
                if state.sweetMeals {
                    Toggle(isOn: $state.useSuperBolus) {
                        Text("Super Bolus")
                    }
                    .toggleStyle(RadioButtonToggleStyle())
                    .font(.subheadline)
                    .onChange(of: state.useSuperBolus) {
                        if state.useSuperBolus { state.useFattyMealCorrectionFactor = false }
                        state.refreshInsulinRecommendation()
                    }
                }
            }
        }

        private var recommendationInfoButton: some View {
            Button(action: {
                state.showInfo.toggle()
            }, label: {
                Image(systemName: "info.circle")
                    .font(.body)
            })
                .foregroundStyle(.blue)
                .buttonStyle(PlainButtonStyle())
                .accessibilityLabel(Text("About the recommendation"))
        }

        private var recommendationAndBolusRow: some View {
            HStack(spacing: 10) {
                recommendationInfoButton

                let tiles = dynamicTypeSize.isAccessibilitySize
                    ? AnyLayout(VStackLayout(spacing: 10))
                    : AnyLayout(HStackLayout(alignment: .top, spacing: 10))
                tiles {
                    recommendationTile
                    bolusTile
                }
            }
        }

        @ViewBuilder private func rowContent(for row: TreatmentLayoutRow) -> some View {
            switch row.items {
            case TreatmentLayoutRow.timeAndNote: timeAndNoteRow()
            case TreatmentLayoutRow.recommendationAndBolus: recommendationAndBolusRow
            case TreatmentLayoutRow.reminderAndExternalInsulin: mealTimeReminderRow(withExternalInsulin: true)
            default: singleRowContent(for: row.id)
            }
        }

        @ViewBuilder private func singleRowContent(for item: TreatmentLayoutItem) -> some View {
            switch item {
            case .chart:
                ForecastChart(state: state)
                    // fixed insets: iOS 26 grew the default row insets, which doubled the space around the chart
                    .listRowInsets(EdgeInsets(top: 10, leading: 16, bottom: 10, trailing: 16))
            case .carbs: carbsTextField()
            case .fatAndProtein: fatAndProteinRows
            case .time: timeRow
            case .note: noteField
            case .bolusModifiers: bolusModifiersRow
            case .recommendation:
                HStack(spacing: 10) {
                    recommendationInfoButton
                    recommendationTile
                }
            case .bolus: bolusTile
            case .mealTimeReminder: mealTimeReminderRow(withExternalInsulin: false)
            case .externalInsulin:
                externalInsulinToggle
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }

        private func rows(in section: TreatmentLayoutSection) -> some View {
            ForEach(TreatmentLayoutRow.rows(from: section.items)) { row in
                rowContent(for: row)
            }
        }

        @ViewBuilder private var fatAndProteinRows: some View {
            proteinAndFat()

            if showFatProteinOrderBanner {
                HStack {
                    Image(systemName: "arrow.left.arrow.right")
                    Text("The order of Fat and Protein inputs has changed.").font(.callout)
                    Spacer()
                    Button {
                        PropertyPersistentFlags.shared.hasSeenFatProteinOrderChange = true
                        withAnimation { showFatProteinOrderBanner = false }
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text("Dismiss"))
                }
                .listRowBackground(Color.orange.opacity(0.75))
                .transition(.opacity)
            }
        }

        private var canUseRecommendation: Bool {
            state.insulinCalculated != 0 && state.amount != state.insulinCalculated
        }

        private var recommendationTile: some View {
            Button {
                state.amount = state.insulinCalculated
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Recommendation")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Text(state.insulinCalculated.formatted(.insulin))
                            .font(.title3.weight(.semibold))
                            .foregroundStyle(canUseRecommendation ? .primary : .secondary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.5)
                        Text(String(localized: "U", comment: "Units for bolus amount"))
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.secondary)
                        Spacer(minLength: 4)
                        Image(systemName: "arrow.right")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(canUseRecommendation ? Color.blue : Color.secondary)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.blue.opacity(0.15), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!canUseRecommendation)
            .accessibilityLabel(Text(
                "Use recommended bolus, "
                    + state.insulinCalculated.formatted(.insulin)
                    + " " + String(localized: "units", comment: "Insulin units, spoken")
            ))
            .accessibilityHint(Text("Copies the recommended amount into the bolus field"))
        }

        private var bolusTile: some View {
            VStack(alignment: .leading, spacing: 2) {
                Text("Bolus")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .accessibilityHidden(true)
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    TextFieldWithToolBar(
                        text: $state.amount,
                        placeholder: "0",
                        textColor: colorScheme == .dark ? .white : .blue,
                        textAlignment: .leading,
                        maxLength: 5,
                        numberFormatter: formatter,
                        showArrows: true,
                        previousTextField: { focusedField = previousField(from: .bolus) },
                        nextTextField: { focusedField = nextField(from: .bolus) },
                        spokenLabel: String(localized: "Bolus"),
                        cursorStartsAtEnd: true
                    )
                    .font(.title3.weight(.semibold))
                    .focused($focusedField, equals: .bolus)
                    Text(String(localized: "U", comment: "Units for bolus amount"))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
            .modifier(EntryFieldAccessibility(
                name: String(localized: "Bolus"),
                amount: state.amount,
                unit: String(localized: "units", comment: "Insulin units, spoken"),
                isEditing: focusedField == .bolus,
                vertical: 0,
                edit: { focusedField = .bolus }
            ))
            .onTapGesture { focusedField = .bolus }
        }

        private var externalInsulinToggle: some View {
            Toggle(isOn: $state.externalInsulin) { Text("External Insulin") }
                .toggleStyle(CheckboxToggleStyle())
        }

        @ViewBuilder func listView() -> some View {
            ScrollViewReader { proxy in
                List {
                    let sections = TreatmentLayoutSection.sections(from: visibleItems)
                    ForEach(sections) { section in
                        if section.id == sections.first?.id {
                            Section {
                                rows(in: section)
                            } header: {
                                // No card of its own: the field is already a box. A header rather than a row of its
                                // own, because rows are clipped to their section's rounded corners, which cut into
                                // the search bar's and the scan button's ends.
                                if showsFoodSearch {
                                    foodSearch
                                        .textCase(nil)
                                        .font(.body)
                                        .foregroundStyle(.primary)
                                        .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 10, trailing: 0))
                                }
                            }
                            .listRowBackground(Color.chart)
                        } else {
                            Section {
                                rows(in: section)
                            }
                            .listRowBackground(Color.chart)
                        }
                    }

                    treatmentButton
                }
                .listSectionSpacing(sectionSpacing)
                // the List's default top margin left an empty band under the navigation bar
                .contentMargins(.top, 8, for: .scrollContent)
                // On the list, not on the rows: the list drops rows that are scrolled away, and with a custom
                // layout that can be any of them. The recommendation and the low glucose warning must keep up.
                .onChange(of: state.carbs) { handleDebouncedInput() }
                .onChange(of: state.fat) { handleDebouncedInput() }
                .onChange(of: state.protein) { handleDebouncedInput() }
                .onChange(of: state.amount) {
                    // Redraws the forecast for the entered dose. Debounced and cancellable so
                    // typing a bolus doesn't queue up an oref simulation per keystroke.
                    handleDebouncedInput(followingAcceptedRecommendation: false)
                }
                .onChange(of: state.layoutItemsHoldingValue) { _, items in
                    revealedItems.formUnion(items)
                }
                .onChange(of: focusedField) { _, newValue in
                    scrollFocusedFieldIntoView(newValue, proxy: proxy)
                }
                .onReceive(
                    Foundation.NotificationCenter.default
                        .publisher(for: UIResponder.keyboardWillShowNotification)
                ) { notification in
                    handleKeyboardWillShow(notification, proxy: proxy)
                }
                .onReceive(
                    Foundation.NotificationCenter.default
                        .publisher(for: UIResponder.keyboardWillHideNotification)
                ) { _ in
                    state.isKeyboardVisible = false
                    if state.isBolusUpdatePending {
                        debounce?.cancel()
                        state.refreshInsulinRecommendation(updatingForecasts: true)
                    }
                    // if the keyboard went away before a queued target was ever consumed, drop it.
                    pendingScrollTarget = nil
                }
            }
        }

        var body: some View {
            ZStack(alignment: .center) {
                listView()
                    .blur(radius: state.isAwaitingDeterminationResult ? 5 : 0)

                if state.isAwaitingDeterminationResult {
                    CustomProgressView(text: progressText.displayName)
                }
            }
            .scrollContentBackground(.hidden).background(appState.trioBackgroundColor(for: colorScheme).ignoresSafeArea())
            .blur(radius: state.showInfo ? 3 : 0)
            .navigationTitle("Treatments")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar(content: {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        state.hideModal()
                    } label: {
                        Text("Close")
                    }
                }
                if showsFoodSearch {
                    ToolbarItem(placement: .topBarTrailing) { mealListButton }
                }
            })
            // When this screen is already up, the shortcut cannot come in via the modal router --
            // it de-duplicates on screen id, so re-sending the same screen is a no-op. Handle the
            // notification here instead and just present the sheet.
            .onReceive(Foundation.NotificationCenter.default.publisher(for: .openBarcode)) { _ in
                openMealManager(at: shortcutTab)
            }
            .onAppear {
                landscapeWasAllowed = OrientationGate.allowsLandscape
                OrientationGate.setAllowsLandscape(false)
                // This screen owns the MealManager state model and reads its feature gates before
                // the sheet is ever opened, so it has to do the resolver hand-off that
                // MealManager.RootView.configureView() would otherwise do. Clearing isInitial
                // keeps that call a no-op, so subscribe() is not run twice.
                if mealManager.isInitial {
                    mealManager.resolver = resolver
                    mealManager.isInitial = false
                }

                state.watchHasPump = resolver.resolve(WatchLoanGate.self)?.phoneMayCommandPump == false
                #if DEBUG
                    if TrioOnWatchPhoneFixture.showsBlockedNotes { state.watchHasPump = true }
                #endif
                configureView {
                    state.isActive = true
                    Task { @MainActor in
                        state.refreshInsulinRecommendation()
                    }
                    if PropertyPersistentFlags.shared.hasSeenFatProteinOrderChange != true {
                        showFatProteinOrderBanner = true
                    }
                    if opensMealManagerOnAppear {
                        openMealManager(at: shortcutTab)
                    }
                }
            }
            .onDisappear {
                OrientationGate.setAllowsLandscape(landscapeWasAllowed)
                state.isActive = false
                state.addButtonPressed = false

                // Stop scale connection
                mealManager.stopScaleStream()

                // Cancel all Combine subscriptions and unregister State from broadcaster
                state.cleanupTreatmentState()
            }
            .sheet(isPresented: $state.showInfo) {
                PopupView(state: state)
            }
            .modifier(WatchBolusUpdates(state: state))
            .alert("Error while processing Treatment", isPresented: $state.showDeterminationFailureAlert)
            {
                Button("OK", role: .cancel) {
                    state.hideModal()
                }
            } message: {
                Text("\(state.determinationFailureMessage)")
            }
            .sheet(isPresented: $showMealManager, onDismiss: {
                // Here rather than on Done, so a swipe-down closes the scale link too.
                mealManager.stopScaleStream()
                mealManager.cancelEditing()
                mealManager.isEditorPresentedAsSheet = false
            }) {
                NavigationStack {
                    // No `onAddTreatments:` here any more. It was wired through the root view
                    // and the state model but never called from anywhere; the live path is the
                    // `onChange(of:)` on `scannedProducts` below.
                    MealManager.RootView(
                        resolver: resolver,
                        state: mealManager,
                        onDismiss: { showMealManager = false }
                    )
                    .environment(appState)
                }
            }
            // Observed here rather than inside the sheet builder: items can also be added from
            // the inline search results, when no sheet is presented.
            .onChange(of: mealManager.scannedProducts) {
                syncScannedAmounts()
            }
        }

        /// Owned here, not by the sheet: the Treatments screen reads `scannedProducts` to keep
        /// its macro totals in step, so the model has to outlive each presentation of the sheet.
        @StateObject private var mealManager = MealManager.StateModel()
        @State private var showMealManager = false

        /// Opens the Meal Manager sheet on a specific tab.
        func openMealManager(at tab: MealManager.ListTab) {
            mealManager.selectedTab = tab
            showMealManager = true
        }

        /// The tab the "Open Barcode Scanner" shortcut should land on: the scanner when it is
        /// enabled, otherwise the saved meal presets, which are the only way in that is left.
        private var shortcutTab: MealManager.ListTab {
            mealManager.isScannerEnabled ? .scanner : .presets
        }

        /// Adds a search result to the meal and clears the search.
        private func addSearchResultToMeal(_ item: FoodItem) {
            var mutableItem = item
            mutableItem.amount = item.servingQuantity ?? 100 // Default to serving or 100g
            mealManager.scannedProducts.append(mutableItem)

            mealManager.clearSearch()
            isSearchFocused = false
            // scannedProducts is observed in `body`, which drives syncScannedAmounts().
        }

        private func syncScannedAmounts() {
            let items = mealManager.scannedProducts
            state.scannedCarbs = Decimal(items.reduce(0) { $0 + $1.carbs })
            state.scannedProtein = Decimal(items.reduce(0) { $0 + $1.protein })
            state.scannedFat = Decimal(items.reduce(0) { $0 + $1.fat })

            // Trigger a recalculation immediately (sheet may make view inactive, so force it).
            // Scanned carbs are carbs, so this goes through the same path as typed macros and
            // follows an already accepted recommendation.
            debug(
                .bolus,
                "syncScannedAmounts: carbs=\(state.carbs) scannedCarbs=\(state.scannedCarbs) totalCarbs=\(state.carbs + state.scannedCarbs)"
            )
            Task { @MainActor in
                state.refreshInsulinRecommendation(updatingForecasts: true, forceForecasts: true)
            }
        }

        var progressText: ProgressText {
            switch (state.amount > 0, (state.carbs + state.scannedCarbs) > 0) {
            case (true, true):
                return .updatingIOBandCOB
            case (false, true):
                return .updatingCOB
            case (true, false):
                return .updatingIOB
            default:
                return .updatingTreatments
            }
        }

        @State private var showConfirmDialogForBolusing = false

        private var bolusWarning: (shouldConfirm: Bool, warningMessage: String, color: Color) {
            let isGlucoseVeryLow = state.isGlucoseVeryLow

            // Only warn when enacting a bolus via pump
            guard !state.externalInsulin, state.amount > 0 else {
                return (false, "", .primary)
            }

            let warningMessage = LowGlucoseBolusWarning.message(
                isGlucoseVeryLow: isGlucoseVeryLow,
                minPredBG: state.minPredBG
            ) ?? ""

            let warningColor: Color =
                isGlucoseVeryLow ? .red : colorScheme == .dark ? .orange : .accentColor

            let shouldConfirm = LowGlucoseBolusWarning.shouldConfirm(
                confirmBolus: state.confirmBolus,
                isGlucoseVeryLow: isGlucoseVeryLow,
                minPredBG: state.minPredBG
            )

            return (shouldConfirm, warningMessage, warningColor)
        }

        var treatmentButton: some View {
            let shouldDisplayBolusProgress = bolusInProgressForEntry

            var treatmentButtonBackground = Color(.systemBlue)
            if limitExceeded {
                treatmentButtonBackground = Color(.systemRed)
            } else if disableTaskButton {
                treatmentButtonBackground = Color(.systemGray)
            }

            return Section {
                if shouldDisplayBolusProgress {
                    // Same row, height, shadow and clip as the button below, which it takes the place of.
                    bolusInProgressView
                        .listRowBackground(bolusInProgressBackground)
                        .shadow(radius: 3)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                } else {
                    Button {
                        if bolusWarning.shouldConfirm {
                            showConfirmDialogForBolusing = true
                        } else {
                            state.invokeTreatmentsTask()
                        }
                    } label: {
                        HStack {
                            taskButtonLabel
                        }
                        .font(.headline)
                        .foregroundStyle(Color.white)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .frame(height: TreatmentCardMetrics.height)
                    }
                    .disabled(disableTaskButton)
                    .listRowBackground(treatmentButtonBackground)
                    .shadow(radius: 3)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .glassActionSheet(
                        Text(bolusWarning.warningMessage + " Bolus \(state.amount.formatted(.insulin)) U?"),
                        isPresented: $showConfirmDialogForBolusing,
                        actions: [
                            GlassSheetAction(
                                verbatim: bolusWarning.warningMessage
                                    .isEmpty ? String(localized: "Enact Bolus") :
                                    String(localized: "Ignore Warning and Enact Bolus"),
                                role: bolusWarning.warningMessage.isEmpty ? nil : .destructive
                            ) {
                                state.invokeTreatmentsTask()
                            }
                        ]
                    )
                }
            } header: {
                if !bolusWarning.warningMessage.isEmpty {
                    Text(bolusWarning.warningMessage)
                        .textCase(nil)
                        .font(.subheadline)
                        .foregroundColor(bolusWarning.color)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.top, -22)
                }
            }
        }

        /// Card-style in-progress visualizer matching Home's `bolusView` look:
        /// insulin-tinted background, cross.vial.fill icon, "Bolusing" + "X of Y U" text,
        /// xmark.app cancel. The progress is the row background, see `bolusInProgressBackground`.
        @ViewBuilder private var bolusInProgressView: some View {
            let watchBolus = state.watchBolus
            let progress = shownBolusProgress
            let bolusTotal = watchBolus?.units ?? state.lastPumpBolus?.bolus?.amount as Decimal?
            let bolusFraction = (bolusTotal ?? 0) * progress
            let isCheckingWatchBolus = watchBolus?.isAwaitingPump(at: Date()) == true
            let bolusString: String = {
                guard let bolusTotal = bolusTotal else { return String(localized: "Bolus In Progress...") }
                let amount: String = bolusTotal.formatted(.insulin) + String(localized: " U", comment: "Insulin unit")
                // no "x of x U" while checking: that would say it was given
                if isCheckingWatchBolus { return amount }
                return (bolusProgressFormatter.string(from: bolusFraction as NSNumber) ?? "0")
                    + String(localized: " of ", comment: "Bolus string partial message: 'x U of y U' in home view")
                    + amount
            }()
            let isBolusing = watchBolus != nil || state.bolusStatus == .inProgress
            let bolusLabel: String = isCheckingWatchBolus ? WatchLoanBolusProgress.checkingLabel
                : isBolusing ? String(localized: "Bolusing") : String(localized: "Initiating…")

            HStack {
                Image(systemName: watchBolus != nil ? "applewatch" : "cross.vial.fill")
                    .font(.system(size: 20))

                Spacer()

                // one line, so it fits the button's height
                Text("\(bolusLabel) · \(bolusString)")
                    .font(.subheadline)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.leading, 5)

                Spacer()

                if watchBolus != nil, state.isStoppingWatchBolus {
                    ProgressView()
                } else if isBolusing {
                    Button { state.cancelBolus() } label: {
                        Image(systemName: "xmark.app")
                            .font(.system(size: 20))
                    }.tint(Color.tabBar)
                        .buttonStyle(.borderless)
                        .accessibilityLabel("Cancel bolus")
                } else if state.bolusStatus == .initiating {
                    ProgressView()
                }
            }
            .frame(height: TreatmentCardMetrics.height)
        }

        private var shownBolusProgress: Decimal { state.watchBolus?.fraction ?? state.bolusProgress ?? 0 }

        /// The row background has the button's full shape, so the progress drawn in it fills the whole button.
        private var bolusInProgressBackground: some View {
            ZStack {
                colorScheme == .dark
                    ? Color(red: 0.03921568627, green: 0.133333333, blue: 0.2156862745)
                    : Color.insulin.opacity(0.2)
                PanelProgressShade(progress: shownBolusProgress, tint: Color.insulin)
            }
        }

        private var taskButtonLabel: some View {
            if pumpBolusLimitExceeded {
                return Text("Max Bolus of \(state.maxBolus.formatted(.insulin)) U Exceeded")
            } else if externalBolusLimitExceeded {
                return Text("Max External Bolus of \(state.maxExternal.formatted(.insulin)) U Exceeded")
            } else if carbLimitExceeded {
                return Text("Max Carbs of \(state.maxCarbs.description) g Exceeded")
            } else if fatLimitExceeded {
                return Text("Max Fat of \(state.maxFat.description) g Exceeded")
            } else if proteinLimitExceeded {
                return Text("Max Protein of \(state.maxProtein.description) g Exceeded")
            }

            let hasInsulin = state.amount > 0
            let hasCarbs = state.carbs > 0 || state.scannedCarbs > 0
            let hasFatOrProtein =
                state.fat > 0 || state.effectiveScannedFat > 0 || state.protein > 0 || state.effectiveScannedProtein > 0
            let bolusString =
                state.externalInsulin
                    ? String(localized: "External Insulin") : String(localized: "Enact Bolus")

            // Note: when a pump bolus is in progress, the row is rendered by `bolusInProgressView`
            // (Home-style card), so this label's in-progress branch is intentionally absent.

            switch (hasInsulin, hasCarbs, hasFatOrProtein) {
            case (true, true, true):
                return Text("Log Meal and \(bolusString)")
            case (true, true, false):
                return Text("Log Carbs and \(bolusString)")
            case (true, false, true):
                return Text("Log FPU and \(bolusString)")
            case (true, false, false):
                return Text(state.externalInsulin ? String(localized: "Log External Insulin") : String(localized: "Enact Bolus"))
            case (false, true, true):
                return Text("Log Meal")
            case (false, true, false):
                return Text("Log Carbs")
            case (false, false, true):
                return Text("Log FPU")
            default:
                return Text(
                    state.mealTimeReminderMinutes > 0
                        ? String(localized: "Start Meal-Time Reminder")
                        : String(localized: "Continue Without Treatment")
                )
            }
        }

        private var pumpBolusLimitExceeded: Bool {
            !state.externalInsulin && state.amount > state.maxBolus
        }

        private var externalBolusLimitExceeded: Bool {
            state.externalInsulin && state.amount > state.maxExternal
        }

        private var carbLimitExceeded: Bool {
            (state.carbs + state.scannedCarbs) > state.maxCarbs
        }

        private var fatLimitExceeded: Bool {
            (state.fat + state.effectiveScannedFat) > state.maxFat
        }

        private var proteinLimitExceeded: Bool {
            (state.protein + state.effectiveScannedProtein) > state.maxProtein
        }

        private var limitExceeded: Bool {
            pumpBolusLimitExceeded || externalBolusLimitExceeded || carbLimitExceeded || fatLimitExceeded
                || proteinLimitExceeded
        }

        private var bolusInProgressForEntry: Bool {
            // .initiating covers pumps that take a few seconds before reporting progress
            (state.bolusProgress != nil || state.bolusStatus == .initiating || state.watchBolus != nil) &&
                state.amount > 0 && !state.externalInsulin
        }

        private var disableTaskButton: Bool {
            bolusInProgressForEntry || state.addButtonPressed || limitExceeded
                || state.isBolusUpdatePending
        }
    }

    /// Keeps the watch's running bolus current, and says when it couldn't be cancelled.
    private struct WatchBolusUpdates: ViewModifier {
        let state: StateModel

        func body(content: Content) -> some View {
            content
                .task {
                    // the polling clears a bolus whose end report never came
                    while !Task.isCancelled {
                        await state.refreshWatchBolus()
                        try? await Task.sleep(for: .seconds(5))
                    }
                }
                .onReceive(Foundation.NotificationCenter.default.publisher(for: .trioOnWatchBolusDidChange)) { _ in
                    Task { await state.refreshWatchBolus() }
                }
                .alert(
                    String(localized: "Bolus not cancelled", comment: "Alert title when Apple Watch did not cancel a bolus"),
                    isPresented: Binding(
                        get: { state.watchBolusCancelFailure != nil },
                        set: { if !$0 { state.watchBolusCancelFailure = nil } }
                    )
                ) {
                    Button(String(localized: "OK"), role: .cancel) {}
                } message: {
                    Text(state.watchBolusCancelFailure ?? "")
                }
        }
    }

    struct DividerDouble: View {
        var body: some View {
            VStack(spacing: 2) {
                Rectangle()
                    .frame(height: 1)
                    .foregroundColor(.gray.opacity(0.65))
                Rectangle()
                    .frame(height: 1)
                    .foregroundColor(.gray.opacity(0.65))
            }
            .frame(height: 4)
            .padding(.vertical)
        }
    }

    struct DividerCustom: View {
        var body: some View {
            Rectangle()
                .frame(height: 1)
                .foregroundColor(.gray.opacity(0.65))
                .padding(.vertical)
        }
    }
}

/// Height of the treatment button, and of the bolus progress card that takes its place.
private enum TreatmentCardMetrics {
    static let height: CGFloat = 35
}

/// The whole row or tile is one VoiceOver element; while editing, the text field itself is.
private struct EntryFieldAccessibility: ViewModifier {
    var name: String
    var amount: Decimal
    var scanned: Decimal = 0
    var unit = UnitSpelling.spoken("g")
    var isEditing: Bool
    /// How far the row's card or the divider is from the content, so the element fills its part of the row.
    var leading: CGFloat = 0
    var trailing: CGFloat = 0
    var vertical: CGFloat = 14
    var edit: () -> Void

    private var value: String {
        var parts = ["\(amount.formatted()) \(unit)"]
        if scanned > 0 { parts.append("+ \(scanned.formatted()) \(unit)") }
        parts.append(String(localized: "text field", comment: "Accessibility: spoken after the amount"))
        return parts.joined(separator: ", ")
    }

    func body(content: Content) -> some View {
        content
            .padding(EdgeInsets(top: vertical, leading: leading, bottom: vertical, trailing: trailing))
            .contentShape(Rectangle())
            .accessibilityElement(children: isEditing ? .contain : .ignore)
            .accessibilityLabel(Text(verbatim: isEditing ? "" : name))
            .accessibilityValue(Text(verbatim: isEditing ? "" : value))
            .accessibilityHint(Text(verbatim: isEditing ? "" : String(localized: "Double-tap to edit.")))
            .accessibilityAction { edit() }
            .padding(EdgeInsets(top: -vertical, leading: -leading, bottom: -vertical, trailing: -trailing))
    }
}
