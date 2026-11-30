import Foundation

/// The watch's heart rate, steps and motion, sent to the phone at each CGM wake. The phone's Health store gets the
/// watch's samples late and can't be read while the phone is locked; these arrive within the reading's wake.
struct BoostWatchFeed: Codable, Equatable {
    static let messageKey = "boostWatchFeed"
    static let freshFor: TimeInterval = 10 * 60

    var at: Date
    /// One value a minute, the last 30 minutes.
    var heartRates: [SleepHrReading]
    var steps5: Int?
    var steps15: Int?
    var steps30: Int?
    var steps60: Int?
    var stepsToday: Int?
    var motion: BoostMotion?

    private static let lock = NSLock()
    nonisolated(unsafe) private static var stored: BoostWatchFeed?

    /// The newest feed the phone received.
    static var latest: BoostWatchFeed? {
        lock.lock()
        defer { lock.unlock() }
        return stored
    }

    /// Keeps the payload's feed when it is newer. False for a payload without one.
    @discardableResult static func receive(_ payload: [String: Any]) -> Bool {
        guard let data = payload[messageKey] as? Data, let feed = try? JSONCoding.decoder.decode(Self.self, from: data)
        else { return false }
        lock.lock()
        defer { lock.unlock() }
        if feed.at > stored?.at ?? .distantPast { stored = feed }
        return true
    }

    func payload() -> [String: Any]? {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .customISO8601
        return (try? encoder.encode(self)).map { [Self.messageKey: $0] }
    }
}

/// Core Motion's activity, ordered from still to most active: of phone and watch the more active counts.
enum BoostMotion: Int, Codable, Comparable {
    case unknown
    case stationary
    case automotive
    case walking
    case cycling
    case running

    static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
}

/// The night window and resting heart rate Boost's sleep detection used last, and where they came from.
struct BoostNightWindow: Codable, Equatable {
    var startMinute: Int
    var endMinute: Int
    var source: String
    var restingHr: Double

    private static let key = "boost.nightWindow"

    static func save(_ window: BoostNightWindow) {
        UserDefaults.standard.set(try? JSONEncoder().encode(window), forKey: key)
    }

    static var last: BoostNightWindow? {
        UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode(Self.self, from: $0) }
    }
}
