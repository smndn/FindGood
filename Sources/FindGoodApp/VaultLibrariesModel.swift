import SwiftUI
import FindGoodKit

// The Libraries page's data: each library as the page shows it, where its files are, and the few things the page
// can ask of the vault. Fed by a `VaultLibrariesSource`; today that is `VaultLibrariesFixture` (numbers measured
// 2026-12-16), until identity (LibraryInfo.id/org/formerNames, Library.rename), the locations registry, mirror sync,
// Drive backup and RoutePlanner land.
//
// INTEGRATION: replace `VaultLibrariesModel.shared`'s fixture with a source built on the real vault:
//   libraries    ← every LibraryInfo this Mac knows (+ the base's `GET /v1/libraries` for ones not attached),
//                  counts/sizes from the catalogue, `brief.json`, LocationRegistry + volume/Drive/base reachability,
//                  BackupStatus for the Drive pill.
//   organisations← GoodJunkModel's orgs when signed in (empty = typed).
//   rename       ← Library.rename(to:) (keeps formerNames so CutGood's `<kind>:<old name>` still resolves).
//   setBrief     ← Brief.save to the library's briefURL; the reader then re-reads clips whose brief id changed.
//   create       ← make the library folder, LibraryInfo (VaultID.make("lib"), org), brief.json, locations.json.
//   whereIs      ← the clip's ClipLocations + RoutePlanner's RouteChoice for the chosen shot.
//   get          ← fetch along the route (local open / base section or original / rclone from Drive).
//   refine       ← BriefRefiner.refine with an AIClient built from the app's AI settings.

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

    var master: VaultLocationSummary? { locations.first { $0.location.role == .master } }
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
}

/// The Libraries page's state: the libraries, which sheet is open, and what's happening.
@MainActor
final class VaultLibrariesModel: ObservableObject {
    enum Sheet: Identifiable, Equatable {
        case newLibrary
        case rename(String)
        case brief(String)
        case locations(String)
        var id: String {
            switch self {
            case .newLibrary: "new"
            case .rename(let id): "rename-" + id
            case .brief(let id): "brief-" + id
            case .locations(let id): "locations-" + id
            }
        }
    }

    // INTEGRATION: the real source (see the top of this file).
    static let shared = VaultLibrariesModel(source: VaultLibrariesFixture())

    let source: any VaultLibrariesSource
    @Published private(set) var libraries: [VaultLibrarySummary] = []
    /// The Search window shows the Libraries page instead of a search.
    @Published var isShowing = false
    @Published var sheet: Sheet?
    /// A failure in plain words, shown on the page.
    @Published var problem: String?
    /// A route being fetched (clip id), so its button says so.
    @Published var getting: String?

    init(source: any VaultLibrariesSource) {
        self.source = source
        libraries = source.libraries
    }

    func reload() { libraries = source.libraries }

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
        do { try await source.setBrief(id, brief); reload(); sheet = nil }
        catch { problem = "Couldn't save what to look for: \(error.localizedDescription)" }
    }

    func create(_ draft: NewLibraryDraft) async {
        do { _ = try await source.create(draft); reload(); sheet = nil }
        catch { problem = "Couldn't make the library: \(error.localizedDescription)" }
    }

    func get(_ route: VaultRoute, clipId: String) async {
        getting = clipId
        defer { getting = nil }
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
    static func spoken(_ name: String, kind: VaultRoute.Kind) -> String {
        kind == .base && !name.lowercased().hasPrefix("the ") ? "the " + name : name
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
