import Foundation
import CoreServices
import os
import CutGoodCore

// The take-in of your own files and of the Music library's tracks (docs/PERFORMANCE.md, "Idle work"). A look is
// asked for by the watch, a hunt, a link saved, the describer coming back or a retry; looks never pile up (one runs,
// at most one more waits), a look that finds the folders as they were does next to nothing, and nothing is written
// unless it changed.

/// Why a look was asked for: counted for the diagnostics, and logged with what each look cost.
public enum LookTrigger: String, Sendable, CaseIterable {
    /// The library opened, or the app started.
    case launch
    /// The folder watch saw a change.
    case watch
    /// Files still arriving, or the library held by another program, looked at again later.
    case retry
    /// A describer became available (Settings, a CLI signed in): files left for one are described.
    case describer
    /// A link saved, a hunt ended: something of FindGood's own landed in the folders.
    case saved
    /// Anything else (tests, the command line).
    case asked
}

/// What the looks have cost so far (`TakeIn.stats`, `MusicTakeIn.stats`): asked for, run, skipped as unchanged, merged
/// into one already running, and the CPU they took.
public struct LookStats: Sendable, Equatable {
    public var asked: [LookTrigger: Int] = [:]
    /// Looks that ran (read the folders).
    public var looks = 0
    /// Looks that found the folders as the last look left them and stopped there.
    public var unchanged = 0
    /// Asks that came while a look was running, folded into one look after it.
    public var merged = 0
    public var retries = 0
    /// Looks put off because another program held the library.
    public var heldElsewhere = 0
    /// Records read from disk, and fingerprints worked out.
    public var reads = 0
    public var fingerprints = 0
    /// Take-ins that changed the record, and ones that found nothing to change (nothing written).
    public var takenIn = 0
    public var unchangedTakeIns = 0
    /// Copies of a file already in the library at another own path, left alone.
    public var duplicates = 0
    /// CPU spent looking (not taking in), and in the last look.
    public var lookCPU: TimeInterval = 0
    public var lastLookCPU: TimeInterval = 0
    public var lastTrigger: LookTrigger?
    public init() {}
}

enum LookClock {
    /// This thread's CPU time, in seconds.
    static func thread() -> TimeInterval {
        var ts = timespec()
        clock_gettime(CLOCK_THREAD_CPUTIME_ID, &ts)
        return TimeInterval(ts.tv_sec) + TimeInterval(ts.tv_nsec) / 1e9
    }
}

let takeInLog = Logger(subsystem: "org.cutgood.findgood", category: "take-in")
let takeInSignposts = OSSignposter(logger: takeInLog)

/// A file's time (to the nanosecond, as the file system keeps it) and size, as last seen.
struct FileStamp: Hashable, Sendable {
    var seconds: Int64
    var nanoseconds: Int64
    var size: Int64
    init(seconds: Int64, nanoseconds: Int64, size: Int64) { self.seconds = seconds; self.nanoseconds = nanoseconds; self.size = size }
    init(modified: Date?, size: Int?) {
        let t = modified?.timeIntervalSince1970 ?? 0
        let whole = t.rounded(.down)
        seconds = Int64(whole); nanoseconds = Int64(((t - whole) * 1e9).rounded()); self.size = Int64(size ?? -1)
    }
    init(_ st: stat) {
        seconds = Int64(st.st_mtimespec.tv_sec); nanoseconds = Int64(st.st_mtimespec.tv_nsec); size = Int64(st.st_size)
    }
    /// `stat` of the file (following a link), nil when it isn't there.
    init?(_ url: URL) {
        var st = stat()
        guard stat(url.path, &st) == 0 else { return nil }
        self.init(st)
    }
    /// A stamp no file has: read again next time.
    static let unknown = FileStamp(seconds: .min, nanoseconds: 0, size: -2)
    /// For comparing with a time: the stamp's time as seconds since the reference date.
    var modified: TimeInterval { Double(seconds) + Double(nanoseconds) / 1e9 - Date.timeIntervalBetween1970AndReferenceDate }
}

extension OwnMedia {
    /// Every picture and video in `Yours/` and `Memes/` (as `files(in:)`), and the time and size of each FindGood
    /// sidecar beside them, in one walk.
    static func walk(_ library: Library) -> (files: [SourceFile], sidecars: [String: FileStamp]) {
        let root = library.root
        let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]
        var files: [SourceFile] = [], sidecars: [String: FileStamp] = [:]
        let rootPath = root.standardizedFileURL.path
        for folder in [yoursFolder, memesFolder] {
            let top = root.appendingPathComponent(folder, isDirectory: true)
            guard let walker = FileManager.default.enumerator(at: top, includingPropertiesForKeys: keys,
                                                              options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { continue }
            for case let url as URL in walker {
                autoreleasepool {
                    let name = url.lastPathComponent
                    guard !name.hasPrefix("._"), let values = try? url.resourceValues(forKeys: Set(keys)), values.isRegularFile == true else { return }
                    let relative = url.standardizedFileURL.path.dropFirst(rootPath.count).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                    if name.hasSuffix(".findgood.json") {
                        sidecars[String(relative.dropLast(".findgood.json".count))] = FileStamp(modified: values.contentModificationDate, size: values.fileSize)
                        return
                    }
                    guard isMedia(url), !ShotCleaner.isCleanedCopy(url) else { return }
                    files.append(SourceFile(url: url, source: .init(root: root.path, relativePath: relative, byteSize: Int64(values.fileSize ?? 0),
                                                                      modified: values.contentModificationDate ?? .distantPast)))
                }
            }
        }
        return (files.sorted { $0.source.relativePath < $1.source.relativePath }, sidecars)
    }

    /// The records of your own files, found through the sidecar beside each one and kept while neither the sidecar nor
    /// the catalog entry changes: a look reads only what changed, never the whole library. The catalog is the truth;
    /// a sidecar only says which entry to read, and counts only when that entry says the file is where the sidecar is.
    struct OwnRecords: Sendable {
        struct Entry: Sendable {
            var sidecar: FileStamp
            var id: String?
            /// The sidecar was read (and pointed nowhere useful when `id` is nil).
            var checked = false
            var catalog: FileStamp?
            var record: ClipRecord?
        }
        var entries: [String: Entry] = [:]
        var reads = 0

        private struct Pointer: Decodable {
            struct Copy: Decodable { var relativePath: String }
            var id: String
            var library: Copy?
        }

        mutating func record(at path: String, sidecar: FileStamp?, library: Library) -> ClipRecord? {
            guard let sidecar else { entries[path] = nil; return nil }
            var entry = entries[path].flatMap { $0.sidecar == sidecar ? $0 : nil } ?? Entry(sidecar: sidecar)
            if !entry.checked {
                entry.checked = true
                reads += 1
                let pointer = (try? Data(contentsOf: library.root.appendingPathComponent(path + ".findgood.json")))
                    .flatMap { try? FileIO.decoder.decode(Pointer.self, from: $0) }
                guard let pointer, pointer.library?.relativePath == path else {
                    entries[path] = entry
                    return nil
                }
                entry.id = pointer.id
            }
            guard let id = entry.id else { return nil }
            let url = library.recordURL(id)
            let catalog = FileStamp(url)
            if catalog != entry.catalog || (catalog != nil && entry.record == nil) {
                entry.catalog = catalog
                entry.record = nil
                if catalog != nil {
                    reads += 1
                    entry.record = (try? Data(contentsOf: url)).flatMap { try? FileIO.decoder.decode(ClipRecord.self, from: $0) }
                }
            }
            entries[path] = entry
            guard let record = entry.record, record.library?.relativePath == path else { return nil }
            return record
        }

        mutating func forget(except paths: Set<String>) { entries = entries.filter { paths.contains($0.key) } }
    }
}

/// The take-in queue: one or two files at a time, beside whatever else runs, never holding the library
/// from a hunt. `look` scans a library's `Yours/` and `Memes/` and queues what needs taking in; a file
/// still being copied is looked at again a few seconds later.
public actor TakeIn {
    public enum Event: Sendable {
        /// What it is doing, in plain words ("Describing 2 of your files…"); nil when it has nothing to do.
        case status(String?)
        /// A record taken in (or moved, or reshelved), as now saved. Not sent when nothing about it changed.
        case done(ClipRecord, library: URL)
        case failed(String, reason: String)
    }

    private var ask: OwnMedia.Ask?
    private let transcribe: Bool
    private let atOnce: Int
    private let events: @Sendable (Event) -> Void
    private var queue: [(library: Library, item: OwnMedia.Pending)] = []
    private var queued: Set<String> = []
    private var running = 0
    private var tried: Set<String> = []
    private var locale: Locale??
    private var retry: Task<Void, Never>?
    /// Looks: one at a time; an ask meanwhile waits as the one look after it.
    private var looking = false
    private var lookAgain: (library: Library, trigger: LookTrigger)?
    private var memory = OwnMedia.Memory()
    private var own = OwnMedia.OwnRecords()
    /// The folders as the last look found them; nil to look properly next time.
    private var lastLook: (root: URL, signature: Int)?
    /// Records with their free work done, waiting for a describer (none was there): not taken in again until one is.
    private var awaitingDescriber: Set<String> = []
    /// Records whose picture was read and held no words, this session.
    private var noWords: Set<String> = []
    private var status: String?
    public private(set) var stats = LookStats()

    /// `ask` nil does the free work only (the AI is asked once one is set with `describe(with:)`).
    public init(ask: OwnMedia.Ask?, transcribe: Bool = true, atOnce: Int = 2, events: @escaping @Sendable (Event) -> Void = { _ in }) {
        self.ask = ask; self.transcribe = transcribe; self.atOnce = max(1, atOnce); self.events = events
    }

    /// True while anything is queued or being taken in.
    public var busy: Bool { running > 0 || !queue.isEmpty }

    /// Whether a describer is set.
    public var canDescribe: Bool { ask != nil }

    /// The describer to use from now on (Settings changed, a CLI signed in or out). Files left waiting for one, and
    /// files that failed this session, get another try with it.
    public func describe(with ask: OwnMedia.Ask?, library: Library?) async {
        let had = self.ask != nil
        self.ask = ask
        guard ask != nil, !had || !tried.isEmpty else { return }
        awaitingDescriber = []
        tried = []
        lastLook = nil
        if let library { await look(library, because: .describer) }
    }

    /// Scans the library and queues what needs taking in.
    public func look(_ library: Library) async { await look(library, because: .asked) }

    /// Scans the library and queues what needs taking in. Asked while a look runs, it is merged into one more look after it.
    public func look(_ library: Library, because trigger: LookTrigger) async {
        stats.asked[trigger, default: 0] += 1
        if looking {
            stats.merged += 1
            lookAgain = (library, lookAgain?.trigger ?? trigger)
            return
        }
        looking = true
        var next: (library: Library, trigger: LookTrigger)? = (library, trigger)
        while let current = next {
            lookAgain = nil
            await run(current.library, because: current.trigger)
            next = lookAgain
        }
        looking = false
        pump()
    }

    /// Waits until nothing is queued, running, looking or due another look (tests, and the command line).
    public func settle() async {
        while true {
            if let waiting = retry {
                await waiting.value
                if retry == waiting { retry = nil }
                continue
            }
            if !busy, !looking { return }
            try? await Task.sleep(for: .milliseconds(50))
        }
    }

    private func run(_ library: Library, because trigger: LookTrigger) async {
        retry?.cancel(); retry = nil
        guard FileManager.default.fileExists(atPath: library.root.path), LibraryStore.shared.kind(library) == .overlay else { lastLook = nil; return }
        // Another program working the library (the command line pruning it, say) goes first; this app's own lanes never stop it.
        guard RunLock.heldElsewhere(library) == nil else {
            stats.heldElsewhere += 1
            later(library, after: 60)
            return
        }
        let signpost = takeInSignposts.beginInterval("look", "\(trigger.rawValue)")
        let state = (memory: memory, own: own, tried: tried, last: lastLook?.root == library.root ? lastLook?.signature : nil,
                     salt: tried.count &* 31 &+ awaitingDescriber.count &* 7 &+ (ask == nil ? 1 : 2))
        let found = await Task.detached(priority: .utility) { () -> Scan in
            Self.scan(library, memory: state.memory, own: state.own, tried: state.tried, last: state.last, salt: state.salt)
        }.value
        takeInSignposts.endInterval("look", signpost)
        stats.looks += 1
        stats.lookCPU += found.cpu
        stats.lastLookCPU = found.cpu
        stats.lastTrigger = trigger
        if trigger == .retry { stats.retries += 1 }
        guard let result = found.result else {
            stats.unchanged += 1
            takeInLog.debug("look (\(trigger.rawValue, privacy: .public)): unchanged, \(found.cpu * 1000, format: .fixed(precision: 2)) ms")
            return
        }
        memory = result.memory
        own = result.own
        stats.reads += result.reads
        stats.fingerprints = memory.fingerprinted
        stats.duplicates = memory.duplicates.count
        lastLook = result.unsettled ? nil : (library.root, found.signature)
        var added = 0
        for item in result.pending {
            // Free work done and no describer: it waits for one rather than being taken in on every look.
            if item.why == .undescribed, ask == nil, let id = item.id, awaitingDescriber.contains(id) { continue }
            let key = item.file.source.relativePath
            guard queued.insert(key).inserted else { continue }
            queue.append((library, item))
            added += 1
        }
        takeInLog.debug("look (\(trigger.rawValue, privacy: .public)): \(result.files) files, \(added) to take in, \(result.reads) read, \(found.cpu * 1000, format: .fixed(precision: 2)) ms")
        if result.unsettled { later(library, after: OwnMedia.retryDelay(waits: result.waits)) }
        pump()
    }

    /// Another look, a while from now.
    private func later(_ library: Library, after seconds: TimeInterval) {
        retry?.cancel()
        retry = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            await self?.look(library, because: .retry)
        }
    }

    struct Scan: Sendable {
        struct Result: Sendable {
            var pending: [OwnMedia.Pending]
            var unsettled: Bool
            var waits: Int
            var memory: OwnMedia.Memory
            var own: OwnMedia.OwnRecords
            var files: Int
            var reads: Int
        }
        var signature: Int
        /// Nil when the folders are as the last look found them.
        var result: Result?
        var cpu: TimeInterval
    }

    /// One look's reading, off the actor: the walk, and only when something changed since `last`, the records.
    nonisolated static func scan(_ library: Library, memory: OwnMedia.Memory, own: OwnMedia.OwnRecords, tried: Set<String>, last: Int?, salt: Int,
                                 now: Date = Date()) -> Scan {
        let start = LookClock.thread()
        return autoreleasepool {
            let walked = OwnMedia.walk(library)
            var hasher = Hasher()
            hasher.combine(salt)
            for file in walked.files {
                hasher.combine(file.source.relativePath); hasher.combine(file.source.byteSize); hasher.combine(file.source.modified)
                hasher.combine(walked.sidecars[file.source.relativePath])
            }
            let signature = hasher.finalize()
            if let last, last == signature { return Scan(signature: signature, result: nil, cpu: LookClock.thread() - start) }
            var memory = memory, own = own
            let readsBefore = own.reads
            let found = OwnMedia.pending(walked.files, library: library,
                                         byPath: { own.record(at: $0, sidecar: walked.sidecars[$0], library: library) },
                                         byId: { try library.record($0) }, tried: tried, now: now, memory: &memory)
            own.forget(except: Set(walked.files.map(\.source.relativePath)))
            return Scan(signature: signature,
                        result: .init(pending: found.pending, unsettled: found.unsettled, waits: found.waits, memory: memory, own: own,
                                      files: walked.files.count, reads: own.reads - readsBefore),
                        cpu: LookClock.thread() - start)
        }
    }

    private func pump() {
        while running < atOnce, !queue.isEmpty {
            let next = queue.removeFirst()
            running += 1
            report()
            Task { await self.work(next.library, next.item) }
        }
        if running == 0, queue.isEmpty, !looking { say(nil) }
    }

    /// Sent only when it changes.
    private func say(_ words: String?) {
        guard words != status else { return }
        status = words
        events(.status(words))
    }

    /// "Describing 2 of your files…": how many are left, the one in hand included.
    private func report() {
        let left = running + queue.count
        let verb = ask != nil ? "Describing" : "Taking in"
        say(left == 1 ? "\(verb) one of your files…" : "\(verb) \(left) of your files…")
    }

    private func work(_ library: Library, _ item: OwnMedia.Pending) async {
        let locale = await preparedLocale()
        let readWords = !(item.id.map(noWords.contains) ?? false)
        do {
            let taken = try await OwnMedia.takeIn(item, library: library, ask: ask, locale: locale, readWords: readWords)
            if taken.wordsRead, taken.record.screenText == nil { noWords.insert(taken.record.id) }
            if ask == nil, taken.record.classification == nil { awaitingDescriber.insert(taken.record.id) }
            if taken.changed {
                stats.takenIn += 1
                events(.done(taken.record, library: library.root))
            } else {
                stats.unchangedTakeIns += 1
            }
        } catch {
            if let id = item.id { tried.insert(id) }
            events(.failed(item.file.source.filename, reason: error.localizedDescription))
        }
        queued.remove(item.file.source.relativePath)
        running -= 1
        if busy { report() }
        pump()
    }

    private func preparedLocale() async -> Locale? {
        if let locale { return locale }
        let prepared = transcribe ? try? await Transcriber.prepare(locale: Pipeline.Options().transcriptLocale) : nil
        locale = .some(prepared)
        return prepared
    }
}

/// Watches folders at the top of a library (FSEvents, at any depth): `Yours/` and `Memes/` of an Overlay
/// library, or a Music library's `Made/`. Calls `changed` once things have been quiet for `debounce` seconds.
///
/// Only what a take-in would act on counts: a media file (or a CutGood music note) appearing, changing, moving or
/// going, a folder of them moved in or out, and the watched folders themselves made, moved or deleted. FindGood's
/// own writing never counts: by default this process's events are ignored (FindGood asks for a look itself after
/// saving a file of its own there), and sidecars (`*.findgood.json` and the scratch files of their atomic writes),
/// sheets, cleaned copies, hidden files and anything in a hidden folder (a download still under way) don't count
/// from anyone. Events dropped or coalesced by the system, a volume mounted or unmounted, and the library folder
/// itself moved all count, so the take-in looks again and reconciles.
public final class OwnMediaWatch: @unchecked Sendable {
    private var stream: FSEventStreamRef?
    private let queue = DispatchQueue(label: "findgood.own-media-watch")
    private let debounce: TimeInterval
    private let changed: @Sendable () -> Void
    private var pending: DispatchWorkItem?
    let root: String
    /// The library's folder with symlinks resolved, as FSEvents reports paths.
    let realRoot: String
    /// The watched folders, lowercased.
    let folders: Set<String>
    private var seen = 0, counted = 0, fired = 0

    public init(library: Library, folders: [String] = [OwnMedia.yoursFolder, OwnMedia.memesFolder], debounce: TimeInterval = 2,
                ignoringSelf: Bool = true, changed: @escaping @Sendable () -> Void) {
        root = library.root.path
        // realpath, not `resolvingSymlinksInPath` (which turns /private/var/… back into /var/…): FSEvents reports real paths.
        realRoot = realpath(library.root.path, nil).map { pointer in defer { free(pointer) }; return String(cString: pointer) } ?? library.root.path
        self.folders = Set(folders.map { $0.lowercased() }); self.debounce = debounce; self.changed = changed
        // The library root is watched, so the folders can be made (or deleted) while it runs.
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil, copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, count, paths, flags, _ in
            guard let info else { return }
            let watch = Unmanaged<OwnMediaWatch>.fromOpaque(info).takeUnretainedValue()
            let list = unsafeBitCast(paths, to: NSArray.self) as? [String] ?? []
            var any = false
            for (index, path) in list.prefix(count).enumerated() where watch.counts(path, flags: flags[index]) { any = true }
            watch.seen += count
            if any { watch.counted += 1; watch.poke() }
        }
        var options = kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagNoDefer | kFSEventStreamCreateFlagWatchRoot
        if ignoringSelf { options |= kFSEventStreamCreateFlagIgnoreSelf }
        stream = FSEventStreamCreate(nil, callback, &context, [root] as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.5, UInt32(options))
        if let stream {
            FSEventStreamSetDispatchQueue(stream, queue)
            FSEventStreamStart(stream)
        }
    }

    deinit { stop() }

    public func stop() {
        guard let stream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
        self.stream = nil
        queue.sync { pending?.cancel() }
    }

    /// Events seen, batches that counted, and looks asked for (diagnostics).
    public var activity: (events: Int, counted: Int, fired: Int) { queue.sync { (seen, counted, fired) } }

    static let reconcile = FSEventStreamEventFlags(kFSEventStreamEventFlagMustScanSubDirs | kFSEventStreamEventFlagUserDropped
        | kFSEventStreamEventFlagKernelDropped | kFSEventStreamEventFlagRootChanged | kFSEventStreamEventFlagMount
        | kFSEventStreamEventFlagUnmount | kFSEventStreamEventFlagEventIdsWrapped)
    static let createdOrGone = FSEventStreamEventFlags(kFSEventStreamEventFlagItemCreated | kFSEventStreamEventFlagItemRemoved
        | kFSEventStreamEventFlagItemRenamed)
    static let onlyLabels = FSEventStreamEventFlags(kFSEventStreamEventFlagItemXattrMod | kFSEventStreamEventFlagItemFinderInfoMod)
    static let contentOrPlace = createdOrGone | FSEventStreamEventFlags(kFSEventStreamEventFlagItemModified | kFSEventStreamEventFlagItemInodeMetaMod
        | kFSEventStreamEventFlagItemChangeOwner)

    /// A change the take-in would act on (see the type's comment).
    func counts(_ path: String, flags: FSEventStreamEventFlags) -> Bool {
        if flags & Self.reconcile != 0 { return true }
        let base: String
        if path == realRoot || path.hasPrefix(realRoot + "/") { base = realRoot }
        else if path == root || path.hasPrefix(root + "/") { base = root }
        else { return false }
        let relative = path.dropFirst(base.count).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let parts = relative.split(separator: "/")
        guard let first = parts.first, folders.contains(first.lowercased()) else { return false }
        // Anything hidden, or in a hidden folder (a download still being fetched), waits until it's moved into view.
        guard !parts.contains(where: { $0.hasPrefix(".") }) else { return false }
        let isDirectory = flags & FSEventStreamEventFlags(kFSEventStreamEventFlagItemIsDir) != 0
        // Only labels changed (Finder tags, Spotlight, quarantine): nothing to take in.
        if flags & Self.contentOrPlace == 0, flags & Self.onlyLabels != 0 { return false }
        if parts.count == 1 || isDirectory {
            // A watched folder, or a folder in one: made, moved in or out, or deleted. Its own date changing is
            // only its contents changing, which have events of their own.
            return flags & Self.createdOrGone != 0
        }
        let name = String(parts.last!)
        if name.hasPrefix("._") || name.hasSuffix(".findgood.json") || name.contains(".findgood.json.") || name.hasSuffix(".sheet.jpg") { return false }
        let url = URL(fileURLWithPath: path)
        if ShotCleaner.isCleanedCopy(url) { return false }
        return OwnMedia.isMedia(url) || MusicTracks.isAudio(url) || name.hasSuffix(MusicTracks.noteSuffix)
    }

    /// Back-compatible form for a bare path (no flags): a file change.
    func counts(_ path: String) -> Bool { counts(path, flags: FSEventStreamEventFlags(kFSEventStreamEventFlagItemModified | kFSEventStreamEventFlagItemIsFile)) }

    private func poke() {
        pending?.cancel()
        let work = DispatchWorkItem { [weak self, changed] in
            self?.fired += 1
            changed()
        }
        pending = work
        queue.asyncAfter(deadline: .now() + debounce, execute: work)
    }
}
