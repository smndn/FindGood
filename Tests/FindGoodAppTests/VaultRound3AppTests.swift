import XCTest
@testable import FindGoodKit
@testable import FindGoodApp

/// Review round 3, the app's part: the words for a clear folder (F15) and Settings › Home base's fixture (the switch
/// and "Trips go to" on a running base).
@MainActor
final class VaultRound3AppTests: XCTestCase {
    func testF15_TheClearWordsSpeakForTheFolderNotTheCards() {
        XCTAssertEqual(IngestTrip.allSafeWords, "Every recording FindGood found on this folder is safe to clear.")
        XCTAssertFalse(IngestTrip.allSafeWords.lowercased().contains("card"))
    }

    func testTheRunningBaseFixtureIsOnAndFilesTripsSomewhere() {
        let model = VaultBaseModel(service: VaultBaseFixture(.base))
        XCTAssertTrue(model.isBase, "the switch is drawn from isBase")
        XCTAssertTrue(model.running)
        XCTAssertNotNil(model.masterRoot, "a running base showed \"Trips go to: Not chosen yet\"")
    }
}
