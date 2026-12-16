import Foundation

/// Computes a full-file lowercase hex SHA-256 hash (`ContentHash` unless a test passes its own).
public typealias FileHasher = @Sendable (URL) throws -> String

/// The mirror's full-file SHA-256: the vault's one hash, `ContentHash`.
public enum MirrorHash {
    /// The file's lowercase 64-character hex SHA-256, read in full.
    public static func sha256(of url: URL) throws -> String {
        try ContentHash.sha256(of: url)
    }
}

/// A clip record as the mirror and the base's merge see it: core's `ClipRecord`, whose `rev`, `sha256` and `locations`
/// are the vault's fields, plus two things the record doesn't hold. `onlyCopy` is worked out by the store (no copy that
/// counts yet: a clip that arrived on a mirror first stays so until an arrival receipt). `extraTags` are tags a mirror
/// gave a clip that isn't classified yet (they join its tags once it is).
public struct VaultClipRecord: Codable, Equatable, Sendable {
    public var record: ClipRecord
    /// True when the clip arrived on a mirror first and has no verified copy on the master (or Drive) yet.
    public var onlyCopy: Bool
    /// Tags given before the clip has a `classification` block; merged into `record.classification.tags` once it does.
    public var extraTags: [String]

    public var id: String { record.id }

    /// The base's revision of this record (`ClipRecord.rev`; 0 for one from before the base counted).
    public var rev: Int {
        get { record.rev ?? 0 }
        set { record.rev = newValue }
    }

    /// Full-file SHA-256, lowercase hex (`ClipRecord.sha256`).
    public var sha256: String? {
        get { record.sha256 }
        set { record.sha256 = newValue }
    }

    /// Every known location holding bytes for this clip (`ClipRecord.locations`).
    public var locations: [ClipLocation] {
        get { record.locations ?? [] }
        set { record.locations = newValue.isEmpty ? nil : newValue }
    }

    /// `rev`, `sha256` and `locations` replace the record's own when given.
    public init(
        record: ClipRecord,
        rev: Int? = nil,
        sha256: String? = nil,
        locations: [ClipLocation]? = nil,
        onlyCopy: Bool = false,
        extraTags: [String] = []
    ) {
        self.record = record
        self.onlyCopy = onlyCopy
        self.extraTags = extraTags
        if let rev { self.record.rev = rev }
        if let sha256 { self.record.sha256 = sha256 }
        if let locations { self.record.locations = locations.isEmpty ? nil : locations }
    }

    /// The clip's current tags: its classification's, with any given before it was classified.
    public var effectiveTags: [String] {
        guard let tags = record.classification?.tags else { return extraTags }
        return tags + extraTags.filter { !tags.contains($0) }
    }

    /// Whether another location (not `locationId`) holds a verified original with the matching SHA-256.
    public func hasOtherVerifiedOriginal(excluding locationId: String, matching expectedHash: String? = nil) -> Bool {
        let targetHash = expectedHash
            ?? locations.first(where: { $0.at == locationId && $0.role == .original })?.sha256
            ?? sha256
        guard let targetHash, !targetHash.isEmpty else { return false }
        return locations.contains { loc in
            loc.at != locationId && loc.isVerifiedOriginal && loc.sha256 == targetHash
        }
    }

    /// True when this clip's only verified copy is at `locationId` (or it is still awaiting an arrival receipt).
    public func isOnlyCopy(at locationId: String, expectedHash: String? = nil) -> Bool {
        if onlyCopy { return true }
        return !hasOtherVerifiedOriginal(excluding: locationId, matching: expectedHash)
    }

    /// The clip's byte size, preferring a location's recorded size over `source.byteSize`.
    public func byteSize(at locationId: String? = nil) -> Int64 {
        if let locationId, let bytes = locations.first(where: { $0.at == locationId && $0.role == .original })?.bytes {
            return bytes
        }
        return record.source.byteSize
    }

    /// Only copy, worked out from the record: no verified original (matching its hash) at a location that counts, the
    /// master or a backup (`counts`).
    static func isOnlyCopy(_ record: ClipRecord, counts: (String) -> Bool) -> Bool {
        let copies = (record.locations ?? []).filter { $0.isVerifiedOriginal && (record.sha256 == nil || $0.sha256 == record.sha256) }
        return !copies.contains { counts($0.at) }
    }
}

/// Where vault clip records live: core's catalogue, with `rev`, `sha256` and `locations` on each record.
public protocol MirrorRecordStore: Sendable {
    func get(clipId: String) throws -> VaultClipRecord?
    /// Writes the record as it is, its `rev` included: a mirror taking the base's records. Never gives a revision.
    func put(_ record: VaultClipRecord) throws
    /// The base's write: the record gets the library's next revision when it changed. Returns it as saved.
    @discardableResult
    func commit(_ record: VaultClipRecord) throws -> VaultClipRecord
    /// As `commit`, as a change to `original` (the record as the caller read it): only what the caller changed is laid
    /// over the record as it is now (`Library.save(_:changedFrom:)`), so what another writer saved meanwhile is kept.
    @discardableResult
    func commit(_ record: VaultClipRecord, changedFrom original: VaultClipRecord?) throws -> VaultClipRecord
    func all() throws -> [VaultClipRecord]
    func changes(since rev: Int) throws -> [VaultClipRecord]
    /// Takes the next revision (`commit` gives one as it saves, which is better: nothing sits between the two).
    func nextRev() throws -> Int
    /// The newest revision.
    func latestRev() throws -> Int
    /// Locations whose verified copies count (the master), on top of those the library's `locations.json` lists as
    /// master or backup, for working out `onlyCopy`.
    func noteMasterLocations(_ ids: Set<String>)
}

public extension MirrorRecordStore {
    /// A store with no other writers (in memory) just commits.
    @discardableResult
    func commit(_ record: VaultClipRecord, changedFrom original: VaultClipRecord?) throws -> VaultClipRecord { try commit(record) }
    func latestRev() throws -> Int { try all().map(\.rev).max() ?? 0 }
    func noteMasterLocations(_ ids: Set<String>) {}
}

/// The `MirrorRecordStore` on a library's catalogue (`.findgood/catalog/<id>.json`, through `Library`): `rev`,
/// `sha256` and `locations` are the record's own fields, written only to the catalogue (never a sidecar beside media
/// for `put`). `commit` is the base's save, which gives the record the library's next revision
/// (`Library.claimRevisions`). Tags waiting for a classification live in `.findgood/mirror/tags-waiting.json`.
///
/// A library with the older side store (`.findgood/mirror/records-meta.json`) has it moved into its records the first
/// time it is opened; the old file is renamed `records-meta.json.old`.
public final class FileMirrorRecordStore: MirrorRecordStore, @unchecked Sendable {
    public let library: Library
    private let lock = NSLock()
    private var masters: Set<String> = []
    private var migrated = false

    public var mirrorDir: URL { library.workspace.appendingPathComponent("mirror", isDirectory: true) }
    /// The side store from before the vault's core fields; read once to move it into the records.
    public var metaURL: URL { mirrorDir.appendingPathComponent("records-meta.json") }
    var waitingTagsURL: URL { mirrorDir.appendingPathComponent("tags-waiting.json") }

    private struct WaitingTags: Codable, Equatable {
        var schema = "findgood.tags-waiting.v1"
        var tags: [String: [String]] = [:]
    }

    public init(library: Library) {
        self.library = library
    }

    public func noteMasterLocations(_ ids: Set<String>) {
        lock.withLock { masters.formUnion(ids) }
    }

    public func get(clipId: String) throws -> VaultClipRecord? {
        try lock.withLock {
            try migrateLocked()
            guard MirrorPaths.isClipId(clipId), FileManager.default.fileExists(atPath: library.recordURL(clipId).path) else { return nil }
            let data = try Data(contentsOf: library.recordURL(clipId))
            let record = try FileIO.decoder.decode(ClipRecord.self, from: data)
            return wrap(record, counts: countsLocked(), waiting: loadWaitingLocked())
        }
    }

    public func put(_ record: VaultClipRecord) throws {
        try lock.withLock {
            try migrateLocked()
            try saveLocked(record, revision: .keep)
        }
    }

    @discardableResult
    public func commit(_ record: VaultClipRecord) throws -> VaultClipRecord {
        try lock.withLock {
            try migrateLocked()
            if library.revisionCounter() == nil { try library.claimRevisions() }
            return try saveLocked(record, revision: .next)
        }
    }

    /// The base's save as a change to `original`: under the catalogue's lock, only what differs from `original` is laid
    /// over the record as it is now. `original` nil: a record the caller made new, laid over one that appeared meanwhile.
    @discardableResult
    public func commit(_ record: VaultClipRecord, changedFrom original: VaultClipRecord?) throws -> VaultClipRecord {
        try lock.withLock {
            try migrateLocked()
            if library.revisionCounter() == nil { try library.claimRevisions() }
            return try saveLocked(record, revision: .next, merging: true, original: original)
        }
    }

    public func all() throws -> [VaultClipRecord] {
        try lock.withLock {
            try migrateLocked()
            let counts = countsLocked(), waiting = loadWaitingLocked()
            return VaultInit.catalogRecords(library).compactMap { $0.0 }.map { wrap($0, counts: counts, waiting: waiting) }
                .sorted { ($0.rev, $0.id) < ($1.rev, $1.id) }
        }
    }

    public func changes(since rev: Int) throws -> [VaultClipRecord] {
        try all().filter { $0.rev > rev }
    }

    public func nextRev() throws -> Int {
        try lock.withLock {
            try migrateLocked()
            return try library.takeRevision()
        }
    }

    /// The newest revision whose record is written (`Library.committedRevision`): read it before the records, and a
    /// record saved in between is never skipped.
    public func latestRev() throws -> Int {
        try lock.withLock {
            try migrateLocked()
            return library.committedRevision()
        }
    }

    @discardableResult
    private func saveLocked(_ clip: VaultClipRecord, revision: Library.RevisionRule, merging: Bool = false, original: VaultClipRecord? = nil) throws -> VaultClipRecord {
        // The id names the catalogue file: one from a journal or a feed never leads out of the catalogue.
        guard MirrorPaths.isClipId(clip.id) else {
            throw FindGoodError.invalid("\"\(clip.id)\" isn't a clip id FindGood can save.")
        }
        try library.prepare()
        var record = clip.record
        var extra = clip.extraTags
        // Tags given before the clip was classified join its tags once it is.
        if record.classification != nil, !extra.isEmpty {
            let tags = record.classification?.tags ?? []
            record.classification?.tags = tags + extra.filter { !tags.contains($0) }
            extra = []
        }
        let saved = if merging {
            try library.save(record, changedFrom: original?.record, sidecar: revision == .next, revision: revision)
        } else {
            try library.write(record, sidecar: revision == .next, revision: revision)
        }
        var waiting = loadWaitingLocked()
        if waiting.tags[clip.id] != (extra.isEmpty ? nil : extra) {
            waiting.tags[clip.id] = extra.isEmpty ? nil : extra
            try FileIO.writeIfChanged(try FileIO.encoder.encode(waiting), to: waitingTagsURL)
        }
        return wrap(saved, counts: countsLocked(), waiting: waiting)
    }

    private func wrap(_ record: ClipRecord, counts: (String) -> Bool, waiting: WaitingTags) -> VaultClipRecord {
        VaultClipRecord(record: record, onlyCopy: VaultClipRecord.isOnlyCopy(record, counts: counts), extraTags: waiting.tags[record.id] ?? [])
    }

    /// Whether a location's verified copy counts: the master or a backup in `locations.json`, or a noted master.
    private func countsLocked() -> (String) -> Bool {
        let registry = (try? library.locations()) ?? LocationRegistry()
        let ids = masters.union(registry.locations.filter { $0.role == .master || $0.role == .backup }.map(\.id))
        return { ids.contains($0) }
    }

    private func loadWaitingLocked() -> WaitingTags {
        (try? Data(contentsOf: waitingTagsURL)).flatMap { try? FileIO.decoder.decode(WaitingTags.self, from: $0) } ?? WaitingTags()
    }

    /// Moves the older side store into the records: its revision, hash and locations where a record has none, its
    /// waiting tags, and its last revision under the counter. Then renames it `….old`.
    private func migrateLocked() throws {
        guard !migrated else { return }
        migrated = true
        guard let data = try? Data(contentsOf: metaURL) else { return }
        struct OldMeta: Decodable { var rev: Int; var sha256: String?; var locations: [ClipLocation]; var onlyCopy: Bool; var extraTags: [String] }
        struct OldFile: Decodable { var lastRev: Int; var records: [String: OldMeta] }
        guard let old = try? FileIO.decoder.decode(OldFile.self, from: data) else { return }
        var waiting = loadWaitingLocked()
        for (id, meta) in old.records {
            guard let found = try? library.record(id) else { continue }
            if !meta.extraTags.isEmpty, found.classification == nil { waiting.tags[id] = meta.extraTags }
            // Read, changed and written under the catalogue's lock.
            _ = try library.update(id, sidecar: false, revision: .keep) { record in
                if record.rev == nil { record.rev = meta.rev }
                if record.sha256 == nil { record.sha256 = meta.sha256 }
                for entry in meta.locations where record.location(at: entry.at, role: entry.role) == nil { record.setLocation(entry) }
            }
        }
        try FileIO.writeIfChanged(try FileIO.encoder.encode(waiting), to: waitingTagsURL)
        if library.revisionCounter() != nil { try library.claimRevisions(floor: old.lastRev) }
        try? FileManager.default.moveItem(at: metaURL, to: metaURL.appendingPathExtension("old"))
    }
}

/// Thread-safe in-memory `MirrorRecordStore` for unit tests and lightweight callers.
public final class InMemoryMirrorRecordStore: MirrorRecordStore, @unchecked Sendable {
    private let lock = NSLock()
    private var records: [String: VaultClipRecord] = [:]
    private var revCounter: Int = 0

    public init(records: [VaultClipRecord] = []) {
        for r in records {
            self.records[r.id] = r
            self.revCounter = max(self.revCounter, r.rev)
        }
    }

    public func get(clipId: String) throws -> VaultClipRecord? {
        lock.withLock { records[clipId] }
    }

    public func put(_ record: VaultClipRecord) throws {
        lock.withLock {
            records[record.id] = record
            revCounter = max(revCounter, record.rev)
        }
    }

    @discardableResult
    public func commit(_ record: VaultClipRecord) throws -> VaultClipRecord {
        lock.withLock {
            var record = record
            if records[record.id] != record {
                revCounter += 1
                record.rev = revCounter
            }
            records[record.id] = record
            return record
        }
    }

    public func all() throws -> [VaultClipRecord] {
        lock.withLock { Array(records.values).sorted { ($0.rev, $0.id) < ($1.rev, $1.id) } }
    }

    public func changes(since rev: Int) throws -> [VaultClipRecord] {
        try all().filter { $0.rev > rev }
    }

    public func nextRev() throws -> Int {
        lock.withLock {
            revCounter += 1
            return revCounter
        }
    }

    public func latestRev() throws -> Int { lock.withLock { revCounter } }
}

// MARK: - Mirror Local State

/// One clip whose media bytes are currently held on this mirror drive.
public struct HeldClip: Codable, Equatable, Sendable {
    public var clipId: String
    /// Relative path from the mirror library root.
    public var relativePath: String
    public var sha256: String
    public var bytes: Int64
    public var verifiedAt: Date
    /// True until another location holds a verified copy with the same SHA-256.
    public var onlyCopy: Bool
    /// A 360 recording's other members as FindGood copied them here (name beside the primary → SHA-256 read back from
    /// the mirror). Proof for an eviction when the recording's receipt gave a member no hash.
    public var memberHashes: [String: String]?

    public init(
        clipId: String,
        relativePath: String,
        sha256: String,
        bytes: Int64,
        verifiedAt: Date = Date(),
        onlyCopy: Bool = false,
        memberHashes: [String: String]? = nil
    ) {
        self.clipId = clipId
        self.relativePath = relativePath
        self.sha256 = sha256
        self.bytes = bytes
        self.verifiedAt = verifiedAt
        self.onlyCopy = onlyCopy
        self.memberHashes = memberHashes
    }
}

/// Persisted state for one mirror library, kept under `.findgood/mirror/state.json`.
public struct MirrorState: Codable, Equatable, Sendable {
    public static let currentSchema = "findgood.mirror-state.v1"

    public var schema: String
    public var libraryId: String
    public var locationId: String
    public var deviceId: String
    public var lastBaseRev: Int
    public var heldClips: [String: HeldClip]
    public var lastSyncAt: Date?

    public init(
        libraryId: String,
        locationId: String,
        deviceId: String,
        lastBaseRev: Int = 0,
        heldClips: [String: HeldClip] = [:],
        lastSyncAt: Date? = nil
    ) {
        self.schema = Self.currentSchema
        self.libraryId = libraryId
        self.locationId = locationId
        self.deviceId = deviceId
        self.lastBaseRev = lastBaseRev
        self.heldClips = heldClips
        self.lastSyncAt = lastSyncAt
    }
}

/// Reads and writes `.findgood/mirror/state.json`. Every write holds an exclusive `flock` on `state.json.lock` beside
/// it and re-reads the file inside it, so the app and the CLI (a filler and a sync) never write over each other's
/// changes. Reading needs no lock: the file is always replaced whole.
public final class MirrorStateStore: @unchecked Sendable {
    public let url: URL
    private let lock = NSLock()

    public init(library: Library) {
        self.url = library.workspace
            .appendingPathComponent("mirror", isDirectory: true)
            .appendingPathComponent("state.json")
    }

    public init(url: URL) {
        self.url = url
    }

    /// The lock file beside the state.
    public var lockURL: URL { url.appendingPathExtension("lock") }

    public func load(defaultLibraryId: String = "", defaultLocationId: String = "", defaultDeviceId: String = "") throws -> MirrorState {
        try lock.withLock {
            guard FileManager.default.fileExists(atPath: url.path) else {
                return MirrorState(libraryId: defaultLibraryId, locationId: defaultLocationId, deviceId: defaultDeviceId)
            }
            let data = try Data(contentsOf: url)
            return try FileIO.decoder.decode(MirrorState.self, from: data)
        }
    }

    /// Replaces the whole state. Use `update` to change part of it: this writes over whatever another writer changed.
    public func save(_ state: MirrorState) throws {
        try lock.withLock {
            try MirrorFileLock.withLock(lockURL) {
                let data = try FileIO.encoder.encode(state)
                try FileIO.writeIfChanged(data, to: url)
            }
        }
    }

    /// Reads the state as it is on disk now, changes it and writes it back, all inside the lock.
    @discardableResult
    public func update(
        defaultLibraryId: String = "",
        defaultLocationId: String = "",
        defaultDeviceId: String = "",
        _ mutate: (inout MirrorState) throws -> Void
    ) throws -> MirrorState {
        try lock.withLock {
            try MirrorFileLock.withLock(lockURL) {
                var state: MirrorState
                if FileManager.default.fileExists(atPath: url.path) {
                    let data = try Data(contentsOf: url)
                    state = try FileIO.decoder.decode(MirrorState.self, from: data)
                } else {
                    state = MirrorState(libraryId: defaultLibraryId, locationId: defaultLocationId, deviceId: defaultDeviceId)
                }
                try mutate(&state)
                let data = try FileIO.encoder.encode(state)
                try FileIO.writeIfChanged(data, to: url)
                return state
            }
        }
    }
}
