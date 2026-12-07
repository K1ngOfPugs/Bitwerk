import Foundation

/// A long coding value: the raw bytes of DID 0x0600 (UDS) or the coding block (KWP2000).
/// Byte 0 is the first byte; bit 0 is the least significant bit (VCDS / OBDeleven numbering).
public struct LongCoding: Hashable, Codable, Sendable, CustomStringConvertible {
    public var bytes: [UInt8]

    public init(_ bytes: [UInt8]) {
        self.bytes = bytes
    }

    /// Parses hex text in any common format (`0A1B`, `0A 1B`, `0x0A,0x1B`).
    public init?(hex text: String) {
        guard let parsed = Hex.bytes(text), !parsed.isEmpty else { return nil }
        bytes = parsed
    }

    public var count: Int { bytes.count }
    public var isEmpty: Bool { bytes.isEmpty }

    /// Upper-case hex without separators, the form OBDeleven/VCDS show and accept.
    public var hex: String { bytes.hexCompact }
    public var description: String { hex }

    /// Hex with a space between bytes.
    public var spacedHex: String { bytes.hexString }

    public subscript(byte index: Int) -> UInt8 {
        get { index >= 0 && index < bytes.count ? bytes[index] : 0 }
        set { if index >= 0 && index < bytes.count { bytes[index] = newValue } }
    }

    public func bit(_ byte: Int, _ bit: Int) -> Bool {
        guard (0..<8).contains(bit) else { return false }
        return self[byte: byte] & (UInt8(1) << UInt8(bit)) != 0
    }

    public mutating func setBit(_ byte: Int, _ bit: Int, _ on: Bool) {
        guard byte >= 0, byte < bytes.count, (0..<8).contains(bit) else { return }
        let mask = UInt8(1) << UInt8(bit)
        if on { bytes[byte] |= mask } else { bytes[byte] &= ~mask }
    }

    public mutating func toggleBit(_ byte: Int, _ bit: Int) {
        setBit(byte, bit, !self.bit(byte, bit))
    }

    /// Masked raw value of a multi-bit field (not shifted), as VCDS label files list them.
    public func field(_ byte: Int, mask: UInt8) -> UInt8 {
        self[byte: byte] & mask
    }

    /// Sets the masked bits of a field to `value` (raw, not shifted; bits outside the mask are ignored).
    public mutating func setField(_ byte: Int, mask: UInt8, value: UInt8) {
        guard byte >= 0, byte < bytes.count else { return }
        bytes[byte] = (bytes[byte] & ~mask) | (value & mask)
    }

    /// Every bit that differs from `other` (compared over the common length; extra bytes count as zero).
    public func changes(to other: LongCoding) -> [CodingChange] {
        var out: [CodingChange] = []
        let n = max(count, other.count)
        for byte in 0..<n {
            let a = self[byte: byte], b = other[byte: byte]
            guard a != b else { continue }
            for bit in 0..<8 {
                let mask = UInt8(1) << UInt8(bit)
                if a & mask != b & mask {
                    out.append(CodingChange(byte: byte, bit: bit, from: a & mask != 0, to: b & mask != 0))
                }
            }
        }
        return out
    }

    /// Indices of bytes that differ from `other`.
    public func changedBytes(to other: LongCoding) -> [Int] {
        (0..<max(count, other.count)).filter { self[byte: $0] != other[byte: $0] }
    }
}

/// One changed bit between two codings.
public struct CodingChange: Hashable, Sendable, Identifiable {
    public var byte: Int
    public var bit: Int
    public var from: Bool
    public var to: Bool

    public var id: String { "\(byte).\(bit)" }

    public init(byte: Int, bit: Int, from: Bool, to: Bool) {
        self.byte = byte
        self.bit = bit
        self.from = from
        self.to = to
    }

    /// "Byte 11 · Bit 2"
    public var position: String { "Byte \(String(byte).leftPad(2)) · Bit \(bit)" }
}

/// Coding comparison table (port of obd-tools "Coding Compare" / "Hex to Binary").
public enum CodingCompare {
    public struct Row: Hashable, Sendable, Identifiable {
        public var byte: Int
        public var left: UInt8
        public var right: UInt8?
        public var id: Int { byte }
        public var differs: Bool { right.map { $0 != left } ?? false }

        /// Bits 7…0, true where the two values differ.
        public var differingBits: [Bool] {
            guard let right else { return Array(repeating: false, count: 8) }
            return (0..<8).reversed().map { ((left ^ right) >> UInt8($0)) & 1 == 1 }
        }
    }

    /// Compares two hex values byte by byte. Both must be valid hex; the shorter one is padded
    /// with zero bytes so every byte is shown.
    public static func compare(_ a: String, _ b: String, onlyDifferences: Bool = false) -> [Row]? {
        guard let left = Hex.bytes(a), let right = Hex.bytes(b) else { return nil }
        let n = max(left.count, right.count)
        var rows: [Row] = []
        for i in 0..<n {
            let l = i < left.count ? left[i] : 0
            let r = i < right.count ? right[i] : 0
            let row = Row(byte: i, left: l, right: r)
            if onlyDifferences && !row.differs { continue }
            rows.append(row)
        }
        return rows
    }

    /// Hex → binary table. `onlySetBytes` hides bytes equal to zero.
    public static func binaryTable(_ value: String, onlySetBytes: Bool = false) -> [Row]? {
        guard let bytes = Hex.bytes(value) else { return nil }
        return bytes.enumerated().compactMap { index, byte in
            if onlySetBytes && byte == 0 { return nil }
            return Row(byte: index, left: byte, right: nil)
        }
    }
}
