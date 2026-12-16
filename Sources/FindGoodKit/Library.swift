import Foundation
import CutGoodCore

/// A FindGood library: a folder on the portable drive. Kept clips sit in it under their
/// source folders, each with its sidecar and contact sheet beside it; the working data for
/// every clip seen, kept or not, lives in `.findgood/`.
///
///     <library>/
///       .findgood/library.json          what kind of library this is (`LibraryInfo`)
///       .findgood/brief.json            the project brief
///       .findgood/sources.json          Overlay only: the sources and their tiers (`SourceList`)
///       .findgood/catalog/<id>.json     one ClipRecord per clip seen
///       .findgood/sheets/<id>.jpg       its contact sheet
///       .findgood/index.sqlite          search index, rebuilt from the records
///       MAY-26/BOM-KUL-ADL/iPhone17P/IMG_7513.MOV
///       MAY-26/BOM-KUL-ADL/iPhone17P/IMG_7513.MOV.findgood.json
///       MAY-26/BOM-KUL-ADL/iPhone17P/IMG_7513.MOV.sheet.jpg
public struct Library: Sendable {
    public let root: URL

    public init(root: URL) { self.root = root.standardizedFileURL }

    public var workspace: URL { root.appendingPathComponent(".findgood", isDirectory: true) }
    public var catalog: URL { workspace.appendingPathComponent("catalog", isDirectory: true) }
    public var sheets: URL { workspace.appendingPathComponent("sheets", isDirectory: true) }
    public var briefURL: URL { workspace.appendingPathComponent("brief.json") }
    /// Overlay libraries: the sources FindGood trusts, and how far (`SourceList`).
    public var sourcesURL: URL { workspace.appendingPathComponent("sources.json") }
    public var indexURL: URL { workspace.appendingPathComponent("index.sqlite") }
    public var infoURL: URL { workspace.appendingPathComponent("library.json") }
    /// Find projects, in an Overlay library: `.findgood/projects/<slug>/project.json`.
    public var projectsURL: URL { workspace.appendingPathComponent("projects", isDirectory: true) }

    /// What the folder says it is. A library from before `library.json` existed holds your own
    /// footage, so it reads as B-roll; nil when the folder isn't a FindGood library at all.
    /// Only reads.
    public func info() -> LibraryInfo? {
        if FileManager.default.fileExists(atPath: infoURL.path) {
            // A label this FindGood can't read (a newer one, say) is not guessed at.
            return (try? Data(contentsOf: infoURL)).flatMap { try? FileIO.decoder.decode(LibraryInfo.self, from: $0) }
        }
        guard FileManager.default.fileExists(atPath: catalog.path) else { return nil }
        return LibraryInfo(kind: .broll, name: root.lastPathComponent)
    }

    /// Labels the folder, making it a library of that kind if it isn't one yet. Refuses to turn a
    /// library of another kind into this one: they never mix. A library gets its permanent id (`LibraryInfo.id`) here
    /// if it has none yet, and a new name keeps the old one in `formerNames`. Under the `.findgood` folder's lock
    /// (`withWorkspaceLock`), so the app and the CLI labelling at once never make two ids.
    @discardableResult
    public func label(_ kind: LibraryInfo.Kind, name: String? = nil) throws -> LibraryInfo {
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        return try withWorkspaceLock {
            if FileManager.default.fileExists(atPath: infoURL.path), info() == nil {
                throw FindGoodError.invalid("\(infoURL.path) can't be read by this version of FindGood, so it was left alone.")
            }
            if let existing = info(), existing.kind != kind {
                throw FindGoodError.invalid("\(root.path) is already a \(existing.kind.title) library.")
            }
            var info = (try? Data(contentsOf: infoURL)).flatMap { try? FileIO.decoder.decode(LibraryInfo.self, from: $0) }
                ?? LibraryInfo(kind: kind, name: name ?? root.lastPathComponent)
            if let name { info.rename(to: name) }
            if info.id == nil { info.id = VaultID.make("lib") }
            try prepare()
            try FileIO.writeIfChanged(try FileIO.encoder.encode(info), to: infoURL)
            return info
        }
    }

    public func prepare() throws {
        for folder in [catalog, sheets] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
    }

    /// The saved brief, else the aviation preset. Only reads, so searching a library never
    /// writes to its drive.
    public func savedBrief() -> Brief {
        if let brief = try? Brief.load(briefURL), brief.version == Brief.currentVersion { return brief }
        return .aviation
    }

    /// The saved brief, else the aviation preset (saved, so it can be edited). A brief from an
    /// older FindGood is kept beside it as `brief.old.json` and replaced by the preset.
    public func brief() throws -> Brief {
        if FileManager.default.fileExists(atPath: briefURL.path) {
            if let brief = try? Brief.load(briefURL), brief.version == Brief.currentVersion { return brief }
            let old = workspace.appendingPathComponent("brief.old.json")
            try? FileManager.default.removeItem(at: old)
            try FileManager.default.moveItem(at: briefURL, to: old)
        }
        try prepare()
        try Brief.aviation.save(briefURL)
        return Brief.aviation
    }

    /// The saved source list (brought up to date with new built-in entries), else the built-in
    /// one, saved so it can be edited. A file that can't be read is kept as `sources.old.json`.
    public func sources() throws -> SourceList {
        if FileManager.default.fileExists(atPath: sourcesURL.path) {
            if let list = try? SourceList.load(sourcesURL) {
                let updated = list.updated()
                if updated != list { try updated.save(sourcesURL) }
                return updated
            }
            let old = workspace.appendingPathComponent("sources.old.json")
            try? FileManager.default.removeItem(at: old)
            try FileManager.default.moveItem(at: sourcesURL, to: old)
        }
        try prepare()
        try SourceList.builtIn.save(sourcesURL)
        return .builtIn
    }

    /// A keep or reject of a found clip, taught to the source list. Returns true when it changed.
    @discardableResult
    public func learnSource(_ who: SourceList.Identity, decision: ClipRecord.Review.Decision, tier: SourceTier) -> Bool {
        guard var list = try? sources(), list.learn(who, decision: decision, tier: tier) else { return false }
        return (try? list.save(sourcesURL)) != nil
    }

    /// The uploader of a clip with a stock library's watermark, blocked in the source list. Returns
    /// the list when it changed.
    public func blockSource(_ who: SourceList.Identity) -> SourceList? {
        guard var list = try? sources(), list.block(who) else { return nil }
        return (try? list.save(sourcesURL)) != nil ? list : nil
    }

    public func recordURL(_ id: String) -> URL { catalog.appendingPathComponent("\(id).json") }
    /// Page 1 is `<id>.jpg`; further pages `<id>-p2.jpg` and on.
    public func sheetURL(_ id: String, page: Int = 1) -> URL { sheets.appendingPathComponent(page == 1 ? "\(id).jpg" : "\(id)-p\(page).jpg") }

    /// Every page of a clip's contact sheet, in order.
    public func sheetURLs(_ record: ClipRecord) -> [URL] { (1...max(1, record.sheet?.pages ?? 1)).map { sheetURL(record.id, page: $0) } }

    /// Nil only when there is no record. One that cannot be read throws, so a run never
    /// mistakes it for a new clip and writes over what it held. Reads only this clip's own files (its catalog entry, and
    /// for one of CutGood's finds its usage notes), never the whole library (`LibraryStore`).
    public func record(_ id: String) throws -> ClipRecord? {
        try LibraryStore.shared.record(self, id: id)
    }

    /// Writes the catalog entry, and the sidecar beside the copy when the clip is in the library. A file that already
    /// holds the same record is left alone (nothing changed, so nothing is written and no reader is woken).
    ///
    /// The sidecar is the record without `locations` and `rev` (`ClipRecord.sidecarKey`): where copies are and the
    /// base's revision change with every verify pass and sync, and must never rewrite the files CutGood watches.
    public func save(_ record: ClipRecord) throws { try save(record, sidecar: true) }

    /// `sidecar: false` writes only the catalog entry: for a change no sidecar carries (`locations`, `rev`), so the
    /// files beside media are not even compared.
    ///
    /// On the home base's own folder (`claimRevisions`), a record whose catalog entry changed gets the library's next
    /// revision (`write` returns it); anywhere else `rev` is written as the record has it.
    public func save(_ record: ClipRecord, sidecar: Bool) throws {
        try write(record, sidecar: sidecar)
    }

    public var snapshotURL: URL { workspace.appendingPathComponent("catalog.snapshot.json") }

    /// Every record, fast: one read of the snapshot, then only the catalog files changed since it
    /// was written. On a spinning drive, reading 19,000 small files takes minutes; one big file
    /// takes seconds. Falls back to reading every file when there is no snapshot.
    public func loadRecords(progress: ((String) -> Void)? = nil) -> [ClipRecord] { loadRecords(refreshingSnapshot: false, progress: progress) }

    /// With `refreshingSnapshot`, keeps the next launch's reading fresh too: the record index (`RecordIndex`) is brought up
    /// to date whenever records change, and the older snapshot is rewritten only when the index can't be kept (opening an
    /// unchanged library writes nothing).
    ///
    /// Read through `LibraryStore`: in one process, a library unchanged since it was last read costs a few folder dates.
    public func loadRecords(refreshingSnapshot: Bool, progress: ((String) -> Void)? = nil) -> [ClipRecord] {
        guard LibraryStore.enabled else { return legacyLoadRecords(refreshingSnapshot: refreshingSnapshot, progress: progress) }
        let records = LibraryStore.shared.records(self, progress: progress)
        if refreshingSnapshot { LibraryStore.shared.keepSnapshot(self) }
        return records
    }

    /// The reading from before `LibraryStore` (snapshot, then every catalog file changed since, then Next's finds), kept
    /// to check the store against (`FINDGOOD_LIBRARY_STORE=0` turns the store off).
    func legacyLoadRecords(refreshingSnapshot: Bool, progress: ((String) -> Void)? = nil) -> [ClipRecord] {
        // A writer may update a record while a slow catalog read is underway. The snapshot
        // must only claim freshness through the start of that read, never its finish.
        let readStarted = Date()
        var byId: [String: ClipRecord] = [:]
        var since = Date.distantPast
        if let data = try? Data(contentsOf: snapshotURL), let snapshot = try? FileIO.decoder.decode(Snapshot.self, from: data) {
            for record in snapshot.records { byId[record.id] = record }
            since = snapshot.written
        }
        let keys: Set<URLResourceKey> = [.contentModificationDateKey]
        let files = (try? FileManager.default.contentsOfDirectory(at: catalog, includingPropertiesForKeys: Array(keys))) ?? []
        let changed = files.filter { url in
            guard url.pathExtension == "json" else { return false }
            guard byId[url.deletingPathExtension().lastPathComponent] != nil else { return true }
            // Two seconds of slack around the snapshot's own write.
            return ((try? url.resourceValues(forKeys: keys).contentModificationDate) ?? .distantFuture) > since.addingTimeInterval(-2)
        }
        progress?("Reading \(changed.count) changed records…")
        var complete = true
        for url in changed {
            do {
                let data = try Data(contentsOf: url)
                let record = try FileIO.decoder.decode(ClipRecord.self, from: data)
                byId[record.id] = record
            } catch { complete = false }
        }
        let present = Set(files.map { $0.deletingPathExtension().lastPathComponent })
        let records = byId.values.filter { present.contains($0.id) }
        if refreshingSnapshot, complete, !records.isEmpty, !changed.isEmpty || since == .distantPast || records.count != byId.count { writeSnapshot(records, written: readStarted) }
        return legacyNextRecords(Array(records))
    }

    /// Writes every record to the snapshot in one compact file, for the next fast load.
    public func writeSnapshot(_ records: [ClipRecord]) {
        writeSnapshot(records, written: Date())
    }

    func writeSnapshot(_ records: [ClipRecord], written: Date) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(Snapshot(written: written, records: records)) else { return }
        try? FileIO.writeAtomically(data, to: snapshotURL)
    }

    struct Snapshot: Codable {
        var written: Date
        var records: [ClipRecord]
    }

    /// Every record in the catalog, read file by file (slow on a spinning drive; see `loadRecords`).
    public func records() -> [ClipRecord] {
        let files = (try? FileManager.default.contentsOfDirectory(at: catalog, includingPropertiesForKeys: nil)) ?? []
        return legacyNextRecords(files.filter { $0.pathExtension == "json" }.compactMap { url in
            (try? Data(contentsOf: url)).flatMap { try? FileIO.decoder.decode(ClipRecord.self, from: $0) }
        })
    }

    /// Next's new finds need no catalog write until the curator indexes them. Usage is append-only. The way it was
    /// before `LibraryStore` (each record through JSON and Next's own merge), kept as the reference the store is checked against.
    func legacyNextRecords(_ records: [ClipRecord]) -> [ClipRecord] {
        guard info()?.kind == .overlay else { return records }
        var byId = Dictionary(records.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        for receipt in NextLibrarySidecars.receipts(in: root) {
            let saved = byId[receipt.id].flatMap { try? FileIO.encoder.encode($0) }
            if let data = NextLibrarySidecars.record(receipt, root: root, catalogued: saved),
               let record = try? FileIO.decoder.decode(ClipRecord.self, from: data) { byId[record.id] = record }
        }
        return byId.values.filter { record in
            guard let path = record.library?.relativePath, path.hasPrefix("Found/next-") else { return true }
            // An explicitly pruned Next file may still have an old catalog row. Reading never
            // recreates its sidecar or revives it from a snapshot.
            return FileManager.default.fileExists(atPath: root.appendingPathComponent(path).path)
        }
    }
}

/// `.findgood/library.json`: which library a folder is. They never mix: your own footage (B-roll,
/// distilled from the archive), footage found elsewhere (Overlay, pruned as videos are finished), and
/// the music CutGood makes (Music, `MusicTracks`). CutGood reads them and knows which is which from this file.
public struct LibraryInfo: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable, CaseIterable {
        case broll, overlay, music
        public var title: String {
            switch self {
            case .broll: "B-roll"
            case .overlay: "Overlay"
            case .music: "Music"
            }
        }
        /// Footage: searched, classified, sheeted, shot-indexed, hunted and pruned. Music is none of that.
        public var isFootage: Bool { self != .music }
        /// The two footage libraries.
        public static let footage: [Kind] = [.broll, .overlay]
    }
    public var schema = "findgood.library.v1"
    public var kind: Kind
    public var name: String
    public var created = Date()
    /// The library's permanent id (`lib_…`, `VaultID`): made the first time FindGood writes this file, never changed,
    /// and the same on every drive that holds this library. Nil in a file from before the vault until FindGood next
    /// writes it (`Library.ensureIdentity()`); reading never makes one.
    public var id: String?
    /// Who the library belongs to: a Good Junk organisation when signed in, else just a name.
    public var org: OrgRef?
    /// Names it had before, oldest first. A reader that remembered the library by name (CutGood's `broll:<name>`)
    /// still finds it. The folder on disk keeps its name.
    public var formerNames: [String]?

    public init(kind: Kind, name: String, id: String? = nil, org: OrgRef? = nil, formerNames: [String]? = nil) {
        self.kind = kind; self.name = name; self.id = id; self.org = org; self.formerNames = formerNames
    }

    private enum CodingKeys: String, CodingKey { case schema, kind, name, created, id, org, formerNames }

    /// CutGood labels a Music library with only `schema`, `kind` and `name`; the rest take defaults. A file from before
    /// the vault has no `id`, `org` or `formerNames`. Present but unreadable, they make the file unreadable, so it is
    /// left alone rather than given a second id or losing its old names.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        schema = try c.decodeIfPresent(String.self, forKey: .schema) ?? "findgood.library.v1"
        kind = try c.decode(Kind.self, forKey: .kind)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        created = (try? c.decodeIfPresent(Date.self, forKey: .created)) ?? Date()
        id = try c.decodeIfPresent(String.self, forKey: .id)
        org = try c.decodeIfPresent(OrgRef.self, forKey: .org)
        formerNames = try c.decodeIfPresent([String].self, forKey: .formerNames)
    }

    /// A new name; the old one goes into `formerNames` (once), and a former name taken back leaves that list.
    /// Blank names are ignored.
    public mutating func rename(to newName: String) {
        let newName = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !newName.isEmpty, newName != name else { return }
        var former = formerNames ?? []
        if !name.isEmpty, !former.contains(name) { former.append(name) }
        former.removeAll { $0 == newName }
        formerNames = former.isEmpty ? nil : former
        name = newName
    }

    /// Whether the library is called this now or was once (exact words, as CutGood stored them).
    public func isNamed(_ candidate: String) -> Bool { candidate == name || (formerNames ?? []).contains(candidate) }
}

extension Library {
    /// Throws when the folder is the Music library: footage work (classifying, copying, shot indexing) never
    /// runs there. `what` is the work, in words ("index shots in").
    public func refuseIfMusic(_ what: String) throws {
        guard info()?.kind == .music else { return }
        throw FindGoodError.invalid("\(root.path) is the Music library. It holds music, not footage, so FindGood doesn't \(what) it.")
    }
}

enum FileIO {
    static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()

    /// As `encoder`, for the sidecar beside media: the record without `locations` and `rev` (`ClipRecord.sidecarKey`).
    static let sidecarEncoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        encoder.userInfo[ClipRecord.sidecarKey] = true
        return encoder
    }()

    static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()

    /// To a scratch file beside `url`, then moved into place: a reader never sees half a file.
    static func writeAtomically(_ data: Data, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
    }

    /// As `writeAtomically`, and flushed to the disk (`F_FULLFSYNC`) before it is moved into place, then the folder too:
    /// after a power cut the file holds the old bytes or the new ones, never a cut-off mix.
    static func writeDurably(_ data: Data, to url: URL) throws {
        let folder = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let scratch = folder.appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString).tmp")
        func failed(_ what: String) -> FindGoodError { .invalid("FindGood couldn't \(what) \(url.path): \(String(cString: strerror(errno))).") }
        let fd = open(scratch.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o644)
        guard fd >= 0 else { throw failed("write") }
        var moved = false
        defer { if !moved { unlink(scratch.path) } }
        do {
            defer { close(fd) }
            try data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
                var done = 0
                while done < bytes.count {
                    let wrote = write(fd, bytes.baseAddress! + done, bytes.count - done)
                    if wrote < 0 { if errno == EINTR { continue }; throw failed("write") }
                    done += wrote
                }
            }
            guard fcntl(fd, F_FULLFSYNC) == 0 || fsync(fd) == 0 else { throw failed("flush") }
        }
        guard rename(scratch.path, url.path) == 0 else { throw failed("save") }
        moved = true
        let folderFD = open(folder.path, O_RDONLY | O_CLOEXEC)
        if folderFD >= 0 { _ = fsync(folderFD); close(folderFD) }
    }

    /// As `writeAtomically`, unless the file already holds exactly these bytes: then nothing is written, so its date,
    /// its folder's date (which CutGood watches) and every watch on it stay quiet. True when it wrote.
    @discardableResult
    static func writeIfChanged(_ data: Data, to url: URL) throws -> Bool {
        if let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize, size == data.count,
           let old = try? Data(contentsOf: url), old == data { return false }
        try writeAtomically(data, to: url)
        return true
    }
}
