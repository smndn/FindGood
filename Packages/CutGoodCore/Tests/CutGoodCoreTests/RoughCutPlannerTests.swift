import XCTest
@testable import CutGoodCore

/// The talking rough cut: the story's phases as segments in order, clips no phase holds grouped
/// by capture gaps, capture order inside, notes, the range limit and the summary.
final class RoughCutPlannerTests: XCTestCase {
    private func source(_ id: String, seconds: Double = 60) -> ReferencedSource {
        ReferencedSource(id: "src-\(id)", relativePath: "A-Cam/\(id).mov", byteSize: 1_000, fingerprint: String(repeating: "a", count: 64),
                         durationUs: Int64(seconds * 1_000_000), frameRate: RationalRate(num: 25, den: 1), isVariableFrameRate: false,
                         width: 1920, height: 1080, audio: AudioLayout(sampleRateHz: 48_000, channels: 2, startUs: 0, durationUs: Int64(seconds * 1_000_000)))
    }

    func testAPlacementWithoutANoteDecodes() throws {
        let placement = CutSegmentClip(id: "p1", clipId: "c1", source: source("c1"), note: "B-roll: wing view")
        XCTAssertEqual(try JSONDecoder().decode(CutSegmentClip.self, from: JSONEncoder().encode(placement)), placement)
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(placement)) as? [String: Any])
        object["note"] = nil
        let old = try JSONDecoder().decode(CutSegmentClip.self, from: JSONSerialization.data(withJSONObject: object))
        XCTAssertNil(old.note); XCTAssertEqual(old.edit, placement.edit)
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(CutSegmentClip(id: "p2", clipId: "c1", source: source("c1"))), as: UTF8.self).contains("note"))
        var long = placement; long.note = String(repeating: "x", count: CutSegmentClip.noteLimit + 1)
        XCTAssertThrowsError(try long.validate())
    }
}
