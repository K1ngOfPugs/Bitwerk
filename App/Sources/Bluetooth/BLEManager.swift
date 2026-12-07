import CoreBluetooth
import Foundation
import VAGKit

/// A Bluetooth LE device seen while scanning.
struct DiscoveredPeripheral: Identifiable, Equatable {
    let id: UUID
    var name: String
    var rssi: Int
    var advertisesDiagnosticService: Bool
    var lastSeen: Date

    /// OBDeleven 2nd gen / Pro advertise service FFE0 and a name with "OBD".
    var isLikelyOBDeleven: Bool {
        advertisesDiagnosticService || name.lowercased().contains("obd")
    }
}

enum BLEError: LocalizedError {
    case unavailable(String)
    case notFound
    case connectFailed(String)
    case serviceMissing
    case timeout
    case writeFailed(String)
    case disconnected

    var errorDescription: String? {
        switch self {
        case .unavailable(let s): return s
        case .notFound: return "The adapter is no longer in range."
        case .connectFailed(let s): return "Could not connect: \(s)"
        case .serviceMissing: return "This device is not an OBDeleven 2nd gen / Pro adapter (service FFE0 not found)."
        case .timeout: return "The adapter did not respond in time. Make sure no other app (OBDeleven, Car Scanner) is connected to it."
        case .writeFailed(let s): return "Bluetooth write failed: \(s)"
        case .disconnected: return "The adapter disconnected."
        }
    }
}

/// Scans for and connects to OBDeleven adapters. The central manager is created lazily so the
/// Bluetooth permission prompt only appears when the user starts looking for an adapter.
final class BLEManager: NSObject, ObservableObject, @unchecked Sendable {
    static let serviceUUID = CBUUID(string: "FFE0")
    static let characteristicUUID = CBUUID(string: "FFE1")

    @Published private(set) var state: CBManagerState = .unknown
    @Published private(set) var peripherals: [DiscoveredPeripheral] = []
    @Published private(set) var isScanning = false

    private var central: CBCentralManager?
    private let queue = DispatchQueue(label: "bitwerk.ble.central")
    private var known: [UUID: CBPeripheral] = [:]
    private var pendingScan = false
    private let lock = NSLock()
    private var connectContinuation: CheckedContinuation<CBPeripheral, Error>?
    private var connectingID: UUID?
    private var links: [UUID: BLELink] = [:]
    /// Peripherals we disconnected on purpose; their disconnect callback must not fail a new connection.
    private var cancelling: Set<UUID> = []

    var stateDescription: String? {
        switch state {
        case .poweredOff: return "Bluetooth is turned off."
        case .unauthorized: return "Bluetooth permission was denied. Allow it in Settings › Privacy › Bluetooth (in LiveContainer: for LiveContainer itself)."
        case .unsupported: return "This device does not support Bluetooth LE."
        default: return nil
        }
    }

    private func ensureCentral() {
        if central == nil {
            central = CBCentralManager(delegate: self, queue: queue, options: [CBCentralManagerOptionShowPowerAlertKey: true])
        }
    }

    func startScan() {
        ensureCentral()
        queue.async { [self] in
            guard let central else { return }
            if central.state == .poweredOn {
                central.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: true])
                publish { self.isScanning = true }
            } else {
                pendingScan = true
            }
        }
    }

    func stopScan() {
        queue.async { [self] in
            pendingScan = false
            central?.stopScan()
            publish { self.isScanning = false }
        }
    }

    private func publish(_ block: @escaping () -> Void) {
        DispatchQueue.main.async(execute: block)
    }

    /// Connects, discovers FFE0/FFE1 and enables notifications.
    func connect(_ id: UUID, timeout: TimeInterval = 15) async throws -> BLELink {
        ensureCentral()
        stopScan()
        let peripheral: CBPeripheral = try await withCheckedThrowingContinuation { continuation in
            queue.async { [self] in
                guard let central, central.state == .poweredOn else {
                    continuation.resume(throwing: BLEError.unavailable(stateDescription ?? "Bluetooth is not ready."))
                    return
                }
                guard let p = known[id] ?? central.retrievePeripherals(withIdentifiers: [id]).first else {
                    continuation.resume(throwing: BLEError.notFound)
                    return
                }
                known[id] = p
                lock.lock()
                connectContinuation = continuation
                connectingID = id
                lock.unlock()
                central.connect(p, options: nil)
                queue.asyncAfter(deadline: .now() + timeout) { [weak self] in
                    guard let self, let pending = self.takeConnectContinuation(for: id) else { return }
                    pending.resume(throwing: BLEError.timeout)
                    self.central?.cancelPeripheralConnection(p)
                }
            }
        }
        let link = BLELink(peripheral: peripheral, queue: queue)
        register(link)
        do {
            try await link.setup(timeout: timeout)
        } catch {
            disconnect(link)
            throw error
        }
        return link
    }

    private func register(_ link: BLELink) {
        lock.lock(); defer { lock.unlock() }
        links[link.peripheral.identifier] = link
    }

    private func takeConnectContinuation(for id: UUID) -> CheckedContinuation<CBPeripheral, Error>? {
        lock.lock(); defer { lock.unlock() }
        guard connectingID == id, let c = connectContinuation else { return nil }
        connectContinuation = nil
        connectingID = nil
        return c
    }

    func disconnect(_ link: BLELink) {
        queue.async { [self] in
            link.markClosed()
            let state = link.peripheral.state
            guard state == .connected || state == .connecting else { return }
            lock.lock(); cancelling.insert(link.peripheral.identifier); lock.unlock()
            central?.cancelPeripheralConnection(link.peripheral)
        }
    }
}

extension BLEManager: CBCentralManagerDelegate {
    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        let s = central.state
        publish { self.state = s }
        if s == .poweredOn, pendingScan {
            pendingScan = false
            central.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: true])
            publish { self.isScanning = true }
        }
        if s != .poweredOn {
            publish { self.isScanning = false }
        }
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral, advertisementData: [String: Any], rssi RSSI: NSNumber) {
        let services = (advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID]) ?? []
        let name = (advertisementData[CBAdvertisementDataLocalNameKey] as? String) ?? peripheral.name
        // Nameless devices without the diagnostic service are not interesting.
        guard name != nil || services.contains(Self.serviceUUID) else { return }
        known[peripheral.identifier] = peripheral
        let entry = DiscoveredPeripheral(id: peripheral.identifier, name: name ?? "Unnamed device", rssi: RSSI.intValue,
                                         advertisesDiagnosticService: services.contains(Self.serviceUUID), lastSeen: Date())
        publish {
            if let index = self.peripherals.firstIndex(where: { $0.id == entry.id }) {
                var updated = entry
                updated.advertisesDiagnosticService = entry.advertisesDiagnosticService || self.peripherals[index].advertisesDiagnosticService
                self.peripherals[index] = updated
            } else {
                self.peripherals.append(entry)
            }
            self.peripherals.sort { a, b in
                if a.isLikelyOBDeleven != b.isLikelyOBDeleven { return a.isLikelyOBDeleven }
                return a.rssi > b.rssi
            }
        }
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        takeConnectContinuation(for: peripheral.identifier)?.resume(returning: peripheral)
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        takeConnectContinuation(for: peripheral.identifier)?.resume(throwing: BLEError.connectFailed(error?.localizedDescription ?? "unknown error"))
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        let id = peripheral.identifier
        lock.lock()
        let wasCancelled = cancelling.remove(id) != nil
        var link = links[id]
        if wasCancelled, let current = link, current.isOpen {
            // A newer connection to the same adapter already exists: keep it.
            link = nil
        }
        if link != nil { links[id] = nil }
        lock.unlock()
        if !wasCancelled {
            takeConnectContinuation(for: id)?.resume(throwing: BLEError.disconnected)
        }
        link?.handleDisconnect(error)
    }
}

/// `ByteLink` over the OBDeleven FFE1 characteristic.
final class BLELink: NSObject, ByteLink, CBPeripheralDelegate, @unchecked Sendable {
    var onReceive: (([UInt8]) -> Void)?
    var onDisconnect: ((Error?) -> Void)?
    let peripheral: CBPeripheral
    private let queue: DispatchQueue
    private var characteristic: CBCharacteristic?
    private let lock = NSLock()
    private var open = false
    private var setupContinuation: CheckedContinuation<Void, Error>?
    private var writeContinuation: CheckedContinuation<Void, Error>?
    private let writeGate = AsyncSerialGate()
    /// Bytes per GATT write (the vendor app never negotiates the MTU).
    let chunkSize = 20

    var isOpen: Bool {
        lock.lock(); defer { lock.unlock() }
        return open
    }

    var linkDescription: String {
        "\(peripheral.name ?? "OBDeleven") · BLE"
    }

    /// "write" or "write without response", as advertised by FFE1.
    var writeStyle: String {
        guard let c = characteristic else { return "-" }
        return c.properties.contains(.write) ? "write" : "writeWithoutResponse"
    }

    init(peripheral: CBPeripheral, queue: DispatchQueue) {
        self.peripheral = peripheral
        self.queue = queue
        super.init()
        peripheral.delegate = self
    }

    func setup(timeout: TimeInterval) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            queue.async { [self] in
                lock.lock(); setupContinuation = continuation; lock.unlock()
                peripheral.discoverServices([BLEManager.serviceUUID])
                queue.asyncAfter(deadline: .now() + timeout) { [weak self] in
                    self?.finishSetup(.failure(BLEError.timeout))
                }
            }
        }
    }

    private func finishSetup(_ result: Result<Void, Error>) {
        lock.lock()
        let c = setupContinuation
        setupContinuation = nil
        if case .success = result { open = true }
        lock.unlock()
        c?.resume(with: result)
    }

    func markClosed() {
        lock.lock(); open = false; lock.unlock()
    }

    func handleDisconnect(_ error: Error?) {
        lock.lock()
        open = false
        let w = writeContinuation
        writeContinuation = nil
        lock.unlock()
        w?.resume(throwing: BLEError.disconnected)
        finishSetup(.failure(BLEError.disconnected))
        onDisconnect?(error)
    }

    // MARK: ByteLink

    func write(_ bytes: [UInt8]) async throws {
        try await writeGate.run {
            guard isOpen, let characteristic else { throw DiagnosticError.notConnected }
            let withResponse = characteristic.properties.contains(.write)
            var index = 0
            while index < bytes.count {
                let end = min(index + chunkSize, bytes.count)
                let chunk = Data(bytes[index..<end])
                if withResponse {
                    try await writeWithResponse(chunk, to: characteristic)
                } else {
                    var waited = 0
                    while !peripheral.canSendWriteWithoutResponse && waited < 200 {
                        try await Task.sleep(nanoseconds: 5_000_000)
                        waited += 1
                    }
                    queue.async { [peripheral] in peripheral.writeValue(chunk, for: characteristic, type: .withoutResponse) }
                }
                index = end
            }
        }
    }

    private func writeWithResponse(_ data: Data, to characteristic: CBCharacteristic) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            queue.async { [self] in
                lock.lock(); writeContinuation = continuation; lock.unlock()
                peripheral.writeValue(data, for: characteristic, type: .withResponse)
                queue.asyncAfter(deadline: .now() + 3) { [weak self] in
                    guard let self else { return }
                    self.lock.lock()
                    let pending = self.writeContinuation
                    self.writeContinuation = nil
                    self.lock.unlock()
                    pending?.resume(throwing: BLEError.timeout)
                }
            }
        }
    }

    // MARK: CBPeripheralDelegate

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard let service = peripheral.services?.first(where: { $0.uuid == BLEManager.serviceUUID }) else {
            finishSetup(.failure(BLEError.serviceMissing))
            return
        }
        peripheral.discoverCharacteristics([BLEManager.characteristicUUID], for: service)
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        guard let c = service.characteristics?.first(where: { $0.uuid == BLEManager.characteristicUUID }) else {
            finishSetup(.failure(BLEError.serviceMissing))
            return
        }
        lock.lock(); characteristic = c; lock.unlock()
        peripheral.setNotifyValue(true, for: c)
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        if let error {
            finishSetup(.failure(BLEError.connectFailed(error.localizedDescription)))
        } else if characteristic.isNotifying {
            finishSetup(.success(()))
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard error == nil, let data = characteristic.value, !data.isEmpty else { return }
        onReceive?([UInt8](data))
    }

    func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
        lock.lock()
        let c = writeContinuation
        writeContinuation = nil
        lock.unlock()
        if let error {
            c?.resume(throwing: BLEError.writeFailed(error.localizedDescription))
        } else {
            c?.resume()
        }
    }
}
