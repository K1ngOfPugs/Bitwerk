import Foundation

public enum CRC16 {
    /// CRC-16/XMODEM: polynomial 0x1021, init 0x0000, MSB first, no final XOR.
    /// `xmodem("123456789") == 0x31C3`.
    public static func xmodem<C: Collection>(_ bytes: C) -> UInt16 where C.Element == UInt8 {
        var crc: UInt16 = 0
        for byte in bytes {
            crc ^= UInt16(byte) << 8
            for _ in 0..<8 {
                crc = (crc & 0x8000) != 0 ? (crc << 1) ^ 0x1021 : crc << 1
            }
        }
        return crc
    }
}
