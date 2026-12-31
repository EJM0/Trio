import Foundation
import MetalCharts
import SwiftUI

struct ForecastView: ChartContent {
    let preprocessedData: [(id: UUID, forecast: Forecast, forecastValue: ForecastValue)]
    let minForecast: [Int]
    let maxForecast: [Int]
    let units: GlucoseUnits
    let maxValue: Decimal
    let forecastDisplayType: ForecastDisplayType
    let lastDeterminationDate: Date
    /// Trailing edge of the chart's x-domain. The domain ends exactly at this same forecast
    /// (see `Home.StateModel.forecastEndMarker`), so clipping here only bites when the
    /// prediction runs past `Config.maxForecastHorizon` — otherwise the whole curve is drawn.
    let chartEndDate: Date

    var body: some ChartContent {
        if forecastDisplayType == .lines {
            drawForecastsLines()
        } else {
            drawForecastsCone()
        }
    }

    private func timeForIndex(_ index: Int32) -> Date {
        let currentTime = lastDeterminationDate
        let timeInterval = TimeInterval(index * 300)
        return currentTime.addingTimeInterval(timeInterval)
    }

    private func drawForecastsCone() -> some ChartContent {
        // Draw AreaMark for the forecast bounds
        ForEach(0 ..< max(minForecast.count, maxForecast.count), id: \.self) { index in
            if index < minForecast.count, index < maxForecast.count {
                let yMinMaxDelta = Decimal(minForecast[index] - maxForecast[index])
                let xValue = timeForIndex(Int32(index))

                // if distance between respective min and max is 0, provide a default range
                if yMinMaxDelta == 0 {
                    let yMinValue = units == .mgdL ? Decimal(minForecast[index] - 1) :
                        Decimal(minForecast[index] - 1)
                        .asMmolL
                    let yMaxValue = units == .mgdL ? Decimal(minForecast[index] + 1) :
                        Decimal(minForecast[index] + 1)
                        .asMmolL

                    if xValue <= chartEndDate {
                        AreaMark(
                            x: .value("Time", xValue),
                            // maxValue is already parsed to user units, no need to parse
                            yStart: .value("Min Value", yMinValue <= maxValue ? yMinValue : maxValue),
                            yEnd: .value("Max Value", yMaxValue <= maxValue ? yMaxValue : maxValue)
                        )
                        .foregroundStyle(Color.blue.opacity(0.5))
                        .interpolationMethod(.catmullRom)
                    }
                } else {
                    let yMinValue = units == .mgdL ? Decimal(minForecast[index]) : Decimal(minForecast[index])
                        .asMmolL
                    let yMaxValue = units == .mgdL ? Decimal(maxForecast[index]) : Decimal(maxForecast[index])
                        .asMmolL

                    if xValue <= chartEndDate {
                        AreaMark(
                            x: .value("Time", xValue),
                            // maxValue is already parsed to user units, no need to parse
                            yStart: .value("Min Value", yMinValue <= maxValue ? yMinValue : maxValue),
                            yEnd: .value("Max Value", yMaxValue <= maxValue ? yMaxValue : maxValue)
                        )
                        .foregroundStyle(Color.blue.opacity(0.5))
                        .interpolationMethod(.catmullRom)
                    }
                }
            }
        }
    }

    private func drawForecastsLines() -> some ChartContent {
        ForEach(preprocessedData, id: \.forecastValue.objectID) { tuple in
            let forecastValue = tuple.forecastValue
            let forecast = tuple.forecast
            let valueAsDecimal = Decimal(forecastValue.value)
            let displayValue = units == .mmolL ? valueAsDecimal.asMmolL : valueAsDecimal
            let xValue = timeForIndex(forecastValue.index)

            if xValue <= chartEndDate {
                LineMark(
                    x: .value("Time", xValue),
                    y: .value("Value", displayValue)
                )
                .foregroundStyle(by: .value("Predictions", forecast.type ?? ""))
                // Forecast values land every 5 min; linear interpolation turns that into a
                // visibly angular line. `.monotone` rounds it without overshooting, so the
                // curve never implies a predicted peak or dip that isn't in the data.
                .interpolationMethod(.monotone)
            }
        }
    }
}
