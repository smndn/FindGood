import Foundation
import CryptoKit
import os

// FindGood's libraries as CutGood reads them (FindGood repo: docs/RECORD_FORMAT.md, "The contract with
// CutGood"): `.findgood/library.json` says which library a folder is, and each clip is a media file with
// `<file>.findgood.json` beside it. CutGood reads the sidecars only, never FindGood's internals, and
// writes into a library only where Simon drops his own files: an Overlay library's `Yours/` and `Memes/`
// (`OverlayOwnMedia.store`), which FindGood takes in and records itself (docs/OWN_MEDIA.md).

public struct FindGoodLibrary: Equatable, Hashable, Sendable {
    public var root: URL
    /// broll | overlay | memes | music
    public var kind: String
    public var name: String

    /// The library a folder is, or nil when it isn't one. A folder from before library.json is B-roll.
    public static func at(_ root: URL) -> FindGoodLibrary? {
        guard isLibrary(root) else { return nil }
        let workspace = root.appendingPathComponent(".findgood", isDirectory: true)
        struct Info: Decodable { let kind: String?; let name: String? }
        let info = (try? Data(contentsOf: workspace.appendingPathComponent("library.json"))).flatMap { try? JSONDecoder().decode(Info.self, from: $0) }
        return FindGoodLibrary(root: root.standardizedFileURL, kind: info?.kind ?? "broll", name: info?.name ?? root.lastPathComponent)
    }

    /// Whether a folder is a library: it holds a `.findgood` folder.
    public static func isLibrary(_ folder: URL) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: folder.appendingPathComponent(".findgood", isDirectory: true).path, isDirectory: &isDirectory)
            && isDirectory.boolValue
    }

    /// Libraries on attached drives (a few folders deep under /Volumes) and in `extra` folders. A library
    /// may sit right inside another's folder (a drive that was one library, later split into a B-roll and
    /// an Overlay folder, keeps the old `.findgood` at its top): a library's own folders are looked at
    /// too, no deeper, since below them is its media.
    public static func attached(extra: [URL] = [], volumes: URL = URL(fileURLWithPath: "/Volumes"), depth: Int = 3) -> [FindGoodLibrary] {
        var found: [FindGoodLibrary] = []
        var seen = Set<String>()
        func visit(_ url: URL, _ level: Int, inLibrary: Bool = false) {
            // A drive that is not responding is left alone: listing it would wait for good.
            guard DriveHealth.shared.isResponding(url), seen.insert(url.standardizedFileURL.path).inserted else { return }
            let library = at(url)
            if let library { found.append(library) }
            guard level < depth, !inLibrary else { return }
            let children = (try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])) ?? []
            for child in children where (try? child.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                // Media folders are deep and wide; libraries sit near the top of a drive.
                if ["Found", "Recordings", "Library", "System", "Applications", "Users", "private"].contains(child.lastPathComponent) { continue }
                visit(child, level + 1, inLibrary: library != nil)
            }
        }
        // An added folder may contain libraries, just like a mounted volume. Start
        // its bounded search here rather than treating it as already at the limit.
        for url in extra { visit(url, 0) }
        for volume in (try? FileManager.default.contentsOfDirectory(at: volumes, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? [] {
            visit(volume, 1)
        }
        return found
    }

    public func url(of relativePath: String) -> URL { root.appendingPathComponent(relativePath) }

    /// Every clip with a sidecar (clips in the library, not ones still being copied), for searching.
    /// Walking every sidecar on a big drive is slow, so the clips are kept per library (`LibraryIndexes`)
    /// until its catalog folder (`.findgood/catalog`, which FindGood writes whenever it files a clip)
    /// changes, and then only the sidecars that changed are read again.
    public func clips() -> [LibraryClip] { LibraryIndexes.shared.fresh(self).clips }

    /// When the library last filed or dropped a clip: its catalog folder's modification time (the
    /// workspace's for an older library without one); nil when there is no workspace to stamp. The rest
    /// of `.findgood` (FindGood's index, sheets and projects) changes all the time and says nothing.
    func catalogStamp() -> Date? {
        let workspace = root.appendingPathComponent(".findgood", isDirectory: true)
        let catalog = (try? workspace.appendingPathComponent("catalog", isDirectory: true)
            .resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
            ?? (try? workspace.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
        return [catalog, kind == "overlay" ? NextLibrarySidecars.changeStamp(in: root) : nil].compactMap { $0 }.max()
    }

    /// Forget the kept clips (every library's) and their Quick Find indexes, so the next `clips()`
    /// walks the drives again. The saved indexes stay: a walk still reads only what changed.
    public static func forgetCachedClips() { LibraryIndexes.shared.forget() }

    /// Whether a walk of this library leaves `folder` out: a library of its own kept inside this one's
    /// folder, whose clips are its own (and whose paths are from its own folder).
    func skips(_ folder: URL) -> Bool {
        (try? folder.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true && Self.isLibrary(folder)
    }

    /// The clips as the sidecars say now, walking the whole library and reading every sidecar.
    public func readClips() -> [LibraryClip] {
        guard kind != "music" else { return [] }
        guard let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsPackageDescendants]) else { return [] }
        var clips: [LibraryClip] = []
        for case let url as URL in walker {
            if url.lastPathComponent == ".findgood" || skips(url) { walker.skipDescendants(); continue }
            guard url.lastPathComponent.hasSuffix(".findgood.json"), let data = try? Data(contentsOf: url),
                  let clip = LibraryClip(sidecar: data, library: self) else { continue }
            clips.append(clip)
        }
        return clips
    }
}

/// Each library's clips and Quick Find index, read one sidecar at a time and kept: in memory, and saved
/// on the library's drive (`.findgood/cutgood/quick-find.json`, else ~/Library/Caches/CutGood/quick-find)
/// so the first search after a launch, on any Mac, answers at once. A library
/// is walked by one job at a time; searches wait for it or use what was there before, never walk
/// themselves. A walk reads again only the sidecars that are new or whose time or size changed.
public final class LibraryIndexes: @unchecked Sendable {
    public static let shared = LibraryIndexes()

    /// How a library's reading is going, for Quick Find to say.
    public struct Reading: Equatable, Sendable {
        /// Some index is at hand (read before, or saved).
        public var ready: Bool
        /// A walk is under way.
        public var walking: Bool
        /// Clips found so far by the walk under way (all of them once it's done).
        public var clips: Int
        /// Why the library couldn't be read last time, in plain words.
        public var problem: String?
    }

    /// How often Quick Find looks whether a library changed.
    public var checkEvery: TimeInterval = 20
    /// Where each library's index is saved between launches.
    var folder: URL
    private let lock = NSLock()
    private var slots: [FindGoodLibrary: Slot] = [:]

    init(folder: URL? = nil) {
        if let folder { self.folder = folder; return }
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first ?? FileManager.default.temporaryDirectory
        // Tests keep theirs out of Simon's caches.
        self.folder = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil || CommandLine.arguments.contains { $0.contains(".xctest") }
            ? FileManager.default.temporaryDirectory.appendingPathComponent("cutgood-quick-find-tests", isDirectory: true)
            : caches.appendingPathComponent("CutGood/quick-find", isDirectory: true)
    }

    /// One sidecar as last read: its file's time and size, and the clip it held (nil: not a clip).
    struct Sidecar: Codable {
        var modified: Double
        var size: Int
        var clip: LibraryClip?
    }

    /// One library's kept state. `walking` lets one walk run at a time; `lock` guards the rest.
    final class Slot: @unchecked Sendable {
        let library: FindGoodLibrary
        let walking = NSLock()
        // Unfair lock so a `.userInitiated` Quick Find open boosts a `.utility` launch decode instead of inverting priority.
        let savedLoading = OSAllocatedUnfairLock()
        let lock = NSLock()
        var sidecars: [String: Sidecar] = [:]
        var entries: [String: FootageSearch.Index.Entry] = [:]
        var clips: [LibraryClip] = []
        var index = FootageSearch.Index([])
        /// The learned names `index` was made with (`.findgood/names.json`).
        var aliases: [ShotName] = []
        var ready = false
        var triedSaved = false
        /// The catalog stamp the kept clips were walked at, this launch; nil until walked.
        var walkedAt: Date??
        var checked: Date?
        var job: Task<Void, Never>?
        var searchJob: Task<Void, Never>?
        var enrichedSearch = false
        var reading = Reading(ready: false, walking: false, clips: 0, problem: nil)
        /// Walks made and sidecars read (tests).
        var walks = 0, reads = 0
        init(_ library: FindGoodLibrary) { self.library = library }
    }

    func slot(_ library: FindGoodLibrary) -> Slot {
        lock.lock(); defer { lock.unlock() }
        if let slot = slots[library] { return slot }
        let slot = Slot(library)
        slots[library] = slot
        return slot
    }

    /// Something in the library changed that its catalog doesn't stamp (CutGood wrote a recording's clips,
    /// `ExtrasClips`): the next look walks it, reading only what changed, without waiting the usual while.
    public func touched(_ library: FindGoodLibrary) {
        let slot = slot(library)
        slot.lock.withLock { slot.walkedAt = .some(nil); slot.checked = nil }
    }

    /// Forget every library's kept state (not the saved files).
    func forget() { lock.lock(); slots = [:]; lock.unlock() }

    /// The library's clips and index as its sidecars say now: kept ones while its catalog is unchanged,
    /// otherwise after a walk that reads only what changed. Waits for a walk already under way rather
    /// than starting another. Blocks: call off the main actor.
    func fresh(_ library: FindGoodLibrary) -> (clips: [LibraryClip], index: FootageSearch.Index) {
        guard library.kind != "music" else { return ([], FootageSearch.Index([])) }
        let slot = slot(library)
        slot.walking.lock(); defer { slot.walking.unlock() }
        loadSaved(slot)
        let stamp = library.catalogStamp()
        let walked = slot.lock.withLock { slot.walkedAt }
        if stamp == nil || walked != .some(stamp) { walk(slot, stamp: stamp) }
        return slot.lock.withLock { (slot.clips, slot.index) }
    }

    /// Quick Find's index for the library, at once: the kept one, else the saved one; nil when it has
    /// never been read. Reads the saved file the first time: call off the main actor.
    public func atHand(_ library: FindGoodLibrary) -> FootageSearch.Index? {
        guard library.kind != "music" else { return FootageSearch.Index([]) }
        let slot = slot(library)
        loadSaved(slot)
        return slot.lock.withLock { slot.ready ? slot.index : nil }
    }

    /// Starts the library's one background walk when it has never been read, or when its catalog
    /// changed (looked at no more than every `checkEvery` seconds); the walk under way, if any.
    @discardableResult
    public func refreshIfDue(_ library: FindGoodLibrary, now: Date = Date()) -> Task<Void, Never>? {
        guard library.kind != "music" else { return nil }
        let slot = slot(library)
        slot.lock.lock(); defer { slot.lock.unlock() }
        if let job = slot.job { return job }
        // A library that couldn't be read waits as long before it is tried again.
        if slot.ready || slot.reading.problem != nil, let checked = slot.checked, now.timeIntervalSince(checked) < checkEvery { return nil }
        slot.checked = now
        // A drive that isn't answering is left alone; the problem says so.
        if let drive = DriveHealth.shared.notResponding(library.root) {
            slot.reading.problem = "The drive “\(drive)” isn’t responding, so “\(library.name)” can’t be read."
            return nil
        }
        if slot.ready, case .some(let walked) = slot.walkedAt, walked != nil, walked == library.catalogStamp() { return nil }
        slot.reading.walking = true
        let job = Task.detached(priority: .utility) { [self] in
            _ = fresh(library)
            // Another caller may have walked it first; either way nothing is walking now.
            slot.lock.withLock { slot.job = nil; slot.reading.walking = false }
        }
        slot.job = job
        return job
    }

    /// Old saved indexes lack spoken words. Keep answering from them while filling the missing fields once,
    /// on a background task. This never invalidates the saved index or makes a keystroke wait on sidecars.
    @discardableResult
    public func enrichSearchContent(_ library: FindGoodLibrary) -> Task<Void, Never>? {
        let slot = slot(library)
        return slot.lock.withLock {
            if let job = slot.searchJob { return job }
            guard slot.ready, !slot.enrichedSearch else { return nil }
            slot.enrichedSearch = true
            guard slot.sidecars.values.contains(where: { $0.clip != nil && $0.clip?.searchContent == nil }) else { return nil }
            let job = Task.detached(priority: .utility) { [self] in enrichSearchContent(slot) }
            slot.searchJob = job
            return job
        }
    }

    private func enrichSearchContent(_ slot: Slot) {
        let library = slot.library
        defer { slot.lock.withLock { slot.searchJob = nil } }
        let saved = slot.lock.withLock { slot.sidecars }
        var updates: [String: Sidecar] = [:]
        // Do not hold the library's walk lock over these slow reads: other callers can keep using its cache.
        for key in saved.keys.sorted() {
            guard var sidecar = saved[key], sidecar.clip != nil, sidecar.clip?.searchContent == nil else { continue }
            let url = library.root.appendingPathComponent(key)
            guard let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]),
                  values.fileSize == sidecar.size,
                  values.contentModificationDate?.timeIntervalSinceReferenceDate == sidecar.modified,
                  let data = try? Data(contentsOf: url), let clip = LibraryClip(sidecar: data, library: library) else { continue }
            sidecar.clip = clip
            updates[key] = sidecar
        }
        guard !updates.isEmpty else { return }
        slot.walking.withLock {
            var (sidecars, entries) = slot.lock.withLock { (slot.sidecars, slot.entries) }
            var reads = 0
            for (key, update) in updates {
                // A refresh may have removed or changed a clip while speech was being read. Never undo it.
                guard let current = sidecars[key], current.modified == update.modified, current.size == update.size,
                      let clip = update.clip else { continue }
                sidecars[key] = update
                if !clip.rejected { entries[key] = FootageSearch.Index.Entry(clip) }
                else { entries.removeValue(forKey: key) }
                reads += 1
            }
            if reads > 0 {
                publish(slot, sidecars: sidecars, entries: entries, stamp: nil, reads: reads)
                save(slot, sidecars)
            }
        }
    }

    /// How the library's reading is going.
    public func reading(_ library: FindGoodLibrary) -> Reading {
        let slot = slot(library)
        return slot.lock.withLock { var reading = slot.reading; reading.ready = slot.ready; reading.walking = reading.walking || slot.searchJob != nil; return reading }
    }

    /// Walks made and sidecars read for the library since it was last forgotten (tests).
    public func counts(_ library: FindGoodLibrary) -> (walks: Int, reads: Int) {
        let slot = slot(library)
        return slot.lock.withLock { (slot.walks, slot.reads) }
    }

    // MARK: Walking

    /// Walk the library, reading only the sidecars that are new or changed, dropping the ones gone.
    /// Holds `slot.walking`.
    private func walk(_ slot: Slot, stamp: Date?) {
        let library = slot.library
        let (old, oldEntries) = slot.lock.withLock {
            slot.walks += 1
            slot.reading.walking = true; slot.reading.clips = 0
            return (slot.sidecars, slot.entries)
        }
        func failed(_ why: String) {
            slot.lock.withLock { slot.reading.walking = false; slot.reading.problem = why; slot.reading.clips = slot.clips.count }
        }
        if let drive = DriveHealth.shared.notResponding(library.root) {
            return failed("The drive “\(drive)” isn’t responding, so “\(library.name)” can’t be read.")
        }
        guard FileManager.default.fileExists(atPath: library.root.path) else {
            return failed("“\(library.name)” isn’t there any more. Is its drive attached?")
        }
        var trouble: Error?
        let keys: [URLResourceKey] = [.contentModificationDateKey, .fileSizeKey]
        guard let walker = FileManager.default.enumerator(at: library.root, includingPropertiesForKeys: keys + [.isDirectoryKey], options: [.skipsPackageDescendants],
                                                          errorHandler: { _, error in if trouble == nil { trouble = error }; return true }) else {
            return failed("“\(library.name)” can’t be read.")
        }
        let rootPath = library.root.standardizedFileURL.path
        var sidecars: [String: Sidecar] = [:], entries: [String: FootageSearch.Index.Entry] = [:]
        var found = 0, reads = 0
        for case let url as URL in walker {
            let name = url.lastPathComponent
            if name == ".findgood" || library.skips(url) { walker.skipDescendants(); continue }
            guard name.hasSuffix(".findgood.json") else { continue }
            let values = try? url.resourceValues(forKeys: Set(keys))
            var modified = values?.contentModificationDate?.timeIntervalSinceReferenceDate ?? 0
            let size = values?.fileSize ?? -1
            let path = url.standardizedFileURL.path
            let key = path.hasPrefix(rootPath + "/") ? String(path.dropFirst(rootPath.count + 1)) : path
            // The clips CutGood marked in a recording of Simon's own count as part of its sidecar: written or
            // changed, the clip is read again (`LibraryClip.extrasShots`).
            if library.kind == "overlay", ExtrasClips.mayHaveClips(relativePath: key) {
                let clips = url.deletingLastPathComponent().appendingPathComponent(String(name.dropLast(".findgood.json".count)) + ExtrasClips.suffix)
                if let stamp = (try? clips.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate?.timeIntervalSinceReferenceDate {
                    modified = max(modified, stamp)
                }
            }
            var sidecar: Sidecar
            if let kept = old[key], kept.modified == modified, kept.size == size {
                sidecar = kept
                if let entry = oldEntries[key] { entries[key] = entry }
                else if let clip = kept.clip, !clip.rejected { entries[key] = FootageSearch.Index.Entry(clip) }
            } else {
                reads += 1
                let clip = (try? Data(contentsOf: url)).flatMap { LibraryClip(sidecar: $0, library: library) }
                sidecar = Sidecar(modified: modified, size: size, clip: clip)
                if let clip, !clip.rejected { entries[key] = FootageSearch.Index.Entry(clip) }
            }
            sidecars[key] = sidecar
            if sidecar.clip != nil {
                found += 1
                if found % 250 == 0 { slot.lock.withLock { slot.reading.clips = found } }
            }
        }
        // A drive that failed partway through keeps what was there before rather than losing clips.
        if let trouble, sidecars.isEmpty, !old.isEmpty {
            return failed("“\(library.name)” couldn’t be read: \(trouble.localizedDescription)")
        }
        let changed = reads > 0 || sidecars.count != old.count
        publish(slot, sidecars: sidecars, entries: entries, stamp: stamp, reads: reads,
                problem: trouble.map { "Some of “\(library.name)” couldn’t be read: \($0.localizedDescription)" })
        if changed { save(slot, sidecars) }
    }

    private func publish(_ slot: Slot, sidecars: [String: Sidecar], entries: [String: FootageSearch.Index.Entry], stamp: Date??, reads: Int = 0,
                         problem: String? = nil) {
        let keys = sidecars.keys.sorted()
        let clips = keys.compactMap { sidecars[$0]?.clip }
        // FindGood keeps learned names beside its catalog; one small read, never a sidecar walk.
        let namesURL = slot.library.root.appendingPathComponent(".findgood/names.json")
        let aliases = (try? Data(contentsOf: namesURL)).flatMap { try? JSONDecoder().decode([ShotName].self, from: $0) } ?? []
        // A walk that read nothing new and found the same sidecars keeps the index it had, with its prepared ranking
        // (building that again took seconds on a big library each time Quick Find first opened after a launch).
        let kept = slot.lock.withLock { () -> FootageSearch.Index? in
            guard slot.ready, reads == 0, slot.aliases == aliases, slot.entries.count == entries.count,
                  entries.keys.allSatisfy({ slot.entries[$0] != nil }) else { return nil }
            return slot.index
        }
        let index = kept ?? FootageSearch.Index(entries: keys.compactMap { entries[$0] }, aliases: aliases)
        slot.lock.withLock {
            slot.sidecars = sidecars; slot.entries = entries; slot.aliases = aliases
            slot.clips = clips; slot.index = index; slot.ready = true
            if let stamp { slot.walkedAt = stamp; slot.reading.walking = false; slot.reading.problem = problem }
            slot.reading.clips = clips.count
            slot.reads += reads
        }
    }

    // MARK: Saved between launches

    /// What is saved per library. A file of another version, or another library's, is ignored: version 2
    /// keeps each clip's size (`LibraryClip.width`, `height`); version 3 its indexed shots, with their crops and
    /// widened words (`LibraryClip.indexedShots`); version 4 where each came from (`LibraryClip.originURL`), so a
    /// saved index from before is read again.
    struct Saved: Codable {
        static let version = 4
        var version: Int
        var root: String
        var name: String
        var kind: String
        var sidecars: [String: Sidecar]
    }

    func onDrive(_ library: FindGoodLibrary) -> URL {
        library.root.appendingPathComponent(".findgood/cutgood/quick-find.json")
    }

    func cached(_ library: FindGoodLibrary) -> URL {
        folder.appendingPathComponent(String(SHA256.hash(data: Data(library.root.standardizedFileURL.path.utf8)).hex.prefix(24)) + ".json")
    }

    private func canWriteOnDrive(_ library: FindGoodLibrary) -> Bool {
        let fm = FileManager.default, place = onDrive(library).deletingLastPathComponent()
        if fm.fileExists(atPath: place.path) { return fm.isWritableFile(atPath: place.path) }
        return fm.isWritableFile(atPath: library.root.appendingPathComponent(".findgood").path)
    }

    /// The saved index, the first time a library is asked for and only when nothing is kept yet.
    private func loadSaved(_ slot: Slot) {
        // Followers must see the decoded index, not a transient nil while the first reader is still decoding.
        slot.savedLoading.lock(); defer { slot.savedLoading.unlock() }
        let first = slot.lock.withLock { () -> Bool in
            defer { slot.triedSaved = true }
            return !slot.triedSaved && !slot.ready
        }
        guard first else { return }
        let library = slot.library
        // The drive's copy first: its paths are from the library's folder, so it holds wherever the drive is mounted
        // (another Mac, another name). This Mac's cached copy only for the place it was made.
        func read(_ url: URL, anywhere: Bool) -> Saved? {
            guard let data = try? Data(contentsOf: url), let saved = try? JSONDecoder().decode(Saved.self, from: data),
                  saved.version == Saved.version, anywhere || saved.root == library.root.standardizedFileURL.path,
                  saved.name == library.name, saved.kind == library.kind else { return nil }
            return saved
        }
        let fromDrive = read(onDrive(library), anywhere: true)
        guard let saved = fromDrive ?? read(cached(library), anywhere: false) else { return }
        // An index made on this Mac before it was kept on drives (or while the drive couldn't be written) moves onto the
        // drive the first time it's read, rather than waiting for a clip to change (Simon, 2026-10-23: "How do we save
        // that for quick find?" — nothing to press).
        if fromDrive == nil, canWriteOnDrive(library) { save(slot, saved.sidecars) }
        var entries: [String: FootageSearch.Index.Entry] = [:]
        for (key, sidecar) in saved.sidecars { if let clip = sidecar.clip, !clip.rejected { entries[key] = FootageSearch.Index.Entry(clip) } }
        // Not walked this launch: the first look walks it (reading only what changed).
        let kept = slot.lock.withLock { slot.ready }
        guard !kept else { return }
        publish(slot, sidecars: saved.sidecars, entries: entries, stamp: nil)
    }

    private func save(_ slot: Slot, _ sidecars: [String: Sidecar]) {
        let library = slot.library
        let saved = Saved(version: Saved.version, root: library.root.standardizedFileURL.path, name: library.name, kind: library.kind, sidecars: sidecars)
        guard let data = try? JSONEncoder().encode(saved) else { return }
        let fm = FileManager.default
        if canWriteOnDrive(library) {
            let url = onDrive(library), place = url.deletingLastPathComponent()
            // Making the subfolder the first time changes `.findgood`'s date, which `catalogStamp` reads when the library
            // has no catalog folder: put it back, so the save isn't taken for FindGood filing something.
            if !fm.fileExists(atPath: place.path) {
                let workspace = place.deletingLastPathComponent()
                let date = (try? workspace.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
                try? fm.createDirectory(at: place, withIntermediateDirectories: true)
                if let date { try? fm.setAttributes([.modificationDate: date], ofItemAtPath: workspace.path) }
            }
            if fm.fileExists(atPath: place.path), (try? data.write(to: url, options: .atomic)) != nil {
                // Kept on the drive now: this Mac's copy from before goes.
                try? fm.removeItem(at: cached(library))
                return
            }
        }
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
        try? data.write(to: cached(library), options: .atomic)
    }
}

/// A picture's shape as it is shown (after any rotation): wider than tall, taller than wide, or square
/// (within 2%). For a video's frame and for a clip (Simon, 2026-10-08: "If we're doing 16:9 we should not
/// be using vertical video"). In a landscape video a portrait video clip (9:16, 3:4, 4:5) is never offered,
/// picked or placed; a square one is, after the landscape ones. Stills go in whatever their shape (they are
/// framed and moved over), and a clip whose shape isn't known is allowed. A portrait video (a reel) prefers
/// portrait clips, then square, then landscape, and turns none away.
public enum PictureShape: String, Codable, Sendable, Equatable, Hashable {
    case landscape, portrait, square

    /// From the size as shown; nil when either side is unknown or nothing.
    public init?(width: Int?, height: Int?) {
        guard let width, let height, width > 0, height > 0 else { return nil }
        let ratio = Double(width) / Double(height)
        self = ratio < 0.98 ? .portrait : ratio > 1.02 ? .landscape : .square
    }

    /// A video's frame, from its type's aspect (16:9 a landscape, 9:16 a portrait).
    public init(format: VideoFormat) { self = PictureShape(width: format.aspectWidth, height: format.aspectHeight) ?? .landscape }

    /// Whether a clip of `shape` may be offered, picked or placed in a video whose frame is this shape:
    /// everything but a portrait video clip in a landscape video.
    public func allows(_ shape: PictureShape?, isStill: Bool) -> Bool {
        !(self == .landscape && !isStill && shape == .portrait)
    }

    /// Where a clip of `shape` ranks among those allowed, 0 first: the video's own shape, then square, then
    /// the other. Stills and clips of unknown shape rank first, and a square video ranks every shape alike.
    public func rank(_ shape: PictureShape?, isStill: Bool) -> Int {
        guard !isStill, let shape, self != .square, shape != self else { return 0 }
        return shape == .square ? 1 : 2
    }

    public func allows(_ result: GJHuntResult) -> Bool { allows(result.shape, isStill: result.isStill) }
    public func rank(_ result: GJHuntResult) -> Int { rank(result.shape, isStill: result.isStill) }

    /// Options split for a video of this shape: those allowed, in their order with the video's own shape first
    /// (`rank`, stable), and the vertical videos turned away (a landscape video's), for a quiet "Vertical (n)".
    public func split(_ results: [GJHuntResult]) -> (allowed: [GJHuntResult], vertical: [GJHuntResult]) {
        let allowed = results.enumerated().filter { allows($0.element) }.sorted { (rank($0.element), $0.offset) < (rank($1.element), $1.offset) }
        return (allowed.map(\.element), results.filter { !allows($0) })
    }
}

/// What CutGood needs of a clip's sidecar (findgood.clip.v2): where it is, how long, and what's in it.
public struct LibraryClip: Equatable, Sendable, Identifiable, Codable {
    public var id: String
    public var libraryName: String
    public var libraryKind: String
    public var relativePath: String
    public var durationSeconds: Double
    public var isStill: Bool
    public var title: String
    public var rejected: Bool
    /// Lowercased words describing the whole clip (description, tags, facets).
    public var text: String
    public var shots: [Shot]
    /// Its picture's size as shown (the sidecar's `media.width` × `media.height`, which FindGood writes after
    /// the track's rotation); nil when the sidecar doesn't say (an older one), and then any shape is allowed.
    public var width: Int?
    public var height: Int?
    /// Its shelf in an Overlay library (`ClipRecord.shelf`, docs/OWN_MEDIA.md): "meme" for one of Simon's memes,
    /// "yours" for his own overlay; nil for found footage and older sidecars.
    public var shelf: String? = nil
    /// The page it came from, as its sidecar's `origin.url` and `origin.page` say, so a source can be checked against
    /// FindGood's rejections without reading every sidecar again (`SourceRules`); nil for footage of Simon's own.
    public var originURL: String? = nil
    public var originPage: String? = nil
    /// Original fields, without related-name expansion. Optional so saved version-4 indexes still open.
    public var searchContent: SearchContent? = nil
    public struct SearchContent: Codable, Equatable, Sendable {
        public var description: String
        public var tags: String
        public var spoken: String
        public init(description: String = "", tags: String = "", spoken: String = "") {
            self.description = description; self.tags = tags; self.spoken = spoken
        }
    }

    /// One of Simon's memes: an Overlay library clip on the meme shelf, or filed under `Memes/`.
    public var isMeme: Bool {
        libraryKind == "overlay" && (shelf == "meme" || relativePath.hasPrefix(OverlayOwnMedia.memesFolder + "/"))
    }

    public struct Shot: Equatable, Sendable, Codable {
        public var start: Double
        public var end: Double
        public var description: String
        public var text: String
        /// From FindGood's shot index (docs/SHOT_LANGUAGE.md): the shot's id in its clip, and the crop that keeps it
        /// clear of a logo bug or captions. Nil for a shot from the older classifier list, and in older caches.
        public var id: String? = nil
        public var crop: OverlayCrop? = nil
        public var searchText: String? = nil
        public init(start: Double, end: Double, description: String, text: String, id: String? = nil, crop: OverlayCrop? = nil) {
            self.start = start; self.end = end; self.description = description; self.text = text; self.id = id; self.crop = crop
        }
    }

    /// The shared name list, built once, for widening a shot's words (an aircraft type finds its operators).
    private static let names = ShotNames.standard()

    /// A sidecar's described B-roll shots from FindGood's shot index, cut exactly and framed; nil when it has none
    /// (not indexed, or not described yet), and the classifier's shot list stands.
    /// `cleaned`: the clip is read from its copy with the logos painted out, so each shot takes its `clean` crop.
    static func indexedShots(_ index: [String: Any]?, cleaned: Bool = false) -> [Shot]? {
        guard let index, index["described"] != nil, let shots = index["shots"] as? [[String: Any]] else { return nil }
        let out: [Shot] = shots.compactMap { shot in
            guard (shot["use"] as? String) == "broll", shot["sameAs"] == nil, let about = shot["about"] as? [String: Any],
                  let start = (shot["start"] as? NSNumber)?.doubleValue, let end = (shot["end"] as? NSNumber)?.doubleValue, end > start else { return nil }
            let flags = (shot["flags"] as? [String]) ?? []
            guard !flags.contains("black"), !flags.contains("short"), !flags.contains("title") else { return nil }
            let description = about["description"] as? String ?? ""
            var words = [description] + ((about["search"] as? [String]) ?? [])
            for value in [about["view"], about["action"]] { if let v = value as? String, v != "other", v != "none" { words.append(v.replacingOccurrences(of: "-", with: " ")) } }
            for subject in (about["subjects"] as? [[String: Any]]) ?? [] {
                guard let name = subject["name"] as? String else { continue }
                words.append(name)
                if let variant = subject["variant"] as? String { words.append(variant) }
                // Related operators remain in the legacy words only, below.
            }
            let direct = words.joined(separator: " ")
            for subject in (about["subjects"] as? [[String: Any]]) ?? [] {
                if let name = subject["name"] as? String { words += names.searchWords(type: subject["type"] as? String ?? "", name: name).prefix(8) }
            }
            var crop: OverlayCrop?
            // A crop when it shows less than the whole frame (black bars count: the overlay sits over the time-lapse).
            let framing = shot["framing"] as? [String: Any]
            if let any = ((cleaned ? framing?["clean"] : nil) ?? framing?["any"]) as? [String: Any], let rect = any["rect"] as? [String: Any] {
                let v = ["x", "y", "w", "h"].map { (rect[$0] as? NSNumber)?.doubleValue ?? -1 }
                if v[2] * v[3] < 0.99 { crop = OverlayCrop(x: v[0], y: v[1], w: v[2], h: v[3]) }
            }
            var result = Shot(start: start, end: end, description: description, text: words.joined(separator: " ").lowercased(),
                              id: shot["id"] as? String, crop: crop)
            result.searchText = direct
            return result
        }
        return out.isEmpty ? nil : out
    }

    public init?(sidecar data: Data, library: FindGoodLibrary) {
        guard library.kind != "music" else { return nil }
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let id = object["id"] as? String,
              let copy = object["library"] as? [String: Any], let relative = copy["relativePath"] as? String else { return nil }
        let media = object["media"] as? [String: Any] ?? [:]
        let classification = object["classification"] as? [String: Any] ?? [:]
        let origin = object["origin"] as? [String: Any] ?? [:]
        let review = object["review"] as? [String: Any] ?? [:]
        self.id = id
        libraryName = library.name
        libraryKind = library.kind
        // FindGood's copy with the small logos painted out, when it has made one and it is there (docs/SHOT_LANGUAGE.md §7).
        let painted = ((object["shotIndex"] as? [String: Any])?["cleaned"] as? [String: Any])?["relativePath"] as? String
        let cleaned = painted.map { FileManager.default.fileExists(atPath: library.root.appendingPathComponent($0).path) } ?? false
        relativePath = cleaned ? painted! : relative
        durationSeconds = (media["durationSeconds"] as? NSNumber)?.doubleValue ?? 0
        isStill = (media["codec"] as? String) == "still" || durationSeconds == 0
        (width, height) = Self.shownSize(media: media, facts: object["facts"] as? [String: Any])
        let description = classification["description"] as? String ?? ""
        title = (origin["title"] as? String) ?? (description.isEmpty ? (relative as NSString).lastPathComponent : description)
        rejected = (review["decision"] as? String) == "reject" || (classification["tier"] as? String) == "reject"
        shelf = (object["shelf"] as? String) ?? (copy["shelf"] as? String)
        originURL = (origin["url"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        originPage = (origin["page"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        var words = [description] + ((classification["tags"] as? [String]) ?? [])
        for values in ((classification["facets"] as? [String: Any]) ?? [:]).values { words += (values as? [String]) ?? [] }
        let transcript = object["transcript"] as? [String: Any]
        let spoken = (transcript?["segments"] as? [[String: Any]])?.compactMap { $0["text"] as? String }.joined(separator: " ")
            ?? (transcript?["text"] as? String ?? "")
        searchContent = SearchContent(description: description, tags: words.dropFirst().joined(separator: " "), spoken: spoken)
        if let title = origin["title"] as? String { words.append(title) }
        let indexed = Self.indexedShots(object["shotIndex"] as? [String: Any], cleaned: cleaned)
        // A long recording on the Extras page: CutGood's own clips of it come first (they play from the file itself).
        let extras = Self.extrasShots(relative, library: library)
        words += (extras ?? indexed)?.map(\.text) ?? []
        text = words.joined(separator: " ").lowercased()
        shots = extras ?? indexed ?? ((classification["shots"] as? [[String: Any]]) ?? []).compactMap { shot in
            guard let start = (shot["start"] as? NSNumber)?.doubleValue, let end = (shot["end"] as? NSNumber)?.doubleValue, end > start else { return nil }
            let description = shot["description"] as? String ?? ""
            let subjects = (shot["subjects"] as? [String]) ?? []
            return Shot(start: start, end: end, description: description, text: ([description] + subjects).joined(separator: " ").lowercased())
        }
    }

    /// The clips CutGood marked in a long recording (`ExtrasClips`, `<file>.clips.json` beside it) as shots, each by its
    /// words or else what's seen in it; nil when it has none. Only Simon's own files in an Overlay library's `Yours/`
    /// and the long found recordings in `Found/Recordings/` can have them (`ExtrasClips.mayHaveClips`), so a walk of
    /// the rest of the found footage looks for nothing.
    static func extrasShots(_ relativePath: String, library: FindGoodLibrary) -> [Shot]? {
        guard library.kind == "overlay", ExtrasClips.mayHaveClips(relativePath: relativePath),
              let clips = ExtrasClips.read(beside: library.root.appendingPathComponent(relativePath)), !clips.scenes.isEmpty else { return nil }
        return clips.scenes.map { Shot(start: $0.start, end: $0.end, description: $0.summary, text: $0.searchText, id: $0.id) }
    }

    public init(id: String, libraryName: String, libraryKind: String, relativePath: String, durationSeconds: Double, isStill: Bool = false,
                title: String, rejected: Bool = false, text: String, shots: [Shot] = [], width: Int? = nil, height: Int? = nil, shelf: String? = nil) {
        self.id = id; self.libraryName = libraryName; self.libraryKind = libraryKind; self.relativePath = relativePath
        self.durationSeconds = durationSeconds; self.isStill = isStill; self.title = title; self.rejected = rejected; self.text = text; self.shots = shots
        self.width = width; self.height = height; self.shelf = shelf
    }

    /// The picture's size as shown, from a sidecar's `media` (and `facts`). FindGood writes the size after the
    /// track's rotation; a sidecar that gives the stored size with a `rotation` (90 or 270 degrees, as an iPhone
    /// films upright) has it turned. With no size, the shape FindGood read (`facts.orientation`) stands in as a
    /// nominal 16:9, 9:16 or 1:1. Nil, nil when nothing says.
    static func shownSize(media: [String: Any], facts: [String: Any]?) -> (Int?, Int?) {
        let width = (media["width"] as? NSNumber)?.intValue, height = (media["height"] as? NSNumber)?.intValue
        if let width, let height, width > 0, height > 0 {
            let turns = Int(((media["rotation"] as? NSNumber)?.doubleValue ?? 0).rounded())
            return abs(turns) % 180 == 90 ? (height, width) : (width, height)
        }
        switch facts?["orientation"] as? String {
        case "horizontal": return (16, 9)
        case "vertical": return (9, 16)
        case "square": return (1, 1)
        default: return (nil, nil)
        }
    }
}

/// A free local search for a stretch with nothing on it (DESIGN.md section 8): B-roll first, then the
/// Overlay library, by the words spoken over the stretch. Only reads.
public enum GapSearch {
    static let ignored: Set<String> = ["the", "a", "an", "and", "or", "but", "of", "to", "in", "on", "at", "for", "with", "was", "were", "is", "are",
                                       "it", "its", "that", "this", "they", "their", "them", "he", "she", "his", "her", "we", "our", "you", "your",
                                       "from", "by", "as", "be", "been", "had", "has", "have", "not", "so", "then", "than", "there", "which", "who",
                                       "what", "when", "where", "one", "two", "all", "into", "out", "up", "just", "like", "would", "could", "about"]

    public static func terms(_ text: String) -> [String] {
        let words = text.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber && $0 != "-" }).map(String.init)
        var seen = Set<String>()
        return words.filter { $0.count > 2 && !ignored.contains($0) && seen.insert($0).inserted }
    }

    public struct Hit: Equatable, Sendable {
        public var clip: LibraryClip
        /// The shot that answers best, when one does: where to start.
        public var shot: LibraryClip.Shot?
        public var score: Int
        public init(clip: LibraryClip, shot: LibraryClip.Shot?, score: Int) { self.clip = clip; self.shot = shot; self.score = score }
    }
}
