import Foundation
import CutGoodCore

/// A Find project: one video's (or one segment's) hunt for footage from anywhere online. It lives
/// on the Overlay drive, so the drive carries its own history:
///
///     <overlay library>/.findgood/projects/<slug>/project.json
///
/// The script or beat sheet says what to look for; the prompt tells the finder agent how to look.
/// Runs record each time the finder went out. What it fetches lands in the Overlay library as
/// ordinary clip records with an `origin`.
public struct FindProject: Codable, Equatable, Identifiable, Sendable {
    public var schema = "findgood.project.v1"
    /// The folder name: lowercase, dashes (`singapore-a380-farewell`).
    public var id: String
    public var name: String
    public var created: Date
    public var updated: Date
    /// Pasted script or beat sheet for the segment.
    public var script: String
    /// The finder's instructions; starts as `FindProject.defaultPrompt`.
    public var prompt: String
    public var runs: [Run]
    /// The script broken into beats; nil until it has been.
    public var sheet: BeatSheet?
    /// Everything the finder proposed, fetched or not, with how each fits its beats.
    public var candidates: [Candidate]
    public var target: CoverageTarget
    /// Searches already tried for each beat, so hunting again tries something new.
    public var tried: [String: [String]]
    /// A hunt from CutGood with caps: your own B-roll and the found library first, the web only for
    /// what they leave short (`HuntQuota`). Held while the hunt runs, never saved: a project read
    /// from disk is measured by `target` alone.
    public var quota: HuntQuota? = nil
    /// The shape of the video a hunt from CutGood is for (`PictureShape`, the sheet's `picture`; a hunt from
    /// an older CutGood is for a landscape video). A landscape video's hunt never offers, checks or downloads
    /// a vertical video (docs/HUNT_RULES.md). Held while the hunt runs, never saved: nil for a project worked
    /// in FindGood itself, which takes any shape.
    public var picture: PictureShape? = nil
    /// Beats the finder gave up on, by beat id: no camera or press photo could show them. Not hunted
    /// again while the beat still asks for the same picture (`isUnfilmable`), and reported to Good Junk
    /// as `gave_up` (`GiveUp`).
    public var unfilmable: [String: GaveUp] = [:]

    /// A beat given up on: why, and what it asked to see then.
    public struct GaveUp: Codable, Equatable, Sendable {
        public var reason: String
        /// The beat's `see` when it was given up on: a beat made again to show something else is hunted again.
        public var see: String
        public var at: Date

        public init(reason: String, see: String, at: Date = Date()) { self.reason = reason; self.see = see; self.at = at }
    }

    /// Marks the beats the finder said no camera could show, as they now stand.
    public mutating func giveUp(_ beats: [Hunter.Unfilmable], at now: Date = Date()) {
        for item in beats {
            guard let beat = sheet?.beat(item.beat) else { continue }
            unfilmable[beat.id] = GaveUp(reason: item.reason, see: beat.see, at: now)
        }
    }

    /// The finder gave up on the beat as it now stands.
    public func isUnfilmable(_ beat: Beat) -> Bool { unfilmable[beat.id].map { $0.see == beat.see } ?? false }

    public struct Run: Codable, Equatable, Identifiable, Sendable {
        public var id: String
        public var started: Date
        public var finished: Date?
        public var status: Status
        public var note: String?
        /// Clips it found and fetched into the library.
        public var fetched: Int

        public enum Status: String, Codable, Sendable { case running, finished, stopped, failed }

        public init(id: String = UUID().uuidString, started: Date = Date(), status: Status = .running) {
            self.id = id; self.started = started; self.status = status; fetched = 0
        }
    }

    public init(name: String, script: String = "", prompt: String = FindProject.defaultPrompt, now: Date = Date()) {
        id = Self.slug(name); self.name = name; created = now; updated = now
        self.script = script; self.prompt = prompt; runs = []; candidates = []; target = CoverageTarget(); tried = [:]
    }

    private enum CodingKeys: String, CodingKey { case schema, id, name, created, updated, script, prompt, runs, sheet, candidates, target, tried, unfilmable }

    /// Projects from before beats read with none.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        schema = try c.decode(String.self, forKey: .schema)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        created = try c.decode(Date.self, forKey: .created)
        updated = try c.decode(Date.self, forKey: .updated)
        script = try c.decode(String.self, forKey: .script)
        prompt = try c.decode(String.self, forKey: .prompt)
        runs = try c.decodeIfPresent([Run].self, forKey: .runs) ?? []
        sheet = try c.decodeIfPresent(BeatSheet.self, forKey: .sheet)
        candidates = try c.decodeIfPresent([Candidate].self, forKey: .candidates) ?? []
        target = try c.decodeIfPresent(CoverageTarget.self, forKey: .target) ?? CoverageTarget()
        tried = try c.decodeIfPresent([String: [String]].self, forKey: .tried) ?? [:]
        unfilmable = try c.decodeIfPresent([String: GaveUp].self, forKey: .unfilmable) ?? [:]
    }

    /// The script has changed since it was broken into beats.
    public var sheetIsStale: Bool { sheet.map { $0.script != BeatSheet.fingerprint(script) } ?? false }

    public func candidate(_ id: String) -> Candidate? { candidates.first { $0.id == id } }

    /// The options a beat has: fetched, checked, a real fit, and not turned down. Never a creator's
    /// (Tier 3): creators are not a source at all (Simon, 2026-10-07), so a creator clip already in the
    /// library is neither offered nor counted.
    public func options(for beat: String) -> [(candidate: Candidate, match: Candidate.BeatMatch)] {
        let person = Self.aboutAPerson(sheet?.beat(beat))
        return candidates.compactMap { candidate in
            guard candidate.status == .checked, candidate.decision != .reject, candidate.blocked == nil, candidate.sourceTier.counts,
                  let match = candidate.matches.filter({ $0.beat == beat && $0.fit.counts }).max(by: { $0.fit.rank > $1.fit.rank }) else { return nil }
            return (candidate, match)
        }
        // The kind of footage first, as an editor reaches for it (Simon, 2026-10-15: the airline's own ads and the news
        // before a clear clip of the plane; for a person, them speaking), then fit. Not who posted it (2026-10-17: only
        // personal vlogs and spotters' clips are out, and those never get here; any other channel's real footage is as good).
        .sorted { a, b in
            (a.candidate.kindOrFootage.rank(forPerson: person), a.match.fit.rank, a.candidate.decision == .keep ? 0 : 1)
                < (b.candidate.kindOrFootage.rank(forPerson: person), b.match.fit.rank, b.candidate.decision == .keep ? 0 : 1)
        }
    }

    /// The beat is about a person: its subject is one, or it names people to show.
    public static func aboutAPerson(_ beat: Beat?) -> Bool {
        guard let beat else { return false }
        return beat.subject?.kind == .person || !beat.people.isEmpty
    }

    public struct Coverage: Equatable, Sendable {
        public var videos = 0, stills = 0
        public var needVideos = 0, needStills = 0, needAny = 0
        public var met: Bool { videos >= needVideos && stills >= needStills && videos + stills >= needAny }
    }

    public func coverage(_ beat: Beat) -> Coverage {
        let need = target.need(beat)
        var coverage = Coverage(needVideos: need.videos, needStills: need.stills, needAny: need.any)
        for option in options(for: beat.id) where option.candidate.sourceTier.counts {
            if option.candidate.media == .still { coverage.stills += 1 } else { coverage.videos += 1 }
        }
        return coverage
    }

    /// Beats still short of their target, in script order: with a `quota`, those the done rule says are short.
    /// A beat the finder gave up on (`isUnfilmable`) is not short: it is not hunted again.
    public var gaps: [Beat] { (sheet?.beats ?? []).filter { !$0.skip && !isUnfilmable($0) && !satisfied($0) } }

    /// The beat has what it needs. With a `quota` (a hunt from CutGood), the done rule
    /// (`FindProject.done`, docs/HUNT_RULES.md); without one, its `target` met.
    /// `adding`: clips not checked yet (parked ones) counted as if they fit (as close).
    public func satisfied(_ beat: Beat, adding waiting: [Candidate] = []) -> Bool {
        guard let quota else {
            var coverage = coverage(beat)
            for candidate in waiting where candidate.sourceTier.counts {
                if candidate.media == .still { coverage.stills += 1 } else { coverage.videos += 1 }
            }
            return coverage.met
        }
        let need = target.need(beat)
        guard need.videos + need.stills + need.any > 0 else { return true }
        // Not before its research's first picture has been searched for, whatever the found library and your own gave it.
        if awaitsResearch(beat) { return false }
        let count = doneCount(beat, adding: waiting)
        // `total` is the most a beat is ever sent (a dig beat's eight): with that many there's no room for more.
        if count.counted >= max(1, HuntEffort.total(beat, quota.total)) { return true }
        // A beat to dig for, while the rounds go on: two good from each of four directions (`HuntEffort`).
        if HuntEffort.effort(beat) == .dig, !quota.roundsOver { return count.counted >= HuntEffort.digGood }
        // A v8 beat with readings, while the rounds go on: the best of each reading (`HuntReadings`).
        let kinds = HuntReadings.kinds(beat)
        if !kinds.isEmpty, !quota.roundsOver { return Self.done(count, readings: kinds) }
        return Self.done(count, roundsOver: quota.roundsOver)
    }

    /// What the done rule reads for one beat: its counted options (exact or close, never a creator's,
    /// never one offered before on Hunt Again), split by where they came from and by fit.
    public struct DoneCount: Equatable, Sendable {
        /// Your own B-roll, AI-checked (capped at the quota's `own`).
        public var ownExact = 0, ownClose = 0
        /// From the found library and the web, of the media the beat wants (video for a video or
        /// either beat, a still for a still beat).
        public var exact = 0, close = 0
        /// Stills for a beat that wants video: the last resort, counted only once the rounds are over.
        public var stills = 0
        /// Of these, from the found library.
        public var library = 0
        /// v8: counted options whose reading is known, by reading (your own included).
        public var byReading: [Beat.Reading.Kind: Int] = [:]

        public init(ownExact: Int = 0, ownClose: Int = 0, exact: Int = 0, close: Int = 0, stills: Int = 0, library: Int = 0) {
            self.ownExact = ownExact; self.ownClose = ownClose; self.exact = exact; self.close = close; self.stills = stills; self.library = library
        }

        /// Counted options of the media the beat wants, your own included.
        public var counted: Int { ownExact + ownClose + exact + close }
    }

    /// Good options a beat is done at: exact or close, your own B-roll counting like any other.
    public static let goodEnough = 2

    /// The done rule (Simon, 2026-10-08: two good options, not one exact). A beat is done when it
    /// has `goodEnough` (2) counted options, exact or close, from any counted source, your own
    /// B-roll included; one exact of your own no longer ends it by itself. No upper bound here: the
    /// quota's `total` caps what is sent, and the rounds and the finder's `perBeat` cap the work.
    /// A still never takes a video's place: for a beat that wants video, stills make up the two only
    /// once the hunt's rounds are over (`roundsOver`), so the beat keeps hunting for video until then.
    public static func done(_ count: DoneCount, roundsOver: Bool) -> Bool {
        if count.counted >= goodEnough { return true }
        return roundsOver && count.counted + count.stills >= goodEnough
    }

    /// The done rule for a beat hunted by its readings (`kinds`, narrowest first; docs/HUNT_RULES.md,
    /// "Readings"): by `HuntReadings.rule` (`overlay.hunt.readings`), "varied" by default: the first
    /// reading that finds anything has two good options, each other reading its first good one ("two":
    /// two in all, from two readings). Options of no known reading count for the first. The quota's `total` (4)
    /// still caps it (`satisfied`), and once the rounds are over the plain rule above stands.
    public static func done(_ count: DoneCount, readings kinds: [Beat.Reading.Kind]) -> Bool {
        guard !kinds.isEmpty else { return done(count, roundsOver: false) }
        return HuntReadings.done(kinds, good: HuntReadings.good(kinds, counted: count.counted, tagged: count.byReading))
    }

    public func doneCount(_ beat: Beat, adding waiting: [Candidate] = []) -> DoneCount {
        let need = target.need(beat)
        let wantsStills = need.stills > 0 && need.videos == 0 && need.any == 0
        var count = DoneCount()
        if let quota {
            let own = min(quota.ownHad[beat.id] ?? 0, quota.own)
            count.ownExact = min(quota.ownExact[beat.id] ?? 0, own)
            count.ownClose = own - count.ownExact
            var left = own
            for (kind, n) in (quota.ownReadings[beat.id] ?? [:]).sorted(by: { $0.key.rawValue < $1.key.rawValue }) where left > 0 {
                count.byReading[kind, default: 0] += min(n, left); left -= min(n, left)
            }
        }
        let offered = quota?.offered ?? []
        for option in options(for: beat.id) {
            if let id = option.candidate.recordId, offered.contains("\(beat.id)/\(id)") { continue }
            let still = option.candidate.media == .still
            if still != wantsStills {
                // A still for a video beat waits as the last resort; a video for a still beat doesn't count.
                if still { count.stills += 1 }
                continue
            }
            if option.match.fit == .exact { count.exact += 1 } else { count.close += 1 }
            if option.candidate.fromLibrary == true { count.library += 1 }
            if let kind = option.match.reading ?? option.candidate.reading(for: beat.id) { count.byReading[kind, default: 0] += 1 }
        }
        // Clips not checked yet, counted as if close.
        for candidate in waiting where candidate.sourceTier.counts {
            let still = candidate.media == .still
            if still == wantsStills { count.close += 1 } else if still { count.stills += 1 }
            if still == wantsStills, candidate.fromLibrary == true { count.library += 1 }
            if still == wantsStills, let kind = candidate.reading(for: beat.id) { count.byReading[kind, default: 0] += 1 }
        }
        return count
    }

    /// The research's picture kinds that are footage (not a photo, your own B-roll, a made picture or a hold).
    public static let researchFootage: Set<String> = ["archive", "interview", "commercial", "footage", "news", "talk", "official"]

    /// The searches for a beat's researched pictures of footage, best picture first (`Beat.Research`).
    public static func researchSearches(_ beat: Beat) -> [String] {
        (beat.research?.pictures ?? []).filter { researchFootage.contains($0.kind.lowercased()) }.flatMap(\.searches)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }

    /// For a beat that must show a named thing: the first search for its research's first picture of footage. It is
    /// searched before the beat can be done, and the beat's found options wait for it before they are sent (Simon,
    /// 2026-10-15: two spotters' clips from the found library ended a Tiger Airways beat before the news of its first
    /// flight, the research's first choice, was looked for). Nil for any other beat.
    public static func researchFirst(_ beat: Beat) -> String? {
        guard beat.subject?.mustShow == .specific else { return nil }
        return researchSearches(beat).first
    }

    /// The beat still waits for its research's first search, while the rounds go on (`researchFirst`).
    public func awaitsResearch(_ beat: Beat) -> Bool {
        guard let quota, !quota.roundsOver, let first = Self.researchFirst(beat) else { return false }
        return !(tried[beat.id] ?? []).contains(first)
    }

    /// The beat has no counted option at all (stills for a video beat aside): the only beats a
    /// second web round goes after (Simon, 2026-10-07).
    public func hasNoOptions(_ beat: Beat) -> Bool { doneCount(beat).counted == 0 }

    /// The beat's counted options of the media it wants (not one already offered on Hunt Again):
    /// from the found library, and in all.
    public func quotaCounts(_ beat: Beat) -> (library: Int, all: Int) {
        let count = doneCount(beat)
        return (count.library, count.exact + count.close)
    }

    /// The beat still wants clips from the found library before the web: not done, and fewer found
    /// library options than the quota's `found` (2 without a quota).
    public func wantsLibrary(_ beat: Beat) -> Bool {
        let found = quota?.found ?? 2
        return !beat.skip && found > 0 && !satisfied(beat) && quotaCounts(beat).library < found
    }

    /// `Singapore A380: the farewell` → `singapore-a380-the-farewell`.
    public static func slug(_ name: String) -> String {
        let words = name.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
        return words.isEmpty ? "untitled" : words.joined(separator: "-")
    }

    /// How the finder judges what it finds: taste only. Where to look (the tiers, the archives, the
    /// subject's own newsroom) is the finder's own prompt (`Hunter.prompt`), said there once.
    public static let defaultPrompt = """
    You are finding footage for a Flight Formula video: an aviation and travel documentary channel. A few good options \
    beat a full list.

    Prefer the original publisher's own upload over a copy, and the highest resolution offered. Prefer footage that shows \
    exactly what the beat says: the right aircraft variant, airline, livery and era, place, event and person. Never pass off \
    a near miss as exact (a 747 for a 777, a 777-300ER for a 777-200, a later livery for an earlier year); offer it as close \
    or loose and say what differs.

    Prefer clean pictures an editor can lay over narration: no presenter talking, no heavy captions, no slideshow of stills.
    """

    /// Every earlier default, word for word: a project still holding one of these never had its
    /// prompt changed by hand, so it takes the new default (`migratedPrompt`).
    static let earlierDefaultPrompts: [String] = [
        """
        You are finding footage for a Flight Formula video: an aviation and travel documentary channel. Look anywhere footage \
        might be:
        - official channels, newsrooms and media libraries: airlines, airports, manufacturers, governments, regulators
        - news outlets and broadcasters, national and local, and their archives (a local site often has the only footage of a local story)
        - film and newsreel archives (British Pathé, Movietone, AP, Reuters), the Internet Archive, museums, universities
        - YouTube, Vimeo, Dailymotion and social video, in English and the local languages

        Prefer, in order: the original publisher's own upload, a broadcaster's or news agency's report, an archive, then re-uploads. \
        Prefer the highest resolution offered and footage that shows exactly what the beat says: the right aircraft variant, \
        airline, livery and era, place, event and person. Never pass off a near miss as exact (a 747 for a 777, a 777-300ER for a \
        777-200, a later livery for an earlier year); offer it as close or loose and say what differs.

        Leave out independent plane-spotter footage, airport walks and aircraft walkarounds unless the airline or airport itself \
        published them, and random creator or home video. Another creator's explainer or animation is a last resort, marked as such.

        For people, look for interviews, speeches, press conferences, archival appearances and photographs across different \
        events and years, not many moments from one interview.
        """,
        """
        You are finding footage for one segment of a Flight Formula video. The script or beat sheet is below.

        For each beat, work out what the viewer should see, then search anywhere footage might be:
        - official channels and newsrooms: airlines, airports, manufacturers, regulators
        - news outlets, national and local (a local site often has the only footage of a local story)
        - archives and film libraries
        - YouTube, Vimeo and social video from spotters, crews and passengers
        - anything else the story points to

        Prefer, in order: the original publisher's own upload, a news outlet's report, an archive, then re-uploads.
        Prefer higher resolution, steady shots and footage that shows exactly what the beat says (the right airline, \
        aircraft type, airport, era) over footage that is only roughly right.

        For every clip you fetch, record: the page URL, the publisher, the channel if different, the title, when it \
        was published, which beat it is for, and how you ranked the source. Fetch whole videos at the best quality \
        offered. Don't fetch the same video twice.
        """,
        """
        You are finding footage for one segment of a Flight Formula video. The script or beat sheet is below.

        For each beat, work out what the viewer should see, then search anywhere footage might be:
        - official channels and newsrooms: airlines, airports, manufacturers, regulators
        - news outlets, national and local (a local site often has the only footage of a local story)
        - archives and film libraries
        - YouTube, Vimeo and social video from spotters, crews and passengers
        - anything else the story points to

        Prefer, in order: the original publisher's own upload, a news outlet's report, an archive, then re-uploads.
        Prefer higher resolution, steady shots and footage that shows exactly what the beat says (the right airline,
        aircraft type, airport, era) over footage that is only roughly right.

        For every clip you fetch, record: the page URL, the publisher, the channel if different, the title, when it
        was published, which beat it is for, and how you ranked the source. Fetch whole videos at the best quality
        offered. Don't fetch the same video twice.
        """,
        // Before findgood.hunt.v4: the tiers and where to look, now the finder's own prompt.
        """
    You are finding footage for a Flight Formula video: an aviation and travel documentary channel. A few good options \
    beat a full list of creator clips. Every source has a tier.

    Tier 1, look here first:
    - news outlets and broadcasters, national and local, and their archives (a local site often has the only footage of a local story)
    - film and newsreel archives: the Moving Image Archive, British Pathé, Movietone, AP Archive, Reuters, NFSA, the Internet Archive
    - the subject itself, whatever it is: the airline, airport, manufacturer or company the beat names, through its own \
    YouTube channel, newsroom, media centre or website, marketing films and press b-roll included

    Tier 2, when Tier 1 has nothing: museums, governments and regulators, universities, trade press.

    Tier 3, a last resort, marked as such: individual creators, reviewers, vloggers, plane spotters, explainer channels and \
    re-uploads. YouTube is a host, not a source: a video there is only as good as the channel that posted it. Leave out seat \
    reviews, trip reports, "I flew" videos, airport walks and aircraft walkarounds unless the airline or airport itself \
    published them.

    Prefer the original publisher's own upload over a copy, and the highest resolution offered. Prefer footage that shows \
    exactly what the beat says: the right aircraft variant, airline, livery and era, place, event and person. Never pass off \
    a near miss as exact (a 747 for a 777, a 777-300ER for a 777-200, a later livery for an earlier year); offer it as close \
    or loose and say what differs.

    For people, find their face: interviews, speeches, press conferences, press photos, archival appearances and named \
    lower-thirds, across different events and years, not many moments from one interview.
    """
    ]

    /// The prompt a project should hunt with: the new default in place of an earlier default left
    /// as it was, anything else (the creator's own words) unchanged.
    public static func migratedPrompt(_ prompt: String) -> String {
        let trimmed = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        return earlierDefaultPrompts.contains { $0.trimmingCharacters(in: .whitespacesAndNewlines) == trimmed } ? defaultPrompt : prompt
    }
}

/// Something the finder proposed for one or more beats: a video page, an article with a player,
/// or a photograph. Fetched whole into the Overlay library, then checked against its beats.
public struct Candidate: Codable, Equatable, Identifiable, Sendable {
    /// `Candidate.key(url)`: one id per video wherever it was linked from.
    public var id: String
    public var url: String
    public var media: Media
    public var title: String?
    public var publisher: String?
    public var channel: String?
    public var published: String?
    /// official, news, archive, agency, museum, creator, re-upload…: the finder's word, kept for
    /// the record; `tier` is what counts.
    public var sourceKind: String?
    /// The YouTube channel's id (`UC…`) and @handle, and whether YouTube marks it verified.
    public var channelId: String?
    public var handle: String?
    public var verified: Bool?
    /// FindGood's own judgement of the source (`SourceList.judge`), from the YouTube listing at
    /// first and from the site's own look at the video once fetched. Nil before tiers.
    public var tier: SourceTier?
    /// Why: "Listed: BBC News (broadcaster)", "Unknown YouTube channel: Sam's Planes".
    public var tierReason: String?
    /// The tier as read today (`SourceTier.reread`), nil before tiers: a creator only for being unknown is unknown.
    public var knownTier: SourceTier? { SourceTier.reread(tier, reason: tierReason) }
    /// What kind of video the found check saw (`FootageKind`); nil before it looked, and for a clip checked before
    /// FindGood 0.17.0.
    public var videoKind: FootageKind?
    /// The kind it is sorted and sent as: a still is a photo, a video the check didn't name is plain footage.
    public var kindOrFootage: FootageKind { media == .still ? .photo : videoKind ?? .footage }
    /// The newsroom page or article it was found on, when that isn't `url`.
    public var foundOn: String?
    /// How it was come by, in words (Simon, 2026-10-17: "make it clear where it came from… keep track of all of this"):
    /// "YouTube search “Declan Ryan interview”", "Searched inside RTÉ News: “Ryanair 1985”", "Moving Image Archive search
    /// “Boeing 747 takeoff”", "The researcher's lead", "The finder's web search", "Already in the Overlay library". Nil
    /// for a candidate from before FindGood 0.20.0.
    public var foundBy: String?
    /// Where the finder said the moment starts in a long video, in seconds (`Hunter.Proposal.start`).
    public var startHint: Double?
    /// A Tier 3 clip fetched anyway as a last resort, by a FindGood before 2026-10-07; kept for the
    /// record only. Creators are no longer fetched at all.
    public var lastResort: Bool?
    /// The licence or credit wording its page showed ("For editorial use only").
    public var credit: String?
    /// Why the finder picked it.
    public var why: String?
    /// The beats it was proposed for.
    public var beats: [String]
    public var status: Status
    /// Why it could not be fetched or used.
    public var problem: String?
    /// Parked: left for later rather than waited for, because every route to this site was resting
    /// (or the hunt reached its time limit). Holds the site; nil once it's been fetched and checked.
    public var parked: String?
    /// The Overlay library's record for the fetched file.
    public var recordId: String?
    /// It was in the Overlay library before this project wanted it: found for an earlier video
    /// (the found library), not fetched fresh from the web.
    public var fromLibrary: Bool?
    /// Proposed in the photo round (`PhotoRound`): a still looked for only because the video rounds found
    /// nothing for its beat. Nil for everything else.
    public var photoRound: Bool?
    /// A small photo-round still made bigger: without inventing anything (`StillUpscale`), "Upscaled 2.5× from
    /// 640×480", or redrawn by AI (`StillEnhance`), "AI enhanced from 420×300". Nil when it is as it was found.
    public var upscaled: String?
    /// How it fits each beat, after the check.
    public var matches: [BeatMatch]
    /// v8: the reading it was proposed or picked for, by beat id (`literal`, `broader`, `context`):
    /// the label it is sent with when its check doesn't say (`BeatMatch.reading`). Nil for a beat
    /// without readings, and in projects from before.
    public var readings: [String: String]?
    /// Every beat its last check judged (the ones it was for and the rest of the sheet): offered for
    /// one of these again, its verdict stands and nothing is checked again; a beat not among them
    /// is checked on its own (`FindRun.Work.check`). Nil before a check, and for clips checked
    /// before this was kept.
    public var checkedBeats: [String]?
    /// The creator's call; nil until made.
    public var decision: ClipRecord.Review.Decision?
    /// Never used, and why: it is a stock library's preview, its uploader is blocked, or the check
    /// saw a stock library's watermark in its frames. Not fetched, not offered, not a last resort.
    public var blocked: String?
    public var durationSeconds: Double?
    public var found: Date

    public enum Media: String, Codable, Sendable { case video, still }

    /// Redrawn bigger by AI (`StillEnhance`): its details may be made up.
    public var aiEnhanced: Bool { upscaled?.hasPrefix("AI enhanced") == true }

    public enum Status: String, Codable, Sendable {
        /// Waiting to be fetched.
        case proposed
        /// Fetched and in the library, not yet checked.
        case fetched
        /// Looked at against its beats.
        case checked
        /// Could not be fetched; `problem` says why.
        case failed
        /// Left on the web: too long, or the same video as another candidate.
        case skipped
    }

    /// One stretch of the video (or the still) for one beat.
    public struct BeatMatch: Codable, Equatable, Sendable {
        public var beat: String
        public var fit: Fit
        /// Seconds into the video; nil for a still.
        public var start: Double?
        public var end: Double?
        public var note: String
        /// v8: the beat's reading the check saw it show (`literal`, `broader`, `context`), its fit
        /// judged against that reading; nil for a beat without readings.
        public var reading: Beat.Reading.Kind?

        public init(beat: String, fit: Fit, start: Double? = nil, end: Double? = nil, note: String = "", reading: Beat.Reading.Kind? = nil) {
            self.beat = beat; self.fit = fit; self.start = start; self.end = end; self.note = note; self.reading = reading
        }
    }

    /// The reading it was proposed or picked for, for `beat`.
    public func reading(for beat: String) -> Beat.Reading.Kind? { HuntReadings.kind(readings?[beat]) }

    /// The label it is sent with for `beat`: what its check saw, else what it was found for.
    public func label(_ match: BeatMatch) -> Beat.Reading.Kind? { match.reading ?? reading(for: match.beat) }

    public enum Fit: String, Codable, CaseIterable, Sendable {
        /// Shows exactly what the beat asks for, every detail right.
        case exact
        /// The right subject with a detail off (a nearby year, a sister aircraft).
        case close
        /// Contextual: the right story, not the right picture. Flagged, not counted.
        case loose
        case none

        public var counts: Bool { self == .exact || self == .close }
        public var rank: Int { Self.allCases.firstIndex(of: self)! }
    }

    /// The tier it counts as: its own, else (for candidates from before tiers) the finder's label read as one.
    public var sourceTier: SourceTier { SourceTier.reread(tier, reason: tierReason) ?? .legacy(sourceKind) }

    /// A checked clip's beats that its last check never judged (offered for them since): the only
    /// ones looked at when it is checked again. None when nothing is known of what it judged.
    public var unjudged: [String] {
        guard status == .checked, let judged = checkedBeats.map(Set.init) else { return [] }
        return beats.filter { !judged.contains($0) }
    }

    /// What the library's record already knows of the source (a clip found for an earlier video).
    public mutating func takeSource(from origin: ClipRecord.Origin) {
        publisher = publisher ?? origin.publisher
        channel = channel ?? origin.channel
        sourceKind = sourceKind ?? origin.sourceKind
        channelId = channelId ?? origin.channelId
        handle = handle ?? origin.handle
        verified = verified ?? origin.verified
        credit = credit ?? origin.credit
        videoKind = videoKind ?? origin.videoKind
        published = published ?? origin.published
        foundBy = foundBy ?? origin.foundBy
        foundOn = foundOn ?? origin.page
        if let tier = origin.tier { self.tier = tier; tierReason = origin.tierReason }
        if let reason = origin.creatorReason { tier = .creator; tierReason = reason }
    }

    /// What the site said when it was fetched: its channel and FindGood's tier for it, over the finder's.
    public mutating func takeSource(from info: Fetcher.Info) {
        channel = channel ?? info.channel
        channelId = info.channelId ?? channelId
        handle = info.handle ?? handle
        verified = info.verified ?? verified
        if let tier = info.tier { self.tier = tier; tierReason = info.tierReason }
    }

    /// Who published it, as the source list judges it.
    public var identity: SourceList.Identity {
        SourceList.Identity(url: url, title: title, channel: channel ?? publisher, channelId: channelId, handle: handle, verified: verified,
                            page: foundOn, sourceKind: sourceKind)
    }

    public init(url: String, media: Media, beats: [String], found: Date = Date()) {
        id = Self.key(url); self.url = url; self.media = media; self.beats = beats; status = .proposed; matches = []; self.found = found
    }

    /// The same video under any of its addresses: YouTube by its id, everything else by the
    /// address without tracking parameters or a fragment.
    public static func key(_ url: String) -> String {
        if let id = youTubeId(url) { return "youtube:\(id)" }
        // A Public Domain vault shot is fetched on its own: keyed by film and shot, on the vault's own http address.
        if let key = PublicDomainArchive.key(url) { return key }
        // A Moving Image Archive film is fetched whole, whichever of its shots was proposed.
        if case .page(let slug, _) = MovingImageArchive.address(url) { return "https://movingimagearchive.com/sources/\(slug)" }
        guard var parts = URLComponents(string: url.trimmingCharacters(in: .whitespaces)) else { return url }
        parts.fragment = nil
        parts.queryItems = parts.queryItems?.filter { item in !item.name.hasPrefix("utm_") && !["fbclid", "gclid", "si", "feature"].contains(item.name) }
        if parts.queryItems?.isEmpty == true { parts.queryItems = nil }
        parts.host = parts.host?.lowercased().replacingOccurrences(of: "^www\\.", with: "", options: .regularExpression)
        parts.scheme = "https"
        var text = parts.string ?? url
        if text.hasSuffix("/") { text.removeLast() }
        return text
    }

    /// `dQw4w9WgXcQ` from any YouTube address: watch, youtu.be, shorts, embed, live.
    public static func youTubeId(_ url: String) -> String? {
        guard let parts = URLComponents(string: url), let host = parts.host?.lowercased() else { return nil }
        let path = parts.path.split(separator: "/").map(String.init)
        var id: String?
        if host.hasSuffix("youtu.be") { id = path.first }
        else if host.hasSuffix("youtube.com") || host.hasSuffix("youtube-nocookie.com") {
            if let v = parts.queryItems?.first(where: { $0.name == "v" })?.value { id = v }
            else if path.count >= 2, ["shorts", "embed", "live", "v"].contains(path[0]) { id = path[1] }
        }
        guard let id, id.range(of: "^[A-Za-z0-9_-]{11}$", options: .regularExpression) != nil else { return nil }
        return id
    }
}

/// What a hunt from CutGood asks per beat, mapped from its `HuntCaps` (CutGood's `overlay.hunt.*`
/// settings; docs/HUNT_RULES.md). Since 2026-10-07 the done rule (`FindProject.done`) decides when
/// a beat has enough; the numbers only cap the work:
/// - `own`: the most of your own B-roll offered for a beat (and counted for it);
/// - `found`: how many found-library clips are looked at (vision-checked) for a beat, the best of
///   the text pick; 0 skips the found library;
/// - `total`: the most options ever sent for a beat (4 unless CutGood says otherwise); a beat with
///   that many counted is done whatever the rule says.
public struct HuntQuota: Equatable, Sendable {
    public var own: Int
    public var found: Int
    public var total: Int
    /// Good options of your own B-roll offered for each beat (AI-checked, exact or close).
    public var ownHad: [String: Int]
    /// Of those, exact (kept for the finder's word on what a beat has; the done rule counts exact and close alike).
    public var ownExact: [String: Int]
    /// Hunt Again: `beat/record` already offered for this segment, never counted or offered again.
    public var offered: Set<String>
    /// The hunt's web rounds are over: stills now count toward a video beat's two.
    public var roundsOver = false
    /// v8: of the good options of your own, how many each reading has, by beat (`HuntReadings`).
    public var ownReadings: [String: [Beat.Reading.Kind: Int]] = [:]
    /// Beats the photo round looked for a still for (`PhotoRound`): never twice in a hunt, and their
    /// gave_up says "no photo either".
    public var photosTried: Set<String> = []

    /// The most options sent for a beat unless CutGood asks otherwise (Simon, 2026-10-07).
    public static let standardTotal = 4
    /// CutGood's default before: read as `standardTotal` unless set by hand (`GoodJunkWorker.caps`).
    public static let oldStandardTotal = 5

    public init(own: Int, found: Int, total: Int, ownHad: [String: Int] = [:], ownExact: [String: Int] = [:], offered: Set<String> = []) {
        self.own = own; self.found = found; self.total = total; self.ownHad = ownHad; self.ownExact = ownExact; self.offered = offered
    }
}

/// The Find projects in an Overlay library.
public struct FindProjects: Sendable {
    public let library: Library

    public init(library: Library) { self.library = library }

    func folder(_ id: String) -> URL { library.projectsURL.appendingPathComponent(id, isDirectory: true) }
    func file(_ id: String) -> URL { folder(id).appendingPathComponent("project.json") }

    /// One project by its id; nil when there is none. Only reads.
    public func project(_ id: String) -> FindProject? {
        (try? Data(contentsOf: file(id))).flatMap { try? FileIO.decoder.decode(FindProject.self, from: $0) }
    }

    /// Newest first. Only reads.
    public func all() -> [FindProject] {
        let folders = (try? FileManager.default.contentsOfDirectory(at: library.projectsURL, includingPropertiesForKeys: nil)) ?? []
        return folders.compactMap { url in
            (try? Data(contentsOf: url.appendingPathComponent("project.json"))).flatMap { try? FileIO.decoder.decode(FindProject.self, from: $0) }
        }
        .sorted { $0.updated > $1.updated }
    }

    /// A new project with a name no other project has (`name 2`, `name 3`…).
    public func create(name: String, script: String = "") throws -> FindProject {
        let taken = Set(all().map(\.id))
        var project = FindProject(name: name, script: script)
        var n = 2
        while taken.contains(project.id) { project = FindProject(name: "\(name) \(n)", script: script); n += 1 }
        try save(project)
        return project
    }

    public func save(_ project: FindProject) throws {
        var project = project
        project.updated = Date()
        try FileIO.writeAtomically(try FileIO.encoder.encode(project), to: file(project.id))
    }

    /// Removes the project's folder. Clips it fetched stay in the library.
    public func delete(_ id: String) throws {
        try FileManager.default.removeItem(at: folder(id))
    }
}

// MARK: - The video's shape

extension ClipRecord.Media {
    /// The picture's shape as shown (FindGood reads the size after the track's rotation).
    public var shape: PictureShape? { PictureShape(width: width, height: height) }
}

extension ClipRecord {
    /// Whether the clip may go to a hunt for a video of `picture`: never a vertical video for a landscape
    /// video; a still, a clip of unknown size, and anything for a hunt of no shape (nil) may.
    public func fits(_ picture: PictureShape?) -> Bool {
        guard let picture else { return true }
        return picture.allows(media?.shape, isStill: media?.codec == "still")
    }

    /// A still big enough to offer for a video of `picture` (`StillSize.usable` at `least` pixels); anything
    /// that isn't a still, or a still of unknown size, passes.
    public func stillBigEnough(_ least: Int, picture: PictureShape?) -> Bool {
        guard let media, media.codec == "still", media.width > 0, media.height > 0 else { return true }
        return StillSize.usable(width: media.width, height: media.height, min: least, picture: picture)
    }

    /// Its picture's size for a result's meta (`GJResultMeta.width`, `height`), so CutGood knows its shape.
    var sizeMeta: [String: JSONValue] {
        guard let media, media.width > 0, media.height > 0 else { return [:] }
        return ["width": .number(Double(media.width)), "height": .number(Double(media.height))]
    }
}
