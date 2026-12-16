import Foundation

// Good Junk (https://api.goodjunk.app): productions, segments and their frozen script versions,
// links from app records to them, and the change feed. See the GoodJunk repo, docs/DESIGN.md.
// CutGood and FindGood call it with their own Good Junk sign-in token (cutgood-api, findgood).

public struct GJProduction: Codable, Sendable, Identifiable, Equatable, Hashable {
    public let id: String
    public let org_id: String
    public let org_name: String?
    public let title: String
    public let created_at: String
    public let updated_at: String
    public let archived_at: String?
    /// Segments not dropped (list responses only).
    public let segments: Int?
    public let last_sent_at: String?
    /// Which apps' records stand for the whole production, sorted: `["cutgood:video", "writegood:project"]`
    /// (list responses only).
    public let linked: [String]?
}

/// One frozen copy of a segment's script, as WriteGood sent it. Never changes.
public struct GJSegmentVersion: Codable, Sendable, Identifiable, Equatable, Hashable {
    public let id: String
    public let n: Int
    public let title: String
    public let text_markdown: String
    public let sha256: String
    public let words: Int
    public let sent_by: String
    public let sent_at: String
}

public struct GJSegment: Codable, Sendable, Identifiable, Equatable, Hashable {
    public let id: String
    public let production_id: String
    public let key: String
    public let position: Int
    public let title: String
    /// draft | final | dropped
    public let status: String
    /// The latest version, nil before anything was sent.
    public let version: GJSegmentVersion?
}

public struct GJLink: Codable, Sendable, Identifiable, Equatable, Hashable {
    public let id: String
    public let production_id: String
    public let segment_id: String?
    public let app: String
    public let kind: String
    public let external_id: String
    public let meta: JSONValue?
}

extension JSONValue: Hashable {
    public func hash(into hasher: inout Hasher) {
        switch self {
        case .null: hasher.combine(0)
        case .bool(let v): hasher.combine(v)
        case .number(let v): hasher.combine(v)
        case .string(let v): hasher.combine(v)
        case .array(let v): hasher.combine(v)
        case .object(let v): hasher.combine(v)
        }
    }
}

public struct GJProductionDetail: Codable, Sendable, Equatable {
    public let production: GJProduction
    public let segments: [GJSegment]
    public let links: [GJLink]
    /// The caller's role in the production's organization.
    public let role: String?
}

/// A hunt job: one segment's huntable beats, queued for a FindGood worker.
public struct GJHunt: Codable, Sendable, Identifiable, Equatable, Hashable {
    public let id: String
    public let production_id: String
    public let segment_id: String
    public let segment_version: Int?
    /// full | top-up
    public let kind: String
    public let beat_count: Int
    /// queued | claimed | running | done | failed | cancelled
    public let status: String
    public let worker_name: String?
    public let progress: JSONValue?
    public let error: String?
    public let created_at: String
    public let updated_at: String
    public let finished_at: String?
    /// Results posted so far.
    public let results: Int
    /// Options wanted per beat.
    public var options: GJHuntOptions? = nil
    /// When a worker last took it, and when one first did (a Good Junk that knows: claims counted).
    public var claimed_at: String? = nil
    public var first_claimed_at: String? = nil
    /// How many times it has been taken (a relaunch, a lease run out, released and taken again).
    public var claims: Int? = nil
    /// A find asked mid-round (CutGood's footage_find): FindGood works it in a lane of its own, beside the long hunts.
    public var urgent: Bool? = nil
    public init(id: String, production_id: String, segment_id: String, segment_version: Int?, kind: String, beat_count: Int, status: String,
                worker_name: String?, progress: JSONValue?, error: String?, created_at: String, updated_at: String, finished_at: String?, results: Int) {
        self.id = id; self.production_id = production_id; self.segment_id = segment_id; self.segment_version = segment_version; self.kind = kind
        self.beat_count = beat_count; self.status = status; self.worker_name = worker_name; self.progress = progress; self.error = error
        self.created_at = created_at; self.updated_at = updated_at; self.finished_at = finished_at; self.results = results
    }
}

public struct GJHuntOptions: Codable, Sendable, Equatable, Hashable {
    public let videos: Int
    public let stills: Int
    /// `HuntCaps`, when the CutGood that sent the hunt (and the Good Junk between) knows them: nil
    /// posts every fit, as before.
    public var own: Int? = nil
    /// From the found library before the web. Optional: a Good Junk that drops it leaves FindGood on 2.
    public var found: Int? = nil
    public var total: Int? = nil
    public var fallback: Int? = nil
    public var more: Bool? = nil

    public init(videos: Int, stills: Int, caps: HuntCaps? = nil) {
        self.videos = videos; self.stills = stills
        own = caps?.own; found = caps?.found; total = caps?.total; fallback = caps?.fallback; more = caps?.more == true ? true : nil
    }
    /// The caps the hunt asks for; nil for a hunt that sent none.
    public var caps: HuntCaps? {
        guard let own, let total else { return nil }
        return HuntCaps(own: own, found: found ?? HuntCaps.standardFound, total: total, fallback: fallback ?? 0, more: more ?? false)
    }
}

/// A FindGood Mac as Good Junk knows it.
public struct GJWorker: Codable, Sendable, Identifiable, Equatable {
    public let id: String
    public let name: String
    /// The app it works for: `findgood` (older answers leave it out).
    public var app: String? = nil
    public let version: String?
    public let last_seen_at: String
    public var isFindGood: Bool { app == nil || app == "findgood" }
}

/// A library a FindGood Mac has attached, for its heartbeat.
public struct GJWorkerLibrary: Codable, Sendable, Equatable {
    public let id: String?
    public let name: String?
    /// broll | overlay
    public let kind: String
    public let attached: Bool
    public let clips: Int?
    public init(id: String?, name: String?, kind: String, attached: Bool, clips: Int?) {
        self.id = id; self.name = name; self.kind = kind; self.attached = attached; self.clips = clips
    }
}

/// What a worker posts for one option (goodjunk.hunts.v1).
public struct GJResultInput: Codable, Sendable, Equatable {
    public var beat_id: String
    public var rank: Int
    public var clip_id: String
    public var library_kind: String
    public var library_name: String?
    public var relative_path: String?
    public var media: String
    public var title: String?
    public var source_url: String?
    public var fit: String
    public var moments: [GJMoment]
    public var duration: Double?
    public var thumb_key: String?
    public var meta: JSONValue?
    public init(beat_id: String, rank: Int, clip_id: String, library_kind: String, library_name: String?, relative_path: String?, media: String,
                title: String?, source_url: String?, fit: String, moments: [GJMoment], duration: Double?, thumb_key: String? = nil, meta: JSONValue? = nil) {
        self.beat_id = beat_id; self.rank = rank; self.clip_id = clip_id; self.library_kind = library_kind; self.library_name = library_name
        self.relative_path = relative_path; self.media = media; self.title = title; self.source_url = source_url; self.fit = fit
        self.moments = moments; self.duration = duration; self.thumb_key = thumb_key; self.meta = meta
    }
}

/// An option a worker takes back: the beat, the clip and why, in plain words.
public struct GJWithdrawal: Codable, Sendable, Equatable, Hashable {
    public var beat_id: String
    public var clip_id: String
    public var reason: String
    public init(beat_id: String, clip_id: String, reason: String) { self.beat_id = beat_id; self.clip_id = clip_id; self.reason = reason }
}

public struct GJMoment: Codable, Sendable, Equatable, Hashable {
    /// Seconds into the clip; nil for a still.
    public let start: Double?
    public let end: Double?
    public let note: String?
    public init(start: Double?, end: Double?, note: String? = nil) { self.start = start; self.end = end; self.note = note }
}

/// One option for one beat: a clip in a library on the Mac that found it.
public struct GJHuntResult: Codable, Sendable, Identifiable, Equatable, Hashable {
    public let id: String
    public let beat_id: String
    public let rank: Int
    public let clip_id: String
    /// broll | overlay
    public let library_kind: String
    public let library_name: String?
    public let relative_path: String?
    /// video | still
    public let media: String
    public let title: String?
    public let source_url: String?
    /// exact | close | loose
    public let fit: String
    public let moments: [GJMoment]
    public let duration: Double?
    public let thumb_key: String?
    /// Where the clip came from, as the finder sent it: publisher, credit and the source's tier.
    /// Nil from a finder that sends none, or a Good Junk from before.
    public let meta: GJResultMeta?
    public init(id: String, beat_id: String, rank: Int = 0, clip_id: String, library_kind: String = "overlay", library_name: String? = nil,
                relative_path: String? = nil, media: String = "video", title: String? = nil, source_url: String? = nil, fit: String = "exact",
                moments: [GJMoment] = [], duration: Double? = nil, thumb_key: String? = nil, meta: GJResultMeta? = nil) {
        self.id = id; self.beat_id = beat_id; self.rank = rank; self.clip_id = clip_id; self.library_kind = library_kind
        self.library_name = library_name; self.relative_path = relative_path; self.media = media; self.title = title
        self.source_url = source_url; self.fit = fit; self.moments = moments; self.duration = duration; self.thumb_key = thumb_key
        self.meta = meta
    }
    /// exact before close before loose.
    public var fitRank: Int { ["exact": 0, "close": 1, "loose": 2][fit] ?? 3 }

    /// What tells this option from another of the same clip for its beat: the clip, and its shot when it is an indexed
    /// shot (docs/SHOT_LANGUAGE.md). Options are kept, picked and judged by it; files, sizes and withdrawals go by clip.
    public var optionKey: String { meta?.shot.map { clip_id + "#" + $0 } ?? clip_id }

    /// Whether this option is the one a pick of `clipId` from `sourceStart` means: the clip, and, when the beat has
    /// several shots of it, the shot `sourceStart` falls in (nil: the first of them).
    public func answers(clipId: String, sourceStart: Double?, among options: [GJHuntResult]) -> Bool {
        guard clip_id == clipId else { return false }
        let same = options.filter { $0.clip_id == clipId }
        guard same.count > 1, let sourceStart else { return same.first?.id == id || same.isEmpty }
        let containing = same.first { o in
            guard let m = o.moments.first, let start = m.start else { return false }
            return start - 0.05 <= sourceStart && sourceStart < (m.end ?? start + 4)
        }
        let nearest = containing ?? same.min { abs(($0.moments.first?.start ?? 0) - sourceStart) < abs(($1.moments.first?.start ?? 0) - sourceStart) }
        return nearest?.id == id
    }
    /// Why the finder took it back (`GJResultMeta.withdrawn`); nil while it stands.
    public var withdrawn: String? { meta?.withdrawn }
    /// A creator's clip (Tier 3): offered only because nothing better was found, and never counted.
    public var isCreator: Bool { meta?.tier == 3 }
    /// Where it came from, in the order a beat's options are offered (Simon, 2026-10-06): 0 your own
    /// B-roll, 1 the found library (downloaded for an earlier video), 2 fresh from the web.
    public var sourceOrder: Int { library_kind == "broll" ? 0 : meta?.found_earlier == true ? 1 : 2 }
    /// v8: the reading that found it (`GJResultMeta.reading`); nil when FindGood didn't say.
    public var reading: Beat.Reading.Kind? { meta?.reading }
    public var isStill: Bool { media == "still" }
    /// Its picture's shape as shown (`GJResultMeta.width`, `height`); nil when FindGood didn't say.
    public var shape: PictureShape? { PictureShape(width: meta?.width, height: meta?.height) }

    /// The option with its picture's size, when it had none (an older FindGood's, read from the clip's
    /// sidecar here); as it was when it has one, or there is none to give.
    public func sized(width: Int?, height: Int?) -> GJHuntResult {
        guard meta?.width == nil || meta?.height == nil, let width, let height, width > 0, height > 0 else { return self }
        var meta = self.meta ?? GJResultMeta()
        meta.width = width; meta.height = height
        return GJHuntResult(id: id, beat_id: beat_id, rank: rank, clip_id: clip_id, library_kind: library_kind, library_name: library_name,
                            relative_path: relative_path, media: media, title: title, source_url: source_url, fit: fit, moments: moments,
                            duration: duration, thumb_key: thumb_key, meta: meta)
    }
}

/// What FindGood says about where an option came from (`meta` on a hunt result). Read leniently:
/// a field of the wrong type is dropped, never the whole result.
public struct GJResultMeta: Codable, Sendable, Equatable, Hashable {
    /// Who made it: "BBC News", "Qantas", "British Pathé".
    public var publisher: String?
    /// The credit line to use on screen, or the page's licence wording ("For editorial use only").
    public var credit: String?
    /// official, broadcaster, news, agency, archive, museum, government, creator, re-upload.
    public var source_kind: String?
    /// 1 media or the subject's own, 2 an institution, 3 a creator or unknown.
    public var tier: Int?
    /// Why that tier: "Listed: BBC News (broadcaster)".
    public var tier_reason: String?
    /// The channel it was on, and its @handle.
    public var channel: String?
    public var channel_handle: String?
    /// Why the finder took this option back after sending it, in plain words ("Thrown out: a stock
    /// library's watermark is in the picture"); nil while it stands. CutGood drops a withdrawn option.
    public var withdrawn: String?
    /// From the found library: an Overlay clip downloaded for an earlier video, not fresh from the web.
    public var found_earlier: Bool?
    /// v8: the reading of the beat's subject that found it (`Beat.Reading.Kind`: literal, broader or
    /// context), so a beat's alternatives say what each means. Nil from an older FindGood, or a beat
    /// without readings; an unknown kind reads as nil.
    public var reading: Beat.Reading.Kind?
    /// The clip's picture size as shown (after its rotation), so CutGood knows a vertical clip
    /// (`PictureShape`). Nil from an older FindGood, or a clip whose size it didn't read.
    public var width: Int?
    public var height: Int?
    /// Found in FindGood's photo round (docs/HUNT_RULES.md): a still looked for only because no video was found
    /// for its beat. Nil for everything else, and from an older FindGood.
    public var photo_round: Bool?
    /// A small photo made bigger: without inventing anything, "Upscaled 2.5× from 640×480"; or, a tiny photo of an old
    /// subject, redrawn by AI, "AI enhanced from 420×300" (`aiEnhanced`). Nil when it is as found.
    public var upscaled: String?
    /// A photo-round still from anywhere but Wikimedia Commons (a press page, or the open web): the page it is on and
    /// its site ("airliners.net"), shown with it ("photo · from airliners.net") because web photos are often copyrighted.
    /// Nil for everything else, and from an older FindGood.
    public var source_page: String?
    public var source_site: String?
    /// FindGood's shot index (docs/SHOT_LANGUAGE.md): the shot this option is (`s7`, `s7w2`), and the crop that keeps
    /// its picture clear of a logo bug or captions, sent as "x y w h". Nil from an older FindGood or an unindexed clip.
    public var shot: String?
    public var crop: OverlayCrop?
    /// Several shots of one video for one beat (docs/SHOT_LANGUAGE.md): one entry per moment of the result, in the same
    /// order, each with its shot, crop, fit and frame. CutGood opens such a result into one option per shot
    /// (`GJHuntResult.perShot`). Nil for a result with one moment.
    public var shots: [ShotMoment]?

    /// One moment of a result as a shot (`shots`).
    public struct ShotMoment: Codable, Equatable, Hashable, Sendable {
        public var shot: String?
        public var crop: OverlayCrop?
        /// exact | close | loose; nil: the result's.
        public var fit: String?
        /// Its own frame among Good Junk's thumbnails; nil: the result's.
        public var thumb: String?
        public init(shot: String? = nil, crop: OverlayCrop? = nil, fit: String? = nil, thumb: String? = nil) {
            self.shot = shot; self.crop = crop; self.fit = fit; self.thumb = thumb
        }
    }
    /// What kind of video the found check saw (`FootageKind`: a commercial, the news, an interview, a photo…), shown in
    /// the options list and told to the judges. Nil from an older FindGood, and for your own B-roll.
    public var video_kind: FootageKind?
    /// Where it came from (FindGood 0.20.0; Simon, 2026-10-17: "make it clear where it came from… keep track of all of
    /// this"): how FindGood came by it ("YouTube search “…”", "Moving Image Archive search “…”", "The researcher's lead"),
    /// when it was published and fetched (YYYY-MM-DD where known), its channel's page, and why the finder picked it.
    public var found_by: String?
    public var published: String?
    public var fetched: String?
    public var channel_url: String?
    public var why: String?

    public init(publisher: String? = nil, credit: String? = nil, source_kind: String? = nil, tier: Int? = nil, tier_reason: String? = nil,
                channel: String? = nil, channel_handle: String? = nil, withdrawn: String? = nil, found_earlier: Bool? = nil,
                reading: Beat.Reading.Kind? = nil, width: Int? = nil, height: Int? = nil, photo_round: Bool? = nil, upscaled: String? = nil,
                source_page: String? = nil, source_site: String? = nil, shot: String? = nil, crop: OverlayCrop? = nil, shots: [ShotMoment]? = nil,
                video_kind: FootageKind? = nil, found_by: String? = nil, published: String? = nil, fetched: String? = nil,
                channel_url: String? = nil, why: String? = nil) {
        self.publisher = publisher; self.credit = credit; self.source_kind = source_kind; self.tier = tier; self.tier_reason = tier_reason
        self.channel = channel; self.channel_handle = channel_handle; self.withdrawn = withdrawn; self.found_earlier = found_earlier
        self.reading = reading; self.width = width; self.height = height; self.photo_round = photo_round; self.upscaled = upscaled
        self.source_page = source_page; self.source_site = source_site; self.shot = shot; self.crop = crop; self.shots = shots
        self.video_kind = video_kind
        self.found_by = found_by; self.published = published; self.fetched = fetched; self.channel_url = channel_url; self.why = why
    }

    private enum CodingKeys: String, CodingKey {
        case publisher, credit, source_kind, tier, tier_reason, channel, channel_handle, withdrawn, found_earlier, reading, width, height, photo_round, upscaled
        case source_page, source_site, shot, crop, shots, video_kind, found_by, published, fetched, channel_url, why
    }
    /// A `shots` entry as sent: every field a string, read leniently.
    private struct RawShot: Codable {
        var shot: String?, crop: String?, fit: String?, thumb: String?
    }

    public init(from decoder: Decoder) throws {
        // Anything but an object (a string, a list) reads as no meta at all.
        guard let c = try? decoder.container(keyedBy: CodingKeys.self) else { self.init(); return }
        func text(_ key: CodingKeys) -> String? {
            ((try? c.decodeIfPresent(String.self, forKey: key)) ?? nil).flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
        }
        func whole(_ key: CodingKeys) -> Int? {
            ((try? c.decodeIfPresent(Int.self, forKey: key)) ?? nil)
                ?? ((try? c.decodeIfPresent(Double.self, forKey: key)) ?? nil).flatMap { $0.isFinite ? Int($0) : nil }
                ?? text(key).flatMap { Int($0) }
        }
        let number = whole(.tier)
        let size = { (key: CodingKeys) in whole(key).flatMap { (1...100_000).contains($0) ? $0 : nil } }
        self.init(publisher: text(.publisher), credit: text(.credit), source_kind: text(.source_kind),
                  tier: number.flatMap { (1...3).contains($0) ? $0 : nil }, tier_reason: text(.tier_reason),
                  channel: text(.channel), channel_handle: text(.channel_handle), withdrawn: text(.withdrawn).map { String($0.prefix(300)) },
                  found_earlier: ((try? c.decodeIfPresent(Bool.self, forKey: .found_earlier)) ?? nil) == true ? true : nil,
                  reading: text(.reading).flatMap { Beat.Reading.Kind(rawValue: $0.lowercased()) }, width: size(.width), height: size(.height),
                  photo_round: ((try? c.decodeIfPresent(Bool.self, forKey: .photo_round)) ?? nil) == true ? true : nil,
                  upscaled: text(.upscaled).map { String($0.prefix(80)) },
                  source_page: text(.source_page).flatMap { $0.hasPrefix("http") ? String($0.prefix(2000)) : nil },
                  source_site: text(.source_site).map { String($0.prefix(80)) },
                  shot: text(.shot).map { String($0.prefix(40)) },
                  crop: text(.crop).flatMap { OverlayCrop(meta: $0) }.flatMap { $0.isWhole ? nil : $0 },
                  shots: ((try? c.decodeIfPresent([RawShot].self, forKey: .shots)) ?? nil).map { list in
                      list.prefix(12).map { raw in
                          ShotMoment(shot: raw.shot.map { String($0.prefix(40)) }, crop: raw.crop.flatMap { OverlayCrop(meta: $0) }.flatMap { $0.isWhole ? nil : $0 },
                                     fit: raw.fit.flatMap { ["exact", "close", "loose"].contains($0) ? $0 : nil }, thumb: raw.thumb.map { String($0.prefix(300)) })
                      }
                  }.flatMap { $0.isEmpty ? nil : $0 },
                  video_kind: FootageKind(reading: text(.video_kind)),
                  found_by: text(.found_by).map { String($0.prefix(200)) }, published: text(.published).map { String($0.prefix(40)) },
                  fetched: text(.fetched).map { String($0.prefix(40)) },
                  channel_url: text(.channel_url).flatMap { $0.hasPrefix("http") ? String($0.prefix(300)) : nil },
                  why: text(.why).map { String($0.prefix(300)) })
    }

    /// Written back as FindGood sends it: the crop as "x y w h".
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeIfPresent(publisher, forKey: .publisher); try c.encodeIfPresent(credit, forKey: .credit)
        try c.encodeIfPresent(source_kind, forKey: .source_kind); try c.encodeIfPresent(tier, forKey: .tier)
        try c.encodeIfPresent(tier_reason, forKey: .tier_reason); try c.encodeIfPresent(channel, forKey: .channel)
        try c.encodeIfPresent(channel_handle, forKey: .channel_handle); try c.encodeIfPresent(withdrawn, forKey: .withdrawn)
        try c.encodeIfPresent(found_earlier, forKey: .found_earlier); try c.encodeIfPresent(reading, forKey: .reading)
        try c.encodeIfPresent(width, forKey: .width); try c.encodeIfPresent(height, forKey: .height)
        try c.encodeIfPresent(photo_round, forKey: .photo_round); try c.encodeIfPresent(upscaled, forKey: .upscaled)
        try c.encodeIfPresent(source_page, forKey: .source_page); try c.encodeIfPresent(source_site, forKey: .source_site)
        try c.encodeIfPresent(shot, forKey: .shot)
        func text(_ crop: OverlayCrop?) -> String? { crop.map { [$0.x, $0.y, $0.w, $0.h].map { String(format: "%.3f", $0) }.joined(separator: " ") } }
        try c.encodeIfPresent(text(crop), forKey: .crop)
        try c.encodeIfPresent(shots?.map { RawShot(shot: $0.shot, crop: text($0.crop), fit: $0.fit, thumb: $0.thumb) }, forKey: .shots)
        try c.encodeIfPresent(video_kind, forKey: .video_kind)
        try c.encodeIfPresent(found_by, forKey: .found_by); try c.encodeIfPresent(published, forKey: .published)
        try c.encodeIfPresent(fetched, forKey: .fetched); try c.encodeIfPresent(channel_url, forKey: .channel_url)
        try c.encodeIfPresent(why, forKey: .why)
    }

    public static func isAIEnhanced(_ label: String?) -> Bool { label?.hasPrefix("AI enhanced") == true }
}

// MARK: - Animations (goodjunk.animations.v1)

/// A Mac that makes animations (`animate serve`), signed in with its own worker token.
public struct GJAnimationWorker: Codable, Sendable, Identifiable, Equatable {
    public struct Doctor: Codable, Sendable, Equatable {
        public let ok: Bool?
        public let problems: [String]?
        public init(ok: Bool?, problems: [String]?) { self.ok = ok; self.problems = problems }
    }
    /// What its last heartbeat said.
    public struct State: Codable, Sendable, Equatable {
        public let busy: Bool?
        public let job_id: String?
        public let doctor: Doctor?
        /// The animations it makes side by side now (`animate serve`'s lanes; fewer while its memory is low),
        /// and how many of them have a job. nil from a worker from before lanes (one at a time).
        public let lanes: Int?
        public let lanes_busy: Int?
        /// Its memory is low: one lane until it recovers.
        public let low_memory: Bool?
        /// Its machine is loaded: half its lanes until it eases.
        public let high_load: Bool?
        /// The lanes it has (its `lanes`, or sized from the machine, cut off at its `maxLanes`); `lanes` is what is open now.
        public let lanes_max: Int?
        /// Renders at once across its lanes.
        public let render_slots: Int?
        /// Lanes whose agent waits on a Claude or Codex usage limit, and the ones working.
        public let waiting_on_limits: Int?
        public let working: Int?
        /// "<job>: waiting: Claude usage limit, next try 14:20", a few.
        public let limits: [String]?
        public let memory_free_bytes: Double?
        public let memory_total_bytes: Double?
        public let load_per_core: Double?
        /// The card its renders use, when they do.
        public let gpu: GPU?
        public init(busy: Bool?, job_id: String? = nil, doctor: Doctor? = nil, lanes: Int? = nil, lanes_busy: Int? = nil, low_memory: Bool? = nil,
                    high_load: Bool? = nil, lanes_max: Int? = nil, render_slots: Int? = nil, waiting_on_limits: Int? = nil, working: Int? = nil,
                    limits: [String]? = nil, memory_free_bytes: Double? = nil, memory_total_bytes: Double? = nil, load_per_core: Double? = nil, gpu: GPU? = nil) {
            self.busy = busy; self.job_id = job_id; self.doctor = doctor; self.lanes = lanes; self.lanes_busy = lanes_busy; self.low_memory = low_memory
            self.high_load = high_load; self.lanes_max = lanes_max; self.render_slots = render_slots; self.waiting_on_limits = waiting_on_limits
            self.working = working; self.limits = limits; self.memory_free_bytes = memory_free_bytes; self.memory_total_bytes = memory_total_bytes
            self.load_per_core = load_per_core; self.gpu = gpu
        }
    }
    /// A worker's graphics card (the warehouse's), as its heartbeat says it.
    public struct GPU: Codable, Sendable, Equatable {
        public let name: String
        public let vram_total_mb: Double?
        public let vram_free_mb: Double?
        public let utilization: Double?
        public let encoder_sessions: Double?
    }
    /// Not seen for this long, it is shown as away.
    public static let awayAfter: TimeInterval = 180

    public let id: String
    public let name: String
    /// The worker's own version (`apps/animate/package.json`), once it has sent a heartbeat.
    public let version: String?
    /// The kinds of job it takes (`animation`, `sounds`), as its heartbeat said; nil from a Good Junk
    /// that does not know kinds.
    public let kinds: [String]?
    public let state: State?
    public let created_at: String?
    /// nil until its first heartbeat.
    public let last_seen_at: String?
    public let revoked_at: String?
    public init(id: String, name: String, version: String? = nil, kinds: [String]? = nil, state: State? = nil, created_at: String? = nil, last_seen_at: String? = nil,
                revoked_at: String? = nil) {
        self.id = id; self.name = name; self.version = version; self.kinds = kinds; self.state = state; self.created_at = created_at
        self.last_seen_at = last_seen_at; self.revoked_at = revoked_at
    }

    public var lastSeen: Date? { last_seen_at.flatMap(GoodJunkClient.date) }
    public var isRevoked: Bool { revoked_at != nil }
    /// Never seen, or not for 3 minutes.
    public func isAway(now: Date = Date()) -> Bool { lastSeen.map { now.timeIntervalSince($0) > Self.awayAfter } ?? true }
    /// The lanes it has: its heartbeat's `lanes_max`, else its `lanes` (a worker from before auto lanes), else one.
    public var lanesTotal: Int { max(1, state?.lanes_max ?? state?.lanes ?? 1) }
    /// Its doctor says it takes no jobs.
    public var isBlocked: Bool { state?.doctor?.ok == false }

    /// The lanes of the workers that can take a job now (seen in the last 3 minutes, not revoked, their doctor
    /// happy), added up: how many animations the queue makes at once. nil when none is online.
    public static func onlineLanes(_ workers: [GJAnimationWorker], now: Date = Date()) -> Int? {
        let online = workers.filter { !$0.isRevoked && !$0.isAway(now: now) && !$0.isBlocked }
        return online.isEmpty ? nil : online.reduce(0) { $0 + $1.lanesTotal }
    }
}

/// A file of an animation job, kept by Good Junk by its hash; `path` is relative to the job folder.
public struct GJAnimationFile: Codable, Sendable, Equatable, Hashable {
    public let path: String
    /// Lower-case hex.
    public let sha256: String
    public let size: Int
    public init(path: String, sha256: String, size: Int) { self.path = path; self.sha256 = sha256; self.size = size }
}

/// What CutGood sends to queue a job: the job's own ids and every file of its folder. An animation
/// has its animation and round; a sounds job (`kind: "sounds"`) has neither.
public struct GJAnimationJobRequest: Codable, Sendable, Equatable {
    public var job_id: String
    /// nil: an animation.
    public var kind: String?
    public var animation_id: String?
    public var round: Int?
    public var org_id: String?
    public var production_id: String?
    public var title: String?
    public var files: [GJAnimationFile]
    public var needs: String?
    public init(job_id: String, kind: String? = nil, animation_id: String?, round: Int?, org_id: String? = nil, production_id: String? = nil, title: String? = nil,
                files: [GJAnimationFile], needs: String? = nil) {
        self.needs = needs
        self.job_id = job_id; self.kind = kind; self.animation_id = animation_id; self.round = round; self.org_id = org_id; self.production_id = production_id
        self.title = title; self.files = files
    }
}

/// An animation job on the queue.
public struct GJAnimationJob: Codable, Sendable, Identifiable, Equatable {
    /// Good Junk's id (`ajob_…`), which the job's calls take.
    public let id: String
    /// CutGood's own (`job.json`).
    public let job_id: String
    /// `animation` or `sounds`; nil from a Good Junk that does not know kinds (an animation).
    public let kind: String?
    public let animation_id: String?
    public let round: Int?
    public let org_id: String?
    public let production_id: String?
    public let title: String?
    /// queued | claimed | running | done | failed | cancelled
    public let status: String
    public let cancel_requested: Bool?
    public let worker_id: String?
    public let worker_name: String?
    public let progress: JSONValue?
    public let error: String?
    public let files: [GJAnimationFile]?
    /// What the worker sent back, relative to the job folder: stills as it goes, then `result/`.
    public let outputs: [GJAnimationFile]?
    public let created_at: String?
    public let claimed_at: String?
    public let finished_at: String?
    public let updated_at: String?
    public init(id: String, job_id: String, kind: String? = nil, animation_id: String? = nil, round: Int? = nil, org_id: String? = nil, production_id: String? = nil,
                title: String? = nil, status: String, cancel_requested: Bool? = nil, worker_id: String? = nil, worker_name: String? = nil,
                progress: JSONValue? = nil, error: String? = nil, files: [GJAnimationFile]? = nil, outputs: [GJAnimationFile]? = nil,
                created_at: String? = nil, claimed_at: String? = nil, finished_at: String? = nil, updated_at: String? = nil) {
        self.id = id; self.job_id = job_id; self.kind = kind; self.animation_id = animation_id; self.round = round; self.org_id = org_id
        self.production_id = production_id; self.title = title; self.status = status; self.cancel_requested = cancel_requested
        self.worker_id = worker_id; self.worker_name = worker_name; self.progress = progress; self.error = error; self.files = files
        self.outputs = outputs; self.created_at = created_at; self.claimed_at = claimed_at; self.finished_at = finished_at; self.updated_at = updated_at
    }
    public static let openStatuses: Set<String> = ["queued", "claimed", "running"]
}

/// One of the worker's `animate run` lines, as it printed it.
public struct GJAnimationEvent: Codable, Sendable, Equatable {
    public let seq: Int
    public let at: String?
    public let line: String
    public init(seq: Int, at: String? = nil, line: String) { self.seq = seq; self.at = at; self.line = line }
}

/// A page of a job's lines (up to 200), the cursor to ask from next, and the job's status now.
public struct GJAnimationEvents: Codable, Sendable, Equatable {
    public static let pageSize = 200
    public let events: [GJAnimationEvent]
    public let next: Int
    public let status: String
    public init(events: [GJAnimationEvent], next: Int, status: String) { self.events = events; self.next = next; self.status = status }
}

public struct GoodJunkError: LocalizedError, Equatable, Sendable {
    public let status: Int
    public let code: String
    public let message: String?
    public init(status: Int, code: String, message: String? = nil) { self.status = status; self.code = code; self.message = message }
    public var errorDescription: String? {
        switch status {
        case 0: return message ?? "Couldn't reach Good Junk. Check your connection."
        case 401: return "Your Good Junk sign-in has expired. Sign in again."
        case 403 where code == "not_allowed": return "This account isn't on the Good Junk list yet."
        default: return message ?? "Good Junk said \(code) (\(status))."
        }
    }
}

/// The Good Junk API as the signed-in person. Every call fetches a fresh token first.
public final class GoodJunkClient: @unchecked Sendable {
    public static let defaultBaseURL = URL(string: "https://api.goodjunk.app")!
    public let baseURL: URL
    let token: @Sendable () async throws -> String
    let session: URLSession
    let decoder = JSONDecoder()
    private let encoder = JSONEncoder()

    public init(baseURL: URL = GoodJunkClient.defaultBaseURL, configuration: URLSessionConfiguration = .ephemeral, token: @escaping @Sendable () async throws -> String) {
        self.baseURL = baseURL; self.token = token
        configuration.timeoutIntervalForRequest = 30
        session = URLSession(configuration: configuration)
    }
    deinit { session.invalidateAndCancel() }

    // MARK: Productions

    public func productions(orgId: String? = nil) async throws -> [GJProduction] {
        struct R: Decodable { let productions: [GJProduction] }
        var query: [URLQueryItem] = []
        if let orgId { query.append(URLQueryItem(name: "org_id", value: orgId)) }
        let r: R = try await request("GET", "/v1/productions", query: query)
        return r.productions
    }

    public func production(_ id: String) async throws -> GJProductionDetail {
        try await request("GET", "/v1/productions/\(Self.escape(id))")
    }

    // MARK: Links

    // MARK: Hunts

    public func hunt(_ id: String) async throws -> (hunt: GJHunt, results: [GJHuntResult]) {
        struct R: Decodable { let hunt: GJHunt; let results: [GJHuntResult] }
        let r: R = try await request("GET", "/v1/hunts/\(Self.escape(id))")
        return (r.hunt, r.results)
    }

    // MARK: FindGood as a worker (goodjunk.hunts.v1)

    /// Registers this Mac (no id yet) or says it's still here, with the libraries it has attached.
    public func heartbeat(workerId: String?, name: String, version: String?, libraries: [GJWorkerLibrary]) async throws -> GJWorker {
        struct Body: Encodable { let worker_id: String?; let name: String; let version: String?; let libraries: [GJWorkerLibrary] }
        struct R: Decodable { let worker: GJWorker }
        let r: R = try await request("POST", "/v1/workers/heartbeat", body: Body(worker_id: workerId, name: name, version: version, libraries: libraries))
        return r.worker
    }

    /// The next hunt this person may work on, leased to this worker for 10 minutes; nil when none.
    /// `kinds` asks for those kinds of job only (`["link"]` for a link lane); nil asks as before, and Good
    /// Junk then hands out `full` and `top-up` hunts only.
    public func claimHunt(workerId: String, kinds: [String]? = nil) async throws -> (hunt: GJHunt, sheet: BeatSheet)? {
        guard let (hunt, beats) = try await claimHuntBeats(workerId: workerId, kinds: kinds) else { return nil }
        return (hunt, try BeatSheet.fromContract(JSONEncoder().encode(beats)))
    }

    /// `claimHunt` with the job's beats as Good Junk sent them, every field kept (a link job's `meta.link`).
    public func claimHuntBeats(workerId: String, kinds: [String]? = nil) async throws -> (hunt: GJHunt, beats: JSONValue)? {
        struct Body: Encodable { let worker_id: String; let kinds: [String]? }
        struct Claimed: Decodable { let beats: JSONValue }
        struct R: Decodable { let hunt: GJHunt?; let claimed: Claimed?
            enum CodingKeys: String, CodingKey { case hunt }
            init(from decoder: Decoder) throws {
                let c = try decoder.container(keyedBy: CodingKeys.self)
                hunt = try c.decodeIfPresent(GJHunt.self, forKey: .hunt)
                claimed = try c.decodeIfPresent(Claimed.self, forKey: .hunt)
            }
        }
        let r: R = try await request("POST", "/v1/hunts/claim", body: Body(worker_id: workerId, kinds: kinds))
        guard let hunt = r.hunt, let beats = r.claimed?.beats else { return nil }
        return (hunt, beats)
    }

    /// `gaveUp`: beats the finder gave up on (`GJGaveUp`), sent as `gave_up` only when there are any.
    public func huntProgress(_ huntId: String, workerId: String, stage: String, beatsDone: Int, beatsTotal: Int, note: String? = nil,
                             gaveUp: [GJGaveUp] = []) async throws {
        struct R: Decodable { let hunt: GJHunt }
        let _: R = try await request("POST", "/v1/hunts/\(Self.escape(huntId))/progress",
                                     body: GJHuntProgressBody(workerId: workerId, stage: stage, beatsDone: beatsDone, beatsTotal: beatsTotal,
                                                              note: note, gaveUp: gaveUp))
    }

    /// Gives a hunt this worker holds back to the queue (its run was cancelled, or FindGood is quitting
    /// cleanly): the next claim takes it, its progress and results kept. `lease_lost` when it isn't held.
    public func releaseHunt(_ huntId: String, workerId: String) async throws {
        struct Body: Encodable { let worker_id: String }
        struct R: Decodable { let hunt: GJHunt }
        let _: R = try await request("POST", "/v1/hunts/\(Self.escape(huntId))/release", body: Body(worker_id: workerId))
    }

    /// Uploads a JPEG thumbnail (at most 256 KB); returns the key to put in a result.
    public func putThumb(_ huntId: String, workerId: String, name: String, jpeg: Data) async throws -> String {
        var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false)!
        components.percentEncodedPath = "/v1/hunts/\(Self.escape(huntId))/thumbs/\(Self.escape(name))"
        components.queryItems = [URLQueryItem(name: "worker_id", value: workerId)]
        var req = URLRequest(url: components.url!)
        req.httpMethod = "PUT"
        req.setValue("Bearer \(try await token())", forHTTPHeaderField: "Authorization")
        req.setValue("image/jpeg", forHTTPHeaderField: "Content-Type")
        req.httpBody = jpeg
        let (data, response) = try await session.data(for: req)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            let e = try? decoder.decode(ErrorBody.self, from: data)
            throw GoodJunkError(status: status, code: e?.error ?? "http_\(status)", message: e?.message)
        }
        struct R: Decodable { let key: String }
        return try decoder.decode(R.self, from: data).key
    }

    public func postResults(_ huntId: String, workerId: String, results: [GJResultInput]) async throws {
        struct Body: Encodable { let worker_id: String; let results: [GJResultInput] }
        struct R: Decodable { let ok: Bool }
        for start in stride(from: 0, to: results.count, by: 200) {
            let _: R = try await request("POST", "/v1/hunts/\(Self.escape(huntId))/results",
                                         body: Body(worker_id: workerId, results: Array(results[start..<min(results.count, start + 200)])))
        }
    }

    /// Takes back options sent before and thrown out since: `meta.withdrawn` on that beat's result for
    /// that clip in every hunt of the segment this person queued, open or finished. Returns how many
    /// results changed.
    @discardableResult
    public func withdrawResults(workerId: String, productionId: String, segmentId: String, withdrawals: [GJWithdrawal]) async throws -> Int {
        struct Body: Encodable { let worker_id: String; let production_id: String; let segment_id: String; let withdrawals: [GJWithdrawal] }
        struct R: Decodable { let ok: Bool; let withdrawn: Int }
        var changed = 0
        for start in stride(from: 0, to: withdrawals.count, by: 200) {
            let r: R = try await request("POST", "/v1/hunts/withdraw",
                                         body: Body(worker_id: workerId, production_id: productionId, segment_id: segmentId,
                                                    withdrawals: Array(withdrawals[start..<min(withdrawals.count, start + 200)])))
            changed += r.withdrawn
        }
        return changed
    }

    public func finishHunt(_ huntId: String, workerId: String, failed error: String? = nil) async throws {
        struct Body: Encodable { let worker_id: String; let status: String; let error: String? }
        struct R: Decodable { let hunt: GJHunt }
        let _: R = try await request("POST", "/v1/hunts/\(Self.escape(huntId))/done",
                                     body: Body(worker_id: workerId, status: error == nil ? "done" : "failed", error: error))
    }

    // MARK: Animations (goodjunk.animations.v1)

    /// This person's animation workers, freshest first; revoked ones are not listed.
    public func animationWorkers() async throws -> [GJAnimationWorker] {
        struct R: Decodable { let workers: [GJAnimationWorker]; let next: String? }
        return try await pages { cursor in
            let r: R = try await self.request("GET", "/v1/animation/workers", query: cursor.map { [URLQueryItem(name: "cursor", value: $0)] } ?? [])
            return (r.workers, r.next)
        }
    }

    /// Which of these files (by sha256) Good Junk does not have yet.
    public func missingAnimationFiles(_ sha256: [String]) async throws -> [String] {
        struct Body: Encodable { let sha256: [String] }
        struct R: Decodable { let missing: [String] }
        var missing: [String] = []
        for start in stride(from: 0, to: sha256.count, by: 200) {
            let r: R = try await request("POST", "/v1/animation/files/missing", body: Body(sha256: Array(sha256[start..<min(sha256.count, start + 200)])))
            missing += r.missing
        }
        return missing
    }

    /// Sends a file's bytes (at most 95 MB). Good Junk checks the hash.
    public func putAnimationFile(_ sha256: String, data: Data) async throws {
        _ = try await bytes("PUT", "/v1/animation/files/\(Self.escape(sha256))", body: data, contentType: "application/octet-stream")
    }

    /// Sends a file from disk, read as it is sent.
    public func putAnimationFile(_ sha256: String, contentsOf file: URL) async throws {
        try await putAnimationFile(sha256, data: Data(contentsOf: file, options: .alwaysMapped))
    }

    /// A file's bytes, by its hash.
    public func animationFile(_ sha256: String) async throws -> Data {
        try await bytes("GET", "/v1/animation/files/\(Self.escape(sha256))", accept: "application/octet-stream")
    }

    /// Queues a job. Every file it names must be there already. Queueing the same `job_id` again answers the job already queued.
    public func queueAnimationJob(_ job: GJAnimationJobRequest) async throws -> GJAnimationJob {
        struct R: Decodable { let job: GJAnimationJob }
        let r: R = try await request("POST", "/v1/animation/jobs", body: job)
        return r.job
    }

    /// This person's jobs, newest first.
    public func animationJobs(animationId: String? = nil, openOnly: Bool = false) async throws -> [GJAnimationJob] {
        struct R: Decodable { let jobs: [GJAnimationJob]; let next: String? }
        var query: [URLQueryItem] = []
        if openOnly { query.append(URLQueryItem(name: "open", value: "1")) }
        if let animationId { query.append(URLQueryItem(name: "animation_id", value: animationId)) }
        return try await pages { cursor in
            let r: R = try await self.request("GET", "/v1/animation/jobs", query: query + (cursor.map { [URLQueryItem(name: "cursor", value: $0)] } ?? []))
            return (r.jobs, r.next)
        }
    }

    /// Every page of a paged list: each answers a `next` cursor while there are more (at most 20 pages).
    func pages<T>(_ page: (String?) async throws -> ([T], String?)) async throws -> [T] {
        var all: [T] = [], cursor: String? = nil
        for _ in 0..<20 {
            let (rows, next) = try await page(cursor)
            all += rows
            guard let next, !next.isEmpty else { break }
            cursor = next
        }
        return all
    }

    public func animationJob(_ id: String) async throws -> GJAnimationJob {
        struct R: Decodable { let job: GJAnimationJob }
        let r: R = try await request("GET", "/v1/animation/jobs/\(Self.escape(id))")
        return r.job
    }

    /// The worker's lines after `after`, up to 200.
    public func animationJobEvents(_ id: String, after: Int) async throws -> GJAnimationEvents {
        try await request("GET", "/v1/animation/jobs/\(Self.escape(id))/events", query: [URLQueryItem(name: "after", value: String(after))])
    }

    /// Queued: cancelled at once. Claimed or running: the worker stops and delivers its last good round, if it has one.
    public func cancelAnimationJob(_ id: String) async throws {
        _ = try await bytes("POST", "/v1/animation/jobs/\(Self.escape(id))/cancel", body: Data("{}".utf8), contentType: "application/json")
    }

    // MARK: Change feed

    // MARK: Listening to a voice

    /// Has Good Junk's listener hear a voice cut (`POST /v1/voice/listen`, goodjunk.voice-listen.v1): the request's JSON
    /// as given, the reply's JSON back. Gemini takes a minute or two and Good Junk falls back to a second model, so this
    /// waits up to `timeout` (six minutes), not the usual 30 seconds.
    public func voiceListen(_ body: Data, timeout: TimeInterval = 360) async throws -> Data {
        let configuration = session.configuration
        configuration.timeoutIntervalForRequest = timeout
        configuration.timeoutIntervalForResource = timeout + 30
        let patient = URLSession(configuration: configuration)
        defer { patient.finishTasksAndInvalidate() }
        return try await bytes("POST", "/v1/voice/listen", body: body, contentType: "application/json", session: patient)
    }

    // MARK: Transport

    struct Empty: Encodable {}
    struct ErrorBody: Decodable { let error: String?; let message: String? }

    func request<T: Decodable>(_ method: String, _ path: String, query: [URLQueryItem] = []) async throws -> T {
        try await request(method, path, query: query, body: Optional<Empty>.none)
    }

    func request<T: Decodable, B: Encodable>(_ method: String, _ path: String, query: [URLQueryItem] = [], body: B?) async throws -> T {
        var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false)!
        components.percentEncodedPath = path
        if !query.isEmpty { components.queryItems = query }
        guard let url = components.url else { throw GoodJunkError(status: 0, code: "invalid_url") }
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue("Bearer \(try await token())", forHTTPHeaderField: "Authorization")
        if let body {
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try encoder.encode(body)
        }
        let data: Data, response: URLResponse
        do { (data, response) = try await session.data(for: req) }
        catch { throw GoodJunkError(status: 0, code: "unreachable", message: "Couldn't reach Good Junk. Check your connection.") }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            let e = try? decoder.decode(ErrorBody.self, from: data)
            throw GoodJunkError(status: status, code: e?.error ?? "http_\(status)", message: e?.message)
        }
        do { return try decoder.decode(T.self, from: data) }
        catch { throw GoodJunkError(status: status, code: "bad_response", message: "Unexpected response from Good Junk.") }
    }

    /// A call whose answer is not JSON to decode: bytes, or nothing to read.
    func bytes(_ method: String, _ path: String, body: Data? = nil, contentType: String? = nil, accept: String = "application/json",
               session: URLSession? = nil) async throws -> Data {
        var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false)!
        components.percentEncodedPath = path
        guard let url = components.url else { throw GoodJunkError(status: 0, code: "invalid_url") }
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.setValue(accept, forHTTPHeaderField: "Accept")
        req.setValue("Bearer \(try await token())", forHTTPHeaderField: "Authorization")
        if let body { req.setValue(contentType ?? "application/octet-stream", forHTTPHeaderField: "Content-Type"); req.httpBody = body }
        let data: Data, response: URLResponse
        do { (data, response) = try await (session ?? self.session).data(for: req) }
        catch { throw GoodJunkError(status: 0, code: "unreachable", message: "Couldn't reach Good Junk. Check your connection.") }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            let e = try? decoder.decode(ErrorBody.self, from: data)
            throw GoodJunkError(status: status, code: e?.error ?? "http_\(status)", message: e?.message)
        }
        return data
    }

    /// Good Junk's timestamps, with or without fractions of a second.
    static func date(_ text: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = formatter.date(from: text) { return date }
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: text)
    }

    static func escape(_ segment: String) -> String {
        segment.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "_-."))) ?? segment
    }
}

// MARK: - Reading the script

/// A segment's script as read aloud: Markdown markup removed, the heading that repeats the
/// segment's own title dropped, paragraphs kept.
public enum ScriptReading {
    public static func paragraphs(_ markdown: String, title: String? = nil) -> [String] {
        var lines = markdown.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        // WriteGood sections start with their own title as a heading.
        if let first = lines.firstIndex(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }),
           let heading = headingText(lines[first]),
           title.map({ normalized(heading) == normalized($0) }) ?? false {
            lines.remove(at: first)
        }
        var paragraphs: [String] = [], current: [String] = []
        func flush() { if !current.isEmpty { paragraphs.append(current.joined(separator: " ")); current = [] } }
        for raw in lines {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { flush(); continue }
            if let heading = headingText(line) { flush(); paragraphs.append(heading); continue }
            current.append(plain(line))
        }
        flush()
        return paragraphs.filter { !$0.isEmpty }
    }

    public static func text(_ markdown: String, title: String? = nil) -> String {
        paragraphs(markdown, title: title).joined(separator: "\n\n")
    }

    static func headingText(_ line: String) -> String? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix("#") else { return nil }
        let text = trimmed.drop(while: { $0 == "#" }).trimmingCharacters(in: .whitespaces)
        return text.isEmpty ? nil : plain(text)
    }

    /// Emphasis, links, list and quote markers removed; the words stay.
    static func plain(_ line: String) -> String {
        var s = line
        s = s.replacingOccurrences(of: #"^\s*(?:[-*+]|\d+[.)])\s+"#, with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: #"^\s*>\s?"#, with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: #"!?\[([^\]]*)\]\([^)]*\)"#, with: "$1", options: .regularExpression)
        s = s.replacingOccurrences(of: #"(\*\*|__|\*|_|~~|`)"#, with: "", options: .regularExpression)
        return s.trimmingCharacters(in: .whitespaces)
    }

    static func normalized(_ s: String) -> String {
        s.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }.joined(separator: " ")
    }
}

/// A beat a finder gave up on, in hunt progress (`gave_up`): `unfilmable` when no camera or press photo
/// could show it, `nothing_found` when every round ended with no counted option.
public struct GJGaveUp: Codable, Equatable, Sendable {
    public enum Reason: String, Codable, Sendable { case unfilmable, nothing_found }
    public static let noteLimit = 200
    /// Entries in one progress post, at most.
    public static let listLimit = 400

    public let beat: String
    public let reason: Reason
    public let note: String

    /// The note is cut to `noteLimit` characters.
    public init(beat: String, reason: Reason, note: String) {
        self.beat = beat; self.reason = reason
        let trimmed = note.trimmingCharacters(in: .whitespacesAndNewlines)
        self.note = trimmed.count > Self.noteLimit ? String(trimmed.prefix(Self.noteLimit - 1)) + "…" : trimmed
    }
}

/// `POST /v1/hunts/:id/progress`'s body: `gave_up` left out when empty, at most `GJGaveUp.listLimit`.
public struct GJHuntProgressBody: Encodable, Sendable {
    struct Progress: Encodable { let stage: String; let beats_done: Int; let beats_total: Int; let note: String?; let gave_up: [GJGaveUp]? }
    let worker_id: String
    let progress: Progress

    public init(workerId: String, stage: String, beatsDone: Int, beatsTotal: Int, note: String? = nil, gaveUp: [GJGaveUp] = []) {
        worker_id = workerId
        progress = Progress(stage: stage, beats_done: beatsDone, beats_total: beatsTotal, note: note,
                            gave_up: gaveUp.isEmpty ? nil : Array(gaveUp.prefix(GJGaveUp.listLimit)))
    }
}
