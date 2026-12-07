import Foundation

/// A one-tap coding change ("app"): one labeled bit in one control unit.
public struct AvailableTweak: Identifiable, Hashable, Sendable {
    public var unit: ControlUnitInfo
    public var resolved: ResolvedLabel
    public var currentCoding: LongCoding

    public var id: String { unit.id + "/" + resolved.id }
    public var label: CodingLabel { resolved.label }
    public var category: String { label.category ?? "Other" }

    public var bitIndex: Int? { label.bitIndex }

    /// Current state (bit labels only).
    public var isOn: Bool {
        guard let bit = bitIndex else { return false }
        return currentCoding.bit(label.byte, bit)
    }

    /// The coding after toggling this tweak.
    public func coding(enabled: Bool) -> LongCoding {
        var c = currentCoding
        if let bit = bitIndex { c.setBit(label.byte, bit, enabled) }
        return c
    }
}

public enum TweakCatalog {
    /// Labels that must never be offered as one-tap tweaks (safety systems), matched on name.
    static let blockedWords = ["airbag", "seat belt", "seatbelt", "belt warning", "isofix", "crash", "pretension", "brake assist", "esc off", "abs"]

    public static func isAllowedAsTweak(_ label: CodingLabel) -> Bool {
        let name = (label.name + " " + (label.category ?? "")).lowercased()
        return label.bitIndex != nil && !blockedWords.contains { name.contains($0) }
    }

    /// Tweaks available for the scanned units (units must have a coding whose length matches a pack).
    public static func available(for units: [ControlUnitInfo], chassisCode: String? = nil, library: LabelLibrary = .shared) -> [AvailableTweak] {
        var out: [AvailableTweak] = []
        for unit in units {
            guard let coding = unit.coding, !coding.isEmpty, unit.address.proto == .uds else { continue }
            let labels = library.labels(address: unit.descriptor.address, requestID: unit.address.requestID, codingLength: coding.count,
                                        partNumber: unit.identification?.partNumber, chassisCode: chassisCode)
            for resolved in labels where isAllowedAsTweak(resolved.label) {
                out.append(AvailableTweak(unit: unit, resolved: resolved, currentCoding: coding))
            }
        }
        return out.sorted { ($0.category, $0.label.name) < ($1.category, $1.label.name) }
    }
}
