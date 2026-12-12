import Foundation

/// The phone's glucose smoothing as one pass, shared by the phone's stored readings and the watch's loan readings:
/// the double-exponential smoother and the Adaptive Smoothing UKF both run over the window, and the selected one
/// feeds oref.
enum AdaptiveGlucoseSmoothing {
    static let windowHours: TimeInterval = 34
    static let windowLimit = 500
    static let minimumSmoothedGlucose: Decimal = 39
    static let xDripErrorGlucose: Int16 = 38

    struct Result {
        /// Both aligned with the readings (oldest first). Nil keeps whatever was stored before.
        var exponential: [Decimal?]
        var ukf: [Decimal?]
        /// Points the UKF smoothed: the readings after the newest gap of 12 min or more, close pairs merged.
        var ukfWindowCount: Int

        func selected(useUKF: Bool) -> [Decimal?] { useUKF ? ukf : exponential }
    }

    /// Readings oldest first. Each value is whole mg/dL and at least 39; nil for readings before the newest gap of
    /// 12 min or more. While fewer than 4 readings follow that gap, both give the raw value floored at 39.
    static func smooth(_ readings: [(date: Date, glucose: Int16)], smoother: UnscentedKalmanFilter) -> Result {
        let exponential = ExponentialSmoother.smooth(values: readings.map { Int($0.glucose) }, dates: readings.map(\.date))
        let ukf = ukfSmoothed(readings, smoother: smoother)
        return Result(exponential: exponential, ukf: ukf.values, ukfWindowCount: ukf.windowCount)
    }

    /// The selected smoother's values, with no value for a 38 (an xDrip error state), so oref reads the raw value.
    static func smoothed(
        _ readings: [(date: Date, glucose: Int16)],
        useUKF: Bool,
        smoother: UnscentedKalmanFilter
    ) -> [Decimal?] {
        zip(readings, smooth(readings, smoother: smoother).selected(useUKF: useUKF)).map { reading, value in
            reading.glucose == xDripErrorGlucose ? nil : value
        }
    }

    private static func ukfSmoothed(
        _ readings: [(date: Date, glucose: Int16)],
        smoother: UnscentedKalmanFilter
    ) -> (values: [Decimal?], windowCount: Int) {
        var values = [Decimal?](repeating: nil, count: readings.count)
        let timestamps = readings.map { Int64($0.date.timeIntervalSince1970 * 1000) }
        // the filter takes newest first
        let newestFirst = zip(readings, timestamps).reversed().map {
            InMemoryGlucoseValue(timestamp: $1, value: Double($0.glucose))
        }
        let window = GlucoseBucketing.recentWindow(newestFirst)
        // A merge keeps the newest timestamp, so absorbed rows sit up to 2 min before the oldest point.
        guard let oldest = window.last?.timestamp else { return (values, 0) }
        let cutoff = oldest - 2 * 60000
        let rows = readings.indices.filter { timestamps[$0] >= cutoff }

        // Count stored readings, as the exponential smoother does, not merged points.
        guard rows.count >= 4 else {
            for i in rows { values[i] = max(Decimal(Int(readings[i].glucose)), minimumSmoothedGlucose) }
            return (values, window.count)
        }

        let grid = smoother.smooth(window)
        for i in rows {
            guard let s = GlucoseBucketing.interpolatedSmoothed(at: timestamps[i], grid: grid) else { continue }
            values[i] = max(Decimal(s).rounded(toPlaces: 0), minimumSmoothedGlucose)
        }
        return (values, window.count)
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
