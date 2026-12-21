import Foundation

extension UnscentedKalmanFilter {
    /// UKF values aligned with `rows` (oldest-first): nil for rows before the bucketed window and for a 38, floored
    /// raw while fewer than 4 readings are in it (as the exponential smoother does). Shared by the phone's smoothing
    /// pass and the watch's.
    func smoothedRows(_ rows: [(date: Date?, glucose: Int16)])
        -> (values: [Decimal?], windowCount: Int, didSmooth: Bool, didReset: Bool)
    {
        let minimumSmoothedGlucose: Decimal = 39
        let timestamps = rows.map { $0.date.map { Int64($0.timeIntervalSince1970 * 1000) } }
        let newestFirst = zip(rows, timestamps).reversed().compactMap { row, ts in
            ts.map { InMemoryGlucoseValue(timestamp: $0, value: Double(row.glucose)) }
        }
        let window = GlucoseBucketing.recentWindow(newestFirst)
        var values = [Decimal?](repeating: nil, count: rows.count)

        // A merge keeps the newest timestamp, so absorbed rows sit up to 2 min before the oldest point.
        guard let oldest = window.last?.timestamp else { return (values, 0, false, false) }
        let cutoff = oldest - 2 * 60000
        let smoothedRows = rows.indices.filter { (timestamps[$0] ?? .min) >= cutoff && rows[$0].glucose > 38 }

        // Count stored readings, as the exponential smoother does, not merged points.
        guard smoothedRows.count >= 4 else {
            for i in smoothedRows { values[i] = max(Decimal(Int(rows[i].glucose)), minimumSmoothedGlucose) }
            return (values, window.count, false, false)
        }

        let sessionBefore = persistedState.sensorSessionId
        let grid = smooth(window)
        for i in smoothedRows {
            guard let ts = timestamps[i], let s = GlucoseBucketing.interpolatedSmoothed(at: ts, grid: grid) else { continue }
            values[i] = max(Decimal(s).rounded(toPlaces: 0), minimumSmoothedGlucose)
        }
        return (values, window.count, true, persistedState.sensorSessionId != sessionBefore)
    }
}
