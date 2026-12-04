import CoreData
import SwiftUI

struct PumpView: View {
    let reservoir: Decimal?
    let name: String
    let expiresAtDate: Date?
    let activatedAtDate: Date?
    let timerDate: Date
    let pumpStatusHighlightMessage: String?
    let battery: [OpenAPS_Battery]
    @Environment(\.colorScheme) var colorScheme

    /// The Trio Bar shows the reservoir (with the pod-life bar) in its top row and the battery in its bottom row.
    enum Part {
        case reservoir
        case life
    }

    var part: Part = .reservoir
    var reservoirKind: ReservoirGraphic.Kind = .tube(capacity: 300)

    var body: some View {
        switch part {
        case .reservoir: reservoirStat
        case .life: life
        }
    }

    /// Loop's reservoir graphic, per pump as in Loop's status bar, with Loop's pod-life bar under it in the last day.
    private var reservoirStat: some View {
        ReservoirGraphic(units: reservoir, kind: reservoirKind, tint: reservoirColor)
            .overlay(alignment: .bottom) {
                // an overlay, so the bar's coming and going never moves the row
                if let expiresAtDate, LifecycleBar.shows(expiresAt: expiresAtDate, now: timerDate) {
                    LifecycleBar(expiresAt: expiresAtDate, now: timerDate)
                        .frame(width: 36)
                        .offset(y: 7)
                }
            }
            .padding(.horizontal, 6)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text("Reservoir"))
            .accessibilityValue(Text(reservoirAccessibilityText))
    }

    private var reservoirAccessibilityText: String {
        let amount = reservoir == nil ? "--" : reservoirAccessibilityValue
        guard let expiresAtDate else { return amount }
        return amount + ", " + String(localized: "Pod expiration") + " "
            + remainingTimeStringAccessible(time: expiresAtDate.timeIntervalSince(timerDate))
    }

    /// A message from the pump wins; otherwise Loop's battery where the pump reports one.
    @ViewBuilder private var life: some View {
        if let pumpStatusHighlightMessage {
            Text(pumpStatusHighlightMessage.replacingOccurrences(of: "\n", with: " "))
                .font(.footnote).fontWeight(.bold)
                .lineLimit(2)
                .minimumScaleFactor(0.8)
                .multilineTextAlignment(.trailing)
        } else if let battery = battery.first, battery.display {
            BatteryGraphic(level: battery.percent / 100, tint: batteryColor)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text("Pump battery"))
                .accessibilityValue(Text(batteryAccessibilityValue))
        }
    }

    /// Spoken remaining pod time, so VoiceOver doesn't read the compact "m" as "meters".
    private func remainingTimeStringAccessible(time: TimeInterval) -> String {
        guard time > 0 else {
            return String(localized: "Replace pod", comment: "View/Header when pod expired")
        }
        return Duration.seconds(time).formattedSpokenTimeSpan(.largestTwoUnits)
    }

    /// Reservoir amount plus a spoken severity word, so the color-coded low state is not lost.
    private var reservoirAccessibilityValue: String {
        guard let reservoir = reservoir else { return "" }
        let amount = reservoir == 0xDEAD_BEEF
            ? "50+ " + String(localized: "U", comment: "Insulin unit")
            : (Formatter.integerFormatter.string(from: reservoir as NSNumber) ?? "0")
            + " " + String(localized: "U", comment: "Insulin unit")
        switch reservoir {
        case ...10:
            return amount + ", " + String(localized: "low", comment: "Accessibility: reservoir severity")
        case ...30:
            return amount + ", " + String(localized: "getting low", comment: "Accessibility: reservoir severity")
        default:
            return amount
        }
    }

    /// Battery percentage plus a spoken severity word mirroring `batteryColor`.
    private var batteryAccessibilityValue: String {
        let value = ((battery.first?.percent ?? 100) / 100).formatted(.wholePercent)
        switch battery.first?.percent {
        case .some(...10):
            return value + ", " + String(localized: "low", comment: "Accessibility: battery severity")
        case .some(...20):
            return value + ", " + String(localized: "getting low", comment: "Accessibility: battery severity")
        default:
            return value
        }
    }

    private var batteryColor: Color {
        guard let battery = battery.first else {
            return .gray
        }

        switch battery.percent {
        case ...10:
            return Color.loopRed
        case ...20:
            return Color.orange
        default:
            return Color.loopGreen
        }
    }

    private var reservoirColor: Color {
        guard let reservoir = reservoir else {
            return .gray
        }

        switch reservoir {
        case ...10:
            return Color.loopRed
        case ...30:
            return Color.orange
        default:
            return Color.insulin
        }
    }
}
