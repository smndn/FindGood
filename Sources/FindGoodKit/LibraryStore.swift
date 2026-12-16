import Foundation
import os
import CutGoodCore

/// Every library's records as last read, kept in this process and brought up to date by reading only what changed
/// (docs/PERFORMANCE.md). `Library.loadRecords` and `Library.record` answer from here, so the take-in, a hunt, the
/// Good Junk worker's sweeps and the app all share one read of each library instead of each reading it whole.
///
/// What it checks, cheaply: the catalog folder is listed with each file's time and size (no file opened), and only new
/// or changed files are read, so an edit made in place by another program is seen at once. Next's folders, whose
/// files CutGood only ever adds (never rewrites), are listed again only when the dates of `Found/` or a Next folder
/// moved (`NextLibrarySidecars.changeStamp`), or every `fullCheckEvery` seconds anyway, or right after a change that
/// came within the file system's date resolution of the last look (`racySlack`).
///
/// The records on disk stay the truth; this is only what was read from them. The persistent index
/// (`RecordIndex`, `.findgood/cache/`) lets a new process start from the last process's reading.
public final class LibraryStore: @unchecked Sendable {
    public static let shared = LibraryStore()
    /// Off (`FINDGOOD_LIBRARY_STORE=0`) reads the old way, every call reading the whole library (for checking against).
    public static var enabled = ProcessInfo.processInfo.environment["FINDGOOD_LIBRARY_STORE"] != "0"

    /// How long Next's folder dates are trusted before its folders are listed again anyway.
    public var fullCheckEvery: TimeInterval = 30
    /// How long the catalog folder's date is trusted before its files' times and sizes are listed again: 0, every read
    /// lists them (a few milliseconds for thousands of records, and an in-place edit is never missed).
    public var catalogCheckEvery: TimeInterval = 0
    /// A folder changed this soon after it was last listed may hide a second change in the same tick of its clock: HFS+
    /// keeps whole seconds and exFAT even ones, so 2.5 s there; APFS keeps nanoseconds, so a moment is enough.
    static func racySlack(_ library: Library) -> TimeInterval {
        var info = statfs()
        guard statfs(library.root.path, &info) == 0 else { return 2.5 }
        let type = withUnsafeBytes(of: &info.f_fstypename) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        return type == "apfs" ? 0.05 : 2.5
    }

    private let lock = NSLock()
    private var slots: [String: Slot] = [:]

    init() {}

    /// One library's reading. `refreshing` keeps one refresh at a time; `state` guards the rest.
    final class Slot: @unchecked Sendable {
        let refreshing = NSLock()
        let state = NSLock()
        /// Catalog entries by id: the file's time and size when read, and what it held (nil: it couldn't be read).
        var catalog: [String: Catalogued] = [:]
        var catalogFolder: Date?
        var listedAt: Date = .distantPast
        var loaded = false
        /// Next's finds: each folder as last scanned, and the sidecars of finds not catalogued, by path.
        var next = NextState()
        /// The merged records as last handed out, and a number that goes up whenever they change.
        var records: [ClipRecord] = []
        var byId: [String: Int] = [:]
        var generation = 0
        var dirty = true
        /// The legacy snapshot is behind the catalog (written only when the record index can't be kept).
        var snapshotStale = true
        /// `racySlack` for the library's file system, worked out once.
        var slack: TimeInterval?
        var kind: LibraryInfo.Kind?
        var info: (stamp: FileStamp?, value: LibraryInfo?)?
        /// Diagnostics: reads of catalog files and of Next files, full listings, and refreshes that found nothing new.
        var stats = Stats()
    }

    struct Catalogued: Sendable {
        var stamp: FileStamp
        var record: ClipRecord?
        /// The file at this stamp couldn't be read: `record` is what was read of it before, if anything. Never written to
        /// the index or the snapshot as current, and not read again until the file changes.
        var failed = false
    }

    /// What has been read and checked so far (tests and the bench).
    public struct Stats: Sendable, Equatable {
        public var catalogReads = 0
        public var nextReads = 0
        public var listings = 0
        public var unchanged = 0
        public var refreshes = 0
        public var fromIndex = 0
        public var fromSnapshot = 0
    }

    struct NextState: Sendable {
        /// Found/ and each Next folder's date when scanned.
        var stamps: [String: Date] = [:]
        var folders: [NextLibrarySidecars.Folder] = []
        var scannedAt: Date = .distantPast
        /// Receipts by id (in scan order), with the folder each is in.
        var receipts: [String: [(folder: Int, item: NextLibrarySidecars.Folder.Item)]] = [:]
        /// Sidecars of finds not catalogued: by path, the file's stamp, the record and any `projectId`s in its usage.
        var sidecars: [String: (stamp: FileStamp, record: ClipRecord?, projectIds: [String?])] = [:]
        /// Usage notes read, by note path and stamp.
        var uses: [String: (stamp: FileStamp, use: NextLibrarySidecars.Use?)] = [:]
        var valid = false
    }

    func slot(_ library: Library) -> Slot {
        let key = library.root.standardizedFileURL.path
        lock.lock(); defer { lock.unlock() }
        if let slot = slots[key] { return slot }
        let slot = Slot()
        slots[key] = slot
        return slot
    }

    /// Forget everything kept (tests, and a library chosen again).
    public func forget(_ library: Library? = nil) {
        lock.lock(); defer { lock.unlock() }
        if let library { slots[library.root.standardizedFileURL.path] = nil } else { slots = [:] }
    }

    public func stats(_ library: Library) -> Stats {
        let slot = slot(library)
        return slot.state.withLock { slot.stats }
    }

    /// A number that changes whenever the library's records do (as this process has read them).
    public func generation(_ library: Library) -> Int {
        let slot = slot(library)
        return slot.state.withLock { slot.generation }
    }

    // MARK: Reading

    /// Every record, as `Library.loadRecords` promises: the catalog, and in an Overlay library Next's finds with their
    /// usage notes folded in.
    func records(_ library: Library, progress: ((String) -> Void)?, now: Date = Date()) -> [ClipRecord] {
        let slot = slot(library)
        slot.refreshing.lock(); defer { slot.refreshing.unlock() }
        return autoreleasepool { refresh(slot, library, progress: progress, now: now) }
    }

    private func slack(_ slot: Slot, _ library: Library) -> TimeInterval {
        if let known = slot.state.withLock({ slot.slack }) { return known }
        let slack = Self.racySlack(library)
        slot.state.withLock { slot.slack = slack }
        return slack
    }

    /// The library's kind, read again only when `library.json` changes.
    func kind(_ library: Library) -> LibraryInfo.Kind? {
        let slot = slot(library)
        let stamp = FileStamp(library.infoURL)
        if let info = slot.state.withLock({ slot.info }), info.stamp == stamp { return info.value?.kind }
        let value = library.info()
        slot.state.withLock { slot.info = (stamp, value) }
        return value?.kind
    }

    private func refresh(_ slot: Slot, _ library: Library, progress: ((String) -> Void)?, now: Date) -> [ClipRecord] {
        slot.state.withLock { slot.stats.refreshes += 1 }
        let overlay = kind(library) == .overlay
        var changed = false
        if !slot.loaded {
            loadFirst(slot, library, progress: progress, now: now)
            changed = true
        } else {
            changed = refreshCatalog(slot, library, progress: progress, now: now)
        }
        if overlay, refreshNext(slot, library, now: now) { changed = true }
        if !overlay, slot.next.valid { slot.next = NextState(); changed = true }
        if changed || slot.dirty {
            let merged = merge(slot, library, overlay: overlay)
            slot.state.withLock {
                slot.records = merged
                slot.byId = Dictionary(merged.enumerated().map { ($0.element.id, $0.offset) }, uniquingKeysWith: { a, _ in a })
                slot.generation += 1
                slot.dirty = false
            }
            RecordIndex.shared.didChange(library, slot: slot)
        } else {
            slot.state.withLock { slot.stats.unchanged += 1 }
        }
        return slot.state.withLock { slot.records }
    }

    /// The first read in this process: the persistent index when it is there and sound, else the legacy snapshot, then
    /// whatever changed since; else every file.
    private func loadFirst(_ slot: Slot, _ library: Library, progress: ((String) -> Void)?, now: Date) {
        let listing = listCatalog(library)
        slot.state.withLock { slot.stats.listings += 1 }
        var kept: [String: Catalogued] = [:]
        /// What was read of each record before, whatever its file says now: kept for a file that can't be read now.
        var before: [String: ClipRecord] = [:]
        var source = "files"
        var snapshotIds = Set<String>()
        if let indexed = RecordIndex.shared.load(library) {
            kept = indexed
            for (id, entry) in indexed { before[id] = entry.record }
            source = "index"
            slot.state.withLock { slot.stats.fromIndex += 1 }
        } else if let snapshot = Self.readSnapshot(library) {
            // Only what is older than the snapshot (with the same slack the snapshot always had) is taken from it.
            before = snapshot.records
            snapshotIds = Set(snapshot.records.keys)
            for (id, stamp) in listing.files {
                guard let record = snapshot.records[id], stamp.modified <= snapshot.written.timeIntervalSinceReferenceDate - 2 else { continue }
                kept[id] = Catalogued(stamp: stamp, record: record)
            }
            source = "snapshot"
            slot.state.withLock { slot.stats.fromSnapshot += 1 }
        }
        var catalog: [String: Catalogued] = [:]
        var toRead: [(String, FileStamp)] = []
        for (id, stamp) in listing.files {
            if let entry = kept[id], entry.stamp == stamp { catalog[id] = entry } else { toRead.append((id, stamp)) }
        }
        progress?("Reading \(toRead.count) changed records…")
        var lastResort: SnapshotRead??
        for (id, read) in readCatalog(library, toRead) {
            var entry = read
            // A file that can't be read now keeps what was read of it before (as the snapshot always did): the index's
            // row, else the older snapshot's (read only for this).
            if entry.failed {
                entry.record = before[id]
                if entry.record == nil, source == "index" {
                    if lastResort == nil { lastResort = .some(Self.readSnapshot(library)) }
                    entry.record = lastResort??.records[id]
                }
            }
            catalog[id] = entry
        }
        let snapshotCurrent = source == "snapshot" && toRead.isEmpty && snapshotIds == Set(listing.files.keys)
        slot.state.withLock {
            slot.catalog = catalog
            slot.catalogFolder = listing.folder
            slot.listedAt = now
            slot.loaded = true
            slot.dirty = true
            slot.snapshotStale = !snapshotCurrent
            slot.stats.catalogReads += toRead.count
        }
        if source == "index" {
            // A few rows checked against their files in the background: a cache that disagrees is thrown away and the
            // library read again the old way.
            DispatchQueue.global(qos: .utility).async {
                guard !RecordIndex.shared.spotCheck(library, catalog: catalog) else { return }
                slot.state.withLock { slot.loaded = false; slot.dirty = true }
            }
        }
        storeLog.debug("first read of \(library.root.lastPathComponent, privacy: .public): \(catalog.count) records from \(source, privacy: .public), \(toRead.count) files read")
    }

    /// The catalog as it is now, reading only what changed. True when anything did.
    private func refreshCatalog(_ slot: Slot, _ library: Library, progress: ((String) -> Void)?, now: Date) -> Bool {
        let folder = FileStamp.date(library.catalog)
        let (previous, listedAt) = slot.state.withLock { (slot.catalogFolder, slot.listedAt) }
        let racy = previous.map { abs($0.timeIntervalSince(listedAt)) < slack(slot, library) } ?? true
        if folder == previous, folder != nil, !racy, now.timeIntervalSince(listedAt) < catalogCheckEvery { return false }
        let listing = listCatalog(library)
        var catalog = slot.state.withLock { slot.catalog }
        var toRead: [(String, FileStamp)] = []
        for (id, stamp) in listing.files where catalog[id]?.stamp != stamp { toRead.append((id, stamp)) }
        let gone = catalog.keys.filter { listing.files[$0] == nil }
        if !toRead.isEmpty { progress?("Reading \(toRead.count) changed records…") }
        for id in gone { catalog[id] = nil }
        for (id, read) in readCatalog(library, toRead) {
            var entry = read
            if entry.failed { entry.record = catalog[id]?.record }
            catalog[id] = entry
        }
        let changed = !toRead.isEmpty || !gone.isEmpty
        slot.state.withLock {
            slot.catalog = catalog
            slot.catalogFolder = listing.folder
            slot.listedAt = now
            slot.stats.listings += 1
            slot.stats.catalogReads += toRead.count
            if changed { slot.dirty = true; slot.snapshotStale = true }
        }
        return changed
    }

    /// The catalog folder's files by id, with their times and sizes: one pass of `readdir` and `fstatat`, no file opened
    /// (thousands of files in a few milliseconds).
    private func listCatalog(_ library: Library) -> (folder: Date?, files: [String: FileStamp]) {
        let folder = FileStamp.date(library.catalog)
        var files: [String: FileStamp] = [:]
        guard let dir = opendir(library.catalog.path) else { return (folder, files) }
        defer { closedir(dir) }
        let fd = dirfd(dir)
        while let entry = readdir(dir) {
            let length = Int(entry.pointee.d_namlen)
            let name: String = withUnsafeBytes(of: &entry.pointee.d_name) { raw in
                String(decoding: raw.prefix(length), as: UTF8.self)
            }
            // As `pathExtension == "json"` reads it: "x.json" is x; ".json" alone has no extension.
            guard name.hasSuffix(".json"), name != ".json" else { continue }
            var st = stat()
            let found = withUnsafeBytes(of: &entry.pointee.d_name) { raw in
                raw.withMemoryRebound(to: CChar.self) { fstatat(fd, $0.baseAddress!, &st, 0) == 0 }
            }
            guard found, st.st_mode & S_IFMT == S_IFREG else { continue }
            files[String(name.dropLast(5))] = FileStamp(st)
        }
        return (folder, files)
    }

    /// Reads and decodes catalog files, a few at a time across cores for a big batch (a first read, a drive brought back).
    private func readCatalog(_ library: Library, _ files: [(String, FileStamp)]) -> [(String, Catalogued)] {
        guard !files.isEmpty else { return [] }
        let read: (JSONDecoder, String, FileStamp) -> Catalogued = { decoder, id, stamp in
            autoreleasepool {
                let record = (try? Data(contentsOf: library.recordURL(id))).flatMap { try? decoder.decode(ClipRecord.self, from: $0) }
                // Read again if it changed while being read.
                let after = FileStamp(library.recordURL(id)) ?? stamp
                return Catalogued(stamp: after == stamp ? stamp : FileStamp.unknown, record: record, failed: record == nil)
            }
        }
        if files.count < 64 { return files.map { ($0.0, read(FileIO.decoder, $0.0, $0.1)) } }
        return Self.parallel(files, width: Self.readWidth, context: Self.makeDecoder) { read($0, $1.0, $1.1) }.enumerated().map { (files[$0.offset].0, $0.element) }
    }

    /// Bounded: a drive serves a few reads at a time well and many badly, and decoding is the rest.
    static let readWidth: Int = {
        // The performance cores (4 on a Mac mini M4, 8 on an M2 Max), at most 4.
        var cores: Int32 = 0
        var size = MemoryLayout<Int32>.size
        let performance = sysctlbyname("hw.perflevel0.logicalcpu", &cores, &size, nil, 0) == 0 && cores > 0 ? Int(cores) : ProcessInfo.processInfo.activeProcessorCount / 2
        return max(1, min(4, performance))
    }()

    /// A decoder of its own for each thread of a parallel read (one shared decoder makes the threads wait on each other).
    static func makeDecoder() -> JSONDecoder { let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601; return d }

    /// `transform` over `items` on up to `width` threads, in order; each run of items shares one `context` (a decoder).
    static func parallel<T, R, C>(_ items: [T], width: Int, context: () -> C, _ transform: (C, T) -> R) -> [R] {
        guard width > 1, items.count > 1 else { let c = context(); return items.map { transform(c, $0) } }
        var results = [R?](repeating: nil, count: items.count)
        // `width` runs at once, no more (concurrentPerform runs every iteration it's given across every core it can,
        // efficiency cores too, where the same decoding costs about twice the CPU).
        let chunks = min(items.count, width)
        let size = (items.count + chunks - 1) / chunks
        let resultLock = NSLock()
        withoutActuallyEscaping(transform) { transform in
            withoutActuallyEscaping(context) { context in
                DispatchQueue.concurrentPerform(iterations: chunks) { chunk in
                    let start = chunk * size, end = min(items.count, start + size)
                    guard start < end else { return }
                    let c = context()
                    var local: [(Int, R)] = []
                    local.reserveCapacity(end - start)
                    for index in start..<end { local.append((index, transform(c, items[index]))) }
                    resultLock.withLock { for (index, value) in local { results[index] = value } }
                }
            }
        }
        return results.map { $0! }
    }

    /// Next's finds as they are now. True when anything changed.
    private func refreshNext(_ slot: Slot, _ library: Library, now: Date) -> Bool {
        let found = library.root.appendingPathComponent("Found")
        var stamps: [String: Date] = [:]
        if let date = FileStamp.date(found) { stamps[found.path] = date }
        let folders = NextLibrarySidecars.folders(in: library.root)
        for folder in folders { if let date = FileStamp.date(folder) { stamps[folder.path] = date } }
        var next = slot.state.withLock { slot.next }
        let tick = slack(slot, library)
        let racy = next.stamps.values.contains { abs($0.timeIntervalSince(next.scannedAt)) < tick }
        if next.valid, next.stamps == stamps, !racy, now.timeIntervalSince(next.scannedAt) < fullCheckEvery { return false }
        // Folders whose date hasn't moved come back as scanned before (their receipts aren't read again).
        let scanned = NextLibrarySidecars.scan(library.root, reusing: next.valid ? next.folders : [], slack: tick)
        var receipts: [String: [(folder: Int, item: NextLibrarySidecars.Folder.Item)]] = [:]
        var sidecars: [String: (stamp: FileStamp, record: ClipRecord?, projectIds: [String?])] = [:]
        var uses: [String: (stamp: FileStamp, use: NextLibrarySidecars.Use?)] = [:]
        var reads = 0
        // Finds with a readable catalog entry take it; the rest are read from the sidecar beside them.
        let catalogIds = slot.state.withLock { Set(slot.catalog.compactMap { $0.value.record?.id == $0.key ? $0.key : nil }) }
        for (index, folder) in scanned.enumerated() {
            for item in folder.receipts {
                receipts[item.receipt.id, default: []].append((index, item))
                // A find FindGood hasn't catalogued: its sidecar is its record.
                if !catalogIds.contains(item.receipt.id) {
                    let path = item.receipt.relativePath
                    let url = library.root.appendingPathComponent(path + ".findgood.json")
                    let stamp = FileStamp(url) ?? FileStamp(seconds: 0, nanoseconds: 0, size: -1)
                    if let kept = next.sidecars[path], kept.stamp == stamp { sidecars[path] = kept }
                    else {
                        reads += 1
                        sidecars[path] = autoreleasepool { Self.readSidecar(url, stamp: stamp) }
                    }
                }
                let name = (item.receipt.relativePath as NSString).lastPathComponent
                for note in folder.notes[name] ?? [] {
                    let stamp = FileStamp(modified: note.modified, size: note.size)
                    if let kept = next.uses[note.url.path], kept.stamp == stamp { uses[note.url.path] = kept; continue }
                    reads += 1
                    let use = (try? Data(contentsOf: note.url)).flatMap { try? Self.useDecoder.decode(NextLibrarySidecars.Use.self, from: $0) }
                    uses[note.url.path] = (stamp, use)
                }
            }
        }
        let changed = !next.valid || next.receipts.count != receipts.count || next.sidecars.count != sidecars.count
            || next.uses.count != uses.count || reads > 0 || next.folders.map(\.url) != scanned.map(\.url)
            || zip(next.folders, scanned).contains { $0.receipts.map(\.receipt.relativePath) != $1.receipts.map(\.receipt.relativePath) }
        next = NextState(stamps: stamps, folders: scanned, scannedAt: now, receipts: receipts, sidecars: sidecars, uses: uses, valid: true)
        slot.state.withLock {
            slot.next = next
            slot.stats.nextReads += reads
            if changed { slot.dirty = true }
        }
        return changed
    }

    static let useDecoder = NextLibrarySidecars.decoder()

    private struct RawUsage: Decodable {
        struct Entry: Decodable { var projectId: String? }
        var usage: [Entry]?
    }

    /// A Next sidecar as its record, with the `projectId` each usage entry carries (the record type has no place for it,
    /// and Next's merge matches by it).
    static func readSidecar(_ url: URL, stamp: FileStamp) -> (stamp: FileStamp, record: ClipRecord?, projectIds: [String?]) {
        guard let data = try? Data(contentsOf: url) else { return (stamp, nil, []) }
        let record = try? FileIO.decoder.decode(ClipRecord.self, from: data)
        let ids = (try? FileIO.decoder.decode(RawUsage.self, from: data))?.usage?.map(\.projectId) ?? []
        return (stamp, record, ids)
    }

    /// The catalog and Next's finds as one list, each find's usage notes folded in (`nextMerge`), without a pruned Next
    /// file's old catalog row.
    private func merge(_ slot: Slot, _ library: Library, overlay: Bool) -> [ClipRecord] {
        let (catalog, next) = slot.state.withLock { (slot.catalog, slot.next) }
        var byId: [String: ClipRecord] = [:]
        byId.reserveCapacity(catalog.count + next.sidecars.count)
        // A catalog file counts under the id it holds only when that is its name (as the snapshot reading had it).
        for (id, entry) in catalog { if let record = entry.record, record.id == id { byId[id] = record } }
        guard overlay else { return Array(byId.values) }
        for (index, folder) in next.folders.enumerated() {
            for item in folder.receipts {
                let receipt = item.receipt
                let name = (receipt.relativePath as NSString).lastPathComponent
                let notes = (folder.notes[name] ?? []).compactMap { next.uses[$0.url.path]?.use }.filter { $0.id == receipt.id }
                var base: ClipRecord, rawIds: [String?]
                if let catalogued = byId[receipt.id] {
                    base = catalogued; rawIds = []
                } else if let sidecar = next.sidecars[receipt.relativePath], let record = sidecar.record, record.id == receipt.id {
                    base = record; rawIds = sidecar.projectIds
                } else { continue }
                _ = index
                Self.nextMerge(&base, uses: notes, rawProjectIds: rawIds)
                byId[receipt.id] = base
            }
        }
        return byId.values.filter { record in
            guard let path = record.library?.relativePath, path.hasPrefix("Found/next-") else { return true }
            // An explicitly pruned Next file may still have an old catalog row. Reading never
            // recreates its sidecar or revives it from a snapshot.
            return FileManager.default.fileExists(atPath: library.root.appendingPathComponent(path).path)
        }
    }

    /// Next's usage notes folded into a record exactly as `NextLibrarySidecars.record` folds them into its JSON: a note
    /// counts once per video (by its id, or its title), and the record always has a usage list after.
    /// `rawProjectIds`: the `projectId`s of the usage entries as they were written (a sidecar from Next), by position.
    static func nextMerge(_ record: inout ClipRecord, uses: [NextLibrarySidecars.Use], rawProjectIds: [String?] = []) {
        var usage = record.usage ?? []
        var projectIds = rawProjectIds + Array(repeating: nil, count: max(0, usage.count - rawProjectIds.count))
        for use in uses where !zip(usage, projectIds).contains(where: { $0.1 == use.projectId || $0.0.project == use.project }) {
            usage.append(ClipRecord.Usage(project: use.project, at: use.at))
            projectIds.append(use.projectId)
        }
        record.usage = usage
    }

    // MARK: One record

    /// One record by id, reading only its own files: its catalog entry, and for one of Next's finds its receipt's notes
    /// (found through the receipts this process has scanned, scanned again only when a Next folder changed).
    func record(_ library: Library, id: String, now: Date = Date()) throws -> ClipRecord? {
        let url = library.recordURL(id)
        let overlay = kind(library) == .overlay
        var record: ClipRecord?
        if let data = try? Data(contentsOf: url) {
            do { record = try FileIO.decoder.decode(ClipRecord.self, from: data) }
            catch { throw FindGoodError.invalid("The record \(id).json could not be read, so it was left alone: \(error)") }
        } else if FileManager.default.fileExists(atPath: url.path) {
            // There, but not readable (permissions, a drive going away): not mistaken for a new clip.
            _ = try Data(contentsOf: url)
        }
        guard overlay else { return record }
        let slot = slot(library)
        slot.refreshing.lock()
        _ = refreshNext(slot, library, now: now)
        let next = slot.state.withLock { slot.next }
        slot.refreshing.unlock()
        let catalogued = record != nil
        for (folderIndex, item) in next.receipts[id] ?? [] {
            let folder = next.folders[folderIndex]
            let receipt = item.receipt
            let name = (receipt.relativePath as NSString).lastPathComponent
            var rawIds: [String?] = []
            if record == nil, !catalogued {
                let sidecarURL = library.root.appendingPathComponent(receipt.relativePath + ".findgood.json")
                let sidecar = next.sidecars[receipt.relativePath] ?? Self.readSidecar(sidecarURL, stamp: FileStamp(sidecarURL) ?? FileStamp(seconds: 0, nanoseconds: 0, size: -1))
                guard let found = sidecar.record, found.id == receipt.id else { continue }
                record = found; rawIds = sidecar.projectIds
            }
            let notes = (folder.notes[name] ?? []).compactMap { note -> NextLibrarySidecars.Use? in
                if let kept = next.uses[note.url.path], kept.stamp == FileStamp(modified: note.modified, size: note.size) { return kept.use }
                return (try? Data(contentsOf: note.url)).flatMap { try? Self.useDecoder.decode(NextLibrarySidecars.Use.self, from: $0) }
            }.filter { $0.id == receipt.id }
            if var merged = record {
                Self.nextMerge(&merged, uses: notes, rawProjectIds: rawIds)
                record = merged
            }
        }
        if let path = record?.library?.relativePath, path.hasPrefix("Found/next-"),
           !FileManager.default.fileExists(atPath: library.root.appendingPathComponent(path).path) { return nil }
        return record
    }

    // MARK: Writes from this process

    /// A record this process just saved: kept as written, so the next read needn't read it back.
    func saved(_ record: ClipRecord, data: Data, in library: Library) {
        let slot = slot(library)
        guard let stamp = FileStamp(library.recordURL(record.id)) else { return }
        slot.state.withLock {
            guard slot.loaded else { return }
            slot.catalog[record.id] = Catalogued(stamp: stamp, record: record)
            slot.dirty = true
            slot.snapshotStale = true
        }
        RecordIndex.shared.saved(record, data: data, stamp: stamp, in: library)
    }

    // MARK: The legacy snapshot

    /// `loadRecords(refreshingSnapshot: true)`: the next launch should start from what was read. The record index is
    /// written on every change; the older snapshot (one file of every record) only when no index can be kept.
    func keepSnapshot(_ library: Library) {
        guard !RecordIndex.shared.enabled else { return }
        let slot = slot(library)
        let (stale, catalog, listedAt) = slot.state.withLock { (slot.snapshotStale, slot.catalog, slot.listedAt) }
        // A failed read never certifies what was kept of it as current.
        guard stale, !catalog.isEmpty, catalog.values.allSatisfy({ $0.record != nil && !$0.failed && $0.stamp.size >= 0 }) else { return }
        library.writeSnapshot(catalog.values.compactMap(\.record), written: listedAt)
        slot.state.withLock { slot.snapshotStale = false }
    }

    struct SnapshotRead {
        var written: Date
        var records: [String: ClipRecord]
    }

    static func readSnapshot(_ library: Library) -> SnapshotRead? {
        autoreleasepool {
            guard let data = try? Data(contentsOf: library.snapshotURL),
                  let snapshot = try? FileIO.decoder.decode(Library.Snapshot.self, from: data) else { return nil }
            var records: [String: ClipRecord] = [:]
            for record in snapshot.records { records[record.id] = record }
            return SnapshotRead(written: snapshot.written, records: records)
        }
    }
}

let storeLog = Logger(subsystem: "org.cutgood.findgood", category: "library-store")

extension FileStamp {
    static func date(_ url: URL) -> Date? { try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate }
}
