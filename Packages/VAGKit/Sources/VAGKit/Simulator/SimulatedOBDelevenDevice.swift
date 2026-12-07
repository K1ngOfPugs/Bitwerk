import Foundation

/// Simulates an OBDeleven adapter plugged into a `VirtualCar`: it speaks the real framed and
/// scrambled wire protocol, so demo mode and the tests exercise the same code paths as a real
/// adapter does.
public final class SimulatedOBDelevenDevice: @unchecked Sendable {
    public let car: VirtualCar
    public var generation: UInt8 = 3
    public var serialNumber = "BWSIM000815"
    public var firmware = "Bitwerk Simulator 1.0"
    /// Called with wire bytes the device sends (set by the link).
    var transmit: (([UInt8]) -> Void)?

    private let queue = DispatchQueue(label: "bitwerk.simulator.device")
    private var deframer = OBDelevenDeframer()
    private var busProtocol: OBDelevenBusProtocol = .none
    private var receiveID: UInt32 = 0
    private var transmitID: UInt32 = 0
    private var tp20Target: UInt8?
    /// Monotonic schedule so replies never overtake each other.
    private var nextSlot = DispatchTime.now()
    public private(set) var corruptFramesSeen = 0

    public init(car: VirtualCar) {
        self.car = car
    }

    /// Bytes written by the app (any chunking).
    public func receive(_ bytes: [UInt8]) {
        queue.async { [self] in
            for body in deframer.feed(bytes) {
                guard OBDelevenCodec.crcIsValid(frameBody: body), let payload = OBDelevenCodec.decode(frameBody: body) else {
                    corruptFramesSeen += 1
                    continue
                }
                handle(payload)
            }
        }
    }

    private func send(_ payload: [UInt8], after delay: TimeInterval = 0.003) {
        let wire = OBDelevenCodec.encode(payload, scrambled: true)
        let requested = DispatchTime.now() + delay
        let slot = max(requested, nextSlot + 0.0005)
        nextSlot = slot
        queue.asyncAfter(deadline: slot) { [weak self] in self?.transmit?(wire) }
    }

    private func handle(_ p: [UInt8]) {
        guard let op = p.first else { return }
        switch op {
        case OBDelevenCommand.readGeneration:
            send([op, 0x00, generation])
        case OBDelevenCommand.readVersion:
            send([op, 0x00, 0x01, 0x00, 0x00, 0x00])
        case OBDelevenCommand.readSerialNumber:
            send([op, 0x00] + Array(serialNumber.utf8))
        case OBDelevenCommand.readCPUID:
            send([op, 0x00] + [0x42, 0x57, 0x53, 0x49, 0x4D, 0x00, 0x08, 0x15, 0x00, 0x00, 0x00, 0x01])
        case OBDelevenCommand.readVoltage:
            let v = max(0, car.batteryVoltage + Double.random(in: -0.02...0.02))
            send([op, 0x00, UInt8(v), UInt8(((v - floor(v)) * 100).rounded()) % 100])
        case OBDelevenCommand.readFullVersion:
            send([op, 0x00] + Array(firmware.utf8))
        case 0x20:
            guard p.count == 2, let proto = OBDelevenBusProtocol(rawValue: p[1]) else {
                send([0x20, 0x01])
                return
            }
            busProtocol = proto
            tp20Target = nil
            send([0x20, 0x00])
        case 0x22:
            handleIoctl(p)
        case 0x21:
            handleRequest(p)
        default:
            send([op, 0x01])
        }
    }

    private func handleIoctl(_ p: [UInt8]) {
        if busProtocol == .tp20, p.count == 3, p[1] == 0x00 {
            // TP2.0 channel setup to a logical address.
            if car.kwpUnit(logical: p[2]) != nil {
                tp20Target = p[2]
                send([0x22, 0x00], after: 0.02)
            } else {
                tp20Target = nil
                send([0x22, 0x01], after: 0.12)
            }
            return
        }
        guard p.count == 6, p[1] <= 0x01 else {
            send([0x22, 0x01])
            return
        }
        let raw = UInt32(p[2]) | UInt32(p[3]) << 8 | UInt32(p[4]) << 16 | UInt32(p[5]) << 24
        let id = raw & 0x1FFF_FFFF
        if p[1] == 0x00 { receiveID = id } else { transmitID = id }
        send([0x22, 0x00])
    }

    private func handleRequest(_ p: [UInt8]) {
        guard p.count >= 3 else {
            send([0x21, 0x02])
            return
        }
        let length = Int(p[1]) | Int(p[2]) << 8
        guard p.count >= 3 + length else {
            send([0x21, 0x02])
            return
        }
        let data = Array(p[3..<(3 + length)])
        switch busProtocol {
        case .isoTP, .isoTPOBD2:
            guard let unit = car.udsUnit(request: transmitID), unit.responseID == receiveID else {
                send([0x21, 0x00])
                send([0x21, 0x01], after: 0.15)
                return
            }
            send([0x21, 0x00])
            for response in unit.handle(data) {
                send([0x21, 0x00] + UInt16(response.bytes.count).littleEndianBytes + response.bytes, after: response.delay)
            }
        case .tp20:
            guard let target = tp20Target, let unit = car.kwpUnit(logical: target) else {
                send([0x21, 0xFE])
                return
            }
            guard data.count >= 2 else {
                send([0x21, 0x02])
                return
            }
            let kwp = Array(data.dropFirst(2))
            send([0x21, 0x00])
            for response in unit.handle(kwp) {
                let framed = UInt16(response.bytes.count).bigEndianBytes + response.bytes
                send([0x21, 0x00] + UInt16(framed.count).littleEndianBytes + framed, after: response.delay)
            }
        default:
            send([0x21, 0xFE])
        }
    }
}

/// In-memory `ByteLink` between the app side and a `SimulatedOBDelevenDevice`, delivering
/// notifications in 20 byte chunks like BLE does.
public final class LoopbackLink: ByteLink, @unchecked Sendable {
    public var onReceive: (([UInt8]) -> Void)?
    public var onDisconnect: ((Error?) -> Void)?
    public private(set) var isOpen = true
    public let linkDescription: String
    public let device: SimulatedOBDelevenDevice
    public var chunkSize = 20
    private let deliveryQueue = DispatchQueue(label: "bitwerk.simulator.link")

    public init(device: SimulatedOBDelevenDevice) {
        self.device = device
        linkDescription = "Simulator · \(device.car.name)"
        device.transmit = { [weak self] bytes in self?.deliver(bytes) }
    }

    public func write(_ bytes: [UInt8]) async throws {
        guard isOpen else { throw DiagnosticError.notConnected }
        var index = 0
        while index < bytes.count {
            let end = min(index + chunkSize, bytes.count)
            device.receive(Array(bytes[index..<end]))
            index = end
        }
    }

    private func deliver(_ bytes: [UInt8]) {
        deliveryQueue.async { [weak self] in
            guard let self, self.isOpen else { return }
            var index = 0
            while index < bytes.count {
                let end = min(index + self.chunkSize, bytes.count)
                self.onReceive?(Array(bytes[index..<end]))
                index = end
            }
        }
    }

    public func close() {
        guard isOpen else { return }
        isOpen = false
        onDisconnect?(nil)
    }
}

public enum Simulator {
    /// A ready to use interface connected to a simulated car.
    public static func makeInterface(car: VirtualCar, log: DiagnosticLog? = nil) -> (OBDelevenInterface, LoopbackLink) {
        let device = SimulatedOBDelevenDevice(car: car)
        let link = LoopbackLink(device: device)
        let adapter = OBDelevenAdapter(link: link, log: log)
        let interface = OBDelevenInterface(adapter: adapter, name: "OBDeleven (simulated)")
        return (interface, link)
    }
}
