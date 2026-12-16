import XCTest
@testable import FindGoodKit
import CutGoodCore

/// The library's records read once per process and kept up to date by reading only what changed (`LibraryStore`), and
/// kept between launches (`RecordIndex`), must say exactly what reading every file says: the catalog, CutGood's finds
/// with their usage notes, pruned finds left out. Every library is a temp folder.
final class LibraryStoreTests: XCTestCase {
    var root: URL!
    override func setUp() { root = FileManager.default.temporaryDirectory.appendingPathComponent("findgood-store-\(UUID().uuidString)") }
    override func tearDown() {
        LibraryStore.shared.forget()
        RecordIndex.shared.flush()
        try? FileManager.default.removeItem(at: root)
    }

    let iso: JSONEncoder = { let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601; return e }()

    func record(_ id: String, _ path: String, rating: Int? = nil, usage: [ClipRecord.Usage]? = nil) -> ClipRecord {
        var record = ClipRecord(id: id, source: .init(root: "/web", relativePath: (path as NSString).lastPathComponent, byteSize: 10, modified: Date(timeIntervalSince1970: 1_790_000_000)))
        record.library = .init(relativePath: path, copiedAt: Date(timeIntervalSince1970: 1_790_000_000))
        record.rating = rating
        record.usage = usage
        record.origin = .init(url: "https://example.org/\(id)", fetched: Date(timeIntervalSince1970: 1_790_000_000))
        return record
    }

    func file(_ library: Library, _ path: String) throws {
        let url = library.root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(path.utf8).write(to: url)
    }

    func receipt(_ library: Library, id: String, path: String, project: String = "p") throws {
        let receipt = NextLibrarySidecars.Receipt(id: id, relativePath: path, fetched: Date(timeIntervalSince1970: 1_790_000_000), projectId: project,
                                                  project: "Project \(project)", originalPath: "/tmp/\(id).mp4")
        try iso.encode(receipt).write(to: library.root.appendingPathComponent(path + NextLibrarySidecars.receiptSuffix))
    }

    func use(_ library: Library, id: String, path: String, projectId: String, project: String, name: String? = nil) throws {
        let use = NextLibrarySidecars.Use(id: id, projectId: projectId, project: project, at: Date(timeIntervalSince1970: 1_790_100_000))
        try iso.encode(use).write(to: library.root.appendingPathComponent(path + ".next-use-\(name ?? projectId).json"))
    }

    /// An Overlay library with every kind of record the readers meet.
    func richOverlay() throws -> Library {
        let library = Library(root: root.appendingPathComponent("Overlay"))
        try library.label(.overlay, name: "Overlay")
        // Hunt finds in the catalog.
        for n in 0..<5 {
            try file(library, "Found/site/clip\(n).mp4")
            try library.save(record("fg1-c\(n)", "Found/site/clip\(n).mp4", rating: n % 3 == 0 ? nil : n))
        }
        // CutGood's finds: catalogued, and not (the sidecar beside them is the record), with usage notes.
        let folder = "Found/next-video1"
        for n in 0..<6 {
            let path = "\(folder)/find\(n).mp4"
            try file(library, path)
            let find = record("fg1-n\(n)", path, usage: n == 2 ? [.init(project: "Video A", at: Date(timeIntervalSince1970: 1_790_000_000))] : nil)
            if n % 2 == 0 { try library.save(find) }
            else {
                // As Next writes it: an empty usage list, its own `next` section, and (here) a usage entry with a projectId.
                var json = try JSONSerialization.jsonObject(with: FileIO.encoder.encode(find)) as! [String: Any]
                json["usage"] = n == 3 ? [["project": "Old title", "projectId": "video-b", "at": "2026-09-01T00:00:00Z"]] : []
                json["next"] = ["status": "candidate"]
                try JSONSerialization.data(withJSONObject: json, options: [.sortedKeys]).write(to: library.root.appendingPathComponent(path + ".findgood.json"))
            }
            try receipt(library, id: "fg1-n\(n)", path: path)
        }
        // Usage notes: one per video; the same video twice; one renamed (matched by id); one about another clip; one unreadable.
        try use(library, id: "fg1-n0", path: "\(folder)/find0.mp4", projectId: "video-a", project: "Video A")
        try use(library, id: "fg1-n0", path: "\(folder)/find0.mp4", projectId: "video-b", project: "Video B")
        try use(library, id: "fg1-n1", path: "\(folder)/find1.mp4", projectId: "video-a", project: "Video A")
        try use(library, id: "fg1-n1", path: "\(folder)/find1.mp4", projectId: "video-a", project: "Video A again", name: "video-a-2")
        try use(library, id: "fg1-n2", path: "\(folder)/find2.mp4", projectId: "video-x", project: "Video A")
        try use(library, id: "fg1-n3", path: "\(folder)/find3.mp4", projectId: "video-b", project: "Renamed video B")
        try use(library, id: "fg1-other", path: "\(folder)/find4.mp4", projectId: "video-c", project: "Video C")
        try Data("not json".utf8).write(to: library.root.appendingPathComponent("\(folder)/find5.mp4.next-use-broken.json"))
        // Found/Recordings, and a second Next folder.
        try file(library, "Found/Recordings/long.mov")
        try library.save(record("fg1-r", "Found/Recordings/long.mov"))
        try receipt(library, id: "fg1-r", path: "Found/Recordings/long.mov")
        try use(library, id: "fg1-r", path: "Found/Recordings/long.mov", projectId: "video-d", project: "Video D")
        try file(library, "Found/next-video2/other.mp4")
        try library.save(record("fg1-o", "Found/next-video2/other.mp4"))
        try receipt(library, id: "fg1-o", path: "Found/next-video2/other.mp4", project: "q")
        // A pruned find: its catalog row stays, its file and receipt are gone.
        try library.save(record("fg1-pruned", "Found/next-video1/pruned.mp4"))
        // A receipt pointing out of its folder is ignored.
        try file(library, "Found/next-video2/escape.mp4")
        let escape = NextLibrarySidecars.Receipt(id: "fg1-escape", relativePath: "Found/next-video1/find0.mp4", fetched: Date(), projectId: "p", project: "P", originalPath: "/x")
        try iso.encode(escape).write(to: library.root.appendingPathComponent("Found/next-video2/escape.mp4" + NextLibrarySidecars.receiptSuffix))
        return library
    }

    /// Records as written to disk (records keep whole seconds), by id.
    func encoded(_ records: [ClipRecord]) throws -> [String: Data] {
        var out: [String: Data] = [:]
        for record in records { out[record.id] = try FileIO.encoder.encode(record) }
        return out
    }

    func assertSame(_ library: Library, _ message: String = "", file: StaticString = #filePath, line: UInt = #line) throws {
        let store = library.loadRecords()
        let legacy = library.legacyLoadRecords(refreshingSnapshot: false)
        XCTAssertEqual(Set(store.map(\.id)), Set(legacy.map(\.id)), message, file: file, line: line)
        let a = try encoded(store), b = try encoded(legacy)
        for id in b.keys.sorted() where a[id] != b[id] {
            XCTFail("\(id) differs \(message):\n\(String(decoding: a[id] ?? Data(), as: UTF8.self))\nvs\n\(String(decoding: b[id]!, as: UTF8.self))", file: file, line: line)
        }
    }

    // MARK: Parity

    func testTheStoreReadsExactlyWhatReadingEveryFileReads() throws {
        let library = try richOverlay()
        try assertSame(library, "first read")
        let records = library.loadRecords()
        let byId = Dictionary(records.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        XCTAssertNil(byId["fg1-pruned"], "a pruned find's old row is left out")
        XCTAssertNil(byId["fg1-escape"])
        XCTAssertEqual(byId["fg1-n0"]?.usage?.map(\.project).sorted(), ["Video A", "Video B"], "in the order the folder lists them, as before")
        XCTAssertEqual(byId["fg1-n1"]?.usage?.map(\.project), ["Video A"], "one note per video")
        XCTAssertEqual(byId["fg1-n2"]?.usage?.map(\.project), ["Video A"], "matched by title")
        XCTAssertEqual(byId["fg1-n3"]?.usage?.map(\.project), ["Old title"], "matched by the video's id from Next's own sidecar")
        XCTAssertEqual(byId["fg1-n4"]?.usage, [], "a note about another clip doesn't count; a find always has a usage list")
        XCTAssertEqual(byId["fg1-r"]?.usage?.map(\.project), ["Video D"], "long recordings too")
        // One record at a time says the same, for every kind (and nothing for one that isn't there).
        for id in byId.keys.sorted() + ["fg1-pruned", "fg1-missing", "fg1-escape"] {
            let one = try library.record(id)
            let legacy = try legacyRecord(library, id)
            XCTAssertEqual(try one.map { try FileIO.encoder.encode($0) }, try legacy.map { try FileIO.encoder.encode($0) }, id)
        }
    }

    /// `Library.record` as it was: the catalog entry through every receipt of the library.
    func legacyRecord(_ library: Library, _ id: String) throws -> ClipRecord? {
        let url = library.recordURL(id)
        guard FileManager.default.fileExists(atPath: url.path) else { return library.legacyNextRecords([]).first { $0.id == id } }
        return library.legacyNextRecords([try FileIO.decoder.decode(ClipRecord.self, from: Data(contentsOf: url))]).first { $0.id == id }
    }

    func testOneChangedClipIsReadAloneAndChangesFromOtherProgramsAreSeen() throws {
        let library = try richOverlay()
        _ = library.loadRecords()
        let reads = LibraryStore.shared.stats(library)
        _ = library.loadRecords()
        XCTAssertEqual(LibraryStore.shared.stats(library).catalogReads, reads.catalogReads, "nothing changed: nothing read")
        XCTAssertEqual(LibraryStore.shared.stats(library).nextReads, reads.nextReads)
        // Another program changes one record (written in place, the folder's date untouched).
        var changed = try XCTUnwrap(library.record("fg1-c1"))
        changed.rating = 5
        let folderDate = try XCTUnwrap(FileStamp.date(library.catalog))
        try FileIO.encoder.encode(changed).write(to: library.recordURL("fg1-c1"))
        try FileManager.default.setAttributes([.modificationDate: folderDate], ofItemAtPath: library.catalog.path)
        XCTAssertEqual(library.loadRecords().first { $0.id == "fg1-c1" }?.rating, 5)
        XCTAssertEqual(LibraryStore.shared.stats(library).catalogReads, reads.catalogReads + 1, "only that one was read")
        // CutGood adds a usage note, and files a new find.
        try use(library, id: "fg1-n4", path: "Found/next-video1/find4.mp4", projectId: "video-z", project: "Video Z")
        try file(library, "Found/next-video1/find9.mp4")
        try FileIO.encoder.encode(record("fg1-n9", "Found/next-video1/find9.mp4")).write(to: library.root.appendingPathComponent("Found/next-video1/find9.mp4.findgood.json"))
        try receipt(library, id: "fg1-n9", path: "Found/next-video1/find9.mp4")
        let after = library.loadRecords()
        XCTAssertEqual(after.first { $0.id == "fg1-n4" }?.usage?.map(\.project), ["Video Z"])
        XCTAssertNotNil(after.first { $0.id == "fg1-n9" })
        try assertSame(library, "after changes")
        // A record removed, and a find pruned.
        try FileManager.default.removeItem(at: library.recordURL("fg1-c2"))
        try FileManager.default.removeItem(at: library.root.appendingPathComponent("Found/next-video1/find0.mp4"))
        try assertSame(library, "after removals")
        XCTAssertNil(library.loadRecords().first { $0.id == "fg1-c2" })
    }

    func testAGenerationOnlyMovesWhenRecordsChange() throws {
        let library = try richOverlay()
        _ = library.loadRecords()
        let generation = LibraryStore.shared.generation(library)
        _ = library.loadRecords()
        _ = library.loadRecords()
        XCTAssertEqual(LibraryStore.shared.generation(library), generation)
        var record = try XCTUnwrap(library.record("fg1-c3"))
        record.rating = 1
        try library.save(record)
        XCTAssertEqual(library.loadRecords().first { $0.id == "fg1-c3" }?.rating, 1, "this process's own save, at once")
        XCTAssertGreaterThan(LibraryStore.shared.generation(library), generation)
    }

    // MARK: The index between launches

    func testANewProcessStartsFromTheIndexAndAStaleDamagedOrForeignIndexIsRebuilt() throws {
        let library = try richOverlay()
        _ = library.loadRecords(refreshingSnapshot: true)
        RecordIndex.shared.flush()
        let index = RecordIndex.shared.url(library)
        XCTAssertTrue(FileManager.default.fileExists(atPath: index.path))
        XCTAssertTrue(index.path.hasPrefix(library.workspace.path), "kept on the library's drive")

        // A new process: from the index, reading no catalog file.
        LibraryStore.shared.forget(library)
        try assertSame(library, "from the index")
        XCTAssertEqual(LibraryStore.shared.stats(library).fromIndex, 1)
        XCTAssertEqual(LibraryStore.shared.stats(library).catalogReads, 0)

        // Stale: a record changed while no FindGood was running. The row is passed over and the file read.
        var changed = try XCTUnwrap(library.record("fg1-c4"))
        changed.rating = 2
        Thread.sleep(forTimeInterval: 0.01)
        try FileIO.encoder.encode(changed).write(to: library.recordURL("fg1-c4"))
        LibraryStore.shared.forget(library)
        XCTAssertEqual(library.loadRecords().first { $0.id == "fg1-c4" }?.rating, 2)
        XCTAssertEqual(LibraryStore.shared.stats(library).catalogReads, 1)
        RecordIndex.shared.flush()

        // Damaged: thrown away, the library read the old way, the index built again.
        try Data("not a database".utf8).write(to: index)
        for suffix in ["-wal", "-shm"] { try? FileManager.default.removeItem(at: URL(fileURLWithPath: index.path + suffix)) }
        LibraryStore.shared.forget(library)
        try assertSame(library, "after damage")
        XCTAssertEqual(LibraryStore.shared.stats(library).fromIndex, 0)
        RecordIndex.shared.flush()
        LibraryStore.shared.forget(library)
        _ = library.loadRecords()
        XCTAssertEqual(LibraryStore.shared.stats(library).fromIndex, 1, "built again")

        // Another library's (relabelled): not used.
        try library.label(.overlay, name: "Renamed")
        LibraryStore.shared.forget(library)
        try assertSame(library, "relabelled")
        XCTAssertEqual(LibraryStore.shared.stats(library).fromIndex, 0)

        // Deleted: the library opens the old way.
        RecordIndex.shared.flush()
        RecordIndex.shared.discard(library)
        LibraryStore.shared.forget(library)
        try assertSame(library, "no index")
    }

    func testAnIndexThatDisagreesWithItsFilesIsThrownAway() throws {
        let library = try richOverlay()
        _ = library.loadRecords()
        RecordIndex.shared.flush()
        LibraryStore.shared.forget(library)
        let indexed = try XCTUnwrap(RecordIndex.shared.load(library))
        var wrong = indexed
        wrong["fg1-c1"]?.record?.rating = 99
        XCTAssertTrue(RecordIndex.shared.spotCheck(library, catalog: indexed, sample: indexed.count))
        XCTAssertFalse(RecordIndex.shared.spotCheck(library, catalog: wrong, sample: wrong.count))
        XCTAssertFalse(FileManager.default.fileExists(atPath: RecordIndex.shared.url(library).path))
    }

    // MARK: CutGood's reader

    func testCutGoodsQuickFindReaderStillSeesFindGoodsChanges() throws {
        let library = try richOverlay()
        let shared = try XCTUnwrap(FindGoodLibrary.at(library.root))
        let before = shared.clips()
        XCTAssertFalse(before.isEmpty)
        // A real change: seen. Saving the same record again: the catalog stamp CutGood watches doesn't move.
        var record = try XCTUnwrap(library.record("fg1-c1"))
        // CutGood's `catalogStamp` is the catalog folder's date (and Next's folders').
        let stamp = FileStamp.date(library.catalog)
        try library.save(record)
        XCTAssertEqual(FileStamp.date(library.catalog), stamp, "an unchanged save doesn't wake CutGood")
        Thread.sleep(forTimeInterval: 1.1)
        record.classification = .init(tier: .definitely, kind: .bRoll, confidence: 1, description: "A brand new description", tags: [], facets: [:],
                                      quality: 4, shot: .init(type: "wide", motion: "static", creatorInFrame: false), reason: "", model: "m",
                                      effort: nil, briefId: "b", at: Date(timeIntervalSince1970: 1_790_000_000))
        try library.save(record)
        XCTAssertNotEqual(FileStamp.date(library.catalog), stamp)
        XCTAssertTrue(shared.clips().contains { $0.text.contains("brand new description") })
    }
}
