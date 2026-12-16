import Foundation
import CryptoKit

/// Computes a full-file lowercase hex SHA-256 hash. Plug core's `ContentHash` in here when integrated.
public typealias FileHasher = @Sendable (URL) throws -> String

/// Default streaming full-file SHA-256 helper used until core's `ContentHash` is wired in.
public enum MirrorHash {
    /// Streams a file in 1 MB chunks and returns its lowercase 64-character hex SHA-256 digest.
    public static func sha256(of url: URL) throws -> String {
        let handle: FileHandle
        do {
            handle = try FileHandle(forReadingFrom: url)
        } catch {
            throw FindGoodError.unreadable(url.path)
        }
        defer { try? handle.close() }
        var hasher = SHA256()
        let chunkSize = 1 << 20
        while true {
            let chunk = try handle.read(upToCount: chunkSize) ?? Data()
            if chunk.isEmpty { break }
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

/// A `ClipRecord` paired with the vault fields (`rev`, `sha256`, `locations`) while core's additions live on another
/// branch. Once `ClipRecord` carries these fields directly, the integrator can map straight between them.
public struct VaultClipRecord: Codable, Equatable, Sendable {
    public var record: ClipRecord
    /// Base's monotonic revision counter for this record.
    public var rev: Int
    /// Full-file SHA-256, lowercase hex.
    public var sha256: String?
    /// Every known location holding bytes for this clip.
    public var locations: [ClipLocation]
    /// True when the clip arrived on a mirror first and has no arrival receipt on the master yet.
    public var onlyCopy: Bool
    /// Tags added before the clip has a `classification` block; synced into `record.classification.tags` when present.
    public var extraTags: [String]

    public var id: String { record.id }

    public init(
        record: ClipRecord,
        rev: Int = 0,
        sha256: String? = nil,
        locations: [ClipLocation] = [],
        onlyCopy: Bool = false,
        extraTags: [String] = []
    ) {
        self.record = record
        self.rev = rev
        self.sha256 = sha256
        self.locations = locations
        self.onlyCopy = onlyCopy
        self.extraTags = extraTags
    }

    /// The clip's current tags (from `classification` when present, otherwise `extraTags`).
    public var effectiveTags: [String] {
        record.classification?.tags ?? extraTags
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
}

/// Where vault clip records live (catalogue + `rev`, `sha256`, `locations`).
/// The integrator plugs core's `Library` + `ClipRecord` store in here.
public protocol MirrorRecordStore: Sendable {
    func get(clipId: String) throws -> VaultClipRecord?
    func put(_ record: VaultClipRecord) throws
    func all() throws -> [VaultClipRecord]
    func changes(since rev: Int) throws -> [VaultClipRecord]
    func nextRev() throws -> Int
}

/// File-backed `MirrorRecordStore` rooted at a `Library`.
/// Writes `ClipRecord` JSON to `.findgood/catalog/<id>.json` (catalogue only — never sidecars) and stores
/// the vault metadata (`rev`, `sha256`, `locations`, `onlyCopy`) under `.findgood/mirror/records-meta.json`.
public final class FileMirrorRecordStore: MirrorRecordStore, @unchecked Sendable {
    public let library: Library
    private let lock = NSLock()

    public var mirrorDir: URL { library.workspace.appendingPathComponent("mirror", isDirectory: true) }
    public var metaURL: URL { mirrorDir.appendingPathComponent("records-meta.json") }

    private struct RecordMeta: Codable, Equatable {
        var rev: Int
        var sha256: String?
        var locations: [ClipLocation]
        var onlyCopy: Bool
        var extraTags: [String]
    }

    private struct MetaFile: Codable, Equatable {
        var schema = "findgood.mirror-meta.v1"
        var lastRev: Int = 0
        var records: [String: RecordMeta] = [:]
    }

    public init(library: Library) {
        self.library = library
    }

    public func get(clipId: String) throws -> VaultClipRecord? {
        try lock.withLock {
            let meta = try loadMetaLocked()
            let url = library.recordURL(clipId)
            guard FileManager.default.fileExists(atPath: url.path) else { return nil }
            let data = try Data(contentsOf: url)
            let record = try FileIO.decoder.decode(ClipRecord.self, from: data)
            let m = meta.records[clipId]
            return VaultClipRecord(
                record: record,
                rev: m?.rev ?? 0,
                sha256: m?.sha256,
                locations: m?.locations ?? [],
                onlyCopy: m?.onlyCopy ?? false,
                extraTags: m?.extraTags ?? []
            )
        }
    }

    public func put(_ record: VaultClipRecord) throws {
        try lock.withLock {
            try FileManager.default.createDirectory(at: library.catalog, withIntermediateDirectories: true)
            let data = try FileIO.encoder.encode(record.record)
            if try FileIO.writeIfChanged(data, to: library.recordURL(record.id)) {
                LibraryStore.shared.saved(record.record, data: data, in: library)
            }
            var meta = try loadMetaLocked()
            meta.lastRev = max(meta.lastRev, record.rev)
            meta.records[record.id] = RecordMeta(
                rev: record.rev,
                sha256: record.sha256,
                locations: record.locations,
                onlyCopy: record.onlyCopy,
                extraTags: record.extraTags
            )
            try saveMetaLocked(meta)
        }
    }

    public func all() throws -> [VaultClipRecord] {
        try lock.withLock {
            let meta = try loadMetaLocked()
            let files = (try? FileManager.default.contentsOfDirectory(at: library.catalog, includingPropertiesForKeys: nil)) ?? []
            var out: [VaultClipRecord] = []
            for url in files where url.pathExtension == "json" {
                guard let data = try? Data(contentsOf: url),
                      let record = try? FileIO.decoder.decode(ClipRecord.self, from: data) else { continue }
                let m = meta.records[record.id]
                out.append(VaultClipRecord(
                    record: record,
                    rev: m?.rev ?? 0,
                    sha256: m?.sha256,
                    locations: m?.locations ?? [],
                    onlyCopy: m?.onlyCopy ?? false,
                    extraTags: m?.extraTags ?? []
                ))
            }
            return out.sorted { ($0.rev, $0.id) < ($1.rev, $1.id) }
        }
    }

    public func changes(since rev: Int) throws -> [VaultClipRecord] {
        try all().filter { $0.rev > rev }.sorted { ($0.rev, $0.id) < ($1.rev, $1.id) }
    }

    public func nextRev() throws -> Int {
        try lock.withLock {
            var meta = try loadMetaLocked()
            meta.lastRev += 1
            try saveMetaLocked(meta)
            return meta.lastRev
        }
    }

    private func loadMetaLocked() throws -> MetaFile {
        guard FileManager.default.fileExists(atPath: metaURL.path) else { return MetaFile() }
        let data = try Data(contentsOf: metaURL)
        return try FileIO.decoder.decode(MetaFile.self, from: data)
    }

    private func saveMetaLocked(_ meta: MetaFile) throws {
        let data = try FileIO.encoder.encode(meta)
        try FileIO.writeIfChanged(data, to: metaURL)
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

    public init(
        clipId: String,
        relativePath: String,
        sha256: String,
        bytes: Int64,
        verifiedAt: Date = Date(),
        onlyCopy: Bool = false
    ) {
        self.clipId = clipId
        self.relativePath = relativePath
        self.sha256 = sha256
        self.bytes = bytes
        self.verifiedAt = verifiedAt
        self.onlyCopy = onlyCopy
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

/// Reads and writes `.findgood/mirror/state.json`.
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

    public func load(defaultLibraryId: String = "", defaultLocationId: String = "", defaultDeviceId: String = "") throws -> MirrorState {
        try lock.withLock {
            guard FileManager.default.fileExists(atPath: url.path) else {
                return MirrorState(libraryId: defaultLibraryId, locationId: defaultLocationId, deviceId: defaultDeviceId)
            }
            let data = try Data(contentsOf: url)
            return try FileIO.decoder.decode(MirrorState.self, from: data)
        }
    }

    public func save(_ state: MirrorState) throws {
        try lock.withLock {
            let data = try FileIO.encoder.encode(state)
            try FileIO.writeIfChanged(data, to: url)
        }
    }

    @discardableResult
    public func update(
        defaultLibraryId: String = "",
        defaultLocationId: String = "",
        defaultDeviceId: String = "",
        _ mutate: (inout MirrorState) throws -> Void
    ) throws -> MirrorState {
        try lock.withLock {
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
