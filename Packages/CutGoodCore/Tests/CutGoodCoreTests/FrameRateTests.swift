import XCTest
@testable import CutGoodCore

/// The FirstCutPro vectors (`engine/test_fcpxml.py`, `scenes.py:_timecode_start`) plus the
/// WP-01 acceptance list in CUTTING_ROOM_PLAN.md §8.
final class FrameRateTests: XCTestCase {
    private let ntsc30 = RationalRate(num: 30_000, den: 1_001)
    private let ntsc24 = RationalRate(num: 24_000, den: 1_001)
    private let thirty = RationalRate(num: 30, den: 1)

    func testSnapMapsNTSCAndWholeRatesExactly() throws {
        XCTAssertEqual(FrameRate.snap(29.97), ntsc30)
        // AVFoundation reports nominalFrameRate as a Float.
        XCTAssertEqual(FrameRate.snap(Double(Float(29.97))), ntsc30)
        XCTAssertEqual(FrameRate.snap(Double(Float(30_000.0 / 1_001.0))), ntsc30)
        XCTAssertEqual(FrameRate.snap(23.976), ntsc24)
        XCTAssertEqual(FrameRate.snap(47.952), RationalRate(num: 48_000, den: 1_001))
        XCTAssertEqual(FrameRate.snap(59.94), RationalRate(num: 60_000, den: 1_001))
        XCTAssertEqual(FrameRate.snap(119.88), RationalRate(num: 120_000, den: 1_001))
        for whole in [24, 25, 30, 48, 50, 60, 100, 120] {
            XCTAssertEqual(FrameRate.snap(Double(whole) + 0.0004), RationalRate(num: Int64(whole), den: 1))
        }
        XCTAssertEqual(FrameRate.snap(12.5), RationalRate(num: 25, den: 2))
        XCTAssertEqual(FrameRate.snap(29.5), RationalRate(num: 59, den: 2))
        // Float noise on a non-standard rate is rounded to three places, never a 10^15 denominator.
        XCTAssertEqual(FrameRate.snap(Double(Float(14.985))), RationalRate(num: 2_997, den: 200))
        for bad in [0, -30, .nan, .infinity] as [Double] {
            XCTAssertThrowsError(try FrameRate.snap(bad).validate())
        }
        try FrameRate.snap(29.97).validate()
    }

    func testTimeStringsAreNeverReduced() {
        XCTAssertEqual(FrameRate.timeString(frames: 60, rate: ntsc30), "60060/30000s")
        XCTAssertEqual(FrameRate.timeString(frames: 1, rate: thirty), "1/30s")
        XCTAssertEqual(FrameRate.timeString(frames: 30, rate: thirty), "30/30s")
        XCTAssertEqual(FrameRate.timeString(frames: 0, rate: ntsc30), "0s")
        XCTAssertEqual(FrameRate.timeString(frames: 2, rate: RationalRate(num: 60, den: 2)), "2/30s")
        XCTAssertEqual(FrameRate.frameDurationString(ntsc30), "1001/30000s")
        XCTAssertEqual(FrameRate.frameDurationString(ntsc24), "1001/24000s")
        XCTAssertEqual(FrameRate.frameDurationString(RationalRate(num: 25, den: 2)), "2/25s")
        for text in ["60060/30000s", "1/30s", "0s"] { XCTAssertTrue(FrameRate.isTimeString(text), text) }
        for text in ["1.5s", "0/1", "30s", "-1/30s", "1/30", " 0s", "0s "] { XCTAssertFalse(FrameRate.isTimeString(text), text) }
    }

    func testFiveSecondsAt23976OnA2997Sequence() {
        // 5 s at 24000/1001 is 119.88 frames, floored to 119; 119 frames last 4.958 s,
        // which is 148.75 frames at 29.97, floored to 148.
        XCTAssertEqual(FrameRate.floorFrames(us: 5_000_000, rate: ntsc24), 119)
        XCTAssertEqual(FrameRate.sequenceFrames(sourceFrames: 119, source: ntsc24, sequence: ntsc30), 148)
        let plan = HandoffPlanning.planRanges([TimeIntervalUs(startUs: 0, endUs: 5_000_000)], sourceDurationUs: 20_000_000,
                                              sourceRate: ntsc24, sequenceRate: ntsc30)
        XCTAssertEqual(plan.ranges, [HandoffPlanning.PlannedRange(sourceStartFrame: 0, sourceFrames: 119, offsetFrames: 0, spineFrames: 148)])
        XCTAssertEqual(plan.endOffsetFrames, 148)
        XCTAssertEqual(FrameRate.timeString(frames: 148, rate: ntsc30), "148148/30000s")
        // Same rate is the identity.
        XCTAssertEqual(FrameRate.sequenceFrames(sourceFrames: 150, source: ntsc30, sequence: ntsc30), 150)
        // 90 frames at 29.97 are 3.003 s: 90 frames at 30.
        XCTAssertEqual(FrameRate.sequenceFrames(sourceFrames: 90, source: ntsc30, sequence: thirty), 90)
    }

    func testTimecodeParserMatchesFirstCutPro() throws {
        let ndf = try XCTUnwrap(FrameRate.parseTimecode("22:08:03:00", rate: thirty))
        XCTAssertEqual(ndf, TimecodeStart(frames: 2_390_490, dropFrame: false))
        XCTAssertEqual(seconds(ndf, thirty), RationalTime(num: 79_683, den: 1))
        XCTAssertEqual(FrameRate.timeString(frames: ndf.frames, rate: thirty), "2390490/30s")

        let df = try XCTUnwrap(FrameRate.parseTimecode("00:01:00;02", rate: ntsc30))
        XCTAssertEqual(df, TimecodeStart(frames: 1_800, dropFrame: true))
        XCTAssertEqual(seconds(df, ntsc30), RationalTime(num: 3_003, den: 50))

        // Ten drop-frame minutes at 59.94 are exactly 599.4 s: 35964 real frames.
        XCTAssertEqual(FrameRate.parseTimecode("00:10:00;00", rate: RationalRate(num: 60_000, den: 1_001))?.frames, 35_964)
        // Non-drop 29.97 counts 30 labels per second.
        XCTAssertEqual(FrameRate.parseTimecode("01:00:00:00", rate: ntsc30), TimecodeStart(frames: 108_000, dropFrame: false))
        XCTAssertEqual(FrameRate.parseTimecode("01:00:00:00", rate: ntsc24)?.frames, 86_400)
        XCTAssertEqual(FrameRate.parseTimecode(" 00:00:01:05\n", rate: RationalRate(num: 25, den: 1))?.frames, 30)

        for bad in ["00:60:00:00", "00:00:60:00", "00:00:00:30", "1:2:3", "00:00:00:00:00", "aa:00:00:00", "-1:00:00:00", "", "00:00::00"] {
            XCTAssertNil(FrameRate.parseTimecode(bad, rate: thirty), bad)
        }
        XCTAssertNil(FrameRate.parseTimecode("00:00:00:00", rate: RationalRate(num: 0, den: 1)))
    }

    func testStandardFormatNamesAndSquareMasterProjection() {
        XCTAssertEqual(FrameRate.standardFormatName(width: 1920, height: 1080, rate: ntsc30), "FFVideoFormat1080p2997")
        XCTAssertEqual(FrameRate.standardFormatName(width: 3840, height: 2160, rate: ntsc30), "FFVideoFormat3840x2160p2997")
        XCTAssertEqual(FrameRate.standardFormatName(width: 1280, height: 720, rate: RationalRate(num: 50, den: 1)), "FFVideoFormat720p50")
        XCTAssertEqual(FrameRate.standardFormatName(width: 2048, height: 1080, rate: ntsc24), "FFVideoFormat2Kp2398")
        XCTAssertEqual(FrameRate.standardFormatName(width: 3840, height: 2160, rate: RationalRate(num: 120_000, den: 1_001)), "FFVideoFormat3840x2160p11988")
        XCTAssertEqual(FrameRate.standardFormatName(width: 1920, height: 1080, rate: RationalRate(num: 60, den: 2)), "FFVideoFormat1080p30")
        XCTAssertNil(FrameRate.standardFormatName(width: 3840, height: 3840, rate: ntsc30))
        XCTAssertNil(FrameRate.standardFormatName(width: 1920, height: 1080, rate: RationalRate(num: 25, den: 2)))

        let square = FrameRate.sequenceFormat(width: 3840, height: 3840, rate: ntsc30)
        XCTAssertEqual([square.width, square.height], [3840, 2160])
        XCTAssertEqual(FrameRate.standardFormatName(width: square.width, height: square.height, rate: ntsc30), "FFVideoFormat3840x2160p2997")
        let standard = FrameRate.sequenceFormat(width: 1920, height: 1080, rate: ntsc30)
        XCTAssertEqual([standard.width, standard.height], [1920, 1080])
        let portrait = FrameRate.sequenceFormat(width: 1080, height: 1920, rate: thirty)
        XCTAssertEqual([portrait.width, portrait.height], [1920, 1080])
        let tiny = FrameRate.sequenceFormat(width: 640, height: 480, rate: thirty)
        XCTAssertEqual([tiny.width, tiny.height], [1280, 720])
        let huge = FrameRate.sequenceFormat(width: 8192, height: 8192, rate: RationalRate(num: 25, den: 1))
        XCTAssertEqual([huge.width, huge.height], [7680, 4320])
        let odd = FrameRate.sequenceFormat(width: 3840, height: 3840, rate: RationalRate(num: 25, den: 2))
        XCTAssertEqual([odd.width, odd.height], [3840, 3840])
    }

    func testAudioRateLabels() {
        XCTAssertEqual([32_000, 44_100, 48_000, 88_200, 96_000, 176_400, 192_000].compactMap(FrameRate.audioRateLabel),
                       ["32k", "44.1k", "48k", "88.2k", "96k", "176.4k", "192k"])
        XCTAssertNil(FrameRate.audioRateLabel(hz: 16_000))
        XCTAssertNil(FrameRate.audioRateLabel(hz: 22_050))
    }

    func testRationalTimeParsingAndGrid() throws {
        let t = try XCTUnwrap(RationalTime(fcpxml: "60060/30000s"))
        XCTAssertEqual(t, RationalTime(num: 1_001, den: 500))
        XCTAssertEqual(RationalTime(fcpxml: "0s"), .zero)
        XCTAssertEqual(RationalTime(fcpxml: "5s"), RationalTime(num: 5, den: 1))
        XCTAssertNil(RationalTime(fcpxml: "1/0s"))
        XCTAssertNil(RationalTime(fcpxml: "1.5s"))
        XCTAssertNil(RationalTime(fcpxml: "/30s"))
        XCTAssertTrue(t.isMultiple(of: ntsc30.frameDuration))
        XCTAssertFalse(t.isMultiple(of: thirty.frameDuration))
        XCTAssertFalse(RationalTime(num: 1, den: 30).isMultiple(of: ntsc30.frameDuration))
        XCTAssertEqual(RationalTime(num: 1, den: 30).adding(RationalTime(num: 1001, den: 30000)), RationalTime(num: 2001, den: 30000))
        XCTAssertNil(RationalTime(num: Int64.max / 2, den: 1).adding(RationalTime(num: Int64.max / 2 + 10, den: 1)))
        XCTAssertLessThan(RationalTime(num: 1, den: 30), RationalTime(num: 1001, den: 30000))
    }

    private func seconds(_ start: TimecodeStart, _ rate: RationalRate) -> RationalTime {
        RationalTime(num: start.frames * rate.den, den: rate.num)
    }

    func testPhoneAveragesArePlacedOnThePresetTheyApproximate() {
        let ntsc = RationalRate(num: 30_000, den: 1_001)
        // iPhone averages from a real shoot: 29.991, 29.573, 27.579 (low light), 23.99.
        XCTAssertEqual(FrameRate.placementRate(RationalRate(num: 29_991, den: 1_000), variable: true), ntsc)
        XCTAssertEqual(FrameRate.placementRate(RationalRate(num: 29_573, den: 1_000), variable: true), ntsc)
        XCTAssertEqual(FrameRate.placementRate(RationalRate(num: 27_579, den: 1_000), variable: true), ntsc)
        XCTAssertEqual(FrameRate.placementRate(RationalRate(num: 2_399, den: 100), variable: true), RationalRate(num: 24_000, den: 1_001))
        XCTAssertEqual(FrameRate.placementRate(RationalRate(num: 30, den: 1), variable: true), RationalRate(num: 30, den: 1), "a preset keeps itself")
        XCTAssertEqual(FrameRate.placementRate(RationalRate(num: 25, den: 2), variable: false), RationalRate(num: 25, den: 2), "a constant odd rate keeps itself")
    }

    func testSequenceNeverBecomesDCI() {
        let ntsc = RationalRate(num: 30_000, den: 1_001)
        XCTAssertEqual(FrameRate.sequenceFormat(width: 2160, height: 2160, rate: ntsc).width, 1920)
        XCTAssertEqual(FrameRate.sequenceFormat(width: 3840, height: 3840, rate: ntsc).height, 2160)
        XCTAssertEqual(FrameRate.sequenceFormat(width: 1206, height: 2622, rate: ntsc).width, 1920)
    }
}
