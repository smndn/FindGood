import XCTest
@testable import CutGoodCore

/// A spine clip played faster or slower (`HandoffSpineClip.timeMap`): CutGood Next sends a sped-up clip on its
/// spine as Final Cut's own retime. Today's sends never set it, so their output is unchanged.
final class HandoffSpineTimeMapTests: XCTestCase {
    /// One project, 25 fps: a 4-second file's first 2 seconds played at twice its speed, so 1 second long.
    static func handoff(timeMap: [HandoffTimePoint]?, duration: String = "25/25s") -> Handoff {
        var options = HandoffOptions(eventName: "Trip (CutGood)", projectName: "Trip", cutPresentation: .segments)
        options.projectOnly = true
        var clip = HandoffSpineClip(assetId: "r2", offset: "0s", start: "0s", duration: duration, formatId: "r1")
        clip.timeMap = timeMap
        let asset = HandoffAsset(id: "r2", name: "Rollout.mov", src: "file:///Volumes/Drive/Rollout.mov", formatId: "r1", start: "0s",
                                 duration: "100/25s", hasAudio: false, clipId: "next:m1", fingerprint: "", relativePath: "/Volumes/Drive/Rollout.mov")
        return Handoff(shootName: "Trip", generatedAt: "2026-10-20T00:00:00Z", generator: "test", options: options,
                       formats: [HandoffFormat(id: "r1", width: 1920, height: 1080, rate: RationalRate(num: 25, den: 1), colorSpace: HandoffFormat.rec709)],
                       assets: [asset], projects: [HandoffProject(name: "01 Trip", sequence: HandoffSequence(formatId: "r1", spine: [clip]))])
    }

    func testASpineClipWithASpeedIsWrittenAsARetimeBeforeItsAdjustments() throws {
        var handoff = Self.handoff(timeMap: [HandoffTimePoint(time: "0s", value: "0s"), HandoffTimePoint(time: "25/25s", value: "50/25s")])
        handoff.projects![0].sequence.spine[0].transform = HandoffTransform(scale: "0.5")
        XCTAssertNoThrow(try handoff.validate())
        let xml = FCPXMLWriter.render(handoff)
        let lines = xml.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: "\n")
        XCTAssertTrue(lines.contains("""
        <asset-clip ref="r2" name="Rollout.mov" offset="0s" start="0s" duration="25/25s" format="r1" tcFormat="NDF">
        <timeMap>
        <timept time="0s" value="0s" interp="linear"/>
        <timept time="25/25s" value="50/25s" interp="linear"/>
        </timeMap>
        <adjust-transform scale="0.5 0.5"/>
        """), xml)
        XCTAssertEqual(try Handoff.decode(try handoff.encoded()), handoff, "survives the document's JSON")
    }

    func testWithoutASpeedNothingChanges() throws {
        let handoff = Self.handoff(timeMap: nil)
        XCTAssertFalse(FCPXMLWriter.render(handoff).contains("timeMap"))
        XCTAssertFalse(String(decoding: try handoff.encoded(), as: UTF8.self).contains("timeMap"), "absent from the JSON")
    }

    func testARetimePastTheEndOfItsFileIsRefused() {
        // Twice as fast for 3 seconds would need 6 seconds of a 4-second file.
        let handoff = Self.handoff(timeMap: [HandoffTimePoint(time: "0s", value: "0s"), HandoffTimePoint(time: "75/25s", value: "150/25s")],
                                   duration: "75/25s")
        XCTAssertThrowsError(try handoff.validate())
        // A slowed clip may be longer than its file, as long as its map stays inside it.
        let slow = Self.handoff(timeMap: [HandoffTimePoint(time: "0s", value: "0s"), HandoffTimePoint(time: "150/25s", value: "75/25s")],
                                duration: "150/25s")
        XCTAssertNoThrow(try slow.validate())
    }
}
