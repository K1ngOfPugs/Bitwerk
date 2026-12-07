import Foundation

public extension FixedWidthInteger {
    /// Upper-case hexadecimal, zero padded to `width` digits.
    func hex(_ width: Int) -> String {
        let text = String(self, radix: 16, uppercase: true)
        return text.count >= width ? text : String(repeating: "0", count: width - text.count) + text
    }

    /// Big-endian byte representation of the integer.
    var bigEndianBytes: [UInt8] {
        let size = MemoryLayout<Self>.size
        return (0..<size).map { UInt8(truncatingIfNeeded: self >> ((size - 1 - $0) * 8)) }
    }

    /// Little-endian byte representation of the integer.
    var littleEndianBytes: [UInt8] {
        let size = MemoryLayout<Self>.size
        return (0..<size).map { UInt8(truncatingIfNeeded: self >> ($0 * 8)) }
    }
}

public extension Array where Element == UInt8 {
    /// `22 F1 90`
    var hexString: String { map { $0.hex(2) }.joined(separator: " ") }

    /// `22F190`
    var hexCompact: String { map { $0.hex(2) }.joined() }

    /// Big-endian unsigned integer of up to 8 bytes.
    var bigEndianValue: UInt64 {
        reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
    }

    /// Printable ASCII with non printable characters removed and whitespace trimmed.
    var asciiString: String {
        let scalars = self.compactMap { byte -> Character? in
            (0x20...0x7E).contains(byte) ? Character(UnicodeScalar(byte)) : nil
        }
        return String(scalars).trimmingCharacters(in: .whitespaces)
    }
}

public enum Hex {
    /// Parses hex text such as `22 F1 90`, `22F190`, `0x22,0xF1` or `22-F1-90`.
    /// Returns nil for odd digit counts or invalid characters.
    public static func bytes(_ text: String) -> [UInt8]? {
        var cleaned = text
        if cleaned.lowercased().contains("0x") {
            cleaned = cleaned.replacingOccurrences(of: "0x", with: " ")
                .replacingOccurrences(of: "0X", with: " ")
        }
        var out: [UInt8] = []
        out.reserveCapacity(cleaned.count / 2)
        var high: UInt8?
        for scalar in cleaned.unicodeScalars {
            let value: UInt8
            switch scalar {
            case "0"..."9": value = UInt8(scalar.value - 48)
            case "a"..."f": value = UInt8(scalar.value - 87)
            case "A"..."F": value = UInt8(scalar.value - 55)
            case " ", "\t", "\n", "\r", ":", "-", ",", "_", ";", ".": continue
            default: return nil
            }
            if let h = high {
                out.append(h << 4 | value)
                high = nil
            } else {
                high = value
            }
        }
        return high == nil ? out : nil
    }

    /// Parses a hexadecimal number like `0x7E0`, `7E0` or `$7E0`.
    public static func number(_ text: String) -> UInt32? {
        var t = text.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        if t.hasPrefix("0X") { t.removeFirst(2) }
        if t.hasPrefix("$") { t.removeFirst() }
        guard !t.isEmpty, t.count <= 8 else { return nil }
        return UInt32(t, radix: 16)
    }
}

public extension UInt8 {
    /// `0010 1010`
    var binaryString: String {
        let raw = String(self, radix: 2)
        let padded = String(repeating: "0", count: 8 - raw.count) + raw
        return String(padded.prefix(4)) + " " + String(padded.suffix(4))
    }
}
