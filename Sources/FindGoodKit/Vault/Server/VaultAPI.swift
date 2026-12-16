import Foundation

// The shapes the home base's API sends and takes (docs/API.md). The server (`VaultService`, `VaultServer`), the client
// (`VaultClient`) and the MCP tools (`VaultMCP`) all speak these. Changes only add fields.

public struct VaultHealth: Codable, Equatable, Sendable {
    public var name: String
    public var version: String
    public var api = "findgood.vault.v1"
    public var time: Date
    /// Left out of the short answer given without a token.
    public var libraries: [VaultLibrarySummary]?
    public var locationsOnline: [String]?
    /// Jobs waiting or running, and what the other parts report.
    public var queues: [String: Int]?
    /// What this request's token may do; nil without one.
    public var scopes: [VaultScope]?
    /// Which optional parts this base has: `uploads`, `journal`, `backup`, `previews`.
    public var features: [String]?
}

public struct VaultLibrarySummary: Codable, Equatable, Sendable {
    public var id: String
    public var kind: String
    public var name: String
    public var org: OrgRef?
    /// Clips on the drive (kept or found) and their bytes.
    public var clips: Int
    public var bytes: Int64
    public var online: Bool
    public var locations: [VaultLocation]?
    public var formerNames: [String]?
}

public struct VaultSearchRequest: Codable, Equatable, Sendable {
    public enum Mode: String, Codable, Sendable { case hybrid, visual, spoken, facets }
    public var text: String
    public var mode: Mode?
    /// Filter id (`airlines`, `country`, `camera`…, as `GET /v1/facets` lists them) to the values wanted.
    public var filters: [String: [String]]?
    /// Library ids, names or kinds (`broll`, `overlay`); every footage library when empty.
    public var libraries: [String]?
    public var limit: Int?
    /// From the last answer's `nextCursor`.
    public var cursor: String?
    /// 1…5: the lowest quality wanted.
    public var minimumQuality: Int?
    public var heroOnly: Bool?
    /// `2026-05-01`: recorded on or after / on or before.
    public var from: String?
    public var to: String?

    public init(text: String, mode: Mode? = nil, filters: [String: [String]]? = nil, libraries: [String]? = nil, limit: Int? = nil,
                cursor: String? = nil, minimumQuality: Int? = nil, heroOnly: Bool? = nil, from: String? = nil, to: String? = nil) {
        self.text = text; self.mode = mode; self.filters = filters; self.libraries = libraries; self.limit = limit; self.cursor = cursor
        self.minimumQuality = minimumQuality; self.heroOnly = heroOnly; self.from = from; self.to = to
    }
}

/// One shot (or one thing said) in one clip.
public struct VaultSearchHit: Codable, Equatable, Sendable {
    public var clipId: String
    public var libraryId: String
    /// The shot index's id (`s7`, `s7w2`) when the clip has one, else the classifier's shot by number (`c3`); nil for a
    /// whole clip or a spoken hit.
    public var shotId: String?
    public var startSec: Double
    public var endSec: Double
    /// Higher is better; only meaningful within one answer.
    public var score: Double
    /// Why it matched, in a few words.
    public var why: String
    /// The shot's (or the clip's) description, or the words said.
    public var description: String
    public var path: String
    public var thumbUrl: String
    public var sheetUrl: String
    public var previewUrl: String
}

public struct VaultSearchResult: Codable, Equatable, Sendable {
    public var hits: [VaultSearchHit]
    public var total: Int
    public var nextCursor: String?
    /// For `mode: facets` (and asked-for counts): filter id → values with how many clips have each.
    public var facets: [VaultFacet]?
}

public struct VaultFacet: Codable, Equatable, Sendable {
    public struct Value: Codable, Equatable, Sendable {
        public var value: String
        public var count: Int
    }
    public var id: String
    public var title: String
    public var values: [Value]
}

public struct VaultFacets: Codable, Equatable, Sendable {
    public var libraryId: String
    public var facets: [VaultFacet]
}

/// A clip, light: what a reader needs to pick it and fetch it.
public struct VaultClip: Codable, Equatable, Sendable {
    public struct Shot: Codable, Equatable, Sendable {
        public var id: String
        public var startSec: Double
        public var endSec: Double
        public var description: String
        public var size: String?
        public var quality: Int?
    }
    public struct Where: Codable, Equatable, Sendable {
        public var location: ClipLocation
        public var name: String?
        public var online: Bool
    }
    public var id: String
    public var libraryId: String
    public var rev: Int?
    public var sha256: String?
    public var path: String
    public var bytes: Int64
    public var durationSec: Double?
    public var width: Int?
    public var height: Int?
    public var fps: Double?
    public var codec: String?
    public var recorded: Date?
    public var description: String?
    public var tags: [String]?
    public var tier: String?
    public var review: String?
    public var rating: Int?
    public var camera: String?
    public var places: [String]?
    public var origin: ClipRecord.Origin?
    public var usage: [ClipRecord.Usage]?
    public var shots: [Shot]
    public var sheetPages: Int
    public var hasTranscript: Bool
    public var locations: [Where]
    /// The whole record, when asked for with `?detail=1`.
    public var record: ClipRecord?
}

public struct VaultTranscript: Codable, Equatable, Sendable {
    public var clipId: String
    public var engine: String?
    public var locale: String?
    public var segments: [ClipTranscript.Segment]
}

public struct VaultResolveRequest: Codable, Equatable, Sendable {
    public enum Rendition: String, Codable, Sendable { case original, preview, proxy }
    public var clipId: String
    public var sha256: String?
    public var rendition: Rendition?
    public var startSec: Double?
    public var endSec: Double?
    public init(clipId: String, sha256: String? = nil, rendition: Rendition? = nil, startSec: Double? = nil, endSec: Double? = nil) {
        self.clipId = clipId; self.sha256 = sha256; self.rendition = rendition; self.startSec = startSec; self.endSec = endSec
    }
}

public struct VaultExportRequest: Codable, Equatable, Sendable {
    public enum Codec: String, Codable, Sendable, CaseIterable { case passthrough, h264, prores422hq }
    /// Seconds; nil ends are the clip's own.
    public var start: Double?
    public var end: Double?
    /// Seconds added before and after, inside the clip.
    public var handles: Double?
    public var codec: Codec?
    public init(start: Double? = nil, end: Double? = nil, handles: Double? = nil, codec: Codec? = nil) {
        self.start = start; self.end = end; self.handles = handles; self.codec = codec
    }
}

/// Something the base does in the background (an export).
public struct VaultJob: Codable, Equatable, Sendable {
    public enum State: String, Codable, Sendable { case queued, running, done, failed }
    public struct Result: Codable, Equatable, Sendable {
        public var fileName: String
        public var bytes: Int64
        public var sha256: String
        public var contentType: String
        public var durationSec: Double?
        /// `/v1/jobs/{id}/result`.
        public var url: String
    }
    public var id: String
    public var kind: String
    public var clipId: String?
    public var state: State
    public var created: Date
    public var finished: Date?
    public var request: VaultExportRequest?
    public var problem: String?
    public var result: Result?
}

public struct VaultUsageRequest: Codable, Equatable, Sendable {
    public var project: String
    public var at: Date?
    public var videoId: String?
    public var segmentId: String?
    public var segmentTitle: String?
    /// "sent", "exported", "placed"…
    public var how: String?
    public init(project: String, at: Date? = nil, videoId: String? = nil, segmentId: String? = nil, segmentTitle: String? = nil, how: String? = nil) {
        self.project = project; self.at = at; self.videoId = videoId; self.segmentId = segmentId; self.segmentTitle = segmentTitle; self.how = how
    }
}

public struct VaultUsageResult: Codable, Equatable, Sendable {
    public var clipId: String
    public var uses: Int
    public var rev: Int?
}

/// An agent's or app's suggestion. Goes into FindGood's review list; never changes the clip's review, rating or tags.
public struct VaultSuggestion: Codable, Equatable, Sendable {
    public var addTags: [String]?
    public var removeTags: [String]?
    /// `keep` or `reject`.
    public var review: String?
    /// 1…5.
    public var rating: Int?
    public var note: String?
    /// Who suggests it, when not the token's name ("CutGood Director").
    public var by: String?
    public init(addTags: [String]? = nil, removeTags: [String]? = nil, review: String? = nil, rating: Int? = nil, note: String? = nil, by: String? = nil) {
        self.addTags = addTags; self.removeTags = removeTags; self.review = review; self.rating = rating; self.note = note; self.by = by
    }
}

/// One line of `.findgood/suggestions.jsonl`.
public struct VaultSuggestionEntry: Codable, Equatable, Sendable {
    public var schema = "findgood.suggestion.v1"
    public var id: String
    public var clipId: String
    public var at: Date
    /// The token's name.
    public var from: String
    public var suggestion: VaultSuggestion
}

public struct VaultSuggestResult: Codable, Equatable, Sendable {
    public var id: String
    public var clipId: String
    public var queued: Bool
}

public struct VaultChange: Codable, Equatable, Sendable {
    /// The library's revision of the record (`ClipRecord.rev`); 0 for one from before the base counted.
    public var rev: Int
    /// When the base saved it.
    public var at: Date
    public var libraryId: String
    public var clipId: String
    /// `changed`, or `added` for a record from before the base counted revisions.
    public var what: String
    /// The whole record (catalogue fields too: `rev`, `sha256`, `locations`), when asked for with `detail=1`.
    public var record: ClipRecord?

    public init(rev: Int, at: Date, libraryId: String, clipId: String, what: String, record: ClipRecord? = nil) {
        self.rev = rev; self.at = at; self.libraryId = libraryId; self.clipId = clipId; self.what = what; self.record = record
    }
}

public struct VaultChanges: Codable, Equatable, Sendable {
    public var since: Int
    /// Ask with `since` this next time (and `after`, when there's more).
    public var rev: Int
    public var changes: [VaultChange]
    /// More waiting: ask again with `since` = `rev` and `after`.
    public var more: Bool
    /// With `more`: where this answer stopped within revision `rev` (`<libraryId>/<clipId>`).
    public var after: String?

    public init(since: Int, rev: Int, changes: [VaultChange], more: Bool, after: String? = nil) {
        self.since = since; self.rev = rev; self.changes = changes; self.more = more; self.after = after
    }
}

/// Where found footage came from, sent with an intake.
public struct VaultIntakeProvenance: Codable, Equatable, Sendable {
    /// The file's name as it should be kept (`Publisher - Title [id].mp4`); its extension says what it is.
    public var fileName: String
    public var url: String?
    public var publisher: String?
    public var channel: String?
    public var title: String?
    public var published: String?
    public var credit: String?
    public var notes: String?
    /// The project or app it was found for (`PilotGood`).
    public var project: String?
    /// The library (id, name) to file into; the Overlay library when nil.
    public var library: String?
    public init(fileName: String, url: String? = nil, publisher: String? = nil, channel: String? = nil, title: String? = nil, published: String? = nil,
                credit: String? = nil, notes: String? = nil, project: String? = nil, library: String? = nil) {
        self.fileName = fileName; self.url = url; self.publisher = publisher; self.channel = channel; self.title = title
        self.published = published; self.credit = credit; self.notes = notes; self.project = project; self.library = library
    }
}

public struct VaultIntakeResult: Codable, Equatable, Sendable {
    public var clipId: String
    public var sha256: String
    public var bytes: Int64
    public var libraryId: String
    public var path: String
    /// The same bytes were already there: nothing new was written.
    public var existed: Bool
}

/// `POST /v1/pair`.
public struct VaultPairRequest: Codable, Equatable, Sendable {
    public var code: String
    public var deviceName: String?
    public init(code: String, deviceName: String? = nil) { self.code = code; self.deviceName = deviceName }
}

public struct VaultPairResult: Codable, Equatable, Sendable {
    public var token: String
    public var tokenId: String
    public var name: String
    public var scopes: [VaultScope]
    public var base: String
}

// MARK: - Handlers other parts provide

/// `POST /v1/uploads`: one file of a trip on its way to the base (`TransferJob` on the sending side).
public struct VaultUploadStart: Codable, Equatable, Sendable {
    public var batchId: String
    public var bundleId: String
    public var libraryId: String
    /// Where it goes under the master root.
    public var destinationPath: String
    /// As sent (the trip SSD's relative path).
    public var sentPath: String?
    public var bytes: Int64
    public var sha256: String?
    public var chunkSize: Int
    public var fromDevice: String?
    public init(batchId: String, bundleId: String, libraryId: String, destinationPath: String, sentPath: String? = nil, bytes: Int64,
                sha256: String? = nil, chunkSize: Int = 64 << 20, fromDevice: String? = nil) {
        self.batchId = batchId; self.bundleId = bundleId; self.libraryId = libraryId; self.destinationPath = destinationPath; self.sentPath = sentPath
        self.bytes = bytes; self.sha256 = sha256; self.chunkSize = chunkSize; self.fromDevice = fromDevice
    }
}

public struct VaultUploadStatus: Codable, Equatable, Sendable {
    public var id: String
    public var state: TransferJob.State
    public var bytes: Int64
    public var chunkSize: Int
    public var chunksDone: [Int]
    public var problem: String?
    /// Once the batch is filed and checked.
    public var receipt: ArrivalReceipt?
    public init(id: String, state: TransferJob.State, bytes: Int64, chunkSize: Int, chunksDone: [Int] = [], problem: String? = nil, receipt: ArrivalReceipt? = nil) {
        self.id = id; self.state = state; self.bytes = bytes; self.chunkSize = chunkSize; self.chunksDone = chunksDone; self.problem = problem; self.receipt = receipt
    }
}

/// Takes trip uploads (the ingest part implements it). A chunk arrives as a file whose SHA-256 the server has already
/// checked against `X-Chunk-SHA256`.
public protocol UploadReceiving: Sendable {
    func start(_ request: VaultUploadStart, from token: VaultTokens.Token) async throws -> VaultUploadStatus
    func receiveChunk(upload: String, index: Int, file: URL, sha256: String) async throws -> VaultUploadStatus
    func finish(upload: String) async throws -> VaultUploadStatus
    func status(upload: String) async throws -> VaultUploadStatus
}

public extension UploadReceiving {
    func start(_ request: VaultUploadStart, from token: VaultTokens.Token) async throws -> VaultUploadStatus { throw VaultError.notYet() }
    func receiveChunk(upload: String, index: Int, file: URL, sha256: String) async throws -> VaultUploadStatus { throw VaultError.notYet() }
    func finish(upload: String) async throws -> VaultUploadStatus { throw VaultError.notYet() }
    func status(upload: String) async throws -> VaultUploadStatus { throw VaultError.notYet() }
}

/// `POST /v1/journal`.
public struct VaultJournalBatch: Codable, Equatable, Sendable {
    public var deviceId: String
    public var entries: [JournalEntry]
    /// The mirror's own location (`VaultLocation.id`), so a rename on it changes only its path.
    public var locationId: String?
    public init(deviceId: String, entries: [JournalEntry], locationId: String? = nil) {
        self.deviceId = deviceId; self.entries = entries; self.locationId = locationId
    }
}

public struct VaultJournalResult: Codable, Equatable, Sendable {
    /// The last `seq` taken (the mirror can drop its lines up to it).
    public var appliedThrough: Int
    /// Entries set aside for Simon (`Needs a look`), by `seq`.
    public var needsALook: [Int]
    /// The base's revision after applying them (the newest of the libraries the entries were for).
    public var rev: Int
    /// Entries newly applied, by `seq`.
    public var applied: [Int]?
    /// Entries refused, with why (an eviction of the only copy, a clip the base doesn't have).
    public var refused: [RefusedEntry]?
    public init(appliedThrough: Int, needsALook: [Int] = [], rev: Int, applied: [Int]? = nil, refused: [RefusedEntry]? = nil) {
        self.appliedThrough = appliedThrough; self.needsALook = needsALook; self.rev = rev; self.applied = applied; self.refused = refused
    }
}

/// Applies a mirror's journal (the mirror part implements it).
public protocol JournalApplying: Sendable {
    func apply(_ batch: VaultJournalBatch, from token: VaultTokens.Token) async throws -> VaultJournalResult
}

public extension JournalApplying {
    func apply(_ batch: VaultJournalBatch, from token: VaultTokens.Token) async throws -> VaultJournalResult { throw VaultError.notYet() }
}

/// Says how the Drive backup is going (the backup part implements it).
public protocol BackupReporting: Sendable {
    func backupStatus() async throws -> [BackupStatus]
}

public extension BackupReporting {
    func backupStatus() async throws -> [BackupStatus] { throw VaultError.notYet() }
}

/// Makes or finds a browse copy of a clip. Nil: serve the original.
public protocol PreviewMaking: Sendable {
    func preview(for record: ClipRecord, original: URL, in library: Library) async -> URL?
}
