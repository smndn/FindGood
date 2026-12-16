import Foundation
import CutGoodCore
import AVFoundation

/// The Moving Image Archive (movingimagearchive.com): public-domain archival films, 1915 to 2008
/// (aviation, newsreels, industrial, space), cut into shots and searched by describing a shot.
/// Its About page: "The material is drawn from public-domain collections and is free to reuse";
/// each film's page names its original producer, collection, original link and rights.
///
/// FindGood searches it for each beat before the finder runs, like YouTube, and hands the finder
/// what it found. A proposed shot is fetched as its whole film when the film is within the length
/// limit (whole clips, not trimmed), with the shot's in and out noted; a longer film gives just the shot.
public enum MovingImageArchive {
    public static let site = "movingimagearchive.com"
    public static let base = "https://www.movingimagearchive.com"
    public static let publisher = "Moving Image Archive"
    /// Where the site keeps its files (Cloudflare R2): the same site to the gate.
    static let mediaHosts = ["pub-075ff01374c04555b51c9bc50f258b42.r2.dev"]
    /// The years its search takes; outside them it sends no bound.
    static let years = 1891...2020

    /// One search result: a shot inside a source film.
    public struct Shot: Sendable, Equatable {
        public var id: String
        public var sourceId: String
        public var sourceSlug: String
        public var sourceTitle: String
        public var sourceYear: Int?
        /// In the source film, seconds.
        public var start: Double
        public var end: Double
        public var colorMode: String?
        public var score: Double?
        public var query: String

        /// The shot's page, the address the finder proposes and the clip's origin.
        public var url: String { MovingImageArchive.page(slug: sourceSlug, clip: id) }
    }

    public static func page(slug: String, clip: String? = nil) -> String {
        "\(base)/sources/\(slug)" + (clip.map { "?clip=\($0)" } ?? "")
    }

    /// The whole film (a redirect to its file).
    static func sourceDownload(slug: String) -> URL { URL(string: "\(base)/api/sources/\(slug)/download")! }
    /// One shot (a redirect to its file).
    static func clipDownload(id: String) -> URL { URL(string: "\(base)/api/clips/\(id)/download")! }

    static func isArchive(_ url: String) -> Bool {
        guard let host = URLComponents(string: url)?.host?.lowercased() else { return false }
        return host == site || host.hasSuffix("." + site) || mediaHosts.contains(host)
    }

    /// What an address of the site points at: a film's page (with the shot, if any), or one shot by id.
    enum Address: Equatable {
        case page(slug: String, clip: String?)
        case shot(id: String)
    }

    static func address(_ url: String) -> Address? {
        guard isArchive(url), let parts = URLComponents(string: url) else { return nil }
        let path = parts.path.split(separator: "/").map(String.init)
        let onSite = parts.host.map { $0.lowercased().hasSuffix(site) } ?? false
        if onSite, path.count >= 2, path[0] == "sources" {
            return .page(slug: path[1], clip: parts.queryItems?.first { $0.name == "clip" }?.value)
        }
        // /api/clips/<id>/download, or the file itself: …/clips/<id>.mp4
        if let index = path.firstIndex(of: "clips"), index + 1 < path.count {
            let id = path[index + 1].replacingOccurrences(of: ".mp4", with: "")
            if !id.isEmpty { return .shot(id: id) }
        }
        return nil
    }

    // MARK: Search

    /// The search request the site's own page sends.
    static func request(_ query: String, years: ClosedRange<Int>?, offset: Int = 0) -> URLRequest {
        var request = URLRequest(url: URL(string: "\(base)/api/search")!, timeoutInterval: 45)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(Fetcher.browserAgent, forHTTPHeaderField: "User-Agent")
        var body: [String: Any] = ["query": query, "color": "all", "aspectRatio": "all", "offset": offset]
        if let years {
            if years.lowerBound > Self.years.lowerBound - 1 { body["yearMin"] = years.lowerBound }
            if years.upperBound < Self.years.upperBound + 1 { body["yearMax"] = years.upperBound }
        }
        request.httpBody = try? JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
        return request
    }

    /// Up to `count` shots for a description of what should be seen, one polite request on the
    /// site's route. Throws `Fetcher.Failure.resting` when every route to it is resting.
    public static func search(_ query: String, years: ClosedRange<Int>? = nil, count: Int = 8, fetcher: Fetcher) async throws -> [Shot] {
        let search = request(query, years: years)
        let (data, status) = try await fetcher.request(site) { session in try await session.data(for: search) }
        guard status == 200 else { throw Fetcher.Failure.failed("The Moving Image Archive's search answered \(status).") }
        return Array(try parse(data, query: query).prefix(count))
    }

    static func parse(_ data: Data, query: String) throws -> [Shot] {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let clips = object["clips"] as? [[String: Any]] else {
            throw Fetcher.Failure.failed("The Moving Image Archive's search said nothing readable.")
        }
        var seen = Set<String>()
        return clips.compactMap { clip in
            guard let id = clip["id"] as? String, let slug = clip["sourceSlug"] as? String, seen.insert(id).inserted,
                  let start = Classifier.number(clip["startSeconds"]), let end = Classifier.number(clip["endSeconds"]) else { return nil }
            return Shot(id: id, sourceId: clip["sourceId"] as? String ?? "", sourceSlug: slug, sourceTitle: clip["sourceTitle"] as? String ?? slug,
                        sourceYear: (clip["sourceYear"] as? NSNumber)?.intValue, start: start, end: end, colorMode: clip["colorMode"] as? String,
                        score: Classifier.number(clip["score"]), query: query)
        }
    }


    /// Worth searching for the beat: every one (Simon, 2026-10-17: "the Moving Image Archive is incredible. We should use
    /// that a lot", and no era rule: search broadly, judge what comes back). Its years go with the search when the beat
    /// names them and the archive's search takes them (`search`); otherwise none.
    public static func holds(_ beat: Beat) -> Bool { true }

    /// Searches a beat gets here a round; one to dig for (`HuntEffort`) gets more.
    public static let searchesPerRound = 2
    public static let digSearches = 3

    /// The years a beat's era names, for the search's year range: "1950s" is 1950–59, a year is
    /// give or take two, several make one span. Nil when the beat names none. Reads what must
    /// match first, else what should be seen, else its research's era; never the narration.
    public static func years(for beat: Beat) -> ClosedRange<Int>? {
        func spans(_ text: String) -> [ClosedRange<Int>] {
            let pattern = try! NSRegularExpression(pattern: #"\b(1[89]\d\d|20[0-2]\d)(s|'s)?\b"#)
            let ns = text as NSString
            return pattern.matches(in: text, range: NSRange(location: 0, length: ns.length)).compactMap { match in
                guard let year = Int(ns.substring(with: match.range(at: 1))) else { return nil }
                return match.range(at: 2).location != NSNotFound ? year...(year + 9) : (year - 2)...(year + 2)
            }
        }
        let found = spans(beat.match.joined(separator: " ")).nilIfEmpty ?? spans(beat.see).nilIfEmpty ?? spans(beat.research?.era ?? "")
        guard let low = found.map(\.lowerBound).min(), let high = found.map(\.upperBound).max() else { return nil }
        let clamped = max(low, years.lowerBound)...max(min(high, years.upperBound), max(low, years.lowerBound))
        return clamped
    }

    // MARK: A film's page

    /// What a film's page says: its length, file, producer, provenance and rights, and where each shot is.
    struct Source: Sendable, Equatable {
        var title: String?
        var year: Int?
        var runningSeconds: Double?
        var creator: String?
        var originalLink: String?
        var collection: String?
        var rights: String?
        var shot: (start: Double, end: Double)?

        static func == (a: Source, b: Source) -> Bool {
            a.title == b.title && a.year == b.year && a.runningSeconds == b.runningSeconds && a.creator == b.creator
                && a.originalLink == b.originalLink && a.collection == b.collection && a.rights == b.rights
                && a.shot?.start == b.shot?.start && a.shot?.end == b.shot?.end
        }

        /// The credit line: the archive, and the film's original producer and collection.
        var credit: String {
            var parts = [MovingImageArchive.publisher]
            if let creator { parts.append(creator) }
            if let collection { parts.append(collection) }
            return parts.joined(separator: " / ") + (rights.map { " (\($0.replacingOccurrences(of: "_", with: " ")))" } ?? "")
        }
    }

    /// Read from the page's embedded data (its JSON sits in script strings, quotes escaped).
    static func source(html: String, clip: String?) -> Source {
        let text = html.replacingOccurrences(of: #"\""#, with: #"""#)
        func string(_ key: String) -> String? {
            Fetcher.matches(text, "\"\(key)\":\"((?:[^\"\\\\]|\\\\.)*)\"").first?.nilIfEmpty
        }
        var source = Source()
        source.title = string("sourceTitle")
        source.year = Fetcher.matches(text, #""sourceYear":(\d{4})"#).first.flatMap { Int($0) }
        source.runningSeconds = string("runningTime").flatMap(seconds)
        source.creator = string("creator")
        source.originalLink = string("source_url")
        source.collection = string("original_collection")
        source.rights = string("public_domain_status")
        if let clip, let at = text.range(of: "\"id\":\"\(clip)\"") {
            let after = String(text[at.upperBound...].prefix(800))
            if let start = Fetcher.matches(after, #""startSeconds":([\d.]+)"#).first.flatMap(Double.init),
               let end = Fetcher.matches(after, #""endSeconds":([\d.]+)"#).first.flatMap(Double.init) {
                source.shot = (start, end)
            }
        }
        return source
    }

    /// "1 hr 2 min 5 sec", "14 min 35 sec", "48 sec".
    static func seconds(_ running: String) -> Double? {
        var total = 0.0, found = false
        for (unit, scale) in [("hr", 3600.0), ("h", 3600), ("min", 60), ("sec", 1), ("s", 1)] {
            if let value = Fetcher.matches(running, #"(\d+)\s*"# + unit + #"\b"#).first.flatMap(Double.init) {
                total += value * scale; found = true
            }
        }
        return found ? total : nil
    }

    // MARK: Fetching

    /// What to take for an address: the whole film when its page is known and the film is within
    /// `longest` (or its length isn't given), else the one shot. The shot's in and out go in the notes.
    struct Plan: Equatable {
        var download: URL
        var whole: Bool
        var notes: String
    }

    static func plan(_ address: Address, source: Source?, pageURL: String, longest: Double) -> Plan? {
        let shotText = { (shot: (start: Double, end: Double)) in
            String(format: "%.1f–%.1f s", shot.start, shot.end)
        }
        var extra: [String] = []
        if let link = source?.originalLink { extra.append("Original: \(link)") }
        if let rights = source?.rights { extra.append("Rights: \(rights.replacingOccurrences(of: "_", with: " "))") }
        switch address {
        case .page(let slug, let clip):
            if let running = source?.runningSeconds, running > longest {
                guard let clip else { return nil }
                let length = ContactSheetMaker.timecode(running)
                return Plan(download: clipDownload(id: clip), whole: false,
                            notes: (["Only the shot the search found (\(pageURL)): the whole film runs \(length), over the limit."
                                     + (source?.shot.map { " It sits at \(shotText($0)) in the film." } ?? "")] + extra).joined(separator: " "))
            }
            let where_ = source?.shot.map { "The shot the search found is at \(shotText($0)) in the film (\(pageURL))." }
                ?? "The whole film (\(pageURL))."
            return Plan(download: sourceDownload(slug: slug), whole: true, notes: ([where_] + extra).joined(separator: " "))
        case .shot(let id):
            return Plan(download: clipDownload(id: id), whole: false, notes: "One shot (\(pageURL)); its film wasn't named.")
        }
    }
}

extension Fetcher {
    /// A Moving Image Archive shot or film: the film's page first (its length, producer and rights),
    /// then the whole film, or only the shot when the film is over the length limit. Straight
    /// downloads (the site's own redirects to its files), through the site's gate.
    func fetchArchive(_ candidate: Candidate, into folder: URL) async throws -> Fetched {
        guard let address = MovingImageArchive.address(candidate.url) else { throw Failure.unsupported("Not a Moving Image Archive address.") }
        var source: MovingImageArchive.Source?
        if case .page(let slug, let clip) = address, let html = try? await html(MovingImageArchive.page(slug: slug, clip: clip)) {
            source = MovingImageArchive.source(html: html, clip: clip)
        }
        guard let plan = MovingImageArchive.plan(address, source: source, pageURL: candidate.url, longest: options.longest) else {
            throw Failure.tooLong(source?.runningSeconds ?? options.longest)
        }
        let scratch = folder.appendingPathComponent(".fetching-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }
        var request = URLRequest(url: plan.download, timeoutInterval: 120)
        request.setValue(Self.browserAgent, forHTTPHeaderField: "User-Agent")
        let response = try await self.request(MovingImageArchive.site) { [request] session in try await session.download(for: request) }
        guard response.1 == 200 else {
            try? FileManager.default.removeItem(at: response.0)
            throw Failure.failed("The Moving Image Archive answered \(response.1).")
        }
        let file = scratch.appendingPathComponent("video.mp4")
        try FileManager.default.moveItem(at: response.0, to: file)
        let playable = try await Self.playable(file, ffmpeg: tools.ffmpeg, scratch: scratch)
        let length = try? await AVURLAsset(url: playable).load(.duration).seconds
        if let length, length < 1 { throw Failure.unsupported("That address is a picture or an empty file, not a video.") }
        let title = source?.title ?? candidate.title
        let stem = Self.filename(publisher: MovingImageArchive.publisher, title: title, id: Candidate.key(candidate.url))
        let destination = Self.unique(folder.appendingPathComponent(stem + "." + playable.pathExtension.lowercased()))
        try FileManager.default.moveItem(at: playable, to: destination)
        var info = Info(url: candidate.url, title: title, uploader: MovingImageArchive.publisher, channel: nil,
                        published: (source?.year).map(String.init) ?? candidate.published, duration: length, extractor: "MovingImageArchive")
        info.publisher = MovingImageArchive.publisher
        info.credit = source.map(\.credit) ?? MovingImageArchive.publisher
        info.notes = plan.notes
        info.tier = .media
        info.tierReason = "The \(MovingImageArchive.publisher): public-domain film archive"
        return Fetched(file: destination, info: info, media: .video)
    }
}

extension Array {
    var nilIfEmpty: Self? { isEmpty ? nil : self }
}
