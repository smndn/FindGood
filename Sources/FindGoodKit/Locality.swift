import Foundation
import CutGoodCore

// Where a beat's story happened, so it is searched there too (Simon, 2026-10-17: "the search is defined by what the
// content is. So, if it's about Singapore Airlines, then we should be looking for Singaporean… if we're searching a
// Japanese airline, then it should be searching in Japanese, for Japanese sources"). No list of sources to search: the
// finder is told the countries, and searches their own media in their own languages; CutGood's research writes some of
// its searches in the local language too, and FindGood runs those itself.
public enum Locality {
    /// The most countries said for a beat.
    public static let countriesPerBeat = 2

    /// A beat's countries, most likely first: its research's (`Beat.Research.countries`), then those its words name
    /// (country names, and the cities of big airports when only one country has such a city).
    public static func countries(_ beat: Beat) -> [String] {
        var out: [String] = []
        for code in beat.research?.countries ?? [] where PlaceBook.country(code) != nil && !out.contains(code.uppercased()) {
            out.append(code.uppercased())
        }
        let text = ([beat.subject?.name ?? "", beat.see] + beat.match + [beat.words]).joined(separator: " ")
        for code in named(in: text) where !out.contains(code) { out.append(code) }
        return Array(out.prefix(countriesPerBeat))
    }

    /// The finder's line for a beat: "  where: Japan (also search in its language and towards its broadcasters)". Nil when
    /// no country is known.
    public static func line(_ beat: Beat, indent: String = "  ") -> String? {
        let names = countries(beat).compactMap { PlaceBook.country($0)?.name }
        guard !names.isEmpty else { return nil }
        let also = names.count == 1 ? "in its language and towards its broadcasters" : "in their languages and towards their broadcasters"
        return "\(indent)where: \(names.joined(separator: ", ")) (also search \(also))"
    }

    /// Countries a text names, in the order it names them.
    static func named(in text: String) -> [String] {
        let words = text.lowercased() as NSString
        var hits: [(at: Int, code: String)] = []
        for (pattern, code) in places {
            let found = pattern.rangeOfFirstMatch(in: words as String, range: NSRange(location: 0, length: words.length))
            if found.location != NSNotFound { hits.append((found.location, code)) }
        }
        var seen = Set<String>()
        return hits.sorted { $0.at < $1.at }.map(\.code).filter { seen.insert($0).inserted }
    }

    /// Whole-word patterns for country names and the cities of big airports, each with its country. A city that big
    /// airports in two countries share is left out.
    static let places: [(pattern: NSRegularExpression, code: String)] = {
        var byName: [String: Set<String>] = [:]
        for country in PlaceBook.countries.values { byName[country.name.lowercased(), default: []].insert(country.code) }
        var cities: [String: Set<String>] = [:]
        for airport in PlaceBook.airports.values where airport.size == "L" && airport.city.count > 3 {
            cities[airport.city.lowercased(), default: []].insert(airport.country)
        }
        for (city, codes) in cities where codes.count == 1 && byName[city] == nil { byName[city] = codes }
        return byName.sorted { $0.key < $1.key }.compactMap { name, codes in
            guard codes.count == 1, let code = codes.first,
                  let pattern = try? NSRegularExpression(pattern: #"\b"# + NSRegularExpression.escapedPattern(for: name) + #"\b"#) else { return nil }
            return (pattern, code)
        }
    }()
}
