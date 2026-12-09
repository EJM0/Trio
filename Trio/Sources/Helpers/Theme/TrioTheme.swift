import Foundation
import Observation
import SwiftUI
import UIKit

/// The user's color theme: Trio's own colors (the logo's three leaves, the purple-to-cyan brand gradient, the
/// accent and the background) recolored from one base color. Every themed color keeps its hue distance to the
/// base color, scaled by `spread`, and its own saturation and brightness, so the default settings give Trio's
/// colors exactly.
///
/// Not themed, on purpose: colors that carry meaning (glucose ranges, insulin, carbs, basal), everything the
/// algorithm draws or decides (forecasts, determinations, IOB/COB, overrides, temp targets, Boost) and the
/// screens that edit algorithm settings. They keep Trio's colors whatever the theme.
@Observable final class TrioTheme {
    static let shared = TrioTheme()

    /// What the user set. Changed only through `update`, which saves it.
    private(set) var settings: ThemeSettings

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let cache = ThemePaletteCache()

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let saved = defaults.data(forKey: ThemeSettings.defaultsKey)
            .flatMap { try? JSONDecoder().decode(ThemeSettings.self, from: $0) }
        settings = saved?.clamped ?? ThemeSettings()
    }

    /// The colors for the current settings. Reading it in a view's body redraws the view when the theme changes.
    var palette: ThemePalette {
        cache.palette(for: settings)
    }

    func update(_ change: (inout ThemeSettings) -> Void) {
        var changed = settings
        change(&changed)
        changed = changed.clamped
        guard changed != settings else { return }
        settings = changed
        if let data = try? JSONEncoder().encode(changed) {
            defaults.set(data, forKey: ThemeSettings.defaultsKey)
        }
    }

    func reset() {
        update { $0 = ThemeSettings() }
    }
}

// MARK: - Settings

struct ThemeSettings: Codable, Equatable {
    static let defaultsKey = "trio.colorTheme"

    /// Degrees added to every themed hue; 0 is Trio's own colors.
    var hueShift: Double = 0
    /// How far apart the themed hues are: 1 is Trio's own spacing, 0 one hue for everything, 2 twice as far.
    var spread: Double = 1
    /// How dark the background is: 0 lightest, 0.5 Trio's own, 1 black.
    var backgroundDarkness: Double = 0.5
    /// Whether the background and the list rows take the theme's hue too, or stay Trio's dark blue.
    var tintsBackground: Bool = true
    /// Whether the app icon follows the theme (the nearest of the prebuilt icon colors).
    var matchesAppIcon: Bool = false

    static let spreadRange: ClosedRange<Double> = 0 ... 2

    var isTrioDefault: Bool {
        var ignoringIcon = self
        ignoringIcon.matchesAppIcon = ThemeSettings().matchesAppIcon
        return ignoringIcon == ThemeSettings()
    }

    var clamped: ThemeSettings {
        var clamped = self
        clamped.hueShift = ThemeHue.signedDelta(hueShift)
        clamped.spread = min(max(spread, Self.spreadRange.lowerBound), Self.spreadRange.upperBound)
        clamped.backgroundDarkness = min(max(backgroundDarkness, 0), 1)
        return clamped
    }

    /// The prebuilt app icon closest to `hueShift`, or nil for Trio's own icon. The icons are Trio's icon with
    /// every hue turned by a multiple of `ThemeIcon.step` degrees (made by scripts/generate_theme_icons.py).
    var appIconName: String? {
        ThemeIcon.name(forHueShift: hueShift)
    }
}

enum ThemeIcon {
    static let step = 30

    static func name(forHueShift hueShift: Double) -> String? {
        let steps = 360 / step
        let index = Int((ThemeHue.wrap(hueShift) / Double(step)).rounded()) % steps
        return index == 0 ? nil : String(format: "trioTheme%03d", index * step)
    }

    static func isThemeIcon(_ name: String?) -> Bool {
        name?.hasPrefix("trioTheme") == true
    }
}

/// Named starting points for the menu.
struct ThemePreset: Identifiable {
    let name: String
    let hueShift: Double
    let spread: Double

    var id: String { name }

    static let all: [ThemePreset] = [
        ThemePreset(name: String(localized: "Trio", comment: "Color theme preset"), hueShift: 0, spread: 1),
        ThemePreset(name: String(localized: "Ocean", comment: "Color theme preset"), hueShift: -35, spread: 0.7),
        ThemePreset(name: String(localized: "Forest", comment: "Color theme preset"), hueShift: -100, spread: 0.6),
        ThemePreset(name: String(localized: "Sunset", comment: "Color theme preset"), hueShift: 150, spread: 0.8),
        ThemePreset(name: String(localized: "Rose", comment: "Color theme preset"), hueShift: 105, spread: 0.8),
        ThemePreset(name: String(localized: "Violet", comment: "Color theme preset"), hueShift: 45, spread: 0.7),
        ThemePreset(name: String(localized: "Gold", comment: "Color theme preset"), hueShift: 180, spread: 0.5),
        ThemePreset(name: String(localized: "Mono", comment: "Color theme preset"), hueShift: 0, spread: 0)
    ]
}

// MARK: - Palette

/// The themed colors. Everything here is derived from `ThemeSettings`; nothing is stored.
struct ThemePalette {
    /// Trio's tint: tab bar, buttons, toggles, selection rules (Trio's "TabBar" color).
    let accent: Color
    /// The brand gradient, purple to cyan in Trio's colors: progress bars, the contact ring, splash.
    let brandGradient: [Color]
    /// The logo's three leaves, each a two-color gradient, in the order the loading logo draws them.
    let logoLeaves: [[Color]]
    /// The "Trio vX" line under the loading logo.
    let brandText: Color
    /// The drag-to-watch glow and border.
    let watchGlow: Color
    let watchGradient: [Color]
    /// The dark background gradient (also used on its own as a dark fill).
    let backgroundTop: Color
    let backgroundBottom: Color
    /// The light-mode background wash.
    let lightBackground: Color
    /// List rows and cards (Trio's "Chart" color), white in light mode.
    let card: Color

    var brandStart: Color { brandGradient.first ?? accent }
    var brandEnd: Color { brandGradient.last ?? accent }

    init(settings: ThemeSettings) {
        let theme = ThemeHue(settings: settings)

        accent = theme.color(TrioColors.accent)
        brandGradient = TrioColors.brandGradient.map(theme.color)
        logoLeaves = TrioColors.logoLeaves.map { $0.map(theme.color) }
        brandText = theme.color(TrioColors.brandText)
        watchGlow = theme.color(TrioColors.watchGlow)
        watchGradient = TrioColors.watchGradient.map(theme.color)

        let darkness = settings.backgroundDarkness
        backgroundTop = theme.background(TrioColors.backgroundTop, brightness: Self.backgroundFactor(darkness)).color
        backgroundBottom = theme.background(TrioColors.backgroundBottom, brightness: Self.backgroundFactor(darkness)).color
        lightBackground = Color.gray.opacity(0.2 * darkness)

        let darkCard = theme.background(TrioColors.cardDark, brightness: Self.cardFactor(darkness)).uiColor
        card = Color(UIColor { traits in
            traits.userInterfaceStyle == .dark ? darkCard : .white
        })
    }

    /// Brightness factor of the dark background: 1.8 at 0, 1 (Trio's own) at 0.5, 0 (black) at 1.
    static func backgroundFactor(_ darkness: Double) -> Double {
        darkness <= 0.5 ? 1 + (0.5 - darkness) / 0.5 * 0.8 : (1 - darkness) / 0.5
    }

    /// Brightness factor of the dark list rows: they follow the background a little, staying visible on black.
    static func cardFactor(_ darkness: Double) -> Double {
        darkness <= 0.5 ? 1 + (0.5 - darkness) / 0.5 * 0.3 : 1 - (darkness - 0.5) / 0.5 * 0.3
    }
}

/// Trio's own colors, the theme's starting point.
enum TrioColors {
    static let accent = ThemeHSB(red: 0.490, green: 0.550, blue: 0.950) // TabBar

    static let brandGradient = [
        ThemeHSB(red: 0.7215686275, green: 0.3411764706, blue: 1),
        ThemeHSB(red: 0.6235294118, green: 0.4235294118, blue: 0.9803921569),
        ThemeHSB(red: 0.4862745098, green: 0.5450980392, blue: 0.9529411765),
        ThemeHSB(red: 0.3411764706, green: 0.6666666667, blue: 0.9254901961),
        ThemeHSB(red: 0.262745098, green: 0.7333333333, blue: 0.9137254902)
    ]

    /// The app icon's three leaves (Resources/Icons/liqglass.icon: c3, c2, c1), as the loading logo draws them.
    static let logoLeaves = [
        [ThemeHSB(hex: 0x62BBFD), ThemeHSB(hex: 0xD12BF7)],
        [ThemeHSB(hex: 0x249DFA), ThemeHSB(hex: 0x31F1FC)],
        [ThemeHSB(hex: 0x51B3FA), ThemeHSB(hex: 0x6B70F0)]
    ]

    static let brandText = ThemeHSB(red: 148 / 255, green: 102 / 255, blue: 234 / 255)
    static let watchGlow = ThemeHSB(red: 0.62, green: 0.42, blue: 0.98)
    static let watchGradient = [ThemeHSB(red: 0.72, green: 0.34, blue: 1), ThemeHSB(red: 0.26, green: 0.73, blue: 0.91)]

    static let backgroundTop = ThemeHSB(red: 0.029, green: 0.083, blue: 0.155) // Background_DarkBlue
    static let backgroundBottom = ThemeHSB(red: 0.011, green: 0.038, blue: 0.069) // Background_DarkerDarkBlue
    static let cardDark = ThemeHSB(red: 0.130, green: 0.130, blue: 0.180) // Chart, dark appearance

    /// The base color the menu shows and sets: every hue keeps its distance to this one.
    static let anchorHue = accent.hue
}

/// Turns Trio's hues into the theme's.
struct ThemeHue {
    let settings: ThemeSettings

    /// The themed version of one of Trio's colors: its hue distance to the base color scaled by `spread`, the
    /// whole turned by `hueShift`. Grays have no hue and stay as they are.
    func themed(_ color: ThemeHSB) -> ThemeHSB {
        guard color.saturation > 0.001 else { return color }
        var themed = color
        let distance = Self.signedDelta(color.hue - TrioColors.anchorHue)
        themed.hue = Self.wrap(TrioColors.anchorHue + settings.hueShift + distance * settings.spread)
        return themed
    }

    func color(_ color: ThemeHSB) -> Color {
        themed(color).color
    }

    /// A background color: turned by `hueShift` alone if the background is tinted, then brightened or darkened.
    func background(_ color: ThemeHSB, brightness factor: Double) -> ThemeHSB {
        var background = color
        if settings.tintsBackground {
            background.hue = Self.wrap(color.hue + settings.hueShift)
        }
        background.brightness = min(max(color.brightness * factor, 0), 1)
        return background
    }

    /// The menu's base color: Trio's accent, themed.
    var baseColor: Color {
        color(TrioColors.accent)
    }

    var baseHue: Double {
        Self.wrap(TrioColors.anchorHue + settings.hueShift)
    }

    /// The hue shift that makes the base color `hue` (degrees).
    static func hueShift(forBaseHue hue: Double) -> Double {
        signedDelta(hue - TrioColors.anchorHue)
    }

    static func wrap(_ degrees: Double) -> Double {
        let remainder = degrees.truncatingRemainder(dividingBy: 360)
        return remainder < 0 ? remainder + 360 : remainder
    }

    /// `degrees` as the shortest turn, in -180 ..< 180.
    static func signedDelta(_ degrees: Double) -> Double {
        wrap(degrees + 180) - 180
    }
}

/// A color as hue (degrees), saturation and brightness, in sRGB like `Color(red:green:blue:)`.
struct ThemeHSB: Equatable {
    var hue: Double
    var saturation: Double
    var brightness: Double
    var alpha: Double = 1

    init(hue: Double, saturation: Double, brightness: Double, alpha: Double = 1) {
        self.hue = hue
        self.saturation = saturation
        self.brightness = brightness
        self.alpha = alpha
    }

    init(red: Double, green: Double, blue: Double, alpha: Double = 1) {
        let maximum = max(red, green, blue)
        let minimum = min(red, green, blue)
        let delta = maximum - minimum
        var hue = 0.0
        if delta > 0 {
            if maximum == red {
                hue = 60 * ((green - blue) / delta).truncatingRemainder(dividingBy: 6)
            } else if maximum == green {
                hue = 60 * ((blue - red) / delta + 2)
            } else {
                hue = 60 * ((red - green) / delta + 4)
            }
        }
        self.init(
            hue: ThemeHue.wrap(hue),
            saturation: maximum == 0 ? 0 : delta / maximum,
            brightness: maximum,
            alpha: alpha
        )
    }

    init(hex: UInt32) {
        self.init(
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255
        )
    }

    /// The hue of any color, or nil for a gray (no hue to take).
    init?(_ color: Color) {
        var red: CGFloat = 0
        var green: CGFloat = 0
        var blue: CGFloat = 0
        var alpha: CGFloat = 0
        guard UIColor(color).getRed(&red, green: &green, blue: &blue, alpha: &alpha) else { return nil }
        self.init(
            red: min(max(Double(red), 0), 1),
            green: min(max(Double(green), 0), 1),
            blue: min(max(Double(blue), 0), 1),
            alpha: Double(alpha)
        )
        guard saturation > 0.05 else { return nil }
    }

    var color: Color {
        Color(hue: hue / 360, saturation: saturation, brightness: brightness, opacity: alpha)
    }

    var uiColor: UIColor {
        UIColor(hue: CGFloat(hue / 360), saturation: CGFloat(saturation), brightness: CGFloat(brightness), alpha: CGFloat(alpha))
    }
}

/// Keeps the last palette, so the many views reading a theme color don't rebuild it. Safe from any thread.
final class ThemePaletteCache {
    private let lock = NSLock()
    private var last: (settings: ThemeSettings, palette: ThemePalette)?

    func palette(for settings: ThemeSettings) -> ThemePalette {
        lock.lock()
        defer { lock.unlock() }
        if let last, last.settings == settings { return last.palette }
        let palette = ThemePalette(settings: settings)
        last = (settings, palette)
        return palette
    }
}
