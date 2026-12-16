import XCTest
@testable import CutGoodCore

/// The new flow's beats start on the name (Simon, 2026-10-06: "I wanted the beat to start when I say
/// Singapore Airlines, and it was starting a couple of words earlier"): `BeatBreaker.startedOnNames`,
/// through `run(transcript:onNames:)`, the review page's spans and the seeded timeline.
final class BeatOnTheNameTests: XCTestCase {
    /// Five sentences, a word every 0.4 s (each 0.3 s long), a sentence starting 1 s after the last word of the one before.
    static let sentences = [
        "Long-haul flying was a prestige business for every flag carrier.",
        "And of course Singapore Airlines flew only the longest of routes.",
        "Its jets crossed whole oceans without a stop on the way.",
        "Then Qantas answered with the Kangaroo Route to London.",
        "It was a hit with Boeing.",
    ]

    /// The model's reply as Simon saw it: every beat starts on its sentence, a name a few words in.
    static let reply = #"""
    {"beats":[
     {"line":1,"words":"Long-haul flying was a prestige business for every flag carrier.","see":"Airliners at a 1970s gate","want":"video","speed":"steady"},
     {"line":2,"words":"And of course Singapore Airlines flew only the longest of routes.","see":"Singapore Airlines A340-500","want":"video","anchor":"Singapore Airlines","subject":{"kind":"airline","name":"Singapore Airlines","mustShow":"specific"},"speed":"quick"},
     {"line":3,"words":"Its jets crossed whole oceans without a stop on the way.","see":"A jet over the ocean","want":"video","subject":{"kind":"generic","name":"jets","mustShow":"illustrative"},"speed":"steady"},
     {"line":4,"words":"Then Qantas answered with the Kangaroo Route to London.","see":"Qantas 747 at Heathrow","want":"video","anchor":"Qantas","subject":{"kind":"airline","name":"Qantas","mustShow":"specific"},"speed":"quick"},
     {"line":5,"words":"It was a hit with Boeing.","see":"Boeing factory","want":"video","anchor":"Boeing","subject":{"kind":"company","name":"Boeing","mustShow":"specific"},"speed":"quick"}
    ],"people":[],"languages":[]}
    """#

    func testThePromptAsksForBeatsThatBeginOnTheName() {
        let prompt = BeatBreaker.prompt(script: "x", part: .init(first: 1, last: 1), instructions: "", wants: Beat.Want.allCases, shotLength: .standard)
        XCTAssertTrue(prompt.contains("A mention beat's words begin on the name itself, where its subject is first said, not at the start of the sentence"))
        XCTAssertTrue(prompt.contains("\"And of course\" ends the beat before. Split beats on the prominent names, not on sentence ends."))
        XCTAssertFalse(prompt.contains("start at the clause that holds the mention"))
        XCTAssertFalse(prompt.contains("—"), "no em-dashes")
        XCTAssertEqual(BeatBreaker.promptVersion, "findgood.beats.v7")
    }

    // MARK: Lingering (Simon: "too frenetic, some are 2 seconds")

    func testTheNewFlowPromptAsksForBeatsAtLeastTheShortestLong() {
        let part = BeatBreaker.Part(first: 1, last: 1)
        let voiceover = BeatBreaker.Voiceover(numbered: "1| x", minBeatSeconds: 5)
        let prompt = BeatBreaker.prompt(script: "x", part: part, instructions: "", wants: Beat.Want.allCases, shotLength: .standard, voiceover: voiceover)
        XCTAssertTrue(prompt.contains("- Every beat is on screen at least 5 seconds, about 13 words of narration or more"), prompt)
        XCTAssertTrue(prompt.contains("A name beat runs on past its clause into the words that follow"))
        XCTAssertTrue(prompt.contains("Two names said within 5 seconds of each other share one beat, anchored on the first."))
        XCTAssertFalse(prompt.contains("however short"))
        XCTAssertFalse(prompt.contains("—"))
        let old = BeatBreaker.prompt(script: "x", part: part, instructions: "", wants: Beat.Want.allCases, shotLength: .standard,
                                     voiceover: BeatBreaker.Voiceover(numbered: "1| x"))
        XCTAssertFalse(old.contains("Every beat is on screen at least"), "the old flow's prompt is as it was")
    }
}
