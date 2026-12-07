import Foundation

/// A response of a simulated control unit, optionally delayed.
public struct SimResponse: Sendable {
    public var bytes: [UInt8]
    public var delay: TimeInterval
    public init(_ bytes: [UInt8], delay: TimeInterval = 0) {
        self.bytes = bytes
        self.delay = delay
    }
}

/// A simulated UDS control unit.
public final class VirtualUDSUnit: @unchecked Sendable {
    public let address: UInt8
    public let requestID: UInt32
    public let responseID: UInt32
    public let name: String

    private let lock = NSLock()
    private var _dids: [UInt16: [UInt8]] = [:]
    private var _dtcs: [VirtualDTC] = []
    private var session: UInt8 = 0x01
    private var unlocked = false
    private var lastSeed: [UInt8]?
    private var failedKeys = 0

    /// Writing the coding needs security access first (`27 03` / `27 04`).
    public var requiresLoginForCoding = false
    public var loginCodes: Set<UInt32> = [20103, 31347]
    /// Answer writes with `7F 2E 78` (responsePending) before the positive response.
    public var pendingOnWrite = true
    /// Answers generic OBD-II requests (engine).
    public var obd: VirtualOBD?
    /// Reject the coding write and keep the old value (for tests).
    public var ignoreCodingWrites = false
    public private(set) var writeCount = 0

    public init(address: UInt8, request: UInt32, response: UInt32, name: String) {
        self.address = address
        self.requestID = request
        self.responseID = response
        self.name = name
    }

    public var coding: [UInt8] {
        get { lock.lock(); defer { lock.unlock() }; return _dids[VWDID.codingValue] ?? [] }
        set { lock.lock(); _dids[VWDID.codingValue] = newValue; lock.unlock() }
    }

    public var dtcs: [VirtualDTC] {
        get { lock.lock(); defer { lock.unlock() }; return _dtcs }
        set { lock.lock(); _dtcs = newValue; lock.unlock() }
    }

    public func setDID(_ did: UInt16, _ value: [UInt8]) {
        lock.lock(); _dids[did] = value; lock.unlock()
    }

    public func did(_ did: UInt16) -> [UInt8]? {
        lock.lock(); defer { lock.unlock() }; return _dids[did]
    }

    public func setIdentification(part: String, software: String, hardware: String, hardwareVersion: String, system: String, odx: String, serial: String) {
        setDID(VWDID.sparePartNumber, Array(part.utf8))
        setDID(VWDID.softwareVersion, Array(software.utf8))
        setDID(VWDID.hardwareNumber, Array(hardware.utf8))
        setDID(VWDID.hardwareVersion, Array(hardwareVersion.utf8))
        setDID(VWDID.systemName, Array(system.utf8))
        setDID(VWDID.odxIdentifier, Array(odx.utf8))
        setDID(VWDID.odxVersion, Array("001001".utf8))
        setDID(VWDID.serialNumber, Array(serial.utf8))
        setDID(VWDID.codingWorkshop, [0x00, 0x00, 0x00, 0x00, 0x00, 0x00])
    }

    private func nrc(_ service: UInt8, _ code: UInt8) -> [SimResponse] {
        [SimResponse([0x7F, service, code], delay: 0.006)]
    }

    private func ok(_ bytes: [UInt8]) -> [SimResponse] {
        [SimResponse(bytes, delay: 0.006)]
    }

    public func handle(_ req: [UInt8]) -> [SimResponse] {
        guard let sid = req.first else { return [] }
        lock.lock(); defer { lock.unlock() }
        switch sid {
        case 0x10:
            guard req.count == 2 else { return nrc(sid, 0x13) }
            switch req[1] {
            case 0x01, 0x03:
                if req[1] == 0x01 { unlocked = false }
                session = req[1]
                return ok([0x50, req[1], 0x00, 0x32, 0x01, 0xF4])
            case 0x02, 0x40:
                return nrc(sid, 0x22)
            default:
                return nrc(sid, 0x12)
            }
        case 0x11:
            session = 0x01
            unlocked = false
            return ok([0x51, req.count > 1 ? req[1] : 0x01])
        case 0x3E:
            return ok([0x7E, 0x00])
        case 0x22:
            guard req.count == 3 else { return nrc(sid, 0x13) }
            let did = UInt16(req[1]) << 8 | UInt16(req[2])
            if let obd, did >= 0xF400, did <= 0xF4FF, let value = obd.pidValue(UInt8(did & 0xFF)) {
                return ok([0x62, req[1], req[2]] + value)
            }
            guard let value = _dids[did] else { return nrc(sid, 0x31) }
            return ok([0x62, req[1], req[2]] + value)
        case 0x2E:
            guard req.count > 3 else { return nrc(sid, 0x13) }
            let did = UInt16(req[1]) << 8 | UInt16(req[2])
            guard session == 0x03 else { return nrc(sid, 0x7F) }
            guard let current = _dids[did] else { return nrc(sid, 0x31) }
            let value = Array(req.dropFirst(3))
            guard value.count == current.count else { return nrc(sid, 0x13) }
            if did == VWDID.codingValue && requiresLoginForCoding && !unlocked { return nrc(sid, 0x33) }
            if !ignoreCodingWrites { _dids[did] = value }
            writeCount += 1
            var responses: [SimResponse] = []
            if pendingOnWrite { responses.append(SimResponse([0x7F, 0x2E, 0x78], delay: 0.02)) }
            responses.append(SimResponse([0x6E, req[1], req[2]], delay: pendingOnWrite ? 0.25 : 0.01))
            return responses
        case 0x19:
            guard req.count >= 2 else { return nrc(sid, 0x13) }
            switch req[1] {
            case 0x02:
                guard req.count == 3 else { return nrc(sid, 0x13) }
                var out: [UInt8] = [0x59, 0x02, 0xFF]
                for dtc in _dtcs where dtc.status & req[2] != 0 {
                    out += [UInt8((dtc.code >> 16) & 0xFF), UInt8((dtc.code >> 8) & 0xFF), UInt8(dtc.code & 0xFF), dtc.status]
                }
                return ok(out)
            case 0x06, 0x04:
                guard req.count == 6 else { return nrc(sid, 0x13) }
                let code = UInt32(req[2]) << 16 | UInt32(req[3]) << 8 | UInt32(req[4])
                guard let dtc = _dtcs.first(where: { $0.code == code }) else { return nrc(sid, 0x31) }
                var out: [UInt8] = [0x59, req[1], req[2], req[3], req[4], dtc.status]
                if req[1] == 0x06 { out += dtc.extendedData() }
                return ok(out)
            default:
                return nrc(sid, 0x12)
            }
        case 0x14:
            guard req.count == 4 else { return nrc(sid, 0x13) }
            _dtcs = _dtcs.filter(\.isPermanent).map { var d = $0; d.status = 0x09; return d }
            return [SimResponse([0x7F, 0x14, 0x78], delay: 0.02), SimResponse([0x54], delay: 0.15)]
        case 0x27:
            guard req.count >= 2 else { return nrc(sid, 0x13) }
            let level = req[1]
            if level % 2 == 1 {
                if unlocked { return ok([0x67, level, 0, 0, 0, 0]) }
                if failedKeys >= 3 { return nrc(sid, 0x36) }
                let seed = (0..<4).map { _ in UInt8.random(in: 1...0xFE) }
                lastSeed = seed
                return ok([0x67, level] + seed)
            }
            guard let seed = lastSeed, req.count == 6 else { return nrc(sid, 0x24) }
            let key = Array(req.dropFirst(2))
            let accepted = loginCodes.contains { SecurityAccess.loginKey(seed: seed, code: $0) == key }
            lastSeed = nil
            if accepted {
                unlocked = true
                failedKeys = 0
                return ok([0x67, level])
            }
            failedKeys += 1
            return nrc(sid, failedKeys >= 3 ? 0x36 : 0x35)
        case 0x31:
            guard req.count >= 4 else { return nrc(sid, 0x13) }
            guard session == 0x03 else { return nrc(sid, 0x7F) }
            return ok([0x71, req[1], req[2], req[3], 0x00])
        case 0x01, 0x03, 0x04, 0x07, 0x09, 0x0A:
            guard let obd else { return nrc(sid, 0x11) }
            if sid == 0x03 || sid == 0x07 || sid == 0x0A {
                var out: [UInt8] = [sid + 0x40]
                let stored = sid == 0x03 ? _dtcs.filter { $0.code >> 16 & 0xC0 == 0 && $0.status & 0x08 != 0 } : []
                out.append(UInt8(stored.count))
                for d in stored { out += [UInt8((d.code >> 16) & 0xFF), UInt8((d.code >> 8) & 0xFF)] }
                return ok(out)
            }
            if sid == 0x04 {
                _dtcs = _dtcs.filter(\.isPermanent)
                return ok([0x44])
            }
            return obd.handle(req).map { ok($0) } ?? nrc(sid, 0x12)
        default:
            return nrc(sid, 0x11)
        }
    }
}

/// A stored fault of a simulated control unit.
public struct VirtualDTC: Hashable, Sendable {
    public var code: UInt32
    public var status: UInt8
    public var occurrences: UInt8 = 1
    public var mileageKm: Int = 0
    public var date: Date = Date(timeIntervalSince1970: 1_760_000_000)
    /// Comes back after clearing (the cause is still present).
    public var isPermanent = false

    public init(_ sae: String, ftb: UInt8 = 0, status: UInt8, occurrences: UInt8 = 1, mileageKm: Int = 0, permanent: Bool = false) {
        let base = DTCFormat.encode(sae) ?? 0
        code = UInt32(base) << 8 | UInt32(ftb)
        self.status = status
        self.occurrences = occurrences
        self.mileageKm = mileageKm
        isPermanent = permanent
    }

    /// VW records 01 (priority, occurrences) and 02 (aging, km, time indication, time stamp).
    func extendedData() -> [UInt8] {
        let km = UInt32(max(0, mileageKm))
        let t = VWTimestamp.encode(date)
        return [0x01, 0x02, occurrences,
                0x02, 0x00, UInt8((km >> 16) & 0xFF), UInt8((km >> 8) & 0xFF), UInt8(km & 0xFF), 0x00, 0x00,
                UInt8(t >> 24), UInt8((t >> 16) & 0xFF), UInt8((t >> 8) & 0xFF), UInt8(t & 0xFF)]
    }
}

/// Generic OBD-II answers of a simulated engine control unit, with moving values.
public final class VirtualOBD: @unchecked Sendable {
    public var vin: String
    public var odometerKm: Double
    private let start = Date()

    public init(vin: String, odometerKm: Double) {
        self.vin = vin
        self.odometerKm = odometerKm
    }

    static let supported: [UInt8] = [0x01, 0x04, 0x05, 0x06, 0x07, 0x0B, 0x0C, 0x0D, 0x0F, 0x10, 0x11, 0x1F, 0x21, 0x23, 0x2F,
                                     0x31, 0x33, 0x3C, 0x42, 0x43, 0x44, 0x46, 0x49, 0x5C, 0x5E, 0xA6]

    func bitmap(base: UInt8) -> [UInt8] {
        var bits: UInt32 = 0
        for pid in Self.supported where pid > base && Int(pid) <= Int(base) + 32 {
            bits |= UInt32(1) << UInt32(32 - Int(pid - base))
        }
        if Self.supported.contains(where: { Int($0) > Int(base) + 32 }) { bits |= 1 }
        return bits.bigEndianBytes
    }

    func handle(_ req: [UInt8]) -> [UInt8]? {
        switch req.first {
        case 0x01:
            guard req.count == 2, let value = pidValue(req[1]) else { return nil }
            return [0x41, req[1]] + value
        case 0x09:
            guard req.count == 2, req[1] == 0x02 else { return nil }
            return [0x49, 0x02, 0x01] + Array(vin.utf8)
        default:
            return nil
        }
    }

    func pidValue(_ pid: UInt8) -> [UInt8]? {
        let t = Date().timeIntervalSince(start)
        func wave(_ period: Double, _ amp: Double) -> Double { sin(t * 2 * .pi / period) * amp }
        func u8(_ v: Double) -> [UInt8] { [UInt8(max(0, min(255, v.rounded())))] }
        func u16(_ v: Double) -> [UInt8] {
            let x = UInt16(max(0, min(65535, v.rounded())))
            return [UInt8(x >> 8), UInt8(x & 0xFF)]
        }
        if pid % 0x20 == 0 { return bitmap(base: pid) }
        switch pid {
        case 0x01: return [0x00, 0x07, 0x65, 0x00]
        case 0x04: return u8((23 + wave(7, 3)) * 255 / 100)
        case 0x05: return u8(89 + min(t / 60, 2) + 40)
        case 0x06: return u8(128 + wave(3, 3))
        case 0x07: return u8(128 + 2.5)
        case 0x0B: return u8(101 + wave(5, 2))
        case 0x0C: return u16((790 + wave(4, 28)) * 4)
        case 0x0D: return u8(0)
        case 0x0F: return u8(22 + 40)
        case 0x10: return u16((4.2 + wave(6, 0.3)) * 100)
        case 0x11: return u8(15.3 * 255 / 100)
        case 0x1F: return u16(t + 312)
        case 0x21: return u16(0)
        case 0x23: return u16((28_000 + wave(5, 900)) / 10)
        case 0x2F: return u8(63 * 255 / 100)
        case 0x31: return u16(1834)
        case 0x33: return u8(99)
        case 0x3C: return u16((412 + wave(20, 6) + 40) * 10)
        case 0x42: return u16((14.18 + wave(9, 0.06)) * 1000)
        case 0x43: return u16((19 + wave(7, 2)) * 255 / 100)
        case 0x44: return u16(1.0 * 32768)
        case 0x46: return u8(17 + 40)
        case 0x49: return u8(0)
        case 0x5C: return u8(92 + min(t / 90, 3) + 40)
        case 0x5E: return u16((0.92 + wave(6, 0.05)) * 20)
        case 0xA6:
            let v = UInt32((odometerKm * 10).rounded())
            return v.bigEndianBytes
        default: return nil
        }
    }
}

/// A simulated KWP2000 control unit on TP2.0.
public final class VirtualKWPUnit: @unchecked Sendable {
    public let logicalAddress: UInt8
    public let name: String
    public var partNumber: String
    public var softwareVersion: String
    public var component: String
    public var shortCoding: UInt32
    public var workshop: [UInt8] = [0x00, 0x00, 0x00, 0x00, 0x00]
    public var dtcs: [(code: UInt16, status: UInt8, permanent: Bool)] = []
    /// Long coding answered on `1A 9A` (nil = short coding unit).
    public var longCoding: [UInt8]?
    public var measuringBlocks: [UInt8: () -> [UInt8]] = [:]
    private let lock = NSLock()
    private var unlocked = false
    private var lastSeed: [UInt8]?

    public init(logical: UInt8, name: String, part: String, software: String, component: String, coding: UInt32) {
        logicalAddress = logical
        self.name = name
        partNumber = part
        softwareVersion = software
        self.component = component
        shortCoding = coding
    }

    func identificationBlock() -> [UInt8] {
        func padded(_ s: String, _ n: Int) -> [UInt8] {
            let b = Array(s.utf8.prefix(n))
            return b + [UInt8](repeating: 0x20, count: n - b.count)
        }
        let coding: [UInt8] = [0x00, 0x00, UInt8((shortCoding >> 16) & 0xFF), UInt8((shortCoding >> 8) & 0xFF), UInt8(shortCoding & 0xFF)] + workshop
        return padded(partNumber, 12) + padded(softwareVersion, 4) + coding + padded(component, 20)
    }

    public func handle(_ req: [UInt8]) -> [SimResponse] {
        guard let sid = req.first else { return [] }
        lock.lock(); defer { lock.unlock() }
        func ok(_ b: [UInt8]) -> [SimResponse] { [SimResponse(b, delay: 0.01)] }
        func nrc(_ c: UInt8) -> [SimResponse] { [SimResponse([0x7F, sid, c], delay: 0.01)] }
        switch sid {
        case 0x10: return ok([0x50, req.count > 1 ? req[1] : 0x89])
        case 0x3E: return ok([0x7E])
        case 0x1A:
            guard req.count == 2 else { return nrc(0x13) }
            switch req[1] {
            case 0x9B: return ok([0x5A, 0x9B] + identificationBlock())
            case 0x9A:
                guard let longCoding else { return nrc(0x12) }
                return ok([0x5A, 0x9A] + longCoding)
            default: return nrc(0x12)
            }
        case 0x18:
            var out: [UInt8] = [0x58, UInt8(dtcs.count)]
            for d in dtcs { out += [UInt8(d.code >> 8), UInt8(d.code & 0xFF), d.status] }
            return ok(out)
        case 0x14:
            dtcs = dtcs.filter(\.permanent)
            return ok([0x54, 0xFF, 0x00])
        case 0x21:
            guard req.count == 2, let block = measuringBlocks[req[1]] else { return nrc(0x31) }
            return ok([0x61, req[1]] + block())
        case 0x27:
            guard req.count >= 2 else { return nrc(0x13) }
            if req[1] % 2 == 1 {
                let seed = (0..<4).map { _ in UInt8.random(in: 1...0xFE) }
                lastSeed = seed
                return ok([0x67, req[1]] + seed)
            }
            guard let seed = lastSeed else { return nrc(0x24) }
            if [UInt32(20103), 31347].contains(where: { SecurityAccess.loginKey(seed: seed, code: $0) == Array(req.dropFirst(2)) }) {
                unlocked = true
                return ok([0x67, req[1]])
            }
            return nrc(0x35)
        case 0x3B:
            guard req.count > 2, req[1] == 0x9A, let current = longCoding else { return nrc(0x31) }
            let value = Array(req.dropFirst(2))
            guard value.count == current.count else { return nrc(0x13) }
            longCoding = value
            return [SimResponse([0x7F, 0x3B, 0x78], delay: 0.02), SimResponse([0x7B, 0x9A], delay: 0.2)]
        default:
            return nrc(0x11)
        }
    }
}

/// A simulated car: a set of control units plus vehicle level data.
public final class VirtualCar: @unchecked Sendable {
    public let name: String
    public var vin: String
    public var batteryVoltage: Double
    public var mileageKm: Int
    public private(set) var udsUnits: [VirtualUDSUnit] = []
    public private(set) var kwpUnits: [VirtualKWPUnit] = []

    public init(name: String, vin: String, batteryVoltage: Double = 12.62, mileageKm: Int = 84_213) {
        self.name = name
        self.vin = vin
        self.batteryVoltage = batteryVoltage
        self.mileageKm = mileageKm
    }

    public func add(_ unit: VirtualUDSUnit) { udsUnits.append(unit) }
    public func add(_ unit: VirtualKWPUnit) { kwpUnits.append(unit) }

    public func udsUnit(request: UInt32) -> VirtualUDSUnit? { udsUnits.first { $0.requestID == request } }
    public func udsUnit(address: UInt8) -> VirtualUDSUnit? { udsUnits.first { $0.address == address } }
    public func kwpUnit(logical: UInt8) -> VirtualKWPUnit? { kwpUnits.first { $0.logicalAddress == logical } }

    /// Rebuilds the gateway installation list from the fitted units.
    func updateInstallationList() {
        guard let gateway = udsUnit(request: 0x710) else { return }
        // Like real cars: bit 0 (functional address) and two bits past the addressable block are set too.
        let ids = udsUnits.map(\.requestID).filter { $0 >= 0x700 && $0 <= 0x7BF } + [0x700, 0x776, 0x777]
        gateway.setDID(VWAddressing.installationListDID, VWAddressing.encodeInstallationList(ids, length: 32))
    }

    // MARK: Profiles

    /// MQB Golf 7 style car (all UDS).
    public static func mqbDemo() -> VirtualCar {
        let car = VirtualCar(name: "Golf 7 (MQB, UDS)", vin: "WVWZZZAUZHW000815")
        let stamp: [UInt8] = {
            let km = UInt32(car.mileageKm)
            let t = VWTimestamp.encode(Date(timeIntervalSince1970: 1_764_500_000))
            return [0x00, UInt8((km >> 16) & 0xFF), UInt8((km >> 8) & 0xFF), UInt8(km & 0xFF), 0x00, 0x00] + t.bigEndianBytes
        }()

        func unit(_ address: UInt8, part: String, sw: String, hw: String, system: String, odx: String, coding: String, serial: String) -> VirtualUDSUnit {
            let d = ControlUnitCatalog.descriptor(address: address)!
            let u = VirtualUDSUnit(address: address, request: d.requestID!, response: d.responseID!, name: d.name)
            u.setIdentification(part: part, software: sw, hardware: hw, hardwareVersion: "H05", system: system, odx: odx, serial: serial)
            u.coding = Hex.bytes(coding) ?? []
            u.setDID(VWDID.vin, Array(car.vin.utf8))
            u.setDID(VWDID.unitStamp, stamp)
            car.add(u)
            return u
        }

        let engine = unit(0x01, part: "04L906021DT", sw: "3245", hw: "04L907309N", system: "R4 2.0l TDI", odx: "EV_ECM20TDI01104L906021DT",
                          coding: "011A0020242C0800", serial: "S2DH0G7A1006")
        engine.obd = VirtualOBD(vin: car.vin, odometerKm: Double(car.mileageKm))
        engine.dtcs = [VirtualDTC("P0401", ftb: 0x00, status: 0x28, occurrences: 4, mileageKm: 83_904)]
        engine.setDID(VWDID.engineCode, Array("CRLB".utf8))

        _ = unit(0x02, part: "0D9300012L", sw: "4519", hw: "0DD300041H", system: "DQ200-MQB", odx: "EV_TCMDQ200021",
                 coding: "0018", serial: "TCU0DD300041")
        _ = unit(0x03, part: "5Q0907379Q", sw: "0610", hw: "5Q0614517AA", system: "ESP MQB", odx: "EV_Brake1UDSContiMK100IPB",
                 coding: "00C4044D093A00", serial: "BCM7621HB4")
        _ = unit(0x08, part: "5G0907044BT", sw: "0911", hw: "5G0907044BT", system: "Climatronic", odx: "EV_ClimaContrBHBVW37X",
                 coding: "08F3220EC1B103", serial: "AC09A8B4100")
        let bcm = unit(0x09, part: "5Q0937084CQ", sw: "0254", hw: "5Q0937084CQ", system: "BCM MQBAB H6", odx: "EV_BCMBASISKLHBVW37X",
                       coding: "3B1A8B3F86A2C0020301007C1E0D8040A0010000300A80000000000000000000", serial: "00000012345678")
        bcm.coding = Array(bcm.coding.prefix(30))
        bcm.dtcs = [VirtualDTC("B1479", ftb: 0x00, status: 0x09, occurrences: 1, mileageKm: 84_207, permanent: true)]
        _ = unit(0x13, part: "5Q0907561C", sw: "0303", hw: "5Q0907561C", system: "ACC MQB", odx: "EV_ACCBOSCHVW37X",
                 coding: "00080A0B", serial: "ACC0217A0")
        let airbag = unit(0x15, part: "5Q0959655J", sw: "0632", hw: "5Q0959655J", system: "AirbagVW10", odx: "EV_AirbaVW10SMEVW37X",
                          coding: "00CC0F20000000000000", serial: "003LS0A3A0")
        airbag.requiresLoginForCoding = true
        _ = unit(0x16, part: "5Q0953549E", sw: "0040", hw: "5Q0953549E", system: "LSMMQB", odx: "EV_SMLSKLOMQB",
                 coding: "04411200", serial: "LSM20171025")
        _ = unit(0x17, part: "5G1920750A", sw: "0204", hw: "5G1920750A", system: "KOMBI", odx: "EV_DashBoardVDDMQBAB",
                 coding: "0122A0", serial: "VWZ1Z0G1234")
        _ = unit(0x19, part: "5Q0907530AA", sw: "1503", hw: "5Q0907530AA", system: "GW MQB High", odx: "EV_GatewLear",
                 coding: "010E073F034201010001060200000000002000", serial: "2061612345")
        let steering = unit(0x44, part: "5Q0909144R", sw: "3091", hw: "5Q0909144R", system: "EPS_MQB_ZFLS", odx: "EV_SteerAssisMQB",
                            coding: "0110", serial: "EPS9441234")
        steering.dtcs = [VirtualDTC("C10AC", ftb: 0x00, status: 0x28, occurrences: 1, mileageKm: 80_112)]
        _ = unit(0x42, part: "5Q4959592H", sw: "0035", hw: "5Q4959592H", system: "TSG FT", odx: "EV_DCUDriveSideEWPTSGLE",
                 coding: "00010C0C0C00", serial: "DCUFT0001")
        _ = unit(0x52, part: "5Q4959593H", sw: "0035", hw: "5Q4959593H", system: "TSG BT", odx: "EV_DCUPasseSideEWPTSGLE",
                 coding: "00010C0C0C00", serial: "DCUBT0001")
        let infotainment = unit(0x5F, part: "5G0035680D", sw: "0478", hw: "5G0035680D", system: "MU-S-ND-ER", odx: "EV_MUStd4CPASE",
                                coding: "0100046D008004200100000100", serial: "VWZ6Z7F1234567")
        infotainment.dtcs = [VirtualDTC("U1121", ftb: 0x00, status: 0x28, occurrences: 2, mileageKm: 82_500)]
        _ = unit(0x76, part: "5Q0919294J", sw: "0103", hw: "5Q0919294J", system: "PARKHILFE 8K", odx: "EV_ParkAssis8KVW37X",
                 coding: "6A1203", serial: "PDC00012345")
        car.updateInstallationList()
        return car
    }

    /// PQ35 Golf 6 style car (KWP2000 over TP2.0).
    public static func pqDemo() -> VirtualCar {
        let car = VirtualCar(name: "Golf 6 (PQ35, TP2.0)", vin: "WVWZZZ1KZBW000815", batteryVoltage: 12.41, mileageKm: 162_340)
        let start = Date()
        func wave(_ period: Double, _ amp: Double) -> Double { sin(Date().timeIntervalSince(start) * 2 * .pi / period) * amp }
        func b(_ v: Double) -> UInt8 { UInt8(max(0, min(255, v.rounded()))) }

        let engine = VirtualKWPUnit(logical: 0x01, name: "Engine", part: "03L906022B", software: "3221", component: "R4 2,0L EDC G000SG", coding: 0x00_0481)
        engine.dtcs = [(16486, 0x23, false)]
        engine.measuringBlocks = [
            0x01: { [0x01, 0xC8, b(20 + wave(4, 0.6)), 0x21, 0x64, 0x16, 0x05, 0x0A, b(190 + wave(30, 1)), 0x12, 0xFA, 0x18] },
            0x02: { [0x01, 0xC8, b(20 + wave(4, 0.6)), 0x21, 0x64, 0x1F, 0x12, 0xFA, b(40 + wave(5, 1)), 0x15, 0x64, 0x8E] },
            0x03: { [0x01, 0xC8, b(20 + wave(4, 0.6)), 0x12, 0xFA, b(40 + wave(5, 1)), 0x21, 0x64, 0x3A, 0x05, 0x0A, 0xA3] },
            0x07: { [0x05, 0x0A, 0xA3, 0x05, 0x0A, b(190 + wave(30, 1)), 0x05, 0x0A, 0x9A, 0x05, 0x0A, 0x7E] },
        ]
        car.add(engine)
        car.add(VirtualKWPUnit(logical: 0x02, name: "Transmission", part: "02E300051J", software: "1513", component: "GSG DSG AG6 440 1513", coding: 0x00_0020))
        car.add(VirtualKWPUnit(logical: 0x03, name: "ABS", part: "1K0907379AC", software: "0101", component: "ESP MK60EC1 H31", coding: 0x00_3C9F))
        let airbag = VirtualKWPUnit(logical: 0x15, name: "Airbag", part: "5K0959655", software: "0480", component: "J234__301 VW10", coding: 0x01_2334)
        airbag.dtcs = [(588, 0xA3, false)]
        car.add(airbag)
        let bcm = VirtualKWPUnit(logical: 0x09, name: "Central Electrics", part: "1K0937049N", software: "0430", component: "Bordnetz-SG H53", coding: 0)
        bcm.longCoding = Hex.bytes("2B 0B 0C 1F 40 24 00 08 C0 08 0D 00 00 40 00 00 04 00 00 00 00 00 00 00 00 00 00 00 00 00")
        car.add(bcm)
        let cluster = VirtualKWPUnit(logical: 0x17, name: "Instruments", part: "5K0920871B", software: "0402", component: "KOMBI H03", coding: 0x00_0141)
        cluster.dtcs = [(1314, 0xA2, false)]
        cluster.measuringBlocks = [
            0x01: { [0x07, 0x64, 0x00, 0x01, 0xC8, b(20 + wave(4, 0.6)), 0x13, 0x64, 0x25, 0x2C, 0x00, 0x00] },
            0x02: { [0x24, 0x3F, 0x62, 0x25, 0x00, 0x00, 0x11, 0x20, 0x20, 0x05, 0x0A, 0x75] },
        ]
        car.add(cluster)
        let gateway = VirtualKWPUnit(logical: 0x1F, name: "Gateway", part: "1K0907530S", software: "0122", component: "J533__Gateway H11", coding: 0)
        gateway.longCoding = Hex.bytes("EF 67 03")
        gateway.dtcs = [(1044, 0x0B, true)]
        car.add(gateway)
        car.add(VirtualKWPUnit(logical: 0x44, name: "Steering Assist", part: "1K0909144J", software: "2501", component: "EPS_ZFLS Kl. 3001", coding: 0x00_0111))
        car.add(VirtualKWPUnit(logical: 0x46, name: "Comfort System", part: "1K0959433CT", software: "0021", component: "KSG PQ35 RDK 001", coding: 0x00_3DF4))
        return car
    }
}

extension DTCFormat {
    /// `P0401` → 0x0401 (2 byte SAE value).
    public static func encode(_ code: String) -> UInt16? {
        let chars = Array(code.uppercased())
        guard chars.count == 5, let letter = ["P", "C", "B", "U"].firstIndex(of: String(chars[0])),
              let d1 = Int(String(chars[1])), d1 < 4, let rest = UInt16(String(chars[2...4]), radix: 16) else { return nil }
        return UInt16(letter) << 14 | UInt16(d1) << 12 | rest
    }
}
