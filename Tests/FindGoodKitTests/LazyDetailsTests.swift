import XCTest
@testable import FindGoodKit

/// A library opened from its record index leaves every transcript and shot index unread until something needs one
/// (`ClipDetails`): opening, browsing and searching (the spoken search included) read none one by one, and what is
/// read later is exactly what the record's file holds, whatever happened to the index meanwhile.
final class LazyDetailsTests: XCTestCase {
    var root: URL!
    override func setUp() { root = FileManager.default.temporaryDirectory.appendingPathComponent("findgood-lazy-\(UUID().uuidString)") }
    override func tearDown() {
        LibraryStore.shared.forget()
        RecordIndex.shared.flush()
        try? FileManager.default.removeItem(at: root)
    }

    func record(_ n: Int, transcript: Bool, shots: Bool) -> ClipRecord {
        var record = ClipRecord(id: "fg1-lazy\(n)", source: .init(root: "/raid", relativePath: "T/\(n).MOV", byteSize: Int64(1000 + n), modified: Date(timeIntervalSince1970: 1_790_000_000)))
        record.media = .init(durationSeconds: 30, width: 1920, height: 1080)
        record.media?.recorded = Date(timeIntervalSince1970: 1_780_000_000 + Double(n) * 60)
        record.library = .init(relativePath: "T/\(n).MOV", copiedAt: Date(timeIntervalSince1970: 1_790_000_000))
        record.classification = .init(tier: .likely, kind: .bRoll, confidence: 0.9, description: "Qantas A380 at the gate, clip \(n)", tags: ["gate"],
                                      facets: ["airlines": [n % 2 == 0 ? "Qantas" : "Emirates"]], quality: 3,
                                      shot: .init(type: "wide", motion: "static", creatorInFrame: false), reason: "", model: "m", effort: nil, briefId: "b",
                                      at: Date(timeIntervalSince1970: 1_790_000_000))
        if transcript {
            record.transcript = ClipTranscript(version: 1, engine: "test", locale: "en_AU",
                                               segments: [.init(start: 0, end: 2.5, text: "Welcome aboard flight \(n)"), .init(start: 2.5, end: 5, text: "to Sydney, it's a short one")],
                                               at: Date(timeIntervalSince1970: 1_790_000_000))
        }
        if shots {
            record.shotIndex = ShotIndex(version: ShotFinder.version, method: "ffmpeg", cuts: [10], picture: .init(aspect: 16 / 9, active: .whole, bugs: [], captioned: 0),
                                         shots: [ShotIndex.Shot(id: "s0", start: 0, end: 10, hash: "abc", use: "broll", about: ShotIndex.About(description: "Wingtip over the clouds \(n)")),
                                                 ShotIndex.Shot(id: "s1", start: 10, end: 30, hash: "def", use: "broll", about: ShotIndex.About(description: "Taxiing past the tower"))],
                                         described: .init(model: "m", promptVersion: ShotDescriber.promptVersion, at: Date(timeIntervalSince1970: 1_790_000_000)))
        }
        return record
    }

    /// A B-roll library of `count` clips, its index written, and this process made to forget it (a new launch).
    func library(_ count: Int = 40) throws -> Library {
        let library = Library(root: root.appendingPathComponent("BRoll"))
        try library.label(.broll)
        try library.prepare()
        for n in 0..<count { try library.save(record(n, transcript: n % 2 == 0, shots: n % 3 != 0)) }
        _ = library.loadRecords(refreshingSnapshot: true)
        RecordIndex.shared.flush()
        LibraryStore.shared.forget(library)
        return library
    }

    func fromFile(_ library: Library, _ id: String) throws -> ClipRecord {
        try FileIO.decoder.decode(ClipRecord.self, from: Data(contentsOf: library.recordURL(id)))
    }

    func testOpeningAndSearchingReadNoTranscriptOrShotIndexOneByOne() throws {
        let library = try library()
        let reads = RecordIndex.shared.detailReads
        let records = library.loadRecords(refreshingSnapshot: true)
        XCTAssertEqual(LibraryStore.shared.stats(library).fromIndex, 1)
        XCTAssertTrue(records.allSatisfy { !$0.details.isDecoded }, "nothing decoded at open")
        XCTAssertEqual(records.filter(\.hasTranscript).count, 20, "known without reading them")
        XCTAssertEqual(records.filter(\.hasShotIndex).count, 26)
        let catalog = SearchCatalog(records: records, brief: .aviation)
        var query = SearchQuery(); query.text = "wingtip"
        let hits = catalog.run(records, query, kind: .search, shots: true, order: .best, classifiedOnly: true).hits
        XCTAssertFalse(hits.isEmpty, "the shot index's words are searched, from the spans kept with the record")
        XCTAssertTrue(hits.allSatisfy { $0.shot != nil })
        query.text = "sydney"
        let spoken = catalog.run(records.filter(\.hasTranscript), query, kind: .spoken, shots: false, order: .best, classifiedOnly: false).hits
        XCTAssertEqual(spoken.count, 20)
        XCTAssertEqual(spoken.first?.quote?.text, "to Sydney, it's a short one")
        XCTAssertEqual(RecordIndex.shared.detailReads, reads, "no record's details were read one by one")
        XCTAssertTrue(records.allSatisfy { !$0.details.isDecoded }, "browsing and searching left them unread")
        // The same answers as the plain pass over fully read records.
        let full = try records.map { try fromFile(library, $0.id) }
        let plain = SearchCatalog(records: full, brief: .aviation)
        for text in ["wingtip", "taxiing tower", "qantas", ""] {
            var q = SearchQuery(); q.text = text
            XCTAssertEqual(catalog.run(records, q, kind: .search, shots: true, order: .best, classifiedOnly: true).hits.map(\.id),
                           plain.legacyRun(full, q, kind: .search, shots: true, order: .best, classifiedOnly: true).hits.map(\.id), text)
            XCTAssertEqual(catalog.run(records.filter(\.hasTranscript), q, kind: .spoken, shots: false, order: .best, classifiedOnly: false).hits.map(\.id),
                           plain.legacyRun(full.filter(\.hasTranscript), q, kind: .spoken, shots: false, order: .best, classifiedOnly: false).hits.map(\.id), text)
        }
    }

    func testDetailsReadWhenAskedForAreTheFilesAndSavingWritesTheSameBytes() throws {
        let library = try library()
        let records = library.loadRecords()
        let lazy = try XCTUnwrap(records.first { $0.id == "fg1-lazy4" })
        XCTAssertFalse(lazy.details.isDecoded)
        let file = try fromFile(library, lazy.id)
        XCTAssertEqual(lazy, file, "equal to the file's record (the details read to compare)")
        XCTAssertEqual(lazy.transcript, file.transcript)
        XCTAssertEqual(lazy.shotIndex, file.shotIndex)
        XCTAssertEqual(lazy.indexSpans, file.shotIndex?.spans())
        // Encoded (a save, a delivery): byte for byte the file.
        let other = try XCTUnwrap(records.first { $0.id == "fg1-lazy8" })
        XCTAssertEqual(try FileIO.encoder.encode(other), try Data(contentsOf: library.recordURL(other.id)))
        // Changing a copy leaves the original as it was.
        var copy = other
        copy.transcript = nil
        XCTAssertFalse(copy.hasTranscript)
        XCTAssertTrue(other.hasTranscript)
        XCTAssertEqual(other.transcript, try fromFile(library, other.id).transcript)
        let modified = library.recordURL(other.id)
        let date = try FileManager.default.attributesOfItem(atPath: modified.path)[.modificationDate] as? Date
        try library.save(other)
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: modified.path)[.modificationDate] as? Date, date, "saving it unchanged writes nothing")
    }

    func testAStaleOrMissingIndexFallsBackToTheFilesAndAnOldVersionIsReplaced() throws {
        let library = try library()
        var records = library.loadRecords()
        // The row changed under the record (another program rewrote the file and this process read it): its details come
        // from the file.
        let target = try XCTUnwrap(records.first { $0.id == "fg1-lazy2" })
        var rewritten = try fromFile(library, target.id)
        rewritten.transcript?.segments.append(.init(start: 5, end: 6, text: "added later"))
        Thread.sleep(forTimeInterval: 0.01)
        try FileIO.encoder.encode(rewritten).write(to: library.recordURL(target.id))
        _ = library.loadRecords()
        RecordIndex.shared.flush()
        XCTAssertEqual(target.transcript?.segments.count, 3, "the old row is gone; the file's details")
        // The index deleted while records from it are held: their details come from the files.
        records = library.loadRecords()
        let held = try XCTUnwrap(records.first { $0.id == "fg1-lazy6" })
        RecordIndex.shared.flush()
        RecordIndex.shared.discard(library)
        XCTAssertEqual(held.transcript, try fromFile(library, held.id).transcript)
        XCTAssertEqual(held.shotIndex, try fromFile(library, held.id).shotIndex)
        // An index of the earlier version (a whole record per row), as an upgrade finds it: not read, and replaced.
        RecordIndex.shared.flush()
        RecordIndex.shared.discard(library)
        let old = RecordIndex.shared.url(library).deletingLastPathComponent().appendingPathComponent("records-v1.sqlite")
        try Data("an old cache".utf8).write(to: old)
        LibraryStore.shared.forget(library)
        let reopened = library.loadRecords()
        XCTAssertEqual(reopened.count, 40)
        RecordIndex.shared.flush()
        XCTAssertFalse(FileManager.default.fileExists(atPath: old.path), "the earlier version's cache went")
        LibraryStore.shared.forget(library)
        let again = library.loadRecords()
        XCTAssertEqual(LibraryStore.shared.stats(library).fromIndex, 1)
        for record in again { XCTAssertEqual(record, try fromFile(library, record.id), record.id) }
    }
}
