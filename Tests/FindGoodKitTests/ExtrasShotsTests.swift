import XCTest
@testable import FindGoodKit
import CutGoodCore

/// A long recording on CutGood's Extras page (docs/OWN_MEDIA.md, "Extras"): the clips CutGood marked in it
/// (`<file>.clips.json`) are its shots in search and in the Search window, read again when the file changes, and
/// FindGood's own shot finder leaves it alone.
final class ExtrasShotsTests: XCTestCase {
    var root: URL!
    override func setUp() { root = FileManager.default.temporaryDirectory.appendingPathComponent("findgood-extras-\(UUID().uuidString)") }
    override func tearDown() { try? FileManager.default.removeItem(at: root) }

    func overlay() throws -> Library {
        let library = Library(root: root.appendingPathComponent("Overlay"))
        try library.label(.overlay, name: "Overlay")
        try FileManager.default.createDirectory(at: library.root.appendingPathComponent("Yours/Extras"), withIntermediateDirectories: true)
        return library
    }

    /// A record of an hour-long file in `Yours/Extras/`, as `OwnMedia.takeIn` makes one: its library as the root.
    func recording(in library: Library, classified: Bool = true) -> ClipRecord {
        let path = "Yours/Extras/Hangar tour.mp4"
        var record = ClipRecord(id: "fg1-tour", source: .init(root: library.root.path, relativePath: path, byteSize: 1_000, modified: .distantPast))
        record.library = .init(relativePath: path, copiedAt: .distantPast)
        record.shelf = ClipRecord.Shelf.yours
        record.media = .init(durationSeconds: 3600, width: 1920, height: 1080)
        if classified {
            record.classification = .init(tier: .likely, kind: .mixed, confidence: 0.9, description: "A long walk round a maintenance hangar", tags: [],
                                          facets: [:], quality: 4, shot: .init(type: "medium", motion: "handheld", creatorInFrame: false),
                                          shots: [.init(start: 0, end: 3600, description: "the whole thing", subjects: [], size: "medium", motion: "handheld",
                                                        role: "cutaway", quality: 4, hero: false)],
                                          reason: "", model: "stub", effort: nil, briefId: "b", at: .distantPast)
        }
        return record
    }

    func writeClips(_ scenes: [ExtrasClips.Scene], in library: Library) throws {
        try ExtrasClips(sourceFingerprint: "f", durationSeconds: 3600, cuts: [], scenes: scenes, refinedWithTranscript: true)
            .write(beside: library.root.appendingPathComponent("Yours/Extras/Hangar tour.mp4"))
    }

    static let scenes: [ExtrasClips.Scene] = [
        .init(id: "x1", start: 0, end: 18, words: "This is the A380's landing gear", labels: ["aircraft", "hangar"]),
        .init(id: "x2", start: 18, end: 40, words: "", labels: ["engine"]),
    ]

    func testAnExtrasRecordingsClipsAreItsShotsInSearch() throws {
        let library = try overlay()
        let record = recording(in: library)
        XCTAssertEqual(ClipSearch.shots(record).map(\.description), ["the whole thing"], "no clips yet: the classifier's shot")
        XCTAssertFalse(ExtrasShots.has(record))
        try writeClips(Self.scenes, in: library)
        XCTAssertTrue(ExtrasShots.has(record))
        let shots = ClipSearch.shots(record)
        XCTAssertEqual(shots.map(\.start), [0, 18])
        XCTAssertEqual(shots.map(\.end), [18, 40])
        XCTAssertEqual(shots.map(\.description), ["This is the A380's landing gear", "engine"], "its words, else what's seen")
        XCTAssertEqual(shots[0].subjects, ["aircraft", "hangar"])
        XCTAssertEqual(shots.map(\.quality), [4, 4], "the recording's own quality")
        XCTAssertEqual(shots[0].size, "medium")
        XCTAssertTrue(ClipSearch.text(record).contains("landing gear"))
        XCTAssertTrue(ClipSearch.text(record).contains("maintenance hangar"), "and the record's own words")
        XCTAssertFalse(ClipSearch.recordText(record).contains("landing gear"))

        let facets = SearchFacet.all(brief: .aviation)
        var query = SearchQuery()
        query.text = "engine"
        XCTAssertEqual(ClipSearch.search([record], query, facets: facets, shots: true).first?.shot?.start, 18, "search starts at the clip that shows it")
        query.text = "landing gear"
        let hits = ClipSearch.search([record], query, facets: facets, shots: true)
        XCTAssertEqual(hits.first?.shot?.start, 0)
        XCTAssertEqual(hits.count, 2, "every clip is a shot of the one file")
        // A link from CutGood to a moment opens the clip it falls in.
        XCTAssertEqual(ClipLink(library: .overlay, id: record.id, seconds: 25).shot(in: record)?.start, 18)

        // The library somewhere else: its own root is asked.
        let moved = root.appendingPathComponent("Elsewhere")
        XCTAssertFalse(ExtrasShots.has(record, root: moved))
        XCTAssertEqual(ClipSearch.shots(record, root: moved).map(\.description), ["the whole thing"])
        XCTAssertTrue(ExtrasShots.has(record, root: library.root))

        // Not one of Simon's own files in Yours/: never looked for.
        var found = record
        found.library = .init(relativePath: "Projects/qantas/clip.mp4", copiedAt: .distantPast)
        XCTAssertNil(ExtrasShots.url(found))
        found.library = nil
        XCTAssertNil(ExtrasShots.url(found))
    }

    /// A long found recording CutGood Next keeps in `Found/Recordings/` (docs/NEXT_LONG_VIDEOS.md): its pieces are its
    /// shots too, described by its words, else the shots AI's description, else what's seen.
    func testALongFoundRecordingsPiecesAreItsShots() throws {
        let library = try overlay()
        let path = "Found/Recordings/Freddie Laker documentary.mp4"
        var record = recording(in: library)
        record.source = .init(root: library.root.path, relativePath: path, byteSize: 1_000, modified: .distantPast)
        record.library = .init(relativePath: path, copiedAt: .distantPast)
        record.shelf = nil
        try FileManager.default.createDirectory(at: library.root.appendingPathComponent("Found/Recordings"), withIntermediateDirectories: true)
        try ExtrasClips(sourceFingerprint: "f", durationSeconds: 3600, cuts: [], scenes: [
            .init(id: "x1", start: 0, end: 12, words: "Skytrain was the first", labels: ["aircraft"]),
            .init(id: "x2", start: 12, end: 20, labels: ["crowd"], description: "A press conference in 1977"),
        ], refinedWithTranscript: true).write(beside: library.root.appendingPathComponent(path))
        XCTAssertTrue(ExtrasShots.has(record))
        XCTAssertEqual(ClipSearch.shots(record).map(\.description), ["Skytrain was the first", "A press conference in 1977"])
        XCTAssertTrue(ClipSearch.text(record).contains("press conference"))
    }

    func testTheClipsFileIsReadAgainOnlyWhenItChangesAndACatalogSeesItAtOnce() throws {
        let library = try overlay()
        let record = recording(in: library)
        let catalog = SearchCatalog(records: [record], brief: .aviation)
        var query = SearchQuery()
        query.text = "landing gear"
        XCTAssertTrue(catalog.run([record], query, kind: .search, shots: true, order: .best, classifiedOnly: false).hits.isEmpty)
        // CutGood marks the clips while FindGood is open.
        try writeClips(Self.scenes, in: library)
        let reads = ExtrasShots.cache.reads
        XCTAssertEqual(catalog.run([record], query, kind: .search, shots: true, order: .best, classifiedOnly: false).hits.first?.shot?.start, 0,
                       "the catalog asks for the clips as it searches")
        for _ in 0..<5 { _ = ClipSearch.shots(record) }
        XCTAssertEqual(ExtrasShots.cache.reads, reads + 1, "read once while unchanged")
        // Worded again (CutGood's refresh): read again.
        try writeClips([.init(id: "x1", start: 0, end: 30, words: "And here's the wheel well", labels: [])], in: library)
        XCTAssertEqual(ClipSearch.shots(record).map(\.description), ["And here's the wheel well"])
        XCTAssertEqual(ExtrasShots.cache.reads, reads + 2)
        // Gone (the recording removed in CutGood): the classifier's shot again.
        try FileManager.default.removeItem(at: ExtrasClips.url(beside: library.root.appendingPathComponent("Yours/Extras/Hangar tour.mp4")))
        XCTAssertEqual(ClipSearch.shots(record).map(\.description), ["the whole thing"])
    }

    func testARecordingFindGoodHasntDescribedYetIsStillCutUp() throws {
        let library = try overlay()
        let record = recording(in: library, classified: false)
        let facets = SearchFacet.all(brief: .aviation)
        var query = SearchQuery()
        query.text = "engine"
        XCTAssertTrue(ClipSearch.search([record], query, facets: facets, shots: true, classifiedOnly: false).isEmpty)
        try writeClips(Self.scenes, in: library)
        let hits = ClipSearch.search([record], query, facets: facets, shots: true, classifiedOnly: false)
        XCTAssertEqual(hits.map(\.shot?.start), [18, 0], "clip by clip, the one that shows it first")
        XCTAssertEqual(hits.first?.shot?.quality, 3)
    }

    func testTheShotFinderLeavesAnExtrasRecordingAlone() async throws {
        let library = try overlay()
        try library.save(recording(in: library))
        let scanned = Scanned()
        try await ShotIndexer(library: library).run(ai: nil) { event in if case .scanned(let clips) = event { scanned.add(clips) } }
        try writeClips(Self.scenes, in: library)
        try await ShotIndexer(library: library).run(ai: nil) { event in if case .scanned(let clips) = event { scanned.add(clips) } }
        XCTAssertEqual(scanned.all, [1, 0], "covered until CutGood marked its clips; then those are its shots")
    }
}

private final class Scanned: @unchecked Sendable {
    private let lock = NSLock()
    private var counts: [Int] = []
    func add(_ count: Int) { lock.withLock { counts.append(count) } }
    var all: [Int] { lock.withLock { counts } }
}
