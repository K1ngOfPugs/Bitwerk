import Foundation

/// KWP2000 client for VW control units on TP2.0 (PQ platform).
public final class KWP2000Client: @unchecked Sendable {
    public let interface: DiagnosticInterface
    public let address: ECUAddress
    public var defaultTimeout: TimeInterval = 5

    public init(interface: DiagnosticInterface, address: ECUAddress) {
        self.interface = interface
        self.address = address
    }

    @discardableResult
    public func request(_ req: [UInt8], timeout: TimeInterval? = nil) async throws -> [UInt8] {
        guard let service = req.first else { throw DiagnosticError.invalidResponse("empty request") }
        try await interface.select(address)
        var retries = 0
        var reopened = false
        while true {
            let resp: [UInt8]
            do {
                resp = try await interface.transceive(req, timeout: timeout ?? defaultTimeout)
            } catch let error as DiagnosticError {
                // TP2.0 channels close after a few idle seconds; open it again once.
                guard case .adapter = error, !reopened else { throw error }
                reopened = true
                try await interface.select(address)
                if req.first != 0x10 {
                    _ = try? await interface.transceive([0x10, 0x89], timeout: 3)
                }
                continue
            }
            if resp.first == 0x7F {
                let code = NegativeResponseCode(resp.count > 2 ? resp[2] : 0x10)
                if (code == .busyRepeatRequest || code == .routineNotComplete) && retries < 3 {
                    retries += 1
                    try await Delay.sleep(seconds: 0.5)
                    continue
                }
                throw DiagnosticError.negativeResponse(service: service, code: code)
            }
            guard resp.first == service &+ 0x40 else { throw DiagnosticError.invalidResponse(resp.hexString) }
            return resp
        }
    }

    /// `10 89` VW diagnostic session.
    public func startSession(_ session: UInt8 = 0x89) async throws {
        try await request([0x10, session])
    }

    public func testerPresent() async throws {
        try await request([0x3E], timeout: 2)
    }

    /// `1A <option>` raw identification block.
    public func readECUIdentification(_ option: UInt8) async throws -> [UInt8] {
        let resp = try await request([0x1A, option])
        guard resp.count >= 2 else { throw DiagnosticError.invalidResponse(resp.hexString) }
        return Array(resp.dropFirst(2))
    }

    /// `1A 9B` VW identification: part number, software version, coding, workshop code, component.
    public func readIdentification() async throws -> KWPIdentification {
        KWPIdentification(block: try await readECUIdentification(0x9B))
    }

    /// `18 02 FF 00` all stored DTCs.
    public func readDTCs() async throws -> [KWPDTC] {
        let resp = try await request([0x18, 0x02, 0xFF, 0x00], timeout: 8)
        guard resp.count >= 2 else { return [] }
        var out: [KWPDTC] = []
        var index = 2
        while index + 3 <= resp.count {
            let code = UInt16(resp[index]) << 8 | UInt16(resp[index + 1])
            let status = resp[index + 2]
            if code != 0xFFFF || status != 0xFF {
                out.append(KWPDTC(code: code, status: status))
            }
            index += 3
        }
        return out
    }

    /// `14 FF 00` clears fault memory.
    public func clearDTCs() async throws {
        try await request([0x14, 0xFF, 0x00], timeout: 10)
    }

    /// `21 <group>` measuring block (readDataByLocalIdentifier).
    public func readMeasuringBlock(_ group: UInt8) async throws -> [MeasuringValue] {
        let resp = try await request([0x21, group])
        guard resp.count >= 2 else { return [] }
        return MeasuringBlockDecoder.decode(Array(resp.dropFirst(2)))
    }

    /// `27 <level>` / `27 <level+1> <key>` with the VAG login scheme (key = seed + code).
    public func securityAccess(code: UInt32, level: UInt8 = 0x01) async throws {
        let resp = try await request([0x27, level])
        let seed = Array(resp.dropFirst(2))
        if seed.isEmpty || seed.allSatisfy({ $0 == 0 }) { return }
        try await request([0x27, level &+ 1] + SecurityAccess.loginKey(seed: seed, code: code))
    }
}

/// Parsed `1A 9B` identification block.
public struct KWPIdentification: Hashable, Sendable {
    public var partNumber: String
    public var softwareVersion: String
    public var codingBlock: [UInt8]
    public var component: String
    public var raw: [UInt8]

    public init(block: [UInt8]) {
        raw = block
        func ascii(_ range: Range<Int>) -> String {
            guard range.lowerBound < block.count else { return "" }
            return Array(block[range.lowerBound..<min(range.upperBound, block.count)]).asciiString
        }
        partNumber = ascii(0..<12)
        softwareVersion = ascii(12..<16)
        if block.count > 16 {
            codingBlock = Array(block[16..<min(26, block.count)])
        } else {
            codingBlock = []
        }
        component = ascii(26..<block.count)
    }

    /// Raw coding value bytes (3 bytes) as found in the identification block.
    public var codingBytes: [UInt8] {
        guard codingBlock.count >= 5 else { return [] }
        return Array(codingBlock[2..<5])
    }

    /// Short coding shown as a decimal number (VW style, 7 digits).
    public var shortCoding: String? {
        let bytes = codingBytes
        guard bytes.count == 3 else { return nil }
        let value = Int(bytes[0]) << 16 | Int(bytes[1]) << 8 | Int(bytes[2])
        let text = String(value)
        return String(repeating: "0", count: max(0, 7 - text.count)) + text
    }

    /// Workshop code bytes (importer / equipment / WSC) as stored in the identification block.
    public var workshopBytes: [UInt8] {
        guard codingBlock.count >= 10 else { return [] }
        return Array(codingBlock[5..<10])
    }
}

/// VAG 5 digit fault code read over KWP2000.
public struct KWPDTC: Hashable, Sendable {
    public var code: UInt16
    public var status: UInt8

    public init(code: UInt16, status: UInt8) {
        self.code = code
        self.status = status
    }

    /// `01314`
    public var vagCode: String {
        let text = String(code)
        return String(repeating: "0", count: max(0, 5 - text.count)) + text
    }

    /// SAE equivalent for VAG codes 16384–17383 (P0xxx) and 17408–18407 (P1xxx), nil otherwise.
    public var saeCode: String? {
        let c = Int(code)
        if (16384...17383).contains(c) {
            let n = String(c - 16384)
            return "P" + String(repeating: "0", count: max(0, 4 - n.count)) + n
        }
        if (17408...18407).contains(c) {
            let n = String(c - 17408)
            return "P1" + String(repeating: "0", count: max(0, 3 - n.count)) + n
        }
        return nil
    }

    /// Fault symptom code (lower 7 bits of the status byte).
    public var symptom: UInt8 { status & 0x7F }
    /// Intermittent / sporadic flag.
    public var isIntermittent: Bool { status & 0x80 != 0 }
}
