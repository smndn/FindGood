import Foundation

// The shapes the vault is built on (docs/VAULT.md). Every part of the vault (identity, the home base service, mirror
// sync, ingest, Drive backup, the app's pages) codes against these. Change them together with docs/VAULT.md.

// MARK: - Identity

/// Who a library belongs to: a Good Junk organisation when signed in (its id), otherwise just a name.
public struct OrgRef: Codable, Equatable, Hashable, Sendable {
    public var id: String?
    public var name: String
    public init(id: String? = nil, name: String) { self.id = id; self.name = name }
}

/// Permanent ids: `lib_…`, `loc_…`, `dev_…`, `bat_…`, `job_…`. Lowercase base32 (RFC 4648 alphabet, no padding) of
/// 16 random bytes, so 26 characters after the prefix. Never derived from a name, never changed.
public enum VaultID {
    public static func make(_ prefix: String) -> String {
        var bytes = [UInt8](repeating: 0, count: 16)
        for i in bytes.indices { bytes[i] = UInt8.random(in: 0...255) }
        return prefix + "_" + base32(bytes)
    }

    public static func isValid(_ id: String, prefix: String) -> Bool {
        guard id.hasPrefix(prefix + "_") else { return false }
        let body = id.dropFirst(prefix.count + 1)
        return body.count == 26 && body.allSatisfy { "abcdefghijklmnopqrstuvwxyz234567".contains($0) }
    }

    static func base32(_ bytes: [UInt8]) -> String {
        let alphabet = Array("abcdefghijklmnopqrstuvwxyz234567")
        var out = "", buffer = 0, bits = 0
        for byte in bytes {
            buffer = (buffer << 8) | Int(byte); bits += 8
            while bits >= 5 { out.append(alphabet[(buffer >> (bits - 5)) & 31]); bits -= 5 }
        }
        if bits > 0 { out.append(alphabet[(buffer << (5 - bits)) & 31]) }
        return out
    }
}

/// This Mac, as the vault knows it: one per Mac, kept in FindGood's Application Support.
public struct VaultDevice: Codable, Equatable, Sendable {
    public var id: String
    public var name: String
    public var isHomeBase: Bool
    public init(id: String = VaultID.make("dev"), name: String, isHomeBase: Bool = false) {
        self.id = id; self.name = name; self.isHomeBase = isHomeBase
    }
}

// MARK: - Locations

/// A place a library's files sit: the master (the RAID), a mirror (the travel SSD), a backup (Google Drive), or the
/// home base reached over the network. Kept in `.findgood/locations.json`.
public struct VaultLocation: Codable, Equatable, Identifiable, Sendable {
    public enum Kind: String, Codable, Sendable { case volume, googleDrive, base, remote }
    public enum Role: String, Codable, Sendable { case master, mirror, backup }

    public var id: String
    /// As Simon sees it: "LocalRAID", "Travel SSD", "Google Drive".
    public var name: String
    public var kind: Kind
    public var role: Role
    /// `volume`: the folder clips' relative paths start from (`/Volumes/LocalRAID/FlightFormula/RawFootage`).
    /// `googleDrive`: the rclone remote and folder (`gdrive:FlightFormula/RawFootage`). `base`/`remote`: unused.
    public var root: String?
    /// `volume`: the volume's UUID, so the drive is found however it mounts.
    public var volumeUUID: String?
    /// `base`/`remote`: where to reach it (`http://studio.tailnet:7788`), LAN first when known.
    public var addresses: [String]?
    /// FindGood only adds files here (the RAID master: ingest files new trips in, nothing else is written).
    public var addOnly: Bool

    public init(id: String = VaultID.make("loc"), name: String, kind: Kind, role: Role, root: String? = nil,
                volumeUUID: String? = nil, addresses: [String]? = nil, addOnly: Bool = false) {
        self.id = id; self.name = name; self.kind = kind; self.role = role; self.root = root
        self.volumeUUID = volumeUUID; self.addresses = addresses; self.addOnly = addOnly
    }
}

/// `.findgood/locations.json`.
public struct LocationRegistry: Codable, Equatable, Sendable {
    public static let currentSchema = "findgood.locations.v1"
    public var schema: String
    public var locations: [VaultLocation]
    public init(locations: [VaultLocation] = []) { schema = Self.currentSchema; self.locations = locations }
}

/// One place a clip's bytes are (catalogue only, never in a sidecar beside media).
public struct ClipLocation: Codable, Equatable, Sendable {
    public enum Role: String, Codable, Sendable { case original, proxy, sheet }
    /// `VaultLocation.id`.
    public var at: String
    /// From the location's root; nil when it is the record's `source.relativePath`.
    public var path: String?
    public var role: Role
    /// Full-file SHA-256, hex, of the bytes at this location, when checked.
    public var sha256: String?
    public var bytes: Int64?
    /// When the bytes there were last read and matched `sha256`. A copy without it doesn't count as a copy.
    public var verified: Date?
    /// For `googleDrive`: the Drive file id, when known.
    public var remoteId: String?

    public init(at: String, path: String? = nil, role: Role = .original, sha256: String? = nil, bytes: Int64? = nil,
                verified: Date? = nil, remoteId: String? = nil) {
        self.at = at; self.path = path; self.role = role; self.sha256 = sha256; self.bytes = bytes
        self.verified = verified; self.remoteId = remoteId
    }

    public var isVerifiedOriginal: Bool { role == .original && verified != nil && sha256 != nil }
}

// MARK: - Routes

/// One way to get a clip's bytes onto this Mac right now.
public struct VaultRoute: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable { case local, base, drive }
    public var kind: Kind
    public var locationId: String
    /// `local`: the file. `base`: the API address. `drive`: the remote path.
    public var address: String
    /// Whether this route can send just a section (`base` can; `drive` sends whole files).
    public var canSendSection: Bool
    /// Bytes to move for what was asked (the section, or the whole file).
    public var bytes: Int64
    /// From recent measured speed on this route; nil when never measured.
    public var estimatedSeconds: Double?
    public init(kind: Kind, locationId: String, address: String, canSendSection: Bool, bytes: Int64, estimatedSeconds: Double? = nil) {
        self.kind = kind; self.locationId = locationId; self.address = address
        self.canSendSection = canSendSection; self.bytes = bytes; self.estimatedSeconds = estimatedSeconds
    }
}

/// Every route for a clip, fastest first, or why there is none.
public struct RouteChoice: Codable, Equatable, Sendable {
    public var clipId: String
    public var routes: [VaultRoute]
    /// Plain words when `routes` is empty: "On LocalRAID, which is off, and not on Google Drive yet."
    public var unavailable: String?
    public init(clipId: String, routes: [VaultRoute], unavailable: String? = nil) {
        self.clipId = clipId; self.routes = routes; self.unavailable = unavailable
    }
}

// MARK: - Mirror sync

/// A hybrid logical clock stamp: wall time in ms, then a counter, then the device, so stamps from two Macs order.
public struct VaultStamp: Codable, Comparable, Hashable, Sendable {
    public var ms: Int64
    public var counter: Int
    public var device: String
    public init(ms: Int64, counter: Int, device: String) { self.ms = ms; self.counter = counter; self.device = device }
    public static func < (a: VaultStamp, b: VaultStamp) -> Bool {
        (a.ms, a.counter, a.device) < (b.ms, b.counter, b.device)
    }
}

/// One change made on a mirror, appended to `.findgood/journal/<deviceId>.jsonl`.
public struct JournalEntry: Codable, Equatable, Sendable {
    public enum Op: Codable, Equatable, Sendable {
        case setReview(decision: String?)          // "keep", "reject", nil = undo
        case setRating(Int?)
        case addTags([String])
        case removeTags([String])
        case renameLocal(from: String, to: String) // relative paths on this mirror
        case evictLocal(locationId: String)
        case requestDelete(reason: String?)
        case addClip(ClipLocation)                 // a clip that arrived on this mirror first
    }
    public var seq: Int
    public var stamp: VaultStamp
    public var libraryId: String
    public var clipId: String
    /// The base revision of the record this change was made against (nil for a new clip).
    public var baseRev: Int?
    public var op: Op
    public init(seq: Int, stamp: VaultStamp, libraryId: String, clipId: String, baseRev: Int?, op: Op) {
        self.seq = seq; self.stamp = stamp; self.libraryId = libraryId; self.clipId = clipId; self.baseRev = baseRev; self.op = op
    }
}

/// What a mirror keeps on its drive.
public struct MirrorRule: Codable, Equatable, Sendable {
    public var libraryId: String
    /// A search the app understands (words and filter chips), e.g. "-talking quality:3+"; empty = every kept clip.
    public var query: String
    public var trips: [String]
    public var includeTimelapses: Bool
    /// Stop adding files past this many bytes on the drive.
    public var budgetBytes: Int64?
    public init(libraryId: String, query: String = "", trips: [String] = [], includeTimelapses: Bool = true, budgetBytes: Int64? = nil) {
        self.libraryId = libraryId; self.query = query; self.trips = trips; self.includeTimelapses = includeTimelapses; self.budgetBytes = budgetBytes
    }
}

// MARK: - Ingest

/// Files that belong together and arrive, are verified and are cleared as one.
public struct CaptureBundle: Codable, Equatable, Identifiable, Sendable {
    public enum Kind: String, Codable, Sendable { case single, insta360, dji, iphone, withSidecar }
    public struct Member: Codable, Equatable, Sendable {
        public enum Role: String, Codable, Sendable { case primary, lens, preview, telemetry, sidecar, photo }
        public var relativePath: String
        public var role: Role
        public var bytes: Int64
        public var sha256: String?
        public init(relativePath: String, role: Role, bytes: Int64, sha256: String? = nil) {
            self.relativePath = relativePath; self.role = role; self.bytes = bytes; self.sha256 = sha256
        }
    }
    /// Stable for the same files: the primary member's relative path.
    public var id: String
    public var kind: Kind
    public var members: [Member]
    public var bytes: Int64 { members.reduce(0) { $0 + $1.bytes } }
    public init(id: String, kind: Kind, members: [Member]) { self.id = id; self.kind = kind; self.members = members }
}

/// One file on its way to the base.
public struct TransferJob: Codable, Equatable, Identifiable, Sendable {
    public enum State: String, Codable, Sendable { case waiting, sending, paused, checking, arrived, failed }
    public var id: String
    public var batchId: String
    public var bundleId: String
    /// Where it is on this Mac (the trip SSD).
    public var sourcePath: String
    /// Where it goes under the master root (`MAY-26/BOM-KUL-ADL/X4/VID_….insv`).
    public var destinationPath: String
    public var bytes: Int64
    public var sha256: String?
    public var chunkSize: Int
    /// Chunks the base has confirmed (each by its own SHA-256).
    public var chunksDone: [Int]
    public var state: State
    public var problem: String?
    /// When the file on the trip drive last changed (seconds since 1970, from the file system) as its `sha256` was worked
    /// out: Safe to clear needs it unchanged since.
    public var sourceModified: Double?
    public init(id: String = VaultID.make("xfr"), batchId: String, bundleId: String, sourcePath: String, destinationPath: String,
                bytes: Int64, sha256: String? = nil, chunkSize: Int = 64 << 20, chunksDone: [Int] = [], state: State = .waiting, problem: String? = nil,
                sourceModified: Double? = nil) {
        self.id = id; self.batchId = batchId; self.bundleId = bundleId; self.sourcePath = sourcePath
        self.destinationPath = destinationPath; self.bytes = bytes; self.sha256 = sha256; self.chunkSize = chunkSize
        self.chunksDone = chunksDone; self.state = state; self.problem = problem; self.sourceModified = sourceModified
    }
    public var chunkCount: Int { bytes == 0 ? 1 : Int((bytes + Int64(chunkSize) - 1) / Int64(chunkSize)) }
}

/// What the base writes after filing a batch into the master, and sends back: proof that every file arrived whole.
/// `arrival.json` beside the batch, and `ARRIVAL.txt` for a person in Finder.
public struct ArrivalReceipt: Codable, Equatable, Sendable {
    public static let currentSchema = "findgood.arrival.v1"
    public struct File: Codable, Equatable, Sendable {
        /// As sent (the trip SSD's relative path).
        public var sentPath: String
        /// Where it was filed, from the master root.
        public var filedPath: String
        public var bytes: Int64
        public var sha256: String
        public init(sentPath: String, filedPath: String, bytes: Int64, sha256: String) {
            self.sentPath = sentPath; self.filedPath = filedPath; self.bytes = bytes; self.sha256 = sha256
        }
    }
    public var schema: String
    public var batchId: String
    public var libraryId: String
    public var locationId: String
    public var fromDevice: String
    public var files: [File]
    public var verifiedAt: Date
    /// HMAC-SHA256 (hex) over `canonicalData()` with the uploading token's key, put on by the base as it sends the
    /// receipt (`ArrivalReceipt.signed`). `ClearanceBook` keeps only receipts whose signature checks.
    public var signature: String?
    public init(batchId: String, libraryId: String, locationId: String, fromDevice: String, files: [File], verifiedAt: Date) {
        schema = Self.currentSchema; self.batchId = batchId; self.libraryId = libraryId; self.locationId = locationId
        self.fromDevice = fromDevice; self.files = files; self.verifiedAt = verifiedAt
    }
}

// MARK: - Backup

/// How far the Google Drive mirror has got.
public struct BackupStatus: Codable, Equatable, Sendable {
    public var locationId: String
    public var filesTotal: Int
    public var filesBackedUp: Int
    public var bytesTotal: Int64
    public var bytesBackedUp: Int64
    /// Bytes sent in the last 24 hours (Google allows 750 GB a day).
    public var bytesToday: Int64
    public var paused: Bool
    /// True only while a backup run is actually in progress for this Drive location.
    public var running: Bool
    public var lastProblem: String?
    public var updated: Date
    /// Recent measured upload speed in bytes per second; nil before any upload has been timed.
    public var bytesPerSecond: Double?
    /// Rough seconds left at the measured speed; nil when speed is unknown, 0 when caught up.
    public var estimatedSecondsRemaining: Double?
    /// Bytes uploaded so far in the active batch (before SHA-256 verification finishes); nil when idle.
    public var inFlightBytes: Int64?
    /// Relative path (or name) of the file currently being uploaded; nil when idle.
    public var currentFile: String?
    public init(locationId: String, filesTotal: Int = 0, filesBackedUp: Int = 0, bytesTotal: Int64 = 0, bytesBackedUp: Int64 = 0,
                bytesToday: Int64 = 0, paused: Bool = false, running: Bool = false, lastProblem: String? = nil, updated: Date = Date(),
                bytesPerSecond: Double? = nil, estimatedSecondsRemaining: Double? = nil,
                inFlightBytes: Int64? = nil, currentFile: String? = nil) {
        self.locationId = locationId; self.filesTotal = filesTotal; self.filesBackedUp = filesBackedUp; self.bytesTotal = bytesTotal
        self.bytesBackedUp = bytesBackedUp; self.bytesToday = bytesToday; self.paused = paused; self.running = running
        self.lastProblem = lastProblem; self.updated = updated
        self.bytesPerSecond = bytesPerSecond; self.estimatedSecondsRemaining = estimatedSecondsRemaining
        self.inFlightBytes = inFlightBytes; self.currentFile = currentFile
    }

    private enum CodingKeys: String, CodingKey {
        case locationId, filesTotal, filesBackedUp, bytesTotal, bytesBackedUp, bytesToday, paused, running, lastProblem, updated, bytesPerSecond, estimatedSecondsRemaining, inFlightBytes, currentFile
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        locationId = try c.decode(String.self, forKey: .locationId)
        filesTotal = try c.decodeIfPresent(Int.self, forKey: .filesTotal) ?? 0
        filesBackedUp = try c.decodeIfPresent(Int.self, forKey: .filesBackedUp) ?? 0
        bytesTotal = try c.decodeIfPresent(Int64.self, forKey: .bytesTotal) ?? 0
        bytesBackedUp = try c.decodeIfPresent(Int64.self, forKey: .bytesBackedUp) ?? 0
        bytesToday = try c.decodeIfPresent(Int64.self, forKey: .bytesToday) ?? 0
        paused = try c.decodeIfPresent(Bool.self, forKey: .paused) ?? false
        running = try c.decodeIfPresent(Bool.self, forKey: .running) ?? false
        lastProblem = try c.decodeIfPresent(String.self, forKey: .lastProblem)
        updated = try c.decodeIfPresent(Date.self, forKey: .updated) ?? Date()
        bytesPerSecond = try c.decodeIfPresent(Double.self, forKey: .bytesPerSecond)
        estimatedSecondsRemaining = try c.decodeIfPresent(Double.self, forKey: .estimatedSecondsRemaining)
        inFlightBytes = try c.decodeIfPresent(Int64.self, forKey: .inFlightBytes)
        currentFile = try c.decodeIfPresent(String.self, forKey: .currentFile)
    }
}
