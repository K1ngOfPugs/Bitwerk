import Charts
import SwiftUI
import VAGKit

struct Sample: Identifiable, Hashable {
    let id: Int
    let time: Double
    let value: Double
}

/// Ring buffer of samples for charts.
struct SampleSeries {
    private(set) var samples: [Sample] = []
    private var counter = 0
    var capacity = 120

    mutating func append(_ value: Double, at time: Double) {
        counter += 1
        samples.append(Sample(id: counter, time: time, value: value))
        if samples.count > capacity { samples.removeFirst(samples.count - capacity) }
    }

    var minValue: Double? { samples.map(\.value).min() }
    var maxValue: Double? { samples.map(\.value).max() }
}

struct Sparkline: View {
    let samples: [Sample]
    var color: Color = Theme.accent

    var body: some View {
        Chart(samples) { sample in
            LineMark(x: .value("Time", sample.time), y: .value("Value", sample.value))
                .interpolationMethod(.monotone)
                .foregroundStyle(color)
            AreaMark(x: .value("Time", sample.time), y: .value("Value", sample.value))
                .interpolationMethod(.monotone)
                .foregroundStyle(LinearGradient(colors: [color.opacity(0.28), color.opacity(0.0)], startPoint: .top, endPoint: .bottom))
        }
        .chartXAxis(.hidden)
        .chartYAxis(.hidden)
        .chartYScale(domain: .automatic(includesZero: false))
        .accessibilityHidden(true)
    }
}

/// Live data for one control unit: measuring blocks (KWP2000) or data identifiers (UDS).
struct LiveDataView: View {
    @EnvironmentObject private var model: AppModel
    let unitID: String

    var body: some View {
        Group {
            if let unit = model.unit(id: unitID) {
                switch unit.address.proto {
                case .kwp2000: MeasuringBlocksPanel(unit: unit)
                case .uds: DIDWatchPanel(unit: unit)
                }
            } else {
                EmptyState(icon: "questionmark.circle", title: "Control unit not available", message: "Scan the vehicle again.")
            }
        }
        .screenBackground()
        .navigationTitle("Live data")
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - KWP2000 measuring blocks

struct MeasuringBlocksPanel: View {
    @EnvironmentObject private var model: AppModel
    let unit: ControlUnitInfo

    @State private var group = 1
    @State private var running = false
    @State private var values: [MeasuringValue] = []
    @State private var series: [SampleSeries] = Array(repeating: SampleSeries(), count: 4)
    @State private var error: String?
    @State private var startDate = Date()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Card {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Measuring block").font(.caption).foregroundColor(Theme.textSecondary)
                            Text(String(format: "%03d", group)).font(Theme.mono(.largeTitle, weight: .bold))
                        }
                        Spacer()
                        Stepper("Group", value: $group, in: 1...255)
                            .labelsHidden()
                            .accessibilityLabel("Measuring block group")
                    }
                    HStack(spacing: 10) {
                        Button {
                            running.toggle()
                            Haptics.tap()
                        } label: {
                            Label(running ? "Stop" : "Start", systemImage: running ? "stop.fill" : "play.fill")
                        }
                        .buttonStyle(PrimaryButtonStyle(color: running ? Theme.warning : Theme.accent))
                    }
                    Text("Groups hold up to four values. Typical engine groups: 001 basic data, 002 load, 003 air mass, 004 throttle, 011 boost.")
                        .font(.caption)
                        .foregroundColor(Theme.textTertiary)
                }
                if let error {
                    Callout(kind: .warning, text: error)
                }
                if values.isEmpty && !running {
                    Card {
                        EmptyState(icon: "waveform.path.ecg", title: "Pick a group and press Start",
                                   message: "Values refresh several times per second while this screen is open.")
                    }
                }
                ForEach(Array(values.enumerated()), id: \.offset) { index, value in
                    MeasuringValueCard(index: index + 1, value: value, samples: index < series.count ? series[index].samples : [])
                }
            }
            .padding(16)
        }
        .onChange(of: group) { _ in
            values = []
            series = Array(repeating: SampleSeries(), count: 4)
            error = nil
        }
        .task(id: running ? group : -1) {
            guard running else { return }
            await poll()
        }
        .onDisappear { running = false }
    }

    private func poll() async {
        guard let interface = model.interface else {
            error = "Not connected."
            running = false
            return
        }
        let kwp = KWP2000Client(interface: interface, address: unit.address)
        try? await kwp.startSession()
        startDate = Date()
        while !Task.isCancelled && running {
            do {
                let result = try await kwp.readMeasuringBlock(UInt8(group))
                values = result
                let t = Date().timeIntervalSince(startDate)
                for (i, v) in result.prefix(4).enumerated() {
                    if let number = v.value { series[i].append(number, at: t) }
                }
                error = nil
            } catch {
                if Task.isCancelled { return }
                self.error = "Group \(group): \(error.userMessage)"
                if (error as? DiagnosticError)?.negativeResponseCode == .requestOutOfRange {
                    running = false
                    return
                }
                try? await Task.sleep(nanoseconds: 700_000_000)
            }
            try? await Task.sleep(nanoseconds: 150_000_000)
        }
    }
}

struct MeasuringValueCard: View {
    let index: Int
    let value: MeasuringValue
    let samples: [Sample]

    var body: some View {
        Card(padding: 14) {
            HStack(alignment: .firstTextBaseline) {
                Text("Field \(index)").font(.caption).foregroundColor(Theme.textSecondary)
                Spacer()
                Text("Formula \(value.formula.hex(2))").font(Theme.mono(.caption2)).foregroundColor(Theme.textTertiary)
            }
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(value.text)
                    .font(Theme.mono(.title, weight: .semibold))
                    .foregroundColor(Theme.textPrimary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                if !value.unit.isEmpty {
                    Text(value.unit).font(.headline).foregroundColor(Theme.textSecondary)
                }
            }
            if samples.count > 1 {
                Sparkline(samples: samples).frame(height: 56)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

// MARK: - UDS data identifiers

struct DIDValue: Equatable {
    var raw: [UInt8]
    var text: String
    var number: Double?
}

struct DIDWatchPanel: View {
    @EnvironmentObject private var model: AppModel
    let unit: ControlUnitInfo

    @State private var dids: [UInt16] = []
    @State private var values: [UInt16: DIDValue] = [:]
    @State private var errors: [UInt16: String] = [:]
    @State private var series: [UInt16: SampleSeries] = [:]
    @State private var voltage: Double?
    @State private var running = false
    @State private var newDID = ""
    @State private var configured = false
    @State private var startDate = Date()

    private var isEngine: Bool { unit.address.requestID == 0x7E0 || unit.descriptor.address == 0x01 }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Card {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(unit.shortAddress) · \(unit.descriptor.name)").font(.headline)
                            Text("\(dids.count) data identifier\(dids.count == 1 ? "" : "s") · ReadDataByIdentifier (22)")
                                .font(.caption)
                                .foregroundColor(Theme.textSecondary)
                        }
                        Spacer()
                        if let voltage {
                            VStack(alignment: .trailing, spacing: 0) {
                                Text(String(format: "%.1f V", voltage)).font(Theme.mono(.headline)).foregroundColor(Theme.voltageColor(voltage))
                                Text("Battery").font(.caption2).foregroundColor(Theme.textTertiary)
                            }
                        }
                    }
                    Button {
                        running.toggle()
                        Haptics.tap()
                    } label: {
                        Label(running ? "Stop" : "Start", systemImage: running ? "stop.fill" : "play.fill")
                    }
                    .buttonStyle(PrimaryButtonStyle(color: running ? Theme.warning : Theme.accent))
                    .disabled(dids.isEmpty)
                }

                if isEngine {
                    Callout(kind: .info, text: "Engine values use the standard OBD data identifiers (F4xx) and are decoded automatically.")
                }

                let columns = [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)]
                LazyVGrid(columns: columns, spacing: 10) {
                    ForEach(dids, id: \.self) { did in
                        DIDTile(did: did, value: values[did], error: errors[did], samples: series[did]?.samples ?? [])
                            .contextMenu {
                                Button(role: .destructive) {
                                    dids.removeAll { $0 == did }
                                } label: { Label("Remove", systemImage: "trash") }
                            }
                    }
                }

                Card {
                    Text("Add a data identifier").font(.headline)
                    HStack {
                        TextField("Hex, e.g. F40C", text: $newDID)
                            .font(Theme.mono())
                            .textInputAutocapitalization(.characters)
                            .autocorrectionDisabled()
                            .frame(minHeight: 44)
                        Button("Add") { addDID() }
                            .buttonStyle(SecondaryButtonStyle())
                            .frame(width: 90)
                            .disabled(parsedDID == nil)
                    }
                    Text("Measurement identifiers differ between control units. F400–F4FF are standard OBD values on engine units; other identifiers show raw bytes.")
                        .font(.caption)
                        .foregroundColor(Theme.textTertiary)
                }
            }
            .padding(16)
        }
        .onAppear(perform: configure)
        .task(id: running) {
            guard running else { return }
            await poll()
        }
        .onDisappear { running = false }
    }

    private var parsedDID: UInt16? {
        guard let n = Hex.number(newDID), n <= 0xFFFF else { return nil }
        return UInt16(n)
    }

    private func addDID() {
        guard let did = parsedDID, !dids.contains(did) else { return }
        dids.append(did)
        newDID = ""
    }

    private func configure() {
        guard !configured else { return }
        configured = true
        if isEngine {
            dids = [0x0C, 0x0D, 0x05, 0x04, 0x11, 0x0F, 0x0B, 0x42]
                .filter { OBD2PID.named($0) != nil }
                .map { 0xF400 | UInt16($0) }
        }
    }

    private func poll() async {
        guard let interface = model.interface else { running = false; return }
        let uds = UDSClient(interface: interface, address: unit.address)
        startDate = Date()
        var cycle = 0
        while !Task.isCancelled && running {
            for did in dids {
                if Task.isCancelled || !running { return }
                do {
                    let raw = try await uds.readDID(did, timeout: 2)
                    let decoded = decode(did, raw)
                    values[did] = decoded
                    errors[did] = nil
                    if let n = decoded.number {
                        var s = series[did] ?? SampleSeries()
                        s.append(n, at: Date().timeIntervalSince(startDate))
                        series[did] = s
                    }
                } catch {
                    errors[did] = error.userMessage
                }
            }
            if cycle % 10 == 0, let v = await interface.batteryVoltage() { voltage = v }
            cycle += 1
            try? await Task.sleep(nanoseconds: 120_000_000)
        }
    }

    private func decode(_ did: UInt16, _ raw: [UInt8]) -> DIDValue {
        if did & 0xFF00 == 0xF400, let pid = OBD2PID.named(UInt8(did & 0xFF)), raw.count >= pid.bytes {
            let value = pid.decode(raw)
            return DIDValue(raw: raw, text: pid.format(value), number: value)
        }
        let ascii = raw.asciiString
        if raw.count >= 4, ascii.count >= raw.count - 1, ascii.allSatisfy({ $0.isLetter || $0.isNumber || $0 == " " || $0 == "-" || $0 == "." }) {
            return DIDValue(raw: raw, text: ascii, number: nil)
        }
        if raw.count <= 4, !raw.isEmpty {
            let n = raw.reduce(0) { ($0 << 8) | UInt64($1) }
            return DIDValue(raw: raw, text: "\(n)", number: Double(n))
        }
        return DIDValue(raw: raw, text: raw.hexString, number: nil)
    }
}

struct DIDTile: View {
    let did: UInt16
    let value: DIDValue?
    let error: String?
    let samples: [Sample]

    private var title: String {
        if did & 0xFF00 == 0xF400, let pid = OBD2PID.named(UInt8(did & 0xFF)) { return pid.name }
        return "DID \(did.hex(4))"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.caption.weight(.semibold)).foregroundColor(Theme.textSecondary).lineLimit(2)
            if let value {
                Text(value.text)
                    .font(Theme.mono(value.text.count > 12 ? .footnote : .title3, weight: .semibold))
                    .foregroundColor(Theme.textPrimary)
                    .lineLimit(3)
                    .minimumScaleFactor(0.6)
            } else if let error {
                Text(error).font(.caption).foregroundColor(Theme.warning).lineLimit(3)
            } else {
                Text("–").font(Theme.mono(.title3)).foregroundColor(Theme.textTertiary)
            }
            if samples.count > 1 {
                Sparkline(samples: samples).frame(height: 36)
            }
            Text(did.hex(4)).font(Theme.mono(.caption2)).foregroundColor(Theme.textTertiary)
        }
        .frame(maxWidth: .infinity, minHeight: 110, alignment: .topLeading)
        .padding(12)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.radius, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Theme.radius, style: .continuous).stroke(Theme.stroke))
        .accessibilityElement(children: .combine)
    }
}

// MARK: - OBD-II dashboard

struct RingGauge: View {
    let value: Double?
    let minValue: Double
    let maxValue: Double
    let title: String
    let text: String
    let unit: String
    var selected = false

    private var fraction: Double {
        guard let value, maxValue > minValue else { return 0 }
        return Swift.min(1, Swift.max(0, (value - minValue) / (maxValue - minValue)))
    }

    var body: some View {
        VStack(spacing: 8) {
            ZStack {
                Circle()
                    .trim(from: 0.125, to: 0.875)
                    .stroke(Theme.surfaceRaised, style: StrokeStyle(lineWidth: 8, lineCap: .round))
                    .rotationEffect(.degrees(90))
                Circle()
                    .trim(from: 0.125, to: 0.125 + 0.75 * fraction)
                    .stroke(gaugeColor, style: StrokeStyle(lineWidth: 8, lineCap: .round))
                    .rotationEffect(.degrees(90))
                    .animation(.easeOut(duration: 0.35), value: fraction)
                VStack(spacing: 0) {
                    Text(text)
                        .font(Theme.mono(.title3, weight: .bold))
                        .foregroundColor(Theme.textPrimary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.5)
                    Text(unit).font(.caption2).foregroundColor(Theme.textSecondary)
                }
                .padding(.horizontal, 14)
            }
            .frame(width: 96, height: 96)
            Text(title)
                .font(.caption.weight(.medium))
                .foregroundColor(Theme.textSecondary)
                .lineLimit(2)
                .multilineTextAlignment(.center)
                .frame(minHeight: 30, alignment: .top)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 12)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.radius, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Theme.radius, style: .continuous).stroke(selected ? Theme.accent : Theme.stroke, lineWidth: selected ? 1.5 : 1))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title): \(text) \(unit)")
    }

    private var gaugeColor: Color {
        fraction > 0.85 ? Theme.warning : Theme.accent
    }
}

struct OBDDashboardView: View {
    @EnvironmentObject private var model: AppModel

    @State private var supported: Set<UInt8>?
    @State private var selected: [UInt8] = [0x0C, 0x0D, 0x05, 0x04, 0x11, 0x0F, 0x0B, 0x42]
    @State private var readings: [UInt8: OBD2Reading] = [:]
    @State private var series: [UInt8: SampleSeries] = [:]
    @State private var focus: UInt8 = 0x0C
    @State private var running = true
    @State private var milOn: Bool?
    @State private var dtcCount: Int?
    @State private var codes: [(mode: String, code: String)] = []
    @State private var readingCodes = false
    @State private var codesRead = false
    @State private var confirmClear = false
    @State private var showPicker = false
    @State private var error: String?
    @State private var startDate = Date()

    private var visiblePIDs: [OBD2PID] {
        selected.compactMap { pid in
            guard let def = OBD2PID.named(pid) else { return nil }
            if let supported, !supported.isEmpty, !supported.contains(pid) { return nil }
            return def
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if !model.isConnected {
                    Callout(kind: .info, text: "Connect the adapter to see live engine data.")
                }
                statusCard
                if let error {
                    Callout(kind: .warning, text: error)
                }
                focusChart
                let columns = [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)]
                LazyVGrid(columns: columns, spacing: 10) {
                    ForEach(visiblePIDs) { pid in
                        Button {
                            focus = pid.pid
                            Haptics.tap()
                        } label: {
                            RingGauge(value: readings[pid.pid]?.value, minValue: pid.minValue, maxValue: pid.maxValue,
                                      title: pid.name, text: readings[pid.pid].map { number($0.value, decimals: pid.decimals) } ?? "–",
                                      unit: pid.unit, selected: focus == pid.pid)
                        }
                        .buttonStyle(.plain)
                    }
                }
                codesSection
            }
            .padding(16)
        }
        .screenBackground()
        .navigationTitle("OBD-II live data")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .navigationBarTrailing) {
                Button {
                    running.toggle()
                } label: {
                    Image(systemName: running ? "pause.fill" : "play.fill")
                }
                .accessibilityLabel(running ? "Pause" : "Resume")
                Button {
                    showPicker = true
                } label: {
                    Image(systemName: "slider.horizontal.3")
                }
                .accessibilityLabel("Choose values")
            }
        }
        .sheet(isPresented: $showPicker) {
            PIDPickerSheet(selected: $selected, supported: supported)
        }
        .task(id: running) {
            guard running, model.isConnected else { return }
            await poll()
        }
        .onDisappear { running = false }
        .confirmationDialog("Clear OBD-II fault codes?", isPresented: $confirmClear, titleVisibility: .visible) {
            Button("Clear codes and readiness", role: .destructive) {
                Task { await clearCodes() }
            }
        } message: {
            Text("This also resets the emission readiness monitors. The engine light comes back if the fault is still present.")
        }
    }

    private var statusCard: some View {
        Card {
            HStack(spacing: 12) {
                Image(systemName: "engine.combustion.fill")
                    .font(.title2)
                    .foregroundColor(milOn == true ? Theme.warning : Theme.accent)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(milOn == true ? "Check engine light ON" : (milOn == false ? "Check engine light off" : "Engine (OBD-II)"))
                        .font(.headline)
                    Text(dtcCount.map { "\($0) emission-related code\($0 == 1 ? "" : "s") reported" } ?? "Reading status…")
                        .font(.caption)
                        .foregroundColor(Theme.textSecondary)
                }
                Spacer()
                if running {
                    Circle().fill(Theme.ok).frame(width: 8, height: 8).accessibilityLabel("Live")
                }
            }
        }
    }

    @ViewBuilder
    private var focusChart: some View {
        if let def = OBD2PID.named(focus), let samples = series[focus]?.samples, samples.count > 1 {
            Card {
                HStack(alignment: .firstTextBaseline) {
                    Text(def.name).font(.headline)
                    Spacer()
                    Text(readings[focus].map { number($0.value, decimals: def.decimals) } ?? "–")
                        .font(Theme.mono(.headline))
                        .foregroundColor(Theme.accent)
                    Text(def.unit).font(.caption).foregroundColor(Theme.textSecondary)
                }
                Chart(samples) { sample in
                    LineMark(x: .value("Seconds", sample.time), y: .value(def.name, sample.value))
                        .interpolationMethod(.monotone)
                        .foregroundStyle(Theme.accent)
                }
                .chartYScale(domain: .automatic(includesZero: false))
                .chartXAxis {
                    AxisMarks(values: .automatic(desiredCount: 4)) { _ in
                        AxisGridLine().foregroundStyle(Theme.stroke)
                        AxisValueLabel().foregroundStyle(Theme.textTertiary)
                    }
                }
                .chartYAxis {
                    AxisMarks(values: .automatic(desiredCount: 4)) { _ in
                        AxisGridLine().foregroundStyle(Theme.stroke)
                        AxisValueLabel().foregroundStyle(Theme.textTertiary)
                    }
                }
                .frame(height: 150)
                .accessibilityLabel("\(def.name) history chart")
            }
        }
    }

    private var codesSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionTitle("Emission fault codes")
            Card {
                if readingCodes {
                    ProgressRow(text: "Reading codes…")
                } else if codesRead && codes.isEmpty {
                    Label("No OBD-II codes stored", systemImage: "checkmark.seal.fill").foregroundColor(Theme.ok)
                } else {
                    ForEach(Array(codes.enumerated()), id: \.offset) { _, item in
                        let fault = FaultCode.fromOBD2(item.code)
                        HStack(alignment: .top) {
                            Text(item.code).font(Theme.mono(.headline, weight: .bold)).foregroundColor(Theme.warning)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(fault.title).font(.subheadline)
                                Text(item.mode).font(.caption).foregroundColor(Theme.textSecondary)
                            }
                        }
                    }
                }
                HStack(spacing: 10) {
                    Button {
                        Task { await readCodes() }
                    } label: {
                        Label("Read codes", systemImage: "magnifyingglass")
                    }
                    .buttonStyle(SecondaryButtonStyle())
                    Button {
                        confirmClear = true
                    } label: {
                        Label("Clear", systemImage: "trash")
                    }
                    .buttonStyle(SecondaryButtonStyle(color: Theme.warning))
                    .disabled(!codesRead || codes.isEmpty)
                }
                .disabled(!model.isConnected || readingCodes)
            }
        }
    }

    private func number(_ value: Double, decimals: Int) -> String {
        String(format: "%.\(max(0, decimals))f", value)
    }

    private func poll() async {
        guard let interface = model.interface else { return }
        let obd = OBD2Client(interface: interface)
        if supported == nil {
            supported = await obd.supportedPIDs()
        }
        if milOn == nil, let status = try? await obd.monitorStatus() {
            milOn = status.milOn
            dtcCount = status.dtcCount
        }
        startDate = Date()
        while !Task.isCancelled && running {
            for def in visiblePIDs {
                if Task.isCancelled || !running { return }
                do {
                    let reading = try await obd.read(def)
                    readings[def.pid] = reading
                    var s = series[def.pid] ?? SampleSeries()
                    s.append(reading.value, at: Date().timeIntervalSince(startDate))
                    series[def.pid] = s
                    error = nil
                } catch {
                    if (error as? DiagnosticError) == .notConnected {
                        self.error = error.userMessage
                        running = false
                        return
                    }
                }
            }
            try? await Task.sleep(nanoseconds: 80_000_000)
        }
    }

    private func readCodes() async {
        guard let interface = model.interface else { return }
        let wasRunning = running
        running = false
        readingCodes = true
        let obd = OBD2Client(interface: interface)
        var found: [(mode: String, code: String)] = []
        for (mode, name) in [(UInt8(0x03), "Stored"), (0x07, "Pending"), (0x0A, "Permanent")] {
            if let list = try? await obd.readDTCs(mode: mode) {
                found += list.map { (mode: name, code: $0) }
            }
        }
        if let status = try? await obd.monitorStatus() {
            milOn = status.milOn
            dtcCount = status.dtcCount
        }
        codes = found
        codesRead = true
        readingCodes = false
        running = wasRunning
    }

    private func clearCodes() async {
        guard let interface = model.interface else { return }
        do {
            try await OBD2Client(interface: interface).clearDTCs()
            model.show(.success, "OBD-II codes cleared.")
            await readCodes()
        } catch {
            model.show(.error, "Could not clear: \(error.userMessage)")
        }
    }
}

struct PIDPickerSheet: View {
    @Binding var selected: [UInt8]
    let supported: Set<UInt8>?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(OBD2PID.all) { pid in
                        let isSupported = supported.map { $0.isEmpty || $0.contains(pid.pid) } ?? true
                        Button {
                            toggle(pid.pid)
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(pid.name).foregroundColor(isSupported ? Theme.textPrimary : Theme.textTertiary)
                                    Text("PID \(pid.pid.hex(2)) · \(pid.unit)").font(.caption).foregroundColor(Theme.textTertiary)
                                }
                                Spacer()
                                if selected.contains(pid.pid) {
                                    Image(systemName: "checkmark").foregroundColor(Theme.accent)
                                }
                            }
                            .frame(minHeight: 44)
                        }
                        .disabled(!isSupported)
                    }
                } footer: {
                    Text("Greyed out values are not supported by this engine.")
                }
                .darkRow()
            }
            .screenBackground()
            .navigationTitle("Values")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
    }

    private func toggle(_ pid: UInt8) {
        if let i = selected.firstIndex(of: pid) {
            selected.remove(at: i)
        } else {
            selected.append(pid)
        }
    }
}
