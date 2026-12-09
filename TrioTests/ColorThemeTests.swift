import Foundation
import Testing
@testable import Trio

@Suite("Color Theme") struct ColorThemeTests {
    private func rgb(_ color: ThemeHSB) -> (Double, Double, Double) {
        var red: CGFloat = 0
        var green: CGFloat = 0
        var blue: CGFloat = 0
        var alpha: CGFloat = 0
        color.uiColor.getRed(&red, green: &green, blue: &blue, alpha: &alpha)
        return (Double(red), Double(green), Double(blue))
    }

    private func isClose(_ a: ThemeHSB, _ b: ThemeHSB) -> Bool {
        let (r1, g1, b1) = rgb(a)
        let (r2, g2, b2) = rgb(b)
        return abs(r1 - r2) < 1e-6 && abs(g1 - g2) < 1e-6 && abs(b1 - b2) < 1e-6
    }

    @Test("The default theme is Trio's own colors") func defaultIsTrio() {
        let hue = ThemeHue(settings: ThemeSettings())
        let originals = [TrioColors.accent, TrioColors.brandText, TrioColors.watchGlow]
            + TrioColors.brandGradient + TrioColors.watchGradient + TrioColors.logoLeaves.flatMap { $0 }
        for color in originals {
            #expect(isClose(hue.themed(color), color))
        }
        #expect(isClose(hue.background(TrioColors.backgroundTop, brightness: ThemePalette.backgroundFactor(0.5)), TrioColors.backgroundTop))
        #expect(isClose(hue.background(TrioColors.cardDark, brightness: ThemePalette.cardFactor(0.5)), TrioColors.cardDark))
    }

    @Test("Hex and RGB conversion round-trip") func conversion() {
        let magenta = ThemeHSB(hex: 0xD12BF7)
        let (red, green, blue) = rgb(magenta)
        #expect(abs(red - 209 / 255) < 1e-6)
        #expect(abs(green - 43 / 255) < 1e-6)
        #expect(abs(blue - 247 / 255) < 1e-6)
    }

    @Test("Every color keeps its hue distance to the base color") func fixedDistances() {
        var settings = ThemeSettings()
        settings.hueShift = 120
        let hue = ThemeHue(settings: settings)
        for color in TrioColors.brandGradient {
            let distance = ThemeHue.signedDelta(hue.themed(color).hue - color.hue)
            #expect(abs(distance - 120) < 1e-9)
        }

        settings.hueShift = 0
        settings.spread = 0
        let mono = ThemeHue(settings: settings)
        for color in TrioColors.brandGradient {
            #expect(abs(ThemeHue.signedDelta(mono.themed(color).hue - TrioColors.anchorHue)) < 1e-9)
        }
    }

    @Test("Background darkness: Trio's in the middle, black at the end") func darkness() {
        #expect(ThemePalette.backgroundFactor(0.5) == 1)
        #expect(ThemePalette.backgroundFactor(1) == 0)
        #expect(ThemePalette.backgroundFactor(0) > 1)
        #expect(ThemePalette.cardFactor(1) > 0)
    }

    @Test("The app icon is the nearest prebuilt one") func appIcon() {
        #expect(ThemeIcon.name(forHueShift: 0) == nil)
        #expect(ThemeIcon.name(forHueShift: 14) == nil)
        #expect(ThemeIcon.name(forHueShift: 16) == "trioTheme030")
        #expect(ThemeIcon.name(forHueShift: -30) == "trioTheme330")
        #expect(ThemeIcon.name(forHueShift: 180) == "trioTheme180")
        #expect(ThemeIcon.name(forHueShift: 350) == nil)
    }

    @Test("Every icon the theme can pick is in the bundle") func iconsExist() {
        let names = stride(from: 0.0, to: 360.0, by: 1.0).compactMap { ThemeIcon.name(forHueShift: $0) }
        let icons = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Trio/Resources/Icons")
        for name in Set(names) {
            let iconJSON = icons.appendingPathComponent("\(name).icon/icon.json").path
            #expect(FileManager.default.fileExists(atPath: iconJSON), "missing \(name).icon")
        }
    }

    @Test("Saved settings come back clamped") func persistence() throws {
        let defaults = try #require(UserDefaults(suiteName: "ColorThemeTests-\(UUID().uuidString)"))
        let theme = TrioTheme(defaults: defaults)
        theme.update {
            $0.hueShift = 400
            $0.spread = 5
            $0.backgroundDarkness = -1
        }
        let reloaded = TrioTheme(defaults: defaults)
        #expect(abs(reloaded.settings.hueShift - 40) < 1e-9)
        #expect(reloaded.settings.spread == ThemeSettings.spreadRange.upperBound)
        #expect(reloaded.settings.backgroundDarkness == 0)
    }
}
