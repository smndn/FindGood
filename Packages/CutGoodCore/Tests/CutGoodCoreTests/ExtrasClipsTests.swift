import AVFoundation
import XCTest
@testable import CutGoodCore

/// A long recording's clips (docs/OWN_MEDIA.md, "Extras"): split from the scene cuts, black left out, long
/// stretches split near every 20 s at the transcript's pauses; FFmpeg's cuts found in a real file; the clips
/// file read back; and Quick Find's clip of the recording carrying each clip as a shot.
final class ExtrasClipsTests: XCTestCase {
    typealias Said = ExtrasClips.Said

    func testCutsMakeTheClipsAndCloseOnesMerge() {
        let scenes = ExtrasClips.split(cuts: [4, 4.8, 12, 25.2, 26], duration: 26.5)
        XCTAssertEqual(scenes.map(\.id), ["x1", "x2", "x3"])
        XCTAssertEqual(scenes.map(\.start), [0, 4, 12], "the cut 0.8 s after 4 merges; the ones hard against the end go")
        XCTAssertEqual(scenes.map(\.end), [4, 12, 26.5])
    }

    func testBlackIsLeftOutAndSlivers() {
        let scenes = ExtrasClips.split(cuts: [10], black: [.init(start: 9.5, end: 10.6), .init(start: 0, end: 0.4)], duration: 20)
        XCTAssertEqual(scenes.count, 2)
        XCTAssertEqual(scenes[0].start, 0.4, accuracy: 0.001)
        XCTAssertEqual(scenes[0].end, 9.5, accuracy: 0.001)
        XCTAssertEqual(scenes[1].start, 10.6, accuracy: 0.001, "the black's piece in the second span starts after it")
        let slivers = ExtrasClips.split(cuts: [], black: [.init(start: 0.5, end: 19.6)], duration: 20)
        XCTAssertTrue(slivers.isEmpty, "pieces under a second are dropped")
    }

    func testALongStretchIsSplitEvenlyWithoutATranscript() {
        let scenes = ExtrasClips.split(cuts: [], duration: 100)
        XCTAssertEqual(scenes.count, 5, "every 20 s")
        XCTAssertEqual(scenes.map(\.start), [0, 20, 40, 60, 80])
        XCTAssertEqual(ExtrasClips.split(cuts: [], duration: 29).count, 1, "30 s or under stays whole")
        XCTAssertEqual(ExtrasClips.split(cuts: [], duration: 35).map(\.end), [17.5, 35], "just over 30 s: two halves")
    }

    func testALongStretchIsSplitAtThePausesNearestEveryTwentySeconds() {
        // Talk with a pause at 23 s (near 20) and 38.5 s (near 40); none near 60.
        let transcript = [Said(start: 0.5, end: 22.6, text: "We came in over the harbour"),
                          Said(start: 23.4, end: 38.2, text: "and the old terminal is still there"),
                          Said(start: 38.8, end: 79, text: "now the seats")]
        let scenes = ExtrasClips.withWords(ExtrasClips.split(cuts: [], duration: 80, transcript: transcript), transcript: transcript)
        XCTAssertEqual(scenes.map(\.start), [0, 23, 38.5, 60])
        XCTAssertEqual(scenes[0].words, "We came in over the harbour")
        XCTAssertEqual(scenes[1].words, "and the old terminal is still there")
        // "now the seats" runs from 38.8 to 79 s, across the clips at 38.5 and 60: shared out, not repeated.
        XCTAssertEqual(scenes[2].words, "now the")
        XCTAssertEqual(scenes[3].words, "seats")
        XCTAssertEqual(scenes[1].summary, "and the old terminal is still there")
        XCTAssertEqual(ExtrasClips.Scene(id: "x9", start: 0, end: 2, labels: ["aircraft", "sky"]).summary, "aircraft, sky", "no words: what's seen")
    }

    func testTheClipsFileAndTheSidecarsTranscript() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("extras-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let media = folder.appendingPathComponent("Long flight.mp4")
        XCTAssertEqual(ExtrasClips.url(beside: media).lastPathComponent, "Long flight.mp4.clips.json")
        XCTAssertNil(ExtrasClips.read(beside: media))
        let clips = ExtrasClips(sourceFingerprint: "abc", durationSeconds: 40, cuts: [12], scenes: ExtrasClips.split(cuts: [12], duration: 40),
                                refinedWithTranscript: false, madeAt: Date(timeIntervalSince1970: 1_800_000_000))
        try clips.write(beside: media)
        XCTAssertEqual(ExtrasClips.read(beside: media), clips)
        let text = try String(contentsOf: ExtrasClips.url(beside: media), encoding: .utf8)
        XCTAssertTrue(text.contains("\"format\" : \"cutgood.extras-clips.v1\""))
        XCTAssertTrue(text.contains("\"wordsVersion\" : 2"))
        let sidecar: [String: Any] = ["id": "fg", "transcript": ["version": 1, "segments": [["start": 5.0, "end": 7.5, "text": " later "], ["start": 1.0, "end": 2.0, "text": "first"]]]]
        try JSONSerialization.data(withJSONObject: sidecar).write(to: ExtrasClips.sidecarURL(beside: media))
        XCTAssertEqual(ExtrasClips.transcript(beside: media), [Said(start: 1, end: 2, text: "first"), Said(start: 5, end: 7.5, text: "later")])
        XCTAssertNil(ExtrasClips.transcript(sidecar: try JSONSerialization.data(withJSONObject: ["id": "fg"])), "none yet")
    }

    func testFFmpegsLinesAreRead() {
        let log = """
        [scdet @ 0x1] lavfi.scd.score: 40.1, lavfi.scd.time: 2.002
        [blackdetect @ 0x2] black_start:5.5 black_end:6.25 black_duration:0.75
        [scdet @ 0x1] lavfi.scd.score: 33.0, lavfi.scd.time: 4
        """
        let found = ExtrasClips.parse(log)
        XCTAssertEqual(found.cuts, [2.002, 4])
        XCTAssertEqual(found.black, [5.5...6.25])
    }

    // MARK: Real files

    // MARK: Quick Find

    func testARecordingsClipsAreItsShotsInQuickFind() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("extras-lib-\(UUID().uuidString)", isDirectory: true)
        let extras = root.appendingPathComponent("Yours/Extras", isDirectory: true)
        try FileManager.default.createDirectory(at: extras, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let media = extras.appendingPathComponent("Hangar tour.mp4")
        let sidecar: [String: Any] = ["id": "fg1-tour", "library": ["relativePath": "Yours/Extras/Hangar tour.mp4"], "shelf": "yours",
                                      "media": ["durationSeconds": 3600.0, "width": 1920, "height": 1080],
                                      "classification": ["description": "A long walk round a maintenance hangar",
                                                         "shots": [["start": 0.0, "end": 3600.0, "description": "the whole thing"]]]]
        let data = try JSONSerialization.data(withJSONObject: sidecar)
        let library = FindGoodLibrary(root: root, kind: "overlay", name: "Overlay")
        let before = try XCTUnwrap(LibraryClip(sidecar: data, library: library))
        XCTAssertEqual(before.shots.count, 1, "no clips yet: the classifier's shot")
        try ExtrasClips(sourceFingerprint: "f", durationSeconds: 3600, cuts: [], scenes: [
            .init(id: "x1", start: 0, end: 18, words: "This is the A380's landing gear", labels: ["aircraft", "hangar"]),
            .init(id: "x2", start: 18, end: 40, words: "", labels: ["engine"]),
        ], refinedWithTranscript: true).write(beside: media)
        let clip = try XCTUnwrap(LibraryClip(sidecar: data, library: library))
        XCTAssertEqual(clip.shots.map(\.id), ["x1", "x2"])
        XCTAssertEqual(clip.shots[0].start, 0); XCTAssertEqual(clip.shots[0].end, 18)
        XCTAssertEqual(clip.shots[0].description, "This is the A380's landing gear")
        XCTAssertEqual(clip.shots[1].description, "engine")
        XCTAssertTrue(clip.text.contains("landing gear"), "the clip is found by every clip's words")
        let hit = try XCTUnwrap(FootageSearch.search("engine", in: [FootageSearch.Index([clip])]).first)
        XCTAssertEqual(hit.shot?.id, "x2", "Quick Find starts at the clip that says it")
        XCTAssertEqual(hit.shot?.start, 18)
        // B-roll libraries and files outside Yours/ never look for one.
        XCTAssertEqual(try XCTUnwrap(LibraryClip(sidecar: data, library: FindGoodLibrary(root: root, kind: "broll", name: "B"))).shots.count, 1)
    }

    func testAClipsFileWrittenLaterIsReadOnTheNextWalk() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("extras-walk-\(UUID().uuidString)", isDirectory: true)
        let extras = root.appendingPathComponent("Yours/Extras", isDirectory: true)
        try FileManager.default.createDirectory(at: extras, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: root.appendingPathComponent(".findgood/catalog"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let media = extras.appendingPathComponent("Tour.mp4")
        let sidecar: [String: Any] = ["id": "fg1-walk", "library": ["relativePath": "Yours/Extras/Tour.mp4"], "media": ["durationSeconds": 600.0]]
        try JSONSerialization.data(withJSONObject: sidecar).write(to: ExtrasClips.sidecarURL(beside: media))
        let library = FindGoodLibrary(root: root, kind: "overlay", name: "Overlay")
        let indexes = LibraryIndexes(folder: root.appendingPathComponent("cache"))
        XCTAssertEqual(indexes.fresh(library).clips.first?.shots.count, 0)
        try ExtrasClips(sourceFingerprint: "f", durationSeconds: 600, cuts: [], scenes: [.init(id: "x1", start: 0, end: 20, words: "hello")],
                        refinedWithTranscript: false).write(beside: media)
        indexes.touched(library)
        XCTAssertEqual(indexes.fresh(library).clips.first?.shots.map(\.id), ["x1"], "the catalog didn't change, but the clips file did")
    }
}
