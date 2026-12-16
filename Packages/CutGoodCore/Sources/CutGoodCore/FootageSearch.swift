import Foundation

// Quick Find on the Overlay timeline (docs/OVERLAY_PIPELINE.md, step 5): Simon types "qantas plane" and the
// attached FindGood libraries answer as he types, from the sidecars only, with no server and no AI. Plain
// word matching misses half of what is there ("planes" against "plane", "plane" against an A380), so the
// words are folded to their stems and a small table of footage words stands in for each other. Each
// library's clips are indexed once (kept until its catalog changes, as its clips are, and saved between
// launches), so a keystroke is set lookups over the index, never a walk of the drive.

/// Footage words as Quick Find compares them: stems, and the words that stand in for each other.
public enum FootageWords {
    /// Words left as they are: their endings aren't plurals or tenses, or folding them would join them
    /// to another word.
    static let kept: Set<String> = ["news", "series", "species", "lens", "gas", "bus", "atlas", "canvas", "paris", "texas", "swiss", "tennis",
                                    "physics", "always", "perhaps", "boeing", "beijing", "wings", "ceiling", "evening", "morning", "during",
                                    "something", "nothing", "everything", "anything", "thing", "things", "this", "his", "has", "was", "yes",
                                    "chaos", "crisis", "basis", "analysis", "axis", "alps", "glass", "dress", "cross", "class"]
    /// Plurals that don't end in s.
    static let irregular: [String: String] = ["children": "child", "men": "man", "women": "woman", "people": "person", "feet": "foot",
                                              "teeth": "tooth", "mice": "mouse", "geese": "goose", "buses": "bus", "aircrafts": "aircraft",
                                              "wings": "wing", "evenings": "evening", "mornings": "morning", "things": "thing"]

    /// A word folded to its stem: lower case, a plural or a common ending taken off, so "planes",
    /// "plane", "landing" and "landed", "skies" and "sky" meet. Short words are left alone. Both what is
    /// searched for and what the sidecars say are folded the same way, so a stem need not be a word.
    public static func stem(_ word: String) -> String {
        var w = word.lowercased()
        if let plain = irregular[w] { w = plain }
        guard w.count > 3, !kept.contains(w), w.allSatisfy(\.isLetter) else { return w }
        if w.hasSuffix("ies"), w.count > 4 { w = String(w.dropLast(3)) + "y" }
        else if w.hasSuffix("sses") || w.hasSuffix("ches") || w.hasSuffix("shes") || w.hasSuffix("xes") || w.hasSuffix("zzes") { w = String(w.dropLast(2)) }
        else if w.hasSuffix("s"), !w.hasSuffix("ss"), !w.hasSuffix("us"), !w.hasSuffix("is") { w = String(w.dropLast()) }
        if w.hasSuffix("ing"), w.count >= 6 { w = String(w.dropLast(3)); w = undoubled(w) }
        else if w.hasSuffix("ied"), w.count >= 5 { w = String(w.dropLast(3)) + "y" }
        else if w.hasSuffix("ed"), !w.hasSuffix("eed"), w.count >= 5 { w = String(w.dropLast(2)); w = undoubled(w) }
        if w.hasSuffix("e"), w.count >= 4 { w = String(w.dropLast()) }
        return w
    }

    /// "runn" → "run", "stopp" → "stop": the doubled consonant a suffix brought.
    private static func undoubled(_ w: String) -> String {
        guard w.count >= 3, let last = w.last, w.dropLast().last == last, !"aeiouls".contains(last) else { return w }
        return String(w.dropLast())
    }

    /// Footage words that stand in for each other: a search for any finds the others.
    static let groups: [[String]] = [
        ["plane", "aircraft", "airplane", "aeroplane", "jet", "airliner", "jetliner"],
        ["airport", "airfield", "aerodrome"],
        ["runway", "tarmac", "airstrip", "apron"],
        ["takeoff", "liftoff", "departure", "depart"],
        ["landing", "touchdown", "arrival", "arrive"],
        ["cockpit", "flightdeck"],
        ["crew", "attendant", "steward", "stewardess"],
        ["passenger", "traveller", "traveler", "flyer"],
        ["luggage", "baggage", "suitcase"],
        ["helicopter", "chopper"],
        ["car", "vehicle", "automobile", "sedan"],
        ["truck", "lorry"],
        ["train", "railway", "locomotive"],
        ["boat", "ship", "ferry", "vessel"],
        ["city", "skyline", "cityscape", "downtown"],
        ["street", "road", "avenue"],
        ["sea", "ocean"],
        ["beach", "shore", "coast", "coastline"],
        ["mountain", "peak", "summit"],
        ["sunset", "dusk", "sundown"],
        ["sunrise", "dawn"],
        ["night", "nighttime"],
        ["crowd", "people", "person", "throng"],
        ["food", "meal", "dish", "cuisine"],
        ["hotel", "resort"],
        ["money", "cash", "currency", "banknote"],
        ["phone", "smartphone", "mobile", "iphone"],
        ["computer", "laptop"],
        ["queue", "lineup"],
        ["drone", "aerial"],
        ["rain", "rainy", "downpour"],
        ["snow", "snowy", "snowfall"],
        ["map", "atlas"],
        ["chart", "graph"],
        ["kid", "child"],
        ["seat", "seating"],
    ]

    /// Words that are kinds of something more general: a clip saying one is found by a search for the
    /// general word ("plane" finds an A380), but not by a search for another kind ("boeing" never finds
    /// an Airbus).
    static let kinds: [String: [String]] = [
        "plane": ["airbus", "boeing", "embraer", "bombardier", "cessna", "a220", "a320", "a321", "a330", "a340", "a350", "a380", "737", "747",
                  "757", "767", "777", "787", "superjumbo", "jumbo", "dreamliner", "widebody", "narrowbody", "concorde", "turboprop"],
        "airport": ["terminal", "gate", "concourse"],
        "car": ["taxi", "cab", "suv", "ute"],
        "boat": ["yacht", "cruise", "catamaran"],
        "city": ["tokyo", "sydney", "london", "paris", "singapore", "york", "melbourne", "dubai"],
    ]

    /// Each stem's stand-ins: the other stems of its group.
    static let near: [String: Set<String>] = {
        var near: [String: Set<String>] = [:]
        for group in groups {
            let stems = Set(group.map(stem))
            for s in stems { near[s, default: []].formUnion(stems.subtracting([s])) }
        }
        return near
    }()

    /// The general words each kind brings: "a380" → plane and its stand-ins.
    static let general: [String: Set<String>] = {
        var general: [String: Set<String>] = [:]
        for (word, members) in kinds {
            let s = stem(word)
            let all = (near[s] ?? []).union([s])
            for member in members { general[stem(member), default: []].formUnion(all) }
        }
        return general
    }()

    /// Every word of `text`, folded: letters and digits, a hyphenated word both as its parts and
    /// joined ("take-off" → take, off, takeoff).
    public static func stems(_ text: String) -> Set<String> {
        var out = Set<String>()
        for chunk in text.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber && $0 != "-" }) {
            let parts = chunk.split(separator: "-").map(String.init).filter { !$0.isEmpty }
            for part in parts { out.insert(stem(part)) }
            if parts.count > 1 { out.insert(stem(parts.joined())) }
        }
        return out
    }

    /// What `words` stand in for: their groups' other stems and the general words their kinds bring.
    static func standIns(_ words: Set<String>) -> Set<String> {
        var out = Set<String>()
        for word in words {
            if let others = near[word] { out.formUnion(others) }
            if let more = general[word] { out.formUnion(more) }
        }
        return out.subtracting(words)
    }
}

/// Quick Find's search over the libraries' clips.
public enum FootageSearch {
    /// How much a searched word counts where it is found: the word itself, a stand-in, or the start of a
    /// longer word while it is still being typed.
    static let exact = 4, standIn = 3, typing = 2

    /// The words of a search, folded, in the order typed, without the little words.
    public static func terms(_ text: String) -> [String] {
        var seen = Set<String>()
        return GapSearch.terms(text.replacingOccurrences(of: "-", with: " ")).map(FootageWords.stem).filter { seen.insert($0).inserted }
    }

    /// What one clip's sidecar says, folded once: its words, what they stand in for, and each shot's.
    struct Words: Sendable {
        var words: Set<String>
        var standIns: Set<String>
        init(_ text: String) {
            words = FootageWords.stems(text)
            standIns = FootageWords.standIns(words)
        }
        func score(_ term: String, partial: Bool) -> Int {
            if words.contains(term) { return exact }
            if standIns.contains(term) { return standIn }
            if partial, term.count >= 2, words.contains(where: { $0.hasPrefix(term) }) { return typing }
            return 0
        }
    }

    /// A library's clips, folded for searching. Rejected clips are left out.
    public struct Index: Sendable {
        struct Entry: Sendable {
            let clip: LibraryClip
            private let legacy: LegacyWords
            var words: Words { legacy.value().words }
            var shots: [(shot: LibraryClip.Shot, words: Words)] { legacy.value().shots }
            init(_ clip: LibraryClip) { self.clip = clip; legacy = LegacyWords(clip) }
        }
        /// Ranked Quick Find does not use the legacy matcher. Fold those words only if it is actually asked for.
        private final class LegacyWords: @unchecked Sendable {
            typealias Value = (words: Words, shots: [(shot: LibraryClip.Shot, words: Words)])
            let clip: LibraryClip
            let lock = NSLock()
            var kept: Value?
            init(_ clip: LibraryClip) { self.clip = clip }
            func value() -> Value {
                lock.lock(); defer { lock.unlock() }
                if let kept { return kept }
                let value = (Words(clip.text), clip.shots.map { ($0, Words($0.text)) })
                kept = value
                return value
            }
        }
        var entries: [Entry]
        let ranking: FootageRankingCache
        public var count: Int { entries.count }

        public init(_ clips: [LibraryClip], aliases: [ShotName] = []) {
            entries = clips.filter { $0.libraryKind != "music" && !$0.rejected }.map(Entry.init)
            ranking = FootageRankingCache(entries.map(\.clip), aliases: aliases)
        }
        /// Entries folded already, one per sidecar (`LibraryIndexes`).
        init(entries: [Entry], aliases: [ShotName] = []) {
            self.entries = entries
            ranking = FootageRankingCache(entries.map(\.clip), aliases: aliases)
        }
    }

    /// The clips that answer `text` best, best first, with the shot to start at: each searched word
    /// counts where the clip or its best shot says it (the word itself, a stand-in, or, for the word
    /// still being typed when `partial`, the start of one); a clip that has every word comes first, and
    /// a shot that says them adds to its clip. B-roll before Overlay at the same score. `partial`
    /// unset: the last word is still being typed unless the text ends in a space.
    public static func search(_ text: String, in indexes: [Index], limit: Int = 200, partial: Bool? = nil) -> [GapSearch.Hit] {
        let wanted = terms(text)
        guard !wanted.isEmpty, limit > 0 else { return [] }
        let typingLast = partial ?? (text.last.map { $0.isLetter || $0.isNumber } ?? false)
        func scored(_ words: Words) -> [Int] {
            wanted.enumerated().map { index, term in words.score(term, partial: typingLast && index == wanted.count - 1) }
        }
        var hits: [GapSearch.Hit] = []
        for index in indexes {
            for entry in index.entries {
                let inClip = scored(entry.words)
                var best: (shot: LibraryClip.Shot, scores: [Int], total: Int)?
                for (shot, words) in entry.shots {
                    let scores = scored(words), total = scores.reduce(0, +)
                    if total > 0, total > (best?.total ?? 0) { best = (shot, scores, total) }
                }
                let each = zip(inClip, best?.scores ?? inClip.map { _ in 0 }).map(max)
                let found = each.filter { $0 > 0 }.count
                guard found > 0 else { continue }
                let score = each.reduce(0, +) * 10 + (found == wanted.count ? 20 : 0) + (best?.total ?? 0) * 2
                hits.append(GapSearch.Hit(clip: entry.clip, shot: best?.shot, score: score))
            }
        }
        func kind(_ hit: GapSearch.Hit) -> Int { hit.clip.libraryKind == "broll" ? 0 : 1 }
        return Array(hits.sorted { (-$0.score, kind($0), $0.clip.isStill ? 1 : 0, $0.clip.title, $0.clip.id) < (-$1.score, kind($1), $1.clip.isStill ? 1 : 0, $1.clip.title, $1.clip.id) }
            .prefix(limit))
    }
}

extension FindGoodLibrary {
    /// The library's clips folded for Quick Find, kept until its catalog changes, as its clips are
    /// (`LibraryIndexes`). Blocks while the library is walked: call off the main actor.
    public func footageIndex() -> FootageSearch.Index { LibraryIndexes.shared.fresh(self).index }
}
