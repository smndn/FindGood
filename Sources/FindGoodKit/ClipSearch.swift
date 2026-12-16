import Foundation

/// A filter: every value a clip can be filed under for one question (region, airline,
/// camera…). Values within a facet are OR'd, facets are AND'd.
public struct SearchFacet: Sendable, Identifiable {
    public var id: String
    public var title: String
    public var values: @Sendable (ClipRecord) -> [String]

    public init(_ id: String, _ title: String, values: @escaping @Sendable (ClipRecord) -> [String]) {
        self.id = id; self.title = title; self.values = values
    }

    /// The filters, most used first: region, airline, aircraft, cabin, then the rest.
    public static func all(brief: Brief) -> [SearchFacet] {
        var byId: [String: SearchFacet] = [
            "region": SearchFacet("region", "Region") { unique($0.places.map(\.region)) },
            "country": SearchFacet("country", "Country") { unique($0.places.map(\.countryName)) },
            "airport": SearchFacet("airport", "Airport") { record in
                unique(record.places.compactMap { place in place.airport.map { "\($0) · \(place.city)" } })
            },
            "camera": SearchFacet("camera", "Camera") { record in record.facts.map { [$0.camera] }?.filter { !$0.isEmpty } ?? [] },
            "trip": SearchFacet("trip", "Trip") { record in
                let folders = record.source.folders.prefix(2)
                return folders.isEmpty ? [] : [folders.joined(separator: " / ")]
            },
            "month": SearchFacet("month", "Month") { $0.facts?.month.map { [$0] } ?? [] },
            "light": SearchFacet("light", "Light") { record in
                // The sun's position is exact outdoors; the AI knows when a shot is indoors.
                if record.classification?.light == "indoor" { return ["indoor"] }
                return [record.facts?.sun?.light ?? record.classification?.light].compactMap { $0 }
            },
            "kind": SearchFacet("kind", "Kind") { record in
                (record.classification.map { [$0.kind.rawValue] } ?? []) + (record.is360 ? ["360"] : [])
            },
            "tier": SearchFacet("tier", "Tier") { $0.classification.map { [$0.tier.title] } ?? [] },
            "weather": SearchFacet("weather", "Weather") { $0.classification?.weather.map { [$0] } ?? [] },
            "people": SearchFacet("people", "People") { $0.classification?.people.map { [$0] } ?? [] },
            "sounds": SearchFacet("sounds", "Sounds") { $0.facts?.speech?.sounds ?? [] },
            "shape": SearchFacet("shape", "Shape") { record in
                guard let facts = record.facts, facts.orientation != .unknown else { return [] }
                return [facts.orientation.rawValue] + (facts.slowMotion ? ["slow-motion"] : [])
            }
        ]
        for facet in brief.facets where !["airports", "visible_text", "registrations"].contains(facet.key) {
            let key = facet.key
            byId[key] = SearchFacet(key, facet.title) { $0.classification?.facets[key] ?? [] }
        }
        let order = ["region", "airlines", "aircraft", "cabin_class", "seat_product", "country", "location", "airport", "camera", "month", "trip", "light",
                     "kind", "tier", "flight_phase", "setting", "weather", "people", "sounds", "shape"]
        return order.compactMap { byId.removeValue(forKey: $0) } + byId.values.sorted { $0.title < $1.title }
    }

    static func unique(_ values: [String]) -> [String] {
        var seen = Set<String>()
        return values.filter { seen.insert($0).inserted }
    }
}

/// What is being searched for: words, chosen facet values, and the quality bar.
public struct SearchQuery: Equatable, Sendable {
    public var text = ""
    /// Facet id to the values chosen in it.
    public var chosen: [String: Set<String>] = [:]
    /// 0 for any; otherwise the lowest quality (1…5) shown.
    public var minimumQuality = 0
    public var heroOnly = false
    /// `2026-05-01`: inclusive day bounds on the recording day.
    public var from: String?
    public var to: String?

    public init() {}

    public var isEmpty: Bool { text.isEmpty && chosen.values.allSatisfy(\.isEmpty) && minimumQuality == 0 && !heroOnly && from == nil && to == nil }
}

/// One result: a whole clip, one shot inside it, or one thing said in it.
public struct SearchHit: Identifiable, Sendable {
    public var record: ClipRecord
    public var shot: ClipRecord.ShotSpan?
    /// For a search of what was said: the stretch of the transcript that matched.
    public var quote: ClipTranscript.Segment?
    public var id: String {
        if let quote { return "\(record.id)#\(quote.start)" }
        return shot.map { "\(record.id)@\($0.start)" } ?? record.id
    }
    public init(record: ClipRecord, shot: ClipRecord.ShotSpan?, quote: ClipTranscript.Segment? = nil) {
        self.record = record; self.shot = shot; self.quote = quote
    }
}

/// Search over records in memory: the app's search, and CutGood's overlay later. Every word
/// must appear somewhere (description, tags, facets, shot subjects, folders, place names).
public enum ClipSearch {
    public enum Order: String, CaseIterable, Sendable { case best, biggest, newest }

    public static func words(_ text: String) -> [String] {
        text.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber && $0 != "-" }).map(String.init)
    }

    /// Everything a word may match in the clip as a whole, lowercased: the record's own words, and the words and
    /// labels of the clips CutGood marked in it when it's an Extras recording (`ExtrasShots`).
    public static func text(_ record: ClipRecord) -> String {
        let extras = ExtrasShots.text(record)
        return extras.isEmpty ? recordText(record) : recordText(record) + " " + extras
    }

    /// Everything a word may match in the record itself, lowercased, leaving out CutGood's clips of an Extras
    /// recording: those can change while the app is open, so a catalog keeps this and asks for them as it searches.
    public static func recordText(_ record: ClipRecord) -> String {
        var parts = record.source.folders + [record.source.filename]
        parts += record.places.flatMap { [$0.airport ?? "", $0.city, $0.countryName, $0.region] }
        if record.is360 { parts.append("360") }
        if let camera = record.facts?.camera { parts.append(camera) }
        // A meme is found by its caption as much as by its picture.
        if let words = record.screenText { parts.append(words) }
        if let c = record.classification {
            parts += [c.description, c.kind.rawValue, c.light ?? "", c.weather ?? "", c.mood ?? ""] + c.tags + c.facets.values.flatMap { $0 }
        }
        parts += indexedShots(record).flatMap { [$0.description] + $0.subjects }
        return parts.joined(separator: " ").lowercased()
    }

    static func shotText(_ shot: ClipRecord.ShotSpan) -> String {
        ([shot.description, shot.size, shot.role] + shot.subjects).joined(separator: " ").lowercased()
    }

    /// The clip's shots: the clips CutGood marked in an Extras recording first (`ExtrasShots`, from the clips file
    /// beside it in its library at `root`), then its described B-roll shots from the shot index (`ShotIndex`) when
    /// it has them, cut exactly; else the classifier's list. A version 1 record's best moments stand in for that,
    /// and a clip with neither is one shot from start to end.
    public static func shots(_ record: ClipRecord, root: URL? = nil) -> [ClipRecord.ShotSpan] {
        ExtrasShots.spans(record, root: root) ?? indexedShots(record)
    }

    /// FindGood's own shots of the clip: the shot index's, else the classifier's (`shots`, without CutGood's clips).
    static func indexedShots(_ record: ClipRecord) -> [ClipRecord.ShotSpan] {
        // The shot index's spans as kept with the record: the shot index itself isn't read.
        if let spans = record.indexSpans { return spans }
        guard let c = record.classification else { return [] }
        if !c.shots.isEmpty { return c.shots }
        let moments = c.bestMoments.isEmpty ? [ClipRecord.Moment(start: 0, end: record.media?.durationSeconds ?? 0, note: c.description)] : c.bestMoments
        return moments.map { ClipRecord.ShotSpan(start: $0.start, end: $0.end, description: $0.note, subjects: [], size: c.shot.type,
                                                 motion: c.shot.motion, role: "cutaway", quality: c.quality, hero: c.hero) }
    }

    /// Records passing every filter, and the words.
    /// `text` may hand back a cached `text(record)`: building it is most of a search's work.
    public static func filter(_ records: [ClipRecord], _ query: SearchQuery, facets: [SearchFacet], skipping skipped: String? = nil,
                              text: ((ClipRecord) -> String)? = nil, classifiedOnly: Bool = true) -> [ClipRecord] {
        let words = words(query.text)
        let active = facets.filter { $0.id != skipped && !(query.chosen[$0.id] ?? []).isEmpty }
        return records.filter { record in
            // A music track is never footage: the Music tab finds it (`MusicSearch`).
            if record.isMusic { return false }
            if classifiedOnly, record.classification == nil, !record.is360 { return false }
            if let c = record.classification {
                if query.minimumQuality > 0, c.quality < query.minimumQuality { return false }
                if query.heroOnly, !c.hero, !c.shots.contains(where: \.hero) { return false }
            } else if query.minimumQuality > 0 || query.heroOnly { return false }
            if let from = query.from, (record.facts?.day ?? "") < from { return false }
            if let to = query.to, (record.facts?.day ?? "9999") > to { return false }
            for facet in active where Set(facet.values(record)).isDisjoint(with: query.chosen[facet.id]!) { return false }
            guard !words.isEmpty else { return true }
            let haystack = text?(record) ?? Self.text(record)
            return words.allSatisfy { haystack.contains($0) }
        }
    }

    /// Each value of a facet with how many records have it, given every other filter: what
    /// picking it would leave. Most first.
    public static func counts(_ records: [ClipRecord], _ query: SearchQuery, facet: SearchFacet, facets: [SearchFacet],
                              text: ((ClipRecord) -> String)? = nil) -> [(value: String, count: Int)] {
        var counts: [String: Int] = [:]
        for record in filter(records, query, facets: facets, skipping: facet.id, text: text) {
            for value in Set(facet.values(record)) { counts[value, default: 0] += 1 }
        }
        return counts.map { ($0.key, $0.value) }.sorted { $0.count != $1.count ? $0.count > $1.count : $0.value < $1.value }
    }

    /// Clips, or the shots inside them, in the chosen order. With words, a shot whose own
    /// description names them ranks above one that only shares its clip's.
    public static func search(_ records: [ClipRecord], _ query: SearchQuery, facets: [SearchFacet], shots: Bool, order: Order = .best,
                              text: ((ClipRecord) -> String)? = nil, classifiedOnly: Bool = true) -> [SearchHit] {
        rank(filter(records, query, facets: facets, text: text, classifiedOnly: classifiedOnly), query, shots: shots, order: order)
    }

    /// Clips already through the filters, or the shots inside them, in the chosen order.
    public static func rank(_ found: [ClipRecord], _ query: SearchQuery, shots: Bool, order: Order = .best) -> [SearchHit] {
        let words = words(query.text)
        guard shots else { return sorted(found, order).map { SearchHit(record: $0, shot: nil) } }
        var hits: [(SearchHit, Int)] = []
        for record in found {
            // Not classified yet (found footage just fetched): the clip stands for itself, unless CutGood has
            // marked the clips in it (an Extras recording FindGood hasn't described yet).
            let spans = record.classification == nil ? ExtrasShots.spans(record) ?? [] : Self.shots(record)
            if spans.isEmpty { hits.append((SearchHit(record: record, shot: nil), 0)); continue }
            for shot in spans {
                if query.minimumQuality > 0, shot.quality < query.minimumQuality { continue }
                if query.heroOnly, !shot.hero { continue }
                let own = shotText(shot)
                hits.append((SearchHit(record: record, shot: shot), words.filter { own.contains($0) }.count))
            }
        }
        return hits.sorted { a, b in
            if a.1 != b.1 { return a.1 > b.1 }
            return before(a.0, b.0, order)
        }.map(\.0)
    }

    /// Every stretch of every transcript that holds all the words, newest clips first. Only the
    /// filters apply to the clip; the words are matched against what was said, not the pictures.
    public static func spoken(_ records: [ClipRecord], _ query: SearchQuery, facets: [SearchFacet]) -> [SearchHit] {
        var filters = query
        filters.text = ""
        let words = words(query.text)
        let found = filter(records.filter { $0.hasTranscript }, filters, facets: facets, classifiedOnly: false)
            .sorted { ($0.media?.recorded ?? .distantPast) > ($1.media?.recorded ?? .distantPast) }
        var hits: [SearchHit] = []
        for record in found {
            let segments = record.transcript?.segments ?? []
            if words.isEmpty {
                if let first = segments.first { hits.append(SearchHit(record: record, shot: nil, quote: first)) }
                continue
            }
            // A phrase can straddle two segments, so each is matched with its neighbour; the hit is
            // the segment holding at least one of the words.
            for (index, segment) in segments.enumerated() {
                let own = segment.text.lowercased()
                let window = own + " " + (index + 1 < segments.count ? segments[index + 1].text.lowercased() : "")
                guard words.allSatisfy({ window.contains($0) }), words.contains(where: { own.contains($0) }) else { continue }
                hits.append(SearchHit(record: record, shot: nil, quote: segment))
            }
        }
        return hits
    }

    static func sorted(_ records: [ClipRecord], _ order: Order) -> [ClipRecord] {
        records.sorted { before(SearchHit(record: $0, shot: nil), SearchHit(record: $1, shot: nil), order) }
    }

    static func before(_ a: SearchHit, _ b: SearchHit, _ order: Order) -> Bool {
        switch order {
        case .biggest:
            if a.record.source.byteSize != b.record.source.byteSize { return a.record.source.byteSize > b.record.source.byteSize }
        case .newest:
            let (x, y) = (a.record.media?.recorded ?? .distantPast, b.record.media?.recorded ?? .distantPast)
            if x != y { return x > y }
        case .best:
            break
        }
        let (ta, tb) = (a.record.classification?.tier ?? .reject, b.record.classification?.tier ?? .reject)
        if ta != tb { return ta < tb }
        let (sa, sb) = (score(a), score(b))
        if sa != sb { return sa > sb }
        return (a.record.media?.recorded ?? .distantPast) > (b.record.media?.recorded ?? .distantPast)
    }

    static func score(_ hit: SearchHit) -> Double {
        if let shot = hit.shot { return Double(shot.quality) + (shot.hero ? 1.5 : 0) - Double(hit.record.classification?.issues.count ?? 0) * 0.4 }
        return hit.record.classification?.score ?? 0
    }
}
