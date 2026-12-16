import Foundation

/// Boost's running and learned state (V5 hypothesis, ML ring buffer, activity and sleep, meal times), carried to the
/// watch with a loan grant and back with each record batch, so whichever device loops goes on where the other stopped.
/// The newer side wins: each real Boost cycle stamps the state.
enum BoostLoanState {
    static let keys = [
        "boost_activity_snapshot_v2",
        "boost_sleep_history_v1",
        "boost_mealtime_history",
        BoostWorkoutTimes.startsKey,
        BoostWorkoutTimes.stateKey,
        "boost_ml_ring_buffer_v12",
        "boost_v5_persisted_state",
        "boost_v5_mode",
        BoostActivityStore.recoveryTtStartKey
    ]
    private static let writtenAtKey = "boost.loanState.writtenAt"
    private static let lastGenuineWakeKey = "lastGenuineWakeMs"
    private static let composedFloorKey = "composedFloorAllowed"

    static func touch(_ date: Date) {
        UserDefaults.standard.set(date.timeIntervalSince1970, forKey: writtenAtKey)
    }

    static func export(_ defaults: UserDefaults = .standard) -> Data? {
        let writtenAt = defaults.double(forKey: writtenAtKey)
        guard writtenAt > 0 else { return nil }
        var values: [String: Any] = [writtenAtKey: writtenAt]
        for key in keys {
            if let value = defaults.object(forKey: key) { values[key] = value }
        }
        values[lastGenuineWakeKey] = BoostActivityStore.lastGenuineWakeMs
        values[composedFloorKey] = BoostComposedFloorGate.allowed
        return try? PropertyListSerialization.data(fromPropertyList: values, format: .binary, options: 0)
    }

    /// Takes the other device's state when it is newer than this one's. Returns whether it did.
    @discardableResult static func adopt(_ data: Data?, into defaults: UserDefaults = .standard) -> Bool {
        guard let data,
              let values = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let writtenAt = values[writtenAtKey] as? Double,
              writtenAt > defaults.double(forKey: writtenAtKey)
        else { return false }
        for key in keys {
            if let value = values[key] { defaults.set(value, forKey: key) } else { defaults.removeObject(forKey: key) }
        }
        defaults.set(writtenAt, forKey: writtenAtKey)
        guard defaults == .standard else { return true }
        BoostV5Store.shared.dropCache()
        // a held tranche belongs to the loop that sized it
        BoostSecondPass.confirmTranche.reset()
        if let wake = values[lastGenuineWakeKey] as? Double, wake > BoostActivityStore.lastGenuineWakeMs {
            BoostActivityStore.lastGenuineWakeMs = wake
        }
        if let allowed = values[composedFloorKey] as? Bool { BoostComposedFloorGate.adopt(allowed: allowed, now: Date()) }
        return true
    }
}
