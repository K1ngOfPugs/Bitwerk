import Foundation

/// Application layer protocol spoken by a control unit.
public enum DiagnosticProtocol: String, Codable, Hashable, Sendable {
    /// UDS (ISO 14229) over ISO-TP on CAN — MQB/MLB/MEB and most cars from ~2012.
    case uds
    /// KWP2000 over VW TP2.0 on CAN — PQ platforms (~2004–2014).
    case kwp2000

    public var displayName: String {
        switch self {
        case .uds: return "UDS / ISO-TP"
        case .kwp2000: return "KWP2000 / TP2.0"
        }
    }
}

/// How to reach one control unit.
public struct ECUAddress: Hashable, Codable, Sendable, CustomStringConvertible {
    public var proto: DiagnosticProtocol
    /// UDS: CAN request id (tester → ECU).
    public var requestID: UInt32
    /// UDS: CAN response id (ECU → tester).
    public var responseID: UInt32
    /// TP2.0: VW logical address. Also the display address where known.
    public var logicalAddress: UInt8
    public var extendedIDs: Bool

    public init(proto: DiagnosticProtocol, requestID: UInt32 = 0, responseID: UInt32 = 0, logicalAddress: UInt8 = 0, extendedIDs: Bool = false) {
        self.proto = proto
        self.requestID = requestID
        self.responseID = responseID
        self.logicalAddress = logicalAddress
        self.extendedIDs = extendedIDs
    }

    public static func uds(_ request: UInt32, _ response: UInt32, address: UInt8 = 0) -> ECUAddress {
        ECUAddress(proto: .uds, requestID: request, responseID: response, logicalAddress: address)
    }

    public static func tp20(_ logical: UInt8) -> ECUAddress {
        ECUAddress(proto: .kwp2000, logicalAddress: logical)
    }

    /// Stable key used to identify a control unit across scans.
    public var key: String {
        switch proto {
        case .uds: return "uds-\(requestID.hex(3))"
        case .kwp2000: return "tp20-\(logicalAddress.hex(2))"
        }
    }

    public var description: String {
        switch proto {
        case .uds: return "\(requestID.hex(3))→\(responseID.hex(3))"
        case .kwp2000: return "TP2.0 \(logicalAddress.hex(2))"
        }
    }
}

/// Adapter information shown in the UI.
public struct AdapterInfo: Equatable, Sendable {
    public var kind: Kind
    public var name: String
    public var details: [String: String]

    public enum Kind: String, Sendable {
        case obdeleven, elm327, simulator
    }

    public init(kind: Kind, name: String, details: [String: String] = [:]) {
        self.kind = kind
        self.name = name
        self.details = details
    }

    public var supportsTP20: Bool { kind != .elm327 }
}

/// A connected adapter able to talk to control units.
public protocol DiagnosticInterface: AnyObject {
    var info: AdapterInfo { get }
    var log: DiagnosticLog? { get }
    /// Configures the adapter for the given control unit (no-op if already selected).
    func select(_ address: ECUAddress) async throws
    /// Sends an application layer request (UDS / KWP2000) to the selected control unit and returns
    /// the final response (responsePending already handled, transport prefixes stripped).
    /// Negative responses are returned, not thrown.
    func transceive(_ request: [UInt8], timeout: TimeInterval?) async throws -> [UInt8]
    /// Forgets the selected control unit and closes any open channel.
    func deselect() async
    /// Battery voltage measured by the adapter, if it can.
    func batteryVoltage() async -> Double?
}

public enum ResponseClassifier {
    /// Classifies a raw response for a request with the given service id.
    public static func disposition(of response: [UInt8], service: UInt8) -> OBDelevenAdapter.Disposition {
        guard let first = response.first else { return .ignore }
        if first == 0x7F {
            guard response.count >= 3 else { return .final }
            if response[1] != service { return .ignore }
            return response[2] == 0x78 ? .pending : .final
        }
        if first == service &+ 0x40 { return .final }
        return .ignore
    }
}
