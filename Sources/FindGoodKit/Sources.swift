import Foundation
import CutGoodCore

/// How far a source is trusted, decided by FindGood from who published the clip, never taken
/// from the finder's own word for it.
///
/// 1. Media and the subject itself: news outlets and broadcasters and their archives, film and
///    newsreel archives (the Moving Image Archive, British Pathé, AP, Reuters, NFSA), and the
///    subject's own channels, newsrooms, sites and press material.
/// 2. Other institutions: museums, governments, universities, trade press.
/// 3. Unknown: anyone FindGood doesn't know, an unknown YouTube channel or site. Judged by the
///    picture, not the uploader (Simon, 2026-10-12: "a random channel uploading 2004 American Airlines
///    commercials is completely fine"): fetched and checked like any other, and counted when the check
///    says it is clean footage. The check turns a creator's own video (talking to camera, a vlog) into Tier 4.
/// 4. Creators: individual creators, reviewers, vloggers, spotters, explainer channels, by their title
///    or a denylist. Not a source (Simon, 2026-10-07): never fetched, offered or counted.
///    A record saved before 2026-10-12 whose uploader was a creator only for being unknown ("Unknown YouTube
///    channel: …") reads as unknown again (`reread`), so the clips already fetched for earlier videos come back.
///
/// Stored and sent as numbers: a creator stays 3, as saved records and CutGood (`GJHuntResult.isCreator`) have
/// always read it, and unknown is the new 4, so no older file or build ever reads an unknown uploader as a
/// creator or the other way round. Their trust order (`order`, and what the finder is shown) is 1, 2, 3 unknown, 4 creator.
public enum SourceTier: Int, Codable, CaseIterable, Comparable, Sendable {
    case media = 1
    case institution = 2
    case creator = 3
    case unknown = 4

    /// Trust order, best first: media 1, institution 2, unknown 3, creator 4. Sorting and the finder's rows use it.
    public var order: Int {
        switch self {
        case .media: 1
        case .institution: 2
        case .unknown: 3
        case .creator: 4
        }
    }

    /// Tier 4 is not a source: it never counts, and is never offered or fetched (docs/HUNT_RULES.md). Tier 3
    /// (unknown) counts once the found check has looked at it: it is the picture that is judged.
    public var counts: Bool { self != .creator }

    public static func < (a: SourceTier, b: SourceTier) -> Bool { a.order < b.order }

    /// A saved tier read today: a creator that was one only for being unknown (before 2026-10-12, "Unknown YouTube
    /// channel: …", "Unknown site: …", "Unknown account on …") is unknown now, judged by its picture.
    public static func reread(_ tier: SourceTier?, reason: String?) -> SourceTier? {
        guard tier == .creator, let reason, reason.hasPrefix("Unknown ") else { return tier }
        return .unknown
    }

    /// For candidates from before tiers: the finder's own label, read as a tier.
    public static func legacy(_ sourceKind: String?) -> SourceTier {
        switch sourceKind?.lowercased() {
        case "official", "broadcaster", "news", "agency", "archive"?: .media
        case "creator"?: .creator
        case "re-upload", "reupload"?: .unknown
        default: .institution
        }
    }
}

/// A tier and why, in words an editor reads: "Listed: BBC News (broadcaster)".
public struct SourceVerdict: Equatable, Sendable {
    public var tier: SourceTier
    public var reason: String
    public init(_ tier: SourceTier, _ reason: String) { self.tier = tier; self.reason = reason }
}

/// The sources FindGood knows, kept in an Overlay library as `.findgood/sources.json` and
/// editable: YouTube channels (by channel id or @handle), sites (by domain) and newsrooms, each
/// with a tier. Keeps and rejects teach it: a kept clip's channel is learned, a rejected creator
/// is denied.
public struct SourceList: Codable, Equatable, Sendable {
    public static let currentVersion = 1

    public var version: Int
    /// YouTube channels: `id` is a channel id (`UC…`) or an @handle.
    public var channels: [Entry]
    /// Websites: `id` is a domain (`bbc.co.uk`), matching its subdomains too.
    public var sites: [Entry]
    /// Organisations' own newsrooms and media centres, searched for every beat that names them.
    public var newsrooms: [Newsroom]
    /// Channels and sites learned from keeps.
    public var learned: [Entry]
    /// Creators turned down: never offered again above Tier 3, and left out of the lists.
    public var denied: [Entry]
    /// Never used at all, not even as a last resort: uploaders whose footage had a stock library's
    /// watermark in it. Added by the found check; can be added to by hand. The stock libraries
    /// themselves are blocked in code (`stockLibrary`), not listed here.
    public var blocked: [Entry]

    public struct Entry: Codable, Equatable, Sendable {
        /// `@BBCNews`, `UC16niRr50-MSBwiO3YDb3RA` or `bbc.co.uk`.
        public var id: String
        /// As the channel or site names itself: "BBC News". Also matched, so a channel listed by
        /// name only is still known.
        public var name: String
        public var tier: SourceTier
        /// broadcaster, news, agency, archive, official, museum, government, trade, creator.
        public var kind: String?
        /// Other names it goes by: "ABC News (Australia)", "ABC News In-depth".
        public var aliases: [String]?
        /// Two-letter country code, for broadcasters.
        public var country: String?

        public init(_ id: String, _ name: String, tier: SourceTier, kind: String? = nil, aliases: [String]? = nil, country: String? = nil) {
            self.id = id; self.name = name; self.tier = tier; self.kind = kind; self.aliases = aliases; self.country = country
        }

        var names: [String] { [name] + (aliases ?? []) }
    }

    /// An organisation's own press and media pages.
    public struct Newsroom: Codable, Equatable, Sendable {
        /// "Qantas".
        public var org: String
        public var aliases: [String]?
        /// Its own domain: `qantas.com`.
        public var domain: String
        /// Newsroom, media centre or video gallery pages.
        public var pages: [String]
        /// Its YouTube channel, for a search inside it.
        public var handle: String?
        /// Its media library needs a sign-in: clips there are noted for fetching by hand.
        public var loginWalled: Bool?

        public init(_ org: String, domain: String, pages: [String] = [], handle: String? = nil, aliases: [String]? = nil, loginWalled: Bool? = nil) {
            self.org = org; self.domain = domain; self.pages = pages; self.handle = handle; self.aliases = aliases; self.loginWalled = loginWalled
        }

        var names: [String] { [org] + (aliases ?? []) }

        /// The search for its press video when there is no page to start from.
        public var siteSearch: String { "site:\(domain) (newsroom OR press OR media) video" }
    }

    public init(channels: [Entry] = [], sites: [Entry] = [], newsrooms: [Newsroom] = [], learned: [Entry] = [], denied: [Entry] = [],
                blocked: [Entry] = []) {
        version = Self.currentVersion
        self.channels = channels; self.sites = sites; self.newsrooms = newsrooms; self.learned = learned; self.denied = denied
        self.blocked = blocked
    }

    private enum CodingKeys: String, CodingKey { case version, channels, sites, newsrooms, learned, denied, blocked }

    /// A hand-edited file with a list left out reads with that list empty.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decodeIfPresent(Int.self, forKey: .version) ?? 0
        channels = try c.decodeIfPresent([Entry].self, forKey: .channels) ?? []
        sites = try c.decodeIfPresent([Entry].self, forKey: .sites) ?? []
        newsrooms = try c.decodeIfPresent([Newsroom].self, forKey: .newsrooms) ?? []
        learned = try c.decodeIfPresent([Entry].self, forKey: .learned) ?? []
        denied = try c.decodeIfPresent([Entry].self, forKey: .denied) ?? []
        blocked = try c.decodeIfPresent([Entry].self, forKey: .blocked) ?? []
    }

    public static func load(_ url: URL) throws -> SourceList {
        try JSONDecoder().decode(SourceList.self, from: Data(contentsOf: url))
    }

    public func save(_ url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try FileIO.writeAtomically(try encoder.encode(self), to: url)
    }

    /// A list from an older FindGood gains the built-in entries it lacks; everything already in it
    /// (edited by hand, learned or denied) stays as it is.
    public func updated() -> SourceList {
        guard version < Self.currentVersion else { return self }
        var list = self
        let builtIn = Self.builtIn
        let channelIds = Set(channels.map { Self.key($0.id) }), siteIds = Set(sites.map { Self.key($0.id) })
        let newsroomIds = Set(newsrooms.map { Self.key($0.domain) })
        list.channels += builtIn.channels.filter { !channelIds.contains(Self.key($0.id)) }
        list.sites += builtIn.sites.filter { !siteIds.contains(Self.key($0.id)) }
        list.newsrooms += builtIn.newsrooms.filter { !newsroomIds.contains(Self.key($0.domain)) }
        list.version = Self.currentVersion
        return list
    }

    // MARK: Who published it

    /// What is known about who published a clip: from a YouTube listing, yt-dlp's look at the
    /// video, or the finder's proposal.
    public struct Identity: Equatable, Sendable {
        public var url: String
        public var title: String?
        /// The channel's or publisher's name.
        public var channel: String?
        public var channelId: String?
        /// `@BBCNews`.
        public var handle: String?
        public var verified: Bool?
        /// The page it was found on, when that isn't `url` (a newsroom gallery, an article).
        public var page: String?
        /// The finder's own word for the source, used only for sites nobody has listed.
        public var sourceKind: String?

        public init(url: String, title: String? = nil, channel: String? = nil, channelId: String? = nil, handle: String? = nil,
                    verified: Bool? = nil, page: String? = nil, sourceKind: String? = nil) {
            self.url = url; self.title = title; self.channel = channel; self.channelId = channelId; self.handle = handle
            self.verified = verified; self.page = page; self.sourceKind = sourceKind
        }

        var isYouTube: Bool { HostGate.site(url) == "youtube.com" || Candidate.youTubeId(url) != nil }
    }

    /// The tier of a clip, for a beat naming `organisations`. In order:
    /// 1. a denied channel or site is Tier 3;
    /// 2. a listed or learned channel takes its tier;
    /// 3. the Moving Image Archive, and a listed site or newsroom (the clip's own or the page it
    ///    was found on), take theirs;
    /// 4. a title that reads like a creator's (review, trip report, vlog, "I flew"…) is Tier 3;
    /// 5. an unknown verified channel, or an unknown site, whose name matches an organisation the
    ///    beat names is Tier 1: the subject's own (a verified badge alone is not enough, and an
    ///    unverified channel can be anyone's);
    /// 6. an unknown YouTube channel the finder itself calls a creator's is Tier 4;
    /// 7. any other unknown YouTube channel is Tier 3 (unknown: fetched and judged by its picture); an unknown site
    ///    is Tier 2 when it is a government, university or museum site, or the finder calls it news, an
    ///    archive or official, else Tier 3.
    public func judge(_ who: Identity, organisations: [String] = []) -> SourceVerdict {
        // The private Public Domain vault: verified public-domain films, always Tier 1.
        if PublicDomainArchive.address(who.url) != nil { return SourceVerdict(.media, PublicDomainArchive.tierReason) }
        let channelName = who.channel?.trimmingCharacters(in: .whitespaces).nilIfEmpty
        let label = channelName ?? who.handle ?? Self.domain(who.url) ?? "this source"
        if let entry = Self.find(denied, channelId: who.channelId, handle: who.handle, name: channelName)
            ?? Self.findSite(denied, who.url) {
            return SourceVerdict(.creator, "Turned down before: \(entry.name)")
        }
        if who.isYouTube {
            if let entry = Self.find(channels, channelId: who.channelId, handle: who.handle, name: channelName) {
                return SourceVerdict(entry.tier, "Listed: \(entry.name)" + (entry.kind.map { " (\($0))" } ?? ""))
            }
            if let entry = Self.find(learned, channelId: who.channelId, handle: who.handle, name: channelName) {
                return SourceVerdict(entry.tier, "Learned from a keep: \(entry.name)")
            }
            if let room = newsrooms.first(where: { room in room.handle.map { Self.key($0) == Self.key(who.handle ?? "") } ?? false }) {
                return SourceVerdict(.media, "\(room.org)'s own channel")
            }
        }
        if MovingImageArchive.address(who.url) != nil || HostGate.site(who.url) == MovingImageArchive.site {
            return SourceVerdict(.media, "The \(MovingImageArchive.publisher): public-domain film archive")
        }
        for address in [who.url, who.page].compactMap({ $0 }) where !(address == who.url && who.isYouTube) {
            if let entry = Self.findSite(sites, address) ?? Self.findSite(learned, address) {
                let embedded = address == who.page && who.page != who.url ? "Found on \(entry.name)" : "Listed: \(entry.name)"
                return SourceVerdict(entry.tier, embedded + (entry.kind.map { " (\($0))" } ?? ""))
            }
            if let room = newsroom(for: address) {
                return SourceVerdict(.media, address == who.url ? "\(room.org)'s own site" : "Found on \(room.org)'s newsroom")
            }
        }
        if let words = Self.creatorWords(who.title) {
            return SourceVerdict(.creator, "Reads like a creator's video (\"\(words)\"): \(label)")
        }
        if who.isYouTube {
            // Anyone can name a channel "Qantas": only YouTube's badge says it is theirs.
            if who.verified == true, let org = Self.matchingOrganisation([channelName, who.handle].compactMap { $0 }, organisations) {
                return SourceVerdict(.media, "\(label) is \(org)'s own verified channel, and the beat names \(org)")
            }
            // The finder isn't offered "creator", so when it says so anyway it has seen a creator's or spotter's video
            // (Simon, 2026-10-15: two spotters' clips it had called creators' were counted for a Tiger Airways beat).
            if who.sourceKind?.lowercased() == "creator" {
                return SourceVerdict(.creator, "The finder calls it a creator's video: \(label)")
            }
            return SourceVerdict(.unknown, "YouTube channel nobody listed: \(label); judged by what it shows")
        }
        let domain = Self.domain(who.url) ?? ""
        if let org = Self.matchingOrganisation(Self.domainNames(domain) + [channelName].compactMap { $0 }, organisations) {
            return SourceVerdict(.media, "\(domain) matches \(org), named in the beat")
        }
        if Self.institutionDomain(domain) { return SourceVerdict(.institution, "An institution's site: \(domain)") }
        if Self.isSocial(domain) {
            return SourceVerdict(.unknown, "Unknown account on \(domain)" + (channelName.map { ": \($0)" } ?? "") + "; judged by its picture")
        }
        switch who.sourceKind?.lowercased() {
        case "official", "broadcaster", "news", "agency", "archive", "museum", "government":
            return SourceVerdict(.institution, "Unlisted site the finder calls \(who.sourceKind!.lowercased()): \(domain)")
        case "creator":
            return SourceVerdict(.creator, "The finder calls it a creator's: \(domain)")
        default:
            return SourceVerdict(.unknown, "Unknown site: \(domain); judged by its picture")
        }
    }

    /// The YouTube channel to search inside for a beat: the first organisation it names that has
    /// a known handle (an airline, a maker, a broadcaster).
    public func channelSearch(for organisations: [String]) -> (org: String, handle: String)? {
        for organisation in organisations {
            for room in newsrooms {
                guard let handle = room.handle, Self.matchingOrganisation(room.names, [organisation]) != nil else { continue }
                return (room.org, handle)
            }
            for entry in channels where entry.id.hasPrefix("@") && entry.tier == .media {
                if Self.matchingOrganisation(entry.names, [organisation]) != nil { return (entry.name, entry.id) }
            }
        }
        return nil
    }

    /// Newsrooms of the organisations a beat names.
    public func newsrooms(for organisations: [String]) -> [Newsroom] {
        newsrooms.filter { Self.matchingOrganisation($0.names, organisations) != nil }
    }

    /// The newsroom whose domain the address is on.
    public func newsroom(for address: String) -> Newsroom? {
        guard let domain = Self.domain(address) else { return nil }
        return newsrooms.first { room in
            let own = Self.key(room.domain)
            return domain == own || domain.hasSuffix("." + own) || room.pages.contains { Self.domain($0) == domain }
        }
    }

    // MARK: Never used

    /// Stock and licensing libraries, by the name in their domain, any country's: `gettyimages.co.uk`
    /// is Getty Images. Their previews carry a watermark, so nothing is ever fetched from them.
    static let stockLibraries: [(label: String, name: String)] = [
        ("gettyimages", "Getty Images"), ("istockphoto", "iStock"), ("shutterstock", "Shutterstock"), ("alamy", "Alamy"),
        ("pond5", "Pond5"), ("storyblocks", "Storyblocks")
    ]

    /// The stock library an address is on, if any: "Getty Images".
    public static func stockLibrary(_ address: String) -> String? {
        guard let domain = domain(address) else { return nil }
        if domain == "stock.adobe.com" || domain.hasSuffix(".stock.adobe.com") { return "Adobe Stock" }
        let parts = Set(domain.split(separator: ".").map(String.init))
        return stockLibraries.first { parts.contains($0.label) }?.name
    }

    /// How a blocked uploader is marked in `blocked`.
    public static let stockWatermarkKind = "stock-watermark"

    /// Why a clip is never used, or nil: it is on a stock library, or its uploader is blocked. Checked
    /// before anything is fetched, and again once the site has said who posted it.
    public func blocked(_ who: Identity) -> String? {
        for address in [who.url, who.page].compactMap({ $0 }) {
            if let name = Self.stockLibrary(address) { return "Stock library preview: \(name)" }
        }
        let channelName = who.channel?.trimmingCharacters(in: .whitespaces).nilIfEmpty
        let account = who.isYouTube || Self.isSocial(Self.domain(who.url) ?? "")
        let entry = (account ? Self.find(blocked, channelId: who.channelId, handle: who.handle, name: channelName) : nil)
            ?? [who.url, who.page].compactMap { $0 }.lazy.compactMap { Self.findSite(self.blocked, $0) }.first
        guard let entry else { return nil }
        return entry.kind == Self.stockWatermarkKind ? "Blocked: \(entry.name) posted footage with a stock library's watermark" : "Blocked: \(entry.name)"
    }

    /// A clip with a stock library's watermark in its frames blocks its uploader: the channel or
    /// account, or the site when it isn't an open video host. A listed or learned source (a
    /// broadcaster, an archive, the subject's own), a newsroom and the Moving Image Archive are never
    /// blocked: only that clip goes. Returns true when the list changed.
    @discardableResult
    public mutating func block(_ who: Identity) -> Bool {
        let channelName = who.channel?.trimmingCharacters(in: .whitespaces).nilIfEmpty
        let domain = Self.domain(who.url) ?? ""
        if who.isYouTube || Self.isSocial(domain) {
            guard let id = who.channelId ?? who.handle ?? channelName, !id.isEmpty else { return false }
            let known = channels + learned + blocked
            guard Self.find(known, channelId: who.channelId, handle: who.handle, name: channelName) == nil,
                  !newsrooms.contains(where: { room in room.handle.map { Self.key($0) == Self.key(who.handle ?? "") } ?? false }) else { return false }
            let aliases = who.handle.flatMap { $0 == id ? nil : [$0] }
            blocked.append(Entry(id, channelName ?? who.handle ?? id, tier: .creator, kind: Self.stockWatermarkKind, aliases: aliases))
            return true
        }
        guard !PublicDomainArchive.isVault(who.url), domain.contains("."), MovingImageArchive.address(who.url) == nil, HostGate.site(who.url) != MovingImageArchive.site,
              Self.findSite(sites + learned + blocked, who.url) == nil, newsroom(for: who.url) == nil else { return false }
        blocked.append(Entry(domain, channelName ?? domain, tier: .creator, kind: Self.stockWatermarkKind))
        return true
    }

    static func isSocial(_ domain: String) -> Bool { socialHosts.contains { domain == $0 || domain.hasSuffix("." + $0) } }

    // MARK: Learning

    /// A keep or reject teaches the list: a kept clip's channel or site, when it isn't listed, is
    /// learned (Tier 1 when it is verified or the finder called it news, an archive or official;
    /// else Tier 2), and comes off the denylist; a rejected Tier 3 pick's channel is denied.
    /// Returns true when the list changed.
    @discardableResult
    public mutating func learn(_ who: Identity, decision: ClipRecord.Review.Decision, tier: SourceTier) -> Bool {
        guard let id = who.channelId ?? who.handle ?? (who.isYouTube ? nil : Self.domain(who.url)), !id.isEmpty else { return false }
        let keys = Set([id, who.handle].compactMap { $0 }.map(Self.key))
        let same = { (entry: Entry) in keys.contains(Self.key(entry.id)) || (entry.aliases ?? []).contains { keys.contains(Self.key($0)) } }
        let aliases = who.handle.flatMap { $0 == id ? nil : [$0] }
        let name = who.channel ?? who.handle ?? id
        switch decision {
        case .keep:
            // A creator kept once is trusted from now on: un-denied if it was, learned at its level.
            guard !(channels + sites + learned).contains(where: same) else { return false }
            denied.removeAll(where: same)
            let official = ["official", "broadcaster", "news", "agency", "archive"].contains(who.sourceKind?.lowercased() ?? "")
            learned.append(Entry(id, name, tier: who.verified == true || official ? .media : .institution, kind: "learned", aliases: aliases))
            return true
        case .reject:
            guard tier == .creator, !(channels + sites + learned + denied).contains(where: same) else { return false }
            denied.append(Entry(id, name, tier: .creator, kind: "denied", aliases: aliases))
            return true
        }
    }

    // MARK: Matching

    /// Lowercase, letters and digits only, an @ dropped: `@Qantas` and "QANTAS" are both `qantas`.
    static func key(_ text: String) -> String {
        String(text.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.map(Character.init))
    }

    static func find(_ entries: [Entry], channelId: String?, handle: String?, name: String?) -> Entry? {
        let id = channelId.map(key), handleKey = handle.map(key), nameKey = name.map(key)
        return entries.first { entry in
            let entryKey = key(entry.id)
            if let id, !id.isEmpty, entryKey == id { return true }
            if let handleKey, !handleKey.isEmpty, entry.id.hasPrefix("@"), entryKey == handleKey { return true }
            // Listed by channel id with its @handle among the aliases (as keeps and blocks are).
            if let handleKey, !handleKey.isEmpty, (entry.aliases ?? []).contains(where: { $0.hasPrefix("@") && key($0) == handleKey }) { return true }
            if let nameKey, !nameKey.isEmpty, entry.names.contains(where: { key($0) == nameKey }) { return true }
            return false
        }
    }

    /// The entry whose domain the address is on, a subdomain included.
    static func findSite(_ entries: [Entry], _ address: String) -> Entry? {
        guard let domain = domain(address) else { return nil }
        return entries.first { entry in
            guard entry.id.contains("."), !entry.id.hasPrefix("@") else { return false }
            let own = entry.id.lowercased()
            return domain == own || domain.hasSuffix("." + own)
        }
    }

    /// `news.bbc.co.uk` from any address on it, without `www.`.
    static func domain(_ address: String) -> String? {
        let bare = address.contains("/") ? nil : address.lowercased().nilIfEmpty
        guard let host = URLComponents(string: address)?.host?.lowercased() ?? bare else { return nil }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    /// The parts of a domain that could be a name: `qantasnewsroom` and `qantas` from
    /// `qantasnewsroom.com.au`; never `com`, `news`, `media`.
    static func domainNames(_ domain: String) -> [String] {
        let generic: Set<String> = ["www", "com", "org", "net", "co", "uk", "au", "nz", "gov", "edu", "ac", "news", "media", "press", "newsroom",
                                    "mediaroom", "mediacentre", "media-centre", "en", "global", "corporate", "about", "video", "videos"]
        return domain.split(separator: ".").map(String.init).filter { $0.count >= 4 && !generic.contains($0) }
    }

    /// Words of a channel's name that say what it is, not who.
    static let channelSuffixes = ["official", "channel", "tv", "video", "videos", "media", "newsroom", "mediaroom", "group", "hq", "global", "live"]
    /// What follows an organisation's name in its own channel's: "Qantas Airways", "Boeing Defense".
    static let orgSuffixes = ["airways", "airline", "airlines", "airport", "airports", "aircraft", "aviation", "aerospace", "company", "corporation",
                              "corp", "inc", "plc", "limited", "ltd", "group", "newsroom", "news", "media", "official", "defense", "defence", "commercial",
                              "airplanes", "aeroplanes", "international", "holdings"]

    /// The organisation (as the beat names it) that one of `names` is: equal once spaces, case
    /// and words like "official" or "newsroom" are set aside, or contained in the beat's wording
    /// ("Qantas" in "Qantas 747 livery"). Names under four letters never match.
    static func matchingOrganisation(_ names: [String], _ organisations: [String]) -> String? {
        // "Boeing 787-9" names Boeing: the words before the first with a digit are the name.
        let orgs = organisations.map { org -> (String, String, String) in
            let lead = org.split(separator: " ").prefix { !$0.contains(where: \.isNumber) }.joined(separator: " ")
            return (org, key(org), key(lead))
        }.filter { $0.1.count >= 3 }
        for name in names {
            var own = key(name)
            for suffix in channelSuffixes where own.hasSuffix(suffix) && own.count - suffix.count >= 4 { own = String(own.dropLast(suffix.count)) }
            guard own.count >= 4 else { continue }
            for (org, orgKey, lead) in orgs {
                if own == orgKey || orgKey.contains(own) { return org }
                for base in Set([orgKey, lead]) where base.count >= 4 && own.hasPrefix(base) && onlySuffixes(String(own.dropFirst(base.count))) {
                    return org
                }
            }
        }
        return nil
    }

    /// Nothing but words like "airways" or "commercial airplanes" (`commercialairplanes`).
    static func onlySuffixes(_ rest: String) -> Bool {
        if rest.isEmpty { return true }
        return orgSuffixes.contains { rest.hasPrefix($0) && onlySuffixes(String(rest.dropFirst($0.count))) }
    }

    /// The organisations, people and named things a beat names: its subject, what must match, its
    /// people (and their aliases).
    public static func organisations(_ beat: Beat, sheet: BeatSheet?) -> [String] {
        var names: [String] = []
        if let subject = beat.subject, subject.kind != .number, subject.kind != .generic { names.append(subject.name) }
        names += beat.match
        for id in beat.people + (beat.subject?.personIds ?? []) {
            if let person = sheet?.person(id) { names += [person.name] + person.aliases }
        }
        // The maker of an aircraft it names (2026-10-17: "A380" brings Airbus's own channel and newsroom in).
        names += makers(in: ([beat.subject?.name ?? "", beat.see] + beat.match).joined(separator: " "))
        var seen = Set<String>()
        return names.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
    }

    /// The aircraft makers a text names by a type ("A380", "787-9", "Dash 8"), in that order.
    static func makers(in text: String) -> [String] {
        makerTypes.compactMap { maker, pattern in
            pattern.firstMatch(in: text, range: NSRange(location: 0, length: (text as NSString).length)) == nil ? nil : maker
        }
    }

    static let makerTypes: [(String, NSRegularExpression)] = [
        ("Airbus", #"(?i)\bA ?3[0-8]\d\b|\bA220\b"#), ("Boeing", #"\b7[0-8]7(\b|-)"#),
        ("Embraer", #"(?i)\bE-?1[79][05]\b|\bE-?Jets?\b|\bERJ"#), ("ATR", #"(?i)\bATR ?[47]2\b"#),
        ("De Havilland Canada", #"(?i)\bDash ?8\b|\bQ400\b|\bDHC-?\d"#), ("Bombardier", #"(?i)\bCRJ\d*\b|\bCS[13]00\b"#),
    ].map { ($0.0, try! NSRegularExpression(pattern: $0.1)) }

    /// Words in a title that mark a creator's video, whoever posted it.
    static let creatorPhrases = ["review", "trip report", "trip-report", "tripreport", "flight report", "vlog", "vlogs",
                                 "i flew", "we flew", "i tried", "we tried", "reaction", "reacts", "reacting", "pov", "explained", "unboxing",
                                 "first class experience", "business class experience", "economy class experience", "class experience",
                                 "is it worth it", "worth it", "room tour", "lounge tour", "seat tour", "cabin tour", "walkaround", "walk around",
                                 "plane spotting", "planespotting", "spotting", "asmr", "top 10", "top ten", "my flight", "my first"]

    /// The creator phrase a title has, if any, matched on whole words.
    static func creatorWords(_ title: String?) -> String? {
        guard let title = title?.lowercased(), !title.isEmpty else { return nil }
        let padded = " " + title.map { $0.isLetter || $0.isNumber || $0 == "-" ? $0 : " " }.map(String.init).joined() + " "
        let spaced = padded.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
        return creatorPhrases.first { spaced.contains(" \($0) ") }
    }

    /// Government, university and museum sites: Tier 2 without being listed.
    static func institutionDomain(_ domain: String) -> Bool {
        let parts = domain.split(separator: ".").map(String.init)
        let suffixes: Set<String> = ["gov", "edu", "mil", "museum"]
        if let last = parts.last, suffixes.contains(last) { return true }
        if parts.count >= 2, ["gov", "edu", "ac", "mil", "govt"].contains(parts[parts.count - 2]) { return true }
        return parts.contains { $0.contains("museum") }
    }

    /// Video hosts where anyone posts: an unknown account there is a creator.
    static let socialHosts = ["vimeo.com", "dailymotion.com", "facebook.com", "fb.watch", "instagram.com", "tiktok.com", "x.com", "twitter.com",
                              "reddit.com", "rumble.com", "bilibili.com", "streamable.com"]
}

extension SourceList.Entry {
    fileprivate static func b(_ id: String, _ name: String, _ country: String? = nil, aliases: [String]? = nil) -> Self {
        .init(id, name, tier: .media, kind: "broadcaster", aliases: aliases, country: country)
    }
}

extension SourceList {
    /// What FindGood starts with. Channels are listed by @handle only where the handle is certain;
    /// the rest by name, which matches the channel name yt-dlp reports.
    public static let builtIn = SourceList(
        channels: [
            // Broadcasters and news agencies, known by name and handle (every handle checked on YouTube on 2026-10-17). Only a
            // label: who posted a video doesn't rank it, and these aren't searched one by one; the search is open.
            .b("@BBCNews", "BBC News", "GB"), .b("@SkyNews", "Sky News", "GB"), .b("@ITVNews", "ITV News", "GB"),
            .b("@Channel4News", "Channel 4 News", "GB"), .b("@guardiannews", "Guardian News", "GB"),
            .b("@abcnewsaustralia", "ABC News (Australia)", "AU", aliases: ["ABC News In-depth"]),
            .b("@9NewsAUS", "9 News Australia", "AU", aliases: ["9News Australia"]), .b("@7news", "7NEWS Australia", "AU", aliases: ["7NEWS"]),
            .b("@10NewsAU", "10 News", "AU", aliases: ["10 News First"]), .b("@SBSNews", "SBS News", "AU"),
            .b("Sky News Australia", "Sky News Australia", "AU"),
            .b("@1NewsNZ", "1News", "NZ"), .b("@rnznewzealand", "RNZ", "NZ"), .b("@newshubnz", "Newshub", "NZ"),
            .b("@channelnewsasia", "CNA", "SG"), .b("@CNAInsider", "CNA Insider", "SG"), .b("@straitstimesonline", "The Straits Times", "SG"),
            .b("@astroawani", "Astro AWANI", "MY"), .b("@kinitv", "KiniTV", "MY"), .b("@bernamatv502", "BERNAMA TV", "MY"),
            .b("@SouthChinaMorningPost", "South China Morning Post", "HK"), .b("@RTHK", "RTHK", "HK"),
            .b("@NHKWORLDJAPAN", "NHK WORLD-JAPAN", "JP"), .b("@kbsworldnews", "KBS WORLD News", "KR"), .b("@newskbs", "KBS News", "KR"),
            .b("@ThaiPBSWorld", "Thai PBS World", "TH"), .b("@abscbnnews", "ABS-CBN News", "PH"), .b("@gmanews", "GMA News", "PH"),
            .b("@kompastv", "KOMPASTV", "ID"), .b("@cgtn", "CGTN", "CN"), .b("@TaiwanPlusNews", "TaiwanPlus News", "TW"),
            .b("@WION", "WION", "IN"), .b("@NDTV", "NDTV", "IN"), .b("@indiatoday", "India Today", "IN"),
            .b("@aljazeeraenglish", "Al Jazeera English", "QA"),
            .b("@rtenews", "RTÉ News", "IE"), .b("@rte", "RTÉ", "IE"),
            .b("@dwnews", "DW News", "DE"), .b("@tagesschau", "tagesschau", "DE"), .b("@DWDocumentary", "DW Documentary", "DE"),
            .b("@France24_en", "FRANCE 24 English", "FR"), .b("@franceinfo", "franceinfo", "FR"), .b("@euronews", "euronews", "FR"),
            .b("@NOS", "NOS", "NL"), .b("@rtvenoticias", "RTVE Noticias", "ES"), .b("@RaiNews", "RaiNews", "IT"),
            .b("@sabcdigitalnews", "SABC News", "ZA"), .b("@globonews", "GloboNews", "BR"),
            .b("@CBCNews", "CBC News", "CA"), .b("@CTVNews", "CTV News", "CA"), .b("@globalnews", "Global News", "CA"),
            .b("@ABCNews", "ABC News", "US"), .b("@NBCNews", "NBC News", "US"), .b("@CBSNews", "CBS News", "US"),
            .b("@CNN", "CNN", "US"), .b("@PBSNewsHour", "PBS NewsHour", "US"), .b("@CNBC", "CNBC", "US"),
            .b("Bloomberg Television", "Bloomberg Television", "US"),
            .init("@Reuters", "Reuters", tier: .media, kind: "agency"), .init("@AssociatedPress", "Associated Press", tier: .media, kind: "agency"),
            .init("@AFP", "AFP News Agency", tier: .media, kind: "agency"),
            // Film and newsreel archives.
            .init("@britishpathe", "British Pathé", tier: .media, kind: "archive"), .init("@APArchive", "AP Archive", tier: .media, kind: "archive"),
            .init("Reuters Archive", "Reuters Archive", tier: .media, kind: "archive"), .init("@BritishMovietone", "British Movietone", tier: .media, kind: "archive"),
            .init("@PeriscopeFilm", "Periscope Film", tier: .media, kind: "archive"), .init("NFSA Films", "NFSA Films", tier: .media, kind: "archive", aliases: ["NFSA"]),
            .init("San Diego Air and Space Museum Archives", "San Diego Air and Space Museum Archives", tier: .institution, kind: "museum"),
            // Airlines, makers and airports: the subject's own.
            .init("@qantas", "Qantas", tier: .media, kind: "official"), .init("@Boeing", "Boeing", tier: .media, kind: "official"),
            .init("@Airbus", "Airbus", tier: .media, kind: "official"), .init("@Emirates", "Emirates", tier: .media, kind: "official"),
            .init("Singapore Airlines", "Singapore Airlines", tier: .media, kind: "official"), .init("Virgin Australia", "Virgin Australia", tier: .media, kind: "official"),
            .init("@AirNewZealand", "Air New Zealand", tier: .media, kind: "official"), .init("@CathayPacific", "Cathay Pacific", tier: .media, kind: "official"),
            .init("@lufthansa", "Lufthansa", tier: .media, kind: "official"), .init("@britishairways", "British Airways", tier: .media, kind: "official"),
            .init("@Delta", "Delta", tier: .media, kind: "official", aliases: ["Delta Air Lines"]), .init("@united", "United Airlines", tier: .media, kind: "official", aliases: ["United"]),
            .init("@AmericanAirlines", "American Airlines", tier: .media, kind: "official"), .init("@qatarairways", "Qatar Airways", tier: .media, kind: "official"),
            .init("@turkishairlines", "Turkish Airlines", tier: .media, kind: "official"), .init("Etihad Airways", "Etihad Airways", tier: .media, kind: "official"),
            .init("Air India", "Air India", tier: .media, kind: "official"), .init("Embraer", "Embraer", tier: .media, kind: "official"),
            .init("Rolls-Royce", "Rolls-Royce", tier: .media, kind: "official")
        ],
        sites: [
            // Broadcasters, papers and agencies.
            .init("bbc.co.uk", "BBC", tier: .media, kind: "broadcaster"), .init("bbc.com", "BBC", tier: .media, kind: "broadcaster"),
            .init("abc.net.au", "ABC (Australia)", tier: .media, kind: "broadcaster"), .init("9news.com.au", "9News", tier: .media, kind: "broadcaster"),
            .init("7news.com.au", "7NEWS", tier: .media, kind: "broadcaster"), .init("10play.com.au", "10", tier: .media, kind: "broadcaster"),
            .init("sbs.com.au", "SBS", tier: .media, kind: "broadcaster"), .init("skynews.com.au", "Sky News Australia", tier: .media, kind: "broadcaster"),
            .init("news.sky.com", "Sky News", tier: .media, kind: "broadcaster"), .init("cnn.com", "CNN", tier: .media, kind: "broadcaster"),
            .init("channelnewsasia.com", "CNA", tier: .media, kind: "broadcaster"), .init("nhk.or.jp", "NHK", tier: .media, kind: "broadcaster"),
            .init("dw.com", "DW", tier: .media, kind: "broadcaster"), .init("reuters.com", "Reuters", tier: .media, kind: "agency"),
            .init("apnews.com", "AP", tier: .media, kind: "agency"), .init("afp.com", "AFP", tier: .media, kind: "agency"),
            .init("france24.com", "France 24", tier: .media, kind: "broadcaster"), .init("aljazeera.com", "Al Jazeera", tier: .media, kind: "broadcaster"),
            .init("abcnews.go.com", "ABC News", tier: .media, kind: "broadcaster"), .init("nbcnews.com", "NBC News", tier: .media, kind: "broadcaster"),
            .init("cbsnews.com", "CBS News", tier: .media, kind: "broadcaster"), .init("cnbc.com", "CNBC", tier: .media, kind: "broadcaster"),
            .init("bloomberg.com", "Bloomberg", tier: .media, kind: "news"), .init("theguardian.com", "The Guardian", tier: .media, kind: "news"),
            .init("smh.com.au", "The Sydney Morning Herald", tier: .media, kind: "news"), .init("news.com.au", "news.com.au", tier: .media, kind: "news"),
            .init("rnz.co.nz", "RNZ", tier: .media, kind: "broadcaster"), .init("1news.co.nz", "1News", tier: .media, kind: "broadcaster"),
            .init("nzherald.co.nz", "NZ Herald", tier: .media, kind: "news"), .init("stuff.co.nz", "Stuff", tier: .media, kind: "news"),
            .init("euronews.com", "euronews", tier: .media, kind: "broadcaster"),
            // Film archives.
            .init("britishpathe.com", "British Pathé", tier: .media, kind: "archive"), .init("aparchive.com", "AP Archive", tier: .media, kind: "archive"),
            .init("reutersconnect.com", "Reuters Connect", tier: .media, kind: "archive"), .init("nfsa.gov.au", "NFSA", tier: .media, kind: "archive"),
            .init("archive.org", "Internet Archive", tier: .media, kind: "archive"), .init("movingimagearchive.com", "Moving Image Archive", tier: .media, kind: "archive"),
            .init("periscopefilm.com", "Periscope Film", tier: .media, kind: "archive"),
            // The subject's own sites.
            .init("qantas.com", "Qantas", tier: .media, kind: "official"), .init("airbus.com", "Airbus", tier: .media, kind: "official"),
            .init("boeing.com", "Boeing", tier: .media, kind: "official"), .init("emirates.com", "Emirates", tier: .media, kind: "official"),
            .init("singaporeair.com", "Singapore Airlines", tier: .media, kind: "official"), .init("virginaustralia.com", "Virgin Australia", tier: .media, kind: "official"),
            .init("airnewzealand.co.nz", "Air New Zealand", tier: .media, kind: "official"), .init("cathaypacific.com", "Cathay Pacific", tier: .media, kind: "official"),
            .init("lufthansagroup.com", "Lufthansa Group", tier: .media, kind: "official"), .init("lufthansa.com", "Lufthansa", tier: .media, kind: "official"),
            .init("britishairways.com", "British Airways", tier: .media, kind: "official"), .init("delta.com", "Delta", tier: .media, kind: "official"),
            .init("united.com", "United Airlines", tier: .media, kind: "official"), .init("aa.com", "American Airlines", tier: .media, kind: "official"),
            .init("qatarairways.com", "Qatar Airways", tier: .media, kind: "official"), .init("turkishairlines.com", "Turkish Airlines", tier: .media, kind: "official"),
            .init("embraer.com", "Embraer", tier: .media, kind: "official"),
            // Institutions and trade press.
            .init("wikimedia.org", "Wikimedia Commons", tier: .institution, kind: "museum"), .init("wikipedia.org", "Wikipedia", tier: .institution, kind: "museum"),
            .init("si.edu", "Smithsonian", tier: .institution, kind: "museum"), .init("sandiegoairandspace.org", "San Diego Air & Space Museum", tier: .institution, kind: "museum"),
            .init("flightglobal.com", "FlightGlobal", tier: .institution, kind: "trade"), .init("aviationweek.com", "Aviation Week", tier: .institution, kind: "trade"),
            .init("executivetraveller.com", "Executive Traveller", tier: .institution, kind: "trade"), .init("ausbt.com.au", "Australian Business Traveller", tier: .institution, kind: "trade")
        ],
        newsrooms: [
            .init("Qantas", domain: "qantas.com", pages: ["https://www.qantasnewsroom.com.au/"], handle: "@qantas", aliases: ["Qantas Airways", "Qantas Group"]),
            .init("Airbus", domain: "airbus.com", pages: ["https://www.airbus.com/en/newsroom"], handle: "@Airbus"),
            .init("Boeing", domain: "boeing.com", pages: ["https://boeing.mediaroom.com/"], handle: "@Boeing"),
            .init("Emirates", domain: "emirates.com", pages: ["https://www.emirates.com/media-centre/"], handle: "@Emirates"),
            .init("Singapore Airlines", domain: "singaporeair.com", pages: ["https://www.singaporeair.com/en_UK/sg/media-centre/"]),
            .init("Virgin Australia", domain: "virginaustralia.com", pages: ["https://newsroom.virginaustralia.com/"]),
            .init("Air New Zealand", domain: "airnewzealand.co.nz", handle: "@AirNewZealand"),
            .init("Cathay Pacific", domain: "cathaypacific.com", pages: ["https://news.cathaypacific.com/"], handle: "@CathayPacific"),
            .init("Lufthansa", domain: "lufthansagroup.com", pages: ["https://newsroom.lufthansagroup.com/"], handle: "@lufthansa", aliases: ["Lufthansa Group"]),
            .init("British Airways", domain: "britishairways.com", pages: ["https://mediacentre.britishairways.com/"], handle: "@britishairways"),
            .init("Delta", domain: "delta.com", pages: ["https://news.delta.com/"], handle: "@Delta", aliases: ["Delta Air Lines"]),
            .init("United Airlines", domain: "united.com", pages: ["https://united.mediaroom.com/"], handle: "@united"),
            .init("American Airlines", domain: "aa.com", pages: ["https://news.aa.com/"], handle: "@AmericanAirlines"),
            .init("Qatar Airways", domain: "qatarairways.com", handle: "@qatarairways"),
            .init("Turkish Airlines", domain: "turkishairlines.com", handle: "@turkishairlines")
        ])
}

// MARK: What a beat must show

/// The beat's subject as one line for a prompt: what the picture must be, and how it shows.
public enum SubjectLine {
    public static func text(_ beat: Beat, sheet: BeatSheet?) -> String? {
        guard let subject = beat.subject, !subject.name.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        let specific = subject.mustShow == .specific
        let head = "MUST SHOW (\(subject.kind.rawValue), \(subject.mustShow.rawValue)): "
        guard specific else { return head + "\(subject.name): footage of the kind will do, it need not be that one" }
        switch subject.kind {
        case .person:
            let people = (subject.personIds ?? []) + beat.people
            let person = people.lazy.compactMap { sheet?.person($0) }.first { SourceList.key($0.name) == SourceList.key(subject.name) }
                ?? people.lazy.compactMap { sheet?.person($0) }.first
            var who = subject.name
            var extra: [String] = []
            if let person, !person.aliases.isEmpty { extra.append("also " + person.aliases.joined(separator: ", ")) }
            if let person, !person.role.isEmpty { extra.append(person.role) }
            if !extra.isEmpty { who += " (\(extra.joined(separator: "; ")))" }
            return head + "\(who): their face: an interview, a press photo, a conference, or a named lower-third"
        case .aircraft: return head + "\(subject.name): that exact aircraft type and variant (and registration, when the beat gives one)"
        case .airport: return head + "\(subject.name): that airport itself: its terminal, apron, signage or a known view of it"
        case .airline, .company: return head + "\(subject.name): that company itself: its name, logo or livery, its people, places or products"
        case .place: return head + "\(subject.name): that place itself, recognisably"
        case .event: return head + "\(subject.name): that event itself, filmed or photographed at the time"
        case .product: return head + "\(subject.name): that exact product"
        case .document: return head + "\(subject.name): that document itself"
        case .number, .generic: return head + subject.name
        }
    }

    /// The words the picture lands on, when the beat has them.
    public static func anchor(_ beat: Beat) -> String? {
        beat.anchor.flatMap { $0.trimmingCharacters(in: .whitespaces).nilIfEmpty }.map { "lands on the words: \"\($0)\"" }
    }
}

// MARK: What the script says around a beat

/// The script around a beat (`Beat.context`) and what the video is about (`BeatSheet.topic`), as prompt
/// lines: so the finder understands what the beat means in its section, while the beat's own words,
/// what it should show, its subject and its must-match still decide what must be on screen.
public enum ContextLine {
    /// The beat's context as one prompt line, at most `limit` characters of it; nil without one.
    public static func text(_ beat: Beat, limit: Int = BeatContext.limit) -> String? {
        guard let context = beat.context?.trimmingCharacters(in: .whitespacesAndNewlines), !context.isEmpty else { return nil }
        return "context (what this part of the video is about): \"\(OwnPicks.clip(context, limit))\""
    }

    /// The video's topic as a prompt line; nil without one.
    public static func topic(_ sheet: BeatSheet?) -> String? {
        guard let topic = sheet?.topic?.trimmingCharacters(in: .whitespacesAndNewlines), !topic.isEmpty else { return nil }
        return "What the video is about: \(topic)"
    }

    /// How to use the context, said once in a prompt whose beats have any.
    public static let rule = "A beat's context is the script around it: read it to understand what the beat means and what this part " +
        "of the video is about, and prefer footage that fits that section. It never widens the beat: the beat's narration, what it should " +
        "show, its MUST SHOW subject and its must-match still decide what must be on screen."

    /// The topic line and the rule, as a prompt paragraph (with a blank line after); empty when neither applies.
    public static func header(_ sheet: BeatSheet?, beats: [Beat]) -> String {
        let lines = [topic(sheet), beats.contains { text($0) != nil } ? rule : nil].compactMap { $0 }
        return lines.isEmpty ? "" : lines.joined(separator: "\n") + "\n\n"
    }
}
