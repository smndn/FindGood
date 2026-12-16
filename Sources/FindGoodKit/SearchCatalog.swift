import Foundation

/// A library's records made ready for searching: each clip's searchable text and its value for
/// every filter, worked out once when the library loads rather than on every keystroke (a place
/// alone takes lookups, and a big library has tens of thousands of clips). Answers a search and
/// every filter's counts together, so the app can do it all off the main thread.
///
/// Kept up to date one clip at a time (`update(_:changed:)`): copies of a catalog share it, and a change is seen by all
/// of them (`CatalogState`). A catalog made for another brief starts afresh.
public struct SearchCatalog: Sendable {
    let state: CatalogState
    /// Off (tests, and `FINDGOOD_SEARCH_ENGINE=0`) runs the plain pass over every clip (`legacyRun`).
    nonisolated(unsafe) public static var usesEngine = ProcessInfo.processInfo.environment["FINDGOOD_SEARCH_ENGINE"] != "0"

    public struct PlaceChild: Hashable, Sendable {
        public var facet: String
        public var value: String
    }

    public init(records: [ClipRecord], brief: Brief) { state = CatalogState(records: records, brief: brief) }

    /// `old` brought up to `records` when it was made with the same brief (only the clips that changed are read
    /// again); else a new catalog.
    public init(records: [ClipRecord], brief: Brief, reusing old: SearchCatalog?) {
        if let old, old.state.brief == brief {
            old.state.apply(records, changed: nil)
            self = old
        } else {
            self.init(records: records, brief: brief)
        }
    }

    /// Brings the catalog to `records`, reading again only the clips that were added, removed or changed. `changed`
    /// names those when the caller knows (the rest aren't compared); `revision` drops a change that comes after a newer
    /// one. Every copy of this catalog sees the change.
    @discardableResult
    public func update(_ records: [ClipRecord], changed: Set<String>? = nil, revision: Int? = nil) -> (changed: Int, removed: Int) {
        state.apply(records, changed: changed, revision: revision)
    }

    /// The clips as last given.
    public var records: [ClipRecord] { state.rw.read { state.records } }
    public var facets: [SearchFacet] { state.facets }
    /// Facets reading the prepared values (names merged): drop-in for the originals in `ClipSearch`.
    public var prepared: [SearchFacet] {
        let state = state
        return state.facets.map { facet in
            let id = facet.id
            return SearchFacet(id, facet.title) { [weak state] record in state.map { s in s.rw.read { s.merged(record.id, facet: id) } } ?? [] }
        }
    }
    /// Each country's places (airports and cities) to show beneath it: facet id and value.
    public var placesByCountry: [String: [PlaceChild]] { state.rw.read { state.places } }
    /// Changes so far (a new number after each).
    public var generation: Int { state.rw.read { state.generation } }
    /// Clips worked out so far, and how often a merged name's clips were refiled (tests, the bench).
    public var work: (docs: Int, refiled: Int) { state.rw.read { (state.docsMade, state.refiled) } }

    public static let empty = SearchCatalog(records: [], brief: .aviation)

    /// Each name to the one it is shown under. Aircraft go by family ("Airbus A380-800" and "Airbus A380"
    /// are one filter; text search still finds "800"). Airlines merge only when one name is another plus
    /// a word like Airways ("Qantas Airways" is Qantas; "Qantas Freight" stays apart). The most used
    /// spelling in a group names it.
    static func mergedNames(_ counts: [String: Int], facet: String) -> [String: String] {
        func key(_ value: String) -> String {
            var words = value.lowercased().split(separator: " ").map(String.init)
            if facet == "aircraft" {
                words.removeAll { ["family", "series"].contains($0) }
                words = words.map { word in
                    // a380-800 → a380; 777-300er → 777; 787-9 → 787
                    guard word.contains(where: \.isNumber), let dash = word.firstIndex(of: "-") else { return word }
                    return String(word[..<dash])
                }
            } else {
                while let last = words.last, words.count > 1, ["airways", "airlines", "airline", "lines", "international"].contains(last) { words.removeLast() }
                if words.count > 1, words.last == "air" { words.removeLast() }
            }
            return words.joined(separator: " ")
        }
        var groups: [String: [String]] = [:]
        for value in counts.keys { groups[key(value), default: []].append(value) }
        var names: [String: String] = [:]
        for (group, members) in groups {
            // Aircraft show as the family itself ("Airbus A380"), airlines as their most used spelling.
            let shown: String
            if facet == "aircraft" {
                let best = members.max { (counts[$0] ?? 0, $1) < (counts[$1] ?? 0, $0) }!
                let familyWords = group.split(separator: " ").count
                shown = best.split(separator: " ").prefix(familyWords).enumerated().map { index, word in
                    index == familyWords - 1 ? String(word.split(separator: "-").first ?? word) : String(word)
                }.joined(separator: " ")
            } else {
                shown = members.max { (counts[$0] ?? 0, $1) < (counts[$1] ?? 0, $0) }!
            }
            for member in members { names[member] = shown }
        }
        return names
    }

    /// A clip's searchable text: what was worked out when the library loaded, and the clips CutGood has marked
    /// in it since if it's an Extras recording (`ExtrasShots`, read again only when its clips file changes).
    public func text(_ record: ClipRecord) -> String {
        guard let kept = state.rw.read({ state.slot(record.id).map { state.text(slot: $0) } }) else { return ClipSearch.text(record) }
        let extras = ExtrasShots.text(record)
        return extras.isEmpty ? kept : kept + " " + extras
    }

    /// A search's results and what each filter would leave.
    public struct Result: Sendable {
        public var hits: [SearchHit] = []
        /// Facet id → its values, most first, given every other filter.
        public var counts: [String: [FacetCount]] = [:]
        public init() {}
    }

    public struct FacetCount: Sendable, Hashable {
        public var value: String
        public var count: Int
    }

    public enum Kind: Sendable { case search, spoken, review }

    /// The index is made with the catalog now; kept so callers that prepared it off the main thread still compile.
    public func prepareSearch() {}

    /// `base` is the shelf's clips before words and filters. Review shelves ignore the words and
    /// list whole clips biggest first. A search whose task is cancelled stops early (its result is thrown away).
    public func run(_ base: [ClipRecord], _ query: SearchQuery, kind: Kind, shots: Bool, order: ClipSearch.Order,
                    classifiedOnly: Bool, counting: Bool = true) -> Result {
        guard Self.usesEngine else { return legacyRun(base, query, kind: kind, shots: shots, order: order, classifiedOnly: classifiedOnly, counting: counting) }
        if kind == .spoken { state.ensureSpoken() }
        let state = state
        return state.rw.read {
            // The prepared values and texts read here without taking the lock again (it is held).
            let facets = state.facets.map { facet in
                let id = facet.id
                return SearchFacet(id, facet.title) { [unowned state] record in state.merged(record.id, facet: id) }
            }
            let text: (ClipRecord) -> String = { record in
                guard let slot = state.slot(record.id) else { return ClipSearch.text(record) }
                let extras = ExtrasShots.text(record)
                return extras.isEmpty ? state.text(slot: slot) : state.text(slot: slot) + " " + extras
            }
            var result = Result()
            var filters = query
            if kind != .search { filters.text = "" }
            // Each clip's place in the index, looked up once for the whole search (-1: not in the catalog yet).
            let slots = base.map { state.slot($0.id) ?? -1 }
            let found: [Int]
            switch kind {
            case .spoken:
                let spokenBase = base.indices.filter { base[$0].hasTranscript }
                let withLines = filter(state, base, slots, filters, skipping: nil, classifiedOnly: false, facets: facets, text: text, among: spokenBase)
                result.hits = state.spokenHits(base, slots, query, filtered: withLines)
                found = filter(state, base, slots, filters, skipping: nil, classifiedOnly: false, facets: facets, text: text)
            case .search:
                found = filter(state, base, slots, filters, skipping: nil, classifiedOnly: classifiedOnly, facets: facets, text: text)
                result.hits = state.rank(found.map { base[$0] }, filters, shots: shots, order: order)
            case .review:
                found = filters.isEmpty ? Array(base.indices) : filter(state, base, slots, filters, skipping: nil, classifiedOnly: classifiedOnly, facets: facets, text: text)
                result.hits = found.map { base[$0] }.sorted { $0.source.byteSize > $1.source.byteSize }.map { SearchHit(record: $0, shot: nil) }
            }
            guard counting, !Task.isCancelled else { return result }
            let active = Set(state.facetIds.filter { !(filters.chosen[$0] ?? []).isEmpty })
            let foundSlots = found.compactMap { slots[$0] >= 0 ? slots[$0] : nil }
            for facet in state.facetIds {
                // A clip the catalog doesn't know yet has no prepared values (as before): it counts for nothing.
                let pool = active.contains(facet)
                    ? filter(state, base, slots, filters, skipping: facet, classifiedOnly: kind == .search ? classifiedOnly : kind == .review ? classifiedOnly : false,
                             facets: facets, text: text).compactMap { slots[$0] >= 0 ? slots[$0] : nil }
                    : foundSlots
                let counts = state.counts(facet: facet, over: pool)
                if !counts.isEmpty { result.counts[facet] = counts }
            }
            return result
        }
    }

    /// `ClipSearch.filter` with the catalog's text and prepared values, through the index: the places in `base` of the
    /// clips it keeps, in order (only among `among` when given). The read lock is held.
    private func filter(_ state: CatalogState, _ base: [ClipRecord], _ slots: [Int], _ query: SearchQuery, skipping skipped: String?,
                        classifiedOnly: Bool, facets: [SearchFacet], text: @escaping (ClipRecord) -> String, among: [Int]? = nil) -> [Int] {
        let words = ClipSearch.words(query.text)
        let active = state.facetIds.filter { $0 != skipped && !(query.chosen[$0] ?? []).isEmpty }
        var allowed: Bits?
        for facet in active {
            let clips = state.clips(facet: facet, values: query.chosen[facet]!)
            if allowed == nil { allowed = clips } else { allowed!.formIntersection(clips) }
        }
        var spoken: Bits?
        for word in words {
            let clips = state.clips(containing: word)
            if spoken == nil { spoken = clips } else { spoken!.formIntersection(clips) }
        }
        var kept: [Int] = []
        kept.reserveCapacity(among?.count ?? base.count)
        for index in among ?? Array(base.indices) {
            let record = base[index]
            let slot = slots[index]
            // The index's sets first (cheap), then what only the record itself says.
            if slot >= 0 {
                if let allowed, !allowed.contains(slot) { continue }
                if !words.isEmpty, !state.isExtras(slot), !spoken!.contains(slot) { continue }
            }
            if record.isMusic { continue }
            if classifiedOnly, record.classification == nil, !record.is360 { continue }
            if let c = record.classification {
                if query.minimumQuality > 0, c.quality < query.minimumQuality { continue }
                if query.heroOnly, !c.hero, !c.shots.contains(where: \.hero) { continue }
            } else if query.minimumQuality > 0 || query.heroOnly { continue }
            if let from = query.from, (record.facts?.day ?? "") < from { continue }
            if let to = query.to, (record.facts?.day ?? "9999") > to { continue }
            if slot < 0 {
                // Not in the catalog yet: the plain way.
                if ClipSearch.filter([record], query, facets: facets, skipping: skipped, text: text, classifiedOnly: false).isEmpty { continue }
            } else if !words.isEmpty, state.isExtras(slot) {
                // CutGood's marked clips can change while the app is open: matched against the text as it is now.
                let haystack = text(record)
                if !words.allSatisfy({ haystack.contains($0) }) { continue }
            }
            kept.append(index)
        }
        return kept
    }

    /// The plain pass over every clip that `run` stands in for (and is checked against).
    public func legacyRun(_ base: [ClipRecord], _ query: SearchQuery, kind: Kind, shots: Bool, order: ClipSearch.Order,
                          classifiedOnly: Bool, counting: Bool = true) -> Result {
        var result = Result()
        let text: (ClipRecord) -> String = { self.text($0) }
        var filters = query
        if kind != .search { filters.text = "" }
        let reviewClassifiedOnly = classifiedOnly
        let found: [ClipRecord]
        switch kind {
        case .spoken:
            result.hits = ClipSearch.spoken(base, query, facets: prepared)
            found = ClipSearch.filter(base, filters, facets: prepared, text: text, classifiedOnly: false)
        case .search:
            found = ClipSearch.filter(base, filters, facets: prepared, text: text, classifiedOnly: classifiedOnly)
            result.hits = ClipSearch.rank(found, filters, shots: shots, order: order)
        case .review:
            found = filters.isEmpty ? base : ClipSearch.filter(base, filters, facets: prepared, text: text, classifiedOnly: reviewClassifiedOnly)
            result.hits = found.sorted { $0.source.byteSize > $1.source.byteSize }.map { SearchHit(record: $0, shot: nil) }
        }
        guard counting else { return result }
        // A filter not in use counts over the same clips as the results; only a filter in use needs
        // its own pass, leaving itself out, so its other values still show.
        let active = Set(prepared.filter { !(filters.chosen[$0.id] ?? []).isEmpty }.map(\.id))
        for facet in prepared {
            let pool = active.contains(facet.id)
                ? ClipSearch.filter(base, filters, facets: prepared, skipping: facet.id, text: text,
                                    classifiedOnly: kind == .search ? classifiedOnly : kind == .review ? reviewClassifiedOnly : false)
                : found
            var counts: [String: Int] = [:]
            for record in pool {
                for value in Set(facet.values(record)) { counts[value, default: 0] += 1 }
            }
            if !counts.isEmpty {
                result.counts[facet.id] = counts.map { FacetCount(value: $0.key, count: $0.value) }
                    .sorted { $0.count != $1.count ? $0.count > $1.count : $0.value < $1.value }
            }
        }
        return result
    }
}
