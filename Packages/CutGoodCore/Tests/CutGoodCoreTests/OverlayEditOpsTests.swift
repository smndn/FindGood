import XCTest
@testable import CutGoodCore

/// The timeline editor's ops (docs/OVERLAY_PIPELINE.md step 5) over twenty words, one a second,
/// each 0.6 s long: word i plays i…i+0.6 s.
final class OverlayEditOpsTests: XCTestCase {
    typealias Ops = OverlayEditOps
    let words = Ops.Words((0..<20).map { Ops.Word(id: "w\($0)", text: "word\($0)", startUs: Int64($0) * 1_000_000, endUs: Int64($0) * 1_000_000 + 600_000) },
                          durationUs: 20_000_000)

    func found(_ id: String) -> OverlayEdit.Found {
        OverlayEdit.Found(clipId: id, libraryName: "B-roll", libraryKind: "broll", relativePath: "\(id).mp4", title: id, isStill: false,
                          sourceDuration: 30, fit: "exact", thumbKey: nil)
    }

    /// A clip from word `from`'s start to word `to`'s end.
    func clip(_ id: String, _ from: Int, _ to: Int, lane: Int = 0, made: Bool = false) -> OverlayEdit.Clip {
        let animation = OverlayState.MadeAnimation(animationId: "a-\(id)", version: 1, path: "animations/a-\(id)/v1/video.mp4", beatFingerprint: "f")
        return OverlayEdit.Clip(id: id, beatId: "B\(id)", lane: lane,
                                start: .init(wordId: "w\(from)", atUs: Int64(from) * 1_000_000),
                                end: .init(wordId: "w\(to)", atUs: Int64(to) * 1_000_000 + 600_000),
                                source: made ? .made(want: .animation, animation: animation) : .found(found(id)), see: "see \(id)")
    }

    func edit(_ clips: OverlayEdit.Clip...) -> OverlayEdit { OverlayEdit(segmentId: "vo-1", editHash: "h", clips: clips) }

    // MARK: Speed-fitting

    func testTheSpeedRuleKeepsBetweenPointEightAndTwo() {
        XCTAssertEqual(Ops.speed(animationUs: 6_000_000, clipUs: 5_000_000)!, 1.2, accuracy: 1e-9)
        XCTAssertEqual(Ops.speed(animationUs: 4_000_000, clipUs: 5_000_000), 0.8, "the slowest, exactly")
        XCTAssertEqual(Ops.speed(animationUs: 10_000_000, clipUs: 5_000_000), 2.0, "the fastest, exactly")
        XCTAssertNil(Ops.speed(animationUs: 3_990_000, clipUs: 5_000_000), "just slower than 0.8×")
        XCTAssertNil(Ops.speed(animationUs: 10_010_000, clipUs: 5_000_000), "just faster than 2×")
        XCTAssertNil(Ops.speed(animationUs: 0, clipUs: 5_000_000))
        XCTAssertNil(Ops.speed(animationUs: 5_000_000, clipUs: 0))
    }

    func testTheEditRoundTripsWithTheAnimationLength() throws {
        var c = clip("m", 2, 4, made: true)
        c.animationUs = 2_600_000
        let data = try OverlayStore.encoder().encode(edit(c))
        let back = try VoiceoverStore.decoder().decode(OverlayEdit.self, from: data)
        XCTAssertEqual(back.clips[0].animationUs, 2_600_000)
        // Written before the field: still reads.
        let older = String(decoding: data, as: UTF8.self).replacingOccurrences(of: "\"animationUs\" : 2600000,", with: "")
        XCTAssertNil(try VoiceoverStore.decoder().decode(OverlayEdit.self, from: Data(older.utf8)).clips[0].animationUs)
    }

    // MARK: Alternatives across kinds, fixed words

    // MARK: Split

    // MARK: Leave for Final Cut and empty stretches

    // MARK: Placed by hand (Quick Find)
}
