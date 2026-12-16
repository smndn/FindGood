import XCTest
import CutGoodCore
@testable import FindGoodKit

/// Gather's From the web page in plain words, and a segment's project when CutGood sends its beats again.
final class GatherProgressTests: XCTestCase {
    private func overview() throws -> GJHuntsOverview {
        try JSONDecoder().decode(GJHuntsOverview.self, from: Data(CutGoodQueueTests.overview.utf8))
    }

    private func sheet(_ count: Int, words: (Int) -> String = { "Line \($0)." }, version: Int? = nil) -> BeatSheet {
        var sheet = BeatSheet(beats: (1...count).map { Beat(id: String(format: "B%03d", $0), line: $0, words: words($0), see: "See \($0)") }, script: "")
        if let version { sheet.source = BeatSource(productionId: "p", segmentId: "s", segmentVersion: version) }
        return sheet
    }

    // MARK: Status

    func testTheSegmentThisMacSearchesIsSearchingAndTheRestQueueBehindIt() throws {
        let statuses = GatherProgress.statuses(try overview(), context: .init(thisMac: "Simon's Mac Studio", searching: "seg_amhycv"))
        XCTAssertEqual(statuses["seg_amhycv"]?.title, "Searching now")
        XCTAssertEqual(statuses["seg_8tb3m9"]?.title, "Queued · after Segment 2")
        XCTAssertEqual(statuses["seg_82r17c"]?.title, "Queued · after Segment 4")
        XCTAssertEqual(statuses["seg_82r17c"]?.detail, "In line: 3rd to be searched, after Segment 4.")
        XCTAssertEqual(statuses["seg_pg4z1d"]?.title, "Done")
        XCTAssertEqual(statuses["seg_frfmes"]?.title, "Paused in CutGood")
        XCTAssertEqual(statuses["seg_new"]?.title, "Not started")
    }

    func testAHuntGoodJunkHoldsForThisMacButNothingWorksOnReadsAsQueuedNotHunting() throws {
        // Nothing searched here (FindGood restarted): Good Junk's "hunting" for this Mac is only a lease.
        let idle = GatherProgress.statuses(try overview(), context: .init(thisMac: "Simon's Mac Studio"))
        XCTAssertEqual(idle["seg_amhycv"]?.kind, .queued)
        XCTAssertEqual(idle["seg_amhycv"]?.title, "Next")
        XCTAssertEqual(idle["seg_8tb3m9"]?.title, "Queued · after Segment 2")
        // Another Mac really is on it.
        let elsewhere = GatherProgress.statuses(try overview(), context: .init(thisMac: "Simon's MacBook Pro"))
        XCTAssertEqual(elsewhere["seg_amhycv"]?.title, "Searching on Simon's Mac Studio")
        XCTAssertEqual(elsewhere["seg_8tb3m9"]?.title, "Next")
    }

    func testSegmentsInLineSayWhyNothingTakesThem() throws {
        let statuses = GatherProgress.statuses(try overview(), context: .init(thisMac: "Simon's Mac Studio", blocked: "Take hunts from CutGood is off"))
        XCTAssertEqual(statuses["seg_amhycv"]?.title, "Waiting · take hunts from CutGood is off")
        XCTAssertEqual(statuses["seg_8tb3m9"]?.kind, .blocked)
        XCTAssertEqual(statuses["seg_pg4z1d"]?.title, "Done")
    }

    func testCountsAreInPlainWords() throws {
        let segment = try XCTUnwrap(try overview().productions.first?.segments.first)
        XCTAssertEqual(GatherProgress.counts(segment), ["44 of 86 beats have options", "2 found nothing", "40 still to search", "6 skipped"])
        XCTAssertEqual(GatherProgress.reviewLine(segment), "16 worth a look in CutGood: 14 with no exact match, 2 found nothing")
    }

    // MARK: The search running here

    func testTheStageAndTheBeatsComeFromTheNotesSinceTheHuntWasTaken() {
        XCTAssertEqual(GatherProgress.stage(["Took Scoot · Segment 1 from CutGood: 69 beats."]).stage, .ownBroll)
        XCTAssertEqual(GatherProgress.stage(["Took X", "47 beats have B-roll of your own."]).stage, .foundLibrary)
        XCTAssertEqual(GatherProgress.stage(["Took X", "Checking 18 clips already in the Overlay library…"]).stage, .foundLibrary)
        let web = GatherProgress.stage(["Searching for B001–B004…", "Took X", "Checking 18 clips already in the Overlay library…", "B083–B087: 9 proposed.", "Searching for B088–B092…"])
        XCTAssertEqual(web.stage, .web)
        XCTAssertEqual(web.beats, "B088–B092")
        let fetching = GatherProgress.stage(["Took X", "Searching for B007…", "Fetching Scoot 787 delivery…"])
        XCTAssertEqual(fetching.stage, .downloading)
        XCTAssertEqual(fetching.beats, "B007")
        XCTAssertEqual(GatherProgress.stage(["Took X", "Searching for B007…", "Checking Scoot 787 delivery…"]).stage, .checking)
        // An earlier hunt's search isn't this one's.
        XCTAssertNil(GatherProgress.stage(["Searching for B001–B004…", "Took X"]).beats)
        XCTAssertEqual(GatherProgress.beatIds("B003–B005", among: ["B001", "B002", "B003", "B004", "B005", "B006"]), ["B003", "B004", "B005"])
        XCTAssertEqual(GatherProgress.beatIds("B002", among: ["B001", "B002"]), ["B002"])
    }

    func testTimingEstimatesFromTheBeatsSoFar() {
        let start = Date(timeIntervalSince1970: 0)
        XCTAssertEqual(GatherProgress.timing(started: start, now: start.addingTimeInterval(40 * 60), done: 40, total: 50), "Running 40 min · about 10 min left")
        XCTAssertEqual(GatherProgress.timing(started: start, now: start.addingTimeInterval(65 * 60), done: 2, total: 50), "Running 1 h 5 min")
        XCTAssertEqual(GatherProgress.timing(started: start, now: start.addingTimeInterval(20), done: 0, total: 5), "Running under a minute")
    }

    func testSourcesCountEachBeatOnceByWhereItFirstFoundOptions() {
        var project = FindProject(name: "S")
        project.sheet = sheet(4)
        func clip(_ beat: String, library: Bool) -> Candidate {
            var c = Candidate(url: "https://example.com/\(beat)/\(library)", media: .video, beats: [beat])
            c.status = .checked; c.matches = [.init(beat: beat, fit: .exact)]; c.fromLibrary = library ? true : nil; c.sourceKind = "news"
            return c
        }
        project.candidates = [clip("B001", library: true), clip("B002", library: true), clip("B002", library: false), clip("B003", library: false)]
        let sources = GatherProgress.sources(withOptions: ["B001", "B002", "B003", "B004"], without: 1, project: project, own: ["B001": 2])
        XCTAssertEqual(sources, .init(own: 1, found: 1, web: 1, earlier: 1, none: 1))
        XCTAssertEqual(sources.words, "Where they came from: 1 from your B-roll, 1 from the found library, 1 from the web, 1 from earlier searches")
        XCTAssertEqual(GatherProgress.optionSources("B002", project: project, own: 0), "1 found library · 1 web")
    }

    func testBeatsAreGroupedSoTheSearchReadsAtAGlance() {
        let beats = [GJOverlayBeat(id: "B001", state: "has_options", options: 3), GJOverlayBeat(id: "B002", state: "hunting"),
                     GJOverlayBeat(id: "B003", state: "hunting"), GJOverlayBeat(id: "B004", state: "skipped"), GJOverlayBeat(id: "B005", state: "short"),
                     GJOverlayBeat(id: "B006", state: "queued"), GJOverlayBeat(id: "B007", state: "chosen")]
        let searched = GatherProgress.groups(beats, searched: true, now: ["B003"])
        XCTAssertEqual(searched.map(\.group), [.now, .upNext, .waiting, .nothing, .options, .skipped])
        XCTAssertEqual(searched.first { $0.group == .options }?.beats.map(\.id), ["B001", "B007"])
        // A segment nobody is searching has nothing "searching now", whatever Good Junk's lease says.
        let idle = GatherProgress.groups(beats, searched: false)
        XCTAssertEqual(idle.first { $0.group == .waiting }?.beats.map(\.id), ["B002", "B003", "B006"])
        XCTAssertFalse(idle.contains { $0.group == .now })
        XCTAssertEqual(GatherProgress.beatWords(beats[1], group: .upNext), "Still to search")
    }

    // MARK: Beats sent again

    func testBeatsMadeAgainReplaceTheSegmentsOldBeatsInsteadOfPilingUp() {
        var project = FindProject(name: "Scoot · Segment 1")
        project.sheet = sheet(82, version: 3)
        var old = Candidate(url: "https://example.com/old", media: .video, beats: ["B010"])
        old.status = .checked; old.matches = [.init(beat: "B010", fit: .exact)]
        project.candidates = [old]
        project.tried = ["B010": ["scoot 787"]]
        // Make the Beats Again: 69 beats under the same ids, other words, same script version.
        let fresh = sheet(69, words: { "Fresh line \($0) about Scoot." }, version: 3)
        XCTAssertEqual(GoodJunkWorker.sheetChange(project.sheet, with: fresh), .replace)
        let taken = GoodJunkWorker.taking(fresh, into: project)
        XCTAssertEqual(taken.change, .replace)
        XCTAssertEqual(taken.project.sheet?.beats.count, 69)
        XCTAssertTrue(taken.project.candidates.isEmpty, "what was found for the old B010 doesn't count for the new one")
        XCTAssertNil(taken.project.tried["B010"])
    }

    func testANewerScriptVersionReplacesEvenWithFewBeats() {
        XCTAssertEqual(GoodJunkWorker.sheetChange(sheet(40, version: 2), with: sheet(5, version: 3)), .replace)
    }

    func testTopUpsSearchAgainAndAFewEditedBeatsStillMerge() {
        let full = sheet(96, version: 3)
        // A Search Again for one beat with new words.
        var one = BeatSheet(beats: [Beat(id: "B010", line: 10, words: "Reworded.", see: "Another view")], script: "")
        one.source = full.source
        XCTAssertEqual(GoodJunkWorker.sheetChange(full, with: one), .merge)
        // Four beats edited in the Overlay tab.
        let edited = BeatSheet(beats: (20...23).map { Beat(id: "B0\($0)", line: $0, words: "Edited \($0).", see: "See") }, script: "", source: full.source)
        XCTAssertEqual(GoodJunkWorker.sheetChange(full, with: edited), .merge)
        // Beats added from off-script stretches: ids the segment hasn't had.
        let added = BeatSheet(beats: (1...12).map { Beat(id: "N\($0)", line: 100 + $0, words: "Added \($0).", see: "See") }, script: "", source: full.source)
        XCTAssertEqual(GoodJunkWorker.sheetChange(full, with: added), .merge)
        // The same beats sent again (Hunt Again).
        XCTAssertEqual(GoodJunkWorker.sheetChange(full, with: sheet(96, version: 3)), .merge)

        // Merging keeps what was found for unchanged beats and lets go of what an edited beat had.
        var project = FindProject(name: "S")
        project.sheet = full
        var kept = Candidate(url: "https://example.com/kept", media: .video, beats: ["B001", "B020"])
        kept.status = .checked; kept.matches = [.init(beat: "B001", fit: .exact), .init(beat: "B020", fit: .close)]
        project.candidates = [kept]
        let taken = GoodJunkWorker.taking(edited, into: project)
        XCTAssertEqual(taken.change, .merge)
        XCTAssertEqual(taken.project.sheet?.beats.count, 96)
        XCTAssertEqual(taken.project.candidates.first?.beats, ["B001"])
        XCTAssertEqual(taken.project.candidates.first?.matches.map(\.beat), ["B001"])
    }
}
