import CoreData
import SwiftUI

struct PumpView: View {
    let reservoir: Decimal?
    let name: String
    let expiresAtDate: Date?
    let activatedAtDate: Date?
    let timerDate: Date
    /// A warning or critical message from the pump, shown as its symbol on the reservoir.
    let pumpStatusHighlight: Highlight?
    let battery: [OpenAPS_Battery]
    @Environment(\.colorScheme) var colorScheme

    struct Highlight: Equatable {
        /// The pump's SF Symbol for the message.
        let symbol: String
        let message: String
        let isCritical: Bool
    }

    /// nil until the pump's type is known: nothing is drawn rather than a stand-in that then swaps.
    var reservoirKind: ReservoirGraphic.Kind?
    /// No pump is set up: the slot offers to add one.
    var noPump = false

    /// Loop's reservoir graphic, per pump as in Loop's status bar, with Loop's pod-life bar under it in the last day,
    /// or the pump's battery on its side, and, as Loop badges a device, the symbol of a message from the pump at its
    /// corner. The battery's percentage is in the pump's own screens.
    var body: some View {
        Group {
            if let reservoirKind {
                ReservoirGraphic(units: reservoir, kind: reservoirKind, tint: reservoirColor)
            } else if noPump {
                Image(systemName: "plus.circle.dashed")
                    .font(.system(size: 28))
                    .foregroundStyle(.secondary)
                    .frame(width: ReservoirGraphic.size.width, height: ReservoirGraphic.size.height)
            } else {
                Color.clear.frame(width: ReservoirGraphic.size.width, height: ReservoirGraphic.size.height)
            }
        }
        // the badge's place and a margin cut out of the graphic: it parts the badge from the reservoir's outline, and
        // the pill shows through it and through the badge's own cut-out, whatever the pill's surface
        .mask {
            ZStack {
                Rectangle().padding(-8)
                if pumpStatusHighlight != nil {
                    Circle()
                        .frame(width: Self.badgeSize + 4, height: Self.badgeSize + 4)
                        .position(Self.badgeCentre)
                        .blendMode(.destinationOut)
                }
            }
            .compositingGroup()
        }
        .overlay(alignment: .topTrailing) {
            if let pumpStatusHighlight {
                let color = pumpStatusHighlight.isCritical ? Color.loopRed : Color.orange
                Group {
                    if pumpStatusHighlight.symbol.hasSuffix(".circle.fill") {
                        Image(systemName: pumpStatusHighlight.symbol)
                            .font(.system(size: 15, weight: .bold))
                            .foregroundStyle(color)
                    } else {
                        // a bare glyph, as Omnipod's lost connection, is set on a circle like the kits' own symbols
                        Image(systemName: pumpStatusHighlight.symbol)
                            .font(.system(size: 8.5, weight: .heavy))
                            .foregroundStyle(.white)
                            .background(Circle().fill(color).frame(width: Self.badgeSize, height: Self.badgeSize))
                    }
                }
                .frame(width: Self.badgeSize, height: Self.badgeSize)
                .offset(x: Self.badgeOffset.width, y: Self.badgeOffset.height)
            }
        }
        .overlay(alignment: .bottom) {
            // overlays 3 pt under the graphic, so their coming and going never moves the row's other items
            switch bar {
            case let .life(expiresAt):
                LifecycleBar(expiresAt: expiresAt, now: timerDate)
                    .frame(width: 36)
                    .offset(y: 7)
            case let .battery(level):
                BatteryBar(level: level, tint: batteryColor)
                    .offset(y: BatteryBar.height - BatteryBar.margin + 3)
            case nil:
                EmptyView()
            }
        }
        .padding(.horizontal, 6)
        // the graphic and the bar under it centred together, not the graphic alone with the bar hanging below
        .offset(y: -(bar?.extent ?? 0) / 2)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(noPump ? Text("Add pump") : Text("Reservoir"))
        .accessibilityValue(Text(noPump ? "" : reservoirAccessibilityText))
    }

    private static let badgeSize: CGFloat = 15.5
    /// From the graphic's top right corner, so the badge sits on it
    private static let badgeOffset = CGSize(width: 8, height: -6)
    private static let badgeCentre = CGPoint(
        x: ReservoirGraphic.size.width - badgeSize / 2 + badgeOffset.width,
        y: badgeSize / 2 + badgeOffset.height
    )

    /// What hangs under the graphic. Patches report no battery and tube pumps no pod life, so the two never meet.
    private enum Bar {
        case life(expiresAt: Date)
        case battery(level: Double)

        /// How far it reaches below the graphic: its 3 pt gap and itself, the battery without its empty margin.
        var extent: CGFloat {
            switch self {
            case .life: 7
            case .battery: BatteryBar.height - 2 * BatteryBar.margin + 3
            }
        }
    }

    private var bar: Bar? {
        if let expiresAtDate, LifecycleBar.shows(expiresAt: expiresAtDate, now: timerDate) {
            return .life(expiresAt: expiresAtDate)
        }
        if let battery = battery.first, battery.display { return .battery(level: battery.percent / 100) }
        return nil
    }

    private var reservoirAccessibilityText: String {
        var parts = [reservoir == nil ? "--" : reservoirAccessibilityValue]
        if let expiresAtDate {
            parts.append(
                String(localized: "Pod expiration") + " "
                    + remainingTimeStringAccessible(time: expiresAtDate.timeIntervalSince(timerDate))
            )
        }
        if let battery = battery.first, battery.display {
            parts.append(String(localized: "Pump battery") + " " + batteryAccessibilityValue)
        }
        if let pumpStatusHighlight { parts.append(pumpStatusHighlight.message) }
        return parts.joined(separator: ", ")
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
