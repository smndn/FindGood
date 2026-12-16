import XCTest
import Foundation
@testable import CutGoodCore

final class VideoProjectTests: XCTestCase {
    private let shootA = UUID(uuidString: "6F1C2B8E-0000-4000-8000-00000000000A")!
    private let shootB = UUID(uuidString: "6F1C2B8E-0000-4000-8000-00000000000B")!
    private let day = Date(timeIntervalSinceReferenceDate: 780_000_000)

    // MARK: Helpers

    /// A take of a cut. Scenes are what matter to the board, so takes need no placements.
    private func take(_ id: String, group: String? = nil, scene: String? = nil, title: String? = nil, preferred: Bool = false) -> CutSegment {
        CutSegment(id: id, title: title ?? scene ?? id.capitalized, takeGroupID: group, sceneTitle: group == nil ? nil : (scene ?? group!.capitalized),
                   isPreferredTake: preferred)
    }
    private func cut(_ takes: [CutSegment], id: String = "cut-1") -> CutAssembly { CutAssembly(id: id, segments: takes) }
    private func shoot(_ id: UUID, _ name: String) -> Shoot {
        Shoot(shootId: id, name: name, root: ShootRoot(volumeUUID: "0A1B2C3D-0000-4000-8000-000000000000", volumeName: "Absent SSD", rootPathHint: "/Volumes/Absent SSD/\(name)"),
              thresholdsVersion: ShootStore.defaultThresholdsVersion)
    }
    private func source(_ id: UUID, _ name: String) -> VideoFootageSource { VideoFootageSource(shoot: shoot(id, name), addedAt: day) }
    private func video(footage: [UUID] = []) throws -> VideoProject {
        var video = VideoProject(id: "video-1", name: "Iceland", createdAt: day, modifiedAt: day)
        for (n, id) in footage.enumerated() { video = try video.attachingFootage(source(id, "Shoot \(n + 1)")) }
        return video
    }
    private func ids(_ prefix: String) -> () -> String { var n = 0; return { n += 1; return "\(prefix)\(n)" } }
    private func titles(_ video: VideoProject) -> [String] { video.segments.map(\.title) }
    private func scenes(_ video: VideoProject) -> [String] { video.segments.map { $0.content.onCamera.map { $0.missing ? "(\($0.sceneId))" : $0.sceneId } ?? $0.type.rawValue } }
    private func encode(_ video: VideoProject) throws -> String { String(decoding: try VideoProjectStore.encoder().encode(video), as: UTF8.self) }
    private func decode(_ json: String) throws -> VideoProject { try JSONDecoder().decode(VideoProject.self, from: Data(json.utf8)) }
    private func assertInvalid(_ video: VideoProject, _ message: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertThrowsError(try video.validate(), file: file, line: line) { error in
            XCTAssertTrue(error.localizedDescription.contains(message), "“\(error.localizedDescription)” should mention “\(message)”", file: file, line: line)
        }
    }

    // MARK: The format

    private var goldenVideo: VideoProject {
        VideoProject(
            id: "video-iceland", name: "Iceland by night train", format: .youTube, revision: 3,
            createdAt: day, modifiedAt: day.addingTimeInterval(600), modifiedBy: "Studio Mac",
            footage: [VideoFootageSource(shootId: shootA, name: "Iceland", root: ShootRoot(volumeUUID: "0A1B2C3D-0000-4000-8000-000000000000", volumeName: "Trip SSD",
                                                                                           rootPathHint: "/Volumes/Trip SSD/Iceland"), cutId: "cut-1", addedAt: day)],
            segments: [
                VideoSegment(id: "seg-arrival", title: "Arrival", content: .onCamera(OnCameraSegmentContent(
                    shootId: shootA, kind: .section, cutId: "cut-1", sceneId: "7C4B0D1E-5A7F-4C2B-9E61-0B8D2F3A4C5D", sceneTitle: "Arrival", takeIds: ["take-1", "take-2"]))),
                VideoSegment(id: "seg-why", title: "Why night trains", content: .voiceover(ScriptedSegmentContent(
                    scriptId: "script-why", recordings: [VideoRecording(id: "rec-1", relativePath: "recordings/Why night trains 1.cutgood", addedAt: day)], overlay: true))),
                VideoSegment(id: "seg-sponsor", title: "Sponsor", content: .scriptedCamera(ScriptedSegmentContent(scriptId: "script-sponsor", overlay: false))),
                VideoSegment(id: "seg-montage", title: "Montage", content: .montage(MontageSegmentContent())),
            ],
            scripts: [
                VideoScript(id: "script-why", title: "Why night trains", text: "Nobody takes the night train any more.", source: .pasted, addedAt: day),
                VideoScript(id: "script-sponsor", title: "Sponsor", text: "This video is sponsored by…",
                            source: .goodJunk(productionId: "prod-1", segmentId: "gj-seg-3", version: 2), addedAt: day),
            ],
            production: VideoProductionLink(productionId: "prod-1", organizationId: "org-1", title: "Iceland"),
            project: ShootProjectLink(organizationId: "org-1", projectId: "proj-1", name: "Travel"))
    }

    /// `cutgood.video.v1` as written. A change here is a format change: bump the schema or keep it readable.
    private let goldenJSON = """
    {
      "createdAt" : 780000000,
      "footage" : [
        {
          "addedAt" : 780000000,
          "cutId" : "cut-1",
          "name" : "Iceland",
          "root" : {
            "rootPathHint" : "/Volumes/Trip SSD/Iceland",
            "volumeName" : "Trip SSD",
            "volumeUUID" : "0A1B2C3D-0000-4000-8000-000000000000"
          },
          "shootId" : "6F1C2B8E-0000-4000-8000-00000000000A"
        }
      ],
      "format" : {
        "aspectHeight" : 9,
        "aspectWidth" : 16,
        "name" : "YouTube"
      },
      "id" : "video-iceland",
      "modifiedAt" : 780000600,
      "modifiedBy" : "Studio Mac",
      "name" : "Iceland by night train",
      "production" : {
        "organizationId" : "org-1",
        "productionId" : "prod-1",
        "title" : "Iceland"
      },
      "project" : {
        "name" : "Travel",
        "organizationId" : "org-1",
        "projectId" : "proj-1"
      },
      "revision" : 3,
      "schemaVersion" : "cutgood.video.v1",
      "scripts" : [
        {
          "addedAt" : 780000000,
          "id" : "script-why",
          "source" : {
            "kind" : "pasted"
          },
          "text" : "Nobody takes the night train any more.",
          "title" : "Why night trains"
        },
        {
          "addedAt" : 780000000,
          "id" : "script-sponsor",
          "source" : {
            "kind" : "goodJunk",
            "productionId" : "prod-1",
            "segmentId" : "gj-seg-3",
            "version" : 2
          },
          "text" : "This video is sponsored by…",
          "title" : "Sponsor"
        }
      ],
      "segments" : [
        {
          "content" : {
            "cutId" : "cut-1",
            "kind" : "section",
            "missing" : false,
            "sceneId" : "7C4B0D1E-5A7F-4C2B-9E61-0B8D2F3A4C5D",
            "sceneTitle" : "Arrival",
            "shootId" : "6F1C2B8E-0000-4000-8000-00000000000A",
            "takeIds" : [
              "take-1",
              "take-2"
            ]
          },
          "id" : "seg-arrival",
          "title" : "Arrival",
          "type" : "onCamera"
        },
        {
          "content" : {
            "overlay" : true,
            "recordings" : [
              {
                "addedAt" : 780000000,
                "id" : "rec-1",
                "relativePath" : "recordings/Why night trains 1.cutgood"
              }
            ],
            "scriptId" : "script-why"
          },
          "id" : "seg-why",
          "title" : "Why night trains",
          "type" : "voiceover"
        },
        {
          "content" : {
            "overlay" : false,
            "recordings" : [

            ],
            "scriptId" : "script-sponsor"
          },
          "id" : "seg-sponsor",
          "title" : "Sponsor",
          "type" : "scriptedCamera"
        },
        {
          "content" : {

          },
          "id" : "seg-montage",
          "title" : "Montage",
          "type" : "montage"
        }
      ]
    }
    """

    func testGoldenManifestIsTheFormat() throws {
        XCTAssertEqual(try encode(goldenVideo), goldenJSON)
        XCTAssertEqual(try decode(goldenJSON), goldenVideo)
        XCTAssertEqual(goldenVideo.segments.map(\.type), [.onCamera, .voiceover, .scriptedCamera, .montage])
    }

    func testRoundTripKeepsEveryField() throws {
        var video = goldenVideo
        video.footage[0].root.rootBookmark = Data([1, 2, 3])
        video.modifiedAt = Date(timeIntervalSinceReferenceDate: 780_000_000.123_456)
        video.segments[1].content = .voiceover(ScriptedSegmentContent(scriptId: "script-why", overlay: false, beatSheetId: "beats-1", placementId: "place-1"))
        video.segments[0].content = .onCamera(OnCameraSegmentContent(shootId: shootA, kind: .section, cutId: nil, sceneId: "arrival", sceneTitle: "Arrival", takeIds: [], missing: true))
        XCTAssertEqual(try decode(try encode(video)), video)
        // Optional keys may be absent in older or hand-written files.
        let minimal = try decode(#"{"schemaVersion":"cutgood.video.v1","id":"v","name":"Bare","revision":0,"createdAt":0,"modifiedAt":0,"format":{"name":"YouTube","aspectWidth":16,"aspectHeight":9}}"#)
        XCTAssertEqual(minimal.segments, []); XCTAssertEqual(minimal.scripts, []); XCTAssertEqual(minimal.footage, [])
        XCTAssertNil(minimal.production); XCTAssertNil(minimal.project)
    }

    func testBlocksWrittenBeforeSectionsDecodeAsScenes() throws {
        // The on-camera content e04837c wrote: no `kind`, a required `cutId`.
        let old = #"{"schemaVersion":"cutgood.video.v1","id":"v","name":"Old","revision":1,"createdAt":0,"modifiedAt":0,"format":{"name":"YouTube","aspectWidth":16,"aspectHeight":9},"footage":[{"shootId":"6F1C2B8E-0000-4000-8000-00000000000A","name":"Iceland","root":{"rootPathHint":"/Volumes/SSD/Iceland"},"cutId":"cut-1","addedAt":0}],"segments":[{"id":"b","type":"onCamera","title":"Arrival","content":{"shootId":"6F1C2B8E-0000-4000-8000-00000000000A","cutId":"cut-1","sceneId":"g1","sceneTitle":"Arrival","takeIds":["t1"],"missing":false}}]}"#
        let video = try decode(old)
        XCTAssertEqual(video.segments[0].content.onCamera, OnCameraSegmentContent(shootId: shootA, kind: .scene, cutId: "cut-1", sceneId: "g1", sceneTitle: "Arrival", takeIds: ["t1"]))
        var v = video
        v.segments[0].content = .onCamera(OnCameraSegmentContent(shootId: shootA, kind: .scene, cutId: nil, sceneId: "g1", sceneTitle: "", takeIds: []))
        assertInvalid(v, "needs its cut")
        v.segments[0].content = .onCamera(OnCameraSegmentContent(shootId: shootA, kind: .section, cutId: nil, sceneId: "g1", sceneTitle: "", takeIds: []))
        XCTAssertNoThrow(try v.validate(), "a section needs no cut")
    }

    func testNewerSchemaAndBadTypesAreRefused() {
        let newer = #"{"schemaVersion":"cutgood.video.v2","id":"v","name":"New","revision":0,"createdAt":0,"modifiedAt":0,"format":{"name":"YouTube","aspectWidth":16,"aspectHeight":9}}"#
        XCTAssertThrowsError(try decode(newer)) { XCTAssertTrue($0.localizedDescription.contains("newer CutGood")) }
        let badKnown = #"{"schemaVersion":"cutgood.video.v1","id":"v","name":"x","revision":0,"createdAt":0,"modifiedAt":0,"format":{"name":"YouTube","aspectWidth":16,"aspectHeight":9},"segments":[{"id":"s","type":"voiceover","title":"VO","content":{"nonsense":1}}]}"#
        XCTAssertThrowsError(try decode(badKnown), "a known type must decode its content")
        let badType = #"{"schemaVersion":"cutgood.video.v1","id":"v","name":"x","revision":0,"createdAt":0,"modifiedAt":0,"format":{"name":"YouTube","aspectWidth":16,"aspectHeight":9},"segments":[{"id":"s","type":"../x","title":"?"}]}"#
        XCTAssertThrowsError(try decode(badType))
        let futureSource = #"{"schemaVersion":"cutgood.video.v1","id":"v","name":"x","revision":0,"createdAt":0,"modifiedAt":0,"format":{"name":"YouTube","aspectWidth":16,"aspectHeight":9},"scripts":[{"id":"s","title":"t","text":"","addedAt":0,"source":{"kind":"email"}}]}"#
        XCTAssertThrowsError(try decode(futureSource))
    }

    func testValidation() throws {
        XCTAssertNoThrow(try goldenVideo.validate())
        var v = goldenVideo; v.id = "../escape"; assertInvalid(v, "video id")
        v = goldenVideo; v.name = "  "; assertInvalid(v, "Name the video")
        v = goldenVideo; v.name = String(repeating: "x", count: 201); assertInvalid(v, "Name the video")
        v = goldenVideo; v.revision = -1; assertInvalid(v, "revision")
        v = goldenVideo; v.format.aspectHeight = 0; assertInvalid(v, "aspect ratio")
        v = goldenVideo; v.format.name = ""; assertInvalid(v, "video type")
        v = goldenVideo; v.segments.append(v.segments[1]); assertInvalid(v, "Duplicate segment ids")
        v = goldenVideo; v.segments[3].title = ""; assertInvalid(v, "Name the segment")
        v = goldenVideo; v.scripts.append(v.scripts[0]); assertInvalid(v, "Duplicate script ids")
        v = goldenVideo; v.scripts[0].text = String(repeating: "x", count: VideoScript.textLimit + 1); assertInvalid(v, "limited")
        v = goldenVideo; v.scripts[1].source = .goodJunk(productionId: "prod-1", segmentId: "s", version: 0); assertInvalid(v, "Good Junk")
        v = goldenVideo; v.footage.append(v.footage[0]); assertInvalid(v, "Duplicate footage")
        v = goldenVideo; v.footage = []; assertInvalid(v, "not attached")
        v = goldenVideo; v.scripts.removeAll { $0.id == "script-why" }; assertInvalid(v, "script that is not attached")
        v = goldenVideo
        var twin = v.segments[0]; twin.id = "seg-twin"; v.segments.append(twin); assertInvalid(v, "on the board twice")
        v = goldenVideo
        v.segments[1].content = .voiceover(ScriptedSegmentContent(scriptId: nil, recordings: [VideoRecording(id: "r", relativePath: "../Desktop/a.wav")], overlay: true))
        assertInvalid(v, "recordings folder")
        v.segments[1].content = .voiceover(ScriptedSegmentContent(recordings: [VideoRecording(id: "r", relativePath: "recordings/")], overlay: true))
        assertInvalid(v, "recordings folder")
        v.segments[1].content = .voiceover(ScriptedSegmentContent(recordings: [VideoRecording(id: "r", relativePath: "recordings/a.wav")], overlay: true))
        v.segments[2].content = .scriptedCamera(ScriptedSegmentContent(recordings: [VideoRecording(id: "r", relativePath: "recordings/b.wav")], overlay: false))
        assertInvalid(v, "Duplicate recording ids")
        v = goldenVideo; v.production = VideoProductionLink(productionId: "", organizationId: "o", title: ""); assertInvalid(v, "linked production")
        v = goldenVideo; v.project = ShootProjectLink(organizationId: "", projectId: "p", name: ""); assertInvalid(v, "linked project")
        v = goldenVideo
        v.segments = (0...VideoProject.segmentLimit).map { VideoSegment.montage(id: "m\($0)") }
        assertInvalid(v, "segments in a video")
        v = goldenVideo; v.segments = []
        v.scripts = (0...VideoProject.scriptLimit).map { VideoScript(id: "s\($0)", title: "S", text: "") }
        assertInvalid(v, "scripts in a video")
        // Validation runs on decode, so a damaged file never opens as a valid video.
        XCTAssertThrowsError(try decode(goldenJSON.replacingOccurrences(of: #""scriptId" : "script-why""#, with: #""scriptId" : "script-gone""#)))
    }

    // MARK: Operations

    // MARK: Reconciling with a cut

    func testScenesGroupTakesAsTheCutTabDoes() {
        let scenes = VideoCutScene.scenes(in: cut([
            take("t1", group: "g-hotel", scene: "Hotel"), take("solo", title: "Walk"), take("t2", group: "g-hotel", scene: "Hotel", preferred: true),
            take("t3", group: "g-dinner", scene: "Dinner"),
        ]))
        XCTAssertEqual(scenes.map(\.id), ["g-hotel", "solo", "g-dinner"], "ordered by first appearance, keyed takeGroupID ?? id")
        XCTAssertEqual(scenes.map(\.title), ["Hotel", "Walk", "Dinner"])
        XCTAssertEqual(scenes[0].takeIds, ["t1", "t2"])
        XCTAssertEqual(scenes.map(\.kind), [.scene, .scene, .scene])
    }

    // MARK: Sections of the editor's outline

    private func section(_ id: String, _ title: String? = nil, status: EditorAgent.SectionStatus = .proposed) -> EditorAgent.Section {
        var section = EditorAgent.Section(id: id, title: title ?? id.capitalized, kind: .talking, clipIDs: [])
        section.status = status
        return section
    }
    private func session(_ ids: [String], cutId: String? = nil) -> EditorAgent.Session {
        var session = EditorAgent.Session(); session.sections = ids.map { section($0) }; session.cutId = cutId
        return session
    }
    /// A take of part `part` of a section, stamped as `EditorAgent.assemble` stamps it.
    private func part(_ id: String, section: String, part: String = "p1", index: Int = 0) -> CutSegment {
        CutSegment(id: id, title: "\(section.capitalized) · Take 1", takeGroupID: EditorAgent.partGroup(section: section, part: part),
                   sceneTitle: self.section(section).label(index))
    }
    private func outline(_ video: VideoProject, _ sections: [String], cut: CutAssembly? = nil, vanished: VideoVanishedBlocks = .markMissing,
                         shoot: UUID? = nil, _ prefix: String = "s") throws -> VideoReconciliation {
        try video.reconciling(shootId: shoot ?? shootA, session: session(sections, cutId: cut?.id), cut: cut, vanished: vanished, makeID: ids(prefix))
    }

    func testScenesFromAnOutlineAndFromASectionsCut() {
        var session = session(["food", "hotel", "walk"])
        session.sections[0].title = "Food review"
        let cut = cut([part("f1a", section: "food"), part("f1b", section: "food"), part("f2", section: "food", part: "p2"),
                       part("w1", section: "walk", index: 2), take("loose", title: "Loose end"),
                       CutSegment(id: "old", title: "Old", takeGroupID: "section-hotel", sceneTitle: "02 Hotel")])
        let fromOutline = VideoCutScene.scenes(in: session, cut: cut)
        XCTAssertEqual(fromOutline.map(\.id), ["food", "hotel", "walk"], "outline order, uncut sections included")
        XCTAssertEqual(fromOutline.map(\.title), ["Food review", "Hotel", "Walk"], "the section's own title, not its numbered label")
        XCTAssertEqual(fromOutline.map(\.takeIds), [["f1a", "f1b", "f2"], ["old"], ["w1"]], "every part of the section, and the older one-group form")
        XCTAssertTrue(fromOutline.allSatisfy { $0.kind == .section })
        XCTAssertEqual(VideoCutScene.scenes(in: session, cut: nil).map(\.takeIds), [[], [], []])

        let fromCut = VideoCutScene.scenes(in: cut)
        XCTAssertEqual(fromCut.map(\.id), ["food", "walk", "loose", "hotel"])
        XCTAssertEqual(fromCut.map(\.kind), [.section, .section, .scene, .section])
        XCTAssertEqual(fromCut.map(\.title), ["Food", "Walk", "Loose end", "Hotel"], "the number of the label is taken off")
        XCTAssertEqual(fromCut[0].takeIds, ["f1a", "f1b", "f2"], "a section's parts are one scene")
        XCTAssertEqual(VideoCutScene.unnumbered("03 Food review"), "Food review")
        XCTAssertEqual(VideoCutScene.unnumbered("100 Last"), "Last")
        XCTAssertEqual(VideoCutScene.unnumbered("7 Wonders"), "7 Wonders")
        XCTAssertEqual(VideoCutScene.unnumbered("03 "), "03 ")
    }

    func testAnUncutOutlineBecomesBlocks() throws {
        let result = try outline(try video(footage: [shootA]), ["food", "hotel", "walk"])
        XCTAssertEqual(titles(result.video), ["Food", "Hotel", "Walk"])
        XCTAssertEqual(result.video.segments[0].content.onCamera,
                       OnCameraSegmentContent(shootId: shootA, kind: .section, cutId: nil, sceneId: "food", sceneTitle: "Food", takeIds: []))
        XCTAssertNil(result.video.footageSource(shootA)?.cutId, "no cut yet")
        XCTAssertEqual(try decode(try encode(result.video)), result.video)
    }

    func testMergingASectionIntoTheOneBefore() throws {
        // `mergeWithPrevious` keeps the earlier section's id, sends it back to proposed and drops the
        // later one; the sections cut loses the merged section's parts until it is cut again.
        let before = cut([part("a1", section: "a"), part("b1", section: "b", index: 1), part("c1", section: "c", index: 2)], id: "cut-s")
        let video = try outline(try video(footage: [shootA]), ["a", "b", "c"], cut: before).video
        let after = cut([part("c1", section: "c", index: 1)], id: "cut-s")
        let result = try outline(video, ["a", "c"], cut: after, vanished: .remove, "x")
        XCTAssertEqual(scenes(result.video), ["a", "c"])
        XCTAssertEqual(result.removedSegmentIds, ["s2"])
        XCTAssertEqual(result.video.segment("s1")?.content.onCamera?.takeIds, [], "the merged section waits to be cut again, in place")
        XCTAssertFalse(result.video.segment("s1")!.content.onCamera!.missing)
    }
}

final class VideoProjectStoreTests: XCTestCase {
    private var base: URL!
    private var store: VideoProjectStore!

    override func setUpWithError() throws {
        base = FileManager.default.temporaryDirectory.appendingPathComponent("cutgood-videostore-\(UUID().uuidString)", isDirectory: true)
        store = VideoProjectStore(root: VideoProjectStore.root(besideTakeLibrary: base.appendingPathComponent("CutGood/Projects", isDirectory: true)))
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: base) }

    func testVideosLiveBesideTheTakeLibrary() {
        XCTAssertEqual(store.root.path, base.appendingPathComponent("CutGood/Videos").path)
        XCTAssertEqual(VideoProjectStore.packageName(for: "a/b:c"), "a-b-c.cutgoodvideo")
        XCTAssertEqual(VideoProjectStore.packageName(for: "..hidden"), "hidden.cutgoodvideo")
        XCTAssertEqual(VideoProjectStore.packageName(for: " "), "Video.cutgoodvideo")
        XCTAssertEqual(store.list(), VideoScan(), "listing a library that does not exist yet is empty")
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.root.path), "and writes nothing")
    }

    func testListScansThePackages() throws {
        let b = try store.create(name: "Bravo"), a = try store.create(name: "alpha")
        try FileManager.default.createDirectory(at: store.root.appendingPathComponent("Broken.cutgoodvideo"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: store.root.appendingPathComponent("Not a video"), withIntermediateDirectories: true)
        let newer = store.root.appendingPathComponent("Future.cutgoodvideo")
        try FileManager.default.createDirectory(at: newer, withIntermediateDirectories: true)
        try Data(#"{"schemaVersion":"cutgood.video.v2"}"#.utf8).write(to: newer.appendingPathComponent("video.json"))
        try FileManager.default.copyItem(at: b.package, to: store.root.appendingPathComponent("Bravo copy.cutgoodvideo"))

        let scan = store.list()
        XCTAssertEqual(scan.entries.map(\.video.name), ["alpha", "Bravo"], "a Finder copy is listed once")
        XCTAssertEqual(scan.entries.first?.package, a.package)
        XCTAssertEqual(scan.issues.map(\.package.lastPathComponent).filter { !$0.hasPrefix("Bravo") }, ["Broken.cutgoodvideo", "Future.cutgoodvideo"])
        XCTAssertEqual(scan.issues.first { $0.package.lastPathComponent == "Future.cutgoodvideo" }?.message.contains("newer CutGood"), true)
        let copies = scan.issues.filter { $0.package.lastPathComponent.hasPrefix("Bravo") }
        XCTAssertEqual(copies.count, 1)
        XCTAssertEqual(copies.first?.message.contains("A copy of the video"), true)
        XCTAssertEqual(Set([copies.first?.package, scan.entries.last?.package]), Set([b.package, store.root.appendingPathComponent("Bravo copy.cutgoodvideo", isDirectory: true)]))
        XCTAssertEqual(scan.entry(id: a.video.id)?.package, a.package)
        let limited = store.list(limit: 1)
        XCTAssertTrue(limited.truncated)
        XCTAssertEqual(limited.entries.count + limited.issues.count, 1)
    }
}
