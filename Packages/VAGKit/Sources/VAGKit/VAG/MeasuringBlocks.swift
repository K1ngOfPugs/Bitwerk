import Foundation

/// One decoded value of a KWP measuring block (group reading).
public struct MeasuringValue: Hashable, Sendable {
    public var formula: UInt8
    public var a: UInt8
    public var b: UInt8
    public var value: Double?
    public var text: String
    public var unit: String

    public var display: String {
        unit.isEmpty ? text : "\(text) \(unit)"
    }
}

/// Decodes VAG measuring blocks: triplets of `<formula> <a> <b>`.
public enum MeasuringBlockDecoder {
    public static func decode(_ data: [UInt8]) -> [MeasuringValue] {
        var values: [MeasuringValue] = []
        var i = 0
        while i < data.count {
            let formula = data[i]
            // Variable length ASCII text: <type> <len> <chars...>
            if formula == 0x3F || formula == 0x5F, i + 1 < data.count {
                let length = Int(data[i + 1])
                let start = i + 2
                if length > 0, start + length <= data.count {
                    let chars = Array(data[start..<(start + length)]).asciiString
                    values.append(MeasuringValue(formula: formula, a: data[i + 1], b: 0, value: nil, text: chars, unit: ""))
                    i = start + length
                    continue
                }
            }
            guard i + 2 < data.count else { break }
            values.append(decodeValue(formula: formula, a: data[i + 1], b: data[i + 2]))
            i += 3
        }
        return values
    }

    public static func decodeValue(formula: UInt8, a: UInt8, b: UInt8) -> MeasuringValue {
        let A = Double(a), B = Double(b)
        func number(_ v: Double, _ unit: String, decimals: Int = 1) -> MeasuringValue {
            MeasuringValue(formula: formula, a: a, b: b, value: v, text: format(v, decimals: decimals), unit: unit)
        }
        func text(_ t: String, _ unit: String = "") -> MeasuringValue {
            MeasuringValue(formula: formula, a: a, b: b, value: nil, text: t, unit: unit)
        }
        switch formula {
        case 0x01: return number(A * B / 5, "rpm", decimals: 0)
        case 0x02: return number(A * 0.002 * B, "%")
        case 0x03: return number(0.002 * A * B, "°")
        case 0x04: return number((B - 127) * 0.01 * A, "° ATDC")
        case 0x05: return number(A * (B - 100) * 0.1, "°C")
        case 0x06: return number(0.001 * A * B, "V", decimals: 2)
        case 0x07: return number(0.01 * A * B, "km/h", decimals: 0)
        case 0x08: return number(0.1 * A * B, "", decimals: 1)
        case 0x0F: return number(0.01 * A * B, "ms", decimals: 2)
        case 0x10:
            return text(String(b, radix: 2).leftPad(8) + " / " + String(a, radix: 2).leftPad(8), "bin")
        case 0x11:
            return text(String(UnicodeScalar(a)) + String(UnicodeScalar(b)))
        case 0x12: return number(0.04 * A * B, "mbar", decimals: 0)
        case 0x13: return number(0.01 * A * B, "l", decimals: 2)
        case 0x15: return number(0.001 * A * B, "V", decimals: 3)
        case 0x16: return number(0.001 * A * B, "ms", decimals: 3)
        case 0x17: return number(B / 256 * A, "%")
        case 0x1A: return number(B - A, "°C", decimals: 0)
        case 0x21: return number(A == 0 ? 100 * B : 100 * B / A, "%")
        case 0x22: return number((B - 128) * 0.01 * A, "kW")
        case 0x23: return number(0.01 * A * B, "l/h", decimals: 2)
        case 0x24: return number(A * 2560 + B * 10, "km", decimals: 0)
        case 0x25: return text((UInt16(a) << 8 | UInt16(b)).hex(4), "hex")
        case 0x31: return number(B / 4 * A * 0.1, "mg/h")
        case 0x36: return number(A * 256 + B, "", decimals: 0)
        case 0x37: return number(A * B / 200, "s", decimals: 2)
        default:
            return text("\(a.hex(2)) \(b.hex(2))", "raw")
        }
    }

    static func format(_ v: Double, decimals: Int) -> String {
        if decimals == 0 { return String(Int(v.rounded())) }
        let factor = pow(10.0, Double(decimals))
        let rounded = (v * factor).rounded() / factor
        var s = String(rounded)
        if let dot = s.firstIndex(of: ".") {
            let fraction = s[s.index(after: dot)...]
            if fraction.count < decimals { s += String(repeating: "0", count: decimals - fraction.count) }
        }
        return s
    }
}

extension String {
    func leftPad(_ width: Int, with pad: Character = "0") -> String {
        count >= width ? self : String(repeating: pad, count: width - count) + self
    }
}
