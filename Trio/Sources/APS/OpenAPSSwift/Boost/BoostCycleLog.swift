import Foundation

/// One line per Boost cycle, phone or watch, in `Documents/logs/BoostCycles.jsonl` on the phone, for
/// `scripts/boost_report.py`: glucose, the first pass's dose, what Boost delivered or would deliver, its ML scores,
/// V5's meal state and the activity and sleep it saw.
enum BoostCycleLog {
    struct Entry: Codable, Equatable {
        var t: Date
        /// "phone" or "watch".
        var device: String
        var mode: String
        var bg: Double
        var delta: Double
        var iob: Double
        var cob: Double?
        var eventualBG: Double?
        var target: Double?
        /// The first pass: stock oref, or Boost's V1 engine in active mode.
        var baseSMB: Double
        var baseRate: Double?
        /// What the determination carries after Boost's second pass (the same as the base in shadow).
        var smb: Double
        var rate: Double?
        /// V5's dose: delivered in active mode, would-be in shadow.
        var v5Dose: Double
        var v5State: String
        var v5Score: Double
        var hardGate: String?
        /// Active mode only: "open", or what closed the Boost gate (`BoostLimit` raw value). nil in shadow and in
        /// lines from before 2026-12-02.
        var gate: String?
        var hypoRisk: Double?
        var mealLikely: Double?
        var asleep: Bool?
        var sleepState: String?
        var exercise: String?
        /// The person's own state's name while `exercise` is "custom".
        var exerciseName: String?
        var activityProfilePercent: Double?
        var activityTarget: Double?
        var postExercise: Bool?
        /// The target before a habitual workout applied; nil when not.
        var preWorkout: Bool?
        var heartRate: Double?
        var steps30: Double?
        var stepSource: String?
        var hrSource: String?
        /// Boost's part of the determination's reason.
        var boost: String
    }

    static let fileName = "BoostCycles.jsonl"
    /// Past this the log starts over, keeping the previous one as `.1`.
    static let maxBytes = 20_000_000
    private static let lock = NSLock()

    static var url: URL? {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first?
            .appendingPathComponent("logs", isDirectory: true)
            .appendingPathComponent(fileName)
    }

    /// The phone's writer; a watch cycle comes in with its determination record.
    static func append(_ entry: Entry, device: String) {
        var entry = entry
        entry.device = device
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = .sortedKeys
        guard var line = try? encoder.encode(entry) else { return }
        if entry.t >= last?.t ?? .distantPast { UserDefaults.standard.set(line, forKey: lastKey) }
        guard let url else { return }
        line.append(0x0A)
        lock.lock()
        defer { lock.unlock() }
        let files = FileManager.default
        try? files.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let size = (try? files.attributesOfItem(atPath: url.path))?[.size] as? Int, size > maxBytes {
            let old = url.appendingPathExtension("1")
            try? files.removeItem(at: old)
            try? files.moveItem(at: url, to: old)
        }
        if let handle = try? FileHandle(forWritingTo: url) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: line)
        } else {
            try? line.write(to: url)
        }
    }

    private static let lastKey = "boost.cycleLog.last"

    /// The newest cycle, phone or watch, for the Last Boost Run page.
    static var last: Entry? {
        guard let data = UserDefaults.standard.data(forKey: lastKey) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(Entry.self, from: data)
    }

    static func double(_ value: Decimal?) -> Double? {
        value.map { ($0 as NSDecimalNumber).doubleValue }
    }
}
