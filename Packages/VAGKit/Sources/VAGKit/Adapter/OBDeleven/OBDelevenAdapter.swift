import Foundation

/// Information the OBDeleven adapter reports about itself.
public struct OBDelevenDeviceInfo: Equatable, Sendable {
    public var generation: UInt8?
    public var firmwareVersion: String?
    public var serialNumber: String?
    public var cpuID: String?
    public var voltage: Double?

    public init(generation: UInt8? = nil, firmwareVersion: String? = nil, serialNumber: String? = nil, cpuID: String? = nil, voltage: Double? = nil) {
        self.generation = generation
        self.firmwareVersion = firmwareVersion
        self.serialNumber = serialNumber
        self.cpuID = cpuID
        self.voltage = voltage
    }

    public var generationName: String {
        switch generation {
        case 1: return "OBDeleven Gen 1"
        case 2: return "OBDeleven NextGen"
        case 3: return "OBDeleven 3 / Pro"
        case let g?: return "OBDeleven (gen \(g))"
        case nil: return "OBDeleven"
        }
    }
}

/// Command engine for the OBDeleven adapter: framing, one command in flight, ACK/pending handling.
public final class OBDelevenAdapter: @unchecked Sendable {

    public enum ReplyKind: Equatable, Sendable {
        case protocolSelect
        case request
        case ioctl
        case device(UInt8)

        func matches(_ reply: OBDelevenReply) -> Bool {
            switch (self, reply) {
            case (.protocolSelect, .protocolSelected): return true
            case (.request, .requestAccepted), (.request, .requestFailed), (.request, .response): return true
            case (.ioctl, .ioctl): return true
            case (.device(let op), .device(let opcode, _, _)): return op == opcode
            default: return false
            }
        }
    }

    /// What to do with a response payload while waiting for the final answer.
    public enum Disposition: Sendable {
        case final
        /// `7F xx 78` responsePending: keep waiting.
        case pending
        /// Not for this request (stale/unsolicited): keep waiting.
        case ignore
    }

    public struct Timing: Sendable {
        public var commandTimeout: TimeInterval = 5
        /// Each `7F xx 78` extends the wait by this much...
        public var pendingExtension: TimeInterval = 6
        /// ...up to this total.
        public var maxPendingTotal: TimeInterval = 90
        /// Pause after each exchange (the vendor app uses ~15 ms).
        public var interCommandDelay: TimeInterval = 0.012
        public init() {}
    }

    private struct Waiter {
        let id: UInt64
        let kind: ReplyKind
        let continuation: CheckedContinuation<OBDelevenReply, Error>
    }

    /// How commands are put on the wire.
    public enum WireForm: String, CaseIterable, Codable, Sendable {
        /// `0F` + key + XOR payload + CRC + `04` (what the vendor app sends; default).
        case framedScrambled
        /// `0F` + payload + CRC + `04` without the XOR key (newer vendor apps send UDS like this).
        case framedPlain
        /// Inner command bytes as they are (fallback for unusual firmware builds).
        case raw

        public var displayName: String {
            switch self {
            case .framedScrambled: return "Framed, scrambled"
            case .framedPlain: return "Framed, plain"
            case .raw: return "Raw"
            }
        }
    }

    public let link: ByteLink
    public var timing = Timing()
    public var log: DiagnosticLog?
    public var wireForm: WireForm = .framedScrambled
    /// Accept replies that arrive without `0F … 04` framing.
    public var acceptUnframedReplies = true

    private let lock = NSLock()
    private var deframer = OBDelevenDeframer()
    private var waiter: Waiter?
    private var inbox: [OBDelevenReply] = []
    private var waiterCounter: UInt64 = 0
    private var connected = true
    private let gate = AsyncSerialGate()

    public init(link: ByteLink, log: DiagnosticLog? = nil) {
        self.link = link
        self.log = log
        link.onReceive = { [weak self] bytes in self?.ingest(bytes) }
        link.onDisconnect = { [weak self] _ in self?.handleDisconnect() }
    }

    // MARK: Receive path

    /// Feeds raw bytes from the link. Thread safe.
    public func ingest(_ bytes: [UInt8]) {
        log?.add(.wire, "rx \(bytes.hexString)")
        lock.lock()
        let wasInFrame = deframer.isInFrame
        let frames = deframer.feed(bytes)
        lock.unlock()
        if frames.isEmpty, acceptUnframedReplies, !wasInFrame, Self.looksLikePlainReply(bytes) {
            log?.add(.rx, "< \(bytes.hexString) (unframed)")
            lock.lock(); deframer.reset(); lock.unlock()
            deliver(OBDelevenReply(payload: bytes))
            return
        }
        for body in frames {
            guard let payload = OBDelevenCodec.decode(frameBody: body) else { continue }
            let reply = OBDelevenReply(payload: payload)
            log?.add(.rx, "< \(payload.hexString)")
            deliver(reply)
        }
    }

    /// A notification without any framing byte that starts like a reply (`08 00 03`, `21 00 …`).
    static func looksLikePlainReply(_ bytes: [UInt8]) -> Bool {
        guard bytes.count >= 2, let first = bytes.first else { return false }
        guard !bytes.contains(OBDelevenCodec.frameStart), !bytes.contains(OBDelevenCodec.frameEnd) else { return false }
        let opcodes: Set<UInt8> = [0x08, 0x10, 0x11, 0x12, 0x15, 0x1C, 0x20, 0x21, 0x22]
        return opcodes.contains(first)
    }

    private func deliver(_ reply: OBDelevenReply) {
        lock.lock()
        if let w = waiter, w.kind.matches(reply) {
            waiter = nil
            lock.unlock()
            w.continuation.resume(returning: reply)
        } else {
            inbox.append(reply)
            if inbox.count > 32 { inbox.removeFirst(inbox.count - 32) }
            lock.unlock()
        }
    }

    private func handleDisconnect() {
        lock.lock()
        connected = false
        let w = waiter
        waiter = nil
        inbox.removeAll()
        deframer.reset()
        lock.unlock()
        w?.continuation.resume(throwing: DiagnosticError.notConnected)
    }

    private func clearInbox() {
        lock.lock()
        inbox.removeAll()
        lock.unlock()
    }

    private func nextWaiterID() -> UInt64 {
        lock.lock(); defer { lock.unlock() }
        waiterCounter &+= 1
        return waiterCounter
    }

    private func nextReply(_ kind: ReplyKind, timeout: TimeInterval) async throws -> OBDelevenReply {
        let id = nextWaiterID()

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<OBDelevenReply, Error>) in
                lock.lock()
                if !connected {
                    lock.unlock()
                    continuation.resume(throwing: DiagnosticError.notConnected)
                    return
                }
                if let index = inbox.firstIndex(where: { kind.matches($0) }) {
                    let reply = inbox.remove(at: index)
                    lock.unlock()
                    continuation.resume(returning: reply)
                    return
                }
                waiter = Waiter(id: id, kind: kind, continuation: continuation)
                lock.unlock()
                let nanos = UInt64(max(timeout, 0.01) * 1_000_000_000)
                Task { [weak self] in
                    try? await Task.sleep(nanoseconds: nanos)
                    self?.failWaiter(id: id, error: .timeout)
                }
            }
        } onCancel: { [weak self] in
            self?.failWaiter(id: id, error: .cancelled)
        }
    }

    private func failWaiter(id: UInt64, error: DiagnosticError) {
        lock.lock()
        guard let w = waiter, w.id == id else {
            lock.unlock()
            return
        }
        waiter = nil
        lock.unlock()
        w.continuation.resume(throwing: error)
    }

    // MARK: Send path

    private func write(_ payload: [UInt8]) async throws {
        log?.add(.tx, "> \(payload.hexString)")
        let wire: [UInt8]
        switch wireForm {
        case .framedScrambled: wire = OBDelevenCodec.encode(payload, scrambled: true)
        case .framedPlain: wire = OBDelevenCodec.encode(payload, scrambled: false)
        case .raw: wire = payload
        }
        log?.add(.wire, "tx \(wire.hexString)")
        try await link.write(wire)
    }

    /// Finds a wire form the adapter answers to by sending the read-only generation query (`08`)
    /// in each form. Leaves `wireForm` set to the first that works and returns it.
    public func probeWireForm(preferred: WireForm? = nil, timeout: TimeInterval = 1.5) async -> WireForm? {
        var order = WireForm.allCases
        if let preferred, let i = order.firstIndex(of: preferred) {
            order.remove(at: i)
            order.insert(preferred, at: 0)
        }
        for form in order {
            wireForm = form
            log?.add(.info, "Trying wire form: \(form.displayName)")
            if let reply = try? await command([OBDelevenCommand.readGeneration], expect: .device(OBDelevenCommand.readGeneration), timeout: timeout),
               case .device(_, 0, let data) = reply, data.first.map({ (1...9).contains($0) }) == true {
                log?.add(.info, "Adapter answers (\(form.displayName)), generation \(data[0])")
                return form
            }
        }
        wireForm = order.first ?? .framedScrambled
        return nil
    }

    /// Re-arms the engine after a reconnect.
    public func resetConnectionState() {
        lock.lock()
        connected = true
        inbox.removeAll()
        deframer.reset()
        lock.unlock()
    }

    /// Sends a single-reply command (`20`, `22`, device opcodes).
    public func command(_ payload: [UInt8], expect kind: ReplyKind, timeout: TimeInterval? = nil) async throws -> OBDelevenReply {
        try await gate.run {
            clearInbox()
            try await write(payload)
            let reply = try await nextReply(kind, timeout: timeout ?? timing.commandTimeout)
            try? await Delay.sleep(seconds: timing.interCommandDelay)
            return reply
        }
    }

    /// Sends `21 <len> <data>` and waits for the final response, skipping the bare ACK and any
    /// `responsePending` answers as decided by `classify`.
    public func request(_ data: [UInt8], timeout: TimeInterval? = nil,
                        classify: @escaping ([UInt8]) -> Disposition) async throws -> [UInt8] {
        try await gate.run {
            clearInbox()
            try await write(OBDelevenCommand.request(data))
            let start = Date()
            var deadline = start.addingTimeInterval(timeout ?? timing.commandTimeout)
            while true {
                let remaining = deadline.timeIntervalSinceNow
                guard remaining > 0 else { throw DiagnosticError.timeout }
                let reply = try await nextReply(.request, timeout: remaining)
                switch reply {
                case .requestAccepted:
                    continue
                case .requestFailed(let status):
                    throw DiagnosticError.adapter(code: status)
                case .response(let status, let payload):
                    if status != 0 { throw DiagnosticError.adapter(code: status) }
                    switch classify(payload) {
                    case .final:
                        try? await Delay.sleep(seconds: timing.interCommandDelay)
                        return payload
                    case .pending:
                        log?.add(.info, "response pending, waiting…")
                        let extended = Date().addingTimeInterval(timing.pendingExtension)
                        let cap = start.addingTimeInterval(timing.maxPendingTotal)
                        deadline = min(max(deadline, extended), cap)
                    case .ignore:
                        log?.add(.warning, "ignored unrelated response \(payload.hexString)")
                    }
                default:
                    continue
                }
            }
        }
    }

    // MARK: Convenience

    public func selectProtocol(_ proto: OBDelevenBusProtocol) async throws {
        let reply = try await command(OBDelevenCommand.selectProtocol(proto), expect: .protocolSelect)
        if case .protocolSelected(let status) = reply, status != 0 {
            throw DiagnosticError.adapter(code: status)
        }
    }

    public func ioctl(_ payload: [UInt8], timeout: TimeInterval? = nil) async throws -> [UInt8] {
        let reply = try await command(payload, expect: .ioctl, timeout: timeout)
        guard case .ioctl(let status, let data) = reply else { throw DiagnosticError.invalidResponse(reply.payloadDescription) }
        if status != 0 { throw DiagnosticError.adapter(code: status) }
        return data
    }

    /// Read-only device query (generation, version, serial, voltage...).
    public func deviceQuery(_ opcode: UInt8, timeout: TimeInterval = 2.5) async throws -> [UInt8] {
        guard OBDelevenCommand.safeDeviceOpcodes.contains(opcode) else {
            throw DiagnosticError.unsupported("device opcode \(opcode.hex(2)) is not allowed")
        }
        let reply = try await command([opcode], expect: .device(opcode), timeout: timeout)
        guard case .device(_, let status, let data) = reply else { throw DiagnosticError.invalidResponse(reply.payloadDescription) }
        if status != 0 { throw DiagnosticError.adapter(code: status) }
        return data
    }

    public func readGeneration() async throws -> UInt8 {
        let data = try await deviceQuery(OBDelevenCommand.readGeneration)
        guard let gen = data.first else { throw DiagnosticError.invalidResponse("empty generation") }
        return gen
    }

    /// Adapter supply voltage (= vehicle battery at the OBD port) in volts.
    public func readVoltage() async throws -> Double {
        let data = try await deviceQuery(OBDelevenCommand.readVoltage)
        guard data.count >= 2 else { throw DiagnosticError.invalidResponse("voltage \(data.hexString)") }
        return Double(data[0]) + Double(data[1]) / 100.0
    }

    /// Reads everything the adapter is willing to say about itself; individual failures are tolerated.
    public func readDeviceInfo() async -> OBDelevenDeviceInfo {
        var info = OBDelevenDeviceInfo()
        info.generation = try? await readGeneration()
        if let full = try? await deviceQuery(OBDelevenCommand.readFullVersion), !full.asciiString.isEmpty {
            info.firmwareVersion = full.asciiString
        } else if let version = try? await deviceQuery(OBDelevenCommand.readVersion), version.count >= 2 {
            let printable = version.asciiString
            if printable.count >= 2 && version.allSatisfy({ (0x20...0x7E).contains($0) }) {
                info.firmwareVersion = printable
            } else {
                let major = Int(version[1]) << 8 | Int(version[0])
                let minor = version.count >= 4 ? (Int(version[3]) << 8 | Int(version[2])) : 0
                info.firmwareVersion = "\(major).\(minor)"
            }
        }
        if let serial = try? await deviceQuery(OBDelevenCommand.readSerialNumber) {
            info.serialNumber = serial.asciiString.isEmpty ? serial.hexCompact : serial.asciiString
        }
        info.voltage = try? await readVoltage()
        return info
    }
}
