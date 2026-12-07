import SwiftUI
import VAGKit

/// Long coding editor: labelled settings, byte grid with bit toggles, hex entry, review + write + verify.
struct CodingEditorView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var labelStore: LabelStore
    let unitID: String

    enum Mode: String, CaseIterable, Identifiable {
        case labels = "Settings"
        case bytes = "Bytes"
        var id: String { rawValue }
    }

    @State private var original: LongCoding?
    @State private var edited: LongCoding?
    @State private var mode: Mode = .labels
    @State private var selectedByte: ByteSelection?
    @State private var showReview = false
    @State private var showHexEditor = false
    @State private var isRefreshing = false
    @State private var search = ""
    @State private var loaded = false
    @State private var refreshError: String?

    struct ByteSelection: Identifiable {
        let index: Int
        var id: Int { index }
    }

    private var unit: ControlUnitInfo? { model.unit(id: unitID) }
    private var isLive: Bool { model.isConnected && model.units.contains { $0.id == unitID } }
    private var canWrite: Bool {
        guard isLive, let unit else { return false }
        return unit.address.proto == .uds || model.allowKWPCoding
    }

    private var changes: [CodingChange] {
        guard let original, let edited, original.count == edited.count else { return [] }
        return original.changes(to: edited)
    }

    private var resolvedLabels: [ResolvedLabel] {
        guard let unit, let coding = edited ?? original else { return [] }
        _ = labelStore.userPacks.count // re-evaluate when the user's packs change
        return LabelLibrary.shared.labels(address: unit.descriptor.address,
                                          requestID: unit.address.proto == .uds ? unit.address.requestID : nil,
                                          codingLength: coding.count,
                                          partNumber: unit.identification?.partNumber,
                                          chassisCode: model.vinInfo?.modelCode)
    }

    var body: some View {
        Group {
            if let unit, edited != nil {
                editor(unit)
            } else if let unit {
                noCoding(unit)
            } else {
                EmptyState(icon: "questionmark.circle", title: "Control unit not available", message: "Scan the vehicle again.")
            }
        }
        .screenBackground()
        .navigationTitle("Long coding")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { toolbar }
        .onAppear(perform: loadIfNeeded)
        .onChange(of: unit?.coding) { newValue in
            // The unit was re-read or written elsewhere (tweak, revert): follow it if nothing is pending.
            guard let newValue, changes.isEmpty else { return }
            original = newValue
            edited = newValue
        }
        .sheet(item: $selectedByte) { selection in
            ByteEditorSheet(byteIndex: selection.index,
                            coding: $edited,
                            original: original,
                            labels: resolvedLabels.filter { $0.label.byte == selection.index },
                            canEdit: edited != nil,
                            onNameBit: { bit, name in nameBit(selection.index, bit: bit, name: name) })
        }
        .sheet(isPresented: $showReview) {
            if let unit, let original, let edited {
                CodingReviewSheet(unit: unit, original: original, edited: edited, labels: resolvedLabels) { written in
                    self.original = written
                    self.edited = written
                }
            }
        }
        .sheet(isPresented: $showHexEditor) {
            HexEntrySheet(current: edited ?? LongCoding([]), expectedLength: original?.count) { value in
                edited = value
            }
        }
    }

    // MARK: Pieces

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .navigationBarTrailing) {
            Menu {
                if isLive {
                    Button {
                        Task { await refresh() }
                    } label: { Label("Read again from unit", systemImage: "arrow.clockwise") }
                }
                Button {
                    showHexEditor = true
                } label: { Label("Enter coding as hex", systemImage: "number") }
                .disabled(edited == nil)
                Button {
                    UIPasteboard.general.string = (edited ?? original)?.hex
                    model.show(.success, "Coding copied.")
                } label: { Label("Copy coding", systemImage: "doc.on.doc") }
                if let original {
                    ShareLink(item: shareText(original)) {
                        Label("Share backup", systemImage: "square.and.arrow.up")
                    }
                }
                if !changes.isEmpty {
                    Button(role: .destructive) {
                        edited = original
                    } label: { Label("Discard changes", systemImage: "arrow.uturn.backward") }
                }
            } label: {
                if isRefreshing { ProgressView() } else { Image(systemName: "ellipsis.circle") }
            }
            .accessibilityLabel("Coding actions")
        }
    }

    private func editor(_ unit: ControlUnitInfo) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                CodingSummaryCard(unit: unit, original: original, edited: edited, changes: changes)
                if let refreshError {
                    Callout(kind: .error, text: refreshError)
                }
                if !isLive {
                    Callout(kind: .info, text: "Read-only: connect to the car to change this coding.")
                } else if unit.address.proto == .kwp2000 && !model.allowKWPCoding {
                    Callout(kind: .warning, text: "Writing long coding over KWP2000 (older PQ cars) is experimental. You can explore the coding here; enable writing in Settings › Coding.")
                }
                if let address = unit.descriptor.address, TweakCatalog.safetyRelevantAddresses.contains(address) {
                    Callout(kind: .warning, text: "Safety-relevant control unit. Only change settings you fully understand.")
                }
                Picker("View", selection: $mode) {
                    ForEach(Mode.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)

                switch mode {
                case .labels: labelsSection
                case .bytes: bytesSection
                }
            }
            .padding(16)
            .padding(.bottom, changes.isEmpty ? 0 : 90)
        }
        .scrollDismissesKeyboard(.interactively)
        .safeAreaInset(edge: .bottom) {
            if !changes.isEmpty {
                reviewBar
            }
        }
    }

    private var reviewBar: some View {
        VStack(spacing: 8) {
            Button {
                Haptics.tap()
                showReview = true
            } label: {
                Label(canWrite ? "Review \(changes.count) change\(changes.count == 1 ? "" : "s")" : "Review changes",
                      systemImage: "checklist")
            }
            .buttonStyle(PrimaryButtonStyle())
            Button("Discard changes") { edited = original }
                .font(.footnote.weight(.semibold))
                .foregroundColor(Theme.textSecondary)
                .frame(minHeight: 32)
        }
        .padding(.horizontal, 16)
        .padding(.top, 10)
        .padding(.bottom, 6)
        .background(Theme.background.opacity(0.97).ignoresSafeArea())
    }

    @ViewBuilder
    private var labelsSection: some View {
        let labels = filteredLabels
        if resolvedLabels.isEmpty {
            Card {
                VStack(alignment: .leading, spacing: 10) {
                    Label("No labels for this control unit yet", systemImage: "tag.slash")
                        .font(.headline)
                    Text("You can still change every bit in the Bytes view. Name bits there as you learn what they do, or import a label pack in Tools.")
                        .font(.subheadline)
                        .foregroundColor(Theme.textSecondary)
                    Button("Open byte view") { mode = .bytes }
                        .buttonStyle(SecondaryButtonStyle())
                }
            }
        } else {
            VStack(alignment: .leading, spacing: 12) {
                SearchField(text: $search, prompt: "Search settings")
                let groups = Dictionary(grouping: labels) { $0.label.category ?? "Other" }
                ForEach(groups.keys.sorted(), id: \.self) { category in
                    VStack(alignment: .leading, spacing: 8) {
                        SectionTitle(category, trailing: "\(groups[category]?.count ?? 0)")
                        VStack(spacing: 0) {
                            let items = groups[category] ?? []
                            ForEach(items) { resolved in
                                CodingLabelRow(resolved: resolved, coding: $edited, original: original, canEdit: edited != nil) { byte in
                                    selectedByte = ByteSelection(index: byte)
                                }
                                if resolved.id != items.last?.id {
                                    Divider().overlay(Theme.stroke).padding(.leading, 14)
                                }
                            }
                        }
                        .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.radius, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: Theme.radius, style: .continuous).stroke(Theme.stroke))
                    }
                }
                if labels.isEmpty {
                    Text("No setting matches “\(search)”.").foregroundColor(Theme.textSecondary).font(.subheadline)
                }
                LabelSourcesFooter(labels: resolvedLabels)
            }
        }
    }

    private var filteredLabels: [ResolvedLabel] {
        let query = search.trimmingCharacters(in: .whitespaces).lowercased()
        guard !query.isEmpty else { return resolvedLabels }
        return resolvedLabels.filter {
            $0.label.name.lowercased().contains(query)
                || ($0.label.detail ?? "").lowercased().contains(query)
                || ($0.label.category ?? "").lowercased().contains(query)
        }
    }

    @ViewBuilder
    private var bytesSection: some View {
        if let edited {
            let labeledBytes = Set(resolvedLabels.map(\.label.byte))
            VStack(alignment: .leading, spacing: 10) {
                SectionTitle("Tap a byte to edit its bits", trailing: "\(edited.count) bytes")
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 62), spacing: 8)], spacing: 8) {
                    ForEach(0..<edited.count, id: \.self) { index in
                        Button {
                            Haptics.tap()
                            selectedByte = ByteSelection(index: index)
                        } label: {
                            ByteCell(index: index, value: edited[byte: index],
                                     original: original.map { $0[byte: index] },
                                     labeled: labeledBytes.contains(index))
                        }
                        .buttonStyle(.plain)
                    }
                }
                HStack(spacing: 14) {
                    LegendDot(color: Theme.accent, text: "Changed")
                    LegendDot(color: Theme.textSecondary, text: "Has labels", hollow: true)
                }
                .font(.caption)
                .foregroundColor(Theme.textSecondary)
            }
        }
    }

    private func noCoding(_ unit: ControlUnitInfo) -> some View {
        ScrollView {
            VStack(spacing: 16) {
                Card {
                    if isRefreshing {
                        ProgressRow(text: "Reading coding…")
                    } else if isLive {
                        EmptyState(icon: "slider.horizontal.below.square.filled.and.square",
                                   title: "No long coding",
                                   message: noCodingMessage(unit),
                                   actionTitle: "Read coding") {
                            Task { await refresh() }
                        }
                    } else {
                        EmptyState(icon: "slider.horizontal.below.square.filled.and.square",
                                   title: "No long coding",
                                   message: noCodingMessage(unit))
                    }
                }
                if let refreshError {
                    Callout(kind: .error, text: refreshError)
                }
            }
            .padding(16)
        }
    }

    private func noCodingMessage(_ unit: ControlUnitInfo) -> String {
        if let block = unit.codingBlock, !block.isEmpty, unit.address.proto == .kwp2000 {
            return "This unit uses short coding (\(unit.identification?.fields.first { $0.title == "Coding" }?.value ?? block.hexString)). Bitwerk edits long coding only."
        }
        return "\(unit.descriptor.name) did not report a long coding. Some control units are not coded or use adaptation channels instead."
    }

    // MARK: Actions

    private func loadIfNeeded() {
        guard !loaded else { return }
        loaded = true
        original = unit?.coding
        edited = unit?.coding
    }

    private func refresh() async {
        guard let unit else { return }
        isRefreshing = true
        refreshError = nil
        do {
            let fresh = try await model.readCurrentCoding(unit)
            var updated = unit
            updated.coding = fresh
            model.replace(updated)
            original = fresh
            edited = fresh
        } catch {
            refreshError = "Could not read the coding: \(error.userMessage)"
        }
        isRefreshing = false
    }

    private func nameBit(_ byte: Int, bit: Int, name: String) {
        guard let unit, let coding = edited ?? original else { return }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let label = CodingLabel(id: "user.\(byte).\(bit)", byte: byte, bit: bit, name: trimmed, category: "My labels")
        labelStore.addLabel(label, address: unit.descriptor.address,
                            requestID: unit.address.proto == .uds ? unit.address.requestID : nil,
                            codingLength: coding.count, unitName: unit.descriptor.name)
        model.show(.success, "Saved label “\(trimmed)”.")
    }

    private func shareText(_ coding: LongCoding) -> String {
        guard let unit else { return coding.hex }
        var lines = ["Bitwerk coding backup",
                     "Vehicle: \(model.vehicleTitle) \(model.vehicle?.vin ?? "")",
                     "Control unit: \(unit.shortAddress) \(unit.descriptor.name)"]
        if let part = unit.identification?.partNumber { lines.append("Part number: \(part)") }
        lines.append("Coding (\(coding.count) bytes): \(coding.hex)")
        lines.append("Date: \(Date().formatted(date: .abbreviated, time: .shortened))")
        return lines.joined(separator: "\n")
    }
}

// MARK: - Summary card

struct CodingSummaryCard: View {
    let unit: ControlUnitInfo
    let original: LongCoding?
    let edited: LongCoding?
    let changes: [CodingChange]

    var body: some View {
        Card {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(unit.shortAddress) · \(unit.descriptor.name)").font(.headline)
                    Text("\(edited?.count ?? 0) bytes · \(unit.address.proto == .uds ? "UDS DID 0600" : "KWP2000 1A 9A")")
                        .font(.caption)
                        .foregroundColor(Theme.textSecondary)
                }
                Spacer()
                if changes.isEmpty {
                    Pill(text: "Unchanged", color: Theme.textSecondary)
                } else {
                    Pill(text: "\(changes.count) change\(changes.count == 1 ? "" : "s")", color: Theme.accent, icon: "pencil")
                }
            }
            if let edited {
                let changed = Set(original.map { edited.changedBytes(to: $0) } ?? [])
                HexText(bytes: edited.bytes, highlight: changed)
                    .accessibilityLabel("Coding \(edited.hex)")
            }
        }
    }
}

struct ByteCell: View {
    let index: Int
    let value: UInt8
    let original: UInt8?
    let labeled: Bool

    private var changed: Bool { original.map { $0 != value } ?? false }

    var body: some View {
        VStack(spacing: 3) {
            Text("\(index)")
                .font(.caption2.monospacedDigit())
                .foregroundColor(changed ? Color.black.opacity(0.7) : Theme.textTertiary)
            Text(value.hex(2))
                .font(Theme.mono(.title3, weight: .semibold))
                .foregroundColor(changed ? .black : Theme.textPrimary)
        }
        .frame(maxWidth: .infinity, minHeight: 60)
        .background(changed ? Theme.accent : Theme.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(labeled ? (changed ? Color.black.opacity(0.4) : Theme.accent.opacity(0.45)) : Theme.stroke, lineWidth: labeled ? 1.5 : 1)
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Byte \(index), \(value.hex(2))\(changed ? ", changed" : "")\(labeled ? ", has labels" : "")")
        .accessibilityAddTraits(.isButton)
    }
}

struct LegendDot: View {
    let color: Color
    let text: String
    var hollow = false

    var body: some View {
        HStack(spacing: 5) {
            if hollow {
                RoundedRectangle(cornerRadius: 3).stroke(Theme.accent.opacity(0.6), lineWidth: 1.5).frame(width: 12, height: 12)
            } else {
                RoundedRectangle(cornerRadius: 3).fill(color).frame(width: 12, height: 12)
            }
            Text(text)
        }
    }
}

struct SearchField: View {
    @Binding var text: String
    var prompt: String

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundColor(Theme.textTertiary).accessibilityHidden(true)
            TextField(prompt, text: $text)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            if !text.isEmpty {
                Button {
                    text = ""
                } label: {
                    Image(systemName: "xmark.circle.fill").foregroundColor(Theme.textTertiary)
                }
                .accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 12)
        .frame(minHeight: 44)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

// MARK: - Label row

struct CodingLabelRow: View {
    let resolved: ResolvedLabel
    @Binding var coding: LongCoding?
    let original: LongCoding?
    let canEdit: Bool
    let openByte: (Int) -> Void

    private var label: CodingLabel { resolved.label }

    private var isChanged: Bool {
        guard let coding, let original else { return false }
        return coding.field(label.byte, mask: label.effectiveMask) != original.field(label.byte, mask: label.effectiveMask)
    }

    private var position: String {
        if let bit = label.bitIndex { return "Byte \(label.byte) · Bit \(bit)" }
        return "Byte \(label.byte) · Mask \(label.effectiveMask.hex(2))"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            control
            if let detail = label.detail, !detail.isEmpty {
                Text(detail).font(.caption).foregroundColor(Theme.textSecondary).fixedSize(horizontal: false, vertical: true)
            }
            if let prerequisites = label.prerequisites, !prerequisites.isEmpty {
                Label(prerequisites, systemImage: "info.circle")
                    .font(.caption)
                    .foregroundColor(Theme.warning)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(isChanged ? Theme.accentSoft : Color.clear)
    }

    @ViewBuilder private var control: some View {
        if let bit = label.bitIndex, label.options == nil {
            Toggle(isOn: Binding(
                get: { coding?.bit(label.byte, bit) ?? false },
                set: { value in coding?.setBit(label.byte, bit, value); Haptics.tap() }
            )) {
                title
            }
            .tint(Theme.accent)
            .disabled(!canEdit)
        } else if let options = label.options, !options.isEmpty {
            HStack(alignment: .center) {
                title
                Spacer(minLength: 8)
                Menu {
                    ForEach(options) { option in
                        Button {
                            coding?.setField(label.byte, mask: label.effectiveMask, value: option.value)
                            Haptics.tap()
                        } label: {
                            if currentValue == option.value {
                                Label(option.name, systemImage: "checkmark")
                            } else {
                                Text(option.name)
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text(currentText).lineLimit(1)
                        Image(systemName: "chevron.up.chevron.down").font(.caption)
                    }
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(Theme.accent)
                    .frame(minHeight: 44)
                }
                .disabled(!canEdit)
            }
        } else {
            Button {
                openByte(label.byte)
            } label: {
                HStack {
                    title
                    Spacer(minLength: 8)
                    Text(currentText).font(Theme.mono(.subheadline)).foregroundColor(Theme.accent)
                    Image(systemName: "chevron.right").font(.caption).foregroundColor(Theme.textTertiary)
                }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }

    private var title: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label.name).font(.subheadline.weight(.medium)).foregroundColor(Theme.textPrimary)
            HStack(spacing: 6) {
                Text(position).font(Theme.mono(.caption2)).foregroundColor(Theme.textTertiary)
                if isChanged {
                    Text("changed").font(.caption2.weight(.bold)).foregroundColor(Theme.accent)
                }
            }
        }
    }

    private var currentValue: UInt8? { coding?.field(label.byte, mask: label.effectiveMask) }

    private var currentText: String {
        guard let coding else { return "-" }
        return label.valueText(in: coding)
    }
}

struct LabelSourcesFooter: View {
    let labels: [ResolvedLabel]

    var body: some View {
        let packs = Dictionary(grouping: labels, by: { $0.pack.id }).compactMap { $0.value.first?.pack }
        VStack(alignment: .leading, spacing: 4) {
            ForEach(packs.sorted { $0.title < $1.title }) { pack in
                Text("\(pack.title) · \(pack.source)\(pack.license.map { " · \($0)" } ?? "")")
            }
            if packs.contains(where: { !$0.verified && !$0.userCreated }) {
                Text("Community labels are not verified for your exact control unit. Check the review screen before writing; every write keeps a backup in History.")
            }
        }
        .font(.caption)
        .foregroundColor(Theme.textTertiary)
        .padding(.top, 4)
    }
}

// MARK: - Byte editor

struct ByteEditorSheet: View {
    let byteIndex: Int
    @Binding var coding: LongCoding?
    let original: LongCoding?
    let labels: [ResolvedLabel]
    let canEdit: Bool
    let onNameBit: (Int, String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var hexText = ""
    @State private var namingBit: Int?
    @State private var newName = ""

    private var value: UInt8 { coding?[byte: byteIndex] ?? 0 }
    private var originalValue: UInt8? { original?[byte: byteIndex] }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack(spacing: 16) {
                        valueColumn("Hex", value.hex(2))
                        valueColumn("Decimal", "\(value)")
                        valueColumn("Binary", binary(value))
                    }
                    .padding(.vertical, 4)
                    if let originalValue, originalValue != value {
                        HStack {
                            Text("Was \(originalValue.hex(2))").foregroundColor(Theme.textSecondary)
                            Spacer()
                            Button("Restore") { coding?[byte: byteIndex] = originalValue }
                                .foregroundColor(Theme.accent)
                        }
                        .font(.subheadline)
                    }
                }
                .darkRow()

                Section {
                    ForEach((0..<8).reversed(), id: \.self) { bit in
                        bitRow(bit)
                    }
                } header: {
                    Text("Bits")
                } footer: {
                    Text("Long-press a bit to give it your own name. Your labels are stored on this phone and show up for every unit with the same address and coding length.")
                }
                .darkRow()

                let fields = labels.filter { $0.label.bitIndex == nil || $0.label.options != nil }
                if !fields.isEmpty {
                    Section("Settings in this byte") {
                        ForEach(fields) { resolved in
                            CodingLabelRow(resolved: resolved, coding: $coding, original: original, canEdit: canEdit) { _ in }
                                .listRowInsets(EdgeInsets())
                        }
                    }
                    .darkRow()
                }

                Section {
                    HStack {
                        TextField("Hex value, e.g. 3C", text: $hexText)
                            .font(Theme.mono())
                            .textInputAutocapitalization(.characters)
                            .autocorrectionDisabled()
                        Button("Set") {
                            if let v = Hex.bytes(hexText), v.count == 1 {
                                coding?[byte: byteIndex] = v[0]
                                hexText = ""
                                Haptics.tap()
                            }
                        }
                        .disabled(Hex.bytes(hexText)?.count != 1 || !canEdit)
                    }
                } header: {
                    Text("Set whole byte")
                }
                .darkRow()
            }
            .screenBackground()
            .navigationTitle("Byte \(byteIndex)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .alert("Name bit \(namingBit ?? 0)", isPresented: Binding(get: { namingBit != nil }, set: { if !$0 { namingBit = nil } })) {
                TextField("e.g. Coming home lights", text: $newName)
                Button("Save") {
                    if let bit = namingBit { onNameBit(bit, newName) }
                    namingBit = nil
                }
                Button("Cancel", role: .cancel) { namingBit = nil }
            } message: {
                Text("Byte \(byteIndex), bit \(namingBit ?? 0)")
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func valueColumn(_ title: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption).foregroundColor(Theme.textSecondary)
            Text(text).font(Theme.mono(.headline, weight: .semibold)).foregroundColor(Theme.textPrimary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func binary(_ v: UInt8) -> String {
        let s = String(v, radix: 2)
        return String(repeating: "0", count: 8 - s.count) + s
    }

    private func bitRow(_ bit: Int) -> some View {
        let names = labels.filter { $0.label.covers(byte: byteIndex, bit: bit) }.map(\.label.name)
        let isOn = coding?.bit(byteIndex, bit) ?? false
        let changed = originalValue.map { (($0 >> UInt8(bit)) & 1 == 1) != isOn } ?? false
        return Toggle(isOn: Binding(
            get: { coding?.bit(byteIndex, bit) ?? false },
            set: { coding?.setBit(byteIndex, bit, $0); Haptics.tap() }
        )) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text("Bit \(bit)").font(Theme.mono(.subheadline, weight: .semibold))
                    if changed {
                        Text("changed").font(.caption2.weight(.bold)).foregroundColor(Theme.accent)
                    }
                }
                Text(names.isEmpty ? "Unknown" : names.joined(separator: " / "))
                    .font(.caption)
                    .foregroundColor(names.isEmpty ? Theme.textTertiary : Theme.textSecondary)
                    .lineLimit(3)
            }
        }
        .tint(Theme.accent)
        .disabled(!canEdit)
        .frame(minHeight: 44)
        .contextMenu {
            Button {
                newName = names.first ?? ""
                namingBit = bit
            } label: {
                Label("Name this bit", systemImage: "tag")
            }
        }
    }
}

// MARK: - Hex entry

struct HexEntrySheet: View {
    let current: LongCoding
    let expectedLength: Int?
    let onApply: (LongCoding) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""

    private var parsed: LongCoding? { LongCoding(hex: text) }
    private var lengthOK: Bool {
        guard let parsed else { return false }
        return expectedLength == nil || parsed.count == expectedLength
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextEditor(text: $text)
                        .font(Theme.mono())
                        .frame(minHeight: 140)
                        .textInputAutocapitalization(.characters)
                        .autocorrectionDisabled()
                } header: {
                    Text("Coding (hex)")
                } footer: {
                    VStack(alignment: .leading, spacing: 4) {
                        if let parsed {
                            Text("\(parsed.count) bytes\(expectedLength.map { " · the unit expects \($0)" } ?? "")")
                                .foregroundColor(lengthOK ? Theme.textSecondary : Theme.danger)
                        } else {
                            Text("Only hex digits, spaces allowed.").foregroundColor(Theme.danger)
                        }
                        Text("Paste a coding from a backup or a forum. Nothing is written until you review it.")
                    }
                }
                .darkRow()
            }
            .screenBackground()
            .navigationTitle("Enter coding")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Apply") {
                        if let parsed { onApply(parsed) }
                        dismiss()
                    }
                    .disabled(!lengthOK)
                }
            }
            .onAppear { text = current.spacedHex }
        }
    }
}

// MARK: - Review and write

struct CodingReviewSheet: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let unit: ControlUnitInfo
    let original: LongCoding
    let edited: LongCoding
    let labels: [ResolvedLabel]
    var kind: HistoryEntry.Kind = .coding
    let onWritten: (LongCoding) -> Void

    enum Phase: Equatable {
        case review
        case writing
        case done(LongCoding)
        case failed(String)
    }

    @State private var phase: Phase = .review
    @State private var loginCode = ""
    @State private var acknowledged = false

    private var changes: [CodingChange] { original.changes(to: edited) }
    private var isSafety: Bool {
        if let a = unit.descriptor.address, TweakCatalog.safetyRelevantAddresses.contains(a) { return true }
        return changes.contains { change in
            labels.contains { $0.label.covers(byte: change.byte, bit: change.bit) && TweakCatalog.isSafetyRelated($0.label) }
        }
    }
    private var canWrite: Bool {
        model.isConnected && (unit.address.proto == .uds || model.allowKWPCoding)
    }
    private var loginValue: UInt32? {
        let trimmed = loginCode.trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty ? nil : UInt32(trimmed)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    switch phase {
                    case .done(let written):
                        resultView(success: true, text: "The control unit now reports the new coding.", coding: written)
                    case .failed(let message):
                        resultView(success: false, text: message, coding: nil)
                        reviewContent
                    default:
                        reviewContent
                    }
                }
                .padding(16)
            }
            .screenBackground()
            .navigationTitle("Review changes")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(isDone ? "Close" : "Cancel") { dismiss() }
                        .disabled(phase == .writing)
                }
            }
            .safeAreaInset(edge: .bottom) {
                if !isDone {
                    writeBar
                }
            }
            .interactiveDismissDisabled(phase == .writing)
        }
    }

    private var isDone: Bool {
        if case .done = phase { return true }
        return false
    }

    private var reviewContent: some View {
        VStack(alignment: .leading, spacing: 16) {
            Card {
                HStack {
                    AddressBadge(text: unit.shortAddress)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(unit.descriptor.name).font(.headline)
                        Text("\(changes.count) bit\(changes.count == 1 ? "" : "s") in \(Set(changes.map(\.byte)).count) byte(s)")
                            .font(.caption)
                            .foregroundColor(Theme.textSecondary)
                    }
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                SectionTitle("Changes")
                VStack(spacing: 0) {
                    ForEach(changes) { change in
                        ChangeRow(change: change, names: names(for: change))
                        if change.id != changes.last?.id {
                            Divider().overlay(Theme.stroke)
                        }
                    }
                }
                .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.radius, style: .continuous))
            }

            VStack(alignment: .leading, spacing: 8) {
                SectionTitle("Coding")
                Card {
                    Text("Current").font(.caption.weight(.semibold)).foregroundColor(Theme.textSecondary)
                    HexText(bytes: original.bytes, highlight: Set(original.changedBytes(to: edited)))
                    Text("New").font(.caption.weight(.semibold)).foregroundColor(Theme.textSecondary)
                    HexText(bytes: edited.bytes, highlight: Set(original.changedBytes(to: edited)))
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                SectionTitle("Security access (optional)")
                Card {
                    TextField("Login code, e.g. 20103", text: $loginCode)
                        .keyboardType(.numberPad)
                        .font(Theme.mono())
                        .frame(minHeight: 44)
                    Text("Only needed if the unit refuses the write (\"security access denied\"). Most units do not need one.")
                        .font(.caption)
                        .foregroundColor(Theme.textSecondary)
                }
            }

            Callout(kind: .info, text: "The current coding is saved to History before anything is written, so you can revert with one tap.")
            if unit.address.proto == .kwp2000 {
                Callout(kind: .warning, text: "Experimental: long coding over KWP2000 (service 3B 9A) has not been confirmed on every PQ control unit.")
            }
            if isSafety {
                Toggle(isOn: $acknowledged) {
                    Text("I understand this touches a safety-relevant system and I take responsibility for the change.")
                        .font(.footnote)
                }
                .tint(Theme.warning)
                .padding(12)
                .background(Theme.warning.opacity(0.12), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
            Text("Keep the ignition on and the battery above 12 V while writing.")
                .font(.caption)
                .foregroundColor(Theme.textTertiary)
        }
        .padding(.bottom, 90)
    }

    private var writeBar: some View {
        VStack(spacing: 6) {
            Button {
                Task { await write() }
            } label: {
                if phase == .writing {
                    HStack(spacing: 8) {
                        ProgressView().tint(.black)
                        Text("Writing and verifying…")
                    }
                } else {
                    Label("Write coding", systemImage: "square.and.arrow.down.on.square")
                }
            }
            .buttonStyle(PrimaryButtonStyle())
            .disabled(!canWrite || phase == .writing || (isSafety && !acknowledged) || (!loginCode.isEmpty && loginValue == nil))
            if !canWrite {
                Text(model.isConnected ? "Enable KWP2000 coding in Settings to write." : "Connect the adapter to write.")
                    .font(.caption)
                    .foregroundColor(Theme.textSecondary)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(Theme.background.opacity(0.97).ignoresSafeArea())
    }

    private func resultView(success: Bool, text: String, coding: LongCoding?) -> some View {
        Card {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: success ? "checkmark.circle.fill" : "xmark.octagon.fill")
                    .font(.system(size: 34))
                    .foregroundColor(success ? Theme.ok : Theme.danger)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(success ? "Coding written" : "Coding not written").font(.title3.weight(.bold))
                    Text(text).font(.subheadline).foregroundColor(Theme.textSecondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            if let coding {
                HexText(bytes: coding.bytes, highlight: Set(original.changedBytes(to: coding)))
                Text("Some changes only take effect after the ignition has been switched off and on again.")
                    .font(.caption)
                    .foregroundColor(Theme.textTertiary)
                Button("Done") { dismiss() }
                    .buttonStyle(PrimaryButtonStyle())
            }
        }
    }

    private func names(for change: CodingChange) -> [String] {
        labels.filter { $0.label.covers(byte: change.byte, bit: change.bit) }.map(\.label.name)
    }

    private func write() async {
        phase = .writing
        do {
            let written = try await model.applyCoding(edited, to: unit.id, kind: kind, loginCode: loginValue,
                                                       detail: changes.compactMap { names(for: $0).first }.prefix(3).joined(separator: ", "))
            onWritten(written)
            phase = .done(written)
        } catch {
            var message = error.userMessage
            if let code = (error as? DiagnosticError)?.negativeResponseCode, code == .securityAccessDenied || code == .conditionsNotCorrect {
                message += " Try again with the unit's login code."
            }
            message += " Nothing was changed, or the previous value is in History."
            phase = .failed(message)
        }
    }
}

struct ChangeRow: View {
    let change: CodingChange
    let names: [String]

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(names.isEmpty ? "Unlabelled bit" : names.joined(separator: " / "))
                    .font(.subheadline.weight(.medium))
                    .foregroundColor(Theme.textPrimary)
                Text(change.position).font(Theme.mono(.caption)).foregroundColor(Theme.textTertiary)
            }
            Spacer()
            HStack(spacing: 6) {
                StateChip(on: change.from)
                Image(systemName: "arrow.right").font(.caption.weight(.bold)).foregroundColor(Theme.textTertiary)
                StateChip(on: change.to)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("from \(change.from ? "on" : "off") to \(change.to ? "on" : "off")")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }
}

struct StateChip: View {
    let on: Bool
    var body: some View {
        Text(on ? "On" : "Off")
            .font(.caption.weight(.bold))
            .foregroundColor(on ? .black : Theme.textSecondary)
            .frame(width: 38, height: 24)
            .background(on ? Theme.accent : Theme.surfaceRaised, in: Capsule())
    }
}
