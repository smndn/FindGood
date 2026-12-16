import XCTest
import AVFoundation
import CryptoKit
@testable import CutGoodCore

/// Flags and pickups (Phase 2, WP8b): what the check flags and names, a pickup's place in the
/// recordings to the sample, the join with pickups in, and a correct reading found elsewhere.
/// Recordings are made-up samples with words at exact times, so every split is known.
final class VoiceoverPickupTests: XCTestCase {
    var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("voiceover-pickup-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: root) }

    // MARK: Helpers

    typealias Word = (text: String, startUs: Int64, endUs: Int64)

    /// "Airlines carried four passengers. Cheap fares changed who could fly." in 4 s: the first
    /// sentence says "four" where the script says "two".
    let recordingA: [Word] = [("Airlines", 500_000, 900_000), ("carried", 1_000_000, 1_400_000), ("four", 1_500_000, 1_700_000),
                              ("passengers.", 1_800_000, 2_200_000), ("Cheap", 2_700_000, 2_900_000), ("fares", 2_950_000, 3_100_000),
                              ("changed", 3_150_000, 3_300_000), ("who", 3_350_000, 3_450_000), ("could", 3_500_000, 3_600_000),
                              ("fly.", 3_650_000, 3_800_000)]
    /// The first sentence read right, in 2 s.
    let pickupWords: [Word] = [("Airlines", 400_000, 700_000), ("carried", 750_000, 1_000_000), ("two", 1_050_000, 1_250_000),
                               ("passengers.", 1_300_000, 1_600_000)]
    let script = "Airlines carried two passengers. Cheap fares changed who could fly."

    func writeWAV(_ url: URL, samples: [Int16]) throws {
        let settings: [String: Any] = [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48_000.0, AVNumberOfChannelsKey: 1,
                                       AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false]
        let file = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatInt16, interleaved: true)
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(samples.count)))
        buffer.frameLength = AVAudioFrameCount(samples.count)
        for i in samples.indices { buffer.int16ChannelData![0][i] = samples[i] }
        try file.write(from: buffer)
    }

    func readInt16(_ url: URL) throws -> [Int16] {
        let file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatInt16, interleaved: true)
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 16_384))
        var result: [Int16] = []
        while file.framePosition < file.length {
            try file.read(into: buffer, frameCount: 16_384)
            guard buffer.frameLength > 0 else { break }
            result += UnsafeBufferPointer(start: buffer.int16ChannelData![0], count: Int(buffer.frameLength))
        }
        return result
    }

    func samples(_ count: Int, seed: Int) -> [Int16] { (0..<count).map { Int16(truncatingIfNeeded: (($0 * (seed * 2 + 7) + seed * 1_000) % 20_000) - 10_000) } }

    func transcript(for source: LocalSource, id: String, words: [Word]) -> Transcript {
        let text = words.map(\.text).joined(separator: " ")
        return Transcript(schemaVersion: "cutgood.engine.transcript.v1", transcriptId: "t-\(id)", jobId: "job-\(id)", assetId: source.id, projectId: "project",
                          sourceSha256: source.sha256, provider: "elevenlabs", model: "scribe_v2",
                          settings: TranscriptionSettings(language: "en", vocabulary: []), text: text, transcriptSha256: SHA256.hash(data: Data(text.utf8)).hex,
                          words: words.enumerated().map { TranscriptWord(id: "w\($0.offset)", text: $0.element.text, startUs: $0.element.startUs, endUs: $0.element.endUs, sourceIndex: $0.offset) },
                          timing: TranscriptTiming(unit: "microseconds", origin: "source-audio-start", flags: []), providerRequestId: nil,
                          provenance: ["durationUs": .number(Double(source.durationUs))], rawResponseKey: nil, createdAt: "2026-09-30T00:00:00Z")
    }

    /// A recording package of made-up samples, `seconds` long, with `words` as its transcript. The
    /// samples sound only where a word is, as speech does, so nothing reads as speech the transcript missed.
    func take(_ id: String, seconds: Double, words: [Word], seed: Int) throws -> (VoiceoverTake, [Int16]) {
        let spans = words.map { (Int($0.startUs * 48_000 / 1_000_000), Int($0.endUs * 48_000 / 1_000_000)) }
        let audio = samples(Int(seconds * 48_000), seed: seed).enumerated().map { i, sample in spans.contains { $0.0 <= i && i < $0.1 } ? sample : 0 }
        let wav = root.appendingPathComponent("\(id).wav")
        try writeWAV(wav, samples: audio)
        let directory = root.appendingPathComponent("takes/\(id).cutgood", isDirectory: true)
        let project = try TakeLibrary.importTake(from: wav, kind: .audio, origin: .recorded, at: directory)
        return (VoiceoverTake(recordingId: id, name: id, source: project.source, mediaURL: directory.appendingPathComponent(project.source.relativePath),
                              transcript: transcript(for: project.source, id: id, words: words)), audio)
    }

    func frame(_ us: Int64) -> Int { Int(VoiceoverPlan.frame(us)) }

    // MARK: The flag rules

    func testAFlagNamesTheKeptWordsAndTheScriptsWords() {
        let words = recordingA.enumerated().map { TranscriptWord(id: "k\($0.offset)", text: $0.element.text, startUs: $0.element.startUs, endUs: $0.element.endUs, sourceIndex: $0.offset) }
        let flags = ScriptCheck.flags(script: script, kept: words)
        XCTAssertEqual(flags.map(\.kind), [.wrongFact])
        XCTAssertEqual(flags[0].wordIDs, ["k2"], "the kept words said in its place")
        XCTAssertEqual(flags[0].words, "two", "the script's words there")
        XCTAssertEqual(flags[0].detail, "“four” where the script says “two”")

        // A figure said in several words is all its words.
        let spoken = "Worth about four point two billion dollars.".split(separator: " ").enumerated()
            .map { TranscriptWord(id: "s\($0.offset)", text: String($0.element), startUs: Int64($0.offset) * 300_000, endUs: Int64($0.offset) * 300_000 + 200_000, sourceIndex: $0.offset) }
        let figure = ScriptCheck.flags(script: "Worth about two point four billion dollars.", kept: spoken)
        XCTAssertEqual(figure.first?.wordIDs, ["s2", "s3", "s4"])
        XCTAssertEqual(figure.first?.words, "two point four")

        // A line not said: the whole line, nothing kept in its place, placed after the word before.
        let missing = ScriptCheck.flags(script: "Airlines carried four passengers. It was a very big year. Cheap fares changed who could fly.", kept: words)
        XCTAssertEqual(missing.map(\.kind), [.missing])
        XCTAssertEqual(missing[0].wordIDs, [])
        XCTAssertEqual(missing[0].words, "It was a very big year.")
        XCTAssertEqual(missing[0].wordID, "k3")

        // Each line's kept words, and the kept words either side.
        let lines = ScriptCheck.lines(script: script, kept: words)
        XCTAssertEqual(lines.map(\.wordIDs), [["k0", "k1", "k2", "k3"], ["k4", "k5", "k6", "k7", "k8", "k9"]])
        XCTAssertEqual(lines[0].nextWordID, "k4")
        XCTAssertEqual(lines[1].previousWordID, "k3")
        XCTAssertNil(lines[0].previousWordID)
    }

    /// What is flagged: a date, a place, an amount, a swap, a lost "not", a line not said. What
    /// is not: the same meaning in other words.
    func testTheFlagRules() {
        func check(_ script: String, _ said: String) -> [ScriptCheck.Flag.Kind] {
            let kept = said.split(separator: " ").enumerated().map { TranscriptWord(id: "k\($0.offset)", text: String($0.element), startUs: Int64($0.offset) * 100_000, endUs: Int64($0.offset) * 100_000 + 80_000, sourceIndex: $0.offset) }
            return ScriptCheck.flags(script: script, kept: kept).map(\.kind)
        }
        XCTAssertEqual(check("The deal closed on the 8th of October 2021.", "The deal closed on the ninth of October twenty twenty-one."), [.wrongFact], "a date")
        XCTAssertEqual(check("The flight went from Delhi to Singapore.", "The flight went from Delhi to Bangkok."), [.wrongFact], "a place")
        XCTAssertEqual(check("It cost 18,000 crore.", "It cost 80,000 crore."), [.wrongFact], "an amount")
        XCTAssertEqual(check("Profits rose after the merger.", "Profits fell after the merger."), [.wrongFact], "a swap")
        XCTAssertEqual(check("They did not sell the airline.", "They did sell the airline."), [.wrongFact], "a lost not")
        XCTAssertEqual(check("Welcome aboard. It was their first flight together. Enjoy it.", "Welcome aboard. Enjoy it."), [.missing], "a line not said")
        XCTAssertEqual(check("It was their first flight together.", "It was the first flight they did together."), [], "the same meaning in other words")
        XCTAssertEqual(check("Tata won the bid.", "Tatar won the bid."), [], "a name the transcription spelt a little differently")
    }

    // MARK: Where a pickup goes, to the sample

    /// Pickups are saved by where they go in the recordings, so the join is made again from the
    /// recordings in any order; a pickup of a pickup goes into the pickup; one whose recording is
    /// no longer joined is left out, and a recorded one with nowhere to go plays at the end.
    func testPickupsArePlacedAgainWhateverWasAddedOrMoved() throws {
        let (a, _) = try take("rec-a", seconds: 4, words: recordingA, seed: 1)
        let (p, _) = try take("rec-p", seconds: 2, words: pickupWords, seed: 2)
        let (c, _) = try take("rec-c", seconds: 1, words: [("Hello", 100_000, 400_000)], seed: 5)
        let (q, _) = try take("rec-q", seconds: 1, words: [("two", 300_000, 500_000)], seed: 6)
        var pickup = VoiceoverPickup(id: "pick-1", source: .recorded, recordingId: "rec-p", recordingSha256: p.source.sha256, startUs: 150_000, endUs: 1_850_000,
                                     from: VoiceoverPoint(recordingId: "rec-a", us: 250_000), to: VoiceoverPoint(recordingId: "rec-a", us: 2_450_000),
                                     scope: .sentence, line: "Airlines carried two passengers.", text: "Airlines carried two passengers.", cut: true)
        // A new recording before A: the pickup still goes into A.
        let moved = try VoiceoverStitch.plan([c, a, p], pickups: [pickup])
        XCTAssertEqual(moved.pieces.map(\.recordingId), ["rec-c", "rec-a", "rec-p", "rec-a"])
        XCTAssertEqual(moved.pieces.map(\.offsetUs), [0, 1_000_000, 1_250_000, 2_950_000])
        // A pickup of just "two" inside the pickup.
        let inner = VoiceoverPickup(id: "pick-2", source: .recorded, recordingId: "rec-q", recordingSha256: q.source.sha256, startUs: 50_000, endUs: 750_000,
                                    from: VoiceoverPoint(recordingId: "rec-p", us: 1_025_000, pickupId: "pick-1"),
                                    to: VoiceoverPoint(recordingId: "rec-p", us: 1_275_000, pickupId: "pick-1"),
                                    scope: .words, line: "Airlines carried two passengers.", text: "two", cut: true)
        let nested = try VoiceoverStitch.plan([a, p, q], pickups: [pickup, inner])
        XCTAssertEqual(nested.pieces.map(\.recordingId), ["rec-a", "rec-p", "rec-q", "rec-p", "rec-a"])
        XCTAssertEqual(nested.pieces.map(\.startUs), [0, 150_000, 50_000, 1_275_000, 2_450_000])
        XCTAssertEqual(nested.pieces.map(\.endUs), [250_000, 1_025_000, 750_000, 1_850_000, 4_000_000])
        XCTAssertNoThrow(try nested.validate())
        // A taken out: the pickup has nowhere to go and plays whole at the end.
        XCTAssertEqual(try VoiceoverStitch.plan([c, p], pickups: [pickup]).pieces.map(\.recordingId), ["rec-c", "rec-p"])
        XCTAssertEqual(try VoiceoverStitch.plan([c, p], pickups: [pickup]).pieces[1].startUs, 0)
        // Its recording changed: not put in, and it plays whole at the end.
        pickup.recordingSha256 = String(repeating: "b", count: 64)
        XCTAssertEqual(try VoiceoverStitch.plan([a, p], pickups: [pickup]).pieces.map(\.recordingId), ["rec-a", "rec-p"])
        // Not transcribed yet: it waits, joined nowhere.
        pickup.recordingSha256 = p.source.sha256; pickup.startUs = nil; pickup.endUs = nil
        XCTAssertEqual(try VoiceoverStitch.plan([a, p], pickups: [pickup]).pieces.map(\.recordingId), ["rec-a"])
    }

    // MARK: A correct reading elsewhere

    // MARK: voiceover.json
}
