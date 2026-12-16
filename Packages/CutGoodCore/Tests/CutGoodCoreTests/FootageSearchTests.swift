import XCTest
@testable import CutGoodCore

/// Quick Find's matching (`FootageWords`, `FootageSearch`): stems, stand-in words, scoring, and the
/// index kept per library.
final class FootageSearchTests: XCTestCase {
    func clip(_ id: String, kind: String = "broll", text: String, shots: [LibraryClip.Shot] = [], rejected: Bool = false, still: Bool = false) -> LibraryClip {
        LibraryClip(id: id, libraryName: kind == "broll" ? "B-roll" : "Overlay", libraryKind: kind, relativePath: "\(id).mov",
                    durationSeconds: still ? 0 : 30, isStill: still, title: id, rejected: rejected, text: text, shots: shots)
    }
    func shot(_ start: Double, _ end: Double, _ text: String) -> LibraryClip.Shot { .init(start: start, end: end, description: text, text: text) }
    func ids(_ text: String, _ clips: [LibraryClip], partial: Bool? = false) -> [String] {
        FootageSearch.search(text, in: [FootageSearch.Index(clips)], partial: partial).map(\.clip.id)
    }

    func testPluralsAndEndingsFoldTogether() {
        let stem = FootageWords.stem
        XCTAssertEqual(stem("planes"), stem("plane"))
        XCTAssertEqual(stem("Jets"), "jet")
        XCTAssertEqual(stem("skies"), "sky")
        XCTAssertEqual(stem("cities"), stem("city"))
        XCTAssertEqual(stem("landing"), stem("landed"))
        XCTAssertEqual(stem("running"), "run")
        XCTAssertEqual(stem("taking"), stem("takes"))
        XCTAssertEqual(stem("boxes"), "box")
        XCTAssertEqual(stem("people"), stem("person"))
        XCTAssertEqual(stem("children"), "child")
        // Words whose endings aren't plurals, and short ones, are left alone.
        XCTAssertEqual(stem("glass"), "glass")
        XCTAssertEqual(stem("bus"), "bus")
        XCTAssertEqual(stem("news"), "news")
        XCTAssertEqual(stem("boeing"), "boeing")
        XCTAssertEqual(stem("a380"), "a380")
        XCTAssertEqual(stem("747s"), "747s")
        XCTAssertEqual(stem("speed"), "speed")
        XCTAssertEqual(FootageWords.stems("A take-off at dusk"), ["a", "tak", "off", "takeoff", "at", "dusk"])
    }

    func testStandInsFindEachOtherButKindsOnlyTheirGeneralWord() {
        let clips = [
            clip("jet", text: "a jet climbs out over the harbour"),
            clip("a380", text: "qantas airbus a380 on the runway"),
            clip("boeing", text: "a boeing 737 at the gate"),
            clip("skyline", text: "the sydney skyline at dusk"),
            clip("train", text: "a train in the countryside"),
        ]
        XCTAssertEqual(Set(ids("aircraft", clips)), ["jet", "a380", "boeing"], "a plane word finds the others and every kind of plane")
        XCTAssertEqual(ids("planes", clips + [clip("said", text: "two planes taxi past")]).first, "said", "the word itself (folded) before a stand-in")
        XCTAssertEqual(ids("airbus", clips), ["a380"], "a kind never finds another kind")
        XCTAssertEqual(ids("city", clips), ["skyline"])
        XCTAssertEqual(ids("sunset", clips), ["skyline"], "dusk stands in for sunset")
        XCTAssertEqual(ids("submarine", clips), [])
        XCTAssertEqual(ids("the a", clips), [], "little words alone search for nothing")
    }

    func testEveryWordFirstThenShotsThenBRoll() throws {
        let clips = [
            clip("qantas-only", text: "a qantas tail at the gate"),
            clip("plane-only", text: "a plane on approach"),
            clip("both-overlay", kind: "overlay", text: "qantas 747 departs sydney"),
            clip("both-broll", text: "qantas 747 departs sydney"),
            clip("shot", text: "airport day", shots: [shot(2, 5, "a terminal"), shot(11, 16, "qantas jet taking off")]),
            clip("rejected", text: "qantas plane", rejected: true),
        ]
        let hits = FootageSearch.search("Qantas planes", in: [FootageSearch.Index(clips)], partial: false)
        XCTAssertEqual(hits.map(\.clip.id), ["shot", "both-broll", "both-overlay", "plane-only", "qantas-only"])
        XCTAssertEqual(hits[0].shot?.start, 11, "starts at the shot that says it")
        XCTAssertNil(hits[1].shot)
        XCTAssertGreaterThan(hits[1].score, hits[3].score, "both words beat one")
        XCTAssertEqual(hits[1].score, hits[2].score, "same words, same score: B-roll first")
        XCTAssertEqual(FootageSearch.search("qantas", in: [FootageSearch.Index(clips)], limit: 2).count, 2)
    }

    func testTheWordBeingTypedMatchesTheStartOfOne() {
        let clips = [clip("tokyo", text: "tokyo tower at night"), clip("cargo", text: "cargo loaded into a hold")]
        XCTAssertEqual(ids("tok", clips, partial: true), ["tokyo"])
        XCTAssertEqual(ids("tok", clips, partial: nil), ["tokyo"], "no space after it: still being typed")
        XCTAssertEqual(ids("tok ", clips, partial: nil), [], "a space after it: a whole word")
        XCTAssertEqual(ids("night car", clips, partial: true), ["tokyo", "cargo"], "only the last word is partial")
    }

    func testTheIndexIsKeptUntilTheCatalogChanges() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("footage-search-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let catalog = root.appendingPathComponent(".findgood/catalog", isDirectory: true)
        try FileManager.default.createDirectory(at: catalog, withIntermediateDirectories: true)
        func sidecar(_ id: String, _ description: String) throws {
            let object: [String: Any] = ["id": id, "library": ["relativePath": "\(id).mov"], "media": ["durationSeconds": 10],
                                         "classification": ["description": description]]
            try JSONSerialization.data(withJSONObject: object).write(to: root.appendingPathComponent("\(id).mov.findgood.json"))
        }
        try sidecar("a", "a jet over the harbour")
        let library = try XCTUnwrap(FindGoodLibrary.at(root))
        FindGoodLibrary.forgetCachedClips()
        XCTAssertEqual(FootageSearch.search("plane", in: [library.footageIndex()]).map(\.clip.id), ["a"])
        try sidecar("b", "a plane on the runway")
        XCTAssertEqual(library.footageIndex().count, 1, "kept while the catalog is unchanged")
        try Data().write(to: catalog.appendingPathComponent("b.json"))
        XCTAssertEqual(Set(FootageSearch.search("plane", in: [library.footageIndex()]).map(\.clip.id)), ["a", "b"], "made again once it changes")
    }

    // MARK: One walk per library, kept, saved, read again only where it changed

    /// A library of `count` small sidecars in a few folders, with FindGood's workspace and catalog.
    static func bigLibrary(_ count: Int) throws -> (root: URL, library: FindGoodLibrary) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("footage-big-\(UUID().uuidString)", isDirectory: true)
        let catalog = root.appendingPathComponent(".findgood/catalog", isDirectory: true)
        try FileManager.default.createDirectory(at: catalog, withIntermediateDirectories: true)
        try Data(#"{"kind":"overlay","name":"Overlay"}"#.utf8).write(to: root.appendingPathComponent(".findgood/library.json"))
        for folder in 0..<10 { try FileManager.default.createDirectory(at: root.appendingPathComponent("Found/\(folder)"), withIntermediateDirectories: true) }
        for n in 0..<count { try sidecar(n, in: root) }
        return (root, try XCTUnwrap(FindGoodLibrary.at(root)))
    }

    static func sidecar(_ n: Int, in root: URL, words: String? = nil) throws {
        let path = "Found/\(n % 10)/clip \(n).mov"
        let object: [String: Any] = ["id": "clip_\(n)", "library": ["relativePath": path], "media": ["durationSeconds": 12],
                                     "classification": ["description": words ?? (n % 7 == 0 ? "a Qantas jet over Sydney harbour" : "a street at night, number \(n)"),
                                                        "tags": ["city", "night"],
                                                        "shots": [["start": 0, "end": 4, "description": "wide", "subjects": ["street"]]]]]
        try JSONSerialization.data(withJSONObject: object).write(to: root.appendingPathComponent(path + ".findgood.json"))
    }

    func store() -> (LibraryIndexes, URL) {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("quick-find-\(UUID().uuidString)", isDirectory: true)
        return (LibraryIndexes(folder: folder), folder)
    }

    func testSearchesAtOnceShareOneWalk() async throws {
        let (root, library) = try Self.bigLibrary(2_000)
        let (indexes, folder) = store()
        defer { try? FileManager.default.removeItem(at: root); try? FileManager.default.removeItem(at: folder) }
        XCTAssertNil(indexes.atHand(library), "never read")
        // Quick Find asks over and over as Simon types; each gets the one walk.
        let walks = (0..<6).compactMap { _ in indexes.refreshIfDue(library) }
        XCTAssertEqual(walks.count, 6)
        XCTAssertTrue(walks.allSatisfy { $0 == walks[0] }, "one walk, shared")
        XCTAssertTrue(indexes.reading(library).walking)
        // Hunts and the gap search ask at the same time, from other threads, and wait for it.
        DispatchQueue.concurrentPerform(iterations: 8) { _ in XCTAssertEqual(indexes.fresh(library).clips.count, 2_000) }
        await walks[0].value
        XCTAssertEqual(indexes.counts(library).walks, 1)
        XCTAssertEqual(indexes.counts(library).reads, 2_000)
        XCTAssertEqual(indexes.atHand(library)?.count, 2_000)
    }

    func testFindGoodWritingItsOwnFilesReadsNothingAgain() throws {
        let (root, library) = try Self.bigLibrary(2_000)
        let (indexes, folder) = store()
        defer { try? FileManager.default.removeItem(at: root); try? FileManager.default.removeItem(at: folder) }
        let catalog = root.appendingPathComponent(".findgood/catalog")
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -100)], ofItemAtPath: catalog.path)
        XCTAssertEqual(indexes.fresh(library).clips.count, 2_000)
        // FindGood rebuilds its index (with its journal) and writes sheets while it hunts.
        let workspace = root.appendingPathComponent(".findgood")
        try Data("db".utf8).write(to: workspace.appendingPathComponent("index.sqlite"), options: .atomic)
        try Data("j".utf8).write(to: workspace.appendingPathComponent("index.sqlite-journal"))
        try FileManager.default.createDirectory(at: workspace.appendingPathComponent("sheets"), withIntermediateDirectories: true)
        XCTAssertEqual(indexes.fresh(library).clips.count, 2_000)
        XCTAssertNil(indexes.refreshIfDue(library, now: Date(timeIntervalSinceNow: 60)), "nothing filed: no walk")
        XCTAssertEqual(indexes.counts(library).walks, 1)
        XCTAssertEqual(indexes.counts(library).reads, 2_000, "no sidecar read again")
    }

    func testOneNewClipReadsOnlyThatOne() throws {
        let (root, library) = try Self.bigLibrary(2_000)
        let (indexes, folder) = store()
        defer { try? FileManager.default.removeItem(at: root); try? FileManager.default.removeItem(at: folder) }
        let catalog = root.appendingPathComponent(".findgood/catalog")
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -100)], ofItemAtPath: catalog.path)
        XCTAssertEqual(indexes.fresh(library).clips.count, 2_000)
        // FindGood files one clip: its sidecar and a catalog record.
        try Self.sidecar(2_000, in: root, words: "a Qantas A380 landing")
        try Data("{}".utf8).write(to: catalog.appendingPathComponent("clip_2000.json"))
        let fresh = indexes.fresh(library)
        XCTAssertEqual(fresh.clips.count, 2_001)
        XCTAssertEqual(indexes.counts(library).walks, 2)
        XCTAssertEqual(indexes.counts(library).reads, 2_001, "only the new one read")
        XCTAssertEqual(FootageSearch.search("qantas a380", in: [fresh.index]).first?.clip.id, "clip_2000")
        // One taken away is dropped, and one changed is read again.
        try FileManager.default.removeItem(at: root.appendingPathComponent("Found/0/clip 0.mov.findgood.json"))
        try Self.sidecar(1, in: root, words: "a red helicopter, changed")
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -50)], ofItemAtPath: catalog.path)
        let after = indexes.fresh(library)
        XCTAssertEqual(after.clips.count, 2_000)
        XCTAssertFalse(after.clips.contains { $0.id == "clip_0" })
        XCTAssertEqual(after.clips.first { $0.id == "clip_1" }?.text.contains("helicopter"), true)
        XCTAssertEqual(indexes.counts(library).reads, 2_002)
    }

    func testADriveThatCantBeWrittenKeepsItsIndexOnThisMac() throws {
        let (root, library) = try Self.bigLibrary(50)
        let (indexes, folder) = store()
        let workspace = root.appendingPathComponent(".findgood")
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: workspace.path)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: workspace.path)
            try? FileManager.default.removeItem(at: root); try? FileManager.default.removeItem(at: folder)
        }
        XCTAssertEqual(indexes.fresh(library).clips.count, 50)
        XCTAssertFalse(FileManager.default.fileExists(atPath: workspace.appendingPathComponent("cutgood").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: indexes.cached(library).path))
        XCTAssertEqual(LibraryIndexes(folder: folder).atHand(library)?.count, 50, "and answers from it after a relaunch")

        // Once the drive can be written, the next launch moves this Mac's copy onto it, with nothing read again.
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: workspace.path)
        let relaunched = LibraryIndexes(folder: folder)
        XCTAssertEqual(relaunched.atHand(library)?.count, 50)
        XCTAssertTrue(FileManager.default.fileExists(atPath: workspace.appendingPathComponent("cutgood/quick-find.json").path), "moved onto the drive")
        XCTAssertFalse(FileManager.default.fileExists(atPath: indexes.cached(library).path), "and gone from this Mac")
        XCTAssertEqual(relaunched.fresh(library).clips.count, 50)
        XCTAssertEqual(relaunched.counts(library).reads, 0)
    }

    func testConcurrentReadersAllReceiveTheSavedIndex() throws {
        let (root, library) = try Self.bigLibrary(200)
        let (indexes, folder) = store()
        defer { try? FileManager.default.removeItem(at: root); try? FileManager.default.removeItem(at: folder) }
        XCTAssertEqual(indexes.fresh(library).index.count, 200)
        let relaunched = LibraryIndexes(folder: folder)
        DispatchQueue.concurrentPerform(iterations: 12) { _ in
            XCTAssertEqual(relaunched.atHand(library)?.count, 200, "a pending saved read must not look like a missing index")
        }
        XCTAssertEqual(relaunched.counts(library).walks, 0)
    }

    func testTheFirstReadSaysHowManyClipsSoFar() async throws {
        let (root, library) = try Self.bigLibrary(2_000)
        let (indexes, folder) = store()
        defer { try? FileManager.default.removeItem(at: root); try? FileManager.default.removeItem(at: folder) }
        let walk = try XCTUnwrap(indexes.refreshIfDue(library))
        var seen: [Int] = []
        while indexes.reading(library).walking { seen.append(indexes.reading(library).clips) }
        await walk.value
        XCTAssertTrue(seen.contains { $0 > 0 && $0 < 2_000 }, "counts as it goes: \(Set(seen).sorted())")
        let done = indexes.reading(library)
        XCTAssertEqual(done, LibraryIndexes.Reading(ready: true, walking: false, clips: 2_000, problem: nil))
        // A library whose drive went away says so, and keeps what it had.
        try FileManager.default.removeItem(at: root)
        XCTAssertEqual(indexes.fresh(library).clips.count, 2_000)
        XCTAssertEqual(indexes.reading(library).problem, "“Overlay” isn’t there any more. Is its drive attached?")
    }

    /// How long Quick Find takes on 2,000 clips: the first search (a walk reading every sidecar), the
    /// second (after FindGood wrote its own files), and the first after a relaunch (the saved index).
    func testTimings() throws {
        let (root, library) = try Self.bigLibrary(2_000)
        let (indexes, folder) = store()
        defer { try? FileManager.default.removeItem(at: root); try? FileManager.default.removeItem(at: folder) }
        func time(_ work: () -> Void) -> Double { let start = Date(); work(); return Date().timeIntervalSince(start) * 1000 }
        let old = time { _ = FootageSearch.Index(library.readClips()) }
        let first = time { XCTAssertFalse(FootageSearch.search("qantas", in: [indexes.fresh(library).index]).isEmpty) }
        try Data("db".utf8).write(to: root.appendingPathComponent(".findgood/index.sqlite"), options: .atomic)
        let second = time { XCTAssertFalse(FootageSearch.search("qantas", in: [indexes.fresh(library).index]).isEmpty) }
        let relaunched = LibraryIndexes(folder: folder)
        let saved = time { XCTAssertFalse(FootageSearch.search("qantas", in: [relaunched.atHand(library)!]).isEmpty) }
        let walkAfter = time { _ = relaunched.fresh(library) }
        print(String(format: "Quick Find timings on 2,000 clips: every sidecar read (as before) %.0f ms; first search %.0f ms; second search %.1f ms; after a relaunch from the saved index %.0f ms, its walk behind the results %.0f ms",
                     old, first, second, saved, walkAfter))
        XCTAssertLessThan(second, first)
    }
}
