import Foundation

/// A fault code from any protocol, ready for display.
public struct FaultCode: Identifiable, Hashable, Codable, Sendable {
    public enum Kind: String, Codable, Sendable { case uds, kwp, obd2 }

    public var kind: Kind
    /// `P0300 00`, `01314`, `P0300`.
    public var code: String
    public var rawCode: UInt32
    public var statusByte: UInt8
    public var statusLabels: [String]
    public var isActive: Bool
    /// Failure type / symptom text.
    public var symptom: String?
    public var info: DTCInfo?
    public var environment: FaultEnvironment?

    public var id: String { "\(kind.rawValue)-\(code)-\(statusByte)" }

    public var title: String { info?.title ?? "Unknown fault" }

    /// Key used for the description database (`P0300`, `01314`, `U0100`).
    public var lookupKey: String {
        String(code.prefix(while: { $0 != " " }))
    }

    public init(kind: Kind, code: String, rawCode: UInt32, statusByte: UInt8, statusLabels: [String], isActive: Bool, symptom: String?, info: DTCInfo?, environment: FaultEnvironment? = nil) {
        self.kind = kind
        self.code = code
        self.rawCode = rawCode
        self.statusByte = statusByte
        self.statusLabels = statusLabels
        self.isActive = isActive
        self.symptom = symptom
        self.info = info
        self.environment = environment
    }

    public static func fromUDS(_ dtc: UDSDTC, database: DTCDatabase = .shared) -> FaultCode {
        let sae = DTCFormat.saeString(dtc.code)
        let ftb = UInt8(dtc.code & 0xFF)
        let code = "\(sae) \(ftb.hex(2))"
        return FaultCode(kind: .uds, code: code, rawCode: dtc.code, statusByte: dtc.status.rawValue,
                         statusLabels: dtc.status.labels, isActive: dtc.status.contains(.testFailed),
                         symptom: DTCFormat.failureTypeName(ftb), info: database.lookup(sae))
    }

    public static func fromKWP(_ dtc: KWPDTC, database: DTCDatabase = .shared) -> FaultCode {
        var info = database.lookup(dtc.vagCode)
        if info == nil, let sae = dtc.saeCode { info = database.lookup(sae) }
        let code = dtc.saeCode.map { "\(dtc.vagCode) (\($0))" } ?? dtc.vagCode
        let symptom = "Symptom \(String(dtc.symptom).leftPad(3))"
        return FaultCode(kind: .kwp, code: code, rawCode: UInt32(dtc.code), statusByte: dtc.status,
                         statusLabels: dtc.isIntermittent ? ["intermittent"] : ["static"], isActive: !dtc.isIntermittent,
                         symptom: symptom, info: info)
    }

    public static func fromOBD2(_ code: String, database: DTCDatabase = .shared) -> FaultCode {
        FaultCode(kind: .obd2, code: code, rawCode: 0, statusByte: 0, statusLabels: ["stored"], isActive: true,
                  symptom: nil, info: database.lookup(code))
    }
}

/// Occurrence data stored with a fault (VW extended data records 0x01 / 0x02).
public struct FaultEnvironment: Hashable, Codable, Sendable {
    public var priority: Int?
    public var occurrences: Int?
    public var agingCounter: Int?
    public var mileageKm: Int?
    public var date: Date?
    public var raw: [UInt8]

    public init(priority: Int? = nil, occurrences: Int? = nil, agingCounter: Int? = nil, mileageKm: Int? = nil, date: Date? = nil, raw: [UInt8] = []) {
        self.priority = priority
        self.occurrences = occurrences
        self.agingCounter = agingCounter
        self.mileageKm = mileageKm
        self.date = date
        self.raw = raw
    }

    /// Parses the records of a `19 06 <dtc> FF` answer (after `59 06 DTC status`):
    /// record 01 = priority, occurrences; record 02 = aging counter, km (u24), time indication,
    /// 5 byte timestamp. Unknown records end the parse.
    public static func parseVW(_ records: [UInt8]) -> FaultEnvironment {
        var env = FaultEnvironment(raw: records)
        var i = 0
        while i < records.count {
            let number = records[i]
            switch number {
            case 0x01 where i + 2 < records.count:
                env.priority = Int(records[i + 1])
                env.occurrences = Int(records[i + 2])
                i += 3
            case 0x02 where i + 10 < records.count:
                env.agingCounter = Int(records[i + 1])
                env.mileageKm = Int(records[i + 2]) << 16 | Int(records[i + 3]) << 8 | Int(records[i + 4])
                let t = UInt32(records[i + 7]) << 24 | UInt32(records[i + 8]) << 16 | UInt32(records[i + 9]) << 8 | UInt32(records[i + 10])
                env.date = VWTimestamp.decode(t)
                i += 11
            default:
                return env
            }
        }
        return env
    }
}

public enum DTCFormat {
    /// 3 byte UDS DTC → SAE `P0300` (failure type byte not included).
    public static func saeString(_ dtc: UInt32) -> String {
        let a = UInt8((dtc >> 16) & 0xFF)
        let b = UInt8((dtc >> 8) & 0xFF)
        return OBD2.dtcString(a, b)
    }

    /// SAE J2012 failure type byte names.
    public static func failureTypeName(_ ftb: UInt8) -> String? {
        failureTypes[ftb]
    }

    static let failureTypes: [UInt8: String] = [
        0x00: "No sub type information",
        0x01: "General electrical failure", 0x02: "General signal failure", 0x03: "FM/PWM failure",
        0x04: "System internal failure", 0x05: "System programming failure", 0x06: "Algorithm based failure",
        0x07: "Mechanical failure", 0x08: "Bus signal / message failure", 0x09: "Component failure",
        0x11: "Circuit short to ground", 0x12: "Circuit short to battery", 0x13: "Circuit open",
        0x14: "Circuit short to ground or open", 0x15: "Circuit short to battery or open",
        0x16: "Circuit voltage below threshold", 0x17: "Circuit voltage above threshold",
        0x18: "Circuit current below threshold", 0x19: "Circuit current above threshold",
        0x1A: "Circuit resistance below threshold", 0x1B: "Circuit resistance above threshold",
        0x1C: "Circuit voltage out of range", 0x1D: "Circuit current out of range",
        0x1E: "Circuit resistance out of range", 0x1F: "Circuit intermittent",
        0x21: "Signal amplitude below minimum", 0x22: "Signal amplitude above maximum",
        0x23: "Signal stuck low", 0x24: "Signal stuck high", 0x25: "Signal shape / waveform failure",
        0x26: "Signal rate of change below threshold", 0x27: "Signal rate of change above threshold",
        0x28: "Signal bias level out of range", 0x29: "Signal invalid", 0x2A: "Signal stuck in range",
        0x2F: "Signal erratic", 0x31: "No signal", 0x32: "Signal low time below minimum",
        0x33: "Signal low time above maximum", 0x34: "Signal high time below minimum",
        0x35: "Signal high time above maximum", 0x36: "Signal frequency too low",
        0x37: "Signal frequency too high", 0x38: "Signal frequency incorrect",
        0x39: "Too few pulses", 0x3A: "Too many pulses",
        0x41: "General checksum failure", 0x42: "General memory failure", 0x43: "Special memory failure",
        0x44: "Data memory failure", 0x45: "Program memory failure", 0x46: "Calibration / parameter memory failure",
        0x47: "Watchdog / safety controller failure", 0x48: "Supervision software failure",
        0x49: "Internal electronic failure", 0x4A: "Incorrect component installed", 0x4B: "Over temperature",
        0x51: "Not programmed", 0x52: "Not activated", 0x53: "Deactivated", 0x54: "Missing calibration",
        0x55: "Not configured", 0x56: "Invalid / incompatible configuration",
        0x57: "Invalid / incompatible software component",
        0x61: "Signal calculation failure", 0x62: "Signal compare failure",
        0x63: "Circuit / component protection time-out", 0x64: "Signal plausibility failure",
        0x65: "Too few transitions / events", 0x66: "Too many transitions / events",
        0x67: "Signal incorrect after event", 0x68: "Event information",
        0x71: "Actuator stuck", 0x72: "Actuator stuck open", 0x73: "Actuator stuck closed",
        0x74: "Actuator slipping", 0x75: "Emergency position not reachable", 0x76: "Wrong mounting position",
        0x77: "Commanded position not reachable", 0x78: "Alignment or adjustment incorrect",
        0x79: "Mechanical linkage failure", 0x7A: "Fluid leak or seal failure", 0x7B: "Low fluid level",
        0x81: "Invalid serial data received", 0x82: "Alive / sequence counter incorrect",
        0x83: "Signal protection calculation incorrect", 0x84: "Signal below allowable range",
        0x85: "Signal above allowable range", 0x86: "Signal invalid", 0x87: "Missing message",
        0x88: "Bus off", 0x8F: "Erratic", 0x91: "Parametric", 0x92: "Performance or incorrect operation",
        0x93: "No operation", 0x94: "Unexpected operation", 0x95: "Incorrect assembly",
        0x96: "Component internal failure", 0x97: "Component or system operation obstructed or blocked",
        0x98: "Component or system over temperature",
    ]
}

/// Description of a fault code.
public struct DTCInfo: Hashable, Codable, Sendable {
    public var title: String
    public var system: String?
    public var meaning: String?
    public var causes: [String]?
    public var fixes: [String]?
    public var severity: String?
}

/// Offline fault code descriptions (bundled `dtc-descriptions.json`, from the MIT licensed
/// vibesODB2 clean-room library) plus user additions.
public final class DTCDatabase: @unchecked Sendable {
    public static let shared = DTCDatabase()

    private let lock = NSLock()
    private var codes: [String: DTCInfo]?
    private var custom: [String: DTCInfo] = [:]

    public init(codes: [String: DTCInfo]? = nil) {
        self.codes = codes
    }

    private struct FileFormat: Decodable {
        var codes: [String: DTCInfo]
    }

    private func loaded() -> [String: DTCInfo] {
        lock.lock(); defer { lock.unlock() }
        if let codes { return codes }
        var result: [String: DTCInfo] = [:]
        if let url = Bundle.module.url(forResource: "dtc-descriptions", withExtension: "json"),
           let data = try? Data(contentsOf: url),
           let file = try? JSONDecoder().decode(FileFormat.self, from: data) {
            result = file.codes
        }
        codes = result
        return result
    }

    public var count: Int { loaded().count }

    public func lookup(_ key: String) -> DTCInfo? {
        let k = key.uppercased().trimmingCharacters(in: .whitespaces)
        lock.lock()
        let c = custom[k]
        lock.unlock()
        if let c { return c }
        return loaded()[k]
    }

    public func addCustom(_ key: String, _ info: DTCInfo) {
        lock.lock(); custom[key.uppercased()] = info; lock.unlock()
    }

    /// Full text search over code, title and system.
    public func search(_ query: String, limit: Int = 200) -> [(code: String, info: DTCInfo)] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        let all = loaded()
        if q.isEmpty {
            return all.sorted { $0.key < $1.key }.prefix(limit).map { ($0.key, $0.value) }
        }
        var hits: [(String, DTCInfo)] = []
        for (code, info) in all {
            if code.lowercased().contains(q) || info.title.lowercased().contains(q) || (info.system?.lowercased().contains(q) ?? false) {
                hits.append((code, info))
            }
        }
        return hits.sorted { $0.0 < $1.0 }.prefix(limit).map { ($0.0, $0.1) }
    }
}
