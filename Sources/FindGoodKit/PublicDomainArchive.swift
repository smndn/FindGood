import Foundation
import CutGoodCore
import AVFoundation

/// The private Public Domain vault on Warehouse (`apps/public-domain`, docs/PUBLIC_DOMAIN_VAULT.md): verified
/// public-domain films harvested straight from the Internet Archive, NASA, NARA and DVIDS, cut into shots, and
/// searched by what a shot shows (SigLIP) and what is said in it (Whisper), over Tailscale at `http://warehouse:8082`.
///
/// Archive #1 in hunts, searched before the Moving Image Archive. It is only reachable on the tailnet, so every call
/// here goes straight to it with a short timeout (never through `Fetcher.request`'s routes and rests): off the tailnet
/// a search gives nothing and the hunt carries on. A proposed shot is fetched as that shot alone, cut frame-accurately
/// on Warehouse with a little either side; a film with no shot named is fetched whole when it is within the limit.
public enum PublicDomainArchive {
    public static let publisher = "Public Domain"
    /// How it is named to the finder and in notes.
    public static let name = "Public Domain vault"
    public static let tierReason = "Public Domain vault (Warehouse)"
    /// Seconds kept either side of a shot when it is cut out.
    public static let shotPad = 2.0
    /// Health and status checks: the vault is on the tailnet, so it answers quickly or not at all.
    static let quickTimeout: TimeInterval = 6
    /// Search queries: allow extra headroom when the vault is actively indexing or warming SigLIP.
    static let searchTimeout: TimeInterval = 15
    /// A shot or a film coming over Tailscale.
    static let downloadTimeout: TimeInterval = 120

    // MARK: The vault's address

    /// `http://warehouse:8082`, from a setting: spaces and trailing slashes off; empty means off.
    public static func normalized(_ base: String) -> String {
        var text = base.trimmingCharacters(in: .whitespacesAndNewlines)
        while text.hasSuffix("/") { text.removeLast() }
        return text
    }

    /// The vault's addresses FindGood knows: the one given, the one saved in Settings, and the usual one.
    static func bases(_ base: String?) -> [String] {
        Classifier.unique([base.map(normalized), FindGoodSettings().publicDomainURL, FindGoodSettings.defaultPublicDomainURL]
            .compactMap { $0 }.filter { !$0.isEmpty })
    }

    /// Host and port, lowercased, for matching an address to the vault: `warehouse:8082`.
    static func origin(_ url: String) -> String? {
        guard let parts = URLComponents(string: url), let host = parts.host?.lowercased(), !host.isEmpty else { return nil }
        let port = parts.port ?? (parts.scheme?.lowercased() == "https" ? 443 : 80)
        return "\(host):\(port)"
    }

    /// True when `url` is on the vault (`base`, else the saved or usual address).
    public static func isVault(_ url: String, base: String? = nil) -> Bool {
        guard let origin = origin(url) else { return false }
        return bases(base).contains { Self.origin($0) == origin }
    }

    /// The shot's (or film's) address: the one the finder proposes and the clip's origin.
    public static func page(base: String, slug: String, clip: String? = nil) -> String {
        "\(normalized(base))/sources/\(slug)" + (clip.map { "?clip=\($0)" } ?? "")
    }

    /// What a vault address points at: a film (with the shot, if any), or one shot by id.
    public enum Address: Equatable, Sendable {
        case page(slug: String, clip: String?)
        case shot(id: String)
    }

    /// `/sources/<slug>?clip=<id>`, `/api/sources/<slug>[/download]`, `/api/clips/<id>/download`, `/api/clips/<id>/thumb.jpg`.
    public static func address(_ url: String, base: String? = nil) -> Address? {
        guard isVault(url, base: base), let parts = URLComponents(string: url) else { return nil }
        var path = parts.path.split(separator: "/").map(String.init)
        if path.first == "api" { path.removeFirst() }
        let clip = parts.queryItems?.first { $0.name == "clip" }?.value?.nilIfEmpty
        if path.count >= 2, path[0] == "sources", !path[1].isEmpty { return .page(slug: path[1], clip: clip) }
        if path.count >= 2, path[0] == "clips", !path[1].isEmpty { return .shot(id: path[1].replacingOccurrences(of: ".mp4", with: "")) }
        return nil
    }

    /// One key per shot (two shots of one film are two clips, each fetched on its own), on the address's own origin.
    static func key(_ url: String) -> String? {
        guard let address = address(url), let parts = URLComponents(string: url), let host = parts.host?.lowercased() else { return nil }
        let origin = "\(parts.scheme?.lowercased() ?? "http")://\(host)" + (parts.port.map { ":\($0)" } ?? "")
        switch address {
        case .page(let slug, let clip): return page(base: origin, slug: slug, clip: clip)
        case .shot(let id): return "\(origin)/api/clips/\(id)"
        }
    }

    /// An address the vault gave, which may be relative (`/api/clips/…/thumb.jpg`) when it doesn't know its own name.
    static func resolve(_ link: String?, base: String) -> URL? {
        guard let link = link?.nilIfEmpty else { return nil }
        if link.hasPrefix("http") { return URL(string: link) }
        return URL(string: normalized(base) + (link.hasPrefix("/") ? link : "/" + link))
    }

    public static func clipDownload(base: String, id: String, pad: Double = shotPad) -> URL? {
        URL(string: "\(normalized(base))/api/clips/\(id)/download?pad=\(String(format: "%.1f", pad))")
    }
    public static func sourceDownload(base: String, slug: String) -> URL? { URL(string: "\(normalized(base))/api/sources/\(slug)/download") }
    static func thumbnail(base: String, id: String) -> URL? { URL(string: "\(normalized(base))/api/clips/\(id)/thumb.jpg") }

    // MARK: What it says

    /// Where a film came from, as the vault keeps it.
    public struct Provenance: Sendable, Equatable {
        public var archive: String?
        public var collection: String?
        public var creator: String?
        public var originalUrl: String?
        public var rightsStatus: String?
        public var rightsBasis: String?
        /// The vault's own credit line, when it has one.
        public var credit: String?

        public init(archive: String? = nil, collection: String? = nil, creator: String? = nil, originalUrl: String? = nil,
                    rightsStatus: String? = nil, rightsBasis: String? = nil, credit: String? = nil) {
            self.archive = archive; self.collection = collection; self.creator = creator; self.originalUrl = originalUrl
            self.rightsStatus = rightsStatus; self.rightsBasis = rightsBasis; self.credit = credit
        }

        init(_ object: Any?) {
            let o = object as? [String: Any] ?? [:]
            self.init(archive: string(o["archive"]), collection: string(o["collection"]), creator: string(o["creator"]),
                      originalUrl: string(o["originalUrl"]), rightsStatus: string(o["rightsStatus"]),
                      rightsBasis: string(o["rightsBasis"]), credit: string(o["credit"]))
        }

        /// "public domain", from `public_domain`/`publicdomain`.
        public var rights: String? {
            rightsStatus.map { $0 == "publicdomain" ? "public domain" : $0.replacingOccurrences(of: "_", with: " ") }
        }

        /// The credit line: the vault's own, else the producer, the collection and the archive; the rights after.
        public var creditLine: String {
            if let credit { return credit }
            let parts = Classifier.unique([creator, collection, archive].compactMap { $0 })
            return ([PublicDomainArchive.publisher] + parts).joined(separator: " / ") + (rights.map { " (\($0))" } ?? "")
        }
    }

    /// One search result: a shot inside a film.
    public struct Shot: Sendable, Equatable, Identifiable {
        public var id: String
        public var sourceId: String
        public var sourceSlug: String
        public var sourceTitle: String
        public var sourceYear: Int?
        public var sourceDuration: Double?
        public var width: Int?
        public var height: Int?
        /// In the film, seconds.
        public var start: Double
        public var end: Double
        public var score: Double?
        public var visualScore: Double?
        public var textScore: Double?
        public var transcript: String?
        public var aiUse: String?
        public var aiDescription: String?
        public var aiSummary: String?
        public var thumbnailURL: URL?
        public var sheetURL: URL?
        public var clipDownloadURL: URL?
        public var sourceDownloadURL: URL?
        public var provenance: Provenance
        public var query: String
        /// The vault it came from.
        public var base: String

        public var duration: Double { max(0, end - start) }
        /// The shot's address: what the finder proposes and the clip's origin.
        public var url: String { PublicDomainArchive.page(base: base, slug: sourceSlug, clip: id) }
        /// What it shows, in a line: the AI's description, else what is said in it.
        public var summary: String? { aiDescription ?? aiSummary ?? transcript }
    }

    /// The film's whole record.
    public struct Source: Sendable, Equatable {
        public struct ShotSpan: Sendable, Equatable {
            public var id: String
            public var start: Double
            public var end: Double
        }
        public var id: String
        public var slug: String
        public var title: String?
        public var description: String?
        public var year: Int?
        public var durationSeconds: Double?
        public var width: Int?
        public var height: Int?
        public var provenance: Provenance
        public var shots: [ShotSpan]
        /// What is said in it, in order, as plain text.
        public var transcript: String?

        public func shot(_ id: String?) -> ShotSpan? { id.flatMap { id in shots.first { $0.id == id } } }
    }

    /// `/health`: whether it is up, and how much it holds.
    public struct Health: Sendable, Equatable {
        public var ok: Bool
        public var sources: Int
        public var indexed: Int
        public var shots: Int
        public var embedded: Int
        public var vaultFreeBytes: Int64?
        public var vaultTotalBytes: Int64?
    }

    /// `/api/stats`: how much of each collection is in.
    public struct Stats: Sendable, Equatable {
        public struct Collection: Sendable, Equatable, Identifiable {
            public var archive: String
            public var collection: String
            public var films: Int
            public var indexed: Int
            public var enriched: Int
            public var id: String { "\(archive)/\(collection)" }
        }
        public var sourcesTotal: Int
        public var shotsTotal: Int
        public var shotsEmbedded: Int
        public var collections: [Collection]
    }

    /// How a search reads the words.
    public enum Mode: String, CaseIterable, Sendable {
        case hybrid, visual, text
        public var title: String {
            switch self {
            case .hybrid: "Hybrid"
            case .visual: "Visual"
            case .text: "Transcript"
            }
        }
    }

    // MARK: Reading replies

    static func string(_ value: Any?) -> String? {
        (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
    }
    static func int(_ value: Any?) -> Int? { (value as? NSNumber)?.intValue ?? (value as? String).flatMap { Int($0) } }
    static func int64(_ value: Any?) -> Int64? { (value as? NSNumber)?.int64Value }

    static func parse(_ data: Data, query: String, base: String) throws -> [Shot] {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let clips = object["clips"] as? [[String: Any]] else {
            throw Fetcher.Failure.failed("The \(name)'s search said nothing readable.")
        }
        var seen = Set<String>()
        return clips.compactMap { clip in
            guard let id = string(clip["id"]), let slug = string(clip["sourceSlug"]), seen.insert(id).inserted,
                  let start = Classifier.number(clip["startSeconds"]), let end = Classifier.number(clip["endSeconds"]) else { return nil }
            return Shot(id: id, sourceId: string(clip["sourceId"]) ?? "", sourceSlug: slug, sourceTitle: string(clip["sourceTitle"]) ?? slug,
                        sourceYear: int(clip["sourceYear"]), sourceDuration: Classifier.number(clip["sourceDurationSeconds"]),
                        width: int(clip["width"]), height: int(clip["height"]), start: start, end: end,
                        score: Classifier.number(clip["score"]), visualScore: Classifier.number(clip["visualScore"]),
                        textScore: Classifier.number(clip["textScore"]), transcript: string(clip["transcript"]),
                        aiUse: string(clip["aiUse"]), aiDescription: string(clip["aiDescription"]), aiSummary: string(clip["aiSummary"]),
                        thumbnailURL: resolve(string(clip["thumbnailUrl"]), base: base) ?? thumbnail(base: base, id: id),
                        sheetURL: resolve(string(clip["sheetUrl"]), base: base),
                        clipDownloadURL: resolve(string(clip["clipDownloadUrl"]), base: base),
                        sourceDownloadURL: resolve(string(clip["sourceDownloadUrl"]), base: base),
                        provenance: Provenance(clip["provenance"]), query: query, base: normalized(base))
        }
    }

    static func parseSource(_ data: Data) throws -> Source {
        guard let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let slug = string(o["slug"]) else {
            throw Fetcher.Failure.failed("The \(name) said nothing readable about that film.")
        }
        let shots = (o["shots"] as? [[String: Any]] ?? []).compactMap { shot -> Source.ShotSpan? in
            guard let id = string(shot["id"]), let start = Classifier.number(shot["startSeconds"]), let end = Classifier.number(shot["endSeconds"]) else { return nil }
            return Source.ShotSpan(id: id, start: start, end: end)
        }
        // The transcript: a string, a list of segments with `text`, or an object holding them.
        func text(_ value: Any?) -> String? {
            if let s = value as? String { return s.nilIfEmpty }
            if let list = value as? [[String: Any]] { return list.compactMap { string($0["text"]) }.joined(separator: " ").nilIfEmpty }
            if let o = value as? [String: Any] { return string(o["text"]) ?? text(o["segments"]) }
            return nil
        }
        return Source(id: string(o["id"]) ?? slug, slug: slug, title: string(o["title"]), description: string(o["description"]),
                      year: int(o["year"]), durationSeconds: Classifier.number(o["durationSeconds"]), width: int(o["width"]),
                      height: int(o["height"]), provenance: Provenance(o["provenance"]), shots: shots, transcript: text(o["transcript"]))
    }

    static func parseHealth(_ data: Data) throws -> Health {
        guard let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw Fetcher.Failure.failed("The \(name)'s health said nothing readable.") }
        let storage = o["storage"] as? [String: Any] ?? [:]
        return Health(ok: o["ok"] as? Bool ?? false, sources: int(o["sources"]) ?? 0, indexed: int(o["indexed"]) ?? 0, shots: int(o["shots"]) ?? 0,
                      embedded: int(o["embedded"]) ?? 0, vaultFreeBytes: int64(storage["vaultFreeBytes"]), vaultTotalBytes: int64(storage["vaultTotalBytes"]))
    }

    static func parseStats(_ data: Data) throws -> Stats {
        guard let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw Fetcher.Failure.failed("The \(name)'s stats said nothing readable.") }
        let collections = (o["by_collection"] as? [[String: Any]] ?? []).map { c in
            Stats.Collection(archive: string(c["archive"]) ?? "", collection: string(c["collection"]) ?? "", films: int(c["films"]) ?? 0,
                             indexed: int(c["indexed"]) ?? 0, enriched: int(c["enriched"]) ?? 0)
        }
        return Stats(sourcesTotal: int(o["sources_total"]) ?? 0, shotsTotal: int(o["shots_total"]) ?? 0,
                     shotsEmbedded: int(o["shots_embedded"]) ?? int(o["vector_index_count"]) ?? 0, collections: collections)
    }

    // MARK: Asking it

    /// The search request.
    static func request(_ query: String, years: ClosedRange<Int>?, mode: Mode = .hybrid, collections: [String] = [], archives: [String] = [],
                        count: Int = 12, offset: Int = 0, base: String) -> URLRequest? {
        guard let url = URL(string: "\(normalized(base))/api/search") else { return nil }
        var request = URLRequest(url: url, timeoutInterval: searchTimeout)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        var body: [String: Any] = ["query": String(query.prefix(500)), "mode": mode.rawValue, "limit": min(max(count, 1), 100), "offset": max(0, offset)]
        if let years { body["yearMin"] = years.lowerBound; body["yearMax"] = years.upperBound }
        if !collections.isEmpty { body["collections"] = collections }
        if !archives.isEmpty { body["archives"] = archives }
        request.httpBody = try? JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
        return request
    }

    /// Shared ephemeral sessions: no cookies, no cache, short waits, reused across calls to keep connections warm.
    private static let quickSession = makeSession(timeout: quickTimeout)
    private static let searchSession = makeSession(timeout: searchTimeout)
    private static let downloadSession = makeSession(timeout: downloadTimeout)

    private static func makeSession(timeout: TimeInterval) -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = timeout
        configuration.timeoutIntervalForResource = max(timeout, timeout * 2)
        configuration.waitsForConnectivity = false
        return URLSession(configuration: configuration)
    }

    static func session(timeout: TimeInterval) -> URLSession {
        if timeout == quickTimeout { return quickSession }
        if timeout == searchTimeout { return searchSession }
        if timeout == downloadTimeout { return downloadSession }
        return makeSession(timeout: timeout)
    }

    static func get(_ path: String, base: String, timeout: TimeInterval = quickTimeout) async throws -> Data {
        guard !normalized(base).isEmpty, let url = URL(string: normalized(base) + path) else { throw Fetcher.Failure.unsupported("The \(name) is turned off.") }
        let (data, response) = try await session(timeout: timeout).data(for: URLRequest(url: url, timeoutInterval: timeout))
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else { throw Fetcher.Failure.failed("The \(name) answered \(status).") }
        return data
    }

    /// Up to `count` shots for a description of what should be seen. An empty `baseURL` (turned off) gives none
    /// without asking. Throws when the vault can't be reached (off the tailnet) or answers badly; a hunt notes it and goes on.
    public static func search(_ query: String, years: ClosedRange<Int>? = nil, mode: Mode = .hybrid, collections: [String] = [],
                              count: Int = 12, offset: Int = 0, baseURL: String) async throws -> [Shot] {
        let base = normalized(baseURL)
        guard !base.isEmpty, !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let request = request(query, years: years, mode: mode, collections: collections, count: count, offset: offset, base: base) else { return [] }
        let (data, response) = try await session(timeout: searchTimeout).data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else { throw Fetcher.Failure.failed("The \(name)'s search answered \(status).") }
        return Array(try parse(data, query: query, base: base).prefix(count))
    }

    /// The browse request for recently indexed shots when no search words have been typed yet.
    static func recentRequest(years: ClosedRange<Int>? = nil, collection: String? = nil, count: Int = 60, offset: Int = 0, base: String) -> URLRequest? {
        guard var components = URLComponents(string: "\(normalized(base))/api/clips/recent") else { return nil }
        var items: [URLQueryItem] = [
            URLQueryItem(name: "limit", value: String(min(max(count, 1), 100))),
            URLQueryItem(name: "offset", value: String(max(0, offset))),
            URLQueryItem(name: "cleanOnly", value: "true"),
        ]
        if let collection = collection?.nilIfEmpty { items.append(URLQueryItem(name: "collection", value: collection)) }
        if let years {
            items.append(URLQueryItem(name: "yearMin", value: String(years.lowerBound)))
            items.append(URLQueryItem(name: "yearMax", value: String(years.upperBound)))
        }
        components.queryItems = items
        guard let url = components.url else { return nil }
        return URLRequest(url: url, timeoutInterval: searchTimeout)
    }

    /// One clean representative shot from each of the most recently indexed films, for browsing before searching.
    public static func recent(years: ClosedRange<Int>? = nil, collection: String? = nil, count: Int = 60, offset: Int = 0, baseURL: String) async throws -> [Shot] {
        let base = normalized(baseURL)
        guard !base.isEmpty, let request = recentRequest(years: years, collection: collection, count: count, offset: offset, base: base) else { return [] }
        let (data, response) = try await session(timeout: searchTimeout).data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else { throw Fetcher.Failure.failed("The \(name) answered \(status).") }
        return Array(try parse(data, query: "", base: base).prefix(count))
    }

    public static func fetchSource(slug: String, baseURL: String) async throws -> Source {
        try parseSource(try await get("/api/sources/\(slug)", base: baseURL))
    }

    public static func health(baseURL: String) async throws -> Health {
        try parseHealth(try await get("/health", base: baseURL))
    }

    public static func stats(baseURL: String) async throws -> Stats {
        try parseStats(try await get("/api/stats", base: baseURL))
    }

    /// What came with a downloaded shot or film: its checksum and provenance headers.
    public struct Download: Sendable, Equatable {
        public var file: URL
        public var sha256: String?
        public var credit: String?
        public var originalURL: String?
        public var rights: String?
    }

    /// Downloads `url` to `destination` (replacing what is there), reading the vault's provenance headers.
    static func download(_ url: URL, to destination: URL) async throws -> Download {
        let request = URLRequest(url: url, timeoutInterval: downloadTimeout)
        let (temporary, response) = try await session(timeout: downloadTimeout).download(for: request)
        let http = response as? HTTPURLResponse
        guard http?.statusCode == 200 else {
            try? FileManager.default.removeItem(at: temporary)
            throw Fetcher.Failure.failed("The \(name) answered \(http?.statusCode ?? 0).")
        }
        try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? FileManager.default.removeItem(at: destination)
        try FileManager.default.moveItem(at: temporary, to: destination)
        func header(_ name: String) -> String? { (http?.value(forHTTPHeaderField: name)).flatMap { string($0) } }
        return Download(file: destination, sha256: header("X-Clip-Sha256") ?? header("X-Source-Sha256"), credit: header("X-Provenance-Credit"),
                        originalURL: header("X-Provenance-Url"), rights: header("X-Provenance-Rights"))
    }

    /// One shot, cut on Warehouse with `pad` seconds either side, saved at `destination`.
    public static func downloadClip(shotId: String, pad: Double = shotPad, baseURL: String, to destination: URL) async throws -> Download {
        guard let url = clipDownload(base: baseURL, id: shotId, pad: pad), !normalized(baseURL).isEmpty else {
            throw Fetcher.Failure.unsupported("The \(name) is turned off.")
        }
        return try await download(url, to: destination)
    }

    /// The whole film, saved at `destination`.
    public static func downloadSource(slug: String, baseURL: String, to destination: URL) async throws -> Download {
        guard let url = sourceDownload(base: baseURL, slug: slug), !normalized(baseURL).isEmpty else {
            throw Fetcher.Failure.unsupported("The \(name) is turned off.")
        }
        return try await download(url, to: destination)
    }

    // MARK: Fetching for a hunt

    /// What to take for an address: the shot alone when one is named (fast and frame-accurate), else the whole film
    /// when it is within `longest` (or its length isn't known). Nil for a film over the limit with no shot named.
    struct Plan: Equatable {
        var download: URL
        var whole: Bool
        var notes: String
    }

    static func plan(_ address: Address, source: Source?, pageURL: String, base: String, longest: Double, pad: Double = shotPad) -> Plan? {
        var extra: [String] = []
        if let link = source?.provenance.originalUrl { extra.append("Original: \(link)") }
        if let rights = source?.provenance.rights {
            extra.append("Rights: \(rights)" + (source?.provenance.rightsBasis.map { " (\($0))" } ?? ""))
        } else if let basis = source?.provenance.rightsBasis { extra.append("Rights: \(basis)") }
        let span = { (start: Double, end: Double) in String(format: "%.1f–%.1f s", start, end) }
        switch address {
        case .page(let slug, let clip):
            if let clip, let url = clipDownload(base: base, id: clip, pad: pad) {
                let at = source?.shot(clip).map { " It sits at \(span($0.start, $0.end)) in the film" + (source?.durationSeconds.map { " (which runs \(ContactSheetMaker.timecode($0)))" } ?? "") + "." } ?? ""
                return Plan(download: url, whole: false,
                            notes: (["The shot the search found (\(pageURL)), cut with \(String(format: "%.0f", pad)) s either side.\(at)"] + extra).joined(separator: " "))
            }
            if let running = source?.durationSeconds, running > longest { return nil }
            guard let url = sourceDownload(base: base, slug: slug) else { return nil }
            return Plan(download: url, whole: true, notes: (["The whole film (\(pageURL))."] + extra).joined(separator: " "))
        case .shot(let id):
            guard let url = clipDownload(base: base, id: id, pad: pad) else { return nil }
            return Plan(download: url, whole: false, notes: (["One shot (\(pageURL)); its film wasn't named."] + extra).joined(separator: " "))
        }
    }

    /// The vault's own address from an address on it: `http://warehouse:8082`.
    static func base(of url: String) -> String? {
        guard let parts = URLComponents(string: url), let host = parts.host else { return nil }
        return "\(parts.scheme ?? "http")://\(host)" + (parts.port.map { ":\($0)" } ?? "")
    }

    // MARK: Hunting

    /// Searches a beat gets in the vault a round; one to dig for (`HuntEffort`) gets more.
    public static let searchesPerRound = 2
    public static let digSearches = 3

    /// After the vault couldn't be reached, hunts leave it alone for a while, so a hunt off the tailnet never waits on it.
    static let unreachable = Unreachable()
    actor Unreachable {
        private var until: Date?
        func resting(now: Date = Date()) -> Bool { until.map { now < $0 } ?? false }
        func failed(for seconds: TimeInterval = 300, now: Date = Date()) { until = now.addingTimeInterval(seconds) }
        func answered() { until = nil }
    }
}

extension Fetcher {
    /// A Public Domain vault shot or film: the film's record first (its length, producer and rights; skipped quietly if
    /// it doesn't answer), then the shot alone (or the whole film when no shot is named and it is within the limit),
    /// straight from Warehouse over Tailscale.
    func fetchPublicDomain(_ candidate: Candidate, into folder: URL) async throws -> Fetched {
        guard let address = PublicDomainArchive.address(candidate.url, base: options.publicDomainURL),
              let base = PublicDomainArchive.base(of: candidate.url) else { throw Failure.unsupported("Not a Public Domain vault address.") }
        var source: PublicDomainArchive.Source?
        if case .page(let slug, _) = address { source = try? await PublicDomainArchive.fetchSource(slug: slug, baseURL: base) }
        guard let plan = PublicDomainArchive.plan(address, source: source, pageURL: candidate.url, base: base, longest: options.longest) else {
            throw Failure.tooLong(source?.durationSeconds ?? options.longest)
        }
        let scratch = folder.appendingPathComponent(".fetching-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }
        let download: PublicDomainArchive.Download
        do {
            download = try await PublicDomainArchive.download(plan.download, to: scratch.appendingPathComponent("video.mp4"))
        } catch let failure as Failure {
            throw failure
        } catch {
            throw Failure.failed("The \(PublicDomainArchive.name) couldn't be reached (\(error.localizedDescription)); it is only on the tailnet.")
        }
        let playable = try await Self.playable(download.file, ffmpeg: tools.ffmpeg, scratch: scratch)
        let length = try? await AVURLAsset(url: playable).load(.duration).seconds
        if let length, length < 1 { throw Failure.unsupported("That address is a picture or an empty file, not a video.") }
        let title = source?.title ?? candidate.title
        let stem = Self.filename(publisher: PublicDomainArchive.publisher, title: title, id: Candidate.key(candidate.url))
        let destination = Self.unique(folder.appendingPathComponent(stem + "." + playable.pathExtension.lowercased()))
        try FileManager.default.moveItem(at: playable, to: destination)
        var info = Info(url: candidate.url, title: title, uploader: PublicDomainArchive.publisher, channel: nil,
                        published: (source?.year).map(String.init) ?? candidate.published, duration: length, extractor: "PublicDomainArchive")
        info.publisher = PublicDomainArchive.publisher
        info.credit = source?.provenance.creditLine ?? download.credit ?? PublicDomainArchive.publisher
        var notes = plan.notes
        if source == nil, let original = download.originalURL { notes += " Original: \(original)" }
        if source == nil, let rights = download.rights { notes += " Rights: \(rights.replacingOccurrences(of: "_", with: " "))" }
        if let sha = download.sha256 { notes += " SHA-256: \(sha)" }
        info.notes = notes
        info.width = source?.width
        info.height = source?.height
        info.tier = .media
        info.tierReason = PublicDomainArchive.tierReason
        return Fetched(file: destination, info: info, media: .video)
    }
}
