import Foundation

/// A bidirectional byte pipe to an adapter (BLE characteristic, loopback simulator, ...).
///
/// Implementations deliver every received chunk through `onReceive` (from any thread),
/// in order, and report a dropped connection through `onDisconnect`.
public protocol ByteLink: AnyObject {
    var onReceive: (([UInt8]) -> Void)? { get set }
    var onDisconnect: ((Error?) -> Void)? { get set }
    /// Writes bytes to the adapter. Implementations split into transport sized chunks.
    func write(_ bytes: [UInt8]) async throws
    var isOpen: Bool { get }
    /// Human readable description, e.g. "BLE FFE1 write+notify".
    var linkDescription: String { get }
}
