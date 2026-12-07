import SwiftUI
import VAGKit

// MARK: - Adaptation / data identifiers

struct IdentifiersView: View {
    @EnvironmentObject private var model: AppModel
    let unitID: String

    @State private var didText = "F187"
    @State private var readValue: [UInt8]?
    @State private var readDIDValue: UInt16?
    @State private var message: (kind: Callout.Kind, text: String)?
    @State private var busy = false
    @State private var writeText = ""
    @State private var loginText = ""
    @State private var confirmWrite = false
    @State private var kwpOption = "9B"

    private var unit: ControlUnitInfo? { model.unit(id: unitID) }
    private var isLive: Bool { model.isConnected && model.units.contains { $0.id == unitID } }

    static let presets: [(did: UInt16, title: String)] = [
        (0xF187, "Part number"), (0xF189, "Software version"), (0xF191, "Hardware number"), (0xF19E, "ODX file"),
        (0xF1A2, "ODX version"), (0xF190, "VIN"), (0x0600, "Coding"), (0xF17C, "FAZIT"), (0xF18C, "Serial number"),
        (0xF197, "System name"), (0x02BD, "Unit stamp"), (0x2A26, "Installation list"),
    ]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if let unit {
                    if unit.address.proto == .uds {
                        readCard
                        if readValue != nil {
                            writeCard
                        }
                    } else {
                        kwpCard(unit)
                    }
                    if let message {
                        Callout(kind: message.kind, text: message.text)
                    }
                    IdentificationCard(unit: unit)
                }
            }
            .padding(16)
        }
        .scrollDismissesKeyboard(.interactively)
        .screenBackground()
        .navigationTitle(unit?.address.proto == .uds ? "Adaptation" : "Identification")
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("Write data identifier \(parsedDID.map { $0.hex(4) } ?? "")?", isPresented: $confirmWrite, titleVisibility: .visible) {
            Button("Write", role: .destructive) { Task { await write() } }
        } message: {
            Text("The current value is saved to History first. Wrong values can disable functions of this control unit.")
        }
    }

    private var parsedDID: UInt16? {
        guard let n = Hex.number(didText), n <= 0xFFFF else { return nil }
        return UInt16(n)
    }

    private var readCard: some View {
        Card {
            Text("Read data identifier").font(.headline)
            HStack {
                TextField("DID (hex)", text: $didText)
                    .font(Theme.mono(.title3))
                    .textInputAutocapitalization(.characters)
                    .autocorrectionDisabled()
                    .frame(minHeight: 44)
                Button {
                    Task { await read() }
                } label: {
                    if busy { ProgressView().tint(Theme.accent) } else { Text("Read") }
                }
                .buttonStyle(SecondaryButtonStyle())
                .frame(width: 96)
                .disabled(parsedDID == nil || busy || !isLive)
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(Self.presets, id: \.did) { preset in
                        Button {
                            didText = preset.did.hex(4)
                            Task { await read() }
                        } label: {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(preset.did.hex(4)).font(Theme.mono(.caption, weight: .bold))
                                Text(preset.title).font(.caption2)
                            }
                            .foregroundColor(Theme.accent)
                            .padding(.horizontal, 10)
                            .frame(minHeight: 44)
                            .background(Theme.accentSoft, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .disabled(busy || !isLive)
                    }
                }
            }
            if let readValue, let did = readDIDValue {
                Divider().overlay(Theme.stroke)
                VStack(alignment: .leading, spacing: 8) {
                    Text("DID \(did.hex(4)) · \(readValue.count) bytes").font(.caption).foregroundColor(Theme.textSecondary)
                    HexText(bytes: readValue)
                    let ascii = readValue.asciiString
                    if !ascii.trimmingCharacters(in: .whitespaces).isEmpty {
                        KeyValueRow(title: "Text", value: ascii, monospaced: true)
                    }
                    if readValue.count <= 4, !readValue.isEmpty {
                        KeyValueRow(title: "Number", value: "\(readValue.reduce(UInt64(0)) { ($0 << 8) | UInt64($1) })", monospaced: true)
                    }
                    if did == 0x02BD, let stamp = UnitStamp(readValue) {
                        KeyValueRow(title: "Mileage at last change", value: "\(stamp.mileageKm.formatted()) km")
                        if let date = stamp.date {
                            KeyValueRow(title: "Date", value: date.formatted(date: .abbreviated, time: .shortened))
                        }
                    }
                    if did == 0x2A26 {
                        let ids = VWAddressing.decodeInstallationList(readValue)
                        KeyValueRow(title: "Installed units", value: ids.map { ControlUnitCatalog.descriptor(requestID: $0)?.addressText ?? $0.hex(3) }.joined(separator: " "))
                    }
                }
            }
        }
    }

    private var writeCard: some View {
        Card {
            Text("Write data identifier").font(.headline)
            TextField("New value (hex)", text: $writeText, axis: .vertical)
                .font(Theme.mono())
                .textInputAutocapitalization(.characters)
                .autocorrectionDisabled()
                .lineLimit(1...6)
                .frame(minHeight: 44)
            TextField("Login code (only if required)", text: $loginText)
                .keyboardType(.numberPad)
                .font(Theme.mono())
                .frame(minHeight: 44)
            if let current = readValue, let new = Hex.bytes(writeText), new.count != current.count {
                Text("The new value has \(new.count) bytes, the current one \(current.count).")
                    .font(.caption)
                    .foregroundColor(Theme.warning)
            }
            Button {
                confirmWrite = true
            } label: {
                Label("Write value", systemImage: "square.and.pencil")
            }
            .buttonStyle(SecondaryButtonStyle(color: Theme.warning))
            .disabled(Hex.bytes(writeText) == nil || Hex.bytes(writeText) == readValue || busy || !isLive || parsedDID == nil)
            Text("Use this for adaptation values such as the coding of individual functions. Writes are logged in History with the previous value.")
                .font(.caption)
                .foregroundColor(Theme.textTertiary)
        }
    }

    private func kwpCard(_ unit: ControlUnitInfo) -> some View {
        Card {
            Text("Read identification (KWP2000 1A)").font(.headline)
            HStack {
                TextField("Option (hex)", text: $kwpOption)
                    .font(Theme.mono(.title3))
                    .textInputAutocapitalization(.characters)
                    .autocorrectionDisabled()
                    .frame(minHeight: 44)
                Button {
                    Task { await readKWP(unit) }
                } label: {
                    if busy { ProgressView().tint(Theme.accent) } else { Text("Read") }
                }
                .buttonStyle(SecondaryButtonStyle())
                .frame(width: 96)
                .disabled(Hex.bytes(kwpOption)?.count != 1 || busy || !isLive)
            }
            Text("9B = part number, software and coding · 9A = long coding · 91/92/86 = hardware/serial data.")
                .font(.caption)
                .foregroundColor(Theme.textTertiary)
            if let readValue {
                Divider().overlay(Theme.stroke)
                HexText(bytes: readValue)
                let ascii = readValue.asciiString
                if !ascii.trimmingCharacters(in: .whitespaces).isEmpty {
                    KeyValueRow(title: "Text", value: ascii, monospaced: true)
                }
            }
            Callout(kind: .info, text: "Adaptation channels over KWP2000 are read-only in this version.")
        }
    }

    private func read() async {
        guard let did = parsedDID else { return }
        busy = true
        message = nil
        do {
            let value = try await model.readDID(did, unitID: unitID)
            readValue = value
            readDIDValue = did
            writeText = value.hexString
        } catch {
            readValue = nil
            message = (.error, "DID \(did.hex(4)): \(error.userMessage)")
        }
        busy = false
    }

    private func readKWP(_ unit: ControlUnitInfo) async {
        guard let interface = model.interface, let option = Hex.bytes(kwpOption)?.first else { return }
        busy = true
        message = nil
        do {
            let kwp = KWP2000Client(interface: interface, address: unit.address)
            try? await kwp.startSession()
            readValue = try await kwp.readECUIdentification(option)
        } catch {
            readValue = nil
            message = (.error, error.userMessage)
        }
        busy = false
    }

    private func write() async {
        guard let did = parsedDID, let value = Hex.bytes(writeText) else { return }
        let login: UInt32? = loginText.isEmpty ? nil : UInt32(loginText)
        busy = true
        message = nil
        do {
            try await model.writeDID(did, value: value, unitID: unitID, loginCode: login)
            readValue = value
            message = (.success, "Written and verified. The previous value is in History.")
        } catch {
            message = (.error, "Not written: \(error.userMessage)")
        }
        busy = false
    }
}

// MARK: - Advanced

struct ConsoleEntry: Identifiable {
    let id = UUID()
    let request: [UInt8]
    let response: [UInt8]?
    let error: String?
    let date = Date()
}

struct AdvancedView: View {
    @EnvironmentObject private var model: AppModel
    let unitID: String

    @State private var loginCode = ""
    @State private var busy = false
    @State private var message: (kind: Callout.Kind, text: String)?
    @State private var routineID = ""
    @State private var routineParams = ""
    @State private var confirmRoutine = false
    @State private var confirmReset = false
    @State private var requestText = ""
    @State private var console: [ConsoleEntry] = []

    private var unit: ControlUnitInfo? { model.unit(id: unitID) }
    private var isUDS: Bool { unit?.address.proto == .uds }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Callout(kind: .warning, text: "Expert functions. They talk to the control unit directly; wrong commands can switch off functions until they are undone.")
                if let message {
                    Callout(kind: message.kind, text: message.text)
                }
                loginCard
                if isUDS {
                    sessionCard
                    routineCard
                }
                consoleCard
            }
            .padding(16)
        }
        .scrollDismissesKeyboard(.interactively)
        .screenBackground()
        .navigationTitle("Advanced")
        .navigationBarTitleDisplayMode(.inline)
        .disabled(busy)
        .confirmationDialog("Run routine \(routineID.uppercased())?", isPresented: $confirmRoutine, titleVisibility: .visible) {
            Button("Start routine", role: .destructive) { Task { await runRoutine(.start) } }
        } message: {
            Text("Routines start actions inside the control unit (basic settings, tests, calibrations). Only run routines you know.")
        }
        .confirmationDialog("Restart this control unit?", isPresented: $confirmReset, titleVisibility: .visible) {
            Button("Restart control unit", role: .destructive) { Task { await resetUnit() } }
        } message: {
            Text("Only do this with the engine off. The unit restarts and may report temporary communication faults.")
        }
    }

    // MARK: Cards

    private var loginCard: some View {
        Card {
            Text("Security access (login)").font(.headline)
            HStack {
                TextField("Login code", text: $loginCode)
                    .keyboardType(.numberPad)
                    .font(Theme.mono(.title3))
                    .frame(minHeight: 44)
                Menu {
                    ForEach(SecurityAccess.commonCodes, id: \.code) { item in
                        Button("\(item.code) – \(item.use)") { loginCode = item.code }
                    }
                } label: {
                    Image(systemName: "list.bullet")
                        .frame(width: 44, height: 44)
                }
                .accessibilityLabel("Common login codes")
            }
            Button {
                Task { await login() }
            } label: {
                Label("Log in", systemImage: "lock.open")
            }
            .buttonStyle(SecondaryButtonStyle())
            .disabled(UInt32(loginCode) == nil)
            Text(isUDS ? "Opens the extended session and sends the key (seed + code). Needed by some units before writing."
                       : "Sends the login code with KWP2000 security access.")
                .font(.caption)
                .foregroundColor(Theme.textTertiary)
        }
    }

    private var sessionCard: some View {
        Card {
            Text("Diagnostic session").font(.headline)
            HStack(spacing: 10) {
                Button("Default") { Task { await session(.defaultSession) } }
                    .buttonStyle(SecondaryButtonStyle())
                Button("Extended") { Task { await session(.extended) } }
                    .buttonStyle(SecondaryButtonStyle())
            }
            HStack(spacing: 10) {
                Button {
                    Task { await readStamp() }
                } label: {
                    Label("Unit stamp", systemImage: "clock.badge.checkmark")
                }
                .buttonStyle(SecondaryButtonStyle())
                Button {
                    confirmReset = true
                } label: {
                    Label("Restart unit", systemImage: "power")
                }
                .buttonStyle(SecondaryButtonStyle(color: Theme.warning))
            }
        }
    }

    private var routineCard: some View {
        Card {
            Text("Routine control (31)").font(.headline)
            TextField("Routine id (hex), e.g. 0203", text: $routineID)
                .font(Theme.mono())
                .textInputAutocapitalization(.characters)
                .autocorrectionDisabled()
                .frame(minHeight: 44)
            TextField("Parameters (hex, optional)", text: $routineParams)
                .font(Theme.mono())
                .textInputAutocapitalization(.characters)
                .autocorrectionDisabled()
                .frame(minHeight: 44)
            HStack(spacing: 10) {
                Button("Start") { confirmRoutine = true }
                    .buttonStyle(SecondaryButtonStyle(color: Theme.warning))
                Button("Results") { Task { await runRoutine(.results) } }
                    .buttonStyle(SecondaryButtonStyle())
                Button("Stop") { Task { await runRoutine(.stop) } }
                    .buttonStyle(SecondaryButtonStyle())
            }
            .disabled(routineValue == nil)
        }
    }

    private var consoleCard: some View {
        Card {
            HStack {
                Text("Raw requests").font(.headline)
                Spacer()
                if !console.isEmpty {
                    Button("Clear") { console.removeAll() }.font(.subheadline)
                }
            }
            HStack {
                TextField(isUDS ? "e.g. 22 F1 87" : "e.g. 1A 9B", text: $requestText)
                    .font(Theme.mono())
                    .textInputAutocapitalization(.characters)
                    .autocorrectionDisabled()
                    .frame(minHeight: 44)
                    .onSubmit { Task { await send() } }
                Button("Send") { Task { await send() } }
                    .buttonStyle(SecondaryButtonStyle())
                    .frame(width: 90)
                    .disabled(Hex.bytes(requestText)?.isEmpty ?? true)
            }
            if let reason = blockedReason {
                Text(reason).font(.caption).foregroundColor(Theme.danger)
            }
            ForEach(console.reversed()) { entry in
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text("→").foregroundColor(Theme.accent)
                        Text(entry.request.hexString).textSelection(.enabled)
                    }
                    HStack(alignment: .top, spacing: 6) {
                        Text("←").foregroundColor(entry.error == nil ? Theme.ok : Theme.danger)
                        if let response = entry.response {
                            Text(response.hexString + negativeText(response)).textSelection(.enabled)
                        } else {
                            Text(entry.error ?? "-").foregroundColor(Theme.danger)
                        }
                    }
                }
                .font(Theme.mono(.caption))
                .padding(.vertical, 4)
            }
            Text("Requests go to this control unit only. Flashing and memory-write services are blocked.")
                .font(.caption)
                .foregroundColor(Theme.textTertiary)
        }
    }

    // MARK: Helpers

    private var routineValue: UInt16? {
        guard let n = Hex.number(routineID), n <= 0xFFFF else { return nil }
        return UInt16(n)
    }

    /// Services that could start reprogramming or write raw memory are refused.
    private var blockedReason: String? {
        guard let bytes = Hex.bytes(requestText), let sid = bytes.first else { return nil }
        if sid == 0x10, bytes.count > 1, bytes[1] == 0x02 || bytes[1] == 0x85 { return "Programming session is blocked." }
        if [0x34, 0x35, 0x36, 0x37, 0x38, 0x3D, 0x83, 0x84, 0x87].contains(sid) { return "Service \(sid.hex(2)) (flashing / memory access) is blocked." }
        if sid == 0x31, bytes.count >= 4, bytes[2] == 0xFF, bytes[3] == 0x00 || bytes[3] == 0x01 { return "Erase / check memory routines are blocked." }
        return nil
    }

    private func negativeText(_ response: [UInt8]) -> String {
        guard response.count >= 3, response[0] == 0x7F else { return "" }
        return "  (\(NegativeResponseCode(response[2]).name))"
    }

    private func udsClient() -> UDSClient? {
        guard let interface = model.interface, let unit, unit.address.proto == .uds else { return nil }
        return UDSClient(interface: interface, address: unit.address)
    }

    private func kwpClient() -> KWP2000Client? {
        guard let interface = model.interface, let unit, unit.address.proto == .kwp2000 else { return nil }
        return KWP2000Client(interface: interface, address: unit.address)
    }

    private func run(_ title: String, _ operation: () async throws -> String) async {
        busy = true
        message = nil
        do {
            let text = try await operation()
            message = (.success, text)
            Haptics.success()
        } catch {
            message = (.error, "\(title): \(error.userMessage)")
            Haptics.error()
        }
        busy = false
    }

    private func login() async {
        guard let code = UInt32(loginCode) else { return }
        let uds = udsClient()
        let kwp = kwpClient()
        guard uds != nil || kwp != nil else { return }
        await run("Login") {
            if let uds {
                _ = try await uds.startSession(.extended)
                try await uds.securityAccess(code: code)
            } else if let kwp {
                try await kwp.securityAccess(code: code)
            }
            return "Login accepted."
        }
    }

    private func session(_ session: UDSClient.Session) async {
        guard let uds = udsClient() else { return }
        await run("Session") {
            _ = try await uds.startSession(session)
            return session == .extended ? "Extended session active." : "Default session active."
        }
    }

    private func readStamp() async {
        guard let uds = udsClient() else { return }
        await run("Unit stamp") {
            let stamp = try await uds.readUnitStamp()
            var text = "Last workshop change at \(stamp.mileageKm.formatted()) km"
            if let date = stamp.date { text += " on \(date.formatted(date: .abbreviated, time: .omitted))" }
            return text + "."
        }
    }

    private func resetUnit() async {
        guard let uds = udsClient() else { return }
        await run("Restart") {
            try await uds.ecuReset(hard: true)
            return "Restart requested."
        }
    }

    private func runRoutine(_ control: UDSClient.RoutineControl) async {
        guard let id = routineValue, let uds = udsClient() else { return }
        let params = Hex.bytes(routineParams) ?? []
        await run("Routine \(id.hex(4))") {
            _ = try await uds.startSession(.extended)
            let response = try await uds.routine(control, id: id, parameters: params, timeout: 15)
            return "Routine \(id.hex(4)) answered: \(response.isEmpty ? "OK" : response.hexString)"
        }
    }

    private func send() async {
        guard let request = Hex.bytes(requestText), !request.isEmpty, blockedReason == nil,
              let interface = model.interface, let unit else { return }
        busy = true
        do {
            try await interface.select(unit.address)
            let response = try await interface.transceive(request, timeout: 5)
            console.append(ConsoleEntry(request: request, response: response, error: nil))
        } catch {
            console.append(ConsoleEntry(request: request, response: nil, error: error.userMessage))
        }
        busy = false
    }
}
