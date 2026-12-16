import Foundation

/// What auto-config changed, for the Auto-Config page. Apart from `BoostRedriveStore`, which Redo first set-up clears.
enum BoostAutoConfigHistory {
    enum Source: String, Codable {
        case firstSetup
        case weekly
        case updateNow
        case reset
        case setFromHistory
        case redoFirstSetup
    }

    /// `setting` is a `BoostAutoConfigKnob` raw value or `trancheThreshold`; a switch is 0 or 1.
    struct Change: Codable, Equatable {
        var setting: String
        var old: Double
        var new: Double
    }

    /// A field added later must be optional, or the saved history no longer reads.
    struct Entry: Codable, Equatable, Identifiable {
        var date: Date
        var source: Source
        /// Empty when the run changed nothing.
        var changes: [Change]
        var id: Date { date }
    }

    static let trancheThreshold = "trancheThreshold"
    private static let limit = 50
    private static let key = "boost.autoconfig.history"
    private static let lock = NSLock()

    /// Newest first.
    static var entries: [Entry] {
        UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode([Entry].self, from: $0) } ?? []
    }

    static func add(_ entry: Entry) {
        lock.lock()
        defer { lock.unlock() }
        UserDefaults.standard.set(try? JSONEncoder().encode(Array(([entry] + entries).prefix(limit))), forKey: key)
    }
}
