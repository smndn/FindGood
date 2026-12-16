import CoreGraphics
import XCTest
@testable import CutGoodCore

/// CutGood's side of FindGood's shot index (docs/SHOT_LANGUAGE.md): the shared names, a shot's crop as it travels
/// from an option to the timeline and to Final Cut, indexed shots read from a sidecar, and the shot rule.
final class ShotIndexCoreTests: XCTestCase {
    // MARK: Names

    func testNamesSpellOneWayAndKnowTheirFamilies() {
        let names = ShotNames.standard()
        XCTAssertEqual(names.canonical("aircraft", "787 Dreamliner").name, "Boeing 787")
        XCTAssertEqual(names.canonical("aircraft", "boeing 787-9").name, "Boeing 787-9")
        XCTAssertEqual(names.canonical("airline", "AIX").name, "Air India Express")
        XCTAssertEqual(names.canonical("airline", "Air India").name, "Air India", "Air India is not Air India Express")
        XCTAssertEqual(names.canonical("aircraft", "Qantas Boeing 787-9 at Perth").name, "Boeing 787-9", "the longest known name inside")
        XCTAssertFalse(names.canonical("airline", "Zed Air").known)
        // A beat asking for the family takes a variant; one asking for a variant doesn't take an unmarked family.
        XCTAssertTrue(names.answers(asked: "Boeing 787", shown: "Boeing 787-9", type: "aircraft"))
        XCTAssertFalse(names.answers(asked: "Boeing 787-9", shown: "Boeing 787", type: "aircraft"))
        XCTAssertTrue(names.answers(asked: "A320 family", shown: "A321neo", type: "aircraft"))
    }

    func testSearchWordsReachRelatedNames() {
        let names = ShotNames.standard()
        // The test's miss: "Pan Am's flying boats" found 1 of 28 Boeing 314 shots.
        XCTAssertTrue(names.searchWords(type: "aircraft", name: "Boeing 314 Clipper").contains("Pan Am"))
        XCTAssertTrue(names.searchWords(type: "airline", name: "Pan Am").contains("Boeing 314 Clipper"), "an airline finds the types it flew")
        XCTAssertTrue(names.searchWords(type: "aircraft", name: "Boeing 787-9").contains("Boeing 787"))
        XCTAssertFalse(names.promptList("airline").isEmpty)
        XCTAssertTrue(names.promptList("airline").contains("Air India (liveries:"))
    }

    // MARK: Beats asking in the shot language

    func testTheAskTravelsToFindGoodInTheBeatsMeta() throws {
        var beat = Beat(id: "B001", line: 1, words: "Air India Express unveiled its new look.", see: "AIX jet", want: .video)
        beat.ask = ShotAsk(subjects: [.init(type: "airline", name: "Air India Express", variant: "2023 livery")], views: ["aircraft-ground"])
        let sheet = BeatSheet(beats: [beat], script: "Air India Express unveiled its new look.")
        // Good Junk keeps only its own top-level beat fields, and `meta` as it is.
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: sheet.contractJSON()) as? [String: Any])
        var beats = try XCTUnwrap(json["beats"] as? [[String: Any]])
        XCTAssertNotNil((beats[0]["meta"] as? [String: Any])?["ask"])
        beats[0]["ask"] = nil
        json["beats"] = beats
        let back = try BeatSheet.fromContract(JSONSerialization.data(withJSONObject: json))
        XCTAssertEqual(back.beats.first?.ask, beat.ask)
    }

    // MARK: Crops

    func testACropTravelsAsFindGoodSendsIt() throws {
        XCTAssertEqual(OverlayCrop(meta: "0.05 0.0 0.8 0.78"), OverlayCrop(x: 0.05, y: 0, w: 0.8, h: 0.78))
        XCTAssertNil(OverlayCrop(meta: "0.5 0.5 0.9 0.9"), "runs off the frame")
        XCTAssertNil(OverlayCrop(meta: "0 0 0.1 0.5"), "too little left")
        XCTAssertNil(OverlayCrop(meta: "junk"))
        let json = #"{"shot":"s7w2","crop":"0.050 0.000 0.800 0.780","publisher":"Air India"}"#
        let meta = try JSONDecoder().decode(GJResultMeta.self, from: Data(json.utf8))
        XCTAssertEqual(meta.shot, "s7w2")
        XCTAssertEqual(meta.crop, OverlayCrop(x: 0.05, y: 0, w: 0.8, h: 0.78))
        // Saved and read again (overlay.json keeps the results) without losing it.
        let again = try JSONDecoder().decode(GJResultMeta.self, from: JSONEncoder().encode(meta))
        XCTAssertEqual(again, meta)
        let whole = try JSONDecoder().decode(GJResultMeta.self, from: Data(#"{"crop":"0 0 1 1"}"#.utf8))
        XCTAssertNil(whole.crop, "the whole picture is no crop")
    }

    func testAnOptionsCropReachesTheTimelineAndTheFinalCutPick() {
        let result = GJHuntResult(id: "r1", beat_id: "B1", clip_id: "fg1-a", media: "video", moments: [GJMoment(start: 12.4, end: 17.9)],
                                  meta: GJResultMeta(shot: "s3", crop: OverlayCrop(x: 0, y: 0, w: 1, h: 0.78)))
        let found = OverlayEditSeed.found(result)
        XCTAssertEqual(found.found.crop, OverlayCrop(x: 0, y: 0, w: 1, h: 0.78))
        XCTAssertEqual(found.found.shotId, "s3")
        XCTAssertEqual(found.sourceStart, 12.4)
        let placed = found.found.placed(sourceStart: 12.4)
        XCTAssertEqual(placed.crop, found.found.crop)
        XCTAssertEqual(OverlayEditSeed.found(placed).crop, found.found.crop)
        // A still never takes a crop.
        let still = GJHuntResult(id: "r2", beat_id: "B1", clip_id: "fg1-b", media: "still", meta: GJResultMeta(shot: "s1", crop: OverlayCrop(x: 0, y: 0, w: 1, h: 0.5)))
        XCTAssertNil(OverlayEditSeed.found(still).found.crop)
    }

    func testTheCropInFinalCutIsATrimThatFillsItsFit() throws {
        // Captions in the bottom 22 % of a 1920×1080 clip, at the standard size in a 1920×1080 project.
        let crop = try XCTUnwrap(OverlayCrop(x: 0, y: 0, w: 1, h: 0.78))
        let t = try XCTUnwrap(crop.transform(picture: CGSize(width: 1920, height: 1080), canvas: CGSize(width: 1920, height: 1080), scale: 0.85))
        // The bottom 22 % hidden, in hundredths of the picture's height.
        XCTAssertEqual(t.trim?.bottom, "22")
        XCTAssertEqual(t.trim?.top, "0")
        // The 1920×842 that's left is fitted to the width at 85 %: 1920 × 0.85 = 1632 wide, so scale 0.85.
        XCTAssertEqual(t.scale, "0.85")
        // Its centre was 9.9 % of the height above the frame's centre; moved back down, scaled.
        let position = try XCTUnwrap(t.position).split(separator: " ").compactMap { Double($0) }
        XCTAssertEqual(position[0], 0, accuracy: 0.01)
        XCTAssertEqual(position[1], -11 * 0.85, accuracy: 0.05)
        XCTAssertNil(OverlayCrop(x: 0, y: 0, w: 1, h: 1)!.transform(picture: CGSize(width: 1920, height: 1080), canvas: CGSize(width: 1920, height: 1080), scale: 0.85))
    }

    // MARK: Several shots of one video for a beat

    // MARK: Indexed shots in a sidecar

    func testQuickFindTakesThePaintedCopyWhenItIsThere() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("shots-clean-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Found/p"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let shot: [String: Any] = ["id": "s1", "start": 0.0, "end": 6.0, "flags": [], "use": "broll",
                                   "framing": ["any": ["rect": ["x": 0.0, "y": 0.0, "w": 0.86, "h": 1.0], "aspect": 1.5, "keeps": 0.86],
                                               "clean": ["rect": ["x": 0.0, "y": 0.0, "w": 1.0, "h": 1.0], "aspect": 1.78, "keeps": 1.0], "paintOut": true],
                                   "about": ["description": "a plane"]]
        let sidecar: [String: Any] = ["id": "fg1-p", "library": ["relativePath": "Found/p/launch.mp4"], "media": ["durationSeconds": 6.0],
                                      "shotIndex": ["described": ["model": "m"], "shots": [shot], "cleaned": ["relativePath": "Found/p/launch.clean.mp4"]]]
        let library = FindGoodLibrary(root: root, kind: "overlay", name: "Overlay")
        let data = try JSONSerialization.data(withJSONObject: sidecar)
        let before = try XCTUnwrap(LibraryClip(sidecar: data, library: library))
        XCTAssertEqual(before.relativePath, "Found/p/launch.mp4", "the copy isn't there: the clip itself, cropped")
        XCTAssertEqual(before.shots.first?.crop, OverlayCrop(x: 0, y: 0, w: 0.86, h: 1))
        FileManager.default.createFile(atPath: root.appendingPathComponent("Found/p/launch.clean.mp4").path, contents: Data([0]))
        let after = try XCTUnwrap(LibraryClip(sidecar: data, library: library))
        XCTAssertEqual(after.relativePath, "Found/p/launch.clean.mp4")
        XCTAssertNil(after.shots.first?.crop, "painted out: the whole picture")
    }

    func testWithoutADescribedIndexTheClassifierShotsStand() throws {
        let sidecar: [String: Any] = [
            "id": "fg1-def", "library": ["relativePath": "a.mp4"], "media": ["durationSeconds": 30.0],
            "classification": ["description": "x", "shots": [["start": 2.0, "end": 9.0, "description": "a plane", "subjects": ["A350"]]]],
            "shotIndex": ["version": 1, "shots": [["id": "s1", "start": 0.0, "end": 30.0, "flags": [], "framing": ["paintOut": false]]]],
        ]
        let clip = try XCTUnwrap(LibraryClip(sidecar: try JSONSerialization.data(withJSONObject: sidecar),
                                             library: FindGoodLibrary(root: URL(fileURLWithPath: "/tmp/lib"), kind: "broll", name: "B")))
        XCTAssertEqual(clip.shots.map(\.start), [2.0])
        XCTAssertNil(clip.shots.first?.id)
    }

    // MARK: The shot rule

    func testOnlyNewBeatsCountShots() throws {
        var state = OverlayState(segmentId: "seg")
        XCTAssertNil(state.countsShots)
        let old = try JSONDecoder().decode(OverlayState.self, from: JSONEncoder().encode(state))
        XCTAssertNil(old.countsShots, "an overlay from before keeps the clip rule")
        state.countsShots = true
        XCTAssertEqual(try JSONDecoder().decode(OverlayState.self, from: JSONEncoder().encode(state)).countsShots, true)
    }
}
