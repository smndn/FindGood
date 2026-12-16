import Foundation
import CutGoodCore

/// Gather's From the web page in plain words: where each CutGood segment really is (searched on this Mac
/// now, queued behind another, done…), how far the search this Mac is running has got, and each beat's
/// state grouped so it reads at a glance. Good Junk's overview says what it knows; this Mac knows what it
/// is actually working on, so a segment whose hunt Good Junk still counts as taken but nothing works on
/// reads as queued, never as "hunting". Pure: tested directly.
public enum GatherProgress {

    // MARK: Where a segment is

    public struct Status: Equatable, Sendable {
        public enum Kind: String, Sendable {
            /// This Mac is searching it now.
            case searching
            /// Another Mac is searching it.
            case elsewhere
            /// In line; searched after the segments ahead of it.
            case queued
            /// In line, but nothing will take it until something changes here (`Context.blocked`).
            case blocked
            /// Searched; a few clips wait for a site that asked FindGood to slow down.
            case held
            case paused
            /// CutGood has beats it hasn't sent yet.
            case unsent
            case done
            case notStarted
        }
        public var kind: Kind
        /// Short, for the list: "Searching now", "Queued · after Segment 1", "Done".
        public var title: String
        /// A sentence for the segment's page.
        public var detail: String
        public init(kind: Kind, title: String, detail: String) { self.kind = kind; self.title = title; self.detail = detail }
    }

    /// What this Mac knows that Good Junk doesn't.
    public struct Context: Equatable, Sendable {
        /// The name this Mac's worker goes by in Good Junk.
        public var thisMac: String?
        /// The segment this Mac is searching now.
        public var searching: String?
        /// Why this Mac won't take a hunt: "Take hunts from CutGood is off". Nil when it takes them.
        public var blocked: String?
        public init(thisMac: String? = nil, searching: String? = nil, blocked: String? = nil) {
            self.thisMac = thisMac; self.searching = searching; self.blocked = blocked
        }
    }

    /// Every segment's status, by segment id.
    public static func statuses(_ overview: GJHuntsOverview, context: Context) -> [String: Status] {
        struct Entry { var production: String; var segment: GJOverlaySegment; var order: Int }
        var entries: [Entry] = []
        for production in overview.productions {
            for segment in production.segments { entries.append(Entry(production: production.title, segment: segment, order: entries.count)) }
        }
        let byId = Dictionary(entries.map { ($0.segment.segment_id, $0) }, uniquingKeysWith: { a, _ in a })
        func name(_ entry: Entry, from production: String) -> String {
            entry.production == production ? entry.segment.title : "\(entry.production) · \(entry.segment.title)"
        }

        var result: [String: Status] = [:]
        var inLine: [Entry] = []
        for entry in entries {
            let segment = entry.segment
            let id = segment.segment_id
            if id == context.searching {
                result[id] = Status(kind: .searching, title: "Searching now", detail: "This Mac is searching for its footage now.")
                continue
            }
            switch segment.work.state {
            case "hunting":
                if let worker = segment.work.running?.worker_name, let me = context.thisMac, worker != me {
                    result[id] = Status(kind: .elsewhere, title: "Searching on \(worker)", detail: "\(worker) is searching for its footage now.")
                } else {
                    // Good Junk still holds it for this Mac (taken before a restart, say), but nothing here works on it.
                    inLine.append(entry)
                }
            case "queued": inLine.append(entry)
            case "waiting_for_later":
                result[id] = Status(kind: .held, title: "Done for now · a few clips later",
                                    detail: "Searched. A few clips wait for a site that asked FindGood to slow down; they come later on their own.")
            case "paused": result[id] = Status(kind: .paused, title: "Paused in CutGood", detail: "Hunting was paused in CutGood. Nothing is searched until it's resumed there.")
            case "needs_hunting":
                let n = segment.counts.needs_hunting
                result[id] = Status(kind: .unsent, title: n == 1 ? "1 beat not sent yet" : "\(n) beats not sent yet",
                                    detail: "CutGood hasn't sent \(n == 1 ? "this beat" : "these beats") to be searched yet.")
            case "done": result[id] = Status(kind: .done, title: "Done", detail: "Searched. What was found is in CutGood to pick from.")
            default: result[id] = Status(kind: .notStarted, title: "Not started", detail: "CutGood hasn't sent this segment to be searched yet.")
            }
        }

        // The line: what this Mac searches now first, then Good Junk's order (the one waiting longest first).
        inLine.sort { ($0.segment.work.position ?? Int.max, $0.order) < ($1.segment.work.position ?? Int.max, $1.order) }
        var ahead: Entry? = context.searching.flatMap { byId[$0] }
        for (index, entry) in inLine.enumerated() {
            let id = entry.segment.segment_id
            if let blocked = context.blocked {
                result[id] = Status(kind: .blocked, title: "Waiting · \(blocked.lowercasedFirst)",
                                    detail: "In line, but this Mac won't search it while \(blocked.lowercasedFirst).")
                continue
            }
            let place = (context.searching == nil ? 1 : 2) + index
            if let before = ahead {
                let other = name(before, from: entry.production)
                result[id] = Status(kind: .queued, title: "Queued · after \(other)",
                                    detail: "In line: \(GJOverlaySegment.ordinal(place)) to be searched, after \(other).")
            } else {
                result[id] = Status(kind: .queued, title: "Next", detail: "Next to be searched; it starts within a minute.")
            }
            ahead = entry
        }
        return result
    }

    // MARK: How many beats have what

    /// A segment's numbers in words, for its page and the list: "81 of 96 beats have options",
    /// "4 found nothing", "11 still to search", "8 skipped".
    public static func counts(_ segment: GJOverlaySegment) -> [String] {
        let c = segment.counts
        var parts: [String] = []
        if c.footage > 0 { parts.append("\(c.found) of \(c.footage) beats have options") }
        if c.short > 0 { parts.append("\(c.short) found nothing") }
        let left = c.hunting + c.queued + c.needs_hunting
        if left > 0, left < c.footage || c.found > 0 { parts.append("\(left) still to search") }
        if c.made_beats > 0 { parts.append("\(c.made_beats) made in CutGood") }
        if c.skipped > 0 { parts.append("\(c.skipped) skipped") }
        return parts
    }

    /// Why beats are worth a look in CutGood: "31 worth a look in CutGood: 27 with no exact match, 4 found nothing".
    public static func reviewLine(_ segment: GJOverlaySegment) -> String? {
        let n = segment.counts.to_review
        guard n > 0 else { return nil }
        let reasons = segment.reviewReasons
        return "\(n) worth a look in CutGood" + (reasons.isEmpty ? "" : ": " + reasons.joined(separator: ", "))
    }

    // MARK: The search running here

    public enum Stage: Equatable, Sendable {
        case starting, ownBroll, foundLibrary, web, downloading, checking, sending

        public var words: String {
            switch self {
            case .starting: "Starting"
            case .ownBroll: "Searching your B-roll"
            case .foundLibrary: "Searching the found library"
            case .web: "Searching the web"
            case .downloading: "Downloading clips"
            case .checking: "Checking clips"
            case .sending: "Sending options to CutGood"
            }
        }
        public var help: String {
            switch self {
            case .starting: "Reading the beats CutGood sent."
            case .ownBroll: "Looking through your own B-roll library for clips that fit each beat."
            case .foundLibrary: "Looking through clips downloaded for earlier videos (the Overlay library)."
            case .web: "Asking the finder to search news sites, archives and YouTube for the beats still short."
            case .downloading: "Downloading the videos the finder proposed."
            case .checking: "Watching downloaded clips against their beats to see if they really fit."
            case .sending: "Sending what was found to CutGood."
            }
        }
    }

    /// Where the search is, from its notes (newest last): the stage, and the beats the web search is on
    /// ("B088–B092"). Only notes since the hunt was taken count. Notes that say nothing of where the
    /// search is are passed over (`aside`): the options it sends every couple of minutes while it goes
    /// on, and the held lane's work for other hunts.
    public static func stage(_ notes: [String]) -> (stage: Stage, beats: String?) {
        var stage: Stage?
        var beats: String?
        for note in notes.reversed() {
            if note.hasPrefix("Took ") || note.hasPrefix("Hunting ") { break }
            if aside(note) { continue }
            if beats == nil, note.hasPrefix("Searching for "), note.hasSuffix("…") {
                beats = String(note.dropFirst("Searching for ".count).dropLast())
            }
            if stage == nil {
                if note.hasPrefix("Sent ") && note.contains("to CutGood") { stage = .sending }
                else if note.hasPrefix("Searching for ") { stage = .web }
                else if note.hasPrefix("Fetching ") { stage = .downloading }
                else if note.hasPrefix("Checking ") && note.contains("already in the Overlay library") { stage = .foundLibrary }
                else if note.hasPrefix("Checking ") || note.hasPrefix("Picking up ") { stage = .checking }
                else if note.contains("B-roll of your own") { stage = .foundLibrary }
            }
            if stage != nil && beats != nil { break }
        }
        let found = stage ?? .ownBroll
        return (found, [.web, .downloading, .checking].contains(found) ? beats : nil)
    }

    /// A note beside the search, not a step of it: "Sent 4 more options to CutGood." (sent while it goes
    /// on, for no beats in particular), the held lane's "Waiting clips for …: …" for hunts held open, and the urgent
    /// lane's "Find for CutGood: …" for a find worked beside the hunt.
    public static func aside(_ note: String) -> Bool {
        note.hasPrefix(GoodJunkWorker.heldNotePrefix) || note.hasPrefix(GoodJunkWorker.urgentNotePrefix)
            || (note.hasPrefix("Sent ") && note.contains(" more option"))
    }

    /// The beat ids in a label: "B088–B092" is B088 to B092, "B007" just that one.
    public static func beatIds(_ label: String, among ids: [String]) -> [String] {
        let ends = label.components(separatedBy: "–").map { $0.trimmingCharacters(in: .whitespaces) }
        guard let first = ends.first, let start = ids.firstIndex(of: first) else { return [] }
        guard ends.count == 2, let end = ids.firstIndex(of: ends[1]), end >= start else { return [first] }
        return Array(ids[start...end])
    }

    /// "47 min", "1 h 5 min", "under a minute".
    public static func duration(_ seconds: TimeInterval) -> String {
        let minutes = Int((seconds / 60).rounded())
        if minutes < 1 { return "under a minute" }
        if minutes < 60 { return "\(minutes) min" }
        return minutes % 60 == 0 ? "\(minutes / 60) h" : "\(minutes / 60) h \(minutes % 60) min"
    }

    /// "Running 47 min · about 4 min left", the estimate from the time per beat so far; none until three
    /// beats are done, as it would mean nothing. `started` is when the hunt was first taken, so a relaunch
    /// doesn't start the clock again; `claims` above one says how often it was taken: "taken 3 times".
    public static func timing(started: Date, now: Date = Date(), done: Int, total: Int, claims: Int = 1) -> String {
        let elapsed = max(0, now.timeIntervalSince(started))
        var line = "Running \(duration(elapsed))"
        if done >= 3, done < total {
            line += " · about \(duration(elapsed / Double(done) * Double(total - done))) left"
        }
        if claims > 1 { line += " · taken \(claims) times" }
        return line
    }

    /// When the hunt was first taken (`first_claimed_at`), else last taken (`claimed_at`), else `now`.
    public static func started(_ hunt: GJHunt, now: Date = Date()) -> Date {
        date(hunt.first_claimed_at) ?? date(hunt.claimed_at) ?? now
    }

    /// Good Junk's timestamps ("2026-10-07T01:02:03.456Z"), with or without the fraction.
    public static func date(_ text: String?) -> Date? {
        guard let text, !text.isEmpty else { return nil }
        let precise = ISO8601DateFormatter()
        precise.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return precise.date(from: text) ?? ISO8601DateFormatter().date(from: text)
    }

    /// How long a search may go without another beat getting its options before Gather says so.
    public static let stallAfter: TimeInterval = 15 * 60

    /// "No progress for 22 min" once no beat has got its options for `stallAfter`; nil before.
    public static func stalled(since lastProgress: Date, now: Date = Date()) -> String? {
        let quiet = now.timeIntervalSince(lastProgress)
        return quiet >= stallAfter ? "No progress for \(duration(quiet))" : nil
    }

    /// Where a segment's beats with options got them: each beat counted once, by the first place it has
    /// any from (your B-roll, then the found library, then the web); `earlier` for options this Mac only
    /// knows Good Junk has (sent by an earlier search, or another Mac).
    public struct Sources: Equatable, Sendable {
        public var own = 0, found = 0, web = 0, earlier = 0, none = 0
        public init(own: Int = 0, found: Int = 0, web: Int = 0, earlier: Int = 0, none: Int = 0) {
            self.own = own; self.found = found; self.web = web; self.earlier = earlier; self.none = none
        }

        /// "Where they came from: 31 from your B-roll, 12 from the found library, 9 from the web".
        public var words: String {
            var parts: [String] = []
            if own > 0 { parts.append("\(own) from your B-roll") }
            if found > 0 { parts.append("\(found) from the found library") }
            if web > 0 { parts.append("\(web) from the web") }
            if earlier > 0 { parts.append("\(earlier) from earlier searches") }
            return parts.isEmpty ? "" : "Where they came from: " + parts.joined(separator: ", ")
        }
    }

    /// `withOptions`: the beats Good Junk says have options; `without`: how many footage beats have none yet.
    public static func sources(withOptions beats: [String], without: Int, project: FindProject?, own: [String: Int]) -> Sources {
        var sources = Sources(none: without)
        for beat in beats {
            let options = project?.options(for: beat) ?? []
            if (own[beat] ?? 0) > 0 { sources.own += 1 }
            else if options.contains(where: { $0.candidate.fromLibrary == true }) { sources.found += 1 }
            else if !options.isEmpty { sources.web += 1 }
            else { sources.earlier += 1 }
        }
        return sources
    }

    /// One beat's options by where they came from, for its row: "2 from the found library, 1 from the web".
    public static func optionSources(_ beat: String, project: FindProject?, own: Int) -> String? {
        let options = project?.options(for: beat) ?? []
        let found = options.filter { $0.candidate.fromLibrary == true }.count
        let web = options.count - found
        let parts = [own > 0 ? "\(own) your B-roll" : nil, found > 0 ? "\(found) found library" : nil, web > 0 ? "\(web) web" : nil].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    // MARK: The beats, grouped

    public enum Group: String, CaseIterable, Sendable {
        case now, upNext, waiting, nothing, options, made, skipped

        public var title: String {
            switch self {
            case .now: "Searching now"
            case .upNext: "Still to search in this run"
            case .waiting: "Waiting to be searched"
            case .nothing: "Found nothing yet"
            case .options: "Have options"
            case .made: "Made in CutGood"
            case .skipped: "Skipped · nothing to show"
            }
        }
    }

    /// The segment's beats in groups, script order within each, empty groups left out. `now`: the beats the
    /// search here is on; a segment not being searched (`searched` false) has none being searched.
    public static func groups(_ beats: [GJOverlayBeat], searched: Bool, now: Set<String> = []) -> [(group: Group, beats: [GJOverlayBeat])] {
        var grouped: [Group: [GJOverlayBeat]] = [:]
        for beat in beats {
            let group: Group
            switch beat.state {
            case "hunting":
                group = !searched ? .waiting : now.isEmpty ? .now : now.contains(beat.id) ? .now : .upNext
            case "queued", "needs_hunting": group = .waiting
            case "short": group = .nothing
            case "has_options", "chosen": group = .options
            case "made", "making", "to_make", "made_failed": group = .made
            case "skipped": group = .skipped
            default: group = .waiting
            }
            grouped[group, default: []].append(beat)
        }
        return Group.allCases.compactMap { group in grouped[group].map { (group, $0) } }
    }

    /// A beat's state in words, for its row.
    public static func beatWords(_ beat: GJOverlayBeat, group: Group) -> String {
        let n = beat.options ?? 0
        switch beat.state {
        case "has_options": return n == 1 ? "1 option" : "\(n) options"
        case "chosen": return "Picked in CutGood"
        case "short": return "Found nothing"
        case "made": return "Made"
        case "making": return "Being made"
        case "to_make": return "To make in CutGood"
        case "made_failed": return "Animation failed"
        case "skipped": return "Nothing to show"
        default:
            switch group {
            case .now: return "Searching now"
            case .upNext: return "Still to search"
            default: return "Waiting"
            }
        }
    }
}

extension String {
    public var lowercasedFirst: String { prefix(1).lowercased() + dropFirst() }
}

// MARK: - A segment's project when CutGood sends its beats again

extension GoodJunkWorker {
    public enum SheetChange: Equatable, Sendable {
        /// The hunt's beats join the segment's beats so far (a top-up, a Search Again, a few edited beats).
        case merge
        /// The hunt carries a fresh set of beats for the segment (Start Again, Make the Beats Again, a
        /// newer script): the old beats go, so they don't pile up under the new ones.
        case replace
    }

    /// Whether a hunt's beats replace the segment's beats so far: a newer segment version, or a big set of
    /// beats under the same ids with other words (beats made again). A handful of beats, or beats under
    /// ids the segment hasn't had (beats added), always merge.
    public static func sheetChange(_ existing: BeatSheet?, with job: BeatSheet) -> SheetChange {
        guard let existing, !existing.beats.isEmpty else { return .merge }
        if let was = existing.source?.segmentVersion, let now = job.source?.segmentVersion, now > was { return .replace }
        let old = Dictionary(existing.beats.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let shared = job.beats.filter { old[$0.id] != nil }
        let huntable = max(1, existing.beats.filter { !$0.skip }.count)
        guard shared.count >= 3, shared.count * 2 >= huntable else { return .merge }
        let same = shared.filter { sameWords($0, old[$0.id]!) }.count
        return same * 4 < shared.count ? .replace : .merge
    }

    static func sameWords(_ a: Beat, _ b: Beat) -> Bool {
        let tidy = { (s: String) in s.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).joined(separator: " ") }
        return tidy(a.words) == tidy(b.words)
    }

    /// The segment's project with a hunt's beats: merged or replaced (`sheetChange`). What was found for a
    /// beat that is gone or now says something else is let go from the project (the clips stay in the
    /// library, where the found-library search can offer them again); the rest is kept.
    public static func taking(_ job: BeatSheet, into project: FindProject) -> (project: FindProject, change: SheetChange) {
        var project = project
        let change = sheetChange(project.sheet, with: job)
        let before = Dictionary((project.sheet?.beats ?? []).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        project.sheet = change == .replace ? job : mergedSheet(project.sheet, with: job)
        let after = Dictionary((project.sheet?.beats ?? []).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let stale = Set(before.keys.filter { id in after[id].map { !(sameWords($0, before[id]!) && $0.see == before[id]!.see) } ?? true })
        guard !stale.isEmpty else { return (project, change) }
        project.candidates = project.candidates.compactMap { candidate in
            var candidate = candidate
            candidate.beats.removeAll { stale.contains($0) }
            candidate.matches.removeAll { stale.contains($0.beat) }
            return candidate.beats.isEmpty ? nil : candidate
        }
        for id in stale { project.tried[id] = nil }
        return (project, change)
    }
}
