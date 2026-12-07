import Foundation

/// Meaning of a bit or bit field in a long coding.
public struct CodingLabel: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var byte: Int
    /// Single bit (0–7). When nil, `mask` describes a multi-bit field.
    public var bit: Int?
    public var mask: UInt8?
    public var name: String
    public var detail: String?
    public var category: String?
    public var prerequisites: String?
    /// Named values of a multi-bit field (masked raw values).
    public var options: [Option]?

    public struct Option: Codable, Hashable, Sendable, Identifiable {
        public var value: UInt8
        public var name: String
        public var id: UInt8 { value }
        public init(value: UInt8, name: String) {
            self.value = value
            self.name = name
        }
    }

    public init(id: String, byte: Int, bit: Int? = nil, mask: UInt8? = nil, name: String, detail: String? = nil,
                category: String? = nil, prerequisites: String? = nil, options: [Option]? = nil) {
        self.id = id
        self.byte = byte
        self.bit = bit
        self.mask = mask
        self.name = name
        self.detail = detail
        self.category = category
        self.prerequisites = prerequisites
        self.options = options
    }

    /// The bits this label covers.
    public var effectiveMask: UInt8 {
        if let bit, (0..<8).contains(bit) { return UInt8(1) << UInt8(bit) }
        return mask ?? 0xFF
    }

    public var isBit: Bool { bit != nil || effectiveMask.nonzeroBitCount == 1 }

    /// Bit index for single-bit labels.
    public var bitIndex: Int? {
        if let bit { return bit }
        let m = effectiveMask
        return m.nonzeroBitCount == 1 ? m.trailingZeroBitCount : nil
    }

    public func covers(byte: Int, bit: Int) -> Bool {
        self.byte == byte && effectiveMask & (UInt8(1) << UInt8(bit)) != 0
    }

    /// Human readable state of this label in a coding.
    public func valueText(in coding: LongCoding) -> String {
        if let b = bitIndex, options == nil {
            return coding.bit(byte, b) ? "On" : "Off"
        }
        let value = coding.field(byte, mask: effectiveMask)
        if let option = options?.first(where: { $0.value == value }) { return option.name }
        return "0x" + value.hex(2)
    }
}

/// A set of labels for one kind of control unit.
public struct LabelPack: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var title: String
    public var platform: String?
    public var chassisCodes: [String]?
    /// VW diagnostic address (09, 17, ...).
    public var address: UInt8?
    public var requestID: UInt32?
    /// Coding length the labels were written for (bytes). Labels are only offered on codings of this length.
    public var codingLength: Int?
    /// Part numbers (prefix match, without spaces) the pack applies to; nil = any.
    public var partNumbers: [String]?
    public var source: String
    public var license: String?
    /// True only when the labels were checked against real cars / factory data.
    public var verified: Bool
    public var userCreated: Bool
    public var labels: [CodingLabel]

    public init(id: String, title: String, platform: String? = nil, chassisCodes: [String]? = nil, address: UInt8? = nil,
                requestID: UInt32? = nil, codingLength: Int? = nil, partNumbers: [String]? = nil, source: String,
                license: String? = nil, verified: Bool = false, userCreated: Bool = false, labels: [CodingLabel]) {
        self.id = id
        self.title = title
        self.platform = platform
        self.chassisCodes = chassisCodes
        self.address = address
        self.requestID = requestID
        self.codingLength = codingLength
        self.partNumbers = partNumbers
        self.source = source
        self.license = license
        self.verified = verified
        self.userCreated = userCreated
        self.labels = labels
    }

    /// How well this pack fits a control unit (nil = not applicable). Higher is better.
    public func matchScore(address unitAddress: UInt8?, requestID unitRequest: UInt32?, codingLength length: Int,
                           partNumber: String? = nil, chassisCode: String? = nil) -> Int? {
        var score = 0
        if let address {
            guard address == unitAddress else { return nil }
            score += 10
        } else if let requestID {
            guard requestID == unitRequest else { return nil }
            score += 10
        }
        if let codingLength {
            guard codingLength == length else { return nil }
            score += 5
        }
        if let partNumbers, !partNumbers.isEmpty {
            let compact = (partNumber ?? "").replacingOccurrences(of: " ", with: "").uppercased()
            guard partNumbers.contains(where: { compact.hasPrefix($0.replacingOccurrences(of: " ", with: "").uppercased()) }) else { return nil }
            score += 20
        }
        if let chassisCode, let chassisCodes, chassisCodes.contains(chassisCode.uppercased()) {
            score += 8
        }
        if userCreated { score += 2 }
        return score
    }
}

/// Bundled and user label packs.
public final class LabelLibrary: @unchecked Sendable {
    public static let shared = LabelLibrary()

    private let lock = NSLock()
    private var bundled: [LabelPack]?
    private var user: [LabelPack] = []

    public init(bundled: [LabelPack]? = nil) {
        self.bundled = bundled
    }

    private struct BundleFile: Codable {
        var packs: [LabelPack]
    }

    private func bundledPacks() -> [LabelPack] {
        lock.lock(); defer { lock.unlock() }
        if let bundled { return bundled }
        var result: [LabelPack] = []
        if let url = Bundle.module.url(forResource: "label-packs", withExtension: "json"),
           let data = try? Data(contentsOf: url),
           let file = try? JSONDecoder().decode(BundleFile.self, from: data) {
            result = file.packs
        }
        bundled = result
        return result
    }

    public var allPacks: [LabelPack] {
        let b = bundledPacks()
        lock.lock(); defer { lock.unlock() }
        return user + b
    }

    public var userPacks: [LabelPack] {
        lock.lock(); defer { lock.unlock() }
        return user
    }

    public func setUserPacks(_ packs: [LabelPack]) {
        lock.lock(); user = packs; lock.unlock()
    }

    public func addUserPack(_ pack: LabelPack) {
        lock.lock()
        user.removeAll { $0.id == pack.id }
        user.insert(pack, at: 0)
        lock.unlock()
    }

    public func removeUserPack(id: String) {
        lock.lock(); user.removeAll { $0.id == id }; lock.unlock()
    }

    /// Packs applicable to a control unit, best match first.
    public func packs(address: UInt8?, requestID: UInt32?, codingLength: Int, partNumber: String? = nil, chassisCode: String? = nil) -> [LabelPack] {
        allPacks.compactMap { pack -> (LabelPack, Int)? in
            guard let score = pack.matchScore(address: address, requestID: requestID, codingLength: codingLength,
                                              partNumber: partNumber, chassisCode: chassisCode) else { return nil }
            return (pack, score)
        }
        .sorted { $0.1 > $1.1 }
        .map(\.0)
    }

    /// Labels for a coding, merged from all applicable packs (best pack wins per bit).
    public func labels(address: UInt8?, requestID: UInt32?, codingLength: Int, partNumber: String? = nil, chassisCode: String? = nil) -> [ResolvedLabel] {
        var taken = Set<String>()
        var out: [ResolvedLabel] = []
        for pack in packs(address: address, requestID: requestID, codingLength: codingLength, partNumber: partNumber, chassisCode: chassisCode) {
            for label in pack.labels where label.byte < codingLength {
                let key = "\(label.byte):\(label.effectiveMask)"
                if taken.insert(key).inserted {
                    out.append(ResolvedLabel(label: label, pack: pack))
                }
            }
        }
        return out.sorted { ($0.label.byte, $0.label.effectiveMask.trailingZeroBitCount) < ($1.label.byte, $1.label.effectiveMask.trailingZeroBitCount) }
    }

    // MARK: Import

    public enum ImportError: Error, LocalizedError {
        case unreadable
        case noLabels
        public var errorDescription: String? {
            switch self {
            case .unreadable: return "The file is not a supported label file (Bitwerk JSON, vibesODB2 JSON or text)."
            case .noLabels: return "The file does not contain any labels."
            }
        }
    }

    /// Accepts a Bitwerk pack file (`{"packs":[...]}` or a single pack), a vibesODB2 module definition, or a
    /// simple text format (`B11 b2 Name` / `Byte 11 Bit 2: Name` per line).
    public static func importPacks(from data: Data, fallbackTitle: String = "Imported labels") throws -> [LabelPack] {
        let decoder = JSONDecoder()
        if let file = try? decoder.decode(BundleFile.self, from: data), !file.packs.isEmpty {
            return file.packs.map { var p = $0; p.userCreated = true; return p }
        }
        if let pack = try? decoder.decode(LabelPack.self, from: data) {
            var p = pack
            p.userCreated = true
            return [p]
        }
        if let pack = VibesDefinition.pack(from: data, userCreated: true) {
            return [pack]
        }
        if let text = String(data: data, encoding: .utf8) {
            let labels = parseTextLabels(text)
            if !labels.isEmpty {
                return [LabelPack(id: "user.\(UUID().uuidString)", title: fallbackTitle, source: "Imported text", userCreated: true, labels: labels)]
            }
            throw ImportError.noLabels
        }
        throw ImportError.unreadable
    }

    /// Lines like `B11 b2 Daytime running lights`, `Byte 11 Bit 2: DRL`, `11.2 DRL` or `11 0x0C Country`.
    public static func parseTextLabels(_ text: String) -> [CodingLabel] {
        var labels: [CodingLabel] = []
        let patterns = [
            #"^\s*B(?:yte)?\s*(\d{1,3})\s*[,/ ]\s*b(?:it)?\s*([0-7])\s*[:=\-–]?\s*(.+)$"#,
            #"^\s*(\d{1,3})\s*[.:]\s*([0-7])\s*[:=\-–]?\s*(.+)$"#,
        ]
        let maskPattern = #"^\s*B?(?:yte)?\s*(\d{1,3})\s+(?:mask\s*)?0x([0-9A-Fa-f]{2})\s*[:=\-–]?\s*(.+)$"#
        for raw in text.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") || line.hasPrefix("//") { continue }
            var matched = false
            for p in patterns {
                if let m = firstMatch(p, in: line), let byte = Int(m[0]), let bit = Int(m[1]) {
                    labels.append(CodingLabel(id: "t\(byte).\(bit)", byte: byte, bit: bit, name: m[2].trimmingCharacters(in: .whitespaces)))
                    matched = true
                    break
                }
            }
            if !matched, let m = firstMatch(maskPattern, in: line), let byte = Int(m[0]), let mask = UInt8(m[1], radix: 16) {
                labels.append(CodingLabel(id: "t\(byte).m\(mask)", byte: byte, mask: mask, name: m[2].trimmingCharacters(in: .whitespaces)))
            }
        }
        return labels
    }

    private static func firstMatch(_ pattern: String, in text: String) -> [String]? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return nil }
        let range = NSRange(text.startIndex..., in: text)
        guard let match = regex.firstMatch(in: text, options: [], range: range), match.numberOfRanges >= 4 else { return nil }
        return (1..<match.numberOfRanges).compactMap { i in
            Range(match.range(at: i), in: text).map { String(text[$0]) }
        }
    }

    public static func exportData(_ packs: [LabelPack]) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(BundleFile(packs: packs))
    }
}

/// A label together with the pack it came from.
public struct ResolvedLabel: Hashable, Sendable, Identifiable {
    public var label: CodingLabel
    public var pack: LabelPack
    public var id: String { pack.id + "/" + label.id }
}

/// vibesODB2 module definition format (MIT): `{platform, chassis_codes, module_address, tx_header,
/// expected_byte_length, features:[{id, category, byte, bit, name, description, prerequisites}]}`.
enum VibesDefinition {
    struct File: Decodable {
        var platform: String?
        var chassis_codes: [String]?
        var module_address: String?
        var tx_header: String?
        var expected_byte_length: Int?
        var features: [Feature]
    }

    struct Feature: Decodable {
        var id: String
        var category: String?
        var byte: Int
        var bit: Int
        var name: String
        var description: String?
        var prerequisites: String?
    }

    static func pack(from data: Data, userCreated: Bool, id: String? = nil, title: String? = nil) -> LabelPack? {
        guard let file = try? JSONDecoder().decode(File.self, from: data), !file.features.isEmpty else { return nil }
        let address = file.module_address.flatMap { Hex.number($0) }.map { UInt8(truncatingIfNeeded: $0) }
        let request = file.tx_header.flatMap { Hex.number($0) }
        let unitName = address.flatMap { ControlUnitCatalog.descriptor(address: $0)?.name } ?? "Control unit"
        let labels = file.features.map {
            CodingLabel(id: $0.id, byte: $0.byte, bit: $0.bit, name: $0.name, detail: $0.description,
                        category: $0.category, prerequisites: $0.prerequisites)
        }
        return LabelPack(
            id: id ?? "user.\(UUID().uuidString)",
            title: title ?? "\(file.platform ?? "VAG") \(unitName)",
            platform: file.platform,
            chassisCodes: file.chassis_codes,
            address: address,
            requestID: request,
            codingLength: file.expected_byte_length,
            source: userCreated ? "Imported (vibesODB2 format)" : "vibesODB2 community definitions",
            license: "MIT",
            verified: false,
            userCreated: userCreated,
            labels: labels)
    }
}
