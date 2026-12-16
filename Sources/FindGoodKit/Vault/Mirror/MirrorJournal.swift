import Foundation
import Darwin

/// Hybrid logical clock producing strictly monotonic `VaultStamp` values for one device,
/// even if the Mac's wall clock stays flat or jumps backwards.
public final class VaultClock: @unchecked Sendable {
    public let deviceId: String
    private let nowMs: @Sendable () -> Int64
    private let lock = NSLock()
    private var lastStamp: VaultStamp?

    public init(
        deviceId: String,
        initial: VaultStamp? = nil,
        nowMs: @escaping @Sendable () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1000) }
    ) {
        self.deviceId = deviceId
        self.lastStamp = initial
        self.nowMs = nowMs
    }

    /// The last stamp issued or observed, if any.
    public var current: VaultStamp? {
        lock.withLock { lastStamp }
    }

    /// Issues the next stamp, guaranteed strictly greater than every earlier stamp from this clock.
    public func tick() -> VaultStamp {
        lock.withLock {
            let physical = nowMs()
            let next: VaultStamp
            if let last = lastStamp {
                if physical > last.ms {
                    next = VaultStamp(ms: physical, counter: 0, device: deviceId)
                } else {
                    next = VaultStamp(ms: last.ms, counter: last.counter + 1, device: deviceId)
                }
            } else {
                next = VaultStamp(ms: physical, counter: 0, device: deviceId)
            }
            lastStamp = next
            return next
        }
    }

    /// Advances the clock past a stamp seen from another device (or a restored journal entry).
    @discardableResult
    public func observe(_ remote: VaultStamp) -> VaultStamp {
        lock.withLock {
            let physical = nowMs()
            let lastMs = lastStamp?.ms ?? Int64.min
            let lastCounter = lastStamp?.counter ?? 0
            let maxMs = max(physical, max(lastMs, remote.ms))
            let counter: Int
            if maxMs == lastMs && maxMs == remote.ms {
                counter = max(lastCounter, remote.counter) + 1
            } else if maxMs == lastMs {
                counter = lastCounter + 1
            } else if maxMs == remote.ms {
                counter = remote.counter + 1
            } else {
                counter = 0
            }
            let next = VaultStamp(ms: maxMs, counter: counter, device: deviceId)
            lastStamp = next
            return next
        }
    }

    /// Seeds the clock from an already-issued local stamp (when re-opening an existing journal).
    func restore(_ stamp: VaultStamp) {
        lock.withLock {
            if let last = lastStamp {
                if stamp > last { lastStamp = stamp }
            } else {
                lastStamp = stamp
            }
        }
    }
}

/// Tracks what sequence number the home base has confirmed for one mirror journal, and the journal's own id.
public struct JournalCursor: Codable, Equatable, Sendable {
    public var deviceId: String
    public var acknowledgedSeq: Int
    public var updatedAt: Date
    /// The journal's own id (`jnl_…`), made when the journal is, and made again when the journal turns up somewhere else
    /// (another drive, or another folder: a copy is a new journal).
    public var journalId: String?
    /// Where the id was made: the journal folder's real path, and its drive's UUID.
    public var madeAt: String?
    public var volumeUUID: String?
    /// Kept before journals had ids: the base lets it carry on from the device's old seqs.
    public var continuesDevice: Bool?

    public init(deviceId: String, acknowledgedSeq: Int = 0, updatedAt: Date = Date()) {
        self.deviceId = deviceId
        self.acknowledgedSeq = acknowledgedSeq
        self.updatedAt = updatedAt
    }
}

/// A mirror journal as the base tells it apart from every other (`VaultJournalBatch.journalId`).
public struct JournalIdentity: Codable, Equatable, Sendable {
    public var id: String
    /// The journal was kept before journals had ids (`VaultJournalBatch.continuesDevice`).
    public var continuesDevice: Bool
    public init(id: String, continuesDevice: Bool = false) { self.id = id; self.continuesDevice = continuesDevice }
}

/// A corrupted or half-written journal line skipped during reading (for example after a crash mid-write).
public struct TornLine: Equatable, Sendable {
    /// 1-based line number in the `.jsonl` file.
    public var lineNumber: Int
    public var raw: String
    public var reason: String

    public init(lineNumber: Int, raw: String, reason: String) {
        self.lineNumber = lineNumber
        self.raw = raw
        self.reason = reason
    }
}

/// Valid entries read from a journal, along with any torn lines that were skipped instead of breaking reading.
public struct JournalReadResult: Equatable, Sendable {
    public var entries: [JournalEntry]
    public var tornLines: [TornLine]

    public init(entries: [JournalEntry] = [], tornLines: [TornLine] = []) {
        self.entries = entries
        self.tornLines = tornLines
    }
}

/// Append-only per-device journal at `.findgood/journal/<deviceId>.jsonl`, one `JournalEntry` per line.
/// Survives crashes mid-write (a torn last line is skipped and reported, never breaks reading) and keeps
/// a cursor file at `.findgood/journal/<deviceId>.cursor.json` for what the home base has acknowledged.
///
/// The app and the CLI may both write one journal: every append, read and acknowledgement holds an exclusive `flock` on
/// `<deviceId>.lock` beside it, and an append takes its `seq` from the file as it is inside that lock (re-read whenever
/// the file grew since this instance last saw it), so two writers never hand out the same `seq`.
public final class MirrorJournal: @unchecked Sendable {
    public let deviceId: String
    public let journalURL: URL
    public let cursorURL: URL
    public let lockURL: URL
    public let clock: VaultClock

    private let lock = NSLock()
    private var lastSeq: Int = 0
    /// The journal's size when this instance last read it or wrote to it (-1: never).
    private var knownSize: Int64 = -1

    private static let lineEncoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()

    public convenience init(
        library: Library,
        deviceId: String,
        clock: VaultClock? = nil
    ) {
        self.init(directory: library.workspace.appendingPathComponent("journal", isDirectory: true), deviceId: deviceId, clock: clock)
    }

    public init(
        directory: URL,
        deviceId: String,
        clock: VaultClock? = nil
    ) {
        self.deviceId = deviceId
        self.journalURL = directory.appendingPathComponent("\(deviceId).jsonl")
        self.cursorURL = directory.appendingPathComponent("\(deviceId).cursor.json")
        self.lockURL = directory.appendingPathComponent("\(deviceId).lock")
        self.clock = clock ?? VaultClock(deviceId: deviceId)
    }

    /// The journal's own id, sent with every batch: made (and kept in the cursor) when the journal is first written, and
    /// made again when the journal turns up in another folder or on another drive (a re-made or second mirror drive, a
    /// copy Migration Assistant made), so the base never takes one journal's seqs for another's. A journal from before
    /// ids gets one here, marked `continuesDevice`.
    public func identity() throws -> JournalIdentity {
        try lock.withLock { try MirrorFileLock.withLock(lockURL) { try identityLocked() } }
    }

    private func identityLocked() throws -> JournalIdentity {
        var cursor = try loadCursorLocked()
        let folder = journalURL.deletingLastPathComponent()
        if let id = cursor.journalId, VaultID.isValid(id, prefix: "jnl"), isMadeHere(cursor, folder: folder) {
            return JournalIdentity(id: id, continuesDevice: cursor.continuesDevice ?? false)
        }
        let fm = FileManager.default
        let fromBeforeIds = cursor.journalId == nil && (fm.fileExists(atPath: cursorURL.path) || fm.fileExists(atPath: journalURL.path))
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let place = Self.realPath(folder)
        cursor.journalId = VaultID.make("jnl")
        cursor.madeAt = place
        cursor.volumeUUID = VolumeLookup.system.uuidOfVolume(place)
        cursor.continuesDevice = fromBeforeIds ? true : nil
        try FileIO.writeAtomically(try FileIO.encoder.encode(cursor), to: cursorURL)
        return JournalIdentity(id: cursor.journalId!, continuesDevice: fromBeforeIds)
    }

    /// The id was made for the journal in this very folder: the same real path (on the same drive, when both can say), or
    /// the same drive with the folder at the same place on it (a drive mounted under another name).
    private func isMadeHere(_ cursor: JournalCursor, folder: URL) -> Bool {
        guard let made = cursor.madeAt else { return true }
        let here = Self.realPath(folder)
        let uuid = VolumeLookup.system.uuidOfVolume(here)
        if here == made { return cursor.volumeUUID == nil || uuid == nil || cursor.volumeUUID?.caseInsensitiveCompare(uuid!) == .orderedSame }
        guard let wanted = cursor.volumeUUID, let uuid, wanted.caseInsensitiveCompare(uuid) == .orderedSame else { return false }
        return LocationRegistry.onVolume(here) == LocationRegistry.onVolume(made)
    }

    static func realPath(_ url: URL) -> String { url.resolvingSymlinksInPath().standardizedFileURL.path }

    /// Appends one entry with the next monotonic `seq` and hybrid logical clock stamp, fsynced to disk.
    @discardableResult
    public func append(
        libraryId: String,
        clipId: String,
        baseRev: Int?,
        op: JournalEntry.Op
    ) throws -> JournalEntry {
        try lock.withLock {
            try MirrorFileLock.withLock(lockURL) {
                // The journal's id is made as it is first written.
                _ = try identityLocked()
                try refreshFromDiskLocked()
                let seq = lastSeq + 1
                let stamp = clock.tick()
                let entry = JournalEntry(
                    seq: seq,
                    stamp: stamp,
                    libraryId: libraryId,
                    clipId: clipId,
                    baseRev: baseRev,
                    op: op
                )
                let encoded = try Self.lineEncoder.encode(entry)
                try appendLineLocked(encoded)
                lastSeq = seq
                knownSize = fileSize()
                return entry
            }
        }
    }

    /// Reads all valid entries with `seq > after`, reporting any torn lines instead of failing.
    public func read(after seq: Int = 0) throws -> JournalReadResult {
        try lock.withLock {
            try withSharedFileLock { try readLocked(after: seq) }
        }
    }

    /// Convenience returning entries with `seq > after` and optionally notifying on skipped torn lines.
    public func entries(after seq: Int, onTornLine: ((TornLine) -> Void)? = nil) throws -> [JournalEntry] {
        let result = try read(after: seq)
        if let onTornLine {
            for torn in result.tornLines { onTornLine(torn) }
        }
        return result.entries
    }

    /// Reads the acknowledgement cursor (defaults to `acknowledgedSeq = 0` when no cursor file exists yet).
    public func cursor() throws -> JournalCursor {
        try lock.withLock {
            try withSharedFileLock { try loadCursorLocked() }
        }
    }

    /// Advances the acknowledgement cursor monotonically (never moves backwards), against the cursor on disk now.
    @discardableResult
    public func acknowledge(seq: Int, at date: Date = Date()) throws -> JournalCursor {
        try lock.withLock {
            try MirrorFileLock.withLock(lockURL) {
                var current = try loadCursorLocked()
                if seq > current.acknowledgedSeq {
                    current.acknowledgedSeq = seq
                    current.updatedAt = date
                    let data = try FileIO.encoder.encode(current)
                    try FileIO.writeAtomically(data, to: cursorURL)
                }
                return current
            }
        }
    }

    /// Entries not yet acknowledged by the home base (those with `seq > cursor().acknowledgedSeq`).
    public func unacknowledged() throws -> JournalReadResult {
        try lock.withLock {
            try withSharedFileLock {
                let ack = try loadCursorLocked().acknowledgedSeq
                return try readLocked(after: ack)
            }
        }
    }

    // MARK: - Internals

    /// Reading takes the lock too (so it never sees a line half written), but never makes the journal's folder: a
    /// journal that was never written reads as empty.
    private func withSharedFileLock<T>(_ body: () throws -> T) throws -> T {
        guard FileManager.default.fileExists(atPath: journalURL.deletingLastPathComponent().path) else { return try body() }
        return try MirrorFileLock.withLock(lockURL, body)
    }

    private func fileSize() -> Int64 {
        var info = stat()
        return stat(journalURL.path, &info) == 0 ? Int64(info.st_size) : 0
    }

    /// Brings `lastSeq` and the clock up to the file as it is now, when it changed since this instance last saw it (the
    /// file only grows; another writer's append changes its size). `seq` never goes below what the base acknowledged.
    private func refreshFromDiskLocked() throws {
        let size = fileSize()
        guard size != knownSize else { return }
        let result = try readLocked(after: 0)
        for entry in result.entries {
            if entry.seq > lastSeq { lastSeq = entry.seq }
            clock.restore(entry.stamp)
        }
        lastSeq = max(lastSeq, try loadCursorLocked().acknowledgedSeq)
        knownSize = size
    }

    private func readLocked(after seq: Int) throws -> JournalReadResult {
        guard FileManager.default.fileExists(atPath: journalURL.path) else {
            return JournalReadResult()
        }
        let data = try Data(contentsOf: journalURL)
        if data.isEmpty { return JournalReadResult() }

        let newline: UInt8 = 0x0A
        var entries: [JournalEntry] = []
        var tornLines: [TornLine] = []

        var lineNumber = 0
        var start = data.startIndex
        let end = data.endIndex

        while start < end {
            lineNumber += 1
            let lineEnd = data[start..<end].firstIndex(of: newline) ?? end
            let slice = data[start..<lineEnd]
            start = lineEnd < end ? data.index(after: lineEnd) : end

            // Skip completely empty or whitespace-only lines.
            if slice.isEmpty || slice.allSatisfy({ $0 == 0x20 || $0 == 0x09 || $0 == 0x0D }) {
                continue
            }

            do {
                let entry = try FileIO.decoder.decode(JournalEntry.self, from: Data(slice))
                if entry.seq > seq {
                    entries.append(entry)
                }
            } catch {
                let raw = String(data: Data(slice), encoding: .utf8) ?? "<invalid UTF-8 (\(slice.count) bytes)>"
                tornLines.append(TornLine(
                    lineNumber: lineNumber,
                    raw: raw,
                    reason: error.localizedDescription
                ))
            }
        }

        entries.sort { $0.seq < $1.seq }
        return JournalReadResult(entries: entries, tornLines: tornLines)
    }

    private func appendLineLocked(_ jsonBytes: Data) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: journalURL.deletingLastPathComponent(), withIntermediateDirectories: true)

        var payload = Data()
        // If a prior crash left a torn line without a trailing newline, isolate it before writing the new entry.
        if fm.fileExists(atPath: journalURL.path) {
            let existingHandle = try FileHandle(forReadingFrom: journalURL)
            defer { try? existingHandle.close() }
            let size = try existingHandle.seekToEnd()
            if size > 0 {
                try existingHandle.seek(toOffset: size - 1)
                if let lastByte = try existingHandle.read(upToCount: 1)?.first, lastByte != 0x0A {
                    payload.append(0x0A)
                }
            }
        }
        payload.append(jsonBytes)
        payload.append(0x0A)

        let fd = open(journalURL.path, O_WRONLY | O_CREAT | O_APPEND, 0o644)
        guard fd >= 0 else {
            throw FindGoodError.invalid("Could not open journal \(journalURL.path): \(String(cString: strerror(errno)))")
        }
        defer { close(fd) }

        try payload.withUnsafeBytes { rawBuffer in
            guard var base = rawBuffer.baseAddress else { return }
            var remaining = rawBuffer.count
            while remaining > 0 {
                let written = Darwin.write(fd, base, remaining)
                if written < 0 {
                    if errno == EINTR { continue }
                    throw FindGoodError.invalid("Failed to write journal \(journalURL.path): \(String(cString: strerror(errno)))")
                }
                remaining -= written
                base = base.advanced(by: written)
            }
        }

        // Flush to stable storage so a power loss does not drop acknowledged writes.
        if fcntl(fd, F_FULLFSYNC) != 0 && errno == ENOTSUP {
            _ = fsync(fd)
        }
    }

    private func loadCursorLocked() throws -> JournalCursor {
        guard FileManager.default.fileExists(atPath: cursorURL.path) else {
            return JournalCursor(deviceId: deviceId, acknowledgedSeq: 0, updatedAt: Date(timeIntervalSince1970: 0))
        }
        let data = try Data(contentsOf: cursorURL)
        return try FileIO.decoder.decode(JournalCursor.self, from: data)
    }
}
