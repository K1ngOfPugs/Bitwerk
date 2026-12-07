import Foundation

/// Wire format of the OBDeleven adapter (2nd generation BLE and Pro 3; also 1st gen classic).
///
/// A command payload `P` is sent as
///
///     0F  escape( K, P[0]^K0, P[1]^K1, ..., crcLo, crcHi )  04
///
/// where `K` is a random key with bit 7 set and `K(n+1) = ror(K(n), 1)`; the CRC is
/// CRC-16/XMODEM over the scrambled bytes (including the key) appended low byte first;
/// `04`, `05` and `0F` inside the frame are escaped with a leading `05`.
/// Replies use the same framing; the CRC of replies is not verified (the vendor app ignores it).
public enum OBDelevenCodec {
    public static let frameStart: UInt8 = 0x0F
    public static let frameEnd: UInt8 = 0x04
    public static let escapeByte: UInt8 = 0x05

    @inline(__always)
    public static func rotateRight(_ key: UInt8) -> UInt8 {
        (key >> 1) | (key << 7)
    }

    /// Returns `[key] + payload XOR rotating key`.
    public static func scramble(_ payload: [UInt8], key: UInt8) -> [UInt8] {
        var k = key | 0x80
        var out: [UInt8] = [k]
        out.reserveCapacity(payload.count + 1)
        for byte in payload {
            out.append(byte ^ k)
            k = rotateRight(k)
        }
        return out
    }

    /// Inverse of `scramble`. If the first byte has no bit 7 the body is returned unchanged
    /// (plain, unscrambled frame).
    public static func descramble(_ body: [UInt8]) -> [UInt8] {
        guard let first = body.first, first & 0x80 != 0 else { return body }
        var k = first
        var out: [UInt8] = []
        out.reserveCapacity(body.count - 1)
        for byte in body.dropFirst() {
            out.append(byte ^ k)
            k = rotateRight(k)
        }
        return out
    }

    /// `0F` + escaped body + `04`.
    public static func wrap(_ body: [UInt8]) -> [UInt8] {
        var wire: [UInt8] = [frameStart]
        wire.reserveCapacity(body.count + 6)
        for byte in body {
            if byte == frameEnd || byte == escapeByte || byte == frameStart {
                wire.append(escapeByte)
            }
            wire.append(byte)
        }
        wire.append(frameEnd)
        return wire
    }

    /// Builds the wire bytes for a command payload.
    public static func encode(_ payload: [UInt8], key: UInt8? = nil, scrambled: Bool = true) -> [UInt8] {
        var body: [UInt8]
        if scrambled {
            body = scramble(payload, key: key ?? (UInt8.random(in: 0...0x7F) | 0x80))
        } else {
            body = payload
        }
        let crc = CRC16.xmodem(body)
        body.append(UInt8(crc & 0xFF))
        body.append(UInt8(crc >> 8))
        return wrap(body)
    }

    /// Unescaped frame body (between `0F` and `04`) to plain payload: drops the 2 CRC bytes and
    /// descrambles. Returns nil when the frame is too short to hold anything.
    public static func decode(frameBody: [UInt8]) -> [UInt8]? {
        guard frameBody.count >= 3 else { return nil }
        let body = Array(frameBody.dropLast(2))
        let payload = descramble(body)
        return payload.isEmpty ? nil : payload
    }

    /// True if the CRC of an unescaped frame body is valid (diagnostic aid only).
    public static func crcIsValid(frameBody: [UInt8]) -> Bool {
        guard frameBody.count >= 3 else { return false }
        let body = frameBody.dropLast(2)
        let crc = CRC16.xmodem(body)
        return frameBody[frameBody.count - 2] == UInt8(crc & 0xFF) && frameBody[frameBody.count - 1] == UInt8(crc >> 8)
    }
}

/// Reassembles `0F ... 04` frames from an arbitrarily chunked byte stream.
public struct OBDelevenDeframer {
    private var buffer: [UInt8] = []
    private var inFrame = false
    private var escaping = false
    public private(set) var discardedBytes = 0

    public init() {}

    /// True while a frame has started (`0F`) but not ended (`04`).
    public var isInFrame: Bool { inFrame }

    public mutating func reset() {
        buffer.removeAll(keepingCapacity: true)
        inFrame = false
        escaping = false
    }

    /// Feeds raw bytes and returns every completed (unescaped) frame body.
    public mutating func feed<C: Sequence>(_ bytes: C) -> [[UInt8]] where C.Element == UInt8 {
        var frames: [[UInt8]] = []
        for byte in bytes {
            if escaping {
                escaping = false
                if inFrame { buffer.append(byte) } else { discardedBytes += 1 }
                continue
            }
            switch byte {
            case OBDelevenCodec.frameStart:
                if inFrame && !buffer.isEmpty { discardedBytes += buffer.count }
                buffer.removeAll(keepingCapacity: true)
                inFrame = true
            case OBDelevenCodec.frameEnd:
                if inFrame { frames.append(buffer) } else { discardedBytes += 1 }
                buffer.removeAll(keepingCapacity: true)
                inFrame = false
            case OBDelevenCodec.escapeByte:
                escaping = true
            default:
                if inFrame { buffer.append(byte) } else { discardedBytes += 1 }
            }
        }
        return frames
    }
}

/// Inner reply of the OBDeleven command protocol (after deframing).
public enum OBDelevenReply: Equatable, Sendable {
    /// `20 ss`
    case protocolSelected(status: UInt8)
    /// Bare `21 00`: the request is on the bus, the answer follows in its own frame.
    case requestAccepted
    /// `21 ss` with ss != 0 and no length: the request failed (01 = timeout, FE = not connected).
    case requestFailed(status: UInt8)
    /// `21 ss LL LL data`
    case response(status: UInt8, data: [UInt8])
    /// `22 ss data`
    case ioctl(status: UInt8, data: [UInt8])
    /// `<opcode> ss data` for device level commands (08 generation, 10 version, ...)
    case device(opcode: UInt8, status: UInt8, data: [UInt8])
    case unknown([UInt8])

    public init(payload p: [UInt8]) {
        guard let op = p.first else {
            self = .unknown(p)
            return
        }
        switch op {
        case 0x20:
            self = p.count >= 2 ? .protocolSelected(status: p[1]) : .unknown(p)
        case 0x21:
            guard p.count >= 2 else {
                self = .unknown(p)
                return
            }
            let status = p[1]
            if p.count < 4 {
                self = status == 0 ? .requestAccepted : .requestFailed(status: status)
                return
            }
            let length = Int(p[2]) | (Int(p[3]) << 8)
            let end = min(p.count, 4 + length)
            let data = Array(p[4..<end])
            if status != 0 && data.isEmpty {
                self = .requestFailed(status: status)
            } else {
                self = .response(status: status, data: data)
            }
        case 0x22:
            self = .ioctl(status: p.count >= 2 ? p[1] : 0xFF, data: Array(p.dropFirst(2)))
        default:
            if p.count >= 2 {
                self = .device(opcode: op, status: p[1], data: Array(p.dropFirst(2)))
            } else {
                self = .device(opcode: op, status: 0, data: [])
            }
        }
    }

    public var payloadDescription: String {
        switch self {
        case .protocolSelected(let s): return "20 \(s.hex(2))"
        case .requestAccepted: return "21 00 (ack)"
        case .requestFailed(let s): return "21 \(s.hex(2)) (failed)"
        case .response(let s, let d): return "21 \(s.hex(2)) [\(d.count)] \(d.hexString)"
        case .ioctl(let s, let d): return "22 \(s.hex(2)) \(d.hexString)"
        case .device(let op, let s, let d): return "\(op.hex(2)) \(s.hex(2)) \(d.hexString)"
        case .unknown(let b): return "?? \(b.hexString)"
        }
    }
}

/// Transport protocol ids for command `20 pp`.
public enum OBDelevenBusProtocol: UInt8, Sendable {
    case none = 0x00
    case can = 0x01
    case isoTP = 0x02
    case tp20 = 0x03
    case tp16 = 0x04
    case kLine = 0x05
    case isoTPOBD2 = 0x06
}

/// Builders for inner command payloads.
public enum OBDelevenCommand {
    public static func selectProtocol(_ p: OBDelevenBusProtocol) -> [UInt8] { [0x20, p.rawValue] }

    /// `22 00 <id LE32>` receive filter (ECU response id).
    public static func setReceiveID(_ id: UInt32, extended: Bool = false) -> [UInt8] {
        [0x22, 0x00] + canID(id, extended: extended)
    }

    /// `22 01 <id LE32>` transmit id (ECU request id).
    public static func setTransmitID(_ id: UInt32, extended: Bool = false) -> [UInt8] {
        [0x22, 0x01] + canID(id, extended: extended)
    }

    /// `22 00 <addr>`: VW logical address for TP2.0 (the adapter opens the channel).
    public static func setLogicalAddress(_ address: UInt8) -> [UInt8] { [0x22, 0x00, address] }

    /// `21 <len LE16> <payload>`
    public static func request(_ payload: [UInt8]) -> [UInt8] {
        let n = payload.count
        return [0x21, UInt8(n & 0xFF), UInt8((n >> 8) & 0xFF)] + payload
    }

    /// CAN ids are little-endian 32 bit; 29-bit ids set bit 31.
    public static func canID(_ id: UInt32, extended: Bool) -> [UInt8] {
        let value = extended ? (id | 0x8000_0000) : id
        return value.littleEndianBytes
    }

    public static let readGeneration: UInt8 = 0x08
    public static let readVersion: UInt8 = 0x10
    public static let readSerialNumber: UInt8 = 0x11
    public static let readCPUID: UInt8 = 0x12
    public static let readVoltage: UInt8 = 0x15
    public static let readFullVersion: UInt8 = 0x1C

    /// Device opcodes that are safe to send (read only). Anything that writes adapter
    /// configuration or firmware is deliberately absent from this app.
    public static let safeDeviceOpcodes: Set<UInt8> = [0x08, 0x10, 0x11, 0x12, 0x15, 0x1C]
}
