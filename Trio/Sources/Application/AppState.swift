import Foundation
import Observation
import SwiftUI
import UIKit

@Observable class AppState {
    func trioBackgroundColor(for colorScheme: ColorScheme) -> LinearGradient {
        // themed: hue and darkness from Settings > Features > Color Theme
        let palette = TrioTheme.shared.palette
        return colorScheme == .dark
            ? LinearGradient(
                gradient: Gradient(colors: [palette.backgroundTop, palette.backgroundBottom]),
                startPoint: .top,
                endPoint: .bottom
            )
            : LinearGradient(
                gradient: Gradient(colors: [palette.lightBackground]),
                startPoint: .top,
                endPoint: .bottom
            )
    }
}
