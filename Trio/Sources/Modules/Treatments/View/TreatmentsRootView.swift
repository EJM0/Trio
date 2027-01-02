import Charts
import CoreData
import LoopKitUI
import SwiftUI
import Swinject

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

        @State private var landscapeWasAllowed = false

        let resolver: Resolver
        /// Set by the `.treatmentWithScanner` route (the Siri shortcut). Which tab opens is
        /// decided here, not by the caller, because it depends on the feature settings.
        var opensMealManagerOnAppear: Bool = false

        @State var state = StateModel()

        @State private var autofocus: Bool = true
        @State private var calculatorDetent = PresentationDetent.large
        @State private var pushed: Bool = false
        @State private var debounce: DispatchWorkItem?
        @State private var showFatProteinOrderBanner = false

        // Meal search state lives on MealManager.StateModel, which this screen shares with the
        // Meal Manager sheet -- it used to be duplicated here as a second, independent copy.
        @FocusState private var isSearchFocused: Bool

        /// Parts that held a value since the sheet opened. A removed one that came back stays,
        /// so its row does not vanish while the user clears it to type another amount.
        @State private var revealedItems: Set<TreatmentLayoutItem> = []

        /// Check whether the on-screen keyboard is currently up.
        @State private var isKeyboardVisible = false

        /// Que scroll target
        @State private var pendingScrollTarget: TreatmentLayoutRow.ID?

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

        @ViewBuilder private func scannedNutrientDeltaText(value: Decimal) -> some View {
            Text("+ \(Double(truncating: value as NSNumber), specifier: "%.1f")g")
                .font(.caption)
                .foregroundStyle(Color.blue)
                .monospacedDigit()
                .lineLimit(1)
        }

        /// Handles macro input (carb, fat, protein) in a debounced fashion.
        func handleDebouncedInput() {
            debounce?.cancel()
            debounce = DispatchWorkItem { [self] in
                Task {
                    await state.updateForecasts()
                    state.insulinCalculated = await state.calculateInsulin()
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

        /// "Remind Me to Eat" row: a checkbox that reveals preset buttons (the values configured
        /// in settings) on the left and a minutes wheel for fine control on the right.
        /// The checkbox starts unchecked every time the calculator opens.
        private var mealTimeReminderRow: some View {
            mealTimeReminderRows {
                HStack {
                    Text("Remind Me to Eat")
                    Spacer()
                    Toggle("", isOn: remindMeToEatBinding).toggleStyle(CheckboxToggleStyle())
                }
            }
        }

        /// The row with the checkbox, and below it the choice of minutes while the reminder is on
        @ViewBuilder private func mealTimeReminderRows(@ViewBuilder checkbox: () -> some View) -> some View {
            checkbox()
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

        @ViewBuilder private func noteTextField() -> some View {
            HStack {
                Image(systemName: "square.and.pencil")
                    .accessibilityHidden(true)
                // a SwiftUI field, not TextFieldWithToolBarString, so the note joins the focus navigation
                TextField(String(localized: "Note..."), text: $state.note)
                    .focused($focusedField, equals: .note)
                    .multilineTextAlignment(.trailing)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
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

        /// The part a field belongs to; Fat and Protein share one
        private func layoutItem(containing field: FocusedField) -> TreatmentLayoutItem {
            switch field {
            case .carbs: return .carbs
            case .fat,
                 .protein: return .fatAndProtein
            case .note: return .note
            case .bolus: return .bolus
            }
        }

        /// The row to scroll to for a field; a combined row holds two parts
        private func rowID(containing field: FocusedField) -> TreatmentLayoutRow.ID? {
            let item = layoutItem(containing: field)
            return TreatmentLayoutSection.sections(from: visibleItems)
                .flatMap { state.treatmentLayout.rows(from: $0.items) }
                .first { $0.items.contains(item) }?
                .id
        }

        /// Scrolls the currently focused input row so it stays visible above the on-screen keyboard.
        private func scrollFocusedFieldIntoView(_ field: FocusedField?, proxy: ScrollViewProxy) {
            guard let field else {
                // drop any queued target so it can't be acted on later by an unrelated keyboard appearance.
                pendingScrollTarget = nil
                return
            }

            guard let targetID = rowID(containing: field) else { return }

            if isKeyboardVisible {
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
            isKeyboardVisible = true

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
                    .font(.footnote)
                    .onChange(of: state.useFattyMealCorrectionFactor) {
                        Task {
                            state.insulinCalculated = await state.calculateInsulin()
                            if state.useFattyMealCorrectionFactor {
                                state.useSuperBolus = false
                            }
                        }
                    }
                }
                if state.sweetMeals {
                    Toggle(isOn: $state.useSuperBolus) {
                        Text("Super Bolus")
                    }
                    .toggleStyle(RadioButtonToggleStyle())
                    .font(.footnote)
                    .onChange(of: state.useSuperBolus) {
                        Task {
                            state.insulinCalculated = await state.calculateInsulin()
                            if state.useSuperBolus {
                                state.useFattyMealCorrectionFactor = false
                            }
                        }
                    }
                }
            }
        }

        private var recommendationRow: some View {
            HStack {
                HStack {
                    Text("Recommendation")
                    Button(action: {
                        state.showInfo.toggle()
                    }, label: {
                        Image(systemName: "info.circle")
                    })
                        .foregroundStyle(.blue)
                        .buttonStyle(PlainButtonStyle())
                        .accessibilityLabel(Text("About the recommendation"))
                }
                Spacer()
                Button {
                    state.amount = state.insulinCalculated
                } label: {
                    HStack {
                        Text(state.insulinCalculated.formatted(.insulin))

                        Text(
                            String(
                                localized:
                                " U",
                                comment: "Unit in number of units delivered (keep the space character!)"
                            )
                        ).foregroundColor(.secondary)
                    }
                }
                .disabled(state.insulinCalculated == 0 || state.amount == state.insulinCalculated)
                .buttonStyle(.bordered).padding(.trailing, -10)
                .accessibilityLabel(Text(
                    "Use recommended bolus, "
                        + state.insulinCalculated.formatted(.insulin)
                        + " " + String(localized: "units", comment: "Insulin units, spoken")
                ))
                .accessibilityHint(Text("Copies the recommended amount into the bolus field"))
            }
        }

        private var bolusRow: some View {
            HStack {
                Text("Bolus")
                Spacer()
                TextFieldWithToolBar(
                    text: $state.amount,
                    placeholder: "0",
                    textColor: colorScheme == .dark ? .white : .blue,
                    maxLength: 5,
                    numberFormatter: formatter,
                    showArrows: true,
                    previousTextField: { focusedField = previousField(from: .bolus) },
                    nextTextField: { focusedField = nextField(from: .bolus) },
                    unitsText: String(localized: "U", comment: "Units for bolus amount")
                )
                .focused($focusedField, equals: .bolus)
            }
        }

        private var externalInsulinRow: some View {
            HStack {
                Text("External Insulin")
                Spacer()
                Toggle("", isOn: $state.externalInsulin).toggleStyle(CheckboxToggleStyle())
            }
        }

        // MARK: - Combined rows

        @ViewBuilder private func rows(for row: TreatmentLayoutRow) -> some View {
            switch row.pair {
            case nil: rows(for: row.items[0])
            case .mealTimeReminderAndExternalInsulin: mealTimeReminderRows { combinedCheckboxes(row.items) }
            case .timeAndNote: combinedRow(row.items)
            }
        }

        /// Side by side, or stacked at the accessibility text sizes. `AnyLayout` keeps a field that is being edited.
        private func combinedRow(_ items: [TreatmentLayoutItem]) -> some View {
            let isStacked = dynamicTypeSize.isAccessibilitySize
            let layout = isStacked
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10))
                : AnyLayout(HStackLayout(spacing: 10))
            return layout {
                combinedPart(items[0])
                Divider().frame(height: isStacked ? nil : 28)
                combinedPart(items[1])
            }
        }

        @ViewBuilder private func combinedPart(_ item: TreatmentLayoutItem) -> some View {
            switch item {
            case .time:
                // only as wide as it needs to be, so the note gets the rest
                timeRow.fixedSize(horizontal: true, vertical: false)
            default:
                rows(for: item)
            }
        }

        private func combinedCheckboxes(_ items: [TreatmentLayoutItem]) -> some View {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) {
                    combinedCheckbox(items[0])
                    Spacer(minLength: 0)
                    Divider().frame(height: 22)
                    Spacer(minLength: 0)
                    combinedCheckbox(items[1])
                }
                VStack(alignment: .leading, spacing: 12) {
                    combinedCheckbox(items[0])
                    combinedCheckbox(items[1])
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .font(.subheadline)
        }

        private func combinedCheckbox(_ item: TreatmentLayoutItem) -> some View {
            let isReminder = item == .mealTimeReminder
            return Toggle(isOn: isReminder ? remindMeToEatBinding : $state.externalInsulin) {
                isReminder ? Text("Remind Me to Eat") : Text("External Insulin")
            }
            .toggleStyle(CheckboxToggleStyle())
        }

        // MARK: - Single rows

        @ViewBuilder private func rows(for item: TreatmentLayoutItem) -> some View {
            switch item {
            case .chart:
                ForecastChart(state: state)
                    // fixed insets: iOS 26 grew the default row insets, which doubled the space around the chart
                    .listRowInsets(EdgeInsets(top: 10, leading: 16, bottom: 10, trailing: 16))
            case .carbs: carbsTextField()
            case .fatAndProtein: fatAndProteinRows
            case .time: timeRow
            case .note: noteTextField()
            case .bolusModifiers: bolusModifiersRow
            case .recommendation: recommendationRow
            case .bolus: bolusRow
            case .mealTimeReminder: mealTimeReminderRow
            case .externalInsulin: externalInsulinRow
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

        private var isCustomTime: Bool { abs(state.date.timeIntervalSince(state.defaultDate)) > 1 }

        private var timeRow: some View {
            HStack {
                // Semi-hacky workaround to make sure the List renders the horizontal divider properly between the `Time` and `Note` rows within the Section
                HStack {
                    Text("")
                    if pushed || isCustomTime {
                        Button {
                            state.date = state.defaultDate
                            pushed = false
                        } label: {
                            Image(systemName: "arrow.uturn.backward.circle.fill")
                        }
                        .tint(.blue)
                        .buttonStyle(.borderless)
                        .padding(.leading, -7)
                        .accessibilityLabel(Text("Reset time to now"))
                    } else {
                        Image(systemName: "clock").padding(.leading, -7)
                    }
                }

                Spacer()
                if !pushed, !isCustomTime {
                    Button {
                        pushed = true
                    } label: { Text("Now") }.buttonStyle(.borderless).foregroundColor(.secondary)
                        .padding(.trailing, 5)
                } else {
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
            }
            // On the row, not on the picker: the reset removes the picker in the same change.
            .onChange(of: state.date) { _, _ in
                // Trigger simulation when date changes to update forecasts for backdated carbs
                Task {
                    // `updateForecasts()` does update the `simulatedDetermination` of type `Determination?` var on the main thread, so I can use this to pass its cob value into the bolus calc manager
                    await state.updateForecasts()
                    state.insulinCalculated = await state.calculateInsulin()
                }
            }
        }

        var body: some View {
            ZStack(alignment: .center) {
                VStack {
                    ScrollViewReader { proxy in
                        List {
                            let sections = TreatmentLayoutSection.sections(from: visibleItems)
                            ForEach(sections) { section in
                                if section.id == sections.first?.id {
                                    Section {
                                        ForEach(state.treatmentLayout.rows(from: section.items)) { row in
                                            rows(for: row)
                                        }
                                    } header: {
                                        // No card of its own: the field is already a box. A header rather than a row,
                                        // because rows are clipped to their section's rounded corners, which cut into
                                        // the search bar's and the scan button's ends.
                                        if showsFoodSearch {
                                            foodSearch
                                                .textCase(nil)
                                                .font(.body)
                                                .foregroundStyle(.primary)
                                                .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 10, trailing: 0))
                                        }
                                    }.listRowBackground(Color.chart)
                                } else {
                                    Section {
                                        ForEach(state.treatmentLayout.rows(from: section.items)) { row in
                                            rows(for: row)
                                        }
                                    }.listRowBackground(Color.chart)
                                }
                            }

                            treatmentButton
                        }
                        .listSectionSpacing(sectionSpacing)
                        .contentMargins(.top, 8, for: .scrollContent)
                        .reportsSheetHeight()
                        // On the list, not on the rows: the list drops rows that are scrolled away, and with a custom
                        // layout that can be any of them. The recommendation and the low glucose warning must keep up.
                        .onChange(of: state.carbs) {
                            handleDebouncedInput()
                        }
                        .onChange(of: state.amount) {
                            Task { await state.updateForecasts() }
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
                            isKeyboardVisible = false
                            // Belt-and-suspenders alongside the staleness check in handleKeyboardWillShow:
                            // if the keyboard went away before a queued target was ever consumed, drop it.
                            pendingScrollTarget = nil
                        }
                    }
                }
                .blur(radius: state.isAwaitingDeterminationResult ? 5 : 0)

                if state.isAwaitingDeterminationResult {
                    CustomProgressView(text: progressText.displayName)
                }
            }
            // The list keeps its safe area: ignoring it put the first row under the navigation bar.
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
                        state.insulinCalculated = await state.calculateInsulin()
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
            .alert("Error while processing Treatment", isPresented: $state.showDeterminationFailureAlert) {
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

            // Forced: the Meal Manager sheet may have made this view inactive.
            Task { @MainActor in
                await state.updateForecasts(force: true)
                state.insulinCalculated = await state.calculateInsulin()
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
                    bolusInProgressView
                        .listRowBackground(Color.clear)
                        .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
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
                        .frame(height: 35)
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
        /// xmark.app cancel, gradient progress bar overlaid at the bottom.
        @ViewBuilder private var bolusInProgressView: some View {
            let watchBolus = state.watchBolus
            let progress = watchBolus?.fraction ?? state.bolusProgress ?? 0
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

            ZStack {
                // background card
                RoundedRectangle(cornerRadius: 15)
                    .fill(
                        colorScheme == .dark
                            ? Color(red: 0.03921568627, green: 0.133333333, blue: 0.2156862745)
                            : Color.insulin.opacity(0.2)
                    )
                    .frame(height: 56)
                    .shadow(
                        color: colorScheme == .dark
                            ? Color(red: 0.02745098039, green: 0.1098039216, blue: 0.1411764706)
                            : Color.black.opacity(0.33),
                        radius: 3
                    )

                // bolus content
                HStack {
                    Image(systemName: watchBolus != nil ? "applewatch" : "cross.vial.fill")
                        .font(.system(size: 25))

                    Spacer()

                    VStack {
                        Text(bolusLabel)
                            .font(.subheadline)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Text(bolusString)
                            .font(.caption)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(.leading, 5)

                    Spacer()

                    if watchBolus != nil, state.isStoppingWatchBolus {
                        ProgressView()
                    } else if isBolusing {
                        Button { state.cancelBolus() } label: {
                            Image(systemName: "xmark.app")
                                .font(.system(size: 25))
                        }.tint(Color.tabBar)
                            .buttonStyle(.borderless)
                            .accessibilityLabel("Cancel bolus")
                    } else if state.bolusStatus == .initiating {
                        ProgressView()
                    }
                }
                .padding(.horizontal, 10)
                .padding(.trailing, 8)
            }
            .padding(.horizontal, 10)
            .overlay(alignment: .bottom) {
                BolusProgressBar(progress: progress)
                    .padding(.horizontal, 18)
                    .padding(.bottom, 1)
            }
            .clipShape(RoundedRectangle(cornerRadius: 15))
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
            let bolusString = state.externalInsulin ? String(localized: "External Insulin") : String(localized: "Enact Bolus")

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
            pumpBolusLimitExceeded || externalBolusLimitExceeded || carbLimitExceeded || fatLimitExceeded || proteinLimitExceeded
        }

        private var bolusInProgressForEntry: Bool {
            // .initiating covers pumps that take a few seconds before reporting progress
            (state.bolusProgress != nil || state.bolusStatus == .initiating || state.watchBolus != nil) &&
                state.amount > 0 && !state.externalInsulin
        }

        private var disableTaskButton: Bool {
            bolusInProgressForEntry || state.addButtonPressed || limitExceeded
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

/// The whole row is one VoiceOver element; while editing, the text field itself is.
private struct EntryFieldAccessibility: ViewModifier {
    var name: String
    var amount: Decimal
    var scanned: Decimal = 0
    var isEditing: Bool
    /// How far the row's card or the divider is from the content, so the element fills its part of the row.
    var leading: CGFloat
    var trailing: CGFloat
    var edit: () -> Void

    private var value: String {
        var parts = ["\(amount.formatted()) \(UnitSpelling.spoken("g"))"]
        if scanned > 0 { parts.append("+ \(scanned.formatted()) \(UnitSpelling.spoken("g"))") }
        parts.append(String(localized: "text field", comment: "Accessibility: spoken after the amount"))
        return parts.joined(separator: ", ")
    }

    func body(content: Content) -> some View {
        content
            .padding(EdgeInsets(top: 14, leading: leading, bottom: 14, trailing: trailing))
            .contentShape(Rectangle())
            .accessibilityElement(children: isEditing ? .contain : .ignore)
            .accessibilityLabel(Text(verbatim: isEditing ? "" : name))
            .accessibilityValue(Text(verbatim: isEditing ? "" : value))
            .accessibilityHint(Text(verbatim: isEditing ? "" : String(localized: "Double-tap to edit.")))
            .accessibilityAction { edit() }
            .padding(EdgeInsets(top: -14, leading: -leading, bottom: -14, trailing: -trailing))
    }
}
