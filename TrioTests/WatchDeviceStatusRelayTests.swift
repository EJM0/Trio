import Foundation
import Testing
@testable import Trio

@Suite("Watch device status relay") struct WatchDeviceStatusRelayTests {
    private func object(_ json: String) throws -> [String: Any] {
        try #require(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
    }

    @Test func nightscoutsOwnFieldsDontCount() throws {
        let ours = try object(#"{"device":"Trio","created_at":"2026-12-21T13:37:16.123Z","openaps":{"iob":{"iob":1.25}}}"#)
        let there = try object(
            #"{"_id":"abc","utcOffset":60,"device":"Trio","created_at":"2026-12-21T13:37:16.123Z","openaps":{"iob":{"iob":1.25}}}"#
        )
        #expect(BaseNightscoutManager.sameDeviceStatus(ours, there))
    }

    @Test func aDifferentValueIsNotTheSame() throws {
        let ours = try object(#"{"device":"Trio","openaps":{"iob":{"iob":1.25}}}"#)
        #expect(!BaseNightscoutManager.sameDeviceStatus(ours, try object(#"{"device":"Trio","openaps":{"iob":{"iob":1.3}}}"#)))
        #expect(!BaseNightscoutManager.sameDeviceStatus(ours, try object(#"{"device":"Trio"}"#)))
    }
}
