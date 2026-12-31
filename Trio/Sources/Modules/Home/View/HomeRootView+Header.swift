import SwiftUI
import UIKit

// MARK: - Device pickers

/// Presents the "Add CGM" / "Add Pump" pickers for the home screen.
///
/// Both selections are applied in `onDismiss` rather than inline: the home view already stacks several sheets,
/// and presenting the device setup sheet while the picker is still dismissing gets dropped by SwiftUI.
private struct DevicePickersModifier: ViewModifier {
    @Binding var showPumpSelection: Bool
    @Binding var showCGMSelection: Bool
    @Binding var pendingPump: PumpCatalogEntry?
    @Binding var pendingCGM: CGMCatalogEntry?
    let state: Home.StateModel

    func body(content: Content) -> some View {
        content
            .sheet(isPresented: $showPumpSelection, onDismiss: {
                if let entry = pendingPump {
                    pendingPump = nil
                    state.addPump(entry)
                }
            }) {
                DevicePickerView(
                    title: String(localized: "Add Pump", comment: "The title of the pump chooser in settings"),
                    entries: DeviceCatalog.pumps
                ) { entry in
                    pendingPump = entry
                    showPumpSelection = false
                }
            }
            .sheet(isPresented: $showCGMSelection, onDismiss: {
                if let entry = pendingCGM {
                    pendingCGM = nil
                    state.addCGM(cgm: CGMModel(entry))
                }
            }) {
                DevicePickerView(
                    title: String(localized: "Add CGM", comment: "The title of the CGM chooser in settings"),
                    entries: DeviceCatalog.cgms
                ) { entry in
                    pendingCGM = entry
                    showCGMSelection = false
                }
            }
    }
}

extension View {
    func devicePickers(
        showPumpSelection: Binding<Bool>,
        showCGMSelection: Binding<Bool>,
        pendingPump: Binding<PumpCatalogEntry?>,
        pendingCGM: Binding<CGMCatalogEntry?>,
        state: Home.StateModel
    ) -> some View {
        modifier(DevicePickersModifier(
            showPumpSelection: showPumpSelection,
            showCGMSelection: showCGMSelection,
            pendingPump: pendingPump,
            pendingCGM: pendingCGM,
            state: state
        ))
    }
}

// MARK: - Zone B: header (pump panel / glucose bobble / loop status)

extension Home.RootView {
    var glucoseView: some View {
        CurrentGlucoseView(
            timerDate: state.timerDate,
            units: state.units,
            alarm: state.alarm,
            lowGlucose: state.lowGlucose,
            highGlucose: state.highGlucose,
            cgmAvailable: state.cgmAvailable,
            currentGlucoseTarget: state.currentGlucoseTarget,
            glucoseColorScheme: state.glucoseColorScheme,
            glucose: state.latestTwoGlucoseValues,
            cgmProgress: state.cgmProgressHighlight,
            cgmStatus: state.cgmDisplayState,
            cgmSensorExpiresAt: state.cgmSensorExpiresAt,
            cgmWarmupEndsAt: state.cgmWarmupEndsAt,
            isTagHidden: isChartReadoutVisible
        )
        .onTapGesture {
            if !state.cgmAvailable {
                showCGMSelection.toggle()
            } else {
                state.shouldDisplayCGMSetupSheet.toggle()
            }
        }
        .onLongPressGesture {
            let impactHeavy = UIImpactFeedbackGenerator(style: .heavy)
            impactHeavy.impactOccurred()
            showSnoozeSheet = true
        }
        .accessibilityAction {
            if !state.cgmAvailable {
                showCGMSelection.toggle()
            } else {
                state.shouldDisplayCGMSetupSheet.toggle()
            }
        }
        .accessibilityAction(named: Text("Snooze alerts")) {
            showSnoozeSheet = true
        }
    }

    func pumpView() -> some View {
        Button(action: openPump) {
            PumpView(
                reservoir: state.reservoir,
                name: state.pumpName,
                expiresAtDate: state.pumpExpiresAtDate,
                activatedAtDate: state.pumpActivatedAtDate,
                timerDate: state.timerDate,
                pumpStatusHighlight: state.pumpStatusHighlight,
                battery: state.batteryFromPersistence,
                reservoirKind: state.reservoirKind,
                // only once the pump's state has come, so a pump's launch never shows the plus first
                noPump: state.isPumpStateKnown && state.pumpDisplayState == nil
            )
        }
        .buttonStyle(PressFeedbackButtonStyle())
        .accessibilityHint(Text(
            state.pumpDisplayState == nil
                ? String(localized: "Opens pump setup", comment: "Accessibility hint")
                : String(localized: "Opens pump settings", comment: "Accessibility hint")
        ))
    }

    func openPump() {
        if state.pumpDisplayState == nil {
            // shows user confirmation dialog with pump model choices, then proceeds to setup
            showPumpSelection.toggle()
        } else {
            // sends user to pump settings
            state.shouldDisplayPumpSetupSheet.toggle()
        }
    }

    /// The header beside the glucose, on a pill in Trio's list-row colour: IOB, COB, reservoir and the loop ring.
    var trioBar: some View {
        HStack(alignment: .center, spacing: 6) {
            // icons only, stacked beside the glucose
            VStack(alignment: .leading, spacing: 6) {
                barValue(
                    icon: "syringe.fill",
                    tint: .insulin,
                    value: iobValue,
                    unit: String(localized: " U", comment: "Insulin unit")
                )
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text("Insulin on board"))
                .accessibilityValue(Text(iobValue + " " + UnitSpelling.spoken("U")))
                barValue(
                    icon: "fork.knife",
                    tint: .loopYellow,
                    value: cobValue,
                    unit: String(localized: " g", comment: "gram of carbs")
                )
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text("Carbs on board"))
                .accessibilityValue(Text(cobValue + String(localized: " g", comment: "gram of carbs")))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            // no more room between them, so the pill keeps to its 220 pt on a 402 pt phone with an IOB like "-0.35"
            pumpView()
            loopRing
                // about concentric with the capsule's round end
                .padding(.trailing, 4)
        }
        // room under the reservoir for its pod-life or battery bar, clear of the pill's edge
        .padding(.vertical, 15)
        .padding(.leading, 14)
        .padding(.trailing, 14)
        // the background of Trio's list rows, as in Settings, over the same glow as behind the glucose; a fifth less
        // round than a capsule, its ends a little flatter
        .background {
            let shape = RoundedRectangle(cornerRadius: 32, style: .continuous)
            ZStack {
                // as the bobble's: a little smaller than the shape (124 in 130 pt there, scaled by 0.85), so only
                // the blur's edge shows around it
                shape
                    .fill(Color.tabBar)
                    .padding(2.5)
                    .blur(radius: 30)
                    .opacity(0.15)
                // the bobble's own shadow, at its 0.85 scale and half as strong: the pill's long edges carry more
                shape
                    .fill(Color.chart)
                    .shadow(
                        color: Color.black.opacity((colorScheme == .dark ? 0.75 : 0.33) * 0.5),
                        radius: (colorScheme == .dark ? 5 : 3) * 0.85
                    )
            }
        }
    }

    /// IOB and COB alike: the same icon column and the same type, never shrunk or cut short; a long value widens the
    /// group instead. The unit is smaller and secondary, so the eye lands on the number.
    private func barValue(icon: String, tint: Color, value: String?, unit: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: icon).font(.callout).foregroundStyle(tint).frame(width: 18)
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(value ?? "--").font(.body).fontWeight(.bold).monospacedDigit()
                if value != nil {
                    Text(unit.trimmingCharacters(in: .whitespaces))
                        .font(.subheadline).fontWeight(.semibold).foregroundStyle(.secondary)
                }
            }
            .fontDesign(.rounded)
            .fixedSize()
        }
    }

    @ViewBuilder private var loopRing: some View {
        Button { state.isLoopStatusPresented = true } label: { LoopRing(
            dosingMode: state.dosingMode,
            manualTempBasal: state.manualTempBasal,
            isLooping: state.isLooping,
            // .timestamp is set only when a determination is enacted
            lastLoopDate: state.determinationsFromPersistence.first?.timestamp == nil ? nil : state.lastLoopDate,
            lastDeviceDate: [state.lastGlucoseDate, state.lastPumpCommsDate].compactMap { $0 }.max(),
            hasDeviceIssue: state.hasDeviceIssue,
            timerDate: state.timerDate
        ) }
            .buttonStyle(PressFeedbackButtonStyle())
            .accessibilityHint(Text(String(localized: "Opens loop status", comment: "Accessibility hint")))
    }
}

/// The Trio Bar's tappable icons: they shrink and dim a little while pressed, and spring back.
private struct PressFeedbackButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            // a Button would tint its plain text with the accent colour
            .foregroundStyle(.primary)
            .contentShape(Rectangle())
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.9 : 1)
            .opacity(configuration.isPressed ? 0.6 : 1)
            .animation(.spring(response: 0.25, dampingFraction: 0.6), value: configuration.isPressed)
            .sensoryFeedback(.impact(weight: .light), trigger: configuration.isPressed) { _, pressed in pressed }
    }
}
