import SwiftUI

/// What sets a value besides the person, shown before it.
enum SettingBadge: View {
    /// Auto-config can change it.
    case autoConfig
    case health

    var body: some View {
        switch self {
        case .autoConfig: capsule(Label("Auto", systemImage: "wand.and.stars"), .blue)
        case .health: capsule(Label("Health", systemImage: "heart.fill"), .pink)
        }
    }

    private func capsule(_ label: some View, _ color: Color) -> some View {
        label
            .font(.caption2.weight(.semibold))
            .foregroundStyle(color)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Capsule().fill(color.opacity(0.15)))
    }
}

/// The wheels of the Boost screens. Every range lies inside the one `Preferences` holds the stored value to, so a
/// picked value never changes on the next launch (`BoostSettingPickerTests`).
enum BoostPicker {
    static let maxIob = PickerSetting(value: 12, step: 0.1, min: 0.1, max: 12, type: .insulinUnit)
    static let confirmedCap = PickerSetting(value: 2.5, step: 0.05, min: 0, max: 7.5, type: .insulinUnit)
    static let committedCap = PickerSetting(value: 0.5, step: 0.05, min: 0, max: 5, type: .insulinUnit)
    static let hourlyCap = PickerSetting(value: 10, step: 0.1, min: 0, max: 10, type: .insulinUnit)
    static let bolusCap = PickerSetting(value: 2.5, step: 0.1, min: 0.1, max: 10, type: .insulinUnit)
    static let highTarget = PickerSetting(value: 99, step: 1, min: 70, max: 120, type: .glucose)

    static let preMealTarget = PickerSetting(value: 72, step: 1, min: 65, max: 90, type: .glucose)
    /// From 55: the learner opens the window no later than that, so a shorter one changes nothing.
    static let preMealLead = PickerSetting(value: 60, step: 5, min: 55, max: 90, type: .minute)
    static let primerCap = PickerSetting(value: 0, step: 0.05, min: 0, max: 2.5, type: .insulinUnit)

    static let preWorkoutTarget = PickerSetting(value: 140, step: 1, min: 100, max: 180, type: .glucose)
    static let preWorkoutLead = PickerSetting(value: 90, step: 5, min: 30, max: 180, type: .minute)
    static let preWorkoutMax = PickerSetting(value: 120, step: 5, min: 30, max: 210, type: .minute)
    static let recoveryHours = PickerSetting(value: 2, step: 0.5, min: 0.5, max: 8, type: .hour)
    static let recoveryTarget = PickerSetting(value: 144, step: 1, min: 90, max: 200, type: .glucose)
    static let recoveryScale = PickerSetting(value: 0.5, step: 0.05, min: 0, max: 1, type: .factor)
    static let recoveryMinDuration = PickerSetting(value: 10, step: 1, min: 1, max: 120, type: .minute)

    static let nightOffset = PickerSetting(value: 27, step: 1, min: 0, max: 90, type: .glucose)
    static let preSleepLead = PickerSetting(value: 60, step: 5, min: 0, max: 180, type: .minute)
    static let sleepConfirm = PickerSetting(value: 10, step: 1, min: 5, max: 30, type: .minute)
    static let wakeConfirm = PickerSetting(value: 5, step: 1, min: 2, max: 15, type: .minute)
    static let hrWindow = PickerSetting(value: 15, step: 1, min: 5, max: 60, type: .minute)
    static let lieInHours = PickerSetting(value: 2, step: 0.5, min: 0, max: 18, type: .hour)
    static let lieInSteps = PickerSetting(value: 250, step: 50, min: 0, max: 1000, type: .steps)

    static let steps5 = PickerSetting(value: 420, step: 10, min: 0, max: 5000, type: .steps)
    static let steps15 = PickerSetting(value: 800, step: 25, min: 0, max: 10000, type: .steps)
    static let steps30 = PickerSetting(value: 1200, step: 50, min: 0, max: 10000, type: .steps)
    static let steps60 = PickerSetting(value: 1800, step: 50, min: 0, max: 10000, type: .steps)
    static let inactiveSteps = PickerSetting(value: 500, step: 25, min: 0, max: 1000, type: .steps)
    static let maxHr = PickerSetting(value: 180, step: 1, min: 150, max: 220, type: .bpm)
    static let restingHr = PickerSetting(value: 60, step: 1, min: 30, max: 100, type: .bpm)

    static let insulinReqPct = PickerSetting(value: 50, step: 1, min: 30, max: 100, type: .percent)
    static let boostScale = PickerSetting(value: 1, step: 0.1, min: 0.1, max: 3, type: .multiplier)
    static let trancheFraction = PickerSetting(value: 0.5, step: 0.05, min: 0.3, max: 1, type: .factor)
    static let trancheThreshold = PickerSetting(value: 0.48, step: 0.01, min: 0.2, max: 0.8, type: .factor)

    static let activityPct = PickerSetting(value: 80, step: 5, min: 30, max: 150, type: .percent)
    static let strengthPct = PickerSetting(value: 100, step: 5, min: 30, max: 100, type: .percent)
    static let inactivityPct = PickerSetting(value: 130, step: 5, min: 100, max: 200, type: .percent)
    static let activityTarget = PickerSetting(value: 150, step: 1, min: 80, max: 200, type: .glucose)
    static let ownStateSteps = PickerSetting(value: 0, step: 25, min: 0, max: 2000, type: .steps)
    static let ownStateHr = PickerSetting(value: 0, step: 5, min: 0, max: 200, type: .bpm)
}

/// A number: tap it for the wheel, as on Trio's other settings screens.
struct BoostValueRow: View {
    let title: LocalizedStringResource
    let info: LocalizedStringResource
    @Binding var value: Decimal
    let setting: PickerSetting
    /// Read for glucose only.
    var units: GlucoseUnits = .mgdL
    var badge: SettingBadge?
    var searchable = true
    /// Runs when the person picks a value, never when auto-config or a reload writes one.
    var onUserEdit: (() -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            PickerSettingRow(
                label: String(localized: title),
                decimalValue: Binding(
                    // a value an older slider saved can carry floating-point noise
                    get: { value.rounded(toPlaces: 3) },
                    set: {
                        value = $0
                        onUserEdit?()
                    }
                ),
                setting: setting,
                units: units,
                badge: badge,
                topPadding: 0
            )
            BoostInfoText(info)
        }
        .boostSearchTarget(title, searchable)
    }
}

/// A value set elsewhere, for reading.
struct BoostFixedRow: View {
    let title: LocalizedStringResource
    let value: String
    var badge: SettingBadge?

    var body: some View {
        HStack {
            Text(title)
            Spacer()
            badge
            Text(value).foregroundStyle(.secondary).monospacedDigit()
        }
        .accessibilityElement(children: .combine)
        .boostSearchTarget(title, true)
    }
}

/// For the settings where the direction says more than the number. Saved when the finger lifts, so no loop doses on
/// a value that was only passed through.
struct BoostSliderRow: View {
    let title: LocalizedStringResource
    let info: LocalizedStringResource
    @Binding var value: Decimal
    let range: ClosedRange<Double>
    let defaultValue: Double
    /// What the two ends mean.
    let low: LocalizedStringResource
    let high: LocalizedStringResource
    var badge: SettingBadge?

    @State private var draft: Double?

    var body: some View {
        let shown = draft ?? value.nearestDouble
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title)
                Spacer()
                badge
                Text(shown.formatted(.number.precision(.fractionLength(2)))).monospacedDigit()
            }
            .accessibilityHidden(true)
            Slider(
                value: Binding(get: { shown }, set: { draft = $0 }),
                in: range,
                step: 0.05,
                label: { Text(title) },
                onEditingChanged: { editing in if !editing { save() } }
            )
            .accessibilityValue(shown.formatted(.number.precision(.fractionLength(2))))
            .accessibilityAdjustableAction { direction in
                let step = direction == .increment ? 0.05 : -0.05
                draft = min(max(shown + step, range.lowerBound), range.upperBound)
                save()
            }
            HStack {
                Text(low)
                Spacer()
                Text("Default \(defaultValue.formatted(.number.precision(.fractionLength(1))))")
                Spacer()
                Text(high)
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            BoostInfoText(info)
        }
        .boostSearchTarget(title, true)
    }

    private func save() {
        guard let draft else { return }
        value = Decimal(draft).rounded(toPlaces: 2)
        self.draft = nil
    }
}

struct BoostToggleRow: View {
    let title: LocalizedStringResource
    let info: LocalizedStringResource
    @Binding var isOn: Bool
    var badge: SettingBadge?
    var searchable = true

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Toggle(isOn: $isOn) {
                HStack {
                    Text(title)
                    Spacer()
                    badge
                }
            }
            BoostInfoText(info)
        }
        .boostSearchTarget(title, searchable)
    }
}

/// A choice between two behaviours, where a switch would leave open what off does.
struct BoostChoiceRow: View {
    let title: LocalizedStringResource
    let info: LocalizedStringResource
    @Binding var isOn: Bool
    let off: LocalizedStringResource
    let on: LocalizedStringResource

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Picker(selection: $isOn) {
                Text(off).tag(false)
                Text(on).tag(true)
            } label: { Text(title) }
                .pickerStyle(.menu)
            BoostInfoText(info)
        }
        .boostSearchTarget(title, true)
    }
}

/// The night window's two clock times on one row. Stored as hours of the day: 23.5 is 23:30.
struct BoostNightWindowRow: View {
    @Binding var start: Decimal
    @Binding var end: Decimal

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                DatePicker("Night start", selection: clock($start), displayedComponents: .hourAndMinute).labelsHidden()
                Text("–").accessibilityHidden(true)
                DatePicker("Night end", selection: clock($end), displayedComponents: .hourAndMinute).labelsHidden()
                Spacer()
            }
            BoostInfoText(BoostSettingInfo.nightWindow)
        }
        .boostSearchTarget("Night window", true)
    }

    private func clock(_ hours: Binding<Decimal>) -> Binding<Date> {
        Binding(
            get: {
                let minutes = BoostClock.minutes(hours.wrappedValue)
                return Calendar.current.date(bySettingHour: minutes / 60 % 24, minute: minutes % 60, second: 0, of: Date())
                    ?? Date()
            },
            set: {
                let parts = Calendar.current.dateComponents([.hour, .minute], from: $0)
                hours.wrappedValue = Decimal((parts.hour ?? 0) * 60 + (parts.minute ?? 0)) / 60
            }
        )
    }
}

enum BoostClock {
    static func minutes(_ hours: Decimal) -> Int { Int((hours.nearestDouble * 60).rounded()) }

    /// A minute of the day, also from the day before or after, as 07:05.
    static func text(_ minute: Int) -> String {
        let m = (minute % 1440 + 1440) % 1440
        return String(format: "%02d:%02d", m / 60, m % 60)
    }
}

/// A setting's description: two lines, tap for the rest.
struct BoostInfoText: View {
    let text: LocalizedStringResource
    @State private var expanded = false

    init(_ text: LocalizedStringResource) { self.text = text }

    var body: some View {
        Text(text)
            .font(.footnote)
            .foregroundStyle(.secondary)
            .lineLimit(expanded ? nil : 2)
            .fixedSize(horizontal: false, vertical: true)
            .contentShape(Rectangle())
            .onTapGesture { expanded.toggle() }
    }
}

extension View {
    /// Settings search scrolls to the row with this title and flashes it. Titles are unique on a page, since they are
    /// the rows' ids too; rows that repeat a title are not searchable.
    @ViewBuilder func boostSearchTarget(_ title: LocalizedStringResource, _ searchable: Bool) -> some View {
        if searchable { settingsSearchTarget(label: String(localized: title)) } else { self }
    }
}
