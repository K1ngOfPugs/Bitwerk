import Foundation

/// FIFO async mutex: runs one operation at a time, in call order.
/// Diagnostic adapters can only have one request in flight.
public final class AsyncSerialGate: @unchecked Sendable {
    private let lock = NSLock()
    private var busy = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    public init() {}

    public func run<T>(_ operation: () async throws -> T) async rethrows -> T {
        await acquire()
        defer { release() }
        return try await operation()
    }

    private func acquire() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            lock.lock()
            if busy {
                waiters.append(continuation)
                lock.unlock()
            } else {
                busy = true
                lock.unlock()
                continuation.resume()
            }
        }
    }

    private func release() {
        lock.lock()
        if waiters.isEmpty {
            busy = false
            lock.unlock()
        } else {
            let next = waiters.removeFirst()
            lock.unlock()
            next.resume()
        }
    }
}

/// Thread safe box for a value.
public final class Locked<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value
    public init(_ value: Value) { self.value = value }
    public func get() -> Value { lock.lock(); defer { lock.unlock() }; return value }
    public func set(_ newValue: Value) { lock.lock(); value = newValue; lock.unlock() }
    @discardableResult
    public func mutate<T>(_ body: (inout Value) -> T) -> T { lock.lock(); defer { lock.unlock() }; return body(&value) }
}

public enum Delay {
    public static func sleep(seconds: Double) async throws {
        guard seconds > 0 else { return }
        try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    }
}

/// Protocol traffic log line, shown in the app's log screen.
public struct LogLine: Identifiable, Hashable, Sendable {
    public enum Kind: String, Sendable { case tx, rx, info, warning, error, wire }
    public let id: UInt64
    public let date: Date
    public let kind: Kind
    public let text: String

    public init(id: UInt64, date: Date = Date(), kind: Kind, text: String) {
        self.id = id
        self.date = date
        self.kind = kind
        self.text = text
    }
}

/// Collects log lines from every layer. Thread safe; the UI polls `snapshot()`.
public final class DiagnosticLog: @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [LogLine] = []
    private var counter: UInt64 = 0
    public let capacity: Int
    /// When false, raw wire bytes are not recorded (keeps the log readable).
    public var recordWire = false
    public var onAppend: ((LogLine) -> Void)?

    public init(capacity: Int = 4000) { self.capacity = capacity }

    public func add(_ kind: LogLine.Kind, _ text: String) {
        if kind == .wire && !recordWire { return }
        lock.lock()
        counter &+= 1
        let line = LogLine(id: counter, kind: kind, text: text)
        lines.append(line)
        if lines.count > capacity { lines.removeFirst(lines.count - capacity) }
        let callback = onAppend
        lock.unlock()
        callback?(line)
    }

    public func snapshot(limit: Int? = nil) -> [LogLine] {
        lock.lock(); defer { lock.unlock() }
        if let limit, lines.count > limit { return Array(lines.suffix(limit)) }
        return lines
    }

    public func clear() {
        lock.lock(); lines.removeAll(); lock.unlock()
    }

    public func export() -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss.SSS"
        return snapshot().map { "\(formatter.string(from: $0.date)) \($0.kind.rawValue.uppercased().padding(toLength: 5, withPad: " ", startingAt: 0)) \($0.text)" }
            .joined(separator: "\n")
    }
}
