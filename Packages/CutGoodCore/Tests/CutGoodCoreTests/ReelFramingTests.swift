import XCTest
import CoreGraphics
@testable import CutGoodCore

/// How pictures fill the vertical frame (SHORTS_PLAN.md §2, §3), onto 1080×1920.
final class ReelFramingTests: XCTestCase {
    private let canvas = CGSize(width: 1080, height: 1920)
    private let wide = CGSize(width: 1920, height: 1080)
    /// The 360 camera's square frame.
    private let square = CGSize(width: 1440, height: 1440)
    private let tall = CGSize(width: 1080, height: 1920)

    // MARK: Crop

    // MARK: Blur

    // MARK: Stack

    // MARK: Overlay items

    // MARK: Reading and writing

    func testFramingIsWrittenByModeAndANewerModeShowsTheWholePicture() throws {
        let crop = ReelFraming.crop(centerX: 0.25, centerY: 0.5, zoom: 1.5)
        let json = String(decoding: try VideoProjectStore.encoder().encode(crop), as: UTF8.self)
        XCTAssertTrue(json.contains("\"mode\" : \"crop\"") && json.contains("\"zoom\" : 1.5"))
        for framing in [crop, .blur, .stack] {
            XCTAssertEqual(try JSONDecoder().decode(ReelFraming.self, from: try JSONEncoder().encode(framing)), framing)
        }
        XCTAssertEqual(try JSONDecoder().decode(ReelFraming.self, from: Data(#"{"mode": "track"}"#.utf8)), .blur)
        XCTAssertEqual(try JSONDecoder().decode(ReelFraming.self, from: Data(#"{"mode": "crop"}"#.utf8)), .centred)
        XCTAssertThrowsError(try ReelFraming.crop(centerX: 1.2, centerY: 0.5, zoom: 1).validate())
        XCTAssertThrowsError(try ReelFraming.crop(centerX: 0.5, centerY: 0.5, zoom: 9).validate())
        XCTAssertNoThrow(try ReelFraming.stack.validate())
    }
}
