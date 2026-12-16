import XCTest
import AVFoundation
@testable import CutGoodCore

/// Sound effects on overlay moments (docs/ANIMATION_TIMING_AND_SOUND.md, "Overlay moments"): proposed by the beat maker, a few
/// per voiceover; found through the animation worker (a fake worker program here: no network); placed
/// on their word so they follow the cut; heard in the Overlay tab's picture; and sent to Final Cut as
/// their own clips on the effects role, on the compound's frames (the `video-moments` golden, and
/// Final Cut's DTD when `CUTGOOD_FCPXML_DTD` is set).
final class OverlayMomentsTests: XCTestCase {
    var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("overlay-moments-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: root) }

    // MARK: Proposed with the beats

    static let script = """
    Airlines carried more passengers every year.

    Then came the A380.

    It was the biggest jet ever built.

    It flew for Qantas from 2008.

    And the world got smaller.

    """

    func testTheBeatMakerProposesAFewMomentsOnTheirWords() throws {
        let part = BeatBreaker.Part(first: 1, last: Self.script.components(separatedBy: "\n").count)
        // CutGood's beats are asked for moments, sparingly; FindGood's are not.
        let prompt = BeatBreaker.prompt(script: Self.script, part: part, instructions: "x", wants: Beat.Want.allCases)
        XCTAssertTrue(prompt.contains("- moment: optional, and rare"), prompt)
        XCTAssertTrue(prompt.contains("never two beats in a row"))
        XCTAssertFalse(BeatBreaker.prompt(script: Self.script, part: part, instructions: "x").contains("- moment:"))
        let schema = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(BeatBreaker.schema(wants: Beat.Want.allCases).utf8)) as? [String: Any])
        let item = ((schema["properties"] as? [String: Any])?["beats"] as? [String: Any])?["items"] as? [String: Any]
        let moment = (item?["properties"] as? [String: Any])?["moment"] as? [String: Any]
        XCTAssertEqual(moment?["required"] as? [String], ["kind", "word"])
        XCTAssertFalse(BeatBreaker.schema(wants: Beat.Want.footage).contains("moment"))

        // A reply with too many: one on an on-camera beat, two in a row, and a kind named its own way.
        let reply = """
        {"beats":[
        {"line":1,"words":"Airlines carried more passengers every year.","see":"Chart of passengers","want":"graphic","queries":[],"skip":false,"match":[],"people":[],
         "moment":{"kind":"pop","word":"passengers"}},
        {"line":3,"words":"Then came the A380.","see":"Qantas A380 rolling out","want":"video","queries":["A380 rollout"],"skip":false,"match":[],"people":[],
         "moment":{"kind":"impact","word":"A380","search":" deep   cinematic hit "}},
        {"line":5,"words":"It was the biggest jet ever built.","see":"A380 beside a 747","want":"video","queries":[],"skip":false,"match":[],"people":[],
         "moment":{"kind":"whoosh","word":"biggest"}},
        {"line":7,"words":"It flew for Qantas from 2008.","see":"The presenter","want":"video","queries":[],"skip":true,"match":[],"people":[],
         "moment":{"kind":"stamp","word":"2008"}},
        {"line":9,"words":"And the world got smaller.","see":"Map of routes","want":"map","queries":[],"skip":false,"match":[],"people":[],
         "moment":{"kind":"whoosh","word":""}}
        ],"people":[],"languages":[]}
        """
        let task = BeatBreaker.task(script: Self.script, part: part, instructions: "x", wants: Beat.Want.allCases)
        let beats = try task.parse(reply).beats
        XCTAssertEqual(beats[0].moment, BeatMoment(kind: .pop, word: "passengers"), "one in six beats: the first is kept")
        XCTAssertNil(beats[1].moment, "at most one in six beats (at least one)")
        XCTAssertNil(beats[3].moment, "nothing on a skipped beat")
        XCTAssertNil(beats[4].moment, "a moment needs its word")

        // Read as they come: "impact" is a hit, the search tidied; never two in a row.
        let many = BeatMoment.fewest((0..<12).map { i in
            Beat(id: "B\(i)", line: i, words: "w\(i)", see: "s", moment: BeatMoment(kind: .hit, word: "w\(i)"))
        })
        XCTAssertEqual(many.compactMap { $0.moment == nil ? nil : $0.id }, ["B0", "B2"])
        let parsed = BeatMoment.reading(["kind": "impact", "word": "A380", "search": " deep   cinematic hit "], words: "Then came the A380.")
        XCTAssertEqual(parsed, BeatMoment(kind: .hit, word: "A380", search: "deep cinematic hit"))
        XCTAssertEqual(try JSONDecoder().decode(BeatMoment.self, from: Data(#"{"kind":"kaboom","word":"A380"}"#.utf8)).kind, .other)

        // Kept in CutGood's own files, never in the contract Good Junk gets.
        let sheet = BeatSheet(beats: [Beat(id: "B001", line: 3, words: "Then came the A380.", see: "A380", moment: parsed)], script: "x",
                              made: Date(timeIntervalSince1970: 1_790_000_000))
        XCTAssertFalse(String(decoding: try sheet.contractJSON(), as: UTF8.self).contains("moment"))
        XCTAssertEqual(try JSONDecoder().decode(BeatSheet.self, from: JSONEncoder().encode(sheet)).beats[0].moment, parsed)
    }

    // MARK: The editor's choices

    // MARK: On its word, following the cut

    func testTheWordIsFoundHoweverItIsSaid() {
        func words(_ texts: [String]) -> [EditedWord] {
            texts.enumerated().map { i, text in EditedWord(text: text, startUs: Int64(i) * 500_000, endUs: Int64(i) * 500_000 + 400_000, sourceStartUs: Int64(i) * 500_000) }
        }
        let timing = BeatTiming(startUs: 0, endUs: 5_000_000, matched: 1)
        let moment = BeatMoment(kind: .whoosh, word: "A380")
        XCTAssertEqual(OverlayMoments.wordStartUs(moment, timing: timing, words: words(["then", "came", "the", "A380."])), 1_500_000)
        XCTAssertEqual(OverlayMoments.wordStartUs(moment, timing: timing, words: words(["then", "came", "the", "A-380"])), 1_500_000)
        XCTAssertEqual(OverlayMoments.wordStartUs(moment, timing: timing, words: words(["then", "came", "the", "A", "380"])), 1_500_000)
        XCTAssertEqual(OverlayMoments.wordStartUs(moment, timing: timing, words: words(["then", "came", "the", "A380s"])), 1_500_000)
        XCTAssertEqual(OverlayMoments.wordStartUs(BeatMoment(kind: .hit, word: "Qantas A380"), timing: timing, words: words(["for", "Qantas", "A380"])), 500_000)
        XCTAssertEqual(OverlayMoments.wordStartUs(moment, timing: BeatTiming(startUs: 1_000_000, endUs: 5_000_000, matched: 1),
                                                  words: words(["the", "747", "then"])), 1_000_000, "not said: where the beat starts")
    }

    // MARK: Found through the worker

    // MARK: Into Final Cut

    /// Over the video fixture's voiceover: a hit on B001's word at 0.8 s and a whoosh at 9.8 s where
    /// the placeholder is, the whoosh overlapping nothing, the hit overlapping the found clip's own sound.
    static func withMoments(folder: URL = HandoffVideoTests.folder) -> [HandoffOverlayItem] {
        let effects = folder.appendingPathComponent("CutGood Media/Sound Effects", isDirectory: true)
        func moment(_ id: String, at: Int64, seconds: Double, level: Double, name: String, file: String) -> HandoffOverlayItem {
            let url = effects.appendingPathComponent(file), durationUs = Int64(seconds * 1_000_000)
            var item = HandoffOverlayItem(id: id, kind: .sound, startUs: at, endUs: at + durationUs, file: url, lane: -1,
                                          label: "\(id.prefix(4)) · \(name)", assetName: file, scale: 1)
            item.sounds = [.init(id: "moment", file: url, offsetUs: 0, durationUs: durationUs, sampleRate: 48_000, channels: 2, level: level, name: name)]
            return item
        }
        return HandoffVideoTests.overlay(folder: folder) + [
            moment("B001-sound", at: 800_000, seconds: 1.2, level: -14, name: "Hit · arch", file: "B001 hit Deep Hit 0a1b2c3d4e5f.wav"),
            moment("B004-sound", at: 9_800_000, seconds: 1.1, level: -12, name: "Whoosh · route", file: "B004 whoosh Fast Whoosh 5f4e3d2c1b0a.wav"),
        ]
    }

    /// The `video-moments` pair in `tests/conformance/handoff-v1/`.
    func testTheVideoMomentsGolden() throws {
        let handoff = try HandoffVideoTests.build(HandoffVideoTests.video(overlay: Self.withMoments()))
        let dir = FCPXMLTests.goldenDirectory
        let jsonURL = dir.appendingPathComponent("video-moments.handoff.json"), xmlURL = dir.appendingPathComponent("video-moments.expected.fcpxml")
        guard let json = try? Data(contentsOf: jsonURL), let xml = try? String(contentsOf: xmlURL, encoding: .utf8) else {
            let tmp = FileManager.default.temporaryDirectory
            try handoff.encoded().write(to: tmp.appendingPathComponent("video-moments.handoff.json"))
            try FCPXMLWriter.render(handoff).write(to: tmp.appendingPathComponent("video-moments.expected.fcpxml"), atomically: true, encoding: .utf8)
            return XCTFail("Golden missing; candidates written to \(tmp.path)")
        }
        XCTAssertEqual(try Handoff.decode(json), handoff, "The builder no longer produces the golden document.")
        XCTAssertEqual(FCPXMLWriter.render(handoff), xml)
    }

    /// Final Cut's DTD, where it is available (`CUTGOOD_FCPXML_DTD`).
    func testFinalCutDTDValidationOfMoments() throws {
        guard let dtdPath = ProcessInfo.processInfo.environment["CUTGOOD_FCPXML_DTD"], !dtdPath.isEmpty else {
            throw XCTSkip("Set CUTGOOD_FCPXML_DTD to Final Cut's FCPXMLv1_11.dtd to validate against it.")
        }
        let xmllint = "/usr/bin/xmllint"
        guard FileManager.default.isExecutableFile(atPath: xmllint) else { throw XCTSkip("xmllint is not installed") }
        // libxml2 cannot resolve a DTD path with spaces in it.
        let dtd = root.appendingPathComponent("FCPXMLv1_11.dtd")
        try FileManager.default.copyItem(at: URL(fileURLWithPath: dtdPath), to: dtd)
        var voiceover = HandoffBuilderTests.voiceoverFixture(root: HandoffOverlayTests.root).voiceovers[0]
        voiceover.overlay = Self.withMoments(folder: HandoffOverlayTests.root)
        let documents: [(String, Handoff)] = [
            ("video-moments", try HandoffVideoTests.build(HandoffVideoTests.video(overlay: Self.withMoments()))),
            ("sections-moments", try HandoffBuilderTests.buildVoiceovers(root: HandoffOverlayTests.root, voiceovers: [voiceover])),
        ]
        for (name, handoff) in documents {
            let file = root.appendingPathComponent("\(name).fcpxml")
            try FCPXMLWriter.render(handoff).write(to: file, atomically: true, encoding: .utf8)
            let process = Process()
            process.executableURL = URL(fileURLWithPath: xmllint)
            process.arguments = ["--noout", "--dtdvalid", dtd.path, file.path]
            let pipe = Pipe()
            process.standardOutput = pipe; process.standardError = pipe
            try process.run(); process.waitUntilExit()
            let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            XCTAssertEqual(process.terminationStatus, 0, "\(name) fails Final Cut's DTD: \(output)")
        }
    }

    // MARK: Helpers

    /// A 48 kHz stereo tone, `seconds` long.
    static func tone(_ url: URL, seconds: Double) throws {
        let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2)!
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        let frames = AVAudioFrameCount(seconds * 48_000)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames)!
        buffer.frameLength = frames
        for channel in 0..<2 {
            for i in 0..<Int(frames) { buffer.floatChannelData![channel][i] = Float(sin(Double(i) * 0.05) * 0.2) }
        }
        try file.write(from: buffer)
    }
}
