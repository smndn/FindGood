import XCTest
@testable import FindGoodKit

/// CutGood's Open in FindGood: `org.cutgood.findgood://clip?…` names a clip by id, else by path, in
/// a library, with a moment and the page it came from. Clerk's sign-in links are not clip links,
/// so they still go to Clerk. Nothing here touches a drive or the network.
final class ClipLinkTests: XCTestCase {
    func record(_ id: String, library path: String? = nil, source: String = "MAY-26/BOM-KUL/IMG_1.MOV", shots: [(Double, Double)] = []) -> ClipRecord {
        var record = ClipRecord(id: id, source: .init(root: "/Volumes/Archive", relativePath: source, byteSize: 1, modified: .distantPast))
        if let path { record.library = .init(relativePath: path, copiedAt: Date()) }
        if !shots.isEmpty {
            record.classification = .init(tier: .definitely, kind: .bRoll, confidence: 1, description: "A380 takeoff", tags: [], facets: [:], quality: 4,
                                          shot: .init(type: "wide", motion: "static", creatorInFrame: false),
                                          shots: shots.map { .init(start: $0.0, end: $0.1, description: "shot", subjects: [], size: "wide", motion: "static",
                                                                   role: "cutaway", quality: 4, hero: false) },
                                          reason: "", model: "m", effort: nil, briefId: "b", at: Date())
        }
        return record
    }

    func testAClipLinkIsReadWithEverythingItCarries() throws {
        let page = "https://www.youtube.com/watch?v=Er8dOor4wCM&list=PL1#top"
        let escaped = page.addingPercentEncoding(withAllowedCharacters: .alphanumerics)!
        let url = try XCTUnwrap(URL(string: "org.cutgood.findgood://clip?library=overlay&id=clip-1&path=Found%2FDublin%20%26%20Cork%2Fclip%2B1.mp4&t=83.4&url=\(escaped)"))
        let link = try XCTUnwrap(ClipLink.parse(url))
        XCTAssertEqual(link.library, .overlay)
        XCTAssertEqual(link.id, "clip-1")
        XCTAssertEqual(link.path, "Found/Dublin & Cork/clip+1.mp4")
        XCTAssertEqual(link.seconds, 83.4)
        XCTAssertEqual(link.source?.absoluteString, page)
        XCTAssertEqual(link.kinds, [.overlay, .broll], "the named library first, then the other")
    }

    func testOnlyClipLinksAreClipLinksSoClerkStillGetsItsOwn() throws {
        // Clerk's sign-in returning, and anything else to the app: not a clip, so it goes to Clerk as before.
        XCTAssertNil(ClipLink.parse(URL(string: "org.cutgood.findgood://callback?code=abc&state=xyz")!))
        XCTAssertNil(ClipLink.parse(URL(string: "org.cutgood.findgood://oauth/clip?id=1")!))
        XCTAssertNil(ClipLink.parse(URL(string: "org.cutgood.findgood:")!))
        XCTAssertNil(ClipLink.parse(URL(string: "https://clip?id=1")!), "another scheme")
        // A clip link, however it is written.
        XCTAssertEqual(ClipLink.parse(URL(string: "ORG.CUTGOOD.FINDGOOD://Clip?id=a")!)?.id, "a")
        XCTAssertEqual(ClipLink.parse(URL(string: "org.cutgood.findgood:///clip?id=a")!)?.id, "a")
        XCTAssertEqual(ClipLink.parse(URL(string: "org.cutgood.findgood:clip?path=/a/b.mov")!)?.path, "a/b.mov")
        // Bad values are dropped, not the link.
        let odd = try XCTUnwrap(ClipLink.parse(URL(string: "org.cutgood.findgood://clip?library=music&id=%20&t=-4&url=file:///etc/passwd")!))
        XCTAssertEqual(odd, ClipLink(), "an unknown library, an empty id, a negative time and a page that isn't on the web")
        XCTAssertEqual(odd.kinds, [.broll, .overlay])
    }

    func testTheClipIsFoundByIdElseByItsPathInTheLibraryElseOnTheSourceDrive() {
        let records = [record("a", library: "Qantas/IMG_1.MOV", source: "MAY-26/IMG_1.MOV"), record("b", library: "Found/p/b.mp4", source: "Found/p/b.mp4"),
                       record("c", source: "JUN-26/IMG_9.MOV")]
        XCTAssertEqual(ClipLink(id: "b").record(in: records)?.id, "b")
        XCTAssertEqual(ClipLink(id: "b", path: "Qantas/IMG_1.MOV").record(in: records)?.id, "b", "the id wins")
        XCTAssertEqual(ClipLink(id: "gone", path: "Qantas/IMG_1.MOV").record(in: records)?.id, "a", "a clip whose id changed, by its path")
        XCTAssertEqual(ClipLink(path: "JUN-26/IMG_9.MOV").record(in: records)?.id, "c", "on the source drive")
        XCTAssertNil(ClipLink(id: "gone").record(in: records))
        XCTAssertNil(ClipLink().record(in: records))
    }

    func testTheMomentPicksTheShotItFallsIn() {
        let clip = record("a", library: "x.mov", shots: [(0, 4), (4, 9.5), (9.5, 20)])
        XCTAssertEqual(ClipLink(id: "a", seconds: 5).shot(in: clip)?.start, 4)
        XCTAssertEqual(ClipLink(id: "a", seconds: 9.5).shot(in: clip)?.start, 9.5)
        XCTAssertNil(ClipLink(id: "a", seconds: 30).shot(in: clip), "past the last shot: the whole clip, at the moment")
        XCTAssertNil(ClipLink(id: "a").shot(in: clip))
    }
}
