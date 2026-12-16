import Foundation

// What the script says around a beat, for the finder (Simon, 2026-10-06: "give it the paragraph, or the
// sentence on either side, so it knows what this section is about, and then let it find things").
//
// CutGood fills `Beat.context` and `BeatSheet.topic` on the copy of the sheet a hunt sends (`attach`):
// from the locked voiceover's words with their fixes in the new flow, from the cut's (or the script's)
// text in the old one. Good Junk keeps only its own beat fields (goodjunk.beats.v1: id, line, words, see,
// match, people, want, queries, skip, note, alsoFootage) and its sheet's people, languages and source, so
// the context also rides in `note`, as a last paragraph "Context: …" (`folded`), which it keeps up to
// 1000 characters. FindGood takes it out of the note again (`received`), and works it out from the
// segment's script itself when the note had no room for it; the topic it has from the hunt's production.

public enum BeatContext {
    /// At most this many characters of context per beat.
    public static let limit = 600
    /// A paragraph up to this many words is given whole, in place of the sentences on either side.
    public static let paragraphWords = 80
    /// How the context starts its paragraph in a beat's note.
    public static let notePrefix = "Context: "
    /// Good Junk keeps a beat's note up to this many characters.
    public static let noteLimit = 1000
    /// Context squeezed into less room than this isn't worth sending in the note.
    static let noteMinimum = 80

    // MARK: Building it

    /// The text read once into sentences, paragraphs and lowercase words, for finding many beats in it.
    public struct Reading: Sendable {
        struct Sentence: Sendable { var text: String; var paragraph: Int; var words: Int }
        var sentences: [Sentence] = []
        /// Every word, normalised, with the sentence it is in.
        var tokens: [String] = []
        var sentenceOf: [Int] = []
        var positions: [String: [Int]] = [:]

        public init(_ text: String) {
            let paragraphs = text.replacingOccurrences(of: "\r\n", with: "\n")
                .components(separatedBy: "\n\n")
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            for (p, paragraph) in paragraphs.enumerated() {
                for line in paragraph.components(separatedBy: "\n") {
                    for sentence in BeatContext.sentences(line) {
                        let words = BeatContext.tokens(sentence)
                        guard !words.isEmpty else { continue }
                        let index = sentences.count
                        sentences.append(Sentence(text: sentence, paragraph: p, words: words.count))
                        for word in words {
                            positions[word, default: []].append(tokens.count)
                            tokens.append(word); sentenceOf.append(index)
                        }
                    }
                }
            }
        }

        /// The first and last sentence the words are said in: nil when under half of them are found together.
        func span(of words: String) -> (first: Int, last: Int)? {
            let beat = BeatContext.tokens(words)
            guard !beat.isEmpty, !tokens.isEmpty else { return nil }
            // Anchored on the rarest of the beat's first few words, so a long text is looked at in few places.
            let lead = beat.prefix(6).enumerated().min { (positions[$0.element]?.count ?? .max) < (positions[$1.element]?.count ?? .max) }
            var starts: [Int] = []
            if let lead, let at = positions[lead.element] { starts = at.map { max(0, $0 - lead.offset) } }
            // Not one of the first words is in the text (a fixed name, a changed line): try the rest of them.
            if starts.isEmpty {
                for (offset, word) in beat.enumerated() { if let at = positions[word] { starts = at.map { max(0, $0 - offset) }; break } }
            }
            var best: (matched: Int, first: Int, last: Int)?
            for start in Set(starts).sorted() {
                let lower = max(0, start - 3), upper = min(tokens.count, start + beat.count + beat.count / 2 + 3)
                guard lower < upper, let found = Self.common(beat, Array(tokens[lower..<upper])) else { continue }
                if best == nil || found.matched > best!.matched { best = (found.matched, lower + found.first, lower + found.last) }
            }
            guard let best, best.matched * 2 >= beat.count, best.matched >= min(2, beat.count) else { return nil }
            return (sentenceOf[best.first], sentenceOf[best.last])
        }

        /// The longest run of `a`'s words found in order in `b`: how many, and where in `b` it starts and ends.
        static func common(_ a: [String], _ b: [String]) -> (matched: Int, first: Int, last: Int)? {
            let n = a.count, m = b.count
            var table = [[Int]](repeating: [Int](repeating: 0, count: m + 1), count: n + 1)
            for i in stride(from: n - 1, through: 0, by: -1) {
                for j in stride(from: m - 1, through: 0, by: -1) {
                    table[i][j] = a[i] == b[j] ? table[i + 1][j + 1] + 1 : max(table[i + 1][j], table[i][j + 1])
                }
            }
            guard table[0][0] > 0 else { return nil }
            var i = 0, j = 0, first: Int?, last = 0
            while i < n, j < m {
                if a[i] == b[j] { if first == nil { first = j }; last = j; i += 1; j += 1 }
                else if table[i + 1][j] >= table[i][j + 1] { i += 1 } else { j += 1 }
            }
            return (table[0][0], first ?? 0, last)
        }
    }

    /// The script around `words`: the sentence before, the sentences they are said in and the sentence
    /// after, or their paragraph when it is short (up to `paragraphWords`) and holds more than them;
    /// at most `limit` characters. Nil when the words aren't found, or nothing is around them.
    public static func context(for words: String, in reading: Reading) -> String? {
        guard let (first, last) = reading.span(of: words) else { return nil }
        let s = reading.sentences
        let own = s[first...last].map(\.text).joined(separator: " ")
        var before: String?, after: String?
        if s[first].paragraph == s[last].paragraph {
            let paragraph = s.indices.filter { s[$0].paragraph == s[first].paragraph }
            if paragraph.count > last - first + 1, paragraph.reduce(0, { $0 + s[$1].words }) <= paragraphWords {
                before = paragraph.filter { $0 < first }.map { s[$0].text }.joined(separator: " ")
                after = paragraph.filter { $0 > last }.map { s[$0].text }.joined(separator: " ")
            }
        }
        if before == nil && after == nil {
            before = first > 0 ? s[first - 1].text : nil
            after = last + 1 < s.count ? s[last + 1].text : nil
        }
        let text = joined(before: before, own: own, after: after, limit: limit)
        // Nothing beyond the beat's own words: no context worth giving.
        return tokens(text) == tokens(words) ? nil : text
    }

    /// What the video is about: its title and the segment's, each once ("Qantas · The Kangaroo Route").
    public static func topic(video: String?, segment: String?) -> String? {
        var parts: [String] = []
        for part in [video, segment] {
            let text = (part ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty, text != VideoSegment.defaultTitle, !parts.contains(where: { $0.caseInsensitiveCompare(text) == .orderedSame }) else { continue }
            parts.append(text)
        }
        return parts.isEmpty ? nil : String(parts.joined(separator: " · ").prefix(200))
    }

    // MARK: Through Good Junk

    /// The sheet as it crosses Good Junk: each beat's context also in its note, as a last paragraph,
    /// shortened to fit Good Junk's note limit (left out when there's no room worth it).
    public static func folded(_ sheet: BeatSheet) -> BeatSheet {
        var next = sheet
        for index in next.beats.indices { next.beats[index] = folded(next.beats[index]) }
        return next
    }

    public static func folded(_ beat: Beat) -> Beat {
        guard let context = beat.context?.trimmingCharacters(in: .whitespacesAndNewlines), !context.isEmpty else { return beat }
        let note = (beat.note ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard split(note).context == nil else { return beat }
        let room = noteLimit - (note.isEmpty ? 0 : note.count + 2) - notePrefix.count
        guard room >= noteMinimum else { return beat }
        var next = beat
        next.note = (note.isEmpty ? "" : note + "\n\n") + notePrefix + clipped(context, room)
        return next
    }

    /// A note with its folded context taken out: the note left (nil when empty) and the context.
    public static func split(_ note: String?) -> (note: String?, context: String?) {
        guard let note else { return (nil, nil) }
        let range: Range<String.Index>?
        if note.hasPrefix(notePrefix) { range = note.startIndex..<note.index(note.startIndex, offsetBy: notePrefix.count) }
        else { range = note.range(of: "\n\n" + notePrefix, options: .backwards) }
        guard let range else { return (note, nil) }
        let context = note[range.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
        let rest = note[..<range.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
        return (rest.isEmpty ? nil : rest, context.isEmpty ? nil : context)
    }

    /// A hunt's sheet as FindGood takes it from Good Junk: each beat's context out of its note (else
    /// worked out from the segment's `script`), and the topic when the sheet has none.
    public static func received(_ sheet: BeatSheet, script: String?, topic: String?) -> BeatSheet {
        var next = sheet
        var reading: Reading?
        for index in next.beats.indices {
            let (note, folded) = split(next.beats[index].note)
            next.beats[index].note = note
            if next.beats[index].context == nil { next.beats[index].context = folded }
            if next.beats[index].context == nil, let script, !script.isEmpty {
                if reading == nil { reading = Reading(script) }
                next.beats[index].context = context(for: next.beats[index].words, in: reading!)
            }
        }
        if (next.topic ?? "").isEmpty, let topic, !topic.isEmpty { next.topic = topic }
        return next
    }

    // MARK: Text

    /// Lowercase words, letters and digits only.
    public static func tokens(_ text: String) -> [String] {
        text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }

    /// A line's sentences: split after . ? or ! (and a closing quote or bracket) followed by a space.
    static func sentences(_ line: String) -> [String] {
        var out: [String] = [], current = ""
        let chars = Array(line)
        var i = 0
        while i < chars.count {
            current.append(chars[i])
            if ".?!".contains(chars[i]) {
                var j = i + 1
                while j < chars.count, "\"'”’)]".contains(chars[j]) { current.append(chars[j]); j += 1 }
                if j == chars.count || chars[j].isWhitespace {
                    let s = current.trimmingCharacters(in: .whitespaces)
                    if !s.isEmpty { out.append(s) }
                    current = ""
                }
                i = j
                continue
            }
            i += 1
        }
        let s = current.trimmingCharacters(in: .whitespaces)
        if !s.isEmpty { out.append(s) }
        return out
    }

    /// The beat's own sentences whole (cut at `limit` when they alone are longer), with as much of the
    /// sentence before (its end) and after (its start) as fits, about half the room each.
    static func joined(before: String?, own: String, after: String?, limit: Int) -> String {
        let own = own.trimmingCharacters(in: .whitespaces)
        guard own.count < limit else { return clipped(own, limit) }
        let before = (before ?? "").trimmingCharacters(in: .whitespaces), after = (after ?? "").trimmingCharacters(in: .whitespaces)
        var room = limit - own.count
        if !before.isEmpty { room -= 1 }
        if !after.isEmpty { room -= 1 }
        let half = room / 2
        let beforeRoom = after.isEmpty ? room : max(half, room - after.count)
        let b = before.isEmpty ? "" : clippedFromStart(before, beforeRoom)
        let afterRoom = room - b.count
        let a = after.isEmpty ? "" : clipped(after, afterRoom)
        return [b, own, a].filter { !$0.isEmpty }.joined(separator: " ")
    }

    /// At most `limit` characters, cut at a word and ended with "…".
    static func clipped(_ text: String, _ limit: Int) -> String {
        guard text.count > limit else { return text }
        guard limit > 1 else { return "" }
        var cut = String(text.prefix(limit - 1))
        if let space = cut.lastIndex(of: " "), cut.distance(from: cut.startIndex, to: space) > limit / 2 { cut = String(cut[..<space]) }
        return cut.trimmingCharacters(in: .whitespaces) + "…"
    }

    /// At most `limit` characters from the end, cut at a word and started with "…".
    static func clippedFromStart(_ text: String, _ limit: Int) -> String {
        guard text.count > limit else { return text }
        guard limit > 1 else { return "" }
        var cut = String(text.suffix(limit - 1))
        if let space = cut.firstIndex(of: " "), cut.distance(from: space, to: cut.endIndex) > limit / 2 { cut = String(cut[cut.index(after: space)...]) }
        return "…" + cut.trimmingCharacters(in: .whitespaces)
    }
}
