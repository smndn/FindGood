import Foundation

// Reconcile (GoodJunk repo, DESIGN.md sections 2 and 6): once the voiceover is edited, match the beat
// sheet against what was actually said. A beat said as written (or close to it) keeps its footage and
// gets a start and end in the edited voiceover; a beat whose line was cut is marked dropped; where the
// voiceover went off script, the stretches no beat covers are handed back to be made into new beats
// (one AI call over just those stretches) and hunted as a top-up.

/// One word of the edited voiceover, on its timeline: the kept ranges played in order.
public struct EditedWord: Equatable, Sendable {
    public var text: String
    /// Microseconds from the start of the edited voiceover.
    public var startUs: Int64
    public var endUs: Int64
    /// Where it is in the original recording.
    public var sourceStartUs: Int64
    public init(text: String, startUs: Int64, endUs: Int64, sourceStartUs: Int64) {
        self.text = text; self.startUs = startUs; self.endUs = endUs; self.sourceStartUs = sourceStartUs
    }
}

public enum EditedTranscript {
    /// The words the edit keeps, in the order it plays them, with times on the edited timeline. A
    /// word counts when its middle falls inside a kept range; untimed words are left out.
    public static func words(_ words: [TranscriptWord], edit: EditDocument) -> [EditedWord] {
        let timed = words.compactMap { word -> (TranscriptWord, Int64, Int64)? in
            guard let start = word.startUs, let end = word.endUs, end > start else { return nil }
            return (word, start, end)
        }.sorted { $0.1 < $1.1 }
        var out: [EditedWord] = []
        var offset: Int64 = 0
        for range in edit.ranges {
            for (word, start, end) in timed {
                let middle = start + (end - start) / 2
                guard middle >= range.startUs, middle < range.endUs else { continue }
                let s = max(start, range.startUs), e = min(end, range.endUs)
                out.append(EditedWord(text: word.text, startUs: offset + (s - range.startUs), endUs: offset + (e - range.startUs), sourceStartUs: start))
            }
            offset += range.endUs - range.startUs
        }
        return out
    }

    public static func durationUs(_ edit: EditDocument) -> Int64 { edit.ranges.reduce(0) { $0 + ($1.endUs - $1.startUs) } }
}

public struct Reconciliation: Equatable, Sendable {
    /// The sheet's beats with `timing` or `dropped` set.
    public var beats: [Beat]
    /// Off-script stretches of the voiceover no beat covers, in order.
    public var offScript: [Stretch]
    /// Share of the voiceover's words that belong to a beat.
    public var covered: Double

    public struct Stretch: Equatable, Sendable {
        public var startUs: Int64
        public var endUs: Int64
        public var text: String
        public var words: Int
    }

    public init(beats: [Beat], offScript: [Stretch], covered: Double) { self.beats = beats; self.offScript = offScript; self.covered = covered }
}

public enum Reconcile {
    /// A beat is said "as written, or close to it" when at least this share of its words is heard.
    public static let keepShare = 0.5
    /// Off-script stretches shorter than this many words are left to their neighbours.
    public static let stretchWords = 6

    /// How far past the last matched beat to look for the next one, in words (room for ad-libs).
    public static let lookahead = 400

    /// Matches each beat, in script order, against the edited voiceover after the beat before it: the
    /// window where most of its words are heard in order (a longest common subsequence over normalised
    /// words, so cut and ad-libbed words simply don't match). Beats whose line was cut don't move the
    /// search on.
    public static func run(_ sheet: BeatSheet, transcript: [EditedWord], keepShare: Double = keepShare, stretchWords: Int = stretchWords) -> Reconciliation {
        let spoken = transcript.map { normalise($0.text) }
        var beats = sheet.beats
        var claimed = [Bool](repeating: false, count: transcript.count)
        var cursor = 0
        for index in beats.indices {
            beats[index].timing = nil; beats[index].dropped = nil
            let words = tokens(beats[index].words)
            guard !words.isEmpty else { continue }
            let wanted = Set(words)
            var best: (share: Double, hits: [Int], pairs: [(Int, Int)])?
            let limit = min(spoken.count, cursor + lookahead)
            var start = cursor
            while start < limit {
                defer { start += 1 }
                guard wanted.contains(spoken[start]) else { continue }
                let window = Array(spoken[start..<min(spoken.count, start + words.count * 2 + 4)])
                let pairs = lcs(words, window).map { ($0.0, start + $0.1) }
                let hits = densest(pairs.map(\.1), gap: max(6, words.count))
                let share = Double(hits.count) / Double(words.count)
                if best == nil || share > best!.share {
                    let kept = Set(hits)
                    best = (share, hits, pairs.filter { kept.contains($0.1) })
                }
                if share >= 0.999 { break }
            }
            if let best, best.share >= keepShare, let first = best.hits.first, let last = best.hits.last {
                var timing = BeatTiming(startUs: transcript[first].startUs, endUs: transcript[last].endUs, matched: (best.share * 100).rounded() / 100)
                if let anchor = beats[index].anchor, let said = mention(anchor, in: words, pairs: best.pairs, first: first, last: last) {
                    timing.mentionStartUs = transcript[said.lowerBound].startUs
                    timing.mentionEndUs = transcript[said.upperBound].endUs
                }
                beats[index].timing = timing
                for i in first...last { claimed[i] = true }
                cursor = last + 1
            } else {
                beats[index].dropped = true
            }
        }

        // Words no kept beat spans, in runs long enough to be a thought of their own.
        var stretches: [Reconciliation.Stretch] = []
        var run: [Int] = []
        func flush() {
            defer { run = [] }
            guard run.count >= stretchWords, let first = run.first, let last = run.last else { return }
            stretches.append(.init(startUs: transcript[first].startUs, endUs: transcript[last].endUs,
                                   text: run.map { transcript[$0].text }.joined(separator: " "), words: run.count))
        }
        for i in transcript.indices {
            if claimed[i] || spoken[i].isEmpty { if claimed[i] { flush() }; continue }
            run.append(i)
        }
        flush()
        let spokenCount = spoken.filter { !$0.isEmpty }.count
        let covered = spokenCount == 0 ? 0 : Double(claimed.enumerated().filter { $0.element && !spoken[$0.offset].isEmpty }.count) / Double(spokenCount)
        return Reconciliation(beats: beats, offScript: stretches, covered: covered)
    }

    /// Which spoken words (indices into the transcript) say a beat's `anchor`: the anchor's place among
    /// the beat's script words, mapped through the words the match paired (script word → spoken word).
    /// A script word left unpaired (misheard: "Franke" heard as "Frankie") is placed by its paired
    /// neighbours, one spoken word per script word, kept between them and within the beat's
    /// `first`…`last`. Nil when the anchor is not among the words, or nothing near it was paired.
    static func mention(_ anchor: String, in words: [String], pairs: [(Int, Int)], first: Int, last: Int) -> ClosedRange<Int>? {
        let wanted = tokens(anchor)
        guard !wanted.isEmpty, words.count >= wanted.count, !pairs.isEmpty,
              let at = (0...(words.count - wanted.count)).first(where: { Array(words[$0..<($0 + wanted.count)]) == wanted }) else { return nil }
        func spoken(_ k: Int) -> Int {
            if let pair = pairs.first(where: { $0.0 == k }) { return pair.1 }
            let before = pairs.last { $0.0 < k }, after = pairs.first { $0.0 > k }
            var guess: Int
            if let before { guess = before.1 + (k - before.0) } else if let after { guess = after.1 - (after.0 - k) } else { guess = first }
            if let before { guess = max(guess, before.1 + 1) }
            if let after { guess = min(guess, after.1 - 1) }
            return min(max(guess, first), last)
        }
        let start = spoken(at), end = max(start, spoken(at + wanted.count - 1))
        return start...end
    }

    /// Where `text` is said between `startUs` and `endUs`: the first run of the cut's words that spells
    /// it (case, accents, punctuation and spaces ignored, so "747-400" is found as "747 400"), or a word
    /// that starts with it ("Qantas'"). Nil when it is not there. For a beat whose script words were not
    /// matched word by word (an off-script beat, a sheet's stored timing).
    public static func said(_ text: String, from startUs: Int64, to endUs: Int64, words: [EditedWord]) -> (startUs: Int64, endUs: Int64)? {
        let wanted = tokens(text).joined()
        guard !wanted.isEmpty else { return nil }
        let inside = words.filter { $0.endUs > startUs && $0.startUs < endUs }.sorted { $0.startUs < $1.startUs }
        let spelled = inside.map { normalise($0.text) }
        let reach = tokens(text).count + 3
        for start in spelled.indices {
            var joined = ""
            for index in start..<min(start + reach, spelled.count) {
                joined += spelled[index]
                if joined == wanted { return (max(startUs, inside[start].startUs), inside[index].endUs) }
                if !wanted.hasPrefix(joined) { break }
            }
        }
        if let at = spelled.firstIndex(where: { $0.count > wanted.count && $0.hasPrefix(wanted) }) { return (max(startUs, inside[at].startUs), inside[at].endUs) }
        return nil
    }

    /// `timing` with its mention found by `said` (kept when it already has one).
    public static func withMention(_ timing: BeatTiming, anchor: String?, words: [EditedWord]) -> BeatTiming {
        guard let anchor, timing.mentionStartUs == nil, let at = said(anchor, from: timing.startUs, to: timing.endUs, words: words) else { return timing }
        var found = timing
        found.mentionStartUs = at.startUs; found.mentionEndUs = min(timing.endUs, at.endUs)
        return found
    }

    /// The biggest cluster of matched positions: a stray "the" matched far away doesn't stretch a beat.
    static func densest(_ positions: [Int], gap: Int) -> [Int] {
        let sorted = positions.sorted()
        guard var group = sorted.first.map({ [$0] }) else { return [] }
        var best: [Int] = []
        for position in sorted.dropFirst() {
            if position - group.last! > gap { if group.count > best.count { best = group }; group = [position] }
            else { group.append(position) }
        }
        return group.count > best.count ? group : best
    }

    static func tokens(_ text: String) -> [String] {
        text.split(whereSeparator: { $0.isWhitespace || $0 == "—" || $0 == "–" }).map { normalise(String($0)) }.filter { !$0.isEmpty }
    }

    static func normalise(_ word: String) -> String {
        word.lowercased().folding(options: .diacriticInsensitive, locale: nil).unicodeScalars
            .filter { CharacterSet.alphanumerics.contains($0) }.map(String.init).joined()
    }

    /// Index pairs of a longest common subsequence of `a` and `b`, in order.
    static func lcs(_ a: [String], _ b: [String]) -> [(Int, Int)] {
        let n = a.count, m = b.count
        guard n > 0, m > 0 else { return [] }
        var table = [Int32](repeating: 0, count: (n + 1) * (m + 1))
        for i in stride(from: n - 1, through: 0, by: -1) {
            for j in stride(from: m - 1, through: 0, by: -1) {
                table[i * (m + 1) + j] = a[i] == b[j] ? table[(i + 1) * (m + 1) + j + 1] + 1
                    : max(table[(i + 1) * (m + 1) + j], table[i * (m + 1) + j + 1])
            }
        }
        var pairs: [(Int, Int)] = []
        var i = 0, j = 0
        while i < n, j < m {
            if a[i] == b[j] { pairs.append((i, j)); i += 1; j += 1 }
            else if table[(i + 1) * (m + 1) + j] >= table[i * (m + 1) + j + 1] { i += 1 }
            else { j += 1 }
        }
        return pairs
    }
}
