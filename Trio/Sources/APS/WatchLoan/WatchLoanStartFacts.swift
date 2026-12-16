import Foundation

/// What the watch's Start screen shows before the user confirms. The phone answers a live query with them.
struct WatchLoanStartFacts: Codable, Equatable {
    static let queryKey = "watchLoanStartFactsQuery"
    static let replyKey = "watchLoanStartFacts"

    var override: WatchLoanSnapshot.Adjustment?
    var tempTarget: WatchLoanSnapshot.Adjustment?
    var podEndsAt: Date?
    var sensorEndsAt: Date?
    /// The phone's pump is a Medtrum patch. Nil from a phone build that doesn't send it.
    var pumpIsPatch: Bool? = nil

    static func isQuery(_ payload: [String: Any]) -> Bool {
        payload[queryKey] != nil
    }
}

/// The phone's pump and sensor for the Trio on Watch page while the phone is in control. Part of every watch state.
struct WatchDeviceStatus: Codable, Hashable {
    var reservoir: Double?
    /// An Omnipod reports its reservoir only below 50 U.
    var reservoirAboveReadingLimit = false
    var pumpLastContact: Date?
    var pumpEndsAt: Date?
    var pumpIsPatch = false
    var sensorEndsAt: Date?
}
