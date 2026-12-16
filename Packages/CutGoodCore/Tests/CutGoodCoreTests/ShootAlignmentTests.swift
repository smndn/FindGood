import XCTest
import AVFoundation
@testable import CutGoodCore

final class ShootAlignmentTests: XCTestCase {
    /// "I think so" as ElevenLabs returns it: words with spacing tokens between them.
    private func words() -> [TranscriptWord] {
        func w(_ id: String, _ text: String, _ s: Int64, _ e: Int64, spacing: Bool = false) -> TranscriptWord {
            var word = TranscriptWord(id: id, text: text, startUs: s, endUs: e, sourceIndex: Int(id.dropFirst()) ?? 0)
            word.type = spacing ? "spacing" : "word"; return word
        }
        return [w("w0", "I", 1_000_000, 1_100_000), w("w1", " ", 1_100_000, 1_500_000, spacing: true),
                w("w2", "think", 1_500_000, 1_800_000), w("w3", " ", 1_800_000, 1_900_000, spacing: true), w("w4", "so.", 1_900_000, 2_100_000)]
    }
    private func chunk(words: [ShootAlignment.Word] = [], missed: [ShootAlignment.Missed] = [], sha: String = "sha") -> ShootAlignment.Chunk {
        .init(chunkIndex: 0, transcriptSha256: sha, words: words, missedSpeech: missed)
    }
    private func miss(_ s: Int64, _ e: Int64, _ heard: String, after: String? = nil, before: String? = nil, repeatOf: String? = nil, filler: Bool = false) -> ShootAlignment.Missed {
        .init(startUs: s, endUs: e, heard: heard, confidence: 0.9, afterWordId: after, beforeWordId: before, repeatOf: repeatOf, filler: filler)
    }

    func testAlignedWordsAreRetimedAndTheRestKeepTheirTimes() {
        let out = ShootAlignment.apply(chunk(words: [.init(id: "w2", startUs: 1_520_000, endUs: 1_760_000, basis: "aligned"),
                                                     .init(id: "w4", startUs: 5, endUs: 9, basis: "transcript"),
                                                     .init(id: "w0", startUs: 900, endUs: 800, basis: "aligned")]), to: words())
        XCTAssertEqual(out.map(\.id), ["w0", "w1", "w2", "w3", "w4"])
        XCTAssertEqual(out[2].startUs, 1_520_000); XCTAssertEqual(out[2].endUs, 1_760_000)
        XCTAssertEqual(out[4].startUs, 1_900_000, "a word the aligner didn't place keeps the transcript's time")
        XCTAssertEqual(out[0].startUs, 1_000_000, "an impossible span is ignored")
        XCTAssertEqual(out.map(\.text), words().map(\.text))
    }

    func testASkippedRepeatIsAddedSpelledLikeItsWordWithASpaceAfterIt() {
        let out = ShootAlignment.apply(chunk(missed: [miss(1_200_000, 1_300_000, "i", after: "w0", before: "w2", repeatOf: "w0")]), to: words())
        XCTAssertEqual(out.filter { !$0.isSpacing }.map(\.text), ["I", "I", "think", "so."])
        let added = out[2]
        XCTAssertEqual(added.flags, [ShootAlignment.repeatFlag]); XCTAssertEqual(added.type, "word")
        XCTAssertEqual(added.startUs, 1_200_000); XCTAssertEqual(added.endUs, 1_300_000)
        XCTAssertTrue(out[3].isSpacing)
        XCTAssertEqual(Set(out.map(\.id)).count, out.count, "ids stay unique")
        XCTAssertTrue(out.contains { $0.id == "w0" } && out.contains { $0.id == "w2" }, "original ids are kept")
    }

    func testARepeatDropsTrailingPunctuationAndAFillerAndOtherSpeechAreMarked() {
        let out = ShootAlignment.apply(chunk(missed: [miss(2_200_000, 2_400_000, "so", after: "w4", repeatOf: "w4"),
                                                      miss(1_820_000, 1_880_000, "um", after: "w2", before: "w4", filler: true),
                                                      miss(500_000, 700_000, "kam", before: "w0")]), to: words())
        let spoken = out.filter { !$0.isSpacing }
        XCTAssertEqual(spoken.map(\.text), ["[unclear: kam]", "I", "think", "um", "so.", "so"])
        XCTAssertEqual(spoken[0].type, "audio_event"); XCTAssertEqual(spoken[0].flags, [ShootAlignment.missedFlag])
        XCTAssertEqual(spoken[3].flags, [ShootAlignment.fillerFlag])
        XCTAssertEqual(spoken[5].flags, [ShootAlignment.repeatFlag])
    }

    func testSpeechAlreadyCoveredByAWordIsNotAddedAgain() {
        let out = ShootAlignment.apply(chunk(missed: [miss(1_550_000, 1_750_000, "think", repeatOf: "w2")]), to: words())
        XCTAssertEqual(out, words())
    }

    func testNoSpacingTokensMeansNoneAreAdded() {
        let plain = words().filter { !$0.isSpacing }
        let out = ShootAlignment.apply(chunk(missed: [miss(1_200_000, 1_300_000, "i", repeatOf: "w0")]), to: plain)
        XCTAssertEqual(out.map(\.text), ["I", "I", "think", "so."])
    }

    func testAnAlignmentForAnotherTranscriptIsIgnored() throws {
        let alignment = ShootAlignment(model: "m", chunks: [chunk(missed: [miss(1_200_000, 1_300_000, "i", repeatOf: "w0")], sha: "other")])
        let transcript = try JSONDecoder().decode(Transcript.self, from: JSONSerialization.data(withJSONObject: [
            "schemaVersion": "cutgood.engine.transcript.v1", "transcriptId": "t", "jobId": "j", "assetId": "a", "projectId": "p", "sourceSha256": "s",
            "provider": "elevenlabs", "model": "scribe_v2", "settings": ["language": "en", "vocabulary": []], "text": "I think so.", "transcriptSha256": "sha",
            "words": [["id": "w0", "text": "I", "sourceIndex": 0, "startUs": 1_000_000, "endUs": 1_100_000, "flags": []]],
            "timing": ["unit": "microseconds", "origin": "source-audio-start", "flags": []], "provenance": [:], "createdAt": "2026-10-05T00:00:00.000Z"]))
        XCTAssertEqual(alignment.applied(to: transcript, chunkIndex: 0).words, transcript.words)
        XCTAssertEqual(alignment.applied(to: transcript, chunkIndex: 1).words, transcript.words)
        var matching = alignment; matching.chunks[0].transcriptSha256 = "sha"
        XCTAssertEqual(matching.applied(to: transcript, chunkIndex: 0).words.map(\.text), ["I", "I"])
    }

    func testARefSavedBeforeAlignmentReadsWithNone() throws {
        let old = try JSONDecoder().decode(ShootTranscriptRef.self, from: Data(#"{"chunks":[{"chunkIndex":0,"offsetUs":0,"transcriptId":"t","transcriptSha256":"s"}]}"#.utf8))
        XCTAssertNil(old.alignment)
        var aligned = old; aligned.alignment = "rev"
        XCTAssertNotEqual(old, aligned, "a new alignment changes the ref, so views holding words re-read them")
        XCTAssertEqual(try JSONDecoder().decode(ShootTranscriptRef.self, from: JSONEncoder().encode(aligned)), aligned)
    }
}

final class MissedSpeechTests: XCTestCase {
    /// Ten seconds of levels in 5 ms bins: quiet, with each `loud` span at its level.
    private func peaks(_ loud: [(Int64, Int64, Float)]) -> [Float] {
        (0..<2_000).map { bin in
            let us = Int64(bin) * 5_000
            return loud.last { $0.0 <= us && us < $0.1 }?.2 ?? 0.001
        }
    }
    private func w(_ id: String, _ text: String, _ s: Int64, _ e: Int64) -> TranscriptWord {
        var word = TranscriptWord(id: id, text: text, startUs: s, endUs: e, sourceIndex: 0); word.type = "word"; return word
    }
    /// "His name was John Doberman." read at a tenth of a second a letter.
    private var line: [TranscriptWord] {
        [w("w0", "His", 1_000_000, 1_300_000), w("w1", "name", 1_400_000, 1_800_000), w("w2", "was", 1_900_000, 2_200_000),
         w("w3", "John", 6_000_000, 6_400_000), w("w4", "Doberman.", 6_500_000, 7_300_000)]
    }
    private func spoken(_ words: [TranscriptWord]) -> [(Int64, Int64, Float)] { words.map { ($0.startUs!, $0.endUs!, 0.5) } }

    func testSpeechInAGapBecomesAMarkBeforeTheNextWord() throws {
        // "John Dog. Oh, nope." between "was" and "John", left out of the transcript.
        let words = MissedSpeech.marking(line, peaks: peaks(spoken(line) + [(3_000_000, 4_800_000, 0.45)]), durationUs: 10_000_000)
        XCTAssertEqual(words.map(\.id), ["w0", "w1", "w2", "w3:u0", "w3", "w4"])
        let mark = words[3]
        XCTAssertEqual(mark.text, "[missed speech]"); XCTAssertEqual(mark.type, "audio_event"); XCTAssertEqual(mark.flags, [MissedSpeech.flag])
        XCTAssertEqual(mark.startUs, 2_980_000); XCTAssertEqual(mark.endUs, 4_820_000)
        XCTAssertTrue(MissedSpeech.isMark(mark))
        XCTAssertEqual(Array(words[0..<3] + words[4...]), line, "the transcript's own words are untouched")
    }

    func testAClickABreathAndSilenceAreNotSpeech() {
        let sounds: [(Int64, Int64, Float)] = [(2_600_000, 2_620_000, 0.9), (3_500_000, 4_000_000, 0.08)]
        XCTAssertEqual(MissedSpeech.marking(line, peaks: peaks(spoken(line) + sounds), durationUs: 10_000_000), line)
    }

    func testSoundAgainstAWordBelongsToIt() {
        // A loud tail running 50 ms on from "was" is the word's own ending, not missed speech.
        XCTAssertEqual(MissedSpeech.marking(line, peaks: peaks(spoken(line) + [(2_200_000, 2_250_000, 0.5)]), durationUs: 10_000_000), line)
    }

    /// The line with "Doberman." stretched from 2.8 s to 6 s: the transcription folded "Dog. Oh,
    /// nope. His name was John" into it, or a long pause.
    private var stretched: [TranscriptWord] {
        [w("w0", "His", 1_000_000, 1_300_000), w("w1", "name", 1_400_000, 1_800_000), w("w2", "was", 1_900_000, 2_200_000),
         w("w3", "John", 2_300_000, 2_700_000), w("w4", "Doberman.", 2_800_000, 6_000_000)]
    }

    func testAWordStretchedOverAnotherAttemptIsSplitAtTheLastPauseInIt() throws {
        let sound = spoken(Array(stretched.prefix(4))) + [(2_800_000, 4_200_000, 0.5), (4_500_000, 6_000_000, 0.5)]
        let marked = MissedSpeech.marking(stretched, peaks: peaks(sound), durationUs: 10_000_000)
        XCTAssertEqual(marked.map(\.id), ["w0", "w1", "w2", "w3", "w4:u0", "w4"])
        XCTAssertEqual(marked[4].startUs, 2_800_000); XCTAssertEqual(marked[4].endUs, 4_200_000)
        XCTAssertEqual(marked[5].startUs, 4_500_000); XCTAssertEqual(marked[5].endUs, 6_000_000)
        XCTAssertEqual(marked[5].text, "Doberman.")
    }

    func testALongPauseFoldedIntoAWordIsTrimmedWithoutAMark() {
        let marked = MissedSpeech.marking(stretched, peaks: peaks(spoken(Array(stretched.prefix(4))) + [(5_200_000, 6_000_000, 0.5)]), durationUs: 10_000_000)
        XCTAssertEqual(marked.map(\.id), stretched.map(\.id))
        XCTAssertEqual(marked[4].startUs, 5_200_000, "the word starts where its sound does")
    }

    func testAnOrdinaryLongWordIsLeftAlone() {
        var words = stretched
        words[4].startUs = 5_000_000
        XCTAssertEqual(MissedSpeech.marking(words, peaks: peaks(spoken(words)), durationUs: 10_000_000), words)
    }

    func testSpeechTheAlignerAlreadyFoundIsNotMarkedAgain() {
        var found = TranscriptWord(id: "w3:m0", text: "[unclear: john dog]", startUs: 3_000_000, endUs: 4_800_000, sourceIndex: 0)
        found.type = "audio_event"; found.flags = [ShootAlignment.missedFlag]
        let words = Array(line.prefix(3)) + [found] + Array(line.suffix(2))
        XCTAssertEqual(MissedSpeech.marking(words, peaks: peaks(spoken(line) + [(3_000_000, 4_800_000, 0.45)]), durationUs: 10_000_000), words)
    }

    func testASpacedTranscriptGetsASpaceAfterTheMark() {
        var words: [TranscriptWord] = []
        for word in line { words.append(word); var space = w(word.id + "s", " ", word.endUs!, word.endUs!); space.type = "spacing"; words.append(space) }
        let marked = MissedSpeech.marking(words, peaks: peaks(spoken(line) + [(3_000_000, 4_800_000, 0.45)]), durationUs: 10_000_000)
        let at = try! XCTUnwrap(marked.firstIndex { $0.id == "w3:u0" })
        XCTAssertEqual(marked[at + 1].id, "w3:u0s"); XCTAssertEqual(marked[at + 1].type, "spacing")
        XCTAssertEqual(marked[at + 2].id, "w3")
    }

    func testTooFewWordsOrNoLevelsLeaveTheWordsAlone() {
        XCTAssertEqual(MissedSpeech.marking(Array(line.prefix(2)), peaks: peaks([(3_000_000, 4_800_000, 0.5)]), durationUs: 10_000_000), Array(line.prefix(2)))
        XCTAssertEqual(MissedSpeech.marking(line, peaks: [], durationUs: 10_000_000), line)
    }
}
