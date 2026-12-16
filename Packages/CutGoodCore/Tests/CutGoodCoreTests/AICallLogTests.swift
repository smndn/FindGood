import XCTest
@testable import CutGoodCore

/// The AI call log (Settings › AI): every call kept with its prompt and reply, listed by job, newest first, under the
/// task's job and context, and pruned by age and size.
final class AICallLogTests: XCTestCase {
    var folder: URL!

    override func setUp() {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("cutgood-ai-calls-\(UUID().uuidString)", isDirectory: true)
        AICallLog.folderForTesting = folder
    }

    override func tearDown() {
        AICallLog.folderForTesting = nil
        try? FileManager.default.removeItem(at: folder)
    }

    func testNothingIsKeptInTestsWithoutAFolder() {
        AICallLog.folderForTesting = nil
        XCTAssertFalse(AICallLog.keeps)
    }
}
