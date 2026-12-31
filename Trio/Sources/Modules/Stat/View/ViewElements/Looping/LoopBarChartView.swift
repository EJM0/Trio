import MetalCharts
import SwiftUI

struct LoopBarChartView: View {
    let loopStatRecords: [LoopStatRecord]
    let selectedInterval: Stat.StateModel.StatsTimeIntervalWithCustom
    let statsData: [LoopStatsProcessedData]
    /// Whether the window covers more than one day. `.custom` can be either, and the numbers
    /// behind these bars are always per-day averages — only the label has to say so.
    let spansMultipleDays: Bool

    /// A one-day window's per-day average *is* its count, so the bare label is honest there.
    private var showsPerDayAverages: Bool {
        switch selectedInterval {
        case .day: return false
        case .custom: return spansMultipleDays
        case .month,
             .total,
             .twoWeeks,
             .week: return true
        }
    }

    var body: some View {
        VStack(spacing: 20) {
            Chart(statsData, id: \.category) { data in
                // the axis ends at 100 % and Charts doesn't clip, so a longer bar would run off the card;
                // the annotation still shows the real count
                BarMark(
                    x: .value("Percentage", min(data.percentage, 100)),
                    y: .value("Category", data.category.displayName)
                )
                .cornerRadius(5)
                .foregroundStyle(data.category == .successfulLoop ? Color.blue : Color.green)
                .annotation(position: .overlay) {
                    HStack {
                        Text(annotationText(for: data))
                            .font(.callout)
                            .foregroundStyle(.white)
                    }
                }
            }
            .metalChartYAxis {
                AxisMarks { value in
                    if let category = value.as(String.self) {
                        AxisValueLabel {
                            Text(category)
                                .font(.footnote)
                        }
                    }
                }
            }
            .metalChartXAxis {
                AxisMarks(preset: .aligned, position: .bottom) { value in
                    if let percentage = value.as(Double.self) {
                        if showsPerDayAverages {
                            AxisValueLabel(anchor: .top) {
                                Text((percentage / 100).formatted(.wholePercent))
                                    .font(.footnote)
                            }
                        }
                        AxisGridLine()
                    }
                }
            }
            .metalChartXScale(domain: 0 ... 100)
            .frame(height: 200)
            .padding()
            .accessibilityElement(children: .contain)
            .accessibilityLabel(Text("Looping performance bar chart"))
        }
    }

    private func annotationText(for data: LoopStatsProcessedData) -> String {
        if data.category == .successfulLoop {
            return "\(data.count) " + (
                showsPerDayAverages
                    ? String(localized: "Loops per Day")
                    : String(localized: "Loops")
            )
        }
        return "\(data.count) " + (
            showsPerDayAverages
                ? String(localized: "Readings per Day")
                : String(localized: "Readings")
        )
    }
}
