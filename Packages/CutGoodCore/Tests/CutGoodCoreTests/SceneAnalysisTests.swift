import XCTest
@testable import CutGoodCore

final class SceneAnalysisTests: XCTestCase {
    func testOldSegmentDecodesWithoutTakeMetadata() throws {
        let segment = CutSegment(title: "Old", clips: [])
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(segment)) as? [String: Any])
        for key in ["takeGroupID", "sceneTitle", "takeNumber", "isPreferredTake", "nearbyClipIDs"] { object.removeValue(forKey: key) }
        let decoded = try JSONDecoder().decode(CutSegment.self, from: JSONSerialization.data(withJSONObject: object))
        XCTAssertNil(decoded.takeGroupID)
        XCTAssertFalse(decoded.isPreferredTake)
        XCTAssertTrue(decoded.nearbyClipIDs.isEmpty)
    }
}
