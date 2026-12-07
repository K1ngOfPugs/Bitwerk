import Foundation

/// UDS (ISO 14229) client for one control unit.
public final class UDSClient: @unchecked Sendable {
    public let interface: DiagnosticInterface
    public let address: ECUAddress
    public var defaultTimeout: TimeInterval = 5

    public enum Session: UInt8, Sendable {
        case defaultSession = 0x01
        case programming = 0x02
        case extended = 0x03
        case endOfLine = 0x40
    }

    public init(interface: DiagnosticInterface, address: ECUAddress) {
        self.interface = interface
        self.address = address
    }

    /// Sends a request and returns the positive response. Retries `busyRepeatRequest`.
    @discardableResult
    public func request(_ req: [UInt8], timeout: TimeInterval? = nil) async throws -> [UInt8] {
        guard let service = req.first else { throw DiagnosticError.invalidResponse("empty request") }
        try await interface.select(address)
        var busyRetries = 0
        while true {
            let resp = try await interface.transceive(req, timeout: timeout ?? defaultTimeout)
            if resp.first == 0x7F {
                let code = NegativeResponseCode(resp.count > 2 ? resp[2] : 0x10)
                if code == .busyRepeatRequest && busyRetries < 3 {
                    busyRetries += 1
                    try await Delay.sleep(seconds: 0.25)
                    continue
                }
                throw DiagnosticError.negativeResponse(service: service, code: code)
            }
            guard resp.first == service &+ 0x40 else {
                throw DiagnosticError.invalidResponse(resp.hexString)
            }
            return resp
        }
    }

    // MARK: Session

    @discardableResult
    public func startSession(_ session: Session) async throws -> [UInt8] {
        try await request([0x10, session.rawValue])
    }

    public func testerPresent() async throws {
        try await request([0x3E, 0x00], timeout: 2)
    }

    public func ecuReset(hard: Bool = true) async throws {
        try await request([0x11, hard ? 0x01 : 0x03])
    }

    // MARK: Data identifiers

    public func readDID(_ did: UInt16, timeout: TimeInterval? = nil) async throws -> [UInt8] {
        let hi = UInt8(did >> 8), lo = UInt8(did & 0xFF)
        let resp = try await request([0x22, hi, lo], timeout: timeout)
        guard resp.count >= 3, resp[1] == hi, resp[2] == lo else {
            throw DiagnosticError.invalidResponse(resp.hexString)
        }
        return Array(resp.dropFirst(3))
    }

    public func writeDID(_ did: UInt16, _ data: [UInt8], timeout: TimeInterval? = nil) async throws {
        let hi = UInt8(did >> 8), lo = UInt8(did & 0xFF)
        let resp = try await request([0x2E, hi, lo] + data, timeout: timeout ?? 10)
        guard resp.count >= 3, resp[1] == hi, resp[2] == lo else {
            throw DiagnosticError.invalidResponse(resp.hexString)
        }
    }

    // MARK: Fault memory

    public struct DTCReport: Sendable {
        public var availabilityMask: UInt8
        public var dtcs: [UDSDTC]
    }

    /// `19 02 <mask>`. The default mask asks for every DTC that failed (active, pending,
    /// confirmed, since clear) but not "test not completed" entries.
    public func readDTCs(statusMask: UInt8 = 0xAF) async throws -> DTCReport {
        let resp = try await request([0x19, 0x02, statusMask], timeout: 8)
        guard resp.count >= 3 else { throw DiagnosticError.invalidResponse(resp.hexString) }
        var dtcs: [UDSDTC] = []
        var index = 3
        while index + 4 <= resp.count {
            let code = UInt32(resp[index]) << 16 | UInt32(resp[index + 1]) << 8 | UInt32(resp[index + 2])
            let status = UDSDTCStatus(rawValue: resp[index + 3])
            if code != 0 { dtcs.append(UDSDTC(code: code, status: status)) }
            index += 4
        }
        return DTCReport(availabilityMask: resp[2], dtcs: dtcs)
    }

    /// `14 FF FF FF` clears all groups.
    public func clearDTCs(group: UInt32 = 0xFFFFFF) async throws {
        try await request([0x14, UInt8((group >> 16) & 0xFF), UInt8((group >> 8) & 0xFF), UInt8(group & 0xFF)], timeout: 15)
    }

    /// `19 06 <dtc> FF` extended data (occurrence counter, mileage, date on VW units).
    public func readExtendedData(dtc: UInt32, record: UInt8 = 0xFF) async throws -> [UInt8] {
        let resp = try await request([0x19, 0x06, UInt8((dtc >> 16) & 0xFF), UInt8((dtc >> 8) & 0xFF), UInt8(dtc & 0xFF), record])
        // 59 06 DTC(3) status records...
        guard resp.count >= 6 else { return [] }
        return Array(resp.dropFirst(6))
    }

    /// `19 04 <dtc> FF` snapshot (freeze frame) records, raw.
    public func readSnapshot(dtc: UInt32, record: UInt8 = 0xFF) async throws -> [UInt8] {
        let resp = try await request([0x19, 0x04, UInt8((dtc >> 16) & 0xFF), UInt8((dtc >> 8) & 0xFF), UInt8(dtc & 0xFF), record])
        guard resp.count >= 6 else { return [] }
        return Array(resp.dropFirst(6))
    }

    // MARK: Security

    public func requestSeed(level: UInt8) async throws -> [UInt8] {
        let resp = try await request([0x27, level])
        guard resp.count >= 2, resp[1] == level else { throw DiagnosticError.invalidResponse(resp.hexString) }
        return Array(resp.dropFirst(2))
    }

    public func sendKey(level: UInt8, key: [UInt8]) async throws {
        try await request([0x27, level] + key)
    }

    /// VW "login" style security access: `27 03` seed, key = seed + code, `27 04`.
    /// `level` is the seed request level (odd).
    public func securityAccess(code: UInt32, level: UInt8 = 0x03) async throws {
        let seed = try await requestSeed(level: level)
        if seed.allSatisfy({ $0 == 0 }) { return } // already unlocked
        let key = SecurityAccess.loginKey(seed: seed, code: code)
        try await sendKey(level: level &+ 1, key: key)
    }

    // MARK: Routines & IO

    public enum RoutineControl: UInt8, Sendable {
        case start = 0x01
        case stop = 0x02
        case results = 0x03
    }

    public func routine(_ control: RoutineControl, id: UInt16, parameters: [UInt8] = [], timeout: TimeInterval? = nil) async throws -> [UInt8] {
        let resp = try await request([0x31, control.rawValue, UInt8(id >> 8), UInt8(id & 0xFF)] + parameters, timeout: timeout ?? 10)
        return Array(resp.dropFirst(4))
    }

    public func ioControl(did: UInt16, parameter: UInt8, state: [UInt8] = []) async throws -> [UInt8] {
        let resp = try await request([0x2F, UInt8(did >> 8), UInt8(did & 0xFF), parameter] + state)
        return Array(resp.dropFirst(3))
    }
}

public enum SecurityAccess {
    /// Key for the VAG login / security access code scheme: `key = seed + code` (32 bit).
    public static func loginKey(seed: [UInt8], code: UInt32) -> [UInt8] {
        var value: UInt64 = 0
        for byte in seed { value = (value << 8) | UInt64(byte) }
        let width = max(1, min(seed.count, 8))
        let mask: UInt64 = width >= 8 ? .max : (UInt64(1) << UInt64(width * 8)) - 1
        let key = (value &+ UInt64(code)) & mask
        return (0..<width).map { UInt8(truncatingIfNeeded: key >> UInt64((width - 1 - $0) * 8)) }
    }

    /// Widely published general purpose VAG security access codes. Module specific codes vary;
    /// every wrong code counts as a failed attempt.
    public static let commonCodes: [(code: String, use: String)] = [
        ("20103", "General security access code used by many control units"),
        ("31347", "General security access code used by many control units"),
    ]
}

/// UDS DTC status byte (ISO 14229-1 D.2).
public struct UDSDTCStatus: OptionSet, Hashable, Codable, Sendable {
    public let rawValue: UInt8
    public init(rawValue: UInt8) { self.rawValue = rawValue }

    public static let testFailed = UDSDTCStatus(rawValue: 0x01)
    public static let testFailedThisOperationCycle = UDSDTCStatus(rawValue: 0x02)
    public static let pending = UDSDTCStatus(rawValue: 0x04)
    public static let confirmed = UDSDTCStatus(rawValue: 0x08)
    public static let testNotCompletedSinceLastClear = UDSDTCStatus(rawValue: 0x10)
    public static let testFailedSinceLastClear = UDSDTCStatus(rawValue: 0x20)
    public static let testNotCompletedThisOperationCycle = UDSDTCStatus(rawValue: 0x40)
    public static let warningIndicatorRequested = UDSDTCStatus(rawValue: 0x80)

    public var labels: [String] {
        var out: [String] = []
        if contains(.testFailed) { out.append("active") }
        if contains(.confirmed) { out.append("confirmed") }
        if contains(.pending) { out.append("pending") }
        if contains(.testFailedThisOperationCycle) { out.append("failed this cycle") }
        if contains(.testFailedSinceLastClear) && !contains(.testFailed) { out.append("intermittent") }
        if contains(.warningIndicatorRequested) { out.append("warning lamp on") }
        return out
    }
}

public struct UDSDTC: Hashable, Sendable {
    public var code: UInt32
    public var status: UDSDTCStatus
    public init(code: UInt32, status: UDSDTCStatus) {
        self.code = code
        self.status = status
    }
}
