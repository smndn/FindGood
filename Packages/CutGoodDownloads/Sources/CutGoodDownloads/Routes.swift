import Foundation
import Network
import Darwin

/// A way out to the web: straight from this Mac, or through a proxy (the warehouse over
/// Tailscale, the iPhone’s Personal Hotspot over USB, a paid ISP
/// proxy). Everything FindGood asks of a site goes out one route: yt-dlp's requests and its own
/// (pages, pictures, the Moving Image Archive). This Mac goes first, then the routes in the order
/// they're listed; when a site makes a route rest, its requests move to the next.
public struct Route: Codable, Equatable, Hashable, Sendable {
    public var name: String
    /// `socks5h://warehouse:1080`, `http://user:pass@host:port`; nil for this Mac's own connection.
    public var proxy: String?
    /// A USB route resolves the current interface each time; addresses are never persisted.
    public var usb: Bool?
    /// Another of your Macs shared through your CutGood account: its machine id. Its sign-in is kept in the Keychain
    /// and put in `proxy` only in memory.
    public var shared: String?

    public init(name: String, proxy: String?) { self.name = name; self.proxy = proxy }

    public static var iPhone: Route { var route = Route(name: "Simon’s iPhone (USB)", proxy: nil); route.usb = true; return route }
    public var isDirect: Bool { proxy == nil && usb != true }

    public static let home = Route(name: "this Mac", proxy: nil)

    /// A proxy address as a route, named as given or else by its host: `socks5h://100.1.2.3:1080` → "100.1.2.3".
    public init?(proxy text: String, name: String? = nil) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let parts = URLComponents(string: trimmed), let scheme = parts.scheme?.lowercased(),
              ["http", "https", "socks5", "socks5h", "socks4"].contains(scheme), let host = parts.host, !host.isEmpty else { return nil }
        let named = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        self.init(name: named.isEmpty ? host : named, proxy: trimmed)
    }

    /// The gate's name for a site on this route: the site alone for this Mac.
    public func key(_ site: String) -> String { isDirect ? site : "\(site) via \(name)" }

    /// The gate's name for the route itself, rested when it can't be reached at all.
    public var downKey: String { Self.downPrefix + name }
    static let downPrefix = "route: "

    /// The gate key is this route's: a site on it, or the route itself put away.
    public func owns(_ key: String) -> Bool {
        if key == downKey { return true }
        if isDirect { return !key.contains(" via ") && !key.hasPrefix(Self.downPrefix) }
        return key.hasSuffix(" via \(name)")
    }

    /// The proxy's host and port (the scheme's usual port when none is given), and any sign-in.
    struct Endpoint: Equatable {
        var socks: Bool
        var socks4: Bool
        var host: String
        var port: Int
        var user: String?
        var password: String?
    }

    var endpoint: Endpoint? {
        guard let proxy, let parts = URLComponents(string: proxy), let scheme = parts.scheme?.lowercased(), let host = parts.host else { return nil }
        let socks = scheme.hasPrefix("socks")
        return Endpoint(socks: socks, socks4: scheme == "socks4", host: host, port: parts.port ?? (socks ? 1080 : scheme == "https" ? 443 : 8080),
                        user: parts.user?.removingPercentEncoding, password: parts.password?.removingPercentEncoding)
    }

    /// For FindGood's own requests on this route: the shared session for this Mac, one of its own per proxy.
    public var session: URLSession {
        if usb == true { return USBURLProtocol.session }
        guard let proxy, let endpoint else { return .shared }
        return Self.sessions.session(proxy) {
            let configuration = URLSessionConfiguration.default
            configuration.connectionProxyDictionary = Self.proxyDictionary(endpoint)
            if !endpoint.socks, let user = endpoint.user {
                let login = Data("\(user):\(endpoint.password ?? "")".utf8).base64EncodedString()
                configuration.httpAdditionalHeaders = ["Proxy-Authorization": "Basic \(login)"]
            }
            return URLSession(configuration: configuration)
        }
    }

    static func proxyDictionary(_ endpoint: Endpoint) -> [AnyHashable: Any] {
        if endpoint.socks {
            var dictionary: [AnyHashable: Any] = [kCFNetworkProxiesSOCKSEnable as String: 1, kCFNetworkProxiesSOCKSProxy as String: endpoint.host,
                                                  kCFNetworkProxiesSOCKSPort as String: endpoint.port]
            if endpoint.socks4 { dictionary[kCFStreamPropertySOCKSVersion as String] = kCFStreamSocketSOCKSVersion4 as String }
            if let user = endpoint.user {
                dictionary[kCFStreamPropertySOCKSUser as String] = user
                dictionary[kCFStreamPropertySOCKSPassword as String] = endpoint.password ?? ""
            }
            return dictionary
        }
        return [kCFNetworkProxiesHTTPEnable as String: 1, kCFNetworkProxiesHTTPProxy as String: endpoint.host, kCFNetworkProxiesHTTPPort as String: endpoint.port,
                kCFNetworkProxiesHTTPSEnable as String: 1, kCFNetworkProxiesHTTPSProxy as String: endpoint.host, kCFNetworkProxiesHTTPSPort as String: endpoint.port]
    }

    private final class Sessions: @unchecked Sendable {
        private let lock = NSLock()
        private var made: [String: URLSession] = [:]
        func session(_ proxy: String, make: () -> URLSession) -> URLSession {
            lock.lock(); defer { lock.unlock() }
            if let session = made[proxy] { return session }
            let session = make()
            made[proxy] = session
            return session
        }
    }
    private static let sessions = Sessions()

    /// Whether the proxy answers at all: a connection to it within a few seconds. This Mac always
    /// does. Asked after a request through a proxy fails, to tell a route that's away (the iPhone
    /// unplugged, Tailscale down) from a site's own trouble.
    public func reachable(within seconds: Double = 4) async -> Bool {
        if usb == true { return (try? await USBInterface.detect()) != nil }
        guard let endpoint, let port = NWEndpoint.Port(rawValue: UInt16(clamping: endpoint.port)) else { return true }
        let connection = NWConnection(host: NWEndpoint.Host(endpoint.host), port: port, using: .tcp)
        let answer = Once()
        return await withCheckedContinuation { continuation in
            let finish: @Sendable (Bool) -> Void = { reached in
                guard answer.take() else { return }
                connection.cancel()
                continuation.resume(returning: reached)
            }
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready: finish(true)
                case .failed, .waiting, .cancelled: finish(false)
                default: break
                }
            }
            connection.start(queue: .global())
            DispatchQueue.global().asyncAfter(deadline: .now() + seconds) { finish(false) }
        }
    }

    private final class Once: @unchecked Sendable {
        private let lock = NSLock()
        private var taken = false
        func take() -> Bool { lock.lock(); defer { lock.unlock() }; if taken { return false }; taken = true; return true }
    }
}

extension Route {
    /// Where the app keeps the routes (FindGood's Download routes), in order.
    static let savedKey = "downloadRoutes"

    /// The routes as FindGood keeps them, in order. Lists saved before routes had names (bare
    /// proxy addresses) read as routes named by their hosts.
    public static func saved(_ defaults: UserDefaults = .standard) -> [Route] {
        if let data = defaults.data(forKey: savedKey), let routes = try? JSONDecoder().decode([Route].self, from: data) { return routes }
        return (defaults.stringArray(forKey: "routes") ?? []).compactMap { Route(proxy: $0) }
    }

    public static func save(_ routes: [Route], _ defaults: UserDefaults = .standard) {
        defaults.set(try? JSONEncoder().encode(routes), forKey: savedKey)
    }

    /// The app's own routes, for the command line: the same list the Download routes sheet shows.
    public static var app: [Route] { UserDefaults(suiteName: "org.cutgood.findgood").map { saved($0) } ?? [] }

    /// `Warehouse=socks5h://warehouse:1080` as a named route, or a bare proxy address named by its host.
    public init?(argument: String) {
        if let equals = argument.firstIndex(of: "="), let scheme = argument.range(of: "://"), equals < scheme.lowerBound {
            self.init(proxy: String(argument[argument.index(after: equals)...]), name: String(argument[..<equals]))
        } else {
            self.init(proxy: argument)
        }
    }
}

/// Keeps FindGood a polite visitor, so no site blocks it: a limit on requests at once per site
/// and route, a pause between them, and when a site pushes back ("confirm you're not a bot", too
/// many requests) that site rests on that route for a while, longer each time, while the others
/// carry on. It never waits out a rest: when every route for a site is resting, the caller hears
/// so at once and moves on (a hunt skips the site's searches and parks its clips for later).
///
/// One gate for the whole app (`shared`), its rests kept on disk, so a new hunt, or FindGood
/// after a relaunch, goes straight to a route that isn't resting. The command-line worker keeps
/// the same file, and each reads what the other wrote.
public actor HostGate {
    public static let shared = HostGate(saving: HostGate.defaultFile)

    /// Both apps and their command-line workers use this neutral rest file.
    public nonisolated static var defaultFile: URL { SharedDownloadState.restsFile() }

    public struct Rule: Sendable {
        /// Downloads (and a video's look before it) at once.
        public var atOnce: Int
        /// Seconds between one request starting and the next, picked at random in this range.
        public var spacing: ClosedRange<Double>
        /// Searches at once, counted apart from downloads so a search never queues behind a long
        /// download; nil when they share `atOnce` (a small site: one request at a time, whatever it is).
        public var searches: Int? = nil
    }

    /// What a request is for: fetching a video (or looking at it first), or searching the site.
    /// Each has its own places at once; the pause between requests and every rest are the site's,
    /// whichever asked.
    public enum Lane: String, Sendable { case download, search }

    private struct State {
        var running = 0
        var searching = 0
        var lastStart = Date.distantPast
        var restUntil = Date.distantPast
        var strikes = 0
    }

    /// A rest as kept on disk: when it ends, and the strikes that led to it (the next one is longer).
    struct Saved: Codable, Equatable {
        var until: Date
        var strikes: Int
    }

    private var states: [String: State] = [:]
    private let file: URL?
    private let sharedYouTube: URL?
    private let exitsFile: URL?
    /// Each route's public address, so routes that share one rest together.
    public private(set) var exits = RouteExits()

    /// `saving`: where the rests are kept; nil keeps them in memory only (tests, a one-off fetch). `exits`: where this
    /// Mac keeps its routes' public addresses (`RouteExits.file`); nil until `useExits` is called.
    public init(saving file: URL? = nil, sharingYouTube sharedYouTube: URL? = nil, exits exitsFile: URL? = nil) {
        self.file = file
        self.sharedYouTube = sharedYouTube
        self.exitsFile = exitsFile
        if let exitsFile { exits = RouteExits.load(exitsFile) }
        if let file {
            for (key, saved) in Self.read(file) { states[key] = State(restUntil: saved.until, strikes: saved.strikes) }
        }
        if let sharedYouTube {
            for (key, saved) in Self.read(sharedYouTube) where Self.site(ofKey: key) == "youtube.com" && saved.until > (states[key]?.restUntil ?? .distantPast) {
                states[key] = State(restUntil: saved.until, strikes: saved.strikes)
            }
        }
    }

    /// Sites and routes resting now, and until when, for showing.
    public var resting: [String: Date] {
        refresh()
        let now = Date()
        return states.compactMapValues { $0.restUntil > now ? $0.restUntil : nil }
    }

    /// How long a site rests after pushing back, growing with each strike. YouTube's "confirm
    /// you're not a bot" lasts hours on an address, so it rests longest.
    public nonisolated static func rest(_ key: String, strikes: Int) -> TimeInterval {
        let grow = pow(2, Double(max(0, strikes - 1)))
        return site(ofKey: key) == "youtube.com" ? min(6 * 3600, 1800 * grow) : min(3600, 300 * grow)
    }

    /// How long a route that can't be reached is skipped before it's tried again.
    public nonisolated static let away: TimeInterval = 180

    /// The site a gate key is for: `youtube.com via Warehouse` → `youtube.com`.
    public nonisolated static func site(ofKey key: String) -> String {
        key.range(of: " via ").map { String(key[..<$0.lowerBound]) } ?? key
    }

    /// One name per site: `youtube.com` for youtu.be and m.youtube.com alike.
    public nonisolated static func site(_ url: String) -> String {
        guard let host = URLComponents(string: url)?.host?.lowercased() else { return url }
        if ["youtu.be", "youtube.com", "googlevideo.com"].contains(where: { host == $0 || host.hasSuffix("." + $0) }) { return "youtube.com" }
        // The Moving Image Archive's files are on Cloudflare R2: one site with its pages and search.
        if host == "movingimagearchive.com" || host.hasSuffix(".movingimagearchive.com") || host == "pub-075ff01374c04555b51c9bc50f258b42.r2.dev" { return "movingimagearchive.com" }
        let parts = host.split(separator: ".")
        let tail = parts.suffix(3)
        // bbc.co.uk and abc.net.au keep three parts; most keep two.
        if tail.count == 3, ["co", "com", "net", "org", "gov", "ac"].contains(String(tail[tail.index(tail.startIndex, offsetBy: 1)])) {
            return tail.joined(separator: ".")
        }
        return parts.suffix(2).joined(separator: ".")
    }

    /// The site's manners, on any route: `youtube.com via Warehouse` keeps YouTube's.
    public nonisolated static func rule(_ key: String) -> Rule {
        switch site(ofKey: key) {
        // The gate's own counts; FindGood's settings (`Fetcher.Options.downloadsAtOnce`/`searchesAtOnce`) override them.
        case "youtube.com": Rule(atOnce: 2, spacing: 3...8, searches: 2)
        case "facebook.com", "instagram.com", "x.com", "twitter.com", "tiktok.com": Rule(atOnce: 1, spacing: 5...12)
        // A small site: one request at a time, searches and downloads alike.
        case "movingimagearchive.com": Rule(atOnce: 1, spacing: 2...5)
        default: Rule(atOnce: 2, spacing: 1...3)
        }
    }

    /// Waits for a turn at a site on a route: the pause between requests and a place among the few
    /// at once in its lane (`atOnce` overrides the rule's count), seconds at most. A rest is never
    /// waited out: a resting key throws `Fetcher.Failure.blocked` at once (with no strike), so the
    /// caller can move on. Cancelling while waiting throws.
    public func enter(_ key: String, lane: Lane = .download, atOnce: Int? = nil) async throws {
        let rule = Self.rule(key)
        let apart = Self.apart(rule, lane)
        let limit = max(1, atOnce ?? (apart ? rule.searches ?? rule.atOnce : rule.atOnce))
        while true {
            try Task.checkCancellation()
            if let until = restingUntil(key) {
                throw RouteFailure.blocked(site: key, detail: "resting until \(until.formatted(date: .omitted, time: .shortened))")
            }
            var state = states[key] ?? State()
            let now = Date()
            let wait = state.lastStart.addingTimeInterval(Double.random(in: rule.spacing)).timeIntervalSince(now)
            if (apart ? state.searching : state.running) < limit, wait <= 0 {
                if apart { state.searching += 1 } else { state.running += 1 }
                state.lastStart = now
                states[key] = state
                return
            }
            try await Task.sleep(for: .seconds(min(max(wait, 0.5), 30)))
        }
    }

    /// Searches have places of their own at a site whose rule says so.
    nonisolated static func apart(_ rule: Rule, _ lane: Lane) -> Bool { lane == .search && rule.searches != nil }

    /// Requests in flight for a key, by lane, for tests and showing.
    public func inFlight(_ key: String) -> (downloads: Int, searches: Int) {
        let state = states[key] ?? State()
        return (state.running, state.searching)
    }

    public func leave(_ key: String, lane: Lane = .download, blocked: Bool = false) {
        var state = states[key] ?? State()
        if Self.apart(Self.rule(key), lane) { state.searching = max(0, state.searching - 1) } else { state.running = max(0, state.running - 1) }
        var changed = false
        if blocked {
            state.strikes += 1
            state.restUntil = Date().addingTimeInterval(Self.rest(key, strikes: state.strikes))
            changed = true
            // The site sees the same address on the routes that share this exit: they rest too.
            for sibling in exits.siblings(ofKey: key) {
                var other = states[sibling] ?? State()
                other.restUntil = max(other.restUntil, state.restUntil)
                other.strikes = max(other.strikes, state.strikes)
                states[sibling] = other
            }
        } else if state.strikes > 0, state.restUntil < Date() {
            state.strikes = 0
            changed = true
        }
        states[key] = state
        if changed { save() }
    }

    /// The routes' public addresses as just checked (Settings, the network watcher), kept for the other processes too.
    public func useExits(_ exits: RouteExits) {
        self.exits = exits
        if let exitsFile { exits.save(exitsFile) }
    }

    /// The route's public address when it's been seen.
    public func exit(of route: Route) -> String? { refreshExits(); return exits.exit(of: route) }

    private func refreshExits() {
        guard let exitsFile else { return }
        let saved = RouteExits.load(exitsFile)
        if saved.checked > exits.checked { exits = saved }
    }

    /// The route can't be reached at all (the iPhone unplugged, Tailscale down): it's skipped for a
    /// few minutes for every site, then tried again. This Mac is never put away.
    public func down(_ route: Route) {
        guard !route.isDirect else { return }
        var state = states[route.downKey] ?? State()
        state.restUntil = Date().addingTimeInterval(Self.away)
        states[route.downKey] = state
        save()
    }

    /// The first route, in order, that is neither resting for the site nor out of reach; nil when
    /// every one is (the caller skips or parks, never waits).
    public func route(for site: String, among routes: [Route]) -> Route? {
        refresh()
        return routes.first { usable($0, for: site) }
    }

    private func usable(_ route: Route, for site: String) -> Bool {
        restingUntil(route.key(site)) == nil && (route.isDirect || restingUntil(route.downKey) == nil)
    }

    /// When the first route for the site is usable again; nil when one is now.
    public func wakes(_ site: String, among routes: [Route]) -> Date? {
        refresh()
        guard !routes.isEmpty, !routes.contains(where: { usable($0, for: site) }) else { return nil }
        return routes.map { route in
            max(restingUntil(route.key(site)) ?? .distantPast, route.isDirect ? .distantPast : restingUntil(route.downKey) ?? .distantPast)
        }.min()
    }

    /// How long until the key may be tried again; nil when it isn't resting.
    public func restingUntil(_ key: String) -> Date? {
        refresh()
        guard let until = states[key]?.restUntil, until > Date() else { return nil }
        return until
    }

    // MARK: On disk

    /// Rests another FindGood (the app, the command-line worker) wrote meanwhile, read before selecting a route.
    private func refresh() {
        refreshExits()
        if let file { merge(Self.read(file)) }
        if let sharedYouTube { merge(Self.read(sharedYouTube).filter { Self.site(ofKey: $0.key) == "youtube.com" }) }
    }

    /// The later rest wins for each key.
    private func merge(_ saved: [String: Saved]) {
        for (key, entry) in saved where entry.until > (states[key]?.restUntil ?? .distantPast) {
            var state = states[key] ?? State()
            state.restUntil = entry.until
            state.strikes = max(state.strikes, entry.strikes)
            states[key] = state
        }
    }

    private func save() {
        saveLocal()
        guard let sharedYouTube, let lock = try? FileLease.exclusive(sharedYouTube.appendingPathExtension("lock")) else { return }
        defer { lock.release() }
        var saved = Self.read(sharedYouTube)
        merge(saved.filter { Self.site(ofKey: $0.key) == "youtube.com" })
        for (key, state) in states where Self.site(ofKey: key) == "youtube.com" {
            saved[key] = Saved(until: state.restUntil, strikes: state.strikes)
        }
        let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601
        try? encoder.encode(saved).write(to: sharedYouTube, options: .atomic)
    }

    private func saveLocal() {
        guard let file else { return }
        guard let lock = try? FileLease.exclusive(file.appendingPathExtension("lock")) else { return }
        defer { lock.release() }
        merge(Self.read(file))
        let now = Date()
        let kept = states.filter { $0.value.strikes > 0 || $0.value.restUntil > now }.mapValues { Saved(until: $0.restUntil, strikes: $0.strikes) }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? encoder.encode(kept).write(to: file, options: .atomic)
    }

    static func read(_ file: URL) -> [String: Saved] {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? Data(contentsOf: file)).flatMap { try? decoder.decode([String: Saved].self, from: $0) } ?? [:]
    }
}
