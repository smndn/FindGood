import Foundation

/// Each route's public address on the web, as last seen from this Mac. Routes that leave by the same address are one
/// way out as far as a site can tell (the Studio and the warehouse share the office's line), so they count as one: a
/// rest on one rests the others, and after one fails the next tried is a different address.
public struct RouteExits: Codable, Equatable, Sendable {
    /// A route's id (`Route.exitKey`) → its public IP.
    public var ips: [String: String] = [:]
    public var checked: Date = .distantPast
    /// What the network looked like then (`RouteExitWatcher`'s fingerprint); a change means checking again.
    public var network: String?

    public init(ips: [String: String] = [:], checked: Date = .distantPast, network: String? = nil) {
        self.ips = ips; self.checked = checked; self.network = network
    }

    /// From a check of the routes: the ones that answered.
    public init(_ statuses: [DownloadRouteStatus], checked: Date = Date(), network: String? = nil) {
        self.init(checked: checked, network: network)
        for status in statuses { if let ip = status.ip { ips[status.route.exitKey] = ip } }
    }

    public func exit(of route: Route) -> String? { ips[route.exitKey] }

    public func sameExit(_ a: Route, _ b: Route) -> Bool {
        guard let left = exit(of: a), let right = exit(of: b) else { return false }
        return left == right
    }

    /// The gate keys for the same site on the other routes with this key's exit: `youtube.com via Warehouse` →
    /// `youtube.com` when the warehouse and this Mac share an address.
    public func siblings(ofKey key: String) -> [String] {
        guard !key.hasPrefix(Route.downPrefix) else { return [] }
        let site = HostGate.site(ofKey: key), suffix = String(key.dropFirst(site.count))
        guard let ip = ips[suffix] else { return [] }
        return ips.filter { $0.value == ip && $0.key != suffix }.keys.sorted().map { site + $0 }
    }

    /// The routes in order, those sharing an exit together under the first of them.
    public func groups(_ routes: [Route]) -> [[Route]] {
        var groups: [[Route]] = []
        for route in routes {
            if let index = groups.firstIndex(where: { sameExit($0[0], route) }) { groups[index].append(route) } else { groups.append([route]) }
        }
        return groups
    }

    /// Whether to look again: soon after the network changes (a minute apart at most), else every few hours.
    public func due(network now: String?, at date: Date = Date(), settle: TimeInterval = 60, every: TimeInterval = 6 * 3600) -> Bool {
        let age = date.timeIntervalSince(checked)
        if now != network { return age >= settle }
        return age >= every
    }

    // MARK: On disk

    public static var file: URL { SharedDownloadState.folder.appendingPathComponent("exits.json") }

    public static func load(_ file: URL = file) -> RouteExits {
        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
        return (try? Data(contentsOf: file)).flatMap { try? decoder.decode(RouteExits.self, from: $0) } ?? RouteExits()
    }

    public func save(_ file: URL = file) {
        guard let lock = try? FileLease.exclusive(file.appendingPathExtension("lock")) else { return }
        defer { lock.release() }
        let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? encoder.encode(self).write(to: file, options: .atomic)
    }
}

extension Route {
    /// What follows the site in this route's gate keys: nothing for this Mac, ` via <name>` for the rest.
    public var exitKey: String { key("") }
}
