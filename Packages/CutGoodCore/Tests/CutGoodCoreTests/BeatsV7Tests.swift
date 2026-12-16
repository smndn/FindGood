import XCTest
@testable import CutGoodCore

/// Beats v7 (`findgood.beats.v7`, docs/OVERLAY_ON_THE_WORDS.md "v7: findable beats"): from the live Scoot Segment 1
/// sheet, 69 beats in 373 s (31 under 5 s), two with the same picture, `match` naming another airline than `see`,
/// pictures that exist in one place only, and Simon's direction glued onto `see`.
final class BeatsV7Tests: XCTestCase {
    // MARK: 1. Density

    // MARK: Never two beats with the same see

    // MARK: 2. The fallback ladder

    // MARK: 3. match agrees with see

    // MARK: 4. Unfilmable is made

    // MARK: 5. Simon's direction

    // MARK: 6. Parts in parallel, each kept

    /// Three parts of 60 lines of 12 words, a blank line between.
    static let threeParts: String = (1...3).map { part in
        (1...60).map { "Part \(part) line \($0) tells how the airline grew its fleet over the years." }.joined(separator: "\n")
    }.joined(separator: "\n\n")

    static func reply(to prompt: String) -> String {
        let part = ["lines 1 to 61", "lines 62 to 122", "lines 123 to 182"].firstIndex { prompt.contains($0) }.map { $0 + 1 } ?? 0
        let line = [1, 62, 123][max(0, part - 1)]
        return #"{"beats":[{"line":\#(line),"words":"Part \#(part) line 1 tells how the airline grew its fleet over the years.","see":"Fleet \#(part)","want":"video","queries":["fleet"]}]}"#
    }

    func testAPartIsAtMostAbout900WordsEvenWithNoPause() {
        let script = (1...100).map { "Line \($0) tells how the airline grew its fleet over the years." }.joined(separator: "\n")
        let parts = BeatBreaker.parts(script)
        XCTAssertEqual(parts.count, 2, "1,200 words with no blank line: cut at 900")
        XCTAssertEqual(parts.first?.last, 75)
        XCTAssertEqual(BeatBreaker.partTimeoutSeconds, 1_200)
    }

    // MARK: 7. Older sheets stay
}
