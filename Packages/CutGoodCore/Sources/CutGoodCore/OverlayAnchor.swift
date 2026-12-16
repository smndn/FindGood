import Foundation

// Overlay on a voiceover in Final Cut (VIDEO_PROJECT_PHASE3.md §5). The voiceover arrives as a
// compound of pieces cut from its recordings, each starting on its first sample and playing whole
// frames, rounded up (`HandoffPlanning.voiceoverPiece`), so no kept word is clipped. So the compound
// runs later than the voiceover's cut by up to a frame per piece, and it adds up: 40 pieces in, an
// overlay item placed at the cut's own time would be up to 40 frames early. Pure: no files are read.
//
// So a time on the cut goes through the piece its words are in. With piece i playing the cut's
// `cutStart_i ..< cutEnd_i`, sitting at compound frame `offset_i` for `frames_i` frames, and its clip
// starting in its recording at `clipStart_i` (its in point, on the sample, a little before the kept
// stretch's first sample `recordingStart_i` when it had to start earlier to fit the recording):
//
//     local(t) = (recordingStart_i + (t − cutStart_i)) − clipStart_i      where the word is in the clip
//     f(t)     = offset_i + ⌊local(t) · rate⌋, clamped to 0 … frames_i,   i the last piece with cutStart_i ≤ t
//
// The item is then never after its words and less than a frame before them, relative to its own piece,
// however many pieces come before. The brief's `⌊(t − cutStart_i) · rate⌋` is this with the in point
// taken as the kept stretch's start; it is out by up to a frame where a piece at a recording's end
// had to start earlier (the word lies later in its clip by that much), and by a sample's fraction
// wherever the start was floored onto a sample. A time before the first piece is its start; one in
// a stretch no piece plays (under a sample, dropped) or past the last is the next piece's start, or
// the compound's end. `f` never decreases: a piece ends at or before the frame the next begins.
//
// An item runs from `start = f(startUs)` (at most the compound's last frame) to
// `end = max(start + 1, f(endUs))` (at most the compound's end), so both its ends are on their words
// whichever pieces they fall in. It is anchored on the piece that compound frame `start` is in; a
// connected clip's offset is in its parent's time, so it is `clipStart_j + (start − offset_j) / rate`:
// the item sits on the compound's frame grid, and its offset is on the sample when the rate allows.
//
// Imported into Final Cut 2026-09-30 (a 50-piece voiceover, items near its start and its end): every
// item sat on the first frame of its piece, as planned, and Final Cut's own Export XML wrote the same
// offsets (to 1/3000 s, as it keeps a piece's in point). But the import warns once per item, "The item
// is not on an edit frame boundary", because the offset is between frames in the parent's own time;
// it cannot be both there and on the compound's frames while a piece starts on the sample. Offsets
// rounded onto the parent's frames warned the same, and Final Cut moved those items back down onto
// the compound's frames. So this is kept; an anchor free of the warning needs a parent that starts on
// a frame (Phase 5: the compound's ref-clip in the video's project). Built in `Handoff.makeVideo`
// (HandoffVideo.swift): the pieces go in a nested compound and the overlay is connected to its
// ref-clip at `startFrames`. Imported into Final Cut 2026-09-30: no warnings.
//
// The map is its own step (`HandoffTimeMap`), so a video's project (Phase 5) can put the same items
// on a ref-clip of the compound, whose own time is the compound's frames from 0, with no second formula.

/// The voiceover's cut, microseconds, to its compound's frames, through the pieces the compound holds.
public struct HandoffTimeMap: Equatable, Sendable {
    /// One piece of the compound as the export places it.
    public struct Piece: Equatable, Sendable {
        /// What it plays of the voiceover's cut: the running sum of the kept pieces' lengths.
        public var cutStartUs: Int64
        public var cutEndUs: Int64
        /// Where its kept stretch starts in its recording.
        public var recordingStartUs: Int64
        /// Its clip's in point in the recording (the clip's `start`), at or before `recordingStartUs`.
        public var clipStart: RationalTime
        /// Where it sits in the compound and how long it plays, whole frames.
        public var offsetFrames: Int64
        public var frames: Int64
        public init(cutStartUs: Int64, cutEndUs: Int64, recordingStartUs: Int64, clipStart: RationalTime, offsetFrames: Int64, frames: Int64) {
            self.cutStartUs = cutStartUs; self.cutEndUs = cutEndUs; self.recordingStartUs = recordingStartUs; self.clipStart = clipStart
            self.offsetFrames = offsetFrames; self.frames = frames
        }
    }
    /// In playing order, back to back in the compound.
    public let pieces: [Piece]
    public let rate: RationalRate
    public init(pieces: [Piece], rate: RationalRate) { self.pieces = pieces; self.rate = rate.reduced }

    /// The compound's length in frames.
    public var frames: Int64 { pieces.last.map { $0.offsetFrames + $0.frames } ?? 0 }

    /// `f(t)`: the compound frame the words at `us` on the cut are in.
    public func frame(atUs us: Int64) -> Int64 {
        guard !pieces.isEmpty else { return 0 }
        // The last piece starting at or before `us`.
        var low = 0, high = pieces.count
        while low < high {
            let mid = (low + high) / 2
            if pieces[mid].cutStartUs <= us { low = mid + 1 } else { high = mid }
        }
        let piece = pieces[max(low - 1, 0)]
        return piece.offsetFrames + min(max(Self.localFrames(piece, us: us, rate: rate), 0), piece.frames)
    }

    /// The piece compound frame `frame` is in; the last piece's end is in the last piece.
    public func piece(atFrame frame: Int64) -> Int? {
        guard !pieces.isEmpty else { return nil }
        var low = 0, high = pieces.count
        while low < high {
            let mid = (low + high) / 2
            if pieces[mid].offsetFrames <= frame { low = mid + 1 } else { high = mid }
        }
        return max(low - 1, 0)
    }

    /// Compound frame `frame` in piece `index`'s own time: its in point plus how far into it the frame is.
    public func time(ofFrame frame: Int64, inPiece index: Int) -> RationalTime {
        let piece = pieces[index]
        let into = RationalTime(num: (frame - piece.offsetFrames) * rate.den, den: rate.num)
        return piece.clipStart.adding(into) ?? piece.clipStart
    }

    /// `⌊local(t) · rate⌋` for `piece`, exactly: `local = (recordingStart + t − cutStart) / 10⁶ − cn/cd`.
    static func localFrames(_ piece: Piece, us: Int64, rate: RationalRate) -> Int64 {
        let x = piece.recordingStartUs &+ (us &- piece.cutStartUs)
        let cn = piece.clipStart.num, cd = piece.clipStart.den
        let g = max(FrameRate.gcd(1_000_000, cd), 1)
        // local = (x·(cd/g) − cn·(10⁶/g)) / (10⁶·cd/g), whose terms fit for any real voiceover.
        let (a, o1) = x.multipliedReportingOverflow(by: cd / g)
        let (b, o2) = cn.multipliedReportingOverflow(by: 1_000_000 / g)
        let (n, o3) = a.subtractingReportingOverflow(b)
        let (d, o4) = (1_000_000 / g).multipliedReportingOverflow(by: cd)
        let (dr, o5) = d.multipliedReportingOverflow(by: rate.den)
        if o1 || o2 || o3 || o4 || o5 || rate.num <= 0 || rate.den <= 0 {
            return Int64(((Double(x) / 1_000_000 - piece.clipStart.seconds) * rate.fps).rounded(.down))
        }
        return FrameRate.mulDivFloor(n, rate.num, dr)
    }
}

public enum OverlayAnchor {
    /// One overlay item placed in the compound.
    public struct AnchoredItem: Equatable, Sendable {
        /// Its index in the items given.
        public var item: Int
        /// The piece it is anchored on.
        public var piece: Int
        /// Where it starts and ends in the compound, whole frames.
        public var startFrames: Int64
        public var endFrames: Int64
        /// The connected clip's `offset`: in the piece's own time, `clipStart + (startFrames − offsetFrames) / rate`.
        public var offset: RationalTime
        public var durationFrames: Int64 { endFrames - startFrames }
    }

    /// Each item (times on the voiceover's cut) placed through `map`, in the order given. Empty when
    /// the compound is.
    public static func plan(map: HandoffTimeMap, items: [TimeIntervalUs]) -> [AnchoredItem] {
        let total = map.frames
        guard total > 0 else { return [] }
        return items.enumerated().map { index, item in
            let start = min(map.frame(atUs: item.startUs), total - 1)
            let end = min(max(start + 1, map.frame(atUs: item.endUs)), total)
            let piece = map.piece(atFrame: start)!
            return AnchoredItem(item: index, piece: piece, startFrames: start, endFrames: end, offset: map.time(ofFrame: start, inPiece: piece))
        }
    }

    /// A time for an FCPXML attribute: whole frames as `FrameRate.timeString` writes them, else on the
    /// recording's samples (`N/48000s`, as a piece's start is written), else exact.
    public static func text(_ time: RationalTime, rate: RationalRate, sampleRate: Int? = nil) -> String {
        let rate = rate.reduced
        if time.isMultiple(of: RationalTime(num: rate.den, den: rate.num)) {
            return FrameRate.timeString(frames: time.num * rate.num / (time.den * rate.den), rate: rate)
        }
        if let hz = sampleRate.map(Int64.init), hz > 0, time.isMultiple(of: RationalTime(num: 1, den: hz)) {
            return FrameRate.timeString(frames: time.num * hz / time.den, rate: RationalRate(num: hz, den: 1))
        }
        return time.description
    }
}
