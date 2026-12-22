import CoreBluetooth
import Foundation
import MedtrumKit
import OmnipodKit
import Testing

@testable import Trio

@Suite("Watch loan: finding the pump before a take back") struct PumpReachTests {
    private func services(_ ids: [String]) -> [String: Any] {
        [CBAdvertisementDataServiceUUIDsKey: ids.map(CBUUID.init(string:))]
    }

    @Test("DASH is found by its address, not by another pod's") func dash() {
        let pod = services(["4024", "C001", "000A", "1F0E", "89F2", "0814", "6DB1", "0006", "E451"])
        #expect(PumpAdvertisement.isDash(pod, address: 0x1F0E_89F2))
        #expect(!PumpAdvertisement.isDash(pod, address: 0x1F0E_89F3))
        let unpaired = services(["4024", "C001", "000A", "FFFF", "FFFE", "0814", "6DB1", "0006", "E451"])
        #expect(!PumpAdvertisement.isDash(unpaired, address: 0x1F0E_89F2))
        #expect(!PumpAdvertisement.isDash([:], address: 0x1F0E_89F2))
    }

    @Test("Omnipod 5 is found by its controller, also while it alerts") func omnipod5() {
        for state in ["00", "02"] {
            let pod = services(["CE1F923D-C539-48EA-7300-0A17B3C9F4" + state])
            #expect(PumpAdvertisement.isOmnipod5(pod, controllerID: 0x17B3_C9F4))
            #expect(!PumpAdvertisement.isOmnipod5(pod, controllerID: 0x17B3_C9F8))
        }
    }

    @Test("A Medtrum patch is found by its serial number") func medtrum() {
        let serial = Data([0x11, 0x22, 0x33, 0x44])
        let patch: [String: Any] = [
            CBAdvertisementDataLocalNameKey: "MT",
            CBAdvertisementDataManufacturerDataKey: Data([0xAA, 0xBB]) + serial + Data([1, 1])
        ]
        #expect(PumpAdvertisement.isMedtrum(patch, serial: serial))
        #expect(!PumpAdvertisement.isMedtrum(patch, serial: Data([0x11, 0x22, 0x33, 0x45])))
        #expect(!PumpAdvertisement.isMedtrum(patch, serial: Data()))
        #expect(!PumpAdvertisement.isMedtrum([CBAdvertisementDataLocalNameKey: "MT"], serial: serial))
    }

    @Test("The kit still saves the fields a pod is found by") func podFields() throws {
        let manager = try #require(OmniPumpManager(rawState: [
            "version": 1,
            "podType": UInt8(4),
            "controllerId": UInt32(0x17B3_C9F4),
            "podId": UInt32(0x17B3_C9F5),
            "basalSchedule": ["entries": [["rate": 1.0, "startTime": 0.0]]],
            "podState": [
                "address": UInt32(0x17B3_C9F5),
                "lotNo": UInt32(1),
                "lotSeq": UInt32(2),
                "firmwareVersion": "4.10.0",
                "iFirmwareVersion": "1.3.0",
                "suspended": false
            ] as [String: Any]
        ]))
        #expect(manager.rawState["podType"] as? UInt8 == 4)
        #expect((manager.rawState["podState"] as? [String: Any])?["address"] as? UInt32 == 0x17B3_C9F5)
        #expect(manager.rawState["controllerId"] as? UInt32 == 0x17B3_C9F4)
    }
}
