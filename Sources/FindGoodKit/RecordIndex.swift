import Foundation
import SQLite3
import CryptoKit
import os

/// The library's records as last read, kept between launches (docs/PERFORMANCE.md, "The record index"): one row per
/// catalog entry with the file's time and size when it was read, in `.findgood/cache/records-v<version>.sqlite` on the
/// library's drive (or in `~/Library/Caches/FindGood/records` when the drive can't be written or isn't local).
///
/// A row keeps the record without its transcript and shot index (`light`), those two apart, and the shot index's
/// described shots (`spans`, what search and ordering need). A new process reads only the light part and the shots: the
/// transcript and shot index stay in the index until something asks for them (`ClipDetails`, `details(_:)`), and the
/// spoken search reads transcripts in one go (`transcripts(_:)`).
///
/// It is only a cache. The catalog files stay the truth: every row is checked against its file's time and size before
/// it is used, and a file that changed is read again. A cache of another version, made for another library, damaged, or
/// failing a spot check against the files is thrown away and built again from the files, in the background, while the
/// library opens the old way (the snapshot, then the files changed since). Delete the folder at any time.
public final class RecordIndex: @unchecked Sendable {
    public static let shared = RecordIndex()

    /// Bumped whenever a row's meaning changes (the record format, how a row is made): an older cache is rebuilt.
    /// 2: the transcript and shot index kept apart from the rest, and the shot index's spans beside them.
    /// 3: records carry the vault's `sha256`, `rev` and `locations`. A cache an older FindGood made (or rebuilt) holds
    /// rows read without them; trusting such a row and saving it would drop them, so it is never shared.
    public static let version = 3
    /// Off in tests that want the old way; on otherwise.
    public var enabled = ProcessInfo.processInfo.environment["FINDGOOD_RECORD_INDEX"] != "0"
    /// Where caches go when the drive can't hold one (and every cache in tests).
    var localFolder: URL

    private let lock = NSLock()
    /// What each library's cache holds now, by id: the file stamp of the row written (so only changes are written).
    private var rows: [String: [String: FileStamp]] = [:]
    private var writers: [String: DispatchQueue] = [:]
    private var pending: [String: (library: Library, catalog: [String: LibraryStore.Catalogued])] = [:]
    /// One read connection per index file, for details read one record at a time.
    private var readers: [String: Reader] = [:]
    /// Rows written and loaded (tests and the bench).
    public private(set) var written = 0, loaded = 0, rebuilt = 0

    init(localFolder: URL? = nil) {
        if let localFolder { self.localFolder = localFolder; return }
        let testing = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil || CommandLine.arguments.contains { $0.contains(".xctest") }
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first ?? FileManager.default.temporaryDirectory
        self.localFolder = testing ? FileManager.default.temporaryDirectory.appendingPathComponent("findgood-record-index-tests", isDirectory: true)
            : caches.appendingPathComponent("FindGood/records", isDirectory: true)
    }

    // MARK: Where

    /// The cache's file for a library: on its drive when the drive is local and can be written, else this Mac's caches.
    func url(_ library: Library) -> URL {
        let onDrive = library.workspace.appendingPathComponent("cache", isDirectory: true).appendingPathComponent("records-v\(Self.version).sqlite")
        if Self.isLocal(library.root), FileManager.default.isWritableFile(atPath: library.workspace.path) { return onDrive }
        let key = SHA256.hash(data: Data(library.root.standardizedFileURL.path.utf8)).map { String(format: "%02x", $0) }.joined().prefix(24)
        return localFolder.appendingPathComponent("\(key)-v\(Self.version).sqlite")
    }

    /// SQLite's locking can't be trusted on a network volume.
    static func isLocal(_ url: URL) -> Bool {
        var info = statfs()
        guard statfs(url.path, &info) == 0 else { return false }
        return info.f_flags & UInt32(MNT_LOCAL) != 0
    }

    // MARK: Reading

    /// The rows, when the cache is there and sound: nil otherwise (and a damaged or foreign one is removed).
    func load(_ library: Library) -> [String: LibraryStore.Catalogued]? {
        guard enabled else { return nil }
        let url = url(library)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let key = library.root.standardizedFileURL.path
        do {
            let db = try Self.open(url, create: false)
            defer { sqlite3_close(db) }
            guard try Self.meta(db) == Self.expectedMeta(library) else {
                indexLog.info("record index for \(library.root.lastPathComponent, privacy: .public) is for another library or version; rebuilding")
                discard(library)
                return nil
            }
            struct Row { var id: String; var stamp: FileStamp; var light: Data; var spans: Data?; var transcript: Bool; var shotIndex: Bool }
            var raw: [Row] = []
            let statement = try Self.prepare(db, "SELECT id, seconds, nanoseconds, size, light, spans, transcript IS NOT NULL, shot_index IS NOT NULL FROM records")
            defer { sqlite3_finalize(statement) }
            while true {
                let status = sqlite3_step(statement)
                if status == SQLITE_DONE { break }
                guard status == SQLITE_ROW else { throw Self.error(db) }
                let id = String(cString: sqlite3_column_text(statement, 0))
                let stamp = FileStamp(seconds: sqlite3_column_int64(statement, 1), nanoseconds: sqlite3_column_int64(statement, 2), size: sqlite3_column_int64(statement, 3))
                raw.append(Row(id: id, stamp: stamp, light: Self.blob(statement, 4) ?? Data(), spans: Self.blob(statement, 5),
                               transcript: sqlite3_column_int(statement, 6) != 0, shotIndex: sqlite3_column_int(statement, 7) != 0))
            }
            let root = library.root
            let decoded = LibraryStore.parallel(raw, width: LibraryStore.readWidth, context: LibraryStore.makeDecoder) { decoder, row -> (String, LibraryStore.Catalogued)? in
                autoreleasepool {
                    guard var record = try? decoder.decode(ClipRecord.self, from: row.light), record.id == row.id else { return nil }
                    // Spans the row couldn't keep are worked out when first asked for (reading the shot index then).
                    var spans: [ClipRecord.ShotSpan]?? = nil
                    if let data = row.spans {
                        do { spans = .some(try decoder.decode([ClipRecord.ShotSpan]?.self, from: data)) } catch { spans = nil }
                    }
                    record.details = ClipDetails(ref: Ref(index: url, library: root, id: row.id, stamp: row.stamp),
                                                 hasTranscript: row.transcript, hasShotIndex: row.shotIndex, spans: spans)
                    return (row.id, LibraryStore.Catalogued(stamp: row.stamp, record: record))
                }
            }
            var result: [String: LibraryStore.Catalogued] = [:]
            result.reserveCapacity(decoded.count)
            var stamps: [String: FileStamp] = [:]
            for case let (id, entry)? in decoded { result[id] = entry; stamps[id] = entry.stamp }
            lock.withLock { rows[key] = stamps; loaded += result.count }
            return result
        } catch {
            indexLog.error("record index for \(library.root.lastPathComponent, privacy: .public) couldn't be read (\(error.localizedDescription, privacy: .public)); rebuilding")
            discard(library)
            return nil
        }
    }

    // MARK: Writing

    /// The store's catalog changed: the rows that differ are written, in the background, one writer per library, a burst
    /// of changes folded into one write.
    func didChange(_ library: Library, slot: LibraryStore.Slot) {
        guard enabled else { return }
        let catalog = slot.state.withLock { slot.catalog }
        let key = library.root.standardizedFileURL.path
        let start: Bool = lock.withLock {
            let idle = pending[key] == nil
            pending[key] = (library, catalog)
            return idle
        }
        guard start else { return }
        queue(key).async { [self] in
            // Let a burst of saves settle into one write.
            Thread.sleep(forTimeInterval: 0.05)
            guard let job = lock.withLock({ () -> (library: Library, catalog: [String: LibraryStore.Catalogued])? in
                defer { pending[key] = nil }
                return pending[key]
            }) else { return }
            write(job.library, catalog: job.catalog)
        }
    }

    /// A record this process saved; picked up by the next `didChange`.
    func saved(_ record: ClipRecord, data: Data, stamp: FileStamp, in library: Library) {}

    /// Waits for writes under way (tests, the bench, the command line before it quits).
    public func flush() {
        let queues = lock.withLock { Array(writers.values) }
        for queue in queues { queue.sync {} }
    }

    private func queue(_ key: String) -> DispatchQueue {
        lock.withLock {
            if let queue = writers[key] { return queue }
            let queue = DispatchQueue(label: "findgood.record-index", qos: .utility)
            writers[key] = queue
            return queue
        }
    }

    private func write(_ library: Library, catalog: [String: LibraryStore.Catalogued]) {
        let key = library.root.standardizedFileURL.path
        let url = url(library)
        let had = lock.withLock { rows[key] }
        do {
            let fresh = had == nil || !FileManager.default.fileExists(atPath: url.path)
            if fresh {
                try prepareFolder(url, library: library)
                closeReader(url)
                for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(at: URL(fileURLWithPath: url.path + suffix)) }
                removeOlderVersions(beside: url)
            }
            let db = try Self.open(url, create: true)
            defer { sqlite3_close(db) }
            try Self.exec(db, "BEGIN IMMEDIATE")
            var committed = false
            defer { if !committed { try? Self.exec(db, "ROLLBACK") } }
            if fresh {
                try Self.exec(db, """
                CREATE TABLE IF NOT EXISTS meta(key TEXT PRIMARY KEY, value TEXT NOT NULL);
                CREATE TABLE IF NOT EXISTS records(id TEXT PRIMARY KEY, seconds INTEGER NOT NULL, nanoseconds INTEGER NOT NULL, size INTEGER NOT NULL,
                                                   light BLOB NOT NULL, transcript BLOB, shot_index BLOB, spans BLOB);
                DELETE FROM meta; DELETE FROM records;
                """)
                let insert = try Self.prepare(db, "INSERT INTO meta(key, value) VALUES(?, ?)")
                defer { sqlite3_finalize(insert) }
                for (name, value) in Self.expectedMeta(library).sorted(by: { $0.key < $1.key }) {
                    sqlite3_reset(insert)
                    sqlite3_bind_text(insert, 1, name, -1, Self.transient)
                    sqlite3_bind_text(insert, 2, value, -1, Self.transient)
                    guard sqlite3_step(insert) == SQLITE_DONE else { throw Self.error(db) }
                }
            }
            var stamps = fresh ? [:] : (had ?? [:])
            let upsert = try Self.prepare(db, "INSERT OR REPLACE INTO records(id, seconds, nanoseconds, size, light, transcript, shot_index, spans) VALUES(?, ?, ?, ?, ?, ?, ?, ?)")
            defer { sqlite3_finalize(upsert) }
            let remove = try Self.prepare(db, "DELETE FROM records WHERE id = ?")
            defer { sqlite3_finalize(remove) }
            var count = 0
            for (id, entry) in catalog where stamps[id] != entry.stamp {
                guard let record = entry.record, entry.stamp.size >= 0, !entry.failed else { continue }
                let parts = try autoreleasepool { try Self.parts(record) }
                sqlite3_reset(upsert)
                sqlite3_clear_bindings(upsert)
                sqlite3_bind_text(upsert, 1, id, -1, Self.transient)
                sqlite3_bind_int64(upsert, 2, entry.stamp.seconds)
                sqlite3_bind_int64(upsert, 3, entry.stamp.nanoseconds)
                sqlite3_bind_int64(upsert, 4, entry.stamp.size)
                for (column, data) in [(5, parts.light), (6, parts.transcript), (7, parts.shotIndex), (8, parts.spans)] {
                    guard let data else { sqlite3_bind_null(upsert, Int32(column)); continue }
                    _ = data.withUnsafeBytes { sqlite3_bind_blob(upsert, Int32(column), $0.baseAddress ?? UnsafeRawPointer(bitPattern: 1), Int32($0.count), Self.transient) }
                }
                guard sqlite3_step(upsert) == SQLITE_DONE else { throw Self.error(db) }
                stamps[id] = entry.stamp
                count += 1
            }
            for id in stamps.keys where catalog[id] == nil {
                sqlite3_reset(remove)
                sqlite3_bind_text(remove, 1, id, -1, Self.transient)
                guard sqlite3_step(remove) == SQLITE_DONE else { throw Self.error(db) }
                stamps[id] = nil
                count += 1
            }
            try Self.exec(db, "COMMIT")
            committed = true
            lock.withLock { rows[key] = stamps; written += count; if fresh { rebuilt += 1 } }
            if count > 0 { indexLog.debug("record index for \(library.root.lastPathComponent, privacy: .public): \(count) rows written") }
        } catch {
            indexLog.error("record index for \(library.root.lastPathComponent, privacy: .public) couldn't be written: \(error.localizedDescription, privacy: .public)")
            lock.withLock { rows[key] = nil }
            try? FileManager.default.removeItem(at: url)
        }
    }

    /// Makes `.findgood/cache`, putting `.findgood`'s date back after, as CutGood's index does: an older library without
    /// a catalog folder is stamped by it.
    private func prepareFolder(_ url: URL, library: Library) throws {
        let folder = url.deletingLastPathComponent()
        guard !FileManager.default.fileExists(atPath: folder.path) else { return }
        let date = FileStamp.date(library.workspace)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        if let date, folder.deletingLastPathComponent() == library.workspace {
            try? FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: library.workspace.path)
        }
    }

    /// A row's parts: the record without its transcript and shot index, those two, and the shot index's spans.
    static func parts(_ record: ClipRecord) throws -> (light: Data, transcript: Data?, shotIndex: Data?, spans: Data?) {
        let light = JSONEncoder()
        light.dateEncodingStrategy = .iso8601
        light.userInfo[ClipRecord.lightKey] = true
        let transcript = try record.transcript.map { try encoder.encode($0) }
        let shotIndex = try record.shotIndex.map { try encoder.encode($0) }
        let spans = try shotIndex == nil ? nil : encoder.encode(record.indexSpans)
        return (try light.encode(record), transcript, shotIndex, spans)
    }

    /// Caches of earlier versions beside this one go (`records-v1.sqlite`…).
    private func removeOlderVersions(beside url: URL) {
        let folder = url.deletingLastPathComponent()
        for name in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [] {
            guard name.hasPrefix("records-v"), !name.hasPrefix("records-v\(Self.version).") else { continue }
            try? FileManager.default.removeItem(at: folder.appendingPathComponent(name))
        }
        // This Mac's caches of other versions for the same library, too.
        let local = url.lastPathComponent.replacingOccurrences(of: "-v\(Self.version).sqlite", with: "-v")
        if url.deletingLastPathComponent() == localFolder {
            for name in (try? FileManager.default.contentsOfDirectory(atPath: localFolder.path)) ?? [] where name.hasPrefix(local) && !name.hasPrefix(local + "\(Self.version).") {
                try? FileManager.default.removeItem(at: localFolder.appendingPathComponent(name))
            }
        }
    }

    // MARK: Details, when asked for

    /// Where a record's transcript and shot index are kept while not decoded.
    struct Ref: Equatable, Hashable, Sendable {
        var index: URL
        var library: URL
        var id: String
        var stamp: FileStamp
    }

    /// Details read one record at a time (or counted, tests).
    public private(set) var detailReads = 0

    /// A record's transcript and shot index from its row, when the row is still the one the record was read from; else
    /// from the record's file (the index was rebuilt or the file changed since). Nil parts when neither can be read.
    func details(_ ref: Ref, counted: Bool = true) -> (transcript: ClipTranscript?, shotIndex: ShotIndex?) {
        if counted { lock.withLock { detailReads += 1 } }
        if let parts = reader(ref.index)?.parts(ref) { return parts }
        indexLog.info("record \(ref.id, privacy: .public): its row is gone or changed; reading its file for the details")
        let file = Library(root: ref.library).recordURL(ref.id)
        guard let data = try? Data(contentsOf: file), let record = try? FileIO.decoder.decode(ClipRecord.self, from: data) else {
            indexLog.error("record \(ref.id, privacy: .public): its details couldn't be read")
            return (nil, nil)
        }
        return (record.transcript, record.shotIndex)
    }

    /// The transcripts of these records in one read of the index (the spoken search), by id; records whose rows have
    /// changed since are left out (the caller reads those one by one).
    func transcripts(_ refs: [Ref]) -> [String: ClipTranscript] {
        var byIndex: [URL: [String: FileStamp]] = [:]
        for ref in refs { byIndex[ref.index, default: [:]][ref.id] = ref.stamp }
        var out: [String: ClipTranscript] = [:]
        for (index, wanted) in byIndex {
            guard let reader = reader(index) else { continue }
            reader.transcripts(wanted, into: &out)
        }
        return out
    }

    private func reader(_ index: URL) -> Reader? {
        lock.withLock {
            if let reader = readers[index.path] { return reader }
            guard FileManager.default.fileExists(atPath: index.path), let reader = try? Reader(index) else { return nil }
            readers[index.path] = reader
            return reader
        }
    }

    private func closeReader(_ index: URL) {
        lock.withLock { readers[index.path] = nil }
    }

    /// A read connection kept open, with its statements.
    final class Reader: @unchecked Sendable {
        let lock = NSLock()
        let db: OpaquePointer
        let one: OpaquePointer
        let spoken: OpaquePointer

        init(_ url: URL) throws {
            db = try RecordIndex.open(url, create: false)
            do {
                one = try RecordIndex.prepare(db, "SELECT transcript, shot_index FROM records WHERE id = ? AND seconds = ? AND nanoseconds = ? AND size = ?")
                spoken = try RecordIndex.prepare(db, "SELECT id, seconds, nanoseconds, size, transcript FROM records WHERE transcript IS NOT NULL")
            } catch {
                sqlite3_close(db)
                throw error
            }
        }

        deinit { sqlite3_finalize(one); sqlite3_finalize(spoken); sqlite3_close(db) }

        func parts(_ ref: Ref) -> (transcript: ClipTranscript?, shotIndex: ShotIndex?)? {
            lock.withLock {
                sqlite3_reset(one)
                sqlite3_bind_text(one, 1, ref.id, -1, RecordIndex.transient)
                sqlite3_bind_int64(one, 2, ref.stamp.seconds)
                sqlite3_bind_int64(one, 3, ref.stamp.nanoseconds)
                sqlite3_bind_int64(one, 4, ref.stamp.size)
                defer { sqlite3_reset(one) }
                guard sqlite3_step(one) == SQLITE_ROW else { return nil }
                let decoder = LibraryStore.makeDecoder()
                let transcript = RecordIndex.blob(one, 0).flatMap { try? decoder.decode(ClipTranscript.self, from: $0) }
                let shotIndex = RecordIndex.blob(one, 1).flatMap { try? decoder.decode(ShotIndex.self, from: $0) }
                return (transcript, shotIndex)
            }
        }

        func transcripts(_ wanted: [String: FileStamp], into out: inout [String: ClipTranscript]) {
            lock.withLock {
                sqlite3_reset(spoken)
                defer { sqlite3_reset(spoken) }
                let decoder = LibraryStore.makeDecoder()
                while sqlite3_step(spoken) == SQLITE_ROW {
                    let id = String(cString: sqlite3_column_text(spoken, 0))
                    let stamp = FileStamp(seconds: sqlite3_column_int64(spoken, 1), nanoseconds: sqlite3_column_int64(spoken, 2), size: sqlite3_column_int64(spoken, 3))
                    guard wanted[id] == stamp, let data = RecordIndex.blob(spoken, 4),
                          let transcript = try? decoder.decode(ClipTranscript.self, from: data) else { continue }
                    out[id] = transcript
                }
            }
        }
    }

    static func blob(_ statement: OpaquePointer, _ column: Int32) -> Data? {
        guard sqlite3_column_type(statement, column) != SQLITE_NULL else { return nil }
        let bytes = sqlite3_column_bytes(statement, column)
        guard bytes > 0, let pointer = sqlite3_column_blob(statement, column) else { return Data() }
        return Data(bytes: pointer, count: Int(bytes))
    }

    /// Throws the library's cache away; the next change builds it again.
    public func discard(_ library: Library) {
        let url = url(library)
        closeReader(url)
        lock.withLock { rows[library.root.standardizedFileURL.path] = nil }
        for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(at: URL(fileURLWithPath: url.path + suffix)) }
    }

    // MARK: Checking

    /// Reads a few rows' files and compares them with the rows: a cache that disagrees with the files it claims to match
    /// is thrown away. Returns false when it did.
    @discardableResult
    func spotCheck(_ library: Library, catalog: [String: LibraryStore.Catalogued], sample: Int = 8) -> Bool {
        let ids = Array(catalog.keys).shuffled().prefix(sample)
        for id in ids {
            guard let entry = catalog[id], var kept = entry.record, FileStamp(library.recordURL(id)) == entry.stamp,
                  let data = try? Data(contentsOf: library.recordURL(id)), let fresh = try? FileIO.decoder.decode(ClipRecord.self, from: data) else { continue }
            // The row's details read for the check only: the records handed out stay unread.
            if let ref = kept.details.indexRef {
                let parts = details(ref, counted: false)
                kept.details = ClipDetails(transcript: parts.transcript, shotIndex: parts.shotIndex)
            }
            if fresh != kept {
                indexLog.error("record index for \(library.root.lastPathComponent, privacy: .public) disagrees with \(id, privacy: .public).json; rebuilding")
                discard(library)
                return false
            }
        }
        return true
    }

    // MARK: SQLite

    /// What a cache must say about itself to be used for this library: the version, and the library's own label (a
    /// different library mounted at the same place is a different library).
    static func expectedMeta(_ library: Library) -> [String: String] {
        // The label as written (a library from before labels has none): renamed or relabelled, the cache is rebuilt.
        let label = (try? Data(contentsOf: library.infoURL)).map { SHA256.hash(data: $0).map { String(format: "%02x", $0) }.joined() } ?? "none"
        return ["version": String(version), "schema": ClipRecord.currentSchema, "label": label]
    }

    static func meta(_ db: OpaquePointer) throws -> [String: String] {
        let statement = try prepare(db, "SELECT key, value FROM meta")
        defer { sqlite3_finalize(statement) }
        var meta: [String: String] = [:]
        while sqlite3_step(statement) == SQLITE_ROW {
            meta[String(cString: sqlite3_column_text(statement, 0))] = String(cString: sqlite3_column_text(statement, 1))
        }
        return meta
    }

    static let encoder: JSONEncoder = { let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601; return e }()
    static let decoder: JSONDecoder = { let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601; return d }()
    static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    static func open(_ url: URL, create: Bool) throws -> OpaquePointer {
        var db: OpaquePointer?
        let flags = create ? (SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE) : SQLITE_OPEN_READONLY
        guard sqlite3_open_v2(url.path, &db, flags | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK, let opened = db else {
            if let db { sqlite3_close(db) }
            throw FindGoodError.invalid("The record index could not be opened.")
        }
        sqlite3_busy_timeout(opened, 10_000)
        if create {
            try? exec(opened, "PRAGMA journal_mode=WAL")
            try? exec(opened, "PRAGMA synchronous=NORMAL")
        }
        return opened
    }

    static func exec(_ db: OpaquePointer, _ sql: String) throws {
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw error(db) }
    }

    static func prepare(_ db: OpaquePointer, _ sql: String) throws -> OpaquePointer {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else { throw error(db) }
        return statement
    }

    static func error(_ db: OpaquePointer) -> Error { FindGoodError.invalid("Record index: " + String(cString: sqlite3_errmsg(db))) }
}

let indexLog = Logger(subsystem: "org.cutgood.findgood", category: "record-index")

