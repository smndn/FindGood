import Foundation

// What the Overlay tab's picture plays (VIDEO_PROJECT_PHASE3.md §3, WP4): the voiceover's rendered
// cut, with each beat's chosen clip over the words it covers. This file is the plan, pure: which
// clip goes where, on the frame grid, placed by words. `OverlayComposition` turns a plan into an
// AVFoundation composition.
//
// Placed by words, not seconds. A beat's stretch is remembered as the first and last words it covers
// in the master's transcript (`OverlayWordAnchor`, kept in `overlay.json` after a reconcile). The cut can
// then change freely: each build finds where those words play in the current cut, so an item stays
// on its words, moving with a trim before it and shrinking with a cut inside it. The Final Cut
// export anchors the same way, through the pieces (§5).

/// The words an overlay item covers: the first and last, by the master transcript's word ids.
public struct OverlayWordAnchor: Codable, Equatable, Hashable, Sendable {
    public var firstWordId: String
    public var lastWordId: String
    public init(firstWordId: String, lastWordId: String) { self.firstWordId = firstWordId; self.lastWordId = lastWordId }
}

/// The master's words and a cut of it: where each word plays now.
public struct OverlayWordClock: Sendable {
    /// Master start of each timed word, by id.
    let masterStart: [String: Int64]
    /// Word id at each master start.
    let wordAt: [Int64: String]
    /// The cut's words, ordered by where they are in the master.
    let kept: [EditedWord]
    /// The cut's words in playing order (`EditedTranscript.words`).
    public let edited: [EditedWord]
    public let durationUs: Int64
    /// What the edit plays (`VoiceoverStore.editHash`), holds or not: opening a hold is not a new cut,
    /// so nothing matched to the cut (beats, the lock) goes stale by it.
    public let editHash: String
    /// The voiceover's holds on this cut (`VoiceoverHoldMap`): every time here has them in already.
    public let holds: VoiceoverHoldMap
    /// The cut's words in playing order before any hold, and its length: what `holding` starts from.
    let cutWords: [EditedWord]

    /// `holds`: the voiceover's (`VoiceoverMaster.holds`); its words, and everything placed by them,
    /// play later by every hold opened before them, and the cut is longer by them all.
    public init(transcript: [TranscriptWord], edit: EditDocument, holds: [VoiceoverHold] = []) {
        var starts: [String: Int64] = [:], ids: [Int64: String] = [:]
        for word in transcript where !word.isSpacing {
            guard let start = word.startUs, let end = word.endUs, end > start else { continue }
            starts[word.id] = start
            if ids[start] == nil { ids[start] = word.id }
        }
        self.init(masterStart: starts, wordAt: ids, cutWords: EditedTranscript.words(transcript.filter { !$0.isSpacing }, edit: edit),
                  cutDurationUs: EditedTranscript.durationUs(edit), editHash: VoiceoverStore.editHash(edit), holds: holds)
    }

    init(masterStart: [String: Int64], wordAt: [Int64: String], cutWords: [EditedWord], cutDurationUs: Int64, editHash: String, holds: [VoiceoverHold]) {
        self.masterStart = masterStart; self.wordAt = wordAt; self.cutWords = cutWords; self.editHash = editHash
        let map = VoiceoverHoldMap(holds: holds, edited: cutWords, wordAt: wordAt, cutDurationUs: cutDurationUs)
        self.holds = map
        edited = map.isEmpty ? cutWords : cutWords.map { word in
            var held = word
            held.startUs = map.held(word.startUs); held.endUs = map.held(word.endUs, isEnd: true)
            return held
        }
        kept = edited.sorted { $0.sourceStartUs < $1.sourceStartUs }
        durationUs = map.durationUs
    }

    /// Where the anchor's words play in this cut, from the first kept word's start to the last kept
    /// word's end; nil when the cut keeps none of them or the words are not in this transcript.
    public func place(_ anchor: OverlayWordAnchor) -> (startUs: Int64, endUs: Int64)? {
        guard let first = masterStart[anchor.firstWordId], let last = masterStart[anchor.lastWordId], last >= first else { return nil }
        // The first kept word at or after `first`, by binary search, then along to `last`.
        var low = 0, high = kept.count
        while low < high { let mid = (low + high) / 2; if kept[mid].sourceStartUs < first { low = mid + 1 } else { high = mid } }
        var start: Int64?, end: Int64?
        var index = low
        while index < kept.count, kept[index].sourceStartUs <= last {
            start = min(start ?? .max, kept[index].startUs); end = max(end ?? .min, kept[index].endUs)
            index += 1
        }
        guard let start, let end, end > start else { return nil }
        return (start, end)
    }

    /// Whether every word the anchor names is in this transcript.
    public func knows(_ anchor: OverlayWordAnchor) -> Bool { masterStart[anchor.firstWordId] != nil && masterStart[anchor.lastWordId] != nil }
}

public enum OverlayPlayback {
    /// The picture's grid when the video's is not given.
    public static let defaultRate = RationalRate(num: 30, den: 1)

    /// Where a found clip's file is: its library's folder plus its path, or nil when no attached library
    /// could hold it. Existence is checked by `plan`.
    public typealias Resolve = (PlacedClip) -> URL?

    /// A resolver over the attached FindGood libraries (`FindGoodLibrary.attached`): the library of the
    /// clip's kind and name (of two with one name, such as an old library left at the top of a drive
    /// above a newer one, the one holding the file); with no name, the first of its kind holding the file.
    /// A file kept with the video (`libraryKind` "project", docs/OWN_MEDIA.md) is in `package`, at its
    /// path there; nil without one.
    public static func resolver(libraries: [FindGoodLibrary], package: URL? = nil) -> Resolve {
        { clip in
            guard let path = clip.relativePath, !path.isEmpty else { return nil }
            if clip.libraryKind == OverlayOwnMedia.projectKind {
                guard let package, !path.hasPrefix("/"), !path.split(separator: "/").contains("..") else { return nil }
                return package.appendingPathComponent(path)
            }
            let kind = libraries.filter { $0.kind == clip.libraryKind }
            let named = kind.filter { $0.name == clip.libraryName }.map { $0.url(of: path) }
            if named.count > 1, let url = named.first(where: { FileManager.default.fileExists(atPath: $0.path) }) { return url }
            if let url = named.first { return url }
            return kind.map { $0.url(of: path) }.first { FileManager.default.fileExists(atPath: $0.path) }
        }
    }

    /// The sheet's beats with `timing` where their words play in the current cut (nil where the cut
    /// dropped them). See `plan`.
    public static func placedBeats(state: OverlayState, clock: OverlayWordClock) -> [Beat] {
        guard let sheet = state.sheet else { return [] }
        let reconciledHere = state.reconcile?.editHash == clock.editHash
        var matched: [String: BeatTiming]?
        func wordsMatched() -> [String: BeatTiming] {
            if let matched { return matched }
            let run = Reconcile.run(BeatSheet(beats: sheet.beats.filter { $0.added != true }, script: sheet.script), transcript: clock.edited)
            let found = Dictionary(run.beats.compactMap { beat in beat.timing.map { (beat.id, $0) } }, uniquingKeysWith: { a, _ in a })
            matched = found
            return found
        }
        return sheet.beats.map { beat in
            var placed = beat
            if let anchor = state.anchors[beat.id], clock.knows(anchor) {
                placed.timing = clock.place(anchor).map { BeatTiming(startUs: $0.startUs, endUs: $0.endUs, matched: beat.timing?.matched ?? 1) }
                placed.dropped = placed.timing == nil ? true : nil
            } else if reconciledHere || beat.added == true {
                // Off-script beats have no script words to match: their reconciled stretch is all there is.
                if !reconciledHere { placed.timing = nil }
            } else {
                placed.timing = wordsMatched()[beat.id]
                placed.dropped = placed.timing == nil ? true : nil
            }
            // The mention: on its kept words when the cut still says them inside the stretch, else
            // matched with the stretch (`Reconcile.run`), else found by its spelling.
            if beat.anchor != nil, var timing = placed.timing {
                timing.mentionStartUs = nil; timing.mentionEndUs = nil
                if let mention = state.mentions[beat.id], clock.knows(mention), let at = clock.place(mention),
                   at.startUs >= timing.startUs, at.startUs < timing.endUs {
                    timing.mentionStartUs = at.startUs; timing.mentionEndUs = min(at.endUs, timing.endUs)
                } else if !reconciledHere, beat.added != true, let matched = wordsMatched()[beat.id], matched.startUs == timing.startUs {
                    timing.mentionStartUs = matched.mentionStartUs; timing.mentionEndUs = matched.mentionEndUs
                }
                placed.timing = Reconcile.withMention(timing, anchor: beat.anchor, words: clock.edited)
            }
            return placed
        }
    }
}
