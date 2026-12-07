import Foundation

/// `DiagnosticInterface` on top of an OBDeleven adapter.
///
/// UDS:  `20 02`, `22 00 <rx>`, `22 01 <tx>`, then `21 <len> <uds>`.
/// TP2.0: `20 03`, `22 00 <logical address>` (the adapter opens the channel), then
///        `21 <len> <len BE16> <kwp>`; replies carry the same 2 byte length prefix.
public final class OBDelevenInterface: DiagnosticInterface, @unchecked Sendable {
    public let adapter: OBDelevenAdapter
    public private(set) var info: AdapterInfo
    public var log: DiagnosticLog? { adapter.log }
    public private(set) var deviceInfo = OBDelevenDeviceInfo()

    private var currentProtocol: OBDelevenBusProtocol?
    private var selected: ECUAddress?
    private let stateLock = NSLock()

    public init(adapter: OBDelevenAdapter, name: String = "OBDeleven") {
        self.adapter = adapter
        self.info = AdapterInfo(kind: .obdeleven, name: name)
    }

    /// Reads adapter generation, firmware, serial and voltage. Throws if the adapter does not
    /// answer at all (wrong device or link problem).
    @discardableResult
    public func identify() async throws -> OBDelevenDeviceInfo {
        let generation = try await adapter.readGeneration()
        var details = await adapter.readDeviceInfo()
        details.generation = generation
        deviceInfo = details
        var map: [String: String] = ["Generation": "\(generation)"]
        if let fw = details.firmwareVersion { map["Firmware"] = fw }
        if let sn = details.serialNumber { map["Serial"] = sn }
        if let v = details.voltage { map["Voltage"] = String(format: "%.2f V", v) }
        info = AdapterInfo(kind: .obdeleven, name: details.generationName, details: map)
        return details
    }

    private var currentSelection: ECUAddress? {
        stateLock.lock(); defer { stateLock.unlock() }
        return selected
    }

    private func setState(proto: OBDelevenBusProtocol?, selected sel: ECUAddress?) {
        stateLock.lock()
        currentProtocol = proto
        selected = sel
        stateLock.unlock()
    }

    private var activeProtocol: OBDelevenBusProtocol? {
        stateLock.lock(); defer { stateLock.unlock() }
        return currentProtocol
    }

    public func select(_ address: ECUAddress) async throws {
        if let current = currentSelection, current == address { return }
        switch address.proto {
        case .uds:
            if activeProtocol == .tp20 {
                try? await adapter.selectProtocol(.none)
                setState(proto: OBDelevenBusProtocol.none, selected: nil)
            }
            if activeProtocol != .isoTP {
                try await adapter.selectProtocol(.isoTP)
                setState(proto: .isoTP, selected: nil)
            }
            _ = try await adapter.ioctl(OBDelevenCommand.setReceiveID(address.responseID, extended: address.extendedIDs))
            _ = try await adapter.ioctl(OBDelevenCommand.setTransmitID(address.requestID, extended: address.extendedIDs))
            setState(proto: .isoTP, selected: address)
        case .kwp2000:
            if let p = activeProtocol, p != OBDelevenBusProtocol.none {
                // Close the previous channel / transport first.
                try? await adapter.selectProtocol(.none)
                setState(proto: OBDelevenBusProtocol.none, selected: nil)
            }
            try await adapter.selectProtocol(.tp20)
            setState(proto: .tp20, selected: nil)
            _ = try await adapter.ioctl(OBDelevenCommand.setLogicalAddress(address.logicalAddress), timeout: 4)
            setState(proto: .tp20, selected: address)
        }
    }

    public func deselect() async {
        if let p = activeProtocol, p != OBDelevenBusProtocol.none {
            try? await adapter.selectProtocol(.none)
        }
        setState(proto: OBDelevenBusProtocol.none, selected: nil)
    }

    /// Forces the next `select` to reconfigure the adapter (after an error).
    public func invalidateSelection() {
        stateLock.lock()
        selected = nil
        currentProtocol = nil
        stateLock.unlock()
    }

    public func transceive(_ request: [UInt8], timeout: TimeInterval?) async throws -> [UInt8] {
        guard let target = currentSelection else { throw DiagnosticError.notConnected }
        guard let service = request.first else { throw DiagnosticError.invalidResponse("empty request") }
        do {
            switch target.proto {
            case .uds:
                return try await adapter.request(request, timeout: timeout) { data in
                    ResponseClassifier.disposition(of: data, service: service)
                }
            case .kwp2000:
                let framed = UInt16(request.count).bigEndianBytes + request
                let raw = try await adapter.request(framed, timeout: timeout) { data in
                    ResponseClassifier.disposition(of: Self.stripTP20Prefix(data), service: service)
                }
                return Self.stripTP20Prefix(raw)
            }
        } catch let error as DiagnosticError {
            switch error {
            case .timeout, .adapter:
                // The adapter or the TP2.0 channel may be in an unknown state: set it up again next time.
                invalidateSelection()
            default:
                break
            }
            throw error
        }
    }

    /// Removes the 2 byte big-endian length that precedes KWP payloads on the TP2.0 path.
    static func stripTP20Prefix(_ data: [UInt8]) -> [UInt8] {
        guard data.count >= 2 else { return data }
        let declared = Int(data[0]) << 8 | Int(data[1])
        if declared == data.count - 2 || data[0] == 0x00 {
            return Array(data.dropFirst(2))
        }
        return data
    }

    public func batteryVoltage() async -> Double? {
        try? await adapter.readVoltage()
    }
}
