import Foundation

/// Where a clip was: an airport when one is known, else a city, always a country and a
/// travel region, and where that came from.
public struct Place: Codable, Equatable, Hashable, Sendable {
    public enum Source: String, Codable, Sendable {
        /// The camera's GPS, matched to the nearest airport or city.
        case gps
        /// An airport the AI saw in the frames (signage, a known terminal).
        case ai
        /// An airport code in the folder names (`BOM-KUL-ADL`): the trip, not proof of this shot.
        case route
    }
    public var airport: String?
    public var city: String
    public var country: String
    public var countryName: String
    public var region: String
    public var source: Source
}

/// The bundled airport and country list (`PlaceData`, from OurAirports and UN M49): IATA
/// codes to places, coordinates to the nearest airport, countries to travel regions.
public enum PlaceBook {
    public struct Airport: Sendable {
        public var code: String
        public var name: String
        public var city: String
        public var country: String
        public var latitude: Double
        public var longitude: Double
        /// L, M or S.
        public var size: Character
    }

    public struct Country: Sendable {
        public var code: String
        public var name: String
        public var region: String
    }

    public static let airports: [String: Airport] = {
        var found: [String: Airport] = [:]
        for line in PlaceData.airports.split(separator: "\n") {
            let f = line.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
            guard f.count == 7, let lat = Double(f[4]), let lon = Double(f[5]) else { continue }
            found[f[0]] = Airport(code: f[0], name: f[1], city: f[2], country: f[3], latitude: lat, longitude: lon, size: f[6].first ?? "S")
        }
        return found
    }()

    public static let countries: [String: Country] = {
        var found: [String: Country] = [:]
        for line in PlaceData.countries.split(separator: "\n") {
            let f = line.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
            guard f.count == 3 else { continue }
            found[f[0]] = Country(code: f[0], name: f[1], region: f[2])
        }
        return found
    }()

    public static func airport(_ code: String) -> Airport? { airports[code.uppercased()] }
    public static func country(_ code: String) -> Country? { countries[code.uppercased()] }

    public static func place(airport code: String, source: Place.Source) -> Place? {
        guard let airport = airport(code) else { return nil }
        let country = country(airport.country)
        return Place(airport: airport.code, city: airport.city, country: airport.country, countryName: country?.name ?? airport.country,
                     region: country?.region ?? "Other", source: source)
    }

    static let months: Set<String> = ["JAN", "FEB", "MAR", "APR", "MAY", "JUN", "JUL", "AUG", "SEP", "OCT", "NOV", "DEC"]

    /// The AI's "City, CC": the city as written, the country and region from the code. Nil
    /// when the code is not a country.
    public static func place(location: String) -> Place? {
        let parts = location.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        guard parts.count >= 2, let country = country(parts.last!), !parts[0].isEmpty else { return nil }
        return Place(airport: nil, city: parts.dropLast().joined(separator: ", "), country: country.code, countryName: country.name,
                     region: country.region, source: .ai)
    }

    /// IATA codes in folder names: `BOM-KUL-ADL` gives BOM, KUL and ADL. Only three-letter
    /// all-capital words that are real airports count, so `OSMO3` never does, and month names
    /// never do: `JUL-26` is July, not Juliaca.
    public static func routeAirports(_ folders: [String]) -> [String] {
        var codes: [String] = []
        for folder in folders {
            for word in folder.split(whereSeparator: { !$0.isLetter }) where word.count == 3 && word == word.uppercased() && !months.contains(String(word)) {
                let code = String(word)
                if airports[code] != nil, !codes.contains(code) { codes.append(code) }
            }
        }
        return codes
    }

    /// The nearest airport to a GPS fix, preferring big ones. Within 8 km it is "at" that
    /// airport (big ones sprawl); further out the place is that airport's city and country.
    public static func place(latitude: Double, longitude: Double) -> Place? {
        var best: (Airport, Double)?
        for airport in airports.values {
            let km = distanceKm(latitude, longitude, airport.latitude, airport.longitude)
            // A large airport a little further away beats a small strip next door.
            let weighted = km * (airport.size == "L" ? 0.7 : airport.size == "M" ? 0.85 : 1)
            if best == nil || weighted < best!.1 { best = (airport, weighted) }
        }
        guard let (airport, _) = best else { return nil }
        let km = distanceKm(latitude, longitude, airport.latitude, airport.longitude)
        guard km < 150 else { return nil }
        let country = country(airport.country)
        return Place(airport: km < 8 ? airport.code : nil, city: airport.city, country: airport.country,
                     countryName: country?.name ?? airport.country, region: country?.region ?? "Other", source: .gps)
    }

    static func distanceKm(_ lat1: Double, _ lon1: Double, _ lat2: Double, _ lon2: Double) -> Double {
        let r = Double.pi / 180
        let a = sin((lat2 - lat1) * r / 2), b = sin((lon2 - lon1) * r / 2)
        let h = a * a + cos(lat1 * r) * cos(lat2 * r) * b * b
        return 2 * 6371 * asin(min(1, sqrt(h)))
    }
}

