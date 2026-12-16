import XCTest
import AVFoundation
@testable import CutGoodCore

final class AudioTests: XCTestCase {
    var directory: URL!
    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("cutgood-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: directory) }
    private func fixture(rate: Double = 48_000, channels: AVAudioChannelCount = 1, name: String = "synthetic.wav") throws -> (URL, [[Float]]) {
        let url = directory.appendingPathComponent(name), frames = Int(rate * 2)
        let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: channels)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames))!; buffer.frameLength = AVAudioFrameCount(frames)
        var samples: [[Float]] = []
        for ch in 0..<Int(channels) {
            let values = (0..<frames).map { Float(sin(Double($0) * Double(7 + ch) * 0.001) * 0.4) }
            samples.append(values)
            for (i, value) in values.enumerated() { buffer.floatChannelData![ch][i] = value }
        }
        do { let file = try AVAudioFile(forWriting: url, settings: format.settings); try file.write(from: buffer) }
        return (url, samples)
    }
    func testProjectPathTraversalAndUnlabeledSyntheticWordsRejected() throws {
        let (url, _) = try fixture(); let source = try AudioService.inspect(url)
        var project = LocalProject(name: "fixture", source: source)
        project.source.relativePath = "../outside.wav"
        XCTAssertThrowsError(try project.validate())
        project.source = source; project.demoWords = [TranscriptWord(id: "w", text: "fake", startUs: 0, endUs: 10, sourceIndex: 0)]
        XCTAssertThrowsError(try project.validate())
    }
    func testWaveformUsesActualAudioAndVideoExtensionRejected() throws {
        let (url, _) = try fixture()
        let peaks = try AudioService.peaks(url, bins: 100)
        XCTAssertEqual(peaks.count, 100); XCTAssertTrue(peaks.allSatisfy { $0 > 0 && $0 <= 0.401 })
        let video = directory.appendingPathComponent("fake.mp4"); try FileManager.default.copyItem(at: url, to: video)
        XCTAssertThrowsError(try AudioService.inspect(video))
    }
}

extension AudioTests {
    func testVoiceoverPacingPresetsAreValidAndNaturalByDefault() throws {
        XCTAssertEqual(VoiceoverPacing.standard, .natural)
        XCTAssertEqual(VoiceoverPacing.natural.settings, .voiceover)
        XCTAssertEqual(VoiceoverPacing.allCases.map(\.rawValue), ["relaxed", "natural", "tight", "ultraTight"])
        XCTAssertEqual(VoiceoverPacing.allCases.map(\.title), ["Relaxed", "Natural", "Tight", "Ultra-tight"])
        for pacing in VoiceoverPacing.allCases {
            let s = pacing.settings
            XCTAssertTrue(s.quietLevel == AudioGapCleanup.Settings.voiceover.quietLevel && s.pauseUs > 0 && s.minimumGapUs > 2 * s.pauseUs, pacing.rawValue)
            XCTAssertFalse(pacing.summary.isEmpty)
            XCTAssertEqual(try JSONDecoder().decode(VoiceoverPacing.self, from: JSONEncoder().encode(pacing)), pacing)
        }
        XCTAssertEqual(try JSONDecoder().decode([VoiceoverPacing].self, from: Data(#"["ultraTight"]"#.utf8)), [.ultraTight])
        // From relaxed to ultra-tight, each shortens more gaps and leaves less of them.
        let settings = VoiceoverPacing.allCases.map(\.settings)
        XCTAssertEqual(settings.map(\.minimumGapUs), settings.map(\.minimumGapUs).sorted(by: >))
        XCTAssertEqual(settings.map(\.pauseUs), settings.map(\.pauseUs).sorted(by: >))
    }
}

/// Pacing on the transcript's gaps (2026-10-06): a gap between words is shortened whatever its
/// level, and only a sentence break keeps a little of a breath.
extension AudioTests {
    /// 4 s in 10 ms windows. "Hello there." then a 0.8 s gap holding room noise and a breath
    /// (loudest at 1.40 s), "Next", a 0.4 s gap mid-sentence holding a breath, "word end.", then
    /// half a second of true silence after the last word.
    private func read() -> (words: [TranscriptWord], peaks: [Float], range: SourceRange) {
        let spans: [(String, Int64, Int64)] = [("Hello", 0, 500_000), ("there.", 500_000, 1_000_000), ("Next", 1_800_000, 2_200_000),
                                               ("word", 2_600_000, 3_000_000), ("end.", 3_000_000, 3_500_000)]
        let words = spans.enumerated().map { TranscriptWord(id: "w\($0.offset)", text: $0.element.0, startUs: $0.element.1, endUs: $0.element.2, sourceIndex: $0.offset) }
        var peaks = [Float](repeating: 0.2, count: 400)
        for i in 100..<180 { peaks[i] = 0.005 }
        for i in 130..<150 { peaks[i] = 0.05 }
        peaks[140] = 0.1
        for i in 220..<260 { peaks[i] = 0.005 }
        for i in 235..<245 { peaks[i] = 0.05 }
        for i in 350..<400 { peaks[i] = 0 }
        let range = SourceRange(assetId: "audio", sourceSha256: String(repeating: "a", count: 64), sourceDurationUs: 4_000_000, startUs: 0, endUs: 4_000_000)
        return (words, peaks, range)
    }
    private func cuts(_ document: EditDocument) -> [ClosedRange<Int64>] {
        zip(document.ranges, document.ranges.dropFirst()).map { $0.endUs...$1.startUs }
    }
    private func pace(_ document: EditDocument, _ pacing: VoiceoverPacing, words: [TranscriptWord], peaks: [Float]) throws -> EditDocument {
        try AudioGapCleanup.tightening(document, assetID: "audio", durationUs: 4_000_000, peaks: peaks, words: words, settings: pacing.settings)
    }

    func testTranscriptPacingCutsOnlyWhatTheEditKeepsAndStaysInsideTheRangeLimit() throws {
        let (words, peaks, range) = read()
        // 1.2 to 1.6 s already cut: it stays cut, the breath there is not brought back, and nothing
        // outside the edit comes in.
        var before = range; before.id = "a"; before.endUs = 1_200_000
        var after = range; after.id = "b"; after.startUs = 1_600_000
        let input = EditDocument(ranges: [before, after])
        let paced = try pace(input, .natural, words: words, peaks: peaks)
        XCTAssertEqual(paced.ranges.map { $0.startUs...$0.endUs }, [0...1_100_000, 1_700_000...2_300_000, 2_500_000...3_600_000, 3_900_000...4_000_000])
        for part in paced.ranges { XCTAssertTrue(input.ranges.contains { $0.startUs <= part.startUs && $0.endUs >= part.endUs }) }
        // Past the range limit, the shortest cuts are left out.
        let limited = try AudioGapCleanup.tightening(EditDocument(ranges: [range], rangeLimit: 3), assetID: "audio", durationUs: 4_000_000, peaks: peaks,
                                                     words: words, settings: VoiceoverPacing.natural.settings)
        XCTAssertEqual(cuts(limited), [1_100_000...1_700_000, 3_600_000...3_900_000], "the shortest cut (200 ms) left out")
    }

    func testPacingLeavesNoSliverBesideACutWord() throws {
        let (words, peaks, range) = read()
        // The second word is already cut (a fluff): the gap is measured from the word kept before it,
        // so nothing of the cut word's margin is left between the two cuts.
        let fluff = try XCTUnwrap(words.dropFirst().first)
        var before = range; before.id = "a"; before.endUs = fluff.startUs!
        var after = range; after.id = "b"; after.startUs = fluff.endUs!
        let input = EditDocument(ranges: [before, after])
        for pacing in [VoiceoverPacing.tight, .ultraTight] {
            let paced = try pace(input, pacing, words: words, peaks: peaks)
            // Every kept piece holds a kept word (the recording's own silent tail aside).
            for part in paced.ranges where part.endUs < range.endUs {
                let holdsWord = words.contains { $0.id != fluff.id && part.startUs < $0.endUs! && $0.startUs! < part.endUs }
                XCTAssertTrue(holdsWord, "\(pacing.rawValue): \(part.startUs)...\(part.endUs) is a sliver with no word")
            }
            for word in words where word.id != fluff.id {
                XCTAssertTrue(paced.ranges.contains { $0.startUs <= word.startUs! && $0.endUs >= word.endUs! }, "\(pacing.rawValue) \(word.text)")
            }
        }
    }

    func testTheSilencePassKeepsNoMarginAgainstACut() {
        let settings = VoiceoverPacing.ultraTight.settings
        let range = SourceRange(assetId: "audio", sourceSha256: String(repeating: "a", count: 64), sourceDurationUs: 4_000_000, startUs: 1_000_000, endUs: 3_000_000)
        let quiet = [TimeIntervalUs(startUs: 900_000, endUs: 1_400_000), TimeIntervalUs(startUs: 2_000_000, endUs: 2_500_000), TimeIntervalUs(startUs: 2_800_000, endUs: 3_100_000)]
        let cuts = AudioGapCleanup.silenceCuts(in: range, quiet: quiet, durationUs: 4_000_000, settings: settings)
        XCTAssertEqual(cuts, [TimeIntervalUs(startUs: 1_000_000, endUs: 1_360_000), TimeIntervalUs(startUs: 2_040_000, endUs: 2_460_000),
                              TimeIntervalUs(startUs: 2_840_000, endUs: 3_000_000)],
                       "against a cut no margin; beside speech 40 ms")
    }

    func testPacingBreathsShrinkFromRelaxedToNone() {
        let breaths = VoiceoverPacing.allCases.map(\.settings.breathUs)
        XCTAssertEqual(breaths, [200_000, 150_000, 100_000, 0])
        XCTAssertEqual(AudioGapCleanup.Settings.standard.breathUs, 0, "the take editor's tight pacing keeps none")
    }
}
