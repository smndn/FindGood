import Foundation

/// The shared list of names the shot index and the beats use (docs/SHOT_LANGUAGE.md §4): one spelling per
/// airline, aircraft type, organisation or person, with the aliases people and models use, the family a
/// type belongs to, related names (an aircraft's operators, an airline's former and later brands) and
/// liveries with their years. The AI picks names from it; a name it can't find is kept, marked new, and
/// joins a library's own additions. Airports come from FindGood's bundled list. Plain data, so it can move
/// to Good Junk with the channel identity work.
public struct ShotName: Codable, Equatable, Sendable {
    public var type: String
    public var name: String
    public var aliases: [String]
    /// The broader name this is a kind of: "Boeing 787-9" → "Boeing 787".
    public var parent: String?
    /// Names a search for this one should also reach, and the other way: operators, owners, brands it became.
    public var related: [String]
    /// Liveries and brand eras, with years.
    public var variants: [Variant]
    /// Added by the AI, not on the seed list.
    public var new: Bool?

    public struct Variant: Codable, Equatable, Sendable {
        public var name: String
        public var from: Int?
        public var to: Int?
        public init(_ name: String, from: Int? = nil, to: Int? = nil) { self.name = name; self.from = from; self.to = to }
    }

    public init(type: String, name: String, aliases: [String] = [], parent: String? = nil, related: [String] = [], variants: [Variant] = [], new: Bool? = nil) {
        self.type = type; self.name = name; self.aliases = aliases; self.parent = parent; self.related = related; self.variants = variants; self.new = new
    }
}

public struct ShotNames: Sendable {
    public private(set) var entries: [ShotName]
    private var byKey: [String: Int] = [:]
    /// Folded name → the entries that list it as related: an airline → the aircraft types it flew.
    private var relatedTo: [String: [String]] = [:]

    public init(_ entries: [ShotName]) {
        self.entries = []
        for entry in entries { add(entry) }
    }

    /// The seed list, plus `extra` (a library's own additions).
    public static func standard(adding extra: [ShotName] = []) -> ShotNames { ShotNames(seed + extra) }

    /// Lower case, letters and digits only: "Boeing 787-9" and "boeing 7879" meet.
    public static func fold(_ text: String) -> String {
        String(text.lowercased().folding(options: [.diacriticInsensitive], locale: nil).unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) })
    }

    private static func key(_ type: String, _ text: String) -> String { type + ":" + fold(text) }

    /// Adds `entry` unless its name is already known for its type.
    public mutating func add(_ entry: ShotName) {
        guard byKey[Self.key(entry.type, entry.name)] == nil else { return }
        entries.append(entry)
        let index = entries.count - 1
        for text in [entry.name] + entry.aliases where byKey[Self.key(entry.type, text)] == nil { byKey[Self.key(entry.type, text)] = index }
        for other in entry.related { relatedTo[Self.fold(other), default: []].append(entry.name) }
    }

    /// The entry a name or alias stands for.
    public func entry(_ type: String, _ text: String) -> ShotName? { byKey[Self.key(type, text)].map { entries[$0] } }

    /// The canonical spelling of `text`, and whether the list knew it.
    public func canonical(_ type: String, _ text: String) -> (name: String, known: Bool) {
        if let entry = entry(type, text) { return (entry.name, true) }
        // "Qantas Boeing 787-9", "787 Dreamliner": the entry whose name or alias found inside it is longest, so
        // "737-800" beats the "737-8" inside it.
        let folded = Self.fold(text)
        var best: (name: String, length: Int)?
        for entry in entries where entry.type == type {
            for key in ([entry.name] + entry.aliases).map(Self.fold) where key.count >= 4 && key.count > (best?.length ?? 0) && folded.contains(key) {
                best = (entry.name, key.count)
            }
        }
        if let best { return (best.name, true) }
        return (text.trimmingCharacters(in: .whitespacesAndNewlines), false)
    }

    /// The name and every broader name it belongs to: "Boeing 787-9", "Boeing 787".
    public func lineage(_ type: String, _ name: String) -> [String] {
        var out: [String] = [], current: String? = name
        while let n = current, !out.contains(n), out.count < 6 {
            out.append(n)
            current = entry(type, n)?.parent
        }
        return out
    }

    /// Whether a shot showing `shown` answers a beat asking for `asked`: the same, or a kind of it.
    public func answers(asked: String, shown: String, type: String) -> Bool {
        let askedName = canonical(type, asked).name
        return lineage(type, canonical(type, shown).name).contains { Self.fold($0) == Self.fold(askedName) }
    }

    /// Words a search should find a subject by: its names, aliases, broader names and related names.
    public func searchWords(type: String, name: String) -> [String] {
        var words: [String] = []
        for n in lineage(type, name) {
            words.append(n)
            if let e = entry(type, n) { words += e.aliases + e.related }
        }
        // Related the other way: an airline finds the aircraft types it flew.
        words += relatedTo[Self.fold(name)] ?? []
        var seen = Set<String>()
        return words.filter { seen.insert(Self.fold($0)).inserted }
    }

    /// Names of `type`, one per line, for a prompt: "Air India (liveries: Maharaja to 2023, 2023 livery from 2023)".
    public func promptList(_ type: String) -> String {
        entries.filter { $0.type == type }.map { e in
            let liveries = e.variants.map { v in
                v.name + (v.from.map { " from \($0)" } ?? "") + (v.to.map { " to \($0)" } ?? "")
            }
            return e.name + (liveries.isEmpty ? "" : " (liveries: " + liveries.joined(separator: "; ") + ")")
        }.joined(separator: "\n")
    }
}

// MARK: Seed

extension ShotNames {
    private static func airline(_ name: String, _ aliases: [String] = [], related: [String] = [], liveries: [ShotName.Variant] = []) -> ShotName {
        ShotName(type: "airline", name: name, aliases: aliases, related: related, variants: liveries)
    }
    private static func aircraft(_ name: String, _ aliases: [String] = [], parent: String? = nil, related: [String] = []) -> ShotName {
        ShotName(type: "aircraft", name: name, aliases: aliases, parent: parent, related: related)
    }
    private static func org(_ name: String, _ aliases: [String] = [], related: [String] = []) -> ShotName {
        ShotName(type: "organisation", name: name, aliases: aliases, related: related)
    }

    /// Airlines and aircraft the channel covers most, and the history its videos keep returning to.
    public static let seed: [ShotName] = [
        // India
        airline("Air India", ["AI", "Air-India", "Air India International"], related: ["Tata Group", "Tata Airlines", "Vistara", "Air India Express", "Indian Airlines"],
                liveries: [.init("Maharaja red and white with the sunburst (Konark) tail", to: 2023), .init("2023 livery: red, aubergine and gold, 'The Vista' tail", from: 2023)]),
        airline("Tata Airlines", ["Tata Air Lines", "Tata Air Mail"], related: ["Air India", "Tata Group"]),
        airline("Air India Express", ["AIX", "Air India Express Connect"], related: ["Air India", "AIX Connect", "AirAsia India"],
                liveries: [.init("white with a coloured tail", to: 2023), .init("2023 livery: orange and turquoise", from: 2023)]),
        airline("AIX Connect", ["AirAsia India", "Air Asia India"], related: ["Air India Express", "AirAsia"]),
        airline("Indian Airlines", ["IC"], related: ["Air India"]),
        airline("Vistara", ["UK", "Tata SIA Airlines"], related: ["Air India", "Singapore Airlines", "Tata Group"]),
        airline("IndiGo", ["6E", "Indigo"]),
        airline("SpiceJet", ["SG"]),
        airline("Akasa Air", ["QP", "Akasa"]),
        airline("Jet Airways", ["9W"]),
        airline("Kingfisher Airlines", ["Kingfisher"]),
        // Australia and New Zealand
        airline("Qantas", ["QF", "Qantas Airways", "Qantas Empire Airways"], related: ["Jetstar", "QantasLink"],
                liveries: [.init("Spirit of Australia (flying kangaroo)", from: 2007)]),
        airline("QantasLink"), airline("Jetstar", ["JQ", "Jetstar Airways"], related: ["Qantas"]),
        airline("Virgin Australia", ["VA", "Virgin Blue"]), airline("Rex", ["ZL", "Regional Express"]), airline("Bonza"),
        airline("Ansett", ["Ansett Australia"]), airline("Air New Zealand", ["NZ", "Air NZ"]),
        // Asia
        airline("Singapore Airlines", ["SQ", "SIA"], related: ["Scoot", "Vistara"]), airline("Scoot", ["TR"], related: ["Singapore Airlines"]),
        airline("Cathay Pacific", ["CX", "Cathay"]), airline("Malaysia Airlines", ["MH", "MAS"]), airline("Thai Airways", ["TG", "Thai"]),
        airline("Garuda Indonesia", ["GA", "Garuda"]), airline("AirAsia", ["AK", "Air Asia"], related: ["AIX Connect"]),
        airline("Vietnam Airlines", ["VN"]), airline("Philippine Airlines", ["PR"]), airline("Korean Air", ["KE"]),
        airline("Asiana Airlines", ["OZ"]), airline("All Nippon Airways", ["ANA", "NH"]), airline("Japan Airlines", ["JAL", "JL"]),
        airline("China Airlines", ["CI"]), airline("EVA Air", ["BR"]), airline("Air China", ["CA"]), airline("China Eastern", ["MU"]),
        airline("China Southern", ["CZ"]), airline("SriLankan Airlines", ["UL"]), airline("Biman Bangladesh Airlines", ["BG", "Biman"]),
        airline("PIA", ["Pakistan International Airlines", "PK"]),
        // Middle East
        airline("Emirates", ["EK"]), airline("Qatar Airways", ["QR"]), airline("Etihad Airways", ["EY", "Etihad"]),
        airline("Saudia", ["SV", "Saudi Arabian Airlines"]), airline("Oman Air", ["WY"]), airline("Gulf Air", ["GF"]),
        airline("Flydubai", ["FZ"]), airline("Turkish Airlines", ["TK"]), airline("El Al", ["LY"]),
        // Europe
        airline("British Airways", ["BA"], related: ["BOAC", "BEA", "Imperial Airways"]),
        airline("BOAC", ["British Overseas Airways Corporation"], related: ["British Airways", "Imperial Airways"]),
        airline("Imperial Airways", related: ["BOAC", "British Airways", "Qantas"]), airline("BEA", ["British European Airways"], related: ["British Airways"]),
        airline("Virgin Atlantic", ["VS"]), airline("easyJet", ["U2", "EasyJet"]), airline("Ryanair", ["FR"]),
        airline("Aer Lingus", ["EI"]), airline("Lufthansa", ["LH"]), airline("Air France", ["AF"]), airline("KLM", ["KL", "KLM Royal Dutch Airlines"]),
        airline("Swiss", ["LX", "Swiss International Air Lines", "Swissair"]), airline("Iberia", ["IB"]), airline("ITA Airways", ["AZ", "Alitalia"]),
        airline("SAS", ["SK", "Scandinavian Airlines"]), airline("Finnair", ["AY"]), airline("Aeroflot", ["SU"]), airline("TAP Air Portugal", ["TP", "TAP"]),
        airline("Wizz Air", ["W6"]), airline("Norwegian", ["DY", "Norwegian Air Shuttle"]),
        // Americas
        airline("Pan Am", ["Pan American World Airways", "Pan American Airways", "Pan American"], related: ["Boeing 314 Clipper", "Boeing 707", "Boeing 747"]),
        airline("TWA", ["Trans World Airlines"]), airline("United Airlines", ["UA", "United"]), airline("American Airlines", ["AA", "American"]),
        airline("Delta Air Lines", ["DL", "Delta"]), airline("Southwest Airlines", ["WN", "Southwest"]), airline("Alaska Airlines", ["AS"]),
        airline("JetBlue", ["B6"]), airline("Air Canada", ["AC"]), airline("WestJet", ["WS"]), airline("LATAM", ["LA", "LAN", "TAM"]),
        airline("Avianca", ["AV"]), airline("Aeromexico", ["AM"]), airline("Copa Airlines", ["CM", "Copa"]),
        // Africa
        airline("Ethiopian Airlines", ["ET"]), airline("Kenya Airways", ["KQ"]), airline("South African Airways", ["SA", "SAA"]),
        airline("EgyptAir", ["MS"]), airline("Royal Air Maroc", ["AT"]),

        // Aircraft: Boeing
        aircraft("Boeing 314 Clipper", ["Boeing 314", "Yankee Clipper", "flying boat Clipper"], related: ["Pan Am", "BOAC"]),
        aircraft("Boeing 707", ["707"], related: ["Pan Am", "Air India", "Qantas"]), aircraft("Boeing 720", ["720"], parent: "Boeing 707"),
        aircraft("Boeing 727", ["727"]),
        aircraft("Boeing 737", ["737"]), aircraft("Boeing 737 Classic", ["737-300", "737-400", "737-500"], parent: "Boeing 737"),
        aircraft("Boeing 737 NG", ["737-700", "737-800", "737-900", "Boeing 737-800"], parent: "Boeing 737"),
        aircraft("Boeing 737 MAX", ["737 MAX"], parent: "Boeing 737"),
        aircraft("Boeing 737 MAX 8", ["737-8", "Boeing 737-8", "737 MAX 8"], parent: "Boeing 737 MAX"),
        aircraft("Boeing 737 MAX 9", ["737-9", "Boeing 737-9"], parent: "Boeing 737 MAX"),
        aircraft("Boeing 747", ["747", "Jumbo Jet", "jumbo"], related: ["Pan Am", "Qantas", "Air India"]),
        aircraft("Boeing 747-400", ["747-400"], parent: "Boeing 747"), aircraft("Boeing 747-8", ["747-8", "747-8I"], parent: "Boeing 747"),
        aircraft("Boeing 757", ["757"]), aircraft("Boeing 767", ["767"]),
        aircraft("Boeing 777", ["777", "Triple Seven"]), aircraft("Boeing 777-200", ["777-200", "777-200LR", "777-200ER"], parent: "Boeing 777"),
        aircraft("Boeing 777-300ER", ["777-300ER", "77W", "777-300"], parent: "Boeing 777"), aircraft("Boeing 777-9", ["777X", "777-9"], parent: "Boeing 777"),
        aircraft("Boeing 787", ["787", "Dreamliner", "Boeing 787 Dreamliner"]),
        aircraft("Boeing 787-8", ["787-8"], parent: "Boeing 787"), aircraft("Boeing 787-9", ["787-9"], parent: "Boeing 787"),
        aircraft("Boeing 787-10", ["787-10"], parent: "Boeing 787"),
        // Airbus
        aircraft("Airbus A220", ["A220", "Bombardier CSeries"]), aircraft("Airbus A300", ["A300"]), aircraft("Airbus A310", ["A310"]),
        aircraft("Airbus A320 family", ["A320 family", "A320-family", "Airbus narrowbody"]),
        aircraft("Airbus A319", ["A319"], parent: "Airbus A320 family"), aircraft("Airbus A320", ["A320", "A320ceo"], parent: "Airbus A320 family"),
        aircraft("Airbus A320neo", ["A320neo", "A320 neo"], parent: "Airbus A320 family"), aircraft("Airbus A321", ["A321", "A321ceo"], parent: "Airbus A320 family"),
        aircraft("Airbus A321neo", ["A321neo", "A321LR", "A321XLR"], parent: "Airbus A320 family"),
        aircraft("Airbus A330", ["A330"]), aircraft("Airbus A330-200", ["A330-200"], parent: "Airbus A330"),
        aircraft("Airbus A330-300", ["A330-300"], parent: "Airbus A330"), aircraft("Airbus A330neo", ["A330-900", "A330neo"], parent: "Airbus A330"),
        aircraft("Airbus A340", ["A340"]), aircraft("Airbus A350", ["A350", "A350 XWB"]),
        aircraft("Airbus A350-900", ["A350-900"], parent: "Airbus A350"), aircraft("Airbus A350-1000", ["A350-1000"], parent: "Airbus A350"),
        aircraft("Airbus A380", ["A380", "superjumbo"]),
        // Others and history
        aircraft("Concorde", related: ["British Airways", "Air France"]), aircraft("Douglas DC-3", ["DC-3", "Dakota", "C-47"]),
        aircraft("Douglas DC-8", ["DC-8"]), aircraft("McDonnell Douglas DC-10", ["DC-10"]), aircraft("McDonnell Douglas MD-11", ["MD-11"]),
        aircraft("Lockheed Constellation", ["Constellation", "Super Constellation", "L-1049"], related: ["Air India", "TWA", "Qantas"]),
        aircraft("Lockheed L-1011 TriStar", ["TriStar", "L-1011"]), aircraft("de Havilland Comet", ["Comet"], related: ["BOAC"]),
        aircraft("Short Empire flying boat", ["Short Empire", "C-class flying boat"], related: ["Imperial Airways", "Qantas"]),
        aircraft("Armstrong Whitworth Atalanta", ["Atalanta"], related: ["Imperial Airways"]),
        aircraft("Handley Page H.P.42", ["HP42", "H.P.42"], related: ["Imperial Airways"]),
        aircraft("de Havilland Puss Moth", ["Puss Moth"], related: ["Tata Airlines"]),
        aircraft("Vickers Viscount", ["Viscount"]), aircraft("ATR 72", ["ATR"]), aircraft("De Havilland Canada Dash 8", ["Dash 8", "Q400"]),
        aircraft("Embraer E-Jet", ["E175", "E190", "E195", "Embraer"]), aircraft("Saab 340", ["Saab 340"]),
        aircraft("Cessna 172", ["Cessna 172", "Skyhawk"]), aircraft("Cessna 182", ["Cessna 182", "Skylane"]),
        aircraft("COMAC C919", ["C919"]),

        org("Tata Group", ["Tata", "Tata Sons"], related: ["Air India", "Tata Airlines", "Vistara"]),
        org("Boeing"), org("Airbus"), org("Star Alliance", related: ["Air India", "Singapore Airlines", "Lufthansa", "United Airlines", "Air New Zealand"]),
        org("oneworld", related: ["Qantas", "British Airways", "Cathay Pacific", "American Airlines"]), org("SkyTeam", related: ["Delta Air Lines", "Air France", "KLM"]),
    ]
}
