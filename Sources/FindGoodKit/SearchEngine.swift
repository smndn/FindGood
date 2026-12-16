import Foundation

/// The state behind `SearchCatalog` (docs/PERFORMANCE.md, "Search"): each clip's words split once into a dictionary of
/// distinct words, each with the clips it's in (postings); each filter value with its clips as a bit set; each clip's
/// shots and their words; and, once the spoken search is used, each transcript's lines. A typed word is a scan of the
/// distinct words (tens of thousands, not every clip's whole text), and a filter and its counts are bit operations. It
/// answers exactly what the plain pass over every clip answers (`SearchCatalog.legacyRun`).
///
/// It changes one clip at a time (`apply`): a changed clip's words, filter values, shots and lines are taken out and put
/// back; nothing else is read or worked out again. Only when the classifier's spelling of a name changes for a whole
/// group (`SearchCatalog.mergedNames`) are that name's other clips refiled.
///
/// Why words and not trigrams or SQLite: a search word matches anywhere inside a clip's text ("a38" finds "a380"), and
/// a word of letters, digits and hyphens can only match inside one run of them, so "contains" over a clip's text is
/// "contains" over its distinct words. FTS5 matches whole words or prefixes, not the middle of one, and joining its
/// results with the filters measured slower than this.
///
/// Searches read while nothing changes it (a readers-writer lock); a change waits for the searches under way and takes
/// a few milliseconds.
final class CatalogState: @unchecked Sendable {
    let brief: Brief
    /// The filters as the brief has them (read from records), and the ids of all of them.
    let facets: [SearchFacet]
    let facetIds: [String]
    /// The two filters whose values are merged across spellings.
    static let mergedFacets = ["airlines", "aircraft"]

    let rw = RWLock()
    /// One change at a time, start to finish (the work is done before the write lock is taken).
    let applying = NSLock()
    private var lastRevision = Int.min

    // MARK: Guarded by `rw`

    /// The clips as last given, and where each id last appears in them.
    var records: [ClipRecord] = []
    var positions: [String: Int] = [:]
    /// One document per clip id ("slot"); a slot freed by a removed clip is used again.
    var slotOf: [String: Int32] = [:]
    var docIds: [String?] = []
    var docRecords: [ClipRecord?] = []
    var docTexts: [String] = []
    /// Each document's filter values as its clip gives them, and as filed (names merged).
    var docRaw: [[String: [String]]] = []
    var docMerged: [[String: [String]]] = []
    var docWords: [[Int32]] = []
    var freeSlots: [Int32] = []
    var alive = Bits(0), classified = Bits(0), extras = Bits(0)
    // Words.
    var wordIndex: [String: Int32] = [:]
    var words: [String] = []
    var wordBytes: [UInt8] = []
    var wordStarts: [Int32] = []
    var wordASCII: [Bool] = []
    var postings: [[Int32]] = []
    // Filters (values as filed).
    var valueIndex: [String: [String: Int32]] = [:]
    var valueNames: [String: [String]] = [:]
    var valueBits: [String: [Bits]] = [:]
    var docValues: [String: [[Int32]]] = [:]
    // Merged names: how often each spelling is used, which documents use it, and what each is filed under.
    var rawCounts: [String: [String: Int]] = [:]
    var rawDocs: [String: [String: Set<Int32>]] = [:]
    var mergeMaps: [String: [String: String]] = [:]
    // Places under their country.
    var placeTally: [SearchCatalog.PlaceChild: [String: Int]] = [:]
    var places: [String: [SearchCatalog.PlaceChild]] = [:]
    /// Transcript lines by document, once the spoken search has been used.
    var spoken: [Int32: [SpokenLine]]?
    /// Goes up with every change.
    var generation = 0

    let wordCache = WordCache()
    let shotCache = ShotCache()
    /// Work done (tests and the bench): documents worked out, and full refilings of a merged name.
    private(set) var docsMade = 0, refiled = 0

    struct SpokenLine: Sendable {
        var segment: ClipTranscript.Segment
        var lower: String
    }

    /// What one clip contributes, worked out without the lock.
    struct Doc {
        var id: String
        var record: ClipRecord
        var text: String
        var raw: [String: [String]]
        var tokens: [String]
        var isExtras: Bool
        var isClassified: Bool
    }

    init(records: [ClipRecord], brief: Brief) {
        self.brief = brief
        facets = SearchFacet.all(brief: brief)
        facetIds = facets.map(\.id)
        for facet in facetIds { valueIndex[facet] = [:]; valueNames[facet] = []; valueBits[facet] = []; docValues[facet] = [] }
        for facet in Self.mergedFacets { rawCounts[facet] = [:]; rawDocs[facet] = [:]; mergeMaps[facet] = [:] }
        // Each id once, as its last appearance in the list has it.
        var last: [String: Int] = [:]
        for (index, record) in records.enumerated() { last[record.id] = index }
        let order = records.indices.filter { last[records[$0].id] == $0 }
        let docs = Self.makeDocs(order.map { records[$0] }, facets: facets)
        for doc in docs { insert(doc, at: newSlot(), merge: false) }
        for facet in Self.mergedFacets { refile(facet, also: nil) }
        recomputePlaces()
        self.records = records
        positions = last
        docsMade = docs.count
    }

    // MARK: Working a clip out

    static func makeDocs(_ records: [ClipRecord], facets: [SearchFacet]) -> [Doc] {
        let make: (ClipRecord) -> Doc = { record in
            autoreleasepool {
                let text = ClipSearch.recordText(record)
                var raw: [String: [String]] = [:]
                for facet in facets {
                    let found = facet.values(record)
                    if !found.isEmpty { raw[facet.id] = found }
                }
                var seen = Set<String>()
                let tokens = CatalogState.tokens(text).filter { seen.insert($0).inserted }
                return Doc(id: record.id, record: record, text: text, raw: raw, tokens: tokens,
                           isExtras: ExtrasShots.url(record) != nil, isClassified: record.classification != nil)
            }
        }
        guard records.count >= 256 else { return records.map(make) }
        return LibraryStore.parallel(records, width: LibraryStore.readWidth, context: { () }) { _, record in make(record) }
    }

    /// A text's words as search sees them: runs of letters, digits and hyphens (`ClipSearch.words`'s split).
    static func tokens(_ text: String) -> [String] {
        if text.utf8.allSatisfy({ $0 < 0x80 }) {
            var out: [String] = [], start: Int?
            let bytes = Array(text.utf8)
            for (i, b) in bytes.enumerated() {
                let keep = (b >= 0x61 && b <= 0x7A) || (b >= 0x41 && b <= 0x5A) || (b >= 0x30 && b <= 0x39) || b == 0x2D
                if keep { if start == nil { start = i } }
                else if let s = start { out.append(String(decoding: bytes[s..<i], as: UTF8.self)); start = nil }
            }
            if let s = start { out.append(String(decoding: bytes[s...], as: UTF8.self)) }
            return out
        }
        return text.split(whereSeparator: { !$0.isLetter && !$0.isNumber && $0 != "-" }).map(String.init)
    }

    // MARK: Filing a document (write lock held, or during init)

    private func newSlot() -> Int32 {
        if let slot = freeSlots.popLast() { return slot }
        let slot = Int32(docIds.count)
        docIds.append(nil); docRecords.append(nil); docTexts.append(""); docRaw.append([:]); docMerged.append([:]); docWords.append([])
        for facet in facetIds { docValues[facet]!.append([]) }
        return slot
    }

    private func wordId(_ word: String) -> Int32 {
        if let known = wordIndex[word] { return known }
        let id = Int32(words.count)
        wordIndex[word] = id
        words.append(word)
        wordStarts.append(Int32(wordBytes.count))
        wordBytes.append(contentsOf: word.utf8)
        wordBytes.append(0)
        wordASCII.append(word.utf8.allSatisfy { $0 < 0x80 })
        postings.append([])
        return id
    }

    /// Files `doc` at `slot`. `merge` false leaves merged names to a `refile` after a batch (the first build).
    private func insert(_ doc: Doc, at slot: Int32, merge: Bool) {
        let s = Int(slot)
        docIds[s] = doc.id; slotOf[doc.id] = slot; docRecords[s] = doc.record; docTexts[s] = doc.text; docRaw[s] = doc.raw
        var ids: [Int32] = []
        ids.reserveCapacity(doc.tokens.count)
        for token in doc.tokens {
            let w = wordId(token)
            postings[Int(w)].append(slot)
            ids.append(w)
        }
        docWords[s] = ids
        alive.insert(s)
        if doc.isClassified { classified.insert(s) } else { classified.remove(s) }
        if doc.isExtras { extras.insert(s) } else { extras.remove(s) }
        for facet in Self.mergedFacets {
            for value in doc.raw[facet] ?? [] {
                rawCounts[facet]![value, default: 0] += 1
                rawDocs[facet]![value, default: []].insert(slot)
            }
        }
        var merged = doc.raw
        if merge {
            for facet in Self.mergedFacets { if let values = doc.raw[facet] { merged[facet] = Self.merge(values, mergeMaps[facet]!) } }
        }
        file(merged, at: slot)
        tally(merged, sign: 1)
    }

    /// Takes the document at `slot` out of everything.
    private func remove(_ slot: Int32) {
        let s = Int(slot)
        guard let id = docIds[s] else { return }
        for w in docWords[s] { postings[Int(w)].removeAll { $0 == slot } }
        docWords[s] = []
        for facet in Self.mergedFacets {
            for value in docRaw[s][facet] ?? [] {
                rawCounts[facet]![value, default: 0] -= 1
                if rawCounts[facet]![value] ?? 0 <= 0 { rawCounts[facet]![value] = nil }
                rawDocs[facet]![value]?.remove(slot)
                if rawDocs[facet]![value]?.isEmpty == true { rawDocs[facet]![value] = nil }
            }
        }
        tally(docMerged[s], sign: -1)
        unfile(slot)
        alive.remove(s); classified.remove(s); extras.remove(s)
        slotOf[id] = nil
        docIds[s] = nil; docRecords[s] = nil; docTexts[s] = ""; docRaw[s] = [:]; docMerged[s] = [:]
        spoken?[slot] = nil
        shotCache.forget(id)
        freeSlots.append(slot)
    }

    private func file(_ merged: [String: [String]], at slot: Int32) {
        let s = Int(slot)
        docMerged[s] = merged
        for facet in facetIds {
            var ids: [Int32] = []
            for value in merged[facet] ?? [] {
                let v: Int32
                if let known = valueIndex[facet]![value] { v = known }
                else { v = Int32(valueNames[facet]!.count); valueIndex[facet]![value] = v; valueNames[facet]!.append(value); valueBits[facet]!.append(Bits(0)) }
                if !ids.contains(v) { ids.append(v) }
                valueBits[facet]![Int(v)].insert(s)
            }
            docValues[facet]![s] = ids
        }
    }

    private func unfile(_ slot: Int32) {
        let s = Int(slot)
        for facet in facetIds {
            for v in docValues[facet]![s] { valueBits[facet]![Int(v)].remove(s) }
            docValues[facet]![s] = []
        }
    }

    /// A place goes under the country it's filed with, when its clips name only one (counted per clip).
    private func tally(_ merged: [String: [String]], sign: Int) {
        guard let countries = merged["country"], countries.count == 1 else { return }
        for facet in ["airport", "location"] {
            for value in merged[facet] ?? [] {
                let child = SearchCatalog.PlaceChild(facet: facet, value: value)
                placeTally[child, default: [:]][countries[0], default: 0] += sign
                if placeTally[child]?[countries[0]] ?? 0 <= 0 { placeTally[child]?[countries[0]] = nil }
                if placeTally[child]?.isEmpty == true { placeTally[child] = nil }
            }
        }
    }

    private func recomputePlaces() {
        var places: [String: [SearchCatalog.PlaceChild]] = [:]
        // The country most of its clips name; a tie goes to the first by name (not to whichever a dictionary lists first).
        for (child, countries) in placeTally {
            if let country = countries.max(by: { ($0.value, $1.key) < ($1.value, $0.key) })?.key { places[country, default: []].append(child) }
        }
        for country in places.keys { places[country]?.sort { ($0.facet, $0.value) < ($1.facet, $1.value) } }
        self.places = places
    }

    static func merge(_ values: [String], _ names: [String: String]) -> [String] {
        var merged: [String] = []
        for value in values { let name = names[value] ?? value; if !merged.contains(name) { merged.append(name) } }
        return merged
    }

    /// Works `facet`'s merged names out again from how often each spelling is used, and refiles the documents whose
    /// filing changed: those using a spelling whose name changed, and `also` (the documents just filed; every document on
    /// the first build, `also` nil).
    private func refile(_ facet: String, also: Set<Int32>?) {
        let names = SearchCatalog.mergedNames(rawCounts[facet]!, facet: facet)
        let old = mergeMaps[facet]!
        mergeMaps[facet] = names
        var slots = also ?? Set(docIds.indices.compactMap { docIds[$0] == nil ? nil : Int32($0) })
        if also != nil {
            let renamed = names.filter { old[$0.key] != $0.value }.map(\.key) + old.keys.filter { names[$0] == nil }
            var others = Set<Int32>()
            for value in renamed { others.formUnion(rawDocs[facet]![value] ?? []) }
            others.subtract(slots)
            if !others.isEmpty { refiled += 1 }
            slots.formUnion(others)
        }
        for slot in slots {
            let s = Int(slot)
            guard docIds[s] != nil, let values = docRaw[s][facet] else { continue }
            let merged = Self.merge(values, names)
            guard docMerged[s][facet] != merged else { continue }
            var all = docMerged[s]
            tally(all, sign: -1)
            for v in docValues[facet]![s] { valueBits[facet]![Int(v)].remove(s) }
            all[facet] = merged
            docMerged[s] = all
            var ids: [Int32] = []
            for value in merged {
                let v: Int32
                if let known = valueIndex[facet]![value] { v = known }
                else { v = Int32(valueNames[facet]!.count); valueIndex[facet]![value] = v; valueNames[facet]!.append(value); valueBits[facet]!.append(Bits(0)) }
                if !ids.contains(v) { ids.append(v) }
                valueBits[facet]![Int(v)].insert(s)
            }
            docValues[facet]![s] = ids
            tally(all, sign: 1)
        }
    }

    // MARK: Changing

    /// Brings the catalog to `new`: only clips that were added, removed or changed are worked out and refiled.
    /// `changed` names the clips that changed when the caller knows (then the rest aren't even compared); without it,
    /// each clip is compared with the one filed (a pointer comparison for one that didn't change). A change older than
    /// the last one applied (`revision`) is ignored. Returns the ids refiled and removed.
    @discardableResult
    func apply(_ new: [ClipRecord], changed hint: Set<String>?, revision: Int? = nil) -> (changed: Int, removed: Int) {
        applying.lock(); defer { applying.unlock() }
        if let revision {
            guard revision >= lastRevision else { return (0, 0) }
            lastRevision = revision
        }
        let (current, oldPositions, filed) = rw.read { (records, positions, slotOf) }
        var changedIds: [String] = [], removed: [String] = []
        var newPositions = oldPositions
        let quick: Bool = {
            guard let hint, new.count >= current.count else { return false }
            for index in current.count..<new.count where !hint.contains(new[index].id) { return false }
            return hint.allSatisfy { id in
                if let p = oldPositions[id], p < new.count, new[p].id == id { return true }
                return new[current.count...].contains { $0.id == id }
            }
        }()
        if quick, let hint {
            for index in current.count..<new.count { newPositions[new[index].id] = index }
            changedIds = hint.filter { id in
                guard let p = newPositions[id] else { return false }
                return rw.read { filed[id].flatMap { docRecords[Int($0)] } } != new[p]
            }
        } else {
            newPositions = [:]
            newPositions.reserveCapacity(new.count)
            for (index, record) in new.enumerated() { newPositions[record.id] = index }
            changedIds = rw.read {
                newPositions.compactMap { id, index in
                    guard let slot = slotOf[id], let kept = docRecords[Int(slot)] else { return id }
                    return kept == new[index] ? nil : id
                }
            }
            removed = filed.keys.filter { newPositions[$0] == nil }
        }
        let docs = Self.makeDocs(changedIds.map { new[newPositions[$0]!] }, facets: facets)
        // Transcript lines for the changed clips, when the spoken search is in use (read outside the lock).
        let wantLines = rw.read { spoken != nil }
        let lines = wantLines ? Self.lines(docs.map(\.record)) : [:]
        rw.write {
            var touched = Set<String>(), filedNow = Set<Int32>()
            for id in removed {
                if let slot = slotOf[id] {
                    for facet in Self.mergedFacets where docRaw[Int(slot)][facet] != nil { touched.insert(facet) }
                    remove(slot)
                }
            }
            for doc in docs {
                let slot: Int32
                if let existing = slotOf[doc.id] {
                    for facet in Self.mergedFacets where docRaw[Int(existing)][facet] != nil { touched.insert(facet) }
                    remove(existing)
                    freeSlots.removeLast()
                    slot = existing
                } else { slot = newSlot() }
                for facet in Self.mergedFacets where doc.raw[facet] != nil { touched.insert(facet) }
                insert(doc, at: slot, merge: true)
                filedNow.insert(slot)
                if spoken != nil { spoken?[slot] = lines[doc.id] }
            }
            // A spelling's count moved: its group's name may have changed, refiling the group's other clips.
            for facet in touched { refile(facet, also: filedNow) }
            if !docs.isEmpty || !removed.isEmpty { recomputePlaces() }
            records = new
            positions = newPositions
            generation += 1
            docsMade += docs.count
            wordCache.clear()
        }
        return (docs.count, removed.count)
    }

    // MARK: Reading (read lock held by the caller)

    func slot(_ id: String) -> Int? { slotOf[id].map(Int.init) }

    func text(slot: Int) -> String { docTexts[slot] }

    func merged(_ id: String, facet: String) -> [String] {
        guard let slot = slotOf[id] else { return [] }
        return docMerged[Int(slot)][facet] ?? []
    }

    /// The clips whose words contain `word` (as `String.contains` over their text would find).
    func clips(containing word: String) -> Bits {
        if let kept = wordCache.bits(word, generation: generation) { return kept }
        // Words that contain a shorter word typed before contain it too: scan only those.
        let candidates = wordCache.words(within: word, generation: generation)
        let matched = matchingWords(word, among: candidates)
        var bits = Bits(docIds.count)
        for w in matched { for slot in postings[Int(w)] { bits.insert(Int(slot)) } }
        wordCache.keep(word, words: matched, bits: bits, generation: generation)
        return bits
    }

    private func matchingWords(_ word: String, among candidates: [Int32]?) -> [Int32] {
        let needle = Array(word.utf8)
        let asciiNeedle = needle.allSatisfy { $0 < 0x80 }
        func matches(_ w: Int) -> Bool {
            if asciiNeedle, wordASCII[w] {
                let start = Int(wordStarts[w])
                let end = w + 1 < wordStarts.count ? Int(wordStarts[w + 1]) - 1 : wordBytes.count - 1
                return Self.contains(wordBytes, start, end, needle)
            }
            return words[w].contains(word)
        }
        if let candidates { return candidates.filter { matches(Int($0)) } }
        if asciiNeedle {
            // One pass over every word's bytes, then each hit mapped to its word; non-ASCII words checked one by one.
            var found: [Int32] = []
            var last = -1
            wordBytes.withUnsafeBufferPointer { haystack in
                needle.withUnsafeBufferPointer { n in
                    var offset = 0
                    while offset + n.count <= haystack.count, let base = haystack.baseAddress, let needleBase = n.baseAddress,
                          let hit = memmem(base + offset, haystack.count - offset, needleBase, n.count) {
                        let position = base.distance(to: hit.assumingMemoryBound(to: UInt8.self))
                        let w = Self.word(at: position, starts: wordStarts)
                        if w != last, wordASCII[w] { found.append(Int32(w)); last = w }
                        offset = position + 1
                    }
                }
            }
            for w in words.indices where !wordASCII[w] && words[w].contains(word) { found.append(Int32(w)) }
            return found
        }
        return words.indices.filter { matches($0) }.map(Int32.init)
    }

    private static func word(at position: Int, starts: [Int32]) -> Int {
        var low = 0, high = starts.count - 1
        while low < high {
            let mid = (low + high + 1) / 2
            if Int(starts[mid]) <= position { low = mid } else { high = mid - 1 }
        }
        return low
    }

    private static func contains(_ bytes: [UInt8], _ start: Int, _ end: Int, _ needle: [UInt8]) -> Bool {
        guard end - start >= needle.count else { return needle.isEmpty }
        return bytes.withUnsafeBufferPointer { b in
            needle.withUnsafeBufferPointer { n in memmem(b.baseAddress! + start, end - start, n.baseAddress!, n.count) != nil }
        }
    }

    /// The clips with any of `values` of `facet` (one filter's choices are OR'd).
    func clips(facet: String, values: Set<String>) -> Bits {
        var bits = Bits(docIds.count)
        for value in values { if let v = valueIndex[facet]?[value] { bits.formUnion(valueBits[facet]![Int(v)]) } }
        return bits
    }

    /// Each value of `facet` over these clips (each clip counted once per value), most first.
    func counts(facet: String, over slots: [Int]) -> [SearchCatalog.FacetCount] {
        guard let names = valueNames[facet], let perDoc = docValues[facet], !names.isEmpty else { return [] }
        var tally = [Int](repeating: 0, count: names.count)
        for slot in slots { for value in perDoc[slot] { tally[Int(value)] += 1 } }
        var out: [SearchCatalog.FacetCount] = []
        for (value, n) in tally.enumerated() where n > 0 { out.append(.init(value: names[value], count: n)) }
        return out.sorted { $0.count != $1.count ? $0.count > $1.count : $0.value < $1.value }
    }

    func isExtras(_ slot: Int) -> Bool { extras.contains(slot) }

    /// Clips with a classification filed under each value of `facet` (`QueryVocabulary`).
    func classifiedCounts(_ facet: String) -> [(value: String, count: Int)] {
        guard let names = valueNames[facet], let bits = valueBits[facet] else { return [] }
        var out: [(String, Int)] = []
        for (v, name) in names.enumerated() {
            let n = bits[v].intersectionCount(classified)
            if n > 0 { out.append((name, n)) }
        }
        return out
    }

    // MARK: Order

    /// `ClipSearch.rank`, with each shot's words and each hit's sort keys worked out once: the same hits in the same
    /// order (the same comparisons, made on keys instead of recomputed each time).
    func rank(_ found: [ClipRecord], _ query: SearchQuery, shots: Bool, order: ClipSearch.Order) -> [SearchHit] {
        let words = ClipSearch.words(query.text)
        guard shots else { return ClipSearch.sorted(found, order).map { SearchHit(record: $0, shot: nil) } }
        var hits: [SearchHit] = [], keys: [Key] = []
        hits.reserveCapacity(found.count * 4); keys.reserveCapacity(found.count * 4)
        for (n, record) in found.enumerated() {
            if n & 1023 == 1023, Task.isCancelled { return [] }
            let tier = Self.tierRank(record.classification?.tier ?? .reject)
            let issues = Double(record.classification?.issues.count ?? 0) * 0.4
            let recorded = record.media?.recorded ?? .distantPast
            let primary: Double = order == .biggest ? Double(record.source.byteSize) : order == .newest ? recorded.timeIntervalSinceReferenceDate : 0
            let spans = shotTexts(record)
            if spans.isEmpty {
                hits.append(SearchHit(record: record, shot: nil))
                keys.append(Key(words: 0, primary: primary, tier: tier, score: record.classification?.score ?? 0, recorded: recorded))
                continue
            }
            for (shot, own) in spans {
                if query.minimumQuality > 0, shot.quality < query.minimumQuality { continue }
                if query.heroOnly, !shot.hero { continue }
                hits.append(SearchHit(record: record, shot: shot))
                keys.append(Key(words: words.isEmpty ? 0 : words.filter { Self.contains(own, $0) }.count, primary: primary, tier: tier,
                                score: Double(shot.quality) + (shot.hero ? 1.5 : 0) - issues, recorded: recorded))
            }
        }
        let biggestOrNewest = order != .best
        let sorted = keys.indices.sorted { a, b in
            let x = keys[a], y = keys[b]
            if x.words != y.words { return x.words > y.words }
            if biggestOrNewest, x.primary != y.primary { return x.primary > y.primary }
            if x.tier != y.tier { return x.tier < y.tier }
            if x.score != y.score { return x.score > y.score }
            return x.recorded > y.recorded
        }
        return sorted.map { hits[$0] }
    }

    struct Key {
        var words: Int
        var primary: Double
        var tier: Int
        var score: Double
        var recorded: Date
    }

    static func tierRank(_ tier: Tier) -> Int { Tier.allCases.firstIndex(of: tier)! }

    /// `haystack.contains(needle)`, by bytes when both are ASCII (the same answer, without comparing characters).
    static func contains(_ haystack: String, _ needle: String) -> Bool {
        var haystack = haystack, needle = needle
        if let result = haystack.withUTF8({ h in needle.withUTF8 { n -> Bool? in
            guard n.allSatisfy({ $0 < 0x80 }), h.allSatisfy({ $0 < 0x80 }) else { return nil }
            guard !n.isEmpty else { return true }
            guard h.count >= n.count, let hb = h.baseAddress, let nb = n.baseAddress else { return false }
            return memmem(hb, h.count, nb, n.count) != nil
        } }) { return result }
        return haystack.contains(needle)
    }

    /// A clip's shots (as `ClipSearch.rank` takes them) with each one's words, kept per clip while its shots are the same
    /// (the shot index's spans are kept with the record, so the shot index itself is never read for this).
    private func shotTexts(_ record: ClipRecord) -> [(ClipRecord.ShotSpan, String)] {
        if record.classification == nil || ExtrasShots.url(record) != nil {
            let spans = record.classification == nil ? ExtrasShots.spans(record) ?? [] : ClipSearch.shots(record)
            return spans.map { ($0, ClipSearch.shotText($0)) }
        }
        let spans = ClipSearch.shots(record)
        if let kept = shotCache.get(record.id), kept.spans == spans { return kept.texts }
        let texts = spans.map { ($0, ClipSearch.shotText($0)) }
        shotCache.set(record.id, .init(spans: spans, texts: texts))
        return texts
    }

    // MARK: Spoken

    /// Every transcript's lines, read once when the spoken search is first used: from records whose transcripts are
    /// decoded, else from the record index in one read, else one record at a time.
    static func lines(_ records: [ClipRecord]) -> [String: [SpokenLine]] {
        var out: [String: [SpokenLine]] = [:]
        var refs: [RecordIndex.Ref] = [], waiting: [String: ClipRecord] = [:]
        func add(_ id: String, _ transcript: ClipTranscript?) {
            guard let transcript else { return }
            out[id] = transcript.segments.map { SpokenLine(segment: $0, lower: $0.text.lowercased()) }
        }
        for record in records where record.hasTranscript {
            if case .some(let transcript) = record.details.decodedTranscript { add(record.id, transcript); continue }
            if let ref = record.details.indexRef { refs.append(ref); waiting[record.id] = record } else { add(record.id, record.transcript) }
        }
        if !refs.isEmpty {
            let read = RecordIndex.shared.transcripts(refs)
            for (id, record) in waiting { add(id, read[id] ?? record.transcript) }
        }
        return out
    }

    /// The transcript lines are read the first time the spoken search runs (not at open).
    func ensureSpoken() {
        applying.lock(); defer { applying.unlock() }
        guard rw.read({ spoken == nil }) else { return }
        let filed = rw.read { docRecords.compactMap { $0 } }
        let lines = Self.lines(filed)
        rw.write {
            var bySlot: [Int32: [SpokenLine]] = [:]
            for (id, value) in lines { if let slot = slotOf[id] { bySlot[slot] = value } }
            spoken = bySlot
        }
    }

    /// `ClipSearch.spoken` through the transcript lines kept here: the same hits in the same order.
    func spokenHits(_ base: [ClipRecord], _ slots: [Int], _ query: SearchQuery, filtered: [Int]) -> [SearchHit] {
        let words = ClipSearch.words(query.text)
        let found = filtered.map { base[$0] }.sorted { ($0.media?.recorded ?? .distantPast) > ($1.media?.recorded ?? .distantPast) }
        var hits: [SearchHit] = []
        for record in found {
            if Task.isCancelled { return [] }
            let lines: [SpokenLine]
            if let slot = slotOf[record.id], let kept = spoken?[slot], docRecords[Int(slot)]?.details === record.details { lines = kept }
            else { lines = (record.transcript?.segments ?? []).map { SpokenLine(segment: $0, lower: $0.text.lowercased()) } }
            if words.isEmpty {
                if let first = lines.first { hits.append(SearchHit(record: record, shot: nil, quote: first.segment)) }
                continue
            }
            // A phrase can straddle two segments, so each is matched with its neighbour; the hit is the segment holding at
            // least one of the words.
            for (index, line) in lines.enumerated() {
                let next = index + 1 < lines.count ? lines[index + 1].lower : ""
                guard words.allSatisfy({ Self.contains(line.lower, $0) || Self.contains(next, $0) }),
                      words.contains(where: { Self.contains(line.lower, $0) }) else { continue }
                hits.append(SearchHit(record: record, shot: nil, quote: line.segment))
            }
        }
        return hits
    }
}

/// A set of clip slots, 64 to a word; grows as slots are added.
struct Bits: Sendable, Equatable {
    var words: [UInt64]
    init(_ count: Int) { words = [UInt64](repeating: 0, count: (count + 63) / 64) }
    mutating func insert(_ slot: Int) {
        if slot >> 6 >= words.count { words.append(contentsOf: [UInt64](repeating: 0, count: (slot >> 6) - words.count + 1)) }
        words[slot >> 6] |= 1 << UInt64(slot & 63)
    }
    mutating func remove(_ slot: Int) {
        guard slot >> 6 < words.count else { return }
        words[slot >> 6] &= ~(1 << UInt64(slot & 63))
    }
    func contains(_ slot: Int) -> Bool { slot >= 0 && slot >> 6 < words.count && words[slot >> 6] & (1 << UInt64(slot & 63)) != 0 }
    mutating func formUnion(_ other: Bits) {
        if other.words.count > words.count { words.append(contentsOf: [UInt64](repeating: 0, count: other.words.count - words.count)) }
        for i in other.words.indices { words[i] |= other.words[i] }
    }
    mutating func formIntersection(_ other: Bits) {
        for i in words.indices { words[i] &= i < other.words.count ? other.words[i] : 0 }
    }
    func intersectionCount(_ other: Bits) -> Int {
        var n = 0
        for i in 0..<min(words.count, other.words.count) { n += (words[i] & other.words[i]).nonzeroBitCount }
        return n
    }
}

/// The last few typed words' clips and matching words (a keystroke extends the word before it), for one generation of
/// the catalog.
final class WordCache: @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [(word: String, words: [Int32], bits: Bits)] = []
    private var generation = -1
    private let limit = 24

    func clear() { lock.withLock { entries = [] } }

    func bits(_ word: String, generation: Int) -> Bits? {
        lock.withLock { self.generation == generation ? entries.first { $0.word == word }?.bits : nil }
    }

    /// The words matched by the longest kept word that `word` contains (they're the only ones that can match it too).
    func words(within word: String, generation: Int) -> [Int32]? {
        lock.withLock {
            guard self.generation == generation else { return nil }
            return entries.filter { word.contains($0.word) }.max { $0.word.count < $1.word.count }?.words
        }
    }

    func keep(_ word: String, words: [Int32], bits: Bits, generation: Int) {
        lock.withLock {
            if self.generation != generation { entries = []; self.generation = generation }
            entries.removeAll { $0.word == word }
            entries.append((word, words, bits))
            if entries.count > limit { entries.removeFirst(entries.count - limit) }
        }
    }
}

/// Each clip's shots and their words while its shots are the same.
final class ShotCache: @unchecked Sendable {
    struct Entry {
        var spans: [ClipRecord.ShotSpan]
        var texts: [(ClipRecord.ShotSpan, String)]
    }
    private let lock = NSLock()
    private var entries: [String: Entry] = [:]
    func get(_ id: String) -> Entry? { lock.withLock { entries[id] } }
    func set(_ id: String, _ entry: Entry) { lock.withLock { entries[id] = entry } }
    func forget(_ id: String) { lock.withLock { entries[id] = nil } }
}

/// Many readers or one writer (pthread_rwlock). Not re-entrant: code under the lock never takes it again.
final class RWLock: @unchecked Sendable {
    private let lock: UnsafeMutablePointer<pthread_rwlock_t>
    init() {
        lock = .allocate(capacity: 1)
        lock.initialize(to: pthread_rwlock_t())
        pthread_rwlock_init(lock, nil)
    }
    deinit { pthread_rwlock_destroy(lock); lock.deallocate() }
    func read<T>(_ body: () throws -> T) rethrows -> T {
        pthread_rwlock_rdlock(lock); defer { pthread_rwlock_unlock(lock) }
        return try body()
    }
    func write<T>(_ body: () throws -> T) rethrows -> T {
        pthread_rwlock_wrlock(lock); defer { pthread_rwlock_unlock(lock) }
        return try body()
    }
}
