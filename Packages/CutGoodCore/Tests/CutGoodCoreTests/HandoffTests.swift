import XCTest
@testable import CutGoodCore

/// The `cutgood.handoff.v1` document and the planning helpers the builder uses.
///
/// FirstCutPro's regression hash (`test_fcpxml.py:141-164`) is deliberately not carried
/// over. Its documents differ from ours by design: it hard-codes `audioChannels="2"` and
/// omits `audioRate` where we write the probed values; its scene writer starts keywords at
/// `0s` where we use the clip's absolute start (invalid before a timecoded clip's start);
/// and it writes an event per scene with the project inside. The goldens in
/// `tests/conformance/handoff-v1/` take its place.
final class HandoffTests: XCTestCase {
    private let ntsc30 = RationalRate(num: 30_000, den: 1_001)
    private let ntsc24 = RationalRate(num: 24_000, den: 1_001)
    private let thirty = RationalRate(num: 30, den: 1)

    func testGoldensDecodeValidateAndRoundTrip() throws {
        for name in FCPXMLTests.cases {
            let handoff = try FCPXMLTests.golden(name)
            XCTAssertEqual(handoff.schemaVersion, "cutgood.handoff.v1")
            XCTAssertEqual(try Handoff.decode(handoff.encoded()), handoff, name)
        }
        let vfr = try FCPXMLTests.golden("vfr")
        XCTAssertNil(vfr.sequence)
        XCTAssertEqual(vfr.notes.map(\.kind), [.vfr, .noTimecode])
        let json = String(decoding: try vfr.encoded(), as: UTF8.self)
        XCTAssertTrue(json.contains("\"kind\" : \"no-timecode\""), json)
        XCTAssertTrue(json.contains("file:///Volumes/SHOOT-1/iPhone/IMG_0042.MOV"), "Slashes are not escaped.")
    }

    // MARK: Planning, re-deriving the goldens

    func testPlanRangesMatchesPlanSegments() {
        // test_audio_take_grid_is_default_30fps: 0.51 floors to frame 15, 2.49 to 74; 59 frames.
        let take = HandoffPlanning.planRanges([TimeIntervalUs(startUs: 510_000, endUs: 2_490_000)], sourceDurationUs: 10_000_000,
                                              sourceRate: thirty, sequenceRate: thirty)
        XCTAssertEqual(take.ranges, [.init(sourceStartFrame: 15, sourceFrames: 59, offsetFrames: 0, spineFrames: 59)])

        // Clamped to the file, sub-frame ranges dropped, offsets accumulate from `startingAt`.
        let plan = HandoffPlanning.planRanges([
            TimeIntervalUs(startUs: 9_000_000, endUs: 12_000_000),   // clamps to 9–10 s
            TimeIntervalUs(startUs: 1_000_000, endUs: 1_020_000),    // under a frame: dropped
            TimeIntervalUs(startUs: 0, endUs: 1_000_000),
        ], sourceDurationUs: 10_000_000, sourceRate: thirty, sequenceRate: thirty, startingAt: 7)
        XCTAssertEqual(plan.ranges, [
            .init(sourceStartFrame: 270, sourceFrames: 30, offsetFrames: 7, spineFrames: 30),
            .init(sourceStartFrame: 0, sourceFrames: 30, offsetFrames: 37, spineFrames: 30),
        ])
        XCTAssertEqual(plan.endOffsetFrames, 67)

        // A one-frame 60p range is under a frame at 24: dropped on the sequence grid.
        let fast = HandoffPlanning.planRanges([TimeIntervalUs(startUs: 0, endUs: 20_000)], sourceDurationUs: 1_000_000,
                                              sourceRate: RationalRate(num: 60, den: 1), sequenceRate: RationalRate(num: 24, den: 1))
        XCTAssertTrue(fast.ranges.isEmpty)
    }

    func testSpineRederivesTheTwoCamerasGolden() throws {
        let golden = try FCPXMLTests.golden("two-cameras")
        let a = HandoffPlanning.Placement(assetId: "r3", formatId: "r1", sourceRate: ntsc30, sourceDurationUs: 60_000_000, audioRole: "dialogue",
                                          ranges: [TimeIntervalUs(startUs: 2_000_000, endUs: 7_000_000)])
        let b = HandoffPlanning.Placement(assetId: "r4", formatId: "r2", sourceRate: ntsc24, sourceDurationUs: 20_000_000,
                                          ranges: [TimeIntervalUs(startUs: 0, endUs: 5_000_000)])
        var a2 = a
        a2.ranges = [TimeIntervalUs(startUs: 30_000_000, endUs: 33_500_000)]
        let spine = HandoffPlanning.spine([.init(name: "Arrival", placements: [a, b]), .init(name: "Security", placements: [a2])], sequenceRate: ntsc30)
        XCTAssertEqual(spine, golden.sequence?.spine)
        // Asset durations come from the same floor.
        XCTAssertEqual(FrameRate.timeString(frames: FrameRate.floorFrames(us: 60_000_000, rate: ntsc30), rate: ntsc30), golden.assets[0].duration)
        XCTAssertEqual(FrameRate.timeString(frames: FrameRate.floorFrames(us: 20_000_000, rate: ntsc24), rate: ntsc24), golden.assets[1].duration)
    }

    func testSpineRederivesTheTimecodedGolden() throws {
        let golden = try FCPXMLTests.golden("timecoded")
        let aStart = try XCTUnwrap(FrameRate.parseTimecode("22:08:03:00", rate: thirty))
        let bStart = try XCTUnwrap(FrameRate.parseTimecode("00:01:00;02", rate: ntsc30))
        XCTAssertEqual(FrameRate.timeString(frames: aStart.frames, rate: thirty), golden.assets[0].start)
        XCTAssertEqual(FrameRate.timeString(frames: bStart.frames, rate: ntsc30), golden.assets[1].start)
        XCTAssertEqual(golden.assets[1].tcFormat, bStart.dropFrame ? .df : .ndf)
        let spine = HandoffPlanning.spine([.init(name: "Cockpit", placements: [
            .init(assetId: "r3", formatId: "r1", sourceRate: thirty, sourceDurationUs: 358_166_000, assetStartFrames: aStart.frames,
                  audioRole: "dialogue.CAM_A", ranges: [TimeIntervalUs(startUs: 302_560_000, endUs: 309_200_000)]),
            .init(assetId: "r4", formatId: "r2", sourceRate: ntsc30, sourceDurationUs: 10_000_000, assetStartFrames: bStart.frames,
                  audioRole: "dialogue.CAM_B", ranges: [TimeIntervalUs(startUs: 1_000_000, endUs: 4_000_000)]),
        ])], sequenceRate: thirty)
        XCTAssertEqual(spine, golden.sequence?.spine)
        // FirstCutPro's vector: edit start is 79683 s plus 9076 frames at 30.
        XCTAssertEqual(RationalTime(fcpxml: spine[0].start), RationalTime(num: 79_683 * 30 + 9_076, den: 30))
        let markers = HandoffPlanning.sentenceMarkers([(302_600_000, "Flaps one.")], clipStartFrames: aStart.frames, clipDurationFrames: 10_744, rate: thirty)
        XCTAssertEqual(markers, golden.assets[0].markers)
    }

    func testSpineRederivesTheSquareMasterAndSingleClipGoldens() throws {
        let square = try FCPXMLTests.golden("square-master")
        let size = FrameRate.sequenceFormat(width: 3840, height: 3840, rate: ntsc30)
        XCTAssertEqual([HandoffFormat(id: "r1", width: 3840, height: 3840, rate: ntsc30), HandoffFormat(id: "r2", width: size.width, height: size.height, rate: ntsc30)],
                       square.formats)
        XCTAssertEqual(HandoffPlanning.spine([.init(name: "Intro", placements: [
            .init(assetId: "r3", formatId: "r1", sourceRate: ntsc30, sourceDurationUs: 480_000_000, audioRole: "dialogue.X4",
                  ranges: [TimeIntervalUs(startUs: 500_000, endUs: 3_000_000)]),
        ])], sequenceRate: ntsc30), square.sequence?.spine)

        let single = try FCPXMLTests.golden("single-clip")
        let options = HandoffOptions(shootName: "Flight 2026-09")
        XCTAssertEqual(options, single.options)
        let asset = single.assets[0]
        XCTAssertEqual(asset.audioRole, options.audioRole(camera: "A-Cam"))
        XCTAssertEqual(asset.src, HandoffPlanning.fileURI(absolutePath: "/Volumes/SHOOT-1/A-Cam/A001C004.mov"))
        XCTAssertEqual(HandoffPlanning.keywords(["Talking to camera", " A-Cam ", "A-Cam", ""], start: "0s", duration: asset.duration),
                       Array(asset.keywords.prefix(2)))
        XCTAssertEqual(HandoffPlanning.sentenceMarkers([(4_200_000, "Gate 12 is quiet."), (400_000, "We're about to board\nthe A350 & it's early.")],
                                                       clipStartFrames: 0, clipDurationFrames: 374, rate: ntsc30), asset.markers)
    }

    func testSpineSkipsDroppedRangesAndMarksTheFirstSurvivingClip() {
        let tiny = HandoffPlanning.Placement(assetId: "r2", formatId: "r1", sourceRate: thirty, sourceDurationUs: 10_000_000,
                                             ranges: [TimeIntervalUs(startUs: 0, endUs: 10_000)])
        let real = HandoffPlanning.Placement(assetId: "r2", formatId: "r1", sourceRate: thirty, sourceDurationUs: 10_000_000,
                                             ranges: [TimeIntervalUs(startUs: 1_000_000, endUs: 2_000_000), TimeIntervalUs(startUs: 3_000_000, endUs: 4_000_000)],
                                             keywords: ["Hook", "Hook"])
        let spine = HandoffPlanning.spine([.init(name: "  Hook ", placements: [tiny, real]), .init(placements: [real])], sequenceRate: thirty)
        XCTAssertEqual(spine.map(\.offset), ["0s", "30/30s", "60/30s", "90/30s"])
        XCTAssertEqual(spine.map { $0.markers.map(\.value) }, [["Segment: Hook"], [], [], []])
        XCTAssertEqual(spine[0].keywords.map(\.value), ["Hook"])
        XCTAssertEqual(spine[2].keywords.map(\.value), ["Hook"])
        XCTAssertEqual(spine[0].keywords[0].start, spine[0].start)
        XCTAssertTrue(HandoffPlanning.spine([], sequenceRate: thirty).isEmpty)
    }

    func testSentenceMarkersCapTruncateAndStayInsideTheClip() {
        let long = String(repeating: "word ", count: 100)
        var sentences: [(startUs: Int64, text: String)] = [(-1, "Before."), (0, "   "), (9_990_000, "Last frame."), (10_000_000, "After the end.")]
        for i in 0..<300 { sentences.append((Int64(i) * 30_000, i == 0 ? long : "Sentence \(i).")) }
        let markers = HandoffPlanning.sentenceMarkers(sentences, clipStartFrames: 1_000, clipDurationFrames: 300, rate: thirty)
        XCTAssertEqual(markers.count, HandoffPlanning.markerCap)
        XCTAssertEqual(markers[0].start, "1000/30s")
        XCTAssertEqual(markers[0].duration, "1/30s")
        XCTAssertEqual(markers[0].value.count, 200)
        XCTAssertTrue(markers[0].value.hasSuffix("word…"), markers[0].value)
        XCTAssertEqual(markers[1].value, "Sentence 1.")
        XCTAssertFalse(markers.contains { $0.value == "Before." || $0.value == "After the end." || $0.value.isEmpty })
        XCTAssertEqual(HandoffPlanning.sentenceMarkers([(9_990_000, "Last frame.")], clipStartFrames: 0, clipDurationFrames: 300, rate: thirty).map(\.start), ["299/30s"])
        XCTAssertEqual(HandoffPlanning.truncated(String(repeating: "é", count: 200)).count, 200)
        XCTAssertEqual(HandoffPlanning.truncated(String(repeating: "é", count: 201)).count, 200)
    }

    func testFileURIsArePercentEncodedAbsolute() {
        // FirstCutPro's vector (Path.as_uri()).
        XCTAssertEqual(HandoffPlanning.fileURI(absolutePath: "/tmp/A Cam #1.mov"), "file:///tmp/A%20Cam%20%231.mov")
        XCTAssertEqual(HandoffPlanning.fileURI(absolutePath: "/Volumes/Flight SSD/B-Cam/C0042 wide & tail.MP4"),
                       "file:///Volumes/Flight%20SSD/B-Cam/C0042%20wide%20%26%20tail.MP4")
        XCTAssertEqual(HandoffPlanning.fileURI(absolutePath: "/Volumes/Café/100%?.mov"), "file:///Volumes/Caf%C3%A9/100%25%3F.mov")
        XCTAssertTrue(Handoff.isFileURI(HandoffPlanning.fileURI(absolutePath: "/Volumes/Café/a b<c>.mov")))
    }

    func testRoleStyles() {
        let sub = HandoffOptions(shootName: "S"), plain = HandoffOptions(shootName: "S", roleStyle: .dialogue)
        XCTAssertEqual(sub.eventName, "S (CutGood)")
        XCTAssertEqual(sub.projectName, "S rough cut (CutGood)")
        XCTAssertEqual(sub.audioRole(camera: "A-Cam"), "dialogue.A-Cam")
        XCTAssertEqual(sub.audioRole(camera: "Cam 1.2 "), "dialogue.Cam 1-2")
        XCTAssertEqual(sub.audioRole(camera: "  "), "dialogue")
        XCTAssertEqual(plain.audioRole(camera: "A-Cam"), "dialogue")
    }

    // MARK: Validation

    func testValidationRejectsWhatFinalCutRejects() throws {
        let base = try FCPXMLTests.golden("timecoded")
        func rejects(_ label: String, _ change: (inout Handoff) -> Void) {
            var handoff = base
            change(&handoff)
            XCTAssertThrowsError(try handoff.validate(), label)
        }
        rejects("decimal time") { $0.assets[0].duration = "358.1s" }
        rejects("reduced time off the grid") { $0.sequence!.spine[0].duration = "1/29s" }
        rejects("spine gap") { $0.sequence!.spine[1].offset = "201/30s" }
        rejects("spine overlap") { $0.sequence!.spine[1].offset = "199/30s" }
        rejects("first clip not at zero") { $0.sequence!.spine[0].offset = "1/30s" }
        rejects("unknown format") { $0.assets[0].formatId = "r9" }
        rejects("spine format disagrees") { $0.sequence!.spine[0].formatId = "r2" }
        rejects("unknown sequence format") { $0.sequence!.formatId = "r7" }
        rejects("unknown spine asset") { $0.sequence!.spine[0].assetId = "r9" }
        rejects("duplicate ids") { $0.assets[1].id = "r1" }
        rejects("relative src") { $0.assets[0].src = "/Volumes/SHOOT-1/CAM_A/A017_08220803.mov" }
        rejects("unencoded src") { $0.assets[0].src = "file:///Volumes/SHOOT 1/a.mov" }
        // FirstCutPro's scene writer bug: a `0s` keyword on a timecoded clip.
        rejects("keyword before clip start") { $0.assets[0].keywords[0].start = "0s" }
        rejects("keyword past clip end") { $0.sequence!.spine[0].keywords[0].duration = "201/30s" }
        rejects("marker outside clip") { $0.assets[0].markers[0].start = "2401234/30s" }
        rejects("spine clip past media end") { $0.sequence!.spine[1].start = "2098098/30000s" }
        rejects("unknown audio rate") { $0.assets[0].audioRate = "22.05k" }
        rejects("audio on silent clip") { $0.assets[0].hasAudio = false }
        rejects("bad role") { $0.assets[0].audioRole = "dialogue.A.B" }
        rejects("project-only without a cut") { $0.sequence = nil; $0.options.projectOnly = true }
        rejects("wrong version") { $0.schemaVersion = "cutgood.handoff.v2" }
        rejects("no event name") { $0.options.eventName = " " }
        try base.validate()
    }

    func testVoiceoverPiecesStartOnTheSampleAndPlayWholeFramesRoundedUp() {
        let thirty = RationalRate(num: 30, den: 1), ntsc = RationalRate(num: 30_000, den: 1_001)
        XCTAssertEqual(HandoffPlanning.samples(us: 9_577_583, sampleRate: 48_000), 459_724)
        XCTAssertEqual(HandoffPlanning.samples(us: 6_795_812, sampleRate: 48_000), 326_199)
        // 5.0734 s is 152.2 frames: 153, so the piece's last word is never clipped.
        XCTAssertEqual(HandoffPlanning.voiceoverPiece(startUs: 50_000, endUs: 5_123_400, recordingSamples: 459_724, sampleRate: 48_000, sequenceRate: thirty),
                       .init(start: "2400/48000s", frames: 153))
        // The start is floored onto the sample, never into the piece.
        XCTAssertEqual(HandoffPlanning.voiceoverPiece(startUs: 7_456_700, endUs: 9_500_000, recordingSamples: 459_724, sampleRate: 48_000, sequenceRate: thirty),
                       .init(start: "357921/48000s", frames: 62))
        // Whole frames past the recording's end: it starts earlier by the difference instead.
        XCTAssertEqual(HandoffPlanning.voiceoverPiece(startUs: 3_900_000, endUs: 6_795_812, recordingSamples: 326_199, sampleRate: 48_000, sequenceRate: thirty),
                       .init(start: "186999/48000s", frames: 87))
        // A recording shorter than the frames it needs plays what fits.
        XCTAssertEqual(HandoffPlanning.voiceoverPiece(startUs: 0, endUs: 50_000, recordingSamples: 2_000, sampleRate: 48_000, sequenceRate: thirty),
                       .init(start: "0s", frames: 1))
        XCTAssertNil(HandoffPlanning.voiceoverPiece(startUs: 0, endUs: 10_000, recordingSamples: 1_000, sampleRate: 48_000, sequenceRate: thirty))
        XCTAssertNil(HandoffPlanning.voiceoverPiece(startUs: 2_000_000, endUs: 2_000_000, recordingSamples: 459_724, sampleRate: 48_000, sequenceRate: thirty))
        // At 29.97 a second is 29.97 frames: 30. Shifted off the sample grid, the start is exact.
        XCTAssertEqual(HandoffPlanning.voiceoverPiece(startUs: 0, endUs: 1_000_000, recordingSamples: 96_000, sampleRate: 48_000, sequenceRate: ntsc),
                       .init(start: "0s", frames: 30))
        XCTAssertEqual(HandoffPlanning.voiceoverPiece(startUs: 1_000_000, endUs: 2_000_000, recordingSamples: 96_000, sampleRate: 48_000, sequenceRate: ntsc),
                       .init(start: "47952/48000s", frames: 30))
        XCTAssertEqual(HandoffPlanning.voiceoverPiece(startUs: 1_990_000, endUs: 2_000_000, recordingSamples: 96_000, sampleRate: 48_000, sequenceRate: ntsc),
                       .init(start: "58999/30000s", frames: 1), "one frame before the end: 2 s less 1001/30000 s")
    }

    func testAudioOnlyAssetsNeedNoFormatButTheirClipsSitOnTheSequenceGrid() throws {
        let base = try HandoffBuilderTests.buildVoiceovers()
        try base.validate()
        let index = base.takes.firstIndex { $0.name == "03 Why this route" }!
        let asset = base.assets.firstIndex(where: \.isVoiceover)!
        func rejects(_ label: String, _ change: (inout Handoff) -> Void) {
            var handoff = base
            change(&handoff)
            XCTAssertThrowsError(try handoff.validate(), label)
        }
        rejects("picture without a format") { $0.assets[asset].hasVideo = true }
        rejects("no audio without a format") { $0.assets[asset].hasAudio = false; $0.assets[asset].audioChannels = nil; $0.assets[asset].audioSources = nil
            $0.assets[asset].audioRate = nil; $0.assets[asset].audioRole = nil }
        rejects("clip given a format its asset lacks") { $0.takes[index].sequence.spine[0].formatId = "r1" }
        rejects("length off the sequence grid") { $0.takes[index].sequence.spine[0].duration = "245923/48000s" }
        rejects("offset off the sequence grid") { $0.takes[index].sequence.spine[1].offset = "245923/48000s" }
        rejects("past the recording's end") { $0.takes[index].sequence.spine[3].start = "187200/48000s" }
    }
}
