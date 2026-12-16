import Foundation

// The AI cut to a script, for any recording or run of recordings, able to run in the background:
// a voiceover segment's master (Phase 2) and camera takes read to a script (Phase 7). The take
// editor's AI sheet uses its wording (`instruction`) with its own single-take ask (`RunnerAIEdit`).
//
// The wording we add to the AI edit prompt lives here, in one place to read, test and tune:
// `instruction` (how closely to follow the script, and the editor's notes) and `partNote` (what a
// long transcript's part may cut). The prompt itself and its reply format are `AICutPrompt`
// (RunnerAIEdit.swift, kept identical in both CutGoodCore copies); this file does not change them.
// The rules' words (the script's three, the splices, the missed speech) are `PromptParts`
// (PromptParts+Voiceover.swift), changeable in Settings › AI.
//
// Long transcripts go in parts, so no one reply needs more cuts than the 200 a reply may hold.
// Each part is `Batching.coreWords` spoken words the AI may cut, shown between the words already
// kept from the part before and the first words of the next part. Parts run in order, so a line
// read twice across a part's edge is judged with both readings in view: the part before sees the
// second reading coming, and a cut that starts in its words may run on past its edge to finish
// the abandoned reading; the part after sees only what was kept, never words already removed.

public enum ScriptCut {
    /// One recording's words, in transcript order. `id` is the caller's name for the recording.
    public struct Source: Equatable, Sendable {
        public let id: String
        public let words: [TranscriptWord]
        public init(id: String, words: [TranscriptWord]) { self.id = id; self.words = words }
    }

    /// One cut: the timed words it removes from one source, and the AI's reason.
    public struct Cut: Equatable, Sendable {
        public let wordIDs: [String]
        public let reason: String
    }

    public struct SourceResult: Equatable, Sendable {
        public let id: String
        public let cuts: [Cut]
        /// Every word to remove, in order; what `EditDocument.removing(wordIDs:from:)` takes.
        public var wordIDs: [String] { cuts.flatMap(\.wordIDs) }
    }

    public struct Result: Equatable, Sendable {
        /// One per source, in the order given, including sources with nothing to cut.
        public let sources: [SourceResult]
        /// How many parts the transcript was sent in.
        public let parts: Int
        /// A line for the person: what was cut. The reply format carries no summary of its own.
        public let summary: String
    }

    /// Part sizes, counted in spoken words (ElevenLabs' spacing tokens are not counted).
    public struct Batching: Equatable, Sendable {
        /// Words the AI may cut in one part. 400 spoken words can hold at most 200 cuts that do not
        /// touch, so a sensible reply always fits the 200-cut limit. About three minutes of speech.
        public var coreWords: Int
        /// Words shown for context on each side of a part: about two script lines.
        public var contextWords: Int
        public init(coreWords: Int = 400, contextWords: Int = 60) { self.coreWords = coreWords; self.contextWords = contextWords }
        public static let standard = Batching()
    }

    // MARK: The wording

    /// The editorial notes sent with the cut (`cuttingNotes`). `adherence` is nil when there is no
    /// script. Tight pacing is done on the waveform after the cut (`AudioGapCleanup`), so today it
    /// adds nothing to the words; it is taken here so the wording can follow it in this one place.
    public static func instruction(adherence: ScriptAIAdherence?, notes: String, tightPacing: Bool = false) -> String {
        guard let adherence else { return notes }
        let rule: String
        switch adherence {
        case .strict: rule = PromptBook.text(PromptParts.voiceoverScriptStrict)
        case .balanced: rule = PromptBook.text(PromptParts.voiceoverScriptBalanced)
        case .loose: rule = PromptBook.text(PromptParts.voiceoverScriptLoose)
        }
        return rule + " " + splices + (notes.isEmpty ? "" : "\n\nAdditional cutting notes: " + notes)
    }

    /// Every cut is a join in the audio. Measured on a real read (2026-09-30): matching the script's
    /// wording, the AI carved single words out of fluent sentences ("But then there's [the]
    /// leadership [side of things]"), and those joins landed in running speech, where they are heard.
    static var splices: String { PromptBook.text(PromptParts.voiceoverSplices) }

    /// Added when the words hold speech the first transcript missed (`MissedSpeech`). The cloud
    /// transcription tidies a fluffed attempt away, so the AI saw a clean line and left the fluff in.
    static var missedSpeech: String {
        PromptBook.text(PromptParts.voiceoverMissedSpeech, ["flags": MissedSpeech.flags.sorted().joined(separator: ", ")])
    }

    /// What one part of a long transcript may cut. Added to the notes only when there are parts.
    public static func partNote(part: Int, of parts: Int, firstID: String, lastID: String, hasBefore: Bool, hasAfter: Bool) -> String {
        var text = "This transcript is long, so it is sent in parts. This is part \(part) of \(parts). Cut words from id \(firstID) through id \(lastID)."
        if hasBefore { text += " The words before \(firstID) are already kept from the part before: never cut them, but use them to judge repeats of what they say." }
        if hasAfter { text += " The words after \(lastID) begin the next part, which judges them: a cut may run on into them only to finish a cut that starts by \(lastID)." }
        return text
    }

    /// What the AI is asked again with when a reply can't be used.
    static func retryPrompt(_ prompt: String, problem: String) -> String {
        prompt + "\n\nYour previous reply could not be used (\(problem)). Reply with the JSON object only."
    }

    // MARK: The cut

    /// Asks for the cut of `sources`, read in order as one recording, to `script`. `ask` sends one
    /// prompt and returns the reply's text (the Mac passes the runner). A reply that can't be used
    /// is asked for once more with the problem stated; a second bad reply fails in plain words.
    /// Errors thrown by `ask` itself (no runner, cancelled) are passed on unchanged.
    public static func run(sources: [Source], script: String?, adherence: ScriptAIAdherence = .balanced, notes: String = "",
                           style: ScriptAIEditStyle = .cleanNatural, tightPacing: Bool = false, takeNotes: String? = nil,
                           batching: Batching = .standard, onPart: (Int, Int) -> Void = { _, _ in },
                           ask: (String) async throws -> String) async throws -> Result {
        try Contract.require(batching.coreWords > 0 && (0...batching.coreWords).contains(batching.contextWords), "Invalid script cut part sizes.")
        try Contract.require(Set(sources.map(\.id)).count == sources.count, "Each recording can be cut only once.")
        let words = try flatten(sources)
        try Contract.require(!words.isEmpty, "There are no words to cut.")
        let hasScript = !(script ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        var editorial = instruction(adherence: hasScript ? adherence : nil, notes: notes, tightPacing: tightPacing)
        if words.contains(where: { MissedSpeech.isMark($0.word) }) { editorial = editorial.isEmpty ? missedSpeech : editorial + "\n\n" + missedSpeech }
        let cores = parts(of: words, coreWords: batching.coreWords)

        var removed = Set<Int>()
        var cuts: [(positions: [Int], reason: String)] = []
        for (index, core) in cores.enumerated() {
            try Task.checkCancellation()
            onPart(index + 1, cores.count)
            // Words the part before ran on into are already decided.
            let editable = core.filter { !removed.contains($0) }
            guard let first = editable.first, let last = editable.last else { continue }
            let before = keptBefore(core.lowerBound, in: words, removed: removed, count: cores.count > 1 ? batching.contextWords : 0)
            let after = cores.count > 1 ? wordsAfter(core.upperBound, in: words, count: batching.contextWords) : []
            let shown = before + editable + after
            var cuttingNotes = editorial
            if cores.count > 1 {
                let note = partNote(part: index + 1, of: cores.count, firstID: words[first].promptID, lastID: words[last].promptID,
                                    hasBefore: !before.isEmpty, hasAfter: !after.isEmpty)
                cuttingNotes = cuttingNotes.isEmpty ? note : cuttingNotes + "\n\n" + note
            }
            let prompt = AICutPrompt.build(words: shown.map { words[$0].promptWord }, style: style, script: script,
                                           cuttingNotes: cuttingNotes, takeNotes: takeNotes)
            let partCuts = try await askForPart(prompt: prompt, shown: shown, core: core, words: words,
                                                label: cores.count > 1 ? "part \(index + 1) of \(cores.count)" : nil, ask: ask)
            for cut in partCuts { removed.formUnion(cut.positions); cuts.append(cut) }
        }
        return result(sources: sources, words: words, cuts: cuts, parts: cores.count)
    }

    // MARK: Inside

    /// A word as the AI sees it: its prompt id is unique across all sources.
    struct Word {
        let source: Int
        let word: TranscriptWord
        let promptID: String
        var promptWord: TranscriptWord { var copy = word; copy.id = promptID; return copy }
        var timed: Bool { word.startUs != nil && word.endUs != nil }
    }

    /// One source keeps its own ids, so the take editor's prompt is unchanged. Several sources get
    /// `r<n>-` before each id (r1-, r2-, …) so a word id used in two recordings stays two words.
    static func flatten(_ sources: [Source]) throws -> [Word] {
        var words: [Word] = []
        for (index, source) in sources.enumerated() {
            try Contract.require(Set(source.words.map(\.id)).count == source.words.count, "AI cuts require uniquely identified transcript words.")
            for word in source.words {
                words.append(Word(source: index, word: word, promptID: sources.count == 1 ? word.id : "r\(index + 1)-\(word.id)"))
            }
        }
        return words
    }

    /// The parts the AI may cut: runs of `coreWords` spoken words, with spacing tokens riding along.
    static func parts(of words: [Word], coreWords: Int) -> [Range<Int>] {
        var parts: [Range<Int>] = []
        var start = 0, spoken = 0
        for (index, word) in words.enumerated() where !word.word.isSpacing {
            if spoken == coreWords { parts.append(start..<index); start = index; spoken = 0 }
            spoken += 1
        }
        parts.append(start..<words.count)
        return parts
    }

    /// Up to `count` spoken words before `start` that earlier parts kept, with their spacing.
    static func keptBefore(_ start: Int, in words: [Word], removed: Set<Int>, count: Int) -> [Int] {
        var shown: [Int] = [], spoken = 0, index = start - 1
        while index >= 0 && spoken < count {
            if !removed.contains(index) {
                shown.append(index)
                if !words[index].word.isSpacing { spoken += 1 }
            }
            index -= 1
        }
        return shown.reversed()
    }

    /// Up to `count` spoken words from `end` on, for context.
    static func wordsAfter(_ end: Int, in words: [Word], count: Int) -> [Int] {
        var shown: [Int] = [], spoken = 0, index = end
        while index < words.count && spoken < count {
            shown.append(index)
            if !words[index].word.isSpacing { spoken += 1 }
            index += 1
        }
        // Spacing after the last context word says nothing.
        while let last = shown.last, words[last].word.isSpacing { shown.removeLast() }
        return shown
    }

    /// Asks for one part, checks the reply, and asks once more if it can't be used.
    static func askForPart(prompt: String, shown: [Int], core: Range<Int>, words: [Word], label: String?,
                           ask: (String) async throws -> String) async throws -> [(positions: [Int], reason: String)] {
        var problem = "no reply"
        for attempt in 0..<2 {
            try Task.checkCancellation()
            let reply = try await ask(attempt == 0 ? prompt : retryPrompt(prompt, problem: problem))
            do {
                return try cuts(in: reply, shown: shown, core: core, words: words)
            } catch RunnerFailure.invalidReply(let reason) {
                problem = reason
            } catch is DecodingError {
                problem = "its cuts couldn't be read"
            }
        }
        throw RunnerFailure.invalidReply(label.map { "\(problem) (\($0))" } ?? problem)
    }

    /// The reply's cuts as positions in `words`, checked the way the take editor's AI edit checks
    /// them (`AICutPrompt.suggestions`), plus: no cut may remove words an earlier part kept. A cut
    /// that starts in this part may run on into the next; one that starts there is left for the
    /// next part to judge. Untimed tokens can't be removed and are left out, as `resolve` does.
    static func cuts(in reply: String, shown: [Int], core: Range<Int>, words: [Word]) throws -> [(positions: [Int], reason: String)] {
        let suggestions = try AICutPrompt.suggestions(from: reply, words: shown.map { words[$0].promptWord })
        let place = Dictionary(uniqueKeysWithValues: shown.enumerated().map { (words[$0.element].promptID, $0.offset) })
        var cuts: [(positions: [Int], reason: String)] = []
        for cut in suggestions.cuts {
            guard let start = place[cut.startWordId], let end = place[cut.endWordId] else {
                throw RunnerFailure.invalidReply("a cut names unknown, reversed or overlapping words")
            }
            let span = shown[start...end]
            if span.contains(where: { $0 < core.lowerBound }) {
                throw RunnerFailure.invalidReply("a cut removes words already kept from the part before")
            }
            guard core.contains(span.first!) else { continue }
            let positions = span.filter { words[$0].timed }
            if !positions.isEmpty { cuts.append((positions, cut.reason)) }
        }
        return cuts
    }

    static func result(sources: [Source], words: [Word], cuts: [(positions: [Int], reason: String)], parts: Int) -> Result {
        var perSource = Array(repeating: [Cut](), count: sources.count)
        for cut in cuts {
            // A cut across two recordings is one cut in each.
            var start = 0
            while start < cut.positions.count {
                let source = words[cut.positions[start]].source
                var end = start
                while end < cut.positions.count && words[cut.positions[end]].source == source { end += 1 }
                perSource[source].append(Cut(wordIDs: cut.positions[start..<end].map { words[$0].word.id }, reason: cut.reason))
                start = end
            }
        }
        let results = sources.enumerated().map { SourceResult(id: $0.element.id, cuts: perSource[$0.offset]) }
        let cutCount = results.reduce(0) { $0 + $1.cuts.count }
        let wordCount = cuts.reduce(0) { total, cut in total + cut.positions.filter { !words[$0].word.isSpacing }.count }
        let summary = cutCount == 0 ? "Nothing to cut."
            : "\(cutCount) \(cutCount == 1 ? "cut" : "cuts") removing \(wordCount) \(wordCount == 1 ? "word" : "words")."
        return Result(sources: results, parts: parts, summary: summary)
    }
}

// MARK: - Sponsor reads

// A sponsor read's takes are camera clips (docs/VIDEO_PROJECT_PHASE5_7.md). The cut runs across
// them as one recording, each take a source whose `id` is its clip id; what it keeps becomes the
// section's one scene, and the Cutting Room plays, cleans and exports that scene as it does any
// talking section's.

// MARK: - The check against the script

/// What a cut says wrong or leaves out, found without AI, for the person to record again: the kept
/// words are lined up with the script word by word, and only facts are judged. A figure, date or
/// name said differently is a wrong fact ("four point two billion" for "two point four billion"),
/// and so is a meaning turned round: a "not" lost or added, or a word swapped for its opposite
/// (increase for decrease, before for after, domestic for international). A line, or five words
/// running, with no kept reading is missing. A fluent rewording that keeps the facts is his
/// change, and is not flagged; other changes of meaning need a reader (an AI check). Numbers are
/// compared by value, in digits or words ("twenty twenty-one" is 2021, "eighth" is 8,
/// "twenty-five point one" is 25.1); a name spelled a little differently by the transcription
/// counts as the same name.
///
/// It reads only words: a name mispronounced but transcribed right, or a slip the transcription
/// tidied, can't be seen here.
public enum ScriptCheck {
    /// Saved with a sponsor read (`EditorAgent.ScriptedCut.flags`).
    public struct Flag: Codable, Equatable, Sendable {
        public enum Kind: String, Codable, Equatable, Sendable {
            /// A figure, date or name said differently from the script.
            case wrongFact
            /// A line, or part of one, with no kept reading: record it.
            case missing
            /// A figure or name the script has and the cut doesn't say there, or one it adds: listen.
            case unclear
            /// A kind a newer CutGood added reads as `unclear`: listen.
            public init(from decoder: Decoder) throws {
                self = Kind(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .unclear
            }
        }
        public var kind: Kind
        /// The script sentence.
        public var line: String
        /// The kept words at that place; empty when nothing there was kept.
        public var said: String
        /// For a fact, the script's and what was said; for a missing part, its words.
        public var detail: String
        /// The first kept word there, else the kept word before it; nil at the very start.
        public var wordID: String?
        public var atUs: Int64?
        /// The kept words said in its place, in order (what a pickup of just these words
        /// replaces); empty when nothing there was kept. Nil in flags saved before pickups.
        public var wordIDs: [String]?
        /// The script's words it is about, as the script has them ("two point four"); the whole
        /// line for a line with no kept reading. Nil in flags saved before pickups.
        public var words: String?
    }

    /// One script sentence and the kept words that line up with it: what an AI check reads.
    public struct Line: Equatable, Sendable {
        public var line: String
        public var said: String
        public var wordID: String?
        public var atUs: Int64?
        /// The kept words in its place, in order: what a pickup of the whole sentence replaces.
        public var wordIDs: [String] = []
        /// The kept words either side of that place, lined up with the script's words either side.
        public var previousWordID: String?
        public var nextWordID: String?
    }

    /// Each script sentence with what the cut keeps in its place, in script order.
    public static func lines(script: String, kept: [TranscriptWord]) -> [Line] {
        let (sentences, s, k, match) = lineUp(script: script, kept: kept)
        return sentences.indices.map { sentence in
            let own = s.indices.filter { s[$0].owner == sentence }
            guard let first = own.first, let last = own.last else { return Line(line: sentences[sentence], said: "", wordID: nil, atUs: nil) }
            let before = stride(from: first - 1, through: 0, by: -1).lazy.compactMap { match[$0] }.first
            let after = (last + 1..<s.count).lazy.compactMap { match[$0] }.first
            let lo = before.map { $0 + 1 } ?? 0, hi = after ?? k.count
            let said = lo < hi ? k[lo..<hi] : []
            let at = said.first.map { kept[$0.owner] }
            return Line(line: sentences[sentence], said: said.map(\.text).joined(separator: " "), wordID: at?.id, atUs: at?.startUs,
                        wordIDs: wordIDs(said, kept), previousWordID: before.map { kept[k[$0].last].id }, nextWordID: after.map { kept[k[$0].owner].id })
        }
    }

    /// The script's sentences and tokens, the kept tokens, and the kept token each script token lines up with.
    static func lineUp(script: String, kept: [TranscriptWord]) -> ([String], [Token], [Token], [Int?]) {
        let sentences = Self.sentences(script)
        var scriptPieces: [Piece] = []
        for (index, sentence) in sentences.enumerated() {
            var initial = true
            for piece in sentence.split(whereSeparator: \.isWhitespace) {
                scriptPieces.append(Piece(text: String(piece), owner: index, initial: initial))
                initial = piece.last == ":"
            }
        }
        let names = nameKeys(scriptPieces)
        var keptPieces: [Piece] = [], initial = true
        for (index, word) in kept.enumerated() where !word.isSpacing && word.type != "audio_event" {
            // Some transcriptions split a decimal into two words ("4", ".2").
            if word.text.first == ".", word.text.dropFirst().first?.isNumber == true, let last = keptPieces.last, last.text.last?.isNumber == true {
                keptPieces[keptPieces.count - 1] = Piece(text: last.text + word.text, owner: last.owner, initial: last.initial)
                continue
            }
            keptPieces.append(Piece(text: word.text, owner: index, initial: initial))
            initial = word.text.last.map { ".?!:".contains($0) } ?? false
        }
        let s = tokens(scriptPieces, names: names), k = tokens(keptPieces, names: names)
        return (sentences, s, k, align(s.map(\.key), k.map(\.key)))
    }

    /// `script` is the text read (`ScriptReading.spoken`); `kept` the words the cut keeps, in order.
    public static func flags(script: String, kept: [TranscriptWord]) -> [Flag] {
        let (sentences, s, k, match) = lineUp(script: script, kept: kept)

        /// The kept token matched at or before script token `index`, and the first one after.
        func matched(atOrBefore index: Int) -> Int? { stride(from: index, through: 0, by: -1).lazy.compactMap { match[$0] }.first }
        func matched(after index: Int) -> Int? { (index + 1..<s.count).lazy.compactMap { match[$0] }.first }
        func flag(_ kind: Flag.Kind, _ sentence: Int, said: ArraySlice<Token>, _ detail: String, before: Int?, words: String) -> Flag {
            let first = said.first.map { kept[$0.owner] }
            let previous = before.map { kept[k[$0].owner] }
            return Flag(kind: kind, line: sentences[sentence], said: said.map(\.text).joined(separator: " "), detail: detail,
                        wordID: (first ?? previous)?.id, atUs: first?.startUs ?? previous?.endUs, wordIDs: wordIDs(said, kept), words: words)
        }
        func between(_ before: Int?, _ after: Int?) -> ArraySlice<Token> {
            let lo = before.map { $0 + 1 } ?? 0, hi = after ?? k.count
            return lo < hi ? k[lo..<hi] : []
        }

        var flags: [Flag] = []
        var missing = Set<Int>()
        for sentence in sentences.indices {
            let own = s.indices.filter { s[$0].owner == sentence }
            guard let firstToken = own.first, let lastToken = own.last, own.count >= 3,
                  own.filter({ match[$0] != nil }).count * 2 < own.count else { continue }
            missing.insert(sentence)
            let before = firstToken > 0 ? matched(atOrBefore: firstToken - 1) : nil
            flags.append(flag(.missing, sentence, said: between(before, matched(after: lastToken)), "No kept reading of this line", before: before,
                              words: sentences[sentence]))
        }
        // Each run of script tokens with no kept match, and the kept tokens in its place.
        var i = 0
        while i < s.count {
            guard match[i] == nil else { i += 1; continue }
            var j = i
            while j < s.count && match[j] == nil { j += 1 }
            let before = i > 0 ? match[i - 1] : nil
            let said = between(before, j < s.count ? match[j] : nil)
            for sentence in Set(s[i..<j].map(\.owner)).sorted() where !missing.contains(sentence) {
                let run = s[i..<j].filter { $0.owner == sentence }
                let runWords = run.map(\.text).joined(separator: " ")
                var saidFacts = said.filter(\.isFact), saidWords = Array(said)
                for fact in run where fact.isFact {
                    // The same name, perhaps spelled differently, capitalised or not.
                    if let same = saidWords.firstIndex(where: { similar($0.key, fact.key) }) {
                        saidFacts.removeAll { $0 == saidWords[same] }
                        saidWords.remove(at: same)
                        continue
                    }
                    if let other = saidFacts.firstIndex(where: { $0.isNumber == fact.isNumber }) {
                        flags.append(flag(.wrongFact, sentence, said: said, "“\(saidFacts[other].text)” where the script says “\(fact.text)”", before: before,
                                          words: runWords))
                        saidFacts.remove(at: other)
                    } else {
                        flags.append(flag(.unclear, sentence, said: said, "The script’s “\(fact.text)” is not said here", before: before, words: runWords))
                    }
                }
                for word in run {
                    if let opposite = opposites[word.key], let other = said.first(where: { $0.key == opposite }) {
                        flags.append(flag(.wrongFact, sentence, said: said, "“\(other.text)” where the script says “\(word.text)”", before: before,
                                          words: runWords))
                    }
                }
                let lost = run.filter { negations.contains($0.key) }.count, added = said.filter { negations.contains($0.key) }.count
                if lost != added {
                    flags.append(flag(.wrongFact, sentence, said: said, lost > added ? "The script’s “not” is not said" : "“not” is said where the script has none",
                                      before: before, words: runWords))
                }
                if run.count >= 5 && said.count * 2 < run.count {
                    flags.append(flag(.missing, sentence, said: said, "Not said: " + runWords, before: before, words: runWords))
                }
            }
            i = j
        }
        // Figures, and a "not", said where the script has nothing to line them up with.
        let lined = Set(match.compactMap { $0 })
        for (index, token) in k.enumerated() where (token.isNumber || negations.contains(token.key)) && !lined.contains(index) {
            guard let sIndex = s.indices.last(where: { match[$0].map { $0 < index } ?? false }) ?? s.indices.first else { continue }
            let sentence = s[sIndex].owner
            let noted = flags.contains { $0.line == sentences[sentence] && $0.said.contains(token.text) }
            if !noted && !missing.contains(sentence) {
                flags.append(token.isNumber ? flag(.unclear, sentence, said: k[index...index], "“\(token.text)” is not in the script", before: nil,
                                                   words: sentences[sentence])
                                            : flag(.wrongFact, sentence, said: k[index...index], "“not” is said where the script has none", before: nil,
                                                   words: sentences[sentence]))
            }
        }
        return flags.sorted { ($0.atUs ?? -1) < ($1.atUs ?? -1) }
    }

    // MARK: Inside

    struct Piece { let text: String; let owner: Int; let initial: Bool }

    struct Token: Equatable {
        /// What is compared: the word lowercased, or `#` and the value for a number.
        var key: String
        var text: String
        /// The script sentence, or the kept word, it came from.
        var owner: Int
        /// The last kept word it came from: a number said in several words ends there.
        var last: Int
        /// A number or a name.
        var isFact: Bool
        var isNumber: Bool { key.hasPrefix("#") }
    }

    /// The kept words `tokens` came from, in order, spacing left out.
    static func wordIDs(_ tokens: ArraySlice<Token>, _ kept: [TranscriptWord]) -> [String] {
        guard let first = tokens.first?.owner, let last = tokens.map(\.last).max(), first <= last else { return [] }
        return kept[first...last].filter { !$0.isSpacing }.map(\.id)
    }

    static func sentences(_ script: String) -> [String] {
        script.components(separatedBy: "\n").flatMap { paragraph in
            paragraph.replacingOccurrences(of: #"([.?!])\s+(?=[A-Z0-9"“'‘])"#, with: "$1\n", options: .regularExpression)
                .components(separatedBy: "\n")
        }
        .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    static func capitalised(_ text: String) -> Bool { text.first(where: \.isLetter)?.isUppercase ?? false }

    /// Words the script capitalises where no sentence starts, and a capitalised word just before
    /// one (so "Campbell Wilson" at the start of a sentence is a name too, but not "Now, Ratan"
    /// or "And Air India").
    static func nameKeys(_ pieces: [Piece]) -> Set<String> {
        var names = Set<String>()
        for (index, piece) in pieces.enumerated() where capitalised(piece.text) && !piece.initial {
            names.formUnion(keys(piece.text))
            guard index > 0 else { continue }
            let previous = pieces[index - 1]
            if capitalised(previous.text), previous.owner == piece.owner, previous.text.last?.isLetter == true,
               !keys(previous.text).contains(where: starters.contains) {
                names.formUnion(keys(previous.text))
            }
        }
        return names.filter { !isPronoun($0) }
    }

    /// Words that start sentences, capitalised for that alone.
    static let starters: Set<String> = ["and", "but", "so", "now", "well", "then", "in", "on", "at", "for", "from", "with", "after",
                                        "before", "when", "while", "if", "because", "the", "a", "an", "this", "that", "these",
                                        "it", "we", "they", "he", "she", "you", "there", "what", "how", "why", "who", "where",
                                        "yes", "no", "just", "even", "still", "all", "can", "will", "let's", "anyway", "funny", "fun"]
    /// "I", "I'd", "I'm": capitalised, never a name.
    static func isPronoun(_ key: String) -> Bool { key == "i" || key.hasPrefix("i'") }

    /// Text as compared: lowercased, punctuation and "'s" off, hyphens and slashes split, "%" as
    /// "percent", "n't" as "not", thousands commas and ordinal endings off digits.
    static func keys(_ text: String) -> [String] {
        var t = text.lowercased().replacingOccurrences(of: "’", with: "'").replacingOccurrences(of: "%", with: " percent")
        t = t.replacingOccurrences(of: #"(\d),(\d{3})"#, with: "$1$2", options: .regularExpression)
        t = t.replacingOccurrences(of: #"(\d)(st|nd|rd|th)\b"#, with: "$1", options: .regularExpression)
        t = t.replacingOccurrences(of: #"\b(can|won)'t\b"#, with: "$1 not", options: .regularExpression).replacingOccurrences(of: "won not", with: "will not")
        t = t.replacingOccurrences(of: #"n't\b"#, with: " not", options: .regularExpression).replacingOccurrences(of: #"\bcannot\b"#, with: "can not", options: .regularExpression)
        return t.components(separatedBy: CharacterSet(charactersIn: "-–—/ ")).compactMap { part in
            var p = part.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
            if p.hasSuffix("'s") { p.removeLast(2) }
            p = String(p.filter { $0.isLetter || $0.isNumber || $0 == "." || $0 == "'" })
            return p.isEmpty ? nil : p
        }
    }

    /// Words that turn a meaning round. "n't" is read as "not" (`keys`).
    static let negations: Set<String> = ["not", "never", "no"]
    static let opposites: [String: String] = {
        let pairs = [("increase", "decrease"), ("increased", "decreased"), ("rise", "fall"), ("rose", "fell"), ("first", "last"),
                     ("before", "after"), ("earlier", "later"), ("north", "south"), ("east", "west"), ("more", "less"),
                     ("most", "least"), ("higher", "lower"), ("bigger", "smaller"), ("biggest", "smallest"), ("larger", "smaller"),
                     ("domestic", "international"), ("profit", "loss"), ("profits", "losses"), ("won", "lost"), ("best", "worst"),
                     ("better", "worse"), ("always", "never"), ("cheap", "expensive"), ("older", "newer"), ("oldest", "newest")]
        var map: [String: String] = [:]
        for (a, b) in pairs { map[a] = b; map[b] = a }
        return map
    }()

    static let units = ["zero": 0, "one": 1, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6, "seven": 7, "eight": 8, "nine": 9,
                        "ten": 10, "eleven": 11, "twelve": 12, "thirteen": 13, "fourteen": 14, "fifteen": 15, "sixteen": 16,
                        "seventeen": 17, "eighteen": 18, "nineteen": 19]
    /// "first" and "second" are left words: "first flight", "a second go" (and first/last are opposites).
    static let ordinals = ["third": 3, "fourth": 4, "fifth": 5, "sixth": 6, "seventh": 7, "eighth": 8,
                           "ninth": 9, "tenth": 10, "eleventh": 11, "twelfth": 12, "thirteenth": 13, "fourteenth": 14,
                           "fifteenth": 15, "sixteenth": 16, "seventeenth": 17, "eighteenth": 18, "nineteenth": 19,
                           "twentieth": 20, "thirtieth": 30]
    static let tens = ["twenty": 20, "thirty": 30, "forty": 40, "fifty": 50, "sixty": 60, "seventy": 70, "eighty": 80, "ninety": 90]

    /// Pieces as tokens, with the words of a number joined into one token.
    static func tokens(_ pieces: [Piece], names: Set<String>) -> [Token] {
        var flat: [(key: String, piece: Piece)] = []
        for piece in pieces { for key in keys(piece.text) { flat.append((key, piece)) } }
        // The keys once, not once a token: that made a long script's check quadratic.
        let flatKeys = flat.map(\.key)
        var out: [Token] = []
        var i = 0
        while i < flat.count {
            if let (value, end) = number(flatKeys, at: i) {
                var texts: [String] = []
                for item in flat[i..<end] where texts.last != item.piece.text { texts.append(item.piece.text) }
                out.append(Token(key: "#" + value, text: texts.joined(separator: " ").trimmingCharacters(in: .punctuationCharacters),
                                 owner: flat[i].piece.owner, last: flat[end - 1].piece.owner, isFact: true))
                i = end
            } else {
                let (key, piece) = flat[i]
                let name = names.contains(key) || (capitalised(piece.text) && !piece.initial && !isPronoun(key))
                out.append(Token(key: key, text: piece.text.trimmingCharacters(in: .punctuationCharacters), owner: piece.owner, last: piece.owner, isFact: name))
                i += 1
            }
        }
        return out
    }

    /// The number starting at `start`, as its value in digits, and where it ends. Spoken years
    /// join their halves ("twenty twenty-one" is 2021). A lone "one" stays a word: "this one",
    /// "day one" and "one of" read the same in either spelling.
    static func number(_ keys: [String], at start: Int) -> (String, Int)? {
        let first = keys[start]
        if first.first?.isNumber == true, Double(first) != nil { return (first, start + 1) }
        var groups: [Int] = [], current: Int?, decimals = "", i = start
        func push() { if let c = current { groups.append(c) }; current = nil }
        scan: while i < keys.count {
            let key = keys[i]
            if let v = units[key] {
                if let c = current, (c >= 100 && c % 100 == 0) || (c >= 20 && c < 100 && c % 10 == 0 && v < 10) { current = c + v }
                else { push(); current = v }
            } else if let v = ordinals[key] {
                if let c = current, c >= 20 && c < 100 && c % 10 == 0 && v < 10 { current = c + v } else { push(); current = v }
                i += 1; break scan
            } else if let v = tens[key] {
                if let c = current, c >= 100 && c % 100 == 0 { current = c + v } else { push(); current = v }
            } else if key == "hundred" || key == "thousand", let c = current {
                current = c * (key == "hundred" ? 100 : 1000)
            } else if key == "point", current != nil, i + 1 < keys.count, let d = units[keys[i + 1]], d < 10 {
                var j = i + 1
                while j < keys.count, let d = units[keys[j]], d < 10 { decimals += String(d); j += 1 }
                i = j; break scan
            } else if key == "and", current != nil, i + 2 < keys.count, keys[i + 1] == "a", keys[i + 2] == "half" {
                decimals = "5"; i += 3; break scan
            } else if key == "and", let c = current, c >= 100, i + 1 < keys.count, units[keys[i + 1]] != nil || tens[keys[i + 1]] != nil {
                // "two thousand and twenty-one": the next word adds on.
            } else {
                break scan
            }
            i += 1
        }
        push()
        guard !groups.isEmpty, !(first == "one" && i == start + 1) else { return nil }
        return (groups.map(String.init).joined() + (decimals.isEmpty ? "" : "." + decimals), i)
    }

    /// Script token → the kept token it lines up with, by the shortest edit between the two.
    static func align(_ script: [String], _ kept: [String]) -> [Int?] {
        var removed = Set<Int>(), inserted = Set<Int>()
        for change in kept.difference(from: script) {
            switch change {
            case .remove(let offset, _, _): removed.insert(offset)
            case .insert(let offset, _, _): inserted.insert(offset)
            }
        }
        var match = [Int?](repeating: nil, count: script.count)
        var j = 0
        for i in script.indices where !removed.contains(i) {
            while inserted.contains(j) { j += 1 }
            match[i] = j
            j += 1
        }
        return match
    }

    /// The same word, or a name spelled a little differently ("Tatar" for "Tata"): at most three
    /// edits in ten. Numbers must be equal.
    static func similar(_ a: String, _ b: String) -> Bool {
        if a == b { return true }
        guard !a.hasPrefix("#"), !b.hasPrefix("#"), min(a.count, b.count) >= 4 else { return false }
        let x = Array(a), y = Array(b)
        var row = Array(0...y.count)
        for i in 1...x.count {
            var diagonal = row[0]; row[0] = i
            for j in 1...y.count {
                let above = row[j]
                row[j] = min(row[j] + 1, row[j - 1] + 1, diagonal + (x[i - 1] == y[j - 1] ? 0 : 1))
                diagonal = above
            }
        }
        return Double(row[y.count]) <= Double(max(x.count, y.count)) * 0.3
    }
}
