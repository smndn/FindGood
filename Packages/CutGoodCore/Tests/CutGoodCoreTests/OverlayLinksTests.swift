import XCTest
@testable import CutGoodCore

/// A link pasted on the overlay timeline (docs/OWN_MEDIA.md section 2, link contract v1): reading the link and its
/// time, the job's one-beat sheet, and what the result does to the clip it was for.
final class OverlayLinksTests: XCTestCase {
    func testAClipsShelfIsReadFromItsSidecar() throws {
        let library = FindGoodLibrary(root: URL(fileURLWithPath: "/Volumes/Overlay SSD"), kind: "overlay", name: "Overlay SSD")
        func clip(_ json: String) throws -> LibraryClip { try XCTUnwrap(LibraryClip(sidecar: Data(json.utf8), library: library)) }
        XCTAssertTrue(try clip(#"{"id":"a","library":{"relativePath":"Yours/a.mp4"},"shelf":"meme"}"#).isMeme, "by its record")
        XCTAssertTrue(try clip(#"{"id":"b","library":{"relativePath":"Memes/b.mp4"}}"#).isMeme, "by its folder")
        XCTAssertFalse(try clip(#"{"id":"c","library":{"relativePath":"Yours/c.mp4"},"shelf":"yours"}"#).isMeme)
        let broll = FindGoodLibrary(root: URL(fileURLWithPath: "/Volumes/B"), kind: "broll", name: "B-roll")
        XCTAssertFalse(try XCTUnwrap(LibraryClip(sidecar: Data(#"{"id":"d","library":{"relativePath":"Memes/d.mp4"}}"#.utf8), library: broll)).isMeme,
                       "only in an Overlay library")
    }
}
