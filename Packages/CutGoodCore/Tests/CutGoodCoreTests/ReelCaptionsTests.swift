import XCTest
@testable import CutGoodCore

/// A reel's captions: the iPhone's settings and line layout, over the reel's own words.
final class ReelCaptionsTests: XCTestCase {
    private let ms: Int64 = 1_000

    func testCaptionsAreOnInTheLowerThirdAboveThePlatformsButtons() throws {
        let captions = ReelCaptions()
        XCTAssertTrue(captions.isOn)
        XCTAssertEqual(captions.style, .highlight); XCTAssertEqual(captions.size, .medium)
        XCTAssertEqual(captions.centerY, ReelSafeArea.captionsCenterY, accuracy: 1e-9)
        XCTAssertGreaterThan(captions.centerY, ReelSafeArea.captionsTop); XCTAssertLessThan(captions.centerY, ReelSafeArea.captionsBottom)
        // A style a newer CutGood added, or a missing key, falls back to the default.
        let read = try JSONDecoder().decode(ReelCaptions.self, from: Data(#"{"style": "neon", "centerY": 0.5}"#.utf8))
        XCTAssertEqual(read, ReelCaptions(isOn: true, style: .highlight, size: .medium, centerY: 0.5))
        XCTAssertThrowsError(try ReelCaptions(centerY: 0.99).validate())
        XCTAssertEqual(CaptionSize.large.fontFraction, 0.08)
    }
}
