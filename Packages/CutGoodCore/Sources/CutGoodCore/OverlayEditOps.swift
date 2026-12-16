import Foundation

/// Simon's edits to an overlay timeline (`OverlayEdit`, docs/OVERLAY_PIPELINE.md step 5): trim,
/// move, snap to words, layers, delete, another source, a new animation. Pure: each op returns a new
/// edit, so undo keeps the old one.
///
/// Edges sit on words: a clip's start on a word's start, its end on a word's end, each plus an
/// offset (`OverlayEdit.Edge`). Dragged, an edge snaps to the nearest such word boundary (or another
/// clip's edge, the playhead, a hold's end) within a tolerance in time, and says what it snapped to;
/// held free (⌥), it stays where it is put, anchored to the nearest word by an offset, so it still
/// follows its words if the cut changes. A clip keeps its layer unless dragged up or down to another;
/// moved or trimmed over another clip there, it goes up to the lowest layer where it fits ("sits
/// above"); empty layers close up. A footage clip's start trimmed cuts its opening, as in Final Cut.
public enum OverlayEditOps {
    /// A made clip whose length is within this of its animation's is not stale (about a frame).
    public static let staleToleranceUs: Int64 = 40_000

    // MARK: Speed-fitting

    /// A made clip whose animation is longer or shorter than the clip plays the whole animation sped up
    /// or slowed down to fill it, as long as the speed stays within these (Simon, 2026-10-08): slower
    /// than 0.8× drags, faster than 2× is a blur. Outside them the clip is stale (Quick Re-time, Reanimate).
    public static let slowestSpeed = 0.8
    public static let fastestSpeed = 2.0

    /// How fast an animation `animationUs` long plays to fill a clip `clipUs` long: its length over the
    /// clip's (2 plays it twice as fast). Nil when that is outside `slowestSpeed`…`fastestSpeed`.
    public static func speed(animationUs: Int64, clipUs: Int64) -> Double? {
        guard animationUs > 0, clipUs > 0 else { return nil }
        let rate = Double(animationUs) / Double(clipUs)
        return rate >= slowestSpeed - 1e-9 && rate <= fastestSpeed + 1e-9 ? rate : nil
    }

    public enum Side: Sendable { case start, end }

    // MARK: The words

    /// A word of the cut: its id in the master's transcript and where it plays now.
    public struct Word: Equatable, Sendable {
        public var id: String
        public var text: String
        public var startUs: Int64
        public var endUs: Int64
        public init(id: String, text: String, startUs: Int64, endUs: Int64) { self.id = id; self.text = text; self.startUs = startUs; self.endUs = endUs }
        public func boundary(_ side: Side) -> Int64 { side == .start ? startUs : endUs }
    }

    /// A hold in the voice (`VoiceoverHold`) where the timeline shows it: from `startUs` to `endUs`, after
    /// the word `afterWordId` (nil: before the first).
    public struct Hold: Equatable, Sendable {
        public var id: String
        public var afterWordId: String?
        public var startUs: Int64
        public var endUs: Int64
        public init(id: String, afterWordId: String?, startUs: Int64, endUs: Int64) {
            self.id = id; self.afterWordId = afterWordId; self.startUs = startUs; self.endUs = endUs
        }
    }

    /// The cut's words in playing order: what edges anchor to and snap to.
    public struct Words: Sendable {
        public let list: [Word]
        public let durationUs: Int64
        /// The holds in the voice, in order: an edge inside one anchors on the word before it.
        public let holds: [Hold]
        private let index: [String: Int]
        /// Word ends in order (the list is in order of starts; ends follow for words that don't overlap).
        private let ends: [Word]

        public init(_ words: [Word], durationUs: Int64, holds: [Hold] = []) {
            list = words.sorted { $0.startUs < $1.startUs }
            ends = list.sorted { $0.endUs < $1.endUs }
            self.durationUs = durationUs
            self.holds = holds
            index = Dictionary(list.enumerated().map { ($0.element.id, $0.offset) }, uniquingKeysWith: { a, _ in a })
        }

        /// The cut `clock` plays, its words by their master ids, and its holds.
        public init(clock: OverlayWordClock) {
            let words = clock.edited.compactMap { word -> Word? in
                guard let id = clock.wordAt[word.sourceStartUs], word.endUs > word.startUs else { return nil }
                return Word(id: id, text: word.text, startUs: word.startUs, endUs: word.endUs)
            }
            self.init(words, durationUs: clock.durationUs,
                      holds: clock.holds.placed.map { Hold(id: $0.id, afterWordId: $0.afterWordId, startUs: $0.heldStartUs, endUs: $0.heldEndUs) })
        }

        public func word(_ id: String?) -> Word? { id.flatMap { index[$0] }.map { list[$0] } }
    }

    // MARK: Where clips are

    // MARK: Snapping

    // MARK: Trim and move

    // MARK: Holds

    // MARK: Layers

    // MARK: Delete, add, change

    // MARK: Leave for Final Cut

    // MARK: Empty stretches

    // MARK: Split

    // MARK: Helpers
}

extension OverlayEdit.Clip {
    public var foundSource: OverlayEdit.Found? { if case .found(let found) = source { return found }; return nil }
    /// A made clip's animation, once rendered.
    public var madeAnimation: OverlayState.MadeAnimation? { if case .made(_, let animation) = source { return animation }; return nil }

    /// `playbackSpeed` with the clip `lengthUs` long (where the Final Cut send places it on the cut now).
    public func playbackSpeed(over lengthUs: Int64) -> Double {
        guard let made = animationUs, madeAnimation != nil, abs(lengthUs - made) > OverlayEditOps.staleToleranceUs else { return 1 }
        return OverlayEditOps.speed(animationUs: made, clipUs: lengthUs) ?? 1
    }
}

extension OverlayEdit.Found {
    /// A found clip as the placement holds it, from `sourceStart`.
    public func placed(sourceStart: Double) -> PlacedClip {
        var placed = PlacedClip(clipId: clipId, libraryName: libraryName, libraryKind: libraryKind, relativePath: relativePath, title: title, isStill: isStill,
                                sourceStart: sourceStart, sourceDuration: sourceDuration, fit: fit, thumbKey: thumbKey)
        placed.upscaled = upscaled
        placed.sourcePage = sourcePage
        placed.sourceSite = sourceSite
        placed.crop = crop
        placed.shotId = shotId
        return placed
    }
}
