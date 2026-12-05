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
    /// The glucose bobble alone; also what is lifted when it is dragged onto the watch.
    var glucoseRing: some View {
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
            cgmWarmupEndsAt: state.cgmWarmupEndsAt
        )
    }

    var glucoseView: some View {
        glucoseRing
            .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }) { watchStartDrag.ringFrame = $0 }
            .onTapGesture {
                if !state.cgmAvailable {
                    showCGMSelection.toggle()
                } else {
                    state.shouldDisplayCGMSetupSheet.toggle()
                }
            }
            .gesture(glucoseHoldGesture)
            .onChange(of: glucoseTouched) { _, touched in
                guard !touched else { return }
                // after the gesture's own end has run: a hold still marked started was cancelled, not ended
                DispatchQueue.main.async {
                    guard watchStartDrag.holdStarted else { return }
                    watchStartDrag.holdStarted = false
                    if watchStartDrag.step == .dragging, !watchStartDrag.isConfirming {
                        withAnimation(.spring(duration: 0.3)) { watchStartDrag.reset() }
                    }
                }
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
            .accessibilityAction(named: Text(String(
                localized: "Start Trio on Watch",
                comment: "Accessibility action on the glucose: the drag-to-watch Start without dragging"
            ))) {
                guard trioOnWatch.status.offersDragToStart else { return }
                watchStartDrag.isConfirming = true
            }
    }

    /// Hold the glucose and drag it onto the watch to start Trio on Watch. Alerts are snoozed from the bell.
    var glucoseHoldGesture: some Gesture {
        LongPressGesture(minimumDuration: 0.5)
            .sequenced(before: DragGesture(minimumDistance: 0, coordinateSpace: .global))
            .updating($glucoseTouched) { _, touched, _ in touched = true }
            .onChanged { value in
                guard case let .second(true, drag) = value else { return }
                if !watchStartDrag.holdStarted {
                    watchStartDrag.holdStarted = true
                    guard trioOnWatch.status.offersDragToStart, !watchStartDrag.isActive else { return }
                    UIImpactFeedbackGenerator(style: .heavy).impactOccurred()
                    withAnimation(.easeOut(duration: 0.2)) { watchStartDrag.step = .dragging }
                }
                guard watchStartDrag.step == .dragging, let drag else { return }
                let wasOver = watchStartDrag.isOverTarget
                watchStartDrag.translation = drag.translation
                if watchStartDrag.isOverTarget != wasOver { UISelectionFeedbackGenerator().selectionChanged() }
            }
            .onEnded { _ in
                watchStartDrag.holdStarted = false
                guard watchStartDrag.step == .dragging else { return }
                if watchStartDrag.isOverTarget, trioOnWatch.status.watchReachable {
                    watchStartDrag.isConfirming = true
                } else {
                    withAnimation(.spring(duration: 0.3)) { watchStartDrag.reset() }
                }
            }
    }

    /// The pump's readings; while Apple Watch doses, its last ones, else this phone's from the hand-off (G-M9).
    func pumpView(_ part: PumpView.Part) -> some View {
        Button(action: openPump) {
            if trioOnWatch.status.replacesLoopRing {
                let watch = trioOnWatch.status.watchLoopStatus
                PumpView(
                    reservoir: watch.flatMap { $0.reservoirAboveReadingLimit ? 0xDEAD_BEEF : $0.reservoir.map { Decimal($0) } }
                        ?? state.reservoir,
                    name: state.pumpName,
                    expiresAtDate: watch?.podEndsAt ?? state.pumpExpiresAtDate,
                    activatedAtDate: state.pumpActivatedAtDate,
                    timerDate: state.timerDate,
                    pumpStatusHighlight: nil,
                    battery: [],
                    part: part,
                    reservoirKind: state.reservoirKind
                )
            } else {
                PumpView(
                    reservoir: state.reservoir,
                    name: state.pumpName,
                    expiresAtDate: state.pumpExpiresAtDate,
                    activatedAtDate: state.pumpActivatedAtDate,
                    timerDate: state.timerDate,
                    pumpStatusHighlight: state.pumpStatusHighlight,
                    battery: state.batteryFromPersistence,
                    part: part,
                    reservoirKind: state.reservoirKind
                )
            }
        }
        .buttonStyle(PressFeedbackButtonStyle())
        .accessibilityHint(Text(
            state.pumpDisplayState == nil
                ? String(localized: "Opens pump setup", comment: "Accessibility hint")
                : String(localized: "Opens pump settings", comment: "Accessibility hint")
        ))
    }

    func openPump() {
        if trioOnWatch.status.replacesLoopRing {
            // the kit's screens offer commands the gate refuses while the watch has the pump
            showTrioOnWatch = true
        } else if state.pumpDisplayState == nil {
            // shows user confirmation dialog with pump model choices, then proceeds to setup
            showPumpSelection.toggle()
        } else {
            // sends user to pump settings
            state.shouldDisplayPumpSetupSheet.toggle()
        }
    }

    /// The header beside the glucose, on a pill in Trio's list-row colour: IOB, COB, reservoir and the loop ring, and under them the
    /// pump's battery or message where there is one.
    var trioBar: some View {
        VStack(spacing: 4) {
            HStack(alignment: .center, spacing: 6) {
                // icons only, stacked beside the glucose
                VStack(alignment: .leading, spacing: 6) {
                    barValue(icon: "syringe.fill", tint: .insulin, value: iobText)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(Text("Insulin on board"))
                        .accessibilityValue(Text(shownIOB.map { $0.formattedIOB() + " " + UnitSpelling.spoken("U") } ?? "--"))
                    barValue(icon: "fork.knife", tint: .loopYellow, value: cobText)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(Text("Carbs on board"))
                        .accessibilityValue(Text(cobText))
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                pumpView(.reservoir)
                    .padding(.leading, 8)
                    // where the divider goes; it is drawn over the whole pill below
                    .anchorPreference(key: DividerAnchor.self, value: .leading) { $0 }
                loopRing
                    .padding(.horizontal, 4)
            }

            if trioOnWatch.status.showsPill, multiUsePanelState != .trioOnWatch {
                // the panel shows who controls the pump; when a higher warning displaces it, the pill does (DD-4)
                TrioOnWatchPill(pill: trioOnWatch.status.pill(now: state.timerDate))
                    .onTapGesture { showTrioOnWatch = true }
                    .accessibilityAction { showTrioOnWatch = true }
                    .frame(maxWidth: .infinity, alignment: .trailing)
            } else {
                pumpView(.life)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
        // room under the reservoir for its pod-life bar, clear of the pill's edge
        .padding(.vertical, 15)
        .padding(.leading, 16)
        .padding(.trailing, 14)
        // the divider at the reservoir's edge, centred in the pill with the same margin to its top and bottom
        .overlayPreferenceValue(DividerAnchor.self) { anchor in
            GeometryReader { geo in
                if let anchor {
                    DashedDivider()
                        .frame(height: geo.size.height - 12)
                        .position(x: geo[anchor].x, y: geo.size.height / 2)
                }
            }
        }
        // the background of Trio's list rows, as in Settings, over the same glow as behind the glucose
        .background {
            ZStack {
                // as the bobble's: a little smaller than the shape (124 in 130 pt there, scaled by 0.85), so only
                // the blur's edge shows around it
                Capsule()
                    .fill(Color.tabBar)
                    .padding(2.5)
                    .blur(radius: 30)
                    .opacity(0.15)
                // the bobble's own shadow, at its 0.85 scale and half as strong: the pill's long edges carry more
                Capsule()
                    .fill(Color.chart)
                    .shadow(
                        color: Color.black.opacity((colorScheme == .dark ? 0.75 : 0.33) * 0.5),
                        radius: (colorScheme == .dark ? 5 : 3) * 0.85
                    )
            }
        }
    }

    /// IOB and COB alike: the same icon column and the same type, never shrunk or cut short; a long value widens the
    /// group instead.
    private func barValue(icon: String, tint: Color, value: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: icon).font(.callout).foregroundStyle(tint).frame(width: 18)
            Text(value).font(.body).fontWeight(.bold).fontDesign(.rounded).monospacedDigit()
                .fixedSize()
        }
    }

    @ViewBuilder private var loopRing: some View {
        if trioOnWatch.status.replacesLoopRing {
            // the watch's last loop; before its first, this phone's last loop before the hand-off
            Button { showTrioOnWatch = true } label: { LoopRing(
                dosingMode: state.dosingMode,
                manualTempBasal: false,
                isLooping: false,
                lastLoopDate: max(trioOnWatch.status.loopStatusDate ?? .distantPast, state.lastLoopDate),
                lastDeviceDate: trioOnWatch.status.watchLoopStatus?.at,
                hasDeviceIssue: false,
                timerDate: state.timerDate,
                onWatch: true
            ) }
                .buttonStyle(PressFeedbackButtonStyle())
                .accessibilityHint(Text(String(localized: "Opens Trio on Watch details", comment: "Accessibility hint")))
        } else {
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

/// Where the Trio Bar's divider sits: the reservoir's leading edge.
private struct DividerAnchor: PreferenceKey {
    static let defaultValue: Anchor<CGPoint>? = nil
    static func reduce(value: inout Anchor<CGPoint>?, nextValue: () -> Anchor<CGPoint>?) { value = value ?? nextValue() }
}

/// A thin dashed vertical line between the Trio Bar's groups.
private struct DashedDivider: View {
    var body: some View {
        VerticalLine()
            .stroke(Color.secondary.opacity(0.5), style: StrokeStyle(lineWidth: 1, lineCap: .round, dash: [3, 3]))
            .frame(width: 1)
    }

    private struct VerticalLine: Shape {
        func path(in rect: CGRect) -> Path {
            var path = Path()
            path.move(to: CGPoint(x: rect.midX, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.midX, y: rect.maxY))
            return path
        }
    }
}
