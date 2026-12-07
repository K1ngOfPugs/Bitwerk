import Foundation
import SwiftUI
import VAGKit

enum DemoProfile: String, CaseIterable, Identifiable {
    case mqb, pq
    var id: String { rawValue }

    var title: String {
        switch self {
        case .mqb: return "Golf 7 · MQB (UDS)"
        case .pq: return "Golf 6 · PQ35 (TP2.0 / KWP2000)"
        }
    }

    func makeCar() -> VirtualCar {
        switch self {
        case .mqb: return .mqbDemo()
        case .pq: return .pqDemo()
        }
    }
}

struct Banner: Identifiable, Equatable {
    let id = UUID()
    var kind: Callout.Kind
    var text: String

    static func == (a: Banner, b: Banner) -> Bool { a.id == b.id }
}

/// App-wide state: adapter connection, current vehicle, control units, write pipeline.
@MainActor
final class AppModel: ObservableObject {
    enum ConnectionState: Equatable {
        case disconnected
        case connecting(String)
        case identifying
        case connected
        case failed(String)

        var isConnected: Bool { self == .connected }
        var isBusy: Bool {
            switch self {
            case .connecting, .identifying: return true
            default: return false
            }
        }
    }

    @Published var connection: ConnectionState = .disconnected
    @Published private(set) var adapterInfo: AdapterInfo?
    @Published private(set) var adapterDetails: OBDelevenDeviceInfo?
    @Published private(set) var batteryVoltage: Double?
    @Published private(set) var demoProfile: DemoProfile?
    @Published private(set) var vehicle: VehicleScanResult?
    @Published var units: [ControlUnitInfo] = []
    @Published private(set) var scanProgress: ScanProgress?
    @Published private(set) var isScanning = false
    @Published var banner: Banner?
    /// Set when viewing a saved (offline) scan from the garage.
    @Published var offlineVehicle: SavedVehicle?

    let log = DiagnosticLog()
    let ble = BLEManager()
    let history: HistoryStore
    let garage: GarageStore
    let labels: LabelStore

    private(set) var interface: OBDelevenInterface?
    private var link: ByteLink?
    private var bleLink: BLELink?
    private var voltageTask: Task<Void, Never>?

    var isDemo: Bool { demoProfile != nil }
    var isConnected: Bool { connection.isConnected }

    var scanner: VehicleScanner? { interface.map { VehicleScanner(interface: $0) } }

    var vinInfo: VINInfo? {
        guard let vin = vehicle?.vin else { return nil }
        return VINDecoder.decode(vin)
    }

    var vehicleTitle: String {
        if let info = vinInfo, !info.title.isEmpty { return info.title }
        if let demoProfile { return demoProfile.title }
        return "Your vehicle"
    }

    var allowKWPCoding: Bool { UserDefaults.standard.bool(forKey: SettingsKey.allowKWPCoding) }

    init() {
        history = HistoryStore()
        garage = GarageStore()
        labels = LabelStore()
        log.recordWire = UserDefaults.standard.bool(forKey: SettingsKey.recordWire)
    }

    func unit(id: String) -> ControlUnitInfo? {
        units.first { $0.id == id } ?? offlineVehicle?.scan.units.first { $0.id == id }
    }

    func show(_ kind: Callout.Kind, _ text: String) {
        banner = Banner(kind: kind, text: text)
    }

    // MARK: Connection

    func connectDemo(_ profile: DemoProfile) async {
        disconnect(silently: true)
        forgetVehicle()
        connection = .connecting("Demo car")
        let (interface, link) = Simulator.makeInterface(car: profile.makeCar(), log: log)
        self.link = link
        do {
            connection = .identifying
            let details = try await interface.identify()
            finishConnect(interface: interface, details: details)
            demoProfile = profile
            log.add(.info, "Demo mode: \(profile.title)")
        } catch {
            connection = .failed(error.userMessage)
        }
    }

    func connect(to peripheral: DiscoveredPeripheral) async {
        disconnect(silently: true)
        connection = .connecting(peripheral.name)
        log.add(.info, "Connecting to \(peripheral.name)…")
        do {
            let link = try await ble.connect(peripheral.id)
            bleLink = link
            self.link = link
            connection = .identifying
            let adapter = OBDelevenAdapter(link: link, log: log)
            let saved = UserDefaults.standard.string(forKey: SettingsKey.wireForm).flatMap(OBDelevenAdapter.WireForm.init(rawValue:))
            guard let form = await adapter.probeWireForm(preferred: saved) else {
                throw DiagnosticError.link("The device did not answer as an OBDeleven adapter. Unplug and replug it, close other OBD apps and try again.")
            }
            UserDefaults.standard.set(form.rawValue, forKey: SettingsKey.wireForm)
            let interface = OBDelevenInterface(adapter: adapter, name: peripheral.name)
            let details = try await interface.identify()
            UserDefaults.standard.set(peripheral.id.uuidString, forKey: SettingsKey.lastAdapterID)
            // Chain onto the adapter's own handler (it fails the request in flight).
            let adapterHandler = link.onDisconnect
            link.onDisconnect = { [weak self] error in
                adapterHandler?(error)
                Task { @MainActor in self?.handleLinkLost() }
            }
            finishConnect(interface: interface, details: details)
        } catch {
            if let bleLink { ble.disconnect(bleLink) }
            bleLink = nil
            link = nil
            connection = .failed(error.userMessage)
            log.add(.error, "Connect failed: \(error.userMessage)")
        }
    }

    private func finishConnect(interface: OBDelevenInterface, details: OBDelevenDeviceInfo) {
        self.interface = interface
        adapterInfo = interface.info
        adapterDetails = details
        batteryVoltage = details.voltage
        connection = .connected
        offlineVehicle = nil
        Haptics.success()
        startVoltagePolling()
    }

    private func handleLinkLost() {
        guard connection == .connected else { return }
        voltageTask?.cancel()
        interface = nil
        connection = .failed("The adapter disconnected.")
        show(.warning, "Adapter disconnected. Reconnect to continue.")
        Haptics.warning()
    }

    func disconnect(silently: Bool = false) {
        voltageTask?.cancel()
        voltageTask = nil
        if let bleLink { ble.disconnect(bleLink) }
        (link as? LoopbackLink)?.close()
        bleLink = nil
        link = nil
        interface = nil
        adapterInfo = nil
        adapterDetails = nil
        batteryVoltage = nil
        demoProfile = nil
        if !silently {
            connection = .disconnected
        }
    }

    /// Clears the current vehicle (e.g. when plugging into another car).
    func forgetVehicle() {
        vehicle = nil
        units = []
    }

    private func startVoltagePolling() {
        voltageTask?.cancel()
        voltageTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 15_000_000_000)
                guard let self, !Task.isCancelled else { return }
                if self.isScanning { continue }
                if let v = await self.interface?.batteryVoltage() {
                    self.batteryVoltage = v
                }
            }
        }
    }

    // MARK: Scanning

    func scanVehicle() async {
        guard let scanner, !isScanning else { return }
        isScanning = true
        scanProgress = ScanProgress(phase: "Starting", completed: 0, total: 1)
        let result = await scanner.fullScan(readCoding: true) { [weak self] progress in
            Task { @MainActor in self?.scanProgress = progress }
        }
        vehicle = result
        units = result.units
        if let v = result.batteryVoltage { batteryVoltage = v }
        isScanning = false
        scanProgress = nil
        garage.save(result, title: vehicleTitle)
        if result.units.isEmpty {
            show(.warning, "No control units answered. Switch the ignition on and check the adapter is fully plugged in.")
            Haptics.warning()
        } else {
            Haptics.success()
        }
    }

    /// Adds a control unit by address that the scan did not find (manual access).
    func addManualUnit(_ address: ECUAddress, name: String?) -> ControlUnitInfo {
        let descriptor: ControlUnitDescriptor
        switch address.proto {
        case .uds:
            var d = ControlUnitCatalog.descriptorOrGeneric(requestID: address.requestID)
            if let name, !name.isEmpty { d.name = name }
            descriptor = d
        case .kwp2000:
            descriptor = ControlUnitCatalog.descriptor(address: address.logicalAddress)
                ?? ControlUnitDescriptor(address: address.logicalAddress, name: name ?? "Control Unit \(address.logicalAddress.hex(2))",
                                         requestID: nil, responseID: nil, logicalLink: nil, symbol: "cpu", category: .other)
        }
        let unit = ControlUnitInfo(descriptor: descriptor, address: address)
        if let existing = units.first(where: { $0.id == unit.id }) { return existing }
        units.append(unit)
        units.sort { ($0.descriptor.address ?? 0xFF) < ($1.descriptor.address ?? 0xFF) }
        return unit
    }

    @discardableResult
    func reload(_ unitID: String, full: Bool = true) async -> ControlUnitInfo? {
        guard let scanner, let unit = units.first(where: { $0.id == unitID }) else { return nil }
        let updated = await scanner.read(unit, fullIdentification: full)
        replace(updated)
        return updated
    }

    func replace(_ unit: ControlUnitInfo) {
        if let i = units.firstIndex(where: { $0.id == unit.id }) {
            units[i] = unit
        } else {
            units.append(unit)
        }
        if var v = vehicle {
            v.units = units
            vehicle = v
        }
    }

    // MARK: Faults

    func clearFaults(_ unitID: String) async {
        guard let scanner, var unit = units.first(where: { $0.id == unitID }) else { return }
        do {
            let remaining = try await scanner.clearFaults(unit)
            let cleared = unit.faults.count - remaining.count
            unit.faults = remaining
            unit.status = remaining.isEmpty ? .ok : .faults
            replace(unit)
            record(.clearFaults, unit: unit, before: nil, after: nil, detail: "\(max(0, cleared)) cleared, \(remaining.count) still present", status: .success)
            if remaining.isEmpty {
                show(.success, "Fault memory of \(unit.descriptor.name) cleared.")
            } else {
                show(.warning, "\(remaining.count) fault(s) came back right away. Their cause is still present.")
            }
            Haptics.success()
        } catch {
            show(.error, "Could not clear faults: \(error.userMessage)")
            Haptics.error()
        }
    }

    func clearAllFaults() async {
        let ids = units.filter { !$0.faults.isEmpty }.map(\.id)
        for id in ids { await clearFaults(id) }
        if !ids.isEmpty { show(.success, "Fault memory cleared in \(ids.count) control unit(s).") }
    }

    // MARK: Coding

    /// Reads the current coding fresh from the control unit (used as the backup before writing).
    func readCurrentCoding(_ unit: ControlUnitInfo) async throws -> LongCoding {
        guard let interface else { throw DiagnosticError.notConnected }
        switch unit.address.proto {
        case .uds:
            return LongCoding(try await UDSClient(interface: interface, address: unit.address).readCoding())
        case .kwp2000:
            let kwp = KWP2000Client(interface: interface, address: unit.address)
            try? await kwp.startSession()
            return LongCoding(try await kwp.readECUIdentification(0x9A))
        }
    }

    /// Backup → write → verify. The backup is in History before the first byte is sent.
    @discardableResult
    func applyCoding(_ coding: LongCoding, to unitID: String, kind: HistoryEntry.Kind, loginCode: UInt32? = nil, detail: String? = nil) async throws -> LongCoding {
        guard let scanner, var unit = units.first(where: { $0.id == unitID }) else { throw DiagnosticError.notConnected }
        let before = try await readCurrentCoding(unit)
        if before == coding {
            return coding
        }
        var entry = makeEntry(kind, unit: unit, before: before.hex, after: coding.hex, detail: detail)
        history.add(entry)
        log.add(.info, "Writing coding to \(unit.descriptor.name): \(before.hex) → \(coding.hex)")
        do {
            let written = try await scanner.writeCoding(coding, to: unit, loginCode: loginCode, allowExperimentalKWP: allowKWPCoding)
            entry.status = .success
            history.update(entry)
            unit.coding = written
            replace(unit)
            Haptics.success()
            return written
        } catch {
            entry.status = .failed(error.userMessage)
            history.update(entry)
            if let codingError = error as? CodingWriteError, case .verifyMismatch(let readBack) = codingError {
                unit.coding = readBack
                replace(unit)
            }
            Haptics.error()
            throw error
        }
    }

    /// Writes the "before" value of a history entry back.
    func revert(_ entry: HistoryEntry) async throws {
        guard let before = entry.beforeCoding else { throw DiagnosticError.unsupported("This entry has no previous value.") }
        if let vin = entry.vin, let current = vehicle?.vin, vin != current {
            throw DiagnosticError.unsupported("This change was made on another vehicle (\(vin)).")
        }
        guard units.contains(where: { $0.id == entry.unitKey }) else {
            throw DiagnosticError.unsupported("Scan the vehicle first so \(entry.unitName) is available.")
        }
        if let did = entry.did {
            try await writeDID(did, value: before.bytes, unitID: entry.unitKey, kind: .revert)
        } else {
            try await applyCoding(before, to: entry.unitKey, kind: .revert, detail: "Revert of change from \(entry.date.formatted(date: .abbreviated, time: .shortened))")
        }
    }

    // MARK: Data identifiers

    func readDID(_ did: UInt16, unitID: String) async throws -> [UInt8] {
        guard let interface, let unit = units.first(where: { $0.id == unitID }) else { throw DiagnosticError.notConnected }
        return try await UDSClient(interface: interface, address: unit.address).readDID(did)
    }

    func writeDID(_ did: UInt16, value: [UInt8], unitID: String, kind: HistoryEntry.Kind = .adaptation, loginCode: UInt32? = nil) async throws {
        guard let interface, let unit = units.first(where: { $0.id == unitID }) else { throw DiagnosticError.notConnected }
        let uds = UDSClient(interface: interface, address: unit.address)
        let before = try? await uds.readDID(did)
        var entry = makeEntry(kind, unit: unit, before: before?.hexCompact, after: value.hexCompact, detail: "DID \(did.hex(4))")
        entry.did = did
        history.add(entry)
        do {
            _ = try await uds.startSession(.extended)
            if let loginCode { try await uds.securityAccess(code: loginCode) }
            try await uds.writeDID(did, value)
            let readBack = try? await uds.readDID(did)
            _ = try? await uds.startSession(.defaultSession)
            if let readBack, readBack != value {
                throw DiagnosticError.invalidResponse("Written, but the unit now reports \(readBack.hexString)")
            }
            entry.status = .success
            history.update(entry)
            Haptics.success()
        } catch {
            entry.status = .failed(error.userMessage)
            history.update(entry)
            Haptics.error()
            throw error
        }
    }

    // MARK: Reports

    /// Plain-text report of the last scan: identification, coding and faults of every unit.
    func scanReport() -> String {
        let scan = vehicle ?? offlineVehicle?.scan
        let list = isConnected ? units : (offlineVehicle?.scan.units ?? [])
        var lines: [String] = ["Bitwerk scan report", String(repeating: "=", count: 19)]
        lines.append("Vehicle: \(isConnected ? vehicleTitle : (offlineVehicle?.title ?? vehicleTitle))")
        if let vin = scan?.vin { lines.append("VIN: \(vin)") }
        if let km = scan?.mileageKm { lines.append("Mileage: \(km) km") }
        if let volts = scan?.batteryVoltage { lines.append(String(format: "Battery: %.1f V", volts)) }
        if let date = scan?.date { lines.append("Scanned: \(date.formatted(date: .abbreviated, time: .shortened))") }
        lines.append("Control units: \(list.count), fault codes: \(list.reduce(0) { $0 + $1.faults.count })")
        for unit in list {
            lines.append("")
            lines.append("\(unit.shortAddress) \(unit.descriptor.name) [\(unit.address.proto.displayName)]")
            for field in unit.identification?.fields ?? [] {
                lines.append("  \(field.title): \(field.value)")
            }
            if let coding = unit.coding {
                lines.append("  Long coding: \(coding.hex)")
            }
            if unit.status == .unreachable {
                lines.append("  Not responding")
            }
            if unit.faults.isEmpty {
                if unit.status == .ok { lines.append("  No fault codes") }
            } else {
                lines.append("  \(unit.faults.count) fault code(s):")
                for fault in unit.faults {
                    var line = "  - \(fault.code) \(fault.title)"
                    if let symptom = fault.symptom { line += " / \(symptom)" }
                    line += " (\(fault.statusLabels.joined(separator: ", ")))"
                    lines.append(line)
                }
            }
        }
        return lines.joined(separator: "\n")
    }

    // MARK: History helpers

    private func makeEntry(_ kind: HistoryEntry.Kind, unit: ControlUnitInfo, before: String?, after: String?, detail: String?) -> HistoryEntry {
        HistoryEntry(kind: kind, vin: vehicle?.vin, vehicleTitle: vehicleTitle, unitKey: unit.id, unitAddress: unit.shortAddress,
                     unitName: unit.descriptor.name, protocolName: unit.address.proto.displayName, before: before, after: after,
                     detail: detail)
    }

    private func record(_ kind: HistoryEntry.Kind, unit: ControlUnitInfo, before: String?, after: String?, detail: String?, status: HistoryEntry.Status) {
        var entry = makeEntry(kind, unit: unit, before: before, after: after, detail: detail)
        entry.status = status
        history.add(entry)
    }
}
