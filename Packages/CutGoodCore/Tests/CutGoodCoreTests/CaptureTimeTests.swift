import XCTest
@testable import CutGoodCore

/// Reading when a clip was really recorded: QuickTime's creation date with its zone, the
/// container's `creation_time`, ffprobe's tags, and old sources and shoots without them.
final class CaptureTimeTests: XCTestCase {
    private func utc(_ text: String) -> Date { ISO8601DateFormatter().date(from: text)! }

    func testDatesWithAndWithoutZones() throws {
        let iphone = try XCTUnwrap(CaptureTime.parse("2025-03-14T09:12:33+0800"))
        XCTAssertEqual(iphone.date, utc("2025-03-14T01:12:33Z")); XCTAssertEqual(iphone.utcOffsetMinutes, 480)
        XCTAssertEqual(CaptureTime.parse("2025-03-14T09:12:33+08:00")?.date, utc("2025-03-14T01:12:33Z"))
        XCTAssertEqual(CaptureTime.parse("2025-03-14T09:12:33+08")?.utcOffsetMinutes, 480)
        XCTAssertEqual(CaptureTime.parse("2025-03-13T20:42:33-0530")?.utcOffsetMinutes, -330)
        XCTAssertEqual(CaptureTime.parse("2025-03-13T20:42:33-0530")?.date, utc("2025-03-14T02:12:33Z"))
        let container = try XCTUnwrap(CaptureTime.parse("2025-03-14T01:12:33.000000Z"))
        XCTAssertEqual(container.date, utc("2025-03-14T01:12:33Z")); XCTAssertEqual(container.utcOffsetMinutes, 0)
        XCTAssertEqual(CaptureTime.parse("2025-03-14T01:12:33.5Z")?.date, utc("2025-03-14T01:12:33Z").addingTimeInterval(0.5))
        let bare = try XCTUnwrap(CaptureTime.parse("2025-03-14 01:12:33"))
        XCTAssertEqual(bare.date, utc("2025-03-14T01:12:33Z"), "no zone reads as UTC"); XCTAssertNil(bare.utcOffsetMinutes)
        XCTAssertEqual(CaptureTime.parse("2025:03:14 01:12:33")?.date, utc("2025-03-14T01:12:33Z"), "EXIF style")
        XCTAssertEqual(CaptureTime.parse("2025-03-14T01:12")?.date, utc("2025-03-14T01:12:00Z"))
        for bad in ["", "yesterday", "1904-01-01T00:00:00Z", "1970-01-01T00:00:00Z", "2025-02-30T10:00:00Z", "2025-13-01T10:00:00Z",
                    "2025-03-14T25:00:00Z", "2025-03-14T09:12:33+1600"] {
            XCTAssertNil(CaptureTime.parse(bad), bad)
        }
    }

    func testQuickTimeLocalTimeKeepsItsZoneAndContainerTimesDoNot() throws {
        let local = try XCTUnwrap(CaptureTime.quickTime("2025-03-14T09:12:33+0800"))
        XCTAssertEqual(local.source, .quicktimeLocal); XCTAssertEqual(local.utcOffsetMinutes, 480); XCTAssertTrue(local.source.hasZone)
        let zulu = try XCTUnwrap(CaptureTime.container("2025-03-14T09:12:33.000000Z"))
        XCTAssertEqual(zulu.source, .containerUTC); XCTAssertNil(zulu.utcOffsetMinutes, "Z is what cameras write whatever their clock")
        XCTAssertEqual(CaptureTime.container(date: utc("2025-03-14T09:12:33Z"))?.source, .containerUTC)
        XCTAssertNil(CaptureTime.container(date: Date(timeIntervalSince1970: -2_082_844_800)), "QuickTime's 1904 epoch: a clock never set")
    }

    func testFFprobeTagsQuickTimeFirstThenContainerThenStream() throws {
        func report(_ format: [String: String], stream: [String: String] = [:]) throws -> ProbeSupport.FFprobeReport {
            let json: [String: Any] = ["streams": [["index": 0, "codec_type": "video", "tags": stream]], "format": ["tags": format]]
            return try ProbeSupport.parseFFprobe(JSONSerialization.data(withJSONObject: json))
        }
        let iphone = try report(["creation_time": "2025-03-14T01:12:34.000000Z", "com.apple.quicktime.creationdate": "2025-03-14T09:12:33+0800"])
        XCTAssertEqual(iphone.formatCreationTime, "2025-03-14T01:12:34.000000Z")
        XCTAssertEqual(CaptureTime.reading(from: iphone), CaptureTimeReading(date: utc("2025-03-14T01:12:33Z"), source: .quicktimeLocal, utcOffsetMinutes: 480))
        let gopro = try report(["creation_time": "2025-03-14T17:12:33.000000Z"], stream: ["creation_time": "2025-03-14T17:12:30.000000Z"])
        XCTAssertEqual(CaptureTime.reading(from: gopro), CaptureTimeReading(date: utc("2025-03-14T17:12:33Z"), source: .containerUTC))
        let streamOnly = try report([:], stream: ["CREATION_TIME": "2025-03-14T17:12:30Z"])
        XCTAssertEqual(streamOnly.streams.first?.creationTime, "2025-03-14T17:12:30Z")
        XCTAssertEqual(CaptureTime.reading(from: streamOnly)?.date, utc("2025-03-14T17:12:30Z"))
        XCTAssertNil(CaptureTime.reading(from: try report(["creation_time": "1970-01-01T00:00:00.000000Z"])), "an unset clock is no time")
    }
}
