import SwiftUI
import VAGKit

struct RootView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var router: Router

    var body: some View {
        TabView(selection: $router.tab) {
            NavigationStack(path: $router.garagePath) {
                GarageView()
                    .navigationDestination(for: GarageRoute.self) { route in
                        destination(route)
                    }
            }
            .tabItem { Label("Garage", systemImage: "car.fill") }
            .tag(AppTab.garage)

            NavigationStack { TweaksView() }
                .tabItem { Label("Tweaks", systemImage: "wand.and.stars") }
                .tag(AppTab.tweaks)

            NavigationStack { ToolsView() }
                .tabItem { Label("Tools", systemImage: "wrench.and.screwdriver.fill") }
                .tag(AppTab.tools)

            NavigationStack { HistoryView() }
                .tabItem { Label("History", systemImage: "clock.arrow.circlepath") }
                .tag(AppTab.history)

            NavigationStack { SettingsView() }
                .tabItem { Label("Settings", systemImage: "gearshape.fill") }
                .tag(AppTab.settings)
        }
        .tint(Theme.accent)
        .sheet(isPresented: $router.showConnect) {
            ConnectSheet()
        }
        .overlay(alignment: .top) {
            BannerOverlay()
        }
        .task {
            await LaunchAutomation.run(model: model, router: router)
        }
    }

    @ViewBuilder
    private func destination(_ route: GarageRoute) -> some View {
        switch route {
        case .unit(let id): ControlUnitView(unitID: id)
        case .faults(let id): FaultsView(unitID: id)
        case .coding(let id): CodingEditorView(unitID: id)
        case .liveData(let id): LiveDataView(unitID: id)
        case .identifiers(let id): IdentifiersView(unitID: id)
        case .advanced(let id): AdvancedView(unitID: id)
        case .obdDashboard: OBDDashboardView()
        }
    }
}

/// Transient message shown at the top of the screen.
struct BannerOverlay: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        Group {
            if let banner = model.banner {
                Callout(kind: banner.kind, text: banner.text)
                    .background(Theme.surfaceRaised, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .shadow(color: .black.opacity(0.4), radius: 12, y: 4)
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .onTapGesture { model.banner = nil }
                    .task(id: banner.id) {
                        try? await Task.sleep(nanoseconds: 4_500_000_000)
                        if model.banner?.id == banner.id { model.banner = nil }
                    }
                    .accessibilityAddTraits(.isStaticText)
            }
        }
        .animation(.spring(response: 0.35, dampingFraction: 0.85), value: model.banner)
    }
}

/// Adapter status shown at the top of the garage.
struct ConnectionCard: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var router: Router

    var body: some View {
        Button {
            Haptics.tap()
            router.showConnect = true
        } label: {
            HStack(spacing: 12) {
                ZStack {
                    Circle().fill(statusColor.opacity(0.16)).frame(width: 44, height: 44)
                    if model.connection.isBusy {
                        ProgressView().tint(statusColor)
                    } else {
                        Image(systemName: model.isConnected ? "dot.radiowaves.left.and.right" : "antenna.radiowaves.left.and.right.slash")
                            .foregroundColor(statusColor)
                            .font(.system(size: 18, weight: .semibold))
                    }
                }
                .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.headline).foregroundColor(Theme.textPrimary)
                    Text(subtitle).font(.footnote).foregroundColor(Theme.textSecondary).lineLimit(2)
                }
                Spacer()
                if let v = model.batteryVoltage, model.isConnected {
                    VStack(alignment: .trailing, spacing: 2) {
                        Text(String(format: "%.1f V", v))
                            .font(Theme.mono(.headline, weight: .semibold))
                            .foregroundColor(Theme.voltageColor(v))
                        Text("Battery").font(.caption2).foregroundColor(Theme.textTertiary)
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel(String(format: "Battery %.1f volts", v))
                } else {
                    Image(systemName: "chevron.right").foregroundColor(Theme.textTertiary).accessibilityHidden(true)
                }
            }
            .padding(14)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.radius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Theme.radius, style: .continuous).stroke(Theme.stroke))
        }
        .buttonStyle(.plain)
    }

    private var statusColor: Color {
        switch model.connection {
        case .connected: return Theme.ok
        case .failed: return Theme.danger
        case .connecting, .identifying: return Theme.accent
        case .disconnected: return Theme.textTertiary
        }
    }

    private var title: String {
        switch model.connection {
        case .connected: return model.adapterInfo?.name ?? "Connected"
        case .connecting(let name): return "Connecting to \(name)…"
        case .identifying: return "Talking to the adapter…"
        case .failed: return "Connection failed"
        case .disconnected: return "No adapter connected"
        }
    }

    private var subtitle: String {
        switch model.connection {
        case .connected:
            if model.isDemo { return "Demo mode · simulated car" }
            var parts: [String] = []
            if let fw = model.adapterDetails?.firmwareVersion { parts.append("FW \(fw)") }
            if let sn = model.adapterDetails?.serialNumber { parts.append(sn) }
            return parts.isEmpty ? "Ready" : parts.joined(separator: " · ")
        case .failed(let message): return message
        case .connecting, .identifying: return "Keep the ignition on"
        case .disconnected: return "Tap to connect your OBDeleven or try the demo car"
        }
    }
}

struct ConnectSheet: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var ble: BLEManager
    @Environment(\.dismiss) private var dismiss
    @State private var connectingID: UUID?

    var body: some View {
        NavigationStack {
            List {
                if model.isConnected {
                    Section {
                        KeyValueRow(title: "Adapter", value: model.adapterInfo?.name ?? "-")
                        ForEach(model.adapterInfo?.details.sorted(by: { $0.key < $1.key }) ?? [], id: \.key) { item in
                            KeyValueRow(title: item.key, value: item.value, monospaced: true)
                        }
                        Button(role: .destructive) {
                            model.disconnect()
                        } label: {
                            Label("Disconnect", systemImage: "xmark.circle")
                        }
                    } header: {
                        Text("Connected")
                    }
                    .darkRow()
                }

                Section {
                    if let message = ble.stateDescription {
                        Callout(kind: .warning, text: message)
                    }
                    if ble.peripherals.isEmpty {
                        HStack(spacing: 12) {
                            ProgressView().tint(Theme.accent)
                            Text("Looking for adapters…").foregroundColor(Theme.textSecondary)
                        }
                        .frame(minHeight: 44)
                    }
                    ForEach(ble.peripherals) { peripheral in
                        Button {
                            connect(peripheral)
                        } label: {
                            PeripheralRow(peripheral: peripheral, isConnecting: connectingID == peripheral.id)
                        }
                        .disabled(connectingID != nil)
                    }
                } header: {
                    Text("Nearby Bluetooth devices")
                } footer: {
                    Text("Plug the adapter into the OBD port and switch the ignition on. Close the OBDeleven app first: the adapter accepts one connection at a time.")
                }
                .darkRow()

                Section {
                    ForEach(DemoProfile.allCases) { profile in
                        Button {
                            Task {
                                await model.connectDemo(profile)
                                if model.isConnected {
                                    dismiss()
                                    await model.scanVehicle()
                                }
                            }
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: "car.side")
                                    .foregroundColor(Theme.accent)
                                    .frame(width: 32)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("Demo car").foregroundColor(Theme.textPrimary)
                                    Text(profile.title).font(.footnote).foregroundColor(Theme.textSecondary)
                                }
                            }
                            .frame(minHeight: 44)
                        }
                    }
                } header: {
                    Text("No adapter at hand?")
                } footer: {
                    Text("The demo runs the complete OBDeleven protocol against a simulated car, including coding writes.")
                }
                .darkRow()

                Section {
                    Text("Supported: OBDeleven 2nd generation (NextGen) and OBDeleven 3 / Pro. The 1st generation adapter uses classic Bluetooth, which iOS apps cannot access.")
                        .font(.footnote)
                        .foregroundColor(Theme.textSecondary)
                        .listRowBackground(Color.clear)
                }
            }
            .screenBackground()
            .navigationTitle("Connect")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .onAppear { ble.startScan() }
            .onDisappear { ble.stopScan() }
        }
        .presentationDetents([.large])
    }

    private func connect(_ peripheral: DiscoveredPeripheral) {
        Haptics.tap()
        connectingID = peripheral.id
        Task {
            await model.connect(to: peripheral)
            connectingID = nil
            if model.isConnected {
                dismiss()
                await model.scanVehicle()
            }
        }
    }
}

struct PeripheralRow: View {
    let peripheral: DiscoveredPeripheral
    let isConnecting: Bool

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: peripheral.isLikelyOBDeleven ? "cable.connector" : "dot.radiowaves.right")
                .foregroundColor(peripheral.isLikelyOBDeleven ? Theme.accent : Theme.textTertiary)
                .frame(width: 32)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(peripheral.name).foregroundColor(Theme.textPrimary)
                HStack(spacing: 6) {
                    if peripheral.isLikelyOBDeleven {
                        Pill(text: "OBDeleven", color: Theme.ok)
                    }
                    Text("\(peripheral.rssi) dBm").font(.caption).foregroundColor(Theme.textTertiary)
                }
            }
            Spacer()
            if isConnecting {
                ProgressView().tint(Theme.accent)
            } else {
                SignalBars(rssi: peripheral.rssi)
            }
        }
        .frame(minHeight: 48)
        .accessibilityElement(children: .combine)
    }
}

struct SignalBars: View {
    let rssi: Int
    private var level: Int {
        switch rssi {
        case (-60)...: return 4
        case (-70)...: return 3
        case (-80)...: return 2
        default: return 1
        }
    }

    var body: some View {
        HStack(alignment: .bottom, spacing: 2) {
            ForEach(1...4, id: \.self) { bar in
                RoundedRectangle(cornerRadius: 1)
                    .fill(bar <= level ? Theme.accent : Theme.stroke)
                    .frame(width: 4, height: CGFloat(4 + bar * 3))
            }
        }
        .accessibilityLabel("Signal \(level) of 4")
    }
}
