import Foundation

/// Everything known about one control unit after a scan.
public struct ControlUnitInfo: Identifiable, Hashable, Codable, Sendable {
    public enum Status: String, Codable, Sendable {
        case notScanned, ok, faults, unreachable, error
    }

    public var descriptor: ControlUnitDescriptor
    public var address: ECUAddress
    public var identification: ControlUnitIdentification?
    public var faults: [FaultCode]
    public var coding: LongCoding?
    /// KWP2000: raw coding block from `1A 9B` (short coding / workshop code), if any.
    public var codingBlock: [UInt8]?
    public var status: Status
    public var errorText: String?
    public var lastScan: Date?

    public var id: String { address.key }

    public init(descriptor: ControlUnitDescriptor, address: ECUAddress, identification: ControlUnitIdentification? = nil,
                faults: [FaultCode] = [], coding: LongCoding? = nil, codingBlock: [UInt8]? = nil,
                status: Status = .notScanned, errorText: String? = nil, lastScan: Date? = nil) {
        self.descriptor = descriptor
        self.address = address
        self.identification = identification
        self.faults = faults
        self.coding = coding
        self.codingBlock = codingBlock
        self.status = status
        self.errorText = errorText
        self.lastScan = lastScan
    }

    /// "09" or "70E"
    public var shortAddress: String {
        if let a = descriptor.address { return a.hex(2) }
        return address.requestID.hex(3)
    }

    public var title: String { descriptor.name }
}

/// Result of a whole vehicle scan.
public struct VehicleScanResult: Hashable, Codable, Sendable {
    public var vin: String?
    public var platform: VehiclePlatform
    public var units: [ControlUnitInfo]
    public var mileageKm: Int?
    public var batteryVoltage: Double?
    public var date: Date

    public var faultCount: Int { units.reduce(0) { $0 + $1.faults.count } }

    public init(vin: String?, platform: VehiclePlatform, units: [ControlUnitInfo], mileageKm: Int? = nil, batteryVoltage: Double? = nil, date: Date = Date()) {
        self.vin = vin
        self.platform = platform
        self.units = units
        self.mileageKm = mileageKm
        self.batteryVoltage = batteryVoltage
        self.date = date
    }
}

public struct ScanProgress: Sendable {
    public var phase: String
    public var completed: Int
    public var total: Int
    public var fraction: Double { total == 0 ? 0 : Double(completed) / Double(total) }

    public init(phase: String, completed: Int, total: Int) {
        self.phase = phase
        self.completed = completed
        self.total = total
    }
}

/// Finds and reads the control units of a car.
public final class VehicleScanner: @unchecked Sendable {
    public let interface: DiagnosticInterface
    public var log: DiagnosticLog? { interface.log }

    public init(interface: DiagnosticInterface) {
        self.interface = interface
    }

    // MARK: Detection

    /// True if a UDS unit answers at the given address (any answer, even negative, counts).
    public func udsPresent(_ address: ECUAddress, timeout: TimeInterval = 2.0) async -> Bool {
        do {
            try await interface.select(address)
            let resp = try await interface.transceive([0x22, 0xF1, 0x87], timeout: timeout)
            return !resp.isEmpty
        } catch let error as DiagnosticError {
            if case .negativeResponse = error { return true }
            return false
        } catch {
            return false
        }
    }

    /// True if a KWP2000 unit accepts a TP2.0 channel and answers.
    public func tp20Present(_ logical: UInt8) async -> Bool {
        guard interface.info.supportsTP20 else { return false }
        do {
            let kwp = KWP2000Client(interface: interface, address: .tp20(logical))
            kwp.defaultTimeout = 2.5
            _ = try await kwp.request([0x1A, 0x9B])
            return true
        } catch let error as DiagnosticError {
            if case .negativeResponse = error { return true }
            return false
        } catch {
            return false
        }
    }

    public func detectPlatform() async -> VehiclePlatform {
        if await udsPresent(.uds(0x710, 0x77A, address: 0x19)) { return .mqb }
        if await udsPresent(.uds(0x7E0, 0x7E8, address: 0x01)) {
            // Late PQ cars have UDS engines but a TP2.0 gateway.
            if await tp20Present(0x1F) { return .pq }
            return .mqb
        }
        if await tp20Present(0x1F) { return .pq }
        if await tp20Present(0x01) { return .pq }
        return .unknown
    }

    /// VIN from the gateway / engine (UDS), else OBD-II mode 09.
    public func readVIN() async -> String? {
        for address in [ECUAddress.uds(0x710, 0x77A, address: 0x19), .uds(0x7E0, 0x7E8, address: 0x01)] {
            let uds = UDSClient(interface: interface, address: address)
            if let data = try? await uds.readDID(VWDID.vin, timeout: 2.5) {
                let vin = data.asciiString
                if VINDecoder.isPlausible(vin) { return vin }
            }
        }
        if let vin = try? await OBD2Client(interface: interface).readVIN(), VINDecoder.isPlausible(vin) {
            return vin
        }
        return nil
    }

    // MARK: Discovery

    /// Request ids listed in the gateway installation list (DID 2A26, fallback 04A3).
    public func gatewayInstallationList() async -> [UInt32]? {
        let gateway = UDSClient(interface: interface, address: .uds(0x710, 0x77A, address: 0x19))
        for did in [VWAddressing.installationListDID, UInt16(0x04A3)] {
            if let bitmap = try? await gateway.readDID(did, timeout: 3), !bitmap.isEmpty {
                let ids = VWAddressing.decodeInstallationList(bitmap)
                if !ids.isEmpty { return ids }
            }
        }
        return nil
    }

    /// Ids that the installation list contains but that must not be addressed with the 11-bit rule:
    /// 0x700 (functional broadcast) and 0x776/0x777 (their +0x6A lands on engine/gearbox request ids).
    static let unaddressableListIDs: Set<UInt32> = [0x700, 0x776, 0x777]

    /// UDS control units of the car: gateway list (+ engine, gearbox, gateway), or a probe of the
    /// known units when the gateway has no list.
    public func discoverUDS(probeIfNoList: Bool = true, progress: ((ScanProgress) -> Void)? = nil) async -> [ControlUnitInfo] {
        progress?(ScanProgress(phase: "Reading gateway installation list", completed: 0, total: 1))
        var requestIDs: [UInt32] = []
        var probe = false
        if let listed = await gatewayInstallationList() {
            log?.add(.info, "Gateway lists \(listed.count) control units")
            requestIDs = [0x7E0, 0x7E1, 0x710] + listed.filter { !Self.unaddressableListIDs.contains($0) }
        } else {
            log?.add(.warning, "No installation list; probing known control units")
            probe = probeIfNoList
            requestIDs = ControlUnitCatalog.all.compactMap(\.requestID)
        }
        var seen = Set<UInt32>()
        requestIDs = requestIDs.filter { seen.insert($0).inserted }

        var units: [ControlUnitInfo] = []
        for (index, request) in requestIDs.enumerated() {
            let descriptor = ControlUnitCatalog.descriptorOrGeneric(requestID: request)
            guard let response = descriptor.responseID ?? VWAddressing.responseID(forRequest: request) else { continue }
            let address = ECUAddress.uds(request, response, address: descriptor.address ?? 0)
            if probe {
                progress?(ScanProgress(phase: "Looking for \(descriptor.name)", completed: index, total: requestIDs.count))
                guard await udsPresent(address, timeout: 1.2) else { continue }
            }
            units.append(ControlUnitInfo(descriptor: descriptor, address: address))
        }
        return units.sorted { ($0.descriptor.address ?? 0xFF, $0.address.requestID) < ($1.descriptor.address ?? 0xFF, $1.address.requestID) }
    }

    /// TP2.0 control units, found by opening a channel to each known address.
    public func discoverTP20(addresses: [UInt8] = ControlUnitCatalog.tp20ScanAddresses, progress: ((ScanProgress) -> Void)? = nil) async -> [ControlUnitInfo] {
        var units: [ControlUnitInfo] = []
        for (index, address) in addresses.enumerated() {
            let descriptor = ControlUnitCatalog.descriptor(address: address)
                ?? ControlUnitDescriptor(address: address, name: "Control Unit \(address.hex(2))", requestID: nil, responseID: nil, logicalLink: nil, symbol: "cpu", category: .other)
            progress?(ScanProgress(phase: "Looking for \(descriptor.name)", completed: index, total: addresses.count))
            let logical = address == 0x19 ? 0x1F : address
            if await tp20Present(logical) {
                units.append(ControlUnitInfo(descriptor: descriptor, address: .tp20(logical)))
            }
        }
        await interface.deselect()
        return units
    }

    // MARK: Reading

    /// Reads identification, fault memory and coding of one unit.
    public func read(_ unit: ControlUnitInfo, faults readFaults: Bool = true, coding readCoding: Bool = true, fullIdentification: Bool = false) async -> ControlUnitInfo {
        var info = unit
        info.lastScan = Date()
        info.status = .notScanned
        info.errorText = nil
        switch unit.address.proto {
        case .uds:
            let uds = UDSClient(interface: interface, address: unit.address)
            let ident = await uds.readIdentification(fast: !fullIdentification)
            if ident.fields.isEmpty {
                // Nothing answered: check reachability once more.
                if !(await udsPresent(unit.address)) {
                    info.status = .unreachable
                    info.errorText = "Control unit does not answer"
                    return info
                }
            }
            info.identification = ident
            if readFaults {
                do {
                    let report = try await uds.readDTCs()
                    var faults: [FaultCode] = []
                    for dtc in report.dtcs {
                        var fault = FaultCode.fromUDS(dtc)
                        if let ext = try? await uds.readExtendedData(dtc: dtc.code), !ext.isEmpty {
                            fault.environment = FaultEnvironment.parseVW(ext)
                        }
                        faults.append(fault)
                    }
                    info.faults = faults
                } catch {
                    info.errorText = "Fault memory: \(error.userMessage)"
                }
            }
            if readCoding {
                if let coding = try? await uds.readCoding(), !coding.isEmpty {
                    info.coding = LongCoding(coding)
                }
            }
        case .kwp2000:
            let kwp = KWP2000Client(interface: interface, address: unit.address)
            do {
                try? await kwp.startSession()
                let ident = try await kwp.readIdentification()
                var fields: [ControlUnitIdentification.Field] = []
                if !ident.partNumber.isEmpty {
                    fields.append(.init(title: "Part number", value: ControlUnitIdentification.formatPartNumber(ident.partNumber)))
                }
                if !ident.component.isEmpty { fields.append(.init(title: "Component", value: ident.component)) }
                if !ident.softwareVersion.isEmpty { fields.append(.init(title: "Software version", value: ident.softwareVersion)) }
                if let short = ident.shortCoding { fields.append(.init(title: "Coding", value: short)) }
                if !ident.workshopBytes.isEmpty { fields.append(.init(title: "Workshop data", value: ident.workshopBytes.hexString)) }
                var identification = ControlUnitIdentification(fields: fields)
                identification.partNumber = ident.partNumber
                identification.softwareVersion = ident.softwareVersion
                identification.systemName = ident.component
                info.identification = identification
                info.codingBlock = ident.codingBlock
                if readCoding, let long = try? await kwp.readECUIdentification(0x9A), !long.isEmpty {
                    info.coding = LongCoding(long)
                }
                if readFaults {
                    do {
                        info.faults = try await kwp.readDTCs().map { FaultCode.fromKWP($0) }
                    } catch {
                        info.errorText = "Fault memory: \(error.userMessage)"
                    }
                }
            } catch {
                info.status = (error as? DiagnosticError)?.meansUnreachable == true ? .unreachable : .error
                info.errorText = error.userMessage
                return info
            }
        }
        if info.status != .error && info.status != .unreachable {
            info.status = info.faults.isEmpty ? .ok : .faults
        }
        return info
    }

    /// Discovers and reads every control unit.
    public func fullScan(readCoding: Bool = true, progress: ((ScanProgress) -> Void)? = nil) async -> VehicleScanResult {
        progress?(ScanProgress(phase: "Detecting vehicle", completed: 0, total: 1))
        let voltage = await interface.batteryVoltage()
        let platform = await detectPlatform()
        let vin = await readVIN()
        var units: [ControlUnitInfo] = []
        switch platform {
        case .mqb, .unknown:
            units = await discoverUDS(progress: progress)
        case .pq:
            units = await discoverTP20(progress: progress)
            // Late PQ cars: UDS engine / gearbox next to TP2.0 units.
            for (req, resp, addr) in [(UInt32(0x7E0), UInt32(0x7E8), UInt8(0x01)), (0x7E1, 0x7E9, 0x02)]
            where !units.contains(where: { $0.descriptor.address == addr }) {
                let address = ECUAddress.uds(req, resp, address: addr)
                if await udsPresent(address, timeout: 1.5) {
                    units.append(ControlUnitInfo(descriptor: ControlUnitCatalog.descriptorOrGeneric(requestID: req), address: address))
                }
            }
        }
        var scanned: [ControlUnitInfo] = []
        for (index, unit) in units.enumerated() {
            progress?(ScanProgress(phase: "Reading \(unit.descriptor.name)", completed: index, total: units.count))
            scanned.append(await read(unit, coding: readCoding))
        }
        await interface.deselect()
        var mileage: Int?
        if platform != .pq {
            for address in [ECUAddress.uds(0x714, 0x77E, address: 0x17), .uds(0x710, 0x77A, address: 0x19)] {
                if let stamp = try? await UDSClient(interface: interface, address: address).readUnitStamp(), stamp.mileageKm > 0 {
                    mileage = stamp.mileageKm
                    break
                }
            }
        }
        progress?(ScanProgress(phase: "Done", completed: units.count, total: units.count))
        return VehicleScanResult(vin: vin, platform: platform, units: scanned, mileageKm: mileage, batteryVoltage: voltage)
    }

    // MARK: Fault memory

    /// Clears the fault memory of one unit and returns the faults still present afterwards.
    public func clearFaults(_ unit: ControlUnitInfo) async throws -> [FaultCode] {
        switch unit.address.proto {
        case .uds:
            let uds = UDSClient(interface: interface, address: unit.address)
            try await uds.clearDTCs()
            try? await Delay.sleep(seconds: 0.3)
            return try await uds.readDTCs().dtcs.map { FaultCode.fromUDS($0) }
        case .kwp2000:
            let kwp = KWP2000Client(interface: interface, address: unit.address)
            try? await kwp.startSession()
            try await kwp.clearDTCs()
            try? await Delay.sleep(seconds: 0.3)
            return try await kwp.readDTCs().map { FaultCode.fromKWP($0) }
        }
    }

    // MARK: Coding

    /// Writes a long coding and verifies it by reading it back. Throws `CodingWriteError.verifyMismatch`
    /// if the control unit stores something else.
    public func writeCoding(_ coding: LongCoding, to unit: ControlUnitInfo, loginCode: UInt32? = nil, allowExperimentalKWP: Bool = false) async throws -> LongCoding {
        switch unit.address.proto {
        case .uds:
            let uds = UDSClient(interface: interface, address: unit.address)
            if let current = try? await uds.readCoding(), current.count != coding.count {
                throw CodingWriteError.lengthMismatch(expected: current.count, got: coding.count)
            }
            let readBack = LongCoding(try await uds.writeCoding(coding.bytes, loginCode: loginCode))
            guard readBack == coding else { throw CodingWriteError.verifyMismatch(readBack: readBack) }
            _ = try? await uds.startSession(.defaultSession)
            return readBack
        case .kwp2000:
            guard allowExperimentalKWP else { throw CodingWriteError.kwpNotEnabled }
            let kwp = KWP2000Client(interface: interface, address: unit.address)
            try? await kwp.startSession()
            if let loginCode { try await kwp.securityAccess(code: loginCode) }
            let current = try await kwp.readECUIdentification(0x9A)
            guard current.count == coding.count else {
                throw CodingWriteError.lengthMismatch(expected: current.count, got: coding.count)
            }
            try await kwp.request([0x3B, 0x9A] + coding.bytes, timeout: 10)
            try? await Delay.sleep(seconds: 0.3)
            let readBack = LongCoding(try await kwp.readECUIdentification(0x9A))
            guard readBack == coding else { throw CodingWriteError.verifyMismatch(readBack: readBack) }
            return readBack
        }
    }
}

public enum CodingWriteError: Error, LocalizedError, Equatable {
    case lengthMismatch(expected: Int, got: Int)
    case verifyMismatch(readBack: LongCoding)
    case kwpNotEnabled

    public var errorDescription: String? {
        switch self {
        case .lengthMismatch(let e, let g):
            return "The new coding has \(g) bytes but the control unit uses \(e). Nothing was written."
        case .verifyMismatch(let r):
            return "The control unit accepted the request but now reports \(r.hex). It may have rejected some bits; your previous coding is saved in History."
        case .kwpNotEnabled:
            return "Coding TP2.0 (KWP2000) control units is experimental. Enable it in Settings → Advanced first."
        }
    }
}
