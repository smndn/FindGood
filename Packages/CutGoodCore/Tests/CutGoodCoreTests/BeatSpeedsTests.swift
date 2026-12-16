import XCTest
@testable import CutGoodCore

/// Beat speeds (`Beat.Speed`): quick, steady and linger, each with its range in the channel's shot
/// length; maps and animations run on past their words; no quotations written out on screen.
final class BeatSpeedsTests: XCTestCase {
    func beat(_ id: String, _ start: Double, _ end: Double, want: Beat.Want = .video, speed: Beat.Speed? = nil) -> Beat {
        var beat = Beat(id: id, line: 1, words: id, see: "see \(id)", want: want)
        beat.timing = BeatTiming(startUs: Int64(start * 1_000_000), endUs: Int64(end * 1_000_000), matched: 1)
        beat.speed = speed
        return beat
    }

    func option(_ beat: String, _ clip: String, start: Double = 10, duration: Double? = 60, still: Bool = false) -> GJHuntResult {
        GJHuntResult(id: "r-\(beat)-\(clip)", beat_id: beat, rank: 0, clip_id: clip, library_kind: "broll", library_name: "FindGood",
                     relative_path: "Found/\(clip).mp4", media: still ? "still" : "video", title: clip, fit: "exact",
                     moments: [GJMoment(start: still ? nil : start, end: still ? nil : start + 6)], duration: duration)
    }

    func plan(_ beats: [Beat], results: [String: [GJHuntResult]], rule: ShotLength? = .standard, lengthUs: Int64 = 20_000_000) -> [PlacementSlot] {
        Placement.plan(beats: beats, results: results, picks: [:], shotLength: rule, voiceoverUs: lengthUs) { _, _, _ in ("", nil) }
    }

    func seconds(_ slots: [PlacementSlot]) -> [[Double]] { slots.map { [Double($0.startUs) / 1_000_000, Double($0.endUs) / 1_000_000] } }

    // MARK: The ranges

    func testEachSpeedHasItsRangeAndAnOldFileTakesTheStandardOnes() throws {
        let rule = ShotLength.standard
        XCTAssertEqual(rule.range(nil), ShotLength.Range(3, 5), "no speed is the channel's shot length, as before speeds")
        XCTAssertEqual(rule.range(.quick), ShotLength.Range(3, 5))
        XCTAssertEqual(rule.range(.steady), ShotLength.Range(5, 8))
        XCTAssertEqual(rule.range(.linger), ShotLength.Range(8, 20))
        XCTAssertEqual(rule.rule(for: .linger).maxUs, 20_000_000)
        let old = try JSONDecoder().decode(ShotLength.self, from: Data(#"{"on":true,"minSeconds":2,"maxSeconds":4}"#.utf8))
        XCTAssertEqual(old.range(.quick), ShotLength.Range(2, 4))
        XCTAssertEqual(old.range(.linger), ShotLength.Range(8, 20))
        let kept = try JSONDecoder().decode(ShotLength.self, from: JSONEncoder().encode(ShotLength(on: true, minSeconds: 3, maxSeconds: 5, linger: .init(10, 25))))
        XCTAssertEqual(kept.linger, ShotLength.Range(10, 25))
        XCTAssertEqual(ShotLength.Range(9, 4).maxSeconds, 9, "the max is never under the min")
    }

    // MARK: Placement

    func testALingeringMapCoversTheFootageAfterItButNotTheNextMention() {
        let map = beat("B001", 0, 2.6, want: .map, speed: .linger)
        let after = beat("B002", 2.6, 12)
        let slots = plan([map, after], results: ["B002": [option("B002", "c")]]).filter { $0.beatId != nil }
        XCTAssertEqual(seconds(slots)[0], [0, 8], "the map plays 8 s")
        XCTAssertEqual(seconds(slots)[1].first, 8, "the footage after it starts when the map ends")
        // The next made beat bounds it.
        let next = beat("B002", 4, 12, want: .animation)
        XCTAssertEqual(seconds(plan([map, next], results: [:]).filter { $0.beatId == "B001" }), [[0, 4]])
        // So does the end of the voiceover, and it is not run on with the shot length off.
        XCTAssertEqual(seconds(plan([map], results: [:], lengthUs: 5_000_000).filter { $0.beatId != nil }), [[0, 5]])
        XCTAssertEqual(seconds(plan([map], results: [:], rule: ShotLength(on: false, minSeconds: 3, maxSeconds: 5)).filter { $0.beatId != nil }), [[0, 2.6]])
    }

    func testFootageIsPacedByItsSpeed() {
        let long = ["B001": [option("B001", "a", duration: 60), option("B001", "b"), option("B001", "c"), option("B001", "d")]]
        func shots(_ speed: Beat.Speed?) -> Int { plan([beat("B001", 0, 12, speed: speed)], results: long).filter { $0.beatId == "B001" }.count }
        XCTAssertEqual(shots(nil), 3, "no speed: every 3–5 s")
        XCTAssertEqual(shots(.quick), 3)
        XCTAssertEqual(shots(.steady), 2, "every 5–8 s")
        XCTAssertEqual(shots(.linger), 1, "a long enough clip holds the whole 12 s")
        // A clip too short to hold it, or a still, is paced as steady.
        let short = ["B001": [option("B001", "a", start: 10, duration: 15), option("B001", "b")]]
        XCTAssertEqual(plan([beat("B001", 0, 12, speed: .linger)], results: short).filter { $0.beatId == "B001" }.count, 2)
        let still = ["B001": [option("B001", "a", still: true), option("B001", "b")]]
        XCTAssertEqual(plan([beat("B001", 0, 12, speed: .linger)], results: still).filter { $0.beatId == "B001" }.count, 2)
    }

    // MARK: The planner

    func testTheReplysSpeedIsReadAndMadeBeatsLingerByDefault() throws {
        let reply = #"{"beats":[{"line":1,"words":"Routes to China, Korea and Australia.","see":"A map of the routes","want":"map"},"#
            + #"{"line":1,"words":"A line.","see":"A plane","want":"video","speed":"Quick"},"#
            + #"{"line":1,"words":"Another.","see":"Chart of passengers","want":"graphic"}],"people":[],"languages":[]}"#
        let script = "Routes to China, Korea and Australia. A line. Another."
        let task = BeatBreaker.task(script: script, part: .init(first: 1, last: 1), instructions: "", wants: Beat.Want.allCases)
        let beats = try task.parse(reply).beats
        XCTAssertEqual(beats.map(\.speed), [.linger, .quick, .steady])
        let findGood = BeatBreaker.task(script: script, part: .init(first: 1, last: 1), instructions: "")
        XCTAssertEqual(try findGood.parse(reply).beats[0].speed, nil, "FindGood's own sheets are left as they came")
        let unknown = try JSONDecoder().decode(Beat.Speed.self, from: Data(#""glacial""#.utf8))
        XCTAssertEqual(unknown, .steady)
    }

    func testQuotesAreNotWrittenOutOnScreen() {
        let all = Beat.Want.allCases
        let quote = Beat(id: "B1", line: 1, words: "x", see: "On-screen text: the quote from the CEO", want: .video)
        XCTAssertEqual(BeatBreaker.agreeWantWithSee(quote, wants: all).want, .video, "a quotation is shown as its speaker")
        let card = Beat(id: "B1", line: 1, words: "x", see: "Graphic: a pull quote card of his words", want: .video)
        XCTAssertEqual(BeatBreaker.agreeWantWithSee(card, wants: all).want, .video)
        let prompt = BeatBreaker.prompt(script: "x", part: .init(first: 1, last: 1), instructions: "", wants: all)
        XCTAssertFalse(prompt.contains("a quote,"))
        XCTAssertTrue(prompt.contains("never puts a quotation or the narration's own words on screen"))
        XCTAssertTrue(prompt.contains("roughly 20 to 50 words"))
    }
}
