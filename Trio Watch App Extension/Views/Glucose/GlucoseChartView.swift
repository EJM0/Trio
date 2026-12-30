import Foundation
import MetalCharts
import SwiftUI
import WatchKit

struct GlucoseChartView: View {
    let state: WatchState
    let glucoseValues: [(date: Date, glucose: Double, color: Color)]
    /// Scrubbing back in time with the Digital Crown, in five-minute steps; a tap starts and ends it. Owned by the
    /// main view, which owns the crown (see `ChartScrubEnd`). After nightscout/LoopFollow PR 785, by way of EJM0's
    /// Trio on Watch branch.
    @Binding var isScrubbing: Bool
    @Binding var scrubSteps: Double
    @FocusState private var crownFocused: Bool
    /// Nil shows the phone's forecast.
    var forecast: Forecast? = nil
    /// Nil shows the phone's markers and IOB/COB.
    var markers: [WatchTreatmentMarker]? = nil
    var iobCob: [WatchIobCobPoint]? = nil

    struct Forecast: Equatable {
        var start: Date?
        var coneMin: [Double] = []
        var coneMax: [Double] = []
        var lines: [String: [Double]] = [:]
    }

    private var shownForecast: Forecast {
        forecast ?? Forecast(
            start: state.forecastStartDate,
            coneMin: state.forecastConeMin,
            coneMax: state.forecastConeMax,
            lines: state.forecastLines
        )
    }

    @AppStorage(TimeWindow.storageKey) private var timeWindow: TimeWindow = .threeHours

    enum TimeWindow: Int {
        case oneHour = 1
        case threeHours = 3
        case sixHours = 6
        case twelveHours = 12
        case twentyFourHours = 24

        static let storageKey = "watchChartTimeWindow"

        var next: TimeWindow {
            switch self {
            case .oneHour: return .threeHours
            case .threeHours: return .sixHours
            case .sixHours: return .twelveHours
            case .twelveHours: return .twentyFourHours
            case .twentyFourHours: return .oneHour
            }
        }
    }

    private var futureOffset: TimeInterval {
        guard state.showForecast else { return 0 }
        let now = Date()
        if state.isForecastCone {
            return forecastConePoints.last?.date.timeIntervalSince(now) ?? (2 * 3600)
        } else {
            let maxLineDate = forecastLinePoints.map(\.date).max()
            return maxLineDate?.timeIntervalSince(now) ?? (2 * 3600)
        }
    }

    /// The forecast's part of the window: at least an hour of readings stays, or half the window when it is shorter.
    private var shownFuture: TimeInterval {
        let window = Double(timeWindow.rawValue) * 3600
        return min(futureOffset, max(window - 3600, window / 2))
    }

    private var pastOffset: TimeInterval {
        let totalWindowDuration = Double(timeWindow.rawValue) * 3600
        return -(totalWindowDuration - shownFuture)
    }

    private var scrubOffset: TimeInterval { isScrubbing ? max(0, scrubSteps) * 300 : 0 }

    /// Where the scrub line points; "now" when not scrubbing.
    private var scrubDate: Date { Date().addingTimeInterval(-scrubOffset) }

    /// Back to the oldest reading.
    static func maxScrubSteps(_ glucoseValues: [(date: Date, glucose: Double, color: Color)]) -> Double {
        guard let oldest = glucoseValues.first?.date else { return 1 }
        return max(1, (Date().timeIntervalSince(oldest) / 300).rounded(.down))
    }

    private var xAxisDomain: ClosedRange<Date> {
        let now = scrubDate
        let startDate = now.addingTimeInterval(pastOffset)
        let endDate = now.addingTimeInterval(shownFuture)
        return startDate ... max(now, endDate)
    }

    private var filteredValues: [(date: Date, glucose: Double, color: Color)] {
        let domain = xAxisDomain
        return glucoseValues.filter { domain.contains($0.date) }
    }

    private var range: WatchGlucoseRange { state.glucoseRange }
    private var lowLine: Double { range.display(NSDecimalNumber(decimal: range.low).intValue) }
    private var highLine: Double { range.display(NSDecimalNumber(decimal: range.high).intValue) }
    private var targetLine: Double { range.display(NSDecimalNumber(decimal: range.target).intValue) }
    /// With the dynamic colors, each line in the color a reading at its value gets; red and yellow otherwise.
    private var isDynamicScheme: Bool { GlucoseColorScheme(rawValue: range.colorScheme) == .dynamicColor }
    private var lowLineColor: Color { isDynamicScheme ? range.color(NSDecimalNumber(decimal: range.low).intValue) : .red }
    private var highLineColor: Color {
        isDynamicScheme ? range.color(NSDecimalNumber(decimal: range.high).intValue) : .yellow
    }

    private var shownMarkers: [WatchTreatmentMarker] { markers ?? state.phoneTreatmentMarkers }

    /// The reading nearest the scrub line, within half a reading's spacing.
    private var scrubReading: (date: Date, glucose: Double, color: Color)? {
        let marker = scrubDate
        guard let nearest = glucoseValues.min(by: {
            abs($0.date.timeIntervalSince(marker)) < abs($1.date.timeIntervalSince(marker))
        }) else { return nil }
        return abs(nearest.date.timeIntervalSince(marker)) <= 150 ? nearest : nil
    }

    /// IOB and COB of the loop nearest the scrub line, within 2.5 minutes, as the phone's chart finds them.
    private var scrubIobCob: WatchIobCobPoint? {
        let marker = scrubDate
        guard let nearest = (iobCob ?? state.phoneIobCob).min(by: {
            abs($0.date.timeIntervalSince(marker)) < abs($1.date.timeIntervalSince(marker))
        }) else { return nil }
        return abs(nearest.date.timeIntervalSince(marker)) <= 150 ? nearest : nil
    }

    struct ForecastConePoint: Identifiable {
        var id: Date { date }
        var date: Date
        var min: Double
        var max: Double
    }

    struct ForecastLinePoint: Identifiable {
        var id: String { "\(type)-\(date.timeIntervalSince1970)" }
        var type: String
        var date: Date
        var value: Double
    }

    private var forecastConePoints: [ForecastConePoint] {
        let forecast = shownForecast
        guard state.showForecast, state.isForecastCone, let anchorDate = forecast.start else { return [] }

        let minForecast = forecast.coneMin
        let maxForecast = forecast.coneMax
        let count = min(minForecast.count, maxForecast.count)

        var pts: [ForecastConePoint] = []
        for i in 0 ..< count {
            let date = anchorDate.addingTimeInterval(TimeInterval(i * 300))
            let yMin = minForecast[i]
            let yMax = maxForecast[i]

            if yMin == yMax {
                pts.append(ForecastConePoint(date: date, min: yMin - 1, max: yMax + 1))
            } else {
                pts.append(ForecastConePoint(date: date, min: yMin, max: yMax))
            }
        }
        return pts
    }

    private var forecastLinePoints: [ForecastLinePoint] {
        let forecast = shownForecast
        guard state.showForecast, !state.isForecastCone, let anchorDate = forecast.start else { return [] }

        var pts: [ForecastLinePoint] = []
        for (type, values) in forecast.lines {
            for i in 0 ..< values.count {
                let date = anchorDate.addingTimeInterval(TimeInterval(i * 300))
                pts.append(ForecastLinePoint(type: type, date: date, value: values[i]))
            }
        }
        return pts
    }

    var glucosePointSize: CGFloat {
        switch timeWindow {
        case .oneHour: return 24
        case .threeHours: return 18
        case .sixHours: return 14
        case .twelveHours: return 10
        case .twentyFourHours: return 6
        }
    }

    private var yAxisDomain: ClosedRange<Double> {
        let range = state.glucoseRange
        let low = state.lowGlucoseLimit
            ?? NSDecimalNumber(decimal: range.isMmol ? range.low.asMmolL : range.low).doubleValue
        return Self.yDomain(
            readings: filteredValues.map(\.glucose),
            forecast: forecastConePoints.flatMap { [$0.min, $0.max] } + forecastLinePoints.map(\.value),
            lowLimit: low,
            isMmol: range.isMmol
        )
    }

    /// As the phone's main chart (`updateGlucoseChartYAxis`, `paddedGlucoseYDomain`), in the shown units.
    static func yDomain(readings: [Double], forecast: [Double], lowLimit: Double, isMmol: Bool) -> ClosedRange<Double> {
        let scale = isMmol ? 1 / WatchComplicationDefaults.mgdlPerMmol : 1
        let pad = 25 * scale
        guard let minGlucose = readings.min(), let maxGlucose = readings.max() else {
            return (39 * scale - pad) ... (200 * scale + pad)
        }
        let maxForecast = min(forecast.max() ?? maxGlucose + 50 * scale, maxGlucose + 50 * scale)
        let maxOverall = max(maxGlucose, maxForecast) / scale
        let ceiling: Double = maxOverall <= 200 ? 200 : maxOverall <= 225 ? 250 : maxOverall <= 275 ? 300 :
            maxOverall <= 325 ? 350 : 400
        let floor = min(min(minGlucose, forecast.min() ?? minGlucose), lowLimit - 20 * scale)
        return (floor - pad) ... (ceiling * scale + pad)
    }

    private func formattedYAxisLabel(for glucose: Double) -> String {
        glucose < 40 ? String(format: "%.1f", glucose) : "\(Int(glucose))"
    }

    var body: some View {
        VStack(spacing: 0) {
            if filteredValues.isEmpty {
                Text("No glucose readings.").font(.headline)
                Text("Check phone and CGM connectivity.").font(.caption)
            } else {
                Chart {
                    // the low and high glucose dashed, the target solid, as on the watch face
                    RuleMark(y: .value("Low", lowLine))
                        .foregroundStyle(lowLineColor.opacity(0.6))
                        .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
                    RuleMark(y: .value("High", highLine))
                        .foregroundStyle(highLineColor.opacity(0.6))
                        .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
                    RuleMark(y: .value("Target", targetLine))
                        .foregroundStyle(Color.loopGreen.opacity(0.6))
                        .lineStyle(StrokeStyle(lineWidth: 1))

                    if isScrubbing {
                        RuleMark(x: .value("Scrub", scrubDate))
                            .foregroundStyle(Color.white.opacity(0.8))
                            .lineStyle(StrokeStyle(lineWidth: 1))
                    }

                    ForEach(filteredValues, id: \.date) { reading in
                        PointMark(
                            x: .value("Time", reading.date),
                            y: .value("Glucose", reading.glucose)
                        )
                        .foregroundStyle(reading.color)
                        .symbolSize(glucosePointSize)
                    }

                    TreatmentMarks(markers: shownMarkers, glucose: filteredValues)

                    if state.showForecast {
                        if state.isForecastCone {
                            ForEach(forecastConePoints) { pt in
                                AreaMark(
                                    x: .value("Time", pt.date),
                                    yStart: .value("Min", pt.min),
                                    yEnd: .value("Max", pt.max)
                                )
                                .foregroundStyle(Color.insulin.opacity(0.3))
                            }
                        } else {
                            ForEach(forecastLinePoints) { pt in
                                LineMark(
                                    x: .value("Time", pt.date),
                                    y: .value("Value", pt.value),
                                    series: .value("Type", pt.type)
                                )
                                .foregroundStyle(by: .value("Type", pt.type))
                                .lineStyle(StrokeStyle(lineWidth: 1.5))
                            }
                        }
                    }
                }
                .metalChartForegroundStyleScale([
                    "iob": Color.insulin,
                    "zt": Color.ZT,
                    "cob": Color.loopYellow,
                    "uam": Color.UAM
                ])
                .metalChartLegend(.hidden)
                .metalChartXAxis(.hidden)
                .metalChartXScale(domain: xAxisDomain)
                .metalChartYAxisLabel(isScrubbing ? "" : "\(timeWindow.rawValue) h", alignment: .topLeading)
                .metalChartYAxis {
                    AxisMarks(position: .trailing, values: .automatic(desiredCount: 4)) { value in
                        AxisGridLine(stroke: .init(lineWidth: 0.65, dash: [2, 3]))
                            .foregroundStyle(Color.white.opacity(0.25))

                        AxisValueLabel {
                            if let glucose = value.as(Double.self) {
                                Text(formattedYAxisLabel(for: glucose))
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                .metalChartYScale(domain: yAxisDomain)
                // an @AppStorage write doesn't animate through withAnimation
                .animation(.easeInOut, value: timeWindow)
                .metalChartPlotStyle { plotContent in
                    plotContent
                        .background(
                            RoundedRectangle(cornerRadius: 12)
                                .fill(Color.clear)
                        )
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                }
                .frame(maxHeight: .infinity)
                .overlay(alignment: .top) {
                    if isScrubbing { scrubHeader }
                }
            }
        }
        .padding(.horizontal, 6)
        .contentShape(Rectangle())
        // a tap scrubs with the crown and a second one goes back to now; a long press changes the time span
        .onLongPressGesture {
            timeWindow = timeWindow.next
        }
        .onTapGesture {
            scrubSteps = 0
            isScrubbing.toggle()
        }
        .focusable(isScrubbing)
        .focused($crownFocused)
        .digitalCrownRotation(
            $scrubSteps,
            // stops at now: the rest of a turn must not page away from the chart
            from: 0,
            through: Self.maxScrubSteps(glucoseValues),
            by: 1,
            sensitivity: .medium,
            isContinuous: false,
            isHapticFeedbackEnabled: true
        )
        .onChange(of: isScrubbing) { _, scrubbing in
            if scrubbing {
                // once the chart is focusable, on the next pass
                DispatchQueue.main.async { crownFocused = true }
                WKInterfaceDevice.current().play(.click)
            } else {
                crownFocused = false
            }
        }
    }

    /// Time and glucose at the scrub line, and that loop's IOB and COB.
    private var scrubHeader: some View {
        VStack(spacing: 0) {
            HStack {
                Label {
                    Text(scrubDate, style: .time)
                } icon: {
                    Image(systemName: "clock")
                }
                .foregroundStyle(.secondary)
                Spacer()
                Label {
                    Text(scrubReading.map { formattedGlucose($0.glucose) } ?? "--")
                } icon: {
                    Image(systemName: "drop.fill")
                }
                .foregroundStyle(scrubReading?.color ?? .secondary)
            }
            .font(.system(.headline, design: .rounded))
            .labelStyle(CompactLabelStyle())
            if let point = scrubIobCob {
                HStack {
                    Label {
                        Text(
                            (Formatter.decimalFormatterWithTwoFractionDigits.string(from: point.iob as NSNumber) ?? "--") + " " +
                                String(localized: "U", comment: "Insulin unit")
                        )
                    } icon: {
                        Image(systemName: "syringe.fill")
                    }
                    .foregroundStyle(Color.insulin)
                    Spacer()
                    Label {
                        Text(String(localized: "\(Int(point.cob.rounded())) g", comment: "Carbs on board in grams"))
                    } icon: {
                        Image(systemName: "fork.knife")
                    }
                    .foregroundStyle(Color.orange)
                }
                .font(.system(size: 12, weight: .semibold, design: .rounded))
                .labelStyle(CompactLabelStyle())
            }
        }
        .monospacedDigit()
        .padding(.horizontal, 8)
        .padding(.vertical, 2)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color.black.opacity(0.6)))
    }

    /// Icon and value close together, so both fit side by side on a small watch.
    private struct CompactLabelStyle: LabelStyle {
        func makeBody(configuration: Configuration) -> some View {
            HStack(spacing: 3) {
                configuration.icon.font(.system(size: 10))
                configuration.title
            }
        }
    }

    private func formattedGlucose(_ glucose: Double) -> String {
        range.isMmol ? String(format: "%.1f", glucose) : "\(Int(glucose.rounded()))"
    }
}

/// A bolus, SMB or carb entry, placed on the glucose chart.
struct WatchTreatmentMarker: Equatable {
    enum Kind { case bolus, smb, carbs }
    let date: Date
    let kind: Kind
    /// Units or grams; nil from a phone build that sends times only.
    var amount: Double? = nil

    /// The phone's chart grows its triangles with the amount (`MainChartHelper.Config`); here at about two thirds,
    /// capped so a large dose doesn't cover the readings. One size per kind without an amount.
    var size: CGFloat {
        switch kind {
        case .bolus,
             .smb:
            guard let amount else { return kind == .smb ? 6 : 9 }
            return min(4 + 1.2 * amount, 14)
        case .carbs:
            guard let amount else { return 9 }
            return min(4 + 0.2 * amount, 14)
        }
    }
}

/// IOB and COB at one loop, for the chart's scrub header.
struct WatchIobCobPoint: Equatable {
    let date: Date
    let iob: Double
    let cob: Double
}

/// As on the phone's main chart: a blue triangle pointing down above the reading for insulin, an orange one pointing
/// up below it for carbs, sized by the amount.
struct TreatmentMarks: ChartContent {
    let markers: [WatchTreatmentMarker]
    let glucose: [(date: Date, glucose: Double, color: Color)]

    private struct Placed: Identifiable {
        let marker: WatchTreatmentMarker
        let y: Double
        var id: String { "\(marker.kind)-\(marker.date.timeIntervalSince1970)" }
    }

    var body: some ChartContent {
        ForEach(placed) { placed in
            PointMark(x: .value("Time", placed.marker.date), y: .value("Glucose", placed.y))
                .symbol {
                    switch placed.marker.kind {
                    case .bolus,
                         .smb:
                        Image(systemName: "arrowtriangle.down.fill")
                            .font(.system(size: placed.marker.size))
                            .foregroundStyle(Color.insulin)
                            .offset(y: -(placed.marker.size / 2 + 4))
                    case .carbs:
                        Image(systemName: "arrowtriangle.up.fill")
                            .font(.system(size: placed.marker.size))
                            .foregroundStyle(Color.orange)
                            .offset(y: placed.marker.size / 2 + 4)
                    }
                }
        }
    }

    /// Each marker on the reading nearest to it; none without a reading within 15 minutes.
    private var placed: [Placed] {
        guard let start = glucose.first?.date else { return [] }
        var seen = Set<String>()
        return markers.filter { $0.date >= start }.compactMap { marker -> Placed? in
            func gap(_ reading: (date: Date, glucose: Double, color: Color)) -> TimeInterval {
                abs(reading.date.timeIntervalSince(marker.date))
            }
            guard let nearest = glucose.min(by: { gap($0) < gap($1) }), gap(nearest) <= 15 * 60 else { return nil }
            let placed = Placed(marker: marker, y: nearest.glucose)
            // ForEach needs unique ids
            return seen.insert(placed.id).inserted ? placed : nil
        }
    }
}

extension TrioOnWatchStatus {
    /// The graph's readings in watch mode: the phone's from before the grant's first reading, then the watch's,
    /// coloured by the phone's glucose limits and colour scheme (`color`).
    func chartValues(
        phone: [(date: Date, glucose: Double, color: Color)],
        color: (Int) -> Color
    ) -> [(date: Date, glucose: Double, color: Color)] {
        guard let first = chartReadings.first?.date else { return phone }
        return phone.filter { $0.date < first } + chartReadings.map { reading in
            (reading.date, display(reading.mgdl), color(reading.mgdl))
        }
    }

    /// The phone's markers from before Start, then the watch's own.
    func chartMarkers(phone: [WatchTreatmentMarker]) -> [WatchTreatmentMarker] {
        guard let since = watchModeSince else { return phone + treatmentMarkers }
        return phone.filter { $0.date < since } + treatmentMarkers
    }

    /// The watch's forecast as the graph draws it; empty before the watch's first loop, not the phone's old one.
    func chartForecast(cone: Bool) -> GlucoseChartView.Forecast {
        guard let forecast else { return .init() }
        let series = forecast.lines.values.filter { !$0.isEmpty }
        guard cone else {
            return .init(start: forecast.start, lines: forecast.lines.mapValues { $0.map(display) })
        }
        let count = series.map(\.count).min() ?? 0
        let columns = (0 ..< count).map { index in series.map { $0[index] } }
        return .init(
            start: forecast.start,
            coneMin: columns.compactMap { $0.min().map(display) },
            coneMax: columns.compactMap { $0.max().map(display) }
        )
    }

    private func display(_ mgdl: Int) -> Double {
        units == .mmolL ? Double(truncating: Decimal(mgdl).asMmolL as NSNumber) : Double(mgdl)
    }
}
