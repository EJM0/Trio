import Foundation

/// The phone's Adaptive Smoothing (UKF) as one pass, shared by the phone's stored readings and the watch's loan
/// readings: 5-minute buckets (as AndroidAPS feeds its smoother), the filter, then each reading sampled from the
/// smoothed grid at its own time.
enum AdaptiveGlucoseSmoothing {
    static let windowHours: TimeInterval = 34
    static let windowLimit = 500
    static let minimumSmoothedGlucose: Decimal = 39

    /// Readings oldest first; each one's smoothed value, whole mg/dL and at least 39, or nil where the grid has none.
    static func smoothed(_ readings: [(date: Date, glucose: Int16)], smoother: UnscentedKalmanFilter) -> [Decimal?] {
        guard !readings.isEmpty else { return [] }
        // the filter takes newest first
        let values = readings.reversed().map {
            InMemoryGlucoseValue(timestamp: Int64($0.date.timeIntervalSince1970 * 1000), value: Double($0.glucose))
        }
        let grid = smoother.smooth(GlucoseBucketing.bucketed(values))
        guard !grid.isEmpty else { return readings.map { _ in nil } }
        return readings.map { reading in
            GlucoseBucketing.interpolatedSmoothed(at: Int64(reading.date.timeIntervalSince1970 * 1000), grid: grid).map {
                max(Decimal($0).rounded(toPlaces: 0), minimumSmoothedGlucose)
            }
        }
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
