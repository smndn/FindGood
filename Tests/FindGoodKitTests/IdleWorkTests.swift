import XCTest
import AppKit
import CoreServices
@testable import FindGoodKit
import CutGoodCore

/// FindGood left alone does nothing (docs/PERFORMANCE.md): its own writes never wake its watch, a file that can't be
/// described, a copy of a file, or a file dated in the future is never taken in over and over, looks never pile up,
/// and a look that finds nothing new reads nothing and writes nothing. Every library is a temp folder.
final class IdleWorkTests: XCTestCase {
    var root: URL!
    override func setUp() {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("findgood-idle-\(UUID().uuidString)").resolvingSymlinksInPath()
    }
    override func tearDown() {
        LibraryStore.shared.forget()
        try? FileManager.default.removeItem(at: root)
    }

    func overlay() throws -> Library {
        let library = Library(root: root.appendingPathComponent("Overlay"))
        try library.label(.overlay, name: "Overlay")
        return library
    }

    @discardableResult
    func picture(_ path: String, in library: Library, shade: CGFloat = 0.3, age: TimeInterval = 60) throws -> URL {
        let url = library.root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let image = NSImage(size: NSSize(width: 320, height: 180), flipped: false) { rect in NSColor(white: shade, alpha: 1).setFill(); rect.fill(); return true }
        let png = try XCTUnwrap(NSBitmapImageRep(data: XCTUnwrap(image.tiffRepresentation))?.representation(using: .png, properties: [:]))
        try png.write(to: url)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-age)], ofItemAtPath: url.path)
        return url
    }

    static let stubAsk: OwnMedia.Ask = { record, sheets, brief in
        ClipRecord.Classification(tier: .likely, kind: .mixed, confidence: 0.9, description: "Described: \(record.source.filename)",
                                  tags: [], facets: [:], quality: 3, shot: .init(type: "wide", motion: "static", creatorInFrame: false),
                                  reason: "", model: "stub", effort: nil, briefId: brief.id, at: Date())
    }

    /// Read fresh each time (a URL keeps the resource values it read once).
    func modified(_ url: URL) -> Date? { (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date }

    /// Waits until `condition` holds, or `timeout` passes.
    func wait(_ timeout: TimeInterval, until condition: @escaping () -> Bool) async {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end, !condition() { try? await Task.sleep(for: .milliseconds(50)) }
    }

    // MARK: The watch

    func testTheWatchCountsOnlyWhatATakeInWouldActOn() throws {
        let library = try overlay()
        let watch = OwnMediaWatch(library: library) {}
        defer { watch.stop() }
        let base = watch.realRoot
        let file = FSEventStreamEventFlags(kFSEventStreamEventFlagItemIsFile | kFSEventStreamEventFlagItemCreated)
        let renamed = FSEventStreamEventFlags(kFSEventStreamEventFlagItemIsFile | kFSEventStreamEventFlagItemRenamed)
        let dirModified = FSEventStreamEventFlags(kFSEventStreamEventFlagItemIsDir | kFSEventStreamEventFlagItemInodeMetaMod)
        let dirCreated = FSEventStreamEventFlags(kFSEventStreamEventFlagItemIsDir | kFSEventStreamEventFlagItemCreated)
        let xattr = FSEventStreamEventFlags(kFSEventStreamEventFlagItemIsFile | kFSEventStreamEventFlagItemXattrMod)
        // What counts: media coming, going or changing; folders of them; the folders themselves; anything dropped or remounted.
        XCTAssertTrue(watch.counts(base + "/Yours/clip.mp4", flags: renamed))
        XCTAssertTrue(watch.counts(base + "/memes/face.gif", flags: file), "folder names are matched without case")
        XCTAssertTrue(watch.counts(base + "/Yours/trip", flags: dirCreated))
        XCTAssertTrue(watch.counts(base + "/Yours", flags: dirCreated))
        XCTAssertTrue(watch.counts(base, flags: FSEventStreamEventFlags(kFSEventStreamEventFlagMustScanSubDirs)))
        XCTAssertTrue(watch.counts("/", flags: FSEventStreamEventFlags(kFSEventStreamEventFlagKernelDropped)))
        XCTAssertTrue(watch.counts(base, flags: FSEventStreamEventFlags(kFSEventStreamEventFlagRootChanged)))
        XCTAssertTrue(watch.counts(base + "/Yours/x.png", flags: FSEventStreamEventFlags(kFSEventStreamEventFlagMount)))
        // What doesn't: FindGood's sidecars and the scratch files of their atomic writes, sheets, hidden things, a
        // folder's own date, labels only, anything outside the folders.
        XCTAssertFalse(watch.counts(base + "/Yours/clip.mp4.findgood.json", flags: renamed))
        XCTAssertFalse(watch.counts(base + "/Yours/clip.mp4.findgood.json.sb-aba45a07-Sfls7R", flags: file), "macOS 27's atomic-write scratch file")
        XCTAssertFalse(watch.counts(base + "/Yours/clip.mp4.sheet.jpg", flags: file))
        XCTAssertFalse(watch.counts(base + "/Yours/.fetching-abc/clip.mp4", flags: file), "a download still under way")
        XCTAssertFalse(watch.counts(base + "/Yours/._clip.mp4", flags: file))
        XCTAssertFalse(watch.counts(base + "/Yours/notes.txt", flags: file))
        XCTAssertFalse(watch.counts(base + "/Yours/clip.mp4.clips.json", flags: file), "CutGood's clips of a recording")
        XCTAssertFalse(watch.counts(base + "/Yours", flags: dirModified), "the folder's own date moving says nothing")
        XCTAssertFalse(watch.counts(base + "/Yours/trip", flags: dirModified))
        XCTAssertFalse(watch.counts(base + "/Yours/clip.mp4", flags: xattr), "a Finder tag or Spotlight's mark")
        XCTAssertFalse(watch.counts(base + "/Found/next-a/clip.mp4", flags: file))
        XCTAssertFalse(watch.counts(base + "/.findgood/catalog/fg1-a.json", flags: file))
        // The Music library's watch: tracks and CutGood's notes.
        let music = OwnMediaWatch(library: library, folders: [MusicTracks.madeFolder]) {}
        defer { music.stop() }
        XCTAssertTrue(music.counts(base + "/Made/2026-10/a.mp3", flags: file))
        XCTAssertTrue(music.counts(base + "/Made/2026-10/a.mp3.cutgood.json", flags: renamed))
        XCTAssertFalse(music.counts(base + "/Made/2026-10/a.mp3.findgood.json.sb-1-2", flags: file))
    }

    func testFindGoodsOwnAtomicSavesNeverWakeTheWatchButAnotherProgramsDropDoes() async throws {
        let library = try overlay()
        let fired = Seen()
        // The filter alone, even counting this process's events, ignores a sidecar save.
        let filterOnly = OwnMediaWatch(library: library, debounce: 0.2, ignoringSelf: false) { fired.add("filter") }
        let watch = OwnMediaWatch(library: library, debounce: 0.2) { fired.add("watch") }
        defer { filterOnly.stop(); watch.stop() }
        try await Task.sleep(for: .milliseconds(800))
        try picture("Yours/own.png", in: library)
        try await Task.sleep(for: .seconds(1.5))
        let afterDrop = fired.all
        XCTAssertTrue(afterDrop.contains("filter"), "this process's own drop counts for the filter-only watch")
        XCTAssertFalse(afterDrop.contains("watch"), "a watch ignoring this process stays quiet: FindGood asks for its own looks")
        fired.clear()
        var record = ClipRecord(id: "fg1-own", source: .init(root: library.root.path, relativePath: "Yours/own.png", byteSize: 1, modified: Date()))
        record.library = .init(relativePath: "Yours/own.png", copiedAt: Date())
        try library.save(record)
        record.problem = "changed"
        try library.save(record)
        try await Task.sleep(for: .seconds(1.5))
        XCTAssertEqual(fired.all, [], "a sidecar's atomic save (and its scratch file) wakes nothing")

        // Another program copying a picture in (as CutGood or Finder does) is seen.
        let staged = try picture("staged.png", in: Library(root: root), shade: 0.8)
        try FileManager.default.createDirectory(at: library.root.appendingPathComponent("Memes"), withIntermediateDirectories: true)
        try await Task.sleep(for: .seconds(1))
        let copy = Process()
        copy.executableURL = URL(fileURLWithPath: "/bin/cp")
        copy.arguments = [staged.path, library.root.appendingPathComponent("Memes/dropped.png").path]
        try copy.run(); copy.waitUntilExit()
        await wait(10) { fired.all.contains("watch") }
        XCTAssertTrue(fired.all.contains("watch"), "a drop by another process wakes the watch")
    }

    // MARK: Looks

    func testWithoutADescriberAFileIsTakenInOnceAndWaitsWithoutWritingThenIsDescribedWhenOneComes() async throws {
        let library = try overlay()
        try picture("Memes/later.png", in: library)
        let done = Seen()
        let takeIn = TakeIn(ask: nil, transcribe: false) { event in if case .done(let record, _) = event { done.add(record.id) } }
        await takeIn.look(library)
        await takeIn.settle()
        let record = try XCTUnwrap(library.loadRecords().first)
        XCTAssertNil(record.classification)
        XCTAssertEqual(done.all, [record.id])
        let catalog = library.recordURL(record.id), sidecar = library.root.appendingPathComponent("Memes/later.png.findgood.json")
        let stamps = (modified(catalog), modified(sidecar))
        // Looks again and again (the watch, a hunt ending): nothing is taken in, read or written.
        for trigger in [LookTrigger.watch, .saved, .watch, .launch] {
            await takeIn.look(library, because: trigger)
            await takeIn.settle()
        }
        let stats = await takeIn.stats
        XCTAssertEqual(stats.takenIn, 1)
        XCTAssertEqual(stats.unchangedTakeIns, 0, "never even tried again")
        XCTAssertGreaterThanOrEqual(stats.unchanged, 3, "the looks after found the folder as it was: \(stats)")
        XCTAssertEqual(modified(catalog), stats.takenIn == 1 ? stamps.0 : nil)
        XCTAssertEqual(modified(sidecar), stamps.1)
        XCTAssertEqual(done.all.count, 1)
        // A describer signs in: the file waiting for one is described, once.
        await takeIn.describe(with: Self.stubAsk, library: library)
        await takeIn.settle()
        XCTAssertEqual(try library.record(record.id)?.classification?.description, "Described: later.png")
        XCTAssertEqual(done.all.count, 2)
    }

    func testTwoCopiesOfTheSameBytesNeverTakeTheRecordFromEachOther() async throws {
        let library = try overlay()
        let first = try picture("Memes/a.png", in: library, shade: 0.4)
        try FileManager.default.createDirectory(at: library.root.appendingPathComponent("Yours"), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: first, to: library.root.appendingPathComponent("Yours/b.png"))
        let done = Seen()
        let takeIn = TakeIn(ask: Self.stubAsk, transcribe: false) { event in if case .done(let record, _) = event { done.add(record.library?.relativePath ?? "") } }
        await takeIn.look(library)
        await takeIn.settle()
        let records = library.loadRecords()
        XCTAssertEqual(records.count, 1)
        XCTAssertEqual(records.first?.library?.relativePath, "Memes/a.png", "the first by path, every time")
        let catalog = library.recordURL(try XCTUnwrap(records.first).id)
        let stamp = modified(catalog)
        for _ in 0..<4 {
            await takeIn.look(library, because: .watch)
            await takeIn.settle()
        }
        XCTAssertEqual(done.all, ["Memes/a.png"], "the copy is never taken in")
        XCTAssertEqual(modified(catalog), stamp, "and nothing is written")
        XCTAssertEqual(try library.record(records[0].id)?.library?.relativePath, "Memes/a.png")
        let stats = await takeIn.stats
        XCTAssertEqual(stats.duplicates, 1)
        // The first goes: the record follows the copy.
        try FileManager.default.removeItem(at: first)
        await takeIn.look(library, because: .watch)
        await takeIn.settle()
        XCTAssertEqual(try library.record(records[0].id)?.library?.relativePath, "Yours/b.png")
    }

    func testAFileDatedInTheFutureIsTakenInOnceItsSizeHoldsStillNotLookedAtForever() throws {
        let library = try overlay()
        let url = try picture("Yours/tomorrow.png", in: library, age: -86_400)
        let size = Int64(try XCTUnwrap(url.resourceValues(forKeys: [.fileSizeKey]).fileSize))
        let file = SourceFile(url: url, source: .init(root: library.root.path, relativePath: "Yours/tomorrow.png", byteSize: size,
                                                      modified: Date().addingTimeInterval(86_400)))
        var memory = OwnMedia.Memory()
        let now = Date()
        var found = OwnMedia.pending([file], library: library, byPath: { _ in nil }, byId: { _ in nil }, tried: [], now: now, memory: &memory)
        XCTAssertTrue(found.unsettled, "first seen: wait to see its size hold still")
        XCTAssertTrue(found.pending.isEmpty)
        found = OwnMedia.pending([file], library: library, byPath: { _ in nil }, byId: { _ in nil }, tried: [], now: now.addingTimeInterval(1), memory: &memory)
        XCTAssertTrue(found.unsettled)
        found = OwnMedia.pending([file], library: library, byPath: { _ in nil }, byId: { _ in nil }, tried: [], now: now.addingTimeInterval(4), memory: &memory)
        XCTAssertFalse(found.unsettled, "the same size for longer than the settling time: settled, whatever its date says")
        XCTAssertEqual(found.pending.map(\.why), [.new])
        // A file still being written backs off to a look a minute, never stops being seen, never spins.
        XCTAssertEqual(OwnMedia.retryDelay(waits: 1), OwnMedia.settleSeconds + 1)
        XCTAssertEqual(OwnMedia.retryDelay(waits: 100), 60)
        XCTAssertLessThanOrEqual(OwnMedia.retryDelay(waits: 12), 60)
    }

    func testLooksAskedForWhileOneRunsAreMergedAndAnUnchangedLookReadsNothing() async throws {
        let library = try overlay()
        for n in 0..<6 { try picture("Yours/p\(n).png", in: library, shade: CGFloat(n) / 8) }
        let takeIn = TakeIn(ask: Self.stubAsk, transcribe: false)
        await takeIn.look(library)
        await takeIn.settle()
        // The look after the take-in reads the records it wrote, once.
        await takeIn.look(library, because: .watch)
        await takeIn.settle()
        let before = await takeIn.stats
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<20 { group.addTask { await takeIn.look(library, because: .watch) } }
        }
        await takeIn.settle()
        let after = await takeIn.stats
        XCTAssertLessThanOrEqual(after.looks - before.looks, 3, "twenty asks, at most a couple of looks: \(after)")
        XCTAssertGreaterThanOrEqual(after.merged - before.merged, 17)
        XCTAssertEqual(after.reads, before.reads, "a look that found nothing new read no record")
        XCTAssertEqual(after.takenIn, 6)
    }

    // MARK: Writing only what changed

    func testSavingTheSameRecordAgainWritesNothing() throws {
        let library = try overlay()
        var record = ClipRecord(id: "fg1-same", source: .init(root: library.root.path, relativePath: "Yours/a.png", byteSize: 3, modified: Date(timeIntervalSince1970: 1_700_000_000)))
        record.library = .init(relativePath: "Yours/a.png", copiedAt: Date(timeIntervalSince1970: 1_700_000_000))
        try library.save(record)
        let catalog = library.recordURL(record.id), sidecar = library.root.appendingPathComponent("Yours/a.png.findgood.json")
        let past = Date().addingTimeInterval(-600)
        for url in [catalog, sidecar, library.catalog] { try FileManager.default.setAttributes([.modificationDate: past], ofItemAtPath: url.path) }
        try library.save(record)
        XCTAssertEqual(modified(catalog), past)
        XCTAssertEqual(modified(sidecar), past)
        XCTAssertEqual(modified(library.catalog), past, "CutGood's Quick Find watches the catalog folder's date")
        record.rating = 4
        try library.save(record)
        XCTAssertNotEqual(modified(catalog), past)
        XCTAssertEqual(try library.record(record.id)?.rating, 4)
        // A missing sidecar is written again even when the catalog entry is the same.
        try FileManager.default.removeItem(at: sidecar)
        try library.save(record)
        XCTAssertTrue(FileManager.default.fileExists(atPath: sidecar.path))
    }

    // MARK: Music

    func testMusicLooksAreMergedSkipWhenUnchangedAndACopiedTrackIsLeftAlone() async throws {
        let library = Library(root: root.appendingPathComponent("Music"))
        try library.label(.music, name: "Music")
        let made = library.root.appendingPathComponent("Made/2026-10", isDirectory: true)
        try FileManager.default.createDirectory(at: made, withIntermediateDirectories: true)
        // Not real sound: each fails to probe, once, and isn't tried again this session.
        try Data(repeating: 1, count: 4096).write(to: made.appendingPathComponent("a.wav"))
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-60)], ofItemAtPath: made.appendingPathComponent("a.wav").path)
        let failed = Seen()
        let takeIn = MusicTakeIn { event in if case .failed(let name, _) = event { failed.add(name) } }
        await takeIn.look(library)
        await takeIn.settle()
        for _ in 0..<5 { await takeIn.look(library, because: .watch) }
        await takeIn.settle()
        let stats = await takeIn.stats
        XCTAssertEqual(failed.all, ["a.wav"], "tried once")
        XCTAssertGreaterThanOrEqual(stats.unchanged, 4, "\(stats)")
    }
}

private final class Seen: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [String] = []
    func add(_ item: String) { lock.lock(); items.append(item); lock.unlock() }
    func clear() { lock.lock(); items = []; lock.unlock() }
    var all: [String] { lock.lock(); defer { lock.unlock() }; return items }
}
