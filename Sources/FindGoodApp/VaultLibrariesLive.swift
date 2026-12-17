import SwiftUI
import AppKit
import Combine
import FindGoodKit

/// A library folder the Libraries page shows.
struct VaultLibraryFolder: Sendable {
    var root: URL
    /// The kind it was chosen as (used when the folder can't be read: its drive is off).
    var kind: LibraryInfo.Kind
    /// Its records, when the app has them loaded; nil = read here, in the background.
    var records: [ClipRecord]?
    /// Chosen in FindGood (B-roll, Overlay, Music) rather than added on the Libraries page.
    var chosen: Bool
    /// Where its clips' source paths start (the B-roll archive), for Set Up for the Vault.
    var master: URL?
}

/// What the Libraries page reads from the rest of the app. The app's comes from `ReviewModel`; tests give their own.
@MainActor struct VaultLibrariesInputs {
    var folders: () -> [VaultLibraryFolder] = { [] }
    /// The Public Domain tab's address and whether it answers; nil when it isn't set up.
    var publicDomain: () -> (url: String, online: Bool)? = { nil }
    var backup: () -> BackupStatus? = { nil }
    var base: () -> PairedBase? = { nil }
    var baseReachable: () -> Bool = { false }
    var client: () -> VaultClient? = { nil }
    /// Whether rclone and a Drive folder are there (asked off the main thread).
    var driveReady: @Sendable () async -> Bool = { false }
    /// A library's files changed on disk (its records should be read again).
    var changed: (URL) -> Void = { _ in }
    var defaults: UserDefaults = .standard
    /// Where clips fetched from the base or Drive go.
    var fetched: URL = FileManager.default.urls(for: .moviesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("FindGood Fetched", isDirectory: true)
    /// Reads `RouteSpeeds` (the app's: `RouteSpeeds.shared`).
    var speeds: RouteSpeeds? = nil
    /// Shows a fetched file (the app's: in Finder; tests note it).
    var reveal: (URL) -> Void = { NSWorkspace.shared.activateFileViewerSelecting([$0]) }
    /// The home base's settings on this Mac (whether it is the base, where trips go, its state folder, its Drive folder).
    var homeBase: () -> HomeBaseSettings = { HomeBaseSettings() }
    /// Whether the home base is answering, when this Mac is it.
    var baseRunning: @Sendable () async -> Bool = { false }
    /// On the home base: the other Macs with FindGood paired with it.
    var pairedMacs: () -> [String] = { [] }
}

/// The Libraries page's source, for real: the B-roll, Overlay and Music folders chosen in FindGood and any added on the
/// page, read from their `.findgood` folders (`library.json`, `brief.json`, `locations.json`) and the records the app
/// already has. Reading never writes; a library is only written by an explicit action (New Library, Rename, What to
/// Look For, Set Up for the Vault).
@MainActor final class VaultLibrariesLive: VaultLibrariesSource {
    static let foldersKey = "vault.libraryFolders"
    static let orgKey = "vault.lastOrganisation"
    static let publicDomainId = "publicdomain"

    private(set) var libraries: [VaultLibrarySummary] = []
    private(set) var thisMac = VaultThisMac()
    /// Good Junk's sign-in doesn't list organisations yet, so the organisation is typed (`suggestedOrganisation`).
    var organisations: [OrgRef] { [] }
    private(set) var googleDriveReady = false
    var canRefine: Bool { false }
    var suggestedOrganisation: String? {
        inputs.defaults.string(forKey: Self.orgKey) ?? libraries.compactMap(\.org?.name).first
    }

    var inputs: VaultLibrariesInputs
    private weak var model: VaultLibrariesModel?
    /// What each shown library is, for the actions and for Where It Is.
    struct Place: Sendable {
        var id: String
        var root: URL
        var kind: LibraryInfo.Kind
        var master: URL?
        var registry: LocationRegistry
        var attached: [AttachedLocation]
    }
    private var places: [Place] = []
    /// Whether the home base answered at the last reading (Where It Is asks while drawing, so it isn't asked then).
    private var baseUp = false
    private var speeds = RouteSpeeds.Table()
    private var asked: [String: (record: ClipRecord, section: ClosedRange<Double>?)] = [:]
    /// Counts for libraries added on the page (their records aren't loaded by the app), by folder.
    private var tallies: [String: [ClipRecord]] = [:]
    private var refreshing: Task<Void, Never>?
    private var watching: Set<AnyCancellable> = []

    init(inputs: VaultLibrariesInputs? = nil) { self.inputs = inputs ?? VaultLibrariesInputs() }

    func attach(_ model: VaultLibrariesModel) {
        self.model = model
        refresh()
    }

    /// Libraries added on the page, remembered in the app's settings.
    var addedFolders: [String] {
        get { inputs.defaults.stringArray(forKey: Self.foldersKey) ?? [] }
        set { inputs.defaults.set(newValue, forKey: Self.foldersKey) }
    }

    // MARK: Reading

    func refresh() {
        var folders = inputs.folders()
        let chosen = Set(folders.map(\.root.standardizedFileURL.path))
        for path in addedFolders where !chosen.contains(URL(fileURLWithPath: path).standardizedFileURL.path) {
            let url = URL(fileURLWithPath: path, isDirectory: true)
            folders.append(VaultLibraryFolder(root: url, kind: .broll, records: tallies[url.standardizedFileURL.path], chosen: false))
        }
        let publicDomain = inputs.publicDomain()
        let backup = inputs.backup()
        let baseUp = inputs.baseReachable()
        let driveReady = inputs.driveReady
        let speedsFile = inputs.speeds
        let settings = inputs.homeBase()
        let paired = inputs.base()
        let pairedMacs = settings.isOn ? inputs.pairedMacs() : []
        let baseRunning = inputs.baseRunning
        refreshing?.cancel()
        refreshing = Task {
            let ready = await driveReady()
            let running = settings.isOn ? await baseRunning() : false
            let built = await Task.detached(priority: .utility) {
                Self.build(folders, backup: backup, baseUp: baseUp, driveReady: ready)
            }.value
            let table = await Task.detached(priority: .utility) { speedsFile?.table ?? RouteSpeeds.Table() }.value
            guard !Task.isCancelled else { return }
            googleDriveReady = ready
            self.baseUp = baseUp
            speeds = table
            places = built.map(\.place)
            for item in built where item.read != nil { tallies[item.place.root.standardizedFileURL.path] = item.read }
            var shown = built.map(\.summary)
            if let publicDomain { shown.append(Self.publicDomain(publicDomain.url, online: publicDomain.online)) }
            libraries = shown
            thisMac = Self.thisMac(settings: settings, running: running, paired: paired, reachable: baseUp, pairedMacs: pairedMacs,
                                   driveReady: ready, backup: backup)
            model?.reload()
        }
    }

    /// This Mac's part: the home base when its switch is on, a travel Mac when paired with one, else on its own.
    nonisolated static func thisMac(settings: HomeBaseSettings, running: Bool, paired: PairedBase?, reachable: Bool, pairedMacs: [String],
                                    driveReady: Bool, backup: BackupStatus?) -> VaultThisMac {
        let role: VaultMacRole = if settings.isOn { .homeBase(running: running) }
            else if let paired { .travelMac(base: paired.name, reachable: reachable) }
            else { .standalone }
        let remote = settings.driveRemote?.isEmpty == false ? settings.driveRemote : nil
        // The backup runs on the base; a travel Mac knows it from the base's status (Settings › Backup reads it).
        let backupState: VaultThisMac.Backup = if let backup, backup.bytesTotal > 0 || driveReady {
            .ready(done: backup.bytesBackedUp, total: backup.bytesTotal, remote: remote)
        } else if driveReady, settings.isOn { .ready(done: 0, total: 0, remote: remote) }
        else { .notSetUp }
        return VaultThisMac(role: role, tripsGoTo: settings.isOn ? settings.masterRoot : nil, stateFolder: settings.isOn ? settings.stateFolder : nil,
                            pairedMacs: pairedMacs, backup: backupState)
    }

    /// Entries in a library's travel-drive journals (`.findgood/journal/<device>.jsonl`) the home base hasn't taken yet.
    /// Only reads: a library that was never a mirror has no journal folder and counts 0.
    nonisolated static func pendingSync(_ library: Library) -> Int {
        let folder = library.workspace.appendingPathComponent("journal", isDirectory: true)
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path) else { return 0 }
        return names.filter { $0.hasSuffix(".jsonl") }.reduce(0) { sum, name in
            let device = String(name.dropLast(".jsonl".count))
            return sum + ((try? MirrorJournal(directory: folder, deviceId: device).unacknowledged().entries.count) ?? 0)
        }
    }

    /// Clips with a copy on a travel drive and no original on the master archive or a backup: only there.
    /// An unverified copy linked by `vault-init` still counts as on the master for display (eviction separately
    /// requires a full SHA-256 check); a copy whose hash disagrees with the record does not.
    nonisolated static func onlyOnMirror(_ records: [ClipRecord], registry: LocationRegistry) -> Int {
        let mirrors = Set(registry.locations.filter { $0.role == .mirror }.map(\.id))
        guard !mirrors.isEmpty else { return 0 }
        let safe = Set(registry.locations.filter { $0.role == .master || $0.role == .backup }.map(\.id))
        return records.filter { record in
            let locations = record.locations ?? []
            guard locations.contains(where: { mirrors.contains($0.at) }) else { return false }
            return !locations.contains { safe.contains($0.at) && $0.role == .original && !record.isKnownMismatch($0) }
        }.count
    }

    /// Waits for the reading under way (tests).
    func settle() async { await refreshing?.value }

    struct Built: Sendable {
        var summary: VaultLibrarySummary
        var place: Place
        /// Records read here (for a library the app hasn't loaded).
        var read: [ClipRecord]?
    }

    nonisolated static func build(_ folders: [VaultLibraryFolder], backup: BackupStatus?, baseUp: Bool, driveReady: Bool) -> [Built] {
        var out: [Built] = []
        var seen = Set<String>()
        for folder in folders {
            let root = folder.root.standardizedFileURL
            guard seen.insert(root.path).inserted else { continue }
            let library = Library(root: root)
            let exists = FileManager.default.fileExists(atPath: root.path)
            let info = exists ? library.info() : nil
            // A folder added on the page that isn't a library any more is left out; a chosen one whose drive is off stays.
            if info == nil, exists || !folder.chosen { continue }
            let kind = info?.kind ?? folder.kind
            let registry = (try? library.locations()) ?? LocationRegistry()
            let attached = registry.attached()
            var read: [ClipRecord]?
            let records: [ClipRecord]
            if let given = folder.records { records = given } else if exists {
                records = library.loadRecords(refreshingSnapshot: false)
                read = records
            } else { records = [] }
            let id = info?.id ?? "path:" + root.path

            var total: VaultLibrarySummary.Tally?, kept: VaultLibrarySummary.Tally?, r360: VaultLibrarySummary.Tally?
            switch kind {
            case .broll:
                total = tally(records)
                let onDrive = Results.base(.onDrive, records)
                if !onDrive.isEmpty, onDrive.count != records.count { kept = tally(onDrive) }
                let spherical = records.filter(\.is360)
                if !spherical.isEmpty { r360 = tally(spherical) }
            case .overlay: total = tally(Results.base(.onDrive, records))
            case .music: total = .init(count: records.count, seconds: nil, bytes: nil)
            }

            var locations: [VaultLocationSummary] = []
            if registry.locations.isEmpty {
                let here = VaultLocation(id: "here:" + root.path, name: VolumeLookup.volumeName(root.path) ?? root.lastPathComponent,
                                         kind: .volume, role: .master, root: root.path)
                locations = [VaultLocationSummary(location: here, online: exists, holds: .everything)]
            } else {
                let attachedIds = Set(attached.map(\.location.id))
                for location in registry.locations {
                    switch location.kind {
                    case .volume:
                        let holds: VaultLocationSummary.Holds = location.role == .master ? .everything
                            : .bytes(records.filter { $0.location(at: location.id) != nil }.reduce(0) { $0 + max(0, $1.source.byteSize) })
                        locations.append(.init(location: location, online: attachedIds.contains(location.id), holds: holds))
                    case .googleDrive:
                        // The backup's own status first: on a travel Mac it comes from the base, where rclone is.
                        if let backup, backup.locationId == location.id {
                            locations.append(.init(location: location, online: true, holds: .backup(done: backup.bytesBackedUp, total: backup.bytesTotal)))
                        } else if !driveReady { locations.append(.init(location: location, online: false, holds: .notSetUp)) }
                        else {
                            locations.append(.init(location: location, online: true, holds: .backup(done: 0, total: 0)))
                        }
                    case .base: locations.append(.init(location: location, online: baseUp, holds: location.role == .master ? .everything : .readOnly))
                    case .remote: locations.append(.init(location: location, online: true, holds: .readOnly))
                    }
                }
            }

            var summary = VaultLibrarySummary(
                id: id, name: info?.name ?? root.lastPathComponent, org: info?.org, kind: Self.kind(kind),
                total: total, kept: kept, recordings360: r360, locations: locations,
                brief: kind == .music || !exists ? nil : library.savedBrief(), formerNames: info?.formerNames ?? [])
            summary.needsSetUp = info != nil && (info?.id == nil || registry.locations.isEmpty)
            summary.setUpMasterPath = kind == .broll ? folder.master?.standardizedFileURL.path : nil
            summary.needsALookCount = exists ? VaultNeedsALook.count(in: library) : 0
            summary.catalogue = VaultCataloguePlace(path: root.path, drive: VaultStorageMap.volume(of: root.path), online: exists)
            summary.pendingSync = exists ? pendingSync(library) : 0
            summary.onlyOnMirror = onlyOnMirror(records, registry: registry)
            out.append(Built(summary: summary, place: Place(id: id, root: root, kind: kind, master: folder.master, registry: registry, attached: attached),
                             read: read))
        }
        return out
    }

    nonisolated static func tally(_ records: [ClipRecord]) -> VaultLibrarySummary.Tally {
        let seconds = records.reduce(0.0) { $0 + max(0, $1.media?.durationSeconds ?? 0) }
        let bytes = records.reduce(Int64(0)) { $0 + max(0, $1.source.byteSize) }
        return .init(count: records.count, seconds: seconds > 0 ? seconds : nil, bytes: bytes > 0 ? bytes : nil)
    }

    nonisolated static func kind(_ kind: LibraryInfo.Kind) -> VaultLibrarySummary.Kind {
        switch kind {
        case .broll: .ownFootage
        case .overlay: .foundOnline
        case .music: .music
        }
    }

    static func publicDomain(_ url: String, online: Bool) -> VaultLibrarySummary {
        let host = URL(string: url)?.host ?? "warehouse"
        let name = host.split(separator: ".").first.map { $0.prefix(1).uppercased() + $0.dropFirst() } ?? "Warehouse"
        let location = VaultLocation(id: "loc_publicdomain", name: name, kind: .remote, role: .master, addresses: [url])
        return VaultLibrarySummary(id: publicDomainId, name: "Public Domain", org: nil, kind: .publicDomain, total: nil,
                                   locations: [.init(location: location, online: online, holds: .readOnly)], brief: nil, readOnly: true)
    }

    private func place(_ id: String) throws -> Place {
        guard let place = places.first(where: { $0.id == id }) else {
            throw FindGoodError.invalid("FindGood can't find that library any more. Is its drive connected?")
        }
        return place
    }

    // MARK: Changing a library (only ever when asked)

    func rename(_ libraryId: String, to name: String) async throws {
        let place = try place(libraryId)
        try await Task.detached { _ = try Library(root: place.root).rename(to: name) }.value
        inputs.changed(place.root)
        refresh()
    }

    func setBrief(_ libraryId: String, _ brief: Brief) async throws {
        let place = try place(libraryId)
        try await Task.detached {
            let library = Library(root: place.root)
            try library.prepare()
            try brief.save(library.briefURL)
        }.value
        inputs.changed(place.root)
        refresh()
    }

    func create(_ draft: NewLibraryDraft) async throws -> String {
        let name = draft.name.trimmingCharacters(in: .whitespaces)
        let org = OrgRef(id: draft.orgId, name: draft.org.trimmingCharacters(in: .whitespaces))
        let root = URL(fileURLWithPath: draft.masterPath, isDirectory: true).standardizedFileURL
        let kind: LibraryInfo.Kind = switch draft.kind {
        case .foundOnline: .overlay
        case .music: .music
        default: .broll
        }
        let id = try await Task.detached { () -> String in
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            let library = Library(root: root)
            var info = try library.label(kind, name: name)
            info = try library.setOrg(org)
            if kind != .music { try draft.brief.brief.save(library.briefURL) }
            var registry = try library.locations()
            if registry.master == nil {
                registry.upsert(VaultLocation(name: VolumeLookup.volumeName(root.path) ?? root.lastPathComponent, kind: .volume, role: .master,
                                              root: root.path, volumeUUID: VolumeLookup.system.uuidOfVolume(root.path), addOnly: kind == .broll))
            }
            if draft.travelDrive, !draft.travelPath.isEmpty {
                let path = URL(fileURLWithPath: draft.travelPath, isDirectory: true).standardizedFileURL.path
                if !registry.locations.contains(where: { $0.root == path }) {
                    registry.upsert(VaultLocation(name: VolumeLookup.volumeName(path) ?? "Travel drive", kind: .volume, role: .mirror,
                                                  root: path, volumeUUID: VolumeLookup.system.uuidOfVolume(path)))
                }
            }
            if draft.googleDrive, !draft.drivePath.isEmpty, !registry.locations.contains(where: { $0.kind == .googleDrive }) {
                registry.upsert(VaultLocation(name: "Google Drive", kind: .googleDrive, role: .backup, root: draft.drivePath))
            }
            try library.saveLocations(registry)
            return info.id ?? ""
        }.value
        if !addedFolders.contains(root.path) { addedFolders.append(root.path) }
        inputs.defaults.set(org.name, forKey: Self.orgKey)
        refresh()
        return id
    }

    /// Gives a library from before the vault its permanent id and its list of drives (`VaultInit`).
    /// Never promotes a B-roll library folder into an add-only master: a B-roll master must be the confirmed
    /// raw-footage archive folder (never equal to or inside the library folder, and never holding `.findgood`).
    func setUp(_ libraryId: String) async throws {
        let place = try place(libraryId)
        try await setUp(libraryId, master: place.kind == .broll ? place.master?.path : nil)
    }

    func setUp(_ libraryId: String, master: String?) async throws {
        let place = try place(libraryId)
        let trimmed = master?.trimmingCharacters(in: .whitespacesAndNewlines)
        let chosenMaster: String? = (place.kind == .broll && trimmed?.isEmpty == false) ? trimmed : nil
        try await Task.detached {
            let library = Library(root: place.root)
            let plan = try VaultInit.plan(library, options: VaultInit.Options(master: chosenMaster))
            _ = try VaultInit.apply(plan, to: library)
            // Only Overlay and Music hold their own originals and may become their own master.
            // A B-roll library without a confirmed archive stays a mirror (never an add-only master).
            if place.kind != .broll, chosenMaster == nil {
                var registry = try library.locations()
                if registry.master == nil, let at = registry.locations.firstIndex(where: { $0.kind == .volume && $0.root == place.root.path }) {
                    registry.locations[at].role = .master
                    registry.locations[at].addOnly = false
                    try library.saveLocations(registry)
                }
            }
        }.value
        inputs.changed(place.root)
        refresh()
    }

    // MARK: Needs a look

    func needsALook(_ libraryId: String) async throws -> VaultNeedsALookBundle {
        let place = try place(libraryId)
        return try await Task.detached {
            let library = Library(root: place.root)
            let rawConflicts = try VaultNeedsALook.loadConflicts(in: library)
            let rawDeletes = try VaultNeedsALook.loadDeleteRequests(in: library)
            let isMaster = VaultNeedsALook.isMasterLocation(library)

            func clipName(_ id: String) -> String {
                if let record = try? library.record(id) {
                    return (record.source.relativePath as NSString).lastPathComponent
                }
                return id
            }
            func plainValue(_ value: String?, field: NeedsALookItem.Field) -> String {
                guard let value, !value.isEmpty else { return "Unset" }
                switch field {
                case .review:
                    switch value.lowercased() {
                    case "keep": return "Keep"
                    case "reject": return "Reject"
                    default: return value
                    }
                case .rating:
                    return "\(value) ★"
                }
            }

            let conflicts = rawConflicts.map { item in
                VaultNeedsALookConflict(
                    id: item.id,
                    clipId: item.clipId,
                    clipName: clipName(item.clipId),
                    field: item.field,
                    baseValue: plainValue(item.masterValue, field: item.field),
                    mirrorValue: plainValue(item.mirrorValue, field: item.field),
                    fromDevice: item.fromDevice,
                    reason: item.reason,
                    createdAt: item.createdAt
                )
            }
            let deletes = rawDeletes.map { req in
                VaultNeedsALookDelete(
                    id: req.id,
                    clipId: req.clipId,
                    clipName: clipName(req.clipId),
                    fromDevice: req.fromDevice,
                    reason: req.reason,
                    requestedAt: req.requestedAt,
                    onMasterLocation: isMaster
                )
            }
            return VaultNeedsALookBundle(conflicts: conflicts, deletes: deletes)
        }.value
    }

    func resolveConflict(_ libraryId: String, itemId: String, takeMirror: Bool) async throws {
        let place = try place(libraryId)
        try await Task.detached {
            try VaultNeedsALook.resolveConflict(id: itemId, takeMirror: takeMirror, in: Library(root: place.root))
        }.value
        inputs.changed(place.root)
        refresh()
    }

    func resolveDelete(_ libraryId: String, requestId: String, delete: Bool) async throws {
        let place = try place(libraryId)
        try await Task.detached {
            try VaultNeedsALook.resolveDelete(id: requestId, delete: delete, in: Library(root: place.root))
        }.value
        inputs.changed(place.root)
        refresh()
    }

    // MARK: Where a clip is

    func whereIs(_ record: ClipRecord, section: ClosedRange<Double>?) -> VaultClipWhereabouts? {
        guard let copies = record.locations, !copies.isEmpty else { return nil }
        let ids = Set(copies.map(\.at))
        guard let place = places.first(where: { !Set($0.registry.locations.map(\.id)).isDisjoint(with: ids) }) else { return nil }
        var locations = place.registry.locations
        var names = Dictionary(locations.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        if let base = inputs.base(), !locations.contains(where: { $0.kind == .base }) {
            let home = VaultLocation(id: "loc_homebase", name: base.name, kind: .base, role: .master, addresses: [base.url.absoluteString])
            locations.append(home)
            names[home.id] = home.name
        }
        let routes = RoutePlanner.routes(for: record, section: section, locations: locations, attached: place.attached,
                                         baseReachable: baseUp, driveAvailable: googleDriveReady, speeds: speeds)
        let attachedIds = Set(place.attached.map(\.location.id))
        let verified = record.verifiedCopies
        var spots: [VaultClipWhereabouts.Place] = []
        for location in place.registry.locations {
            let copy = record.location(at: location.id)
            let has = copy.map { !record.isKnownMismatch($0) } ?? false
            switch location.kind {
            case .volume:
                if has {
                    let here = attachedIds.contains(location.id)
                    let only = verified.count == 1 && verified[0].at == location.id
                    spots.append(.init(location: location, status: here ? .here : (only ? .onlyCopy : .away), online: here))
                } else if location.role == .mirror {
                    spots.append(.init(location: location, status: .notHere, online: attachedIds.contains(location.id)))
                }
            case .googleDrive:
                spots.append(.init(location: location, status: has ? .away : .notBackedUp, online: googleDriveReady))
            case .base, .remote: break
            }
        }
        // Here first, then the other copies, then what's missing.
        let rank: [VaultClipWhereabouts.Place.Status: Int] = [.here: 0, .onlyCopy: 1, .away: 2, .notBackedUp: 3, .notHere: 4]
        spots.sort { (rank[$0.status] ?? 9) < (rank[$1.status] ?? 9) }
        asked[record.id] = (record, section)
        return VaultClipWhereabouts(places: spots, routes: routes, section: section, names: names)
    }

    func get(_ route: VaultRoute, clipId: String) async throws {
        let record = asked[clipId]?.record
        let section = route.canSendSection ? asked[clipId]?.section : nil
        switch route.kind {
        case .local:
            let file = URL(fileURLWithPath: route.address)
            guard FileManager.default.fileExists(atPath: file.path) else {
                throw FindGoodError.invalid("The file isn't there any more. Is the drive still connected?")
            }
            NSWorkspace.shared.open(file)
        case .base:
            guard let client = inputs.client() else {
                throw FindGoodError.invalid("This Mac isn't connected to the home base. Connect it in Settings › Home base.")
            }
            let name = record.map { ($0.source.relativePath as NSString).lastPathComponent } ?? clipId
            let download: VaultDownload
            if let section {
                progress("Cutting out \(LibraryWords.clock(section.lowerBound))–\(LibraryWords.clock(section.upperBound)) on \(LibraryWords.spoken(inputs.base()?.name ?? "home base", kind: .base))…")
                var job = try await client.export(clipId, VaultExportRequest(start: section.lowerBound, end: section.upperBound, handles: 0, codec: .passthrough))
                while job.state == .queued || job.state == .running {
                    try await Task.sleep(for: .seconds(1))
                    job = try await client.job(job.id)
                }
                guard job.state == .done, let result = job.result else {
                    throw FindGoodError.invalid(job.problem ?? "The home base couldn't cut it out.")
                }
                let file = try uniqueFile(result.fileName)
                let report = self.report
                download = try await client.downloadJobResult(job.id, to: file, expectedSHA256: result.sha256) { report($0.bytesDone, $0.bytesTotal, $0.bytesPerSecond) }
            } else {
                let file = try uniqueFile(name)
                let report = self.report
                download = try await client.download(clip: clipId, rendition: .original, to: file, resume: false,
                                                     expectedSHA256: record?.sha256) { report($0.bytesDone, $0.bytesTotal, $0.bytesPerSecond) }
            }
            inputs.speeds?.record(.base, locationId: route.locationId, bytes: download.transferred, seconds: download.seconds)
            done(download.file)
        case .drive:
            let name = (route.address as NSString).lastPathComponent
            let file = try uniqueFile(name)
            progress("Downloading from Google Drive…")
            let started = Date()
            let report = self.report
            let result = try await Task.detached { () -> RcloneRunResult in
                let runner = try RcloneRunner.detect()
                // copyto: one file, copied; nothing is ever deleted or moved.
                return try await runner.run(arguments: ["copyto", route.address, file.path, "--use-json-log", "--stats", "1s"]) { p in
                    report(p.bytesTransferred, p.totalBytes > 0 ? p.totalBytes : nil, p.bytesPerSecond)
                }
            }.value
            guard result.exitStatus == 0 else {
                throw FindGoodError.invalid("Google Drive didn't send it: " + RcloneRunner.summarizeError(stderr: result.stderr))
            }
            let bytes = ((try? FileManager.default.attributesOfItem(atPath: file.path)[.size]) as? NSNumber)?.int64Value ?? 0
            inputs.speeds?.record(.drive, locationId: route.locationId, bytes: bytes, seconds: Date().timeIntervalSince(started))
            done(file)
        }
    }

    /// In "FindGood Fetched", never over a file already there: "IMG_7513 2.MOV".
    private func uniqueFile(_ name: String) throws -> URL {
        let folder = inputs.fetched
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let clean = (name as NSString).lastPathComponent.isEmpty ? "clip" : (name as NSString).lastPathComponent
        var file = folder.appendingPathComponent(clean)
        let stem = (clean as NSString).deletingPathExtension, ext = (clean as NSString).pathExtension
        var n = 2
        while FileManager.default.fileExists(atPath: file.path) {
            file = folder.appendingPathComponent(ext.isEmpty ? "\(stem) \(n)" : "\(stem) \(n).\(ext)")
            n += 1
        }
        return file
    }

    /// Done, total (when known) and bytes a second, as words on the page.
    private var report: @Sendable (Int64, Int64?, Double) -> Void {
        { [weak self] done, total, bytesPerSecond in
            let words: String
            if let total, total > 0 {
                words = "\(Int(Double(done) / Double(total) * 100))% of \(LibraryWords.size(total))"
            } else {
                words = LibraryWords.size(done)
            }
            let speed = bytesPerSecond > 0 ? " · \(VaultWords.speed(bytesPerSecond * 8))" : ""
            Task { @MainActor in self?.progress(words + speed) }
        }
    }

    private func progress(_ words: String) { model?.getProgress = words }

    private func done(_ file: URL) {
        model?.getProgress = nil
        inputs.reveal(file)
    }

    func refine(_ draft: BriefDraft, words: String, library: String) async throws -> BriefDraft { draft }

    // MARK: The app's

    /// Connects the page to the app: the chosen libraries and their records, the Public Domain tab, the backup and the
    /// home base. Reads again when any of those change.
    func connect(_ review: ReviewModel, backup: VaultBackupModel, link: VaultLink) {
        inputs.folders = { [weak review] in
            guard let review else { return [] }
            var folders: [VaultLibraryFolder] = []
            if let url = review.libraryURL {
                folders.append(VaultLibraryFolder(root: url, kind: .broll, records: review.loading == nil ? review.records : nil, chosen: true, master: review.sourceURL))
            }
            if let url = review.overlayURL { folders.append(VaultLibraryFolder(root: url, kind: .overlay, records: review.overlayRecords, chosen: true)) }
            if let url = review.music.chosenURL ?? review.music.library?.root {
                folders.append(VaultLibraryFolder(root: url, kind: .music, records: review.music.tracks, chosen: true))
            }
            return folders
        }
        inputs.publicDomain = { [weak review] in
            guard let shelf = review?.publicDomain else { return nil }
            let url = FindGoodSettings().publicDomainURL
            switch shelf.status {
            case .off: return nil
            case .up: return (url, true)
            case .checking, .unreachable: return (url, false)
            }
        }
        inputs.backup = { [weak backup] in backup?.progress?.status }
        inputs.base = { [weak link] in link?.base }
        inputs.baseReachable = { [weak link] in link?.reachable == true || HomeBaseSettings.load().isOn }
        inputs.client = { [weak link] in link?.client() }
        inputs.driveReady = {
            guard VaultRclone.found else { return false }
            return HomeBaseSettings.load().driveRemote?.isEmpty == false
        }
        inputs.homeBase = { HomeBaseSettings.load() }
        inputs.baseRunning = { await HomeBase.shared.status().running }
        inputs.pairedMacs = { HomeBase.shared.tokens.list().filter { $0.effectiveKind == .device }.map(\.name) }
        inputs.changed = { [weak review] root in
            guard let review else { return }
            if review.libraryURL?.standardizedFileURL == root { review.reload() }
            if review.overlayURL?.standardizedFileURL == root { review.reloadOverlay() }
        }
        inputs.speeds = .shared
        watching = []
        let triggers: [AnyPublisher<Void, Never>] = [
            review.$records.map { _ in () }.eraseToAnyPublisher(),
            review.$overlayRecords.map { _ in () }.eraseToAnyPublisher(),
            review.$libraryURL.map { _ in () }.eraseToAnyPublisher(),
            review.$overlayURL.map { _ in () }.eraseToAnyPublisher(),
            review.music.$tracks.map { _ in () }.eraseToAnyPublisher(),
            review.publicDomain.$status.map { _ in () }.eraseToAnyPublisher(),
            backup.$progress.map { $0?.status.locationId }.removeDuplicates().map { _ in () }.eraseToAnyPublisher(),
            link.$base.map { _ in () }.eraseToAnyPublisher(),
            link.$reachable.removeDuplicates().map { _ in () }.eraseToAnyPublisher(),
        ]
        Publishers.MergeMany(triggers)
            .debounce(for: .seconds(1), scheduler: RunLoop.main)
            .sink { [weak self] in self?.refresh() }
            .store(in: &watching)
        Task { await link.check() }
    }
}

/// Whether rclone is on this Mac, looked for once (finding it can ask the login shell, which takes a moment).
enum VaultRclone {
    static let found: Bool = RcloneRunner.locate() != nil
}
