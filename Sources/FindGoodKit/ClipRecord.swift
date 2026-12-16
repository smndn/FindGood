import Foundation
import CutGoodCore

/// Everything FindGood knows about one clip: the sidecar written beside a copied clip
/// (`IMG_7513.MOV.findgood.json`) and the catalog entry kept for every clip it has seen. It
/// is the source of truth; the SQLite index is rebuilt from these. Plain JSON, so a library
/// folder can be uploaded anywhere and still carry its metadata. See docs/RECORD_FORMAT.md.
public struct ClipRecord: Codable, Equatable, Sendable {
    public static let currentSchema = "findgood.clip.v2"

    public var schema: String
    /// `Fingerprint.id`: the same bytes give the same id wherever the file lives.
    public var id: String
    public var source: Source
    public var media: Media?
    /// Worked out locally, for free.
    public var facts: Facts?
    /// What was said, for clips where a voice was heard; free, on the Mac. Read from the record index only when asked
    /// for (`ClipDetails`): browsing and searching use `hasTranscript` and the spoken index instead.
    public var transcript: ClipTranscript? {
        get { details.transcript }
        set { uniqueDetails().setTranscript(newValue) }
    }
    public var sheet: Sheet?
    /// The AI's reading of the contact sheet.
    public var classification: Classification?
    /// Why the pre-screen kept it from the AI (`PreScreen`): mostly talking to camera. Nil when
    /// it was not skipped.
    public var skipped: String?
    public var review: Review?
    public var library: LibraryCopy?
    /// Why the clip could not be read or classified; nil when it was.
    public var problem: String?
    /// Overlay libraries only: where found footage came from. Nil for your own footage.
    public var origin: Origin?
    /// Overlay and Music libraries: the videos that used this clip or track, newest last. A track's comes from
    /// CutGood's note (`MusicTracks`).
    public var usage: [Usage]?
    /// Overlay libraries only: 1…5 after a video is finished, for deciding what stays on the drive.
    public var rating: Int?
    /// Overlay libraries only: every Good Junk beat this clip was offered for, oldest first. A clip found
    /// for one production is there for every later one; pruning keeps what was found recently.
    public var foundFor: [FoundFor]?
    /// Overlay libraries only: which shelf of the library the clip sits on, from its folder (`OwnMedia`).
    /// "meme" for a file under `Memes/`, "yours" for one under `Yours/`; nil for footage found by a hunt.
    /// Hunts never offer a meme; you reach for one yourself (the Memes tab, CutGood's Quick Find).
    public var shelf: String?
    /// Words written on the picture (a meme's caption, a sign), read on this Mac from the contact sheet;
    /// nil when none were read or it was never looked at.
    public var screenText: String?
    /// The clip split into the shots an editor would use, framed and described (`ShotIndex`); nil until indexed. Read
    /// from the record index only when asked for (`ClipDetails`): search and ordering use `indexSpans`.
    public var shotIndex: ShotIndex? {
        get { details.shotIndex }
        set { uniqueDetails().setShotIndex(newValue) }
    }
    /// Music libraries only: how a track was made and what it sounds like, copied from CutGood's note
    /// (`MusicTracks`); empty for a track dropped in by hand. Never footage.
    public var music: Music?
    /// The vault (docs/VAULT.md): the full file's SHA-256, lowercase hex, once the whole original was read
    /// (`LocationVerifier`). A copy anywhere counts only when its bytes hash to this. Kept in the sidecar too.
    public var sha256: String?
    /// The vault: the home base's revision of this record, raised on every change it applies, so a mirror asks only
    /// for what changed since. Catalogue only, never in a sidecar.
    public var rev: Int?
    /// The vault: every place the clip's bytes are known to be (`ClipLocation`, by `VaultLocation.id`). Catalogue only,
    /// never in a sidecar: a verify pass must not rewrite files CutGood watches.
    public var locations: [ClipLocation]?
    /// The transcript and shot index, decoded or still to be read (`ClipDetails`), shared by copies until one changes.
    var details = ClipDetails()

    public init(id: String, source: Source) {
        schema = Self.currentSchema; self.id = id; self.source = source
    }

    /// Whether the transcript and shot index have been read (diagnostics: a record opened from the index has neither).
    public var detailsRead: Bool { details.isDecoded }
    /// Whether the clip has a transcript, without reading it.
    public var hasTranscript: Bool { details.hasTranscript }
    /// Whether the clip has a shot index, without reading it.
    public var hasShotIndex: Bool { details.hasShotIndex }
    /// The shot index's described B-roll shots (`ShotIndex.spans()`), kept with the record (and in the record index) so
    /// search and ordering never read the whole index; nil when it has none.
    public var indexSpans: [ShotSpan]? { details.indexSpans }

    /// The details box, copied first when another record shares it (value semantics for `transcript` and `shotIndex`).
    private mutating func uniqueDetails() -> ClipDetails {
        if !isKnownUniquelyReferenced(&details) { details = details.copy() }
        return details
    }

    private enum CodingKeys: String, CodingKey { case schema, id, source, media, facts, transcript, sheet, classification, skipped, review, library, problem, origin, usage, rating, foundFor, shelf, screenText, shotIndex, music, sha256, rev, locations }

    /// Facts and the sheet are worked out again for free, so an older shape of either is
    /// dropped rather than making the whole record unreadable. Everything else must decode:
    /// the classification cost money and the review is the creator's.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        schema = try c.decode(String.self, forKey: .schema)
        id = try c.decode(String.self, forKey: .id)
        source = try c.decode(Source.self, forKey: .source)
        media = try c.decodeIfPresent(Media.self, forKey: .media)
        facts = (try? c.decodeIfPresent(Facts.self, forKey: .facts)) ?? nil
        let transcript = (try? c.decodeIfPresent(ClipTranscript.self, forKey: .transcript)) ?? nil
        sheet = (try? c.decodeIfPresent(Sheet.self, forKey: .sheet)) ?? nil
        classification = try c.decodeIfPresent(Classification.self, forKey: .classification)
        skipped = try c.decodeIfPresent(String.self, forKey: .skipped)
        review = try c.decodeIfPresent(Review.self, forKey: .review)
        library = try c.decodeIfPresent(LibraryCopy.self, forKey: .library)
        problem = try c.decodeIfPresent(String.self, forKey: .problem)
        origin = try c.decodeIfPresent(Origin.self, forKey: .origin)
        usage = try c.decodeIfPresent([Usage].self, forKey: .usage)
        rating = try c.decodeIfPresent(Int.self, forKey: .rating)
        foundFor = (try? c.decodeIfPresent([FoundFor].self, forKey: .foundFor)) ?? nil
        shelf = (try? c.decodeIfPresent(String.self, forKey: .shelf)) ?? nil
        screenText = (try? c.decodeIfPresent(String.self, forKey: .screenText)) ?? nil
        // An index in a shape this build can't read is found again rather than making the record unreadable.
        let shotIndex = (try? c.decodeIfPresent(ShotIndex.self, forKey: .shotIndex)) ?? nil
        // Copied from CutGood's note, so it is read again rather than making the record unreadable.
        music = (try? c.decodeIfPresent(Music.self, forKey: .music)) ?? nil
        // The vault's fields (FindGood 0.27): checked again from the files rather than making the record unreadable.
        sha256 = (try? c.decodeIfPresent(String.self, forKey: .sha256)) ?? nil
        rev = (try? c.decodeIfPresent(Int.self, forKey: .rev)) ?? nil
        locations = (try? c.decodeIfPresent([ClipLocation].self, forKey: .locations)) ?? nil
        details = ClipDetails(transcript: transcript, shotIndex: shotIndex)
    }

    /// Every field as the record format has it (`encode` would have been made the same way: optional fields left out
    /// when nil). With `ClipRecord.lightKey` set in the encoder's user info, the transcript and shot index are left out
    /// (the record index keeps them apart, `RecordIndex`). With `ClipRecord.sidecarKey`, `locations` and `rev` are left
    /// out (the sidecar beside media, `Library.save`).
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(schema, forKey: .schema)
        try c.encode(id, forKey: .id)
        try c.encode(source, forKey: .source)
        try c.encodeIfPresent(media, forKey: .media)
        try c.encodeIfPresent(facts, forKey: .facts)
        let light = encoder.userInfo[Self.lightKey] as? Bool == true
        if !light { try c.encodeIfPresent(transcript, forKey: .transcript) }
        try c.encodeIfPresent(sheet, forKey: .sheet)
        try c.encodeIfPresent(classification, forKey: .classification)
        try c.encodeIfPresent(skipped, forKey: .skipped)
        try c.encodeIfPresent(review, forKey: .review)
        try c.encodeIfPresent(library, forKey: .library)
        try c.encodeIfPresent(problem, forKey: .problem)
        try c.encodeIfPresent(origin, forKey: .origin)
        try c.encodeIfPresent(usage, forKey: .usage)
        try c.encodeIfPresent(rating, forKey: .rating)
        try c.encodeIfPresent(foundFor, forKey: .foundFor)
        try c.encodeIfPresent(shelf, forKey: .shelf)
        try c.encodeIfPresent(screenText, forKey: .screenText)
        if !light { try c.encodeIfPresent(shotIndex, forKey: .shotIndex) }
        try c.encodeIfPresent(music, forKey: .music)
        try c.encodeIfPresent(sha256, forKey: .sha256)
        if encoder.userInfo[Self.sidecarKey] as? Bool != true {
            try c.encodeIfPresent(rev, forKey: .rev)
            try c.encodeIfPresent(locations, forKey: .locations)
        }
    }

    /// Encoder user info: leave out the transcript and the shot index.
    public static let lightKey = CodingUserInfoKey(rawValue: "findgood.light")!
    /// Encoder user info: the sidecar beside media, without `locations` and `rev`.
    public static let sidecarKey = CodingUserInfoKey(rawValue: "findgood.sidecar")!

    /// The shelves of an Overlay library, by the folder a file sits in.
    public enum Shelf {
        public static let meme = "meme"
        public static let yours = "yours"
    }

    /// On the Memes shelf: never offered by a hunt.
    public var isMeme: Bool { shelf == Shelf.meme }

    /// A music track (a Music library's record): never searched, classified, indexed or pruned as footage.
    public var isMusic: Bool { music != nil }

    /// One Good Junk beat a clip was offered for (goodjunk.hunts.v1).
    public struct FoundFor: Codable, Equatable, Sendable {
        public var productionId: String
        public var segmentId: String
        public var beatId: String
        public var at: Date
        /// When Good Junk took the withdrawal of this option (the clip was thrown out after it was
        /// sent), and why; nil while it stands, or while the withdrawal waits to be sent.
        public var withdrawn: Date?
        public var withdrawnReason: String?
        public init(productionId: String, segmentId: String, beatId: String, at: Date = Date(), withdrawn: Date? = nil, withdrawnReason: String? = nil) {
            self.productionId = productionId; self.segmentId = segmentId; self.beatId = beatId; self.at = at
            self.withdrawn = withdrawn; self.withdrawnReason = withdrawnReason
        }
        /// The same production, segment and beat.
        public func same(_ other: FoundFor) -> Bool {
            productionId == other.productionId && segmentId == other.segmentId && beatId == other.beatId
        }
    }

    /// Whether the option sent for this beat was withdrawn.
    public func isWithdrawn(productionId: String, segmentId: String, beatId: String) -> Bool {
        foundFor?.contains { $0.productionId == productionId && $0.segmentId == segmentId && $0.beatId == beatId && $0.withdrawn != nil } ?? false
    }

    /// Records that this clip was offered for a beat (once per production, segment and beat).
    public mutating func markFound(_ entry: FoundFor) {
        var list = foundFor ?? []
        guard !list.contains(where: { $0.same(entry) }) else { return }
        list.append(entry)
        foundFor = list
    }

    /// Where a found clip came from: any website, channel or archive. Recorded for credits and for
    /// telling an airline's own upload from a re-upload; its `tier` decides whether it counts for a beat.
    public struct Origin: Codable, Equatable, Sendable {
        /// The page the clip was found on (a video page, an article, a newsroom post).
        public var url: String
        /// Who published it: "Singapore Airlines", "RTÉ News", "British Pathé".
        public var publisher: String?
        /// The channel or account when it differs from the publisher.
        public var channel: String?
        public var title: String?
        /// When the publisher put it out, as given (`2024-03-11`), if known.
        public var published: String?
        public var fetched: Date
        /// The Find project it was fetched for.
        public var project: String?
        /// How the finder ranked the source: official channel, news outlet, re-upload…
        public var sourceKind: String?
        /// The YouTube channel's id and @handle, whether it is verified, and how many follow it,
        /// as yt-dlp read them when the clip was fetched.
        public var channelId: String?
        public var handle: String?
        public var verified: Bool?
        public var followers: Int?
        /// FindGood's judgement of the source (`SourceTier`), and why.
        public var tier: SourceTier?
        public var tierReason: String?
        /// The tier as read today (`SourceTier.reread`): a creator only for being unknown, saved before 2026-10-12, is unknown.
        /// A creator's after all (Simon, 2026-10-15): the check saw a spotter's clip or a creator's own video, or the finder
        /// called an unknown uploader's video a creator's.
        public var effectiveTier: SourceTier? {
            let tier = SourceTier.reread(self.tier, reason: tierReason)
            if let videoKind, !videoKind.isUsable { return .creator }
            if tier == .unknown, sourceKind?.lowercased() == "creator" { return .creator }
            return tier
        }

        /// Why `effectiveTier` makes it a creator's when its saved tier doesn't; nil otherwise.
        public var creatorReason: String? {
            guard effectiveTier == .creator, SourceTier.reread(tier, reason: tierReason) != .creator else { return nil }
            if let videoKind, !videoKind.isUsable { return videoKind == .spotter ? "The picture is a spotter's clip" : "The picture is a creator's own video" }
            return "The finder calls it a creator's video"
        }
        /// The credit line to use on screen, if one is needed.
        public var credit: String?
        public var notes: String?
        /// What kind of video the found check saw (a commercial, the news, an interview, a spotter's clip…); nil
        /// for a still, and for a clip not checked since FindGood 0.17.0.
        public var videoKind: FootageKind?
        /// How it was first come by, in words (`Candidate.foundBy`), and the page it was found on when that isn't `url`.
        /// Nil for a clip fetched before FindGood 0.20.0.
        public var foundBy: String?
        public var page: String?

        public init(url: String, fetched: Date = Date()) { self.url = url; self.fetched = fetched }
    }

    /// One finished video that used a clip. A music track's come from CutGood's note: the video's title as
    /// `project`, with its id, the segment, and how it was used ("sent" to Final Cut).
    public struct Usage: Codable, Equatable, Sendable {
        public var project: String
        public var at: Date
        public var videoId: String?
        public var segmentId: String?
        public var segmentTitle: String?
        public var how: String?
        public init(project: String, at: Date = Date(), videoId: String? = nil, segmentId: String? = nil, segmentTitle: String? = nil, how: String? = nil) {
            self.project = project; self.at = at; self.videoId = videoId; self.segmentId = segmentId; self.segmentTitle = segmentTitle; self.how = how
        }
    }

    /// Where the clip came from on the bulk drive, which FindGood only ever reads.
    public struct Source: Codable, Equatable, Sendable {
        /// The folder FindGood was pointed at.
        public var root: String
        /// From `root`, with `/`: `MAY-26/BOM-KUL-ADL/iPhone17P/IMG_7513.MOV`.
        public var relativePath: String
        public var byteSize: Int64
        public var modified: Date
        public init(root: String, relativePath: String, byteSize: Int64, modified: Date) {
            self.root = root; self.relativePath = relativePath; self.byteSize = byteSize; self.modified = modified
        }
        /// The folders between the root and the file, outermost first: often month, route, camera.
        public var folders: [String] { Array(relativePath.split(separator: "/").dropLast().map(String.init)) }
        public var filename: String { String(relativePath.split(separator: "/").last ?? "") }
    }

    public struct Media: Codable, Equatable, Sendable {
        public var durationSeconds: Double
        /// As displayed, after the track's rotation.
        public var width: Int
        public var height: Int
        public var fps: Double?
        public var codec: String?
        public var recorded: Date?
        /// The camera's own local time when it wrote one (iPhones do: `2026-05-27T04:49:22+0530`).
        public var recordedLocal: String?
        public var location: Location?
        public var make: String?
        public var model: String?
        public var software: String?
        public init(durationSeconds: Double, width: Int, height: Int) {
            self.durationSeconds = durationSeconds; self.width = width; self.height = height
        }
    }

    public struct Location: Codable, Equatable, Sendable {
        public var latitude: Double
        public var longitude: Double
        public var altitude: Double?
    }

    public struct Sheet: Codable, Equatable, Sendable {
        public var layoutVersion: Int
        /// Of each page.
        public var columns: Int
        public var rows: Int
        /// Each frame's time in the clip, in reading order, across every page.
        public var timesSeconds: [Double]
        public var pages: Int
        public var plan: SheetPlan

        public init(layoutVersion: Int, columns: Int, rows: Int, timesSeconds: [Double], pages: Int = 1, plan: SheetPlan = .standard) {
            self.layoutVersion = layoutVersion; self.columns = columns; self.rows = rows; self.timesSeconds = timesSeconds
            self.pages = pages; self.plan = plan
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            layoutVersion = try c.decode(Int.self, forKey: .layoutVersion)
            columns = try c.decode(Int.self, forKey: .columns)
            rows = try c.decode(Int.self, forKey: .rows)
            timesSeconds = try c.decode([Double].self, forKey: .timesSeconds)
            pages = try c.decodeIfPresent(Int.self, forKey: .pages) ?? 1
            plan = try c.decodeIfPresent(SheetPlan.self, forKey: .plan) ?? .standard
        }

        private enum CodingKeys: String, CodingKey { case layoutVersion, columns, rows, timesSeconds, pages, plan }

        public var perPage: Int { columns * rows }
    }

    public struct Classification: Codable, Equatable, Sendable {
        public var tier: Tier
        public var kind: Kind
        public var confidence: Double
        public var description: String
        public var tags: [String]
        /// The brief's own lists, keyed by `Brief.Facet.key`: airlines, aircraft, cabin_class…
        public var facets: [String: [String]]
        /// 1…5: how good it looks, not how useful it is.
        public var quality: Int
        /// A thumbnail or opening-hook shot, not merely usable.
        public var hero: Bool
        public var light: String?
        public var weather: String?
        public var people: String?
        public var mood: String?
        /// Reflections, dirty window, shake, obstructed, dark, blur, overexposed.
        public var issues: [String]
        /// The clip as a whole.
        public var shot: Shot
        /// The distinct shots inside the clip, in order: what search and overlay use.
        public var shots: [ShotSpan]
        /// Version 1 only; version 2 records keep this in `shots`.
        public var bestMoments: [Moment]
        public var reason: String
        public var model: String
        public var effort: String?
        /// `Brief.id` of the brief it was asked with, so a changed brief can re-ask.
        public var briefId: String
        /// `Classifier.promptVersion`; nil for the first version.
        public var promptVersion: String?
        /// Tokens the request used, when the CLI reported them.
        public var tokens: Int?
        /// The API-equivalent price Claude Code reports (a subscription is not charged it).
        public var costUSD: Double?
        public var at: Date

        public init(tier: Tier, kind: Kind, confidence: Double, description: String, tags: [String], facets: [String: [String]],
                    quality: Int, hero: Bool = false, light: String? = nil, weather: String? = nil, people: String? = nil, mood: String? = nil,
                    issues: [String] = [], shot: Shot, shots: [ShotSpan] = [], bestMoments: [Moment] = [], reason: String,
                    model: String, effort: String?, briefId: String, promptVersion: String? = nil, tokens: Int? = nil, costUSD: Double? = nil, at: Date) {
            self.tier = tier; self.kind = kind; self.confidence = confidence; self.description = description; self.tags = tags
            self.facets = facets; self.quality = quality; self.hero = hero; self.light = light; self.weather = weather
            self.people = people; self.mood = mood; self.issues = issues; self.shot = shot; self.shots = shots
            self.bestMoments = bestMoments; self.reason = reason; self.model = model; self.effort = effort; self.briefId = briefId
            self.promptVersion = promptVersion; self.tokens = tokens; self.costUSD = costUSD; self.at = at
        }

        private enum CodingKeys: String, CodingKey {
            case tier, kind, confidence, description, tags, facets, quality, hero, light, weather, people, mood, issues, shot, shots
            case bestMoments, reason, model, effort, briefId, promptVersion, tokens, costUSD, at
        }
        private enum LegacyKeys: String, CodingKey { case entities }

        /// Reads version 1 records too: their `entities` become `facets`, missing fields take defaults.
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            tier = try c.decode(Tier.self, forKey: .tier)
            kind = try c.decodeIfPresent(Kind.self, forKey: .kind) ?? .mixed
            confidence = try c.decodeIfPresent(Double.self, forKey: .confidence) ?? 0.5
            description = try c.decodeIfPresent(String.self, forKey: .description) ?? ""
            tags = try c.decodeIfPresent([String].self, forKey: .tags) ?? []
            facets = try c.decodeIfPresent([String: [String]].self, forKey: .facets)
                ?? decoder.container(keyedBy: LegacyKeys.self).decodeIfPresent([String: [String]].self, forKey: .entities) ?? [:]
            quality = try c.decodeIfPresent(Int.self, forKey: .quality) ?? 3
            hero = try c.decodeIfPresent(Bool.self, forKey: .hero) ?? false
            light = try c.decodeIfPresent(String.self, forKey: .light)
            weather = try c.decodeIfPresent(String.self, forKey: .weather)
            people = try c.decodeIfPresent(String.self, forKey: .people)
            mood = try c.decodeIfPresent(String.self, forKey: .mood)
            issues = try c.decodeIfPresent([String].self, forKey: .issues) ?? []
            shot = try c.decodeIfPresent(Shot.self, forKey: .shot) ?? Shot(type: "wide", motion: "static", creatorInFrame: false)
            shots = try c.decodeIfPresent([ShotSpan].self, forKey: .shots) ?? []
            bestMoments = try c.decodeIfPresent([Moment].self, forKey: .bestMoments) ?? []
            reason = try c.decodeIfPresent(String.self, forKey: .reason) ?? ""
            model = try c.decodeIfPresent(String.self, forKey: .model) ?? ""
            effort = try c.decodeIfPresent(String.self, forKey: .effort)
            briefId = try c.decodeIfPresent(String.self, forKey: .briefId) ?? ""
            promptVersion = try c.decodeIfPresent(String.self, forKey: .promptVersion)
            tokens = try c.decodeIfPresent(Int.self, forKey: .tokens)
            costUSD = try c.decodeIfPresent(Double.self, forKey: .costUSD)
            at = try c.decodeIfPresent(Date.self, forKey: .at) ?? .distantPast
        }

        /// Quality, lifted for hero shots and marked down for each problem: the "best first" order.
        public var score: Double { Double(quality) + (hero ? 1.5 : 0) - Double(issues.count) * 0.4 }
    }

    public struct Shot: Codable, Equatable, Sendable {
        public var type: String
        public var motion: String
        public var creatorInFrame: Bool
    }

    /// One shot inside a clip: a stretch that shows one thing.
    public struct ShotSpan: Codable, Equatable, Sendable {
        public var start: Double
        public var end: Double
        public var description: String
        public var subjects: [String]
        /// wide, medium, close, detail, pov.
        public var size: String
        /// static, pan, tilt, handheld, gimbal, moving-vehicle, zoom.
        public var motion: String
        /// establishing, cutaway, detail, transition, reveal, atmosphere.
        public var role: String
        public var quality: Int
        public var hero: Bool
    }

    public struct Moment: Codable, Equatable, Sendable {
        public var start: Double
        public var end: Double
        public var note: String
    }

    public struct Review: Codable, Equatable, Sendable {
        public enum Decision: String, Codable, Sendable { case keep, reject }
        public var decision: Decision
        public var at: Date
        public init(decision: Decision, at: Date = Date()) { self.decision = decision; self.at = at }
    }

    public struct LibraryCopy: Codable, Equatable, Sendable {
        /// From the library folder, with `/`.
        public var relativePath: String
        public var copiedAt: Date
    }
}

/// How sure FindGood is that a clip belongs in the B-roll library, best first.
public enum Tier: String, Codable, CaseIterable, Comparable, Sendable {
    case definitely, likely, unsure, unlikely, reject

    public var title: String {
        switch self {
        case .definitely: "Definitely B-roll"
        case .likely: "Likely B-roll"
        case .unsure: "50/50"
        case .unlikely: "Probably not"
        case .reject: "Reject"
        }
    }

    public static func < (a: Tier, b: Tier) -> Bool { allCases.firstIndex(of: a)! < allCases.firstIndex(of: b)! }
}

public enum Kind: String, Codable, CaseIterable, Sendable {
    case bRoll = "b-roll"
    case timelapseSource = "timelapse-source"
    case timelapse
    case windowView = "window-view"
    case talkingToCamera = "talking-to-camera"
    case mixed
    case unusable
}

extension ClipRecord {
    /// Only a reviewed keep is copied; the classifier suggests, it never decides.
    public var keeps: Bool { review?.decision == .keep }
}
