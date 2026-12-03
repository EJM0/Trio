import Foundation

/// The feature vector Boost's models expect, built the way `BoostMlFeatureBuilder.kt` and
/// `DetermineBasalBoost.kt` build it (github.com/Diabettech/Boost, AGPL-3.0). Names follow
/// the Nightscout devicestatus fields the models were trained on: `iob_*` is `openaps.iob`,
/// `sug_*` is `openaps.suggested`. Glucose in mg/dL.
enum BoostFeatures {
    /// The fields with a `_lag0` … `_lag5` history in the 53-feature model.
    struct Snapshot: Codable, Equatable {
        var date: Date
        var cgm: Double
        var iob: Double
        var activity: Double
        var eventualBG: Double
        var recentSMB60: Double
        var minDelta: Double

        func value(of name: String) -> Double {
            switch name {
            case "cgm_mgdl": cgm
            case "iob_iob": iob
            case "iob_activity": activity
            case "sug_eventualBG": eventualBG
            case "recent_smb_units_60m": recentSMB60
            case "sug_minDelta": minDelta
            default: 0
            }
        }
    }

    /// The cycle a logged feature vector came from.
    static func snapshot(date: Date, features: [String: Double]) -> Snapshot? {
        guard let cgm = features["cgm_mgdl"], let eventualBG = features["sug_eventualBG"] else { return nil }
        return Snapshot(
            date: date,
            cgm: cgm,
            iob: features["iob_iob"] ?? 0,
            activity: features["iob_activity"] ?? 0,
            eventualBG: eventualBG,
            recentSMB60: features["recent_smb_units_60m"] ?? 0,
            minDelta: features["sug_minDelta"] ?? 0
        )
    }

    /// The last six cycles, five minutes apart, as the models were trained on.
    struct RingBuffer: Codable, Equatable {
        static let lookback = 6
        static let spacing: TimeInterval = 5 * 60
        static let spacingTolerance: TimeInterval = 30
        /// Six cycles span thirty minutes; older is not the preceding six cycles.
        static let staleAfter: TimeInterval = 35 * 60

        private(set) var snapshots: [Snapshot] = []

        /// A cycle sooner than a lag step after the newest replaces it, so extra loops (after a bolus
        /// or carbs) keep the five-minute steps; the newest reading in the interval wins.
        mutating func push(_ snapshot: Snapshot) {
            if let last = snapshots.last,
               snapshot.date.timeIntervalSince(last.date) < Self.spacing - Self.spacingTolerance
            {
                snapshots[snapshots.count - 1] = snapshot
                return
            }
            snapshots.append(snapshot)
            let oldest = snapshot.date.addingTimeInterval(-Self.staleAfter)
            snapshots.removeAll { $0.date < oldest }
            if snapshots.count > Self.lookback { snapshots.removeFirst(snapshots.count - Self.lookback) }
        }

        /// The other device's cycles newer than this buffer's newest, as if they had looped here: hands the
        /// history over at a watch loan's start and end.
        mutating func merge(_ other: RingBuffer) {
            let newest = snapshots.last?.date ?? .distantPast
            for snapshot in other.snapshots where snapshot.date > newest {
                push(snapshot)
            }
        }

        /// `lag` cycles ago, 0 being the newest; nil when the buffer is too short.
        func lagged(_ lag: Int) -> Snapshot? {
            let index = snapshots.count - 1 - lag
            return snapshots.indices.contains(index) ? snapshots[index] : nil
        }
    }

    /// The trend as the training data encoded it, from the 15-minute average delta (mg/dL per 5 min).
    static func directionNum(shortAvgDelta: Double) -> Double {
        switch shortAvgDelta {
        case let d where d > 15: 2
        case let d where d > 10: 1.5
        case let d where d > 5: 1
        case let d where d > -5: 0
        case let d where d > -10: -1
        case let d where d > -15: -1.5
        default: -2
        }
    }

    /// SMB units in the hour before `now`, and minutes since the last SMB (720 when none in 12 hours).
    static func smbHistory(_ pumpHistory: [PumpHistoryEvent], now: Date) -> (units60: Double, minutesSinceLast: Double) {
        let hourAgo = now.addingTimeInterval(-60 * 60)
        var units60: Double = 0
        var latest: Date?
        for event in pumpHistory where event.type == .bolus && event.isSMB == true && event.timestamp <= now {
            if event.timestamp >= hourAgo { units60 += ((event.amount ?? 0) as NSDecimalNumber).doubleValue }
            if latest.map({ event.timestamp > $0 }) ?? true { latest = event.timestamp }
        }
        let minutesSinceLast = latest.map { min(720, now.timeIntervalSince($0) / 60) } ?? 720
        return (units60, minutesSinceLast)
    }

    /// The vector in the model's order: `_lagN` names read the ring buffer (the current cycle when
    /// it is too short), everything else `statics` (0 when absent, as in Boost).
    static func vector(names: [String], current: Snapshot, ring: RingBuffer, statics: [String: Double]) -> [Double] {
        names.map { name in
            guard let marker = name.range(of: "_lag", options: .backwards),
                  let lag = Int(name[marker.upperBound...])
            else { return statics[name] ?? 0 }
            return (ring.lagged(lag) ?? current).value(of: String(name[..<marker.lowerBound]))
        }
    }
}
