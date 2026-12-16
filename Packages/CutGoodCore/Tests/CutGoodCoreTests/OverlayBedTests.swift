import XCTest
import AVFoundation
@testable import CutGoodCore

/// The time-lapse under a voiceover and every overlay item scaled down on top of it (Simon,
/// 2026-09-30): the size rule, `overlay.json` keeping the editor's sizes, choosing the time-lapse from
/// the shoot, the Final Cut send (the `video-bed` golden), and the Overlay tab's picture read frame
/// by frame.
final class OverlayBedTests: XCTestCase {
    var root: URL!
    static let date = Date(timeIntervalSince1970: 1_790_000_000)

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("overlay-bed-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: root) }

    // MARK: The size rule

    // MARK: overlay.json

    // MARK: Choosing the time-lapse

    // MARK: Final Cut

    /// The fixture video with a time-lapse (`A003 window.mov`, 8 s, a time-lapse at the gate) under its
    /// voiceover: shorter than the voiceover's 354 frames, so it loops once. B001 is a 640×360 clip (60%),
    /// B002 a still set to the whole frame, B003 at 85%, the placeholder set to 70%.
    static func bedVideo(folder: URL = HandoffVideoTests.folder) -> HandoffVideo {
        var items = HandoffVideoTests.overlay(folder: folder)
        items[0].media?.width = 640; items[0].media?.height = 360
        items[0].scale = OverlayScale.rule(found: true, width: 640, height: 360)
        items[1].scale = 1
        items[3].scale = 0.7
        var video = HandoffVideoTests.video(overlay: items, folder: folder)
        guard var footage = video.footage, case .voiceover(var voiceover) = video.blocks[1] else { return video }
        let durationUs: Int64 = 8_000_000
        let source = ReferencedSource(id: "src-3", relativePath: "A-Cam/A003 window.mov", byteSize: 1_000_000, fingerprint: String(repeating: "3", count: 64),
                                      durationUs: durationUs, frameRate: RationalRate(num: 30, den: 1), isVariableFrameRate: false, width: 1920, height: 1080,
                                      audio: AudioLayout(sampleRateHz: 48_000, channels: 2, startUs: 0, durationUs: durationUs), probedAt: date)
        var clip = ShootClip(id: "c3", cameraId: "cam-a", relativePath: source.relativePath, filename: "A003 window.mov", byteSize: 1_000_000,
                             modifiedAt: Date(timeIntervalSince1970: 1_789_000_000 + 180), source: source)
        clip.vision = ClipVision(kind: .montage, confidence: 0.9, personVisible: false, speakingToCamera: false, timelapse: true,
                                 description: "The apron out of the gate window", segment: "Gate", notes: "", stage: .gate, model: "test",
                                 sheetSignature: "x", analysedAt: date)
        footage.shoot.clips.append(clip)
        video.footage = footage
        voiceover.bed = OverlayBed(clipId: "c3", startUs: 0, clipDurationUs: durationUs, suggested: true)
        video.blocks[1] = .voiceover(voiceover)
        return video
    }

    static func buildBed(_ video: HandoffVideo = bedVideo(), options: HandoffOptions = HandoffVideoTests.options) throws -> Handoff {
        try Handoff.makeVideo(video, options: options, generator: "cutgood-mac/1.0.0", generatedAt: HandoffVideoTests.generatedAt)
    }

    func testTheTimeLapseGoesUnderTheOverlayOnTheVoiceoversGap() throws {
        let handoff = try Self.buildBed()
        let plain = try HandoffVideoTests.build(HandoffVideoTests.video(overlay: []))
        func gapOf(_ handoff: Handoff) -> HandoffSpineClip? { handoff.segmentProject("02 Why this route")?.sequence.spine.first }
        let voice = try XCTUnwrap(gapOf(handoff)?.storylines?.first?.spine), plainVoice = try XCTUnwrap(gapOf(plain)?.storylines?.first?.spine)
        XCTAssertEqual(voice.map(\.start), plainVoice.map(\.start), "the voice's pieces are untouched, on the sample")
        XCTAssertEqual(voice.map(\.offset), plainVoice.map(\.offset))
        let holder = try XCTUnwrap(gapOf(handoff))
        XCTAssertTrue(holder.isGap)
        let items = try XCTUnwrap(holder.connected)
        let asset = try XCTUnwrap(handoff.assets.first { $0.clipId == "c3" })
        // Lane 1: the time-lapse from frame 0 to the end, looped once, silent.
        let bed = items.filter { $0.ref == asset.id }
        XCTAssertEqual(bed.map(\.lane), [1, 1])
        XCTAssertEqual(bed.map(\.offset), ["0s", "240/30s"])
        XCTAssertEqual(bed.map(\.start), ["0s", "0s"])
        XCTAssertEqual(bed.map(\.duration), ["240/30s", "114/30s"], "354 frames: the whole clip, then its start again")
        XCTAssertEqual(bed.map(\.name), ["Time-lapse · A003 window", "Time-lapse · A003 window"])
        XCTAssertEqual(bed.map(\.volume), ["-96dB", "-96dB"])
        XCTAssertEqual(bed.map(\.audioRole), ["effects", "effects"])
        XCTAssertEqual(bed.map(\.scale), [nil, nil], "the time-lapse fills the frame")
        // Above it, every item one lane up, at its size.
        let over = items.filter { $0.ref != asset.id }
        XCTAssertEqual(over.map(\.name), ["B001 · Arch closing", "B002 · Photo", "B003 · Passengers by year", "Map: Route"])
        XCTAssertEqual(over.map(\.lane), [2, 2, 3, 3])
        XCTAssertEqual(over.map(\.scale), ["0.6", nil, "0.85", "0.7"])
        XCTAssertEqual(over.map(\.offset), try XCTUnwrap(HandoffVideoTests.build().segmentProject("02 Why this route")?.sequence.spine[0].connected).map(\.offset),
                       "on the same words as without it")
        let frame = RationalTime(num: 1, den: 30)
        XCTAssertTrue(items.allSatisfy { RationalTime(fcpxml: $0.offset)!.isMultiple(of: frame) }, "all on whole frames of the gap")
        XCTAssertEqual(try Handoff.decode(try handoff.encoded()), handoff)

        let xml = FCPXMLWriter.render(handoff)
        XCTAssertTrue(xml.contains("<adjust-transform scale=\"0.6 0.6\"/>"))
        XCTAssertTrue(xml.contains("<adjust-volume amount=\"-96dB\"/>"))

        // Turned off (no bed) with no overlay: the gap holds only the voice.
        var off = Self.bedVideo()
        if case .voiceover(var voiceover) = off.blocks[1] { voiceover.bed = nil; voiceover.overlay = []; off.blocks[1] = .voiceover(voiceover) }
        XCTAssertNil(gapOf(try Self.buildBed(off))?.connected)
        // A bed alone: the time-lapse on lane 1 over the voice.
        var alone = Self.bedVideo()
        if case .voiceover(var voiceover) = alone.blocks[1] { voiceover.overlay = []; alone.blocks[1] = .voiceover(voiceover) }
        XCTAssertEqual(gapOf(try Self.buildBed(alone))?.connected?.map(\.lane), [1, 1])
        // Its clip away: left out, with a note.
        var away = Self.bedVideo()
        let status = away.footage!.mediaStatus
        away.footage!.mediaStatus = { $0.id == "c3" ? .offline : status($0) }
        let noted = try Self.buildBed(away)
        XCTAssertTrue(noted.notes.contains { $0.kind == .leftOut && $0.text.contains("time-lapse") })
        XCTAssertTrue(try XCTUnwrap(gapOf(noted)?.connected).allSatisfy { $0.lane >= 1 && $0.name != "Time-lapse · A003 window" })
    }

    /// The `video-bed` pair in `tests/conformance/handoff-v1/`.
    func testTheVideoBedGolden() throws {
        let handoff = try Self.buildBed()
        let dir = FCPXMLTests.goldenDirectory
        let jsonURL = dir.appendingPathComponent("video-bed.handoff.json"), xmlURL = dir.appendingPathComponent("video-bed.expected.fcpxml")
        guard let json = try? Data(contentsOf: jsonURL), let xml = try? String(contentsOf: xmlURL, encoding: .utf8) else {
            let tmp = FileManager.default.temporaryDirectory
            try handoff.encoded().write(to: tmp.appendingPathComponent("video-bed.handoff.json"))
            try FCPXMLWriter.render(handoff).write(to: tmp.appendingPathComponent("video-bed.expected.fcpxml"), atomically: true, encoding: .utf8)
            return XCTFail("Golden missing; candidates written to \(tmp.path)")
        }
        XCTAssertEqual(try Handoff.decode(json), handoff, "The builder no longer produces the golden document.")
        XCTAssertEqual(FCPXMLWriter.render(handoff), xml)
    }

    /// Final Cut's DTD, where it is available (`CUTGOOD_FCPXML_DTD`): the bed, sizes on every kind of item.
    func testFinalCutDTDValidationOfTheBed() throws {
        guard let dtdPath = ProcessInfo.processInfo.environment["CUTGOOD_FCPXML_DTD"], !dtdPath.isEmpty else {
            throw XCTSkip("Set CUTGOOD_FCPXML_DTD to Final Cut's FCPXMLv1_11.dtd to validate against it.")
        }
        let xmllint = "/usr/bin/xmllint"
        guard FileManager.default.isExecutableFile(atPath: xmllint) else { throw XCTSkip("xmllint is not installed") }
        let dtd = root.appendingPathComponent("FCPXMLv1_11.dtd")
        try FileManager.default.copyItem(at: URL(fileURLWithPath: dtdPath), to: dtd)
        var alone = Self.bedVideo()
        if case .voiceover(var voiceover) = alone.blocks[1] { voiceover.overlay = []; alone.blocks[1] = .voiceover(voiceover) }
        let documents: [(String, Handoff)] = [
            ("video-bed", try Self.buildBed()),
            ("video-bed-alone", try Self.buildBed(alone)),
            ("video-bed-edits-only", try Self.buildBed(options: .video(name: "Q", sentAt: HandoffVideoTests.generatedAt, editsOnly: true))),
            ("sections-overlay-scaled", try HandoffOverlayTests.build()),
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

    // MARK: The Overlay tab's picture
}
