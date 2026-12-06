import DanaKit
import LoopKitUI
import MedtrumKit
import OmnipodKit
import SwiftUI

/// The reservoir as Loop's status bar draws it, with each pump kit's own images, filled from the bottom.
/// Loop's rules per pump, but a pod stays full above 50 U, then drops to half as in Loop (`ReservoirLevel`, 50 U at
/// the halfway mark), so its units stay clear of the fill; Medtrum and Dana fill against
/// their capacity and always show the units, a tube pump shows them from a quarter full down. Unlike Loop the pod always
/// shows its units: this OmnipodKit estimates them above 50 U.
struct ReservoirGraphic: View {
    enum Kind: Equatable {
        case pod
        case medtrum(capacity: Double)
        case dana
        case tube(capacity: Double)
    }

    /// nil without a reading; Omnipod's "above 50 U" value (0xDEADBEEF) reads as full
    let units: Decimal?
    let kind: Kind
    let tint: Color

    private var isAboveReading: Bool { units == 0xDEAD_BEEF }

    private var value: Double? { units.map { Double(truncating: $0 as NSNumber) } }

    private var capacity: Double {
        switch kind {
        case .pod: 100
        case let .medtrum(capacity): capacity
        case .dana: 300
        case let .tube(capacity): max(capacity, 1)
        }
    }

    private var fill: Double {
        if isAboveReading { return 1 }
        if kind == .pod, (value ?? 0) > 50 { return 1 }
        return min(1, max(0, (value ?? 0) / capacity))
    }

    private var label: String? {
        guard let units else { return nil }
        if isAboveReading { return "50+" + String(localized: "U", comment: "Insulin unit") }
        if case .tube = kind, fill > 0.25 { return nil }
        return (Formatter.integerFormatter.string(from: units as NSNumber) ?? "0")
            + String(localized: "U", comment: "Insulin unit")
    }

    private var images: (outline: String, mask: String, bundle: Bundle) {
        switch kind {
        // as Loop's pod HUD: OmnipodKit's own pod, always
        case .pod: ("pod_reservoir", "pod_reservoir_mask", Bundle(for: OmniPumpManager.self))
        case let .medtrum(capacity):
            capacity >= 300
                ? ("reservoir_300u", "reservoir_300u_mask", Bundle(for: MedtrumReservoirView.self))
                : ("reservoir_200u", "reservoir_200u_mask", Bundle(for: MedtrumReservoirView.self))
        case .dana: ("reservoir", "reservoir_mask", Bundle(for: DanaKitReservoirView.self))
        case .tube: ("generic-reservoir", "generic-reservoir-mask", Bundle(for: ReservoirVolumeHUDView.self))
        }
    }

    var body: some View {
        let images = images
        ZStack(alignment: .top) {
            LevelGraphic(outline: images.outline, mask: images.mask, bundle: images.bundle, fill: fill, tint: tint)
            if let label {
                // one colour, never split along the fill's edge: white once the fill reaches the digits, as it reads on
                // the fill and on the empty part alike, else the tint
                labelText(label).foregroundStyle(fillReachesLabel ? .white : tint)
            }
        }
        .frame(width: Self.size.width, height: Self.size.height)
    }

    static let size = CGSize(width: 34, height: 47)
    private static let labelSize: CGFloat = 12
    private static let labelTop: CGFloat = 12

    /// Whether the fill's edge is above the digits' baseline, so a part of them is on the fill.
    private var fillReachesLabel: Bool {
        let images = images
        let mask = LevelGraphic.maskRect(in: Self.size, outline: images.outline, mask: images.mask, bundle: images.bundle)
        let baseline = Self.labelTop + UIFont.systemFont(ofSize: Self.labelSize, weight: .heavy).ascender
        return mask.maxY - mask.height * fill < baseline
    }

    /// In the upper part, as in Loop's HUD.
    private func labelText(_ label: String) -> some View {
        Text(label)
            .font(.system(size: Self.labelSize, weight: .heavy, design: .rounded))
            .lineLimit(1)
            .minimumScaleFactor(0.5)
            .padding(.horizontal, 3)
            .padding(.top, Self.labelTop)
            .frame(width: Self.size.width, height: Self.size.height, alignment: .top)
    }
}

/// Loop's level graphic (`LevelHUDView`): an outline filled from the bottom through its mask. The mask sits as in the
/// kits' HUDs, at the outline's scale, centred on it and on its bottom edge: Dana's leaves out the cap, so fitting it
/// to the frame on its own would fill that too. The fill rises through the mask's height, as `LevelMaskView`'s does.
struct LevelGraphic: View {
    let outline: String
    let mask: String
    let bundle: Bundle
    let fill: Double
    let tint: Color

    var body: some View {
        GeometryReader { geo in
            let rect = Self.maskRect(in: geo.size, outline: outline, mask: mask, bundle: bundle)
            ZStack(alignment: .topLeading) {
                Rectangle()
                    .fill(tint)
                    .frame(width: rect.width, height: rect.height * min(1, max(0, fill)))
                    .frame(width: rect.width, height: rect.height, alignment: .bottom)
                    .mask(Image(mask, bundle: bundle).resizable())
                    .offset(x: rect.minX, y: rect.minY)
                Image(outline, bundle: bundle)
                    .renderingMode(.template)
                    .resizable()
                    .scaledToFit()
                    .foregroundStyle(tint)
                    .frame(width: geo.size.width, height: geo.size.height)
            }
        }
        .animation(.easeInOut(duration: 1.25), value: fill)
    }

    /// The mask's frame in `size`, where the outline is fitted.
    static func maskRect(in size: CGSize, outline: String, mask: String, bundle: Bundle) -> CGRect {
        // in pixels, so the two images compare at one scale whatever each one's was taken as
        func pixels(_ name: String) -> CGSize? {
            UIImage(named: name, in: bundle, compatibleWith: nil).map {
                CGSize(width: $0.size.width * $0.scale, height: $0.size.height * $0.scale)
            }
        }
        let outlineSize = pixels(outline) ?? size
        let maskSize = pixels(mask) ?? outlineSize
        guard outlineSize.width > 0, outlineSize.height > 0 else { return CGRect(origin: .zero, size: size) }
        let scale = min(size.width / outlineSize.width, size.height / outlineSize.height)
        let width = maskSize.width * scale
        let height = maskSize.height * scale
        let outlineBottom = (size.height + outlineSize.height * scale) / 2
        return CGRect(x: (size.width - width) / 2, y: outlineBottom - height, width: width, height: height)
    }
}

/// Loop's pod-life bar (`DeviceStatusHUDView`'s progress view): only in the pod's last day, yellow, and full and red
/// once it has expired and runs on in its grace period. Pods and Medtrum patches both last 72 hours, as `Pod.nominalPodLife`.
struct LifecycleBar: View {
    let expiresAt: Date
    let now: Date

    private static let nominalLife: TimeInterval = 72 * 60 * 60

    static func shows(expiresAt: Date, now: Date) -> Bool { expiresAt.timeIntervalSince(now) <= 24 * 60 * 60 }

    var body: some View {
        let remaining = expiresAt.timeIntervalSince(now)
        let progress = remaining <= 0 ? 1 : min(1, max(0, 1 - remaining / Self.nominalLife))
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.gray.opacity(0.35))
                Capsule()
                    .fill(remaining <= 0 ? Color.loopRed : Color.loopYellow)
                    .frame(width: geo.size.width * progress)
            }
        }
        .frame(height: 4)
    }
}

/// The pump's battery on its side under the reservoir: Loop's battery (`BatteryLevelHUDView`), filled from the left,
/// as tall as the room there allows.
struct BatteryBar: View {
    /// 0…1
    let level: Double
    let tint: Color

    static let height: CGFloat = 15
    /// LoopKitUI's battery is 26 × 44 pt upright, the battery itself 16 of the 26 with the rest an empty margin either
    /// side, which here is the gap to the reservoir above and the pill's edge below
    static let margin = height * 5 / 26
    private static let length = height * 44 / 26

    var body: some View {
        LevelGraphic(
            outline: "battery",
            mask: "battery_mask",
            bundle: Bundle(for: ReservoirVolumeHUDView.self),
            fill: level,
            tint: tint
        )
        .frame(width: Self.height, height: Self.length)
        // the terminal to the right, so it fills from the left
        .rotationEffect(.degrees(90))
        .frame(width: Self.length, height: Self.height)
    }
}
