import XCTest
@testable import VAGKit

final class CodecTests: XCTestCase {
    func testCRC16XmodemVector() {
        XCTAssertEqual(CRC16.xmodem(Array("123456789".utf8)), 0x31C3)
    }

    func testSlipWrapEscapesSpecialBytes() {
        // Vector from obd11-re probe.py selftest.
        XCTAssertEqual(OBDelevenCodec.wrap([0x01, 0x04, 0x05, 0x0F]).hexCompact, "0F0105040505050F04")
    }

    func testScrambleRoundTrip() {
        let payload: [UInt8] = [0x21, 0x02, 0x00, 0x10, 0x03]
        let scrambled = OBDelevenCodec.scramble(payload, key: 0x81)
        XCTAssertEqual(scrambled.first, 0x81)
        XCTAssertNotEqual(Array(scrambled.dropFirst()), payload)
        XCTAssertEqual(OBDelevenCodec.descramble(scrambled), payload)
    }

    func testKeyRotation() {
        XCTAssertEqual(OBDelevenCodec.rotateRight(0x81), 0xC0)
        XCTAssertEqual(OBDelevenCodec.rotateRight(0x01), 0x80)
        // Key byte applied to the first payload byte is the key itself.
        XCTAssertEqual(OBDelevenCodec.scramble([0x00, 0x00], key: 0x81), [0x81, 0x81, 0xC0])
    }

    func testEncodeDecodeRoundTripRandomPayloads() {
        for _ in 0..<500 {
            let length = Int.random(in: 1...80)
            let payload = (0..<length).map { _ in UInt8.random(in: 0...255) }
            for scrambled in [true, false] {
                let wire = OBDelevenCodec.encode(payload, scrambled: scrambled)
                XCTAssertEqual(wire.first, 0x0F)
                XCTAssertEqual(wire.last, 0x04)
                var deframer = OBDelevenDeframer()
                // Feed in random chunk sizes like BLE notifications.
                var frames: [[UInt8]] = []
                var i = 0
                while i < wire.count {
                    let n = min(Int.random(in: 1...20), wire.count - i)
                    frames += deframer.feed(wire[i..<(i + n)])
                    i += n
                }
                XCTAssertEqual(frames.count, 1)
                XCTAssertTrue(OBDelevenCodec.crcIsValid(frameBody: frames[0]))
                if scrambled || payload.first.map({ $0 & 0x80 == 0 }) == true {
                    XCTAssertEqual(OBDelevenCodec.decode(frameBody: frames[0]), payload)
                }
            }
        }
    }

    func testDeframerHandlesMultipleFramesAndGarbage() {
        let a = OBDelevenCodec.encode([0x21, 0x00], key: 0x9A)
        let b = OBDelevenCodec.encode([0x21, 0x00, 0x03, 0x00, 0x62, 0xF1, 0x90], key: 0xC4)
        var deframer = OBDelevenDeframer()
        let frames = deframer.feed([0xAA, 0xBB] + a + b)
        XCTAssertEqual(frames.count, 2)
        XCTAssertEqual(OBDelevenCodec.decode(frameBody: frames[0]), [0x21, 0x00])
        XCTAssertEqual(OBDelevenCodec.decode(frameBody: frames[1]), [0x21, 0x00, 0x03, 0x00, 0x62, 0xF1, 0x90])
        XCTAssertEqual(deframer.discardedBytes, 2)
    }

    func testDeframerRestartsOnNewStart() {
        var deframer = OBDelevenDeframer()
        let good = OBDelevenCodec.encode([0x08, 0x00, 0x03], key: 0x80)
        let frames = deframer.feed([0x0F, 0x11, 0x22] + good)
        XCTAssertEqual(frames.count, 1)
        XCTAssertEqual(OBDelevenCodec.decode(frameBody: frames[0]), [0x08, 0x00, 0x03])
    }

    func testReplyParsing() {
        XCTAssertEqual(OBDelevenReply(payload: [0x21, 0x00]), .requestAccepted)
        XCTAssertEqual(OBDelevenReply(payload: [0x21, 0x01]), .requestFailed(status: 0x01))
        XCTAssertEqual(OBDelevenReply(payload: [0x21, 0xFE]), .requestFailed(status: 0xFE))
        XCTAssertEqual(OBDelevenReply(payload: [0x21, 0x00, 0x02, 0x00, 0x50, 0x03]), .response(status: 0, data: [0x50, 0x03]))
        XCTAssertEqual(OBDelevenReply(payload: [0x20, 0x00]), .protocolSelected(status: 0))
        XCTAssertEqual(OBDelevenReply(payload: [0x22, 0x00]), .ioctl(status: 0, data: []))
        XCTAssertEqual(OBDelevenReply(payload: [0x08, 0x00, 0x03]), .device(opcode: 0x08, status: 0, data: [0x03]))
    }

    func testCommandBuilders() {
        // Ids are little endian (0x77E → 7E 07 00 00), 29-bit ids set bit 31.
        XCTAssertEqual(OBDelevenCommand.setReceiveID(0x77E), [0x22, 0x00, 0x7E, 0x07, 0x00, 0x00])
        XCTAssertEqual(OBDelevenCommand.setTransmitID(0x714), [0x22, 0x01, 0x14, 0x07, 0x00, 0x00])
        XCTAssertEqual(OBDelevenCommand.setTransmitID(0x18DA10F1, extended: true), [0x22, 0x01, 0xF1, 0x10, 0xDA, 0x98])
        XCTAssertEqual(OBDelevenCommand.request([0x10, 0x03]), [0x21, 0x02, 0x00, 0x10, 0x03])
        XCTAssertEqual(OBDelevenCommand.selectProtocol(.tp20), [0x20, 0x03])
        XCTAssertEqual(OBDelevenCommand.setLogicalAddress(0x01), [0x22, 0x00, 0x01])
        XCTAssertFalse(OBDelevenCommand.safeDeviceOpcodes.contains(0x14), "password write must never be sent")
        XCTAssertFalse(OBDelevenCommand.safeDeviceOpcodes.contains(0x16), "voltage write must never be sent")
    }

    func testTP20PrefixStripping() {
        XCTAssertEqual(OBDelevenInterface.stripTP20Prefix([0x00, 0x02, 0x50, 0x89]), [0x50, 0x89])
        XCTAssertEqual(OBDelevenInterface.stripTP20Prefix([0x00, 0x30] + [UInt8](repeating: 0x41, count: 0x30)).count, 0x30)
    }

    func testHexParsing() {
        XCTAssertEqual(Hex.bytes("0A1B"), [0x0A, 0x1B])
        XCTAssertEqual(Hex.bytes("0x0A, 0x1B"), [0x0A, 0x1B])
        XCTAssertEqual(Hex.bytes("0a 1b-2C"), [0x0A, 0x1B, 0x2C])
        XCTAssertNil(Hex.bytes("0G"))
        XCTAssertNil(Hex.bytes("ABC"))
        XCTAssertEqual(Hex.number("0x7E0"), 0x7E0)
        XCTAssertEqual(UInt8(0x2A).binaryString, "0010 1010")
    }

    func testUnframedReplyDetection() {
        XCTAssertTrue(OBDelevenAdapter.looksLikePlainReply([0x08, 0x00, 0x03]))
        XCTAssertFalse(OBDelevenAdapter.looksLikePlainReply([0x0F, 0x08, 0x00]))
        XCTAssertFalse(OBDelevenAdapter.looksLikePlainReply([0x99, 0x00]))
    }
}
