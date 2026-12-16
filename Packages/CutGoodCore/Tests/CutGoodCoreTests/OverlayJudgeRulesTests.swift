import XCTest
@testable import CutGoodCore

/// The judge's rules in Core (Simon, 2026-10-07): the decision order, the repeat rule, beats FindGood gave
/// up on (`progress.gave_up`), and the beat fields the beat maker adds for the finder.
final class OverlayJudgeRulesTests: XCTestCase {
    func result(_ id: String, beat: String = "B1", own: Bool = false, fit: String = "exact", still: Bool = false, tier: Int? = nil,
                moment: (Double, Double)? = nil, duration: Double? = nil, note: String? = nil) -> GJHuntResult {
        GJHuntResult(id: "r-\(beat)-\(id)", beat_id: beat, clip_id: id, library_kind: own ? "broll" : "overlay", media: still ? "still" : "video",
                     title: "Clip \(id)", fit: fit, moments: moment.map { [GJMoment(start: $0.0, end: $0.1, note: note)] } ?? [],
                     duration: duration, meta: tier.map { GJResultMeta(publisher: "Pub", tier: $0) })
    }

    // MARK: The decision order

    func testASpecificBeatTakesTheExactThingFromAnySourceFirst() {
        let options = [result("own-close", own: true, fit: "close"), result("web-close", fit: "close"), result("web-exact", fit: "exact"),
                       result("own-loose", own: true, fit: "loose")]
        // A specific beat takes no loose option at all while a better one is there.
        XCTAssertEqual(OverlayEditSeed.decisionOrder(options, specific: true).map(\.clip_id), ["web-exact", "own-close", "web-close"])
        XCTAssertEqual(OverlayEditSeed.decisionTier(options[2], specific: true), 0)
        XCTAssertEqual(OverlayEditSeed.decisionTier(options[0], specific: true), 1)
        XCTAssertEqual(OverlayEditSeed.decisionTier(options[1], specific: true), 2)
    }

    func testAnIllustrativeBeatTakesYourOwnExactOrCloseFirst() {
        let options = [result("web-exact", fit: "exact"), result("web-close", fit: "close"), result("own-close", own: true, fit: "close"),
                       result("web-loose", fit: "loose")]
        XCTAssertEqual(OverlayEditSeed.decisionOrder(options, specific: false).map(\.clip_id), ["own-close", "web-exact", "web-close"])
        let loose = [result("a", fit: "loose"), result("b", own: true, fit: "loose")]
        XCTAssertEqual(OverlayEditSeed.decisionOrder(loose, specific: false).count, 2, "all loose: loose ones are offered")
    }

    func testStillsCountBelowAnyDecentVideoAndTooShortGivesWay() {
        let options = [result("still-exact", fit: "exact", still: true), result("web-close", fit: "close"),
                       result("short", fit: "close", moment: (10, 11.5)), result("loose", fit: "loose")]
        let order = OverlayEditSeed.decisionOrder(options, specific: false, beatSeconds: 4).map(\.clip_id)
        XCTAssertEqual(order.first, "web-close", "a decent video before an exact still; long enough before too short at the same rank")
        XCTAssertEqual(Array(order.prefix(3)), ["web-close", "short", "still-exact"])
        XCTAssertTrue(OverlayEditSeed.tooShort(options[2], beatSeconds: 4))
        XCTAssertFalse(OverlayEditSeed.tooShort(options[2], beatSeconds: 1.2), "a short beat needs only its own length")
        XCTAssertEqual(OverlayEditSeed.usableSeconds(options[2]), 1.5)
        XCTAssertNil(OverlayEditSeed.usableSeconds(options[0]), "a still has no length")
        XCTAssertEqual(OverlayEditSeed.usableSeconds(result("d", duration: 7)), 7)
    }

    // MARK: Repeats

    func clip(_ id: String, beat: String?, clip clipId: String, at: Int64) -> OverlayEdit.Clip {
        let found = OverlayEdit.Found(clipId: clipId, libraryName: nil, libraryKind: "overlay", relativePath: nil, title: clipId, isStill: false,
                                      sourceDuration: nil, fit: "exact", thumbKey: nil)
        return OverlayEdit.Clip(id: id, beatId: beat, lane: 0, start: .init(wordId: nil, atUs: at), end: .init(wordId: nil, atUs: at + 3_000_000),
                                source: .found(found), see: id)
    }

    func clipIds(_ edit: OverlayEdit) -> [String] {
        edit.clips.map { if case let .found(f) = $0.source { f.clipId } else { "" } }
    }

    func testWithNothingElseAllowedTheRepeatStaysFlagged() {
        let edit = OverlayEdit(segmentId: "vo", editHash: nil, clips: [clip("c1", beat: "B1", clip: "x", at: 0), clip("c2", beat: "B2", clip: "x", at: 3_000_000)])
        let kept = OverlayEditSeed.withoutRepeats(edit, options: { _ in [self.result("x", beat: "B2")] })
        XCTAssertEqual(clipIds(kept.edit), ["x", "x"])
        XCTAssertEqual(kept.repeated, ["x"])
    }

    // MARK: Beats FindGood gave up on

    // MARK: The judge's own runner choice

    // MARK: The beat maker's extra fields

    func testFallbackGeneralAndFindabilityGoWithTheHuntSheet() throws {
        var beat = Beat(id: "B001", line: 1, words: "The idea took off.", see: "The idea of cheap flights")
        beat.fallback = "Any budget airline taking off"
        beat.general = "budget airlines"
        beat.findability = .unlikely
        let plain = Beat(id: "B002", line: 2, words: "It landed.", see: "A landing")
        let sheet = BeatSheet(beats: [beat, plain], script: "The idea took off. It landed.")
        let sent = sheet.huntSheet(sheet.beats, fallback: false)
        let json = String(decoding: try sent.contractJSON(), as: UTF8.self)
        XCTAssertTrue(json.contains(#""fallback":"Any budget airline taking off""#))
        XCTAssertTrue(json.contains(#""general":"budget airlines""#))
        XCTAssertTrue(json.contains(#""findability":"unlikely""#))
        XCTAssertEqual(json.components(separatedBy: "findability").count, 2, "not written when nil")
        let back = try BeatSheet.fromContract(Data(json.utf8))
        XCTAssertEqual(back.beats.first?.fallback, beat.fallback)
        XCTAssertEqual(back.beats.first?.general, beat.general)
        XCTAssertNil(back.beats.last?.findability)
    }

    // MARK: Vertical clips in a landscape video (Simon, 2026-10-08)

    func sized(_ result: GJHuntResult, _ width: Int, _ height: Int) -> GJHuntResult { result.sized(width: width, height: height) }

    func testTheJudgeAndPlacementNeverTakeAVerticalVideoInALandscapeVideo() {
        let vertical = sized(result("ryanair-phone", own: true, fit: "exact"), 1080, 1920)
        let square = sized(result("square", fit: "exact"), 1080, 1080)
        let landscape = sized(result("wide", fit: "close"), 1920, 1080)
        let headshot = sized(result("headshot", fit: "exact", still: true), 800, 1200)
        let unknown = result("unknown", fit: "close")
        let options = [vertical, square, landscape, headshot, unknown]
        // As before with no shape: your own exact vertical clip first.
        XCTAssertEqual(OverlayEditSeed.decisionOrder(options, specific: false).first?.clip_id, "ryanair-phone")
        // In a landscape video: never the vertical one, the square one after the landscape and unknown videos.
        let judged = OverlayEditSeed.decisionOrder(options, specific: false, picture: .landscape).map(\.clip_id)
        XCTAssertFalse(judged.contains("ryanair-phone"))
        XCTAssertEqual(judged, ["wide", "unknown", "square", "headshot"])
        let ranked = Placement.ranked(options, picture: .landscape).map(\.clip_id)
        XCTAssertFalse(ranked.contains("ryanair-phone"))
        XCTAssertLessThan(ranked.firstIndex(of: "wide")!, ranked.firstIndex(of: "square")!)
        XCTAssertTrue(ranked.contains("headshot"))
        // A reel prefers the vertical one and turns nothing away.
        XCTAssertEqual(Placement.ranked(options, picture: .portrait).first?.clip_id, "ryanair-phone")
        // Split for the options list: allowed, and the vertical ones for "Vertical (n)".
        let split = PictureShape.landscape.split(options)
        XCTAssertEqual(split.vertical.map(\.clip_id), ["ryanair-phone"])
        XCTAssertEqual(split.allowed.count, 4)
    }
}
