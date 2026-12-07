import Foundation

/// A known VAG control unit: diagnostic address, name and UDS CAN ids.
public struct ControlUnitDescriptor: Hashable, Codable, Sendable, Identifiable {
    /// VW diagnostic address (the "09" in "09 Central Electrics"), nil if not known.
    public var address: UInt8?
    public var name: String
    /// UDS request / response CAN ids (11 bit).
    public var requestID: UInt32?
    public var responseID: UInt32?
    /// ODIS logical link name the ids were taken from.
    public var logicalLink: String?
    /// SF Symbol for the UI.
    public var symbol: String
    public var category: Category

    public init(address: UInt8?, name: String, requestID: UInt32? = nil, responseID: UInt32? = nil, logicalLink: String? = nil,
                symbol: String = "cpu", category: Category = .other) {
        self.address = address
        self.name = name
        self.requestID = requestID
        self.responseID = responseID
        self.logicalLink = logicalLink
        self.symbol = symbol
        self.category = category
    }

    public enum Category: String, Codable, Sendable, CaseIterable {
        case powertrain, chassis, body, comfort, infotainment, assistance, electrical, other

        public var title: String {
            switch self {
            case .powertrain: return "Powertrain"
            case .chassis: return "Chassis"
            case .body: return "Body"
            case .comfort: return "Comfort"
            case .infotainment: return "Infotainment"
            case .assistance: return "Driver assistance"
            case .electrical: return "Electrical"
            case .other: return "Other"
            }
        }
    }

    public var id: String {
        if let address { return "a\(address.hex(2))" }
        if let requestID { return "r\(requestID.hex(3))" }
        return name
    }

    public var addressText: String { address.map { $0.hex(2) } ?? "--" }

    /// Address for UDS access.
    public var udsAddress: ECUAddress? {
        guard let req = requestID, let resp = responseID else { return nil }
        return .uds(req, resp, address: address ?? 0)
    }

    /// Address for TP2.0 (KWP2000) access; the gateway answers on logical address 0x1F.
    public var tp20Address: ECUAddress? {
        guard let address else { return nil }
        return .tp20(address == 0x19 ? 0x1F : address)
    }
}

/// VAG control units. CAN ids come from the ODIS logical link table (collected in
/// github.com/ConnorHowell/vag-uds-ids); the VW block follows `response = request + 0x6A`.
public enum ControlUnitCatalog {
    public static let all: [ControlUnitDescriptor] = [
        unit(0x01, "Engine Electronics", 0x7E0, 0x7E8, "LL_EnginContrModul1UDS", "engine.combustion", .powertrain),
        unit(0x02, "Transmission Electronics", 0x7E1, 0x7E9, "LL_TransContrModulUDS", "gearshape.2", .powertrain),
        unit(0x03, "Brakes 1 (ABS / ESC)", 0x713, 0x77D, "LL_Brake1UDS", "exclamationmark.brakesignal", .chassis),
        unit(0x05, "Access / Start Authorization", 0x732, 0x79C, "LL_KessyUDS", "key", .comfort),
        unit(0x06, "Seat Adjustment Passenger Side", 0x74D, 0x7B7, "LL_SeatAdjusPasseSideUDS", "carseat.right", .comfort),
        unit(0x08, "Air Conditioning", 0x746, 0x7B0, "LL_AirCondiUDS", "snowflake", .comfort),
        unit(0x09, "Central Electrics", 0x70E, 0x778, "LL_CentrElectUDS", "lightbulb", .body),
        unit(0x0E, "Media Player 1", 0x770, 0x7DA, "LL_MediaPlayePosit1UDS", "opticaldisc", .infotainment),
        unit(0x11, "Engine Electronics 2", 0x7E2, 0x7EA, "LL_EnginContrModul2UDS", "engine.combustion", .powertrain),
        unit(0x13, "Adaptive Cruise Control", 0x757, 0x7C1, "LL_AdaptCruisContrUDS", "dot.radiowaves.forward", .assistance),
        unit(0x14, "Wheel Damping Electronics", 0x772, 0x7DC, "LL_WheelDampeElectUDS", "car.side", .chassis),
        unit(0x15, "Airbag", 0x715, 0x77F, "LL_AirbaUDS", "airbag.side", .body),
        unit(0x16, "Steering Column Electronics", 0x70C, 0x776, "LL_SteerColumElectUDS", "steeringwheel", .body),
        unit(0x17, "Instrument Cluster", 0x714, 0x77E, "LL_DashBoardUDS", "gauge.with.dots.needle.67percent", .body),
        unit(0x18, "Auxiliary Heater", 0x76A, 0x7D4, "LL_AuxilParkiHeateUDS", "heater.vertical", .comfort),
        unit(0x19, "Gateway (Data Bus Diagnostic Interface)", 0x710, 0x77A, "LL_GatewUDS", "network", .electrical),
        unit(0x1C, "Vehicle Position Recognition", 0x750, 0x7BA, "LL_VehicPositDetecUDS", "location", .assistance),
        unit(0x20, "High Beam Assist", 0x730, 0x79A, "LL_HighBeamAssisUDS", "light.beacon.max", .assistance),
        unit(0x22, "All Wheel Drive", 0x70F, 0x779, "LL_AllWheelContrUDS", "car.rear.road.lane", .powertrain),
        unit(0x25, "Immobilizer", 0x711, 0x77B, "LL_ImmobUDS", "lock.shield", .electrical),
        unit(0x2B, "Steering Column Lock", 0x731, 0x79B, "LL_SteerColumLockiUDS", "lock", .body),
        unit(0x34, "Level Control (Air Suspension)", 0x755, 0x7BF, "LL_RideContrSysteUDS", "arrow.up.and.down", .chassis),
        unit(0x36, "Seat Adjustment Driver Side", 0x74C, 0x7B6, "LL_SeatAdjusDriveSideUDS", "carseat.left", .comfort),
        unit(0x37, "Navigation", 0x76C, 0x7D6, "LL_NavigUDS", "map", .infotainment),
        unit(0x3C, "Lane Change Assist", 0x74E, 0x7B8, "LL_LaneChangAssisUDS", "arrow.left.and.right", .assistance),
        unit(0x42, "Door Electronics Driver Side", 0x74A, 0x7B4, "LL_DoorElectDriveSideUDS", "door.left.hand.open", .comfort),
        unit(0x44, "Steering Assist", 0x712, 0x77C, "LL_SteerAssisUDS", "steeringwheel.and.key", .chassis),
        unit(0x46, "Central Module Comfort System", 0x70D, 0x777, "LL_CentrModulComfoSysteUDS", "sparkles", .comfort),
        unit(0x47, "Sound System", 0x76F, 0x7D9, "LL_SoundSysteUDS", "hifispeaker", .infotainment),
        unit(0x52, "Door Electronics Passenger Side", 0x74B, 0x7B5, "LL_DoorElectPasseSideUDS", "door.right.hand.open", .comfort),
        unit(0x53, "Parking Brake", 0x752, 0x7BC, "LL_ParkiBrakeUDS", "parkingsign.circle", .chassis),
        unit(0x55, "Headlight Range Control", 0x754, 0x7BE, "LL_HeadlRegulUDS", "headlight.low.beam", .body),
        unit(0x56, "Radio", 0x718, 0x782, "LL_RadioUDS", "radio", .infotainment),
        unit(0x57, "TV Tuner", 0x76D, 0x7D7, "LL_TVTunerUDS", "tv", .infotainment),
        unit(0x5F, "Information Electronics", 0x773, 0x7DD, "LL_InforContrUnit1UDS", "display", .infotainment),
        unit(0x61, "Battery Regulation", 0x728, 0x792, "LL_BatteRegulUDS", "minus.plus.batteryblock", .electrical),
        unit(0x62, "Door Electronics Rear Left", 0x73E, 0x7A8, "LL_DoorElectRearDriveSideUDS", "door.left.hand.closed", .comfort),
        unit(0x65, "Tire Pressure Monitoring", 0x70B, 0x775, "LL_TirePressMonit1UDS", "tirepressure", .chassis),
        unit(0x69, "Trailer Function", 0x747, 0x7B1, "LL_TrailFunctUDS", "car.side.and.exclamationmark", .electrical),
        unit(0x6C, "Rear View Camera", 0x769, 0x7D3, "LL_CamerSysteRearViewUDS", "camera", .assistance),
        unit(0x6D, "Trunk Lid Control", 0x723, 0x78D, "LL_DeckLidContrUnitUDS", "car.rear", .comfort),
        unit(0x72, "Door Electronics Rear Right", 0x73F, 0x7A9, "LL_DoorElectRearPasseSideUDS", "door.right.hand.closed", .comfort),
        unit(0x75, "Telematics / Emergency Call", 0x767, 0x7D1, "LL_TelemUDS", "antenna.radiowaves.left.and.right", .infotainment),
        unit(0x76, "Park Assist", 0x70A, 0x774, "LL_ParkiAssisUDS", "parkingsign", .assistance),
        unit(0x77, "Telephone", 0x76B, 0x7D5, "LL_TelepUDS", "phone", .infotainment),
        unit(0x81, "Gear Shift Control Module", 0x753, 0x7BD, "LL_GearShiftContrModulUDS", "gearshift.layout.sixspeed", .powertrain),
        unit(0x82, "Head-up Display", 0x71B, 0x785, "LL_HeadUpDisplUDS", "rectangle.on.rectangle", .infotainment),
        unit(0x8B, "Adaptive Cruise Control 2", 0x756, 0x7C0, "LL_AdaptCruisContr2UDS", "dot.radiowaves.forward", .assistance),
        unit(0x8C, "Hybrid Battery Management", 0x7E5, 0x7ED, "LL_BatteEnergContrModulUDS", "battery.100.bolt", .electrical),
        unit(0x51, "Electric Drive", 0x7E6, 0x7EE, "LL_DriveMotorContrModulUDS", "bolt.car", .powertrain),
        unit(0xA5, "Front Sensors Driver Assistance", 0x74F, 0x7B9, "LL_FrontSensoDriveAssisSysteUDS", "camera.viewfinder", .assistance),
        unit(0xC6, "Battery Charger", 0x765, 0x7CF, "LL_BatteChargUDS", "powerplug", .electrical),
        // Units with known CAN ids but without an established VW address mapping.
        unit(nil, "Rear Climate Control", 0x71A, 0x784, "LL_ClimaContrUnitRearUDS", "snowflake", .comfort),
        unit(nil, "Electric Roof Control", 0x72D, 0x797, "LL_ElectRoofContrUDS", "sun.max", .comfort),
        unit(nil, "Active Steering / Display Unit", 0x716, 0x780, "LL_ActivSteerUDS", "steeringwheel", .chassis),
        unit(nil, "Sliding Door Left", 0x733, 0x79D, "LL_SlidiDoorLeftUDS", "door.sliding.left.hand.closed", .comfort),
        unit(nil, "Sliding Door Right", 0x734, 0x79E, "LL_SlidiDoorRightUDS", "door.sliding.right.hand.closed", .comfort),
        unit(nil, "Media Player 3", 0x76E, 0x7D8, "LL_MediaPlayePosit3UDS", "opticaldisc", .infotainment),
        unit(nil, "A/C Compressor", 0x719, 0x783, "LL_AirCondiComprUDS", "fan", .comfort),
        unit(nil, "Tachograph", 0x771, 0x7DB, "LL_TachoUDS", "speedometer", .electrical),
        unit(nil, "Lock Electronics", 0x71E, 0x788, "LL_LockElectUDS", "lock", .body),
        unit(nil, "Steering Angle Sensor", 0x751, 0x7BB, "LL_SteerAngleSendeUDS", "steeringwheel", .chassis),
        unit(nil, "Sensor Electronics", 0x721, 0x78B, "LL_SensoElectUDS", "sensor", .electrical),
        unit(nil, "Special Function", 0x72C, 0x796, "LL_SpeciFunctUDS", "star", .other),
        unit(nil, "Special Function 2", 0x72B, 0x795, "LL_SpeciFunct2UDS", "star", .other),
        unit(nil, "Pretensioner Front Right", 0x75F, 0x7C9, "LL_PreteFrontRightUDS", "figure.seated.seatbelt", .body),
        unit(nil, "Pretensioner Front Left", 0x75E, 0x7C8, "LL_PreteFrontLeftUDS", "figure.seated.seatbelt", .body),
        unit(nil, "Night Vision", 0x727, 0x791, "LL_NightVisioUDS", "moon", .assistance),
        unit(nil, "Armrest", 0x739, 0x7A3, "LL_ArmreUDS", "rectangle", .comfort),
        unit(nil, "On-board Camera", 0x726, 0x790, "LL_OnBoardCamerUDS", "camera", .assistance),
        unit(nil, "Multi-contour Seat Driver", 0x735, 0x79F, "LL_MultiContoSeatDriveSideUDS", "carseat.left", .comfort),
        unit(nil, "Multi-contour Seat Passenger", 0x736, 0x7A0, "LL_MultiContoSeatPasseSideUDS", "carseat.right", .comfort),
        unit(nil, "Image Processing", 0x758, 0x7C2, "LL_ImageProceElectUDS", "eye", .assistance),
        unit(nil, "Central Module Comfort System 2", 0x745, 0x7AF, "LL_CentrModulComfoSyste2UDS", "sparkles", .comfort),
        unit(nil, "Microcontroller Unit", 0x763, 0x7CD, "LL_MicroContrUnitUDS", "cpu", .other),
        unit(nil, "Infotainment Interface", 0x749, 0x7B3, "LL_InfotInterUDS", "display", .infotainment),
        unit(nil, "Electric Roof Control 2", 0x73D, 0x7A7, "LL_ElectRoofContr2UDS", "sun.max", .comfort),
        unit(nil, "Structure-borne Sound Actuator", 0x71C, 0x786, "LL_ActuaForStrucBorneSoundUDS", "speaker.wave.3", .powertrain),
        unit(nil, "Auxiliary Display", 0x73C, 0x7A6, "LL_AuxilDisplContrUnitUDS", "display", .infotainment),
        unit(nil, "Wheel Brake Rear Right", 0x720, 0x78A, "LL_WheelBrakeRearRightUDS", "exclamationmark.brakesignal", .chassis),
        unit(nil, "Wheel Brake Rear Left", 0x71F, 0x789, "LL_WheelBrakeRearLeftUDS", "exclamationmark.brakesignal", .chassis),
        unit(nil, "Assembly Mount", 0x72E, 0x798, "LL_AssemMountUDS", "engine.combustion", .powertrain),
        unit(nil, "Reductant Control", 0x72A, 0x794, "LL_ReducContrModulUDS", "drop", .powertrain),
        unit(nil, "Brake System Sensor", 0x762, 0x7CC, "LL_SensoBrakeSysteUDS", "exclamationmark.brakesignal", .chassis),
    ]

    private static func unit(_ address: UInt8?, _ name: String, _ req: UInt32, _ resp: UInt32,
                             _ link: String, _ symbol: String, _ category: ControlUnitDescriptor.Category) -> ControlUnitDescriptor {
        ControlUnitDescriptor(address: address, name: name, requestID: req, responseID: resp,
                              logicalLink: link, symbol: symbol, category: category)
    }

    /// TP2.0 only addresses (PQ platform names) that are not in the UDS table.
    public static let tp20Extras: [ControlUnitDescriptor] = [
        ControlUnitDescriptor(address: 0x46, name: "Central Convenience", requestID: nil, responseID: nil, logicalLink: nil, symbol: "sparkles", category: .comfort),
    ]

    private static let byAddress: [UInt8: ControlUnitDescriptor] = {
        var map: [UInt8: ControlUnitDescriptor] = [:]
        for d in all { if let a = d.address, map[a] == nil { map[a] = d } }
        return map
    }()

    private static let byRequest: [UInt32: ControlUnitDescriptor] = {
        var map: [UInt32: ControlUnitDescriptor] = [:]
        for d in all { if let r = d.requestID, map[r] == nil { map[r] = d } }
        return map
    }()

    public static func descriptor(address: UInt8) -> ControlUnitDescriptor? { byAddress[address] }
    public static func descriptor(requestID: UInt32) -> ControlUnitDescriptor? { byRequest[requestID] }

    /// Descriptor for a request id, synthesizing one for unknown ids.
    public static func descriptorOrGeneric(requestID: UInt32) -> ControlUnitDescriptor {
        if let d = byRequest[requestID] { return d }
        let response = VWAddressing.responseID(forRequest: requestID) ?? requestID + 0x6A
        return ControlUnitDescriptor(address: nil, name: "Control Unit \(requestID.hex(3))", requestID: requestID, responseID: response,
                                     logicalLink: nil, symbol: "cpu", category: .other)
    }

    /// The gateway (address 19).
    public static var gateway: ControlUnitDescriptor { byAddress[0x19]! }

    /// Addresses tried on a TP2.0 car when no installation list is available.
    public static let tp20ScanAddresses: [UInt8] = [
        0x01, 0x02, 0x03, 0x08, 0x09, 0x15, 0x16, 0x17, 0x19, 0x22, 0x25, 0x34, 0x36, 0x42, 0x44, 0x46,
        0x52, 0x53, 0x55, 0x56, 0x5F, 0x62, 0x65, 0x69, 0x72, 0x76, 0x77,
    ]
}

/// VW CAN diagnostic id conventions.
public enum VWAddressing {
    /// ISO 15765-4 block 0x7E0–0x7E7: response = request + 8.
    /// VW block 0x700–0x7BF: response = request + 0x6A.
    public static func responseID(forRequest request: UInt32) -> UInt32? {
        switch request {
        case 0x7E0...0x7E7: return request + 8
        case 0x700...0x795: return request + 0x6A
        default: return nil
        }
    }

    /// Gateway installation list (DID 0x2A26): bit n (LSB first) = control unit at request id 0x700 + n.
    public static func decodeInstallationList(_ bitmap: [UInt8]) -> [UInt32] {
        var ids: [UInt32] = []
        for (index, byte) in bitmap.enumerated() where byte != 0 {
            for bit in 0..<8 where (byte >> UInt8(bit)) & 1 == 1 {
                let id = UInt32(0x700 + index * 8 + bit)
                if id <= 0x7BF { ids.append(id) }
            }
        }
        return ids
    }

    /// Inverse of `decodeInstallationList` (used by the simulator).
    public static func encodeInstallationList(_ ids: [UInt32], length: Int = 24) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: length)
        for id in ids where id >= 0x700 && id <= 0x7BF {
            let n = Int(id - 0x700)
            if n / 8 < bytes.count { bytes[n / 8] |= UInt8(1) << UInt8(n % 8) }
        }
        return bytes
    }

    public static let installationListDID: UInt16 = 0x2A26
}
