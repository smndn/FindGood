import Foundation
import CryptoKit

/// The part of the prompt the creator writes: what the footage is about, and the facets the
/// AI fills for every clip (airline, aircraft, cabin…), which become the app's filters.
/// FindGood's own rules (tiers, length, shots, the core fields) stay fixed around it. Stored
/// in the library as `.findgood/brief.json` and editable before a run.
public struct Brief: Codable, Equatable, Sendable {
    public static let currentVersion = 3

    public var version: Int
    public var name: String
    public var text: String
    public var facets: [Facet]

    /// One list the AI fills per clip and a filter in the app.
    public struct Facet: Codable, Equatable, Sendable {
        /// snake_case: `cabin_class`.
        public var key: String
        /// As the filter is labelled: "Cabin class".
        public var title: String
        /// What goes in it, as the AI is told.
        public var hint: String
        /// The only answers allowed, or nil for free text (with the naming rule in `hint`).
        public var values: [String]?

        public init(_ key: String, _ title: String, _ hint: String, values: [String]? = nil) {
            self.key = key; self.title = title; self.hint = hint; self.values = values
        }
    }

    public init(name: String, text: String, facets: [Facet]) {
        version = Self.currentVersion; self.name = name; self.text = text; self.facets = facets
    }

    /// Changes whenever anything the model is told changes, so older answers can be re-asked.
    public var id: String {
        let facets = self.facets.map { "\($0.key)=\($0.hint)=\($0.values?.joined(separator: ",") ?? "")" }.joined(separator: "\n")
        let digest = SHA256.hash(data: Data("\(version)\n\(name)\n\(text)\n\(facets)".utf8))
        return digest.prefix(6).map { String(format: "%02x", $0) }.joined()
    }

    public static let aviation = Brief(
        name: "Aviation & travel",
        text: """
        Flight Formula is an aviation and travel YouTube channel: airline seat reviews, airports, lounges and routes, \
        mostly business and first class. Folders are usually MONTH-YY / route as IATA codes (BOM-KUL-ADL is Mumbai → Kuala \
        Lumpur → Adelaide) / camera.
        Name airlines from livery, and aircraft as precisely as the frames allow. Read registrations, flight numbers, gate \
        numbers and signage exactly. Name the cabin class for any cabin or seat shot.
        Valuable B-roll: aircraft on the ground and in the air, aprons, runways, takeoffs and landings, wing and window views, \
        cabins, seats, meals and drinks, amenity kits, lounges, terminals, and city or landscape arrivals.
        """,
        facets: [
            .init("airlines", "Airline", "airlines from livery or signage, in their usual English name: Qatar Airways, IndiGo, Malaysia Airlines"),
            .init("aircraft", "Aircraft",
                  "maker and model as precisely as visible: Boeing 787-9, Airbus A350-1000, Airbus A320neo. When the variant is unclear, the family: Airbus A320 family, Boeing 777"),
            .init("registrations", "Registration", "aircraft registrations exactly as painted: VH-ZNJ, B-325F, 9M-MAB"),
            .init("airports", "Airport",
                  "IATA codes, only when the shot is at or just around that airport (apron, terminal, taxi, takeoff, landing) and signage, GPS or the route shows which. A cruise shot has none"),
            .init("location", "Location",
                  "the town or city on the ground, as 'City, CC' with the two-letter country code: 'Bandar Seri Begawan, BN', 'Mumbai, IN'. From landmarks, signage, the airport, or the route and flight phase (a takeoff from CGK is over Jakarta). Empty in cruise unless the ground below is identifiable"),
            .init("cabin_class", "Cabin class", "the cabin shown, for any cabin or seat shot", values: ["first", "business", "premium-economy", "economy"]),
            .init("seat_product", "Seat product",
                  "the seat's product name, only when clearly recognisable: Qsuite, Allegris, Business Studio, The Room, Club Suite, Polaris, Apartment. Empty rather than a guess"),
            .init("flight_phase", "Flight phase", "where in the journey the clip is",
                  values: ["check-in", "lounge", "boarding", "taxi", "takeoff", "climb", "cruise", "descent", "landing", "deplaning", "not-flying"]),
            .init("setting", "Setting", "where the camera is",
                  values: ["terminal", "lounge", "apron", "runway", "aircraft-exterior", "cabin", "seat", "galley", "window-view", "in-flight-exterior",
                           "city", "landscape", "hotel", "food", "transport", "other"]),
            .init("visible_text", "Visible text", "other legible signage, flight numbers, gates, screens"),
            Brief.namedPeople
        ])

    /// Named people: so a person found once (Bill Franke at a press conference) is found locally next time.
    public static let namedPeople = Facet("named_people", "Named people",
        "people who can be named: from the title, a caption or lower-third, or plainly recognisable, in their usual English name: Alan Joyce, Bill Franke. Empty rather than a guess")

    /// This brief with the named-people facet, for found footage. A library's saved brief from
    /// before the facet keeps its id (and its records stay current); only the question gains it.
    public var withNamedPeople: Brief {
        guard !facets.contains(where: { $0.key == Self.namedPeople.key }) else { return self }
        var brief = self
        brief.facets.append(Self.namedPeople)
        return brief
    }

    public static func load(_ url: URL) throws -> Brief {
        try JSONDecoder().decode(Brief.self, from: Data(contentsOf: url))
    }

    public func save(_ url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try FileIO.writeAtomically(try encoder.encode(self), to: url)
    }
}
