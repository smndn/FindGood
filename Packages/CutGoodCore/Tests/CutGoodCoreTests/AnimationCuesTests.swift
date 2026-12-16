import XCTest
@testable import CutGoodCore

/// Automatic word cues (2026-10-06): a made beat lands every place, name and number on the word it
/// is said, and the planner plans from what is said.
final class AnimationWordCuesTests: XCTestCase {
    // MARK: The planner

    func testAlsoFootageIsReadOnlyForMadeBeatsAndWrittenOnlyWhenTrue() throws {
        let reply = #"{"beats":[{"line":1,"words":"Scoot flies to Athens.","see":"Map of the route to Athens","want":"map","alsoFootage":true,"note":"A first flight landing would do too."},{"line":2,"words":"It landed.","see":"The landing","want":"video","alsoFootage":true}]}"#
        let task = BeatBreaker.task(script: "Scoot flies to Athens.\nIt landed.", part: .init(first: 1, last: 2), instructions: "", wants: Beat.Want.allCases)
        let beats = try task.parse(reply).beats
        XCTAssertEqual(beats.map(\.alsoFootage), [true, nil])
        let json = String(data: try JSONEncoder().encode(beats), encoding: .utf8)!
        XCTAssertEqual(json.components(separatedBy: "alsoFootage").count, 2, "written once, for the true one")
        let findGood = BeatBreaker.task(script: "Scoot flies to Athens.\nIt landed.", part: .init(first: 1, last: 2), instructions: "")
        XCTAssertTrue(try findGood.parse(reply).beats.allSatisfy { $0.alsoFootage == nil })
    }

    // MARK: Planned from the voiceover
}
