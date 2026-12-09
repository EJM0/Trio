import SwiftUI
import UIKit

/// Settings > Features > Color Theme: one base color recolors Trio's own colors (logo, brand gradient, accent,
/// background), each keeping its hue distance to the base color. See `TrioTheme` for what is left as it is.
struct ColorThemeView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(AppState.self) private var appState
    @EnvironmentObject private var icons: Icons

    private var theme: TrioTheme { TrioTheme.shared }

    var body: some View {
        let settings = theme.settings
        let palette = theme.palette
        let hue = ThemeHue(settings: settings)

        Form {
            Section {
                ThemePreviewCard(palette: palette)
            }
            .listRowBackground(Color.chart)

            Section(header: Text("Presets")) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 14) {
                        ForEach(ThemePreset.all) { preset in
                            presetButton(preset, current: settings)
                        }
                    }
                    .padding(.vertical, 6)
                }
            }
            .listRowBackground(Color.chart)

            Section(
                header: Text("Base Color"),
                footer: Text(
                    "Every other color keeps its distance in hue to the base color, so the colors stay in the same relation as Trio's own."
                )
            ) {
                HueSlider(hue: baseHueBinding, tint: hue.baseColor)
                ColorPicker("Pick a Color", selection: baseColorBinding, supportsOpacity: false)
            }
            .listRowBackground(Color.chart)

            Section(
                header: Text("Gradient"),
                footer: Text(
                    "Color Spacing sets how far apart the colors of the gradients are: 1× is Trio's own spacing, 0× one color, 2× twice as colorful."
                )
            ) {
                gradientRow(String(localized: "Brand"), colors: palette.brandGradient)
                ForEach(Array(palette.logoLeaves.enumerated()), id: \.offset) { index, colors in
                    gradientRow(String(localized: "Logo \(index + 1)", comment: "A leaf of the Trio logo"), colors: colors)
                }
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("Color Spacing")
                        Spacer()
                        Text(settings.spread, format: .number.precision(.fractionLength(2)))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                        Text("×").foregroundStyle(.secondary)
                    }
                    Slider(value: spreadBinding, in: ThemeSettings.spreadRange, step: 0.05)
                        .tint(hue.baseColor)
                }
            }
            .listRowBackground(Color.chart)

            Section(
                header: Text("Background"),
                footer: Text("The middle of the scale is Trio's own background; all the way to the right is black.")
            ) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Background Darkness")
                    Slider(value: darknessBinding, in: 0 ... 1, step: 0.05) {
                        Text("Background Darkness")
                    } minimumValueLabel: {
                        Image(systemName: "sun.max")
                    } maximumValueLabel: {
                        Image(systemName: "moon.fill")
                    }
                    .tint(hue.baseColor)
                }
                Toggle("Tint Background with Base Color", isOn: tintsBackgroundBinding)
                    .tint(hue.baseColor)
            }
            .listRowBackground(Color.chart)

            Section(
                header: Text("App Icon"),
                footer: Text(
                    "iOS only lets an app switch between icons built into it, so the icon takes the closest of 12 recolored Trio icons. It changes when you leave this screen, and iOS confirms each change with a message. The Apple Watch icon stays as it is."
                )
            ) {
                Toggle("Match App Icon to Theme", isOn: matchesAppIconBinding)
                    .tint(hue.baseColor)
            }
            .listRowBackground(Color.chart)

            Section(
                footer: Text(
                    "Colors with a meaning keep Trio's colors: glucose ranges, insulin, carbs and basal, forecasts and determinations, IOB and COB, overrides, temp targets, Boost and the algorithm settings."
                )
            ) {
                Button("Reset to Trio Colors", role: .destructive) {
                    theme.reset()
                }
                .disabled(settings.isTrioDefault && !settings.matchesAppIcon)
            }
            .listRowBackground(Color.chart)
        }
        .scrollContentBackground(.hidden)
        .background(appState.trioBackgroundColor(for: colorScheme).ignoresSafeArea())
        .navigationTitle("Color Theme")
        .navigationBarTitleDisplayMode(.inline)
        // switched off (or reset): back to Trio's icon, unless an icon picked by hand is showing
        .onChange(of: settings.matchesAppIcon) { _, matches in
            if !matches, ThemeIcon.isThemeIcon(UIApplication.shared.alternateIconName) {
                icons.setThemeIcon(nil)
            }
        }
        // the icon changes once, when the theme is chosen: iOS shows a message for every change
        .onDisappear {
            if theme.settings.matchesAppIcon {
                icons.setThemeIcon(theme.settings.appIconName)
            }
        }
    }

    // MARK: - Rows

    private func presetButton(_ preset: ThemePreset, current: ThemeSettings) -> some View {
        var presetSettings = current
        presetSettings.hueShift = preset.hueShift
        presetSettings.spread = preset.spread
        let colors = ThemePalette(settings: presetSettings).brandGradient
        let isSelected = abs(ThemeHue.signedDelta(current.hueShift - preset.hueShift)) < 0.5
            && abs(current.spread - preset.spread) < 0.01

        return Button {
            theme.update {
                $0.hueShift = preset.hueShift
                $0.spread = preset.spread
            }
        } label: {
            VStack(spacing: 6) {
                Circle()
                    .fill(AngularGradient(colors: colors + colors.prefix(1), center: .center))
                    .frame(width: 40, height: 40)
                    .overlay(Circle().strokeBorder(isSelected ? Color.primary : Color.clear, lineWidth: 2).padding(-4))
                Text(preset.name)
                    .font(.caption2)
                    .foregroundStyle(isSelected ? Color.primary : Color.secondary)
            }
            .padding(.horizontal, 4)
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(Text(preset.name))
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }

    private func gradientRow(_ title: String, colors: [Color]) -> some View {
        HStack {
            Text(title)
            Spacer()
            Capsule()
                .fill(LinearGradient(colors: colors, startPoint: .leading, endPoint: .trailing))
                .frame(width: 160, height: 14)
                .accessibilityHidden(true)
        }
    }

    // MARK: - Bindings

    private var baseHueBinding: Binding<Double> {
        Binding(
            get: { ThemeHue(settings: theme.settings).baseHue },
            set: { hue in theme.update { $0.hueShift = ThemeHue.hueShift(forBaseHue: hue) } }
        )
    }

    private var baseColorBinding: Binding<Color> {
        Binding(
            get: { ThemeHue(settings: theme.settings).baseColor },
            set: { color in
                // a gray has no hue to take
                guard let picked = ThemeHSB(color) else { return }
                theme.update { $0.hueShift = ThemeHue.hueShift(forBaseHue: picked.hue) }
            }
        )
    }

    private var spreadBinding: Binding<Double> {
        Binding(get: { theme.settings.spread }, set: { spread in theme.update { $0.spread = spread } })
    }

    private var darknessBinding: Binding<Double> {
        Binding(
            get: { theme.settings.backgroundDarkness },
            set: { darkness in theme.update { $0.backgroundDarkness = darkness } }
        )
    }

    private var tintsBackgroundBinding: Binding<Bool> {
        Binding(get: { theme.settings.tintsBackground }, set: { tints in theme.update { $0.tintsBackground = tints } })
    }

    private var matchesAppIconBinding: Binding<Bool> {
        Binding(
            get: { theme.settings.matchesAppIcon },
            set: { matches in theme.update { $0.matchesAppIcon = matches } }
        )
    }
}

/// The theme at a glance: the logo, the brand gradient, the accent and the background with a list row on it.
private struct ThemePreviewCard: View {
    let palette: ThemePalette

    var body: some View {
        HStack(spacing: 16) {
            AnimatedTrioLogo()
                .frame(width: 72, height: 72)

            VStack(alignment: .leading, spacing: 10) {
                Capsule()
                    .fill(LinearGradient(colors: palette.brandGradient, startPoint: .leading, endPoint: .trailing))
                    .frame(height: 6)

                HStack(spacing: 8) {
                    Image(systemName: "plus.circle.fill")
                        .font(.title2)
                        .foregroundStyle(palette.accent)
                    Text("Trio")
                        .font(.headline)
                        .foregroundStyle(palette.brandText)
                    Spacer()
                }

                RoundedRectangle(cornerRadius: 8)
                    .fill(LinearGradient(
                        colors: [palette.backgroundTop, palette.backgroundBottom],
                        startPoint: .top,
                        endPoint: .bottom
                    ))
                    .overlay(
                        RoundedRectangle(cornerRadius: 5)
                            .fill(palette.card)
                            .environment(\.colorScheme, .dark)
                            .padding(7)
                    )
                    .frame(height: 36)
            }
        }
        .padding(.vertical, 6)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("Preview of the color theme"))
    }
}

/// A hue slider over a rainbow track. `hue` is in degrees.
private struct HueSlider: View {
    @Binding var hue: Double
    let tint: Color

    private static let rainbow = stride(from: 0.0, through: 360.0, by: 30.0).map {
        Color(hue: $0 / 360, saturation: 0.75, brightness: 0.95)
    }

    var body: some View {
        VStack(spacing: 6) {
            Capsule()
                .fill(LinearGradient(colors: Self.rainbow, startPoint: .leading, endPoint: .trailing))
                .frame(height: 10)
                .padding(.horizontal, 2)
                .accessibilityHidden(true)
            Slider(value: $hue, in: 0 ... 360, step: 1) {
                Text("Base Color Hue")
            }
            .tint(tint)
        }
    }
}
