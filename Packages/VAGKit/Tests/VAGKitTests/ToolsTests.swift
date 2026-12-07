import XCTest
@testable import VAGKit

final class ToolsTests: XCTestCase {
    func testSVMKey() throws {
        // Hex input: 0x1234 ^ 0xC9D2 = 0xDBE6.
        XCTAssertEqual(try SVMKey.compute("1234"), "dbe6")
        // Decimal input is XORed as a number and printed in decimal.
        XCTAssertEqual(try SVMKey.compute("12345"), String(12345 ^ 0xC9D2))
        XCTAssertThrowsError(try SVMKey.compute("123"))
        XCTAssertThrowsError(try SVMKey.compute("12G4"))
    }

    func testPRCodes() {
        let db = PRCodeDatabase()
        XCTAssertGreaterThan(db.count, 14_000)
        let result = db.lookup(["#B1", "#b1", "ZZZZ"])
        XCTAssertEqual(result.count, 2)
        XCTAssertEqual(result[0].group, "BRS")
        XCTAssertEqual(result[1].description, "Unknown")
        XCTAssertEqual(db.lookup(["ZZZZ"], onlyFound: true).count, 0)
        XCTAssertEqual(PRCodeDatabase.split("1KD+ 1ZE,2JD\n7X2"), ["1KD", "1ZE", "2JD", "7X2"])
    }

    // Layout of a current OBDeleven backup as the obd-tools converter expects it: control unit
    // details on the control unit's own level, adaptation groups three levels deep below it.
    static let sampleBackup = """
    OBDeleven backup
    VIN: WVWZZZAUZHW000815
    Car: Volkswagen Golf 7
    Mileage: 84213 km
    ------------------------------
        Control unit: 09 Central Electrics
        Part number: 5Q0937084CQ
        Software version: 0254
        Long coding:
            3B1A8B3F86A2C0020301007C1E0D8040A0010000300A80000000
        Adaptation:
            Comfort operation:
                Comfort opening:
                    activated
                Comfort closing:
                    activated
            Lights:
                Daytime running lights:
                    not activated
    ------------------------------
        Control unit: 17 Dashboard
        Part number: 5G1920750A
        Long coding: 0122A0
        Adaptation:
            Display:
                Lap timer:
                    not activated
    """

    func testBackupControlUnitExtraction() {
        let units = OBDelevenBackup.controlUnits(in: Self.sampleBackup)
        XCTAssertEqual(units.map(\.address), [0x09, 0x17])
        XCTAssertEqual(units[0].name, "Central Electrics")
        XCTAssertEqual(units[0].coding?.hex, "3B1A8B3F86A2C0020301007C1E0D8040A0010000300A80000000")
        XCTAssertEqual(units[0].partNumber, "5Q0937084CQ")
        XCTAssertEqual(units[1].coding?.hex, "0122A0")
    }

    func testBackupConversion() throws {
        let csv = try OBDelevenBackup.convert(Self.sampleBackup)
        XCTAssertTrue(csv.contains("Comfort operation;Comfort opening;activated"), csv)
        XCTAssertTrue(csv.contains(";Long coding: 3B1A8B3F86A2C0020301007C1E0D8040A0010000300A80000000"), csv)
        var options = OBDelevenBackup.Options()
        options.format = .full
        options.delimiter = ","
        let full = try OBDelevenBackup.convert(Self.sampleBackup, options: options)
        XCTAssertTrue(full.contains("09,Adaptation,Lights,Daytime running lights,not activated"), full)
        XCTAssertThrowsError(try OBDelevenBackup.convert("nothing here"))
    }
}
