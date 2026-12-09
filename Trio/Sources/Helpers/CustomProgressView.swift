import SwiftUI

struct CustomProgressView: View {
    @State var animate = false

    let text: String

    @Environment(\.colorScheme) var colorScheme

    var body: some View {
        ZStack {
            Text(text)
                .font(.system(.body, design: .rounded))
                .bold()
                .offset(x: 0, y: -25)

            // track and gradient both filled at the same height: stroked, the track came out twice the gradient's height
            Capsule()
                .fill(Color(.systemGray5))
                .frame(width: 250, height: 4)

            Capsule()
                .fill(LinearGradient(colors: TrioTheme.shared.palette.brandGradient, startPoint: .leading, endPoint: .trailing))
                .frame(width: 250, height: 4)
                .mask(
                    Capsule()
                        .frame(width: 80, height: 4)
                        .offset(x: self.animate ? 180 : -180, y: 0)
                        .animation(
                            Animation.linear(duration: 1)
                                .repeatForever(autoreverses: false), value: animate
                        )
                )
        }
        .onAppear {
            self.animate.toggle()
        }
    }
}

enum ProgressText: CaseIterable {
    case updatingIOB
    case updatingCOB
    case updatingHistory
    case updatingTreatments
    case updatingIOBandCOB

    var displayName: String {
        switch self {
        case .updatingIOB:
            return String(localized: "Updating IOB ...", comment: "Status message for updating IOB")
        case .updatingCOB:

            return String(localized: "Updating COB ...", comment: "Status message for updating COB")
        case .updatingHistory:
            return String(localized: "Updating History ...", comment: "Status message for updating history")
        case .updatingTreatments:
            return String(localized: "Updating Treatments ...", comment: "Status message for updating treatments")
        case .updatingIOBandCOB:
            return String(localized: "Updating IOB and COB ...", comment: "Status message for updating both IOB and COB")
        }
    }
}
