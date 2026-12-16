import SwiftUI
import FindGoodKit

// Settings › Home base: whether this Mac is the home base (docs/VAULT.md, "The home base service"), who may reach it,
// and pairing; on any other Mac, connecting to the base.
// INTEGRATION: the HTTP service (`VaultServer`, tokens and pairing codes) implements `VaultBaseService` and pushes
// state into the model; Good Junk's account fills `accountBases` when signed in.

/// A device or app the base answers.
struct BaseClient: Identifiable, Equatable {
    enum Kind: Equatable { case mac, iphone, app, agent }
    var id: String
    var name: String
    var kind: Kind
    /// Its token's scopes: `read`, `preview`, `original`, `intake`, `suggest`, `admin`.
    var scopes: [String]
    var lastSeen: Date?

    var symbol: String {
        switch kind {
        case .mac: "laptopcomputer"
        case .iphone: "iphone"
        case .app: "app.badge"
        case .agent: "sparkles"
        }
    }
}

/// The 6-digit code another device types to pair.
struct PairingCode: Equatable {
    var code: String
    var expires: Date
    /// How long a code lasts.
    static let lasts: TimeInterval = 5 * 60

    /// "482 913".
    var spaced: String { code.count == 6 ? "\(code.prefix(3)) \(code.suffix(3))" : code }
}

/// A home base found in the Good Junk account.
struct AccountBase: Identifiable, Equatable {
    var id: String
    var name: String
    var lastSeen: Date?
    /// "on this network", "over Tailscale".
    var route: String?
}

/// This Mac, when it isn't the base: whether it's paired with one.
enum BaseConnection: Equatable {
    case notConnected
    case connecting
    case connected(name: String, route: String)
    case failed(String)
}

@MainActor protocol VaultBaseService: AnyObject {
    func attach(_ model: VaultBaseModel)
    func setHomeBase(_ on: Bool)
    func setPort(_ port: Int)
    func remove(client: String)
    func startPairing()
    func cancelPairing()
    func connect(code: String)
    func connect(accountBase: String)
    func disconnect()
}

@MainActor final class VaultBaseModel: ObservableObject {
    @Published var isBase = false
    /// The service is answering.
    @Published var running = false
    @Published var since: Date?
    /// ("On this network", "192.168.1.20"), ("Over Tailscale", "simons-mac-studio.tail2b4c.ts.net").
    @Published var addresses: [(label: String, host: String)] = []
    @Published var port = 7788
    @Published var clients: [BaseClient] = []
    @Published var pairing: PairingCode?
    @Published var connection: BaseConnection = .notConnected
    /// Bases in the Good Junk account; nil when not signed in.
    @Published var accountBases: [AccountBase]?
    @Published var code = ""
    let service: VaultBaseService

    init(service: VaultBaseService) {
        self.service = service
        service.attach(self)
    }

    /// INTEGRATION: swap `VaultBaseUnwired()` for the home base service's.
    static let shared = VaultBaseModel(service: CommandLine.arguments.contains("--vault-fixture")
                                       ? VaultBaseFixture(.base) : VaultBaseUnwired())
}

/// Until the service is wired: not the base, not connected, and the switch does nothing.
@MainActor final class VaultBaseUnwired: VaultBaseService {
    private weak var model: VaultBaseModel?
    func attach(_ model: VaultBaseModel) { self.model = model }
    func setHomeBase(_ on: Bool) {}
    func setPort(_ port: Int) { model?.port = port }
    func remove(client: String) {}
    func startPairing() {}
    func cancelPairing() {}
    func connect(code: String) { model?.connection = .failed("The home base can't be reached from this build yet.") }
    func connect(accountBase: String) {}
    func disconnect() {}
}

/// Made-up home bases for snapshots and `--vault-fixture`.
@MainActor final class VaultBaseFixture: VaultBaseService {
    enum Scenario { case base, baseIdle, connect, connectSignedOut, connected }
    private let scenario: Scenario
    private weak var model: VaultBaseModel?
    init(_ scenario: Scenario) { self.scenario = scenario }

    static let clients: [BaseClient] = [
        .init(id: "dev_mbp", name: "Simon's MacBook Pro", kind: .mac, scopes: ["read", "preview", "original", "intake", "suggest"],
              lastSeen: Date().addingTimeInterval(-4 * 60)),
        .init(id: "dev_iphone", name: "Simon's iPhone", kind: .iphone, scopes: ["read", "preview"], lastSeen: Date().addingTimeInterval(-26 * 3600)),
        .init(id: "app_cutgood", name: "CutGood", kind: .app, scopes: ["read", "preview", "original", "intake"], lastSeen: Date().addingTimeInterval(-40)),
        .init(id: "app_pilotgood", name: "PilotGood", kind: .app, scopes: ["read", "preview", "original"], lastSeen: Date().addingTimeInterval(-3 * 86_400)),
        .init(id: "agent_claude", name: "Claude (agents)", kind: .agent, scopes: ["read", "preview", "suggest"], lastSeen: Date().addingTimeInterval(-2 * 3600))
    ]

    func attach(_ model: VaultBaseModel) {
        self.model = model
        switch scenario {
        case .base, .baseIdle:
            model.isBase = true
            model.running = true
            model.since = Date().addingTimeInterval(-3 * 86_400)
            model.addresses = [("On this network", "192.168.1.20"), ("Over Tailscale", "simons-mac-studio.tail2b4c.ts.net")]
            model.clients = Self.clients
            if scenario == .base { model.pairing = PairingCode(code: "482913", expires: Date().addingTimeInterval(4 * 60 + 32)) }
        case .connect:
            model.accountBases = [AccountBase(id: "dev_studio", name: GatherFixture.thisMac, lastSeen: Date().addingTimeInterval(-60), route: "over Tailscale")]
            model.code = "482 9"
        case .connectSignedOut:
            model.accountBases = nil
            model.connection = .failed("That code didn't work. Codes last 5 minutes; show a new one on the home base.")
            model.code = "481 913"
        case .connected:
            model.connection = .connected(name: GatherFixture.thisMac, route: "over Tailscale")
        }
    }

    func setHomeBase(_ on: Bool) { model?.isBase = on; model?.running = on }
    func setPort(_ port: Int) { model?.port = port }
    func remove(client: String) { model?.clients.removeAll { $0.id == client } }
    func startPairing() { model?.pairing = PairingCode(code: "482913", expires: Date().addingTimeInterval(PairingCode.lasts)) }
    func cancelPairing() { model?.pairing = nil }
    func connect(code: String) { model?.connection = .connected(name: GatherFixture.thisMac, route: "on this network") }
    func connect(accountBase: String) { model?.connection = .connected(name: GatherFixture.thisMac, route: "over Tailscale") }
    func disconnect() { model?.connection = .notConnected }
}
