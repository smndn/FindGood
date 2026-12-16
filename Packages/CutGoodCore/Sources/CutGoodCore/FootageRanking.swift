import Foundation
import os

extension FootageSearch {
    /// Each required part must match. Uncommitted text orders those matches; quoted text is always required.
    public struct Request: Sendable, Equatable {
        public var query: String
        public var must: [String]
        public var partial: Bool
        public init(query: String = "", must: [String] = [], partial: Bool = false) {
            self.query = query; self.must = must; self.partial = partial
        }
    }

    /// The actual field that answered a part, for the result's highlighted explanation.
    public struct Match: Sendable, Equatable {
        public var part: String
        public var field: String
        public var excerpt: String
        public var matchedText: String
    }

    public struct RankedHit: Sendable {
        public var hit: GapSearch.Hit
        public var matches: [Match]
        public var clip: LibraryClip { hit.clip }
        public var shot: LibraryClip.Shot? { hit.shot }
    }

    /// IDF is measured across all the supplied libraries. Scope filtering happens before the result limit.
    /// Index preparation and searching belong off the main thread. No files are read here.
    public static func ranked(_ request: Request, in indexes: [Index], limit: Int = 200,
                              including: (LibraryClip) -> Bool = { _ in true }) -> [RankedHit] {
        guard limit > 0 else { return [] }
        let prepared = indexes.map { $0.ranking.value() }
        let aliases = prepared.map(\.queryAliases)
        let isName: ([String]) -> Bool = { words in
            let phrase = words.joined(separator: " ")
            return prepared.contains { $0.names.contains(phrase) }
        }
        let required = request.must.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .map { SearchPart($0, aliases: aliases, isName: isName) }
        let typed = SearchPart(request.query, aliases: aliases, partial: request.partial, isName: isName)
        let units = Array(Set(required.flatMap(\.units) + typed.units))
        guard !units.isEmpty, !required.contains(where: { $0.units.isEmpty }) else { return [] }
        let total = prepared.reduce(0) { $0 + $1.documents.count }
        // A posting is computed once per distinct unit, even when the same word is in multiple chips.
        var postings: [[SearchUnit: [Int: SearchEvidence]]] = []
        var frequencies: [SearchUnit: Int] = [:]
        for index in prepared {
            var found: [SearchUnit: [Int: SearchEvidence]] = [:]
            for unit in units {
                let matches = index.find(unit)
                found[unit] = matches
                frequencies[unit, default: 0] += matches.count
            }
            postings.append(found)
        }
        let weights = Dictionary(uniqueKeysWithValues: units.map { unit in
            let idf = 1 + log(Double(total + 1) / Double((frequencies[unit] ?? 0) + 1))
            return (unit, idf * idf * (unit.name ? 5 : 1))
        })
        var results: [(score: Int, kind: Int, index: Int, document: Int)] = []
        for (number, index) in prepared.enumerated() {
            let found = postings[number]
            var candidates: Set<Int>?
            // AND across every unit within each chip and every chip. Quotes in the typed query also filter.
            let gates = required.flatMap(\.units).filter { !$0.bonus } + typed.units.filter(\.quoted)
            for unit in gates {
                let ids = Set((found[unit] ?? [:]).keys)
                candidates = candidates.map { $0.intersection(ids) } ?? ids
            }
            if candidates == nil { candidates = Set(typed.units.flatMap { Array((found[$0] ?? [:]).keys) }) }
            for id in candidates ?? [] {
                let document = index.documents[id]
                guard including(document.clip) else { continue }
                var score = 0.0
                for unit in units {
                    guard let evidence = found[unit]?[id] else { continue }
                    // Distinctive names count far more than ubiquitous seats and aircraft.
                    score += (weights[unit] ?? 0) * evidence.weight
                }
                // Prefer all the typed concepts, without excluding chip matches while Simon is typing.
                if !typed.units.isEmpty, typed.units.allSatisfy({ found[$0]?[id] != nil }) { score *= 1.6 }
                results.append((Int((score * 100).rounded()), document.clip.libraryKind == "broll" ? 0 : 1, number, id))
            }
        }
        return results.sorted {
            if $0.score != $1.score { return $0.score > $1.score }
            if $0.kind != $1.kind { return $0.kind < $1.kind }
            // Each library is already sorted by title and id, so ties usually need no string comparisons.
            if $0.index == $1.index { return $0.document < $1.document }
            let a = prepared[$0.index].documents[$0.document].clip, b = prepared[$1.index].documents[$1.document].clip
            return (a.title, a.libraryName, a.id) < (b.title, b.libraryName, b.id)
        }.prefix(limit).map { item in
            let index = prepared[item.index], document = index.documents[item.document]
            let shot = index.bestShot(document, units: units, frequencies: frequencies, total: total)
            let matches = units.compactMap { unit -> Match? in
                guard let evidence = postings[item.index][unit]?[item.document] else { return nil }
                return Match(part: originalSpelling(unit.label, in: (request.must + [request.query]).joined(separator: " ")),
                             field: evidence.field, excerpt: evidence.excerpt,
                             matchedText: originalSpelling(evidence.matchedText, in: evidence.excerpt))
            }.sorted { ($0.part, $0.field) < ($1.part, $1.field) }
            return RankedHit(hit: GapSearch.Hit(clip: document.clip, shot: shot, score: item.score), matches: matches)
        }
    }
}

extension FootageSearch.Index {
    /// Prepare ranked matching off the main thread while the search panel opens, before the first keystroke.
    public func prepareRanking() { _ = ranking.value() }
}

/// Kept beside the legacy index, prepared only when the new search is used. Legacy searches stay cheap.
///
/// The index is never built while holding a lock: a background warmup (`.utility` / `.background`) runs lock-free
/// and yields immediately if a foreground search (`.userInitiated` or main thread) needs the index, so a high-priority
/// caller never waits behind a background-priority holder.
final class FootageRankingCache: @unchecked Sendable {
    private let lock = OSAllocatedUnfairLock()
    private var ready: FootageRankIndex?
    private var foregroundWanted = false
    /// The foreground build under way. A group, not a `DispatchWorkItem`: any number of searches may wait on it (a
    /// work item may be waited on once; the second waiter trapped, 2026-11-27 audit).
    private var foregroundBuild: DispatchGroup?
    private let clips: [LibraryClip]
    private let aliases: [ShotName]
    /// Test hook: forces a fixed worker count when non-nil (for comparing serial vs parallel builds).
    var forcedWorkers: Int?

    init(_ clips: [LibraryClip], aliases: [ShotName] = []) { self.clips = clips; self.aliases = aliases }

    fileprivate func value() -> FootageRankIndex {
        if let existing = lock.withLock({ ready }) { return existing }
        let isBackground = qos_class_self().rawValue <= QOS_CLASS_UTILITY.rawValue
        if isBackground {
            let workers = forcedWorkers ?? FootageRankIndex.workerCount(for: clips.count, background: true)
            if let built = FootageRankIndex.build(clips, aliases: aliases, workers: workers,
                                                  shouldCancel: { [self] in lock.withLock { foregroundWanted || ready != nil } }) {
                return lock.withLock {
                    if let existing = ready { return existing }
                    ready = built
                    return built
                }
            }
            if let existing = lock.withLock({ ready }) { return existing }
        }
        enum Action {
            case done(FootageRankIndex)
            case wait(DispatchGroup)
            case build(DispatchGroup, workers: Int)
        }
        let action: Action = lock.withLock {
            foregroundWanted = true
            if let existing = ready { return .done(existing) }
            if let active = foregroundBuild { return .wait(active) }
            let group = DispatchGroup()
            group.enter()
            foregroundBuild = group
            return .build(group, workers: forcedWorkers ?? FootageRankIndex.workerCount(for: clips.count, background: false))
        }
        switch action {
        case let .done(index):
            return index
        case let .wait(group):
            group.wait()
            return lock.withLock { ready } ?? FootageRankIndex(clips, aliases: aliases, workers: 1)
        case let .build(group, workers):
            let built = FootageRankIndex(clips, aliases: aliases, workers: workers)
            let kept = lock.withLock {
                if ready == nil { ready = built }
                foregroundBuild = nil
                return ready ?? built
            }
            group.leave()
            return kept
        }
    }
}

private let posixLocale = Locale(identifier: "en_US_POSIX")

/// Lowercased runs of ASCII letters and digits in one UTF-8 pass (zero Foundation bridging); falls back to
/// `en_US_POSIX` folding + `letterRuns` when any non-ASCII byte appears, giving identical results.
func foldedLetterRuns(_ text: String) -> [String] {
    var text = text
    let ascii = text.withUTF8 { bytes -> [String]? in
        var runs: [String] = []
        var current: [UInt8] = []
        for i in 0..<bytes.count {
            let byte = bytes[i]
            guard byte < 0x80 else { return nil }
            if byte >= 0x41 && byte <= 0x5A {
                current.append(byte | 0x20)
            } else if (byte >= 0x61 && byte <= 0x7A) || (byte >= 0x30 && byte <= 0x39) {
                current.append(byte)
            } else if !current.isEmpty {
                runs.append(String(decoding: current, as: UTF8.self))
                current.removeAll(keepingCapacity: true)
            }
        }
        if !current.isEmpty { runs.append(String(decoding: current, as: UTF8.self)) }
        return runs
    }
    return ascii ?? letterRuns(text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: posixLocale))
}

private func searchTokens(_ text: String) -> [String] {
    foldedLetterRuns(text).map { FootageWords.stem($0) }
}

/// The runs of letters and digits in `text`, as `text.split(whereSeparator: { !$0.isLetter && !$0.isNumber })` gives
/// them. Plain ASCII text (nearly all footage text, once folded) is split on its bytes: in ASCII only A–Z, a–z and 0–9
/// are letters or numbers and every character is one byte, so the answer is the same without walking grapheme clusters,
/// which was most of building a library's ranked index. Anything else takes the character walk.
func letterRuns(_ text: String) -> [String] {
    var text = text
    let ascii = text.withUTF8 { bytes -> [String]? in
        var runs: [String] = []
        var start = -1
        for i in 0..<bytes.count {
            let byte = bytes[i]
            guard byte < 0x80 else { return nil }
            let kept = (byte >= 0x61 && byte <= 0x7A) || (byte >= 0x41 && byte <= 0x5A) || (byte >= 0x30 && byte <= 0x39)
            if kept {
                if start < 0 { start = i }
            } else if start >= 0 {
                runs.append(String(decoding: UnsafeBufferPointer(rebasing: bytes[start..<i]), as: UTF8.self))
                start = -1
            }
        }
        if start >= 0 { runs.append(String(decoding: UnsafeBufferPointer(rebasing: bytes[start..<bytes.count]), as: UTF8.self)) }
        return runs
    }
    return ascii ?? text.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
}

/// Splits `text` on `.`, `!`, `?` and `\n` without bridging to `NSString`.
private func sentences(in text: String) -> [String] {
    text.unicodeScalars.split(whereSeparator: { $0 == "." || $0 == "!" || $0 == "?" || $0 == "\n" }).map { String($0) }
}

/// Index-local memoization avoids stemming the same footage vocabulary thousands of times.
private final class SearchTokenizer {
    var stems: [String: String] = [:]
    func tokens(_ text: String) -> [String] {
        foldedLetterRuns(text).map { word in
            if let kept = stems[word] { return kept }
            let stem = FootageWords.stem(word)
            stems[word] = stem
            return stem
        }
    }
}

private struct SearchAliases {
    struct Name { var tokens: [String]; var alternatives: [String]; var proper: Bool }
    var byFirst: [String: [Name]] = [:]
    init(extra: [ShotName]) {
        // Only equivalent names, never ShotNames.related (an A380's operators are not its identity).
        let common = ShotNames.standard().entries + [
            ShotName(type: "airline", name: "Singapore Airlines", aliases: ["SIA", "SQ"]),
            ShotName(type: "airline", name: "Batik Air", aliases: ["Batik Air Malaysia", "Malindo Air"]),
            ShotName(type: "airline", name: "Global Airlines"),
            ShotName(type: "airport", name: "Changi Airport", aliases: ["Singapore Changi", "SIN"]),
            ShotName(type: "airport", name: "John F Kennedy", aliases: ["JFK", "John F Kennedy Airport"]),
            ShotName(type: "airport", name: "Heathrow", aliases: ["London Heathrow", "LHR"]),
            ShotName(type: "class", name: "economy class", aliases: ["economy"])
        ]
        // Merge equivalent canonical entries so supplemental codes don't replace the existing spellings.
        var groups: [String: (names: Set<String>, proper: Bool)] = [:]
        for entry in common + extra {
            let canonical = searchTokens(entry.name).joined(separator: " ")
            var group = groups[canonical] ?? ([], entry.type != "class")
            group.names.formUnion(([entry.name] + entry.aliases).map { searchTokens($0).joined(separator: " ") }.filter { !$0.isEmpty })
            groups[canonical] = group
        }
        for group in groups.values {
            let alternatives = group.names.sorted()
            for phrase in alternatives {
                let words = phrase.split(separator: " ").map(String.init)
                guard let first = words.first else { continue }
                byFirst[first, default: []].append(Name(tokens: words, alternatives: alternatives, proper: group.proper))
            }
        }
        for key in byFirst.keys { byFirst[key]?.sort { ($0.tokens.count, $0.tokens.joined()) > ($1.tokens.count, $1.tokens.joined()) } }
    }
}

private struct SearchUnit: Hashable {
    var label: String
    var alternatives: [String]
    var name = false
    var quoted = false
    var partial = false
    var bonus = false
}

private struct SearchPart {
    var units: [SearchUnit] = []
    init(_ text: String, aliases: [SearchAliases], partial: Bool = false, isName: ([String]) -> Bool = { _ in false }) {
        // Quotes preserve adjacency, including little words. An unfinished quote still means a phrase.
        let chunks = text.replacingOccurrences(of: "“", with: "\"").replacingOccurrences(of: "”", with: "\"").components(separatedBy: "\"")
        for (chunkIndex, chunk) in chunks.enumerated() {
            let tokens = searchTokens(chunk)
            if chunkIndex % 2 == 1 {
                if !tokens.isEmpty { units.append(SearchUnit(label: chunk, alternatives: [tokens.joined(separator: " ")], quoted: true)) }
                continue
            }
            var at = 0
            while at < tokens.count {
                let known = aliases.flatMap { $0.byFirst[tokens[at]] ?? [] }.filter { candidate in
                    at + candidate.tokens.count <= tokens.count && Array(tokens[at..<(at + candidate.tokens.count)]) == candidate.tokens
                }
                if var name = known.max(by: { $0.tokens.count < $1.tokens.count }) {
                    name.alternatives = Set(known.filter { $0.tokens == name.tokens }.flatMap(\.alternatives)).sorted()
                    let label = tokens[at..<(at + name.tokens.count)].joined(separator: " ")
                    units.append(SearchUnit(label: label, alternatives: [label] + name.alternatives.filter { $0 != label }, name: name.proper))
                    at += name.tokens.count
                } else if let length = stride(from: min(5, tokens.count - at), through: 2, by: -1).first(where: {
                    isName(Array(tokens[at..<(at + $0)]))
                }) {
                    let phrase = tokens[at..<(at + length)].joined(separator: " ")
                    // A newly inferred name is a ranking bonus. Its ordinary words still determine required
                    // matching, since title capitalization alone cannot prove it is a proper name.
                    units.append(SearchUnit(label: phrase, alternatives: [phrase], name: true, bonus: true))
                    for token in tokens[at..<(at + length)] where !GapSearch.ignored.contains(token) {
                        units.append(SearchUnit(label: token, alternatives: [token]))
                    }
                    at += length
                } else {
                    let token = tokens[at]
                    if !GapSearch.ignored.contains(token) {
                        units.append(SearchUnit(label: token, alternatives: [token], name: token.contains(where: \.isNumber),
                                                partial: partial && chunkIndex == chunks.count - 1 && at == tokens.count - 1))
                    }
                    at += 1
                }
            }
        }
    }
}

private struct SearchEvidence {
    var weight: Double
    var field: String
    var excerpt: String
    var matchedText: String
    var shot: Int?
}

private struct SearchField {
    var label: String
    var text: String
    var normalized: String
    var words: Set<String>
    var weight: Double
    var shot: Int?
    init(_ label: String, _ text: String, weight: Double, shot: Int? = nil, tokenize: (String) -> [String]) {
        self.label = label; self.text = text; self.weight = weight; self.shot = shot
        let tokens = tokenize(text)
        normalized = " " + tokens.joined(separator: " ") + " "
        words = Set(tokens)
    }
    func evidence(_ unit: SearchUnit) -> SearchEvidence? {
        for phrase in unit.alternatives {
            let matches = phrase.contains(" ") ? normalized.contains(" " + phrase + " ") : words.contains(phrase)
            let prefix = !matches && unit.partial && phrase.count >= 2 && words.contains { $0.hasPrefix(phrase) }
            guard matches || prefix else { continue }
            let exactPhrase = !unit.name && unit.alternatives.count > 1 && phrase == unit.label && phrase.contains(" ")
            return SearchEvidence(weight: weight * (prefix ? 0.55 : exactPhrase ? 1.1 : 1), field: label, excerpt: text, matchedText: phrase, shot: shot)
        }
        return nil
    }
}

private struct SearchDocument {
    var clip: LibraryClip
    var fields: [SearchField]
    init(_ clip: LibraryClip, tokenize: (String) -> [String]) {
        self.clip = clip
        fields = [SearchField("title", clip.title, weight: 8, tokenize: tokenize)]
        if let content = clip.searchContent {
            fields += [SearchField("description", content.description, weight: 6, tokenize: tokenize), SearchField("tags", content.tags, weight: 3, tokenize: tokenize),
                       SearchField("spoken words", content.spoken, weight: 1, tokenize: tokenize)]
        } else {
            // Version-4 caches merged widened indexed-shot text into clip.text. Strip those exact additions,
            // then use the actual shot descriptions. Keep the saved cache readable without a drive-wide migration.
            var text = clip.text
            for shot in clip.shots where shot.id != nil { text = text.replacingOccurrences(of: shot.text, with: " ") }
            fields.append(SearchField("description / tags", text, weight: 3, tokenize: tokenize))
        }
        for (i, shot) in clip.shots.enumerated() {
            fields.append(SearchField("shot description", shot.description, weight: 7, shot: i, tokenize: tokenize))
            if let direct = shot.searchText { fields.append(SearchField("shot tags", direct, weight: 3, shot: i, tokenize: tokenize)) }
            else if shot.id == nil { fields.append(SearchField("shot tags", shot.text, weight: 3, shot: i, tokenize: tokenize)) }
        }
        fields.sort { $0.weight > $1.weight }
    }
}

fileprivate final class FootageRankIndex {
    struct Posting {
        let id: Int32
        let field: Int32
    }

    let documents: [SearchDocument]
    let queryAliases: SearchAliases
    let names: Set<String>
    private let postings: [String: [Posting]]
    private let vocabulary: [String]

    /// Bounded worker count: parallelizes big libraries while leaving cores free for playback and UI.
    static func workerCount(for clipCount: Int, background: Bool = false,
                            cores: Int = ProcessInfo.processInfo.activeProcessorCount,
                            constrained: Bool = PowerConditions.deferPrefetch) -> Int {
        guard clipCount >= 256 else { return 1 }
        let ceiling = constrained ? 2 : (background ? max(1, min(3, cores / 3)) : max(1, min(6, cores - 2)))
        return max(1, min(ceiling, clipCount / 128))
    }

    private init(documents: [SearchDocument], queryAliases: SearchAliases, names: Set<String>,
                 postings: [String: [Posting]], vocabulary: [String]) {
        self.documents = documents
        self.queryAliases = queryAliases
        self.names = names
        self.postings = postings
        self.vocabulary = vocabulary
    }

    convenience init(_ clips: [LibraryClip], aliases: [ShotName], workers: Int? = nil) {
        let built = Self.build(clips, aliases: aliases, workers: workers ?? Self.workerCount(for: clips.count))!
        self.init(documents: built.documents, queryAliases: built.queryAliases, names: built.names,
                  postings: built.postings, vocabulary: built.vocabulary)
    }

    private struct Chunk {
        var documents: [SearchDocument]
        var names: Set<String>
        var postings: [String: [Posting]]
    }

    private static func buildChunk(_ range: Range<Int>, in sorted: [LibraryClip],
                                   shouldCancel: (@Sendable () -> Bool)?) -> Chunk? {
        let tokenizer = SearchTokenizer()
        var docs: [SearchDocument] = []
        docs.reserveCapacity(range.count)
        var names: Set<String> = []
        var postings: [String: [Posting]] = [:]
        var seen = Set<String>()
        for id in range {
            if let shouldCancel, (id & 63) == 0, shouldCancel() { return nil }
            let clip = sorted[id]
            let document = SearchDocument(clip, tokenize: tokenizer.tokens)
            docs.append(document)
            // Capitalized names in titles and shot descriptions teach names not in the seed list (people,
            // airports, new airlines). Query recognition is then case-insensitive. Do not join across sentences.
            func collectNames(_ text: String) {
                for sentence in sentences(in: text) {
                    var run: [String] = []
                    func keep() {
                        if run.count >= 2 {
                            for start in 0..<(run.count - 1) {
                                for length in 2...min(5, run.count - start) {
                                    names.insert(tokenizer.tokens(run[start..<(start + length)].joined(separator: " ")).joined(separator: " "))
                                }
                            }
                        }
                        run = []
                    }
                    for word in letterRuns(sentence) {
                        if word.count >= 2, word.first?.isUppercase == true, !GapSearch.ignored.contains(word.lowercased()) {
                            run.append(word)
                        } else { keep() }
                    }
                    keep()
                }
            }
            collectNames(clip.title)
            for shot in clip.shots { collectNames(shot.description) }
            seen.removeAll(keepingCapacity: true)
            let docId = Int32(id)
            for (fieldIndex, field) in document.fields.enumerated() {
                let fieldId = Int32(fieldIndex)
                for word in field.words where seen.insert(word).inserted {
                    postings[word, default: []].append(Posting(id: docId, field: fieldId))
                }
            }
        }
        return Chunk(documents: docs, names: names, postings: postings)
    }

    /// Builds the ranked index across `workers` bounded slices. Returns nil only when `shouldCancel` fired.
    static func build(_ clips: [LibraryClip], aliases: [ShotName], workers: Int,
                      shouldCancel: (@Sendable () -> Bool)? = nil) -> FootageRankIndex? {
        if shouldCancel?() == true { return nil }
        let queryAliases = SearchAliases(extra: aliases)
        let sorted = clips.sorted { ($0.title, $0.libraryName, $0.id) < ($1.title, $1.libraryName, $1.id) }
        let count = sorted.count
        let actualWorkers = max(1, min(workers, count))
        if actualWorkers <= 1 {
            guard let only = buildChunk(0..<count, in: sorted, shouldCancel: shouldCancel) else { return nil }
            return FootageRankIndex(documents: only.documents, queryAliases: queryAliases, names: only.names,
                                    postings: only.postings, vocabulary: only.postings.keys.sorted())
        }
        let storage = UnsafeMutablePointer<Chunk?>.allocate(capacity: actualWorkers)
        storage.initialize(repeating: nil, count: actualWorkers)
        defer {
            storage.deinitialize(count: actualWorkers)
            storage.deallocate()
        }
        let chunkSize = (count + actualWorkers - 1) / actualWorkers
        nonisolated(unsafe) let slots = storage
        DispatchQueue.concurrentPerform(iterations: actualWorkers) { worker in
            let start = worker * chunkSize
            let end = min(count, start + chunkSize)
            guard start < end else {
                slots[worker] = Chunk(documents: [], names: [], postings: [:])
                return
            }
            slots[worker] = buildChunk(start..<end, in: sorted, shouldCancel: shouldCancel)
        }
        if shouldCancel?() == true { return nil }
        var documents: [SearchDocument] = []
        documents.reserveCapacity(count)
        var names: Set<String> = []
        var postings: [String: [Posting]] = [:]
        for worker in 0..<actualWorkers {
            guard let chunk = storage[worker] else { return nil }
            documents.append(contentsOf: chunk.documents)
            names.formUnion(chunk.names)
            for (word, list) in chunk.postings {
                if postings[word] == nil {
                    postings[word] = list
                } else {
                    postings[word]?.append(contentsOf: list)
                }
            }
        }
        return FootageRankIndex(documents: documents, queryAliases: queryAliases, names: names,
                                postings: postings, vocabulary: postings.keys.sorted())
    }

    func find(_ unit: SearchUnit) -> [Int: SearchEvidence] {
        var result: [Int: SearchEvidence] = [:]
        for phrase in unit.alternatives where !phrase.contains(" ") {
            for entry in postings[phrase] ?? [] {
                let id = Int(entry.id)
                let field = documents[id].fields[Int(entry.field)]
                if field.weight > (result[id]?.weight ?? 0) {
                    result[id] = SearchEvidence(weight: field.weight, field: field.label, excerpt: field.text, matchedText: phrase, shot: field.shot)
                }
            }
        }
        var ids = Set<Int>()
        for phrase in unit.alternatives where phrase.contains(" ") {
            let words = phrase.split(separator: " ").map(String.init)
            let rarest = words.min { (postings[$0]?.count ?? 0) < (postings[$1]?.count ?? 0) }
            if let rarest, let list = postings[rarest] {
                for entry in list { ids.insert(Int(entry.id)) }
            }
        }
        if unit.partial, let word = unit.alternatives.first, word.count >= 2 {
            // Only inspect postings for words sharing the complete typed prefix, not every word's first two letters.
            var low = 0, high = vocabulary.count
            while low < high {
                let middle = (low + high) / 2
                if vocabulary[middle] < word { low = middle + 1 } else { high = middle }
            }
            while low < vocabulary.count, vocabulary[low].hasPrefix(word) {
                if let list = postings[vocabulary[low]] {
                    for entry in list { ids.insert(Int(entry.id)) }
                }
                low += 1
            }
        }
        for id in ids {
            // Eight is a title match, the strongest possible field (except an exact economy-class phrase).
            if unit.name, (result[id]?.weight ?? 0) >= 8 { continue }
            let maximumBoost = !unit.name && unit.alternatives.count > 1 && unit.label.contains(" ") ? 1.1 : 1
            for field in documents[id].fields {
                if (result[id]?.weight ?? 0) >= field.weight * maximumBoost { break }
                if let evidence = field.evidence(unit), evidence.weight > (result[id]?.weight ?? 0) { result[id] = evidence }
            }
        }
        return result
    }
    func bestShot(_ document: SearchDocument, units: [SearchUnit], frequencies: [SearchUnit: Int], total: Int) -> LibraryClip.Shot? {
        var scores: [Int: Double] = [:]
        for unit in units {
            var perShot: [Int: Double] = [:]
            let idf = 1 + log(Double(total + 1) / Double((frequencies[unit] ?? 0) + 1))
            for field in document.fields where field.shot != nil {
                if let evidence = field.evidence(unit), let shot = evidence.shot {
                    perShot[shot] = max(perShot[shot] ?? 0, evidence.weight * idf * idf * (unit.name ? 5 : 1))
                }
            }
            for (shot, score) in perShot { scores[shot, default: 0] += score }
        }
        guard let best = scores.keys.sorted(by: { (-(scores[$0] ?? 0), $0) < (-(scores[$1] ?? 0), $1) }).first else { return nil }
        return document.clip.shots[best]
    }
}

/// Resolve highlights only for displayed hits, preserving accents, punctuation and plural endings.
private func originalSpelling(_ phrase: String, in text: String) -> String {
    let pieces = text.split(whereSeparator: { !$0.isLetter && !$0.isNumber })
    let wanted = searchTokens(phrase)
    guard !wanted.isEmpty, pieces.count >= wanted.count else { return phrase }
    let folded = pieces.map { searchTokens(String($0)).first ?? "" }
    for start in 0...(pieces.count - wanted.count) {
        if Array(folded[start..<(start + wanted.count)]) == wanted {
            return String(text[pieces[start].startIndex..<pieces[start + wanted.count - 1].endIndex])
        }
    }
    return phrase
}
