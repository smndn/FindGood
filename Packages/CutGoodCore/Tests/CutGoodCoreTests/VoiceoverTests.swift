import XCTest
import AVFoundation
import CryptoKit
@testable import CutGoodCore

final class VoiceoverTests: XCTestCase {
    var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("voiceover-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: root) }

    // MARK: Helpers

    /// PCM16 WAV, samples interleaved when `channels` > 1.
    func writeWAV(_ url: URL, samples: [Int16], rate: Double = 48_000, channels: AVAudioChannelCount = 1) throws {
        let settings: [String: Any] = [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate, AVNumberOfChannelsKey: channels,
                                       AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false]
        let file = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatInt16, interleaved: true)
        let frames = samples.count / Int(channels)
        var written = 0
        while written < frames {
            let count = min(65_536, frames - written)
            let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(count)))
            buffer.frameLength = AVAudioFrameCount(count)
            let data = buffer.int16ChannelData![0]
            for i in 0..<(count * Int(channels)) { data[i] = samples[written * Int(channels) + i] }
            try file.write(from: buffer)
            written += count
        }
    }

    func readInt16(_ url: URL) throws -> [Int16] {
        let file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatInt16, interleaved: true)
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 16_384))
        var result: [Int16] = []
        // One read may return fewer frames than asked for: read until the end.
        while file.framePosition < file.length {
            try file.read(into: buffer, frameCount: 16_384)
            guard buffer.frameLength > 0 else { break }
            result += UnsafeBufferPointer(start: buffer.int16ChannelData![0], count: Int(buffer.frameLength) * Int(file.processingFormat.channelCount))
        }
        return result
    }

    func readFloat(_ url: URL) throws -> [Float] {
        let file = try AVAudioFile(forReading: url)
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 16_384))
        var result: [Float] = []
        while file.framePosition < file.length {
            try file.read(into: buffer, frameCount: 16_384)
            guard buffer.frameLength > 0 else { break }
            result += UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength))
        }
        return result
    }

    func samples(_ count: Int, seed: Int) -> [Int16] { (0..<count).map { Int16(truncatingIfNeeded: (($0 * (seed * 2 + 7) + seed * 1_000) % 20_000) - 10_000) } }

    func transcript(for source: LocalSource, id: String, words: [(String, Int64, Int64)]) -> Transcript {
        let text = words.map(\.0).joined(separator: " ")
        return Transcript(schemaVersion: "cutgood.engine.transcript.v1", transcriptId: "t-\(id)", jobId: "job-\(id)", assetId: source.id, projectId: "project",
                          sourceSha256: source.sha256, provider: "elevenlabs", model: "scribe_v2",
                          settings: TranscriptionSettings(language: "en", vocabulary: []), text: text, transcriptSha256: SHA256.hash(data: Data(text.utf8)).hex,
                          words: words.enumerated().map { TranscriptWord(id: "w\($0.offset)", text: $0.element.0, startUs: $0.element.1, endUs: $0.element.2, sourceIndex: $0.offset) },
                          timing: TranscriptTiming(unit: "microseconds", origin: "source-audio-start", flags: []), providerRequestId: nil,
                          provenance: ["durationUs": .number(Double(source.durationUs))], rawResponseKey: nil, createdAt: "2026-09-30T00:00:00Z")
    }

    /// A recording package made from `samples`, with a two-word transcript unless `transcribed` is false.
    func take(_ id: String, _ samples: [Int16], transcribed: Bool = true) throws -> (VoiceoverTake, [Int16]) {
        let wav = root.appendingPathComponent("\(id).wav")
        try writeWAV(wav, samples: samples)
        let directory = root.appendingPathComponent("takes/\(id).cutgood", isDirectory: true)
        let project = try TakeLibrary.importTake(from: wav, kind: .audio, origin: .recorded, at: directory)
        let duration = project.source.durationUs
        let words = transcribed ? transcript(for: project.source, id: id, words: [("Hello", 0, duration / 3), (id, duration / 2, duration)]) : nil
        return (VoiceoverTake(recordingId: id, name: id, source: project.source, mediaURL: directory.appendingPathComponent(project.source.relativePath),
                              transcript: words), samples)
    }

    func masterDirectory(_ name: String = "Voiceover.cutgood") -> URL { root.appendingPathComponent(name, isDirectory: true) }

    // MARK: Stitching

    func testTwoRecordingsJoinSampleForSample() throws {
        let (a, aSamples) = try take("rec-a", samples(48_000, seed: 1))
        let (b, bSamples) = try take("rec-b", samples(24_007, seed: 2))
        let plan = try VoiceoverStitch.plan([a, b])
        XCTAssertEqual(plan.pieces.map(\.recordingId), ["rec-a", "rec-b"])
        XCTAssertEqual(plan.pieces.map(\.offsetUs), [0, 1_000_000])
        XCTAssertEqual(plan.pieces[1].endUs, b.source.durationUs)
        XCTAssertEqual(plan.frameCount, 72_007)
        let url = root.appendingPathComponent("joined.wav")
        XCTAssertEqual(try VoiceoverStitch.render(plan, takes: [a, b], to: url), 72_007)
        let joined = try readInt16(url)
        XCTAssertEqual(joined.count, 72_007)
        XCTAssertEqual(Array(joined[47_990..<48_010]), Array(aSamples[47_990...]) + Array(bSamples[..<10]), "The join is exact")
        XCTAssertEqual(joined, aSamples + bSamples)
        let source = try AudioService.inspect(url)
        XCTAssertEqual(source.durationUs, plan.durationUs)
        XCTAssertEqual(source.sampleRateHz, 48_000); XCTAssertEqual(source.channels, 1)
        XCTAssertNoThrow(try RecordingFormat.verify(url))
    }

    func testAnotherFormatIsRefusedPlainly() throws {
        let (a, _) = try take("rec-a", samples(4_800, seed: 1))
        let other = root.appendingPathComponent("cd.wav")
        try writeWAV(other, samples: samples(4_410, seed: 3), rate: 44_100)
        let source = try AudioService.inspect(other)
        let cd = VoiceoverTake(recordingId: "rec-cd", name: "CD", source: source, mediaURL: other, transcript: nil)
        XCTAssertThrowsError(try VoiceoverStitch.plan([a, cd])) { XCTAssertEqual($0.localizedDescription, VoiceoverStitch.formatMessage("CD")) }

        // 48 kHz mono, but float: the plan's measurements pass; the copy refuses it.
        let float = root.appendingPathComponent("float.wav")
        let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4_800)!; buffer.frameLength = 4_800
        do { let file = try AVAudioFile(forWriting: float, settings: format.settings); try file.write(from: buffer) }
        let floatTake = VoiceoverTake(recordingId: "rec-f", name: "Float", source: try AudioService.inspect(float), mediaURL: float, transcript: nil)
        let plan = try VoiceoverStitch.plan([a, floatTake])
        let out = root.appendingPathComponent("out.wav")
        XCTAssertThrowsError(try VoiceoverStitch.render(plan, takes: [a, floatTake], to: out)) { XCTAssertEqual($0.localizedDescription, VoiceoverStitch.formatMessage("Float")) }
        XCTAssertFalse(FileManager.default.fileExists(atPath: out.path))
        XCTAssertThrowsError(try VoiceoverStitch.plan([])) { XCTAssertEqual($0.localizedDescription, "Add a recording first.") }
        XCTAssertThrowsError(try VoiceoverStitch.plan([a, a]))
    }

    // MARK: Remapping the edit

    // MARK: Back to the recordings

    // MARK: Fixtures

    func fixtureDirectory() throws -> URL {
        let path = ProcessInfo.processInfo.environment["CUTGOOD_VOICEOVER_FIXTURE_DIR"] ?? "/tmp/xcode-dd/findgood-spm/voiceover-fixtures"
        let url = URL(fileURLWithPath: path)
        guard FileManager.default.fileExists(atPath: url.appendingPathComponent("fixtures.json").path) else {
            throw XCTSkip("Generate fixtures with python3 Packages/CutGoodCore/scripts/make-voiceover-fixture.py /tmp/xcode-dd/findgood-spm/voiceover-fixtures")
        }
        return url
    }

    func testTheTwoPartFixtureStitchesWithItsTranscripts() throws {
        let fixtures = try fixtureDirectory()
        let video = root.appendingPathComponent("V.cutgoodvideo", isDirectory: true)
        let segment = VoiceoverStore.folder(segmentId: "seg-1", in: video)
        var takes: [VoiceoverTake] = []
        for (n, name) in ["part-1", "part-2"].enumerated() {
            let recording = try VoiceoverImport.recording(from: fixtures.appendingPathComponent("\(name).wav"), into: segment, id: "rec-\(n + 1)")
            var take = try VoiceoverTake(recording: recording, videoPackage: video)
            take.transcript = try JSONDecoder().decode(Transcript.self, from: Data(contentsOf: fixtures.appendingPathComponent("\(name).transcript.json")))
            XCTAssertEqual(take.transcript?.sourceSha256, take.source.sha256, "Filed as it is")
            takes.append(take)
        }
        let master = try VoiceoverStitch.buildMaster(from: takes, at: VoiceoverStore.masterPackage(segmentId: "seg-1", in: video))
        let transcript = try XCTUnwrap(master.project.transcript)
        XCTAssertEqual(transcript.words.count, takes.reduce(0) { $0 + $1.transcript!.words.count })
        let offset = takes[0].source.durationUs
        let secondFirst = try XCTUnwrap(transcript.words.first { $0.id == "r2-w0" })
        XCTAssertEqual(secondFirst.startUs, offset + takes[1].transcript!.words[0].startUs!)
        XCTAssertNoThrow(try transcript.validate(source: master.project.source))
        XCTAssertNoThrow(try master.project.validate())
    }

    // MARK: voiceover.json

    func goldenState() -> VoiceoverState {
        VoiceoverState(segmentId: "seg-1",
                       master: .init(relativePath: "recordings/seg-1/Voiceover.cutgood", sourceSha256: String(repeating: "a", count: 64)),
                       pieces: [VoiceoverPiece(recordingId: "rec-1", recordingSha256: String(repeating: "b", count: 64), startUs: 0, endUs: 1_000_000, offsetUs: 0),
                                VoiceoverPiece(recordingId: "rec-2", recordingSha256: String(repeating: "c", count: 64), startUs: 0, endUs: 500_000, offsetUs: 1_000_000)],
                       cut: .init(phase: .ready, scriptSha256: String(repeating: "d", count: 64), at: Date(timeIntervalSince1970: 1_790_000_000),
                                  engine: "claude-code", model: "opus", message: "Cut ready to check"),
                       settings: .init(adherence: .strict, style: .cleanNatural, pacing: .tight))
    }

    static let golden = """
    {
      "cut" : {
        "at" : "2026-09-21T14:13:20Z",
        "engine" : "claude-code",
        "message" : "Cut ready to check",
        "model" : "opus",
        "phase" : "ready",
        "scriptSha256" : "dddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddd"
      },
      "master" : {
        "relativePath" : "recordings/seg-1/Voiceover.cutgood",
        "sourceSha256" : "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
      },
      "pieces" : [
        {
          "endUs" : 1000000,
          "offsetUs" : 0,
          "recordingId" : "rec-1",
          "recordingSha256" : "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb",
          "startUs" : 0
        },
        {
          "endUs" : 500000,
          "offsetUs" : 1000000,
          "recordingId" : "rec-2",
          "recordingSha256" : "cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc",
          "startUs" : 0
        }
      ],
      "schemaVersion" : "cutgood.voiceover.v1",
      "segmentId" : "seg-1",
      "settings" : {
        "adherence" : "strict",
        "pacing" : "tight",
        "style" : "clean-natural"
      }
    }
    """

    func testVoiceoverJSONIsGoldenAndRoundTrips() throws {
        let data = try VoiceoverStore.encoder().encode(goldenState())
        XCTAssertEqual(String(decoding: data, as: UTF8.self), Self.golden)
        XCTAssertEqual(try VoiceoverStore.decoder().decode(VoiceoverState.self, from: Data(Self.golden.utf8)), goldenState())

        var withPrevious = goldenState()
        withPrevious.cut.previousEdit = EditDocument(ranges: [SourceRange(id: "r", assetId: "a", sourceSha256: String(repeating: "a", count: 64), sourceDurationUs: 1_500_000, startUs: 0, endUs: 100)])
        let video = root.appendingPathComponent("V.cutgoodvideo", isDirectory: true)
        try VoiceoverStore.write(withPrevious, in: video)
        XCTAssertEqual(try VoiceoverStore.read(segmentId: "seg-1", in: video), withPrevious)
        XCTAssertNil(try VoiceoverStore.read(segmentId: "seg-2", in: video))
    }

    func testTheOldPacingSwitchReadsAsAPresetAndFlagsRoundTrip() throws {
        func settings(_ fields: [String: Any]) throws -> VoiceoverState.Settings {
            var object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(Self.golden.utf8)) as? [String: Any])
            object["settings"] = fields
            return try VoiceoverStore.decoder().decode(VoiceoverState.self, from: JSONSerialization.data(withJSONObject: object)).settings
        }
        XCTAssertEqual(try settings(["tightPacing": true]).pacing, .tight)
        XCTAssertEqual(try settings(["tightPacing": false]).pacing, .natural)
        XCTAssertEqual(try settings([:]).pacing, .natural)
        XCTAssertEqual(try settings(["pacing": "ultraTight", "tightPacing": false]).pacing, .ultraTight)
        XCTAssertEqual(try settings(["pacing": "breathless"]).pacing, .natural, "a newer preset reads as the standard one")
        let written = String(decoding: try VoiceoverStore.encoder().encode(VoiceoverState.Settings(pacing: .relaxed, notes: "Keep the aside")), as: UTF8.self)
        XCTAssertFalse(written.contains("tightPacing"))
        XCTAssertTrue(written.contains("\"pacing\" : \"relaxed\""))

        var state = goldenState()
        state.cut.flags = [VoiceoverFlag(kind: .wrongFact, line: "About two point four billion.", said: "about four point two billion",
                                         detail: "“four point two” where the script says “two point four”", wordId: "r1-w3", atUs: 23_300_000)]
        state.cut.recordingIds = ["rec-1", "rec-2"]; state.cut.durationUs = 1_200_000
        let video = root.appendingPathComponent("F.cutgoodvideo", isDirectory: true)
        try VoiceoverStore.write(state, in: video)
        XCTAssertEqual(try VoiceoverStore.read(segmentId: "seg-1", in: video), state)
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: VoiceoverStore.encoder().encode(state)) as? [String: Any])
        var cut = try XCTUnwrap(object["cut"] as? [String: Any])
        var flags = try XCTUnwrap(cut["flags"] as? [[String: Any]]); flags[0]["kind"] = "tone"; cut["flags"] = flags; object["cut"] = cut
        let newer = try VoiceoverStore.decoder().decode(VoiceoverState.self, from: JSONSerialization.data(withJSONObject: object))
        XCTAssertEqual(newer.cut.flags?.first?.kind, .unclear, "a kind a newer CutGood added reads as one to listen to")
    }

    // MARK: Speech the transcript missed

    func testTheCheckFlagsMissedSpeechTheCutKeptAndNothingElseForIt() {
        var mark = TranscriptWord(id: "w1:u0", text: MissedSpeech.text, startUs: 500_000, endUs: 900_000, sourceIndex: 1)
        mark.type = "audio_event"; mark.flags = [MissedSpeech.flag]
        let words = [TranscriptWord(id: "w0", text: "Welcome", startUs: 0, endUs: 400_000, sourceIndex: 0), mark,
                     TranscriptWord(id: "w1", text: "aboard.", startUs: 1_000_000, endUs: 1_400_000, sourceIndex: 2)]
        let flags = VoiceoverFlag.check(script: "Welcome aboard.", kept: words)
        XCTAssertEqual(flags.map(\.kind), [.unclear])
        XCTAssertEqual(flags.first?.wordId, "w1:u0"); XCTAssertEqual(flags.first?.atUs, 500_000)
        XCTAssertEqual(flags.first?.detail, "Speech the transcript missed is kept here: listen, and strike it if it’s a slip")
    }

    func testVoiceoverJSONToleratesUnknownFieldsAndRefusesANewerVersion() throws {
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(Self.golden.utf8)) as? [String: Any])
        object["beats"] = ["from": "a newer CutGood"]
        var cut = try XCTUnwrap(object["cut"] as? [String: Any]); cut["tokens"] = 1_234; object["cut"] = cut
        var settings = try XCTUnwrap(object["settings"] as? [String: Any]); settings["voice"] = "warm"; settings.removeValue(forKey: "tightPacing"); object["settings"] = settings
        let state = try VoiceoverStore.decoder().decode(VoiceoverState.self, from: JSONSerialization.data(withJSONObject: object))
        XCTAssertEqual(state, goldenState())

        object["schemaVersion"] = "cutgood.voiceover.v2"
        XCTAssertThrowsError(try VoiceoverStore.decoder().decode(VoiceoverState.self, from: JSONSerialization.data(withJSONObject: object))) {
            XCTAssertEqual($0.localizedDescription, "This voiceover was written by a newer CutGood.")
        }
        var bad = goldenState(); bad.master?.relativePath = "recordings/seg-2/Voiceover.cutgood"
        XCTAssertThrowsError(try bad.validate())
        var gap = goldenState(); gap.pieces[1].offsetUs = 1_000_021
        XCTAssertThrowsError(try gap.validate())
        var orphan = goldenState(); orphan.master = nil
        XCTAssertThrowsError(try orphan.validate())
        XCTAssertNoThrow(try VoiceoverState(segmentId: "seg-1").validate())
    }

    func testVoiceoverJSONIsWrittenAtomically() throws {
        let video = root.appendingPathComponent("V.cutgoodvideo", isDirectory: true)
        try VoiceoverStore.write(VoiceoverState(segmentId: "seg-1"), in: video)
        try VoiceoverStore.write(goldenState(), in: video)
        XCTAssertEqual(try VoiceoverStore.read(segmentId: "seg-1", in: video), goldenState())
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: VoiceoverStore.folder(segmentId: "seg-1", in: video).path), ["voiceover.json"])
        // A refused state never reaches the disk.
        var bad = goldenState(); bad.segmentId = "not a valid id"
        XCTAssertThrowsError(try VoiceoverStore.write(bad, in: video))
        XCTAssertEqual(try VoiceoverStore.read(segmentId: "seg-1", in: video), goldenState())
    }

    // MARK: The video's recordings
}
