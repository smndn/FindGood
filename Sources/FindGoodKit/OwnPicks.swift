import Foundation
import CutGoodCore

/// Your own B-roll for each beat, picked by the AI from what the library already knows about each
/// clip, rather than trusting keyword hits. The free search shortlists (`FindRun.ownFootage`, about
/// twenty clips a beat, the airline filter included); then one text-only request (a few, when the
/// hunt is large) reads each beat against its shortlist, from the clips' descriptions, shot lists
/// and facts, and picks up to three a beat: how well each fits and the moment to take. No contact
/// sheets are sent, so it is cheap. When the AI can't answer, the keyword hits stand, unchecked.
public enum OwnPicks {
    /// Candidates a beat is shortlisted with.
    public static let shortlistSize = 20
    /// Picks a beat gets at most.
    public static let perBeat = 3
    /// Prompt characters a request carries at most, before the beats are split across requests
    /// (about 4 characters a token: some 20,000 tokens).
    public static let budget = 80_000

    /// A beat and the clips the free search shortlisted for it, best first.
    public struct Shortlist: Sendable {
        public var beat: Beat
        public var hits: [SearchHit]
        /// v8: the reading whose search found each clip, by record id (`FindRun.readingFootage`); empty without readings.
        public var readings: [String: Beat.Reading.Kind]
        public init(beat: Beat, hits: [SearchHit], readings: [String: Beat.Reading.Kind] = [:]) {
            self.beat = beat; self.hits = hits; self.readings = readings
        }
    }

    /// One pick: a clip for a beat, how well it fits, the moment to take, and why.
    public struct Pick: Equatable, Sendable {
        public var beat: String
        public var clip: String
        public var fit: Candidate.Fit
        public var start: Double?
        public var end: Double?
        public var why: String
        /// v8: the beat's reading it shows (the AI's word, else the reading whose search found it).
        public var reading: Beat.Reading.Kind? = nil
    }

    /// Picks by beat, for the beats the AI answered (an empty list: nothing on the shortlist fits).
    public typealias Reply = [String: [Pick]]

    /// Runs one request, returning the reply, what it used, and the model that answered.
    public typealias Ask = @Sendable (CodexTask<Reply>) async throws -> (Reply, AIClient.Usage, String)

    public struct Outcome: Sendable {
        /// Picks by beat, for every beat the AI answered.
        public var picks: Reply = [:]
        /// Beats the AI didn't answer (unavailable, over its limit, a reply that wouldn't parse):
        /// their keyword hits stand.
        public var unanswered: Set<String> = []
        public var requests = 0
        public var tokens: Int?
        public var costUSD: Double?
        public var model: String?
        /// Why requests failed, for the log.
        public var problems: [String] = []
    }

    // MARK: Shortlist

    /// The free search, widened: up to `size` clips for each huntable beat.
    /// `beats`: these (a made beat's footage fallback among them) instead of the sheet's huntable ones.
    public static func shortlist(_ sheet: BeatSheet, beats: [Beat]? = nil, catalog: SearchCatalog, records: [ClipRecord], size: Int = shortlistSize) -> [Shortlist] {
        let airlines = OwnFootage.airlines(records)
        return (beats ?? sheet.huntable).compactMap { beat in
            // A beat with readings: each reading searched in turn, narrowest first (`HuntReadings`).
            let search = FindRun.readingFootage(for: beat, sheet: sheet, catalog: catalog, records: records, limit: size, airlines: airlines)
            return search.hits.isEmpty ? nil : Shortlist(beat: beat, hits: search.hits, readings: search.readings)
        }
    }

    // MARK: Picking

    /// Asks for picks, a batch of beats a request, at most `concurrency` at once. Never throws but
    /// for cancellation: what fails is left unanswered.
    /// `started` is told each batch's beat ids as its request goes out.
    /// `found`: the clips are the found library's (the Overlay library's, downloaded for earlier
    /// videos), not your own B-roll; the prompt says so.
    public static func pick(_ lists: [Shortlist], sheet: BeatSheet, brief: Brief, budget: Int = budget, concurrency: Int = 2, found: Bool = false,
                            started: @escaping @Sendable ([String]) async -> Void = { _ in },
                            ask: @escaping Ask) async throws -> Outcome {
        var outcome = Outcome()
        let groups = batches(lists, sheet: sheet, budget: budget)
        let limit = Limiter(concurrency)
        typealias Answer = (beats: [String], result: Result<(Reply, AIClient.Usage, String), Error>)
        let answers = try await withThrowingTaskGroup(of: Answer.self) { group in
            for batch in groups {
                group.addTask {
                    let ids = batch.map(\.beat.id)
                    do {
                        return (ids, .success(try await limit.with {
                            await started(ids)
                            return try await ask(task(batch, sheet: sheet, brief: brief, found: found))
                        }))
                    } catch is CancellationError {
                        throw CancellationError()
                    } catch {
                        return (ids, .failure(error))
                    }
                }
            }
            var answers: [Answer] = []
            for try await answer in group { answers.append(answer) }
            return answers
        }
        for answer in answers {
            outcome.requests += 1
            switch answer.result {
            case .success(let (reply, usage, model)):
                for beat in answer.beats {
                    if let picks = reply[beat] { outcome.picks[beat] = picks } else { outcome.unanswered.insert(beat) }
                }
                if let tokens = usage.tokens { outcome.tokens = (outcome.tokens ?? 0) + tokens }
                if let cost = usage.costUSD { outcome.costUSD = (outcome.costUSD ?? 0) + cost }
                outcome.model = model
            case .failure(let error):
                outcome.unanswered.formUnion(answer.beats)
                let reason: String
                switch error {
                case PipelineStop.rateLimited(let detail): reason = "usage limit (\(detail))"
                default: reason = error.localizedDescription
                }
                outcome.problems.append(reason)
            }
        }
        return outcome
    }

    /// Beats in order, split so each request's prompt stays under `budget` characters. A clip
    /// shortlisted for several beats of one request is described once. A beat is never split.
    static func batches(_ lists: [Shortlist], sheet: BeatSheet, budget: Int) -> [[Shortlist]] {
        var groups: [[Shortlist]] = [], current: [Shortlist] = [], size = 0, described = Set<String>()
        for list in lists {
            let beatSize = beatText(list.beat, sheet: sheet).count + list.hits.count * 6
            let clipSize = list.hits.filter { !described.contains($0.record.id) }.map { clipText($0.record, alias: "c00").count + 1 }.reduce(0, +)
            if !current.isEmpty, size + beatSize + clipSize > budget {
                groups.append(current)
                current = []; size = 0; described = []
            }
            let fresh = list.hits.filter { !described.contains($0.record.id) }
            size += beatText(list.beat, sheet: sheet).count + list.hits.count * 6
                + fresh.map { clipText($0.record, alias: "c00").count + 1 }.reduce(0, +)
            for hit in fresh { described.insert(hit.record.id) }
            current.append(list)
        }
        if !current.isEmpty { groups.append(current) }
        return groups
    }

    // MARK: The request

    /// Short names for a request's clips (`c1`, `c2`…), in the order they first appear: cheaper and
    /// harder to mangle than the fingerprints.
    static func aliases(_ batch: [Shortlist]) -> (byAlias: [String: ClipRecord], alias: [String: String]) {
        var byAlias: [String: ClipRecord] = [:], alias: [String: String] = [:]
        for hit in batch.flatMap(\.hits) where alias[hit.record.id] == nil {
            let name = "c\(alias.count + 1)"
            alias[hit.record.id] = name
            byAlias[name] = hit.record
        }
        return (byAlias, alias)
    }

    public static func task(_ batch: [Shortlist], sheet: BeatSheet, brief: Brief, found: Bool = false) -> CodexTask<Reply> {
        let (byAlias, alias) = aliases(batch)
        let allowed = Dictionary(batch.map { list in
            (list.beat.id, Dictionary(list.hits.compactMap { hit in alias[hit.record.id].map { ($0, hit.record) } }, uniquingKeysWith: { a, _ in a }))
        }, uniquingKeysWith: { a, _ in a })
        let beats = batch.map(\.beat)
        return CodexTask(prompt: prompt(batch, sheet: sheet, brief: brief, found: found), schema: schema) { text in
            try parse(text, allowed: allowed, byAlias: byAlias, beats: beats, sheet: sheet,
                      searched: Dictionary(batch.map { ($0.beat.id, $0.readings) }, uniquingKeysWith: { a, _ in a }))
        }.job(.ownPicks)
    }

    static let schema = """
    {"type":"object","required":["beats"],"properties":{"beats":{"type":"array","items":{"type":"object","required":["beat_id","picks"],\
    "properties":{"beat_id":{"type":"string"},"picks":{"type":"array","items":{"type":"object","required":["clip","fit","start_s","end_s","why"],\
    "properties":{"clip":{"type":"string"},"fit":{"enum":["exact","close","loose"]},"start_s":{"type":"number"},"end_s":{"type":"number"},\
    "why":{"type":"string"},"reading":{"enum":["literal","broader","context"]}}}}}}}}}
    """

    static func prompt(_ batch: [Shortlist], sheet: BeatSheet, brief: Brief, found: Bool = false) -> String {
        let (_, alias) = aliases(batch)
        var described = Set<String>(), clips: [String] = []
        for hit in batch.flatMap(\.hits) where described.insert(hit.record.id).inserted {
            clips.append(clipText(hit.record, alias: alias[hit.record.id]!))
        }
        let beats = batch.map { list in
            beatText(list.beat, sheet: sheet) + "\n  candidates: " + list.hits.compactMap { alias[$0.record.id] }.joined(separator: ", ")
        }
        let readings = batch.contains { !HuntReadings.footage($0.beat).isEmpty } ? "\n" + readingsRule : ""
        let rules = PromptBook.text(PromptParts.ownPicksRules, [
            "choosing": found ? "footage already in the creator's found library" : "the creator's own B-roll",
            "library": found ? "the found library (footage downloaded for earlier videos)" : "the creator's own B-roll library",
            "perBeat": "\(perBeat)",
        ])
        return """
        \(rules)\(readings)
        Answer every beat, with an empty list of picks when nothing fits. Use the clip names given (c1, c2…).

        Project brief:
        \(brief.text)

        \(ContextLine.header(sheet, beats: batch.map(\.beat)))The beats:
        \(beats.joined(separator: "\n"))

        The clips:
        \(clips.joined(separator: "\n"))
        """
    }

    /// For beats with readings (v8, docs/HUNT_RULES.md "Readings").
    static var readingsRule: String { PromptBook.text(PromptParts.ownPicksReadings) }

    /// One beat, as the prompt gives it.
    static func beatText(_ beat: Beat, sheet: BeatSheet) -> String {
        let people = beat.people.compactMap { sheet.person($0) }.map { person in
            person.name + (person.aliases.isEmpty ? "" : " (also \(person.aliases.joined(separator: ", ")))") + (person.role.isEmpty ? "" : ", \(person.role)")
        }
        return "- \(beat.id): narration \"\(clip(beat.words, 400))\"; show: \(clip(beat.see, 400))"
            + (beat.match.isEmpty ? "" : "; must match: \(beat.match.joined(separator: "; "))")
            + (people.isEmpty ? "" : "; people: \(people.joined(separator: "; "))")
            + "; wants: \(beat.want.rawValue)"
            + (SubjectLine.text(beat, sheet: sheet).map { "\n  \($0)" } ?? "")
            + (ContextLine.text(beat, limit: 400).map { "\n  \($0)" } ?? "")
            + (HuntReadings.lines(beat, indent: "    ").map { "\n  readings, narrowest first:\n" + $0 } ?? "")
    }

    /// One clip, compactly: what it shows, its shots, and the facts that decide a must-match.
    static func clipText(_ record: ClipRecord, alias: String) -> String {
        let c = record.classification
        var facts: [String] = []
        let duration = record.media?.durationSeconds
        if let duration { facts.append("length \(seconds(duration)) s") }
        func facet(_ key: String, _ label: String) {
            if let values = c?.facets[key], !values.isEmpty { facts.append("\(label): \(values.joined(separator: ", "))") }
        }
        facet("airlines", "airline")
        facet("aircraft", "aircraft")
        facet("registrations", "registration")
        facet("airports", "airport")
        facet("location", "place")
        facet("cabin_class", "cabin")
        facet("flight_phase", "phase")
        if let place = record.facts?.gpsPlace { facts.append("GPS: " + (place.airport.map { "\($0), " } ?? "") + "\(place.city), \(place.countryName)") }
        if let route = record.facts?.routeAirports, !route.isEmpty { facts.append("trip: \(route.joined(separator: "-"))") }
        if let day = record.facts?.day ?? record.facts?.month { facts.append("shot \(day)") }
        if let camera = record.facts?.camera, !camera.isEmpty { facts.append("camera: \(camera)") }
        var lines = ["[\(alias)] \(clip(c?.description ?? record.source.filename, 300))", "  facts: \(facts.joined(separator: "; "))"]
        let shots = c == nil && !record.hasShotIndex ? [] : ClipSearch.shots(record)
        if !shots.isEmpty {
            lines.append("  shots: " + shots.prefix(12).map { "\(seconds($0.start))-\(seconds($0.end)) \(clip($0.description, 120))" }.joined(separator: " | ")
                         + (shots.count > 12 ? " | …" : ""))
        }
        // Only a little of what was said: it can name a place or a person the frames don't.
        if let transcript = record.transcript, !transcript.segments.isEmpty {
            lines.append("  said: \"\(clip(transcript.text, 160))\"")
        }
        return lines.joined(separator: "\n")
    }

    static func clip(_ text: String, _ count: Int) -> String {
        let flat = text.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        return flat.count > count ? String(flat.prefix(count)) + "…" : flat
    }

    static func seconds(_ value: Double) -> String {
        value.rounded() == value ? String(Int(value)) : String(format: "%.1f", value)
    }

    // MARK: The reply

    /// The picks, kept only where they are sound: a clip on that beat's own shortlist (by its
    /// alias or its id), a fit of exact, close or loose, no must-match broken as far as the facts
    /// tell, the moment inside the clip, three a beat at most. A beat with readings: each pick's
    /// reading, the AI's word or else the one whose search shortlisted it (`searched`, by beat and clip).
    static func parse(_ text: String, allowed: [String: [String: ClipRecord]], byAlias: [String: ClipRecord], beats: [Beat],
                      sheet: BeatSheet, searched: [String: [String: Beat.Reading.Kind]] = [:]) throws -> Reply {
        guard let object = try CodexVision.extractJSON(text) as? [String: Any] else { throw CodexVisionError.invalidReply("the reply was not one JSON object") }
        let items: [[String: Any]]
        if let list = object["beats"] as? [[String: Any]] {
            items = list
        } else if let flat = object["picks"] as? [[String: Any]] {
            // Some replies flatten it: one list of picks, each naming its beat.
            items = Dictionary(grouping: flat) { ($0["beat_id"] as? String) ?? "" }.map { ["beat_id": $0.key, "picks": $0.value] }
        } else {
            throw CodexVisionError.invalidReply("there is no beats list")
        }
        let beatsById = Dictionary(beats.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let libraryAirlines = OwnFootage.airlines(Array(byAlias.values))
        var reply: Reply = [:]
        for item in items {
            guard let id = (item["beat_id"] as? String)?.trimmingCharacters(in: .whitespaces).uppercased(), let beat = beatsById[id],
                  let shortlist = allowed[id] else { continue }
            let byId = Dictionary(shortlist.values.map { ($0.id.lowercased(), $0) }, uniquingKeysWith: { a, _ in a })
            let kinds = HuntReadings.kinds(beat)
            var picks: [Pick] = reply[id] ?? []
            for entry in (item["picks"] as? [[String: Any]]) ?? [] {
                guard picks.count < perBeat else { break }
                let name = ((entry["clip"] ?? entry["clip_id"] ?? entry["id"]) as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    .trimmingCharacters(in: CharacterSet(charactersIn: "[]")).lowercased()
                // A beat with readings: the AI's reading when it is one of the beat's, else the one whose search found it.
                let said = HuntReadings.kind(entry["reading"] as? String).flatMap { kinds.contains($0) ? $0 : nil }
                guard let record = shortlist[name] ?? byId[name],
                      let fit = (entry["fit"] as? String).flatMap({ Candidate.Fit(rawValue: $0.lowercased().trimmingCharacters(in: .whitespaces)) }),
                      fit != .none else { continue }
                // One pick a clip, unless the clip is indexed and the picks are different shots of it (docs/SHOT_LANGUAGE.md).
                let asked = Classifier.number(entry["start_s"] ?? entry["start"])
                if picks.contains(where: { $0.clip == record.id && (!record.hasShotIndex || Self.sameShot(record, $0.start, asked)) }) { continue }
                let reading = kinds.isEmpty ? nil : said ?? searched[id]?[record.id] ?? kinds.first
                // A context picture (the airport, the person) needn't be the literal's airline.
                if reading != .context, breaksMustMatch(record, beat: beat, sheet: sheet, airlines: libraryAirlines) { continue }
                let (start, end) = moment(record, start: Classifier.number(entry["start_s"] ?? entry["start"]), end: Classifier.number(entry["end_s"] ?? entry["end"]))
                let why = clip((entry["why"] as? String ?? entry["note"] as? String ?? ""), 300)
                picks.append(Pick(beat: id, clip: record.id, fit: fit, start: start, end: end, why: why, reading: reading))
            }
            reply[id] = picks
        }
        return reply
    }

    /// What FindGood can tell for itself: a beat naming an airline the library knows only takes
    /// that airline's clips. The rest (aircraft, era, place, person) is the AI's to judge.
    static func breaksMustMatch(_ record: ClipRecord, beat: Beat, sheet: BeatSheet, airlines known: Set<String>) -> Bool {
        let mustText = (beat.match + beat.people.compactMap { sheet.person($0)?.name }).joined(separator: " ").lowercased()
        let named = known.filter { mustText.contains($0) }
        guard !named.isEmpty else { return false }
        return Set((record.classification?.facets["airlines"] ?? []).map { $0.lowercased() }).isDisjoint(with: named)
    }

    /// Whether two starts fall in the same indexed shot of `record` (or either is unknown).
    static func sameShot(_ record: ClipRecord, _ a: Double?, _ b: Double?) -> Bool {
        guard let a, let b, let index = record.shotIndex, let one = index.shot(at: a), let two = index.shot(at: b) else { return true }
        return one.id == two.id
    }

    /// The stretch to take, inside the clip. Missing or unusable times give the clip's first
    /// shot (or its whole length); a stretch under a second grows to a few seconds.
    static func moment(_ record: ClipRecord, start: Double?, end: Double?) -> (Double?, Double?) {
        let shots = record.shotIndex?.spans() ?? record.classification?.shots ?? []
        guard let length = record.media?.durationSeconds ?? shots.map(\.end).max(), length > 0 else { return (nil, nil) }
        guard var from = start, var to = end, from.isFinite, to.isFinite else {
            let shot = shots.first
            return (round(shot?.start ?? 0), round(min(length, shot?.end ?? length)))
        }
        if to < from { swap(&from, &to) }
        from = min(max(0, from), length)
        to = min(max(0, to), length)
        if to - from < 1 {
            if let shot = shots.first(where: { $0.start <= from && from < $0.end }), shot.end - shot.start >= 1 {
                (from, to) = (shot.start, min(length, shot.end))
            } else {
                from = max(0, min(from, length - 6)); to = min(length, from + 6)
            }
        }
        return (round(from), round(to))
    }

    private static func round(_ value: Double) -> Double { (value * 10).rounded() / 10 }
}
