import SwiftUI
import UIKit

enum Icon_: String, CaseIterable, Identifiable {
    case primary = "liqglass"
    case trioWhiteShadow
    case trioColorBG
    case trioWhite
    case trioBlack
    case trioCircledNoBackground
    case trio3D
    case wilford = "diabeetus"
    case catWithPod
    case catWithPodWhite = "catWithPodWhiteBG"
    var id: String { rawValue }

    /// Preview rendered from Resources/Icons/<name>.icon; namespaced so it can't clash with the icon itself.
    var image: Image { Image("app_icon_images/\(rawValue)") }
}

@MainActor final class Icons: ObservableObject {
    @Published private(set) var appIcon: Icon_

    init() {
        // An icon removed or renamed in a later build falls back to the primary one; so does a color theme's
        // icon, which is Trio's icon recolored.
        appIcon = UIApplication.shared.alternateIconName.flatMap(Icon_.init(rawValue:)) ?? .primary
    }

    func setAlternateAppIcon(icon: Icon_) {
        // Picking an icon by hand ends the color theme's icon.
        TrioTheme.shared.update { $0.matchesAppIcon = false }
        let name = icon == .primary ? nil : icon.rawValue
        guard name != UIApplication.shared.alternateIconName else {
            appIcon = icon
            return
        }
        Task {
            do {
                try await UIApplication.shared.setAlternateIconName(name)
                appIcon = icon
            } catch {
                warning(.ui, "Changing the app icon failed", error: error)
            }
        }
    }

    /// Shows the color theme's icon: Trio's icon recolored (`ThemeIcon`), or Trio's own for nil. iOS tells the
    /// user every time the icon changes, so this is called once the theme is chosen, not while it is dragged.
    func setThemeIcon(_ name: String?) {
        guard name != UIApplication.shared.alternateIconName,
              UIApplication.shared.supportsAlternateIcons else { return }
        Task {
            do {
                try await UIApplication.shared.setAlternateIconName(name)
                appIcon = .primary
            } catch {
                warning(.ui, "Changing the app icon to the color theme's failed", error: error)
            }
        }
    }
}
