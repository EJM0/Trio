import SwiftUI

extension Main {
    struct LoadingView: View {
        @Binding var showError: Bool
        let retry: () -> Void

        private let versionNumber = Bundle.main.releaseVersionNumber ?? String(localized: "Unknown")

        var body: some View {
            ZStack {
                LinearGradient(
                    gradient: Gradient(colors: [Color.bgDarkBlue, Color.bgDarkerDarkBlue]),
                    startPoint: .top,
                    endPoint: .bottom
                )
                .ignoresSafeArea()

                VStack {
                    Spacer().frame(maxHeight: 92)

                    AnimatedTrioLogo()
                        .frame(width: 92, height: 92)
                        .shadow(color: Color.white.opacity(0.1), radius: 5, x: 0, y: 0)

                    Text("Trio v\(versionNumber)")
                        .fontWeight(.heavy)
                        .foregroundStyle(Color(red: 148 / 255, green: 102 / 255, blue: 234 / 255))
                        .padding(.vertical)

                    if showError {
                        Spacer().frame(maxHeight: 60)

                        VStack(alignment: .leading, spacing: 12) {
                            Text("Oops, there was an issue!").font(.title3).bold()

                            Text("Something went wrong while loading your data. Please try again in a few moments.")
                                .foregroundStyle(.white)
                        }
                        .padding(.horizontal, 24)
                        .foregroundStyle(.white)

                        Spacer()

                        RetryButton(action: retry).padding(.bottom, 60)
                    } else {
                        Spacer().frame(maxHeight: 100)

                        CustomProgressView(text: String(localized: "Getting everything ready for you...")).foregroundStyle(.white)

                        Spacer()
                    }
                }
            }
        }
    }

    struct RetryButton: View {
        var action: () -> Void

        var body: some View {
            Button(action: action) {
                HStack(spacing: 8) {
                    Image(systemName: "arrow.clockwise")
                    Text("Retry")
                }
                .containerRelativeFrame(.horizontal) { width, _ in width - 60 }
                .frame(height: 50)
                .font(.title3).bold()
                .background(
                    Capsule()
                        .fill(Color.blue)
                )
                .foregroundColor(Color.white)
                .shadow(color: Color.black.opacity(0.1), radius: 5, x: 0, y: 2)
            }
        }
    }
}

struct LoadingView_Previews: PreviewProvider {
    static var previews: some View {
        Group {
            Main.LoadingView(showError: .constant(false), retry: {})
                .previewDisplayName("Loading")
            Main.LoadingView(showError: .constant(true), retry: {})
                .previewDisplayName("Error")
        }
    }
}

/// The Trio logo drawn from its three leaves. While loading, each leaf drifts out along its own axis
/// (from its tip in the middle of the logo through its centre) and back, one second each way.
struct AnimatedTrioLogo: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    // Logo units (the artwork is ~1210 wide): how far each leaf rests from the original logo, and how far it drifts.
    private static let gap: CGFloat = 30
    private static let drift: CGFloat = 14

    @State private var spread: CGFloat = Self.gap

    var body: some View {
        ZStack {
            ForEach(TrioLeaf.all.indices, id: \.self) { index in
                let leaf = TrioLeaf.all[index]
                TrioLeafShape(points: leaf.points, axis: leaf.axis, spread: spread)
                    .fill(LinearGradient(colors: leaf.colors, startPoint: leaf.start, endPoint: leaf.end))
            }
        }
        .aspectRatio(TrioLeafShape.bounds.width / TrioLeafShape.bounds.height, contentMode: .fit)
        .accessibilityHidden(true)
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(.easeInOut(duration: 1).repeatForever(autoreverses: true)) {
                spread = Self.gap + Self.drift
            }
        }
    }
}

private struct TrioLeafShape: Shape {
    /// Bounds of the three leaves in the logo artwork's coordinate space.
    static let bounds = CGRect(x: 21.7, y: 7.5, width: 1210.9, height: 1234.0)

    /// The start point, then (control 1, control 2, end) for each cubic curve.
    let points: [CGFloat]
    let axis: CGVector
    var spread: CGFloat

    var animatableData: CGFloat {
        get { spread }
        set { spread = newValue }
    }

    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: points[0], y: points[1]))
        for i in stride(from: 2, to: points.count, by: 6) {
            path.addCurve(
                to: CGPoint(x: points[i + 4], y: points[i + 5]),
                control1: CGPoint(x: points[i], y: points[i + 1]),
                control2: CGPoint(x: points[i + 2], y: points[i + 3])
            )
        }
        path.closeSubpath()
        let scale = rect.width / Self.bounds.width
        return path.applying(
            CGAffineTransform(
                translationX: axis.dx * spread - Self.bounds.minX,
                y: axis.dy * spread - Self.bounds.minY
            )
            .concatenating(CGAffineTransform(scaleX: scale, y: scale))
            .concatenating(CGAffineTransform(translationX: rect.minX, y: rect.minY))
        )
    }
}

private struct TrioLeaf {
    let points: [CGFloat]
    let axis: CGVector
    let colors: [Color]
    let start: UnitPoint
    let end: UnitPoint

    static let all = [
        TrioLeaf(
            points: magenta,
            axis: CGVector(dx: 0.806, dy: 0.593),
            colors: [
                Color(red: 98 / 255, green: 187 / 255, blue: 253 / 255),
                Color(red: 209 / 255, green: 43 / 255, blue: 247 / 255)
            ],
            start: UnitPoint(x: 0.954, y: 1.055),
            end: UnitPoint(x: 0.429, y: 0.962)
        ),
        TrioLeaf(
            points: cyan,
            axis: CGVector(dx: -0.915, dy: 0.404),
            colors: [
                Color(red: 36 / 255, green: 157 / 255, blue: 250 / 255),
                Color(red: 49 / 255, green: 241 / 255, blue: 252 / 255)
            ],
            start: UnitPoint(x: -0.042, y: 0.841),
            end: UnitPoint(x: 0.024, y: 0.254)
        ),
        TrioLeaf(
            points: blue,
            axis: CGVector(dx: 0.102, dy: -0.995),
            colors: [
                Color(red: 81 / 255, green: 179 / 255, blue: 250 / 255),
                Color(red: 107 / 255, green: 112 / 255, blue: 240 / 255)
            ],
            start: UnitPoint(x: 0.807, y: 0.687),
            end: UnitPoint(x: 0.225, y: 0.437)
        )
    ]

    static let magenta: [CGFloat] = [
        510.606, 690.954, 534.009, 709.851, 558.293, 726.102, 584.592, 739.294, 639.015, 766.594, 696.594, 781.187,
        757.487, 782.445, 795.273, 783.226, 832.716, 780.238, 869.752, 772.316, 945.002, 756.221, 1009.738, 721.172,
        1063.4, 665.835, 1085.047, 643.511, 1103.845, 619, 1120.567, 592.841, 1121.803, 590.908, 1123.08, 589.001,
        1125.059, 585.983, 1134.083, 596.674, 1143.21, 606.676, 1151.436, 617.37, 1197.041, 676.649, 1223.685, 743.641,
        1230.76, 818.042, 1237.389, 887.746, 1226.149, 954.706, 1195.782, 1017.97, 1145.405, 1122.919, 1064.313, 1192.589,
        952.815, 1226.012, 894.675, 1243.441, 835.369, 1245.919, 775.601, 1234.926, 727.664, 1226.11, 682.863, 1209.032,
        641.466, 1183.295, 583.681, 1147.371, 537.277, 1100.195, 506.053, 1039.643, 472.353, 974.29, 458.599, 904.53,
        466.923, 831.002, 471.893, 787.105, 484.593, 745.403, 503.318, 705.468, 504.474, 703.002, 505.355, 700.406,
        506.563, 697.968, 507.668, 695.737, 509.042, 693.639, 510.606, 690.954
    ]
    static let cyan: [CGFloat] = [
        718.296, 480.674, 702.196, 488.194, 685.896, 494.891, 670.45, 503.18, 599.746, 541.121, 545.078, 595.318,
        506.487, 665.822, 491.247, 693.663, 478.425, 722.45, 468.644, 752.62, 441.742, 835.606, 442.505, 918.272,
        472.528, 1000.245, 480.649, 1022.419, 490.987, 1043.783, 500.693, 1066.417, 491.195, 1068.228, 480.892, 1070.489,
        470.491, 1072.128, 397.699, 1083.597, 327.022, 1075.476, 259.318, 1046.586, 164.302, 1006.042, 95.551, 937.989,
        54.339, 843.303, 20.534, 765.635, 12.521, 684.591, 32.657, 602.229, 61.291, 485.103, 129.713, 398.069,
        237.491, 343.317, 287.405, 317.96, 340.696, 303.631, 397.067, 303.524, 450.277, 303.423, 501.618, 313.925,
        550.575, 334.684, 596.454, 354.139, 636.593, 382.403, 670.084, 419.275, 686.501, 437.349, 700.675, 457.462,
        715.83, 476.679, 716.845, 477.965, 717.568, 479.48, 718.296, 480.674
    ]
    static let blue: [CGFloat] = [
        397.332, 287.78, 399.665, 281.044, 401.851, 274.766, 404.016, 268.48, 421.084, 218.926, 446.959, 174.526,
        482.267, 135.765, 546.489, 65.262, 626.128, 23.757, 720.474, 10.973, 769.544, 4.324, 818.281, 7.326,
        866.283, 20.11, 954.479, 43.598, 1026.795, 91.177, 1080.788, 164.779, 1142.561, 248.986, 1166.511, 343.655,
        1153.108, 447.305, 1145.803, 503.803, 1127.228, 556.679, 1094.855, 603.675, 1044.918, 676.171, 978.053, 726.327,
        892.845, 750.805, 864.162, 759.045, 834.864, 763.899, 805.112, 766.063, 803.472, 766.182, 801.814, 766.057,
        799.485, 766.042, 800.605, 755.842, 801.94, 745.954, 802.741, 736.023, 808.401, 665.809, 796.907, 598.456,
        766.709, 534.841, 737.272, 472.825, 697.651, 418.16, 644.323, 374.194, 608.716, 344.838, 568.829, 323.3,
        524.89, 309.042, 484.753, 296.018, 443.616, 289.414, 401.534, 288.114, 400.518, 288.083, 399.505, 287.956,
        397.332, 287.78
    ]
}
