import XCTest
import AVFoundation
@testable import CutGoodCore

/// Joins moved into the quiet (`JoinSnapping`), on synthetic audio whose words are timed the way the
/// cloud transcript times them: each start 50 to 120 ms after the sound begins, each end on it.
final class JoinSnappingTests: XCTestCase {
    static let rate = 48_000
    /// -30 dBFS: the level the real evaluation counted as sound beside a join.
    static let soundLevel: Float = 0.0316

    /// A read: lines of words, 300 ms each, 150 ms apart within a line, 700 ms between lines.
    struct Read {
        var samples: [Float]
        /// Where each word's sound really is, in microseconds.
        var truth: [(id: String, start: Int64, end: Int64)]
        /// The transcript: starts late by `late[i]`, ends on the sound.
        var words: [TranscriptWord]
        var durationUs: Int64
    }

    func read(lines: [[String]], late: [Int64]) -> Read {
        var truth: [(String, Int64, Int64)] = []
        var t: Int64 = 400_000
        for (l, line) in lines.enumerated() {
            for (w, _) in line.enumerated() {
                truth.append(("l\(l)w\(w)", t, t + 300_000))
                t += 300_000 + (w < line.count - 1 ? 150_000 : 700_000)
            }
        }
        let durationUs = t
        let count = Int(durationUs * Int64(Self.rate) / 1_000_000)
        var samples = [Float](repeating: 0, count: count)
        for i in 0..<count { samples[i] = Float(((i * 7919) % 101) - 50) / 100_000 } // a noise floor near -66 dBFS
        for (_, start, end) in truth {
            let a = Int(start * Int64(Self.rate) / 1_000_000), b = Int(end * Int64(Self.rate) / 1_000_000)
            for i in a..<b { samples[i] = 0.4 * sin(Float(i) * 2 * .pi * 180 / Float(Self.rate)) }
        }
        let texts = lines.flatMap { $0 }
        let words = truth.enumerated().map { index, word in
            TranscriptWord(id: word.0, text: texts[index], startUs: min(word.2 - 1, word.1 + late[index % late.count]), endUs: word.2, sourceIndex: index)
        }
        return Read(samples: samples, truth: truth, words: words, durationUs: durationUs)
    }

    func peaks(_ read: Read, binUs: Int64) -> [Float] {
        let bins = Int((read.durationUs + binUs - 1) / binUs)
        var peaks = [Float](repeating: 0, count: bins)
        for (i, sample) in read.samples.enumerated() {
            let bin = min(bins - 1, Int(Int64(i) * Int64(bins) / Int64(read.samples.count)))
            peaks[bin] = max(peaks[bin], abs(sample))
        }
        return peaks
    }

    func loudest(_ read: Read, _ start: Int64, _ end: Int64) -> Float {
        let a = max(0, Int(start * Int64(Self.rate) / 1_000_000)), b = min(read.samples.count, Int(end * Int64(Self.rate) / 1_000_000))
        guard a < b else { return 0 }
        return read.samples[a..<b].map(abs).max() ?? 0
    }

    /// Joins with sound above -30 dBFS in the 15 ms either side, as the evaluation counted them.
    func joinsInSound(_ edit: EditDocument, _ read: Read) -> (inSound: Int, joins: Int) {
        var joins = 0, loud = 0
        for (index, range) in edit.ranges.enumerated() {
            if index + 1 < edit.ranges.count, edit.ranges[index + 1].startUs == range.endUs { continue }
            if index + 1 == edit.ranges.count && range.endUs == read.durationUs { continue }
            let next = index + 1 < edit.ranges.count ? edit.ranges[index + 1].startUs : nil
            joins += 1
            let before = loudest(read, range.endUs - 15_000, range.endUs)
            let after = next.map { loudest(read, $0, $0 + 15_000) } ?? 0
            if max(before, after) > Self.soundLevel { loud += 1 }
        }
        return (loud, joins)
    }

    func whole(_ read: Read) -> EditDocument {
        EditDocument(ranges: [SourceRange(assetId: "vo", sourceSha256: String(repeating: "a", count: 64), sourceDurationUs: read.durationUs,
                                          startUs: 0, endUs: read.durationUs)])
    }

    func inside(_ edit: EditDocument, _ start: Int64, _ end: Int64) -> Bool { edit.ranges.contains { $0.startUs <= start && end <= $0.endUs } }

    // MARK: The join pass

    func sine(_ count: Int, hz: Float = 180, amplitude: Float = 0.4) -> [Float] {
        (0..<count).map { amplitude * sin(Float($0) * 2 * .pi * hz / Float(Self.rate)) }
    }

    func isCrossing(_ samples: [Float], _ us: Int64) -> Bool {
        let frame = Int(AudioService.frame(us: us, sampleRate: Int64(Self.rate)))
        let a = samples[frame - 1], b = samples[frame]
        return (a <= 0 && b >= 0) || (a >= 0 && b <= 0)
    }

    func testABoundaryWithNoPauseAndOneInsideAWordStay() throws {
        let read = read(lines: [["One", "two", "three", "four"]], late: [0])
        // Two words carved out of a fluent phrase (150 ms apart), and a hand cut inside a word.
        var edit = try whole(read).removing(wordIDs: ["l0w1"], from: read.words)
        let inside = read.truth[3].start + 100_000
        edit = try edit.removing(assetId: "vo", interval: TimeIntervalUs(startUs: inside, endUs: read.durationUs))
        let snapped = try JoinSnapping.snapping(edit, words: read.words, assetID: "vo", durationUs: read.durationUs,
                                                peaks: peaks(read, binUs: JoinSnapping.binUs))
        XCTAssertEqual(snapped.ranges.last?.endUs, inside, "a cut inside a word is left where it is")
        XCTAssertEqual(joinsInSound(snapped, read).inSound, 1, "only the hand cut inside a word is in sound")
        XCTAssertTrue(self.inside(snapped, read.truth[0].start, read.truth[0].end))
        XCTAssertTrue(self.inside(snapped, read.truth[2].start, read.truth[2].end))
    }
}
