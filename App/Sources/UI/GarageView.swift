import SwiftUI
import VAGKit

struct GarageView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var router: Router
    @EnvironmentObject private var garage: GarageStore
    @State private var filter: UnitFilter = .all
    @State private var confirmClearAll = false
    @State private var showAddUnit = false
    @State private var clearingAll = false

    enum UnitFilter: String, CaseIterable, Identifiable {
        case all = "All"
        case faults = "With faults"
        var id: String { rawValue }
    }

    private var displayUnits: [ControlUnitInfo] {
        let units = model.isConnected ? model.units : (model.offlineVehicle?.scan.units ?? [])
        switch filter {
        case .all: return units
        case .faults: return units.filter { !$0.faults.isEmpty }
        }
    }

    private var hasVehicle: Bool {
        (model.isConnected && (model.vehicle != nil || !model.units.isEmpty)) || model.offlineVehicle != nil
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                ConnectionCard()

                if model.isScanning {
                    ScanProgressCard(progress: model.scanProgress)
                }

                if hasVehicle {
                    VehicleCard(confirmClearAll: $confirmClearAll, clearingAll: clearingAll)
                    unitsSection
                    quickActions
                } else if model.isConnected && !model.isScanning {
                    Card {
                        EmptyState(icon: "car.side.front.open", title: "Ready to scan",
                                   message: "Bitwerk finds every control unit through the gateway, then reads identification, fault memory and coding.",
                                   actionTitle: "Scan vehicle") {
                            Task { await model.scanVehicle() }
                        }
                    }
                    quickActions
                } else if !model.isConnected && model.offlineVehicle == nil {
                    Card {
                        EmptyState(icon: "cable.connector", title: "Connect your OBDeleven",
                                   message: "Works with OBDeleven 2nd gen and OBDeleven 3 / Pro over Bluetooth. No account, no credits, nothing leaves your phone.",
                                   actionTitle: "Connect adapter") {
                            router.showConnect = true
                        }
                    }
                }

                if !model.isConnected && !garage.vehicles.isEmpty {
                    savedVehicles
                }
            }
            .padding(16)
        }
        .screenBackground()
        .navigationTitle("Garage")
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                if model.isConnected {
                    Menu {
                        Button {
                            Task { await model.scanVehicle() }
                        } label: { Label("Scan again", systemImage: "arrow.clockwise") }
                        Button {
                            showAddUnit = true
                        } label: { Label("Open control unit by address", systemImage: "plus.square.on.square") }
                        Button {
                            router.garagePath.append(.obdDashboard)
                        } label: { Label("OBD-II live data", systemImage: "gauge.with.dots.needle.33percent") }
                        if !model.units.isEmpty {
                            ShareLink(item: model.scanReport()) {
                                Label("Share scan report", systemImage: "square.and.arrow.up")
                            }
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .accessibilityLabel("More actions")
                    .disabled(model.isScanning)
                } else if model.offlineVehicle != nil {
                    HStack(spacing: 16) {
                        ShareLink(item: model.scanReport()) {
                            Image(systemName: "square.and.arrow.up")
                        }
                        .accessibilityLabel("Share scan report")
                        Button("Close") { model.offlineVehicle = nil }
                    }
                }
            }
        }
        .confirmationDialog("Clear the fault memory of all control units?", isPresented: $confirmClearAll, titleVisibility: .visible) {
            Button("Clear all fault codes", role: .destructive) {
                Task {
                    clearingAll = true
                    await model.clearAllFaults()
                    clearingAll = false
                }
            }
        } message: {
            Text("Faults whose cause is still present come back immediately. Write down or share the codes first if you need them.")
        }
        .sheet(isPresented: $showAddUnit) {
            AddUnitSheet { unit in
                router.garagePath.append(.unit(unit.id))
            }
        }
    }

    private var unitsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                SectionTitle("Control units", trailing: "\(displayUnits.count)")
            }
            Picker("Filter", selection: $filter) {
                ForEach(UnitFilter.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)

            if displayUnits.isEmpty {
                Card {
                    Text(filter == .faults ? "No control unit has stored faults." : "No control units yet. Scan the vehicle.")
                        .foregroundColor(Theme.textSecondary)
                        .font(.subheadline)
                }
            } else {
                VStack(spacing: 8) {
                    ForEach(displayUnits) { unit in
                        NavigationLink(value: GarageRoute.unit(unit.id)) {
                            UnitRow(unit: unit)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private var quickActions: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionTitle("Quick access")
            HStack(spacing: 10) {
                QuickTile(icon: "gauge.with.dots.needle.67percent", title: "Live data", subtitle: "OBD-II engine") {
                    router.garagePath.append(.obdDashboard)
                }
                QuickTile(icon: "wand.and.stars", title: "Tweaks", subtitle: "One-tap coding") {
                    router.tab = .tweaks
                }
            }
            .disabled(!model.isConnected)
            .opacity(model.isConnected ? 1 : 0.5)
        }
    }

    private var savedVehicles: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionTitle("Previously scanned")
            ForEach(garage.vehicles) { saved in
                Button {
                    model.offlineVehicle = saved
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "car.fill").foregroundColor(Theme.accent).frame(width: 32)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(saved.title).foregroundColor(Theme.textPrimary)
                            Text("\(saved.vin ?? "No VIN") · \(saved.scan.units.count) units · \(saved.scan.faultCount) faults")
                                .font(.footnote)
                                .foregroundColor(Theme.textSecondary)
                            Text(saved.date.formatted(date: .abbreviated, time: .shortened))
                                .font(.caption)
                                .foregroundColor(Theme.textTertiary)
                        }
                        Spacer()
                        Image(systemName: "chevron.right").foregroundColor(Theme.textTertiary)
                    }
                    .padding(14)
                    .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.radius, style: .continuous))
                }
                .buttonStyle(.plain)
                .contextMenu {
                    Button(role: .destructive) {
                        garage.remove(saved)
                    } label: { Label("Remove", systemImage: "trash") }
                }
            }
        }
    }
}

struct QuickTile: View {
    let icon: String
    let title: String
    let subtitle: String
    let action: () -> Void

    var body: some View {
        Button(action: { Haptics.tap(); action() }) {
            VStack(alignment: .leading, spacing: 8) {
                Image(systemName: icon).font(.title3).foregroundColor(Theme.accent).accessibilityHidden(true)
                Text(title).font(.headline).foregroundColor(Theme.textPrimary)
                Text(subtitle).font(.caption).foregroundColor(Theme.textSecondary)
            }
            .frame(maxWidth: .infinity, minHeight: 92, alignment: .topLeading)
            .padding(14)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.radius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Theme.radius, style: .continuous).stroke(Theme.stroke))
        }
        .buttonStyle(.plain)
    }
}

struct ScanProgressCard: View {
    let progress: ScanProgress?

    var body: some View {
        Card {
            HStack(spacing: 14) {
                ZStack {
                    Circle().stroke(Theme.accentSoft, lineWidth: 5)
                    Circle()
                        .trim(from: 0, to: max(0.04, progress?.fraction ?? 0))
                        .stroke(Theme.accent, style: StrokeStyle(lineWidth: 5, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .animation(.easeOut(duration: 0.3), value: progress?.fraction ?? 0)
                }
                .frame(width: 44, height: 44)
                .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Scanning vehicle").font(.headline)
                    Text(progress?.phase ?? "Starting…").font(.footnote).foregroundColor(Theme.textSecondary).lineLimit(1)
                }
                Spacer()
                if let p = progress, p.total > 1 {
                    Text("\(p.completed)/\(p.total)").font(Theme.mono(.subheadline)).foregroundColor(Theme.textSecondary)
                }
            }
        }
        .accessibilityElement(children: .combine)
    }
}

struct VehicleCard: View {
    @EnvironmentObject private var model: AppModel
    @Binding var confirmClearAll: Bool
    let clearingAll: Bool

    private var scan: VehicleScanResult? { model.isConnected ? model.vehicle : model.offlineVehicle?.scan }
    private var vin: VINInfo? { scan?.vin.map { VINDecoder.decode($0) } }
    private var units: [ControlUnitInfo] { model.isConnected ? model.units : (scan?.units ?? []) }
    private var faultCount: Int { units.reduce(0) { $0 + $1.faults.count } }

    var body: some View {
        Card {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).font(.title2.weight(.bold)).foregroundColor(Theme.textPrimary)
                    if let vinText = scan?.vin {
                        Text(vinText).font(Theme.mono(.footnote)).foregroundColor(Theme.textSecondary).textSelection(.enabled)
                    }
                }
                Spacer()
                if !model.isConnected {
                    Pill(text: "Offline", color: Theme.textSecondary, icon: "icloud.slash")
                }
            }
            HStack(spacing: 10) {
                Stat(value: "\(units.count)", label: "Units", color: Theme.accent)
                Stat(value: "\(faultCount)", label: faultCount == 1 ? "Fault" : "Faults", color: faultCount == 0 ? Theme.ok : Theme.warning)
                if let km = scan?.mileageKm {
                    Stat(value: km.formatted(), label: "km", color: Theme.textPrimary)
                }
            }
            if let vin {
                HStack(spacing: 6) {
                    Pill(text: vin.platform.displayName, color: Theme.textSecondary, icon: "cpu")
                    if let m = vin.manufacturer {
                        Pill(text: m, color: Theme.textSecondary).lineLimit(1)
                    }
                }
            }
            if model.isConnected {
                HStack(spacing: 10) {
                    Button {
                        Task { await model.scanVehicle() }
                    } label: {
                        Label("Scan", systemImage: "arrow.clockwise")
                    }
                    .buttonStyle(SecondaryButtonStyle())
                    .disabled(model.isScanning)

                    Button {
                        confirmClearAll = true
                    } label: {
                        if clearingAll {
                            ProgressView().tint(Theme.warning)
                        } else {
                            Label("Clear faults", systemImage: "trash")
                        }
                    }
                    .buttonStyle(SecondaryButtonStyle(color: Theme.warning))
                    .disabled(faultCount == 0 || model.isScanning || clearingAll)
                }
            }
            if let date = scan?.date {
                Text("Last scan \(date.formatted(date: .abbreviated, time: .shortened))")
                    .font(.caption)
                    .foregroundColor(Theme.textTertiary)
            }
        }
    }

    private var title: String {
        if !model.isConnected, let offline = model.offlineVehicle { return offline.title }
        return model.vehicleTitle
    }
}

struct Stat: View {
    let value: String
    let label: String
    let color: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value).font(.title3.weight(.bold).monospacedDigit()).foregroundColor(color)
            Text(label).font(.caption).foregroundColor(Theme.textSecondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(Theme.surfaceRaised, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .accessibilityElement(children: .combine)
    }
}

struct UnitRow: View {
    let unit: ControlUnitInfo

    var body: some View {
        HStack(spacing: 12) {
            AddressBadge(text: unit.shortAddress, color: unit.status == .unreachable ? Theme.textTertiary : Theme.accent)
            VStack(alignment: .leading, spacing: 3) {
                Text(unit.descriptor.name)
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(Theme.textPrimary)
                    .lineLimit(2)
                Text(subtitle)
                    .font(.caption)
                    .foregroundColor(Theme.textSecondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            statusView
            Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundColor(Theme.textTertiary)
                .accessibilityHidden(true)
        }
        .padding(12)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Theme.stroke))
        .accessibilityElement(children: .combine)
    }

    private var subtitle: String {
        if let s = unit.identification?.summary, !s.isEmpty { return s }
        if unit.status == .unreachable { return "Not responding" }
        return unit.address.description
    }

    @ViewBuilder private var statusView: some View {
        switch unit.status {
        case .faults:
            Pill(text: "\(unit.faults.count)", color: Theme.warning, icon: "exclamationmark.triangle.fill")
                .accessibilityLabel("\(unit.faults.count) faults")
        case .ok:
            Image(systemName: "checkmark.circle.fill").foregroundColor(Theme.ok).accessibilityLabel("No faults")
        case .unreachable:
            Image(systemName: "wifi.slash").foregroundColor(Theme.textTertiary).accessibilityLabel("Not reachable")
        case .error:
            Image(systemName: "xmark.octagon.fill").foregroundColor(Theme.danger).accessibilityLabel("Error")
        case .notScanned:
            Image(systemName: "circle.dashed").foregroundColor(Theme.textTertiary).accessibilityLabel("Not scanned")
        }
    }
}

/// Opens a control unit that the scan did not list (by VW address or CAN ids).
struct AddUnitSheet: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let onOpen: (ControlUnitInfo) -> Void
    @State private var proto: DiagnosticProtocol = .uds
    @State private var selected: String = ControlUnitCatalog.all.first?.id ?? ""
    @State private var custom = false
    @State private var requestText = "0x70E"
    @State private var responseText = "0x778"
    @State private var addressText = "09"

    var body: some View {
        NavigationStack {
            Form {
                Picker("Protocol", selection: $proto) {
                    Text("UDS (CAN)").tag(DiagnosticProtocol.uds)
                    Text("KWP2000 (TP2.0)").tag(DiagnosticProtocol.kwp2000)
                }
                .pickerStyle(.segmented)
                .darkRow()

                if proto == .uds {
                    Section("Control unit") {
                        Toggle("Custom CAN ids", isOn: $custom)
                        if custom {
                            TextField("Request id (hex)", text: $requestText).font(Theme.mono())
                            TextField("Response id (hex)", text: $responseText).font(Theme.mono())
                        } else {
                            Picker("Unit", selection: $selected) {
                                ForEach(ControlUnitCatalog.all) { d in
                                    Text("\(d.addressText) \(d.name)").tag(d.id)
                                }
                            }
                        }
                    }
                    .darkRow()
                } else {
                    Section {
                        TextField("VW address (hex), e.g. 09", text: $addressText).font(Theme.mono())
                    } header: {
                        Text("TP2.0 logical address")
                    } footer: {
                        Text("The gateway (19) answers on logical address 1F.")
                    }
                    .darkRow()
                }
                Section {
                    Button("Open control unit") { open() }
                        .disabled(address == nil)
                }
                .darkRow()
            }
            .screenBackground()
            .textInputAutocapitalization(.characters)
            .autocorrectionDisabled()
            .navigationTitle("Open by address")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            }
        }
    }

    private var address: ECUAddress? {
        switch proto {
        case .uds:
            if custom {
                guard let req = Hex.number(requestText), let resp = Hex.number(responseText) else { return nil }
                return .uds(req, resp)
            }
            return ControlUnitCatalog.all.first { $0.id == selected }?.udsAddress
        case .kwp2000:
            guard let a = Hex.number(addressText), a <= 0xFF else { return nil }
            return .tp20(UInt8(a) == 0x19 ? 0x1F : UInt8(a))
        }
    }

    private func open() {
        guard let address else { return }
        let name = custom ? nil : ControlUnitCatalog.all.first { $0.id == selected }?.name
        let unit = model.addManualUnit(address, name: name)
        dismiss()
        onOpen(unit)
    }
}
