import Foundation

/// Records returned by the base's change feed (`GET /v1/changes?since=<rev>` or `DirectTransport`).
public struct ChangeFeed: Codable, Equatable, Sendable {
    public var changes: [VaultClipRecord]
    public var latestRev: Int

    public init(changes: [VaultClipRecord], latestRev: Int) {
        self.changes = changes
        self.latestRev = latestRev
    }
}

/// Request body for `POST /v1/journal` on the home base HTTP service.
public struct JournalPostRequest: Codable, Equatable, Sendable {
    public var deviceId: String
    public var libraryId: String
    public var entries: [JournalEntry]

    public init(deviceId: String, libraryId: String, entries: [JournalEntry]) {
        self.deviceId = deviceId
        self.libraryId = libraryId
        self.entries = entries
    }
}

/// How a mirror exchanges journal entries and catalogue changes with its home base.
public protocol MirrorTransport: Sendable {
    func sendJournal(_ entries: [JournalEntry], from deviceId: String) async throws -> ApplyResult
    func fetchChanges(since rev: Int) async throws -> ChangeFeed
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

    public func fetchChanges(since rev: Int) async throws -> ChangeFeed {
        let all = try masterStore.all()
        let latest = all.map(\.rev).max() ?? rev
        let newer = all.filter { $0.rev > rev }.sorted { ($0.rev, $0.id) < ($1.rev, $1.id) }
        return ChangeFeed(changes: newer, latestRev: max(rev, latest))
    }
}

/// Stub transport for syncing with the home base over HTTP (`POST /v1/journal`, `GET /v1/changes`).
/// The integrator wires the service agent's HTTP client into `postJournal` and `getChanges`.
public struct RemoteTransport: MirrorTransport, Sendable {
    public static let journalPath = "/v1/journal"
    public static let changesPath = "/v1/changes"

    public typealias JournalSender = @Sendable (URL, String?, JournalPostRequest) async throws -> ApplyResult
    public typealias ChangesFetcher = @Sendable (URL, String?, String, Int) async throws -> ChangeFeed

    public var baseURL: URL
    public var libraryId: String
    public var bearerToken: String?
    private let postJournal: JournalSender?
    private let getChanges: ChangesFetcher?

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
        self.postJournal = postJournal
        self.getChanges = getChanges
    }

    public func sendJournal(_ entries: [JournalEntry], from deviceId: String) async throws -> ApplyResult {
        guard let postJournal else {
            throw FindGoodError.invalid(
                "RemoteTransport is not wired to an HTTP client yet (expected POST \(Self.journalPath) at \(baseURL.absoluteString))."
            )
        }
        let body = JournalPostRequest(deviceId: deviceId, libraryId: libraryId, entries: entries)
        return try await postJournal(baseURL, bearerToken, body)
    }

    public func fetchChanges(since rev: Int) async throws -> ChangeFeed {
        guard let getChanges else {
            throw FindGoodError.invalid(
                "RemoteTransport is not wired to an HTTP client yet (expected GET \(Self.changesPath)?since=\(rev) at \(baseURL.absoluteString))."
            )
        }
        return try await getChanges(baseURL, bearerToken, libraryId, rev)
    }
}

/// Encodes a `.findgood.json` sidecar beside a media file: the `ClipRecord` plus optional `sha256`,
/// leaving out `locations` and `rev` so verification passes never rewrite files CutGood watches.
enum MirrorSidecar {
    private struct Envelope: Encodable {
        let record: ClipRecord
        let sha256: String?

        private enum ExtraKeys: String, CodingKey { case sha256 }

        func encode(to encoder: Encoder) throws {
            try record.encode(to: encoder)
            if let sha256, !sha256.isEmpty {
                var extra = encoder.container(keyedBy: ExtraKeys.self)
                try extra.encode(sha256, forKey: .sha256)
            }
        }
    }

    static func encode(record: ClipRecord, sha256: String?) throws -> Data {
        try FileIO.encoder.encode(Envelope(record: record, sha256: sha256))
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
            let applied = try await transport.sendJournal(pending.entries, from: journal.deviceId)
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

        return SyncReport(
            pushedCount: pending.entries.count,
            applyResult: applyResult,
            pullResult: pull,
            tornJournalLines: pending.tornLines
        )
    }

    /// Applies base changes newer than the mirror's `lastBaseRev` to the mirror's catalogue and sidecars.
    /// Sidecars are written only for clips whose media file is present on this mirror, and only when changed.
    public func applyBaseChanges(_ changes: [VaultClipRecord], latestRev: Int? = nil) throws -> PullResult {
        var state = try stateStore.load(
            defaultLibraryId: libraryId,
            defaultLocationId: locationId,
            defaultDeviceId: journal.deviceId
        )
        let previousRev = state.lastBaseRev
        let newer = changes
            .filter { $0.rev > previousRev }
            .sorted { ($0.rev, $0.id) < ($1.rev, $1.id) }

        var catalogUpdated = 0
        var sidecarsWritten = 0
        var sidecarsUnchanged = 0
        var maxRev = previousRev

        for change in newer {
            // Update the mirror's catalogue copy (never writes a sidecar on its own).
            try mirrorStore.put(change)
            catalogUpdated += 1
            maxRev = max(maxRev, change.rev)

            // If this mirror holds the clip, update onlyCopy status and sidecar (write-if-changed).
            if let heldPath = heldMediaPath(for: change, in: &state) {
                if var held = state.heldClips[change.id] {
                    let hasOther = change.hasOtherVerifiedOriginal(excluding: locationId, matching: held.sha256)
                    if hasOther { held.onlyCopy = false }
                    held.relativePath = heldPath
                    state.heldClips[change.id] = held
                }

                let mediaURL = mirrorLibrary.root.appendingPathComponent(heldPath)
                if FileManager.default.fileExists(atPath: mediaURL.path) {
                    var sidecarRecord = change.record
                    if var libCopy = sidecarRecord.library {
                        libCopy.relativePath = heldPath
                        sidecarRecord.library = libCopy
                    }
                    let sidecarURL = mirrorLibrary.root.appendingPathComponent(heldPath + ".findgood.json")
                    let wrote = try MirrorSidecar.writeIfChanged(
                        record: sidecarRecord,
                        sha256: change.sha256 ?? state.heldClips[change.id]?.sha256,
                        to: sidecarURL
                    )
                    if wrote {
                        sidecarsWritten += 1
                    } else {
                        sidecarsUnchanged += 1
                    }
                }
            }
        }

        if let latestRev {
            maxRev = max(maxRev, latestRev)
        }
        state.lastBaseRev = maxRev
        state.lastSyncAt = Date()
        try stateStore.save(state)

        return PullResult(
            catalogUpdated: catalogUpdated,
            sidecarsWritten: sidecarsWritten,
            sidecarsUnchanged: sidecarsUnchanged,
            previousBaseRev: previousRev,
            newBaseRev: maxRev
        )
    }

    /// Resolves the relative path of a held clip on this mirror, or nil if this mirror doesn't hold it.
    private func heldMediaPath(for change: VaultClipRecord, in state: inout MirrorState) -> String? {
        if let mirrorLoc = change.locations.first(where: { $0.at == locationId && $0.role == .original }) {
            let path = mirrorLoc.path ?? change.record.source.relativePath
            let url = mirrorLibrary.root.appendingPathComponent(path)
            if FileManager.default.fileExists(atPath: url.path) {
                return path
            }
        }
        if let held = state.heldClips[change.id] {
            let url = mirrorLibrary.root.appendingPathComponent(held.relativePath)
            if FileManager.default.fileExists(atPath: url.path) {
                return held.relativePath
            }
        }
        return nil
    }
}
