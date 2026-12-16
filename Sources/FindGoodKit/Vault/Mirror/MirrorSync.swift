import Foundation

/// Records returned by the base's change feed (`GET /v1/changes?since=<rev>` or `DirectTransport`).
public struct ChangeFeed: Codable, Equatable, Sendable {
    public var changes: [VaultClipRecord]
    public var latestRev: Int
    /// The library's places as the base has them (`locations.json`): the mirror keeps its copy current, so it knows the
    /// master, the base's addresses and the Drive mirror.
    public var locations: [VaultLocation]?

    public init(changes: [VaultClipRecord], latestRev: Int, locations: [VaultLocation]? = nil) {
        self.changes = changes
        self.latestRev = latestRev
        self.locations = locations
    }
}

/// Request body for `POST /v1/journal` on the home base HTTP service.
public struct JournalPostRequest: Codable, Equatable, Sendable {
    public var deviceId: String
    public var libraryId: String
    public var entries: [JournalEntry]
    /// The journal's own id (`MirrorJournal.identity`).
    public var journalId: String?
    public var continuesDevice: Bool?

    public init(deviceId: String, libraryId: String, entries: [JournalEntry], journalId: String? = nil, continuesDevice: Bool? = nil) {
        self.deviceId = deviceId
        self.libraryId = libraryId
        self.entries = entries
        self.journalId = journalId
        self.continuesDevice = continuesDevice
    }
}

/// How a mirror exchanges journal entries and catalogue changes with its home base.
public protocol MirrorTransport: Sendable {
    func sendJournal(_ entries: [JournalEntry], from deviceId: String) async throws -> ApplyResult
    /// The same, saying which location the mirror is (so a rename there changes only its own path).
    func sendJournal(_ entries: [JournalEntry], from deviceId: String, locationId: String?) async throws -> ApplyResult
    /// The same, saying which journal they're from (`MirrorJournal.identity`): the base counts seqs per journal.
    func sendJournal(_ entries: [JournalEntry], from deviceId: String, journal: JournalIdentity?, locationId: String?) async throws -> ApplyResult
    func fetchChanges(since rev: Int) async throws -> ChangeFeed
}

public extension MirrorTransport {
    func sendJournal(_ entries: [JournalEntry], from deviceId: String, locationId: String?) async throws -> ApplyResult {
        try await sendJournal(entries, from: deviceId)
    }

    func sendJournal(_ entries: [JournalEntry], from deviceId: String, journal: JournalIdentity?, locationId: String?) async throws -> ApplyResult {
        try await sendJournal(entries, from: deviceId, locationId: locationId)
    }
}

/// Transport when both the master and mirror libraries are attached to this Mac:
/// applies journal entries directly via `JournalApplier` and reads the master catalogue folder directly.
public final class DirectTransport: MirrorTransport, @unchecked Sendable {
    public let masterLibrary: Library
    public let masterStore: MirrorRecordStore
    public let applier: JournalApplier

    public init(
        masterLibrary: Library,
        masterStore: MirrorRecordStore? = nil,
        applier: JournalApplier? = nil,
        masterLocationIds: Set<String> = [],
        deviceLocations: [String: String] = [:]
    ) {
        self.masterLibrary = masterLibrary
        let resolvedStore = masterStore ?? FileMirrorRecordStore(library: masterLibrary)
        self.masterStore = resolvedStore
        self.applier = applier ?? JournalApplier(
            library: masterLibrary,
            store: resolvedStore,
            masterLocationIds: masterLocationIds,
            deviceLocations: deviceLocations
        )
    }

    public func sendJournal(_ entries: [JournalEntry], from deviceId: String) async throws -> ApplyResult {
        try applier.apply(entries: entries, from: deviceId)
    }

    public func sendJournal(_ entries: [JournalEntry], from deviceId: String, locationId: String?) async throws -> ApplyResult {
        try applier.apply(entries: entries, from: deviceId, mirrorLocationId: locationId)
    }

    public func sendJournal(_ entries: [JournalEntry], from deviceId: String, journal: JournalIdentity?, locationId: String?) async throws -> ApplyResult {
        try applier.apply(entries: entries, from: deviceId, journal: journal?.id, continuesDevice: journal?.continuesDevice ?? false, mirrorLocationId: locationId)
    }

    /// Records newer than `rev` (every record for `rev` 0, as the base's feed gives them), with the master's registry.
    /// The newest revision is read first and nothing past it is sent, so a record saved meanwhile is never skipped.
    public func fetchChanges(since rev: Int) async throws -> ChangeFeed {
        let latest = try masterStore.latestRev()
        let all = try masterStore.all()
        let newer = all.filter { (rev <= 0 || $0.rev > rev) && $0.rev <= latest }.sorted { ($0.rev, $0.id) < ($1.rev, $1.id) }
        let registry = try? masterLibrary.locations()
        return ChangeFeed(changes: newer, latestRev: max(rev, latest), locations: registry?.locations.isEmpty == false ? registry?.locations : nil)
    }
}

/// Syncing with the home base over HTTP: `POST /v1/journal` and `GET /v1/changes?library=…&detail=1` through
/// `VaultClient` (the mirror's token needs `intake` and `read`). A mirror on the road uses this; `DirectTransport` when
/// the master library is attached to the same Mac. Tests can pass their own closures instead of a client.
public struct RemoteTransport: MirrorTransport, Sendable {
    public static let journalPath = "/v1/journal"
    public static let changesPath = "/v1/changes"

    public typealias JournalSender = @Sendable (URL, String?, JournalPostRequest) async throws -> ApplyResult
    public typealias ChangesFetcher = @Sendable (URL, String?, String, Int) async throws -> ChangeFeed

    public var baseURL: URL
    public var libraryId: String
    public var bearerToken: String?
    /// This mirror's location, sent with each journal batch.
    public var locationId: String?
    private let client: VaultClient?
    private let postJournal: JournalSender?
    private let getChanges: ChangesFetcher?

    /// Over HTTP to the base `client` talks to.
    public init(client: VaultClient, libraryId: String, locationId: String? = nil) {
        self.baseURL = client.base
        self.libraryId = libraryId
        self.bearerToken = client.token
        self.locationId = locationId
        self.client = client
        self.postJournal = nil
        self.getChanges = nil
    }

    /// With closures standing in for the HTTP calls (nil: the call says it isn't wired).
    public init(
        baseURL: URL,
        libraryId: String,
        bearerToken: String? = nil,
        postJournal: JournalSender? = nil,
        getChanges: ChangesFetcher? = nil
    ) {
        self.baseURL = baseURL
        self.libraryId = libraryId
        self.bearerToken = bearerToken
        self.locationId = nil
        self.client = nil
        self.postJournal = postJournal
        self.getChanges = getChanges
    }

    public func sendJournal(_ entries: [JournalEntry], from deviceId: String) async throws -> ApplyResult {
        try await sendJournal(entries, from: deviceId, locationId: locationId)
    }

    public func sendJournal(_ entries: [JournalEntry], from deviceId: String, locationId: String?) async throws -> ApplyResult {
        try await sendJournal(entries, from: deviceId, journal: nil, locationId: locationId)
    }

    public func sendJournal(_ entries: [JournalEntry], from deviceId: String, journal: JournalIdentity?, locationId: String?) async throws -> ApplyResult {
        if let client {
            let answer = try await client.sendJournal(VaultJournalBatch(deviceId: deviceId, entries: entries, locationId: locationId ?? self.locationId,
                                                                        journalId: journal?.id, continuesDevice: journal?.continuesDevice == true ? true : nil))
            return ApplyResult(acknowledgedSeq: answer.appliedThrough, applied: answer.applied ?? [], refused: answer.refused ?? [], newRev: answer.rev)
        }
        guard let postJournal else {
            throw FindGoodError.invalid(
                "RemoteTransport is not wired to an HTTP client yet (expected POST \(Self.journalPath) at \(baseURL.absoluteString))."
            )
        }
        let body = JournalPostRequest(deviceId: deviceId, libraryId: libraryId, entries: entries, journalId: journal?.id,
                                      continuesDevice: journal?.continuesDevice == true ? true : nil)
        return try await postJournal(baseURL, bearerToken, body)
    }

    /// Every change after `rev`, a page at a time, with whole records, and the library's registry as the base has it.
    public func fetchChanges(since rev: Int) async throws -> ChangeFeed {
        if let client {
            var records: [VaultClipRecord] = []
            var since = rev, after: String?
            var latest = rev
            while true {
                let page = try await client.changes(since: since, limit: 200, library: libraryId, after: after, detail: true)
                for change in page.changes {
                    guard change.libraryId == libraryId, var record = change.record else { continue }
                    if record.rev == nil, change.rev > 0 { record.rev = change.rev }
                    records.append(VaultClipRecord(record: record))
                }
                latest = max(latest, page.rev)
                guard page.more, let next = page.after else { break }
                since = page.rev
                after = next
            }
            let locations = try? await client.libraries().first { $0.id == libraryId }?.locations
            return ChangeFeed(changes: records, latestRev: latest, locations: locations ?? nil)
        }
        guard let getChanges else {
            throw FindGoodError.invalid(
                "RemoteTransport is not wired to an HTTP client yet (expected GET \(Self.changesPath)?since=\(rev) at \(baseURL.absoluteString))."
            )
        }
        return try await getChanges(baseURL, bearerToken, libraryId, rev)
    }
}

/// Encodes a `.findgood.json` sidecar beside a media file as `Library.save` does: the `ClipRecord` with its `sha256`,
/// leaving out `locations` and `rev` so verification passes never rewrite files CutGood watches.
enum MirrorSidecar {
    static func encode(record: ClipRecord, sha256: String?) throws -> Data {
        var record = record
        if let sha256, !sha256.isEmpty { record.sha256 = sha256 }
        return try FileIO.sidecarEncoder.encode(record)
    }

    /// Writes `<media>.findgood.json` only if its bytes actually changed. Returns true if written.
    @discardableResult
    static func writeIfChanged(record: ClipRecord, sha256: String?, to sidecarURL: URL) throws -> Bool {
        let data = try encode(record: record, sha256: sha256)
        return try FileIO.writeIfChanged(data, to: sidecarURL)
    }
}

/// Outcome of applying base catalogue changes to a mirror.
public struct PullResult: Equatable, Sendable {
    public var catalogUpdated: Int
    public var sidecarsWritten: Int
    public var sidecarsUnchanged: Int
    public var previousBaseRev: Int
    public var newBaseRev: Int

    public init(
        catalogUpdated: Int = 0,
        sidecarsWritten: Int = 0,
        sidecarsUnchanged: Int = 0,
        previousBaseRev: Int = 0,
        newBaseRev: Int = 0
    ) {
        self.catalogUpdated = catalogUpdated
        self.sidecarsWritten = sidecarsWritten
        self.sidecarsUnchanged = sidecarsUnchanged
        self.previousBaseRev = previousBaseRev
        self.newBaseRev = newBaseRev
    }
}

/// Full outcome of one mirror sync pass (push journal + pull base changes).
public struct SyncReport: Equatable, Sendable {
    public var pushedCount: Int
    public var applyResult: ApplyResult?
    public var pullResult: PullResult
    public var tornJournalLines: [TornLine]

    public init(
        pushedCount: Int = 0,
        applyResult: ApplyResult? = nil,
        pullResult: PullResult = PullResult(),
        tornJournalLines: [TornLine] = []
    ) {
        self.pushedCount = pushedCount
        self.applyResult = applyResult
        self.pullResult = pullResult
        self.tornJournalLines = tornJournalLines
    }
}

/// Mirror-side sync coordinator: pushes unacknowledged journal entries to the base, then pulls newer base
/// records into the mirror's catalogue and updates sidecars ONLY for files the mirror actually holds
/// (writing only when bytes change so CutGood is never woken needlessly).
public final class MirrorSync: @unchecked Sendable {
    public let mirrorLibrary: Library
    public let mirrorStore: MirrorRecordStore
    public let journal: MirrorJournal
    public let stateStore: MirrorStateStore
    public let libraryId: String
    public let locationId: String

    public init(
        mirrorLibrary: Library,
        libraryId: String,
        locationId: String,
        deviceId: String,
        mirrorStore: MirrorRecordStore? = nil,
        journal: MirrorJournal? = nil,
        stateStore: MirrorStateStore? = nil
    ) {
        self.mirrorLibrary = mirrorLibrary
        self.libraryId = libraryId
        self.locationId = locationId
        self.mirrorStore = mirrorStore ?? FileMirrorRecordStore(library: mirrorLibrary)
        self.journal = journal ?? MirrorJournal(library: mirrorLibrary, deviceId: deviceId)
        self.stateStore = stateStore ?? MirrorStateStore(library: mirrorLibrary)
    }

    /// Runs a full push-then-pull sync against `transport`.
    public func sync(using transport: MirrorTransport) async throws -> SyncReport {
        // 1. Push unacknowledged journal entries to the base.
        let pending = try journal.unacknowledged()
        var applyResult: ApplyResult?
        if !pending.entries.isEmpty {
            let applied = try await transport.sendJournal(pending.entries, from: journal.deviceId, journal: try journal.identity(), locationId: locationId)
            if applied.acknowledgedSeq > 0 {
                try journal.acknowledge(seq: applied.acknowledgedSeq)
            }
            applyResult = applied
        }

        // 2. Pull changes newer than our last base rev.
        let state = try stateStore.load(
            defaultLibraryId: libraryId,
            defaultLocationId: locationId,
            defaultDeviceId: journal.deviceId
        )
        let feed = try await transport.fetchChanges(since: state.lastBaseRev)
        let pull = try applyBaseChanges(feed.changes, latestRev: feed.latestRev)
        if let locations = feed.locations { try takeLocations(locations) }

        return SyncReport(
            pushedCount: pending.entries.count,
            applyResult: applyResult,
            pullResult: pull,
            tornJournalLines: pending.tornLines
        )
    }

    /// Applies base changes newer than the mirror's `lastBaseRev` to the mirror's catalogue and sidecars.
    /// Sidecars are written only for clips whose media file is present on this mirror (at a path checked to be inside
    /// it, through real folders: `MirrorPaths`), and only when changed. The mirror's state is changed in one locked
    /// update at the end, field by field, so a filler copying or evicting meanwhile (in this process or another) keeps
    /// what it wrote.
    public func applyBaseChanges(_ changes: [VaultClipRecord], latestRev: Int? = nil) throws -> PullResult {
        let state = try stateStore.load(
            defaultLibraryId: libraryId,
            defaultLocationId: locationId,
            defaultDeviceId: journal.deviceId
        )
        let previousRev = state.lastBaseRev
        // From revision 0 every record counts: one from before the base counted has no revision.
        let newer = changes
            .filter { previousRev <= 0 || $0.rev > previousRev }
            .sorted { ($0.rev, $0.id) < ($1.rev, $1.id) }

        var catalogUpdated = 0
        var sidecarsWritten = 0
        var sidecarsUnchanged = 0
        var maxRev = previousRev
        /// Held clips to bring up to date: their path here, and whether a verified copy elsewhere now ends "only copy".
        var heldChanges: [String: (path: String, copyElsewhere: Bool)] = [:]

        for change in newer {
            // A record whose id can't name a catalogue file is never taken.
            guard MirrorPaths.isClipId(change.id) else { continue }
            // Update the mirror's catalogue copy (never writes a sidecar on its own).
            try mirrorStore.put(change)
            catalogUpdated += 1
            maxRev = max(maxRev, change.rev)

            // If this mirror holds the clip, update onlyCopy status and sidecar (write-if-changed).
            let held = state.heldClips[change.id]
            if let heldPath = heldMedia(for: change, held: held)?.path {
                if let held {
                    heldChanges[change.id] = (heldPath, change.hasOtherVerifiedOriginal(excluding: locationId, matching: held.sha256))
                }
                guard let sidecarURL = try? MirrorPaths.file(heldPath + ".findgood.json", under: mirrorLibrary.root) else { continue }
                var sidecarRecord = change.record
                if var libCopy = sidecarRecord.library {
                    libCopy.relativePath = heldPath
                    sidecarRecord.library = libCopy
                }
                let wrote = try MirrorSidecar.writeIfChanged(
                    record: sidecarRecord,
                    sha256: change.sha256 ?? held?.sha256,
                    to: sidecarURL
                )
                if wrote {
                    sidecarsWritten += 1
                } else {
                    sidecarsUnchanged += 1
                }
            }
        }

        if let latestRev {
            maxRev = max(maxRev, latestRev)
        }
        try stateStore.update(
            defaultLibraryId: libraryId,
            defaultLocationId: locationId,
            defaultDeviceId: journal.deviceId
        ) { current in
            for (id, change) in heldChanges {
                guard var held = current.heldClips[id] else { continue }
                if change.copyElsewhere { held.onlyCopy = false }
                held.relativePath = change.path
                current.heldClips[id] = held
            }
            current.lastBaseRev = max(current.lastBaseRev, maxRev)
            current.lastSyncAt = Date()
        }

        return PullResult(
            catalogUpdated: catalogUpdated,
            sidecarsWritten: sidecarsWritten,
            sidecarsUnchanged: sidecarsUnchanged,
            previousBaseRev: previousRev,
            newBaseRev: maxRev
        )
    }

    /// Keeps the mirror's `locations.json` as the base has it: the base's places are taken (the master, the base, the
    /// Drive mirror), and any the base doesn't list are kept (this mirror's own, when the base hasn't heard of it).
    public func takeLocations(_ locations: [VaultLocation]) throws {
        var registry = (try? mirrorLibrary.locations()) ?? LocationRegistry()
        for location in locations { registry.upsert(location) }
        try mirrorLibrary.saveLocations(registry)
    }

    /// The relative path and file of a clip this mirror holds, or nil if it doesn't. A path (the base's record says it,
    /// or the mirror's state) that would leave the mirror or pass through a link is never used.
    private func heldMedia(for change: VaultClipRecord, held: HeldClip?) -> (path: String, url: URL)? {
        var candidates: [String] = []
        if let mirrorLoc = change.locations.first(where: { $0.at == locationId && $0.role == .original }) {
            candidates.append(mirrorLoc.path ?? change.record.source.relativePath)
        }
        if let held { candidates.append(held.relativePath) }
        for path in candidates {
            if let url = try? MirrorPaths.file(path, under: mirrorLibrary.root), MirrorPaths.isRegularFile(url) {
                return (path, url)
            }
        }
        return nil
    }
}
