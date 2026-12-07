import Foundation
import VAGKit

enum Storage {
    static var directory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        let dir = base.appendingPathComponent("Bitwerk", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static func load<T: Decodable>(_ type: T.Type, from name: String) -> T? {
        let url = directory.appendingPathComponent(name)
        guard let data = try? Data(contentsOf: url) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(type, from: data)
    }

    static func save<T: Encodable>(_ value: T, to name: String) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(value) else { return }
        try? data.write(to: directory.appendingPathComponent(name), options: .atomic)
    }

    /// A file in the temporary directory, for sharing.
    static func exportFile(named name: String, data: Data) -> URL {
        let url = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent(name)
        try? data.write(to: url, options: .atomic)
        return url
    }
}

/// Settings keys shared by `@AppStorage` and the model.
enum SettingsKey {
    static let allowKWPCoding = "allowExperimentalKWPCoding"
    static let recordWire = "recordWireBytes"
    static let wireForm = "adapterWireForm"
    static let lastAdapterID = "lastAdapterID"
    static let readExtendedFaultData = "readExtendedFaultData"
    static let confirmBeforeWrite = "confirmBeforeWrite"
}

// MARK: - History

struct HistoryEntry: Identifiable, Codable, Hashable {
    enum Kind: String, Codable {
        case coding, tweak, revert, restore, adaptation, clearFaults

        var title: String {
            switch self {
            case .coding: return "Long coding"
            case .tweak: return "Tweak"
            case .revert: return "Revert"
            case .restore: return "Restore from backup"
            case .adaptation: return "Data identifier write"
            case .clearFaults: return "Fault memory cleared"
            }
        }

        var icon: String {
            switch self {
            case .coding: return "slider.horizontal.3"
            case .tweak: return "wand.and.stars"
            case .revert: return "arrow.uturn.backward"
            case .restore: return "tray.and.arrow.down"
            case .adaptation: return "square.and.pencil"
            case .clearFaults: return "trash"
            }
        }
    }

    enum Status: Codable, Hashable {
        case pending
        case success
        case failed(String)
    }

    var id = UUID()
    var date = Date()
    var kind: Kind
    var vin: String?
    var vehicleTitle: String?
    var unitKey: String
    var unitAddress: String
    var unitName: String
    var protocolName: String
    var did: UInt16?
    var before: String?
    var after: String?
    var detail: String?
    var status: Status = .pending

    var beforeCoding: LongCoding? { before.flatMap { LongCoding(hex: $0) } }
    var afterCoding: LongCoding? { after.flatMap { LongCoding(hex: $0) } }

    var isSuccess: Bool { if case .success = status { return true }; return false }
}

@MainActor
final class HistoryStore: ObservableObject {
    @Published private(set) var entries: [HistoryEntry] = []
    private let file = "history.json"

    init() {
        entries = Storage.load([HistoryEntry].self, from: file) ?? []
    }

    func add(_ entry: HistoryEntry) {
        entries.insert(entry, at: 0)
        persist()
    }

    func update(_ entry: HistoryEntry) {
        if let i = entries.firstIndex(where: { $0.id == entry.id }) {
            entries[i] = entry
            persist()
        }
    }

    func remove(_ ids: Set<UUID>) {
        entries.removeAll { ids.contains($0.id) }
        persist()
    }

    func clear() {
        entries.removeAll()
        persist()
    }

    private func persist() {
        Storage.save(entries, to: file)
    }

    func exportData() -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return (try? encoder.encode(entries)) ?? Data()
    }
}

// MARK: - Garage

struct SavedVehicle: Identifiable, Codable, Hashable {
    var id: String { vin ?? "unknown-\(date.timeIntervalSince1970)" }
    var vin: String?
    var title: String
    var scan: VehicleScanResult
    var date: Date
}

@MainActor
final class GarageStore: ObservableObject {
    @Published private(set) var vehicles: [SavedVehicle] = []
    private let file = "garage.json"

    init() {
        vehicles = Storage.load([SavedVehicle].self, from: file) ?? []
    }

    func save(_ scan: VehicleScanResult, title: String) {
        let entry = SavedVehicle(vin: scan.vin, title: title, scan: scan, date: scan.date)
        vehicles.removeAll { $0.vin != nil && $0.vin == scan.vin }
        vehicles.insert(entry, at: 0)
        if vehicles.count > 20 { vehicles.removeLast(vehicles.count - 20) }
        Storage.save(vehicles, to: file)
    }

    func remove(_ vehicle: SavedVehicle) {
        vehicles.removeAll { $0.id == vehicle.id }
        Storage.save(vehicles, to: file)
    }
}

// MARK: - Labels

@MainActor
final class LabelStore: ObservableObject {
    @Published private(set) var userPacks: [LabelPack] = []
    private let file = "labels.json"

    init() {
        userPacks = Storage.load([LabelPack].self, from: file) ?? []
        LabelLibrary.shared.setUserPacks(userPacks)
    }

    var allPacks: [LabelPack] { LabelLibrary.shared.allPacks }

    func importData(_ data: Data, name: String) throws -> Int {
        let packs = try LabelLibrary.importPacks(from: data, fallbackTitle: name)
        for pack in packs {
            userPacks.removeAll { $0.id == pack.id }
            userPacks.insert(pack, at: 0)
        }
        persist()
        return packs.reduce(0) { $0 + $1.labels.count }
    }

    /// Saves a label typed in the coding editor into the user's own pack for that control unit.
    func addLabel(_ label: CodingLabel, address: UInt8?, requestID: UInt32?, codingLength: Int, unitName: String) {
        let id = "user.unit.\(address.map { $0.hex(2) } ?? requestID.map { $0.hex(3) } ?? "x").\(codingLength)"
        var pack = userPacks.first { $0.id == id } ?? LabelPack(
            id: id, title: "My labels · \(unitName)", address: address, requestID: address == nil ? requestID : nil,
            codingLength: codingLength, source: "Your labels", userCreated: true, labels: [])
        pack.labels.removeAll { $0.byte == label.byte && $0.effectiveMask == label.effectiveMask }
        pack.labels.append(label)
        pack.labels.sort { ($0.byte, $0.effectiveMask) < ($1.byte, $1.effectiveMask) }
        userPacks.removeAll { $0.id == id }
        userPacks.insert(pack, at: 0)
        persist()
    }

    func remove(_ pack: LabelPack) {
        userPacks.removeAll { $0.id == pack.id }
        persist()
    }

    private func persist() {
        Storage.save(userPacks, to: file)
        LabelLibrary.shared.setUserPacks(userPacks)
        objectWillChange.send()
    }
}
