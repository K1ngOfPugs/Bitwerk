import Combine
import SwiftUI
import VAGKit

struct SettingsView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var history: HistoryStore
    @EnvironmentObject private var garage: GarageStore
    @EnvironmentObject private var labelStore: LabelStore
    @AppStorage(SettingsKey.allowKWPCoding) private var allowKWPCoding = false
    @AppStorage(SettingsKey.recordWire) private var recordWire = false
    @AppStorage(SettingsKey.wireForm) private var wireForm = ""
    @State private var confirmForget = false

    private var version: String {
        let short = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "1"
        return "\(short) (\(build))"
    }

    var body: some View {
        Form {
            Section {
                if model.isConnected, let info = model.adapterInfo {
                    KeyValueRow(title: "Connected", value: info.name)
                    ForEach(info.details.sorted(by: { $0.key < $1.key }), id: \.key) { item in
                        KeyValueRow(title: item.key, value: item.value, monospaced: true)
                    }
                    Button("Disconnect", role: .destructive) { model.disconnect() }
                } else {
                    Text("No adapter connected").foregroundColor(Theme.textSecondary)
                }
                Picker("Frame format", selection: $wireForm) {
                    Text("Automatic").tag("")
                    ForEach(OBDelevenAdapter.WireForm.allCases, id: \.self) { form in
                        Text(form.displayName).tag(form.rawValue)
                    }
                }
            } header: {
                Text("Adapter")
            } footer: {
                Text("Bitwerk detects how your adapter's firmware frames messages and remembers it. Choose a format only if detection fails.")
            }
            .darkRow()

            Section {
                Toggle("Allow coding over KWP2000", isOn: $allowKWPCoding)
                    .tint(Theme.warning)
            } header: {
                Text("Coding")
            } footer: {
                Text("Older PQ cars (about 2004–2014, e.g. Golf 5/6, Passat B6/B7) use KWP2000. Writing long coding there is experimental: it has not been confirmed on every control unit. UDS cars (MQB and newer) are not affected by this switch. Every write keeps a backup in History.")
            }
            .darkRow()

            Section {
                NavigationLink { LogView() } label: {
                    Label("Communication log", systemImage: "doc.text.magnifyingglass")
                }
                Toggle("Log raw Bluetooth bytes", isOn: $recordWire)
                    .tint(Theme.accent)
                    .onChange(of: recordWire) { model.log.recordWire = $0 }
            } header: {
                Text("Troubleshooting")
            } footer: {
                Text("If something does not work with your car, export the log and attach it to a GitHub issue. It contains your VIN; remove it if you prefer.")
            }
            .darkRow()

            Section("Data on this phone") {
                KeyValueRow(title: "History entries", value: "\(history.entries.count)")
                KeyValueRow(title: "Saved vehicles", value: "\(garage.vehicles.count)")
                KeyValueRow(title: "Your label packs", value: "\(labelStore.userPacks.count)")
                Button("Forget saved vehicles", role: .destructive) { confirmForget = true }
                    .disabled(garage.vehicles.isEmpty)
            }
            .darkRow()

            Section {
                KeyValueRow(title: "Version", value: version)
                Link(destination: URL(string: "https://github.com/K1ngOfPugs/Bitwerk")!) {
                    Label("Source code and updates", systemImage: "chevron.left.forwardslash.chevron.right")
                }
                NavigationLink { LicensesView() } label: {
                    Label("Licenses and credits", systemImage: "doc.plaintext")
                }
            } header: {
                Text("About")
            } footer: {
                Text("Bitwerk is an independent open-source project. It is not affiliated with OBDeleven / Voltasit or the Volkswagen Group. Coding changes are made at your own risk; keep the battery charged and never code while driving.")
            }
            .darkRow()
        }
        .screenBackground()
        .navigationTitle("Settings")
        .confirmationDialog("Forget all saved vehicles?", isPresented: $confirmForget, titleVisibility: .visible) {
            Button("Forget vehicles", role: .destructive) {
                garage.vehicles.forEach { garage.remove($0) }
            }
        }
    }
}

struct LicensesView: View {
    private let credits: [(name: String, license: String, use: String)] = [
        ("obd-tools (Adrian Gast)", "MIT", "OBDeleven backup converter and PR code list"),
        ("vibesODB2 (orviwan)", "MIT", "Fault code descriptions and coding label packs"),
        ("obd11-re", "CC0 / MIT", "OBDeleven Bluetooth framing reference"),
        ("OBDLevelControl, vagcan, PyVCDS", "Various", "Protocol facts (no code copied)"),
        ("vag-uds-ids (ConnorHowell)", "Facts", "Control unit CAN id reference (no code or text copied)"),
    ]

    var body: some View {
        List {
            Section {
                ForEach(credits, id: \.name) { credit in
                    VStack(alignment: .leading, spacing: 3) {
                        HStack {
                            Text(credit.name).font(.subheadline.weight(.medium))
                            Spacer()
                            Text(credit.license).font(.caption.weight(.semibold)).foregroundColor(Theme.accent)
                        }
                        Text(credit.use).font(.caption).foregroundColor(Theme.textSecondary)
                    }
                    .padding(.vertical, 2)
                }
            } footer: {
                Text("Bitwerk itself is released under the MIT license. Full license texts are in the NOTICE file of the repository.")
            }
            .darkRow()
        }
        .screenBackground()
        .navigationTitle("Licenses")
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct LogView: View {
    @EnvironmentObject private var model: AppModel
    @State private var lines: [LogLine] = []
    @State private var filter: Filter = .all
    @State private var paused = false
    private let timer = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    enum Filter: String, CaseIterable, Identifiable {
        case all = "All"
        case bus = "Requests"
        case problems = "Problems"
        var id: String { rawValue }
    }

    private var visible: [LogLine] {
        switch filter {
        case .all: return lines
        case .bus: return lines.filter { $0.kind == .tx || $0.kind == .rx }
        case .problems: return lines.filter { $0.kind == .warning || $0.kind == .error }
        }
    }

    var body: some View {
        List {
            Picker("Filter", selection: $filter) {
                ForEach(Filter.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .listRowBackground(Color.clear)
            if visible.isEmpty {
                Text("Nothing logged yet.").foregroundColor(Theme.textSecondary).listRowBackground(Color.clear)
            }
            ForEach(visible.reversed()) { line in
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(line.date.formatted(date: .omitted, time: .standard))
                        Text(line.kind.rawValue.uppercased()).foregroundColor(color(line.kind))
                    }
                    .font(Theme.mono(.caption2))
                    .foregroundColor(Theme.textTertiary)
                    Text(line.text)
                        .font(Theme.mono(.caption))
                        .foregroundColor(Theme.textPrimary)
                        .textSelection(.enabled)
                }
                .darkRow()
            }
        }
        .screenBackground()
        .navigationTitle("Communication log")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .navigationBarTrailing) {
                Button {
                    paused.toggle()
                } label: {
                    Image(systemName: paused ? "play.fill" : "pause.fill")
                }
                .accessibilityLabel(paused ? "Resume" : "Pause")
                ShareLink(item: model.log.export()) {
                    Image(systemName: "square.and.arrow.up")
                }
                .accessibilityLabel("Export log")
                Button {
                    model.log.clear()
                    lines = []
                } label: {
                    Image(systemName: "trash")
                }
                .accessibilityLabel("Clear log")
            }
        }
        .onAppear { lines = model.log.snapshot(limit: 1500) }
        .onReceive(timer) { _ in
            if !paused { lines = model.log.snapshot(limit: 1500) }
        }
    }

    private func color(_ kind: LogLine.Kind) -> Color {
        switch kind {
        case .tx: return Theme.accent
        case .rx: return Theme.ok
        case .warning: return Theme.warning
        case .error: return Theme.danger
        case .info, .wire: return Theme.textSecondary
        }
    }
}
