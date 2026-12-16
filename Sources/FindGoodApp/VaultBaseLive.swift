import SwiftUI
import AppKit
import FindGoodKit

/// Settings › Home base, for real: the switch saves `HomeBaseSettings` and starts or stops `HomeBase.shared`; devices are
/// its tokens; Add a Device makes a pairing code. On a Mac that isn't the base, a code typed here pairs it with the base
/// (`VaultLink`).
@MainActor final class VaultBaseLive: VaultBaseService {
    /// What a paired device may do (Add a Device): search, previews, originals, send trips in, suggest, and, for another
    /// Mac with FindGood only, sync its mirror drive. A code made for an app never gives `mirror` (`VaultTokens.granted`),
    /// and the base gives the token the kind the code was made for, whatever the device says.
    nonisolated static func pairingScopes(for kind: VaultTokens.Kind) -> [VaultScope] {
        kind == .device ? [.read, .preview, .original, .intake, .suggest, .mirror] : [.read, .preview, .original, .intake, .suggest]
    }

    private weak var model: VaultBaseModel?
    private let link: VaultLink
    private let homeBase: HomeBase
    private let settingsURL: URL
    /// The library folders chosen in the app, which the base serves.
    private let appLibraries: () -> [String]
    private var startedAtLaunch = false
    /// The start or stop asked for last: each waits for the one before, so two never overlap.
    private var restarting: Task<Void, Never>?
    /// This Mac's own Tailscale addresses, read when asked (tests stand in their own).
    private let tailscale: () -> [String]
    /// The running base's addresses, whole (`HomeBaseStatus.addresses`): where its Tailscale name comes from.
    private var baseAddresses: [String] = []

    init(link: VaultLink = .shared, homeBase: HomeBase = .shared, settingsURL: URL = HomeBaseSettings.defaultURL,
         appLibraries: @escaping () -> [String] = { VaultBaseLive.appLibraries() },
         tailscale: @escaping () -> [String] = { VaultPairingChannel.ownTailscaleAddresses() }) {
        self.link = link; self.homeBase = homeBase; self.settingsURL = settingsURL; self.appLibraries = appLibraries; self.tailscale = tailscale
    }

    /// Where another Mac pairs with this base now (`HomeBase.pairingHost`): nil when Tailscale isn't running here.
    private func refreshPairingAddress() {
        model?.pairingAddress = HomeBase.pairingHost(ownTailscale: tailscale(), addresses: baseAddresses)
    }

    /// Read fresh every time: Settings › Backup saves the Drive folder and schedule into the same file.
    private var settings: HomeBaseSettings { HomeBaseSettings.load(from: settingsURL) }

    /// The libraries chosen in FindGood (B-roll, Overlay, Music) and any added on the Libraries page. Only reads the
    /// app's settings and checks each folder is a library; a folder whose drive is off is kept (the base says so).
    nonisolated static func appLibraries(defaults: UserDefaults = .standard) -> [String] {
        var paths = ["library", "overlay", "music"].compactMap { defaults.string(forKey: $0) }
        paths += defaults.stringArray(forKey: VaultLibrariesLive.foldersKey) ?? []
        var out: [String] = []
        for path in paths where !path.isEmpty {
            let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath, isDirectory: true).standardizedFileURL
            let there = FileManager.default.fileExists(atPath: url.path)
            guard !there || Library(root: url).info() != nil, !out.contains(url.path) else { continue }
            out.append(url.path)
        }
        return out
    }

    func attach(_ model: VaultBaseModel) {
        self.model = model
        let settings = self.settings
        model.isBase = settings.isOn
        model.isAdmin = settings.isOn
        model.port = Int(settings.port)
        model.masterRoot = settings.masterRoot
        model.stateFolder = settings.stateFolder
        model.accountBases = nil
        refreshPairingAddress()
        refreshStateFolderSize(for: settings)
        if let base = link.base {
            model.connection = .connected(name: base.name, route: VaultLink.route(base.url))
            model.address = base.url.host ?? ""
        }
        refreshClients()
        Task {
            let status = await homeBase.status()
            // The base starts by itself only when it was left on.
            if settings.isOn, !status.running, !startedAtLaunch {
                startedAtLaunch = true
                restart()
            } else {
                apply(status)
            }
        }
    }

    // MARK: The base

    func setHomeBase(_ on: Bool) {
        guard let model else { return }
        model.isBase = on
        model.isAdmin = on
        model.problem = nil
        guard update({ $0.isOn = on }) else { return }
        restart { [weak self] in self?.refreshClients() }
    }

    func setPort(_ port: Int) {
        guard let model, port != Int(settings.port) else { return }
        guard (1024...65_535).contains(port) else { model.problem = "Pick a port from 1024 to 65535."; return }
        model.port = port
        guard update({ $0.port = UInt16(port) }) else { return }
        if settings.isOn { restart() }
    }

    func setMasterRoot(_ path: String?) {
        model?.masterRoot = path
        guard update({ $0.masterRoot = path }) else { return }
        refreshStateFolderSize(for: settings)
        if settings.isOn { restart() }
    }

    func setStateFolder(_ path: String?) {
        let trimmed = path?.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalized = (trimmed?.isEmpty == false) ? trimmed : nil
        model?.stateFolder = normalized
        guard update({ $0.stateFolder = normalized }) else { return }
        refreshStateFolderSize(for: settings)
        if settings.isOn { restart() }
    }

    func refreshStateFolderSize(for currentSettings: HomeBaseSettings? = nil) {
        let s = currentSettings ?? settings
        let folder: URL = (s.stateFolder?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
            ? s.resolvedStateFolder
            : homeBase.stateFolder
        let masterPath = s.masterRoot?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let master = masterPath.isEmpty ? nil : URL(fileURLWithPath: (masterPath as NSString).expandingTildeInPath, isDirectory: true)
        // Measured off the main thread, so an older measurement can finish after a newer one: only the newest lands.
        sizeGeneration += 1
        let generation = sizeGeneration
        Task { [weak self] in
            let bytes = await Task.detached(priority: .utility) { HomeBaseHousekeeping.folderSize(folder) }.value
            // Free space on the two drives the base writes most to (a master whose drive is off shows nothing).
            let (stateVolume, masterVolume) = await Task.detached(priority: .utility) { () -> (DiskSpace.Volume?, DiskSpace.Volume?) in
                let onMaster = master.flatMap { FileManager.default.fileExists(atPath: $0.path) ? DiskSpace.readSystem($0) : nil }
                return (DiskSpace.readSystem(folder), onMaster)
            }.value
            guard let self, generation == self.sizeGeneration else { return }
            self.model?.stateFolderBytes = bytes
            self.model?.stateVolume = stateVolume
            self.model?.masterVolume = masterVolume
        }
    }

    /// Goes up with every state-folder measurement asked for (`refreshStateFolderSize`).
    private var sizeGeneration = 0

    /// Starts the base as the settings are now (stopping it first), or stops it when they say off. One at a time.
    private func restart(then: (@MainActor () -> Void)? = nil) {
        let previous = restarting
        restarting = Task { [weak self] in
            await previous?.value
            guard let self else { return }
            var settings = self.settings
            if settings.isOn {
                let chosen = self.appLibraries()
                if !chosen.isEmpty, chosen != settings.libraryFolders {
                    settings.libraryFolders = chosen
                    _ = self.update { $0.libraryFolders = chosen }
                }
                do { self.apply(try await self.homeBase.start(settings)) }
                catch {
                    await self.homeBase.stop()
                    self.apply(HomeBaseStatus(running: false, problem: Self.startProblem(error, settings: settings)))
                }
            } else {
                await self.homeBase.stop()
                self.apply(await self.homeBase.status())
            }
            self.refreshStateFolderSize(for: settings)
            then?()
        }
    }

    /// Waits for the last start or stop (tests).
    func settled() async { await restarting?.value }

    /// Why the base didn't start, in plain words.
    nonisolated static func startProblem(_ error: Error, settings: HomeBaseSettings) -> String {
        let words = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        let lower = words.lowercased()
        if lower.contains("address already in use") || lower.contains("error 48") || lower.contains("eaddrinuse") {
            return "Port \(settings.port) is already in use by another app. Choose another port, or quit the app using it."
        }
        if settings.libraryFolders.isEmpty || lower.contains("choose at least one library") {
            return "Choose a library first: the home base serves the B-roll, Overlay and Music libraries chosen in FindGood."
        }
        return "The home base didn't start: \(words)"
    }

    /// Changes the saved settings (read fresh, so nothing another page saved is lost). False when it couldn't save.
    @discardableResult
    private func update(_ change: (inout HomeBaseSettings) -> Void) -> Bool {
        var settings = self.settings
        change(&settings)
        do { try settings.save(to: settingsURL); return true }
        catch { model?.problem = "Couldn't save the home base settings: \(error.localizedDescription)"; return false }
    }

    private func apply(_ status: HomeBaseStatus) {
        guard let model else { return }
        model.running = status.running
        model.since = status.running ? (model.since ?? Date()) : nil
        // The kit gives whole addresses ("http://192.168.1.20:7788"); the page shows the host beside the port.
        model.addresses = status.addresses.map { address in
            let host = URL(string: address)?.host ?? address
            return (Self.label(host), host)
        }
        if let port = status.port { model.port = Int(port) }
        model.problem = status.problem
        baseAddresses = status.addresses
        refreshPairingAddress()
    }

    /// "On this network", "Over Tailscale", "On this Mac".
    static func label(_ host: String) -> String {
        let lower = host.lowercased()
        if lower == "127.0.0.1" || lower == "localhost" || lower == "::1" { return "On this Mac" }
        return VaultLink.isTailscale(lower) ? "Over Tailscale" : "On this network"
    }

    // MARK: Devices

    func refreshClients() {
        let folders = Set(settings.libraryFolders + appLibraries())
        var drives: [BaseMirrorDrive] = []
        var seen = Set<String>()
        for path in folders.sorted() where !path.isEmpty {
            let root = URL(fileURLWithPath: (path as NSString).expandingTildeInPath, isDirectory: true)
            guard let registry = try? Library(root: root).locations() else { continue }
            for loc in registry.locations where loc.kind == .volume && loc.role == .mirror {
                if seen.insert(loc.id).inserted {
                    drives.append(BaseMirrorDrive(id: loc.id, name: loc.name, root: loc.root))
                }
            }
        }
        let driveNames = Dictionary(uniqueKeysWithValues: drives.map { ($0.id, $0.name) })
        model?.mirrorDrives = drives
        model?.clients = homeBase.tokens.list().map { token in
            let driveName = token.locationId.map { driveNames[$0] ?? $0 }
            return BaseClient(id: token.id, name: token.name, kind: Self.kind(token.name, token: token.effectiveKind), scopes: token.scopes.map(\.rawValue),
                              lastSeen: token.lastUsed, driveId: token.locationId, driveName: driveName)
        }
    }

    /// How the list shows it: by what its pass is for (an app's pass is never shown as a Mac), then by its name.
    static func kind(_ name: String, token: VaultTokens.Kind? = nil) -> BaseClient.Kind {
        let lower = name.lowercased()
        if token == .app {
            return lower.contains("claude") || lower.contains("agent") || lower.contains("codex") ? .agent : .app
        }
        if lower.contains("iphone") || lower.contains("ipad") { return .iphone }
        if ["cutgood", "pilotgood", "packgood", "writegood"].contains(where: lower.contains) { return .app }
        if lower.contains("claude") || lower.contains("agent") || lower.contains("codex") { return .agent }
        return .mac
    }

    func remove(client: String) {
        do { _ = try homeBase.tokens.revoke(client) } catch { model?.problem = "Couldn't remove it: \(error.localizedDescription)" }
        refreshClients()
    }

    func rebind(client: String, to locationId: String?) {
        guard model?.isBase == true, model?.isAdmin == true else {
            model?.problem = "Only an admin on the home base can move a device to another drive."
            return
        }
        let trimmed = locationId?.trimmingCharacters(in: .whitespacesAndNewlines)
        let target = (trimmed?.isEmpty == false) ? trimmed : nil
        do {
            _ = try homeBase.tokens.rebind(client, to: target)
        } catch {
            model?.problem = "Couldn't move it: \(error.localizedDescription)"
        }
        refreshClients()
    }

    func startPairing(for kind: VaultTokens.Kind) {
        // One code at a time: the one shown before stops working.
        if let old = model?.pairing?.code { _ = try? homeBase.tokens.cancelPairCode(old) }
        model?.pairing = nil
        // Pairing goes only over Tailscale (or on this Mac itself): without Tailscale running here, no other Mac could
        // use a code, so none is made (the page says to turn it on).
        refreshPairingAddress()
        guard let address = model?.pairingAddress else { return }
        let scopes = Self.pairingScopes(for: kind)
        do {
            let code = try homeBase.tokens.makePairCode(name: kind == .device ? "Paired Mac" : "Paired app", scopes: scopes, kind: kind)
            model?.pairing = PairingCode(code: code, expires: Date().addingTimeInterval(VaultTokens.codeLifetime),
                                         scopes: scopes.map(\.rawValue), kind: kind, address: address)
        } catch {
            model?.problem = "Couldn't make a code: \(error.localizedDescription)"
        }
    }

    /// Hides the code and stops it working.
    func cancelPairing() {
        guard let code = model?.pairing?.code else { return }
        model?.pairing = nil
        do { try homeBase.tokens.cancelPairCode(code) } catch { model?.problem = "Couldn't cancel the code: \(error.localizedDescription)" }
    }

    // MARK: Not the base

    func connect(code: String) {
        guard let model else { return }
        let address = model.address
        model.connection = .connecting
        Task {
            do {
                let base = try await link.pair(address: address, code: code, deviceName: VaultDevice.current().name)
                model.connection = .connected(name: base.name, route: VaultLink.route(base.url))
                model.code = ""
                // An address off this network and the tailnet: said plainly under the connection.
                model.problem = link.addressWarning
            } catch {
                model.connection = .failed(error.localizedDescription)
            }
        }
    }

    func connect(accountBase: String) {
        model?.connection = .failed("Finding the home base through Good Junk isn't ready yet. Type its address and a code.")
    }

    func disconnect() {
        link.forget()
        model?.connection = .notConnected
        model?.problem = nil
    }
}
