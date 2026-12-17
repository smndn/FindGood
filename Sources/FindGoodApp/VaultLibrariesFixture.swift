import Foundation
import FindGoodKit

/// The Libraries page's stand-in for the vault, with the libraries as measured on 2026-12-16, for snapshots and
/// `--vault-fixture`. Nothing here reads a drive, the network or the AI; changes are kept in memory. The app's real
/// source is `VaultLibrariesLive`.
@MainActor
final class VaultLibrariesFixture: VaultLibrariesSource {
    /// Which "where is this clip" the fixture answers with.
    enum Whereabouts { case threeRoutes, none, here }

    /// Which Mac the fixture pretends to be: the home base (the Studio), the travel Mac (the laptop with PNYSSD), or a
    /// Mac on its own. `--vault-fixture-role base|travel|standalone` picks one with `--vault-fixture`.
    enum Role: String { case base, travel, standalone }

    var raidOnline: Bool
    var signedIn: Bool
    var googleDriveReady: Bool
    var whereabouts: Whereabouts
    var role: Role
    var canRefine = true
    private(set) var libraries: [VaultLibrarySummary]
    private var sampleNeedsALook: [String: VaultNeedsALookBundle] = [:]

    init(raidOnline: Bool = true, signedIn: Bool = true, googleDriveReady: Bool = true, whereabouts: Whereabouts = .threeRoutes, empty: Bool = false,
         role: Role = .base) {
        self.raidOnline = raidOnline; self.signedIn = signedIn; self.googleDriveReady = googleDriveReady; self.whereabouts = whereabouts
        self.role = role
        libraries = empty ? [] : Self.libraries(raidOnline: raidOnline, role: role, driveReady: googleDriveReady)
        if !empty, role != .travel, let first = libraries.first {
            sampleNeedsALook[first.id] = Self.defaultNeedsALook()
        }
    }

    /// The role `--vault-fixture-role` asks for (home base when it isn't given).
    static var launchRole: Role {
        let arguments = CommandLine.arguments
        guard let at = arguments.firstIndex(of: "--vault-fixture-role"), at + 1 < arguments.count else { return .base }
        return Role(rawValue: arguments[at + 1]) ?? .base
    }

    var thisMac: VaultThisMac {
        let tb: Int64 = 1_000_000_000_000, gb: Int64 = 1_000_000_000
        switch role {
        case .base:
            return VaultThisMac(role: .homeBase(running: true), tripsGoTo: Self.raid.root, stateFolder: "/Volumes/SimonBotStudioSSD/FindGoodBase",
                                pairedMacs: ["Simon's MacBook Pro"],
                                backup: googleDriveReady ? .ready(done: 4_200 * gb, total: 13 * tb, remote: Self.drive.root) : .notSetUp)
        case .travel:
            return VaultThisMac(role: .travelMac(base: "Studio", reachable: false),
                                backup: googleDriveReady ? .ready(done: 4_200 * gb, total: 13 * tb, remote: Self.drive.root) : .notSetUp)
        case .standalone:
            return VaultThisMac(role: .standalone)
        }
    }

    static func defaultNeedsALook() -> VaultNeedsALookBundle {
        VaultNeedsALookBundle(
            conflicts: [
                .init(id: "nal_1", clipId: "fg1-a380", clipName: "IMG_7513.MOV", field: .review,
                      baseValue: "Keep", mirrorValue: "Reject", fromDevice: "Simon's MacBook Pro",
                      reason: "Kept on the base, rejected on Simon's MacBook Pro.", createdAt: Date().addingTimeInterval(-3600)),
                .init(id: "nal_2", clipId: "fg1-lounge", clipName: "DJI_0042.MP4", field: .rating,
                      baseValue: "4 ★", mirrorValue: "2 ★", fromDevice: "Simon's MacBook Pro",
                      reason: "Rated differently on the base and on Simon's MacBook Pro.", createdAt: Date().addingTimeInterval(-7200)),
            ],
            deletes: [
                .init(id: "del_1", clipId: "fg1-blur", clipName: "IMG_7520.MOV", fromDevice: "Simon's MacBook Pro",
                      reason: "Out of focus", requestedAt: Date().addingTimeInterval(-5400), onMasterLocation: false),
            ]
        )
    }

    static let flightFormula = OrgRef(id: "org_flightformula", name: "Flight Formula")
    static let tech = OrgRef(id: "org_simondeantech", name: "Simon Dean (Tech)")

    static let raid = VaultLocation(id: "loc_localraid", name: "LocalRAID", kind: .volume, role: .master,
                                    root: "/Volumes/LocalRAID/FlightFormula/RawFootage", addOnly: true)
    static let travel = VaultLocation(id: "loc_pnyssd", name: "PNYSSD", kind: .volume, role: .mirror, root: "/Volumes/PNYSSD/FlightFormula-B-roll")
    static let drive = VaultLocation(id: "loc_gdrive", name: "Google Drive", kind: .googleDrive, role: .backup, root: "gdrive:FlightFormula/RawFootage")
    static let studioSSD = VaultLocation(id: "loc_studiossd", name: "SimonBotStudioSSD", kind: .volume, role: .master,
                                         root: "/Volumes/SimonBotStudioSSD/FindGood/Overlay")
    static let musicSSD = VaultLocation(id: "loc_studiossd_music", name: "SimonBotStudioSSD", kind: .volume, role: .master,
                                        root: "/Volumes/SimonBotStudioSSD/FindGood/Music")
    /// Where each library's catalogue (`.findgood`) is on the home base.
    static let catalogueRoot = "/Volumes/SimonBotStudioSSD/FindGood/Libraries"
    static let warehouse = VaultLocation(id: "loc_warehouse", name: "Warehouse", kind: .remote, role: .master, addresses: ["http://warehouse:7788"])
    static let studio = VaultLocation(id: "loc_studio", name: "Studio", kind: .base, role: .master, addresses: ["http://studio.local:7788"])

    static func libraries(raidOnline: Bool, role: Role = .base, driveReady: Bool = true) -> [VaultLibrarySummary] {
        let tb: Int64 = 1_000_000_000_000, gb: Int64 = 1_000_000_000
        let techRaid = VaultLocation(id: "loc_localraid_tech", name: "LocalRAID", kind: .volume, role: .master,
                                     root: "/Volumes/LocalRAID/SimonDeanTech/RawFootage", addOnly: true)
        let travel = role == .travel
        // On the travel Mac the RAID and the Studio's SSD are at home; PNYSSD is plugged in and holds the B-roll's
        // catalogue copy. On the home base PNYSSD is away with the laptop.
        let raidHere = travel ? false : raidOnline
        let studioHere = !travel
        func catalogue(_ folder: String) -> VaultCataloguePlace {
            VaultCataloguePlace(path: catalogueRoot + "/" + folder, drive: "SimonBotStudioSSD", online: studioHere)
        }
        var broll = VaultLibrarySummary(
            id: "lib_flightformulabroll000000", name: "Flight Formula B-roll", org: flightFormula, kind: .ownFootage,
            total: .init(count: 20_043, seconds: 403 * 3600, bytes: 9_700 * gb),
            kept: .init(count: 12_652, seconds: 98 * 3600, bytes: 1_900 * gb),
            recordings360: .init(count: 906, seconds: nil, bytes: 4_300 * gb),
            locations: [
                .init(location: raid, online: raidHere, holds: .everything),
                .init(location: Self.travel, online: travel, holds: .bytes(1_900 * gb)),
                driveReady ? .init(location: drive, online: true, holds: .backup(done: 4_200 * gb, total: 13 * tb))
                    : .init(location: drive, online: false, holds: .notSetUp),
            ],
            brief: .aviation, formerNames: ["B-Roll"], needsALookCount: travel ? 0 : 3)
        broll.catalogue = travel ? VaultCataloguePlace(path: Self.travel.root ?? "", drive: "PNYSSD", online: true) : catalogue("FlightFormula-B-roll")
        if travel { broll.pendingSync = 12; broll.onlyOnMirror = 4 }

        var overlay = VaultLibrarySummary(
            id: "lib_flightformulaoverlay0000", name: "Flight Formula Overlay", org: flightFormula, kind: .foundOnline,
            total: .init(count: 1_132, seconds: nil, bytes: 148 * gb),
            locations: [
                .init(location: studioSSD, online: studioHere, holds: .everything),
                .init(location: drive, online: true, holds: .notSetUp),
            ],
            brief: Brief.aviation.withNamedPeople, formerNames: ["Overlay"])
        overlay.catalogue = VaultCataloguePlace(path: studioSSD.root ?? "", drive: "SimonBotStudioSSD", online: studioHere)

        var music = VaultLibrarySummary(
            id: "lib_flightformulamusic000000", name: "Music", org: flightFormula, kind: .music,
            total: .init(count: 317, seconds: nil, bytes: nil),
            locations: [.init(location: musicSSD, online: studioHere, holds: .everything)],
            brief: nil)
        music.catalogue = VaultCataloguePlace(path: musicSSD.root ?? "", drive: "SimonBotStudioSSD", online: studioHere)

        var tech = VaultLibrarySummary(
            id: "lib_simondeantechbroll000000", name: "Tech B-roll", org: Self.tech, kind: .ownFootage,
            total: .init(count: 0, seconds: 0, bytes: 0),
            locations: [.init(location: techRaid, online: raidHere, holds: .everything)],
            brief: BriefDrafter.draft(words: BriefPresets.tech.words, preset: .tech).brief)
        tech.catalogue = catalogue("SimonDeanTech-B-roll")
        // A Mac on its own still has a library from before the vault.
        if role == .standalone { tech.needsSetUp = true; tech.setUpMasterPath = techRaid.root }

        return [broll, overlay, music, tech,
            VaultLibrarySummary(
                id: "lib_publicdomain000000000000", name: "Public Domain", org: nil, kind: .publicDomain,
                total: nil,
                locations: [.init(location: warehouse, online: true, holds: .readOnly)],
                brief: nil, readOnly: true),
        ]
    }

    var organisations: [OrgRef] { signedIn ? [Self.flightFormula, Self.tech] : [] }

    func rename(_ libraryId: String, to name: String) async throws {
        guard let i = libraries.firstIndex(where: { $0.id == libraryId }) else { return }
        if !libraries[i].formerNames.contains(libraries[i].name) { libraries[i].formerNames.append(libraries[i].name) }
        libraries[i].name = name
    }

    func setBrief(_ libraryId: String, _ brief: Brief) async throws {
        guard let i = libraries.firstIndex(where: { $0.id == libraryId }) else { return }
        libraries[i].brief = brief
    }

    func create(_ draft: NewLibraryDraft) async throws -> String {
        let id = VaultID.make("lib")
        var locations: [VaultLocationSummary] = [
            .init(location: VaultLocation(name: URL(fileURLWithPath: draft.masterPath).pathComponents.dropFirst(2).first ?? "Master",
                                          kind: .volume, role: .master, root: draft.masterPath, addOnly: true),
                  online: true, holds: .everything)]
        if draft.travelDrive {
            locations.append(.init(location: VaultLocation(name: "Travel drive", kind: .volume, role: .mirror, root: draft.travelPath), online: true, holds: .bytes(0)))
        }
        if draft.googleDrive {
            locations.append(.init(location: VaultLocation(name: "Google Drive", kind: .googleDrive, role: .backup, root: draft.drivePath),
                                   online: googleDriveReady, holds: googleDriveReady ? .backup(done: 0, total: 0) : .notSetUp))
        }
        var made = VaultLibrarySummary(
            id: id, name: draft.name.trimmingCharacters(in: .whitespaces), org: OrgRef(id: draft.orgId, name: draft.org.trimmingCharacters(in: .whitespaces)),
            kind: draft.kind, total: .init(count: 0, seconds: 0, bytes: 0), locations: locations,
            brief: draft.kind == .music ? nil : draft.brief.brief)
        made.catalogue = VaultCataloguePlace(path: draft.masterPath, drive: VaultStorageMap.volume(of: draft.masterPath), online: true)
        libraries.append(made)
        return id
    }

    func whereIs(_ record: ClipRecord, section: ClosedRange<Double>?) -> VaultClipWhereabouts? {
        let names = [Self.raid.id: Self.raid.name, Self.travel.id: Self.travel.name, Self.drive.id: Self.drive.name, Self.studio.id: Self.studio.name]
        let mb: Int64 = 1_000_000
        switch whereabouts {
        case .threeRoutes:
            let span = section ?? 12...31
            return VaultClipWhereabouts(
                places: [.init(location: Self.raid, status: .away, online: true),
                         .init(location: Self.drive, status: .away, online: true),
                         .init(location: Self.travel, status: .notHere, online: true)],
                routes: RouteChoice(clipId: record.id, routes: [
                    VaultRoute(kind: .base, locationId: Self.studio.id, address: "http://studio.tailnet:7788", canSendSection: true, bytes: 180 * mb, estimatedSeconds: 5),
                    VaultRoute(kind: .drive, locationId: Self.drive.id, address: "gdrive:FlightFormula/RawFootage", canSendSection: false, bytes: 2_100 * mb, estimatedSeconds: 40),
                    VaultRoute(kind: .base, locationId: Self.studio.id, address: "http://studio.tailnet:7788", canSendSection: false, bytes: 2_100 * mb, estimatedSeconds: 125),
                ]),
                section: span, names: names)
        case .none:
            return VaultClipWhereabouts(
                places: [.init(location: Self.raid, status: .onlyCopy, online: false),
                         .init(location: Self.drive, status: .notBackedUp, online: true)],
                routes: RouteChoice(clipId: record.id, routes: [], unavailable: "It's only on LocalRAID, which is switched off, and isn't on Google Drive yet."),
                section: section, names: names)
        case .here:
            return VaultClipWhereabouts(
                places: [.init(location: Self.travel, status: .here, online: true),
                         .init(location: Self.raid, status: .away, online: raidOnline),
                         .init(location: Self.drive, status: .away, online: true)],
                routes: RouteChoice(clipId: record.id, routes: [
                    VaultRoute(kind: .local, locationId: Self.travel.id, address: "/Volumes/PNYSSD/FlightFormula-B-roll/MAY-26/BOM-KUL-ADL/X4/VID_0001.mp4",
                               canSendSection: false, bytes: 2_100 * mb, estimatedSeconds: 0),
                ]),
                section: section, names: names)
        }
    }

    func get(_ route: VaultRoute, clipId: String) async throws {}

    func needsALook(_ libraryId: String) async throws -> VaultNeedsALookBundle {
        sampleNeedsALook[libraryId] ?? VaultNeedsALookBundle()
    }

    func resolveConflict(_ libraryId: String, itemId: String, takeMirror: Bool) async throws {
        sampleNeedsALook[libraryId]?.conflicts.removeAll { $0.id == itemId }
        updateNeedsALookCount(libraryId)
    }

    func resolveDelete(_ libraryId: String, requestId: String, delete: Bool) async throws {
        sampleNeedsALook[libraryId]?.deletes.removeAll { $0.id == requestId }
        updateNeedsALookCount(libraryId)
    }

    private func updateNeedsALookCount(_ libraryId: String) {
        guard let i = libraries.firstIndex(where: { $0.id == libraryId }) else { return }
        let b = sampleNeedsALook[libraryId] ?? VaultNeedsALookBundle()
        libraries[i].needsALookCount = b.conflicts.count + b.deletes.count
    }

    func refine(_ draft: BriefDraft, words: String, library: String) async throws -> BriefDraft { draft }
}
