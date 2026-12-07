import XCTest
@testable import VAGKit

/// End to end: app-side stack ↔ simulated OBDeleven adapter (real wire protocol) ↔ virtual car.
final class SimulatorE2ETests: XCTestCase {

    func testAdapterIdentification() async throws {
        let (interface, _) = Simulator.makeInterface(car: .mqbDemo())
        let info = try await interface.identify()
        XCTAssertEqual(info.generation, 3)
        XCTAssertEqual(info.serialNumber, "BWSIM000815")
        XCTAssertEqual(info.firmwareVersion, "Bitwerk Simulator 1.0")
        XCTAssertEqual(info.voltage ?? 0, 12.62, accuracy: 0.05)
        XCTAssertEqual(interface.info.name, "OBDeleven 3 / Pro")
    }

    func testWireFormProbeFindsScrambledFirst() async {
        let (interface, _) = Simulator.makeInterface(car: .mqbDemo())
        let form = await interface.adapter.probeWireForm(preferred: .raw, timeout: 0.5)
        // The simulator ignores raw bytes, so probing must fall through to a framed form.
        XCTAssertEqual(form, .framedScrambled)
    }

    func testPlainFramedCommandsAlsoWork() async throws {
        let (interface, _) = Simulator.makeInterface(car: .mqbDemo())
        interface.adapter.wireForm = .framedPlain
        let uds = UDSClient(interface: interface, address: .uds(0x7E0, 0x7E8, address: 1))
        let part = try await uds.readDID(VWDID.sparePartNumber)
        XCTAssertEqual(part.asciiString, "04L906021DT")
    }

    func testUDSReadsAndNegativeResponses() async throws {
        let (interface, _) = Simulator.makeInterface(car: .mqbDemo())
        let uds = UDSClient(interface: interface, address: .uds(0x70E, 0x778, address: 0x09))
        let coding = try await uds.readCoding()
        XCTAssertEqual(coding.count, 30)
        do {
            _ = try await uds.readDID(0x1234)
            XCTFail("expected NRC")
        } catch let error as DiagnosticError {
            XCTAssertEqual(error.negativeResponseCode, .requestOutOfRange)
        }
        // Writing without extended session is refused by the unit.
        do {
            try await uds.writeDID(VWDID.codingValue, coding)
            XCTFail("expected NRC 7F")
        } catch let error as DiagnosticError {
            XCTAssertEqual(error.negativeResponseCode, .serviceNotSupportedInActiveSession)
        }
    }

    func testUnreachableUnitTimesOutAsAdapterError() async {
        let (interface, _) = Simulator.makeInterface(car: .mqbDemo())
        let uds = UDSClient(interface: interface, address: .uds(0x76D, 0x7D7))
        do {
            _ = try await uds.readDID(VWDID.sparePartNumber)
            XCTFail("expected failure")
        } catch let error as DiagnosticError {
            XCTAssertTrue(error.meansUnreachable, "\(error)")
        } catch {
            XCTFail("\(error)")
        }
    }

    func testFullScanMQB() async throws {
        let car = VirtualCar.mqbDemo()
        let (interface, _) = Simulator.makeInterface(car: car)
        let scanner = VehicleScanner(interface: interface)
        var phases: [String] = []
        let result = await scanner.fullScan { phases.append($0.phase) }
        XCTAssertEqual(result.platform, .mqb)
        XCTAssertEqual(result.vin, "WVWZZZAUZHW000815")
        XCTAssertEqual(result.mileageKm, 84_213)
        XCTAssertEqual(result.units.count, car.udsUnits.count, result.units.map(\.shortAddress).joined(separator: ","))
        XCTAssertFalse(result.units.contains { $0.address.requestID == 0x700 || $0.address.requestID == 0x776 })
        XCTAssertEqual(result.faultCount, 4)
        let engine = try XCTUnwrap(result.units.first { $0.descriptor.address == 0x01 })
        XCTAssertEqual(engine.identification?.partNumber, "04L906021DT")
        XCTAssertEqual(engine.faults.first?.code, "P0401 00")
        XCTAssertEqual(engine.faults.first?.title, "EGR Flow Insufficient")
        XCTAssertEqual(engine.faults.first?.environment?.occurrences, 4)
        XCTAssertEqual(engine.faults.first?.environment?.mileageKm, 83_904)
        XCTAssertNotNil(engine.faults.first?.environment?.date)
        XCTAssertEqual(engine.status, .faults)
        let bcm = try XCTUnwrap(result.units.first { $0.descriptor.address == 0x09 })
        XCTAssertEqual(bcm.coding?.count, 30)
        XCTAssertEqual(bcm.faults.first?.code, "B1479 00")
        XCTAssertTrue(bcm.faults.first?.isActive ?? false)
        XCTAssertTrue(phases.contains("Done"))
    }

    func testLongCodingWriteVerifyAndRevert() async throws {
        let car = VirtualCar.mqbDemo()
        let (interface, _) = Simulator.makeInterface(car: car)
        let scanner = VehicleScanner(interface: interface)
        var unit = ControlUnitInfo(descriptor: ControlUnitCatalog.descriptor(address: 0x09)!, address: .uds(0x70E, 0x778, address: 0x09))
        unit = await scanner.read(unit, faults: false)
        let original = try XCTUnwrap(unit.coding)
        var modified = original
        modified.toggleBit(11, 2)
        modified.toggleBit(17, 3)
        XCTAssertEqual(original.changes(to: modified).count, 2)

        let written = try await scanner.writeCoding(modified, to: unit)
        XCTAssertEqual(written, modified)
        XCTAssertEqual(car.udsUnit(address: 0x09)?.coding, modified.bytes)

        // Revert to the backup.
        let reverted = try await scanner.writeCoding(original, to: unit)
        XCTAssertEqual(reverted, original)
        XCTAssertEqual(car.udsUnit(address: 0x09)?.writeCount, 2)
    }

    func testCodingLengthMismatchIsRejectedBeforeWriting() async throws {
        let car = VirtualCar.mqbDemo()
        let (interface, _) = Simulator.makeInterface(car: car)
        let scanner = VehicleScanner(interface: interface)
        let unit = ControlUnitInfo(descriptor: ControlUnitCatalog.descriptor(address: 0x17)!, address: .uds(0x714, 0x77E, address: 0x17))
        do {
            _ = try await scanner.writeCoding(LongCoding([0x01, 0x02]), to: unit)
            XCTFail("expected length mismatch")
        } catch let error as CodingWriteError {
            XCTAssertEqual(error, .lengthMismatch(expected: 3, got: 2))
        }
        XCTAssertEqual(car.udsUnit(address: 0x17)?.writeCount, 0)
    }

    func testVerifyMismatchIsReported() async throws {
        let car = VirtualCar.mqbDemo()
        car.udsUnit(address: 0x17)?.ignoreCodingWrites = true
        let (interface, _) = Simulator.makeInterface(car: car)
        let scanner = VehicleScanner(interface: interface)
        let unit = ControlUnitInfo(descriptor: ControlUnitCatalog.descriptor(address: 0x17)!, address: .uds(0x714, 0x77E, address: 0x17))
        do {
            _ = try await scanner.writeCoding(LongCoding([0x01, 0x22, 0xA1]), to: unit)
            XCTFail("expected verify mismatch")
        } catch let error as CodingWriteError {
            guard case .verifyMismatch(let readBack) = error else { return XCTFail("\(error)") }
            XCTAssertEqual(readBack.hex, "0122A0")
        }
    }

    func testSecurityAccessRequiredForAirbag() async throws {
        let car = VirtualCar.mqbDemo()
        let (interface, _) = Simulator.makeInterface(car: car)
        let scanner = VehicleScanner(interface: interface)
        let unit = ControlUnitInfo(descriptor: ControlUnitCatalog.descriptor(address: 0x15)!, address: .uds(0x715, 0x77F, address: 0x15))
        var coding = LongCoding(car.udsUnit(address: 0x15)!.coding)
        coding.toggleBit(3, 0)
        do {
            _ = try await scanner.writeCoding(coding, to: unit)
            XCTFail("expected security access denied")
        } catch let error as DiagnosticError {
            XCTAssertEqual(error.negativeResponseCode, .securityAccessDenied)
        }
        // Wrong code.
        do {
            _ = try await scanner.writeCoding(coding, to: unit, loginCode: 11111)
            XCTFail("expected invalid key")
        } catch let error as DiagnosticError {
            XCTAssertEqual(error.negativeResponseCode, .invalidKey)
        }
        let written = try await scanner.writeCoding(coding, to: unit, loginCode: 20103)
        XCTAssertEqual(written, coding)
    }

    func testClearFaultsKeepsActiveOnes() async throws {
        let car = VirtualCar.mqbDemo()
        let (interface, _) = Simulator.makeInterface(car: car)
        let scanner = VehicleScanner(interface: interface)
        let engine = ControlUnitInfo(descriptor: ControlUnitCatalog.descriptor(address: 0x01)!, address: .uds(0x7E0, 0x7E8, address: 0x01))
        let remaining = try await scanner.clearFaults(engine)
        XCTAssertTrue(remaining.isEmpty)
        let bcm = ControlUnitInfo(descriptor: ControlUnitCatalog.descriptor(address: 0x09)!, address: .uds(0x70E, 0x778, address: 0x09))
        let stillThere = try await scanner.clearFaults(bcm)
        XCTAssertEqual(stillThere.map(\.code), ["B1479 00"])
    }

    func testOBD2LiveData() async throws {
        let (interface, _) = Simulator.makeInterface(car: .mqbDemo())
        let obd = OBD2Client(interface: interface)
        let supported = await obd.supportedPIDs()
        XCTAssertTrue(supported.contains(0x0C))
        XCTAssertTrue(supported.contains(0x42))
        XCTAssertTrue(supported.contains(0xA6))
        let rpm = try await obd.read(OBD2PID.named(0x0C)!)
        XCTAssertGreaterThan(rpm.value, 700)
        XCTAssertLessThan(rpm.value, 900)
        let odo = try await obd.read(OBD2PID.named(0xA6)!)
        XCTAssertEqual(odo.value, 84_213, accuracy: 0.5)
        let vin = try await obd.readVIN()
        XCTAssertEqual(vin, "WVWZZZAUZHW000815")
        let dtcs = try await obd.readDTCs()
        XCTAssertEqual(dtcs, ["P0401"])
    }

    func testFullScanPQ() async throws {
        let car = VirtualCar.pqDemo()
        let (interface, _) = Simulator.makeInterface(car: car)
        let scanner = VehicleScanner(interface: interface)
        let result = await scanner.fullScan()
        XCTAssertEqual(result.platform, .pq)
        XCTAssertEqual(result.units.count, car.kwpUnits.count, result.units.map(\.shortAddress).joined(separator: ","))
        let engine = try XCTUnwrap(result.units.first { $0.descriptor.address == 0x01 })
        XCTAssertEqual(engine.identification?.partNumber, "03L906022B")
        XCTAssertEqual(engine.faults.first?.code, "16486 (P0102)")
        let gateway = try XCTUnwrap(result.units.first { $0.descriptor.address == 0x19 })
        XCTAssertEqual(gateway.address.logicalAddress, 0x1F)
        XCTAssertEqual(gateway.coding?.hex, "EF6703")
        XCTAssertEqual(gateway.faults.first?.title, "Control Module Incorrectly Coded")
        let bcm = try XCTUnwrap(result.units.first { $0.descriptor.address == 0x09 })
        XCTAssertEqual(bcm.coding?.count, 30)
    }

    func testKWPMeasuringBlocksAndExperimentalCoding() async throws {
        let car = VirtualCar.pqDemo()
        let (interface, _) = Simulator.makeInterface(car: car)
        let kwp = KWP2000Client(interface: interface, address: .tp20(0x01))
        try await kwp.startSession()
        let values = try await kwp.readMeasuringBlock(1)
        XCTAssertEqual(values.count, 4)
        XCTAssertEqual(values[0].unit, "rpm")
        XCTAssertEqual(values[0].value ?? 0, 800, accuracy: 60)
        XCTAssertEqual(values[2].display, "90 °C".replacingOccurrences(of: "90", with: values[2].text))

        let scanner = VehicleScanner(interface: interface)
        let unit = ControlUnitInfo(descriptor: ControlUnitCatalog.descriptor(address: 0x09)!, address: .tp20(0x09))
        var coding = LongCoding(car.kwpUnit(logical: 0x09)!.longCoding!)
        coding.toggleBit(0, 1)
        do {
            _ = try await scanner.writeCoding(coding, to: unit)
            XCTFail("KWP coding must be opt-in")
        } catch let error as CodingWriteError {
            XCTAssertEqual(error, .kwpNotEnabled)
        }
        let written = try await scanner.writeCoding(coding, to: unit, allowExperimentalKWP: true)
        XCTAssertEqual(written, coding)
        XCTAssertEqual(car.kwpUnit(logical: 0x09)?.longCoding, coding.bytes)
    }

    func testSwitchingBetweenUDSAndTP20() async throws {
        // Late PQ / mixed cars: the interface must reconfigure the adapter in both directions.
        let car = VirtualCar.pqDemo()
        let mqb = VirtualCar.mqbDemo()
        car.add(mqb.udsUnit(address: 0x01)!)
        let (interface, _) = Simulator.makeInterface(car: car)
        let uds = UDSClient(interface: interface, address: .uds(0x7E0, 0x7E8, address: 0x01))
        let kwp = KWP2000Client(interface: interface, address: .tp20(0x17))
        for _ in 0..<2 {
            let part = try await uds.readDID(VWDID.sparePartNumber).asciiString
            XCTAssertEqual(part, "04L906021DT")
            let ident = try await kwp.readIdentification()
            XCTAssertEqual(ident.partNumber, "5K0920871B")
        }
    }

    func testConcurrentRequestsAreSerialized() async throws {
        let (interface, _) = Simulator.makeInterface(car: .mqbDemo())
        let uds = UDSClient(interface: interface, address: .uds(0x7E0, 0x7E8, address: 0x01))
        try await withThrowingTaskGroup(of: String.self) { group in
            for _ in 0..<8 {
                group.addTask { try await uds.readDID(VWDID.sparePartNumber).asciiString }
            }
            for try await part in group {
                XCTAssertEqual(part, "04L906021DT")
            }
        }
    }

    func testLinkDisconnectFailsPendingRequest() async throws {
        let (interface, link) = Simulator.makeInterface(car: .mqbDemo())
        let uds = UDSClient(interface: interface, address: .uds(0x7E0, 0x7E8, address: 0x01))
        _ = try await uds.readDID(VWDID.sparePartNumber)
        link.close()
        do {
            _ = try await uds.readDID(VWDID.sparePartNumber)
            XCTFail("expected not connected")
        } catch let error as DiagnosticError {
            if case .notConnected = error {} else { XCTFail("\(error)") }
        }
    }
}

final class ScannerRecoveryTests: XCTestCase {
    /// A unit that was unreachable in an earlier scan must report its real state when read again.
    func testReadClearsPreviousUnreachableState() async throws {
        let (interface, _) = Simulator.makeInterface(car: .mqbDemo())
        let scanner = VehicleScanner(interface: interface)
        let descriptor = try XCTUnwrap(ControlUnitCatalog.descriptor(address: 0x09))
        var stale = ControlUnitInfo(descriptor: descriptor, address: try XCTUnwrap(descriptor.udsAddress))
        stale.status = .unreachable
        stale.errorText = "Control unit does not answer"
        let fresh = await scanner.read(stale)
        XCTAssertNotEqual(fresh.status, .unreachable)
        XCTAssertNotEqual(fresh.status, .error)
        XCTAssertNotNil(fresh.coding)
        XCTAssertNotEqual(fresh.errorText, "Control unit does not answer")
    }

    func testDescriptorInitDefaults() {
        let d = ControlUnitDescriptor(address: 0x46, name: "Comfort")
        XCTAssertEqual(d.symbol, "cpu")
        XCTAssertEqual(d.category, .other)
        XCTAssertNil(d.udsAddress)
        XCTAssertEqual(d.tp20Address, .tp20(0x46))
    }

    func testSafetyLabelsAreNeverTweaks() {
        let airbag = CodingLabel(id: "a", byte: 1, bit: 0, name: "Airbag passenger deactivation", category: "Safety")
        let drl = CodingLabel(id: "b", byte: 11, bit: 2, name: "Daytime running lights", category: "Lights")
        XCTAssertTrue(TweakCatalog.isSafetyRelated(airbag))
        XCTAssertFalse(TweakCatalog.isAllowedAsTweak(airbag))
        XCTAssertTrue(TweakCatalog.isAllowedAsTweak(drl))
        XCTAssertTrue(TweakCatalog.safetyRelevantAddresses.contains(0x15))
    }
}
