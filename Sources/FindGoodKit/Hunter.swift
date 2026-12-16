import Foundation
import CutGoodCore

/// The finder agent's side of a hunt: given a few beats, it searches the web (its own search)
/// and reads the YouTube results FindGood already gathered, and proposes what to fetch. It never
/// downloads anything; FindGood does, politely. Proposals are checked against the footage
/// itself later, so the agent's job is to find, not to judge the pictures.
public enum Hunter {
    /// v4: at most `perBeat` proposals a beat, told what each beat has and still needs; a ladder from
    /// the beat's picture to its `fallback` and `general` subject (`level`); `unfilmable` beats given
    /// up on rather than searched; stills when video is hard; official, media and archive sources only.
    /// v6: the kind of footage first (an airline's commercials and the news before plain footage; a person on camera), and
    /// a captioned social cut only when the original can't be found (Simon, 2026-10-15).
    public static let promptVersion = "findgood.hunt.v7"

    /// Proposals a beat, at most, best first (enforced in `parse` too).
    public static let perBeat = 3
    /// Confident Tier 1 exact proposals after which the finder stops looking for a beat.
    public static let enoughExact = 2
    /// Searches at one level of a rare beat before dropping to the next.
    public static let rareSearches = 3

    /// How far down the ladder a proposal is: the beat's own picture, its acceptable substitute, or
    /// its plain subject.
    public enum Level: String, Sendable, CaseIterable { case show, fallback, general }

    /// One YouTube search result, as yt-dlp lists it without fetching: the flat search carries the
    /// channel's id, @handle and verified badge for free.
    public struct Listing: Sendable, Equatable {
        public var id: String
        public var title: String
        public var channel: String?
        public var duration: Double?
        public var views: Int?
        public var query: String
        /// `UC…`.
        public var channelId: String?
        /// `@BBCNews`.
        public var handle: String?
        public var verified: Bool?
        /// FindGood's judgement of the channel for the beat it was searched for.
        public var tier: SourceTier?
        public var tierReason: String?
        /// The picture's size, when the listing says (most flat listings don't), and whether YouTube lists it as a
        /// Short (its address is `/shorts/…`): a Short is vertical.
        public var width: Int?
        public var height: Int?
        public var isShort = false

        public init(id: String, title: String, channel: String? = nil, duration: Double? = nil, views: Int? = nil, query: String,
                    channelId: String? = nil, handle: String? = nil, verified: Bool? = nil, tier: SourceTier? = nil, tierReason: String? = nil,
                    width: Int? = nil, height: Int? = nil, isShort: Bool = false) {
            self.id = id; self.title = title; self.channel = channel; self.duration = duration; self.views = views; self.query = query
            self.channelId = channelId; self.handle = handle; self.verified = verified; self.tier = tier; self.tierReason = tierReason
            self.width = width; self.height = height; self.isShort = isShort
        }

        /// Its picture's shape before anything is fetched: by its size when listed, else vertical for a Short;
        /// nil when nothing says.
        public var shape: PictureShape? { PictureShape(width: width, height: height) ?? (isShort ? .portrait : nil) }

        public var url: String { "https://www.youtube.com/watch?v=\(id)" }

        public var identity: SourceList.Identity {
            SourceList.Identity(url: url, title: title, channel: channel, channelId: channelId, handle: handle, verified: verified)
        }

        /// The listing's source as the finder reads it: known, unlisted, or (never shown to it) a personal video's.
        static func label(_ tier: SourceTier) -> String {
            switch tier {
            case .media, .institution: "known"
            case .unknown: "unlisted"
            case .creator: "personal or spotter"
            }
        }

        /// `BBC News (@BBCNews, verified)`.
        public var channelText: String {
            let name = channel ?? handle ?? "?"
            var extra: [String] = []
            if let handle, handle != name { extra.append(handle) }
            if verified == true { extra.append("verified") }
            return extra.isEmpty ? name : "\(name) (\(extra.joined(separator: ", ")))"
        }

        /// As the finder reads it: `address | title | channel (@handle, verified) | known or unlisted | length | views`. Known is
        /// only a label: an unlisted channel's real footage is as good (Simon, 2026-10-17).
        public var row: String {
            "- \(url) | \(title) | \(channelText) | \(tier.map(Self.label) ?? "?")"
                + (duration.map { " | \(ContactSheetMaker.timecode($0))" } ?? "") + (views.map { " | \($0) views" } ?? "")
        }
    }

    /// Up to `count` YouTube results for a search, one light request on the first route not
    /// resting. Throws `Fetcher.Failure.resting` when every route is. `scope` is a channel's
    /// @handle: the search runs inside that channel, still one request.
    public static func searchYouTube(_ query: String, count: Int = 8, scope: String? = nil, fetcher: Fetcher) async throws -> [Listing] {
        let route = try await fetcher.route(forSite: "youtube.com")
        let address = scope.map { channelSearchURL(handle: $0, query: query) } ?? "ytsearch\(count):\(query)"
        let extra = ["--flat-playlist", "--dump-json"] + (scope == nil ? [] : ["--playlist-end", "\(count)"])
        let result = try await fetcher.ytDlpRun(extra, url: address, site: "youtube.com", route: route, timeout: 90)
        return listings(result.stdout, query: scope.map { "\($0): \(query)" } ?? query, scope: scope)
    }

    /// `https://www.youtube.com/@Qantas/search?query=a380%20retirement`.
    static func channelSearchURL(handle: String, query: String) -> String {
        let at = handle.hasPrefix("@") ? handle : "@" + handle
        var parts = URLComponents(string: "https://www.youtube.com/\(at)/search")!
        parts.queryItems = [URLQueryItem(name: "query", value: query)]
        return parts.string!
    }

    /// yt-dlp's flat JSON lines as listings. A channel's own search lists its videos with the
    /// channel only on the playlist, so `scope` fills in the handle.
    static func listings(_ stdout: String, query: String, scope: String? = nil) -> [Listing] {
        stdout.split(whereSeparator: \.isNewline).compactMap { line in
            guard let object = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                  let id = object["id"] as? String, id.count == 11, let title = object["title"] as? String else { return nil }
            func text(_ keys: String...) -> String? { keys.lazy.compactMap { (object[$0] as? String)?.trimmingCharacters(in: .whitespaces).nilIfEmpty }.first }
            var handle = text("uploader_id", "playlist_uploader_id")
            if handle?.hasPrefix("@") == false { handle = nil }
            return Listing(id: id, title: title, channel: text("channel", "uploader", "playlist_channel", "playlist_uploader"),
                           duration: Classifier.number(object["duration"]), views: (object["view_count"] as? NSNumber)?.intValue, query: query,
                           channelId: text("channel_id", "playlist_channel_id"), handle: handle ?? scope.map { $0.hasPrefix("@") ? $0 : "@" + $0 },
                           verified: object["channel_is_verified"] as? Bool,
                           width: (object["width"] as? NSNumber)?.intValue, height: (object["height"] as? NSNumber)?.intValue,
                           isShort: [text("url"), text("webpage_url")].contains { $0.map(isShort) ?? false })
        }
    }

    /// A YouTube Short's address (`youtube.com/shorts/…`): a vertical video.
    public static func isShort(_ url: String) -> Bool {
        let lower = url.lowercased()
        return lower.contains("youtube.com/shorts/") || lower.contains("youtu.be/shorts/")
    }

    /// What an address alone says of a video's shape: vertical for a Short, else nil.
    public static func shape(url: String) -> PictureShape? { isShort(url) ? .portrait : nil }

    public struct Proposal: Sendable, Equatable {
        public var url: String
        public var media: Candidate.Media
        public var beats: [String]
        public var title: String?
        public var publisher: String?
        public var channel: String?
        public var published: String?
        public var sourceKind: String?
        public var why: String?
        /// The finder's own tier for it (1, 2 or 3): a claim, judged again by FindGood.
        public var tier: Int?
        public var channelHandle: String?
        /// Filled by FindGood, not the finder: the channel as FindGood's own YouTube listing had
        /// it, and FindGood's judgement of the source.
        public var channelId: String? = nil
        public var verified: Bool? = nil
        public var verdict: SourceVerdict? = nil
        /// Why it is never used (a stock library, a blocked uploader): left on the web unfetched.
        public var blocked: String? = nil
        /// Which rung of the beat's ladder it answers; nil when the finder didn't say.
        public var level: Level? = nil
        /// For a long video: where the moment starts, in seconds, as the finder saw it.
        public var start: Double? = nil
        /// v8: the beat's reading it answers (literal, broader or context); nil when the finder didn't say.
        public var reading: Beat.Reading.Kind? = nil
        /// The page a photo's file is on, when `url` is the file itself (the photo round's web photos): kept as
        /// where it came from (`Candidate.foundOn`). Nil when the finder didn't say.
        public var page: String? = nil
        /// How FindGood came by it, in words (`Candidate.foundBy`): set by FindGood, never the finder.
        public var foundBy: String? = nil
    }

    /// A beat the finder says no camera or press photo could show: given up on, not searched.
    public struct Unfilmable: Sendable, Equatable {
        public var beat: String
        public var reason: String
    }

    public struct Reply: Sendable {
        public var proposals: [Proposal]
        /// The searches it ran, for the ledger.
        public var searched: [String]
        /// Beats it gave up on as unfilmable.
        public var unfilmable: [Unfilmable] = []
    }

    /// `known` are candidates already proposed for these beats (fetched or not), so it looks for others.
    /// `archive` are the Moving Image Archive's shots for these beats, found the same way as the YouTube listings.
    /// `vault` are the private Public Domain vault's shots, searched first of all (Archive #1).
    /// `sources` names the newsrooms of the organisations the beats name.
    public static func task(beats: [Beat], sheet: BeatSheet, project: FindProject, listings: [Listing], vault: [PublicDomainArchive.Shot] = [],
                            archive: [MovingImageArchive.Shot] = [], known: [Candidate], sources: SourceList = .builtIn) -> CodexTask<Reply> {
        let ids = Set(beats.map(\.id))
        // A beat to dig for may take more proposals (`HuntEffort.proposals`).
        let caps = Dictionary(beats.map { ($0.id, HuntEffort.proposals($0)) }, uniquingKeysWith: { a, _ in a })
        return CodexTask(prompt: prompt(beats: beats, sheet: sheet, project: project, listings: listings, vault: vault, archive: archive, known: known, sources: sources),
                         schema: schema) { text in
            try parse(text, beats: ids, caps: caps)
        }.job(.finder)
    }

    /// What to ask the Moving Image Archive for a beat: what should be seen (its search reads a
    /// described shot), then the beat's search ideas, each once. Nil when all have been tried.
    /// A beat with readings asks by its narrowest subject, then the readings' searches (`HuntReadings.queries`).
    /// `mark` is how the archive keeps its searches among the beat's tried ones (`archiveTried`, `vaultTried`).
    static func archiveQuery(_ beat: Beat, tried: Set<String>, mark: (String) -> String = archiveTried) -> String? {
        let see = (HuntReadings.footage(beat).first?.subject ?? beat.see).trimmingCharacters(in: .whitespacesAndNewlines)
        let queries = HuntReadings.footage(beat).isEmpty ? beat.queries : HuntReadings.queries(beat)
        return ([String(see.prefix(200))] + queries).first { !$0.isEmpty && !tried.contains(mark($0)) }
    }

    /// How an archive search is kept among the beat's tried searches.
    static func archiveTried(_ query: String) -> String { "\(MovingImageArchive.publisher): \(query)" }
    /// How a Public Domain vault search is kept among the beat's tried searches.
    static func vaultTried(_ query: String) -> String { "\(PublicDomainArchive.publisher): \(query)" }

    /// What a beat has and still needs, as the finder reads it: `has 1 option (own 0, found 1, web 0);
    /// needs 2 more videos`. With a hunt's quota, the need is what the done rule leaves (two good in
    /// all, so never more than two); else the target's.
    static func standing(_ beat: Beat, project: FindProject) -> String {
        let need = project.target.need(beat)
        let count = project.doneCount(beat)
        let own = count.ownExact + count.ownClose
        let found = count.library
        let web = count.exact + count.close - found
        let have = count.counted
        let kind = need.videos > 0 ? "video" : need.stills > 0 ? "still" : "option"
        let head = "has \(have) option\(have == 1 ? "" : "s") (own \(own), found \(found), web \(web)); "
        // A beat to dig for aims for eight, from different directions (`HuntEffort`).
        if project.quota != nil, HuntEffort.effort(beat) == .dig {
            guard !project.satisfied(beat) else { return head + "needs nothing more" }
            let needs = min(max(1, HuntEffort.digGood - have), HuntEffort.digProposals)
            return head + "needs \(needs) more \(kind)\(needs == 1 ? "" : "s"), from different directions"
        }
        // A beat with readings: what each reading still wants (the first to find anything two, the others one each).
        let kinds = HuntReadings.kinds(beat)
        if project.quota != nil, !kinds.isEmpty {
            guard !project.satisfied(beat) else { return head + "needs nothing more" }
            var left = perBeat
            let wants = HuntReadings.wanted(kinds, good: HuntReadings.good(kinds, counted: have, tagged: count.byReading)).compactMap { want -> String? in
                let n = min(want.count, left)
                left -= n
                return n > 0 ? "\(n) \(want.kind.rawValue)" : nil
            }
            return head + (wants.isEmpty ? "needs nothing more" : "needs \(wants.joined(separator: ", ")) (\(kind)s)")
        }
        let wanted: Int
        if project.satisfied(beat) { wanted = 0 }
        else if project.quota != nil { wanted = max(1, FindProject.goodEnough - have) }
        else {
            let coverage = project.coverage(beat)
            wanted = max(0, coverage.needVideos - coverage.videos) + max(0, coverage.needStills - coverage.stills)
                + max(0, coverage.needAny - max(0, coverage.videos - coverage.needVideos) - max(0, coverage.stills - coverage.needStills))
        }
        let needs = min(wanted, perBeat)
        return head + (needs == 0 ? "needs nothing more" : "needs \(needs) more \(kind)\(needs == 1 ? "" : "s")")
    }

    static func prompt(beats: [Beat], sheet: BeatSheet, project: FindProject, listings: [Listing], vault: [PublicDomainArchive.Shot] = [],
                       archive: [MovingImageArchive.Shot] = [], known: [Candidate], sources: SourceList = .builtIn) -> String {
        let people = Set(beats.flatMap(\.people)).compactMap { sheet.person($0) }
        let beatText = beats.map { beat in
            var lines = ["\(beat.id) (script line \(beat.line)), wants \(beat.want.rawValue); \(standing(beat, project: project))"]
            lines.append("  narration: \"\(beat.words)\"")
            lines.append("  show: \(beat.see)")
            if let subject = SubjectLine.text(beat, sheet: sheet) { lines.append("  \(subject)") }
            if let anchor = SubjectLine.anchor(beat) { lines.append("  \(anchor)") }
            if !beat.match.isEmpty { lines.append("  must match: \(beat.match.joined(separator: "; "))") }
            // CutGood's research before the hunt (`BeatResearch`): what happened, the pictures best first, leads to try first.
            if let research = BeatResearch.finderLines(beat) { lines.append(research) }
            // Readings take the place of the fallback ladder and the search ideas.
            let readings = HuntReadings.lines(beat, indent: "  ")
            if let readings { lines.append("  readings, narrowest first (label each proposal with the one it shows):\n" + readings) }
            if readings == nil, let fallback = beat.fallback?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty { lines.append("  fallback: \(fallback)") }
            if readings == nil, let general = beat.general?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty { lines.append("  general: \(general)") }
            if let findability = beat.findability, findability != .common { lines.append("  findability: \(findability.rawValue)") }
            if beat.effort == .dig { lines.append("  how hard to look: dig") }
            if !beat.people.isEmpty { lines.append("  people: \(beat.people.compactMap { sheet.person($0)?.name }.joined(separator: ", "))") }
            // Where the story happened, so its own media are searched in its own language (`Locality`).
            if let place = Locality.line(beat) { lines.append(place) }
            if let note = beat.note { lines.append("  note: \(note)") }
            if let context = ContextLine.text(beat) { lines.append("  \(context)") }
            if readings == nil, !beat.queries.isEmpty { lines.append("  search ideas: \(beat.queries.joined(separator: " | "))") }
            if let tried = project.tried[beat.id], !tried.isEmpty { lines.append("  already searched (try something else): \(tried.suffix(20).joined(separator: " | "))") }
            return lines.joined(separator: "\n")
        }.joined(separator: "\n\n")
        let peopleText = people.isEmpty ? "" : "\nPeople:\n" + people.map { "- \($0.name)" + ($0.aliases.isEmpty ? "" : " (also \($0.aliases.joined(separator: ", ")))") + ($0.role.isEmpty ? "" : ": \($0.role)") }.joined(separator: "\n") + "\n"
        let listingText = listings.isEmpty ? "none" : listings.map(\.row).joined(separator: "\n")
        // The organisations the beats name, and their own newsrooms: every one is searched.
        let organisations = Classifier.unique(beats.flatMap { SourceList.organisations($0, sheet: sheet) })
        let rooms = sources.newsrooms(for: organisations)
        let roomText = rooms.isEmpty ? "" : "\nNewsrooms FindGood knows for these beats:\n" + rooms.map { room in
            "- \(room.org): " + (room.pages + [room.siteSearch]).joined(separator: " | ") + (room.handle.map { " | YouTube \($0)" } ?? "")
                + (room.loginWalled == true ? " (its media library needs a sign-in: propose the page, it is fetched by hand)" : "")
        }.joined(separator: "\n") + "\n"
        let vaultText = vault.isEmpty ? "none" : vault.map { shot in
            "- \(shot.url) | \(shot.sourceTitle)" + (shot.sourceYear.map { " | \($0)" } ?? "")
                + String(format: " | shot at %.1f–%.1f s in the film", shot.start, shot.end)
                + ((shot.provenance.collection ?? shot.provenance.archive).map { " | \($0)" } ?? "")
                + (shot.summary.map { " | shows: \(String($0.prefix(160)))" } ?? "")
                + " | searched: \(shot.query)"
        }.joined(separator: "\n")
        let archiveText = archive.isEmpty ? "none" : archive.map { shot in
            "- \(shot.url) | \(shot.sourceTitle)" + (shot.sourceYear.map { " | \($0)" } ?? "")
                + String(format: " | shot at %.1f–%.1f s in the film", shot.start, shot.end) + (shot.colorMode.map { " | \($0)" } ?? "")
                + " | searched: \(shot.query)"
        }.joined(separator: "\n")
        let knownText = known.isEmpty ? "none yet" : known.prefix(60).map { "- \($0.url) (\($0.title ?? $0.publisher ?? ""); \($0.status == .checked ? "fetched and checked" : $0.status.rawValue))" }.joined(separator: "\n")
        // The finder's judgement, as built in or as edited in CutGood's Settings › AI (`PromptParts.finderBrief`…).
        let readingsLine = beats.contains { !HuntReadings.footage($0).isEmpty } ? "\n" + readingsRule : ""
        let languages = sheet.languages.isEmpty ? "any local language that fits" : sheet.languages.joined(separator: ", ")
        let briefText = PromptBook.text(PromptParts.finderBrief, ["perBeat": "\(perBeat)", "enoughExact": "\(enoughExact)"])
        let whereText = PromptBook.text(PromptParts.finderSources, ["languages": languages])
        let stepsText = PromptBook.text(PromptParts.finderSteps, ["rareSearches": "\(rareSearches)", "readings": readingsLine])
        // Beats to dig for (`HuntEffort`): the real thing only, from different directions.
        let digText = beats.contains { $0.effort == .dig }
            ? "\n\n" + PromptBook.text(PromptParts.finderDig, ["proposals": "\(HuntEffort.digProposals)", "perDirection": "\(HuntEffort.perDirection)"]) : ""
        return """
        \(briefText)

        \(whereText)

        \(stepsText)\(digText)

        How to judge (the channel's own instructions):
        \(project.prompt)

        FindGood searched YouTube for these beats already, inside some broadcasters' channels too. Judge each result by its \
        title and what it would show, not by its channel: any real footage is fine, a personal video or a spotter's clip never \
        is. Results (address | title | channel (@handle, verified) | known or unlisted | length | views):
        \(listingText)
        \(roomText)
        FindGood searched its own private Public Domain vault first (Priority #1: verified public-domain films from the Internet \
        Archive, NASA, NARA and DVIDS, each result one shot, fetched as that shot alone and free to reuse). Prefer a fitting vault \
        shot over the same thing elsewhere; propose the address exactly as given, with publisher "Public Domain", source_kind \
        archive and tier 1. Results (address | film | year | where the shot is | collection | what it shows | search):
        \(vaultText)

        FindGood searched the Moving Image Archive for these beats too. Each result is one shot inside a longer film; FindGood \
        takes the whole film (the shot's place in it is noted), so propose the address exactly as given, with publisher \
        "Moving Image Archive" and source_kind archive. Several shots of one film are one proposal. Results (address | film | \
        year | where the shot is | colour | search):
        \(archiveText)

        Already proposed for these beats (don't repeat them):
        \(knownText)
        \(peopleText)
        \(ContextLine.header(sheet, beats: beats))The beats:
        \(beatText)

        For each proposal: url; media (video or still); beats (the ids it serves, most fitting first); level (show, fallback or \
        general);\(beats.contains { !HuntReadings.footage($0).isEmpty } ? " reading (for a beat with readings: literal, broader or context);" : "") title; publisher (who made it: "Air India", "BBC News", "British Pathé"); channel (the account it's on, if \
        different); channel_handle (its YouTube @handle, if on YouTube); published (YYYY-MM-DD or year, if shown); source_kind \
        (official, broadcaster, news, agency, archive, museum, government, other); tier (1 for news, a broadcaster, an archive or the \
        subject's own, else 2); start_s (for a video over \
        10 minutes); why (one line: what it shows and how exact it is). unfilmable: the beats given up on, each with its reason. \
        searched: the searches you actually ran.
        """
    }

    /// For beats with readings (v8, docs/HUNT_RULES.md "Readings"): reading by reading, with their own searches.
    static var readingsRule: String { PromptBook.text(PromptParts.finderReadings) }

    static let schema = """
    {"type":"object","required":["proposals","unfilmable","searched"],"properties":{\
    "proposals":{"type":"array","items":{"type":"object","required":["url","media","beats","level","title","publisher","source_kind","tier","why"],"properties":{\
    "url":{"type":"string"},"media":{"enum":["video","still"]},"beats":{"type":"array","items":{"type":"string"}},\
    "level":{"enum":["show","fallback","general"]},"reading":{"enum":["literal","broader","context"]},\
    "title":{"type":"string"},"publisher":{"type":"string"},"channel":{"type":"string"},"channel_handle":{"type":"string"},\
    "published":{"type":"string"},"source_kind":{"type":"string"},"tier":{"enum":[1,2]},"start_s":{"type":"number"},"why":{"type":"string"}}}},\
    "unfilmable":{"type":"array","items":{"type":"object","required":["beat","reason"],"properties":{\
    "beat":{"type":"string"},"reason":{"type":"string"}}}},\
    "searched":{"type":"array","items":{"type":"string"}}}}
    """

    /// `unfilmable`: false for the photo round's reply, which never gives a beat up (its beats take their proposals).
    /// `caps`: the most proposals a beat may take, where not `perBeat` (a beat to dig for: `HuntEffort.proposals`).
    static func parse(_ text: String, beats: Set<String>, unfilmable: Bool = true, caps: [String: Int] = [:]) throws -> Reply {
        guard let object = try CodexVision.extractJSON(text) as? [String: Any] else { throw CodexVisionError.invalidReply("the reply was not one JSON object") }
        guard let items = object["proposals"] as? [[String: Any]] else { throw CodexVisionError.invalidReply("there is no proposals list") }
        func field(_ value: Any?) -> String? { (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty }
        // Given up on: those beats take no proposals.
        var given: [Unfilmable] = []
        for item in (unfilmable ? object["unfilmable"] as? [[String: Any]] : nil) ?? [] {
            guard let beat = field(item["beat"])?.uppercased(), beats.contains(beat), !given.contains(where: { $0.beat == beat }) else { continue }
            given.append(Unfilmable(beat: beat, reason: field(item["reason"]) ?? "No camera or press photo could show it."))
        }
        let gaveUp = Set(given.map(\.beat))
        // At most `perBeat` a beat, in the finder's order (best first): a proposal past the cap for
        // every beat it names is dropped; one still in room for some keeps only those.
        var count: [String: Int] = [:]
        let proposals = items.compactMap { item -> Proposal? in
            guard let url = field(item["url"]), url.hasPrefix("http"), URL(string: url) != nil else { return nil }
            let served = Classifier.unique(Classifier.strings(item["beats"]).map { $0.uppercased() }.filter(beats.contains))
                .filter { !gaveUp.contains($0) && count[$0, default: 0] < (caps[$0] ?? perBeat) }
            guard !served.isEmpty else { return nil }
            for beat in served { count[beat, default: 0] += 1 }
            let level = field(item["level"]).flatMap { Level(rawValue: $0.lowercased()) }
            let start = Classifier.number(item["start_s"]).flatMap { $0 > 0 ? $0 : nil }
            // The level and the moment ride along in `why`, which the project keeps.
            var why = field(item["why"])
            if let level, level != .show { why = "[\(level.rawValue)] " + (why ?? "") }
            if let start { why = (why.map { $0 + " " } ?? "") + "(the moment is about \(ContactSheetMaker.timecode(start)) in)" }
            var proposal = Proposal(url: url, media: field(item["media"]) == "still" ? .still : .video, beats: served,
                                    title: field(item["title"]), publisher: field(item["publisher"]), channel: field(item["channel"]),
                                    published: field(item["published"]), sourceKind: field(item["source_kind"])?.lowercased(), why: why,
                                    tier: Classifier.number(item["tier"]).map { Int($0) }.flatMap { (1...3).contains($0) ? $0 : nil },
                                    channelHandle: field(item["channel_handle"]).map { $0.hasPrefix("@") ? $0 : "@" + $0 })
            proposal.level = level
            proposal.start = start
            proposal.reading = HuntReadings.kind(field(item["reading"]))
            proposal.page = field(item["page"]).flatMap { $0.hasPrefix("http") && Candidate.key($0) != Candidate.key(url) ? $0 : nil }
            return proposal
        }
        return Reply(proposals: proposals, searched: Classifier.unique(Classifier.strings(object["searched"])), unfilmable: given)
    }
}
