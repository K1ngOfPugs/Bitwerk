import SwiftUI
import VAGKit

// MARK: - Tweaks

struct TweaksView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var router: Router
    @EnvironmentObject private var labelStore: LabelStore
    @State private var pending: PendingTweak?
    @State private var search = ""

    struct PendingTweak: Identifiable {
        let tweak: AvailableTweak
        let enable: Bool
        var id: String { tweak.id }
    }

    private var tweaks: [AvailableTweak] {
        _ = labelStore.userPacks.count
        let all = TweakCatalog.available(for: model.units, chassisCode: model.vinInfo?.modelCode)
        let query = search.trimmingCharacters(in: .whitespaces).lowercased()
        guard !query.isEmpty else { return all }
        return all.filter {
            $0.label.name.lowercased().contains(query) || ($0.label.detail ?? "").lowercased().contains(query)
                || $0.unit.descriptor.name.lowercased().contains(query)
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if !model.isConnected {
                    Card {
                        EmptyState(icon: "wand.and.stars", title: "One-tap tweaks",
                                   message: "Connect your adapter and scan the car. Bitwerk then lists the comfort settings it can change on your control units.",
                                   actionTitle: "Connect adapter") { router.showConnect = true }
                    }
                } else if model.units.isEmpty {
                    Card {
                        EmptyState(icon: "magnifyingglass", title: "Scan the car first",
                                   message: "Tweaks are matched to the control units and codings found by a scan.",
                                   actionTitle: model.isScanning ? nil : "Scan vehicle") {
                            Task { await model.scanVehicle() }
                        }
                    }
                } else {
                    Callout(kind: .info, text: "Tweaks are community coding labels, not verified for every car. Each change shows a review first and keeps a backup in History.")
                    SearchField(text: $search, prompt: "Search tweaks")
                    let list = tweaks
                    if list.isEmpty {
                        Card {
                            EmptyState(icon: "tag.slash", title: search.isEmpty ? "No tweaks for these control units" : "Nothing matches",
                                       message: search.isEmpty ? "None of the label packs matches your control units' coding. You can still change any bit in Garage › unit › Long coding, or import a label pack in Tools." : "Try a different word.")
                        }
                    } else {
                        let byUnit = Dictionary(grouping: list) { $0.unit.id }
                        let order = model.units.map(\.id).filter { byUnit[$0] != nil }
                        ForEach(order, id: \.self) { unitID in
                            if let items = byUnit[unitID], let first = items.first {
                                TweakGroup(unit: first.unit, tweaks: items) { tweak, enable in
                                    pending = PendingTweak(tweak: tweak, enable: enable)
                                }
                            }
                        }
                    }
                }
            }
            .padding(16)
        }
        .screenBackground()
        .navigationTitle("Tweaks")
        .sheet(item: $pending) { item in
            TweakConfirmSheet(tweak: item.tweak, enable: item.enable)
        }
    }
}

struct TweakGroup: View {
    let unit: ControlUnitInfo
    let tweaks: [AvailableTweak]
    let onToggle: (AvailableTweak, Bool) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: unit.descriptor.symbol).foregroundColor(Theme.accent).accessibilityHidden(true)
                SectionTitle("\(unit.shortAddress) \(unit.descriptor.name)", trailing: "\(tweaks.count)")
            }
            VStack(spacing: 0) {
                ForEach(tweaks) { tweak in
                    TweakRow(tweak: tweak, onToggle: onToggle)
                    if tweak.id != tweaks.last?.id {
                        Divider().overlay(Theme.stroke).padding(.leading, 14)
                    }
                }
            }
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.radius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Theme.radius, style: .continuous).stroke(Theme.stroke))
        }
    }
}

struct TweakRow: View {
    let tweak: AvailableTweak
    let onToggle: (AvailableTweak, Bool) -> Void

    var body: some View {
        Toggle(isOn: Binding(get: { tweak.isOn }, set: { onToggle(tweak, $0) })) {
            VStack(alignment: .leading, spacing: 3) {
                Text(tweak.label.name).font(.subheadline.weight(.medium)).foregroundColor(Theme.textPrimary)
                if let detail = tweak.label.detail, !detail.isEmpty {
                    Text(detail).font(.caption).foregroundColor(Theme.textSecondary).lineLimit(3)
                }
                HStack(spacing: 6) {
                    Text(tweak.category).font(.caption2.weight(.semibold)).foregroundColor(Theme.accent)
                    if let bit = tweak.bitIndex {
                        Text("Byte \(tweak.label.byte) · Bit \(bit)").font(Theme.mono(.caption2)).foregroundColor(Theme.textTertiary)
                    }
                }
            }
        }
        .tint(Theme.accent)
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(minHeight: 56)
    }
}

struct TweakConfirmSheet: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let tweak: AvailableTweak
    let enable: Bool

    @State private var writing = false
    @State private var result: (success: Bool, text: String)?

    private var newCoding: LongCoding { tweak.coding(enabled: enable) }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Card {
                        HStack(spacing: 12) {
                            Image(systemName: enable ? "togglepower" : "poweroff")
                                .font(.title2)
                                .foregroundColor(enable ? Theme.ok : Theme.textSecondary)
                                .accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("\(enable ? "Turn on" : "Turn off"): \(tweak.label.name)").font(.headline)
                                Text("\(tweak.unit.shortAddress) \(tweak.unit.descriptor.name)").font(.caption).foregroundColor(Theme.textSecondary)
                            }
                        }
                        if let detail = tweak.label.detail, !detail.isEmpty {
                            Text(detail).font(.subheadline).foregroundColor(Theme.textSecondary)
                        }
                        if let prerequisites = tweak.label.prerequisites, !prerequisites.isEmpty {
                            Callout(kind: .warning, text: "Requires: \(prerequisites)")
                        }
                    }
                    Card {
                        Text("Coding change").font(.caption.weight(.semibold)).foregroundColor(Theme.textSecondary)
                        if let bit = tweak.bitIndex {
                            HStack {
                                Text("Byte \(tweak.label.byte) · Bit \(bit)").font(Theme.mono(.subheadline))
                                Spacer()
                                StateChip(on: !enable)
                                Image(systemName: "arrow.right").font(.caption.weight(.bold)).foregroundColor(Theme.textTertiary)
                                StateChip(on: enable)
                            }
                        }
                        HexText(bytes: newCoding.bytes, highlight: Set(tweak.currentCoding.changedBytes(to: newCoding)))
                    }
                    Text("Source: \(tweak.resolved.pack.title) · \(tweak.resolved.pack.source)")
                        .font(.caption)
                        .foregroundColor(Theme.textTertiary)
                    if let result {
                        Callout(kind: result.success ? .success : .error, text: result.text)
                    }
                }
                .padding(16)
            }
            .screenBackground()
            .navigationTitle("Apply tweak")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(result?.success == true ? "Close" : "Cancel") { dismiss() }.disabled(writing)
                }
            }
            .safeAreaInset(edge: .bottom) {
                if result?.success != true {
                    Button {
                        Task { await apply() }
                    } label: {
                        if writing {
                            HStack(spacing: 8) { ProgressView().tint(.black); Text("Writing…") }
                        } else {
                            Label(enable ? "Turn on" : "Turn off", systemImage: "checkmark")
                        }
                    }
                    .buttonStyle(PrimaryButtonStyle())
                    .disabled(writing || !model.isConnected)
                    .padding(16)
                    .background(Theme.background.opacity(0.97).ignoresSafeArea())
                }
            }
            .interactiveDismissDisabled(writing)
        }
        .presentationDetents([.medium, .large])
    }

    private func apply() async {
        guard let bit = tweak.bitIndex else { return }
        writing = true
        do {
            // Start from the unit's current coding, not the one from the scan.
            var coding = try await model.readCurrentCoding(tweak.unit)
            coding.setBit(tweak.label.byte, bit, enable)
            try await model.applyCoding(coding, to: tweak.unit.id, kind: .tweak,
                                        detail: "\(tweak.label.name) → \(enable ? "On" : "Off")")
            result = (true, "Done. Some changes need the ignition switched off and on again.")
            Haptics.success()
            try? await Task.sleep(nanoseconds: 900_000_000)
            dismiss()
            model.show(.success, "\(tweak.label.name) turned \(enable ? "on" : "off").")
        } catch {
            result = (false, "Not changed: \(error.userMessage)")
        }
        writing = false
    }
}

// MARK: - History

struct HistoryView: View {
    @EnvironmentObject private var history: HistoryStore
    @State private var confirmClear = false

    private var groups: [(day: Date, entries: [HistoryEntry])] {
        let calendar = Calendar.current
        let grouped = Dictionary(grouping: history.entries) { calendar.startOfDay(for: $0.date) }
        return grouped.keys.sorted(by: >).map { ($0, grouped[$0] ?? []) }
    }

    var body: some View {
        List {
            if history.entries.isEmpty {
                EmptyState(icon: "clock.arrow.circlepath", title: "No changes yet",
                           message: "Every coding or adaptation write is recorded here with the previous value, so you can undo it later.")
                    .listRowBackground(Color.clear)
            }
            ForEach(groups, id: \.day) { group in
                Section(group.day.formatted(date: .complete, time: .omitted)) {
                    ForEach(group.entries) { entry in
                        NavigationLink {
                            HistoryDetailView(entryID: entry.id)
                        } label: {
                            HistoryRow(entry: entry)
                        }
                    }
                    .onDelete { offsets in
                        history.remove(Set(offsets.map { group.entries[$0].id }))
                    }
                }
                .darkRow()
            }
        }
        .screenBackground()
        .navigationTitle("History")
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Menu {
                    ShareLink(item: String(decoding: history.exportData(), as: UTF8.self)) {
                        Label("Export as JSON", systemImage: "square.and.arrow.up")
                    }
                    Button(role: .destructive) {
                        confirmClear = true
                    } label: {
                        Label("Clear history", systemImage: "trash")
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .accessibilityLabel("History actions")
                .disabled(history.entries.isEmpty)
            }
        }
        .confirmationDialog("Delete all history?", isPresented: $confirmClear, titleVisibility: .visible) {
            Button("Delete history", role: .destructive) { history.clear() }
        } message: {
            Text("The previous values stored here are your backups. Export them first if you may need to undo a change.")
        }
    }
}

struct HistoryRow: View {
    let entry: HistoryEntry

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: entry.kind.icon)
                .foregroundColor(statusColor)
                .frame(width: 32, height: 32)
                .background(statusColor.opacity(0.14), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.detail.map { "\(entry.kind.title): \($0)" } ?? entry.kind.title)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(2)
                Text("\(entry.unitAddress) \(entry.unitName) · \(entry.date.formatted(date: .omitted, time: .shortened))")
                    .font(.caption)
                    .foregroundColor(Theme.textSecondary)
            }
            Spacer(minLength: 4)
            statusIcon
        }
        .padding(.vertical, 4)
    }

    private var statusColor: Color {
        switch entry.status {
        case .success: return Theme.ok
        case .failed: return Theme.danger
        case .pending: return Theme.warning
        }
    }

    @ViewBuilder private var statusIcon: some View {
        switch entry.status {
        case .success: Image(systemName: "checkmark.circle.fill").foregroundColor(Theme.ok).accessibilityLabel("Succeeded")
        case .failed: Image(systemName: "xmark.circle.fill").foregroundColor(Theme.danger).accessibilityLabel("Failed")
        case .pending: Image(systemName: "questionmark.circle.fill").foregroundColor(Theme.warning).accessibilityLabel("Interrupted")
        }
    }
}

struct HistoryDetailView: View {
    @EnvironmentObject private var history: HistoryStore
    @EnvironmentObject private var model: AppModel
    let entryID: UUID
    @State private var confirmRevert = false
    @State private var reverting = false
    @State private var message: (kind: Callout.Kind, text: String)?

    private var entry: HistoryEntry? { history.entries.first { $0.id == entryID } }

    var body: some View {
        ScrollView {
            if let entry {
                VStack(alignment: .leading, spacing: 16) {
                    Card {
                        HStack(spacing: 12) {
                            AddressBadge(text: entry.unitAddress)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(entry.kind.title).font(.headline)
                                Text(entry.unitName).font(.subheadline).foregroundColor(Theme.textSecondary)
                            }
                        }
                        KeyValueRow(title: "Date", value: entry.date.formatted(date: .abbreviated, time: .standard))
                        if let vehicle = entry.vehicleTitle { KeyValueRow(title: "Vehicle", value: vehicle) }
                        if let vin = entry.vin { KeyValueRow(title: "VIN", value: vin, monospaced: true) }
                        KeyValueRow(title: "Protocol", value: entry.protocolName)
                        if let did = entry.did { KeyValueRow(title: "Data identifier", value: did.hex(4), monospaced: true) }
                        if let detail = entry.detail { KeyValueRow(title: "Details", value: detail) }
                        statusRow(entry)
                    }
                    if entry.before != nil || entry.after != nil {
                        valuesCard(entry)
                    }
                    if let before = entry.beforeCoding, let after = entry.afterCoding, before.count == after.count, entry.did == nil {
                        let changes = before.changes(to: after)
                        if !changes.isEmpty {
                            VStack(alignment: .leading, spacing: 8) {
                                SectionTitle("Changed bits")
                                VStack(spacing: 0) {
                                    ForEach(changes) { change in
                                        ChangeRow(change: change, names: [])
                                    }
                                }
                                .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.radius, style: .continuous))
                            }
                        }
                    }
                    if let message {
                        Callout(kind: message.kind, text: message.text)
                    }
                    if entry.beforeCoding != nil, entry.kind != .clearFaults {
                        Button {
                            confirmRevert = true
                        } label: {
                            if reverting {
                                HStack(spacing: 8) { ProgressView().tint(.black); Text("Restoring…") }
                            } else {
                                Label("Restore previous value", systemImage: "arrow.uturn.backward")
                            }
                        }
                        .buttonStyle(PrimaryButtonStyle(color: Theme.warning))
                        .disabled(!model.isConnected || reverting)
                        if !model.isConnected {
                            Text("Connect to the same car and scan it to restore.").font(.caption).foregroundColor(Theme.textSecondary)
                        }
                    }
                }
                .padding(16)
            }
        }
        .screenBackground()
        .navigationTitle("Change")
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("Write the previous value back?", isPresented: $confirmRevert, titleVisibility: .visible) {
            Button("Restore", role: .destructive) { Task { await revert() } }
        } message: {
            Text("The current value is backed up again before restoring.")
        }
    }

    @ViewBuilder
    private func statusRow(_ entry: HistoryEntry) -> some View {
        switch entry.status {
        case .success: KeyValueRow(title: "Result", value: "Written and verified")
        case .failed(let reason): KeyValueRow(title: "Result", value: "Failed: \(reason)")
        case .pending: KeyValueRow(title: "Result", value: "Interrupted (check the unit)")
        }
    }

    private func valuesCard(_ entry: HistoryEntry) -> some View {
        let before = entry.before.flatMap { Hex.bytes($0) } ?? []
        let after = entry.after.flatMap { Hex.bytes($0) } ?? []
        let changed: Set<Int> = before.count == after.count
            ? Set(before.indices.filter { before[$0] != after[$0] })
            : []
        return Card {
            Text("Before").font(.caption.weight(.semibold)).foregroundColor(Theme.textSecondary)
            HexText(bytes: before, highlight: changed)
            Text("After").font(.caption.weight(.semibold)).foregroundColor(Theme.textSecondary)
            HexText(bytes: after, highlight: changed)
        }
    }

    private func revert() async {
        guard let entry else { return }
        reverting = true
        message = nil
        do {
            try await model.revert(entry)
            message = (.success, "Previous value restored and verified.")
        } catch {
            message = (.error, error.userMessage)
        }
        reverting = false
    }
}
