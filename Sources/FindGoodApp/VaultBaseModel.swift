import SwiftUI
import FindGoodKit

// Settings › Home base: whether this Mac is the home base (docs/VAULT.md, "The home base service"), who may reach it,
// and pairing; on any other Mac, connecting to the base.
// The app's service is `VaultBaseLive` (HomeBase.shared, its tokens and pairing codes, and `VaultLink` on other Macs);
// `VaultBaseFixture` only with `--vault-fixture` and in snapshots. Good Junk's account doesn't list bases yet, so
// `accountBases` stays nil.

/// A device or app the base answers.
struct BaseClient: Identifiable, Equatable {
    enum Kind: Equatable { case mac, iphone, app, agent }
    var id: String
    var name: String
    var kind: Kind
    /// Its token's scopes: `read`, `preview`, `original`, `intake`, `suggest`, `mirror`, `admin`.
    var scopes: [String]
    var lastSeen: Date?
    /// The mirror drive (`VaultLocation.id`) this device is bound to, if any.
    var driveId: String? = nil
    /// Friendly name of the bound travel drive (from the base's libraries' `locations.json`, else `driveId`).
    var driveName: String? = nil

    var symbol: String {
        switch kind {
        case .mac: "laptopcomputer"
        case .iphone: "iphone"
        case .app: "app.badge"
        case .agent: "sparkles"
        }
    }
}

/// A known travel/mirror drive registered in the home base's libraries, for rebinding a paired device.
struct BaseMirrorDrive: Identifiable, Equatable {
    var id: String
    var name: String
    var root: String?
}

/// The 6-digit code another device types to pair.
struct PairingCode: Equatable {
    var code: String
    var expires: Date
    /// What the device it pairs may do (token scopes).
    var scopes: [String] = []
    /// Who it's for, chosen when it was made: another Mac with FindGood (`device`) or an app (`app`). The base gives
    /// the token this kind, whatever the device says.
    var kind: VaultTokens.Kind = .device
    /// The base's Tailscale address to type with the code (`HomeBase.pairingHost`): pairing goes only over Tailscale.
    var address: String? = nil
    /// How long a code lasts.
    static let lasts: TimeInterval = VaultTokens.codeLifetime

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
    /// The RAID folder trips are filed into (nil: not chosen).
    func setMasterRoot(_ path: String?)
    /// Where the home base keeps export jobs, upload scratch and backup state (nil: default Application Support).
    func setStateFolder(_ path: String?)
    func remove(client: String)
    /// Admin-only: moves a paired device's token to another mirror drive (or nil to pick the next drive it syncs with).
    func rebind(client: String, to locationId: String?)
    /// Shows a code for another Mac with FindGood (`device`) or for an app (`app`): the code decides the token's kind.
    func startPairing(for kind: VaultTokens.Kind)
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
    /// Mirror drives known to the base's libraries, offered in "Move to another drive…".
    @Published var mirrorDrives: [BaseMirrorDrive] = []
    /// True only when administering the home base on this Mac.
    @Published var isAdmin = false
    @Published var pairing: PairingCode?
    @Published var connection: BaseConnection = .notConnected
    /// Bases in the Good Junk account; nil when not signed in.
    @Published var accountBases: [AccountBase]?
    @Published var code = ""
    /// The base's address, typed on a Mac that isn't the base: "studio.local".
    @Published var address = ""
    /// The RAID folder trips are filed into, on the base.
    @Published var masterRoot: String?
    /// Where the home base keeps export jobs, upload scratch and backup state (nil: default Application Support).
    @Published var stateFolder: String?
    /// Current size of the state folder in bytes, measured off the main thread.
    @Published var stateFolderBytes: Int64?
    /// The drive the state folder is on, and the master's: their names and free space (nil until measured, or when
    /// the drive isn't there).
    @Published var stateVolume: DiskSpace.Volume?
    @Published var masterVolume: DiskSpace.Volume?
    /// Something that went wrong, in plain words.
    @Published var problem: String?
    /// On the base: where another Mac pairs with it, its Tailscale name or address (`HomeBase.pairingHost`); nil when
    /// Tailscale isn't running on this Mac, and then no code is offered (pairing goes only over Tailscale).
    @Published var pairingAddress: String?
    let service: VaultBaseService

    init(service: VaultBaseService) {
        self.service = service
        service.attach(self)
    }

    // MARK: Add a device (on the base)

    enum AddDevice: Equatable {
        /// Tailscale isn't running here: says so, and offers no code.
        case needsTailscale
        /// Ready to show a code for this address.
        case ready(address: String)
        /// A code is showing.
        case showing(PairingCode)
    }

    var addDevice: AddDevice {
        if let pairing { return .showing(pairing) }
        guard let pairingAddress else { return .needsTailscale }
        return .ready(address: pairingAddress)
    }

    static let turnOnTailscale = "Turn on Tailscale on this Mac to pair another device."
    static let turnOnTailscaleWhy = "Pairing goes only over Tailscale, which keeps the code away from anyone else on the network."

    // MARK: Connecting (on another Mac)

    static let connectWhy = "Pairing goes only over Tailscale, so no one else on the network can catch the code."

    /// Plain words when the typed address isn't one a pairing may go to (`VaultLink.pairingAddressProblem`).
    var addressProblem: String? { VaultLink.pairingAddressProblem(address) }

    var canConnect: Bool {
        code.filter(\.isNumber).count == 6 && !address.trimmingCharacters(in: .whitespaces).isEmpty && addressProblem == nil && connection != .connecting
    }

    /// The app's: the real home base, or the made-up one with `--vault-fixture`.
    static let shared = VaultBaseModel(service: VaultFixtures.isOn ? VaultBaseFixture(VaultBaseFixture.launchScenario) : VaultBaseLive())
}

/// `--vault-fixture`: the vault pages show made-up libraries, trips, bases and backups (for layouts and screenshots).
enum VaultFixtures {
    static var isOn: Bool { CommandLine.arguments.contains("--vault-fixture") }
}

/// Made-up home bases for snapshots and `--vault-fixture`.
@MainActor final class VaultBaseFixture: VaultBaseService {
    enum Scenario { case base, baseIdle, baseNoTailscale, connect, connectNotTailscale, connectSignedOut, connected }
    static let tailscaleName = VaultPairingRoute.exampleAddress
    /// `--vault-fixture-role travel` shows a paired travel Mac, `standalone` one not paired yet.
    @MainActor static var launchScenario: Scenario {
        switch VaultLibrariesFixture.launchRole {
        case .base: .base
        case .travel: .connected
        case .standalone: .connect
        }
    }
    private let scenario: Scenario
    private weak var model: VaultBaseModel?
    init(_ scenario: Scenario) { self.scenario = scenario }

    static let clients: [BaseClient] = [
        .init(id: "dev_mbp", name: "Simon's MacBook Pro", kind: .mac, scopes: ["read", "preview", "original", "intake", "suggest"],
              lastSeen: Date().addingTimeInterval(-4 * 60), driveId: "loc_pnyssd", driveName: "PNYSSD"),
        .init(id: "dev_iphone", name: "Simon's iPhone", kind: .iphone, scopes: ["read", "preview"], lastSeen: Date().addingTimeInterval(-26 * 3600)),
        .init(id: "app_cutgood", name: "CutGood", kind: .app, scopes: ["read", "preview", "original", "intake"], lastSeen: Date().addingTimeInterval(-40)),
        .init(id: "app_pilotgood", name: "PilotGood", kind: .app, scopes: ["read", "preview", "original"], lastSeen: Date().addingTimeInterval(-3 * 86_400)),
        .init(id: "agent_claude", name: "Claude (agents)", kind: .agent, scopes: ["read", "preview", "suggest"], lastSeen: Date().addingTimeInterval(-2 * 3600))
    ]

    static let mirrorDrives: [BaseMirrorDrive] = [
        .init(id: "loc_pnyssd", name: "PNYSSD", root: "/Volumes/PNYSSD/FlightFormula-B-roll"),
        .init(id: "loc_travelssd2", name: "Backup SSD", root: "/Volumes/BackupSSD/B-roll")
    ]

    func attach(_ model: VaultBaseModel) {
        self.model = model
        switch scenario {
        case .base, .baseIdle, .baseNoTailscale:
            model.isBase = true
            model.isAdmin = true
            model.running = true
            // A running base files trips somewhere (a path shown, never read).
            model.masterRoot = "/Volumes/LocalRAID/FlightFormula/RawFootage"
            model.since = Date().addingTimeInterval(-3 * 86_400)
            model.addresses = scenario == .baseNoTailscale ? [("On this network", "192.168.1.20")]
                : [("On this network", "192.168.1.20"), ("Over Tailscale", Self.tailscaleName)]
            model.pairingAddress = scenario == .baseNoTailscale ? nil : Self.tailscaleName
            model.stateFolder = "/Volumes/SimonBotStudioSSD/FindGoodBase"
            model.stateFolderBytes = 148_000_000
            model.stateVolume = DiskSpace.Volume(name: "SimonBotStudioSSD", available: 612_000_000_000, total: 1_000_000_000_000)
            model.masterVolume = DiskSpace.Volume(name: "LocalRAID", available: 9_400_000_000_000, total: 48_000_000_000_000)
            model.mirrorDrives = Self.mirrorDrives
            model.clients = Self.clients
            if scenario == .base {
                model.pairing = PairingCode(code: "482913", expires: Date().addingTimeInterval(4 * 60 + 32), scopes: ["read", "preview", "original", "intake", "suggest"],
                                            address: Self.tailscaleName)
            }
        case .connect:
            model.accountBases = [AccountBase(id: "dev_studio", name: GatherFixture.thisMac, lastSeen: Date().addingTimeInterval(-60), route: "over Tailscale")]
            model.code = "482 9"
            model.address = Self.tailscaleName
        case .connectNotTailscale:
            model.code = "482 913"
            model.address = "studio.local"
        case .connectSignedOut:
            model.accountBases = nil
            model.connection = .failed("That code doesn't work. Make a new one on the base.")
            model.code = "481 913"
        case .connected:
            model.connection = .connected(name: GatherFixture.thisMac, route: "over Tailscale")
        }
    }

    func setHomeBase(_ on: Bool) { model?.isBase = on; model?.isAdmin = on; model?.running = on }
    func setPort(_ port: Int) { model?.port = port }
    func setMasterRoot(_ path: String?) { model?.masterRoot = path }
    func setStateFolder(_ path: String?) { model?.stateFolder = path }
    func remove(client: String) { model?.clients.removeAll { $0.id == client } }
    func rebind(client: String, to locationId: String?) {
        guard model?.isBase == true, model?.isAdmin == true else { return }
        guard let i = model?.clients.firstIndex(where: { $0.id == client }) else { return }
        model?.clients[i].driveId = locationId
        model?.clients[i].driveName = locationId.map { id in model?.mirrorDrives.first(where: { $0.id == id })?.name ?? id }
    }
    func startPairing(for kind: VaultTokens.Kind) {
        guard let address = model?.pairingAddress else { return }
        model?.pairing = PairingCode(code: "482913", expires: Date().addingTimeInterval(PairingCode.lasts),
                                     scopes: VaultBaseLive.pairingScopes(for: kind).map(\.rawValue), kind: kind, address: address)
    }
    func cancelPairing() { model?.pairing = nil }
    func connect(code: String) { model?.connection = .connected(name: GatherFixture.thisMac, route: "over Tailscale") }
    func connect(accountBase: String) { model?.connection = .connected(name: GatherFixture.thisMac, route: "over Tailscale") }
    func disconnect() { model?.connection = .notConnected }
}
