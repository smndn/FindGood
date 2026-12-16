import XCTest
@testable import CutGoodCore

/// The run's placing stage (docs/OVERLAY_PIPELINE.md): `Placement.plan`'s slots laid out once into an
/// `OverlayEdit`, each edge on its nearest word; and what beat review's plans and fixes do.
final class OverlayEditSeedTests: XCTestCase {
    /// Ten words, one a second, each 0.6 s long.
    let words = (0..<10).map { i in TranscriptWord(id: "w\(i)", text: "word\(i)", startUs: Int64(i) * 1_000_000, endUs: Int64(i) * 1_000_000 + 600_000, sourceIndex: i) }

    func testOwnBRollRanksFirstAmongOptionsThatCompare() {
        let web = GJHuntResult(id: "1", beat_id: "B1", rank: 0, clip_id: "web", library_kind: "overlay", fit: "exact")
        let own = GJHuntResult(id: "2", beat_id: "B1", rank: 1, clip_id: "own", library_kind: "broll", fit: "exact")
        let ownClose = GJHuntResult(id: "3", beat_id: "B1", rank: 2, clip_id: "ownClose", library_kind: "broll", fit: "close")
        XCTAssertEqual(Placement.ranked([web, own, ownClose]).map(\.clip_id), ["own", "ownClose", "web"])
        XCTAssertEqual(OverlayEditSeed.ownFirst([web, own, ownClose]).map(\.clip_id), ["own", "ownClose", "web"], "Simon's own close clip beats an exact web one")
        let still = GJHuntResult(id: "4", beat_id: "B1", clip_id: "s", media: "still", title: "Poster", fit: "close", moments: [GJMoment(start: 3, end: 4)])
        let found = OverlayEditSeed.found(still)
        XCTAssertEqual(found.found.title, "Poster"); XCTAssertTrue(found.found.isStill); XCTAssertEqual(found.sourceStart, 0)
    }

    func testAPipelineFileFromBeforePlansAndVerdictsStillReads() throws {
        var state = OverlayPipelineState(segmentId: "vo-1", stage: .review)
        state.plans["B1"] = BeatPlan(kinds: [.map], notes: "Australia")
        state.fixes["w1"] = WordFix(wordId: "w1", heard: "Cambell", text: "Campbell", source: .script)
        state.verdicts = ["B1": .init(kind: .map, reason: "A map shows it best.", ticked: true)]
        state.counts.judged = 1
        let data = try OverlayStore.encoder().encode(state)
        XCTAssertEqual(try VoiceoverStore.decoder().decode(OverlayPipelineState.self, from: data), state)
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        json["plans"] = nil; json["fixes"] = nil; json["verdicts"] = nil
        json["choices"] = ["B1": "both"]
        var counts = try XCTUnwrap(json["counts"] as? [String: Any]); counts["judged"] = nil; counts["optionsMade"] = nil; json["counts"] = counts
        let older = try VoiceoverStore.decoder().decode(OverlayPipelineState.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertEqual(older.plans, [:]); XCTAssertEqual(older.fixes, [:]); XCTAssertNil(older.verdicts)
        XCTAssertEqual(older.counts.judged, 0); XCTAssertEqual(older.stage, .review)
    }

    // MARK: Search Again
}
