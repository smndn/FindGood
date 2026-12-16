import XCTest
import Foundation
@testable import CutGoodCore

/// Sponsor reads in Core (Phase 7, WP 7.1): a section of the shoot's outline read to a script,
/// its block on the board, and the script cut across its camera takes.
final class SponsorReadTests: XCTestCase {
    private let shootA = UUID(uuidString: "6F1C2B8E-0000-4000-8000-00000000000A")!
    private let shootB = UUID(uuidString: "6F1C2B8E-0000-4000-8000-00000000000B")!
    private let day = Date(timeIntervalSinceReferenceDate: 780_000_000)
    private let sha = String(repeating: "ab", count: 32)

    // MARK: Helpers

    private func ids(_ prefix: String) -> () -> String { var n = 0; return { n += 1; return "\(prefix)\(n)" } }
    private func source(_ id: UUID, _ name: String) -> VideoFootageSource {
        VideoFootageSource(shootId: id, name: name, root: ShootRoot(rootPathHint: "/Volumes/Absent SSD/\(name)"), addedAt: day)
    }
    private func video(footage: [UUID] = [], scripts: [String] = []) throws -> VideoProject {
        var video = VideoProject(id: "video-1", name: "Iceland", createdAt: day, modifiedAt: day)
        for (n, id) in footage.enumerated() { video = try video.attachingFootage(source(id, "Shoot \(n + 1)")) }
        for id in scripts { video = try video.attachingScript(VideoScript(id: id, title: "Sponsor", text: "This video is sponsored by Airalo.", addedAt: day)) }
        return video
    }
    private func section(_ id: String, scriptId: String? = nil) -> EditorAgent.Section {
        var section = EditorAgent.Section(id: id, title: id.capitalized, kind: .talking, clipIDs: [])
        section.scripted = scriptId.map { EditorAgent.ScriptedCut(scriptId: $0, scriptSha256: sha) }
        return section
    }
    /// Sections by id; `id*` is read to `script-1`.
    private func session(_ ids: [String]) -> EditorAgent.Session {
        var session = EditorAgent.Session()
        session.sections = ids.map { $0.hasSuffix("*") ? section(String($0.dropLast()), scriptId: "script-1") : section($0) }
        return session
    }
    private func reconcile(_ video: VideoProject, _ sections: [String], vanished: VideoVanishedBlocks = .markMissing,
                           _ prefix: String = "s") throws -> VideoReconciliation {
        try video.reconciling(shootId: shootA, session: session(sections), cut: nil, vanished: vanished, makeID: ids(prefix))
    }
    /// Each block as the board reads it: an on-camera section's id, `read:<section>` for a sponsor
    /// read, missing ones in brackets, other blocks by type.
    private func board(_ video: VideoProject) -> [String] {
        video.segments.map { segment in
            if let block = segment.content.onCamera { return block.missing ? "(\(block.sceneId))" : block.sceneId }
            if let camera = segment.content.camera { return camera.missing ? "(read:\(camera.sectionId))" : "read:\(camera.sectionId)" }
            return segment.type.rawValue
        }
    }

    // MARK: The section

    /// A section as `editor-session.json` held it before sponsor reads.
    private let oldSectionJSON = """
    {"id":"food","title":"Food review","purpose":"The meal","briefPoint":"","kind":"talking","clipIDs":["c1"],\
    "estimatedSeconds":90,"note":"","status":"kept","log":["Cut."],"cutBy":"Claude Code · opus"}
    """

    func testAnOlderSectionDecodesUnchangedAndAnUnscriptedOneWritesNoNewKey() throws {
        let section = try JSONDecoder().decode(EditorAgent.Section.self, from: Data(oldSectionJSON.utf8))
        XCTAssertNil(section.scripted)
        XCTAssertEqual(section.kind, .talking); XCTAssertEqual(section.status, .kept); XCTAssertEqual(section.cutBy, "Claude Code · opus")
        let written = String(decoding: try JSONEncoder().encode(section), as: UTF8.self)
        XCTAssertFalse(written.contains("scripted"), "a section with no script writes what an older CutGood wrote")
        XCTAssertEqual(try JSONDecoder().decode(EditorAgent.Section.self, from: Data(written.utf8)), section)
    }

    func testValuesANewerCutGoodAddedReadAsTheStandardOnes() throws {
        let json = """
        {"scriptId":"script-1","scriptSha256":"\(sha)","adherence":"verbatim","pacing":"hyper",\
        "flags":[{"kind":"mispronounced","line":"Airalo.","said":"Aloha","detail":"?"}]}
        """
        let read = try JSONDecoder().decode(EditorAgent.ScriptedCut.self, from: Data(json.utf8))
        XCTAssertEqual(read.adherence, .strict); XCTAssertEqual(read.pacing, .natural)
        XCTAssertEqual(read.flags?.first?.kind, .unclear)
        XCTAssertNil(read.flags?.first?.wordID)
    }

    // MARK: The block

    func testAnOlderScriptedBlockDecodesWithoutCamera() throws {
        let old = #"{"scriptId":"script-1","recordings":[],"overlay":false}"#
        let content = try JSONDecoder().decode(ScriptedSegmentContent.self, from: Data(old.utf8))
        XCTAssertNil(content.camera); XCTAssertFalse(content.overlay)
        XCTAssertEqual(content, ScriptedSegmentContent(scriptId: "script-1", overlay: false))
        let camera = try JSONDecoder().decode(ScriptedSegmentContent.CameraTakes.self,
                                              from: Data(#"{"shootId":"\#(shootA.uuidString)","sectionId":"sponsor"}"#.utf8))
        XCTAssertEqual(camera, .init(shootId: shootA, sectionId: "sponsor", missing: false))
    }

    // MARK: Reconciling

    func testAScriptedSectionBecomesASponsorReadAndNeverAnOnCameraBlock() throws {
        let result = try reconcile(try video(footage: [shootA], scripts: ["script-1"]), ["arrival", "sponsor*", "food"])
        XCTAssertEqual(board(result.video), ["arrival", "read:sponsor", "food"])
        XCTAssertEqual(result.addedSegmentIds, ["s1", "s2", "s3"])
        let read = try XCTUnwrap(result.video.segment("s2"))
        XCTAssertEqual(read.type, .scriptedCamera); XCTAssertEqual(read.title, "Sponsor")
        XCTAssertEqual(read.content.scripted, ScriptedSegmentContent(scriptId: "script-1", overlay: false, camera: .init(shootId: shootA, sectionId: "sponsor")))
        XCTAssertFalse(result.video.segments.contains { $0.content.onCamera?.sceneId == "sponsor" })
        XCTAssertEqual(try reconcile(result.video, ["arrival", "sponsor*", "food"], "x").video, result.video, "running it again changes nothing")

        // A video without the script still gets the block, waiting for its script.
        let noScript = try reconcile(try video(footage: [shootA]), ["sponsor*"])
        XCTAssertNil(noScript.video.segments[0].content.scripted?.scriptId)
        XCTAssertEqual(noScript.video.segments[0].content.camera?.sectionId, "sponsor")

        let scenes = VideoCutScene.scenes(in: session(["arrival", "sponsor*"]), cut: nil)
        XCTAssertEqual(scenes.map(\.scripted), [false, true]); XCTAssertEqual(scenes.map(\.scriptId), [nil, "script-1"])
    }

    // MARK: The cut across takes

    /// The three lines of the read, three words each.
    private let lines = [["Airalo", "keeps", "you"], ["connected", "in", "200"], ["countries", "worldwide", "today."]]
}
