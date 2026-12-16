import XCTest
import CutGoodCore
@testable import FindGoodKit

/// Gather's "From CutGood" list and the whole-segment view (docs/OVERLAY_PROGRESS.md), from Good Junk's
/// overview as it answers it, and a segment's Find project keeping every hunt's beats.
final class CutGoodQueueTests: XCTestCase {
    /// `GET /v1/hunts/overview?beats=1` for the Scoot production: Segment 2 hunted now, Segment 4 next,
    /// Segment 3 after it, Cold Open done, Segment 1 paused, and one segment never sent.
    static let overview = #"""
    {"contract":"goodjunk.overlay.v1","productions":[{"id":"prod_4ewj5vwbsdphhm3tgamq","title":"Scoot","totals":{},"segments":[
      {"segment_id":"seg_amhycv","title":"Segment 2","order":3,"sheet":{"version":3,"beats":92,"device":"Simon's MacBook Pro","from_hunts":false},
       "counts":{"beats":92,"skipped":6,"footage":86,"made_beats":0,"needing":86,"has_options":44,"hunting":40,"short":2,"found":44,"hunted":44,"ready":30,"to_review":16,"flags":{"no_exact":14,"short":2}},
       "percent":{"hunted":51,"ready":34,"reviewed":0},
       "work":{"state":"hunting","position":0,"queued_behind":false,"running":{"hunt_id":"hunt_a","worker_name":"Simon's Mac Studio","beats_done":40,"beats_total":86}},
       "beats":[{"id":"B001","line":1,"words":"Scoot began in 2012.","see":"Scoot 787 taxiing","want":"video","state":"has_options","options":3,"best_fit":"exact","flags":[]},
                {"id":"B002","line":2,"words":"Then Gold Coast.","see":"Scoot at Gold Coast","want":"video","state":"has_options","options":2,"best_fit":"close","flags":["no_exact"]},
                {"id":"B003","line":3,"words":"I flew it myself.","see":"Presenter","want":"video","state":"skipped","options":0,"flags":[]},
                {"id":"B004","line":4,"words":"Crews wore yellow.","see":"Crew uniform launch","want":"video","state":"hunting","options":0,"flags":[]}]},
      {"segment_id":"seg_8tb3m9","title":"Segment 4","order":5,"counts":{"footage":160,"found":0,"queued":160},"percent":{"hunted":0,"ready":0},"work":{"state":"queued","position":1}},
      {"segment_id":"seg_82r17c","title":"Segment 3","order":4,"counts":{"footage":70,"found":0,"queued":70},"work":{"state":"queued","position":2}},
      {"segment_id":"seg_pg4z1d","title":"Cold Open","order":1,"counts":{"footage":20,"found":20},"work":{"state":"done"}},
      {"segment_id":"seg_frfmes","title":"Segment 1","order":2,"counts":{"footage":50,"found":12,"needing":50},"work":{"state":"paused"}},
      {"segment_id":"seg_new","title":"Outro","order":6,"counts":{},"work":{"state":"not_started"}}]}]}
    """#

    private func load() throws -> GJHuntsOverview { try JSONDecoder().decode(GJHuntsOverview.self, from: Data(Self.overview.utf8)) }

    func testEverySegmentIsListedInQueueOrderWithTheSameWordsAsCutGood() throws {
        let sections = CutGoodQueue.sections(try load())
        XCTAssertEqual(sections.map(\.title), ["Scoot"])
        let rows = sections[0].rows
        XCTAssertEqual(rows.map(\.title), ["Segment 2", "Segment 4", "Segment 3", "Cold Open", "Segment 1", "Outro"])
        XCTAssertEqual(rows.map(\.line), ["Hunting now · 44 of 86 beats", "Next", "Waiting · 2nd in line", "Done · 20 of 20", "Paused from CutGood", "Not started"])
        XCTAssertEqual(rows.map(\.tone), [.hunting, .next, .waiting, .done, .paused, .idle])
        XCTAssertEqual(rows[0].toReview, 16)
        XCTAssertEqual(rows[0].projectId, GoodJunkWorker.projectId(productionId: "prod_4ewj5vwbsdphhm3tgamq", segmentId: "seg_amhycv"))
    }

    func testASegmentShowsWholeWithEachBeatsState() throws {
        let segment = try XCTUnwrap(try load().productions.first?.segments.first)
        XCTAssertEqual(CutGoodQueue.summary(segment), "92 beats · 51% hunted · 34% ready · 16 to review")
        let beats = try XCTUnwrap(segment.beats)
        XCTAssertEqual(beats.map(CutGoodQueue.stateWords), ["3 options", "2 options", "Nothing to show", "Hunting"])
        XCTAssertEqual(beats[1].flags?.map(CutGoodQueue.flagWords), ["no exact match"])
        // The strip's words for the hunt being worked are CutGood's too.
        XCTAssertEqual(segment.queueLine(worker: true), "Hunting on Simon's Mac Studio · 44 of 86 beats")
    }

    func testAnotherHuntAddsItsBeatsToTheSegmentsProjectInsteadOfReplacingThem() {
        let full = BeatSheet(beats: (1...85).map { Beat(id: String(format: "B%03d", $0), line: $0, words: "Line \($0).", see: "See \($0)") },
                             people: [Person(id: "jrd-tata", name: "JRD Tata")], languages: ["Hindi"], script: "a")
        var topUp = BeatSheet(beats: [Beat(id: "B010", line: 10, words: "Line 10.", see: "Remade 10"), Beat(id: "N001", line: 86, words: "Added.", see: "Added")],
                              people: [Person(id: "bill-franke", name: "Bill Franke")], languages: ["Hindi", "Mandarin"], script: "b")
        topUp.source = BeatSource(productionId: "p", segmentId: "s", segmentVersion: 2)
        let merged = GoodJunkWorker.mergedSheet(full, with: topUp)
        XCTAssertEqual(merged.beats.count, 86)
        XCTAssertEqual(merged.beats.first { $0.id == "B010" }?.see, "Remade 10", "the newest copy of a beat")
        XCTAssertEqual(merged.beats.last?.id, "N001")
        XCTAssertEqual(merged.people.map(\.id), ["jrd-tata", "bill-franke"])
        XCTAssertEqual(merged.languages, ["Hindi", "Mandarin"])
        XCTAssertEqual(merged.source?.segmentVersion, 2)
        XCTAssertEqual(GoodJunkWorker.mergedSheet(nil, with: topUp).beats.count, 2)
    }
}
