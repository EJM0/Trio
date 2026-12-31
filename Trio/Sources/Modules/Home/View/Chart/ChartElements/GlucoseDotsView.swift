import Foundation
import MetalCharts
import SwiftUI

/// One glucose reading, resolved for drawing.
///
/// Built once per data change by `Home.StateModel.rebuildGlucoseDots()`: the display-unit value, the dynamic colour and
/// the smoothed value are all worked out there, so the chart touches neither Core Data nor the colour calculation.
struct GlucoseDot: Equatable {
    let date: Date
    /// Already converted to the user's display units.
    let value: Decimal
    /// Smoothed value, in display units. `nil` when the reading carries none.
    let smoothed: Decimal?
    let isManual: Bool
    let color: Color
}

extension ClosedRange where Bound == Decimal {
    /// A mark outside the y domain is not drawn; one that must never go missing is pinned to the edge instead.
    func clamp(_ value: Decimal) -> Decimal { Swift.min(Swift.max(value, lowerBound), upperBound) }
}

/// The glucose readings, with the smoothed curve under them.
struct GlucoseDotsView: ChartContent {
    let points: [GlucoseDot]
    let isSmoothingEnabled: Bool
    let yDomain: ClosedRange<Decimal>

    private struct SmoothedPoint: Identifiable {
        let id: Int
        /// A reading without a smoothed value breaks the curve, so each stretch is a series of its own.
        let run: Int
        let date: Date
        let value: Decimal
    }

    private var smoothedPoints: [SmoothedPoint] {
        guard isSmoothingEnabled else { return [] }
        var run = 0
        return points.enumerated().compactMap { index, point in
            guard let smoothed = point.smoothed else {
                run += 1
                return nil
            }
            return SmoothedPoint(id: index, run: run, date: point.date, value: yDomain.clamp(smoothed))
        }
    }

    var body: some ChartContent {
        ForEach(smoothedPoints) { point in
            LineMark(
                x: .value("Time", point.date),
                y: .value("Value", point.value),
                series: .value("Type", "Smoothed-\(point.run)")
            )
            .foregroundStyle(Color.secondary)
            .lineStyle(.init(lineWidth: 2))
        }

        ForEach(points.indices, id: \.self) { index in
            let point = points[index]
            if point.isManual {
                PointMark(x: .value("Time", point.date), y: .value("Value", yDomain.clamp(point.value)))
                    .symbol {
                        Image(systemName: "drop.fill").font(.caption2).bold().foregroundStyle(.red)
                    }
            } else {
                PointMark(x: .value("Time", point.date), y: .value("Value", yDomain.clamp(point.value)))
                    .symbolSize(20)
                    .foregroundStyle(point.color)
            }
        }
    }
}
