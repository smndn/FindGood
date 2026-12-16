import Foundation
import AVFoundation
import ImageIO
import CutGoodCore

/// The download tools FindGood keeps for itself, so nothing needs installing: yt-dlp (which
/// reads YouTube and about a thousand other sites), Deno (the JavaScript runtime yt-dlp now
/// needs for YouTube's best formats), and bgutil's proof-of-origin token provider (a yt-dlp
/// plugin and its helper, which vouch to YouTube that requests come from a real player). Kept in
/// Application Support and updated every few days, because the sites change and an old yt-dlp
/// stops working. ffmpeg comes from Homebrew.
public actor FetchTools {
    public static let shared = FetchTools()

    public struct Paths: Sendable {
        public var ytDlp: URL
        public var deno: URL?
        public var ffmpeg: URL?
        /// The token helper and the folder holding its yt-dlp plugin; nil when they couldn't be had.
        public var pot: URL?
        public var plugins: URL?
    }

    public nonisolated let folder: URL
    private var ready: Paths?
    private var preparing: Task<Paths, Error>?

    init(folder: URL? = nil) {
        self.folder = folder ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("org.cutgood.findgood/bin", isDirectory: true)
    }

    static let ytDlpURL = URL(string: "https://github.com/yt-dlp/yt-dlp/releases/latest/download/yt-dlp_macos")!
    static let denoURL = URL(string: "https://github.com/denoland/deno/releases/latest/download/deno-aarch64-apple-darwin.zip")!
    static let potRelease = "https://github.com/jim60105/bgutil-ytdlp-pot-provider-rs/releases/latest/download/"
    /// How old yt-dlp may get before it updates itself.
    static let freshFor: TimeInterval = 3 * 24 * 3600

    /// The tools, downloading or updating them first when needed. One preparation at a time.
    public func paths(progress: (@Sendable (String) -> Void)? = nil) async throws -> Paths {
        if let ready { return ready }
        if let preparing { return try await preparing.value }
        let task = Task { try await prepare(progress: progress) }
        preparing = task
        defer { preparing = nil }
        let paths = try await task.value
        ready = paths
        return paths
    }

    private func prepare(progress: (@Sendable (String) -> Void)?) async throws -> Paths {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let ytDlp = folder.appendingPathComponent("yt-dlp"), deno = folder.appendingPathComponent("deno")
        let manager = FileManager.default
        if !manager.isExecutableFile(atPath: ytDlp.path) {
            progress?("Getting yt-dlp…")
            try await Self.download(Self.ytDlpURL, to: ytDlp)
        } else if let modified = (try? ytDlp.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate,
                  Date().timeIntervalSince(modified) > Self.freshFor {
            progress?("Updating yt-dlp…")
            // Its own updater; a failure (offline, say) keeps the copy it has.
            _ = try? await Downloads.run(ytDlp, ["-U"], timeout: 180)
            try? manager.setAttributes([.modificationDate: Date()], ofItemAtPath: ytDlp.path)
        }
        if !manager.isExecutableFile(atPath: deno.path) {
            progress?("Getting Deno for YouTube…")
            let zip = folder.appendingPathComponent("deno.zip")
            do {
                try await Self.download(Self.denoURL, to: zip, executable: false)
                _ = try await Downloads.run(URL(fileURLWithPath: "/usr/bin/ditto"), ["-x", "-k", zip.path, folder.path], timeout: 120)
                try? manager.removeItem(at: zip)
            } catch {
                // Without it YouTube still works, with fewer formats.
                try? manager.removeItem(at: zip)
            }
        }
        let (pot, plugins) = await preparePOT(progress: progress)
        return Paths(ytDlp: ytDlp, deno: manager.isExecutableFile(atPath: deno.path) ? deno : nil, ffmpeg: FFmpeg.executable,
                     pot: pot, plugins: plugins)
    }

    /// The token helper and its plugin, fetched once and refreshed weekly (they track YouTube's
    /// changes too). Optional: without them yt-dlp still works, just less trusted.
    private func preparePOT(progress: (@Sendable (String) -> Void)?) async -> (URL?, URL?) {
        let manager = FileManager.default
        let pot = folder.appendingPathComponent("bgutil-pot")
        let plugins = folder.deletingLastPathComponent().appendingPathComponent("yt-dlp-plugins", isDirectory: true)
        let plugin = plugins.appendingPathComponent("bgutil-ytdlp-pot-provider", isDirectory: true)
        let age = (try? pot.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate.map { Date().timeIntervalSince($0) }
        let stale = !manager.isExecutableFile(atPath: pot.path) || !manager.fileExists(atPath: plugin.path) || (age ?? .infinity) > 7 * 24 * 3600
        if stale {
            progress?("Getting YouTube's token helper…")
            let zip = folder.appendingPathComponent("pot.zip"), fresh = folder.appendingPathComponent("bgutil-pot.new")
            do {
                try await Self.download(URL(string: Self.potRelease + "bgutil-pot-macos-aarch64")!, to: fresh)
                try await Self.download(URL(string: Self.potRelease + "bgutil-ytdlp-pot-provider-rs.zip")!, to: zip, executable: false)
                try? manager.removeItem(at: plugin)
                try manager.createDirectory(at: plugin, withIntermediateDirectories: true)
                _ = try await Downloads.run(URL(fileURLWithPath: "/usr/bin/ditto"), ["-x", "-k", zip.path, plugin.path], timeout: 60)
                try? manager.removeItem(at: pot)
                try manager.moveItem(at: fresh, to: pot)
            } catch {
                // Keep whatever was there before.
                try? manager.removeItem(at: fresh)
            }
            try? manager.removeItem(at: zip)
        }
        let ready = manager.isExecutableFile(atPath: pot.path) && manager.fileExists(atPath: plugin.appendingPathComponent("yt_dlp_plugins").path)
        return ready ? (pot, plugins) : (nil, nil)
    }

    static func download(_ url: URL, to destination: URL, executable: Bool = true) async throws {
        let (file, response) = try await URLSession.shared.download(from: url)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw FindGoodError.invalid("Couldn't download \(url.lastPathComponent).") }
        try? FileManager.default.removeItem(at: destination)
        try FileManager.default.moveItem(at: file, to: destination)
        if executable { try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: destination.path) }
    }
}

/// Fetches one candidate into the Overlay library, whole: videos through yt-dlp at the best
/// quality offered (converted to HEVC only when macOS can't play what the site sent), photographs
/// straight from their address. Article pages are searched for the players in them.
public struct Fetcher: Sendable {
    public struct Options: Sendable {
        /// Longer videos are left on the web: a whole documentary is rarely worth the drive.
        public var longest: Double = 45 * 60
        /// Tallest picture fetched: the best a site offers up to 1080p (lower when that's all there is).
        public var tallest = 1080
        /// Browser whose YouTube sign-in to borrow (`safari`, `chrome`, `firefox`…); fewer bot checks.
        public var cookiesFrom: String?
        /// Other ways out, in order, used when this Mac is resting for a site (or a route before them is).
        public var routes: [Route] = []
        /// Downloads at once per site and route, where FindGood's setting differs from the gate's rule
        /// ("YouTube downloads at once", 2 by default). The cross-process gate caps all YouTube work at two.
        public var downloadsAtOnce: [String: Int] = ["youtube.com": Fetcher.defaultYouTubeDownloads]
        /// Searches at once per site and route ("YouTube searches at once", 2), in a lane of their own.
        public var searchesAtOnce: [String: Int] = ["youtube.com": Fetcher.defaultYouTubeSearches]
        /// The private Public Domain vault (`PublicDomainArchive`); empty: off.
        public var publicDomainURL: String = FindGoodSettings.defaultPublicDomainURL
        public init() {}
    }

    public static let defaultYouTubeDownloads = 2
    public static let defaultYouTubeSearches = 2

    /// Downloads at once for a site: FindGood's setting, else the gate's rule.
    public func downloadsAtOnce(_ site: String) -> Int {
        max(1, options.downloadsAtOnce[HostGate.site(ofKey: site)] ?? HostGate.rule(site).atOnce)
    }

    /// The lane and places at once for one yt-dlp run: a search (`ytsearch…`, a channel's own search,
    /// a flat listing) or a video's look and download.
    func lane(_ extra: [String], url: String, site: String) -> (lane: HostGate.Lane, atOnce: Int?) {
        let search = url.hasPrefix("ytsearch") || extra.contains("--flat-playlist")
        let key = HostGate.site(ofKey: site)
        return search ? (.search, options.searchesAtOnce[key]) : (.download, options.downloadsAtOnce[key])
    }

    /// What a site said about a video before fetching it.
    public struct Info: Sendable {
        public var url: String
        public var title: String?
        public var uploader: String?
        public var channel: String?
        /// `2024-03-11`.
        public var published: String?
        public var duration: Double?
        public var extractor: String?
        /// Who to name as the publisher, when the site says so itself (the Moving Image Archive).
        public var publisher: String?
        /// The credit line, and anything else worth keeping about where it came from.
        public var credit: String?
        public var notes: String?
        /// YouTube's channel id and @handle, its verified badge and follower count: read from the
        /// same look as the rest, no extra request.
        public var channelId: String?
        public var handle: String?
        public var verified: Bool?
        public var followers: Int?
        /// The source's tier, worked out from all that (`SourceList.judge`); nil when not judged.
        public var tier: SourceTier?
        public var tierReason: String?
        /// About how big the video is, when the site says (yt-dlp's `filesize`, else its estimate).
        public var size: Int64?
        /// The picture's size as the site lists its best format (yt-dlp's `width` × `height`, as shown), and
        /// whether the address is a YouTube Short; nil and false when it doesn't say.
        public var width: Int?
        public var height: Int?
        public var isShort = false
        /// The picture's shape before the download: by its size, else vertical for a Short; nil when unknown.
        public var shape: PictureShape? { PictureShape(width: width, height: height) ?? (isShort ? .portrait : nil) }
    }

    /// Where one fetch has got, for Gather's list of downloads: looking the video up, downloading it
    /// (into `scratch`, whose growing files say how much has come), or converting it on this Mac.
    public enum Stage: Sendable, Equatable {
        case lookingUp(route: String)
        case downloading(route: String, scratch: URL, expected: Int64?)
        case converting
    }

    /// How to judge a clip's source while fetching it: the library's source list, and what the
    /// candidate's beats name. A Tier 3 (creator) video is left on the web unless `creatorsToo`.
    public struct Judge: Sendable {
        public var sources: SourceList
        public var organisations: [String]
        /// Its beat was still short after the last round: fetch a creator's clip anyway, flagged.
        public var creatorsToo: Bool
        /// The shape of the video the hunt is for: a landscape video's turns a vertical video away (`Failure.vertical`),
        /// by the site's size before the download and by the file's after. Nil: any shape.
        public var picture: PictureShape?
        /// The fewest pixels a still may have on its long edge (`StillSize.usable`, with `picture`'s crop);
        /// a smaller one is deleted again (`Failure.smallStill`). Nil: only the old 400-pixel floor.
        public var stillMinPixels: Int?

        public init(sources: SourceList, organisations: [String] = [], creatorsToo: Bool = false, picture: PictureShape? = nil, stillMinPixels: Int? = nil) {
            self.sources = sources; self.organisations = organisations; self.creatorsToo = creatorsToo; self.picture = picture
            self.stillMinPixels = stillMinPixels
        }

        func verdict(_ info: Info, candidate: Candidate?, url: String) -> SourceVerdict {
            sources.judge(identity(info, candidate: candidate, url: url), organisations: organisations)
        }

        /// Why it is never used (a stock library, a blocked uploader), now the site has said who posted it.
        func blocked(_ info: Info, candidate: Candidate?, url: String) -> String? {
            sources.blocked(identity(info, candidate: candidate, url: url))
        }

        func identity(_ info: Info, candidate: Candidate?, url: String) -> SourceList.Identity {
            let page = candidate?.foundOn ?? (candidate.map { Candidate.key($0.url) != Candidate.key(url) ? $0.url : nil } ?? nil)
            return SourceList.Identity(url: info.url, title: info.title ?? candidate?.title, channel: info.channel ?? info.uploader,
                                       channelId: info.channelId, handle: info.handle, verified: info.verified, page: page,
                                       sourceKind: candidate?.sourceKind)
        }
    }

    public struct Fetched: Sendable {
        public var file: URL
        public var info: Info
        public var media: Candidate.Media
    }

    public enum Failure: Error, LocalizedError, Sendable {
        /// A creator's channel: creators aren't a source, so it is left on the web. Holds why.
        case creator(String)
        /// Never used: a stock library, or an uploader blocked for stock watermarks. Holds why.
        case stock(String)
        /// A vertical video, for a landscape video: left on the web, or deleted again once its file showed it. Holds why.
        case vertical(String)
        /// A still too small to use (`StillSize.usable`): deleted again. Holds why.
        case smallStill(String)
        /// A newsroom page with several videos: each becomes its own candidate.
        case gallery([String], credit: String?)
        /// Behind a sign-in (a media library): noted for fetching by hand.
        case signIn(String)
        /// The site is pushing back on one route (`site` is the gate's key: `youtube.com via Warehouse`); another route may do.
        case blocked(site: String, detail: String)
        /// Every route to the site is resting: nothing to try until `until`. The caller moves on.
        case resting(site: String, until: Date)
        /// The route's proxy can't be reached at all; the gate puts it away for a few minutes.
        case routeDown(String)
        case unsupported(String)
        case tooLong(Double)
        case failed(String)

        /// How a creator's clip left on the web is marked; a last-resort round looks for it.
        public static let creatorNote = "Creator channel: creators aren't a source, so it is left on the web"

        public var errorDescription: String? {
            switch self {
            case .blocked(let site, let detail): "\(site) asked FindGood to slow down: \(detail)"
            case .resting(let site, let until): "\(site) is resting on every route until \(until.formatted(date: .omitted, time: .shortened))."
            case .routeDown(let name): "\(name) can't be reached."
            case .unsupported(let detail): detail
            case .tooLong(let seconds): "Longer than the limit (\(Int(seconds / 60)) min), so left on the web."
            case .creator(let why): "\(Self.creatorNote) (\(why))."
            case .stock(let why): why
            case .vertical(let why): why
            case .smallStill(let why): why
            case .gallery(let videos, _): "A page with \(videos.count) videos: each is fetched on its own."
            case .signIn(let detail): detail
            case .failed(let detail): detail
            }
        }
    }

    public var tools: FetchTools.Paths
    public var gate: HostGate
    public var options: Options

    public init(tools: FetchTools.Paths, gate: HostGate, options: Options = Options()) {
        self.tools = tools; self.gate = gate; self.options = options
    }

    static let imageExtensions: Set<String> = ["jpg", "jpeg", "png", "webp", "tif", "tiff", "gif", "heic"]

    public static func looksLikeImage(_ url: String) -> Bool {
        imageExtensions.contains((URL(string: url)?.pathExtension ?? "").lowercased())
    }

    /// Into `folder`, named from the publisher and title. Throws `Failure`. With a `judge`, the
    /// source's tier is worked out and a creator's video is left on the web (`Failure.creator`).
    /// `downloaded` is called once a video is off the site, before it is converted (when macOS can't
    /// play it): the caller gives back its place at the site then, so local work never holds one.
    public func fetch(_ candidate: Candidate, into folder: URL, judge: Judge? = nil,
                      downloaded: @escaping @Sendable () async -> Void = {},
                      stage: @escaping @Sendable (Stage) async -> Void = { _ in }) async throws -> Fetched {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // The Public Domain vault first (Archive #1), then the Moving Image Archive, then everything else.
        if PublicDomainArchive.address(candidate.url, base: options.publicDomainURL) != nil { return try await fetchPublicDomain(candidate, into: folder) }
        if MovingImageArchive.address(candidate.url) != nil { return try await fetchArchive(candidate, into: folder) }
        // A Commons thumbnail or file page: its original file, at its own size, never the thumbnail.
        let address = candidate.media == .still || Self.looksLikeImage(candidate.url) ? await WikimediaCommons.original(candidate.url, fetcher: self) : candidate.url
        // Where it came from: the page a web photo's file is on (`foundOn`), else the address proposed.
        let page = address == candidate.url ? candidate.foundOn : candidate.url
        // A picture's address stays a picture: never "converted" into a one-frame video.
        if Self.looksLikeImage(address) {
            return try judged(try await fetchStill(address, into: folder, name: candidate.title ?? candidate.publisher, page: page, judge: judge), candidate: candidate, judge: judge)
        }
        if candidate.media == .still {
            do {
                return try judged(try await fetchStill(address, into: folder, name: candidate.title ?? candidate.publisher, page: page, judge: judge), candidate: candidate, judge: judge)
            } catch Failure.smallStill(let why) { throw Failure.smallStill(why) } catch {}
            if let found = try await pageImage(candidate.url) {
                let original = await WikimediaCommons.original(found, fetcher: self)
                return try judged(try await fetchStill(original, into: folder, name: candidate.title ?? candidate.publisher, page: candidate.url, judge: judge),
                                  candidate: candidate, judge: judge)
            }
        }
        do {
            return try await fetchVideo(candidate.url, into: folder, named: candidate, judge: judge, downloaded: downloaded, stage: stage)
        } catch Failure.unsupported(let detail) {
            let html = try await html(candidate.url)
            let players = Self.embeds(in: html, base: candidate.url)
            // A listed newsroom's page is the subject's own: every video on it is wanted, each a
            // candidate of its own, with the page's licence wording as their credit.
            if let room = judge?.sources.newsroom(for: candidate.url) {
                if players.isEmpty, Self.needsSignIn(html) { throw Failure.signIn(Self.signInNote(room.org, candidate.url)) }
                let credit = Self.licence(html)
                if players.count > 1 { throw Failure.gallery(players, credit: credit) }
                guard let only = players.first else { throw Failure.unsupported("No video on that \(room.org) page.") }
                var fetched = try await fetchVideo(only, into: folder, named: candidate, judge: judge, downloaded: downloaded, stage: stage)
                fetched.info.credit = fetched.info.credit ?? credit
                return fetched
            }
            if players.isEmpty, Self.needsSignIn(html) { throw Failure.signIn(Self.signInNote(nil, candidate.url)) }
            // An article: the player in it whose title matches the article's, never a sidebar video.
            let heading = [candidate.title, Self.metaContent(html, ["og:title", "twitter:title"]).first, Self.matches(html, "<title>([^<]+)</title>").first]
                .compactMap { $0 }.joined(separator: " ")
            var creator: String?
            for embedded in players.prefix(5) {
                // A page's own video element or og:video is its video; a player needs its title to agree.
                if !Self.isOwnPlayer(embedded, html: html) {
                    guard let info = try? await info(embedded), Self.titlesAgree(info.title ?? "", heading) else { continue }
                }
                do { return try await fetchVideo(embedded, into: folder, named: candidate, judge: judge, downloaded: downloaded, stage: stage) }
                catch Failure.creator(let why) { creator = why }
                catch {}
            }
            if let creator { throw Failure.creator(creator) }
            throw Failure.unsupported(players.isEmpty ? "No video player on that page." : "The page's players didn't match its story: \(detail)")
        }
    }

    /// A fetched still with its source judged (stills are never left on the web for being a
    /// creator's). One from a blocked source is deleted again (`Failure.stock`).
    func judged(_ fetched: Fetched, candidate: Candidate, judge: Judge?) throws -> Fetched {
        guard let judge else { return fetched }
        if let why = judge.blocked(fetched.info, candidate: candidate, url: fetched.info.url) {
            try? FileManager.default.removeItem(at: fetched.file)
            throw Failure.stock(why)
        }
        var fetched = fetched
        let verdict = judge.verdict(fetched.info, candidate: candidate, url: fetched.info.url)
        fetched.info.tier = verdict.tier
        fetched.info.tierReason = verdict.reason
        return fetched
    }

    // MARK: Newsrooms

    /// A page asking for a sign-in before its media: a login form or the words for one.
    static func needsSignIn(_ html: String) -> Bool {
        let text = html.lowercased()
        return ["log in to download", "login to download", "sign in to download", "register to download", "please log in", "please sign in",
                "login required", "sign-in required", "log in to view", "sign in to view", "members only", "registered media only",
                "accredited media only"].contains(where: text.contains)
            || text.range(of: #"<input[^>]+type=["']password["']"#, options: .regularExpression) != nil
    }

    static func signInNote(_ org: String?, _ url: String) -> String {
        "Fetch by hand: \(org.map { "\($0)'s media library" } ?? "the page") needs a sign-in (\(url))."
    }

    /// The licence or credit wording a press page shows: "For editorial use only", "Courtesy of
    /// Qantas". At most a sentence; nil when there is none.
    static func licence(_ html: String) -> String? {
        var text = html.replacingOccurrences(of: #"<(script|style)[\s\S]*?</\1>"#, with: " ", options: [.regularExpression, .caseInsensitive])
        text = text.replacingOccurrences(of: "<[^>]+>", with: "\n", options: .regularExpression)
        for (entity, plain) in [("&amp;", "&"), ("&nbsp;", " "), ("&copy;", "©"), ("&#169;", "©"), ("&rsquo;", "'"), ("&#39;", "'"), ("&quot;", "\"")] {
            text = text.replacingOccurrences(of: entity, with: plain)
        }
        let sentences = text.components(separatedBy: CharacterSet(charactersIn: "\n.!?"))
            .map { $0.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression).trimmingCharacters(in: .whitespaces) }
            .filter { $0.count >= 6 && $0.count <= 300 }
        for words in ["editorial use", "editorial purposes", "royalty-free", "royalty free", "media use", "courtesy of", "©", "copyright", "credit:"] {
            if let sentence = sentences.first(where: { $0.lowercased().contains(words) }) { return String(sentence.prefix(200)) }
        }
        return nil
    }

    /// The page names this file as its video (og:video, a `<video>` source, a post quoted in the
    /// story), not a player for some other video.
    static func isOwnPlayer(_ url: String, html: String) -> Bool {
        (metaContent(html, ["og:video", "og:video:url", "og:video:secure_url"]) + matches(html, #"<(?:video|source)[^>]+src=["']([^"']+)["']"#))
            .contains { url.hasSuffix($0) || $0.hasSuffix(url) } || socialEmbeds(html).contains(url)
    }

    /// Tweets and Instagram posts quoted in a story: the embed blockquotes, not share links.
    static func socialEmbeds(_ html: String) -> [String] {
        let quotes = matches(html, #"(<blockquote[^>]+class=["'][^"']*(?:twitter-tweet|instagram-media)[\s\S]*?</blockquote>)"#).joined(separator: " ")
        let tweets = matches(quotes, #"((?:twitter|x)\.com/[A-Za-z0-9_]+/status/\d+)"#).map { "https://" + $0 }
        let posts = matches(quotes, #"(instagram\.com/(?:p|reel)/[A-Za-z0-9_-]+)"#).map { "https://www." + $0 }
        var seen = Set<String>()
        return (tweets + posts).filter { seen.insert($0).inserted }
    }

    /// Enough of the video's title in the page's: at least half its distinctive words, or three.
    static func titlesAgree(_ title: String, _ page: String) -> Bool {
        func words(_ text: String) -> Set<String> {
            Set(text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init).filter { $0.count > 2 && !OwnFootage.stop.contains($0) })
        }
        let own = words(title), theirs = words(page)
        guard !own.isEmpty else { return false }
        let shared = own.intersection(theirs).count
        return shared >= 3 || Double(shared) / Double(own.count) >= 0.5
    }

    // MARK: Video

    /// This Mac first, then each route in order.
    public var routes: [Route] {
        var routes = options.routes
        if !routes.contains(where: \.isDirect) { routes.insert(.home, at: 0) }
        if let preferred = DownloadPreferences.defaults.string(forKey: "defaultDownloadRoute"),
           let index = routes.firstIndex(where: { $0.key("route") == preferred }) { routes.insert(routes.remove(at: index), at: 0) }
        return routes
    }

    /// The route for a site now: the first not resting. Throws `Failure.resting` when every one is.
    public func route(forSite site: String) async throws -> Route {
        if let route = await gate.route(for: site, among: routes) { return route }
        throw Failure.resting(site: site, until: await gate.wakes(site, among: routes) ?? Date().addingTimeInterval(HostGate.away))
    }

    /// One yt-dlp run on a route, through the gate: a turn at the site, the site rested on that
    /// route when it pushes back, and the route put away when it failed because its proxy can't be
    /// reached. Other failures come back in the result.
    func ytDlpRun(_ extra: [String], url: String, site: String, route: Route, timeout: TimeInterval) async throws -> Downloads.Result {
        let key = route.key(site)
        let address: String?
        do { address = route.usb == true ? try await USBInterface.detect().address : nil }
        catch { try await checkReachable(route); throw error }
        // Searches have their own places at the site, so the finder's searches never queue behind long downloads.
        let (lane, atOnce) = lane(extra, url: url, site: site)
        do { try await gate.enter(key, lane: lane, atOnce: atOnce) }
        catch RouteFailure.blocked(let site, let detail) { throw Failure.blocked(site: site, detail: detail) }
        let permit: YouTubePermit?
        do { permit = HostGate.site(ofKey: site) == "youtube.com" ? try await YouTubePermit.acquire(route: route) : nil }
        catch { await gate.leave(key, lane: lane); throw error }
        defer { permit?.release() }
        if let until = await gate.restingUntil(key) {
            await gate.leave(key, lane: lane)
            throw Failure.blocked(site: key, detail: "resting until \(until)")
        }
        let result: Downloads.Result
        do {
            result = try await Downloads.run(tools.ytDlp, try ytDlp(extra, url: url, route: route, sourceAddress: address), timeout: timeout)
        } catch {
            await gate.leave(key, lane: lane)
            try Task.checkCancellation()
            try await checkReachable(route)
            throw error
        }
        let blocked = result.status != 0 && Self.looksBlocked(result.stderr)
        await gate.leave(key, lane: lane, blocked: blocked)
        if blocked { throw Failure.blocked(site: key, detail: Self.reason(result.stderr)) }
        if result.status != 0 { try await checkReachable(route) }
        return result
    }

    /// After a failure through a proxy: when the proxy itself doesn't answer, the route is put
    /// away for a few minutes and `Failure.routeDown` thrown, so the work moves to the next route
    /// instead of failing.
    func checkReachable(_ route: Route) async throws {
        guard !route.isDirect, !Task.isCancelled, await !route.reachable() else { return }
        await gate.down(route)
        throw Failure.routeDown(route.name)
    }

    /// One of FindGood's own requests (a page, a picture, a file) on the site's route, through the
    /// gate, like yt-dlp's: an HTTP 429 rests the site on that route, a proxy that doesn't answer
    /// puts the route away. Returns what came back and its HTTP status.
    func request<Body: Sendable>(_ site: String, _ send: @Sendable (URLSession) async throws -> (Body, URLResponse)) async throws -> (Body, Int) {
        let route = try await route(forSite: site)
        let key = route.key(site)
        do { try await gate.enter(key) }
        catch RouteFailure.blocked(let site, let detail) { throw Failure.blocked(site: site, detail: detail) }
        let response: (Body, URLResponse)
        do { response = try await send(route.session) } catch {
            await gate.leave(key)
            if Task.isCancelled { throw CancellationError() }
            try await checkReachable(route)
            throw Failure.failed(error.localizedDescription)
        }
        let status = (response.1 as? HTTPURLResponse)?.statusCode ?? 0
        await gate.leave(key, blocked: status == 429)
        if status == 429 { throw Failure.blocked(site: key, detail: "HTTP 429") }
        return (response.0, status)
    }

    func ytDlp(_ extra: [String], url: String, route: Route = .home, sourceAddress: String? = nil) throws -> [String] {
        try YTDLPArguments.make(extra, url: url, route: route, sourceAddress: sourceAddress, cookiesFrom: options.cookiesFrom,
                               deno: tools.deno, ffmpeg: tools.ffmpeg, pot: tools.pot, plugins: tools.plugins)
    }

    /// What the site says the video is, without fetching it.
    public func info(_ url: String) async throws -> Info {
        try await info(url, route: try await route(forSite: HostGate.site(url)))
    }

    func info(_ url: String, route: Route) async throws -> Info {
        let result = try await ytDlpRun(["-J", "--skip-download"], url: url, site: HostGate.site(url), route: route, timeout: 120)
        if result.status != 0 {
            let reason = Self.reason(result.stderr)
            if result.stderr.contains("Unsupported URL") || result.stderr.contains("No video formats found") { throw Failure.unsupported(reason) }
            throw Failure.failed(reason)
        }
        guard let object = try? JSONSerialization.jsonObject(with: Data(result.stdout.utf8)) as? [String: Any] else { throw Failure.failed("yt-dlp said nothing readable.") }
        if object["_type"] as? String == "playlist" { throw Failure.unsupported("That address is a playlist, not one video.") }
        return Self.info(object, url: url)
    }

    static func info(_ object: [String: Any], url: String) -> Info {
        let date = (object["upload_date"] as? String).flatMap { day -> String? in
            guard day.count == 8 else { return nil }
            return "\(day.prefix(4))-\(day.dropFirst(4).prefix(2))-\(day.suffix(2))"
        }
        var info = Info(url: object["webpage_url"] as? String ?? url, title: object["title"] as? String,
                        uploader: object["uploader"] as? String, channel: object["channel"] as? String,
                        published: date, duration: Classifier.number(object["duration"]), extractor: object["extractor_key"] as? String)
        info.channelId = (object["channel_id"] as? String)?.nilIfEmpty
        info.handle = (object["uploader_id"] as? String).flatMap { $0.hasPrefix("@") ? $0 : nil }
        info.verified = object["channel_is_verified"] as? Bool
        info.followers = (object["channel_follower_count"] as? NSNumber)?.intValue
        info.size = ((object["filesize"] ?? object["filesize_approx"]) as? NSNumber)?.int64Value
        info.width = (object["width"] as? NSNumber)?.intValue
        info.height = (object["height"] as? NSNumber)?.intValue
        info.isShort = Hunter.isShort(info.url) || Hunter.isShort(url)
        return info
    }

    /// A bare file (no site said who made it) takes the finder's publisher and title.
    func fetchVideo(_ url: String, into folder: URL, named candidate: Candidate? = nil, judge: Judge? = nil,
                    downloaded: @escaping @Sendable () async -> Void = {},
                    stage: @escaping @Sendable (Stage) async -> Void = { _ in }) async throws -> Fetched {
        // One route for both the look and the download: a video's stream addresses are tied to the address that asked.
        let route = try await route(forSite: HostGate.site(url))
        await stage(.lookingUp(route: route.name))
        var info = try await info(url, route: route)
        if info.extractor == "Generic" || info.uploader == nil && info.channel == nil, let candidate {
            info.uploader = candidate.publisher ?? info.uploader
            info.title = candidate.title ?? info.title
        }
        if let duration = info.duration, duration > options.longest { throw Failure.tooLong(duration) }
        if let duration = info.duration, duration < 1 { throw Failure.unsupported("That address is a picture or an empty file, not a video.") }
        if let judge {
            // Who posted it, from the site's own answer: overrides whatever the finder called it.
            if let why = judge.blocked(info, candidate: candidate, url: url) { throw Failure.stock(why) }
            let verdict = judge.verdict(info, candidate: candidate, url: url)
            info.tier = verdict.tier
            info.tierReason = verdict.reason
            if verdict.tier == .creator, !judge.creatorsToo { throw Failure.creator(verdict.reason) }
            // Vertical by the site's own size (a Short): not downloaded for a landscape video.
            if judge.picture?.allows(info.shape, isStill: false) == false { throw Failure.vertical(Self.verticalNote(info.width, info.height)) }
        }
        let stem = Self.filename(publisher: info.channel ?? info.uploader, title: info.title, id: Candidate.key(info.url))
        let scratch = folder.appendingPathComponent(".fetching-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }
        // Tallest first, then H.264 over VP9/AV1 at the same height, AAC audio: what macOS plays.
        await stage(.downloading(route: route.name, scratch: scratch, expected: info.size))
        let format = tools.ffmpeg == nil ? ["-f", "b"] : ["-S", "res:\(options.tallest),vcodec:h264,fps,acodec:m4a", "--merge-output-format", "mp4"]
        let result = try await ytDlpRun(format + ["-o", scratch.appendingPathComponent("video.%(ext)s").path], url: info.url, site: HostGate.site(url),
                                        route: route, timeout: 3 * 3600)
        if result.status != 0 { throw Failure.failed(Self.reason(result.stderr)) }
        guard let file = (try? FileManager.default.contentsOfDirectory(at: scratch, includingPropertiesForKeys: nil))?
            .first(where: { $0.lastPathComponent.hasPrefix("video.") && !$0.lastPathComponent.hasSuffix(".part") }) else {
            throw Failure.failed("yt-dlp finished but left no video.")
        }
        // Off the site: converting and reading it are this Mac's own work.
        await downloaded()
        let playable = try await Self.playable(file, ffmpeg: tools.ffmpeg, scratch: scratch) { await stage(.converting) }
        if let length = try? await AVURLAsset(url: playable).load(.duration).seconds, length < 1 {
            throw Failure.unsupported("That address is a picture or an empty file, not a video.")
        }
        // The file itself, as shown: a vertical one the site didn't say was is thrown out (with the scratch folder).
        if let picture = judge?.picture, let shown = try? await MediaProbe.probe(playable), !picture.allows(shown.shape, isStill: false) {
            throw Failure.vertical(Self.verticalNote(shown.width, shown.height))
        }
        let destination = Self.unique(folder.appendingPathComponent(stem + "." + playable.pathExtension.lowercased()))
        try FileManager.default.moveItem(at: playable, to: destination)
        return Fetched(file: destination, info: info, media: .video)
    }

    /// Why a vertical video is left out: "Vertical video (1080×1920): this video is landscape, so it isn't used."
    static func verticalNote(_ width: Int?, _ height: Int?) -> String {
        let size = width.flatMap { w in height.map { " (\(w)×\($0))" } } ?? ""
        return "Vertical video\(size): this video is landscape, so it isn’t used."
    }

    /// The file as macOS can open it: as fetched when it plays, else converted to HEVC (on the
    /// Mac's media engine, a few times faster than real time) with AAC sound.
    static func playable(_ file: URL, ffmpeg: URL?, scratch: URL, converting: @Sendable () async -> Void = {}) async throws -> URL {
        if await opens(file) { return file }
        await converting()
        guard let ffmpeg else { throw Failure.failed("macOS can't play this video's format, and converting it needs ffmpeg (brew install ffmpeg).") }
        let converted = scratch.appendingPathComponent("converted.mp4")
        let result = try await Downloads.run(ffmpeg, ["-nostdin", "-v", "error", "-y", "-i", file.path, "-map", "0:v:0", "-map", "0:a:0?",
                                                      "-c:v", "hevc_videotoolbox", "-q:v", "72", "-tag:v", "hvc1",
                                                      "-c:a", "aac", "-b:a", "192k", "-movflags", "+faststart", converted.path], timeout: 6 * 3600)
        guard result.status == 0, await opens(converted) else { throw Failure.failed("Couldn't convert the video: \(reason(result.stderr))") }
        try? FileManager.default.removeItem(at: file)
        return converted
    }

    /// AVFoundation can decode a frame: the same test Final Cut and CutGood would put it to.
    static func opens(_ file: URL) async -> Bool {
        let asset = AVURLAsset(url: file)
        guard (try? await asset.load(.isPlayable)) == true, let duration = try? await asset.load(.duration) else { return false }
        let generator = AVAssetImageGenerator(asset: asset)
        generator.maximumSize = CGSize(width: 320, height: 320)
        let time = CMTime(seconds: min(1, max(0, duration.seconds / 2)), preferredTimescale: 600)
        return (try? await generator.image(at: time)) != nil
    }

    // MARK: Stills

    /// A photo at its full size where the address is a site's resized copy (`WebPhoto.fullSize`: WordPress's
    /// `-300x200`, a resizing query), else as it is: the full one tried first, the copy if that fails.
    func fetchStill(_ address: String, into folder: URL, name: String?, page: String? = nil, judge: Judge? = nil) async throws -> Fetched {
        if let full = WebPhoto.fullSize(address), let fetched = try? await fetchImage(full, into: folder, name: name, page: page, judge: judge) { return fetched }
        return try await fetchImage(address, into: folder, name: name, page: page, judge: judge)
    }

    /// The picture at `address` into `folder`. With a `judge` that names a minimum (`stillMinPixels`), one too
    /// small for the video (`StillSize.usable`) is deleted again (`Failure.smallStill`).
    func fetchImage(_ address: String, into folder: URL, name: String?, page: String? = nil, judge: Judge? = nil) async throws -> Fetched {
        guard let url = URL(string: address) else { throw Failure.failed("Not a web address: \(address)") }
        var request = URLRequest(url: url, timeoutInterval: 60)
        request.setValue(Self.browserAgent, forHTTPHeaderField: "User-Agent")
        let response = try await self.request(HostGate.site(address)) { [request] session in try await session.download(for: request) }
        guard response.1 == 200 else {
            try? FileManager.default.removeItem(at: response.0)
            throw Failure.failed("The picture's address answered \(response.1).")
        }
        guard let source = CGImageSourceCreateWithURL(response.0 as CFURL, nil), let type = CGImageSourceGetType(source) as String?,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int else {
            try? FileManager.default.removeItem(at: response.0)
            throw Failure.failed(Self.notAPicture)
        }
        var (w, h) = (width, properties[kCGImagePropertyPixelHeight] as? Int ?? 0)
        if let orientation = properties[kCGImagePropertyOrientation] as? Int, orientation >= 5 { swap(&w, &h) }
        if let failure = Self.stillTooSmall(width: w, height: h, judge: judge) {
            try? FileManager.default.removeItem(at: response.0)
            throw failure
        }
        let ext = ["public.jpeg": "jpg", "public.png": "png", "org.webmproject.webp": "webp", "public.tiff": "tif", "public.heic": "heic",
                   "com.compuserve.gif": "gif"][type] ?? (url.pathExtension.isEmpty ? "jpg" : url.pathExtension.lowercased())
        let destination = Self.unique(folder.appendingPathComponent(Self.filename(publisher: nil, title: name ?? url.deletingPathExtension().lastPathComponent,
                                                                                   id: Candidate.key(address)) + "." + ext))
        try FileManager.default.moveItem(at: response.0, to: destination)
        return Fetched(file: destination, info: Info(url: page ?? address, title: name), media: .still)
    }

    static let notAPicture = "That address isn't a picture, or it's under 400 pixels wide: too small to use."

    /// Why a fetched picture isn't kept, the same for every still wherever it came from (Commons, a press page, the
    /// open web): under 400 pixels wide (under the photo round's floor, when an old subject's is lower), or too small
    /// for `judge`'s minimum (`StillSize.usable`, with the crop to the video's frame). Nil when it is kept.
    static func stillTooSmall(width: Int, height: Int, judge: Judge?) -> Failure? {
        guard width >= min(400, judge?.stillMinPixels ?? 400) else { return .failed(notAPicture) }
        guard let least = judge?.stillMinPixels, height > 0 else { return nil }
        return StillSize.usable(width: width, height: height, min: least, picture: judge?.picture) ? nil : .smallStill(smallStillNote(width, height, min: least))
    }

    /// Why a still was turned away: "Too small: 1200×800; a still needs 1000 pixels on its long edge, and enough left once cropped to the video's frame."
    static func smallStillNote(_ width: Int, _ height: Int, min: Int) -> String {
        "Too small: \(StillSize.words(width: width, height: height)); a still needs \(min) pixels on its long edge, and enough left once cropped to the video's frame."
    }

    /// The page's main picture (`og:image`), for a still proposed as a page.
    func pageImage(_ page: String) async throws -> String? {
        guard let html = try? await html(page) else { return nil }
        return Self.metaContent(html, ["og:image", "twitter:image"]).first.flatMap { Self.absolute($0, base: page) }
    }

    // MARK: Pages

    static let browserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/19.0 Safari/605.1.15"

    func html(_ page: String) async throws -> String {
        guard let url = URL(string: page) else { throw Failure.failed("Not a web address.") }
        var request = URLRequest(url: url, timeoutInterval: 45)
        request.setValue(Self.browserAgent, forHTTPHeaderField: "User-Agent")
        let data: Data
        do {
            (data, _) = try await self.request(HostGate.site(page)) { [request] session in try await session.data(for: request) }
        } catch Failure.failed {
            throw Failure.failed("The page didn't load.")
        }
        return String(decoding: data.prefix(3_000_000), as: UTF8.self)
    }

    /// Videos an article carries: `og:video`, `<video>` sources, YouTube, Vimeo and Dailymotion
    /// players, and media file addresses in its scripts. Best guesses first.
    static func embeds(in html: String, base: String) -> [String] {
        var found: [String] = []
        func add(_ url: String?) {
            guard let url, let absolute = absolute(url.replacingOccurrences(of: "\\/", with: "/").replacingOccurrences(of: "&amp;", with: "&"), base: base),
                  !found.contains(where: { Candidate.key($0) == Candidate.key(absolute) }) else { return }
            found.append(absolute)
        }
        // The page's own video first, then embedded players; plain links to other videos never.
        for url in metaContent(html, ["og:video", "og:video:url", "og:video:secure_url", "twitter:player:stream"]) { add(url) }
        for url in matches(html, #"<(?:video|source)[^>]+src=["']([^"']+)["']"#) { add(url) }
        // Posts embedded in the story (a tweet or Instagram post quoted in the article).
        for url in socialEmbeds(html) { add(url) }
        for id in matches(html, #"<iframe[^>]+src=["'][^"']*youtube(?:-nocookie)?\.com/embed/([A-Za-z0-9_-]{11})"#) { add("https://www.youtube.com/watch?v=\(id)") }
        for id in matches(html, #"<iframe[^>]+src=["'][^"']*player\.vimeo\.com/video/(\d+)"#) { add("https://vimeo.com/\(id)") }
        for id in matches(html, #"<iframe[^>]+src=["'][^"']*dailymotion\.com/embed/video/([A-Za-z0-9]+)"#) { add("https://www.dailymotion.com/video/\(id)") }
        for url in matches(html, #"["'](https?:[^"'\s]+?\.(?:mp4|m3u8|mov)(?:\?[^"'\s]*)?)["']"#) { add(url) }
        // Players written in by script: an embed address anywhere, last.
        for id in matches(html, #"youtube(?:-nocookie)?\.com/embed/([A-Za-z0-9_-]{11})"#) { add("https://www.youtube.com/watch?v=\(id)") }
        return found
    }

    static func metaContent(_ html: String, _ names: [String]) -> [String] {
        names.flatMap { name in
            matches(html, #"<meta[^>]+(?:property|name)=["']"# + NSRegularExpression.escapedPattern(for: name) + #"["'][^>]+content=["']([^"']+)["']"#)
                + matches(html, #"<meta[^>]+content=["']([^"']+)["'][^>]+(?:property|name)=["']"# + NSRegularExpression.escapedPattern(for: name) + #"["']"#)
        }
    }

    static func matches(_ text: String, _ pattern: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return [] }
        let ns = text as NSString
        return regex.matches(in: text, range: NSRange(location: 0, length: ns.length)).compactMap {
            $0.numberOfRanges > 1 && $0.range(at: 1).location != NSNotFound ? ns.substring(with: $0.range(at: 1)) : nil
        }
    }

    static func absolute(_ url: String, base: String) -> String? {
        if url.hasPrefix("//") { return "https:" + url }
        if url.hasPrefix("http://") || url.hasPrefix("https://") { return url }
        return URL(string: url, relativeTo: URL(string: base))?.absoluteURL.absoluteString
    }

    // MARK: Helpers

    /// `Publisher - Title [key]`, safe on any drive (no slashes or colons), at most about 150 characters.
    static func filename(publisher: String?, title: String?, id: String) -> String {
        func clean(_ text: String, _ limit: Int) -> String {
            let safe = text.replacingOccurrences(of: "[/\\\\:*?\"<>|\\n\\r\\t]+", with: " ", options: .regularExpression)
                .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression).trimmingCharacters(in: .whitespaces.union(CharacterSet(charactersIn: ".")))
            return String(safe.prefix(limit)).trimmingCharacters(in: .whitespaces)
        }
        let short = id.hasPrefix("youtube:") ? String(id.dropFirst(8)) : String(Fingerprint.short(id))
        let parts = [publisher.map { clean($0, 40) }, title.map { clean($0, 100) }].compactMap { $0 }.filter { !$0.isEmpty }
        return (parts.isEmpty ? "Found" : parts.joined(separator: " - ")) + " [\(short)]"
    }

    static func unique(_ url: URL) -> URL {
        var candidate = url, n = 2
        let stem = url.deletingPathExtension().lastPathComponent, folder = url.deletingLastPathComponent()
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = folder.appendingPathComponent("\(stem) \(n)").appendingPathExtension(url.pathExtension)
            n += 1
        }
        return candidate
    }

    /// YouTube's bot check, rate limits, and other "slow down" answers.
    static func looksBlocked(_ stderr: String) -> Bool {
        let text = stderr.lowercased()
        return ["sign in to confirm", "http error 429", "too many requests", "rate-limit", "rate limit", "confirm you’re not a bot",
                "not a bot", "try again later", "temporarily blocked"].contains(where: text.contains)
    }

    /// yt-dlp's last error line, without the prefix.
    static func reason(_ stderr: String) -> String {
        let lines = stderr.split(whereSeparator: \.isNewline).map(String.init)
        let line = lines.last { $0.hasPrefix("ERROR:") } ?? lines.last ?? "no reason given"
        return String(line.replacingOccurrences(of: "ERROR: ", with: "").prefix(300))
    }
}

extension Fingerprint {
    /// Eight characters of a key, for file names.
    static func short(_ key: String) -> Substring {
        var hash: UInt64 = 1469598103934665603
        for byte in key.utf8 { hash = (hash ^ UInt64(byte)) &* 1099511628211 }
        return String(hash, radix: 36).prefix(8)
    }
}

/// Child processes for the fetcher: output collected, stopped on cancel or after a timeout.
enum Downloads {
    struct Result: Sendable {
        var status: Int32
        var stdout: String
        var stderr: String
    }

    static func run(_ executable: URL, _ arguments: [String], timeout: TimeInterval) async throws -> Result {
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("findgood-run-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }
        let input = scratch.appendingPathComponent("in")
        FileManager.default.createFile(atPath: input.path, contents: nil)
        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin" + (environment["PATH"].map { ":" + $0 } ?? "")
        let ran = try await AIClient.run(executable, arguments: arguments, environment: environment, input: input, directory: scratch, timeout: timeout)
        return Result(status: ran.status, stdout: ran.stdout, stderr: ran.stderr)
    }
}

extension Route {
    /// Where the web sees this route coming from: its address and the network that owns it
    /// ("AS38195 Superloop", a home line; a hosting company means YouTube will distrust it).
    public struct Exit: Sendable, Equatable {
        public var address: String
        public var network: String
        public var place: String
    }

    public func exit() async -> Exit? {
        if usb == true {
            guard let status = await DownloadRouteReport.check(routes: [self]).first, let ip = status.ip else { return nil }
            return Exit(address: ip, network: "iPhone USB", place: "")
        }
        var arguments = ["-s", "--max-time", "20"]
        if let proxy { arguments += ["-x", proxy] }
        guard let result = try? await Downloads.run(URL(fileURLWithPath: "/usr/bin/curl"), arguments + ["https://ipinfo.io/json"], timeout: 30),
              result.status == 0,
              let object = try? JSONSerialization.jsonObject(with: Data(result.stdout.utf8)) as? [String: Any],
              let address = object["ip"] as? String else { return nil }
        let place = [object["city"] as? String, object["country"] as? String].compactMap { $0 }.joined(separator: ", ")
        return Exit(address: address, network: object["org"] as? String ?? "", place: place)
    }
}

/// Places taken for one download (the site's turn, then a fetch slot), given back once, as soon as
/// the file is off the site, whatever comes after: converting, reading scenes, contact sheets and
/// the transcript are this Mac's own work and never hold a place another download could use.
actor DownloadSlots {
    private var held: [Limiter]

    private init(_ held: [Limiter]) { self.held = held }

    /// Takes a place in each, in order.
    static func take(_ limiters: [Limiter]) async -> DownloadSlots {
        for limiter in limiters { await limiter.acquire() }
        return DownloadSlots(limiters)
    }

    /// Gives every place back; again does nothing.
    func give() async {
        let places = held
        held = []
        for limiter in places.reversed() { await limiter.release() }
    }

    var holding: Bool { !held.isEmpty }
}

extension Fetcher {
    /// Bytes in a fetch's scratch folder so far: the partial files yt-dlp is writing (`.part`, the
    /// video and sound apart), read once a second or so while a download runs.
    public static func bytesSoFar(_ scratch: URL) -> Int64 {
        let files = (try? FileManager.default.contentsOfDirectory(at: scratch, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        return files.reduce(0) { $0 + Int64((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
    }
}
