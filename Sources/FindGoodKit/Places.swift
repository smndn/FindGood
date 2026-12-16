import Foundation
import CutGoodShots

extension ClipRecord {
    /// Every place this clip can be filed under, best evidence first: GPS, then airports the
    /// AI saw, then the route in the folders. Filters match any of them.
    public var places: [Place] {
        var found: [Place] = []
        if let gps = facts?.gpsPlace { found.append(gps) }
        for code in classification?.facets["airports"] ?? [] {
            if let place = PlaceBook.place(airport: code, source: .ai), !found.contains(where: { $0.airport == place.airport }) { found.append(place) }
        }
        for value in classification?.facets["location"] ?? [] {
            if let place = PlaceBook.place(location: value), !found.contains(where: { $0.city == place.city && $0.country == place.country }) {
                found.append(place)
            }
        }
        if found.isEmpty {
            for code in facts?.routeAirports ?? [] { if let place = PlaceBook.place(airport: code, source: .route) { found.append(place) } }
        }
        return found
    }
}
