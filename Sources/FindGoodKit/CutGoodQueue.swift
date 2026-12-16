import Foundation
import CutGoodCore

/// Gather's "From CutGood" list (docs/OVERLAY_PROGRESS.md): every segment of each production this person
/// hunts for, in queue order, with the line CutGood shows for it too ("Hunting now · 44 of 86 beats",
/// "Next", "Waiting · 3rd in line", "Done · 86 of 86", "Paused from CutGood", "Not started"), from Good
/// Junk's overview (`GET /v1/hunts/overview`). Selecting one shows the whole segment's beats, each with its
/// state over every hunt. Pure: tested directly.
public enum CutGoodQueue {
    public struct Row: Identifiable, Equatable, Sendable {
        public var id: String { segmentId }
        public var productionId: String
        public var productionTitle: String
        public var segmentId: String
        public var title: String
        public var line: String
        /// hunting | next | waiting | done | paused | idle: how the row is drawn.
        public var tone: Tone
        /// Footage beats with options, of all footage beats, for the bar.
        public var found: Int
        public var footage: Int
        public var toReview: Int
        /// The Find project this Mac keeps for it.
        public var projectId: String

        public enum Tone: String, Sendable { case hunting, next, waiting, done, paused, idle }
    }

    /// One section per production, in the overview's order (work in line first), segments in queue order.
    public static func sections(_ overview: GJHuntsOverview) -> [(title: String, rows: [Row])] {
        overview.productions.map { production in
            (production.title, production.segments.map { row($0, production: production) })
        }
    }

    public static func row(_ segment: GJOverlaySegment, production: GJHuntsOverview.Production) -> Row {
        let tone: Row.Tone
        switch segment.work.state {
        case "hunting": tone = .hunting
        case "queued": tone = segment.work.position == 1 ? .next : .waiting
        case "waiting_for_later": tone = .hunting
        case "done": tone = .done
        case "paused": tone = .paused
        default: tone = .idle
        }
        return Row(productionId: production.id, productionTitle: production.title, segmentId: segment.segment_id, title: segment.title,
                   line: segment.queueLine(), tone: tone, found: segment.counts.found, footage: segment.counts.footage,
                   toReview: segment.counts.to_review,
                   projectId: GoodJunkWorker.projectId(productionId: production.id, segmentId: segment.segment_id))
    }

    /// The segment's three numbers in words: "54% hunted · 36% ready · 16 to review".
    public static func summary(_ segment: GJOverlaySegment) -> String {
        var parts: [String] = []
        if let hunted = segment.percent?.hunted { parts.append("\(hunted)% hunted") }
        if let ready = segment.percent?.ready { parts.append("\(ready)% ready") }
        let review = segment.counts.to_review
        if review > 0 { parts.append("\(review) to review") }
        if let beats = segment.sheet?.beats { parts.insert(beats == 1 ? "1 beat" : "\(beats) beats", at: 0) }
        return parts.joined(separator: " · ")
    }

    /// A beat's state in words, for the whole-segment view.
    public static func stateWords(_ beat: GJOverlayBeat) -> String {
        let n = beat.options ?? 0
        switch beat.state {
        case "has_options": return n == 1 ? "1 option" : "\(n) options"
        case "hunting": return "Hunting"
        case "queued": return "In line"
        case "short": return "Found nothing"
        case "chosen": return "Chosen in CutGood"
        case "made": return "Made"
        case "made_failed": return "Animation failed"
        case "making": return "Being made"
        case "to_make": return "To make in CutGood"
        case "skipped": return "Nothing to show"
        case "needs_hunting": return "Not sent yet"
        default: return beat.state
        }
    }

    /// Why a beat needs a look, in words.
    public static func flagWords(_ flag: String) -> String {
        switch flag {
        case "no_exact": return "no exact match"
        case "creator": return "creator’s clip"
        case "short": return "found nothing"
        case "made_failed": return "animation failed"
        case "withdrawn": return "pick withdrawn"
        default: return flag
        }
    }
}

extension GoodJunkWorker {
    /// A segment's Find project after another hunt: its beats so far, with the hunt's beats added and a beat
    /// in both taken from the hunt (the newest), in script order. A hunt no longer replaces the project's
    /// beats with only its own (a 6-beat top-up left a full segment showing 6 beats).
    public static func mergedSheet(_ existing: BeatSheet?, with job: BeatSheet) -> BeatSheet {
        guard let existing else { return job }
        var merged = job
        var byId = Dictionary(existing.beats.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var order = existing.beats.map(\.id)
        for beat in job.beats {
            if byId[beat.id] == nil { order.append(beat.id) }
            byId[beat.id] = beat
        }
        let seen = Dictionary(order.enumerated().map { ($0.element, $0.offset) }, uniquingKeysWith: { a, _ in a })
        merged.beats = order.compactMap { byId[$0] }.sorted { ($0.line, seen[$0.id] ?? 0) < ($1.line, seen[$1.id] ?? 0) }
        var people = existing.people
        for person in job.people where !people.contains(where: { $0.id == person.id }) { people.append(person) }
        merged.people = people
        merged.languages = Array(NSOrderedSet(array: existing.languages + job.languages)) as? [String] ?? job.languages
        return merged
    }
}
