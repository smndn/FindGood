import XCTest
@testable import FindGoodKit
import CutGoodCore

final class GoodJunkWorkerTests: XCTestCase {
    func found(_ id: String, _ description: String, fetched: Date = .distantPast, origin: Bool = true, airline: String = "Air India") -> ClipRecord {
        var record = ClipRecord(id: id, source: .init(root: "/r", relativePath: "Found/p/\(id).mp4", byteSize: 1_000_000, modified: .distantPast))
        record.classification = .init(tier: .definitely, kind: .bRoll, confidence: 1, description: description, tags: [], facets: ["airlines": [airline]],
                                      quality: 4, shot: .init(type: "wide", motion: "static", creatorInFrame: false), reason: "", model: "m", effort: nil,
                                      briefId: "b", at: Date())
        record.library = .init(relativePath: "Found/p/\(id).mp4", copiedAt: Date())
        if origin { record.origin = .init(url: "https://example.org/\(id)", fetched: fetched) }
        return record
    }

    func testFoundForIsKeptOncePerBeatAndReadsFromOlderRecords() throws {
        var record = found("a", "x")
        let entry = ClipRecord.FoundFor(productionId: "prod_1", segmentId: "seg_1", beatId: "B001", at: Date(timeIntervalSince1970: 0))
        record.markFound(entry)
        record.markFound(entry)
        record.markFound(.init(productionId: "prod_1", segmentId: "seg_1", beatId: "B002"))
        XCTAssertEqual(record.foundFor?.map(\.beatId), ["B001", "B002"])
        let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601
        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
        let back = try decoder.decode(ClipRecord.self, from: encoder.encode(record))
        XCTAssertEqual(back.foundFor?.map(\.beatId), ["B001", "B002"])
        XCTAssertEqual(back.foundFor?.first?.at, entry.at)
        // A record from before foundFor reads with none.
        record.foundFor = nil
        XCTAssertNil(try decoder.decode(ClipRecord.self, from: encoder.encode(record)).foundFor)
    }

    func testPruningNeverOffersWhatYouKeptOrUsedOrFoundRecently() {
        let now = Date(timeIntervalSince1970: 1_790_000_000)
        let old = now.addingTimeInterval(-400 * 86_400)
        var rejected = found("rejected", "x", fetched: old); rejected.review = .init(decision: .reject)
        var kept = found("kept", "x", fetched: old); kept.review = .init(decision: .keep)
        var starred = found("starred", "x", fetched: old); starred.rating = 5
        var used = found("used", "x", fetched: old); used.usage = [.init(project: "air-india", at: old)]
        let stale = found("stale", "x", fetched: old)
        var foundLongAgo = found("found-long-ago", "x", fetched: old)
        foundLongAgo.markFound(.init(productionId: "prod_ancient", segmentId: "s", beatId: "B1", at: old))
        var foundRecently = found("found-recently", "x", fetched: old)
        foundRecently.markFound(.init(productionId: "prod_new", segmentId: "s", beatId: "B1", at: now.addingTimeInterval(-86_400)))
        let fresh = found("fresh", "x", fetched: now.addingTimeInterval(-86_400))
        let own = found("own", "x", fetched: old, origin: false)
        let offered = Pruning.candidates([rejected, kept, starred, used, stale, foundLongAgo, foundRecently, fresh, own],
                                         policy: .init(months: 6, productions: 1), now: now)
        XCTAssertEqual(offered.map(\.record.id), ["rejected", "stale", "found-long-ago"])
        XCTAssertEqual(offered.map(\.reason), ["rejected", "never used or offered", "not used or found for a recent production"])
        // Within the last N productions keeps a clip even when it's old.
        let byProduction = Pruning.candidates([foundLongAgo], policy: .init(months: 1, productions: 5), now: now)
        XCTAssertTrue(byProduction.isEmpty)
    }

    func testTheOverlayLibraryIsOfferedBeforeTheWeb() async {
        var project = FindProject(name: "Test")
        project.sheet = BeatSheet(beats: [
            Beat(id: "B001", line: 1, words: "a", see: "An Air India Boeing 777 taking off", match: ["Air India", "Boeing 777"]),
            Beat(id: "B002", line: 2, words: "b", see: "The Delhi lounge"),
        ], script: "")
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("findgood-first-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let book = ProjectBook(project, store: FindProjects(library: Library(root: root)), events: { _ in })
        let records = [found("takeoff", "Air India Boeing 777 taking off at Delhi"), found("lounge", "Air India lounge at Delhi airport"),
                       found("unrelated", "Qantas A380 landing at Sydney", airline: "Qantas")]
        let ids = await FindRun.fromLibrary(book, only: nil, records: records, brief: .aviation)
        XCTAssertEqual(Set(ids), ["https://example.org/takeoff", "https://example.org/lounge"].map(Candidate.key).reduce(into: Set<String>()) { $0.insert($1) })
        let candidates = await book.project.candidates
        XCTAssertTrue(candidates.allSatisfy { $0.status == .fetched && $0.recordId != nil && $0.why == "Already in the Overlay library" })
        // Offered again, nothing new to check.
        let again = await FindRun.fromLibrary(book, only: nil, records: records, brief: .aviation)
        XCTAssertEqual(again, [])
    }

    func testTheFoundLibraryIsSearchedOnlyForBeatsShortOfItsQuotaAndHuntAgainSkipsWhatWasOffered() async {
        var project = FindProject(name: "Test")
        project.sheet = BeatSheet(beats: [
            Beat(id: "B001", line: 1, words: "a", see: "An Air India Boeing 777 taking off", match: ["Air India", "Boeing 777"]),
            Beat(id: "B002", line: 2, words: "b", see: "An Air India Boeing 777 taking off at Delhi", match: ["Air India", "Boeing 777"]),
        ], script: "")
        // B001 has one of your own (an exact: not enough on its own) and still wants one found; on B002 (Hunt Again) the
        // best found clip was offered before.
        project.quota = HuntQuota(own: 2, found: 1, total: 5, ownHad: ["B001": 1], ownExact: ["B001": 1], offered: ["B002/takeoff"])
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("findgood-quota-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let book = ProjectBook(project, store: FindProjects(library: Library(root: root)), events: { _ in })
        let records = [found("takeoff", "Air India Boeing 777 taking off at Delhi"), found("climb", "Air India Boeing 777 climbing out after takeoff")]
        _ = await FindRun.fromLibrary(book, only: nil, records: records, brief: .aviation)
        let candidates = await book.project.candidates
        XCTAssertEqual(Set(candidates.flatMap(\.beats)), ["B001", "B002"], "B001 still wants one found")
        XCTAssertFalse(candidates.first { $0.recordId == "takeoff" }?.beats.contains("B002") ?? false, "never what was offered for the beat before")
        XCTAssertTrue(candidates.first { $0.recordId == "climb" }?.beats.contains("B002") ?? false, "the next best instead")
        XCTAssertTrue(candidates.allSatisfy { $0.fromLibrary == true })
    }

    func testProjectFolderForASegment() {
        XCTAssertEqual(GoodJunkWorker.projectId(productionId: "prod_w4qyhb3ae16pk80zd7zn", segmentId: "seg_8dff6gg4gvrt25nww6ej"),
                       "prod-w4qyhb3ae16pk80zd7zn-seg-8dff6gg4gvrt25nww6ej")
    }

    /// Each new batch of beats goes to Good Junk as "Searching for B088–B092…" (CutGood's streaming run reads
    /// a later beat there as the earlier ones being done), at most one post every interval, newest first.
    func testANewBatchPostsItsSearchingNoteAtMostOnceAnInterval() async throws {
        let sent = Sent()
        let notes = BatchNotes(interval: 0.3) { await sent.add($0) }
        await notes.searching(["B088", "B089", "B090", "B091", "B092"])
        var got = await sent.notes
        XCTAssertEqual(got, ["Searching for B088–B092…"])
        // Two more batches inside the interval: only the newest is posted, once the interval is up.
        await notes.searching(["B093", "B094"])
        await notes.post("Searching for B095–B097…")
        got = await sent.notes
        XCTAssertEqual(got.count, 1, "nothing more inside the interval")
        try await Task.sleep(nanoseconds: 600_000_000)
        got = await sent.notes
        XCTAssertEqual(got, ["Searching for B088–B092…", "Searching for B095–B097…"])
        // Once closed (the hunt ends), nothing waiting is posted over its last progress.
        let ending = Sent()
        let closing = BatchNotes(interval: 0.3) { await ending.add($0) }
        await closing.post("Searching for B001–B004…")
        await closing.post("Searching for B005–B008…")
        await closing.close()
        try await Task.sleep(nanoseconds: 600_000_000)
        let endingNotes = await ending.notes
        XCTAssertEqual(endingNotes, ["Searching for B001–B004…"])

        XCTAssertEqual(BatchNotes.note(["B004"]), "Searching for B004…")
        XCTAssertNil(BatchNotes.note([]))
        // The hunt's own notes that start a batch: a web round's search, the found library's check.
        XCTAssertEqual(BatchNotes.batch(in: "Searching for B010–B014…", beats: ["B001", "B020"]), "Searching for B010–B014…")
        XCTAssertEqual(BatchNotes.batch(in: "Checking 3 clips already in the Overlay library…", beats: ["B001", "B002", "B020"]), "Searching for B001–B020…")
        XCTAssertNil(BatchNotes.batch(in: "Fetching A380 takeoff…", beats: ["B001"]))
        // The wording Gather's stage line reads.
        XCTAssertEqual(GatherProgress.stage(["Searching for B088–B092…"]).beats, "B088–B092")
    }

    // MARK: Vertical video for a landscape video (Simon, 2026-10-08)

    func testAVerticalClipInTheFoundLibraryIsNeverCheckedForALandscapeVideo() async {
        var upright = found("upright", "Air India Boeing 777 taking off at Delhi, filmed on a phone")
        upright.media = .init(durationSeconds: 20, width: 1080, height: 1920)
        var wide = found("wide", "Air India Boeing 777 taking off at Delhi")
        wide.media = .init(durationSeconds: 20, width: 1920, height: 1080)
        let unknown = found("unknown", "Air India Boeing 777 taking off from Delhi runway")
        var headshot = found("headshot", "Air India Boeing 777 taking off at Delhi, a still")
        headshot.media = .init(durationSeconds: 0, width: 800, height: 1200); headshot.media?.codec = "still"
        XCTAssertFalse(upright.fits(.landscape))
        XCTAssertTrue(upright.fits(nil), "a project worked in FindGood itself takes any shape")
        XCTAssertTrue(wide.fits(.landscape) && unknown.fits(.landscape) && headshot.fits(.landscape))
        XCTAssertTrue(upright.fits(.portrait), "a reel turns nothing away")

        func adopted(_ picture: PictureShape?) async -> Set<String> {
            var project = FindProject(name: "Test")
            project.sheet = BeatSheet(beats: [Beat(id: "B001", line: 1, words: "a", see: "An Air India Boeing 777 taking off", match: ["Air India", "Boeing 777"])], script: "")
            project.quota = HuntQuota(own: 2, found: 4, total: 6, ownHad: [:], ownExact: [:], offered: [])
            project.picture = picture
            let root = FileManager.default.temporaryDirectory.appendingPathComponent("findgood-vertical-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: root) }
            let book = ProjectBook(project, store: FindProjects(library: Library(root: root)), events: { _ in })
            _ = await FindRun.fromLibrary(book, only: nil, records: [upright, wide, unknown, headshot], brief: .aviation)
            return Set(await book.project.candidates.compactMap(\.recordId))
        }
        let landscape = await adopted(.landscape)
        XCTAssertFalse(landscape.contains("upright"), "never looked at: no check spent on it")
        XCTAssertTrue(landscape.contains("wide"))
        let anyShape = await adopted(nil)
        XCTAssertTrue(anyShape.contains("upright"))
    }

    func testAShortIsKnownVerticalBeforeItIsFetched() {
        let lines = [#"{"id":"Er8dOor4wCM","title":"Ryanair landing","url":"https://www.youtube.com/shorts/Er8dOor4wCM","channel":"Planes"}"#,
                     #"{"id":"Fr8dOor4wCM","title":"Ryanair landing","url":"https://www.youtube.com/watch?v=Fr8dOor4wCM","channel":"Planes"}"#,
                     #"{"id":"Gr8dOor4wCM","title":"Ryanair landing","channel":"Planes","width":1080,"height":1920}"#].joined(separator: "\n")
        let listings = Hunter.listings(lines, query: "ryanair landing")
        XCTAssertEqual(listings.map(\.shape), [.portrait, nil, .portrait])
        // The finder never sees the vertical ones for a landscape video; unknown is allowed.
        XCTAssertEqual(listings.filter { PictureShape.landscape.allows($0.shape, isStill: false) }.map(\.id), ["Fr8dOor4wCM"])
        XCTAssertEqual(Hunter.shape(url: "https://youtube.com/shorts/Er8dOor4wCM"), .portrait)
        // yt-dlp's look says the size before anything is downloaded.
        let info = Fetcher.info(["webpage_url": "https://www.youtube.com/watch?v=Fr8dOor4wCM", "title": "Ryanair landing", "width": 720, "height": 1280,
                                 "duration": 30], url: "https://youtu.be/Fr8dOor4wCM")
        XCTAssertEqual(info.shape, .portrait)
        XCTAssertFalse(Fetcher.Judge(sources: .builtIn, picture: .landscape).picture!.allows(info.shape, isStill: false))
        XCTAssertEqual(Fetcher.Failure.vertical(Fetcher.verticalNote(720, 1280)).localizedDescription,
                       "Vertical video (720×1280): this video is landscape, so it isn’t used.")
        XCTAssertNil(Fetcher.info(["webpage_url": "https://www.youtube.com/watch?v=Fr8dOor4wCM"], url: "x").shape, "unknown until the site says")
    }
}

private actor Sent {
    private(set) var notes: [String] = []
    func add(_ note: String) { notes.append(note) }
}
