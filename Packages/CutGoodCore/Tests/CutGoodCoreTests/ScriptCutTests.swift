import XCTest
@testable import CutGoodCore

/// Stands in for the AI: reads the prompt's transcript and part note, cuts every "uh" it may cut,
/// and cuts the first of two readings of `phrase` when that reading starts where it may cut.
private final class FakeEditor {
    var prompts: [String] = []
    var cutsPerReply: [Int] = []
    var phrase: [String] = []
    var replies: [String] = []  // Given replies first, in order; then the fake's own judgement.

    func ask(_ prompt: String) async throws -> String {
        prompts.append(prompt)
        if !replies.isEmpty { return replies.removeFirst() }
        let lines = prompt.components(separatedBy: "TRANSCRIPT (one word per line, in order)\n")[1].components(separatedBy: "\n")
        let shown = lines.compactMap { line -> (id: String, text: String)? in
            guard let object = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] else { return nil }
            return (object["id"] as! String, object["text"] as! String)
        }
        var firstEditable = 0, lastEditable = shown.count - 1
        if let match = prompt.range(of: #"Cut words from id (\S+) through id (\S+)\."#, options: .regularExpression) {
            let parts = prompt[match].components(separatedBy: " ")
            let first = parts[4], last = String(parts[7].dropLast())
            firstEditable = shown.firstIndex { $0.id == first }!
            lastEditable = shown.firstIndex { $0.id == last }!
        }
        var cut = Set<Int>()
        for index in firstEditable...lastEditable where shown[index].text == "uh" { cut.insert(index) }
        if !phrase.isEmpty {
            let starts = (0...max(0, shown.count - phrase.count)).filter { start in
                shown.count >= phrase.count && (0..<phrase.count).allSatisfy { shown[start + $0].text == phrase[$0] }
            }
            if starts.count >= 2, starts[0] >= firstEditable, starts[0] <= lastEditable {
                for offset in 0..<phrase.count { cut.insert(starts[0] + offset) }
            }
        }
        var rows: [String] = []
        var index = 0
        let sorted = cut.sorted()
        while index < sorted.count {
            var end = index
            while end + 1 < sorted.count && sorted[end + 1] == sorted[end] + 1 { end += 1 }
            rows.append(#"{"startWordId":"\#(shown[sorted[index]].id)","endWordId":"\#(shown[sorted[end]].id)","reason":"stumble"}"#)
            index = end + 1
        }
        cutsPerReply.append(rows.count)
        return #"{"cuts":[\#(rows.joined(separator: ","))]}"#
    }
}

final class ScriptCutTests: XCTestCase {
    private func word(_ id: String, _ text: String, _ index: Int) -> TranscriptWord {
        TranscriptWord(id: id, text: text, startUs: Int64(index) * 300_000, endUs: Int64(index) * 300_000 + 250_000, sourceIndex: index)
    }

    // MARK: The wording

    func testTheInstructionIsTheTakeEditorsWordingForEveryChoice() {
        let strict = "Follow the attached script as closely as recorded speech allows. Remove off-script additions, mistakes and duplicate attempts; keep the best complete reading. Never invent missing words, reorder speech or cut a word merely to disguise a mismatch."
        let balanced = "Follow the attached script, allowing small natural paraphrases that preserve its meaning. Remove mistakes, abandoned attempts, duplicates and unrelated tangents."
        let loose = "Use the attached script only as a rough reference. Keep useful improvisation and natural phrasing; remove mistakes, abandoned attempts and unnecessary repetitions."
        let splices = "Every cut is a splice in the audio, and a splice between words spoken without a pause is often audible: cut whole attempts and phrases where there is a pause, and do not carve single words out of a fluent phrase only to match the script's wording. A stutter, a doubled word or a slip that is then corrected still goes, pause or not."
        let golden: [ScriptAIAdherence: String] = [.strict: strict + " " + splices, .balanced: balanced + " " + splices, .loose: loose + " " + splices]
        for tight in [false, true] {
            XCTAssertEqual(ScriptCut.instruction(adherence: nil, notes: "", tightPacing: tight), "")
            XCTAssertEqual(ScriptCut.instruction(adherence: nil, notes: "Keep the ending.", tightPacing: tight), "Keep the ending.")
            for adherence in ScriptAIAdherence.allCases {
                XCTAssertEqual(ScriptCut.instruction(adherence: adherence, notes: "", tightPacing: tight), golden[adherence])
                XCTAssertEqual(ScriptCut.instruction(adherence: adherence, notes: "Keep the ending.", tightPacing: tight),
                               golden[adherence]! + "\n\nAdditional cutting notes: Keep the ending.")
            }
        }
    }

    func testNoScriptLeavesTheNotesAlone() async throws {
        let fake = FakeEditor()
        _ = try await ScriptCut.run(sources: [.init(id: "take", words: [word("w1", "hi", 0)])], script: "  \n", adherence: .strict,
                                    notes: "Just tidy.", ask: fake.ask)
        XCTAssertTrue(fake.prompts[0].contains(#""cuttingNotes":"Just tidy.""#))
        XCTAssertFalse(fake.prompts[0].contains("scriptContext"))
    }

    func testSpeechTheTranscriptMissedIsExplainedOnlyWhenThereIsSome() async throws {
        let plain = FakeEditor()
        _ = try await ScriptCut.run(sources: [.init(id: "t", words: [word("w1", "hi", 0)])], script: "Hi.", ask: plain.ask)
        XCTAssertFalse(plain.prompts[0].contains("not in the first transcript"))

        var mark = word("w2:u0", MissedSpeech.text, 1); mark.type = "audio_event"; mark.flags = [MissedSpeech.flag]
        let marked = FakeEditor()
        _ = try await ScriptCut.run(sources: [.init(id: "t", words: [word("w1", "His", 0), mark, word("w2", "name", 2)])], script: "His name.", ask: marked.ask)
        XCTAssertTrue(marked.prompts[0].contains("Some tokens were not in the first transcript"))
        XCTAssertTrue(marked.prompts[0].contains(MissedSpeech.flag) && marked.prompts[0].contains(ShootAlignment.repeatFlag))
        XCTAssertTrue(marked.prompts[0].contains(#""flags":["untranscribed-speech"]"#), "the mark goes to the AI with its flag")
    }

    // MARK: Sources

    func testACutAcrossTwoRecordingsIsACutInEach() async throws {
        let first = [word("a", "The", 0), word("b", "river", 1)]
        let second = [word("a", "the", 0), word("b", "river", 1)]
        let fake = FakeEditor()
        fake.replies = [#"{"cuts":[{"startWordId":"r1-b","endWordId":"r2-a","reason":"restart"}]}"#]
        let result = try await ScriptCut.run(sources: [.init(id: "one", words: first), .init(id: "two", words: second)], script: nil, ask: fake.ask)
        XCTAssertEqual(result.sources[0].cuts, [ScriptCut.Cut(wordIDs: ["b"], reason: "restart")])
        XCTAssertEqual(result.sources[1].cuts, [ScriptCut.Cut(wordIDs: ["a"], reason: "restart")])
    }

    // MARK: Parts

    /// 3,000 words, 400 of them "uh", and a line read twice with the first reading across the
    /// first part's edge (spoken words 398 to 402 of a 400-word part).
    private func longTranscript() -> (words: [TranscriptWord], removable: Set<String>, firstReading: [String], phrase: [String]) {
        let phrase = ["the", "river", "floods", "every", "spring"]
        var texts = (0..<3_000).map { "word\($0)" }
        let readings = 397..<407
        for (offset, index) in readings.enumerated() { texts[index] = phrase[offset % phrase.count] }
        var removable = Set<String>()
        for index in 0..<3_000 where index % 7 == 3 && !readings.contains(index) && removable.count < 400 {
            texts[index] = "uh"; removable.insert("w\(index)")
        }
        let words = texts.enumerated().map { word("w\($0.offset)", $0.element, $0.offset) }
        return (words, removable, (397..<402).map { "w\($0)" }, phrase)
    }

    func testWithoutPartsTheSameTranscriptNeedsMoreCutsThanAReplyMayHold() async {
        let long = longTranscript()
        let fake = FakeEditor()
        do {
            _ = try await ScriptCut.run(sources: [.init(id: "vo", words: long.words)], script: nil,
                                        batching: .init(coreWords: 5_000, contextWords: 0), ask: fake.ask)
            XCTFail("A reply of 400 cuts must be refused")
        } catch {
            XCTAssertEqual(error.localizedDescription, "The AI's reply couldn't be used: too many cuts.")
        }
        XCTAssertEqual(fake.cutsPerReply, [400, 400])
    }

    func testACutIntoWordsAnEarlierPartKeptIsRefused() async {
        let words = (0..<10).map { word("w\($0)", "word\($0)", $0) }
        let fake = FakeEditor()
        fake.replies = [#"{"cuts":[]}"#, #"{"cuts":[{"startWordId":"w3","endWordId":"w5","reason":"x"}]}"#,
                        #"{"cuts":[{"startWordId":"w4","endWordId":"w5","reason":"x"}]}"#]
        do {
            _ = try await ScriptCut.run(sources: [.init(id: "t", words: words)], script: nil,
                                        batching: .init(coreWords: 5, contextWords: 2), ask: fake.ask)
            XCTFail("Kept words must stay kept")
        } catch {
            XCTAssertEqual(error.localizedDescription,
                           "The AI's reply couldn't be used: a cut removes words already kept from the part before (part 2 of 2).")
        }
        XCTAssertEqual(fake.prompts.count, 3)
    }

    // MARK: Bad replies

    func testTwoBadRepliesFailPlainly() async {
        let fake = FakeEditor()
        fake.replies = ["Sure! I'd cut the um.", #"{"cuts":[{"startWordId":"w1""#]
        do {
            _ = try await ScriptCut.run(sources: [.init(id: "t", words: [word("w1", "um", 0)])], script: nil, ask: fake.ask)
            XCTFail("Two bad replies must fail")
        } catch {
            XCTAssertEqual(error.localizedDescription, "The AI's reply couldn't be used: it wasn't the JSON asked for.")
        }
        XCTAssertEqual(fake.prompts.count, 2)
    }

    func testTheAsksOwnFailuresArePassedOn() async {
        do {
            _ = try await ScriptCut.run(sources: [.init(id: "t", words: [word("w1", "um", 0)])], script: nil) { _ in throw RunnerFailure.noRunner }
            XCTFail("expected a failure")
        } catch {
            XCTAssertEqual(error as? RunnerFailure, .noRunner)
        }
    }

    func testNothingToCutIsRefusedBeforeAsking() async {
        let fake = FakeEditor()
        do {
            _ = try await ScriptCut.run(sources: [.init(id: "t", words: [])], script: nil, ask: fake.ask)
            XCTFail("expected a failure")
        } catch {
            XCTAssertEqual(error.localizedDescription, "There are no words to cut.")
        }
        XCTAssertTrue(fake.prompts.isEmpty)
    }

    // MARK: Pacing

    private let whole = EditDocument(ranges: [SourceRange(assetId: "audio", sourceSha256: String(repeating: "a", count: 64),
                                                          sourceDurationUs: 2_000_000, startUs: 0, endUs: 2_000_000)])

    // MARK: The check against the script

    private func spoken(_ text: String) -> [TranscriptWord] {
        text.split(separator: " ").enumerated().map { word("k\($0.offset)", String($0.element), $0.offset) }
    }

    func testTheCheckFlagsASwappedFigureAMisSaidNameAndAMissingLine() {
        let script = "Tata won with an offer worth about two point four billion US dollars. The announcement was made on the 8th of October 2021, and Ratan Tata posted this. Welcome back, Air India. Campbell Wilson took the CEO job in July of 2022."
        let kept = spoken("Tata won with an offer worth about four point two billion US dollars. When the announcement was made on the eighth of October twenty twenty-one, Ratan Tata simply posted this. Campbell Watson took the CEO job in July of twenty twenty-two.")
        let flags = ScriptCheck.flags(script: script, kept: kept)
        XCTAssertEqual(flags.map(\.kind), [.wrongFact, .missing, .wrongFact])
        XCTAssertEqual(flags[0].detail, "“four point two” where the script says “two point four”")
        XCTAssertEqual(flags[0].line, "Tata won with an offer worth about two point four billion US dollars.")
        XCTAssertEqual(flags[0].wordID, "k7")
        XCTAssertEqual(flags[0].atUs, 7 * 300_000)
        XCTAssertEqual(flags[1].line, "Welcome back, Air India.")
        XCTAssertEqual(flags[1].said, "")
        XCTAssertEqual(flags[1].wordID, "k29", "A missing line is placed after the last word kept before it")
        XCTAssertEqual(flags[2].detail, "“Watson” where the script says “Wilson”")
    }

    func testTheCheckLetsAFluentRewordingAndATranscriptionsSpellingPass() {
        let script = "Then there's leadership. It's got the money, easily, and it will most likely pay. With Vistara, Tata and Singapore became a 25.1 percent shareholder in 2024."
        let kept = spoken("But then there's the leadership side of things. They've got the money easily and they'll more than likely pay up. With Vistara, Tatar and Singapore became a twenty-five point one percent shareholder in twenty twenty-four.")
        XCTAssertEqual(ScriptCheck.flags(script: script, kept: kept), [])
        XCTAssertEqual(ScriptCheck.flags(script: "Worth 2.4 billion dollars.", kept: spoken("Worth 2 .4 billion dollars.")), [],
                       "A decimal split into two words by the transcription is one number")
        // A figure said where the script has none is worth a listen.
        let extra = ScriptCheck.flags(script: "They became a big shareholder.", kept: spoken("They became a big shareholder in twenty twenty-four."))
        XCTAssertEqual(extra.map(\.kind), [.unclear])
        XCTAssertEqual(extra.first?.detail, "“twenty twenty-four” is not in the script")
    }

    func testTheCheckFlagsAMeaningTurnedRoundButNotTheSameMeaningInOtherWords() {
        let script = "Losses increased after the merger. This wasn't purely some nostalgia purchase. The route was Delhi to Singapore. It was their first international flight."
        let kept = spoken("Losses decreased after the merger. This was purely some nostalgia purchase. The route was Delhi to Mumbai. It was their last international flight.")
        let flags = ScriptCheck.flags(script: script, kept: kept)
        XCTAssertEqual(flags.map(\.kind), [.wrongFact, .wrongFact, .wrongFact, .wrongFact])
        XCTAssertEqual(flags.map(\.detail), ["“decreased” where the script says “increased”", "The script’s “not” is not said",
                                             "“Mumbai” where the script says “Singapore”", "“last” where the script says “first”"])
        let same = spoken("Losses went up after the merger. This was not purely a nostalgia purchase. The route was from Delhi to Singapore. It was the first international flight they flew.")
        XCTAssertEqual(ScriptCheck.flags(script: script, kept: same), [])
        XCTAssertEqual(ScriptCheck.flags(script: "They can't stay.", kept: spoken("They can stay.")).map(\.kind), [.wrongFact])
        XCTAssertEqual(ScriptCheck.flags(script: "They can stay.", kept: spoken("They cannot stay, they can't.")).first?.kind, .wrongFact)
    }

    func testTheCheckReadsNumbersInWordsAndDigits() {
        func value(_ text: String) -> String? {
            let keys = text.split(separator: " ").flatMap { ScriptCheck.keys(String($0)) }
            return ScriptCheck.number(keys, at: 0).map(\.0)
        }
        XCTAssertEqual(value("twenty twenty-one"), "2021")
        XCTAssertEqual(value("two point four billion"), "2.4")
        XCTAssertEqual(value("one and a half billion"), "1.5")
        XCTAssertNil(value("the"))
        XCTAssertEqual(value("eighth of October"), "8")
        XCTAssertEqual(value("8th"), "8")
        XCTAssertEqual(value("twenty-five point one percent"), "25.1")
        XCTAssertEqual(value("two thousand and one"), "2001")
        XCTAssertEqual(value("18,000"), "18000")
        XCTAssertEqual(value("seventy years"), "70")
        XCTAssertNil(value("one of these"), "A lone “one” is a word")
        XCTAssertEqual(ScriptCheck.keys("25.1%"), ["25.1", "percent"])
    }
}
