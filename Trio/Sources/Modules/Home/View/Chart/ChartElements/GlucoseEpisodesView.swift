import Foundation
import MetalCharts
import SwiftUI

/// Brackets over sustained glucose excursions: a capped bar spanning the episode, carrying how
/// long it ran in `hh:mm`.
///
/// Both highs and lows are marked in the same empty band above the data — the padding
/// `MainChartView.paddedGlucoseYDomain` adds beyond the upper axis bound — so the markers never
/// sit on top of the glucose curve and every episode reads off one shared baseline. The two kinds
/// never overlap in time, so a single lane is unambiguous; color carries which is which. Only
/// episodes past `Config.episodeMinimumDuration` are drawn; shorter excursions are already
/// legible from the curve itself.
///
/// The bar is filled with the colors of the readings underneath it, in place — a gradient
/// sampled from the same `GlucoseDot`s the curve is drawn from — so a bracket lifted into an
/// empty lane still carries the shape of the excursion it spans and not merely its extent, and
/// the duration badge takes the color of the episode's mean. See `barShading(for:...)` for how
/// that survives the static color scheme, which has only one color per band to sample.
///
/// Each bracket is a `RuleMark`, its duration an annotation on the middle of it.
struct GlucoseEpisodesView: ChartContent {
    let episodes: [GlucoseEpisode]
    /// The resolved readings, ascending and covering the whole domain — the very array
    /// `GlucoseDotsView` draws. Each bar is filled with a gradient sampled from the slice
    /// that falls inside its own episode, so a bracket reads as a smear of the curve it spans.
    /// Handed over whole, like the treatment series: this layer slices it by binary search.
    let glucoseDots: [GlucoseDot]
    let units: GlucoseUnits
    let highGlucose: Decimal
    let lowGlucose: Decimal
    let currentGlucoseTarget: Decimal
    let glucoseColorScheme: GlucoseColorScheme
    /// Upper axis bound in mg/dL. The lane hangs in the padding beyond it.
    let maxYAxisValue: Decimal
    /// Leading edge of the chart's history. Stored episodes keep the start they were measured
    /// at, which can predate it, so the bar is drawn from here instead.
    let historyStart: Date

    /// Thickness of the span bar.
    private static let barThickness: CGFloat = 4

    /// Alpha the bar is drawn at — what the flat fill carried, now baked into every stop of the
    /// gradient that replaced it.
    private static let barOpacity: Double = 0.75

    /// Upper bound on gradient stops per bar. A 12 h excursion is ~145 readings; at 4 pt thick,
    /// this many sampled evenly across it look the same.
    private static let maximumGradientStops = 24

    // TODO: same workaround as the glucose dots and threshold lines — the dynamic scheme needs
    // headroom beyond the user's limits to have shades to interpolate through. The static
    // scheme's shading ramp reuses them as the far end of its own ramp, so a bar deepens over
    // the same span the dynamic one changes hue across.
    private static let hardCodedLow = Decimal(55)
    private static let hardCodedHigh = Decimal(220)

    /// Floor on how far the static scheme's shading ramp reaches past a threshold, in mg/dL, for
    /// thresholds already at or beyond the bounds above.
    private static let minimumShadingSpan = Decimal(30)

    var body: some ChartContent {
        // An ongoing episode is drawn up to here, and its length is measured to here.
        let now = Date()
        let lane = laneValue

        ForEach(episodes.filter { $0.elapsed(asOf: now) >= MainChartHelper.Config.episodeMinimumDuration }) { episode in
            // An excursion that began before the chart's history is drawn from that edge: the readings behind it are
            // gone, and the label, which reports the whole length either way, centres on what is left of the bar.
            let start = max(episode.start, historyStart)
            let end = max(episode.displayEnd(asOf: now), start)
            let covered = readings(from: start, through: end)

            RuleMark(xStart: .value("Start", start), xEnd: .value("End", end), y: .value("Lane", lane))
                .lineStyle(StrokeStyle(lineWidth: Self.barThickness, lineCap: .round))
                .foregroundStyle(barShading(for: episode, readings: covered, over: start ... end))

            // The label is the bar's own caption, so it stays on its middle however the bar moves, at every zoom.
            PointMark(
                x: .value("Middle", start.addingTimeInterval(end.timeIntervalSince(start) / 2)),
                y: .value("Lane", lane)
            )
            .foregroundStyle(Color.clear)
            .annotation(
                position: .overlay,
                alignment: .center,
                overflowResolution: .init(x: .disabled, y: .disabled)
            ) {
                EpisodeDurationBadge(
                    text: episode.formattedDuration(asOf: now),
                    tint: badgeTint(for: episode, readings: covered)
                )
            }
        }
    }

    // MARK: - Bar color

    /// The readings inside one bracket's drawn extent — the ones whose colors the bar is made of.
    private func readings(from start: Date, through end: Date) -> [GlucoseDot] {
        MainChartHelper.windowSlice(
            glucoseDots,
            from: start,
            through: end,
            ascendingInput: true,
            date: { $0.date }
        )
    }

    /// The bar's fill: the color each reading under it was drawn in, laid along its length, so a
    /// bracket carries the shape of the excursion and not just its extent.
    ///
    /// The stops span the readings, not the bar: a bar reaching back to `historyStart`, or an
    /// ongoing one running to `now`, has stretches with no data at its ends, and SwiftUI holds
    /// the end stops' colors across those rather than fading out of them.
    ///
    /// Falls back to a flat fill when there is nothing to interpolate — an episode whose
    /// readings have aged out of the loaded series, or one covered by a single reading.
    private func barShading(
        for episode: GlucoseEpisode,
        readings: [GlucoseDot],
        over span: ClosedRange<Date>
    ) -> LinearGradient {
        let seconds = span.upperBound.timeIntervalSince(span.lowerBound)
        let stops: [Gradient.Stop]
        if readings.count > 1, seconds > 0 {
            stops = sampled(readings).map { dot in
                Gradient.Stop(
                    color: barColor(for: dot, in: episode).opacity(Self.barOpacity),
                    location: min(max(CGFloat(dot.date.timeIntervalSince(span.lowerBound) / seconds), 0), 1)
                )
            }
        } else {
            let color = readings.first.map { barColor(for: $0, in: episode) } ?? color(for: episode.type)
            stops = [0, 1].map { Gradient.Stop(color: color.opacity(Self.barOpacity), location: $0) }
        }
        return LinearGradient(stops: stops, startPoint: .leading, endPoint: .trailing)
    }

    /// At most `maximumGradientStops` readings, spread evenly through the slice and always
    /// including both ends.
    private func sampled(_ readings: [GlucoseDot]) -> [GlucoseDot] {
        guard readings.count > Self.maximumGradientStops else { return readings }
        let step = Double(readings.count - 1) / Double(Self.maximumGradientStops - 1)
        return (0 ..< Self.maximumGradientStops).map { readings[Int((Double($0) * step).rounded())] }
    }

    /// The bar's color at one reading.
    ///
    /// Under the dynamic scheme this is the reading's own dot color, already resolved once per
    /// data change by `rebuildGlucoseDots`, so the bracket is literally a smear of the curve
    /// below it and costs nothing to sample.
    ///
    /// The static scheme has one color per band, which would leave every bar flat — so there the
    /// band's hue is held and its shade ramped by how far past the threshold the reading sits. A
    /// brief in-range dip inside an excursion (detection bridges those, see
    /// `GlucoseEpisode.detect`) lands at the pale end of that ramp, reading as a light patch in
    /// the bar rather than switching to the in-range green the dots use.
    private func barColor(for dot: GlucoseDot, in episode: GlucoseEpisode) -> Color {
        guard glucoseColorScheme != .dynamicColor else { return dot.color }
        return shadedStaticColor(forMgdl: mgdl(dot.value), type: episode.type)
    }

    /// The badge takes the color of the episode's *mean* glucose: one reading's worth of summary
    /// for a bar that spans many, and the one thing the duration beside it does not already say.
    ///
    /// Colored exactly as a reading of that value would be, under whichever scheme is in force,
    /// so the badge always sits somewhere inside the range of shades its own bar runs through.
    private func badgeTint(for episode: GlucoseEpisode, readings: [GlucoseDot]) -> Color {
        guard !readings.isEmpty else { return color(for: episode.type) }
        let mean = mgdl(readings.reduce(Decimal(0)) { $0 + $1.value } / Decimal(readings.count))
        return glucoseColorScheme == .dynamicColor
            ? dynamicColor(forMgdl: mean)
            : shadedStaticColor(forMgdl: mean, type: episode.type)
    }

    /// A value's color under the dynamic scheme — the same call `rebuildGlucoseDots` makes, with
    /// the same headroom, so a mean colors exactly like a dot of that value.
    private func dynamicColor(forMgdl value: Decimal) -> Color {
        calculateHueBasedGlucoseColor(
            glucoseValue: value,
            highGlucose: Self.hardCodedHigh,
            lowGlucose: Self.hardCodedLow,
            targetGlucose: currentGlucoseTarget
        )
    }

    /// A value's shade within its episode's static band: palest at the user's threshold, deepest
    /// at the headroom bound the dynamic ramp ends on, clamped past it.
    ///
    /// The far end is pushed out past the user's own threshold when their setting has already
    /// passed it, so the ramp always has a span to work across whatever the thresholds are set to
    /// — a high limit of 250 would otherwise sit on or beyond the 220 bound and flatten the bar
    /// back to a single shade.
    private func shadedStaticColor(forMgdl value: Decimal, type: GlucoseEpisode.EpisodeType) -> Color {
        let isHigh = type == .high
        return shadedStaticGlucoseColor(
            glucoseValue: value,
            threshold: isHigh ? highGlucose : lowGlucose,
            extreme: isHigh
                ? max(Self.hardCodedHigh, highGlucose + Self.minimumShadingSpan)
                : min(Self.hardCodedLow, lowGlucose - Self.minimumShadingSpan),
            hue: isHigh ? GlucoseHue.purple : GlucoseHue.red
        )
    }

    /// `GlucoseDot.value` is in the user's display units; every color function takes mg/dL.
    private func mgdl(_ displayValue: Decimal) -> Decimal {
        units == .mgdL ? displayValue : displayValue.asMgdL
    }

    // MARK: - Geometry

    /// Centre of the marker lane, in the chart's display units. 12 mg/dL past the upper axis
    /// bound keeps the bar inside the 25 mg/dL padding of the plotted domain. Lows share the
    /// lane with highs so all episode markers line up at the top of the chart.
    private var laneValue: Decimal {
        let mgdl = maxYAxisValue + 12
        return units == .mgdL ? mgdl : mgdl.asMmolL
    }

    /// The same colors the threshold lines use, so a marker reads as "this is the high line's
    /// territory" without a legend.
    ///
    /// Only a fallback now: both the bar and its badge take their color from the readings the
    /// episode actually covers, and this stands in for an episode that has none left in the
    /// loaded series.
    private func color(for type: GlucoseEpisode.EpisodeType) -> Color {
        let isDynamicColorScheme = glucoseColorScheme == .dynamicColor

        return getDynamicGlucoseColor(
            glucoseValue: type == .high ? highGlucose : lowGlucose,
            highGlucoseColorValue: isDynamicColorScheme ? Self.hardCodedHigh : highGlucose,
            lowGlucoseColorValue: isDynamicColorScheme ? Self.hardCodedLow : lowGlucose,
            targetGlucose: currentGlucoseTarget,
            glucoseColorScheme: glucoseColorScheme
        )
    }
}

/// White in both themes, on a badge tinted the way `PeakLabelBadge` tints a peak's: the bar's own color is already carrying
/// high-or-low, so the digits are free to be the one thing on the chart that always reads the same way.
///
/// The fill is kept mostly solid, or white would wash out over a light chart, but not fully, so the grid still shows
/// through. Monospaced, because a duration ticks upward while an episode runs.
private struct EpisodeDurationBadge: View {
    @Environment(\.colorScheme) private var colorScheme

    let text: String
    let tint: Color

    var body: some View {
        let isDark = colorScheme == .dark
        let shape = RoundedRectangle(cornerRadius: isDark ? 3 : 2)
        Text(text)
            .font(.caption2)
            .fontWeight(.semibold)
            .monospacedDigit()
            .foregroundStyle(Color.white)
            .padding(.horizontal, 4)
            .padding(.vertical, 1)
            .background(shape.fill(tint.opacity(isDark ? 0.65 : 0.75)))
            .overlay(shape.stroke(Color.primary.opacity(isDark ? 0 : 0.7), lineWidth: 0.4))
            .fixedSize()
    }
}
