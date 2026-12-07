import SwiftUI
import VAGKit

struct ControlUnitView: View {
    @EnvironmentObject private var model: AppModel
    let unitID: String
    @State private var isReloading = false

    private var unit: ControlUnitInfo? { model.unit(id: unitID) }
    private var isLive: Bool { model.isConnected && model.units.contains { $0.id == unitID } }

    var body: some View {
        ScrollView {
            if let unit {
                VStack(alignment: .leading, spacing: 16) {
                    UnitHeaderCard(unit: unit, isReloading: isReloading)
                    if let error = unit.errorText {
                        Callout(kind: unit.status == .unreachable ? .warning : .error, text: error)
                    }
                    if !isLive {
                        Callout(kind: .info, text: model.isConnected
                                ? "This control unit is from a saved scan. Scan the vehicle to work with it."
                                : "Offline: showing the saved scan. Connect the adapter to read live data or change coding.")
                    }
                    actions(unit)
                    IdentificationCard(unit: unit)
                }
                .padding(16)
            } else {
                EmptyState(icon: "questionmark.circle", title: "Control unit not available",
                           message: "Scan the vehicle again to load this control unit.")
                    .padding(.top, 60)
            }
        }
        .screenBackground()
        .navigationTitle(unit.map { "\($0.shortAddress) · \($0.descriptor.name)" } ?? "Control unit")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                if isLive {
                    Button {
                        Task {
                            isReloading = true
                            await model.reload(unitID, full: true)
                            isReloading = false
                        }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .disabled(isReloading)
                    .accessibilityLabel("Read again")
                }
            }
        }
        .task {
            // Full identification the first time the unit is opened.
            guard isLive, let unit, (unit.identification?.fields.count ?? 0) < 6, unit.status != .unreachable else { return }
            isReloading = true
            await model.reload(unitID, full: true)
            isReloading = false
        }
    }

    @ViewBuilder
    private func actions(_ unit: ControlUnitInfo) -> some View {
        let columns = [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)]
        LazyVGrid(columns: columns, spacing: 10) {
            NavigationLink(value: GarageRoute.faults(unit.id)) {
                ActionTile(icon: "exclamationmark.triangle.fill", title: "Fault codes",
                           detail: unit.faults.isEmpty ? "None stored" : "\(unit.faults.count) stored",
                           tint: unit.faults.isEmpty ? Theme.ok : Theme.warning)
            }
            NavigationLink(value: GarageRoute.coding(unit.id)) {
                ActionTile(icon: "slider.horizontal.3", title: "Long coding",
                           detail: unit.coding.map { "\($0.count) bytes" } ?? "Not available")
            }
            NavigationLink(value: GarageRoute.liveData(unit.id)) {
                ActionTile(icon: "waveform.path.ecg", title: "Live data",
                           detail: unit.address.proto == .kwp2000 ? "Measuring blocks" : "Data identifiers")
            }
            .disabled(!isLive)
            NavigationLink(value: GarageRoute.identifiers(unit.id)) {
                ActionTile(icon: "list.bullet.rectangle", title: unit.address.proto == .uds ? "Adaptation" : "Identification",
                           detail: unit.address.proto == .uds ? "Read / write data identifiers" : "Part numbers, coding")
            }
            .disabled(!isLive && unit.address.proto == .uds)
            NavigationLink(value: GarageRoute.advanced(unit.id)) {
                ActionTile(icon: "terminal", title: "Advanced", detail: "Login, session, raw requests", tint: Theme.textSecondary)
            }
            .disabled(!isLive)
        }
        .buttonStyle(.plain)
    }
}

struct ActionTile: View {
    let icon: String
    let title: String
    let detail: String
    var tint: Color = Theme.accent
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Image(systemName: icon)
                .font(.title3)
                .foregroundColor(tint)
                .accessibilityHidden(true)
            Text(title).font(.headline).foregroundColor(Theme.textPrimary)
            Text(detail).font(.caption).foregroundColor(Theme.textSecondary).lineLimit(2)
        }
        .frame(maxWidth: .infinity, minHeight: 96, alignment: .topLeading)
        .padding(14)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.radius, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Theme.radius, style: .continuous).stroke(Theme.stroke))
        .opacity(isEnabled ? 1 : 0.45)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

struct UnitHeaderCard: View {
    let unit: ControlUnitInfo
    var isReloading = false

    var body: some View {
        Card {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: unit.descriptor.symbol)
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundColor(Theme.accent)
                    .frame(width: 48, height: 48)
                    .background(Theme.accentSoft, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(unit.descriptor.name).font(.title3.weight(.bold)).foregroundColor(Theme.textPrimary)
                    HStack(spacing: 6) {
                        Pill(text: "Address \(unit.shortAddress)", color: Theme.accent)
                        Pill(text: unit.address.proto == .uds ? "UDS" : "KWP2000", color: Theme.textSecondary)
                    }
                }
                Spacer(minLength: 0)
                if isReloading {
                    ProgressView().tint(Theme.accent)
                }
            }
            if let ident = unit.identification {
                VStack(alignment: .leading, spacing: 6) {
                    if let part = ident.partNumber, !part.isEmpty {
                        KeyValueRow(title: "Part number", value: ControlUnitIdentification.formatPartNumber(part), monospaced: true)
                    }
                    if let sw = ident.softwareVersion, !sw.isEmpty {
                        KeyValueRow(title: "Software", value: sw, monospaced: true)
                    }
                    if let system = ident.systemName, !system.isEmpty {
                        KeyValueRow(title: "System", value: system)
                    }
                }
            }
            HStack(spacing: 8) {
                statusPill
                if let date = unit.lastScan {
                    Text("Read \(date.formatted(date: .omitted, time: .shortened))")
                        .font(.caption)
                        .foregroundColor(Theme.textTertiary)
                }
            }
        }
    }

    @ViewBuilder private var statusPill: some View {
        switch unit.status {
        case .ok: Pill(text: "No faults", color: Theme.ok, icon: "checkmark")
        case .faults: Pill(text: "\(unit.faults.count) fault\(unit.faults.count == 1 ? "" : "s")", color: Theme.warning, icon: "exclamationmark.triangle.fill")
        case .unreachable: Pill(text: "Not responding", color: Theme.textSecondary, icon: "wifi.slash")
        case .error: Pill(text: "Error", color: Theme.danger, icon: "xmark")
        case .notScanned: Pill(text: "Not read yet", color: Theme.textSecondary)
        }
    }
}

struct IdentificationCard: View {
    let unit: ControlUnitInfo

    var body: some View {
        let fields = unit.identification?.fields ?? []
        if !fields.isEmpty || unit.codingBlock != nil {
            VStack(alignment: .leading, spacing: 10) {
                SectionTitle("Identification", trailing: "Long-press to copy")
                Card {
                    ForEach(fields) { field in
                        KeyValueRow(title: field.title, value: field.value, monospaced: looksLikeCode(field.value))
                        if field.id != fields.last?.id {
                            Divider().overlay(Theme.stroke)
                        }
                    }
                    if let coding = unit.coding {
                        Divider().overlay(Theme.stroke)
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Long coding").font(.subheadline).foregroundColor(Theme.textSecondary)
                            HexText(bytes: coding.bytes)
                        }
                    }
                }
            }
        }
    }

    private func looksLikeCode(_ value: String) -> Bool {
        value.count >= 4 && value.allSatisfy { $0.isNumber || $0.isUppercase || $0 == " " || $0 == "." || $0 == "-" }
    }
}

// MARK: - Fault codes

struct FaultsView: View {
    @EnvironmentObject private var model: AppModel
    let unitID: String
    @State private var confirmClear = false
    @State private var isClearing = false
    @State private var isReading = false

    private var unit: ControlUnitInfo? { model.unit(id: unitID) }
    private var isLive: Bool { model.isConnected && model.units.contains { $0.id == unitID } }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if let unit {
                    summary(unit)
                    if unit.faults.isEmpty {
                        Card {
                            EmptyState(icon: "checkmark.seal.fill", title: "No fault codes",
                                       message: "\(unit.descriptor.name) has nothing stored in its fault memory.")
                        }
                    } else {
                        ForEach(unit.faults) { fault in
                            FaultCard(fault: fault)
                        }
                        Text("Descriptions come from a community database and may not match your exact control unit.")
                            .font(.caption)
                            .foregroundColor(Theme.textTertiary)
                            .padding(.top, 4)
                    }
                }
            }
            .padding(16)
            .padding(.bottom, 80)
        }
        .screenBackground()
        .navigationTitle("Fault codes")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .navigationBarTrailing) {
                if let unit, !unit.faults.isEmpty {
                    ShareLink(item: report(unit)) {
                        Image(systemName: "square.and.arrow.up")
                    }
                    .accessibilityLabel("Share fault codes")
                }
                if isLive {
                    Button {
                        Task {
                            isReading = true
                            await model.reload(unitID, full: false)
                            isReading = false
                        }
                    } label: {
                        if isReading { ProgressView() } else { Image(systemName: "arrow.clockwise") }
                    }
                    .disabled(isReading || isClearing)
                    .accessibilityLabel("Read fault memory again")
                }
            }
        }
        .safeAreaInset(edge: .bottom) {
            if isLive, let unit, !unit.faults.isEmpty {
                Button {
                    confirmClear = true
                } label: {
                    if isClearing {
                        ProgressView().tint(.black)
                    } else {
                        Label("Clear fault codes", systemImage: "trash")
                    }
                }
                .buttonStyle(PrimaryButtonStyle(color: Theme.warning))
                .disabled(isClearing)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(Theme.background.opacity(0.96))
            }
        }
        .confirmationDialog("Clear the fault memory?", isPresented: $confirmClear, titleVisibility: .visible) {
            Button("Clear fault codes", role: .destructive) {
                Task {
                    isClearing = true
                    await model.clearFaults(unitID)
                    isClearing = false
                }
            }
        } message: {
            Text("Codes whose cause is still present come back right away. Share the list first if you need it.")
        }
    }

    private func summary(_ unit: ControlUnitInfo) -> some View {
        let active = unit.faults.filter(\.isActive).count
        return HStack(spacing: 10) {
            Stat(value: "\(unit.faults.count)", label: "Stored", color: unit.faults.isEmpty ? Theme.ok : Theme.warning)
            Stat(value: "\(active)", label: "Active now", color: active == 0 ? Theme.ok : Theme.danger)
            Stat(value: unit.shortAddress, label: "Address", color: Theme.accent)
        }
    }

    private func report(_ unit: ControlUnitInfo) -> String {
        var lines = ["\(model.vehicleTitle) \(model.vehicle?.vin ?? "")".trimmingCharacters(in: .whitespaces),
                     "\(unit.shortAddress) \(unit.descriptor.name)"]
        if let part = unit.identification?.partNumber { lines.append("Part number: \(part)") }
        lines.append("\(unit.faults.count) fault code(s):")
        for fault in unit.faults {
            var line = "• \(fault.code) – \(fault.title)"
            if let symptom = fault.symptom { line += " – \(symptom)" }
            line += " [\(fault.statusLabels.joined(separator: ", "))]"
            lines.append(line)
            if let env = fault.environment {
                var parts: [String] = []
                if let km = env.mileageKm { parts.append("\(km) km") }
                if let date = env.date { parts.append(date.formatted(date: .abbreviated, time: .shortened)) }
                if let occ = env.occurrences { parts.append("\(occ)×") }
                if !parts.isEmpty { lines.append("  " + parts.joined(separator: " · ")) }
            }
        }
        lines.append("Read with Bitwerk on \(Date().formatted(date: .abbreviated, time: .shortened))")
        return lines.joined(separator: "\n")
    }
}

struct FaultCard: View {
    let fault: FaultCode
    @State private var expanded = false

    private var hasDetails: Bool {
        fault.info?.meaning != nil || !(fault.info?.causes ?? []).isEmpty || !(fault.info?.fixes ?? []).isEmpty || !fault.statusLabels.isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text(fault.code)
                    .font(Theme.mono(.headline, weight: .bold))
                    .foregroundColor(fault.isActive ? Theme.danger : Theme.warning)
                    .textSelection(.enabled)
                Spacer()
                Pill(text: fault.isActive ? "Active" : "Stored",
                     color: fault.isActive ? Theme.danger : Theme.warning,
                     icon: fault.isActive ? "bolt.fill" : "clock")
            }
            Text(fault.title)
                .font(.subheadline.weight(.semibold))
                .foregroundColor(Theme.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
            if let symptom = fault.symptom {
                Text(symptom).font(.footnote).foregroundColor(Theme.textSecondary)
            }
            if let env = fault.environment {
                EnvironmentRow(environment: env)
            }
            if expanded {
                details
            }
            if hasDetails {
                Button {
                    withAnimation(.easeInOut(duration: 0.2)) { expanded.toggle() }
                } label: {
                    HStack(spacing: 4) {
                        Text(expanded ? "Less" : "Details")
                        Image(systemName: expanded ? "chevron.up" : "chevron.down")
                    }
                    .font(.footnote.weight(.semibold))
                    .foregroundColor(Theme.accent)
                    .frame(minHeight: 44)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(14)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.radius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: Theme.radius, style: .continuous)
                .stroke(fault.isActive ? Theme.danger.opacity(0.35) : Theme.stroke)
        )
    }

    @ViewBuilder private var details: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let system = fault.info?.system {
                KeyValueRow(title: "System", value: system)
            }
            if let meaning = fault.info?.meaning {
                Text(meaning).font(.footnote).foregroundColor(Theme.textSecondary).fixedSize(horizontal: false, vertical: true)
            }
            if let causes = fault.info?.causes, !causes.isEmpty {
                BulletList(title: "Possible causes", items: causes)
            }
            if let fixes = fault.info?.fixes, !fixes.isEmpty {
                BulletList(title: "What to check", items: fixes)
            }
            if !fault.statusLabels.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Status \(fault.statusByte.hex(2))").font(.caption.weight(.semibold)).foregroundColor(Theme.textSecondary)
                    Text(fault.statusLabels.joined(separator: " · ")).font(.caption).foregroundColor(Theme.textTertiary)
                }
            }
            if let raw = fault.environment?.raw, !raw.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Environment data").font(.caption.weight(.semibold)).foregroundColor(Theme.textSecondary)
                    HexText(bytes: raw, font: Theme.mono(.caption))
                }
            }
        }
        .transition(.opacity)
    }
}

struct EnvironmentRow: View {
    let environment: FaultEnvironment

    var body: some View {
        HStack(spacing: 12) {
            if let km = environment.mileageKm {
                Label("\(km.formatted()) km", systemImage: "road.lanes")
            }
            if let date = environment.date {
                Label(date.formatted(date: .abbreviated, time: .shortened), systemImage: "calendar")
            }
            if let occ = environment.occurrences {
                Label("\(occ)×", systemImage: "repeat")
            }
            if let prio = environment.priority {
                Label("Prio \(prio)", systemImage: "flag")
            }
        }
        .font(.caption)
        .foregroundColor(Theme.textSecondary)
        .labelStyle(CompactLabelStyle())
    }
}

struct CompactLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 3) {
            configuration.icon.font(.caption2)
            configuration.title
        }
    }
}

struct BulletList: View {
    let title: String
    let items: [String]

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption.weight(.semibold)).foregroundColor(Theme.textSecondary)
            ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text("•").foregroundColor(Theme.accent)
                    Text(item).foregroundColor(Theme.textPrimary).fixedSize(horizontal: false, vertical: true)
                }
                .font(.footnote)
            }
        }
    }
}
