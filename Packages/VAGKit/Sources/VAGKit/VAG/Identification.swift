import Foundation

/// Standard VW UDS identification data identifiers.
public enum VWDID {
    public static let codingValue: UInt16 = 0x0600
    public static let unitStamp: UInt16 = 0x02BD
    public static let activeSession: UInt16 = 0xF186
    public static let sparePartNumber: UInt16 = 0xF187
    public static let softwareVersion: UInt16 = 0xF189
    public static let serialNumber: UInt16 = 0xF18C
    public static let vin: UInt16 = 0xF190
    public static let hardwareNumber: UInt16 = 0xF191
    public static let systemName: UInt16 = 0xF197
    public static let workshopCode: UInt16 = 0xF198
    public static let programmingDate: UInt16 = 0xF199
    public static let odxIdentifier: UInt16 = 0xF19E
    public static let odxVersion: UInt16 = 0xF1A2
    public static let hardwareVersion: UInt16 = 0xF1A3
    public static let codingWorkshop: UInt16 = 0xF1A5
    public static let engineCode: UInt16 = 0xF1AD
    public static let fazit: UInt16 = 0xF17C

    /// The identification fields shown for a UDS control unit, in display order.
    public static let identificationFields: [(did: UInt16, title: String)] = [
        (sparePartNumber, "Part number"),
        (softwareVersion, "Software version"),
        (hardwareNumber, "Hardware number"),
        (hardwareVersion, "Hardware version"),
        (systemName, "System name"),
        (serialNumber, "Serial number"),
        (odxIdentifier, "ASAM / ODX dataset"),
        (odxVersion, "ODX version"),
        (engineCode, "Engine code"),
        (fazit, "FAZIT"),
        (vin, "VIN"),
        (codingWorkshop, "Coding workshop code"),
    ]
}

/// Identification of one control unit, protocol independent.
public struct ControlUnitIdentification: Codable, Hashable, Sendable {
    public var partNumber: String?
    public var softwareVersion: String?
    public var hardwareNumber: String?
    public var hardwareVersion: String?
    public var systemName: String?
    public var serialNumber: String?
    public var odxIdentifier: String?
    public var odxVersion: String?
    public var vin: String?
    /// All fields in display order (title, value).
    public var fields: [Field]

    public struct Field: Codable, Hashable, Sendable, Identifiable {
        public var title: String
        public var value: String
        public var id: String { title }
        public init(title: String, value: String) {
            self.title = title
            self.value = value
        }
    }

    public init(fields: [Field] = []) {
        self.fields = fields
    }

    /// VW part numbers are printed as `5G0 920 860 A`.
    public static func formatPartNumber(_ raw: String) -> String {
        let compact = raw.replacingOccurrences(of: " ", with: "").replacingOccurrences(of: "-", with: "")
        guard compact.count >= 9 else { return raw.trimmingCharacters(in: .whitespaces) }
        let chars = Array(compact)
        var parts = [String(chars[0..<3]), String(chars[3..<6]), String(chars[6..<9])]
        if chars.count > 9 { parts.append(String(chars[9...])) }
        return parts.joined(separator: " ")
    }

    public var summary: String {
        [partNumber.map(Self.formatPartNumber), systemName].compactMap { $0 }.joined(separator: " · ")
    }
}

public extension UDSClient {
    /// Reads the VW identification DIDs. Missing ones are skipped.
    func readIdentification(fast: Bool = false) async -> ControlUnitIdentification {
        var ident = ControlUnitIdentification()
        let wanted: [(did: UInt16, title: String)] = fast
            ? VWDID.identificationFields.filter { [VWDID.sparePartNumber, VWDID.softwareVersion, VWDID.systemName, VWDID.odxIdentifier].contains($0.did) }
            : VWDID.identificationFields
        for (did, title) in wanted {
            guard let data = try? await readDID(did, timeout: 2.5), !data.isEmpty else { continue }
            let text: String
            if did == VWDID.codingWorkshop {
                text = data.hexString
            } else {
                let ascii = data.asciiString
                text = ascii.isEmpty ? data.hexString : ascii
            }
            switch did {
            case VWDID.sparePartNumber: ident.partNumber = text
            case VWDID.softwareVersion: ident.softwareVersion = text
            case VWDID.hardwareNumber: ident.hardwareNumber = text
            case VWDID.hardwareVersion: ident.hardwareVersion = text
            case VWDID.systemName: ident.systemName = text
            case VWDID.serialNumber: ident.serialNumber = text
            case VWDID.odxIdentifier: ident.odxIdentifier = text
            case VWDID.odxVersion: ident.odxVersion = text
            case VWDID.vin: ident.vin = text
            default: break
            }
            let shown = did == VWDID.sparePartNumber ? ControlUnitIdentification.formatPartNumber(text) : text
            ident.fields.append(.init(title: title, value: shown))
        }
        return ident
    }

    /// Long coding (DID 0x0600).
    func readCoding() async throws -> [UInt8] {
        try await readDID(VWDID.codingValue)
    }

    /// Writes long coding in the extended session and reads it back to verify.
    /// Returns the coding read back from the control unit.
    func writeCoding(_ coding: [UInt8], loginCode: UInt32? = nil) async throws -> [UInt8] {
        try await startSession(.extended)
        if let loginCode {
            try await securityAccess(code: loginCode)
        }
        do {
            try await writeDID(VWDID.codingValue, coding)
        } catch let error as DiagnosticError {
            // Some units drop out of the extended session if the request took long; retry once.
            if case .negativeResponse(_, let nrc) = error,
               nrc == .serviceNotSupportedInActiveSession || nrc == .subFunctionNotSupportedInActiveSession {
                try await startSession(.extended)
                try await writeDID(VWDID.codingValue, coding)
            } else {
                throw error
            }
        }
        try? await Delay.sleep(seconds: 0.2)
        return try await readCoding()
    }

    /// Current mileage (km) and date from the VW unit stamp DID 0x02BD.
    func readUnitStamp() async throws -> UnitStamp {
        let data = try await readDID(VWDID.unitStamp, timeout: 2.5)
        guard let stamp = UnitStamp(data) else { throw DiagnosticError.invalidResponse(data.hexString) }
        return stamp
    }
}

/// Odometer and clock as reported by VW control units (DID 0x02BD and DTC record 0x02).
public struct UnitStamp: Hashable, Codable, Sendable {
    public var mileageKm: Int
    public var date: Date?

    /// 10 bytes: `?? KK KK KK ?? ?? TT TT TT TT`.
    public init?(_ data: [UInt8]) {
        guard data.count >= 10 else { return nil }
        mileageKm = Int(data[1]) << 16 | Int(data[2]) << 8 | Int(data[3])
        let packed = UInt32(data[6]) << 24 | UInt32(data[7]) << 16 | UInt32(data[8]) << 8 | UInt32(data[9])
        date = VWTimestamp.decode(packed)
    }

    public init(mileageKm: Int, date: Date?) {
        self.mileageKm = mileageKm
        self.date = date
    }
}

/// VW packed time: 6 bits year since 2000, 4 month, 5 day, 5 hour, 6 minute, 6 second.
public enum VWTimestamp {
    public static func decode(_ v: UInt32) -> Date? {
        let year = Int(v >> 26) & 0x3F
        let month = Int(v >> 22) & 0x0F
        let day = Int(v >> 17) & 0x1F
        let hour = Int(v >> 12) & 0x1F
        let minute = Int(v >> 6) & 0x3F
        let second = Int(v) & 0x3F
        guard (1...12).contains(month), (1...31).contains(day), hour < 24, minute < 60, second < 60 else { return nil }
        var components = DateComponents()
        components.year = 2000 + year
        components.month = month
        components.day = day
        components.hour = hour
        components.minute = minute
        components.second = second
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .current
        return calendar.date(from: components)
    }

    public static func encode(_ date: Date) -> UInt32 {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .current
        let c = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        let year: UInt32 = UInt32(max(0, (c.year ?? 2000) - 2000) & 0x3F)
        let month: UInt32 = UInt32(c.month ?? 1) & 0x0F
        let day: UInt32 = UInt32(c.day ?? 1) & 0x1F
        let hour: UInt32 = UInt32(c.hour ?? 0) & 0x1F
        let minute: UInt32 = UInt32(c.minute ?? 0) & 0x3F
        let second: UInt32 = UInt32(c.second ?? 0) & 0x3F
        var packed: UInt32 = year << 26
        packed |= month << 22
        packed |= day << 17
        packed |= hour << 12
        packed |= minute << 6
        packed |= second
        return packed
    }
}
