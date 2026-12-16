import Foundation

/// The phone's extra step and heart-rate sources (Diabettech's step feeds: the iPhone's pedometer, the Apple Watch's
/// own data, the Boost Garmin face), read by the phone's monitor for `BoostActivitySensor`. Windows are 5, 15, 30 and
/// 60 minutes; nil where a source could not read one. The watch has none during a loan.
struct BoostStepFeeds {
    var pedometerWindows: [Int?] = [nil, nil, nil, nil]
    var pedometerLive = false
    var pedometerToday: Int?
    /// A full pedometer read in the last 30 minutes, so one failed query does not end the lie-in.
    var pedometerRecentlyRead = false
    var watchWindows: [Int?] = [nil, nil, nil, nil]
    /// Current, worn, and counted by the watch's motion chip.
    var watchReliable = false
    var watchHeartRates: [(date: Date, bpm: Double)] = []
    var watchResting: (date: Date, bpm: Double)?
    var watchToday: Int?
    /// The watch's newest step minute and heart rate, and the pedometer's last read, for the status sheet.
    var watchLastReading: Date?
    /// The watch's newest step minute: where its windows end, for the lie-in.
    var watchStepsEndAt: Date?
    var pedometerLastRead: Date?
    var garminWindows: [Double?] = [nil, nil, nil, nil]
    var garminUsable = false
    /// How old the Garmin face's newest counter reading is: where its windows end, for the lie-in.
    var garminAgeMs: Double?
    var garminHeartRates: [(endMs: Double, bpm: Double)] = []
    var garminToday: Int?
    /// For the log.
    var note = ""
}

/// The temp targets and the override the loop reads, for the inactivity raise and Boost's own recovery target.
struct BoostTargets {
    var tempTargets: [TempTarget]
    var overrideRunning: Bool
    /// mg/dL; nil when the running override sets no target.
    var overrideTargetMgdl: Double?
}

/// Boost's post-exercise recovery temp target. It starts on a whole second, so its stored start still matches after JSON.
struct BoostRecoveryTarget: Equatable {
    var start: Date
    var targetMgdl: Decimal
    var minutes: Decimal

    static let name = "Boost recovery"

    init(startMs: Double, endMs: Double, targetMgdl: Double) {
        start = Date(timeIntervalSince1970: (startMs / 1000).rounded(.down))
        self.targetMgdl = Decimal(targetMgdl.rounded())
        minutes = Decimal(((endMs - startMs) / 60000).rounded())
    }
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
