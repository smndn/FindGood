import XCTest
import AVFoundation
@testable import CutGoodCore

/// The Final Cut send from a new-flow segment's `edit.json` (docs/OVERLAY_PIPELINE.md, step 6).
final class OverlayEditExportTests: XCTestCase {
    /// Ten words, one a second, each 0.6 s long.
    static let words = (0..<10).map { i in
        TranscriptWord(id: "w\(i)", text: "word\(i)", startUs: Int64(i) * 1_000_000, endUs: Int64(i) * 1_000_000 + 600_000, sourceIndex: i)
    }
    static func range(_ start: Int64, _ end: Int64) -> SourceRange {
        SourceRange(id: UUID().uuidString, assetId: "src", sourceSha256: String(repeating: "a", count: 64), sourceDurationUs: 10_000_000, startUs: start, endUs: end)
    }
    static func clock(_ ranges: [SourceRange]) -> OverlayWordClock { OverlayWordClock(transcript: words, edit: EditDocument(ranges: ranges)) }
    static let whole = clock([range(0, 10_000_000)])

    static func found(_ id: String) -> OverlayEdit.Source {
        .found(OverlayEdit.Found(clipId: "fg-\(id)", libraryName: "Lib", libraryKind: "broll", relativePath: "\(id).mov", title: id,
                                 isStill: false, sourceDuration: 20, fit: nil, thumbKey: nil))
    }
    static func clip(_ id: String, lane: Int = 0, from first: String?, _ startAt: Int64, to last: String?, _ endAt: Int64,
                     offsets: (Int64, Int64) = (0, 0), source: OverlayEdit.Source? = nil) -> OverlayEdit.Clip {
        OverlayEdit.Clip(id: id, beatId: "B-\(id)", lane: lane, start: .init(wordId: first, offsetUs: offsets.0, atUs: startAt),
                         end: .init(wordId: last, offsetUs: offsets.1, atUs: endAt), source: source ?? found(id), sourceStart: 2, scale: 0.85, see: "see \(id)")
    }

    func testEdgesFollowTheirWords() {
        let edit = OverlayEdit(segmentId: "seg", editHash: nil, clips: [
            Self.clip("a", from: "w3", 3_000_000, to: "w5", 5_600_000, offsets: (-200_000, 100_000)),
        ])
        // On the cut it was laid out on: where it was.
        let before = OverlayEditExport.picks(segmentId: "seg", edit: edit, clock: Self.whole, package: nil)
        XCTAssertEqual(before.map(\.startUs), [2_800_000])
        XCTAssertEqual(before.map(\.endUs), [5_700_000])
        // Two seconds cut before it: it moves two seconds earlier, offsets kept.
        let trimmed = OverlayEditExport.picks(segmentId: "seg", edit: edit, clock: Self.clock([Self.range(0, 1_000_000), Self.range(3_000_000, 10_000_000)]), package: nil)
        XCTAssertEqual(trimmed.map(\.startUs), [800_000])
        XCTAssertEqual(trimmed.map(\.endUs), [3_700_000])
        let pick = try? XCTUnwrap(trimmed.first)
        XCTAssertEqual(pick?.collectKey, "overlay:seg/a")
        XCTAssertEqual(pick?.scale, 0.85)
        XCTAssertEqual(pick?.see, "see a")
        if case .found(let placed) = pick?.source { XCTAssertEqual(placed.sourceStart, 2); XCTAssertEqual(placed.clipId, "fg-a") } else { XCTFail("found") }
    }

    func testAMissingWordFallsBackToWhereTheEdgeWas() {
        let edit = OverlayEdit(segmentId: "seg", editHash: nil, clips: [
            Self.clip("a", from: "w3", 3_000_000, to: "w5", 5_600_000),
            Self.clip("b", from: "gone", 7_000_000, to: nil, 8_000_000),
        ])
        // w3 cut out (3–4 s dropped): its start stays at 3 s; w5 now ends a second earlier.
        let picks = OverlayEditExport.picks(segmentId: "seg", edit: edit, clock: Self.clock([Self.range(0, 3_000_000), Self.range(4_000_000, 10_000_000)]), package: nil)
        XCTAssertEqual(picks.first { $0.id == "a" }.map { [$0.startUs, $0.endUs] }, [3_000_000, 4_600_000])
        XCTAssertEqual(picks.first { $0.id == "b" }.map { [$0.startUs, $0.endUs] }, [7_000_000, 8_000_000])
        XCTAssertEqual(OverlayEditExport.place(.init(wordId: "w9", offsetUs: 0, atUs: 1), isStart: false, clock: Self.whole), 9_600_000)
    }

    func testAClipWhoseEdgesCrossIsLeftOut() {
        let edit = OverlayEdit(segmentId: "seg", editHash: nil, clips: [Self.clip("a", from: "w5", 5_000_000, to: "w2", 2_600_000)])
        XCTAssertTrue(OverlayEditExport.picks(segmentId: "seg", edit: edit, clock: Self.whole, package: nil).isEmpty)
    }

    // MARK: Leave for Final Cut

    func testTheMarkerReadsLeaveForFCPInTheFinalCutDocument() throws {
        var items = HandoffOverlayTests.overlay()
        items[0].leaveForFinalCut = "find a better arch"
        items[3].leaveForFinalCut = "a route map"
        items[3].label = OverlayEditExport.leaveText("a route map")
        let handoff = try HandoffOverlayTests.build(overlay: items)
        let spine = handoff.takes[2].sequence.spine
        let markers = spine.flatMap(\.markers)
        let leave = try XCTUnwrap(markers.first { $0.value == "LEAVE FOR FCP: find a better arch" })
        XCTAssertEqual(leave.completed, "0", "a to-do, to find among Final Cut's to-dos")
        XCTAssertEqual(leave.note, "B001 · Arch closing")
        XCTAssertEqual(leave.start, spine[0].connected?[0].offset, "where the clip starts")
        XCTAssertEqual(markers.map(\.value), ["LEAVE FOR FCP: find a better arch", "B002", "B003", "LEAVE FOR FCP: a route map"],
                       "in place of the beat's marker; the others as ever")
        XCTAssertEqual(spine[3].connected?[0].text, "LEAVE FOR FCP: a route map", "the placeholder's title reads it")
        let xml = FCPXMLWriter.render(handoff)
        XCTAssertTrue(xml.contains(#"value="LEAVE FOR FCP: find a better arch" completed="0" note="B001 · Arch closing"/>"#), xml)
        XCTAssertTrue(xml.contains(#"value="LEAVE FOR FCP: a route map" completed="0" note="B004"/>"#), xml)
        XCTAssertEqual(try Handoff.decode(try handoff.encoded()), handoff, "survives the document's JSON")
    }

    // MARK: Captions with the fixed words
}

/// Holds in the voice (docs/OWN_MEDIA.md, "Holds"): the one time map (`VoiceoverHoldMap`) and what goes
/// through it, the word clock, the overlay's edges and the `voiceover.json` that keeps them.
final class VoiceoverHoldTests: XCTestCase {
    typealias T = OverlayEditExportTests
    static let edit = EditDocument(ranges: [T.range(0, 10_000_000)])
    static func map(_ holds: [VoiceoverHold]) -> VoiceoverHoldMap { VoiceoverHoldMap(holds: holds, transcript: T.words, edit: edit) }
    static func hold(_ id: String, after word: String?, _ us: Int64) -> VoiceoverHold { VoiceoverHold(id: id, afterWordId: word, durationUs: us) }

    func testSeveralHoldsAndHoldsAtTheStartAndTheEnd() {
        let map = Self.map([Self.hold("late", after: "w5", 1_000_000), Self.hold("early", after: "w1", 2_000_000),
                            Self.hold("start", after: nil, 500_000), Self.hold("end", after: "w9", 3_000_000)])
        XCTAssertEqual(map.placed.map(\.id), ["start", "early", "late", "end"], "in playing order")
        XCTAssertEqual(map.placed.map(\.atUs), [0, 1_800_000, 5_800_000, 10_000_000])
        XCTAssertEqual(map.placed.map(\.heldStartUs), [0, 2_300_000, 8_300_000, 13_500_000])
        XCTAssertEqual(map.held(0), 500_000, "the first word plays after the hold at the start")
        XCTAssertEqual(map.held(6_000_000), 9_500_000, "after two holds and the start's")
        XCTAssertEqual(map.held(9_600_000, isEnd: true), 13_100_000, "the last word ends before the hold at the end")
        XCTAssertEqual(map.durationUs, 16_500_000)

        // Two after one word play one after the other, in the order they were opened.
        let two = Self.map([Self.hold("a", after: "w3", 1_000_000), Self.hold("b", after: "w3", 2_000_000)])
        XCTAssertEqual(two.placed.map(\.heldStartUs), [3_800_000, 4_800_000])
        XCTAssertEqual(two.held(4_000_000), 7_000_000)
    }
}
