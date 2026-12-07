import Foundation

/// Software Version Management (SVM) key helper — port of obd-tools "SVM" (MIT, Adrian Gast).
///
/// Clears the "1555 / B201A Software version management" fault: the key read from the
/// infotainment unit's "Confirmation of installation change" adaptation channel is XORed with 0xC9D2.
/// A 5 digit input is treated as decimal, a 4 digit input as hexadecimal.
public enum SVMKey {
    public enum Failure: Error, LocalizedError {
        case invalidInput
        public var errorDescription: String? { "Must be a 4-digit hexadecimal or a 5-digit decimal number" }
    }

    public static func compute(_ input: String) throws -> String {
        let value = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.count == 5, let n = Int(value, radix: 10) {
            return String(n ^ 0xC9D2, radix: 10)
        }
        if value.count == 4, let n = Int(value, radix: 16) {
            return String(n ^ 0xC9D2, radix: 16)
        }
        throw Failure.invalidInput
    }
}

/// VAG PR (equipment) code lookup with the obd-tools database (MIT).
public final class PRCodeDatabase: @unchecked Sendable {
    public static let shared = PRCodeDatabase()

    public struct Entry: Hashable, Sendable, Identifiable {
        public var code: String
        public var group: String
        public var description: String
        public var id: String { code }
    }

    private let lock = NSLock()
    private var entries: [String: Entry]?

    public init() {}

    private struct File: Decodable { var codes: [[String]] }

    private func loaded() -> [String: Entry] {
        lock.lock(); defer { lock.unlock() }
        if let entries { return entries }
        var map: [String: Entry] = [:]
        if let url = Bundle.module.url(forResource: "pr-codes", withExtension: "json"),
           let data = try? Data(contentsOf: url),
           let file = try? JSONDecoder().decode(File.self, from: data) {
            for row in file.codes where row.count >= 3 {
                map[row[0].uppercased()] = Entry(code: row[0], group: row[1], description: row[2])
            }
        }
        entries = map
        return map
    }

    public var count: Int { loaded().count }

    /// Looks up each code (duplicates removed, order kept). Unknown codes are returned with
    /// group/description "Unknown" unless `onlyFound` is set.
    public func lookup(_ codes: [String], onlyFound: Bool = false) -> [Entry] {
        let all = loaded()
        var seen = Set<String>()
        var out: [Entry] = []
        for raw in codes {
            let code = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !code.isEmpty, seen.insert(code.uppercased()).inserted else { continue }
            if let e = all[code.uppercased()] {
                out.append(e)
            } else if !onlyFound {
                out.append(Entry(code: code, group: "Unknown", description: "Unknown"))
            }
        }
        return out
    }

    /// Splits free text (sticker transcription, `+`/`,`/space separated) into PR codes.
    public static func split(_ text: String) -> [String] {
        text.components(separatedBy: CharacterSet(charactersIn: " ,;+\n\r\t/|"))
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { (2...4).contains($0.count) }
    }

    public func search(_ query: String, limit: Int = 100) -> [Entry] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return [] }
        return loaded().values
            .filter { $0.code.lowercased().contains(q) || $0.description.lowercased().contains(q) || $0.group.lowercased() == q }
            .sorted { $0.code < $1.code }
            .prefix(limit)
            .map { $0 }
    }
}
