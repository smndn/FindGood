import XCTest
@testable import CutGoodCore

final class CutAssemblyTests: XCTestCase {
    private func hash(_ c: Character) -> String { String(repeating: c, count: 64) }
    private func source(_ id: String, durationUs: Int64 = 10_000_000, timecodeFrames: Int64? = nil) -> ReferencedSource {
        ReferencedSource(id: id, relativePath: "A-Cam/\(id).mov", byteSize: 100, fingerprint: hash("a"), durationUs: durationUs,
                         frameRate: RationalRate(num: 30, den: 1), isVariableFrameRate: false, width: 1920, height: 1080,
                         timecodeStart: timecodeFrames.map { TimecodeStart(frames: $0, dropFrame: false) }, probedAt: Date(timeIntervalSince1970: 0))
    }

    func testDuplicatePlacementIDsAreRejected() {
        let src = source("src")
        let cut = CutAssembly(id: "cut", segments: [
            CutSegment(id: "s1", clips: [CutSegmentClip(id: "p1", clipId: "one", source: src)]),
            CutSegment(id: "s2", clips: [CutSegmentClip(id: "p1", clipId: "one", source: src)]),
        ])
        XCTAssertThrowsError(try cut.validate()) { XCTAssertEqual($0.localizedDescription, "Duplicate placement ids.") }
        let colon = CutAssembly(id: "cut", segments: [CutSegment(id: "s1", clips: [CutSegmentClip(id: "p:1", clipId: "one", source: src)])])
        XCTAssertThrowsError(try colon.validate())
    }
}
