import Foundation
import MetalCharts
import SwiftUI

/// Treatment markers — boluses, carb entries and FPUs — with their dose and gram labels. Boluses hang above the glucose
/// curve, carbs below it, FPUs sit on the baseline.
struct TreatmentsView: ChartContent {
    /// Ascending: the series the markers' heights are looked up in.
    let glucose: [GlucoseDot]
    let insulin: [PumpEventStored]
    let carbs: [CarbEntryStored]
    let fpus: [CarbEntryStored]

    let units: GlucoseUnits
    let bolusDisplayThreshold: BolusDisplayThreshold
    /// Average SMB × multiplier, pre-computed by the state model. `nil` means no cutoff applies, so every label shows.
    let smbBolusDisplayCutoff: Decimal?
    /// Baseline the FPU dots sit on, in display units — the bottom of the plotted range.
    let fpuBaseline: Decimal
    let yDomain: ClosedRange<Decimal>

    var body: some ChartContent {
        drawBoluses()
        drawCarbs()
        drawFPUs()
    }

    private struct Marker: Identifiable {
        let id: Int
        let date: Date
        let y: Decimal
        let size: CGFloat
        let label: String?
    }

    /// The curve at a treatment's time, offset clear of it.
    private func curveAnchor(at date: Date, offset: Decimal) -> Decimal? {
        MainChartHelper.timeToNearestGlucose(glucoseValues: glucose, time: date.timeIntervalSince1970)
            .map { yDomain.clamp($0.value + offset) }
    }

    private var bolusMarkers: [Marker] {
        let offset = MainChartHelper.bolusOffset(units: units)
        return insulin.enumerated().compactMap { index, event in
            guard let bolus = event.bolus, let date = event.timestamp else { return nil }
            let amount = (bolus.amount ?? 0 as NSDecimalNumber).decimalValue
            guard amount != 0, let y = curveAnchor(at: date, offset: offset) else { return nil }
            let labelled = MainChartHelper.showsBolusLabel(
                amount: amount,
                threshold: bolusDisplayThreshold,
                smbCutoff: smbBolusDisplayCutoff
            )
            return Marker(
                id: index,
                date: date,
                y: y,
                size: MainChartHelper.Config.bolusSize
                    + CGFloat(truncating: amount as NSNumber) * MainChartHelper.Config.bolusScale,
                label: labelled ? amount.formatted(.insulin) : nil
            )
        }
    }

    private var carbMarkers: [Marker] {
        let offset = MainChartHelper.bolusOffset(units: units)
        return carbs.enumerated().compactMap { index, entry in
            guard let date = entry.date, let y = curveAnchor(at: date, offset: -offset) else { return nil }
            return Marker(
                id: index,
                date: date,
                y: y,
                size: min(
                    MainChartHelper.Config.carbsSize + CGFloat(entry.carbs) * MainChartHelper.Config.carbsScale,
                    MainChartHelper.Config.maxCarbSize
                ),
                label: Formatter.integerFormatter.string(from: entry.carbs as NSNumber) ?? ""
            )
        }
    }

    private func drawBoluses() -> some ChartContent {
        ForEach(bolusMarkers) { marker in
            if let label = marker.label {
                triangle(marker, pointsDown: true)
                    .annotation(
                        position: .top,
                        spacing: 2,
                        overflowResolution: .init(x: .disabled, y: .disabled)
                    ) { markerLabel(label) }
            } else {
                triangle(marker, pointsDown: true)
            }
        }
    }

    private func drawCarbs() -> some ChartContent {
        ForEach(carbMarkers) { marker in
            triangle(marker, pointsDown: false)
                .annotation(
                    position: .bottom,
                    spacing: 2,
                    overflowResolution: .init(x: .disabled, y: .disabled)
                ) { markerLabel(marker.label ?? "") }
        }
    }

    private func triangle(_ marker: Marker, pointsDown: Bool) -> some ChartContent {
        PointMark(x: .value("Time", marker.date), y: .value("Value", marker.y))
            .symbol(TreatmentTriangleSymbol(pointsDown: pointsDown))
            .symbolSize(CGSize(width: marker.size, height: marker.size))
            .foregroundStyle(pointsDown ? Color.insulin : Color.orange)
    }

    private func markerLabel(_ text: String) -> some View {
        Text(text).font(.caption2).foregroundStyle(Color.primary).fixedSize()
    }

    private func drawFPUs() -> some ChartContent {
        ForEach(fpus) { entry in
            if let date = entry.date {
                PointMark(x: .value("Time", date), y: .value("Value", fpuBaseline))
                    .symbolSize((MainChartHelper.Config.fpuSize + CGFloat(entry.carbs) * MainChartHelper.Config.carbsScale) * 1.8)
                    .foregroundStyle(Color.brown)
            }
        }
    }
}
