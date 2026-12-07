import Foundation

/// Reader for OBDeleven text backups.
///
/// `convert` is a port of the obd-tools "Backup Converter" (MIT, Adrian Gast): it flattens the
/// indented backup into CSV-like lines. `controlUnits` additionally extracts each control unit's
/// long coding so it can be compared with, or restored to, the car.
public enum OBDelevenBackup {

    public enum Format: String, CaseIterable, Sendable {
        /// Parent, child, value
        case compact
        /// Type, parent, child, value
        case extended
        /// Control unit, type, parent, child, value
        case full
    }

    public struct Options: Sendable {
        public var delimiter: String = ";"
        public var format: Format = .compact
        public var includeBasicBackupInfo = true
        public var includeBasicControlUnitInfo = true
        public var includeAdaptationData = true
        public var includeAdvancedIdentification = true
        public var emptyLinesBetweenControlUnits = true
        public var emptyLinesBetweenAdaptationAndIdentification = true
        public init() {}
    }

    public enum ConversionError: Error, LocalizedError {
        case invalidBackup
        case resultTooSmall
        public var errorDescription: String? {
            switch self {
            case .invalidBackup: return "Backup data seems invalid. Use the original, unmodified OBDeleven backup text."
            case .resultTooSmall: return "Converted backup size is too small."
            }
        }
    }

    struct Line {
        var indentation: Int
        var text: String
    }

    struct Section {
        var name: String
        var lines: [Line]
    }

    enum NextLevel { case invalid, equal, less, greater, end }

    // `    Control unit: 09 Central Electrics` or `\t\t09 Central Electrics`
    static let controlUnitPattern = try! NSRegularExpression(
        pattern: #"^(?: {4}[\p{L}\p{M}\s-]+:\s|\t{2})([A-F0-9]{2})\s([\p{L}\p{M}\s\-0-9]{2,})$"#, options: [.caseInsensitive])
    static let sectionPattern = try! NSRegularExpression(pattern: #"^[A-F0-9]{2}\s.+$"#, options: [.caseInsensitive])

    static func matches(_ regex: NSRegularExpression, _ text: String) -> [String]? {
        let range = NSRange(text.startIndex..., in: text)
        guard let m = regex.firstMatch(in: text, options: [], range: range) else { return nil }
        return (0..<m.numberOfRanges).map { i in Range(m.range(at: i), in: text).map { String(text[$0]) } ?? "" }
    }

    static func isDashLine(_ s: String) -> Bool {
        s.count >= 6 && s.allSatisfy { $0 == "-" }
    }

    static func prepare(_ backup: String) -> (sections: [Section], levels: [Int: Int]) {
        var sections: [Section] = []
        var levels: [Int: Int] = [:]
        var current: String?
        for rawLine in backup.components(separatedBy: "\n") {
            var line = rawLine.replacingOccurrences(of: "\r", with: "")
            // obd-tools removes the first comma only (String.replace with a string pattern).
            if let comma = line.firstIndex(of: ",") { line.remove(at: comma) }
            if line.trimmingCharacters(in: .whitespaces).isEmpty || isDashLine(line) { continue }
            let indentation = line.prefix(while: { $0 == " " || $0 == "\t" }).count
            let unit = matches(controlUnitPattern, line)
            if current == nil && unit == nil {
                current = "backupInfo"
            } else if let unit {
                current = unit[1] + " " + unit[2]
            }
            let name = current ?? "backupInfo"
            let entry = Line(indentation: indentation, text: line.trimmingCharacters(in: .whitespaces))
            if let index = sections.firstIndex(where: { $0.name == name }) {
                sections[index].lines.append(entry)
            } else {
                sections.append(Section(name: name, lines: [entry]))
            }
            levels[indentation, default: 0] += 1
        }
        return (sections, levels)
    }

    static func nextLevel(_ lines: [Line], _ index: Int) -> NextLevel {
        if index >= lines.count - 1 { return .end }
        if index < 0 { return .invalid }
        let a = lines[index].indentation, b = lines[index + 1].indentation
        if b > a { return .greater }
        if b < a { return .less }
        return .equal
    }

    /// Flattens a backup into delimited lines (obd-tools algorithm).
    public static func convert(_ backup: String, options: Options = Options()) throws -> String {
        let (sections, levelCounts) = prepare(backup)
        guard sections.count >= 2, levelCounts.count >= 2 else { throw ConversionError.invalidBackup }
        let levels = levelCounts.keys.sorted()
        let isOld = levelCounts.count == 3
        let highCount = isOld ? 2 : 3
        let high = Array(levels.suffix(highCount))
        let low = Array(levels.prefix(max(0, levels.count - highCount)))
        guard !low.isEmpty, high.count == highCount || isOld else { throw ConversionError.invalidBackup }

        var out: [String] = []
        let d = options.delimiter
        for section in sections {
            if matches(sectionPattern, section.name) == nil {
                if options.includeBasicBackupInfo {
                    out += section.lines.map { d + $0.text }
                }
                continue
            }
            if options.emptyLinesBetweenControlUnits && !out.isEmpty { out.append(d) }
            out += convertControlUnit(section, options: options, high: high, low: low)
        }
        let result = out.joined(separator: "\n")
        guard result.count > 100 else { throw ConversionError.resultTooSmall }
        return result
    }

    static func convertControlUnit(_ section: Section, options: Options, high: [Int], low: [Int]) -> [String] {
        let lines = section.lines
        let d = options.delimiter
        var out: [String] = []
        var skipNext = false
        var type: String?, level0: String?, level1: String?, level2: String?

        for (index, line) in lines.enumerated() {
            if skipNext { skipNext = false; continue }
            let indent = line.indentation
            let next = nextLevel(lines, index)

            if low.contains(indent) && (next == .equal || next == .end) {
                if !options.includeBasicControlUnitInfo && index > 0 { continue }
                out.append(d + line.text)
                continue
            } else if low.contains(indent) && next == .greater && nextLevel(lines, index + 1) == .less {
                let value = lines[index + 1].text
                out.append(d + (line.text.hasSuffix(":") ? line.text + " " + value : line.text + ": " + value))
                skipNext = true
                continue
            }

            if indent == low.last && next == .greater && nextLevel(lines, index + 1) == .greater {
                if options.emptyLinesBetweenAdaptationAndIdentification { out.append(d) }
                if options.format == .compact { out.append(d + line.text.replacingFirst(":", with: "")) }
            }

            // setHighLevelValues
            var abort = false
            if indent == low.last && next == .greater && nextLevel(lines, index + 1) == .greater {
                abort = true
                let isIdent = line.text.contains(" ")
                if !options.includeAdaptationData && !options.includeAdvancedIdentification {
                    // keep previous values
                } else if !options.includeAdaptationData && !isIdent {
                    type = nil; level0 = nil; level1 = nil; level2 = nil
                } else if !options.includeAdvancedIdentification && isIdent {
                    type = nil; level0 = nil; level1 = nil; level2 = nil
                } else {
                    type = line.text.replacingFirst(":", with: ""); level0 = nil; level1 = nil; level2 = nil
                }
            } else if high.count > 0 && indent == high[0] && next == .greater && (nextLevel(lines, index + 1) == .equal || nextLevel(lines, index + 1) == .greater) {
                level0 = line.text.replacingFirst(":", with: "")
                abort = true
            } else if level0 != nil && high.count > 1 && indent == high[1] && (next == .equal || next == .greater) {
                level1 = line.text.replacingFirst(":", with: "")
                abort = true
            } else if level0 != nil && level1 != nil && high.count > 2 && indent == high[2] && (next == .less || next == .end) {
                // obd-tools only accepts `.less` here, which drops the last value of every control unit.
                level2 = line.text.replacingFirst(":", with: "")
            }
            if abort { continue }

            if let t = type, let l0 = level0, let l1 = level1, let l2 = level2 {
                let unitAddress = String(section.name.prefix(while: { $0 != " " }))
                switch options.format {
                case .compact: out.append([l0, l1, l2].joined(separator: d))
                case .extended: out.append([t, l0, l1, l2].joined(separator: d))
                case .full: out.append([unitAddress, t, l0, l1, l2].joined(separator: d))
                }
                // obd-tools keeps type/level0/level1 and only resets level2.
                level2 = nil
            }
        }
        return out
    }

    // MARK: Coding extraction

    public struct ControlUnitEntry: Hashable, Sendable, Identifiable {
        public var address: UInt8
        public var name: String
        public var coding: LongCoding?
        public var partNumber: String?
        public var lines: [String]
        public var id: UInt8 { address }
    }

    /// Control units found in a backup, with their long coding where present.
    public static func controlUnits(in backup: String) -> [ControlUnitEntry] {
        let (sections, _) = prepare(backup)
        var units: [ControlUnitEntry] = []
        for section in sections {
            guard matches(sectionPattern, section.name) != nil,
                  let address = UInt8(section.name.prefix(2), radix: 16) else { continue }
            let name = String(section.name.dropFirst(3)).trimmingCharacters(in: .whitespaces)
            var coding: LongCoding?
            var part: String?
            let lines = section.lines
            for (i, line) in lines.enumerated() {
                let lower = line.text.lowercased()
                func valueAfterColonOrNextLine() -> String? {
                    if let colon = line.text.firstIndex(of: ":") {
                        let rest = line.text[line.text.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                        if !rest.isEmpty { return rest }
                    }
                    if i + 1 < lines.count, lines[i + 1].indentation > line.indentation { return lines[i + 1].text }
                    return nil
                }
                if coding == nil, lower.hasPrefix("long coding") || lower.hasPrefix("coding") {
                    if let v = valueAfterColonOrNextLine(), let c = LongCoding(hex: v), c.count >= 1,
                       v.replacingOccurrences(of: " ", with: "").count % 2 == 0 {
                        coding = c
                    }
                }
                if part == nil, lower.hasPrefix("system part number") || lower.hasPrefix("part number") || lower.hasPrefix("spare part number") {
                    part = valueAfterColonOrNextLine()
                }
            }
            units.append(ControlUnitEntry(address: address, name: name, coding: coding, partNumber: part, lines: lines.map(\.text)))
        }
        return units
    }
}

extension String {
    func replacingFirst(_ target: String, with replacement: String) -> String {
        guard let range = range(of: target) else { return self }
        return replacingCharacters(in: range, with: replacement)
    }
}
