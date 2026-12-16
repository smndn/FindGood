import Foundation
import SQLite3

/// `.findgood/index.sqlite`: a cache for fast search, rebuilt from the clip records whenever
/// asked. Nothing lives only here; delete it and rebuild.
public struct SearchIndex: Sendable {
    public struct Hit: Equatable, Sendable {
        public var id: String
        public var relativePath: String
        public var tier: Tier
        public var description: String
        public var byteSize: Int64
        public var inLibrary: Bool
        /// A raw 360 clip can be found before there is a verdict. Its tier has no meaning yet.
        public var isClassified: Bool = true
    }

    public let url: URL

    public init(library: Library) { url = library.indexURL }

    /// Replaces the index with one row per classified record or raw 360 recording.
    public func rebuild(from records: [ClipRecord]) throws {
        let db = try open()
        defer { sqlite3_close(db) }
        // Readers retain the old complete index until this transaction commits. A failed or
        // cancelled rebuild rolls back, so search never sees a missing or half-built database.
        try exec(db, "BEGIN IMMEDIATE;")
        var committed = false
        defer { if !committed { try? exec(db, "ROLLBACK;") } }
        try exec(db, """
        CREATE TABLE IF NOT EXISTS clips(id TEXT PRIMARY KEY, path TEXT, folders TEXT, tier TEXT, tier_rank INTEGER, kind TEXT, duration REAL,
          bytes INTEGER, recorded TEXT, quality INTEGER, creator INTEGER, in_library INTEGER, description TEXT);
        CREATE VIRTUAL TABLE IF NOT EXISTS search USING fts5(id UNINDEXED, description, tags, entities, folders, kind);
        DELETE FROM clips;
        DELETE FROM search;
        """)
        let clips = try prepare(db, "INSERT INTO clips VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?)")
        defer { sqlite3_finalize(clips) }
        let search = try prepare(db, "INSERT INTO search VALUES(?,?,?,?,?,?)")
        defer { sqlite3_finalize(search) }
        let dateFormatter = ISO8601DateFormatter()
        for record in records {
            try Task.checkCancellation()
            let c = record.classification
            guard c != nil || record.is360 else { continue }
            let entities = c.map { ($0.facets.values.flatMap { $0 } + $0.shots.flatMap(\.subjects)).joined(separator: " ") } ?? ""
            let folders = record.source.folders.joined(separator: " ")
            let description = c?.description ?? record.problem ?? record.source.filename
            let kind = c?.kind.rawValue ?? ""
            let rank = c.flatMap { Tier.allCases.firstIndex(of: $0.tier) } ?? Tier.allCases.count
            try insert(db, clips, [
                record.id, record.source.relativePath, folders, c?.tier.rawValue ?? "", rank, kind,
                record.media?.durationSeconds ?? 0, record.source.byteSize,
                record.media?.recorded.map { dateFormatter.string(from: $0) } ?? "", c?.quality ?? 0, c?.shot.creatorInFrame == true ? 1 : 0,
                record.library == nil ? 0 : 1, description])
            try insert(db, search,
                       [record.id, description, c?.tags.joined(separator: " ") ?? "", entities, folders, kind + (record.is360 ? " 360" : "")])
        }
        try exec(db, "COMMIT;")
        committed = true
    }

    /// Best match first; every word must appear somewhere (description, tags, entities, folders).
    public func search(_ text: String, limit: Int = 30) throws -> [Hit] {
        let words = text.split(whereSeparator: { !$0.isLetter && !$0.isNumber && $0 != "-" }).map { "\"\($0)\"*" }
        guard !words.isEmpty, limit > 0 else { return [] }
        let db = try open()
        defer { sqlite3_close(db) }
        var statement: OpaquePointer?
        let sql = """
        SELECT c.id, c.path, c.tier, c.description, c.bytes, c.in_library FROM search s JOIN clips c ON c.id = s.id
        WHERE search MATCH ? ORDER BY c.tier_rank, bm25(search) LIMIT ?
        """
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { throw error(db) }
        defer { sqlite3_finalize(statement) }
        sqlite3_bind_text(statement, 1, words.joined(separator: " AND "), -1, transient)
        sqlite3_bind_int(statement, 2, Int32(clamping: limit))
        var hits: [Hit] = []
        while true {
            let status = sqlite3_step(statement)
            if status == SQLITE_DONE { break }
            guard status == SQLITE_ROW else { throw error(db) }
            let string = { (i: Int32) in sqlite3_column_text(statement, i).map { String(cString: $0) } ?? "" }
            hits.append(Hit(id: string(0), relativePath: string(1), tier: Tier(rawValue: string(2)) ?? .unsure, description: string(3),
                            byteSize: sqlite3_column_int64(statement, 4), inLibrary: sqlite3_column_int(statement, 5) == 1, isClassified: !string(2).isEmpty))
        }
        return hits
    }

    // MARK: SQLite

    private let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    private func open() throws -> OpaquePointer {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        var db: OpaquePointer?
        guard sqlite3_open(url.path, &db) == SQLITE_OK, let opened = db else {
            if let db { sqlite3_close(db) }
            throw FindGoodError.invalid("The search index could not be opened.")
        }
        sqlite3_busy_timeout(opened, 30_000)
        return opened
    }

    private func exec(_ db: OpaquePointer, _ sql: String) throws {
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw error(db) }
    }

    private func prepare(_ db: OpaquePointer, _ sql: String) throws -> OpaquePointer {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else { throw error(db) }
        return statement
    }

    private func insert(_ db: OpaquePointer, _ statement: OpaquePointer, _ values: [Any]) throws {
        sqlite3_reset(statement)
        sqlite3_clear_bindings(statement)
        for (offset, value) in values.enumerated() {
            let i = Int32(offset + 1)
            switch value {
            case let v as String: sqlite3_bind_text(statement, i, v, -1, transient)
            case let v as Int: sqlite3_bind_int64(statement, i, Int64(v))
            case let v as Int64: sqlite3_bind_int64(statement, i, v)
            case let v as Double: sqlite3_bind_double(statement, i, v)
            default: sqlite3_bind_null(statement, i)
            }
        }
        guard sqlite3_step(statement) == SQLITE_DONE else { throw error(db) }
    }

    private func error(_ db: OpaquePointer) -> Error {
        FindGoodError.invalid("Search index: " + String(cString: sqlite3_errmsg(db)))
    }
}
