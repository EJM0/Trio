import SwiftUI

struct BolusProgressBar: View {
    let progress: Decimal

    var body: some View {
        GeometryReader { geo in
            RoundedRectangle(cornerRadius: 15)
                .frame(height: 6)
                .foregroundColor(.clear)
                .background(
                    Color.tabBar
                        .mask(alignment: .leading) {
                            RoundedRectangle(cornerRadius: 15)
                                .frame(width: geo.size.width * CGFloat(progress))
                                .animation(.easeInOut(duration: 0.25), value: progress)
                        }
                )
        }
        .frame(height: 6)
    }
}

/// Progress drawn as a shade instead of a bar: the glass unit fills from its leading edge
/// as the value advances - the delivered part of a bolus, the remaining part of an
/// adjustment. The fill fades toward its moving edge so it reads as a wash over the glass
/// rather than a second, thicker bar.
///
/// Sized by its container, so it goes under the panel's content and gets clipped by the
/// caller: the whole panel shape for a single shade, the shared container when two of them
/// split a panel.
///
/// Low vision: the value is read where the shade ends, and the fade makes that its faintest
/// part, so a line marks the moving edge. With Reduce Transparency or Increase Contrast
/// (the switch `GlassPanelBackground` uses for its opaque panel) the wash becomes a flat,
/// stronger fill. Increase Contrast also turns the line into a solid one in the label color,
/// the most contrast the panel allows; Reduce Transparency alone keeps the soft line. In
/// light mode the line is darkened, since LoopGreen or insulin blue alone are too light on a
/// light panel. The shade is decoration for VoiceOver: each panel speaks its own amounts.
struct PanelProgressShade: View {
    let progress: Double
    let tint: Color

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(progress: Double, tint: Color) {
        self.progress = progress
        self.tint = tint
    }

    init(progress: Decimal, tint: Color) {
        self.init(progress: Double(progress), tint: tint)
    }

    /// Opaque panel, so no wash to see through: a flat fill.
    private var prefersSolidFill: Bool {
        reduceTransparency || colorSchemeContrast == .increased
    }

    /// Only Increase Contrast asks for more contrast: a solid, label-colored edge.
    private var prefersContrastEdge: Bool {
        colorSchemeContrast == .increased
    }

    private var edgeWidth: CGFloat {
        prefersContrastEdge ? 3 : 2
    }

    var body: some View {
        GeometryReader { geo in
            let fraction = min(max(progress, 0), 1)
            let width = geo.size.width * fraction
            ZStack(alignment: .leading) {
                fill
                    .frame(width: width)
                // nothing to mark when the shade is empty or fills the whole panel
                if fraction > 0, fraction < 1 {
                    edge
                        .frame(width: edgeWidth)
                        .offset(x: max(width - edgeWidth, 0))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.25), value: progress)
        .accessibilityHidden(true)
    }

    @ViewBuilder private var fill: some View {
        if prefersSolidFill {
            tint.opacity(0.45)
        } else {
            LinearGradient(
                colors: [tint.opacity(0.34), tint.opacity(0.12)],
                startPoint: .leading,
                endPoint: .trailing
            )
        }
    }

    @ViewBuilder private var edge: some View {
        if prefersContrastEdge {
            Color.primary
        } else if colorScheme == .light {
            // darkened ~30 %: LoopGreen or insulin blue alone are too light on a light panel
            tint.overlay(Color.black.opacity(0.3))
                .opacity(Self.softEdgeOpacity)
        } else {
            tint
                .opacity(Self.softEdgeOpacity)
        }
    }

    /// The default edge is softened so it marks the end without cutting through the panel's
    /// text: a hint, about 1.5:1 (purple, insulin) to 1.8:1 (LoopGreen) against the panel.
    /// Increase Contrast keeps a solid edge, for those who need it.
    private static let softEdgeOpacity = 0.3
}
