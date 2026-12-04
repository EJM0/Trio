import Foundation

struct DeterminationData {
    let cob: Int
    let tdd: Decimal
    let target: Decimal
    let date: Date?
    let minForecast: [Int]
    let maxForecast: [Int]
    let forecastLines: [(type: String, values: [Int])]
    var boost: LiveActivityAttributes.BoostLine?
}

extension DeterminationData {
    /// Cone bounds and per-type lines, 2 hours of each; iob is hidden while cob or uam predict, as on the phone.
    static func forecasts(_ lines: [(type: String, values: [Int])])
        -> (min: [Int], max: [Int], lines: [(type: String, values: [Int])])
    {
        // the iob line stays with cob or uam active, unlike the phone's chart (7310a00d7)
        let shown = lines.sorted { $0.type < $1.type }
            .map { (type: $0.type, values: Array($0.values.prefix(24))) }
            .filter { !$0.values.isEmpty }
        let count = shown.map(\.values.count).min() ?? 0
        let columns = (0 ..< count).map { index in shown.map { $0.values[index] } }
        return (columns.map { $0.min() ?? 0 }, columns.map { $0.max() ?? 0 }, shown)
    }

    /// While Apple Watch has the pump the phone doesn't loop: the watch's last loop stands in for the phone's
    /// determination. Its values count only while they are as fresh as Home shows them.
    static func watch(
        _ mode: LiveActivityAttributes.WatchMode,
        status: WatchLoanLoopStatus?,
        phone: DeterminationData?,
        now: Date
    ) -> DeterminationData {
        let fresh = status.flatMap { now.timeIntervalSince($0.at) <= TrioOnWatchPhoneStatus.mirrorMaxAge ? $0 : nil }
        let forecasts = forecasts((fresh?.forecastLines ?? [:]).map { (type: $0.key, values: $0.value) })
        return DeterminationData(
            cob: fresh?.cob.map { Int(truncating: $0 as NSNumber) } ?? 0,
            tdd: phone?.tdd ?? 0,
            target: phone?.target ?? 100,
            date: mode.lastLoop,
            minForecast: forecasts.min,
            maxForecast: forecasts.max,
            forecastLines: forecasts.lines
        )
    }
}
