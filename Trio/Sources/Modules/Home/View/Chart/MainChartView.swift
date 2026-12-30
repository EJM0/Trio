import CoreData
import MetalCharts
import SwiftUI

let calendar = Calendar.current

/// Shared generator for the light tick emitted when a scrub lands on a glucose reading.
/// File-scoped so it isn't a stored view property (which would be re-created per body
/// evaluation) and stays prepared across ticks.
private let scrubPointHaptic = UISelectionFeedbackGenerator()

/// The gesture a live zoom belongs to. A pinch and a double-tap-and-drag share every
/// piece of zoom state; only the touch handling differs.
private enum ZoomSource {
    case pinch
    case dragAfterDoubleTap
}

/// The Home screen chart stack (basal / glucose / COB-IOB).
///
/// The panes hold the marks of the whole domain; the visible window is only their x domain, set once around all of them
/// (`AnimatedViewport`). A pan or a zoom changes that and nothing else, so the panes cannot drift apart, and
/// `MainChartCanvas`, which does not know the window, is not evaluated again. The gestures belong to this shell and so work
/// the same over all panes: a one-finger drag pans (with momentum), two fingers zoom, a double tap followed by a vertical
/// drag zooms one-handed, and a resting finger inspects.
struct MainChartView: View {
    var geo: GeometryProxy
    /// Height allocated to the chart stack by the Home layout (the flexible
    /// remainder after the fixed zones).
    var chartHeight: CGFloat
    var units: GlucoseUnits
    var highGlucose: Decimal
    var lowGlucose: Decimal
    var currentGlucoseTarget: Decimal
    var glucoseColorScheme: GlucoseColorScheme
    var displayXgridLines: Bool
    var displayYgridLines: Bool
    var showGlucoseEpisodes: Bool
    var thresholdLines: Bool
    /// Width of the display cutout the viewport's leading edge runs under, in points.
    /// Landscape draws the chart under the sensor housing; this is what lets the user pan
    /// the domain's first reading back out from behind it. Zero everywhere else.
    var leadingInset: CGFloat = 0
    /// The same, for the trailing edge. Everything pinned there — the y-axis labels, the
    /// return-to-now button, the domain's last reading — is pushed clear of the cutout by
    /// this much. Zero unless the phone is turned so the pill lands on that side.
    var trailingInset: CGFloat = 0
    var state: Home.StateModel

    /// Date under the user's finger while inspecting, else nil. Owned by Home so the
    /// readout can take over the meal slot; the chart only writes it.
    @Binding var selection: Date?

    @State var mainChartHasInitialized = false

    // MARK: - Continuous zoom / pan state

    /// Length of the visible x-axis window in seconds.
    @State var visibleSeconds: TimeInterval = MainChartHelper.Config.defaultVisibleSeconds

    /// Date at the leading (left) edge of the visible window.
    @State var scrollPosition = Date.now
        .addingTimeInterval(-MainChartHelper.Config.defaultVisibleSeconds)

    /// Which gesture is driving the zoom right now, or nil when none is. Both zoom through `zoom(to:)`, so this is the only
    /// thing that distinguishes them, and what the pan branch reads to know the touch is not its own.
    @State private var zoomSource: ZoomSource?

    /// Captured at pinch start so the zoom stays anchored under the pinch centroid.
    @State private var pinchAnchor: (
        visibleAtStart: TimeInterval,
        anchorDate: Date,
        anchorFraction: CGFloat
    )?

    /// Leading edge captured when a one-finger drag transitions from inspecting to panning.
    @State private var panBaseline: Date?

    /// True once a held press has engaged inspect; from then on finger movement scrubs
    /// the selection instead of panning, until the finger lifts.
    @State private var isInspectLatched = false

    /// Whether the touch currently down has been part of a pinch. A pinch consumes the
    /// whole touch: see the guard in `panAndInspectGesture`.
    @State private var touchWasPinching = false

    /// Whether the touch currently down has been an inspect. Outlives `isInspectLatched` until the
    /// next touch lands, since the drag gesture can report this touch only as it lifts.
    @State private var touchWasInspecting = false

    /// When and where the last clean tap lifted (no pan, no pinch, no inspect). A touch
    /// landing soon after and close by is the second tap of a double tap, which is what
    /// arms the drag zoom — `DragGesture` is the only recognizer that sees touch-down, so
    /// the double tap has to be reconstructed from its events.
    @State private var lastTapEnd: (time: Date, uptime: TimeInterval, location: CGPoint)?

    /// The touch currently down is the second tap of a double tap: it neither pans nor
    /// inspects, it either lifts (the tap recognizer cycles the presets) or travels (the
    /// drag zoom engages).
    @State private var doubleTapCandidate = false

    /// Where the touch currently being tracked began. `DragGesture` holds `startLocation`
    /// fixed for the life of one drag, so a change of it is the one reliable signal that a
    /// *new* touch has started — which is what the per-touch state has to be reset on.
    @State private var touchStartLocation: CGPoint?

    /// Most recent location of the finger resting on the chart, for the edge auto-pan.
    @State private var lastTouchLocation: CGPoint?

    /// When the current touch landed, in seconds since boot.
    @State private var touchDownUptime: TimeInterval = 0

    /// Holds back an inspect on the second tap of a double tap, see `handleHold`.
    @State private var inspectHoldTask: Task<Void, Never>?

    /// Drives post-flick deceleration; cancelled by any new touch or data-driven scroll.
    @State private var momentumTask: Task<Void, Never>?

    /// Auto-pans the chart while a scrubbing finger rests in the viewport's edge zones.
    @State private var edgePanTask: Task<Void, Never>?

    /// Measured width of the pinned y-axis label column, published by `StaticYAxisChart`.
    /// Drives `trailingOverscan`, so the domain edge clears the labels exactly.
    @State private var labelGutterWidth: CGFloat = 0

    /// Measured width of the scrub's time label, so it can be kept inside the viewport
    /// when the selection is near an edge.
    @State private var selectionTimeLabelWidth: CGFloat = 0

    /// Measured width of the widest x-axis time label. Zero until the strip has laid out
    /// once. Sets how far past the viewport edge marks are still laid out, so a label can
    /// travel fully off screen instead of vanishing mid-stride.
    @State private var axisLabelWidth: CGFloat = 0

    /// Measured height of an x-axis time label. Zero until the strip has laid out once.
    /// Measured rather than assumed: the labels are ordinary `.footnote` text, so their
    /// height follows Dynamic Type and the script the app is localized into, and a fixed
    /// number would clip them at accessibility sizes.
    @State private var axisLabelHeight: CGFloat = 0

    var body: some View {
        AnimatedViewport(viewport: viewport) { chartStack($0) }
            .animatesOnlyGlides()
            // The full zone: the panes fill all of it but the bottom strip, which carries
            // the x-axis labels.
            .frame(width: viewportWidth, height: chartHeight, alignment: .topLeading)
            .clipped()
            .background(ChartHoldReader(onTouchDown: handleTouchDown, onHold: handleHold))
            .onPreferenceChange(YAxisLabelGutterKey.self) { width in
                let isFirstMeasurement = labelGutterWidth == 0
                guard width > 0, abs(width - labelGutterWidth) > 0.5 else { return }
                labelGutterWidth = width
                // `onAppear` has already anchored using the fallback by the time this lands.
                // Re-anchor once so the forecast sits flush immediately instead of after the
                // next glucose tick; later changes just take effect on the next re-anchor, so
                // a mid-session measurement can never yank a chart the user has panned.
                if isFirstMeasurement {
                    scrollToTrailingEdge()
                }
            }
            // Only ever grows into a real measurement: the pill is gone between scrubs, and
            // letting the preference fall back to zero then would pop the next one into place
            // uncentered for a frame.
            .onPreferenceChange(SelectionTimeLabelWidthKey.self) { if $0 > 0 { selectionTimeLabelWidth = $0 } }
            .onPreferenceChange(AxisLabelHeightKey.self) { if $0 > 0 { axisLabelHeight = $0 } }
            .onPreferenceChange(AxisLabelWidthKey.self) { if $0 > 0 { axisLabelWidth = $0 } }
            .contentShape(Rectangle())
            .simultaneousGesture(panAndInspectGesture)
            .simultaneousGesture(magnifyGesture)
            // Overlaid after the gestures so its tap wins over the pan/inspect recognizer.
            .overlay(alignment: .bottomTrailing) { scrollToNowButton }
            .onDisappear {
                momentumTask?.cancel()
                inspectHoldTask?.cancel()
                edgePanTask?.cancel()
                if isDoubleTapZooming { endDoubleTapZoom() }
            }
            .onChange(of: visibleSeconds) { old, new in
                state.chartVisibleHours = new / 3600
                // The peak labels' granularity follows the zoom, in bands.
                guard MainChartHelper.peakWindowHours(visibleHours: old / 3600)
                    != MainChartHelper.peakWindowHours(visibleHours: new / 3600) else { return }
                state.updateGlucosePeaks()
            }
            .onChange(of: state.glucoseFromPersistence.last?.glucose) {
                state.updateStartEndMarkers()
                scrollToTrailingEdge()
            }
            .onChange(of: state.enactedAndNonEnactedDeterminations.first?.deliverAt) {
                // The forward offset is anchored to this determination, so a new loop moves the
                // domain's trailing edge even when the forecast is the same length as before.
                state.updateStartEndMarkers()
                scrollToTrailingEdge()
            }
            .onChange(of: state.forecastDisplayType) {
                // Cone and lines have different horizons — the band stops at the shortest curve,
                // the lines run to the longest — so switching resizes the domain.
                state.updateStartEndMarkers()
                scrollToTrailingEdge()
            }
            .onChange(of: units) {
                // TODO: - Refactor this to only update the Y Axis Scale
                state.setupGlucoseArray()
            }
            .onAppear {
                if !mainChartHasInitialized {
                    state.updateStartEndMarkers()
                    scrollToTrailingEdge()
                    mainChartHasInitialized = true
                }
            }
            // The chart is a custom gesture canvas VoiceOver cannot explore; give it a
            // spoken summary and the glucose curve as an audio graph.
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(chartAccessibilitySummary))
            .accessibilityChartDescriptor(GlucoseAudioGraph(dots: state.glucoseDots, window: viewport.domain(), units: units))
            .accessibilityScrollAction(scrollByPage)
    }

    /// VoiceOver's three-finger swipe: one window earlier or later, and says which time is on screen then.
    private func scrollByPage(_ edge: Edge) {
        // The edge the content moves to: a swipe to the left, or "next page", is `.leading`.
        guard edge == .leading || edge == .trailing else { return }
        momentumTask?.cancel()
        scrollPosition = clampedLeadingEdge(
            scrollPosition
                .addingTimeInterval(edge == .leading ? visibleSeconds : -visibleSeconds)
        )
        let format = Date.FormatStyle().weekday(.wide).hour().minute()
        let end = scrollPosition.addingTimeInterval(visibleSeconds)
        AccessibilityNotification.PageScrolled("\(scrollPosition.formatted(format)) – \(end.formatted(format))").post()
    }

    /// Spoken summary of the visible glucose: latest value and the min–max range.
    private var chartAccessibilitySummary: String {
        let visible = MainChartHelper.windowSlice(
            state.glucoseFromPersistence,
            from: scrollPosition,
            through: scrollPosition.addingTimeInterval(visibleSeconds),
            ascendingInput: true,
            date: \.date
        )
        let sample = visible.isEmpty ? state.glucoseFromPersistence : visible
        guard let latest = state.glucoseFromPersistence.last else {
            return String(localized: "Glucose chart, no data", comment: "Accessibility: empty chart")
        }
        let unitLabel = units.spokenValue
        func format(_ value: Int16) -> String {
            Decimal(value).formatted(for: units)
        }
        let latestString = format(latest.glucose)
        let values = sample.map(\.glucose)
        if let low = values.min(), let high = values.max(), low != high {
            return String(
                localized: "Glucose chart. Latest \(latestString) \(unitLabel). Visible range \(format(low)) to \(format(high)).",
                comment: "Accessibility: chart summary with range"
            )
        }
        return String(
            localized: "Glucose chart. Latest \(latestString) \(unitLabel).",
            comment: "Accessibility: chart summary"
        )
    }
}

/// The same readings as the spoken summary: those on screen, or all of them if there are none.
private struct GlucoseAudioGraph: AXChartDescriptorRepresentable {
    let dots: [GlucoseDot]
    let window: ClosedRange<Date>
    let units: GlucoseUnits

    /// Only called while VoiceOver is on.
    func makeChartDescriptor() -> AXChartDescriptor {
        let visible = MainChartHelper.windowSlice(
            dots,
            from: window.lowerBound,
            through: window.upperBound,
            ascendingInput: true,
            date: { $0.date }
        )
        let shown = visible.isEmpty ? dots : Array(visible)
        let times = shown.map(\.date.timeIntervalSinceReferenceDate)
        let values = shown.map { NSDecimalNumber(decimal: $0.value).doubleValue }
        let (units, title) = (units, String(localized: "Glucose"))
        return AXChartDescriptor(
            title: title,
            summary: nil,
            xAxis: AXNumericDataAxisDescriptor(
                title: String(localized: "Time"), range: Self.range(times), gridlinePositions: []
            ) { Date(timeIntervalSinceReferenceDate: $0).formatted(date: .omitted, time: .shortened) },
            yAxis: AXNumericDataAxisDescriptor(title: title, range: Self.range(values), gridlinePositions: []) {
                $0.formatted(.number.precision(.fractionLength(units == .mgdL ? 0 : 1))) + " " + units.spokenValue
            },
            series: [AXDataSeriesDescriptor(
                name: title,
                isContinuous: true,
                dataPoints: zip(times, values).map { AXDataPoint(x: $0, y: $1) }
            )]
        )
    }

    /// Never empty: a flat curve would leave the tones no range.
    private static func range(_ values: [Double]) -> ClosedRange<Double> {
        let low = values.min() ?? 0, high = values.max() ?? 0
        return low ... max(high, low + 1)
    }

    /// SwiftUI keeps the descriptor and hands it back when the readings or the window have changed.
    func updateChartDescriptor(_ descriptor: AXChartDescriptor) {
        let new = makeChartDescriptor()
        (descriptor.xAxis, descriptor.yAxis, descriptor.series) = (new.xAxis, new.yAxis, new.series)
    }
}

// MARK: - Layout metrics

extension MainChartView {
    private var viewportWidth: CGFloat { max(geo.size.width, 1) }

    /// Height of the x-axis label strip below the panes: one label, plus the gap that
    /// keeps it off the plot. Derived from the label's own measured height, so it grows
    /// with Dynamic Type instead of clipping.
    ///
    /// Capped, because a strip is only ever the footer of a chart: at the largest
    /// accessibility sizes an uncapped label would eat the pane it belongs to. Past the
    /// cap the labels clip rather than the chart collapsing — the lesser of the two.
    var axisStripHeight: CGFloat {
        let label = axisLabelHeight > 0 ? axisLabelHeight : MainChartHelper.Config.estimatedXAxisLabelHeight
        return min(label + MainChartHelper.Config.xAxisLabelTopGap, chartHeight * 0.25)
    }

    /// What the three panes have to share: the zone, less the label strip.
    var chartStackHeight: CGFloat { max(chartHeight - axisStripHeight, 1) }

    // Pane splits of the chart's own allocation, preserving the proportions
    // of the previous screen-height fractions (0.05 / 0.33 / 0.12 = 10% /
    // 66% / 24% of the 50% chart block).
    var basalHeight: CGFloat { chartStackHeight * 0.10 }
    var mainHeight: CGFloat { chartStackHeight * 0.66 - modeBandHeight }
    /// Boost's band, between the glucose and COB/IOB panes, taken from the glucose pane; Boost active only. Two rows of
    /// 16 pt, activity above meal phase, 2 pt apart.
    var modeBandHeight: CGFloat { state.showsBoostModeBand ? 34 : 0 }
    var cobIobHeight: CGFloat { chartStackHeight * 0.24 }

    /// The slice of time on screen.
    var viewport: ChartViewport {
        ChartViewport(visibleStart: scrollPosition, visibleSeconds: visibleSeconds, viewportWidth: viewportWidth)
    }

    /// Glucose y-domain padded above and below so values at the data extremes (and the carb
    /// markers `TreatmentsView` pins to the old baseline) render fully instead of straddling the
    /// plot edge. Also gives the plot visual breathing room at top and bottom.
    var paddedGlucoseYDomain: ClosedRange<Decimal> {
        let padding: Decimal = 25 // mg/dL
        let lower = state.minYAxisValue - padding
        let upper = state.maxYAxisValue + padding
        return units == .mgdL ? lower ... upper : lower.asMmolL ... upper.asMmolL
    }
}

// MARK: - Selection lookup (the panes know nothing about the selection)

extension MainChartView {
    var selectedGlucose: GlucoseStored? {
        guard let selection = selection else { return nil }
        return ChartSelectionLookup.glucose(at: selection, in: state.glucoseFromPersistence)
    }

    /// COB, IOB and ISF all read off the one determination nearest the selection.
    var selectedDetermination: OrefDetermination? {
        guard let selection = selection else { return nil }
        return ChartSelectionLookup.determination(at: selection, in: state.enactedAndNonEnactedDeterminations)
    }
}

// MARK: - The stack

extension MainChartView {
    private var stackHeight: CGFloat { basalHeight + mainHeight + modeBandHeight + cobIobHeight }

    /// Everything that depends on the visible window, for one frame of it.
    private func chartStack(_ viewport: ChartViewport) -> some View {
        let panes = viewport.widened(by: MainChartHelper.Config.chartOverscan)

        return ZStack(alignment: .topLeading) {
            MainChartCanvas(
                state: state,
                units: units,
                highGlucose: highGlucose,
                lowGlucose: lowGlucose,
                currentGlucoseTarget: currentGlucoseTarget,
                glucoseColorScheme: glucoseColorScheme,
                displayXgridLines: displayXgridLines,
                displayYgridLines: displayYgridLines,
                showGlucoseEpisodes: showGlucoseEpisodes,
                thresholdLines: thresholdLines,
                strideHours: MainChartHelper.xAxisStrideHours(visibleSeconds: visibleSeconds),
                visibleGapSeconds: visibleGapSeconds,
                basalHeight: basalHeight,
                mainHeight: mainHeight,
                modeBandHeight: modeBandHeight,
                cobIobHeight: cobIobHeight,
                glucoseYDomain: paddedGlucoseYDomain
            )
            .equatable()
            .modifier(PanePlacement(panes: panes, viewport: viewport))
            // Only what scrolls fades out, see `scrolledBackMask`; everything below stays at full strength.
            .frame(height: chartHeight, alignment: .topLeading)
            .mask(alignment: .topLeading) { scrolledBackMask(viewport) }

            // The pinned y-axis labels of the glucose pane.
            StaticYAxisChart(
                yDomain: paddedGlucoseYDomain,
                units: units,
                displayYgridLines: displayYgridLines
            )
            .equatable()
            .frame(height: mainHeight)
            // Keep the axis labels off the screen edge — and off the cutout, when the
            // phone is turned so that the pill sits on this side.
            .padding(.trailing, MainChartHelper.Config.yAxisLabelInset + trailingInset)
            .padding(.top, basalHeight)

            xAxisStrip(viewport)

            // Above the axis labels: a badge marks a specific reading, so it wins every overlap but the scrub's.
            peakLabels(panes)
                .modifier(PanePlacement(panes: panes, viewport: viewport))

            selectionMarks
                .modifier(PanePlacement(panes: panes, viewport: viewport))
        }
        .frame(width: viewportWidth, height: chartHeight, alignment: .topLeading)
        .allowsHitTesting(false)
    }

    /// How long a gap between two basal bars has to be to show: about a point wide. In powers of two, so that zooming
    /// changes it a few times rather than on every frame.
    private var visibleGapSeconds: TimeInterval {
        pow(2, log2(max(viewport.secondsPerPoint, 1)).rounded())
    }

    /// Peak and nadir badges.
    @ViewBuilder private func peakLabels(_ panes: ChartViewport) -> some View {
        if state.showGlucosePeaks {
            let yDomain = paddedGlucoseYDomain
            Chart {
                // a chart needs content; what is drawn here is the overlay
                RuleMark(y: .value("Bottom", yDomain.lowerBound)).foregroundStyle(Color.clear)
            }
            .metalChartYScale(domain: yDomain)
            .metalChartXAxis(.hidden)
            .metalChartYAxis(.hidden)
            .metalChartOverlay { proxy in
                PeakLabelsOverlay(
                    peaks: state.glucosePeaks,
                    glucoseData: state.glucoseDots,
                    insulinData: state.insulinFromPersistence,
                    carbData: state.carbsFromPersistence,
                    fpuData: state.fpusFromPersistence,
                    fpuBaseline: units == .mgdL ? state.minYAxisValue : state.minYAxisValue.asMmolL,
                    units: units,
                    highGlucose: highGlucose,
                    lowGlucose: lowGlucose,
                    glucoseColorScheme: glucoseColorScheme,
                    currentGlucoseTarget: currentGlucoseTarget,
                    viewport: panes,
                    yPosition: { proxy.position(forY: yDomain.clamp($0)) ?? 0 },
                    bolusDisplayThreshold: state.bolusDisplayThreshold,
                    smbBolusDisplayCutoff: state.smbBolusDisplayCutoff
                )
            }
            .frame(height: mainHeight)
            .padding(.top, basalHeight)
        }
    }

    /// The rule through all panes and the selected values on it. The readout itself is drawn by Home in the meal slot
    /// (`ChartSelectionRow`), never over the chart.
    ///
    /// The bottom pane's dots sit at the glucose reading's time, like the rule, not at the determination's own: the two
    /// can be 150 s apart, and at tight zoom the dots would visibly float off the rule.
    @ViewBuilder private var selectionMarks: some View {
        if let selectedGlucose, let date = selectedGlucose.date {
            // Every access searches the determinations again.
            let determination = selectedDetermination
            let yDomain = paddedGlucoseYDomain
            let mgdl = Decimal(selectedGlucose.glucose)
            let cobIobDomain = MainChartHelper.cobIobYDomain(
                minCob: state.minValueCobChart,
                maxCob: state.maxValueCobChart,
                minIob: state.minValueIobChart,
                maxIob: state.maxValueIobChart,
                minIsf: state.minValueIsfChart,
                maxIsf: state.maxValueIsfChart
            )

            ZStack(alignment: .topLeading) {
                Chart {
                    RuleMark(x: .value("Time", date))
                        .lineStyle(.init(lineWidth: 2))
                        .foregroundStyle(Color.tabBar)
                }
                .frame(height: stackHeight)

                Chart {
                    selectionDot(
                        at: date,
                        value: yDomain.clamp(units == .mgdL ? mgdl : mgdl.asMmolL),
                        color: selectionMarkColor(
                            for: selectedGlucose,
                            highGlucose: highGlucose,
                            lowGlucose: lowGlucose,
                            currentGlucoseTarget: currentGlucoseTarget,
                            glucoseColorScheme: glucoseColorScheme
                        )
                    )
                }
                .metalChartYScale(domain: yDomain)
                .frame(height: mainHeight)
                .padding(.top, basalHeight)

                if let determination {
                    Chart {
                        selectionDot(at: date, value: Double(determination.cob), color: Color.orange.opacity(0.8))
                        selectionDot(
                            at: date,
                            value: MainChartHelper.scaledIobAmount(determination.iob?.doubleValue ?? 0),
                            color: Color.darkerBlue.opacity(0.8)
                        )
                        if let isf = determination.insulinSensitivity?.doubleValue {
                            selectionDot(at: date, value: isf, color: Color.white.opacity(0.8))
                        }
                    }
                    .metalChartYScale(domain: cobIobDomain)
                    .frame(height: cobIobHeight)
                    .padding(.top, basalHeight + mainHeight + modeBandHeight)
                }
            }
            .metalChartXAxis(.hidden)
            .metalChartYAxis(.hidden)
        }
    }

    @ChartContentBuilder private func selectionDot<Value: Plottable>(
        at date: Date,
        value: Value,
        color: Color
    ) -> some ChartContent {
        PointMark(x: .value("Time", date), y: .value("Value", value))
            .symbolSize(CGSize(width: 15, height: 15))
            .foregroundStyle(color)
        PointMark(x: .value("Time", date), y: .value("Value", value))
            .symbolSize(CGSize(width: 6, height: 6))
            .foregroundStyle(Color.primary)
    }

    /// True while the visible window sits entirely in the past, i.e. "now" is off to the
    /// right. Drives both the trailing fade and the return-to-now button.
    private var isScrolledBack: Bool {
        Date.now.timeIntervalSince(scrollPosition.addingTimeInterval(visibleSeconds)) > 0
    }

    /// Jumps back to the trailing edge. Only offered while scrolled into the past, so it
    /// never covers the chart during normal use.
    @ViewBuilder private var scrollToNowButton: some View {
        if isScrolledBack {
            ChartOverlayButton(systemImage: "arrow.right") {
                var glide = Transaction(animation: .easeOut(duration: 0.25))
                glide.glidesChart = true
                withTransaction(glide) { scrollToTrailingEdge() }
            }
            // Stacked directly above the chart's info button, which `HomeRootView` overlays
            // on this same box: 32pt tall, sitting 16pt off the bottom (6pt padding + 10pt
            // offset) at a 16pt trailing inset. Keep these in sync with `chartInfoButton`.
            .padding(.trailing, 16 + trailingInset)
            .padding(.bottom, 56)
            .accessibilityLabel("Jump to now")
            .transition(.opacity)
        }
    }

    /// Fades the chart out at its trailing edge whenever "now" is scrolled off-screen.
    ///
    /// Without it, yesterday's 2 am and today's 2 am are visually indistinguishable; the fade
    /// signals "you are looking at the past — newer data lies this way". It ramps in over the
    /// first 30 min of scroll-back so it doesn't pop at the boundary, and stops short of
    /// erasing the edge outright: enough alpha is left that the curve is still followable into
    /// it, so this reads as the data thinning out rather than as a hole in the chart.
    ///
    /// It also ends the panes where the chart's domain ends, so that no threshold or target line runs on under the pinned
    /// axis labels.
    private func scrolledBackMask(_ viewport: ChartViewport) -> some View {
        let domainStart = max(viewport.x(for: state.startMarker), 0)
        let domainEnd = min(viewport.x(for: state.endMarker), viewportWidth)
        let trailingEdge = scrollPosition.addingTimeInterval(visibleSeconds)
        let secondsBehindNow = Date.now.timeIntervalSince(trailingEdge)
        let strength = isScrolledBack ? min(1.0, secondsBehindNow / 1800) : 0
        // Opaque everywhere but the last `fadeWidth`, so the gradient is expressed in stops on
        // one full-width layer: two stacked layers cannot work, since a translucent white over
        // an opaque one still masks nothing.
        let fadeStart = max(0, viewportWidth - Self.fadeWidth) / max(viewportWidth, 1)

        return LinearGradient(
            stops: [
                .init(color: .white, location: 0),
                .init(color: .white, location: fadeStart),
                .init(color: .white.opacity(1 - 0.8 * strength), location: 1)
            ],
            startPoint: .leading,
            endPoint: .trailing
        )
        .frame(width: viewportWidth, height: chartHeight)
        .clipShape(Path(CGRect(x: domainStart, y: 0, width: max(domainEnd - domainStart, 0), height: chartHeight)))
    }

    /// Width of the trailing fade.
    private static let fadeWidth: CGFloat = 120
}

/// Puts a chart that is wider than the viewport by the overscan in its place, and gives it the visible window.
private struct PanePlacement: ViewModifier {
    let panes: ChartViewport
    let viewport: ChartViewport

    func body(content: Content) -> some View {
        content
            .metalChartXScale(domain: panes.domain())
            .frame(width: panes.viewportWidth)
            .offset(x: (viewport.viewportWidth - panes.viewportWidth) / 2)
            .frame(width: viewport.viewportWidth, alignment: .leading)
    }
}

// MARK: - X-axis strip (hour labels / scrub time)

/// Width of the scrub's time label, reported up to the shell so it can be clamped inside
/// the viewport. Zero (no label on screen) never overwrites a real measurement.
private struct SelectionTimeLabelWidthKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        let next = nextValue()
        if next != 0 { value = next }
    }
}

/// Height of an x-axis time label at the current type size, reported up to the shell,
/// which sizes the strip — and with it the panes above — from it.
private struct AxisLabelHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

/// Width of the widest x-axis time label, from the same template — a `ZStack` takes the
/// size of its largest child, so measuring it measures the widest form.
private struct AxisLabelWidthKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

extension MainChartView {
    /// The time strip under the COB/IOB plot.
    ///
    /// It has two states, and only ever one of them: the hour labels of the visible
    /// window, or — for as long as a scrub is live — the selected reading's own time,
    /// travelling with the indicator. The x axis is where time is read on this chart, so a
    /// scrub answers "when?" in that same place instead of on a card elsewhere; and with
    /// the hour labels gone for the duration, the moving label has the strip to itself and
    /// cannot collide with them.
    ///
    /// Not the pane's axis, whose labels could not make way for the scrub's.
    private func xAxisStrip(_ viewport: ChartViewport) -> some View {
        let isScrubbing = selection != nil
        let labelHeight = axisStripHeight - MainChartHelper.Config.xAxisLabelTopGap
        let labelY = stackHeight + MainChartHelper.Config.xAxisLabelTopGap + labelHeight / 2

        return ZStack(alignment: .topLeading) {
            axisLabelTemplate

            HourAxisLabels(
                viewport: viewport,
                labelY: labelY,
                labelWidth: axisLabelWidth
            )
            .opacity(isScrubbing ? 0 : 1)
            .animation(.easeInOut(duration: 0.2), value: isScrubbing)

            selectionTimeLabel(viewport, y: labelY)
        }
        .frame(width: viewportWidth, height: chartHeight, alignment: .topLeading)
    }

    /// Laid out but never drawn: this is what the strip's height is measured from. A
    /// template rather than one of the real labels, so the measurement holds even at a
    /// zoom or scroll position that puts no hour mark on screen, and doesn't change as
    /// labels come and go. Both label forms are stacked, so the taller one wins in any
    /// locale.
    @ViewBuilder private var axisLabelTemplate: some View {
        ZStack {
            HourAxisLabel(date: Self.labelTemplateDate)
            HourAxisLabel(date: Self.dayLabelTemplateDate)
        }
        .background {
            GeometryReader { geo in
                Color.clear
                    .preference(key: AxisLabelHeightKey.self, value: geo.size.height)
                    .preference(key: AxisLabelWidthKey.self, value: geo.size.width)
            }
        }
        .opacity(0)
        .accessibilityHidden(true)
    }

    /// A non-midnight and a midnight date, for the two forms `HourAxisLabel` can take.
    private static let labelTemplateDate = Calendar.current
        .date(from: DateComponents(year: 2000, month: 1, day: 1, hour: 22)) ?? .distantPast
    private static let dayLabelTemplateDate = Calendar.current
        .date(from: DateComponents(year: 2000, month: 1, day: 1, hour: 0)) ?? .distantPast

    /// The selection's time: the same axis label the hours use, just showing the scrub's
    /// own time and moving with the indicator. No container — it belongs to the axis, not
    /// to the readout, and a chip here would read as a second floating card.
    ///
    /// Bold is the only difference from an hour label, so it is legible as the live value
    /// while it has the strip to itself. Near a viewport edge it slides just far enough to
    /// stay whole: the label is the one part of the readout that must never be half-cut.
    @ViewBuilder private func selectionTimeLabel(_ viewport: ChartViewport, y: CGFloat) -> some View {
        if let selectedGlucose, let selectionDate = selectedGlucose.date {
            let x = viewport.x(for: selectionDate)
            if x >= 0, x <= viewportWidth {
                let halfWidth = selectionTimeLabelWidth / 2
                Text(selectionDate.formatted(.dateTime.hour().minute(.twoDigits)))
                    .font(.footnote).bold()
                    // equal-width digits: the label is re-centred on every scrub step, and
                    // proportional digits would make it breathe as the minutes run
                    .monospacedDigit()
                    .lineLimit(1)
                    .foregroundStyle(Color.primary)
                    .fixedSize()
                    .background {
                        GeometryReader { geo in
                            Color.clear.preference(key: SelectionTimeLabelWidthKey.self, value: geo.size.width)
                        }
                    }
                    .position(x: min(max(x, halfWidth), viewportWidth - halfWidth), y: y)
            }
        }
    }
}

/// The hour labels of the x-axis strip.
private struct HourAxisLabels: View {
    let viewport: ChartViewport

    /// Centre line of the label strip, measured by the shell.
    let labelY: CGFloat

    /// Measured width of the widest label form, from the shell's template. Only the
    /// overscan uses it.
    let labelWidth: CGFloat

    var body: some View {
        ForEach(hourMarks, id: \.self) { date in
            HourAxisLabel(date: date)
                .position(x: viewport.x(for: date), y: labelY)
        }
    }

    /// How far past each viewport edge hour marks are still laid out: exactly far enough
    /// for a label to clear the edge completely, and no further.
    ///
    /// A label is centred on its mark, so it is fully off screen only once the mark itself
    /// is half a label past the edge. Anything less and the label winks out of existence
    /// mid-stride instead of travelling off; anything more is laid out for nothing. Half
    /// the *measured* widest label — the midnight form, "TUE 07" — plus a point of slack
    /// for the rounding SwiftUI does when it positions it.
    ///
    /// The fallback only covers the frame or two before the template has been measured.
    private var overscanPoints: CGFloat {
        (labelWidth > 0 ? labelWidth : 56) / 2 + 1
    }

    /// Hour marks for the visible window plus that overscan.
    private var hourMarks: [Date] {
        MainChartHelper.hourAxisMarks(
            over: viewport.domain(margin: overscanPoints),
            calendar: calendar,
            strideHours: MainChartHelper.xAxisStrideHours(visibleSeconds: viewport.visibleSeconds)
        )
    }
}

/// One x-axis time label. Midnight ticks carry the day ("TUE 07") so panned-back history
/// stays unambiguous; all other ticks show the hour.
///
/// Shared by the labels themselves and by the shell's hidden measuring template, so the
/// strip can never be sized from anything but the type actually drawn in it.
private struct HourAxisLabel: View {
    let date: Date

    var body: some View {
        if calendar.component(.hour, from: date) == 0 {
            Text(date.formatted(.dateTime.weekday(.abbreviated).day(.twoDigits)).uppercased())
                .font(.footnote).bold()
                .foregroundStyle(Color.primary)
                .fixedSize()
        } else {
            Text(date.formatted(.dateTime.hour(.defaultDigits(amPM: .narrow))))
                .font(.footnote)
                .foregroundStyle(Color.primary)
                .fixedSize()
        }
    }
}

// MARK: - Zoom / pan / inspect gesture handling

extension MainChartView {
    /// Which gesture currently owns the zoom, if any. The drag zoom borrows the
    /// pinch's anchor, so `pinchAnchor != nil` cannot answer this: it is true for
    /// both. Asking the source directly is what lets the two be told apart.
    private var isPinching: Bool { zoomSource == .pinch }
    private var isDoubleTapZooming: Bool { zoomSource == .dragAfterDoubleTap }

    /// Converts a horizontal translation (pt) into a time delta within the visible window.
    private func timeDelta(forTranslation dx: CGFloat) -> TimeInterval {
        TimeInterval(dx / viewportWidth) * visibleSeconds
    }

    /// Keeps domain-edge content clear of the pinned y-axis labels.
    ///
    /// Converted from points to chart-time at the viewport's current scale, so the clearance
    /// is exactly as wide as the labels at every zoom level and on every device. Since
    /// `endMarker` now ends exactly at the forecast, this is the gap the last forecast point
    /// sits flush against. Falls back to the fraction until the first measurement arrives.
    private var trailingOverscan: TimeInterval {
        let measured = labelGutterWidth + MainChartHelper.Config.yAxisLabelInset + trailingInset
        let gutterPoints = labelGutterWidth > 0
            ? measured
            : viewportWidth * MainChartHelper.Config.labelGutterFraction + trailingInset
        return TimeInterval(gutterPoints / viewportWidth) * visibleSeconds
    }

    /// Cycles the zoom presets, anchored under the tap: the date the user tapped stays at
    /// the same screen position, exactly like a pinch centroid.
    ///
    /// Called only from the drag recognizer's `onEnded`, which is the one place that knows
    /// the touch was a second tap that neither travelled, panned nor inspected. A separate
    /// `SpatialTapGesture` used to do this and could not be told any of that — it fires on
    /// lift however long the finger rested — so the two had to be kept apart by timestamp.
    private func cycleZoomPreset(atViewportX x: CGFloat) {
        let presets = MainChartHelper.Config.zoomPresets
        let next = presets.first(where: { $0 > visibleSeconds + 1 }) ?? presets[0]
        let fraction = min(max(x / viewportWidth, 0), 1)
        let anchorDate = scrollPosition.addingTimeInterval(visibleSeconds * TimeInterval(fraction))
        momentumTask?.cancel()
        visibleSeconds = next
        scrollPosition = clampedLeadingEdge(anchorDate.addingTimeInterval(-next * TimeInterval(fraction)))
    }

    /// Mirror of `trailingOverscan` for the leading edge: keeps domain-start content clear of
    /// the display cutout the chart runs under in landscape, converted to chart-time at the
    /// viewport's current scale so the clearance is exactly as wide as the housing at every
    /// zoom level. Zero when there is no cutout, which is every other layout.
    private var leadingOverscan: TimeInterval {
        guard leadingInset > 0 else { return 0 }
        return TimeInterval(leadingInset / viewportWidth) * visibleSeconds
    }

    /// Clamps a proposed leading edge so the visible window never leaves the chart's domain.
    private func clampedLeadingEdge(_ proposed: Date) -> Date {
        let earliest = state.startMarker.addingTimeInterval(-leadingOverscan)
        let latest = state.endMarker.addingTimeInterval(trailingOverscan - visibleSeconds)
        return min(max(proposed, earliest), max(earliest, latest))
    }

    /// Anchors the visible window so the current reading stays on-screen at any zoom.
    private func scrollToTrailingEdge() {
        // Never yank the chart out from under an active gesture (pan, pinch, or an
        // in-progress inspect/scrub); the next data tick after the gesture ends will
        // re-anchor to trailing as before.
        guard !isPinching, panBaseline == nil, !isInspectLatched else { return }
        momentumTask?.cancel()
        // Wide zoom keeps the forecast-anchored framing; tighter zoom (where anchoring to
        // endMarker pushed `now` off the left) re-anchors to `now` plus a proportional peek.
        let forecastAnchoredTrailing = state.endMarker.addingTimeInterval(trailingOverscan)
        let nowAnchoredTrailing = Date.now
            .addingTimeInterval(visibleSeconds * MainChartHelper.Config.followForecastPeekFraction)
        let trailingEdge = min(forecastAnchoredTrailing, nowAnchoredTrailing)
        scrollPosition = clampedLeadingEdge(trailingEdge.addingTimeInterval(-visibleSeconds))
    }

    /// One-finger gesture: movement pans (with momentum on release). A press held in place is
    /// `ChartHoldReader`'s: it latches into inspect and scrubs until the finger lifts.
    private var panAndInspectGesture: some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                momentumTask?.cancel()
                // A live drag zoom owns the whole touch: this recognizer is the one
                // driving it, so it feeds the zoom and nothing below runs.
                if isDoubleTapZooming {
                    updateDoubleTapZoom(translationY: value.translation.height)
                    return
                }
                guard !isPinching else {
                    inspectHoldTask?.cancel()
                    edgePanTask?.cancel()
                    if selection != nil { selection = nil }
                    panBaseline = nil
                    isInspectLatched = false
                    touchWasPinching = true
                    return
                }
                // First frame of a new touch: reset everything the last one left behind.
                //
                // This has to key off `startLocation` rather than `onEnded` having run,
                // because a drag that is *cancelled* never delivers `onEnded` — and that is
                // exactly what happens to this one when a second finger lands and the pinch
                // takes over. Its `panBaseline` then survives the gesture, and the next
                // touch, however still, fails the `panBaseline == nil` test below, takes the
                // pan branch, and snaps `scrollPosition` straight to that stale baseline.
                // That is the jump: tap once after a pinch and the chart teleports to
                // wherever the pan before the pinch had been heading.
                if touchStartLocation != value.startLocation {
                    touchStartLocation = value.startLocation
                    panBaseline = nil
                    touchWasPinching = false
                    // Second tap of a double tap: this touch is reserved for the zoom, so it
                    // does not pan — lifting it cycles the presets, travelling engages the
                    // drag zoom.
                    doubleTapCandidate = isSecondTap(value)
                }

                // A touch that has been part of a pinch is spent. Lifting one finger ends the
                // magnify gesture but leaves this drag alive on the other, still carrying
                // everything that finger did *during* the pinch: its travel would be read as
                // a pan the moment the pinch ends, and its speed at lift-off as a fling. The
                // zoom is the gesture; panning starts from a fresh touch — which the reset
                // above recognises, since that touch brings a new `startLocation`.
                // An inspect likewise keeps its touch to the end, see `handleHold`.
                guard !touchWasPinching, !touchWasInspecting else { return }

                // Second tap travelling: engage the drag zoom, anchored under the tap.
                // Vertical movement drives it; horizontal is ignored, since after a double
                // tap there is nothing else this touch could have meant.
                if doubleTapCandidate {
                    let travel = hypot(value.translation.width, value.translation.height)
                    guard travel > MainChartHelper.Config.inspectMovementTolerance else { return }
                    beginDoubleTapZoom(atViewportX: value.startLocation.x)
                    updateDoubleTapZoom(translationY: value.translation.height)
                    return
                }

                let distance = hypot(value.translation.width, value.translation.height)
                if panBaseline == nil, distance < MainChartHelper.Config.inspectMovementTolerance {
                    // Finger is stationary: nothing to do here, `handleHold` latches inspect if
                    // it stays that way.
                } else {
                    // Finger is travelling: pan. The touch can no longer become an inspect.
                    inspectHoldTask?.cancel()
                    if selection != nil { selection = nil }
                    if panBaseline == nil {
                        // Compensate for the distance already travelled inside the
                        // tolerance so the pan engages without a positional jump.
                        panBaseline = scrollPosition
                            .addingTimeInterval(timeDelta(forTranslation: value.translation.width))
                    }
                    if let baseline = panBaseline {
                        scrollPosition = clampedLeadingEdge(
                            baseline.addingTimeInterval(-timeDelta(forTranslation: value.translation.width))
                        )
                    }
                }
            }
            .onEnded { value in
                inspectHoldTask?.cancel()
                edgePanTask?.cancel()
                if selection != nil { selection = nil }
                let wasInspecting = touchWasInspecting
                isInspectLatched = false
                lastTouchLocation = nil
                let wasPanning = panBaseline != nil
                let wasPinching = touchWasPinching
                let wasDoubleTapCandidate = doubleTapCandidate
                panBaseline = nil
                touchWasPinching = false
                touchStartLocation = nil
                doubleTapCandidate = false

                if isDoubleTapZooming {
                    endDoubleTapZoom()
                    return
                }

                // Remember a clean tap: a touch that neither panned, pinched nor inspected
                // is what arms the drag zoom for the touch after it. A tap that was itself
                // a second tap arms nothing, so a third tap starts the count over.
                let travel = hypot(value.translation.width, value.translation.height)
                let stationary = travel <= MainChartHelper.Config.inspectMovementTolerance
                let wasClean = !wasPanning && !wasPinching && !wasInspecting && stationary
                let wasTap = wasClean && !wasDoubleTapCandidate
                lastTapEnd = wasTap ? (
                    time: value.time,
                    uptime: ProcessInfo.processInfo.systemUptime,
                    location: value.location
                ) : nil

                // A second tap that lifted without going anywhere is the double tap itself:
                // no drag zoom came of it, so it jumps a preset.
                if wasClean, wasDoubleTapCandidate {
                    cycleZoomPreset(atViewportX: value.startLocation.x)
                }

                guard wasPanning, !wasPinching, !isPinching else { return }
                // Momentum: initial velocity in seconds of chart time per second.
                let velocity = -timeDelta(forTranslation: value.velocity.width)
                startMomentum(velocitySecondsPerSecond: velocity)
            }
    }

    /// A finger has landed on the chart. Unlike the drag gesture's first event, this is immediate.
    private func handleTouchDown(atUptime uptime: TimeInterval) {
        touchDownUptime = uptime
        guard !isInspectLatched else { return } // a second finger
        touchWasInspecting = false
        momentumTask?.cancel()
    }

    /// Press-to-inspect: latches once the finger has rested for `Config.inspectHoldDelay`, then
    /// scrubs until it lifts. The second tap of a double tap is reserved for the drag zoom, so it
    /// has to rest for `Config.doubleTapHoldToInspectDelay` instead.
    private func handleHold(_ phase: UIGestureRecognizer.State, at location: CGPoint) {
        switch phase {
        case .began:
            lastTouchLocation = location
            guard isSecondTap(atUptime: touchDownUptime, location: location) else {
                latchInspect()
                return
            }
            inspectHoldTask?.cancel()
            inspectHoldTask = Task { @MainActor in
                let remaining = MainChartHelper.Config.doubleTapHoldToInspectDelay - MainChartHelper.Config.inspectHoldDelay
                try? await Task.sleep(for: .seconds(remaining))
                guard !Task.isCancelled else { return }
                latchInspect()
            }
        case .changed:
            lastTouchLocation = location
            guard isInspectLatched else { return }
            updateSelection(atViewportX: location.x)
            manageEdgePan(atViewportX: location.x)
        default:
            inspectHoldTask?.cancel()
            edgePanTask?.cancel()
            lastTouchLocation = nil
            isInspectLatched = false
            if selection != nil { selection = nil }
        }
    }

    /// Hands the touch to inspect, with a haptic tick so the mode change is felt.
    private func latchInspect() {
        // no pinch or drag zoom got there first
        guard zoomSource == nil, !isInspectLatched, let location = lastTouchLocation else { return }
        isInspectLatched = true
        touchWasInspecting = true
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        scrubPointHaptic.prepare()
        updateSelection(atViewportX: location.x, withPointHaptic: false)
    }

    /// Snaps a viewport x position to the 5-minute glucose cadence and updates the
    /// selection, skipping no-op writes. `ChartSelectionLookup.window` is +/-150 s, so the
    /// 300 s snap lands exactly on the nearest reading; it also means finger jitter or a
    /// scrub only produces a new value when actually crossing to another reading.
    private func updateSelection(atViewportX x: CGFloat, withPointHaptic: Bool = true) {
        // Clamped to the viewport: a scrub that runs off an edge keeps selecting the last
        // reading on screen rather than one beyond it.
        let raw = viewport.date(atViewportX: min(max(x, 0), viewportWidth))
        let quantum: TimeInterval = 300
        let snapped = Date(
            timeIntervalSince1970: (raw.timeIntervalSince1970 / quantum).rounded() * quantum
        )
        guard selection != snapped else { return }
        selection = snapped
        // A featherlight tick whenever the scrub lands on an actual glucose reading.
        if withPointHaptic, hasGlucoseReading(near: snapped) {
            scrubPointHaptic.selectionChanged()
            scrubPointHaptic.prepare()
        }
    }

    /// Whether a glucose reading exists within the selection matching window of `date`.
    private func hasGlucoseReading(near date: Date) -> Bool {
        ChartSelectionLookup.glucose(at: date, in: state.glucoseFromPersistence) != nil
    }

    /// While scrubbing, a finger resting in the viewport's edge zones auto-pans the chart
    /// so the scrub can continue into off-screen data. Speed scales with edge depth.
    private func manageEdgePan(atViewportX x: CGFloat) {
        let zone = MainChartHelper.Config.edgePanZoneWidth
        let inZone = x < zone || x > viewportWidth - zone
        guard inZone else {
            edgePanTask?.cancel()
            edgePanTask = nil
            return
        }
        guard edgePanTask == nil else { return }
        edgePanTask = Task { @MainActor in
            let frameDuration: TimeInterval = 1.0 / 60.0
            while !Task.isCancelled, isInspectLatched {
                guard let fingerX = lastTouchLocation?.x else { break }
                let leftDepth = max(0, zone - fingerX) / zone
                let rightDepth = max(0, fingerX - (viewportWidth - zone)) / zone
                let depth = max(leftDepth, rightDepth)
                guard depth > 0 else { break }

                let direction: TimeInterval = rightDepth > 0 ? 1 : -1
                let speed = TimeInterval(depth) * visibleSeconds * 0.5 // chart-seconds per second
                let next = clampedLeadingEdge(
                    scrollPosition.addingTimeInterval(direction * speed * frameDuration)
                )
                guard next != scrollPosition else { break } // domain edge reached
                scrollPosition = next
                updateSelection(atViewportX: fingerX)

                try? await Task.sleep(nanoseconds: UInt64(frameDuration * 1_000_000_000))
            }
            edgePanTask = nil
        }
    }

    /// Where the visible window sits in the zoom range: 0 at the tightest, 1 at the widest.
    /// Log-scaled, so it moves with the geometric grid the zoom itself steps on.
    private var zoomOutFraction: Double {
        let span = log2(MainChartHelper.Config.maxVisibleSeconds / MainChartHelper.Config.minVisibleSeconds)
        guard span > 0 else { return 0 }
        let position = log2(visibleSeconds / MainChartHelper.Config.minVisibleSeconds) / span
        return min(max(position, 0), 1)
    }

    /// Deceleration after a flick.
    ///
    /// Friction scales with how far out the zoom is. Exponential decay has a long tail, and
    /// a tail that reads as a graceful coast at 1 h reads as the chart drifting on its own
    /// at 24 h — so the wide end both sheds speed faster and gives up on the last crawl
    /// sooner, which is what makes it stop rather than fade out.
    private func startMomentum(velocitySecondsPerSecond initialVelocity: TimeInterval) {
        // Ignore tiny flicks.
        guard abs(initialVelocity) > visibleSeconds * 0.05 else { return }
        let stickiness = zoomOutFraction
        let decayPerFrame = MainChartHelper.Config.momentumDecayTight
            + (MainChartHelper.Config.momentumDecayWide - MainChartHelper.Config.momentumDecayTight) * stickiness
        let stopFraction = MainChartHelper.Config.momentumStopFractionTight
            + (MainChartHelper.Config.momentumStopFractionWide - MainChartHelper.Config.momentumStopFractionTight)
            * stickiness
        let stopSpeed = visibleSeconds * stopFraction
        momentumTask?.cancel()
        momentumTask = Task { @MainActor in
            var velocity = initialVelocity
            let frameDuration: TimeInterval = 1.0 / 60.0
            while !Task.isCancelled, abs(velocity) > stopSpeed {
                try? await Task.sleep(nanoseconds: UInt64(frameDuration * 1_000_000_000))
                guard !Task.isCancelled else { return }
                let next = clampedLeadingEdge(scrollPosition.addingTimeInterval(velocity * frameDuration))
                guard next != scrollPosition else { return } // hit a domain edge
                scrollPosition = next
                velocity *= decayPerFrame
            }
        }
    }

    /// Two-finger pinch drives the zoom level continuously, anchored under the pinch
    /// centroid.
    private var magnifyGesture: some Gesture {
        MagnifyGesture(minimumScaleDelta: 0.01)
            .onChanged { value in
                momentumTask?.cancel()
                // A second finger landing cancels the drag zoom's touch outright — no
                // `onEnded` ever arrives — so close it out here, or its anchor
                // would outlive the gesture.
                if isDoubleTapZooming { endDoubleTapZoom() }
                if pinchAnchor == nil {
                    zoomSource = .pinch
                    let fraction = min(max(value.startAnchor.x, 0), 1)
                    pinchAnchor = (
                        visibleAtStart: visibleSeconds,
                        anchorDate: scrollPosition.addingTimeInterval(visibleSeconds * fraction),
                        anchorFraction: fraction
                    )
                }
                guard let pinch = pinchAnchor, value.magnification > 0 else { return }

                // Pinch out (magnification > 1) narrows the visible window, i.e. zooms in.
                zoom(to: pinch.visibleAtStart / TimeInterval(value.magnification))
            }
            .onEnded { _ in
                guard pinchAnchor != nil else { return }
                finishZoomGesture()
            }
    }

    /// Shows `seconds` of the chart, within the limits, with the date the gesture began on still under the fingers.
    private func zoom(to seconds: TimeInterval) {
        guard let pinch = pinchAnchor else { return }
        visibleSeconds = min(
            max(seconds, MainChartHelper.Config.minVisibleSeconds),
            MainChartHelper.Config.maxVisibleSeconds
        )
        scrollPosition = clampedLeadingEdge(
            pinch.anchorDate.addingTimeInterval(-visibleSeconds * TimeInterval(pinch.anchorFraction))
        )
    }

    private func finishZoomGesture() {
        zoomSource = nil
        pinchAnchor = nil
    }

    /// Whether a touch starting here is the second tap of a double tap: close enough in
    /// time and in place to the last clean tap.
    private func isSecondTap(_ value: DragGesture.Value) -> Bool {
        guard let last = lastTapEnd,
              value.time.timeIntervalSince(last.time) <= MainChartHelper.Config.doubleTapMaxInterval
        else { return false }
        let offset = hypot(
            value.startLocation.x - last.location.x,
            value.startLocation.y - last.location.y
        )
        return offset <= MainChartHelper.Config.doubleTapSlop
    }

    /// The same for a hold, which knows its touch-down as time since boot.
    private func isSecondTap(atUptime uptime: TimeInterval, location: CGPoint) -> Bool {
        guard let last = lastTapEnd, uptime - last.uptime <= MainChartHelper.Config.doubleTapMaxInterval else { return false }
        return hypot(location.x - last.location.x, location.y - last.location.y) <= MainChartHelper.Config.doubleTapSlop
    }

    /// Takes over the touch and zooms as a pinch does, anchored under the double tap instead of under a centroid.
    private func beginDoubleTapZoom(atViewportX x: CGFloat) {
        momentumTask?.cancel()
        inspectHoldTask?.cancel()
        edgePanTask?.cancel()
        if selection != nil { selection = nil }
        lastTapEnd = nil
        let fraction = min(max(x / viewportWidth, 0), 1)
        pinchAnchor = (
            visibleAtStart: visibleSeconds,
            anchorDate: scrollPosition.addingTimeInterval(visibleSeconds * TimeInterval(fraction)),
            anchorFraction: fraction
        )
        zoomSource = .dragAfterDoubleTap
    }

    /// Maps vertical travel onto the zoom: dragging up zooms in, down zooms out.
    private func updateDoubleTapZoom(translationY dy: CGFloat) {
        guard let pinch = pinchAnchor else { return }
        zoom(to: zoomWindow(from: pinch.visibleAtStart, dragDown: dy))
    }

    /// The visible window a drag of `dy` points (positive = down = out) reaches from a
    /// window of `start`.
    ///
    /// Accelerating-geometric: the points it takes to double the window shrinks linearly
    /// across the zoom range, from `Config.doubleTapZoomPointsPerDoubling` at the tightest
    /// window to that over `Config.doubleTapZoomAcceleration` at the widest. A flat rate
    /// spends the same travel on 1 h → 2 h as on 12 h → 24 h, which makes the wide end —
    /// where the useful jumps live — feel like wading.
    ///
    /// Working in doublings above the tightest window (`d`), that rate is
    /// `k(d) = k₀ / (1 + β·d/D)`, and integrating `ds = k(d)·dd` gives the travel to reach
    /// `d` in closed form — so the result stays a pure function of the drag's *total*
    /// translation. That is what keeps the gesture exactly reversible: drag back to where
    /// it started and the zoom lands back where it started, with no drift from summing
    /// per-frame deltas.
    private func zoomWindow(from start: TimeInterval, dragDown dy: CGFloat) -> TimeInterval {
        let tightest = MainChartHelper.Config.minVisibleSeconds
        let span = log2(MainChartHelper.Config.maxVisibleSeconds / tightest) // D: total doublings
        let beta = MainChartHelper.Config.doubleTapZoomAcceleration - 1
        let pointsPerDoubling = Double(MainChartHelper.Config.doubleTapZoomPointsPerDoubling)
        guard span > 0, beta > 0 else { // flat rate: the plain geometric mapping
            return start * pow(2, Double(dy) / pointsPerDoubling)
        }

        let scale = pointsPerDoubling * span / beta
        let startDoublings = min(max(log2(start / tightest), 0), span)
        // Travel that would have been needed to arrive at the window this drag started
        // from, so the drag continues along the same curve rather than restarting it.
        let startTravel = scale * log(1 + beta * startDoublings / span)
        let doublings = span / beta * (exp((startTravel + Double(dy)) / scale) - 1)
        return tightest * pow(2, min(max(doublings, 0), span))
    }

    /// Hands the touch back.
    private func endDoubleTapZoom() {
        finishZoomGesture() // clears `zoomSource`
        lastTapEnd = nil
    }
}

// MARK: - Pinned y-axis overlay

/// Width the pinned y-axis labels occupy at the trailing edge of the glucose pane.
///
/// Measured rather than assumed: the labels are an overlay floating over a full-width plot,
/// so nothing in the layout reserves room for them, and their width moves with the glucose
/// unit ("300" vs "16,7"), the locale's decimal separator, and the user's Dynamic Type size.
/// Any hardcoded guess is wrong for someone.
struct YAxisLabelGutterKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        let next = nextValue()
        if next > 0 { value = next }
    }
}

/// A chart that draws only the glucose y-axis, pinned over the scrolling panes.
struct StaticYAxisChart: View {
    let yDomain: ClosedRange<Decimal>
    let units: GlucoseUnits
    let displayYgridLines: Bool

    var body: some View {
        Chart {
            // Invisible content at the domain corners so both scales are resolvable and
            // the plot (and with it the axis) materializes.
            PointMark(x: .value("Edge", 0.0), y: .value("Min", yDomain.lowerBound))
                .opacity(0)
            PointMark(x: .value("Edge", 1.0), y: .value("Max", yDomain.upperBound))
                .opacity(0)
        }
        .metalChartXScale(domain: 0.0 ... 1.0)
        .metalChartYScale(domain: yDomain)
        .metalChartXAxis(.hidden)
        .metalChartYAxis { mainChartYAxis }
        .metalChartLegend(.hidden)
        .metalChartOverlay { proxy in
            GeometryReader { geo in
                // Everything to the right of the plot is label column.
                Color.clear.preference(
                    key: YAxisLabelGutterKey.self,
                    value: proxy.plotFrame.map { geo.size.width - geo[$0].maxX } ?? 0
                )
            }
        }
    }

    private var mainChartYAxis: some AxisContent {
        AxisMarks(position: .trailing) { value in
            if displayYgridLines {
                AxisGridLine(stroke: .init(lineWidth: 0.5, dash: [2, 3]))
            } else {
                AxisGridLine(stroke: .init(lineWidth: 0, dash: [2, 3]))
            }
            if let glucoseValue = value.as(Double.self), glucoseValue > 0 {
                /// fix offset between the two charts...
                if units == .mmolL {
                    AxisTick(length: 7, stroke: .init(lineWidth: 7)).foregroundStyle(Color.clear)
                }
                AxisValueLabel().font(.footnote).foregroundStyle(Color.primary)
            }
        }
    }
}

// MARK: - Press-to-inspect recognizer

/// Reports a finger landing on and resting on the chart, through a UIKit long press on the
/// enclosing scroll view (or screen, in landscape, which has none).
///
/// Not SwiftUI's `DragGesture`: for a finger that rests, it delivers its first event only some
/// 0.7 s after touch-down, which made the hold about three times as long as its delay.
private struct ChartHoldReader: UIViewRepresentable {
    /// When the touch landed, in seconds since boot.
    let onTouchDown: (TimeInterval) -> Void
    /// The hold's state and its location in the chart.
    let onHold: (UIGestureRecognizer.State, CGPoint) -> Void

    final class ReaderView: UIView, UIGestureRecognizerDelegate {
        var onTouchDown: ((TimeInterval) -> Void)?
        var onHold: ((UIGestureRecognizer.State, CGPoint) -> Void)?

        private lazy var recognizer: UILongPressGestureRecognizer = {
            let recognizer = UILongPressGestureRecognizer(target: self, action: #selector(held))
            recognizer.minimumPressDuration = MainChartHelper.Config.inspectHoldDelay
            recognizer.allowableMovement = MainChartHelper.Config.inspectMovementTolerance
            // Pan and pinch keep receiving the touch.
            recognizer.cancelsTouchesInView = false
            recognizer.delaysTouchesEnded = false
            recognizer.delegate = self
            return recognizer
        }()

        override func didMoveToWindow() {
            super.didMoveToWindow()
            recognizer.view?.removeGestureRecognizer(recognizer)
            guard window != nil else { return }
            var host: UIView = self
            while let parent = host.superview, !(host is UIScrollView), !(host.next is UIViewController) { host = parent }
            host.addGestureRecognizer(recognizer)
        }

        @objc private func held() {
            onHold?(recognizer.state, recognizer.location(in: self))
        }

        func gestureRecognizer(_: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            guard bounds.contains(touch.location(in: self)) else { return false }
            onTouchDown?(touch.timestamp)
            return true
        }

        func gestureRecognizer(
            _: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith _: UIGestureRecognizer
        ) -> Bool { true }
    }

    func makeUIView(context _: Context) -> ReaderView {
        let view = ReaderView()
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ view: ReaderView, context _: Context) {
        view.onTouchDown = onTouchDown
        view.onHold = onHold
    }
}

// MARK: - Panes

/// The panes with the marks of the whole domain. Which part of it they show is their x domain, which comes from around them.
struct MainChartCanvas: View {
    var state: Home.StateModel
    var units: GlucoseUnits
    var highGlucose: Decimal
    var lowGlucose: Decimal
    var currentGlucoseTarget: Decimal
    var glucoseColorScheme: GlucoseColorScheme
    var displayXgridLines: Bool
    var displayYgridLines: Bool
    var showGlucoseEpisodes: Bool
    var thresholdLines: Bool
    /// Hours between two vertical grid lines.
    var strideHours: Int
    /// A gap between two basal bars shorter than this is too narrow to see.
    var visibleGapSeconds: TimeInterval
    var basalHeight: CGFloat
    var mainHeight: CGFloat
    var modeBandHeight: CGFloat
    var cobIobHeight: CGFloat
    var glucoseYDomain: ClosedRange<Decimal>

    @State var basalProfiles: [BasalProfile] = []
    @State var preparedTempBasals: [PreparedTempBasal] = []
    /// Cached, not computed: it is read once per mark, so rescanning both series per read is quadratic.
    @State var basalDomainMax: Double = 0.1

    // Computed (not stored) on purpose: stored properties participate in SwiftUI's
    // change detection, and a stored reference initialized per-init could mark this view
    // as "changed" on every parent body evaluation, i.e. on every pan frame.
    var context: NSManagedObjectContext { CoreDataStack.shared.persistentContainer.viewContext }

    @Environment(\.colorScheme) var colorScheme
    @Environment(\.calendar) var calendar

    var body: some View {
        VStack(spacing: 0) {
            basalChart
            mainChart
            if modeBandHeight > 0 {
                BoostModeBandChart(modes: state.boostModeSpans, meals: state.boostMealSpans, height: modeBandHeight)
                    .frame(height: modeBandHeight)
            }
            cobIobChart
        }
        .onChange(of: state.tempBasals) {
            calculateBasals()
            calculateTempBasals()
        }
        .onChange(of: state.maxBasal) {
            calculateBasals()
        }
        .onChange(of: state.basalProfile) {
            calculateBasals()
        }
        .onAppear {
            calculateTempBasals()
            // without pump history nothing else fills the profile line
            calculateBasals()
        }
    }
}

// MARK: - Main (glucose) chart pane

extension MainChartCanvas {
    var mainChart: some View {
        Chart {
            drawCurrentTimeMarker()
            drawThresholdLines()

            GlucoseTargetsView(
                targetProfiles: state.targetProfiles
            )

            OverrideView(
                state: state,
                overrides: state.overrides,
                overrideRunStored: state.overrideRunStored,
                units: state.units,
                viewContext: context
            )

            TempTargetView(
                tempTargetStored: state.tempTargetStored,
                tempTargetRunStored: state.tempTargetRunStored,
                units: state.units,
                viewContext: context
            )

            // while Apple Watch had the pump: a band at the target, as an override without a target of its own
            ForEach(state.watchLoopSpans, id: \.start) { span in
                RuleMark(
                    xStart: .value("Start", span.start, unit: .second),
                    xEnd: .value("End", span.end ?? state.timerDate, unit: .second),
                    y: .value("Value", state.units == .mgdL ? state.currentGlucoseTarget : state.currentGlucoseTarget.asMmolL)
                )
                .foregroundStyle(Color.insulin.opacity(span.end == nil ? 0.4 : 0.25))
                .lineStyle(.init(lineWidth: 8))
            }

            // while Apple Watch has the pump, its determinations are stored here too, so this is the watch's forecast
            ForecastView(
                preprocessedData: state.preprocessedData,
                minForecast: state.minForecast,
                maxForecast: state.maxForecast,
                units: state.units,
                maxValue: state.maxYAxisValue,
                forecastDisplayType: state.forecastDisplayType,
                lastDeterminationDate: state.determinationsFromPersistence.first?.deliverAt ?? .distantPast,
                chartEndDate: state.endMarker
            )

            GlucoseDotsView(
                points: state.glucoseDots,
                isSmoothingEnabled: state.isSmoothingEnabled,
                yDomain: glucoseYDomain
            )

            if showGlucoseEpisodes {
                GlucoseEpisodesView(
                    episodes: state.glucoseEpisodes,
                    glucoseDots: state.glucoseDots,
                    units: units,
                    highGlucose: highGlucose,
                    lowGlucose: lowGlucose,
                    currentGlucoseTarget: currentGlucoseTarget,
                    glucoseColorScheme: glucoseColorScheme,
                    maxYAxisValue: state.maxYAxisValue,
                    historyStart: state.startMarker
                )
            }

            TreatmentsView(
                glucose: state.glucoseDots,
                insulin: state.insulinFromPersistence,
                carbs: state.carbsFromPersistence,
                fpus: state.fpusFromPersistence,
                units: units,
                bolusDisplayThreshold: state.bolusDisplayThreshold,
                smbBolusDisplayCutoff: state.smbBolusDisplayCutoff,
                fpuBaseline: units == .mgdL ? state.minYAxisValue : state.minYAxisValue.asMmolL,
                yDomain: glucoseYDomain
            )
        }
        .frame(height: mainHeight)
        .metalChartXAxis { mainChartXAxis }
        .metalChartYAxis(.hidden)
        .metalChartYScale(domain: glucoseYDomain)
        .metalChartLegend(.hidden)
        .metalChartForegroundStyleScale([
            "iob": Color.insulin,
            "uam": Color.uam,
            "zt": Color.zt,
            "cob": Color.orange
        ])
    }
}

// MARK: - Change detection

/// Explicit equality, so that a pan, which only changes the x domain around the panes, skips their body. New data still
/// arrives: `state` is observed.
extension MainChartCanvas: Equatable {
    static func == (lhs: MainChartCanvas, rhs: MainChartCanvas) -> Bool {
        lhs.state === rhs.state &&
            lhs.units == rhs.units &&
            lhs.highGlucose == rhs.highGlucose &&
            lhs.lowGlucose == rhs.lowGlucose &&
            lhs.currentGlucoseTarget == rhs.currentGlucoseTarget &&
            lhs.glucoseColorScheme == rhs.glucoseColorScheme &&
            lhs.displayXgridLines == rhs.displayXgridLines &&
            lhs.displayYgridLines == rhs.displayYgridLines &&
            lhs.thresholdLines == rhs.thresholdLines &&
            lhs.showGlucoseEpisodes == rhs.showGlucoseEpisodes &&
            lhs.strideHours == rhs.strideHours &&
            lhs.visibleGapSeconds == rhs.visibleGapSeconds &&
            lhs.basalHeight == rhs.basalHeight &&
            lhs.mainHeight == rhs.mainHeight &&
            lhs.modeBandHeight == rhs.modeBandHeight &&
            lhs.cobIobHeight == rhs.cobIobHeight &&
            lhs.glucoseYDomain == rhs.glucoseYDomain
    }
}

extension StaticYAxisChart: Equatable {}
