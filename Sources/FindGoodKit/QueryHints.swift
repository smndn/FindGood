import Foundation

/// A filter the words typed seem to name: "singapore a380" names Airline: Singapore Airlines and
/// Aircraft: Airbus A380. Offered as a chip rather than applied, because words are often
/// ambiguous (Singapore is an airline, a country and an airport).
public struct QueryHint: Hashable, Identifiable, Sendable {
    public var facet: String
    public var facetTitle: String
    public var value: String
    /// The typed words it stands for; applying the hint takes them out of the text.
    public var words: [String]
    /// Clips filed under the value.
    public var count: Int
    public var id: String { "\(facet)=\(value)" }
}

/// Every way a library's own filter values can be typed, built from its records: full names,
/// the telling part of a name (Qantas, A380, 787), airport codes, and airline codes (SQ, QF).
public struct QueryVocabulary: Sendable {
    struct Entry: Sendable {
        var key: [String]
        var facet: String
        var title: String
        var value: String
        var count: Int
    }

    var entries: [Entry] = []

    /// The filters worth recognising in typed words: names, not moods or light.
    static let hintable: Set<String> = ["airlines", "aircraft", "seat_product", "cabin_class", "country", "airport", "region", "location", "camera"]

    public init(records: [ClipRecord], facets: [SearchFacet]) {
        for facet in facets where Self.hintable.contains(facet.id) {
            var counts: [String: Int] = [:]
            for record in records where record.classification != nil {
                for value in Set(facet.values(record)) { counts[value, default: 0] += 1 }
            }
            for (value, count) in counts {
                for key in Self.keys(value, facet: facet.id) {
                    entries.append(Entry(key: key, facet: facet.id, title: facet.title, value: value, count: count))
                }
            }
        }
    }

    /// The same, from a catalog's filed values (each value's classified clips counted from its bit set), without going
    /// through the records: a change to one clip makes it again in a moment.
    public init(catalog: SearchCatalog) {
        let state = catalog.state
        state.rw.read {
            for facet in state.facets where Self.hintable.contains(facet.id) {
                for (value, count) in state.classifiedCounts(facet.id) {
                    for key in Self.keys(value, facet: facet.id) {
                        entries.append(Entry(key: key, facet: facet.id, title: facet.title, value: value, count: count))
                    }
                }
            }
        }
    }

    /// Hints for the typed text, longest match first, then the most used. Values already chosen
    /// are left out.
    public func hints(_ text: String, chosen: [String: Set<String>] = [:], limit: Int = 8) -> [QueryHint] {
        let typed = ClipSearch.words(text)
        guard !typed.isEmpty else { return [] }
        var best: [String: QueryHint] = [:]
        for entry in entries where !(chosen[entry.facet]?.contains(entry.value) ?? false) {
            guard Self.contains(typed, entry.key) else { continue }
            let hint = QueryHint(facet: entry.facet, facetTitle: entry.title, value: entry.value, words: entry.key, count: entry.count)
            if let existing = best[hint.id], existing.words.count >= hint.words.count { continue }
            best[hint.id] = hint
        }
        return best.values.sorted {
            $0.words.count != $1.words.count ? $0.words.count > $1.words.count : $0.count != $1.count ? $0.count > $1.count : $0.value < $1.value
        }
        .prefix(limit).map { $0 }
    }

    /// The text with a hint's words taken out (the first time each appears), tidied.
    public static func removing(_ hint: QueryHint, from text: String) -> String {
        var words = ClipSearch.words(text)
        if let at = (0...max(0, words.count - hint.words.count)).first(where: { Array(words.dropFirst($0).prefix(hint.words.count)) == hint.words }),
           words.count >= hint.words.count {
            words.removeSubrange(at..<at + hint.words.count)
        }
        return words.joined(separator: " ")
    }

    static func contains(_ words: [String], _ key: [String]) -> Bool {
        guard !key.isEmpty, key.count <= words.count else { return false }
        return (0...(words.count - key.count)).contains { Array(words[$0..<$0 + key.count]) == key }
    }

    static let makers: Set<String> = ["airbus", "boeing", "embraer", "bombardier", "atr", "de", "havilland", "canada", "mcdonnell", "douglas",
                                      "comac", "sukhoi", "lockheed", "cessna", "family", "series"]
    static let generic: Set<String> = ["air", "airlines", "airline", "airways", "lines", "international", "aviation", "the", "of", "and", "express", "group"]

    /// Airline codes people type, to the name they stand for.
    static let airlineCodes: [String: String] = [
        "sq": "singapore airlines", "qf": "qantas", "ek": "emirates", "qr": "qatar airways", "ey": "etihad", "cx": "cathay pacific",
        "ba": "british airways", "lh": "lufthansa", "af": "air france", "kl": "klm", "nh": "all nippon", "ana": "all nippon", "jl": "japan airlines",
        "jal": "japan airlines", "ke": "korean air", "oz": "asiana", "tg": "thai airways", "mh": "malaysia airlines", "ga": "garuda",
        "nz": "air new zealand", "va": "virgin australia", "vs": "virgin atlantic", "ua": "united", "aa": "american airlines", "dl": "delta",
        "ai": "air india", "ci": "china airlines", "br": "eva air", "tk": "turkish airlines", "lx": "swiss", "ei": "aer lingus", "fr": "ryanair",
        "u2": "easyjet", "ak": "airasia", "d7": "airasia x", "3k": "jetstar asia", "jq": "jetstar", "tr": "scoot", "5j": "cebu pacific",
        "pr": "philippine airlines", "vn": "vietnam airlines", "ca": "air china", "mu": "china eastern", "cz": "china southern", "sv": "saudia",
        "wy": "oman air", "gf": "gulf air", "et": "ethiopian", "sa": "south african", "ac": "air canada", "la": "latam", "ib": "iberia", "ay": "finnair",
        "sk": "sas", "lo": "lot", "os": "austrian", "hu": "hainan", "ul": "srilankan", "pg": "bangkok airways", "fz": "flydubai", "6e": "indigo",
    ]

    /// The ways one value can be typed.
    static func keys(_ value: String, facet: String) -> [[String]] {
        var keys: Set<[String]> = []
        // "SIN · Singapore": each side on its own.
        for part in value.components(separatedBy: " · ") {
            let words = ClipSearch.words(part)
            if !words.isEmpty { keys.insert(words) }
        }
        let words = ClipSearch.words(value)
        switch facet {
        case "aircraft":
            // "Airbus A380-800" → a380-800, a380; "Boeing 787-9" → 787-9, 787, b787.
            let model = words.filter { !makers.contains($0) }
            if !model.isEmpty { keys.insert(model) }
            for word in model where word.contains(where: \.isNumber) {
                keys.insert([word])
                if let base = word.split(separator: "-").first.map(String.init), base != word { keys.insert([base]) }
                if words.contains("boeing"), word.first?.isNumber == true {
                    keys.insert(["b" + (word.split(separator: "-").first.map(String.init) ?? word)])
                }
            }
        case "airlines":
            // "Singapore Airlines" → singapore; "Air New Zealand" → new zealand; "Virgin Australia" → virgin.
            let telling = words.filter { !generic.contains($0) }
            if !telling.isEmpty, telling != words, telling.joined().count >= 3 { keys.insert(telling) }
            if let first = telling.first, first.count >= 4 { keys.insert([first]) }
            let lower = value.lowercased()
            for (code, name) in airlineCodes where lower.contains(name) { keys.insert([code]) }
        default:
            break
        }
        return Array(keys)
    }
}
