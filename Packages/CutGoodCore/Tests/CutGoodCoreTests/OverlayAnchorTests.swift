import XCTest
@testable import CutGoodCore

/// Overlay anchored inside a voiceover's compound (VIDEO_PROJECT_PHASE3.md §5, `OverlayAnchor`).
final class OverlayAnchorTests: XCTestCase {
    /// A small deterministic generator, so a failure can be run again.
    struct Seeded {
        var state: UInt64
        mutating func next(_ range: ClosedRange<Int64>) -> Int64 {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return range.lowerBound + Int64((state >> 33) % UInt64(range.upperBound - range.lowerBound + 1))
        }
    }

    /// Pieces as the export places them: each through `HandoffPlanning.voiceoverPiece`, back to back,
    /// with its span on the cut the running sum of the kept lengths.
    static func map(_ kept: [(startUs: Int64, endUs: Int64, recordingSamples: Int64)], rate: RationalRate = RationalRate(num: 30, den: 1)) -> HandoffTimeMap {
        var pieces: [HandoffTimeMap.Piece] = [], cut: Int64 = 0, offset: Int64 = 0
        for piece in kept {
            defer { cut += piece.endUs - piece.startUs }
            guard let planned = HandoffPlanning.voiceoverPiece(startUs: piece.startUs, endUs: piece.endUs, recordingSamples: piece.recordingSamples,
                                                               sampleRate: 48_000, sequenceRate: rate) else { continue }
            pieces.append(.init(cutStartUs: cut, cutEndUs: cut + piece.endUs - piece.startUs, recordingStartUs: piece.startUs,
                                clipStart: RationalTime(fcpxml: planned.start)!, offsetFrames: offset, frames: planned.frames))
            offset += planned.frames
        }
        return HandoffTimeMap(pieces: pieces, rate: rate)
    }

    static func us(samples: Int64) -> Int64 { samples * 1_000_000 / 48_000 }

    /// 200 pieces of odd sample lengths from two recordings, some at a recording's very end, and
    /// random overlay items: every item is on its words within a frame, relative to its own piece,
    /// never past the compound's end, anchored where it says, and starts never go backwards.
    func testTwoHundredPiecesKeepEveryItemOnItsWords() {
        var random = Seeded(state: 20260930)
        let recordingSamples: [Int64] = [48_000 * 300 + 17, 48_000 * 240 + 5]
        var kept: [(startUs: Int64, endUs: Int64, recordingSamples: Int64)] = []
        for index in 0..<200 {
            let samples = recordingSamples[index % 2]
            let length = random.next(2_400...72_000) | 1
            // Every tenth piece ends at its recording's end, so it has to start earlier to fit.
            let first = index % 10 == 9 ? samples - length : random.next(0...(samples - length))
            kept.append((Self.us(samples: first), Self.us(samples: first + length), samples))
        }
        let map = Self.map(kept)
        XCTAssertEqual(map.pieces.count, 200)
        let cutUs = map.pieces.last!.cutEndUs, total = map.frames, rate = 30.0

        var times = (0..<400).map { _ in random.next(0...(cutUs - 1)) }.sorted()
        times += [cutUs - 1, cutUs, cutUs + 5_000_000]
        let items = times.map { TimeIntervalUs(startUs: $0, endUs: $0 + random.next(1...8_000_000)) }
        let anchored = OverlayAnchor.plan(map: map, items: items)
        XCTAssertEqual(anchored.count, items.count)

        /// Where the words at `us` on the cut sit in the compound, seconds, through the piece they are in.
        func words(_ us: Int64) -> Double? {
            guard let piece = map.pieces.last(where: { $0.cutStartUs <= us }), us < piece.cutEndUs else { return nil }
            return Double(piece.offsetFrames) / rate + Double(piece.recordingStartUs + us - piece.cutStartUs) / 1_000_000 - piece.clipStart.seconds
        }
        var last: Int64 = -1
        for item in anchored {
            let given = items[item.item]
            XCTAssertGreaterThanOrEqual(item.startFrames, last, "starts never go backwards")
            last = item.startFrames
            XCTAssertLessThan(item.startFrames, total)
            XCTAssertLessThanOrEqual(item.endFrames, total, "never past the compound's end")
            XCTAssertGreaterThanOrEqual(item.durationFrames, 1)
            if let word = words(given.startUs) {
                let at = Double(item.startFrames) / rate
                XCTAssertTrue(at <= word + 1e-9 && word - at < 1 / rate + 1e-9, "item \(item.item) starts \(at) for words at \(word)")
            }
            if let word = words(given.endUs), item.endFrames > item.startFrames + 1 {
                let at = Double(item.endFrames) / rate
                XCTAssertTrue(at <= word + 1e-9 && word - at < 1 / rate + 1e-9, "item \(item.item) ends \(at) for words at \(word)")
            }
            // Anchored on the piece its start frame is in, at exactly that frame in the piece's own time.
            let piece = map.pieces[item.piece]
            XCTAssertTrue(piece.offsetFrames <= item.startFrames && item.startFrames < piece.offsetFrames + piece.frames)
            XCTAssertEqual(item.offset, piece.clipStart.adding(RationalTime(num: item.startFrames - piece.offsetFrames, den: 30)))
        }
        // The cut's own frames, as the export placed overlay before, fall ever further behind.
        let naive = FrameRate.floorFrames(us: times[399], rate: RationalRate(num: 30, den: 1))
        XCTAssertGreaterThan(anchored[399].startFrames - naive, 40, "the drift this fixes")
    }

    /// A piece that ends at its recording's end starts earlier to fit, so its words lie later in its
    /// clip: the item follows them, where the cut's own offset into the piece would be a frame early.
    func testAPieceMovedBackFromTheRecordingsEndCarriesItsWordsLater() {
        let samples: Int64 = 48_000 * 10
        // Kept: 9.99 s to the end, 0.01 s; one frame at 30 fps is more, so the clip starts 1/30 s before the end.
        let map = Self.map([(0, 1_000_000, samples), (9_990_000, 10_000_000, samples)])
        XCTAssertEqual(map.pieces[1].clipStart, RationalTime(num: 9 * 30 + 29, den: 30))
        XCTAssertEqual(map.pieces[1].offsetFrames, 30)
        // The cut's 1.0 s is the recording's 9.99 s, 0.7 of the way into the clip's only frame.
        XCTAssertEqual(map.frame(atUs: 1_000_000), 30)
        XCTAssertEqual(map.frame(atUs: 1_009_999), 30)
        XCTAssertEqual(map.frame(atUs: 1_010_000), 31, "the end")
        XCTAssertEqual(map.frame(atUs: -5), 0)
    }

    func testTheCompoundsLastFrameHoldsAnItemAtTheEnd() {
        let map = Self.map([(0, 1_000_000, 48_000 * 5)])
        let anchored = OverlayAnchor.plan(map: map, items: [TimeIntervalUs(startUs: 1_000_000, endUs: 2_000_000)])
        XCTAssertEqual(anchored.map(\.startFrames), [29])
        XCTAssertEqual(anchored.map(\.endFrames), [30])
        XCTAssertEqual(OverlayAnchor.plan(map: HandoffTimeMap(pieces: [], rate: RationalRate(num: 30, den: 1)), items: [TimeIntervalUs(startUs: 0, endUs: 1)]), [])
    }

    func testTimesAreWrittenOnFramesThenSamples() {
        let thirty = RationalRate(num: 30, den: 1)
        XCTAssertEqual(OverlayAnchor.text(RationalTime(num: 3, den: 1), rate: thirty), "90/30s")
        XCTAssertEqual(OverlayAnchor.text(RationalTime(num: 2401, den: 48_000), rate: thirty, sampleRate: 48_000), "2401/48000s")
        XCTAssertEqual(OverlayAnchor.text(RationalTime(num: 1, den: 7), rate: thirty, sampleRate: 48_000), "1/7s")
        XCTAssertEqual(OverlayAnchor.text(RationalTime(num: 1001, den: 30_000), rate: RationalRate(num: 30_000, den: 1001)), "1001/30000s")
    }
}
