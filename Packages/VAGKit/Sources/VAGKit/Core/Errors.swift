import Foundation

/// ISO 14229 / ISO 14230 negative response code.
public struct NegativeResponseCode: RawRepresentable, Hashable, Codable, CustomStringConvertible, Sendable {
    public let rawValue: UInt8
    public init(rawValue: UInt8) { self.rawValue = rawValue }
    public init(_ rawValue: UInt8) { self.rawValue = rawValue }

    public static let generalReject = NegativeResponseCode(0x10)
    public static let serviceNotSupported = NegativeResponseCode(0x11)
    public static let subFunctionNotSupported = NegativeResponseCode(0x12)
    public static let incorrectLength = NegativeResponseCode(0x13)
    public static let busyRepeatRequest = NegativeResponseCode(0x21)
    public static let conditionsNotCorrect = NegativeResponseCode(0x22)
    public static let routineNotComplete = NegativeResponseCode(0x23)
    public static let requestSequenceError = NegativeResponseCode(0x24)
    public static let requestOutOfRange = NegativeResponseCode(0x31)
    public static let securityAccessDenied = NegativeResponseCode(0x33)
    public static let invalidKey = NegativeResponseCode(0x35)
    public static let exceededNumberOfAttempts = NegativeResponseCode(0x36)
    public static let requiredTimeDelayNotExpired = NegativeResponseCode(0x37)
    public static let responsePending = NegativeResponseCode(0x78)
    public static let subFunctionNotSupportedInActiveSession = NegativeResponseCode(0x7E)
    public static let serviceNotSupportedInActiveSession = NegativeResponseCode(0x7F)

    public var name: String {
        switch rawValue {
        case 0x10: return "generalReject"
        case 0x11: return "serviceNotSupported"
        case 0x12: return "subFunctionNotSupported"
        case 0x13: return "incorrectMessageLengthOrInvalidFormat"
        case 0x14: return "responseTooLong"
        case 0x21: return "busyRepeatRequest"
        case 0x22: return "conditionsNotCorrect"
        case 0x23: return "routineNotComplete"
        case 0x24: return "requestSequenceError"
        case 0x25: return "noResponseFromSubnetComponent"
        case 0x26: return "failurePreventsExecutionOfRequestedAction"
        case 0x31: return "requestOutOfRange"
        case 0x33: return "securityAccessDenied"
        case 0x35: return "invalidKey"
        case 0x36: return "exceededNumberOfAttempts"
        case 0x37: return "requiredTimeDelayNotExpired"
        case 0x70: return "uploadDownloadNotAccepted"
        case 0x71: return "transferDataSuspended"
        case 0x72: return "generalProgrammingFailure"
        case 0x73: return "wrongBlockSequenceCounter"
        case 0x78: return "responsePending"
        case 0x7E: return "subFunctionNotSupportedInActiveSession"
        case 0x7F: return "serviceNotSupportedInActiveSession"
        case 0x81: return "rpmTooHigh"
        case 0x82: return "rpmTooLow"
        case 0x83: return "engineIsRunning"
        case 0x84: return "engineIsNotRunning"
        case 0x85: return "engineRunTimeTooLow"
        case 0x86: return "temperatureTooHigh"
        case 0x87: return "temperatureTooLow"
        case 0x88: return "vehicleSpeedTooHigh"
        case 0x89: return "vehicleSpeedTooLow"
        case 0x8A: return "throttlePedalTooHigh"
        case 0x8B: return "throttlePedalTooLow"
        case 0x8C: return "transmissionRangeNotInNeutral"
        case 0x8D: return "transmissionRangeNotInGear"
        case 0x8F: return "brakeSwitchNotClosed"
        case 0x90: return "shifterLeverNotInPark"
        case 0x91: return "torqueConverterClutchLocked"
        case 0x92: return "voltageTooHigh"
        case 0x93: return "voltageTooLow"
        default: return "unknown"
        }
    }

    /// A plain language hint for the user.
    public var explanation: String {
        switch rawValue {
        case 0x11, 0x7F: return "The control unit does not support this function."
        case 0x12, 0x7E: return "This function is not available in the current diagnostic session."
        case 0x13: return "The request has the wrong length or format for this control unit."
        case 0x21: return "The control unit is busy. Try again."
        case 0x22: return "Conditions not correct: check ignition, engine state, speed, hood or doors."
        case 0x23: return "The routine is still running."
        case 0x24: return "Wrong request sequence."
        case 0x31: return "Value or identifier out of range / not supported by this control unit."
        case 0x33: return "Security access required. Log in with the security access code first. Some modules are protected (SFD) and need an online unlock."
        case 0x35: return "Invalid security access code."
        case 0x36: return "Too many failed attempts. Switch the ignition off, wait, and try again."
        case 0x37: return "Wait before retrying security access."
        case 0x72: return "Writing failed inside the control unit."
        case 0x78: return "Request accepted, waiting for the result."
        case 0x83: return "Switch the engine off."
        case 0x84: return "Start the engine."
        case 0x88: return "Vehicle must be stationary."
        case 0x92: return "Supply voltage too high."
        case 0x93: return "Supply voltage too low. Connect a battery charger."
        default: return "The control unit rejected the request."
        }
    }

    public var description: String { "0x\(rawValue.hex(2)) \(name)" }
}

public enum DiagnosticError: Error, LocalizedError, Equatable, Sendable {
    case notConnected
    case timeout
    /// Error byte reported by the adapter itself (not the car).
    case adapter(code: UInt8)
    case negativeResponse(service: UInt8, code: NegativeResponseCode)
    case invalidResponse(String)
    case unsupported(String)
    case cancelled
    case link(String)

    public var errorDescription: String? {
        switch self {
        case .notConnected: return "Adapter not connected"
        case .timeout: return "No response (timeout)"
        case .adapter(let code):
            switch code {
            case 0x01: return "Control unit did not answer (adapter timeout)"
            case 0xFE: return "Control unit not reachable (adapter reports no connection)"
            default: return "Adapter error 0x\(code.hex(2))"
            }
        case .negativeResponse(let service, let code):
            return "Rejected (service 0x\(service.hex(2)), \(code.description)): \(code.explanation)"
        case .invalidResponse(let text): return "Unexpected response: \(text)"
        case .unsupported(let text): return "Not supported: \(text)"
        case .cancelled: return "Cancelled"
        case .link(let text): return "Bluetooth: \(text)"
        }
    }

    /// True when the failure means "this control unit is not there / not answering".
    public var meansUnreachable: Bool {
        switch self {
        case .timeout: return true
        case .adapter(let code): return code == 0x01 || code == 0xFE
        default: return false
        }
    }

    public var negativeResponseCode: NegativeResponseCode? {
        if case .negativeResponse(_, let code) = self { return code }
        return nil
    }
}

public extension Error {
    /// Short, user presentable message.
    var userMessage: String {
        if let d = self as? DiagnosticError { return d.errorDescription ?? "\(d)" }
        return (self as NSError).localizedDescription
    }
}
