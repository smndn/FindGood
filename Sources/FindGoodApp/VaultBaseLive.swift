import SwiftUI
import AppKit
import FindGoodKit

/// Settings › Home base, for real: the switch saves `HomeBaseSettings` and starts or stops `HomeBase.shared`; devices are
/// its tokens; Add a Device makes a pairing code. On a Mac that isn't the base, a code typed here pairs it with the base
/// (`VaultLink`).
@MainActor final class VaultBaseLive: VaultBaseService {
    /// What a paired device may do (Add a Device): search, previews, originals, send trips in, suggest.
    static let pairingScopes: [VaultScope] = [.read, .preview, .original, .intake, .suggest]

    private weak var model: VaultBaseModel?
    private let link: VaultLink
    private var settings = HomeBaseSettings.load()
    private var startedAtLaunch = false

    init(link: VaultLink = .shared) { self.link = link }

    func attach(_ model: VaultBaseModel) {
        self.model = model
        model.isBase = settings.isOn
        model.port = Int(settings.port)
        model.masterRoot = settings.masterRoot
        model.accountBases = nil
        if let base = link.base {
            model.connection = .connected(name: base.name, route: VaultLink.route(base.url))
            model.address = base.url.host ?? ""
        }
        refreshClients()
        Task {
            let status = await HomeBase.shared.status()
            // The base starts by itself only when it was left on.
            if settings.isOn, !status.running, !startedAtLaunch {
                startedAtLaunch = true
                await start()
            } else {
                apply(status)
            }
        }
    }

    // MARK: The base

    func setHomeBase(_ on: Bool) {
        guard let model else { return }
        settings.isOn = on
        model.isBase = on
        model.problem = nil
        save()
        Task {
            if on { await start() } else { await HomeBase.shared.stop(); apply(await HomeBase.shared.status()) }
            refreshClients()
        }
    }

    func setPort(_ port: Int) {
        guard let model, port != Int(settings.port) else { return }
        guard (1024...65_535).contains(port) else { model.problem = "Pick a port from 1024 to 65535."; return }
        settings.port = UInt16(port)
        model.port = port
        save()
        if settings.isOn { Task { await HomeBase.shared.stop(); await start() } }
    }

    func setMasterRoot(_ path: String?) {
        settings.masterRoot = path
        model?.masterRoot = path
        save()
        if settings.isOn { Task { await HomeBase.shared.stop(); await start() } }
    }

    private func start() async {
        do { apply(try await HomeBase.shared.start(settings)) }
        catch {
            var status = await HomeBase.shared.status()
            status.running = false
            status.problem = "The home base didn't start: \(error.localizedDescription)"
            apply(status)
        }
    }

    private func save() {
        do { try settings.save() } catch { model?.problem = "Couldn't save the home base settings: \(error.localizedDescription)" }
    }

    private func apply(_ status: HomeBaseStatus) {
        guard let model else { return }
        model.running = status.running
        model.since = status.running ? (model.since ?? Date()) : nil
        model.addresses = status.addresses.map { (Self.label($0), $0) }
        if let port = status.port { model.port = Int(port) }
        model.problem = status.problem
    }

    /// "On this network", "Over Tailscale", "On this Mac".
    static func label(_ host: String) -> String {
        let lower = host.lowercased()
        if lower == "127.0.0.1" || lower == "localhost" || lower == "::1" { return "On this Mac" }
        return VaultLink.isTailscale(lower) ? "Over Tailscale" : "On this network"
    }

    // MARK: Devices

    func refreshClients() {
        model?.clients = HomeBase.shared.tokens.list().map { token in
            BaseClient(id: token.id, name: token.name, kind: Self.kind(token.name), scopes: token.scopes.map(\.rawValue), lastSeen: token.lastUsed)
        }
    }

    static func kind(_ name: String) -> BaseClient.Kind {
        let lower = name.lowercased()
        if lower.contains("iphone") || lower.contains("ipad") { return .iphone }
        if ["cutgood", "pilotgood", "packgood", "writegood"].contains(where: lower.contains) { return .app }
        if lower.contains("claude") || lower.contains("agent") || lower.contains("codex") { return .agent }
        return .mac
    }

    func remove(client: String) {
        do { _ = try HomeBase.shared.tokens.revoke(client) } catch { model?.problem = "Couldn't remove it: \(error.localizedDescription)" }
        refreshClients()
    }

    func startPairing() {
        do {
            let code = try HomeBase.shared.tokens.makePairCode(name: "Paired device", scopes: Self.pairingScopes)
            model?.pairing = PairingCode(code: code, expires: Date().addingTimeInterval(VaultTokens.codeLifetime),
                                         scopes: Self.pairingScopes.map(\.rawValue))
        } catch {
            model?.problem = "Couldn't make a code: \(error.localizedDescription)"
        }
    }

    /// Hides the code. It stops working on its own when its time runs out.
    func cancelPairing() { model?.pairing = nil }

    // MARK: Not the base

    func connect(code: String) {
        guard let model else { return }
        let address = model.address
        model.connection = .connecting
        Task {
            do {
                let base = try await link.pair(address: address, code: code, deviceName: Host.current().localizedName)
                model.connection = .connected(name: base.name, route: VaultLink.route(base.url))
                model.code = ""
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
    }
}
