import CoreBluetooth
import Foundation

/// Listens for the pump's own Bluetooth advertisement to tell whether this phone can reach it. Never connects, so the
/// watch keeps the pump.
final class PumpReachScan: NSObject, CBCentralManagerDelegate {
    private let isPump: ([String: Any]) -> Bool
    private let queue = DispatchQueue(label: "WatchLoan.pumpReachScan")
    private var central: CBCentralManager?
    private var done: CheckedContinuation<Bool?, Never>?

    private init(isPump: @escaping ([String: Any]) -> Bool) {
        self.isPump = isPump
    }

    /// Nil when this device cannot tell.
    static func finds(within limit: TimeInterval, isPump: @escaping ([String: Any]) -> Bool) async -> Bool? {
        let scan = PumpReachScan(isPump: isPump)
        return await withCheckedContinuation { continuation in
            scan.queue.async {
                scan.done = continuation
                scan.central = CBCentralManager(delegate: scan, queue: scan.queue)
            }
            scan.queue.asyncAfter(deadline: .now() + limit) { scan.finish(false) }
        }
    }

    private func finish(_ found: Bool?) {
        guard let done else { return }
        self.done = nil
        if central?.state == .poweredOn { central?.stopScan() }
        central = nil
        done.resume(returning: found)
    }

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        switch central.state {
        case .poweredOn:
            // a scan response can complete the first advertisement, so repeats are needed
            central.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: true])
        case .resetting,
             .unknown:
            break
        case .unsupported:
            finish(nil)
        default:
            finish(false)
        }
    }

    func centralManager(
        _: CBCentralManager,
        didDiscover _: CBPeripheral,
        advertisementData: [String: Any],
        rssi _: NSNumber
    ) {
        if isPump(advertisementData) { finish(true) }
    }
}

/// How each pump names itself while nothing is connected to it, by the fields its kit finds it with.
enum PumpAdvertisement {
    /// DASH advertises its address in the fourth and fifth service.
    static func isDash(_ data: [String: Any], address: UInt32) -> Bool {
        let services = serviceIDs(data)
        return services.count == 9 && services[0] == "4024" && services[3] + services[4] == String(format: "%08X", address)
    }

    /// Omnipod 5 advertises the controller it was paired with; the last byte is its alert state.
    static func isOmnipod5(_ data: [String: Any], controllerID: UInt32) -> Bool {
        serviceIDs(data).contains { $0.hasPrefix(String(format: "CE1F923D-C539-48EA-7300-0A%08X", controllerID)) }
    }

    /// A Medtrum patch puts its serial number after the two manufacturer bytes.
    static func isMedtrum(_ data: [String: Any], serial: Data) -> Bool {
        guard data[CBAdvertisementDataLocalNameKey] as? String == "MT",
              let bytes = data[CBAdvertisementDataManufacturerDataKey] as? Data
        else { return false }
        return !serial.isEmpty && Data(bytes.dropFirst(2).prefix(4)) == serial
    }

    private static func serviceIDs(_ data: [String: Any]) -> [String] {
        (data[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID] ?? []).map { $0.uuidString.uppercased() }
    }
}
