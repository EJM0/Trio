import Foundation

/// The phone's Adaptive Smoothing pass (`FetchGlucoseManager.ukfSmoothed`) for the watch's loan readings, which aren't
/// in Core Data. Keep the two the same; `WatchLoopPhoneEquivalenceTests.smoothing` compares them.
enum AdaptiveGlucoseSmoothing {
    static let windowHours: TimeInterval = 34
    static let windowLimit = 500

    /// Values aligned with `readings` (oldest first), in whole mg/dL: nil for rows before the newest gap of 12 min or
    /// more or the newest 38, floored raw while fewer than 4 readings follow it.
    static func smoothed(_ readings: [(date: Date, glucose: Int16)], smoother: UnscentedKalmanFilter) -> [Decimal?] {
        let minimumSmoothedGlucose: Decimal = 39
        let timestamps = readings.map { Int64($0.date.timeIntervalSince1970 * 1000) }
        let newestFirst = zip(readings, timestamps).reversed().map {
            InMemoryGlucoseValue(timestamp: $1, value: Double($0.glucose))
        }
        let window = GlucoseBucketing.recentWindow(newestFirst)
        var values = [Decimal?](repeating: nil, count: readings.count)

        // A merge keeps the newest timestamp, so absorbed rows sit up to 2 min before the oldest point.
        guard let oldest = window.last?.timestamp else { return values }
        let cutoff = oldest - 2 * 60000
        let rows = readings.indices.filter { timestamps[$0] >= cutoff && readings[$0].glucose > 38 }

        // Count stored readings, not merged points.
        guard rows.count >= 4 else {
            for i in rows { values[i] = max(Decimal(Int(readings[i].glucose)), minimumSmoothedGlucose) }
            return values
        }

        let grid = smoother.smooth(window)
        for i in rows {
            guard let s = GlucoseBucketing.interpolatedSmoothed(at: timestamps[i], grid: grid) else { continue }
            values[i] = max(Decimal(s).rounded(toPlaces: 0), minimumSmoothedGlucose)
        }
        return values
    }

    /// A smoother starting from the phone's learned state.
    static func smoother(state: Data?) -> UnscentedKalmanFilter {
        let smoother = UnscentedKalmanFilter()
        if let state, let decoded = try? JSONDecoder().decode(UnscentedKalmanFilter.PersistedState.self, from: state) {
            smoother.restore(decoded)
        }
        return smoother
    }
}
