import SwiftUI
import AppKit
import FindGoodKit

/// Settings › Home base. On the base: the switch, where it can be reached, who may reach it, and Add a device. On any
/// other Mac: connecting to the base.
struct VaultBaseSettings: View {
    @ObservedObject var model: VaultBaseModel
    @State private var rebinding: BaseClient?

    @MainActor init(model: VaultBaseModel? = nil) { self.model = model ?? .shared }

    /// "212 GB free on SimonBotStudioSSD".
    static func free(_ volume: DiskSpace.Volume) -> String { "\(VaultWords.size(volume.available)) free on \(volume.name)" }

    static let duties: [(symbol: String, words: String)] = [
        ("tray.and.arrow.down", "Takes trip uploads and files them into the RAID"),
        ("text.magnifyingglass", "Indexes new footage, so every Mac can search it"),
        ("externaldrive.badge.icloud", "Backs up to Google Drive"),
        ("app.connected.to.app.below.fill", "Answers CutGood, PilotGood and agents")
    ]

    var body: some View {
        Form {
            VaultRoleSection(model: model)
            Section {
                Toggle(isOn: Binding(get: { model.isBase }, set: { model.service.setHomeBase($0) })) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("This Mac is the home base").font(.system(size: 13, weight: .semibold))
                        Text("The Mac that keeps the RAID. It needs to stay on.").font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                }
                .toggleStyle(.switch)
                VStack(alignment: .leading, spacing: 7) {
                    ForEach(Self.duties, id: \.words) { duty in
                        HStack(spacing: 10) {
                            Image(systemName: duty.symbol).font(.system(size: 12)).foregroundStyle(model.isBase ? Tone.blue : Color.secondary)
                                .frame(width: 20)
                            Text(duty.words).font(.system(size: 12)).foregroundStyle(model.isBase ? .primary : .secondary)
                        }
                    }
                }
                .padding(.vertical, 3)
                .accessibilityElement(children: .combine)
            }
            if model.isBase {
                reachable
                clients
                addDevice
            } else {
                connect
            }
        }
        .formStyle(.grouped)
        .sheet(item: $rebinding) { client in
            VaultRebindDriveSheet(client: client, drives: model.mirrorDrives) { target in
                model.service.rebind(client: client.id, to: target)
                rebinding = nil
            } cancel: {
                rebinding = nil
            }
        }
    }

    // MARK: The base

    private var reachable: some View {
        Section {
            LabeledContent("Status") {
                HStack(spacing: 6) {
                    StatusDot(color: model.running ? Tone.keep : Tone.danger)
                    Text(model.running ? "Answering" + (model.since.map { " since \($0.formatted(.dateTime.weekday(.wide).hour().minute()))" } ?? "") : "Stopped")
                }
            }
            if let problem = model.problem {
                Text(problem).font(.system(size: 11)).foregroundStyle(Tone.danger).fixedSize(horizontal: false, vertical: true)
            }
            LabeledContent("Trips go to") {
                HStack(spacing: 8) {
                    VStack(alignment: .trailing, spacing: 1) {
                        Text(model.masterRoot ?? "Not chosen yet").font(.system(size: 12, design: model.masterRoot == nil ? .default : .monospaced))
                            .foregroundStyle(model.masterRoot == nil ? .secondary : .primary)
                            .lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                        if model.masterRoot != nil, let volume = model.masterVolume {
                            Text(Self.free(volume)).font(.system(size: 10.5)).foregroundStyle(.secondary)
                        }
                    }
                    Button("Choose…") { chooseMasterRoot() }.controlSize(.small)
                        .help("The RAID's RawFootage folder. Trips sent home are filed here; nothing in it is moved or deleted.")
                }
            }
            LabeledContent("Base state folder") {
                HStack(spacing: 6) {
                    VStack(alignment: .trailing, spacing: 1) {
                        Text(model.stateFolder ?? "Default (Application Support)")
                            .font(.system(size: 12, design: model.stateFolder == nil ? .default : .monospaced))
                            .foregroundStyle(model.stateFolder == nil ? .secondary : .primary)
                            .lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                        if let bytes = model.stateFolderBytes {
                            Text((bytes == 0 ? "Empty" : VaultWords.size(bytes)) + (model.stateVolume.map { " · " + Self.free($0) } ?? ""))
                                .font(.system(size: 10.5)).foregroundStyle(.secondary)
                        }
                    }
                    .frame(maxWidth: 210, alignment: .trailing)
                    Button("Choose…") { chooseStateFolder() }.controlSize(.small)
                        .help("Holds export files, upload scratch and the backup log. Pick an external SSD to save space on this Mac's drive.")
                    if model.stateFolder != nil {
                        Button("Default") { model.service.setStateFolder(nil) }.controlSize(.small)
                            .help("Use Application Support again")
                    }
                }
            }
            ForEach(model.addresses, id: \.host) { address in
                LabeledContent(address.label) {
                    HStack(spacing: 6) {
                        Text("\(address.host):\(String(model.port))").font(.system(size: 12, design: .monospaced)).textSelection(.enabled)
                            .lineLimit(1).truncationMode(.middle)
                        Button {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString("http://\(address.host):\(model.port)", forType: .string)
                        } label: { Image(systemName: "doc.on.doc").font(.system(size: 11)) }
                        .buttonStyle(.borderless)
                        .help("Copy the address")
                        .accessibilityLabel("Copy \(address.label) address")
                    }
                }
            }
            LabeledContent("Port") {
                TextField("Port", value: Binding(get: { model.port }, set: { model.service.setPort($0) }), format: .number.grouping(.never))
                    .labelsHidden().frame(width: 70).multilineTextAlignment(.trailing)
            }
        } header: {
            Text("Reachable at")
        } footer: {
            VaultHint("Other Macs pair over Tailscale. Once paired, they reach it at home or away; everything they send is signed.")
        }
    }

    private var clients: some View {
        Section {
            if model.clients.isEmpty {
                Text("Nothing yet. Add a device below.").foregroundStyle(.secondary)
            }
            ForEach(model.clients) { client in
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 12) {
                        Image(systemName: client.symbol).font(.system(size: 15)).foregroundStyle(Tone.ink.opacity(0.75))
                            .frame(width: 32, height: 32)
                            .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.06)))
                        VStack(alignment: .leading, spacing: 2) {
                            Text(client.name).font(.system(size: 13, weight: .semibold))
                            Text(VaultWords.scopes(client.scopes)).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(2)
                        }
                        Spacer(minLength: 8)
                        Text(client.lastSeen.map { VaultWords.ago($0).vaultSentence } ?? "Never").font(.system(size: 11)).foregroundStyle(.secondary)
                            .help("Last seen")
                        Button("Remove") { model.service.remove(client: client.id) }.controlSize(.small)
                            .help("It will need a new code to connect again")
                    }
                    if client.driveId != nil || (model.isBase && model.isAdmin && client.kind == .mac && !model.mirrorDrives.isEmpty) {
                        HStack(spacing: 8) {
                            Image(systemName: "externaldrive").font(.system(size: 11)).foregroundStyle(.secondary)
                            Text("Travel drive: \(client.driveName ?? client.driveId ?? "Not bound yet")")
                                .font(.system(size: 11)).foregroundStyle(.secondary)
                                .lineLimit(1).truncationMode(.middle)
                            Spacer(minLength: 8)
                            if model.isBase && model.isAdmin {
                                Button("Move to another drive…") { rebinding = client }.controlSize(.small)
                                    .help("Bind this device to a different travel drive, or let it pick the next drive it syncs with")
                            }
                        }
                        .padding(.leading, 44)
                    }
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel("\(client.name). \(VaultWords.scopes(client.scopes)). Last seen \(client.lastSeen.map { VaultWords.ago($0) } ?? "never").")
            }
        } header: {
            Text("Devices and apps")
        }
    }

    @ViewBuilder private var addDevice: some View {
        Section {
            switch model.addDevice {
            case .showing(let pairing):
                VaultPairingCode(pairing: pairing) { model.service.cancelPairing() }
            case .needsTailscale:
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "network.badge.shield.half.filled").font(.system(size: 15)).foregroundStyle(Tone.amber)
                        .frame(width: 20)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(VaultBaseModel.turnOnTailscale).font(.system(size: 13, weight: .semibold))
                        Text(VaultBaseModel.turnOnTailscaleWhy)
                            .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.vertical, 3)
                .accessibilityElement(children: .combine)
            case .ready(let address):
                VStack(alignment: .leading, spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Add a device").font(.system(size: 13, weight: .semibold))
                        Text("Shows a 6-digit code to type with this Mac's Tailscale address (\(address)). Say what it's for: only another Mac with FindGood can sync its travel drive's ratings and reviews.")
                            .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    HStack(spacing: 8) {
                        Button("This is another Mac with FindGood") { model.service.startPairing(for: .device) }
                            .help("A code to type on the other Mac, in Settings › Home base, with this Mac's Tailscale address")
                        Button("This is an app: CutGood, PilotGood, an agent") { model.service.startPairing(for: .app) }
                            .help("A code for an app or agent. It never gets to change ratings, reviews or tags")
                    }
                }
            }
        }
    }

    // MARK: Not the base

    @ViewBuilder private var connect: some View {
        if case .connected(let name, let route) = model.connection {
            Section {
                HStack(spacing: 10) {
                    StatusDot(color: Tone.keep, size: 9)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Connected to \(name)").font(.system(size: 13, weight: .semibold))
                        Text("Reaching it \(route). Trips you drop on Ingest go there.").font(.system(size: 11)).foregroundStyle(.secondary)
                        if let warning = model.problem {
                            Text(warning).font(.system(size: 11)).foregroundStyle(Tone.danger).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    Spacer()
                    Button("Disconnect") { model.service.disconnect() }.controlSize(.small)
                }
            } header: {
                Text("Your home base")
            }
        } else {
            if let bases = model.accountBases {
                Section {
                    if bases.isEmpty { Text("No home base in your account yet.").foregroundStyle(.secondary) }
                    ForEach(bases) { base in
                        HStack(spacing: 12) {
                            Image(systemName: "house").font(.system(size: 15)).foregroundStyle(Tone.blue)
                                .frame(width: 32, height: 32)
                                .background(RoundedRectangle(cornerRadius: 8).fill(Tone.blue.opacity(0.1)))
                            VStack(alignment: .leading, spacing: 2) {
                                Text(base.name).font(.system(size: 13, weight: .semibold))
                                Text([base.lastSeen.map { "Seen \(VaultWords.ago($0))" }, base.route].compactMap { $0 }.joined(separator: " · "))
                                    .font(.system(size: 11)).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("Connect") { model.service.connect(accountBase: base.id) }.buttonStyle(.borderedProminent)
                        }
                    }
                } header: {
                    Text("From your Good Junk account")
                }
            }
            Section {
                VStack(alignment: .leading, spacing: 10) {
                    Text(model.accountBases == nil ? "Connect to your home base" : "Or type its code").font(.system(size: 13, weight: .semibold))
                    Text("On the home base, open Settings › Home base and choose Add a device. Type the Tailscale address and the 6 digits it shows.")
                        .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    TextField("Tailscale address", text: $model.address, prompt: Text(VaultPairingRoute.exampleAddress))
                        .frame(maxWidth: 320)
                        .help("The home base's Tailscale name (….ts.net) or address (100.x.x.x), as Add a device shows it. FindGood adds the port (7788).")
                    Text(VaultBaseModel.connectWhy)
                        .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    if let problem = model.addressProblem {
                        Text(problem).font(.system(size: 11)).foregroundStyle(Tone.danger).fixedSize(horizontal: false, vertical: true)
                    }
                    HStack(spacing: 12) {
                        TextField("Pairing code", text: $model.code, prompt: Text("000 000"))
                            .labelsHidden()
                            .textFieldStyle(.plain)
                            .font(.system(size: 26, weight: .semibold, design: .monospaced))
                            .frame(width: 170)
                            .padding(.horizontal, 12).padding(.vertical, 6)
                            .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.05)))
                            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(isFailed ? Tone.danger.opacity(0.6) : Color.primary.opacity(0.12)))
                            .onSubmit { connectWithCode() }
                            .accessibilityLabel("Pairing code")
                        Button("Connect") { connectWithCode() }
                            .buttonStyle(.borderedProminent)
                            .disabled(!model.canConnect)
                        if model.connection == .connecting { ProgressView().controlSize(.small) }
                    }
                    if case .failed(let why) = model.connection {
                        Text(why).font(.system(size: 11)).foregroundStyle(Tone.danger).fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.vertical, 4)
            } footer: {
                if model.accountBases == nil {
                    VaultHint("Signed in with Good Junk (in Gather), FindGood finds your home base without a code.")
                }
            }
        }
    }

    private func chooseMasterRoot() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.message = "Choose the RAID's RawFootage folder. Trips sent home are filed into it."
        panel.prompt = "Choose"
        if panel.runModal() == .OK, let url = panel.url { model.service.setMasterRoot(url.path) }
    }

    private func chooseStateFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.message = "Choose where the home base keeps export files, upload scratch and backup state (such as a folder on an external SSD)."
        panel.prompt = "Choose"
        if panel.runModal() == .OK, let url = panel.url { model.service.setStateFolder(url.path) }
    }

    private var digits: String { model.code.filter(\.isNumber) }
    private var isFailed: Bool { if case .failed = model.connection { true } else { false } }
    private func connectWithCode() { if model.canConnect { model.service.connect(code: digits) } }
}

/// Admin sheet to move a paired device's token to another travel drive (`VaultTokens.rebind`).
struct VaultRebindDriveSheet: View {
    let client: BaseClient
    let drives: [BaseMirrorDrive]
    let apply: (String?) -> Void
    let cancel: () -> Void
    @State private var selection: String

    init(client: BaseClient, drives: [BaseMirrorDrive], apply: @escaping (String?) -> Void, cancel: @escaping () -> Void) {
        self.client = client
        self.drives = drives
        self.apply = apply
        self.cancel = cancel
        _selection = State(initialValue: client.driveId ?? "")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Move “\(client.name)” to another drive").font(.system(size: 15, weight: .semibold))
            Text("Each paired device keeps to its own travel drive. Choose a different drive below, or let it take the next travel drive it syncs with.")
                .font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Picker("Travel drive", selection: $selection) {
                Text("Next travel drive it syncs with").tag("")
                ForEach(drives) { drive in
                    Text(drive.root.map { "\(drive.name) (\($0))" } ?? drive.name).tag(drive.id)
                }
            }
            .pickerStyle(.radioGroup)
            HStack {
                Spacer()
                Button("Cancel", action: cancel).keyboardShortcut(.cancelAction)
                Button("Move") { apply(selection.isEmpty ? nil : selection) }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 440)
    }
}

/// The pairing code, big, with how long it still works.
struct VaultPairingCode: View {
    let pairing: PairingCode
    let cancel: () -> Void

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let left = max(0, pairing.expires.timeIntervalSince(context.date))
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text(pairing.kind == .device ? "Add a Mac with FindGood" : "Add an app").font(.system(size: 13, weight: .semibold))
                    Spacer()
                    Button("Cancel", action: cancel).controlSize(.small)
                }
                HStack(spacing: 8) {
                    ForEach(Array(pairing.code.enumerated()), id: \.offset) { index, digit in
                        Text(String(digit))
                            .font(.system(size: 34, weight: .semibold, design: .rounded)).monospacedDigit()
                            .frame(width: 46, height: 60)
                            .background(RoundedRectangle(cornerRadius: 10).fill(left > 0 ? Tone.blue.opacity(0.08) : Color.primary.opacity(0.04)))
                            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(left > 0 ? Tone.blue.opacity(0.35) : Color.primary.opacity(0.1)))
                            .foregroundStyle(left > 0 ? Tone.ink : Color.secondary)
                        if index == 2 { Spacer().frame(width: 10) }
                    }
                }
                .frame(maxWidth: .infinity)
                .accessibilityElement()
                .accessibilityLabel("Pairing code \(pairing.code.map(String.init).joined(separator: " "))")
                if let address = pairing.address {
                    // Pairing goes only over Tailscale: the address to type with the code.
                    HStack(spacing: 8) {
                        Image(systemName: "network").font(.system(size: 11)).foregroundStyle(.secondary)
                        Text("Tailscale address").font(.system(size: 11)).foregroundStyle(.secondary)
                        Spacer(minLength: 8)
                        Text(address).font(.system(size: 12, weight: .medium, design: .monospaced)).textSelection(.enabled)
                            .lineLimit(1).truncationMode(.middle)
                        Button {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(address, forType: .string)
                        } label: { Image(systemName: "doc.on.doc").font(.system(size: 11)) }
                        .buttonStyle(.borderless)
                        .help("Copy the address")
                        .accessibilityLabel("Copy the Tailscale address")
                    }
                    .padding(.horizontal, 10).padding(.vertical, 7)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.04)))
                    .accessibilityElement(children: .combine)
                }
                VStack(alignment: .leading, spacing: 6) {
                    Meter(fraction: left / PairingCode.lasts, tint: left < 60 ? Tone.amber : Tone.blue, height: 3, track: Color.primary.opacity(0.08))
                    if !pairing.scopes.isEmpty {
                        Text("It will be able to: " + VaultWords.scopes(pairing.scopes).lowercased() + ".")
                            .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    HStack {
                        Text(pairing.kind == .device ? "Type the address and code on the other Mac, in Settings › Home base, with Tailscale on."
                             : "Give the app the address and code where it asks for the home base.")
                            .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        Spacer()
                        Text(left > 0 ? "Works for \(Int(left) / 60):\(String(format: "%02d", Int(left) % 60))" : "Ran out. Show a new one.")
                            .font(.system(size: 11, weight: .medium)).monospacedDigit()
                            .foregroundStyle(left < 60 ? Tone.amber : .secondary)
                    }
                }
            }
            .padding(.vertical, 6)
        }
    }
}

/// The top of Settings › Home base: the three parts a Mac can play, which one this Mac plays, and what that puts on it.
struct VaultRoleSection: View {
    @ObservedObject var model: VaultBaseModel

    /// This Mac's part, from the switch and the pairing.
    static func role(_ model: VaultBaseModel) -> VaultMacRole {
        if model.isBase { return .homeBase(running: model.running) }
        if case .connected(let name, _) = model.connection { return .travelMac(base: name, reachable: true) }
        return .standalone
    }

    /// What this part puts on this Mac, line by line: (symbol, what, where).
    static func lines(_ model: VaultBaseModel) -> [(symbol: String, title: String, detail: String)] {
        switch role(model) {
        case .homeBase:
            let macs = model.clients.filter { $0.kind == .mac }
            return [
                ("film.stack", "Master archive", model.masterRoot.map { $0 + " · add-only" } ?? "Not chosen yet: Trips go to, below"),
                ("books.vertical", "Catalogues", "Each library's .findgood folder (the Libraries tab shows where)"),
                ("tray.2", "Base state", model.stateFolder ?? "Application Support, on this Mac's own disk"),
                ("laptopcomputer", "Travel Macs", macs.isEmpty ? "None paired yet: Add a device, below"
                    : macs.map { $0.name + ($0.driveName.map { " (\($0))" } ?? "") }.joined(separator: ", ")),
            ]
        case .travelMac(let base, _):
            let spoken = LibraryWords.spoken(base, kind: .base)
            return [
                ("house", "Home base", "\(spoken.vaultSentence) keeps the originals and the master catalogue"),
                ("externaldrive", "Your travel drive", "A copy of the catalogue, the clips you carry, and what you change until it syncs"),
                ("tray.and.arrow.up", "Trips", "Dropped on Ingest, they go to \(spoken); clear the cards only once it says Safe to clear"),
            ]
        case .standalone:
            return [
                ("macstudio", "Keeps the RAID and stays on?", "Turn on This Mac is the home base, below"),
                ("laptopcomputer", "Travels with you?", "Pair it with your home base, below, over Tailscale"),
            ]
        }
    }

    var body: some View {
        let role = Self.role(model)
        Section {
            HStack(spacing: 8) {
                tile(.homeBase(running: true), "Keeps the RAID and every catalogue. Stays on.", current: role.isHomeBase)
                tile(.travelMac(base: "", reachable: true), "Paired with the base. Carries a travel mirror.", current: role.isTravelMac)
                tile(.standalone, "No home base yet. Everything on this Mac.", current: role == .standalone)
            }
            .padding(.vertical, 4)
            VStack(alignment: .leading, spacing: 7) {
                Text(role.headline).font(.system(size: 13, weight: .semibold))
                ForEach(Self.lines(model), id: \.title) { line in
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Image(systemName: line.symbol).font(.system(size: 11)).foregroundStyle(Tone.blue).frame(width: 18)
                        Text(line.title).font(.system(size: 12, weight: .medium)).frame(width: 150, alignment: .leading)
                        Text(line.detail).font(.system(size: 11.5)).foregroundStyle(.secondary)
                            .lineLimit(2).truncationMode(.middle).fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
            .padding(.vertical, 2)
        } header: {
            Text("This Mac's part")
        } footer: {
            VaultHint(VaultWhereWords.goodJunk + " The Libraries tab shows where every part of each library lives.")
        }
    }

    private func tile(_ role: VaultMacRole, _ words: String, current: Bool) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Image(systemName: role.symbol).font(.system(size: 13))
                Text(role.title).font(.system(size: 12, weight: .semibold))
                Spacer(minLength: 0)
                if current { Image(systemName: "checkmark.circle.fill").font(.system(size: 11)).foregroundStyle(Tone.blue) }
            }
            .foregroundStyle(current ? Tone.ink : Color.secondary)
            Text(words).font(.system(size: 10.5)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(9)
        .frame(maxWidth: .infinity, minHeight: 64, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 8).fill(current ? Tone.blue.opacity(0.08) : Color.primary.opacity(0.03)))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(current ? Tone.blue.opacity(0.45) : Color.primary.opacity(0.08)))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(role.title)\(current ? ", this Mac" : ""). \(words)")
    }
}
