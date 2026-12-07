import Foundation

/// Generic OBD-II (SAE J1979) on the engine control unit (0x7E0 → 0x7E8), works on every car.
public final class OBD2Client: @unchecked Sendable {
    public let interface: DiagnosticInterface
    public let address: ECUAddress

    public init(interface: DiagnosticInterface, address: ECUAddress = .uds(0x7E0, 0x7E8, address: 0x01)) {
        self.interface = interface
        self.address = address
    }

    @discardableResult
    public func request(_ req: [UInt8], timeout: TimeInterval = 3) async throws -> [UInt8] {
        guard let service = req.first else { throw DiagnosticError.invalidResponse("empty request") }
        try await interface.select(address)
        let resp = try await interface.transceive(req, timeout: timeout)
        if resp.first == 0x7F {
            throw DiagnosticError.negativeResponse(service: service, code: NegativeResponseCode(resp.count > 2 ? resp[2] : 0x10))
        }
        guard resp.first == service &+ 0x40 else { throw DiagnosticError.invalidResponse(resp.hexString) }
        return resp
    }

    /// Mode 01 PIDs reported as supported (via the 0x00/0x20/... bitmaps).
    public func supportedPIDs() async -> Set<UInt8> {
        var supported: Set<UInt8> = []
        var base: UInt8 = 0x00
        while true {
            guard let resp = try? await request([0x01, base]), resp.count >= 6, resp[1] == base else { break }
            let bits = UInt32(resp[2]) << 24 | UInt32(resp[3]) << 16 | UInt32(resp[4]) << 8 | UInt32(resp[5])
            for i in 0..<32 where bits & (UInt32(1) << UInt32(31 - i)) != 0 {
                supported.insert(base &+ UInt8(i + 1))
            }
            if bits & 1 == 0 || base >= 0xE0 { break }
            base &+= 0x20
        }
        return supported
    }

    public func read(_ pid: OBD2PID) async throws -> OBD2Reading {
        let resp = try await request([0x01, pid.pid])
        guard resp.count >= 2 + pid.bytes, resp[1] == pid.pid else { throw DiagnosticError.invalidResponse(resp.hexString) }
        let data = Array(resp[2..<(2 + pid.bytes)])
        return OBD2Reading(pid: pid, value: pid.decode(data), raw: data)
    }

    /// Mode 03 (stored), 07 (pending) or 0A (permanent) DTCs.
    public func readDTCs(mode: UInt8 = 0x03) async throws -> [String] {
        let resp = try await request([mode], timeout: 5)
        var bytes = Array(resp.dropFirst())
        // On CAN the first byte is the number of DTCs.
        if bytes.count % 2 == 1 { bytes.removeFirst() }
        var out: [String] = []
        var i = 0
        while i + 1 < bytes.count {
            let a = bytes[i], b = bytes[i + 1]
            if a != 0 || b != 0 { out.append(OBD2.dtcString(a, b)) }
            i += 2
        }
        return out
    }

    public func clearDTCs() async throws {
        try await request([0x04], timeout: 10)
    }

    public func readVIN() async throws -> String {
        let resp = try await request([0x09, 0x02], timeout: 5)
        // 49 02 01 <17 chars>
        let payload = Array(resp.dropFirst(3))
        return payload.asciiString
    }

    /// Readiness / MIL status (PID 01).
    public func monitorStatus() async throws -> (milOn: Bool, dtcCount: Int) {
        let resp = try await request([0x01, 0x01])
        guard resp.count >= 3 else { throw DiagnosticError.invalidResponse(resp.hexString) }
        return (resp[2] & 0x80 != 0, Int(resp[2] & 0x7F))
    }
}

public enum OBD2 {
    /// Two byte SAE DTC (`P0300`).
    public static func dtcString(_ a: UInt8, _ b: UInt8) -> String {
        let letters = ["P", "C", "B", "U"]
        let letter = letters[Int(a >> 6)]
        let d1 = (a >> 4) & 0x03
        let d2 = a & 0x0F
        return letter + String(d1) + d2.hex(1) + b.hex(2)
    }
}

public struct OBD2Reading: Hashable, Sendable {
    public var pid: OBD2PID
    public var value: Double
    public var raw: [UInt8]
    public var display: String { pid.format(value) }
}

/// SAE J1979 mode 01 PID with its scaling.
public struct OBD2PID: Hashable, Sendable, Identifiable {
    public var pid: UInt8
    public var name: String
    public var unit: String
    public var bytes: Int
    public var decimals: Int
    public var minValue: Double
    public var maxValue: Double
    let formula: Formula

    public var id: UInt8 { pid }

    enum Formula: Hashable, Sendable {
        case percentA, tempA, trimA, a, rpm, timing, maf, wordA, voltage, fuelRate, odometer, equivalence, absLoad, catalystTemp, fuelPressure, railPressure
    }

    public func decode(_ d: [UInt8]) -> Double {
        let A = Double(d.first ?? 0)
        let B = Double(d.count > 1 ? d[1] : 0)
        switch formula {
        case .percentA: return A * 100 / 255
        case .tempA: return A - 40
        case .trimA: return (A - 128) * 100 / 128
        case .a: return A
        case .rpm: return (256 * A + B) / 4
        case .timing: return A / 2 - 64
        case .maf: return (256 * A + B) / 100
        case .wordA: return 256 * A + B
        case .voltage: return (256 * A + B) / 1000
        case .fuelRate: return (256 * A + B) / 20
        case .odometer:
            let v = d.prefix(4).reduce(0.0) { $0 * 256 + Double($1) }
            return v / 10
        case .equivalence: return (256 * A + B) / 32768
        case .absLoad: return (256 * A + B) * 100 / 255
        case .catalystTemp: return (256 * A + B) / 10 - 40
        case .fuelPressure: return 3 * A
        case .railPressure: return 10 * (256 * A + B)
        }
    }

    public func format(_ value: Double) -> String {
        let text = MeasuringBlockDecoder.format(value, decimals: decimals)
        return unit.isEmpty ? text : "\(text) \(unit)"
    }

    public static let all: [OBD2PID] = [
        OBD2PID(pid: 0x04, name: "Calculated engine load", unit: "%", bytes: 1, decimals: 1, minValue: 0, maxValue: 100, formula: .percentA),
        OBD2PID(pid: 0x05, name: "Coolant temperature", unit: "°C", bytes: 1, decimals: 0, minValue: -40, maxValue: 140, formula: .tempA),
        OBD2PID(pid: 0x06, name: "Short term fuel trim (bank 1)", unit: "%", bytes: 1, decimals: 1, minValue: -25, maxValue: 25, formula: .trimA),
        OBD2PID(pid: 0x07, name: "Long term fuel trim (bank 1)", unit: "%", bytes: 1, decimals: 1, minValue: -25, maxValue: 25, formula: .trimA),
        OBD2PID(pid: 0x0A, name: "Fuel pressure", unit: "kPa", bytes: 1, decimals: 0, minValue: 0, maxValue: 765, formula: .fuelPressure),
        OBD2PID(pid: 0x0B, name: "Intake manifold pressure", unit: "kPa", bytes: 1, decimals: 0, minValue: 0, maxValue: 255, formula: .a),
        OBD2PID(pid: 0x0C, name: "Engine speed", unit: "rpm", bytes: 2, decimals: 0, minValue: 0, maxValue: 8000, formula: .rpm),
        OBD2PID(pid: 0x0D, name: "Vehicle speed", unit: "km/h", bytes: 1, decimals: 0, minValue: 0, maxValue: 255, formula: .a),
        OBD2PID(pid: 0x0E, name: "Timing advance", unit: "°", bytes: 1, decimals: 1, minValue: -64, maxValue: 64, formula: .timing),
        OBD2PID(pid: 0x0F, name: "Intake air temperature", unit: "°C", bytes: 1, decimals: 0, minValue: -40, maxValue: 100, formula: .tempA),
        OBD2PID(pid: 0x10, name: "Mass air flow", unit: "g/s", bytes: 2, decimals: 2, minValue: 0, maxValue: 300, formula: .maf),
        OBD2PID(pid: 0x11, name: "Throttle position", unit: "%", bytes: 1, decimals: 1, minValue: 0, maxValue: 100, formula: .percentA),
        OBD2PID(pid: 0x1F, name: "Run time since start", unit: "s", bytes: 2, decimals: 0, minValue: 0, maxValue: 65535, formula: .wordA),
        OBD2PID(pid: 0x21, name: "Distance with MIL on", unit: "km", bytes: 2, decimals: 0, minValue: 0, maxValue: 65535, formula: .wordA),
        OBD2PID(pid: 0x23, name: "Fuel rail pressure", unit: "kPa", bytes: 2, decimals: 0, minValue: 0, maxValue: 655350, formula: .railPressure),
        OBD2PID(pid: 0x2F, name: "Fuel level", unit: "%", bytes: 1, decimals: 0, minValue: 0, maxValue: 100, formula: .percentA),
        OBD2PID(pid: 0x31, name: "Distance since codes cleared", unit: "km", bytes: 2, decimals: 0, minValue: 0, maxValue: 65535, formula: .wordA),
        OBD2PID(pid: 0x33, name: "Barometric pressure", unit: "kPa", bytes: 1, decimals: 0, minValue: 0, maxValue: 255, formula: .a),
        OBD2PID(pid: 0x3C, name: "Catalyst temperature (B1S1)", unit: "°C", bytes: 2, decimals: 0, minValue: -40, maxValue: 1000, formula: .catalystTemp),
        OBD2PID(pid: 0x42, name: "Control module voltage", unit: "V", bytes: 2, decimals: 2, minValue: 0, maxValue: 16, formula: .voltage),
        OBD2PID(pid: 0x43, name: "Absolute load", unit: "%", bytes: 2, decimals: 1, minValue: 0, maxValue: 100, formula: .absLoad),
        OBD2PID(pid: 0x44, name: "Commanded air-fuel equivalence", unit: "λ", bytes: 2, decimals: 3, minValue: 0, maxValue: 2, formula: .equivalence),
        OBD2PID(pid: 0x46, name: "Ambient air temperature", unit: "°C", bytes: 1, decimals: 0, minValue: -40, maxValue: 60, formula: .tempA),
        OBD2PID(pid: 0x49, name: "Accelerator pedal position", unit: "%", bytes: 1, decimals: 1, minValue: 0, maxValue: 100, formula: .percentA),
        OBD2PID(pid: 0x5C, name: "Engine oil temperature", unit: "°C", bytes: 1, decimals: 0, minValue: -40, maxValue: 160, formula: .tempA),
        OBD2PID(pid: 0x5E, name: "Engine fuel rate", unit: "l/h", bytes: 2, decimals: 2, minValue: 0, maxValue: 60, formula: .fuelRate),
        OBD2PID(pid: 0xA6, name: "Odometer", unit: "km", bytes: 4, decimals: 1, minValue: 0, maxValue: 1_000_000, formula: .odometer),
    ]

    public static func named(_ pid: UInt8) -> OBD2PID? { all.first { $0.pid == pid } }
}
