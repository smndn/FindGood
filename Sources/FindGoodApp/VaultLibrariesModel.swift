import SwiftUI
import FindGoodKit

// The Libraries page's data: each library as the page shows it, where its files are, and the few things the page
// can ask of the vault. Fed by a `VaultLibrariesSource`: the app's is `VaultLibrariesLive` (the libraries chosen in
// FindGood and added on the page, read from their `.findgood` folders); `VaultLibrariesFixture` (numbers measured
// 2026-12-16) only with `--vault-fixture` and in snapshots.

/// One library, as the Libraries page shows it.
struct VaultLibrarySummary: Identifiable, Equatable {
    enum Kind: String, CaseIterable, Identifiable {
        case ownFootage, foundOnline, music, publicDomain
        var id: String { rawValue }
        var title: String {
            switch self {
            case .ownFootage: "Your own footage"
            case .foundOnline: "Found online"
            case .music: "Music"
            case .publicDomain: "Public domain"
            }
        }
        var badge: String {
            switch self {
            case .ownFootage: "Your footage"
            case .foundOnline: "Found online"
            case .music: "Music"
            case .publicDomain: "Public domain"
            }
        }
        var symbol: String {
            switch self {
            case .ownFootage: "video"
            case .foundOnline: "globe"
            case .music: "music.note"
            case .publicDomain: "building.columns"
            }
        }
        /// What one item is called.
        func items(_ n: Int) -> String {
            switch self {
            case .music: n == 1 ? "track" : "tracks"
            default: n == 1 ? "clip" : "clips"
            }
        }
        /// The tab that searches it.
        var scope: Results.Scope {
            switch self {
            case .ownFootage: .broll
            case .foundOnline: .overlay
            case .music: .music
            case .publicDomain: .publicDomain
            }
        }
        /// The kinds a new library can be (Public Domain is attached, never made here).
        static let makeable: [Kind] = [.ownFootage, .foundOnline, .music]
    }

    /// Clips (or tracks), hours and bytes, each when known.
    struct Tally: Equatable {
        var count: Int
        var seconds: Double?
        var bytes: Int64?
    }

    var id: String
    var name: String
    /// Who it belongs to; nil = shared by every organisation (Public Domain).
    var org: OrgRef?
    var kind: Kind
    /// Everything in it; nil when it is searched elsewhere and not counted here.
    var total: Tally?
    /// The clips kept (your own footage).
    var kept: Tally?
    /// 360° recordings, counted apart from the clips.
    var recordings360: Tally?
    var locations: [VaultLocationSummary]
    /// What FindGood looks for in it; nil for libraries that aren't read (Music, Public Domain).
    var brief: Brief?
    var readOnly = false
    var formerNames: [String] = []
    /// A library from before the vault: no permanent id or no list of drives yet (Set Up for the Vault).
    var needsSetUp = false
    /// For a B-roll library waiting to be set up: the archive folder FindGood scans for footage, when known.
    var setUpMasterPath: String? = nil
    /// Waiting journal conflicts + delete requests in `.findgood/needs-a-look.json` and `pending-deletes.json`.
    var needsALookCount: Int = 0
    /// Where its catalogue (the `.findgood` folder: ratings, tags, sheets, brief) is on this Mac; nil when it has none
    /// here (Public Domain).
    var catalogue: VaultCataloguePlace? = nil
    /// Changes made on this library's travel drive (its journal) that the home base hasn't taken yet.
    var pendingSync: Int = 0
    /// Clips with a copy on a travel drive and no original on the master archive or Drive backup yet.
    var onlyOnMirror: Int = 0

    var master: VaultLocationSummary? { locations.first { $0.location.role == .master } }
}

/// Where a library's catalogue (`.findgood`) is: its folder, the drive it's on, and whether it's there now.
struct VaultCataloguePlace: Equatable {
    var path: String
    /// The drive's name ("SimonBotStudioSSD"); nil when it's on this Mac's own disk.
    var drive: String?
    var online: Bool
}

/// One location of a library, as a pill: its name, whether it's there now, and how much it holds.
struct VaultLocationSummary: Identifiable, Equatable {
    enum Holds: Equatable {
        /// The master: everything.
        case everything
        /// A mirror: this much of it.
        case bytes(Int64)
        /// A backup on its way: done of total.
        case backup(done: Int64, total: Int64)
        /// A place it's reached over the network and only read (the warehouse).
        case readOnly
        /// Asked for but not set up on this Mac (Google Drive with no account).
        case notSetUp
    }
    var location: VaultLocation
    var online: Bool
    var holds: Holds
    var id: String { location.id }

    var share: Double? {
        if case .backup(let done, let total) = holds, total > 0 { return min(1, Double(done) / Double(total)) }
        return nil
    }

    /// "LocalRAID · master", "Travel SSD · 1.9 TB here", "Google Drive · 32% backed up", "LocalRAID · off".
    var pillText: String {
        let name = location.name
        if case .notSetUp = holds { return "\(name) · not set up" }
        if !online, location.kind == .volume { return "\(name) · off" }
        if !online { return "\(name) · can't reach" }
        switch holds {
        case .everything: return "\(name) · master"
        case .bytes(let bytes): return "\(name) · \(LibraryWords.size(bytes)) here"
        case .backup: return "\(name) · \(LibraryWords.percent(share ?? 0)) backed up"
        case .readOnly: return "\(name) · read only"
        case .notSetUp: return name
        }
    }

    /// The pill read aloud.
    var spoken: String {
        let role: String = switch location.role {
        case .master: "the master copy"
        case .mirror: "a travel copy"
        case .backup: "the backup"
        }
        let state = holds == .notSetUp ? "not set up" : online ? "connected" : (location.kind == .volume ? "switched off" : "can't be reached")
        return "\(location.name), \(role), \(state). \(pillText)"
    }
}

/// Where one clip is, and every way to get it here, fastest first.
struct VaultClipWhereabouts: Equatable {
    struct Place: Identifiable, Equatable {
        enum Status: Equatable {
            /// On a drive attached to this Mac.
            case here
            /// On a location away from this Mac ("On LocalRAID", "On Google Drive").
            case away
            /// Its only verified copy.
            case onlyCopy
            /// The backup location doesn't have it yet.
            case notBackedUp
            /// A mirror that doesn't carry this clip.
            case notHere
        }
        var location: VaultLocation
        var status: Status
        var online: Bool
        var id: String { location.id }
    }
    var places: [Place]
    var routes: RouteChoice
    /// The stretch asked for (the chosen shot), when a route can send just that.
    var section: ClosedRange<Double>?
    /// Location names by id, for the routes.
    var names: [String: String]

    var isHere: Bool { places.contains { $0.status == .here } }
}

/// What a new library is made from.
struct NewLibraryDraft: Equatable {
    var kind: VaultLibrarySummary.Kind = .ownFootage
    var name = ""
    var org = ""
    var orgId: String?
    var preset: BriefPreset.ID = .general
    var words = ""
    var brief: BriefDraft = BriefDrafter.draft(words: "", preset: .general)
    var masterPath = ""
    var travelDrive = false
    var travelPath = ""
    var googleDrive = false
    var drivePath = ""

    var canGoOn1: Bool { !name.trimmingCharacters(in: .whitespaces).isEmpty && !org.trimmingCharacters(in: .whitespaces).isEmpty }
    var canCreate: Bool { canGoOn1 && !masterPath.isEmpty && (!travelDrive || !travelPath.isEmpty) && (!googleDrive || !drivePath.isEmpty) }
}

/// One journal conflict waiting for Simon's decision on the Needs a look sheet.
struct VaultNeedsALookConflict: Identifiable, Equatable, Sendable {
    var id: String
    var clipId: String
    var clipName: String
    var field: NeedsALookItem.Field
    var baseValue: String
    var mirrorValue: String
    var fromDevice: String
    var reason: String
    var createdAt: Date
}

/// One delete request from a mirror waiting for Simon's decision on the Needs a look sheet.
struct VaultNeedsALookDelete: Identifiable, Equatable, Sendable {
    var id: String
    var clipId: String
    var clipName: String
    var fromDevice: String
    var reason: String?
    var requestedAt: Date
    /// True when this library's folder is a master location (delete is never allowed on a master).
    var onMasterLocation: Bool
}

struct VaultNeedsALookBundle: Equatable, Sendable {
    var conflicts: [VaultNeedsALookConflict] = []
    var deletes: [VaultNeedsALookDelete] = []
    var isEmpty: Bool { conflicts.isEmpty && deletes.isEmpty }
}

/// What the Libraries page can ask of the vault.
@MainActor
protocol VaultLibrariesSource: AnyObject {
    var libraries: [VaultLibrarySummary] { get }
    /// Good Junk organisations when signed in; empty when not (the organisation is typed).
    var organisations: [OrgRef] { get }
    /// Whether Google Drive is set up on this Mac (rclone remote present).
    var googleDriveReady: Bool { get }
    /// Whether the AI can sharpen a brief here.
    var canRefine: Bool { get }
    func rename(_ libraryId: String, to name: String) async throws
    func setBrief(_ libraryId: String, _ brief: Brief) async throws
    func create(_ draft: NewLibraryDraft) async throws -> String
    func whereIs(_ record: ClipRecord, section: ClosedRange<Double>?) -> VaultClipWhereabouts?
    func get(_ route: VaultRoute, clipId: String) async throws
    func refine(_ draft: BriefDraft, words: String, library: String) async throws -> BriefDraft
    /// The model the source tells when its libraries change.
    func attach(_ model: VaultLibrariesModel)
    /// Reads the libraries again.
    func refresh()
    /// Gives a library from before the vault its permanent id and its list of drives.
    func setUp(_ libraryId: String) async throws
    /// Gives a library from before the vault its permanent id and its list of drives, with an explicitly confirmed archive folder.
    func setUp(_ libraryId: String, master: String?) async throws
    /// Reads journal conflicts and delete requests waiting for this library.
    func needsALook(_ libraryId: String) async throws -> VaultNeedsALookBundle
    func resolveConflict(_ libraryId: String, itemId: String, takeMirror: Bool) async throws
    func resolveDelete(_ libraryId: String, requestId: String, delete: Bool) async throws
    /// The organisation typed last, for a new library when there's no Good Junk list.
    var suggestedOrganisation: String? { get }
    /// This Mac's part in the vault and what the home base keeps where, for the "Where everything lives" map.
    var thisMac: VaultThisMac { get }
}

extension VaultLibrariesSource {
    func attach(_ model: VaultLibrariesModel) {}
    func refresh() {}
    func setUp(_ libraryId: String) async throws {}
    func setUp(_ libraryId: String, master: String?) async throws { try await setUp(libraryId) }
    func needsALook(_ libraryId: String) async throws -> VaultNeedsALookBundle { VaultNeedsALookBundle() }
    func resolveConflict(_ libraryId: String, itemId: String, takeMirror: Bool) async throws {}
    func resolveDelete(_ libraryId: String, requestId: String, delete: Bool) async throws {}
    var suggestedOrganisation: String? { nil }
    var thisMac: VaultThisMac { VaultThisMac() }
}

/// The Libraries page's state: the libraries, which sheet is open, and what's happening.
@MainActor
final class VaultLibrariesModel: ObservableObject {
    enum Sheet: Identifiable, Equatable {
        case newLibrary
        case rename(String)
        case brief(String)
        case setUp(String)
        case needsALook(String)
        var id: String {
            switch self {
            case .newLibrary: "new"
            case .rename(let id): "rename-" + id
            case .brief(let id): "brief-" + id
            case .setUp(let id): "setup-" + id
            case .needsALook(let id): "needs-a-look-" + id
            }
        }
    }

    /// The app's: the real libraries, or the made-up ones with `--vault-fixture`.
    static let shared = VaultLibrariesModel(source: VaultFixtures.isOn ? VaultLibrariesFixture(role: VaultLibrariesFixture.launchRole) : VaultLibrariesLive())

    /// Connects the app's page to the app's libraries (once the app has its models).
    static func connect(_ review: ReviewModel) {
        (shared.source as? VaultLibrariesLive)?.connect(review, backup: .shared, link: .shared)
    }

    let source: any VaultLibrariesSource
    @Published private(set) var libraries: [VaultLibrarySummary] = []
    /// This Mac's part in the vault (home base, travel Mac, on its own) and what the home base keeps where.
    @Published private(set) var thisMac = VaultThisMac()
    @Published var sheet: Sheet?
    /// A failure in plain words, shown on the page.
    @Published var problem: String?
    /// A route being fetched (clip id), so its button says so.
    @Published var getting: String?
    /// How the fetch is going: "42% of 2.1 GB · 48 Mbps".
    @Published var getProgress: String?
    /// The library waiting for its one-line OK before Set Up for the Vault.
    @Published var confirmSetUp: String?
    /// A library whose What to Look For was just saved: offer to read its clips again (from Gather, which shows the cost).
    @Published var briefSaved: String?
    /// Waiting conflicts and delete requests for the library open in the Needs a look sheet.
    @Published var needsALook = VaultNeedsALookBundle()

    init(source: any VaultLibrariesSource) {
        self.source = source
        libraries = source.libraries
        thisMac = source.thisMac
        source.attach(self)
    }

    func reload() { libraries = source.libraries; thisMac = source.thisMac }

    /// Where everything lives, and what's left to set up.
    var map: VaultStorageMap { VaultStorageMap.make(thisMac, libraries: libraries) }
    func refresh() { source.refresh() }

    func library(_ id: String) -> VaultLibrarySummary? { libraries.first { $0.id == id } }

    /// The libraries by organisation: each org's in name order, orgs in the order first seen, shared ones last.
    var groups: [(title: String, libraries: [VaultLibrarySummary])] {
        var order: [String] = [], byOrg: [String: [VaultLibrarySummary]] = [:]
        for library in libraries {
            let key = library.org?.name ?? ""
            if byOrg[key] == nil { order.append(key) }
            byOrg[key, default: []].append(library)
        }
        order.sort { a, b in a.isEmpty != b.isEmpty ? !a.isEmpty : false }
        return order.map { ($0.isEmpty ? "Every organisation" : $0, byOrg[$0] ?? []) }
    }

    func rename(_ id: String, to name: String) async {
        do { try await source.rename(id, to: name.trimmingCharacters(in: .whitespaces)); reload(); sheet = nil }
        catch { problem = "Couldn't rename it: \(error.localizedDescription)" }
    }

    func setBrief(_ id: String, _ brief: Brief) async {
        do {
            try await source.setBrief(id, brief); reload(); sheet = nil
            if let library = library(id), library.total?.count ?? 0 > 0 { briefSaved = library.name }
        }
        catch { problem = "Couldn't save what to look for: \(error.localizedDescription)" }
    }

    func setUp(_ id: String) async {
        confirmSetUp = nil
        do { try await source.setUp(id); reload(); sheet = nil }
        catch { problem = "Couldn't set it up: \(error.localizedDescription)" }
    }

    func setUp(_ id: String, master: String?) async {
        confirmSetUp = nil
        do { try await source.setUp(id, master: master); reload(); sheet = nil }
        catch { problem = "Couldn't set it up: \(error.localizedDescription)" }
    }

    func loadNeedsALook(_ id: String) async {
        do { needsALook = try await source.needsALook(id) }
        catch { problem = "Couldn't read items needing a look: \(error.localizedDescription)" }
    }

    func resolveConflict(_ id: String, itemId: String, takeMirror: Bool) async {
        do {
            try await source.resolveConflict(id, itemId: itemId, takeMirror: takeMirror)
            needsALook = try await source.needsALook(id)
            reload()
        } catch {
            problem = "Couldn't update it: \(error.localizedDescription)"
        }
    }

    func resolveDelete(_ id: String, requestId: String, delete: Bool) async {
        do {
            try await source.resolveDelete(id, requestId: requestId, delete: delete)
            needsALook = try await source.needsALook(id)
            reload()
        } catch {
            problem = "Couldn't resolve the delete request: \(error.localizedDescription)"
        }
    }

    func create(_ draft: NewLibraryDraft) async {
        do { _ = try await source.create(draft); reload(); sheet = nil }
        catch { problem = "Couldn't make the library: \(error.localizedDescription)" }
    }

    func get(_ route: VaultRoute, clipId: String) async {
        getting = clipId
        defer { getting = nil; getProgress = nil }
        do { try await source.get(route, clipId: clipId) }
        catch { problem = "Couldn't get the clip: \(error.localizedDescription)" }
    }
}

/// Numbers and routes in Simon's words.
enum LibraryWords {
    /// "9.7 TB", "148 GB", "1.9 TB": decimal, one place under 10.
    static func size(_ bytes: Int64) -> String {
        let units: [(Double, String)] = [(1e12, "TB"), (1e9, "GB"), (1e6, "MB"), (1e3, "KB")]
        let value = Double(bytes)
        for (scale, unit) in units where value >= scale {
            let n = value / scale
            return (n < 10 ? String(format: "%.1f", n) : String(format: "%.0f", n)) + " " + unit
        }
        return "\(bytes) bytes"
    }

    static func percent(_ share: Double) -> String { "\(Int((share * 100).rounded(.down)))%" }

    /// "403 hours", "98 hours", "45 minutes".
    static func hours(_ seconds: Double) -> String {
        let hours = seconds / 3600
        if hours >= 1.5 { return "\(Int(hours.rounded()).formatted()) hours" }
        if hours >= 1 { return "1 hour" }
        return "\(max(1, Int((seconds / 60).rounded()))) minutes"
    }

    static func count(_ n: Int) -> String { n.formatted(.number) }

    /// "about 2 min", "about 40 s", "5 s", "at once".
    static func time(_ seconds: Double?) -> String {
        guard let seconds else { return "time not known yet" }
        if seconds < 1 { return "at once" }
        if seconds < 10 { return "\(Int(seconds.rounded())) s" }
        if seconds < 90 { return "about \(Int((seconds / 5).rounded()) * 5) s" }
        if seconds < 3600 { return "about \(Int((seconds / 60).rounded())) min" }
        let hours = seconds / 3600
        return hours < 1.5 ? "about an hour" : "about \(Int(hours.rounded())) hours"
    }

    /// "0:12".
    static func clock(_ seconds: Double) -> String {
        let s = Int(seconds.rounded(.down))
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60)
    }

    /// The name as said in a sentence: "the Studio" for the home base, else the name.
    /// Possessive names ("SimonBot’s Mac Studio") already read naturally without "the".
    static func spoken(_ name: String, kind: VaultRoute.Kind) -> String {
        guard kind == .base else { return name }
        let lower = name.lowercased()
        if lower.hasPrefix("the ") || lower.contains("'s ") || lower.contains("’s ") { return name }
        return "the " + name
    }

    /// "From the Studio", "Just 0:12–0:31 from the Studio", "Open it here".
    static func route(_ route: VaultRoute, name: String, section: ClosedRange<Double>?) -> String {
        let place = spoken(name, kind: route.kind)
        switch route.kind {
        case .local: return "Open it from \(place)"
        case .base, .drive:
            if route.canSendSection, let section { return "Just \(clock(section.lowerBound))–\(clock(section.upperBound)) from \(place)" }
            return "From \(place)"
        }
    }
}
