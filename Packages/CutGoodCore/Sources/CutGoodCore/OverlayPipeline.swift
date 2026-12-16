import Foundation
import Darwin

/// A new-flow voiceover segment's overlay run (docs/OVERLAY_PIPELINE.md): the locked voiceover,
/// how far the run has got, its counts, retries and log. Kept in `overlay/<segmentId>/pipeline.json`,
/// apart from `overlay.json`, so an older build re-saving that file can't drop it. A segment with no
/// `pipeline.json` is an old-flow segment and keeps today's Overlay tab.
public struct OverlayPipelineState: Codable, Equatable, Sendable {
    public static let schema = "cutgood.overlay-pipeline.v1"

    public enum Stage: String, Codable, CaseIterable, Sendable {
        /// New flow, voiceover not locked yet: nothing overlay-related runs.
        case unlocked
        /// Voiceover locked; waiting for Go.
        case locked
        /// Making beats from the locked transcript.
        case beats
        /// Beats made; waiting for Simon to review them and Continue.
        case review
        /// Streaming per beat while the hunts are out: each beat FindGood has finished is judged and
        /// picked at once, the timeline (`edit.json`) is laid out again as picks come in, and the
        /// animations are made alongside (`animationTrack`), from right after review.
        case hunting
        /// Every hunt is finished; the last beats are being picked.
        case picking
        /// The final place: `edit.json` laid out once more from every pick, the animations attached.
        case placing
        /// Footage placed for good; the animations still to make (or re-time) are being finished.
        case animating
        /// Everything filled in: the Overlay tab is the timeline.
        case done
        /// Stopped on something that needs Simon (an animation that kept failing, say): `attention`.
        case attention
    }

    /// A stage's numbers, for the progress page.
    public struct Counts: Codable, Equatable, Sendable {
        public var beats = 0
        /// Beats that want clips, and how many of those have been hunted / have options.
        public var toHunt = 0
        public var hunted = 0
        public var withOptions = 0
        public var picked = 0
        public var clipsPlaced = 0
        public var animationsWanted = 0
        public var animationsQueued = 0
        public var animationsRendering = 0
        public var animationsDone = 0
        public var animationsFailed = 0
        /// Beats judged (their best option chosen for the timeline), and options made only to be judged:
        /// the other kinds Simon ticked (rule (a)), made to the clip's length.
        public var judged = 0
        public var optionsWanted = 0
        public var optionsMade = 0
        /// Made animations waiting for (or having) a Quick Re-time to their placed clip's length.
        public var animationsRetiming = 0
        /// `clipsPlaced` split (Simon, 2026-10-08: "how could 16 clips be placed when nothing has been hunted?"): found
        /// footage on the timeline; made pictures (animations, maps, charts) with their animation in, and still waiting
        /// for it; beats with nothing on the timeline yet. All 0 in a file from before: the page says `clipsPlaced` alone.
        public var footagePlaced = 0
        public var madePlaced = 0
        public var madeWaiting = 0
        public var beatsEmpty = 0
        /// Beats made in CutGood and not hunted for (no footage wanted).
        public var madeBeats = 0
        /// Footage beats FindGood is searching now, and those waiting (not sent, queued, not reached yet).
        public var huntSearching = 0
        public var huntWaiting = 0
        public init() {}

        enum CodingKeys: String, CodingKey {
            case beats, toHunt, hunted, withOptions, picked, clipsPlaced, animationsWanted, animationsQueued, animationsRendering, animationsDone,
                 animationsFailed, judged, optionsWanted, optionsMade, animationsRetiming, footagePlaced, madePlaced, madeWaiting, beatsEmpty, madeBeats,
                 huntSearching, huntWaiting
        }
        /// Counts a newer or older CutGood didn't write read as 0.
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            func n(_ key: CodingKeys) throws -> Int { try c.decodeIfPresent(Int.self, forKey: key) ?? 0 }
            beats = try n(.beats); toHunt = try n(.toHunt); hunted = try n(.hunted); withOptions = try n(.withOptions); picked = try n(.picked)
            clipsPlaced = try n(.clipsPlaced); animationsWanted = try n(.animationsWanted); animationsQueued = try n(.animationsQueued)
            animationsRendering = try n(.animationsRendering); animationsDone = try n(.animationsDone); animationsFailed = try n(.animationsFailed)
            judged = try n(.judged); optionsWanted = try n(.optionsWanted); optionsMade = try n(.optionsMade)
            animationsRetiming = try n(.animationsRetiming)
            footagePlaced = try n(.footagePlaced); madePlaced = try n(.madePlaced); madeWaiting = try n(.madeWaiting); beatsEmpty = try n(.beatsEmpty)
            madeBeats = try n(.madeBeats); huntSearching = try n(.huntSearching); huntWaiting = try n(.huntWaiting)
        }
    }

    /// What the judge chose for a beat (docs/OVERLAY_PIPELINE.md, "Picking the best"): a found clip, a
    /// made kind, or nothing; and why, in a line. Kept so a relaunch doesn't judge it again.
    public struct Verdict: Codable, Equatable, Sendable {
        /// `.footage` with `clipId` for a found clip; a made kind; nil kind: nothing (the bed shows).
        public var kind: BeatKind?
        public var clipId: String?
        public var reason: String
        /// Simon ticked the kinds (rule (a)): everything was made, then judged.
        public var ticked: Bool
        /// Chosen by the fallback order, not the model (it couldn't be asked, or its answer didn't read).
        public var fallback: Bool
        /// The found options it was judged on (clip ids, best first): when the beat's options differ before
        /// the run is done (FindGood added some), it is judged again. Nil in older files: never again.
        public var options: [String]?
        /// A made kind chosen for a footage beat (rule (b)'s "an animation instead", or a beat FindGood gave
        /// up on): what the animation should be, briefed as an animation, not the beat's `see` as it is.
        /// Added to the animation's brief. Nil otherwise.
        public var brief: String?
        /// The clip had to be used again (no other option was allowed by the repeat rule): flagged for review.
        /// Only written when true.
        public var repeated: Bool?
        /// The indexed shot of `clipId` it picked (`GJResultMeta.shot`), for the shot rule; nil (and absent) otherwise.
        public var shotId: String?
        /// The judge looked at the pictures (`OverlayEyes`, Simon 2026-10-12): the model that looked. Nil: text only.
        public var eyes: String?
        /// The judge's order of the options it would be happy to see, best first, the pick included, each with
        /// why (and what it saw). The timeline offers them as the beat's ready alternatives. Nil: not ranked.
        public var ranked: [Rank]?
        /// One option in the judge's order.
        public struct Rank: Codable, Equatable, Sendable {
            public var kind: BeatKind?
            public var clipId: String?
            public var reason: String
            /// What the judge saw in it, in a few words, for the panel. Nil when it said nothing.
            public var seen: String?
        }
        public init(kind: BeatKind?, clipId: String? = nil, reason: String, ticked: Bool = false, fallback: Bool = false, options: [String]? = nil,
                    brief: String? = nil, repeated: Bool? = nil, eyes: String? = nil, ranked: [Rank]? = nil, shotId: String? = nil) {
            self.kind = kind; self.clipId = clipId; self.reason = reason; self.ticked = ticked; self.fallback = fallback; self.options = options
            self.brief = brief; self.repeated = repeated == true ? true : nil; self.eyes = eyes; self.ranked = ranked; self.shotId = shotId
        }
    }

    /// One animation's retries (by beat id, or the clip id for one asked for on the timeline).
    public struct Retry: Codable, Equatable, Sendable {
        public var attempts: Int
        public var lastError: String?
        public var lastAt: Date?
    }

    public struct LogLine: Codable, Equatable, Sendable {
        public enum Kind: String, Codable, Sendable { case info, warning, error }
        public var at: Date
        public var kind: Kind
        public var text: String
        /// The line starts a run, and what started it: "Go", "Start Again", "Make the Beats Again". The progress
        /// page shows the log from the latest one, the runs before it folded away. Nil on every other line (and
        /// on every line an older CutGood wrote, which the page reads by its words instead).
        public var run: String?
    }

    public var schemaVersion: String = Self.schema
    public var segmentId: String
    public var stage: Stage = .unlocked
    /// When and on which cut (`OverlayState.Reconcile.editHash` of the master) the voiceover was locked.
    public var lockedAt: Date?
    public var lockedEditHash: String?
    /// Go: when the run started (the latest Go), and whether it stops at `review`.
    public var startedAt: Date?
    public var finishedAt: Date?
    public var stopAfterBeats = false
    /// Beat review: Simon's plan for each beat (kinds, skip, notes), by beat id. Absent = the AI's default.
    public var plans: [String: BeatPlan] = [:]
    /// Word fixes on the locked transcript, by word id: sure script matches and Simon's own.
    public var fixes: [String: WordFix] = [:]
    /// Beats v8: the segment read whole before its beats (`BeatCast`), kept for the later passes, for a remake
    /// of the same cut, and for the segments after it (its `summary`). Nil before v8 beats were made.
    public var cast: BeatCast?
    public var counts = Counts()
    public var retries: [String: Retry] = [:]
    /// What the footage (hunting, picking, placing) is waiting on right now, in words ("FindGood isn't
    /// taking hunts"), or nil.
    public var waitingOn: String?
    /// What the animations are waiting on (the worker, another voiceover's animation), or nil.
    public var animationWaitingOn: String?
    /// Why it stopped at `attention`.
    public var attention: String?
    /// Newest last, capped at `logLimit`.
    public var log: [LogLine] = []

    /// The animation job a made clip is on, so a relaunch follows it again instead of sending it twice.
    public struct MadeJob: Codable, Equatable, Sendable {
        public var animationId: String
        public var jobId: String?
        /// The job's folder, to follow it again on the queue after a relaunch.
        public var jobFolder: String?
        /// `this-mac` or `queue`.
        public var workerId: String?
    }
    /// The run's own bookkeeping (the runner's; views needn't read it). Optional, so a `pipeline.json`
    /// written without them reads as having none.
    /// Animation jobs out, by `OverlayEdit.Clip.id`.
    public var jobs: [String: MadeJob]?
    /// Hunts sent and not finished yet (Good Junk ids), followed until they end.
    public var openHunts: [String]?
    /// What the judge chose, by beat id. Optional like the bookkeeping above.
    public var verdicts: [String: Verdict]?

    /// A beat FindGood gave up on (its hunt's `progress.gave_up`): it is animated instead, with a brief
    /// made from the beat ("an illustrative animation; no footage exists").
    public struct GaveUp: Codable, Equatable, Sendable {
        /// `unfilmable` or `nothing_found` (`GJGaveUp.Reason`).
        public var reason: String
        public var note: String?
        /// The hunt that said so.
        public var huntId: String?
        public var at: Date
        /// The beat was one to dig for (`Beat.Effort.dig`) when the hunt gave up.
        public var dug: Bool?
    }
    /// The beats FindGood gave up on, by beat id. Optional like the bookkeeping above.
    public var gaveUp: [String: GaveUp]?
    /// Queued hunts from before this CutGood whose beats were sent again once with their full details
    /// (subject, fallback, general), merged by Good Junk: never twice for one hunt.
    public var resentHunts: [String]?

    /// Search Again from the timeline's panel, for one beat: its hunt for the next best (own footage
    /// first, never an option offered before), followed by the runner even when the run is done and
    /// the panel closed, and picked up again at launch. The options it brings merge into the beat's
    /// alternatives; the clip on the timeline doesn't change by itself.
    public struct Search: Codable, Equatable, Sendable {
        public enum Status: String, Codable, Sendable {
            /// Asked for; the hunt is on its way to Good Junk.
            case sending
            /// The hunt is out (`huntId`), followed until it ends.
            case searching
            case done
            /// It ended without options (`message` says why).
            case failed
        }
        public var status: Status
        /// Good Junk's id, once sent.
        public var huntId: String?
        public var askedAt: Date
        public var sentAt: Date?
        public var finishedAt: Date?
        /// The beat's options' clip ids when it was asked: anything else that comes back is new.
        public var before: [String]
        /// New options (clip ids) still marked New: dropped as Simon uses or sees them.
        public var fresh: [String]
        /// How many new options it brought in all.
        public var found: Int
        /// What it is waiting on, or why it failed, in words.
        public var message: String?
    }
    /// Search Again, by beat id: the latest for each. Optional like the bookkeeping above.
    public var searches: [String: Search]?

    /// Links pasted on the timeline (docs/OWN_MEDIA.md, "Pasting a link"), by `LinkJob.id`: each a one-beat `link` job
    /// through Good Junk that FindGood fetches into the Overlay library; followed like Search Again, here and at launch.
    public var links: [String: LinkJob]?

    /// One animation of the run's animation track: a made beat's own picture or another kind Simon ticked,
    /// started as soon as the beat is known to get it (right after review for made beats; as soon as the
    /// judge chooses one for a footage beat), made to the length its clip is laid out at then, and
    /// attached to the clip when the timeline is placed (re-timed when the placed length differs).
    public struct TrackAnimation: Codable, Equatable, Sendable {
        public enum Status: String, Codable, Sendable {
            /// Wanted, not started (or waiting for its next try).
            case queued
            /// Its job is out (`jobs`).
            case rendering
            case done
            /// Its last try failed (`retries` has the count); tried again until it is spent.
            case failed
        }
        public var beatId: String
        public var kind: BeatKind
        /// The beat's own picture (else an option, made to be judged).
        public var primary: Bool
        /// The clip it was made for (as laid out when it started).
        public var clipId: String
        public var status: Status
        /// The length it is made (or being made) to.
        public var lengthUs: Int64
        public var animation: OverlayState.MadeAnimation?
        /// Started before the final place (while the footage was still being hunted or picked).
        public var early: Bool
        /// A Quick Re-time to this length is wanted: the placed clip differs from `lengthUs`.
        public var retimeToUs: Int64?
    }
    /// The animation track, by `TrackAnimation.key`. Nil in files from before the run streamed.
    public var animationTrack: [String: TrackAnimation]?
    /// When `edit.json` was last laid out by the run (it is laid out again as picks come in).
    public var placedAt: Date?
    private var placedFinalFlag: Bool?

    private var stoppedFlag: Bool?

    enum CodingKeys: String, CodingKey {
        case schemaVersion, segmentId, stage, lockedAt, lockedEditHash, startedAt, finishedAt, stopAfterBeats, plans, fixes, counts, retries,
             waitingOn, animationWaitingOn, attention, log, jobs, openHunts, verdicts, searches, animationTrack, placedAt, gaveUp, resentHunts, cast, links
        case stoppedFlag = "stopped"
        case placedFinalFlag = "placedFinal"
    }

    public init(segmentId: String, stage: Stage = .unlocked) { self.segmentId = segmentId; self.stage = stage }

    /// Fields an older `pipeline.json` lacks (plans, fixes, the bookkeeping) read as none; ones this
    /// version doesn't know (beat review v1's `choices`) are ignored.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try c.decode(String.self, forKey: .schemaVersion)
        segmentId = try c.decode(String.self, forKey: .segmentId)
        stage = try c.decodeIfPresent(Stage.self, forKey: .stage) ?? .unlocked
        lockedAt = try c.decodeIfPresent(Date.self, forKey: .lockedAt)
        lockedEditHash = try c.decodeIfPresent(String.self, forKey: .lockedEditHash)
        startedAt = try c.decodeIfPresent(Date.self, forKey: .startedAt)
        finishedAt = try c.decodeIfPresent(Date.self, forKey: .finishedAt)
        stopAfterBeats = try c.decodeIfPresent(Bool.self, forKey: .stopAfterBeats) ?? false
        plans = try c.decodeIfPresent([String: BeatPlan].self, forKey: .plans) ?? [:]
        fixes = try c.decodeIfPresent([String: WordFix].self, forKey: .fixes) ?? [:]
        cast = try? c.decodeIfPresent(BeatCast.self, forKey: .cast)
        counts = try c.decodeIfPresent(Counts.self, forKey: .counts) ?? Counts()
        retries = try c.decodeIfPresent([String: Retry].self, forKey: .retries) ?? [:]
        waitingOn = try c.decodeIfPresent(String.self, forKey: .waitingOn)
        animationWaitingOn = try c.decodeIfPresent(String.self, forKey: .animationWaitingOn)
        attention = try c.decodeIfPresent(String.self, forKey: .attention)
        log = try c.decodeIfPresent([LogLine].self, forKey: .log) ?? []
        jobs = try c.decodeIfPresent([String: MadeJob].self, forKey: .jobs)
        openHunts = try c.decodeIfPresent([String].self, forKey: .openHunts)
        verdicts = try c.decodeIfPresent([String: Verdict].self, forKey: .verdicts)
        gaveUp = try c.decodeIfPresent([String: GaveUp].self, forKey: .gaveUp)
        resentHunts = try c.decodeIfPresent([String].self, forKey: .resentHunts)
        searches = try c.decodeIfPresent([String: Search].self, forKey: .searches)
        links = try? c.decodeIfPresent([String: LinkJob].self, forKey: .links)
        stoppedFlag = try c.decodeIfPresent(Bool.self, forKey: .stoppedFlag)
        animationTrack = try c.decodeIfPresent([String: TrackAnimation].self, forKey: .animationTrack)
        placedAt = try c.decodeIfPresent(Date.self, forKey: .placedAt)
        placedFinalFlag = try c.decodeIfPresent(Bool.self, forKey: .placedFinalFlag)
    }

    public func validate() throws {
        try Contract.require(schemaVersion == Self.schema, "This overlay run was saved by a newer CutGood.")
        try Contract.require(!segmentId.isEmpty, "The overlay run has no segment.")
    }
}

/// Reading and writing `overlay/<segmentId>/pipeline.json`.
public enum OverlayPipelineStore {
    public static let name = "pipeline.json"
    public static let byteLimit = 8 * 1024 * 1024

    public static func url(segmentId: String, in videoPackage: URL) -> URL {
        OverlayStore.folder(segmentId: segmentId, in: videoPackage).appendingPathComponent(name)
    }

    /// nil when there is none: an old-flow segment.
    public static func read(segmentId: String, in videoPackage: URL) throws -> OverlayPipelineState? {
        let url = url(segmentId: segmentId, in: videoPackage)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let data = try Data(contentsOf: url)
        try Contract.require(!data.isEmpty && data.count <= byteLimit, "The overlay run record is missing or too big.")
        let state = try VoiceoverStore.decoder().decode(OverlayPipelineState.self, from: data)
        try state.validate()
        try Contract.require(state.segmentId == segmentId, "This overlay run belongs to another segment.")
        return state
    }
}

/// The atomic, fsynced write `OverlayStore.write` uses, for the overlay folder's other files.
enum OverlayFiles {
    static func write(_ data: Data, name: String, segmentId: String, in videoPackage: URL, limit: Int) throws {
        try Contract.require(data.count <= limit, "\(name) would be too big.")
        let folder = OverlayStore.folder(segmentId: segmentId, in: videoPackage)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent(name)
        try data.write(to: url, options: .atomic)
        let file = try FileHandle(forWritingTo: url)
        defer { try? file.close() }
        try file.synchronize()
        let descriptor = Darwin.open(folder.path, O_RDONLY)
        guard descriptor >= 0 else { throw POSIXError(.EIO) }
        defer { Darwin.close(descriptor) }
        guard Darwin.fsync(descriptor) == 0 else { throw POSIXError(.EIO) }
    }
}

// MARK: - Beats FindGood gave up on, as a hunt's progress says them
