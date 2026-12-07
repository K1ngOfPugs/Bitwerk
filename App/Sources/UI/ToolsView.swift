import SwiftUI
import UniformTypeIdentifiers
import VAGKit

struct ToolsView: View {
    var body: some View {
        List {
            Section("Coding") {
                NavigationLink { CodingCompareView() } label: {
                    ToolRow(icon: "arrow.left.arrow.right", title: "Compare codings", subtitle: "Find the bits that differ between two codings")
                }
                NavigationLink { BinaryTableView() } label: {
                    ToolRow(icon: "tablecells", title: "Coding to binary", subtitle: "Byte-by-byte bit table")
                }
                NavigationLink { LabelPacksView() } label: {
                    ToolRow(icon: "tag", title: "Label packs", subtitle: "Import and manage coding labels")
                }
                NavigationLink { BackupToolView() } label: {
                    ToolRow(icon: "tray.full", title: "OBDeleven backup", subtitle: "Read a backup, restore codings, export CSV")
                }
            }
            .darkRow()
            Section("Look up") {
                NavigationLink { DTCLookupView() } label: {
                    ToolRow(icon: "exclamationmark.bubble", title: "Fault codes", subtitle: "Descriptions, causes and fixes")
                }
                NavigationLink { PRCodeView() } label: {
                    ToolRow(icon: "barcode", title: "PR codes", subtitle: "Decode the factory option sticker")
                }
                NavigationLink { VINDecoderView() } label: {
                    ToolRow(icon: "car.circle", title: "VIN decoder", subtitle: "Brand, model, year and platform")
                }
            }
            .darkRow()
            Section("Calculators") {
                NavigationLink { SVMCodeView() } label: {
                    ToolRow(icon: "key", title: "SVM code", subtitle: "Calculate the SVM code from a login code")
                }
            }
            .darkRow()
            Section("Diagnostics") {
                NavigationLink { LogView() } label: {
                    ToolRow(icon: "doc.text.magnifyingglass", title: "Communication log", subtitle: "Every request and response")
                }
            }
            .darkRow()
        }
        .screenBackground()
        .navigationTitle("Tools")
    }
}

struct ToolRow: View {
    let icon: String
    let title: String
    let subtitle: String

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 17, weight: .semibold))
                .foregroundColor(Theme.accent)
                .frame(width: 36, height: 36)
                .background(Theme.accentSoft, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.body.weight(.medium))
                Text(subtitle).font(.caption).foregroundColor(Theme.textSecondary)
            }
        }
        .padding(.vertical, 4)
    }
}

/// Hex input with validation used by the coding tools.
struct HexInput: View {
    let title: String
    @Binding var text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.caption.weight(.semibold)).foregroundColor(Theme.textSecondary)
            TextField("e.g. 0122A0", text: $text, axis: .vertical)
                .font(Theme.mono())
                .lineLimit(1...6)
                .textInputAutocapitalization(.characters)
                .autocorrectionDisabled()
                .padding(12)
                .background(Theme.surfaceRaised, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            if !text.isEmpty, Hex.bytes(text) == nil {
                Text("Only hex digits (0-9, A-F) and spaces.").font(.caption).foregroundColor(Theme.danger)
            }
        }
    }
}

struct BitStrip: View {
    let value: UInt8
    var highlight: [Bool] = []

    var body: some View {
        HStack(spacing: 3) {
            ForEach((0..<8).reversed(), id: \.self) { bit in
                let on = (value >> UInt8(bit)) & 1 == 1
                // `highlight` is ordered bit 7 … bit 0, like the strip itself.
                let marked = highlight.count == 8 && highlight[7 - bit]
                Text(on ? "1" : "0")
                    .font(Theme.mono(.caption, weight: .bold))
                    .foregroundColor(marked ? .black : (on ? Theme.textPrimary : Theme.textTertiary))
                    .frame(width: 20, height: 24)
                    .background(marked ? Theme.accent : Theme.surfaceRaised, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Bits \(String(value, radix: 2))")
    }
}

// MARK: - Compare

struct CodingCompareView: View {
    @State private var left = ""
    @State private var right = ""
    @State private var onlyDifferences = true

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Card {
                    HexInput(title: "Coding A", text: $left)
                    HexInput(title: "Coding B", text: $right)
                    Toggle("Only bytes that differ", isOn: $onlyDifferences).tint(Theme.accent)
                }
                if let rows = CodingCompare.compare(left, right, onlyDifferences: onlyDifferences), !left.isEmpty, !right.isEmpty {
                    let differing = rows.filter(\.differs).count
                    SectionTitle("Result", trailing: differing == 0 ? "Identical" : "\(differing) byte(s) differ")
                    VStack(spacing: 6) {
                        ForEach(rows) { row in
                            HStack(spacing: 10) {
                                Text("\(row.byte)").font(Theme.mono(.caption)).foregroundColor(Theme.textTertiary).frame(width: 28, alignment: .trailing)
                                Text(row.left.hex(2)).font(Theme.mono(.subheadline, weight: .semibold))
                                Image(systemName: "arrow.right").font(.caption2).foregroundColor(Theme.textTertiary)
                                Text(row.right.map { $0.hex(2) } ?? "--").font(Theme.mono(.subheadline, weight: .semibold))
                                    .foregroundColor(row.differs ? Theme.accent : Theme.textPrimary)
                                Spacer()
                                BitStrip(value: row.right ?? row.left, highlight: row.differingBits)
                            }
                            .padding(8)
                            .background(Theme.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        }
                    }
                    if Hex.bytes(left)?.count != Hex.bytes(right)?.count {
                        Callout(kind: .warning, text: "The codings have different lengths.")
                    }
                }
            }
            .padding(16)
        }
        .scrollDismissesKeyboard(.interactively)
        .screenBackground()
        .navigationTitle("Compare codings")
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct BinaryTableView: View {
    @State private var text = ""
    @State private var onlySet = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Card {
                    HexInput(title: "Coding", text: $text)
                    Toggle("Hide bytes that are 00", isOn: $onlySet).tint(Theme.accent)
                }
                if let rows = CodingCompare.binaryTable(text, onlySetBytes: onlySet), !text.isEmpty {
                    HStack {
                        Text("Byte").frame(width: 40, alignment: .leading)
                        Text("Hex").frame(width: 36, alignment: .leading)
                        Spacer()
                        Text("Bit 7 … Bit 0")
                    }
                    .font(.caption.weight(.semibold))
                    .foregroundColor(Theme.textSecondary)
                    ForEach(rows) { row in
                        HStack {
                            Text("\(row.byte)").font(Theme.mono(.subheadline)).foregroundColor(Theme.textTertiary).frame(width: 40, alignment: .leading)
                            Text(row.left.hex(2)).font(Theme.mono(.subheadline, weight: .bold)).frame(width: 36, alignment: .leading)
                            Spacer()
                            BitStrip(value: row.left)
                        }
                        .padding(.vertical, 2)
                    }
                }
            }
            .padding(16)
        }
        .scrollDismissesKeyboard(.interactively)
        .screenBackground()
        .navigationTitle("Coding to binary")
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - Label packs

struct LabelPacksView: View {
    @EnvironmentObject private var labelStore: LabelStore
    @EnvironmentObject private var model: AppModel
    @State private var showImporter = false
    @State private var showPaste = false
    @State private var pasteText = ""
    @State private var message: (kind: Callout.Kind, text: String)?

    var body: some View {
        List {
            if let message {
                Callout(kind: message.kind, text: message.text).listRowBackground(Color.clear)
            }
            Section {
                Button {
                    showImporter = true
                } label: {
                    Label("Import file (JSON or text)", systemImage: "square.and.arrow.down")
                }
                Button {
                    showPaste = true
                } label: {
                    Label("Paste labels", systemImage: "doc.on.clipboard")
                }
                if !labelStore.userPacks.isEmpty, let data = try? LabelLibrary.exportData(labelStore.userPacks) {
                    ShareLink(item: String(decoding: data, as: UTF8.self)) {
                        Label("Export your labels", systemImage: "square.and.arrow.up")
                    }
                }
            } footer: {
                Text("Supported: Bitwerk JSON, vibesODB2 JSON, and text lines like “B11 b2 Daytime running lights” or “Byte 3 Bit 4: Coming home”.")
            }
            .darkRow()

            if !labelStore.userPacks.isEmpty {
                Section("Your packs") {
                    ForEach(labelStore.userPacks) { pack in
                        PackRow(pack: pack)
                    }
                    .onDelete { offsets in
                        let packs = offsets.map { labelStore.userPacks[$0] }
                        packs.forEach { labelStore.remove($0) }
                    }
                }
                .darkRow()
            }

            Section {
                ForEach(labelStore.allPacks.filter { !$0.userCreated }) { pack in
                    PackRow(pack: pack)
                }
            } header: {
                Text("Built in")
            } footer: {
                Text("Built-in labels come from the vibesODB2 project (MIT license). They are community knowledge and not verified for every car.")
            }
            .darkRow()
        }
        .screenBackground()
        .navigationTitle("Label packs")
        .navigationBarTitleDisplayMode(.inline)
        .fileImporter(isPresented: $showImporter, allowedContentTypes: [.json, .plainText, .text, .data]) { result in
            switch result {
            case .success(let url): importFile(url)
            case .failure(let error): message = (.error, error.localizedDescription)
            }
        }
        .sheet(isPresented: $showPaste) {
            NavigationStack {
                Form {
                    Section {
                        TextEditor(text: $pasteText).font(Theme.mono(.footnote)).frame(minHeight: 220)
                    } footer: {
                        Text("One label per line. The labels are stored for the control unit and coding length you choose when you open the coding editor. Tip: name bits directly in the coding editor's byte view.")
                    }
                    .darkRow()
                }
                .screenBackground()
                .navigationTitle("Paste labels")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { showPaste = false } }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Import") {
                            importData(Data(pasteText.utf8), name: "Pasted labels")
                            showPaste = false
                        }
                        .disabled(pasteText.isEmpty)
                    }
                }
            }
        }
    }

    private func importFile(_ url: URL) {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        do {
            let data = try Data(contentsOf: url)
            importData(data, name: url.deletingPathExtension().lastPathComponent)
        } catch {
            message = (.error, "Could not read the file: \(error.localizedDescription)")
        }
    }

    private func importData(_ data: Data, name: String) {
        do {
            let count = try labelStore.importData(data, name: name)
            message = (.success, "Imported \(count) label\(count == 1 ? "" : "s").")
        } catch {
            message = (.error, error.localizedDescription)
        }
    }
}

struct PackRow: View {
    let pack: LabelPack

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(pack.title).font(.subheadline.weight(.medium))
                Spacer()
                Text("\(pack.labels.count)").font(Theme.mono(.caption)).foregroundColor(Theme.textSecondary)
            }
            Text(subtitle).font(.caption).foregroundColor(Theme.textSecondary).lineLimit(2)
        }
        .padding(.vertical, 2)
    }

    private var subtitle: String {
        var parts: [String] = []
        if let a = pack.address { parts.append("Address \(a.hex(2))") }
        if let r = pack.requestID { parts.append("CAN \(r.hex(3))") }
        if let n = pack.codingLength { parts.append("\(n) bytes") }
        if let chassis = pack.chassisCodes, !chassis.isEmpty { parts.append(chassis.joined(separator: "/")) }
        parts.append(pack.source)
        return parts.joined(separator: " · ")
    }
}

// MARK: - OBDeleven backup

struct BackupToolView: View {
    @EnvironmentObject private var model: AppModel
    @State private var text = ""
    @State private var fileName: String?
    @State private var showImporter = false
    @State private var error: String?
    @State private var options = OBDelevenBackup.Options()
    @State private var restore: RestoreTarget?

    struct RestoreTarget: Identifiable {
        let unit: ControlUnitInfo
        let coding: LongCoding
        var id: String { unit.id }
    }

    private var entries: [OBDelevenBackup.ControlUnitEntry] {
        text.isEmpty ? [] : OBDelevenBackup.controlUnits(in: text)
    }

    private var converted: String? {
        guard !text.isEmpty else { return nil }
        return try? OBDelevenBackup.convert(text, options: options)
    }

    var body: some View {
        List {
            Section {
                Button {
                    showImporter = true
                } label: {
                    Label(fileName ?? "Open backup file", systemImage: "doc.badge.plus")
                }
                Button {
                    if let pasted = UIPasteboard.general.string { text = pasted; fileName = "Pasted backup" }
                } label: {
                    Label("Paste from clipboard", systemImage: "doc.on.clipboard")
                }
            } footer: {
                Text("Export a backup in the OBDeleven app (vehicle › backups › share) and open it here. Everything stays on this phone.")
            }
            .darkRow()

            if let error {
                Callout(kind: .error, text: error).listRowBackground(Color.clear)
            }

            if !entries.isEmpty {
                Section("Control units in the backup") {
                    ForEach(entries) { entry in
                        BackupEntryRow(entry: entry, liveUnit: liveUnit(for: entry)) { unit, coding in
                            restore = RestoreTarget(unit: unit, coding: coding)
                        }
                    }
                }
                .darkRow()

                Section {
                    Picker("Layout", selection: $options.format) {
                        ForEach(OBDelevenBackup.Format.allCases, id: \.self) { Text($0.rawValue.capitalized).tag($0) }
                    }
                    Picker("Separator", selection: $options.delimiter) {
                        Text("Semicolon").tag(";")
                        Text("Comma").tag(",")
                        Text("Tab").tag("\t")
                    }
                    Toggle("Adaptations", isOn: $options.includeAdaptationData)
                    Toggle("Advanced identification", isOn: $options.includeAdvancedIdentification)
                    if let converted {
                        ShareLink(item: converted) {
                            Label("Export spreadsheet (CSV)", systemImage: "square.and.arrow.up")
                        }
                    }
                } header: {
                    Text("Convert")
                } footer: {
                    Text("Converter ported from obd-tools by Adrian Gast (MIT).")
                }
                .darkRow()
            } else if !text.isEmpty {
                Text("No control units found. Is this an OBDeleven backup?").foregroundColor(Theme.textSecondary).listRowBackground(Color.clear)
            }
        }
        .screenBackground()
        .navigationTitle("OBDeleven backup")
        .navigationBarTitleDisplayMode(.inline)
        .fileImporter(isPresented: $showImporter, allowedContentTypes: [.plainText, .text, .json, .data]) { result in
            switch result {
            case .success(let url):
                let access = url.startAccessingSecurityScopedResource()
                defer { if access { url.stopAccessingSecurityScopedResource() } }
                if let data = try? Data(contentsOf: url), let string = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) {
                    text = string
                    fileName = url.lastPathComponent
                    error = nil
                } else {
                    error = "Could not read \(url.lastPathComponent)."
                }
            case .failure(let failure):
                error = failure.localizedDescription
            }
        }
        .sheet(item: $restore) { target in
            if let current = target.unit.coding {
                CodingReviewSheet(unit: target.unit, original: current, edited: target.coding, labels: [], kind: .restore) { _ in }
            }
        }
    }

    private func liveUnit(for entry: OBDelevenBackup.ControlUnitEntry) -> ControlUnitInfo? {
        guard model.isConnected else { return nil }
        return model.units.first { $0.descriptor.address == entry.address }
    }
}

struct BackupEntryRow: View {
    let entry: OBDelevenBackup.ControlUnitEntry
    let liveUnit: ControlUnitInfo?
    let onRestore: (ControlUnitInfo, LongCoding) -> Void

    private var state: (text: String, color: Color)? {
        guard let backup = entry.coding else { return nil }
        guard let unit = liveUnit, let current = unit.coding else { return nil }
        if current == backup { return ("Same as car", Theme.ok) }
        if current.count != backup.count { return ("Different length", Theme.danger) }
        return ("\(current.changes(to: backup).count) bit(s) differ", Theme.warning)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                AddressBadge(text: entry.address.hex(2))
                VStack(alignment: .leading, spacing: 2) {
                    Text(entry.name).font(.subheadline.weight(.medium))
                    if let part = entry.partNumber {
                        Text(part).font(Theme.mono(.caption)).foregroundColor(Theme.textSecondary)
                    }
                }
                Spacer()
                if let state {
                    Pill(text: state.text, color: state.color)
                }
            }
            if let coding = entry.coding {
                HexText(bytes: coding.bytes, font: Theme.mono(.caption))
                if let unit = liveUnit, let current = unit.coding, current != coding, current.count == coding.count {
                    Button {
                        onRestore(unit, coding)
                    } label: {
                        Label("Restore this coding", systemImage: "arrow.uturn.backward")
                    }
                    .buttonStyle(SecondaryButtonStyle())
                }
            }
        }
        .padding(.vertical, 4)
    }
}

// MARK: - Look-ups

struct DTCLookupView: View {
    @State private var query = ""
    @State private var results: [(code: String, info: DTCInfo)] = []

    var body: some View {
        List {
            Section {
                SearchField(text: $query, prompt: "Code or words, e.g. P0401 or EGR")
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets())
            }
            if results.isEmpty && !query.isEmpty {
                Text("No match.").foregroundColor(Theme.textSecondary).listRowBackground(Color.clear)
            }
            ForEach(results, id: \.code) { item in
                NavigationLink {
                    DTCDetailView(code: item.code, info: item.info)
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.code).font(Theme.mono(.subheadline, weight: .bold)).foregroundColor(Theme.accent)
                        Text(item.info.title).font(.subheadline).lineLimit(2)
                    }
                }
                .darkRow()
            }
        }
        .screenBackground()
        .navigationTitle("Fault codes")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: query) {
            let q = query.trimmingCharacters(in: .whitespaces)
            guard q.count >= 2 else { results = []; return }
            try? await Task.sleep(nanoseconds: 250_000_000)
            if Task.isCancelled { return }
            let found = await Task.detached(priority: .userInitiated) { DTCDatabase.shared.search(q, limit: 100) }.value
            if !Task.isCancelled { results = found }
        }
    }
}

struct DTCDetailView: View {
    let code: String
    let info: DTCInfo

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Card {
                    Text(code).font(Theme.mono(.title2, weight: .bold)).foregroundColor(Theme.accent)
                    Text(info.title).font(.headline)
                    if let system = info.system { KeyValueRow(title: "System", value: system) }
                    if let severity = info.severity { KeyValueRow(title: "Severity", value: severity.capitalized) }
                }
                if let meaning = info.meaning {
                    Card { Text(meaning).font(.subheadline).foregroundColor(Theme.textSecondary) }
                }
                if let causes = info.causes, !causes.isEmpty {
                    Card { BulletList(title: "Possible causes", items: causes) }
                }
                if let fixes = info.fixes, !fixes.isEmpty {
                    Card { BulletList(title: "What to check", items: fixes) }
                }
                Text("Community database (vibesODB2, MIT). Always confirm with the workshop manual.")
                    .font(.caption)
                    .foregroundColor(Theme.textTertiary)
            }
            .padding(16)
        }
        .screenBackground()
        .navigationTitle(code)
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct PRCodeView: View {
    @State private var text = ""

    private var results: [PRCodeDatabase.Entry] {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 2 else { return [] }
        let codes = PRCodeDatabase.split(trimmed)
        let lookup = PRCodeDatabase.shared.lookup(codes, onlyFound: true)
        return lookup.isEmpty ? PRCodeDatabase.shared.search(trimmed, limit: 60) : lookup
    }

    var body: some View {
        List {
            Section {
                TextField("Codes from the sticker, e.g. 1KD 0A2 or a word", text: $text, axis: .vertical)
                    .font(Theme.mono())
                    .lineLimit(1...5)
                    .textInputAutocapitalization(.characters)
                    .autocorrectionDisabled()
                    .frame(minHeight: 44)
            } footer: {
                Text("The PR code sticker is in the spare wheel well and in the service book.")
            }
            .darkRow()
            ForEach(results) { entry in
                HStack(alignment: .top, spacing: 12) {
                    Text(entry.code).font(Theme.mono(.subheadline, weight: .bold)).foregroundColor(Theme.accent).frame(width: 48, alignment: .leading)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(entry.description).font(.subheadline)
                        Text(entry.group).font(.caption).foregroundColor(Theme.textSecondary)
                    }
                }
                .darkRow()
            }
        }
        .screenBackground()
        .navigationTitle("PR codes")
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct VINDecoderView: View {
    @EnvironmentObject private var model: AppModel
    @State private var vin = ""

    var body: some View {
        List {
            Section {
                TextField("17 characters", text: $vin)
                    .font(Theme.mono(.title3))
                    .textInputAutocapitalization(.characters)
                    .autocorrectionDisabled()
                    .frame(minHeight: 44)
                if let carVIN = model.vehicle?.vin, carVIN != vin {
                    Button("Use the connected car's VIN") { vin = carVIN }
                }
            }
            .darkRow()
            let trimmed = vin.trimmingCharacters(in: .whitespaces).uppercased()
            if trimmed.count == 17 {
                let info = VINDecoder.decode(trimmed)
                Section {
                    KeyValueRow(title: "Manufacturer", value: info.manufacturer ?? "Unknown")
                    if let brand = info.brand { KeyValueRow(title: "Brand", value: brand.displayName) }
                    KeyValueRow(title: "Model", value: info.modelName.map { "\($0) (\(info.modelCode))" } ?? info.modelCode)
                    if let year = info.modelYear { KeyValueRow(title: "Model year", value: "\(year)") }
                    KeyValueRow(title: "Plant", value: info.plantCode)
                    KeyValueRow(title: "Serial", value: info.serial, monospaced: true)
                    KeyValueRow(title: "Platform", value: info.platform.displayName)
                    if !info.isValidFormat {
                        Text("This VIN contains characters a VIN cannot have (I, O, Q).").font(.caption).foregroundColor(Theme.warning)
                    }
                }
                .darkRow()
            } else if !trimmed.isEmpty {
                Text("\(trimmed.count) of 17 characters").foregroundColor(Theme.textSecondary).listRowBackground(Color.clear)
            }
        }
        .screenBackground()
        .navigationTitle("VIN decoder")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            if vin.isEmpty, let carVIN = model.vehicle?.vin { vin = carVIN }
        }
    }
}

struct SVMCodeView: View {
    @State private var input = ""

    private var result: Result<String, Error>? {
        let trimmed = input.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return nil }
        return Result { try SVMKey.compute(trimmed) }
    }

    var body: some View {
        List {
            Section {
                TextField("Login code (5 digits) or SVM code (4 hex)", text: $input)
                    .font(Theme.mono(.title3))
                    .textInputAutocapitalization(.characters)
                    .autocorrectionDisabled()
                    .frame(minHeight: 44)
            } footer: {
                Text("Converts between a 5-digit decimal login code and the 4-digit hexadecimal SVM code (XOR with C9D2).")
            }
            .darkRow()
            if let result {
                Section("Result") {
                    switch result {
                    case .success(let value):
                        HStack {
                            Text(value).font(Theme.mono(.title, weight: .bold)).foregroundColor(Theme.accent).textSelection(.enabled)
                            Spacer()
                            Button {
                                UIPasteboard.general.string = value
                            } label: {
                                Image(systemName: "doc.on.doc")
                            }
                            .accessibilityLabel("Copy")
                        }
                    case .failure(let error):
                        Text(error.localizedDescription).foregroundColor(Theme.danger)
                    }
                }
                .darkRow()
            }
        }
        .screenBackground()
        .navigationTitle("SVM code")
        .navigationBarTitleDisplayMode(.inline)
    }
}
