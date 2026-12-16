import XCTest
@testable import CutGoodCore

/// Every clip searchable in Final Cut without flooding its keyword list: the story phase, the
/// kind and the camera as keywords, and Codex's description and tags as the event clip's note,
/// with the talking rough cut as the project. The builder's output for the fixture here is the
/// `footage-keywords` golden.
final class FootageKeywordsTests: XCTestCase {
    func testAHandoffWrittenBeforeNotesDecodes() throws {
        let golden = try FCPXMLTests.golden("rough-cut-two-segments")
        XCTAssertTrue(golden.assets.allSatisfy { $0.note == nil })
        var blank = golden; blank.assets[0].note = "  "
        XCTAssertThrowsError(try blank.validate())
    }
}
