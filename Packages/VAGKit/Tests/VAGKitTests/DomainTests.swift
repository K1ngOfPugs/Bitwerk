import XCTest
@testable import VAGKit

final class DomainTests: XCTestCase {

    // MARK: Coding

    func testLongCodingBitOperations() throws {
        var coding = try XCTUnwrap(LongCoding(hex: "00 FF 0A"))
        XCTAssertFalse(coding.bit(0, 0))
        XCTAssertTrue(coding.bit(1, 7))
        coding.setBit(0, 3, true)
        XCTAssertEqual(coding.hex, "08FF0A")
        coding.setBit(1, 0, false)
        XCTAssertEqual(coding.hex, "08FE0A")
        coding.setField(2, mask: 0x0C, value: 0x04)
        XCTAssertEqual(coding[byte: 2], 0x06)
        XCTAssertEqual(coding.field(2, mask: 0x0C), 0x04)
        coding.setBit(9, 0, true) // out of range is ignored
        XCTAssertEqual(coding.count, 3)
        let changes = LongCoding(hex: "00FF0A")!.changes(to: coding)
        XCTAssertEqual(changes.map(\.id), ["0.3", "1.0", "2.2", "2.3"])
        XCTAssertEqual(changes.first?.position, "Byte 00 · Bit 3")
    }

    func testCodingCompare() throws {
        let rows = try XCTUnwrap(CodingCompare.compare("0102", "0103"))
        XCTAssertEqual(rows.count, 2)
        XCTAssertFalse(rows[0].differs)
        XCTAssertTrue(rows[1].differs)
        XCTAssertEqual(rows[1].differingBits, [false, false, false, false, false, false, false, true])
        XCTAssertEqual(CodingCompare.compare("0102", "0103", onlyDifferences: true)?.count, 1)
        XCTAssertEqual(CodingCompare.binaryTable("00FF00", onlySetBytes: true)?.map(\.byte), [1])
        XCTAssertNil(CodingCompare.compare("0G", "00"))
    }

    func testBundledLabelPacksLoadAndMatch() throws {
        let library = LabelLibrary()
        XCTAssertEqual(library.allPacks.count, 9)
        let bcm = library.labels(address: 0x09, requestID: 0x70E, codingLength: 30, chassisCode: "AU")
        XCTAssertFalse(bcm.isEmpty)
        XCTAssertTrue(bcm.contains { $0.label.byte == 11 && $0.label.bitIndex == 2 })
        // Wrong length → no labels.
        XCTAssertTrue(library.labels(address: 0x09, requestID: 0x70E, codingLength: 25).isEmpty)
        XCTAssertFalse(library.allPacks.contains { $0.verified }, "community labels must be flagged unverified")
    }

    func testTextLabelImport() throws {
        let text = """
        # my labels
        B11 b2 Daytime running lights
        Byte 3 Bit 4: Teardrop wipe
        12.0 Scandinavian DRL
        5 0x0C Country variant
        nonsense line
        """
        let packs = try LabelLibrary.importPacks(from: Data(text.utf8))
        let labels = try XCTUnwrap(packs.first?.labels)
        XCTAssertEqual(labels.count, 4)
        XCTAssertEqual(labels[0].byte, 11)
        XCTAssertEqual(labels[0].bit, 2)
        XCTAssertEqual(labels[1].name, "Teardrop wipe")
        XCTAssertEqual(labels[3].mask, 0x0C)
        XCTAssertTrue(packs[0].userCreated)
    }

    func testVibesDefinitionImportAndExportRoundTrip() throws {
        let json = """
        {"platform":"MQB","chassis_codes":["AU"],"module_address":"0x09","tx_header":"70E","rx_filter":"778",
         "coding_did":"0x0600","expected_byte_length":30,
         "features":[{"id":"x","category":"Lights","byte":1,"bit":5,"name":"Blink on lock","description":"d","prerequisites":null,"verified_on":[]}]}
        """
        let packs = try LabelLibrary.importPacks(from: Data(json.utf8))
        XCTAssertEqual(packs.count, 1)
        XCTAssertEqual(packs[0].address, 0x09)
        XCTAssertEqual(packs[0].requestID, 0x70E)
        XCTAssertEqual(packs[0].codingLength, 30)
        let data = try LabelLibrary.exportData(packs)
        let again = try LabelLibrary.importPacks(from: data)
        XCTAssertEqual(again.first?.labels, packs[0].labels)
    }

    func testTweaksForScannedUnits() throws {
        let car = VirtualCar.mqbDemo()
        let bcm = car.udsUnit(address: 0x09)!
        let unit = ControlUnitInfo(descriptor: ControlUnitCatalog.descriptor(address: 0x09)!, address: .uds(0x70E, 0x778, address: 0x09),
                                   coding: LongCoding(bcm.coding))
        let tweaks = TweakCatalog.available(for: [unit], library: LabelLibrary())
        XCTAssertFalse(tweaks.isEmpty)
        let drl = try XCTUnwrap(tweaks.first { $0.label.byte == 11 && $0.bitIndex == 2 })
        let toggled = drl.coding(enabled: !drl.isOn)
        XCTAssertEqual(drl.currentCoding.changes(to: toggled).count, 1)
        XCTAssertFalse(TweakCatalog.isAllowedAsTweak(CodingLabel(id: "a", byte: 0, bit: 1, name: "Seatbelt warning off")))
    }

    // MARK: Fault codes

    func testDTCFormatting() {
        XCTAssertEqual(OBD2.dtcString(0x04, 0x01), "P0401")
        XCTAssertEqual(OBD2.dtcString(0xC1, 0x23), "U0123")
        XCTAssertEqual(OBD2.dtcString(0x94, 0x79), "B1479")
        XCTAssertEqual(OBD2.dtcString(0x50, 0xAC), "C10AC")
        XCTAssertEqual(DTCFormat.encode("U0123"), 0xC123)
        XCTAssertEqual(DTCFormat.encode("C10AC"), 0x50AC)
        XCTAssertEqual(DTCFormat.saeString(0xC12300), "U0123")
        let f = FaultCode.fromUDS(UDSDTC(code: 0x040113, status: [.testFailed, .confirmed]))
        XCTAssertEqual(f.code, "P0401 13")
        XCTAssertEqual(f.symptom, "Circuit open")
        XCTAssertTrue(f.isActive)
        XCTAssertEqual(f.statusLabels, ["active", "confirmed"])
    }

    func testKWPDTCMapping() {
        XCTAssertEqual(KWPDTC(code: 16486, status: 0x23).saeCode, "P0102")
        XCTAssertEqual(KWPDTC(code: 17408 + 26, status: 0).saeCode, "P1026")
        XCTAssertNil(KWPDTC(code: 1314, status: 0).saeCode)
        XCTAssertEqual(KWPDTC(code: 532, status: 0xA3).vagCode, "00532")
        XCTAssertTrue(KWPDTC(code: 532, status: 0xA3).isIntermittent)
        XCTAssertEqual(KWPDTC(code: 532, status: 0xA3).symptom, 35)
        let f = FaultCode.fromKWP(KWPDTC(code: 532, status: 0x23))
        XCTAssertEqual(f.title, "Supply Voltage B+")
    }

    func testDTCDatabase() {
        let db = DTCDatabase()
        XCTAssertGreaterThan(db.count, 1500)
        XCTAssertEqual(db.lookup("p0401")?.title, "EGR Flow Insufficient")
        XCTAssertFalse(db.search("EGR").isEmpty)
    }

    func testFaultEnvironmentParsing() {
        let date = Date(timeIntervalSince1970: 1_760_000_000)
        var dtc = VirtualDTC("P0401", status: 0x28, occurrences: 7, mileageKm: 123_456)
        dtc.date = date
        let env = FaultEnvironment.parseVW(dtc.extendedData())
        XCTAssertEqual(env.priority, 2)
        XCTAssertEqual(env.occurrences, 7)
        XCTAssertEqual(env.mileageKm, 123_456)
        XCTAssertEqual(env.date, date)
    }

    // MARK: Measuring, identification, VIN

    func testMeasuringFormulas() {
        XCTAssertEqual(MeasuringBlockDecoder.decodeValue(formula: 0x01, a: 200, b: 20).display, "800 rpm")
        XCTAssertEqual(MeasuringBlockDecoder.decodeValue(formula: 0x05, a: 10, b: 190).display, "90.0 °C")
        XCTAssertEqual(MeasuringBlockDecoder.decodeValue(formula: 0x06, a: 100, b: 141).display, "14.10 V")
        XCTAssertEqual(MeasuringBlockDecoder.decodeValue(formula: 0x24, a: 63, b: 98).display, "162260 km")
        XCTAssertEqual(MeasuringBlockDecoder.decodeValue(formula: 0x99, a: 1, b: 2).unit, "raw")
        let values = MeasuringBlockDecoder.decode([0x01, 200, 20, 0x5F, 3, 0x41, 0x42, 0x43, 0x05, 10, 190])
        XCTAssertEqual(values.map(\.text), ["800", "ABC", "90.0"])
    }

    func testKWPIdentificationBlock() {
        let unit = VirtualKWPUnit(logical: 1, name: "E", part: "03L906022B", software: "3221", component: "R4 2,0L EDC", coding: 0x000481)
        let ident = KWPIdentification(block: unit.identificationBlock())
        XCTAssertEqual(ident.partNumber, "03L906022B")
        XCTAssertEqual(ident.softwareVersion, "3221")
        XCTAssertEqual(ident.shortCoding, "0001153")
        XCTAssertEqual(ident.component, "R4 2,0L EDC")
    }

    func testPartNumberFormatting() {
        XCTAssertEqual(ControlUnitIdentification.formatPartNumber("5Q0937084CQ"), "5Q0 937 084 CQ")
        XCTAssertEqual(ControlUnitIdentification.formatPartNumber("04L906021DT"), "04L 906 021 DT")
        XCTAssertEqual(ControlUnitIdentification.formatPartNumber("123"), "123")
    }

    func testVINDecoding() {
        let golf = VINDecoder.decode("WVWZZZAUZHW000815", referenceYear: 2026)
        XCTAssertTrue(golf.isValidFormat)
        XCTAssertEqual(golf.brand, .volkswagen)
        XCTAssertEqual(golf.modelCode, "AU")
        XCTAssertEqual(golf.modelName, "Golf 7")
        XCTAssertEqual(golf.modelYear, 2017)
        XCTAssertEqual(golf.platform, .mqb)
        XCTAssertEqual(golf.title, "2017 Volkswagen Golf 7")
        let audi = VINDecoder.decode("WAUZZZ8V0JA000001", referenceYear: 2026)
        XCTAssertEqual(audi.brand, .audi)
        XCTAssertEqual(audi.modelYear, 2018)
        XCTAssertFalse(VINDecoder.isPlausible("WVWZZZAUZHW00081"))
        XCTAssertFalse(VINDecoder.isPlausible("WVWZZZAUZHW00081O"))
        // The tables must not contain duplicate keys (a dictionary literal with duplicates traps).
        XCTAssertGreaterThan(VINDecoder.models.count, 50)
        XCTAssertGreaterThan(VINDecoder.wmi.count, 20)
    }

    func testInstallationListCodec() {
        let ids: [UInt32] = [0x70A, 0x70C, 0x70E, 0x712, 0x713, 0x714, 0x715, 0x746, 0x74A, 0x74B, 0x767, 0x773]
        let bitmap = VWAddressing.encodeInstallationList(ids)
        XCTAssertEqual(VWAddressing.decodeInstallationList(bitmap), ids)
        XCTAssertEqual(VWAddressing.responseID(forRequest: 0x710), 0x77A)
        XCTAssertEqual(VWAddressing.responseID(forRequest: 0x7E1), 0x7E9)
        XCTAssertNil(VWAddressing.responseID(forRequest: 0x7A0))
    }

    func testCatalogConsistency() {
        var seenAddresses = Set<UInt8>()
        for unit in ControlUnitCatalog.all {
            if let a = unit.address { XCTAssertTrue(seenAddresses.insert(a).inserted, "duplicate address \(a.hex(2))") }
            if let req = unit.requestID, let resp = unit.responseID, let rule = VWAddressing.responseID(forRequest: req) {
                XCTAssertEqual(resp, rule, "\(unit.name)")
            }
        }
        XCTAssertEqual(ControlUnitCatalog.gateway.requestID, 0x710)
    }

    func testSecurityAccessKey() {
        XCTAssertEqual(SecurityAccess.loginKey(seed: [0x00, 0x00, 0x00, 0x01], code: 20103), [0x00, 0x00, 0x4E, 0x88])
        XCTAssertEqual(SecurityAccess.loginKey(seed: [0xFF, 0xFF, 0xFF, 0xFF], code: 1), [0x00, 0x00, 0x00, 0x00])
    }

    func testVWTimestampRoundTrip() {
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        XCTAssertEqual(VWTimestamp.decode(VWTimestamp.encode(date)), date)
    }
}
