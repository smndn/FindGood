import Foundation

// Overlay progress (docs/OVERLAY_PROGRESS.md; GoodJunk repo docs/contracts/goodjunk.overlay.v1.md): one
// picture of every segment's overlay for CutGood, FindGood and Good Junk. Good Junk keeps each segment's
// whole beat sheet and works out every beat's state over every hunt of the segment; CutGood and FindGood
// show its numbers in the same words (`GJOverlaySegment.queueLine`). `OverlayProgress.compute` is the
// same working-out as Good Junk's `segmentProgress`, checked against the same fixture, so CutGood says
// the same when it works offline or against a Good Junk without these calls.

// MARK: - The contract's answers

/// Every count of a segment's overlay. Missing keys read as 0, so a newer Good Junk never fails to read.
public struct GJOverlayCounts: Codable, Sendable, Equatable, Hashable {
    public var beats = 0, skipped = 0, footage = 0, made_beats = 0, needing = 0
    public var needs_hunting = 0, queued = 0, hunting = 0, has_options = 0, short = 0, chosen = 0
    public var made = 0, made_failed = 0, making = 0, to_make = 0
    /// Footage beats with options, or chosen.
    public var found = 0
    public var hunted = 0, ready = 0, reviewed = 0, to_review = 0
    /// Beats to review by why: `no_exact`, `creator`, `short`, `made_failed`, `withdrawn`.
    public var flags: [String: Int] = [:]

    public init() {}

    private enum CodingKeys: String, CodingKey {
        case beats, skipped, footage, made_beats, needing, needs_hunting, queued, hunting, has_options, short, chosen
        case made, made_failed, making, to_make, found, hunted, ready, reviewed, to_review, flags
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func n(_ key: CodingKeys) -> Int { (try? c.decodeIfPresent(Int.self, forKey: key)) ?? 0 }
        beats = n(.beats); skipped = n(.skipped); footage = n(.footage); made_beats = n(.made_beats); needing = n(.needing)
        needs_hunting = n(.needs_hunting); queued = n(.queued); hunting = n(.hunting); has_options = n(.has_options); short = n(.short)
        chosen = n(.chosen); made = n(.made); made_failed = n(.made_failed); making = n(.making); to_make = n(.to_make)
        found = n(.found); hunted = n(.hunted); ready = n(.ready); reviewed = n(.reviewed); to_review = n(.to_review)
        flags = (try? c.decodeIfPresent([String: Int].self, forKey: .flags)) ?? [:]
    }
}

public struct GJOverlayPercent: Codable, Sendable, Equatable, Hashable {
    public var hunted: Int?
    public var ready: Int?
    public var reviewed: Int?
    public init(hunted: Int? = nil, ready: Int? = nil, reviewed: Int? = nil) { self.hunted = hunted; self.ready = ready; self.reviewed = reviewed }
}

/// Where a segment's hunting is.
public struct GJOverlayWork: Codable, Sendable, Equatable, Hashable {
    public struct Running: Codable, Sendable, Equatable, Hashable {
        public var hunt_id: String
        public var worker_id: String?
        public var worker_name: String?
        public var stage: String?
        public var beats_done: Int?
        public var beats_total: Int?
        public var note: String?
        public init(hunt_id: String, worker_id: String? = nil, worker_name: String? = nil, stage: String? = nil, beats_done: Int? = nil,
                    beats_total: Int? = nil, note: String? = nil) {
            self.hunt_id = hunt_id; self.worker_id = worker_id; self.worker_name = worker_name; self.stage = stage
            self.beats_done = beats_done; self.beats_total = beats_total; self.note = note
        }
    }
    /// not_started | needs_hunting | queued | hunting | waiting_for_later | paused | done
    public var state: String
    /// In the queue of the person who queued it: 0 being hunted now, 1 next; nil when nothing waits.
    public var position: Int?
    public var queued_behind: Bool?
    public var running: Running?
    public var open_hunts: Int?
    public var queued_hunts: Int?
    public var last_error: String?
    public init(state: String, position: Int? = nil, queued_behind: Bool? = nil, running: Running? = nil, open_hunts: Int? = nil,
                queued_hunts: Int? = nil, last_error: String? = nil) {
        self.state = state; self.position = position; self.queued_behind = queued_behind; self.running = running
        self.open_hunts = open_hunts; self.queued_hunts = queued_hunts; self.last_error = last_error
    }
}

public struct GJOverlaySheetInfo: Codable, Sendable, Equatable, Hashable {
    public var version: Int
    public var beats: Int
    public var device: String?
    public var updated_at: String?
    /// Made from the segment's hunts: its CutGood hasn't sent a sheet (CutGood 0.6.0).
    public var from_hunts: Bool?
    public init(version: Int, beats: Int, device: String? = nil, updated_at: String? = nil, from_hunts: Bool? = nil) {
        self.version = version; self.beats = beats; self.device = device; self.updated_at = updated_at; self.from_hunts = from_hunts
    }
}

/// One beat as Good Junk worked it out.
public struct GJOverlayBeat: Codable, Sendable, Equatable, Hashable, Identifiable {
    public var id: String
    public var line: Int?
    public var words: String?
    public var see: String?
    public var want: String?
    /// needs_hunting | queued | hunting | has_options | short | chosen | made | made_failed | making | to_make | skipped
    public var state: String
    public var options: Int?
    public var best_fit: String?
    public var flags: [String]?
    public var reviewed: Bool?
    public init(id: String, line: Int? = nil, words: String? = nil, see: String? = nil, want: String? = nil, state: String, options: Int? = nil,
                best_fit: String? = nil, flags: [String]? = nil, reviewed: Bool? = nil) {
        self.id = id; self.line = line; self.words = words; self.see = see; self.want = want; self.state = state; self.options = options
        self.best_fit = best_fit; self.flags = flags; self.reviewed = reviewed
    }
}

/// One segment's overlay: its sheet, counts, percentages, where its work is.
public struct GJOverlaySegment: Codable, Sendable, Equatable, Hashable, Identifiable {
    public struct Hunts: Codable, Sendable, Equatable, Hashable {
        public var total: Int?, open: Int?, done: Int?, cancelled: Int?, failed: Int?
    }
    public var segment_id: String
    public var title: String
    public var order: Int?
    public var status: String?
    public var sheet: GJOverlaySheetInfo?
    public var paused: Bool?
    public var counts: GJOverlayCounts
    public var percent: GJOverlayPercent?
    public var work: GJOverlayWork
    public var hunts: Hunts?
    public var last_activity: String?
    public var first_to_review: String?
    public var beats: [GJOverlayBeat]?
    public var id: String { segment_id }

    public init(segment_id: String, title: String, order: Int? = nil, status: String? = nil, sheet: GJOverlaySheetInfo? = nil, paused: Bool? = nil,
                counts: GJOverlayCounts, percent: GJOverlayPercent? = nil, work: GJOverlayWork, hunts: Hunts? = nil, last_activity: String? = nil,
                first_to_review: String? = nil, beats: [GJOverlayBeat]? = nil) {
        self.segment_id = segment_id; self.title = title; self.order = order; self.status = status; self.sheet = sheet; self.paused = paused
        self.counts = counts; self.percent = percent; self.work = work; self.hunts = hunts; self.last_activity = last_activity
        self.first_to_review = first_to_review; self.beats = beats
    }
}

/// FindGood's view: every production it hunts for, each with all its segments in queue order.
public struct GJHuntsOverview: Codable, Sendable, Equatable {
    public struct Production: Codable, Sendable, Equatable, Identifiable {
        public var id: String
        public var title: String
        public var segments: [GJOverlaySegment]
        public init(id: String, title: String, segments: [GJOverlaySegment]) { self.id = id; self.title = title; self.segments = segments }
    }
    public var contract: String?
    public var productions: [Production]
    public init(contract: String? = "goodjunk.overlay.v1", productions: [Production]) { self.contract = contract; self.productions = productions }
}

// MARK: - The same words everywhere

extension GJOverlaySegment {
    /// FindGood's line and CutGood's: "Hunting now · 44 of 86 beats", "Next", "Waiting · 3rd in line",
    /// "Done · 86 of 86", "Paused from CutGood", "Not started". `worker` names the Mac hunting it
    /// ("Hunting on Simon's Mac Studio · 44 of 86 beats"), for CutGood.
    public func queueLine(worker: Bool = false) -> String {
        let of = "\(counts.found) of \(counts.footage)"
        switch work.state {
        case "hunting":
            let place = worker ? work.running?.worker_name.map { "Hunting on \($0)" } ?? "Hunting now" : "Hunting now"
            return counts.footage > 0 ? "\(place) · \(of) beats" : place
        case "queued":
            guard let position = work.position, position > 0 else { return "Waiting" }
            return position == 1 ? "Next" : "Waiting · \(Self.ordinal(position)) in line"
        case "waiting_for_later": return "More clips later · \(of)"
        case "paused": return "Paused from CutGood"
        case "needs_hunting": return counts.needs_hunting == 1 ? "1 beat not sent yet" : "\(counts.needs_hunting) beats not sent yet"
        case "done": return counts.footage > 0 ? "Done · \(of)" : "Done"
        case "not_started": return "Not started"
        default: return work.state
        }
    }

    /// "2nd", "3rd", "11th", "22nd".
    public static func ordinal(_ n: Int) -> String {
        let tens = n % 100, ones = n % 10
        let suffix = (11...13).contains(tens) ? "th" : ones == 1 ? "st" : ones == 2 ? "nd" : ones == 3 ? "rd" : "th"
        return "\(n)\(suffix)"
    }

    /// Why beats need a look, in words: "4 with no exact match, 2 found nothing".
    public var reviewReasons: [String] {
        let f = counts.flags
        func say(_ key: String, _ one: String, _ many: String) -> String? {
            guard let n = f[key], n > 0 else { return nil }
            return n == 1 ? "1 \(one)" : "\(n) \(many)"
        }
        return [say("no_exact", "with no exact match", "with no exact match"), say("short", "found nothing", "found nothing"),
                say("creator", "creator’s clip", "creator’s clips"), say("made_failed", "animation failed", "animations failed"),
                say("withdrawn", "pick withdrawn", "picks withdrawn")].compactMap { $0 }
    }
}

// MARK: - The working-out

// MARK: - CutGood's overlay as the working-out reads it

// MARK: - The calls

extension GoodJunkClient {
    /// FindGood's view: every production this person hunts for, with all its segments in queue order.
    public func huntsOverview(beats: Bool = false) async throws -> GJHuntsOverview {
        try await request("GET", "/v1/hunts/overview", query: beats ? [URLQueryItem(name: "beats", value: "1")] : [])
    }
}
