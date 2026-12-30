import Foundation
import MetalCharts
import SwiftUI

extension MainChartCanvas {
    var cobIobChart: some View {
        Chart {
            drawCurrentTimeMarker()
            drawCOBIOBChart()
            // the projection is the phone's last own one; the watch doses now
            if !state.watchHoldsPump {
                drawIobProjection()
                drawCobProjection()
            }
        }
        .metalChartLegend(.hidden)
        .frame(height: cobIobHeight)
        .metalChartXAxis { mainChartXAxis }
        .metalChartYAxis { cobIobChartYAxis }
        .metalChartYScale(domain: combinedYDomain())
    }

    func combinedYDomain() -> ClosedRange<Double> {
        MainChartHelper.cobIobYDomain(
            minCob: state.minValueCobChart,
            maxCob: state.maxValueCobChart,
            minIob: state.minValueIobChart,
            maxIob: state.maxValueIobChart,
            minIsf: state.minValueIsfChart,
            maxIsf: state.maxValueIsfChart
        )
    }

    func drawCOBIOBChart() -> some ChartContent {
        // Filter out duplicate entries by `deliverAt`,
        // We sometimes get two determinations when editing carbs, one without the entry-to-be-edited and then another one after editing the entry.
        // We are fetching determinations in descending order, so the first one is the latter determination (with correct amounts), so keeping the first one encountered.
        var seenDates = Set<Date>()
        let filteredDeterminations = state.enactedAndNonEnactedDeterminations.filter { item in
            if let date = item.deliverAt {
                if seenDates.contains(date) {
                    // Already seen this date – filter it out.
                    return false
                } else {
                    seenDates.insert(date)
                    return true
                }
            }
            return true
        }

        return ForEach(filteredDeterminations) { item in

            // MARK: - COB line and area mark

            let amountCOB = Int(item.cob)
            let date: Date = item.deliverAt ?? Date()

            // Fixed styles + explicit series identity replace foregroundStyle(by:)/
            // position(by:), which dragged every mark through scale resolution.
            // `.unstacked` is required: dropping position(by:) let the default stacking
            // pile the IOB area on top of the COB area instead of on the baseline.
            LineMark(x: .value("Time", date), y: .value("Value", amountCOB), series: .value("Series", "COB"))
                .foregroundStyle(Color.orange)
            AreaMark(
                x: .value("Time", date),
                y: .value("Value", amountCOB),
                series: .value("Series", "COB"),
                stacking: .unstacked
            )
            .foregroundStyle(Color.orange)
            .opacity(0.2)

            // MARK: - IOB line and area mark

            let rawAmount = item.iob?.doubleValue ?? 0
            let amountIOB: Double = MainChartHelper.scaledIobAmount(rawAmount)

            AreaMark(
                x: .value("Time", date),
                y: .value("Amount", amountIOB),
                series: .value("Series", "IOB"),
                stacking: .unstacked
            )
            .foregroundStyle(Color.darkerBlue)
            .opacity(0.2)
            LineMark(x: .value("Time", date), y: .value("Amount", amountIOB), series: .value("Series", "IOB"))
                .foregroundStyle(Color.darkerBlue)

            // MARK: - ISF line (no fill)

            let isfValue = item.insulinSensitivity?.doubleValue ?? 0

            LineMark(x: .value("Time", date), y: .value("ISF", isfValue), series: .value("Series", "ISF"))
                .foregroundStyle(Color.white)
                .lineStyle(StrokeStyle(lineWidth: 1))
        }
    }

    // MARK: - Projected IOB/COB decay (dashed, from latest determination into the future)

    /// stale projections (older than the newest determination) render nothing
    private var projectionAnchor: Date {
        state.enactedAndNonEnactedDeterminations.first?.deliverAt ?? state.timerDate
    }

    /// The projection files can be up to one cycle newer than the newest
    /// determination (they are written before determineBasal); prepending the
    /// determination's own value bridges the gap so the dashed curves connect
    /// to the end of the historical lines.
    private func bridged(_ points: [ProjectionPoint], anchor: Date, anchorValue: Double?) -> [ProjectionPoint] {
        guard let first = points.first, first.date > anchor, let anchorValue else { return points }
        return [ProjectionPoint(date: anchor, value: anchorValue)] + points
    }

    func drawIobProjection() -> some ChartContent {
        let anchor = projectionAnchor
        let points = bridged(
            state.iobProjection.filter { $0.date >= anchor && $0.date <= state.endMarker },
            anchor: anchor,
            anchorValue: state.enactedAndNonEnactedDeterminations.first?.iob?.doubleValue
        )

        return ForEach(points) { point in
            let amount = MainChartHelper.scaledIobAmount(point.value)

            AreaMark(
                x: .value("Time", point.date),
                y: .value("Amount", amount),
                series: .value("Series", "IOBProjection"),
                stacking: .unstacked
            )
            .foregroundStyle(Color.darkerBlue)
            .opacity(0.1)
            LineMark(
                x: .value("Time", point.date),
                y: .value("Amount", amount),
                series: .value("Series", "IOBProjection")
            )
            .foregroundStyle(Color.darkerBlue.opacity(0.8))
            .lineStyle(StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
        }
    }

    func drawCobProjection() -> some ChartContent {
        let anchor = projectionAnchor
        let points = bridged(
            state.cobProjection.filter { $0.date >= anchor && $0.date <= state.endMarker },
            anchor: anchor,
            anchorValue: state.enactedAndNonEnactedDeterminations.first.map { Double($0.cob) }
        )

        return ForEach(points) { point in
            AreaMark(
                x: .value("Time", point.date),
                y: .value("Value", point.value),
                series: .value("Series", "COBProjection"),
                stacking: .unstacked
            )
            .foregroundStyle(Color.orange)
            .opacity(0.1)
            LineMark(
                x: .value("Time", point.date),
                y: .value("Value", point.value),
                series: .value("Series", "COBProjection")
            )
            .foregroundStyle(Color.orange.opacity(0.8))
            .lineStyle(StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
        }
    }
}
