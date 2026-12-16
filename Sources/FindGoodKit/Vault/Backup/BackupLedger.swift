import Foundation
import Darwin

/// Cached full-file SHA-256 of a local file, keyed by path + size + modified timestamp.
public struct CachedLocalHash: Codable, Equatable, Sendable {
    public var relativePath: String
    public var byteSize: Int64
    public var modifiedEpoch: Double
    public var sha256: String

    public init(relativePath: String, byteSize: Int64, modifiedEpoch: Double, sha256: String) {
        self.relativePath = relativePath
        self.byteSize = byteSize
        self.modifiedEpoch = modifiedEpoch
        self.sha256 = sha256
    }

    public func matches(byteSize: Int64, modified: Date) -> Bool {
        self.byteSize == byteSize && abs(self.modifiedEpoch - modified.timeIntervalSince1970) < 0.001
    }
}

/// One file tracked by the backup ledger (clips, sidecars, LRVs, photos — everything in the backed-up folders).
public struct BackupLedgerEntry: Codable, Equatable, Sendable {
    public enum State: String, Codable, Sendable {
        case pending
        case verified
        case hashMismatch
        case failed
    }

    public var relativePath: String
    public var bytes: Int64
    public var localSha256: String?
    public var remoteSha256: String?
    public var remoteId: String?
    public var verifiedAt: Date?
    public var state: State
    /// Set when this file matches a FindGood `ClipRecord`'s `source.relativePath`.
    public var clipId: String?
    /// Verified `ClipLocation` for the clip (`BackupCatalogue` saves it onto the `ClipRecord`).
    public var clipLocation: ClipLocation?
    /// Plain-English problem when `state` is `.hashMismatch` or `.failed`.
    public var problem: String?
    public var updatedAt: Date

    public init(
        relativePath: String,
        bytes: Int64,
        localSha256: String? = nil,
        remoteSha256: String? = nil,
        remoteId: String? = nil,
        verifiedAt: Date? = nil,
        state: State = .pending,
        clipId: String? = nil,
        clipLocation: ClipLocation? = nil,
        problem: String? = nil,
        updatedAt: Date = Date()
    ) {
        self.relativePath = relativePath
        self.bytes = bytes
        self.localSha256 = localSha256
        self.remoteSha256 = remoteSha256
        self.remoteId = remoteId
        self.verifiedAt = verifiedAt
        self.state = state
        self.clipId = clipId
        self.clipLocation = clipLocation
        self.problem = problem
        self.updatedAt = updatedAt
    }

    public var isVerified: Bool {
        state == .verified && verifiedAt != nil && localSha256 != nil && remoteSha256 != nil
            && localSha256?.lowercased() == remoteSha256?.lowercased()
    }
}

/// One completed upload timed for rolling 24-hour budget tracking and speed estimation.
public struct BackupTransferSample: Codable, Equatable, Sendable {
    public var at: Date
    public var bytes: Int64
    public var durationSeconds: Double

    public init(at: Date, bytes: Int64, durationSeconds: Double) {
        self.at = at
        self.bytes = bytes
        self.durationSeconds = durationSeconds
    }
}

/// Persistent backup state kept under `<master>/.findgood/backup/ledger.json`.
public struct BackupLedger: Codable, Equatable, Sendable {
    public static let currentSchema = "findgood.backup.ledger.v1"

    public var schema: String
    public var locationId: String
    public var remote: String
    /// The master folder backed up (so a ledger is found again for the same master and remote).
    public var masterRoot: String?
    public var folders: [String]
    public var paused: Bool
    /// When Google's daily upload limit is hit, we pause automatically until this time.
    public var limitCooldownUntil: Date?
    public var lastProblem: String?
    /// Cached local SHA-256 hashes keyed by relative path.
    public var localHashes: [String: CachedLocalHash]
    /// Every tracked file keyed by relative path (FindGood clips plus sidecars, LRVs, photos).
    public var entries: [String: BackupLedgerEntry]
    /// Completed uploads kept for the rolling 24-hour byte budget.
    public var transfers: [BackupTransferSample]
    /// Last measured upload speed (bytes/sec), kept even after the 24h rolling window empties.
    public var measuredBytesPerSecond: Double?
    public var updatedAt: Date

    public init(
        locationId: String = VaultID.make("loc"),
        remote: String = "",
        folders: [String] = ["RawFootage"],
        paused: Bool = false,
        limitCooldownUntil: Date? = nil,
        lastProblem: String? = nil,
        localHashes: [String: CachedLocalHash] = [:],
        entries: [String: BackupLedgerEntry] = [:],
        transfers: [BackupTransferSample] = [],
        measuredBytesPerSecond: Double? = nil,
        updatedAt: Date = Date()
    ) {
        self.schema = Self.currentSchema
        self.locationId = locationId
        self.remote = remote
        self.folders = folders
        self.paused = paused
        self.limitCooldownUntil = limitCooldownUntil
        self.lastProblem = lastProblem
        self.localHashes = localHashes
        self.entries = entries
        self.transfers = transfers
        self.measuredBytesPerSecond = measuredBytesPerSecond
        self.updatedAt = updatedAt
    }

    /// Bytes sent within the rolling window ending at `now` (default 24 hours).
    public func bytesSent(inLast seconds: TimeInterval = 86_400, before now: Date) -> Int64 {
        let cutoff = now.addingTimeInterval(-seconds)
        return transfers.reduce(Int64(0)) { sum, sample in
            sample.at > cutoff && sample.at <= now ? sum + sample.bytes : sum
        }
    }

    /// When the rolling window has room for `bytes` again under `budget`: the moment enough of the window's uploads
    /// have aged out of it. Nil when there is room now, or never (`bytes` alone is over the budget).
    public func budgetRoom(for bytes: Int64, budget: Int64, window: TimeInterval = 86_400, now: Date) -> Date? {
        guard bytes <= budget else { return nil }
        var sent = bytesSent(inLast: window, before: now)
        guard sent + bytes > budget else { return nil }
        let cutoff = now.addingTimeInterval(-window)
        for sample in transfers.filter({ $0.at > cutoff && $0.at <= now }).sorted(by: { $0.at < $1.at }) {
            sent -= sample.bytes
            if sent + bytes <= budget { return sample.at.addingTimeInterval(window) }
        }
        return now.addingTimeInterval(window)
    }

    /// Records a completed upload, updates the rolling speed estimate, and prunes samples older than 7 days.
    public mutating func recordTransfer(bytes: Int64, durationSeconds: Double, at now: Date) {
        if bytes > 0 {
            transfers.append(BackupTransferSample(at: now, bytes: bytes, durationSeconds: max(0.001, durationSeconds)))
        }
        let keepAfter = now.addingTimeInterval(-7 * 86_400)
        transfers.removeAll { $0.at < keepAfter }

        // Compute recent upload speed from up to the last 20 positive-duration samples.
        let recent = transfers.suffix(20).filter { $0.bytes > 0 && $0.durationSeconds > 0 }
        let totalBytes = recent.reduce(Int64(0)) { $0 + $1.bytes }
        let totalSeconds = recent.reduce(0.0) { $0 + $1.durationSeconds }
        if totalBytes > 0, totalSeconds > 0 {
            measuredBytesPerSecond = Double(totalBytes) / totalSeconds
        }
        updatedAt = now
    }

    /// Returns cached SHA-256 when size and mtime match, otherwise streams the file once and caches it.
    public mutating func cachedOrComputeHash(
        relativePath: String,
        fileURL: URL,
        byteSize: Int64,
        modified: Date
    ) throws -> String {
        if let cached = localHashes[relativePath], cached.matches(byteSize: byteSize, modified: modified) {
            return cached.sha256
        }
        let digest = try BackupHash.sha256(of: fileURL)
        localHashes[relativePath] = CachedLocalHash(
            relativePath: relativePath,
            byteSize: byteSize,
            modifiedEpoch: modified.timeIntervalSince1970,
            sha256: digest
        )
        return digest
    }

    /// All verified `ClipLocation` values currently recorded in the ledger, keyed by clip id.
    public var verifiedClipLocations: [String: ClipLocation] {
        var result: [String: ClipLocation] = [:]
        for entry in entries.values where entry.isVerified {
            if let clipId = entry.clipId, let loc = entry.clipLocation, loc.isVerifiedOriginal {
                result[clipId] = loc
            }
        }
        return result
    }
}

/// Atomic persistence for `.findgood/backup/` (ledger, plan, status).
/// Where a Drive backup keeps its ledger, plan and status: the home base's own state folder,
/// `Application Support/FindGood/HomeBase/backup/<location id>/`. Never on the master: the RAID is only ever added to.
public struct BackupLedgerStore: Sendable {
    public let backupDirectory: URL

    public init(directory: URL) {
        backupDirectory = directory.standardizedFileURL
    }

    /// The Drive location this store is for, when its folder is named by one (`backup/<location id>/`).
    public var locationId: String? {
        VaultID.isValid(backupDirectory.lastPathComponent, prefix: "loc") ? backupDirectory.lastPathComponent : nil
    }

    /// Where an older FindGood kept the ledger, on the master itself (`<master>/.findgood/backup/`). Only read, once,
    /// to carry it over; FindGood never writes there.
    public static func oldDirectory(masterRoot: URL) -> URL {
        masterRoot.standardizedFileURL.appendingPathComponent(".findgood", isDirectory: true).appendingPathComponent("backup", isDirectory: true)
    }

    /// The store for backing `masterRoot` up to `remote`: the Drive location's folder (`locationId`), else the one
    /// already kept for that master and remote, else a new location's. A ledger left on the master by an older FindGood
    /// is copied over the first time (the master's copy is left as it is). Returns the store and the location's id.
    public static func locate(masterRoot: URL, remote: String?, locationId: String?, stateFolder: URL) -> (store: BackupLedgerStore, locationId: String) {
        let folder = stateFolder.appendingPathComponent("backup", isDirectory: true)
        let master = masterRoot.standardizedFileURL.path
        let old = BackupLedgerStore(directory: oldDirectory(masterRoot: masterRoot))
        let oldLedger = old.loadLedger()
        var id = locationId.flatMap { VaultID.isValid($0, prefix: "loc") ? $0 : nil }
        if id == nil {
            // One kept here already for this master (and remote, when given).
            // The folder's name is the location's id.
            id = ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [])
                .filter { VaultID.isValid($0.lastPathComponent, prefix: "loc") }
                .sorted { $0.lastPathComponent < $1.lastPathComponent }
                .first { url in
                    guard let ledger = BackupLedgerStore(directory: url).loadLedger() else { return false }
                    return ledger.masterRoot == master && (remote == nil || remote == ledger.remote)
                }?.lastPathComponent
        }
        if id == nil, let oldLedger, VaultID.isValid(oldLedger.locationId, prefix: "loc"), remote == nil || remote == oldLedger.remote {
            id = oldLedger.locationId
        }
        let resolved = id ?? VaultID.make("loc")
        let store = BackupLedgerStore(directory: folder.appendingPathComponent(resolved, isDirectory: true))
        if store.loadLedger() == nil, var carried = oldLedger, remote == nil || remote == carried.remote {
            carried.locationId = resolved
            carried.masterRoot = master
            try? store.saveLedger(carried)
            if let plan = old.loadPlan() { try? store.savePlan(plan) }
            if var status = old.loadStatus() {
                status.locationId = resolved
                try? store.saveStatus(status)
            }
        }
        return (store, resolved)
    }

    public var ledgerURL: URL { backupDirectory.appendingPathComponent("ledger.json") }
    public var planURL: URL { backupDirectory.appendingPathComponent("plan.json") }
    public var statusURL: URL { backupDirectory.appendingPathComponent("status.json") }
    public var runLockURL: URL { backupDirectory.appendingPathComponent("run.lock") }

    /// Exclusive cross-process run lock held for the duration of a single `DriveBackup.run(...)`.
    public final class RunLock: @unchecked Sendable {
        private let lock = NSLock()
        private var fd: Int32

        fileprivate init(fd: Int32) { self.fd = fd }

        public func release() {
            lock.lock()
            let current = fd
            fd = -1
            lock.unlock()
            if current >= 0 {
                _ = flock(current, LOCK_UN)
                Darwin.close(current)
            }
        }

        deinit { release() }
    }

    /// Tries to acquire the non-blocking exclusive `flock` for a backup run on this Drive location.
    /// Returns `nil` when another run (in this process or another, e.g. app + CLI) already holds it. A lock held only
    /// for a moment (`isRunLockHeld` probing it for the status line) is waited out: it tries again for up to
    /// `patience` before saying another run has it, so a page refresh never makes a run say "already running".
    public func tryAcquireRunLock(patience: TimeInterval = 0.25) throws -> RunLock? {
        try FileManager.default.createDirectory(at: backupDirectory, withIntermediateDirectories: true)
        let fd = Darwin.open(runLockURL.path, O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else {
            throw FindGoodError.invalid("FindGood couldn't open \(runLockURL.path) to lock the backup.")
        }
        let giveUp = Date().addingTimeInterval(patience)
        while flock(fd, LOCK_EX | LOCK_NB) != 0 {
            let err = errno
            if err == EINTR { continue }
            if (err == EWOULDBLOCK || err == EAGAIN) && Date() < giveUp {
                usleep(10_000)
                continue
            }
            Darwin.close(fd)
            if err == EWOULDBLOCK || err == EAGAIN { return nil }
            throw FindGoodError.invalid("FindGood couldn't lock \(runLockURL.path).")
        }
        return RunLock(fd: fd)
    }

    /// True when any process currently holds the backup run lock for this Drive location. Probes with a shared lock
    /// for an instant (a run's `tryAcquireRunLock` waits that out).
    public func isRunLockHeld() -> Bool {
        guard FileManager.default.fileExists(atPath: runLockURL.path) else { return false }
        let fd = Darwin.open(runLockURL.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { return false }
        defer { Darwin.close(fd) }
        while flock(fd, LOCK_SH | LOCK_NB) != 0 {
            if errno == EINTR { continue }
            return errno == EWOULDBLOCK || errno == EAGAIN
        }
        _ = flock(fd, LOCK_UN)
        return false
    }

    public func loadLedger() -> BackupLedger? {
        guard let data = try? Data(contentsOf: ledgerURL) else { return nil }
        return try? Self.decoder.decode(BackupLedger.self, from: data)
    }

    public func saveLedger(_ ledger: BackupLedger) throws {
        let data = try Self.encoder.encode(ledger)
        try Self.writeAtomically(data, to: ledgerURL)
    }

    /// Runs `body` while holding an exclusive cross-process `flock` on `backupDirectory`.
    public func withLock<T>(_ body: () throws -> T) throws -> T {
        try FileManager.default.createDirectory(at: backupDirectory, withIntermediateDirectories: true)
        let fd = Darwin.open(backupDirectory.path, O_RDONLY | O_CLOEXEC)
        guard fd >= 0 else { throw FindGoodError.unreadable(backupDirectory.path) }
        defer { Darwin.close(fd) }
        while flock(fd, LOCK_EX) != 0 {
            guard errno == EINTR else {
                throw FindGoodError.invalid("FindGood couldn't lock \(backupDirectory.path).")
            }
        }
        defer { flock(fd, LOCK_UN) }
        return try body()
    }

    /// Saves `ledger` under the directory lock, preserving `paused = true` if another process paused concurrently.
    public func saveLedgerPreservingPause(_ ledger: inout BackupLedger) throws {
        try withLock {
            if let onDisk = loadLedger(), onDisk.paused {
                ledger.paused = true
            }
            try saveLedger(ledger)
        }
    }

    public func loadPlan() -> BackupPlan? {
        guard let data = try? Data(contentsOf: planURL) else { return nil }
        return try? Self.decoder.decode(BackupPlan.self, from: data)
    }

    public func savePlan(_ plan: BackupPlan) throws {
        let data = try Self.encoder.encode(plan)
        try Self.writeAtomically(data, to: planURL)
    }

    public func loadStatus() -> BackupStatus? {
        guard let data = try? Data(contentsOf: statusURL) else { return nil }
        return try? Self.decoder.decode(BackupStatus.self, from: data)
    }

    public func saveStatus(_ status: BackupStatus) throws {
        let data = try Self.encoder.encode(status)
        try Self.writeAtomically(data, to: statusURL)
    }

    static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()

    static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()

    static func writeAtomically(_ data: Data, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
    }
}
