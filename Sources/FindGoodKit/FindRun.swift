import Foundation
import CutGoodCore

/// One Find project's work, start to finish: break the script into beats, check your own B-roll,
/// then hunt: the agent proposes, FindGood fetches each whole video into the Overlay library,
/// reads it like any clip and checks it against its beats, until each beat has its options or
/// the rounds run out. Everything is saved as it happens, so a stopped hunt picks up where it
/// was: proposals not yet fetched are fetched, fetched ones not yet checked are checked.
public struct FindRun: Sendable {
    public struct Options: Sendable {
        /// The finder: Codex with live web search by default, the way it worked by hand.
        public var hunter = AIChoice.finder
        public var hunterFallback: AIChoice? = AIChoice.finder.fallback
        /// Beats and checks: the same model the B-roll classifier uses.
        public var reader = AIChoice.checker
        public var readerFallback: AIChoice? = AIChoice.checker.fallback
        /// Checking each found clip against its beats: quicker than the reader (Sonnet by default).
        public var clipChecker = AIChoice.clipCheck
        public var clipCheckerFallback: AIChoice? = AIChoice.clipCheck.fallback
        /// Finder requests at once ("Web searches at once" in Settings, 1–4), each for a few neighbouring
        /// beats. Downloads and checks keep their own limits (`fetches`, `checks`), and every site's rests.
        public var hunts = 3
        public var beatsPerHunt = 3
        public var fetches = 4
        /// Clip checks at once (an AI request each): 5 by default ("Checks at once" in FindGoodSettings).
        public var checks = 5
        /// Passes over the beats still short; each tries new searches.
        public var rounds = 2
        /// After the rounds, one still-image round for the beats with nothing at all, before they are given
        /// up on (`PhotoRound`; a hunt from CutGood only).
        public var photoRound = true
        /// The fewest pixels a still may have on its long edge (`StillSize`; CutGood's `overlay.hunt.stillMinPixels`).
        public var stillMinPixels = StillSize.minPixels()
        /// The fewest for an old subject's photo in the photo round (`StillSize.minPixels(for:)`; `overlay.hunt.stillMinPixelsRare`).
        public var stillMinPixelsRare = StillSize.rareMinPixels(normal: StillSize.minPixels())
        /// A photo-round still of 500 pixels or more but under `stillMinPixels` made bigger without inventing anything, where
        /// Real-ESRGAN is installed (`StillUpscale`; `overlay.hunt.upscaleRare`, off unless set).
        public var upscaleRare = StillUpscale.enabled()
        /// A photo-round still under 500 pixels for an old subject AI enhanced (`StillEnhance`; `overlay.hunt.enhanceRare`, on
        /// unless set off). The old-subject floor is 300 pixels while it is on and `enhancer` is there, 600 otherwise.
        public var enhanceRare = StillEnhance.enabled()
        /// What enhances: nil until the hunt starts, then Codex on this Mac (`StillEnhance.codex`), or nil without it.
        public var enhancer: StillEnhance?
        /// The enhancer when enhancing is on.
        public var enhancing: StillEnhance? { enhanceRare ? enhancer : nil }
        public var fetch = Fetcher.Options()
        /// Off for hunts (Simon, 2026-10-07): the found check reads the frames, and a found clip's
        /// voiceover adds nothing to its description. On only if a caller asks for it.
        public var transcribe = false
        /// But a clip found for a beat about someone speaking is transcribed, so the check finds where they say it
        /// (`Quotes`; Simon, 2026-10-17). On-device and quick (about 100× real time).
        public var transcribeVoices = true
        public var transcriptLocale = "en-AU"
        /// Before searching the web, offer each short beat the clips already in the Overlay library
        /// that suit it: last month's finds answer this month's beats without a download. Picked from
        /// their saved descriptions first (text only), and only the best few looked at (`fromLibrary`).
        public var libraryFirst = true
        /// How long one hunt may take before it finishes with what it has and parks the rest, so
        /// the hunts queued behind it never wait on one that's stuck.
        public var deadline: TimeInterval = 3 * 3600
        /// The gate every hunt shares, its rests kept on disk.
        public var gate: HostGate = .shared
        public init() {}
    }

    public enum Event: Sendable {
        case note(String)
        /// The project as it now stands, after any change.
        case project(FindProject)
        /// A site asked FindGood to slow down on one route (`site` is `youtube.com via Warehouse`
        /// for a route other than this Mac); its requests move to the next route.
        case resting(site: String, until: Date)
        /// Every route to a site is resting: its clips are parked, to be fetched once one wakes.
        case parked(site: String, until: Date)
        /// Both AIs hit their usage limits; the hunt stopped and can be run again later.
        case paused(String)
        /// Where the hunt is now (`Live`): at most once a second, and only when something changed.
        case live(Live)
    }

    /// How a hunt ended, for saying so: what it left for later and why.
    public struct Outcome: Sendable, Equatable {
        /// Clips parked for later, by site.
        public var parked: [String: Int] = [:]
        /// Sites that were resting on every route at some point, and how many searches each missed.
        public var resting: [String: Int] = [:]
        /// It reached its time limit (`limit` seconds) and finished with what it had.
        public var deadline = false
        public var limit: TimeInterval = 0
        /// The soonest a parked clip's site is usable again.
        public var wakes: Date?

        public init() {}

        public var parkedCount: Int { parked.values.reduce(0, +) }

        /// In plain words, nil when nothing was left: "YouTube was resting on every route, so its
        /// searches were skipped. 6 clips will be fetched later."
        public var note: String? {
            var sentences: [String] = []
            if deadline {
                let hours = limit / 3600
                let length = hours >= 1 && hours == hours.rounded() ? "\(Int(hours))-hour" : "\(Int((limit / 60).rounded()))-minute"
                sentences.append("The hunt reached its \(length) limit and finished with what it had.")
            }
            if !resting.isEmpty {
                let sites = resting.keys.sorted()
                let names = FindRun.list(sites.map(FindRun.siteName))
                let skipped = resting.values.reduce(0, +) > 0 ? (sites.count == 1 ? ", so its searches were skipped" : ", so their searches were skipped") : ""
                sentences.append(FindRun.capitalised("\(names) \(sites.count == 1 ? "was" : "were") resting on every route\(skipped)."))
            }
            if parkedCount > 0 { sentences.append("\(parkedCount) clip\(parkedCount == 1 ? "" : "s") will be fetched later.") }
            return sentences.isEmpty ? nil : sentences.joined(separator: " ")
        }
    }

    /// Why a clip on the Memes shelf is never offered for a beat.
    public static let memeProblem = "A meme in your Memes: hunts don't offer memes, you reach for one yourself."

    /// A site as said in a note: "YouTube", "the Moving Image Archive", "bbc.co.uk".
    public static func siteName(_ site: String) -> String {
        switch site {
        case "youtube.com": "YouTube"
        case MovingImageArchive.site: "the \(MovingImageArchive.publisher)"
        default: site
        }
    }

    static func list(_ names: [String]) -> String {
        names.count <= 1 ? names.joined() : names.dropLast().joined(separator: ", ") + " and " + names.last!
    }

    static func capitalised(_ text: String) -> String { text.prefix(1).uppercased() + text.dropFirst() }

    public var library: Library
    public var options: Options

    public init(library: Library, options: Options = Options()) { self.library = library; self.options = options }

    // MARK: Beats

    /// Breaks the project's script into beats (in parts, a few at once) and saves the sheet. The
    /// old sheet's `skip` and `want` choices carry over to beats with the same words.
    public func breakIntoBeats(_ projectId: String, events: @escaping @Sendable (Event) -> Void) async throws -> FindProject {
        let store = FindProjects(library: library)
        guard let project = store.project(projectId) ?? store.all().first(where: { $0.id == projectId }) else { throw FindGoodError.invalid("The project is gone.") }
        return try await breakIntoBeats(ProjectBook(project, store: store, events: events), events: events)
    }

    /// With a book the caller holds: edits made while the AI works go through it, and the new
    /// sheet is applied to the project as it is then, not as it was when the break started.
    public func breakIntoBeats(_ book: ProjectBook, events: @escaping @Sendable (Event) -> Void) async throws -> FindProject {
        let project = await book.project
        let script = project.script
        guard script.split(whereSeparator: \.isWhitespace).count >= 5 else { throw FindGoodError.invalid("Paste the script first.") }
        let pool = try await Self.pool(options.reader, options.readerFallback, web: false)
        let parts = BeatBreaker.parts(script)
        events(.note("Breaking the script into beats (\(parts.count) part\(parts.count == 1 ? "" : "s"))…"))
        let prompt = project.prompt
        let replies = try await withThrowingTaskGroup(of: (Int, BeatBreaker.Reply).self) { group in
            for (index, part) in parts.enumerated() {
                group.addTask {
                    let reply = try await Self.ask(pool, BeatBreaker.task(script: script, part: part, instructions: prompt)) { events(.note($0)) }
                    return (index, reply)
                }
            }
            var replies: [(Int, BeatBreaker.Reply)] = []
            for try await reply in group { replies.append(reply) }
            return replies.sorted { $0.0 < $1.0 }.map(\.1)
        }
        let sheet = BeatBreaker.join(replies, script: script, model: await pool.current.modelLabel)
        await book.edit { project in Self.apply(sheet, to: &project) }
        let shown = sheet.beats.filter { !$0.skip }.count
        events(.note("\(sheet.beats.count) beats, \(shown) to find footage for."))
        return await book.project
    }

    /// A new sheet on a project: skip and want carry over by words, and candidates move to the
    /// new ids of the beats they served (beats whose words changed drop off them).
    static func apply(_ sheet: BeatSheet, to project: inout FindProject) {
        var sheet = sheet
        let old = project.sheet
        let key = { (beat: Beat) in BeatBreaker.simplified(beat.words) }
        if let old {
            for index in sheet.beats.indices {
                if let before = old.beats.first(where: { key($0) == key(sheet.beats[index]) }) {
                    sheet.beats[index].skip = before.skip
                    sheet.beats[index].want = before.want
                }
            }
        }
        if let old, !project.candidates.isEmpty {
            let words = Dictionary(old.beats.map { ($0.id, key($0)) }, uniquingKeysWith: { a, _ in a })
            let newIds = Dictionary(sheet.beats.map { (key($0), $0.id) }, uniquingKeysWith: { a, _ in a })
            let remap = { (id: String) in words[id].flatMap { newIds[$0] } }
            for index in project.candidates.indices {
                project.candidates[index].beats = project.candidates[index].beats.compactMap(remap)
                project.candidates[index].matches = project.candidates[index].matches.compactMap { match in
                    remap(match.beat).map { var moved = match; moved.beat = $0; return moved }
                }
            }
            project.tried = [:]
        }
        project.sheet = sheet
    }

    // MARK: B-roll first

    /// Your own B-roll that could serve a beat: a free, local search of the B-roll library by the
    /// beat's subjects. Only reads.
    public static func ownFootage(for beat: Beat, sheet: BeatSheet, catalog: SearchCatalog, records: [ClipRecord], limit: Int = 6,
                                  airlines known: Set<String>? = nil) -> [SearchHit] {
        let mustText = (beat.match + beat.people.compactMap { sheet.person($0)?.name }).joined(separator: " ").lowercased()
        // A beat naming an airline only takes that airline's footage: another's 777 is no substitute.
        let airlines = (known ?? OwnFootage.airlines(records)).filter { mustText.contains($0) }
        // What must match counts double: "Air India" matters more than "tarmac".
        let must = OwnFootage.terms(mustText)
        let rest = OwnFootage.terms(beat.see).filter { !must.contains($0) }
        // The script around the beat only nudges the order: a few words, a quarter each (`OwnFootage.contextTerms`).
        let around = OwnFootage.contextTerms(beat.context, besides: must + rest)
        // A beat that asks in the shot language (beats from 0.17) takes the described shots that answer it first, then the
        // keyword search's best for the rest of the list (docs/SHOT_LANGUAGE.md §5).
        let asked = beat.ask.map { ShotMatch.hits($0, records: records, names: ShotIndex.names, limit: limit) } ?? []
        guard !must.isEmpty || !rest.isEmpty else { return asked }
        var scored: [(hit: SearchHit, score: Double)] = []
        for record in records where record.library != nil {
            guard let c = record.classification, c.tier != .reject else { continue }
            if !airlines.isEmpty, Set((c.facets["airlines"] ?? []).map { $0.lowercased() }).isDisjoint(with: airlines) { continue }
            let text = catalog.text(record)
            let mustHits = must.filter(text.contains).count, restHits = rest.filter(text.contains).count
            // At least one detail that must match, when there are any, and two words in all.
            guard must.isEmpty || mustHits > 0, mustHits + restHits >= 2 else { continue }
            let best = ClipSearch.shots(record).max { a, b in
                let (x, y) = (ClipSearch.shotText(a), ClipSearch.shotText(b))
                return ((must + rest).filter(x.contains).count, a.quality) < ((must + rest).filter(y.contains).count, b.quality)
            }
            let score = Double(mustHits * 2 + restHits) + OwnFootage.contextScore(around.filter(text.contains).count)
                + Double(best?.quality ?? c.quality) / 10
            scored.append((SearchHit(record: record, shot: best), score))
        }
        let taken = Set(asked.map(\.record.id))
        return asked + scored.sorted { $0.score > $1.score }.map(\.hit).filter { !taken.contains($0.record.id) }.prefix(max(0, limit - asked.count))
    }

    /// The free search for a beat, by its readings when it has them (`HuntReadings`): each reading
    /// searched on its own, narrowest first, made into one shortlist of `limit`, each clip labelled with
    /// the reading that found it. A beat without readings: `ownFootage` as it is, nothing labelled.
    public static func readingFootage(for beat: Beat, sheet: BeatSheet, catalog: SearchCatalog, records: [ClipRecord], limit: Int,
                                      airlines known: Set<String>? = nil) -> (hits: [SearchHit], readings: [String: Beat.Reading.Kind]) {
        let readings = HuntReadings.footage(beat)
        guard !readings.isEmpty else {
            return (ownFootage(for: beat, sheet: sheet, catalog: catalog, records: records, limit: limit, airlines: known), [:])
        }
        let airlines = known ?? OwnFootage.airlines(records)
        return HuntReadings.merged(readings.map { reading in
            (reading.kind, ownFootage(for: HuntReadings.probe(beat, reading), sheet: sheet, catalog: catalog, records: records, limit: limit, airlines: airlines))
        }, size: limit)
    }

    /// The found library's text pick (`OwnPicks`, over the clips' saved descriptions): nil when it
    /// couldn't be asked, and the free search's order stands.
    typealias FoundPick = @Sendable ([OwnPicks.Shortlist]) async -> OwnPicks.Outcome?

    /// Clips found for each beat's found-library shortlist (the free search over the found
    /// library's records), before any AI.
    static let foundShortlistSize = 10

    /// Clips already in the Overlay library that could serve the short beats, as candidates ready to
    /// check (no fetch). Text first (Simon, 2026-10-07): the free search shortlists the found
    /// library's clips for each beat, `pick` reads the shortlists against the beats from the clips'
    /// saved descriptions (no pictures), and only the best `found` a beat (the quota's, 2 without one;
    /// exact before close, never loose) become candidates, to be looked at. Without `pick`, or for
    /// a beat it didn't answer, the free search's best stand. Never a creator's clip (Tier 3), never
    /// one offered for the beat before (Hunt Again), never a vertical video for a landscape video (`picture`):
    /// none of those is looked at. Returns the candidates that need checking.
    static func fromLibrary(_ book: ProjectBook, only: Set<String>?, records: [ClipRecord], brief: Brief, pick: FoundPick? = nil) async -> [String] {
        let project = await book.project
        guard let sheet = project.sheet else { return [] }
        let least = StillSize.minPixels()
        let found = records.filter {
            $0.origin != nil && $0.library != nil && !$0.isMeme && $0.review?.decision != .reject && $0.classification != nil && $0.origin?.effectiveTier != .creator
                && $0.fits(project.picture) && $0.stillBigEnough(least, picture: project.picture)
        }
        guard !found.isEmpty else { return [] }
        let catalog = SearchCatalog(records: found, brief: brief)
        let airlines = OwnFootage.airlines(found)
        let offered = project.quota?.offered ?? []
        let perBeat = project.quota?.found ?? 2
        var lists: [OwnPicks.Shortlist] = [], room: [String: Int] = [:]
        for beat in sheet.beats where (only?.contains(beat.id) ?? true) && project.wantsLibrary(beat) {
            let search = readingFootage(for: beat, sheet: sheet, catalog: catalog, records: found, limit: foundShortlistSize + offered.count, airlines: airlines)
            let hits = search.hits.filter { !offered.contains("\(beat.id)/\($0.record.id)") }.prefix(foundShortlistSize)
            guard !hits.isEmpty else { continue }
            lists.append(OwnPicks.Shortlist(beat: beat, hits: Array(hits), readings: search.readings))
            room[beat.id] = max(0, perBeat - project.quotaCounts(beat).library)
        }
        guard !lists.isEmpty else { return [] }
        let outcome = await pick?(lists)
        let beatsFor = foundPicks(lists, outcome: outcome, room: room)
        let labels = foundReadings(lists, outcome: outcome)
        var ids: [String] = []
        for record in found {
            guard let beats = beatsFor[record.id], let url = record.origin?.url else { continue }
            let media: Candidate.Media = record.media?.codec == "still" ? .still : .video
            if let id = await book.adopt(url: url, recordId: record.id, media: media, origin: record.origin, beats: beats,
                                         readings: labels[record.id] ?? [:]) { ids.append(id) }
        }
        return ids
    }

    /// The reading each found-library clip was picked for, by record and beat: the pick's word, else
    /// the reading whose search shortlisted it. Empty for beats without readings.
    static func foundReadings(_ lists: [OwnPicks.Shortlist], outcome: OwnPicks.Outcome?) -> [String: [String: String]] {
        var labels: [String: [String: String]] = [:]
        for list in lists where !HuntReadings.footage(list.beat).isEmpty {
            for hit in list.hits { if let kind = list.readings[hit.record.id] { labels[hit.record.id, default: [:]][list.beat.id] = kind.rawValue } }
            for pick in outcome?.picks[list.beat.id] ?? [] { if let kind = pick.reading { labels[pick.clip, default: [:]][list.beat.id] = kind.rawValue } }
        }
        return labels
    }

    /// Which found-library clips to look at, by record: for each beat, up to `room` of the text
    /// pick's exact and close picks (exact first), or the free search's best where the pick had no
    /// answer for the beat. A beat the pick answered with nothing that fits gets nothing.
    static func foundPicks(_ lists: [OwnPicks.Shortlist], outcome: OwnPicks.Outcome?, room: [String: Int]) -> [String: [String]] {
        var beatsFor: [String: [String]] = [:]
        for list in lists {
            let limit = room[list.beat.id] ?? 2
            guard limit > 0 else { continue }
            let chosen: [String]
            // A beat with readings: narrowest reading first, then fit (`HuntReadings`); without, fit first.
            let kinds = HuntReadings.kinds(list.beat)
            if let picks = outcome?.picks[list.beat.id] {
                chosen = picks.enumerated().filter { $0.element.fit.counts }
                    .sorted { (HuntReadings.rank($0.element.reading, in: kinds), $0.element.fit.rank, $0.offset)
                        < (HuntReadings.rank($1.element.reading, in: kinds), $1.element.fit.rank, $1.offset) }
                    .prefix(limit).map(\.element.clip)
            } else {
                chosen = list.hits.prefix(limit).map(\.record.id)
            }
            for id in chosen { beatsFor[id, default: []].append(list.beat.id) }
        }
        return beatsFor
    }

    // MARK: Hunt

    /// Hunts for `beats` (all short beats when nil). Throws only for setup problems; each
    /// candidate's failure is recorded on it.
    @discardableResult
    public func hunt(_ projectId: String, beats only: Set<String>? = nil, events: @escaping @Sendable (Event) -> Void) async throws -> Outcome {
        let store = FindProjects(library: library)
        guard let project = store.project(projectId) ?? store.all().first(where: { $0.id == projectId }) else { throw FindGoodError.invalid("The project is gone.") }
        return try await hunt(ProjectBook(project, store: store, events: events), beats: only, events: events)
    }

    /// Hunts with a book the caller holds, so it can make the creator's edits through it meanwhile.
    /// Never waits for a resting site: its searches are skipped and its clips parked, and the hunt
    /// goes on with everything else. At `options.deadline` it stops where it is, parks what's left
    /// and finishes. The outcome says what was left for later.
    @discardableResult
    public func hunt(_ book: ProjectBook, beats only: Set<String>? = nil, events: @escaping @Sendable (Event) -> Void) async throws -> Outcome {
        let project = await book.project
        guard project.sheet != nil else { throw FindGoodError.invalid("Break the script into beats first.") }
        try library.refuseIfMusic("hunt for footage into")
        try RunLock.take(library, what: "hunting for \(project.name)")
        defer { RunLock.release(library) }
        // A project still on an earlier default prompt hunts with today's.
        if FindProject.migratedPrompt(project.prompt) != project.prompt {
            await book.edit { $0.prompt = FindProject.migratedPrompt($0.prompt) }
        }
        await book.startRun()
        let tally = HuntTally()
        // Gather's live board: read once a second while the hunt runs, sent when it changed.
        let board = HuntBoard(Live(rounds: max(1, options.rounds), finder: Self.words(options.hunter), clipCheck: Self.words(options.clipChecker),
                                   checker: Self.words(options.reader), deadline: Date().addingTimeInterval(options.deadline)))
        let ticker = Task {
            var last: Live?
            while !Task.isCancelled {
                let now = await board.snapshot()
                if now != last { events(.live(now)); last = now }
                try? await Task.sleep(for: .seconds(1))
            }
        }
        defer { ticker.cancel() }
        do {
            let finished = try await Self.within(options.deadline) { try await huntRounds(book, only: only, tally: tally, board: board, events: events) }
            if !finished {
                await tally.reachedDeadline()
                let left = await book.parkAll(only: only, why: "Fetched later: the hunt reached its time limit first.")
                events(.note("The hunt reached its time limit; \(left) clip\(left == 1 ? "" : "s") left for later."))
            }
            let outcome = await self.outcome(book, only: only, tally: tally)
            await book.finishRun(.finished, note: outcome.note)
            if let note = outcome.note { events(.note(note)) }
            return outcome
        } catch is CancellationError {
            await book.finishRun(.stopped, note: nil)
            throw CancellationError()
        } catch PipelineStop.rateLimited(let detail) {
            await book.finishRun(.stopped, note: "usage limit")
            events(.paused(detail))
            return await outcome(book, only: only, tally: tally)
        } catch {
            await book.finishRun(.failed, note: error.localizedDescription)
            throw error
        }
    }

    /// Runs `work` until it ends or `seconds` pass. False when time ran out: the work is cancelled
    /// then (its downloads and AI requests stopped), and whatever it saved stays.
    static func within(_ seconds: TimeInterval, _ work: @escaping @Sendable () async throws -> Void) async throws -> Bool {
        try await withThrowingTaskGroup(of: Bool.self) { group in
            group.addTask { try await work(); return true }
            group.addTask { try await Task.sleep(for: .seconds(seconds)); return false }
            defer { group.cancelAll() }
            return try await group.next() ?? true
        }
    }

    /// What was left for later, from the project as the hunt left it.
    private func outcome(_ book: ProjectBook, only: Set<String>?, tally: HuntTally) async -> Outcome {
        var outcome = Outcome()
        outcome.limit = options.deadline
        outcome.deadline = await tally.deadline
        outcome.resting = await tally.resting
        let routes = [Route.home] + options.fetch.routes
        for candidate in Self.parked(in: await book.project, only: only) {
            let site = candidate.parked ?? HostGate.site(candidate.url)
            outcome.parked[site, default: 0] += 1
            if candidate.status == .proposed, let wake = await options.gate.wakes(site, among: routes) {
                outcome.wakes = min(outcome.wakes ?? wake, wake)
            }
        }
        return outcome
    }

    /// Candidates parked for later (fetched or not), for `only` those beats.
    public static func parked(in project: FindProject, only: Set<String>? = nil) -> [Candidate] {
        project.candidates.filter { candidate in
            candidate.parked != nil && (candidate.status == .proposed || candidate.status == .fetched) && candidate.decision != .reject
                && (only.map { !$0.isDisjoint(with: candidate.beats) } ?? true)
        }
    }

    /// Candidates still offered (checked, a real fit for a beat, not turned down or blocked) whose
    /// check is from an earlier found check than today's, for `only` those beats. `version` gives a
    /// record's stored check version ("" for none said), nil when it has no check at all.
    static func stale(in project: FindProject, only: Set<String>?, version: (String) -> String?) -> [String] {
        project.candidates.filter { candidate in
            guard candidate.status == .checked, candidate.decision != .reject, candidate.blocked == nil, let recordId = candidate.recordId,
                  candidate.matches.contains(where: { $0.fit.counts && (only?.contains($0.beat) ?? true) }),
                  let stored = version(recordId) else { return false }
            return FoundCheck.needsRecheck(stored)  // hunt-prompts: a v4 check stands under v5
        }.map(\.id)
    }

    /// The parked candidates that can be worked now: fetched ones waiting for their check, and
    /// those whose site has a route awake.
    static func parkedReady(_ project: FindProject, only: Set<String>?, gate: HostGate, routes: [Route]) async -> [String] {
        var ready: [String] = []
        for candidate in parked(in: project, only: only) {
            if candidate.status == .fetched { ready.append(candidate.id); continue }
            if await gate.wakes(HostGate.site(candidate.url), among: routes) == nil { ready.append(candidate.id) }
        }
        return ready
    }

    /// Fetches and checks the clips earlier hunts parked, up to `limit` of them: those whose site
    /// has a route awake again, and those a time limit left fetched but not checked. Searches
    /// nothing. Returns how many it took on (none when nothing is ready).
    public func workParked(_ book: ProjectBook, beats only: Set<String>? = nil, limit: Int = 4,
                           events: @escaping @Sendable (Event) -> Void) async throws -> Int {
        let ready = await Self.parkedReady(await book.project, only: only, gate: options.gate, routes: [.home] + options.fetch.routes)
        guard !ready.isEmpty else { return 0 }
        try RunLock.take(library, what: "fetching clips that waited, for \(await book.project.name)")
        defer { RunLock.release(library) }
        let (work, _) = try await makeWork(book, tally: HuntTally(), events: events)
        let some = Array(ready.prefix(max(1, limit)))
        events(.note("Fetching \(some.count) clip\(some.count == 1 ? "" : "s") that waited for a route…"))
        // A batch has its own time limit, so a stuck download never holds up the next hunt for long;
        // what it didn't finish stays parked for the next batch.
        if try await !Self.within(min(options.deadline, 3600), { try await work.process(some) }) {
            events(.note("That batch ran out of time; what's left waits for the next one."))
        }
        return some.count
    }

    /// Checks these candidates again with today's found check, from their saved contact sheets
    /// (nothing is fetched or searched): clips sent to CutGood that were checked with an earlier
    /// version. One with a stock watermark is thrown out and its uploader blocked, as in a hunt.
    /// Returns how many it checked.
    public func recheck(_ book: ProjectBook, ids: [String], events: @escaping @Sendable (Event) -> Void) async throws -> Int {
        guard !ids.isEmpty else { return 0 }
        try RunLock.take(library, what: "checking clips sent to CutGood again, for \(await book.project.name)")
        defer { RunLock.release(library) }
        await book.recheck(ids)
        let ready = await book.project.candidates.filter { ids.contains($0.id) && $0.status == .fetched && $0.recordId != nil }.map(\.id)
        guard !ready.isEmpty else { return 0 }
        let (work, _) = try await makeWork(book, tally: HuntTally(), events: events)
        try await work.process(ready)
        return ready.count
    }

    /// The fetch-and-check machinery for a book, and the library's records it read.
    private func makeWork(_ book: ProjectBook, tally: HuntTally, board: HuntBoard? = nil, events: @escaping @Sendable (Event) -> Void) async throws -> (Work, [ClipRecord]) {
        let tools = try await FetchTools.shared.paths { events(.note($0)) }
        let fetcher = Fetcher(tools: tools, gate: options.gate, options: options.fetch)
        let reader = try await Self.pool(options.clipChecker, options.clipCheckerFallback, web: false)
        let brief = try library.brief()
        let locale = options.transcribe || options.transcribeVoices ? try? await Transcriber.prepare(locale: options.transcriptLocale) : nil
        var onDrive: [String: String] = [:]
        let records = library.loadRecords()
        for record in records { if let url = record.origin?.url { onDrive[Candidate.key(url)] = record.id } }
        let sources = (try? library.sources()) ?? .builtIn
        // Codex on this Mac for AI enhancing a tiny old photo, found once for the hunt (`StillEnhance`).
        var run = self
        if run.options.enhanceRare, run.options.enhancer == nil {
            run.options.enhancer = await StillEnhance.codex(finder: options.hunter, backup: options.hunterFallback)
        }
        let work = Work(run: run, book: book, fetcher: fetcher, reader: reader, brief: brief, blocks: SourceBook(sources), locale: locale, onDrive: onDrive, events: events,
                        fetchLimit: Limiter(options.fetches), checkLimit: Limiter(options.checks),
                        siteLimits: SiteLimits(atOnce: { [fetcher] in fetcher.downloadsAtOnce($0) }), tally: tally, readLimit: Limiter(options.fetches), board: board)
        return (work, records)
    }

    private func huntRounds(_ book: ProjectBook, only: Set<String>?, tally: HuntTally, board: HuntBoard? = nil, events: @escaping @Sendable (Event) -> Void) async throws {
        let (work, records) = try await makeWork(book, tally: tally, board: board, events: events)
        let fetcher = work.fetcher, brief = work.brief
        let finder = try await Self.pool(options.hunter, options.hunterFallback, web: true)

        // Clips still offered that were checked with an earlier found check are looked at again from
        // their saved contact sheets (nothing is fetched), so one with a stock watermark goes.
        let library = self.library
        let stale = Self.stale(in: await book.project, only: only) { id in
            (try? library.record(id))?.classification.map { $0.promptVersion ?? "" }
        }
        if !stale.isEmpty {
            events(.note("Checking \(stale.count) clip\(stale.count == 1 ? "" : "s") again, for stock library watermarks…"))
            await book.recheck(stale)
        }

        // What an earlier, stopped hunt left: proposed but not fetched, fetched but not checked, and
        // checked clips with beats their check never judged. (Those whose beats are done by now are
        // left as they are: `Work.skipDone`.)
        let left = await book.project.candidates.filter { candidate in
            (candidate.status == .proposed || candidate.status == .fetched || !candidate.unjudged.isEmpty)
                && (only.map { !$0.isDisjoint(with: candidate.beats) } ?? true)
        }.map(\.id)
        if !left.isEmpty {
            events(.note("Picking up \(left.count) candidates from the last hunt…"))
            try await work.process(left)
        }

        // The Overlay library before the web: clips found for earlier videos, picked from their saved
        // descriptions (one text request), then the best few a beat looked at. The looking runs beside
        // web round 1 rather than ahead of it (Simon, 2026-10-07); round 1 leaves out the beats the
        // found clips would make done, and they go to round 2 if the look turns them down.
        var adopted: [String] = []
        if options.libraryFirst {
            let reader = options.reader, readerFallback = options.readerFallback
            let pick: FoundPick = { lists in
                guard let pool = try? await Self.pool(reader, readerFallback, web: false), let sheet = await book.project.sheet else { return nil }
                return try? await OwnPicks.pick(lists, sheet: sheet, brief: brief, found: true) { task in
                    let (reply, ai, usage) = try await FindRun.askWithUsage(pool, task) { events(.note($0)) }
                    return (reply, usage, ai.modelLabel)
                }
            }
            adopted = await Self.fromLibrary(book, only: only, records: records, brief: brief, pick: pick)
            if !adopted.isEmpty {
                events(.note("Checking \(adopted.count) clip\(adopted.count == 1 ? "" : "s") already in the Overlay library…"))
            }
        }
        let foundIds = adopted
        async let foundChecked: Void = work.process(foundIds)

        let huntLimit = Limiter(max(1, options.hunts))
        // Beats searched on the web at least once in this hunt.
        var searched = Set<String>()
        // A beat to dig for gets a round more (`HuntEffort.extraRounds`), it alone.
        let digging = await book.project.sheet?.beats.contains { $0.effort == .dig && !$0.skip && (only?.contains($0.id) ?? true) } == true
        let rounds = max(1, options.rounds) + (digging ? HuntEffort.extraRounds : 0)
        for round in 1...rounds {
            let project = await book.project
            // A beat whose parked clips (or, in round 1, the found library's clips being looked at)
            // would make it done isn't searched now: they come first.
            let waiting = round == 1 ? project.candidates.filter { foundIds.contains($0.id) && $0.status == .fetched } : []
            let extra = round > max(1, options.rounds)
            let gaps = Self.webGaps(project, round: round, only: only, searched: searched, waiting: waiting, extra: extra)
            if !gaps.isEmpty {
                searched.formUnion(gaps.map(\.id))
                await board?.round(round)
                events(.note(round == 1 ? "Hunting for \(gaps.count) beats…"
                             : extra ? "Round \(round): digging for \(gaps.count) beat\(gaps.count == 1 ? "" : "s")…"
                             : "Round \(round): \(gaps.count) beats with nothing yet…"))
                try await webRound(gaps, round: round, book: book, work: work, finder: finder, huntLimit: huntLimit, tally: tally, events: events)
            }
            // The found library's look ends before the next round picks its beats.
            if round == 1 { try await foundChecked }
            if gaps.isEmpty, round > 1 { break }
        }
        // Clips parked earlier in the hunt whose site has woken since: fetched now, not waited for.
        let woke = await Self.parkedReady(await book.project, only: only, gate: fetcher.gate, routes: fetcher.routes)
        if !woke.isEmpty {
            events(.note("A route is free again: fetching \(woke.count) clip\(woke.count == 1 ? "" : "s") that waited…"))
            try await work.process(woke)
        }
        // The rounds are over: stills now count toward a video beat's two (the done rule). There is
        // no creators' last resort any more (Simon, 2026-10-07).
        await book.edit { $0.quota?.roundsOver = true }
        // A footage beat with nothing at all gets one photo round before it is given up on (Simon, 2026-10-09).
        if options.photoRound { try await photoRound(book, only: only, work: work, finder: finder, huntLimit: huntLimit, events: events) }
        let project = await book.project
        let short = project.gaps.filter { only?.contains($0.id) ?? true }.count
        let beats = (project.sheet?.beats ?? []).filter { !$0.skip && (only?.contains($0.id) ?? true) }.count
        events(.note(short == 0 ? "Every beat has its options." : "\(beats - short) of \(beats) beats have their options; \(short) still short."))
    }

    /// The photo round (`PhotoRound`, docs/HUNT_RULES.md "Photo round"): for the footage beats with nothing at
    /// all, Wikimedia Commons searched by their readings and subject (a few light requests a beat), then one
    /// finder request for each few beats, stills only, and what it proposes fetched (originals, at least
    /// `stillMinPixels`) and checked (one look each). Each beat once a hunt; the log says what came of it.
    private func photoRound(_ book: ProjectBook, only: Set<String>?, work: Work, finder: AIPool, huntLimit: Limiter,
                            events: @escaping @Sendable (Event) -> Void) async throws {
        let beats = PhotoRound.beats(await book.project, only: only)
        guard !beats.isEmpty else { return }
        // The beats with nothing, whose photo may be the only picture; the rest get a backup.
        let before = await book.project
        let empty = Set(beats.filter { PhotoRound.hasNoFootage($0, in: before) }.map(\.id))
        await book.edit { $0.quota?.photosTried.formUnion(beats.map(\.id)) }
        let backups = beats.count - empty.count
        events(.note([empty.isEmpty ? nil : "No video for \(empty.count) beat\(empty.count == 1 ? "" : "s"): looking for a photo before giving up",
                      backups == 0 ? nil : "a backup photo for \(backups) beat\(backups == 1 ? "" : "s") with footage"]
            .compactMap { $0 }.joined(separator: "; ") + "…"))
        let project = await book.project
        // The work's run knows whether a tiny photo can be AI enhanced on this Mac (`makeWork`).
        let run = work.run
        let least = Dictionary(beats.map { ($0.id, run.least(for: $0, sheet: project.sheet)) }, uniquingKeysWith: { a, _ in a })
        for beat in beats {
            guard let why = StillSize.oldBecause(beat, sheet: project.sheet), let n = least[beat.id], n < options.stillMinPixels else { continue }
            let enhanced = n < StillEnhance.below ? " (one under \(StillEnhance.below) AI enhanced)" : ""
            events(.note("\(beat.id): an old subject (\(why)), so a photo down to \(n) pixels will do\(enhanced)."))
        }
        let groups = stride(from: 0, to: beats.count, by: options.beatsPerHunt).map { Array(beats[$0..<min(beats.count, $0 + options.beatsPerHunt)]) }
        try await withThrowingTaskGroup(of: Void.self) { group in
            for few in groups {
                group.addTask {
                    let label = few.count == 1 ? few[0].id : "\(few.first!.id)–\(few.last!.id)"
                    // Commons by each beat's readings and subject, a few light requests, before the finder is asked.
                    var photos: [String: [WikimediaCommons.Photo]] = [:], searched: [String: [String]] = [:]
                    for beat in few {
                        var seen = Set<String>()
                        for query in PhotoRound.queries(beat) {
                            guard (photos[beat.id]?.count ?? 0) < PhotoRound.listedPerBeat else { break }
                            guard let found = try? await WikimediaCommons.search(query, minPixels: least[beat.id] ?? options.stillMinPixels, fetcher: work.fetcher) else { continue }
                            photos[beat.id, default: []] += found.filter { seen.insert($0.url).inserted }
                            searched[beat.id, default: []].append("\(WikimediaCommons.publisher): \(query)")
                        }
                        photos[beat.id] = Array((photos[beat.id] ?? []).prefix(PhotoRound.listedPerBeat))
                    }
                    let project = await book.project
                    guard let sheet = project.sheet else { return }
                    var proposals: [Hunter.Proposal]
                    do {
                        let reply = try await huntLimit.with {
                            try await Self.ask(finder, PhotoRound.task(beats: few, sheet: sheet, project: project, photos: photos, minPixels: least)) { events(.note($0)) }
                        }
                        proposals = reply.proposals
                        for beat in few { await book.tried(beat.id, reply.searched) }
                    } catch let error where !(error is CancellationError) && !(error is PipelineStop) {
                        // The finder couldn't be asked: Commons' own best results stand in.
                        events(.note("Couldn't ask about photos for \(label): \(error.localizedDescription); trying Wikimedia Commons' best."))
                        proposals = PhotoRound.fromCommons(photos, picture: project.picture)
                    }
                    for (beat, queries) in searched { await book.tried(beat, queries) }
                    proposals = Self.judged(proposals, listings: [], sheet: sheet, sources: await work.blocks.list)
                    let found = Dictionary(photos.values.flatMap { $0 }.map { (Candidate.key($0.url), $0.query) }, uniquingKeysWith: { a, _ in a })
                    for index in proposals.indices where proposals[index].foundBy == nil {
                        proposals[index].foundBy = found[Candidate.key(proposals[index].url)].map { "Wikimedia Commons search “\($0)”" } ?? "The finder's photo search"
                    }
                    let ids = await book.propose(proposals)
                    // Marked as the photo round's, with Commons' credit where the photo came from there.
                    let commons = Dictionary(photos.values.flatMap { $0 }.map { (Candidate.key($0.url), $0) }, uniquingKeysWith: { a, _ in a })
                    await book.edit { project in
                        for index in project.candidates.indices where ids.contains(project.candidates[index].id) {
                            project.candidates[index].photoRound = true
                            if let photo = commons[project.candidates[index].id] {
                                project.candidates[index].publisher = WikimediaCommons.publisher
                                project.candidates[index].credit = project.candidates[index].credit ?? photo.credit
                            }
                        }
                    }
                    events(.note("\(label): \(proposals.count) photo\(proposals.count == 1 ? "" : "s") proposed."))
                    try await work.process(ids)
                }
            }
            try await group.waitForAll()
        }
        let after = await book.project
        for beat in beats where empty.contains(beat.id) { events(.note(PhotoRound.outcome(beat, in: after, library: library))) }
        let backed = beats.filter { !empty.contains($0.id) }
        if !backed.isEmpty { events(.note("Backup photos: found for \(PhotoRound.found(backed, in: after)) of \(backed.count) beats with footage.")) }
    }

    /// The fewest pixels a photo-round still needs for `beat`: lower for an old subject (`StillSize.minPixels(for:)`).
    func least(for beat: Beat, sheet: BeatSheet?) -> Int {
        StillSize.minPixels(for: beat, sheet: sheet, normal: options.stillMinPixels, rare: options.stillMinPixelsRare, enhancing: options.enhancing != nil)
    }

    /// The fewest pixels a candidate still needs: a photo-round still the lowest its beats allow, anything else the normal minimum.
    func least(for candidate: Candidate, project: FindProject) -> Int {
        guard candidate.photoRound == true else { return options.stillMinPixels }
        return candidate.beats.compactMap { project.sheet?.beat($0) }.map { least(for: $0, sheet: project.sheet) }.min() ?? options.stillMinPixels
    }

    /// The beats a web round goes after (Simon, 2026-10-07): round 1, every beat not done (less
    /// those `waiting` clips, not yet checked, would make done); a later round, only beats with no
    /// counted option at all, and any not searched on the web yet in this hunt (round 1 left it to
    /// the found library, which turned out not to cover it). Never a beat whose parked clips
    /// would make it done. How hard to look (`HuntEffort`): a quick beat goes to the web only in round 1, and only with
    /// nothing from your own B-roll or the found library (nor any of its clips being looked at); a beat to dig for goes
    /// every round until it is done, and alone to the `extra` round its hunt adds.
    static func webGaps(_ project: FindProject, round: Int, only: Set<String>?, searched: Set<String>, waiting: [Candidate] = [],
                        extra: Bool = false) -> [Beat] {
        project.gaps.filter { beat in
            guard only?.contains(beat.id) ?? true, !parkedWouldCover(beat, in: project) else { return false }
            let effort = HuntEffort.effort(beat)
            let mine = waiting.filter { $0.beats.contains(beat.id) }
            switch effort {
            case .quick: return round == 1 && mine.isEmpty && project.hasNoOptions(beat)
            case .dig: return true
            case .normal: break
            }
            if extra { return false }
            if round == 1 { return mine.isEmpty || !project.satisfied(beat, adding: mine) }
            return project.hasNoOptions(beat) || !searched.contains(beat.id)
        }
    }

    /// One web round over `gaps`: up to `hunts` finder requests at once, each for a few neighbouring
    /// beats, and what they propose fetched and checked.
    private func webRound(_ gaps: [Beat], round: Int, book: ProjectBook, work: Work, finder: AIPool, huntLimit: Limiter, tally: HuntTally,
                          events: @escaping @Sendable (Event) -> Void) async throws {
        let fetcher = work.fetcher
        let groups = stride(from: 0, to: gaps.count, by: options.beatsPerHunt).map { Array(gaps[$0..<min(gaps.count, $0 + options.beatsPerHunt)]) }
        // Up to `hunts` batches at once; "Searching for …" names the batches in flight, from the
        // earliest beat still being worked (CutGood takes a later first beat to mean the earlier are done).
        let inFlight = InFlight(order: gaps.map(\.id))
        try await withThrowingTaskGroup(of: Void.self) { group in
            for beats in groups {
                group.addTask {
                    let found: [String]
                    do {
                        found = try await huntLimit.with {
                            events(.note(await inFlight.start(beats.map(\.id))))
                            await work.board?.searching(beats.map(\.id))
                            defer { Task { await work.board?.searched(beats.map(\.id)) } }
                            return try await self.proposals(for: beats, round: round, book: book, fetcher: fetcher, sources: await work.blocks.list,
                                                            finder: finder, tally: tally, events: events)
                        }
                    } catch let error where !(error is CancellationError) && !(error is PipelineStop) {
                        // One search that fails (a timeout, a reply that wouldn't parse) leaves the rest of the hunt going.
                        let label = beats.count == 1 ? beats[0].id : "\(beats.first!.id)–\(beats.last!.id)"
                        events(.note("Couldn't search for \(label): \(error.localizedDescription)"))
                        if let note = await inFlight.finish(beats.map(\.id)) { events(.note(note)) }
                        return
                    }
                    try await work.process(found)
                    if let note = await inFlight.finish(beats.map(\.id)) { events(.note(note)) }
                }
            }
            try await group.waitForAll()
        }
    }

    /// Asks the finder about a few beats, with FindGood's own YouTube results to hand, and
    /// records what it proposed. Returns the candidates that need fetching or checking.
    private func proposals(for beats: [Beat], round: Int, book: ProjectBook, fetcher: Fetcher, sources: SourceList, finder: AIPool,
                           tally: HuntTally, events: @escaping @Sendable (Event) -> Void) async throws -> [String] {
        let project = await book.project
        guard let sheet = project.sheet else { return [] }
        let label = beats.count == 1 ? beats[0].id : "\(beats.first!.id)–\(beats.last!.id)"
        // Two new searches a beat, not tried before; one of them inside the channel of an
        // organisation the beat names, when FindGood knows its handle. When YouTube is resting on
        // every route its searches are skipped (and left untried, for next time); the finder still
        // searches the web.
        var listings: [Hunter.Listing] = [], searched: [String: [String]] = [:]
        var youTubeResting = false
        for beat in beats {
            let organisations = SourceList.organisations(beat, sheet: sheet)
            let people = beat.people.compactMap { sheet.person($0)?.name }
            for search in Self.youTubeSearches(beat, tried: Set(project.tried[beat.id] ?? []), sources: sources, organisations: organisations, people: people) {
                if youTubeResting {
                    await tally.skipped("youtube.com")
                    continue
                }
                do {
                    // A stock library's channel, or an uploader blocked for stock watermarks, isn't shown to the finder at all.
                    var found = try await Hunter.searchYouTube(search.query, count: Self.resultsPerSearch, scope: search.scope, fetcher: fetcher)
                        .filter { sources.blocked($0.identity) == nil }
                    for index in found.indices {
                        let verdict = sources.judge(found[index].identity, organisations: organisations)
                        found[index].tier = verdict.tier
                        found[index].tierReason = verdict.reason
                    }
                    // Creators are not a source (Simon, 2026-10-07): the finder never sees their results; nor, for a
                    // landscape video, a vertical one (a Short), which would only be turned away at the door.
                    listings += found.filter { $0.tier != .creator && project.picture?.allows($0.shape, isStill: false) != false }
                    searched[beat.id, default: []].append(search.tried)
                } catch Fetcher.Failure.resting(let site, let until) {
                    youTubeResting = true
                    await tally.skipped(site)
                    events(.note("\(Self.capitalised(Self.siteName(site))) is resting on every route until \(until.formatted(date: .omitted, time: .shortened)); searching elsewhere for \(label)."))
                } catch Fetcher.Failure.blocked(let site, _) {
                    if let until = await fetcher.gate.restingUntil(site) { events(.resting(site: site, until: until)) }
                    break
                } catch {
                    continue
                }
            }
        }
        var seen = Set<String>()
        listings = listings.filter { seen.insert($0.id).inserted }
        // The private Public Domain vault first (Archive #1, docs/PUBLIC_DOMAIN_VAULT.md): straight to Warehouse with a
        // short wait; off the tailnet it gives nothing, is noted once and left alone for a while, and the hunt goes on.
        var vault: [PublicDomainArchive.Shot] = []
        let vaultBase = fetcher.options.publicDomainURL
        if !vaultBase.isEmpty, !(await PublicDomainArchive.unreachable.resting()) {
            vaultSearch: for beat in beats where beat.want != .still {
                var tried = Set(project.tried[beat.id] ?? [])
                let count = HuntEffort.effort(beat) == .dig ? PublicDomainArchive.digSearches : PublicDomainArchive.searchesPerRound
                for _ in 0..<count {
                    guard let query = Hunter.archiveQuery(beat, tried: tried, mark: Hunter.vaultTried) else { break }
                    tried.insert(Hunter.vaultTried(query))
                    do {
                        vault += try await PublicDomainArchive.search(query, years: MovingImageArchive.years(for: beat), count: 8, baseURL: vaultBase)
                        await PublicDomainArchive.unreachable.answered()
                        searched[beat.id, default: []].append(Hunter.vaultTried(query))
                    } catch let error as URLError {
                        await PublicDomainArchive.unreachable.failed()
                        events(.note("The \(PublicDomainArchive.name) couldn't be reached (\(error.localizedDescription)); searching the other archives for \(label)."))
                        break vaultSearch
                    } catch {
                        continue
                    }
                }
            }
        }
        var seenVault = Set<String>()
        vault = vault.filter { seenVault.insert($0.id).inserted }
        // The Moving Image Archive too, right after: footage searched by describing the shot, in the beat's years when it names
        // them; every beat but one whose era starts after 2008, a few searches each (`MovingImageArchive.holds`).
        var archive: [MovingImageArchive.Shot] = []
        archiveSearch: for beat in beats where beat.want != .still && MovingImageArchive.holds(beat) {
            var tried = Set(project.tried[beat.id] ?? [])
            let count = HuntEffort.effort(beat) == .dig ? MovingImageArchive.digSearches : MovingImageArchive.searchesPerRound
            for _ in 0..<count {
                guard let query = Hunter.archiveQuery(beat, tried: tried) else { break }
                tried.insert(Hunter.archiveTried(query))
                do {
                    archive += try await MovingImageArchive.search(query, years: MovingImageArchive.years(for: beat), count: 8, fetcher: fetcher)
                    searched[beat.id, default: []].append(Hunter.archiveTried(query))
                } catch Fetcher.Failure.resting(let site, _) {
                    await tally.skipped(site)
                    break archiveSearch
                } catch Fetcher.Failure.blocked(let site, _) {
                    if let until = await fetcher.gate.restingUntil(site) { events(.resting(site: site, until: until)) }
                    break archiveSearch
                } catch {
                    continue
                }
            }
        }
        var seenShots = Set<String>()
        archive = archive.filter { seenShots.insert($0.id).inserted }
        let known = project.candidates.filter { !Set($0.beats).isDisjoint(with: beats.map(\.id)) }
        let reply = try await Self.ask(finder, Hunter.task(beats: beats, sheet: sheet, project: project, listings: listings, vault: vault, archive: archive, known: known,
                                                           sources: sources)) { events(.note($0)) }
        for (beat, queries) in searched { await book.tried(beat, queries) }
        for beat in beats { await book.tried(beat.id, reply.searched) }
        // Beats the finder gave up on as unfilmable: marked, left out of later rounds, reported as gave_up (hunt-prompts).
        if !reply.unfilmable.isEmpty {
            await book.edit { $0.giveUp(reply.unfilmable) }
            events(.note("\(reply.unfilmable.map(\.beat).joined(separator: ", ")): no camera could show \(reply.unfilmable.count == 1 ? "it" : "them"); given up."))
        }
        // The research's leads go in too, whether or not the finder proposed them.
        let already = Set(project.candidates.map(\.id) + reply.proposals.map { Candidate.key($0.url) })
        let leads = beats.flatMap(Self.leadProposals).filter { !already.contains(Candidate.key($0.url)) }
        if !leads.isEmpty { events(.note("\(label): \(leads.count) of the research's leads to look at.")) }
        var proposals = Self.judged(reply.proposals + leads, listings: listings, sheet: sheet, sources: sources)
        // How each came up: a Public Domain vault shot's search, a Moving Image Archive shot's, else the finder's own web search.
        let vaultShots = Dictionary(vault.map { (Candidate.key($0.url), $0) }, uniquingKeysWith: { a, _ in a })
        let shots = Dictionary(archive.map { (Candidate.key($0.url), $0) }, uniquingKeysWith: { a, _ in a })
        for index in proposals.indices where proposals[index].foundBy == nil {
            let key = Candidate.key(proposals[index].url)
            proposals[index].foundBy = vaultShots[key].map { "Public Domain search “\($0.query)”" }
                ?? shots[key].map { "Moving Image Archive search “\($0.query)”" }
                ?? "The finder's web search"
        }
        // A Short proposed for a landscape video is left before it costs a look (its address says it is vertical).
        let vertical = proposals.filter { $0.media == .video && project.picture?.allows(Hunter.shape(url: $0.url), isStill: false) == false }
        if !vertical.isEmpty {
            proposals.removeAll { proposal in vertical.contains { $0.url == proposal.url } }
            events(.note("\(label): \(vertical.count) vertical video\(vertical.count == 1 ? "" : "s") (a Short) left out: this video is landscape."))
        }
        let ids = await book.propose(proposals)
        events(.note("\(label): \(reply.proposals.count) proposed."))
        return ids
    }

    /// One YouTube search, and how it is kept among the beat's tried searches.
    struct YouTubeSearch: Equatable, Sendable {
        var query: String
        /// A channel's @handle to search inside, or nil for all of YouTube.
        var scope: String?
        var tried: String
    }

    /// YouTube searches a beat a round, at most.
    static let searchesPerRound = 3
    /// Results each search lists for the finder (Simon, 2026-10-17: "incredibly broad with our search, and then just judging
    /// what we get back"): still one light request.
    static let resultsPerSearch = 10

    /// The beat's YouTube searches a round, `searchesPerRound` at most, untried ones in this order (Simon, 2026-10-15:
    /// "surely there are 50 million different Tiger Airways ads and news clips"): its research's searches for its
    /// pictures of footage, best picture first (`FindProject.researchSearches`); then the kind of footage an editor
    /// reaches for (`kindSearches`: the airline's commercials, the person interviewed); then its search ideas (a beat
    /// with readings, its readings' searches, narrowest first: `HuntReadings.queries`). When it names an organisation
    /// whose channel FindGood knows, the last of them is one inside that channel (`@Qantas: qantas a380 farewell`). The
    /// research's searches include ones in the local language for a story from abroad (2026-10-17), so they run here too.
    static func youTubeSearches(_ beat: Beat, tried: Set<String>, sources: SourceList, organisations: [String], people: [String] = []) -> [YouTubeSearch] {
        let ideas = HuntReadings.footage(beat).isEmpty ? beat.queries : HuntReadings.queries(beat)
        var seen = Set<String>()
        // A beat to dig for: more searches, each road of its research first (`HuntEffort`).
        let count = HuntEffort.effort(beat) == .dig ? HuntEffort.digSearches : searchesPerRound
        let queries = (HuntEffort.researchSearches(beat) + kindSearches(beat, people: people) + ideas).filter { seen.insert($0.lowercased()).inserted }
        let fresh = queries.filter { !tried.contains($0) }
        let plain = fresh.prefix(count).map { YouTubeSearch(query: $0, scope: nil, tried: $0) }
        guard let channel = sources.channelSearch(for: organisations) else { return plain }
        let across = Array(plain.prefix(count - 1))
        let freshIdeas = ideas.filter { !tried.contains($0) }
        let text = freshIdeas.first { idea in !across.contains { $0.query == idea } } ?? freshIdeas.first ?? beat.subject?.name ?? channel.org
        let scoped = YouTubeSearch(query: text, scope: channel.handle, tried: "\(channel.handle): \(text)")
        guard !tried.contains(scoped.tried) else { return plain }
        return across + [scoped]
    }

    /// The kind of footage an editor reaches for, as searches: a person interviewed ("Declan Ryan interview"), and an
    /// airline's, company's, airport's or product's commercials ("Tiger Airways commercial").
    static func kindSearches(_ beat: Beat, people: [String]) -> [String] {
        var out: [String] = []
        let person = beat.subject?.kind == .person ? beat.subject?.name : people.first
        if let person, !person.isEmpty { out.append("\(person) interview") }
        if let subject = beat.subject, [.airline, .company, .airport, .product].contains(subject.kind), !subject.name.isEmpty {
            out.append("\(subject.name) commercial")
        }
        return out
    }

    /// The research's leads FindGood can fetch as they are, as proposals for the beat (Simon, 2026-10-15: the researcher
    /// had found two rare interviews of Declan Ryan, and nothing made sure they were looked at): a YouTube or Vimeo
    /// video, a Wikimedia Commons file, or an image file. A page that only holds one (an article, a category) is left
    /// to the finder, which is told to open the leads first.
    static func leadProposals(_ beat: Beat) -> [Hunter.Proposal] {
        (beat.research?.leads ?? []).compactMap { lead in
            let url = lead.url.trimmingCharacters(in: .whitespacesAndNewlines)
            guard url.hasPrefix("http") else { return nil }
            let lower = url.lowercased()
            let video = Candidate.youTubeId(url) != nil || lower.contains("vimeo.com/")
            let image = lower.contains("commons.wikimedia.org/wiki/file:") || lower.contains("upload.wikimedia.org/")
                || [".jpg", ".jpeg", ".png", ".webp"].contains { lower.split(separator: "?").first?.hasSuffix($0) ?? false }
            guard video || image else { return nil }
            var proposal = Hunter.Proposal(url: url, media: video ? .video : .still, beats: [beat.id],
                                           why: "The researcher's lead" + (lead.what.isEmpty ? "" : ": \(lead.what)"))
            proposal.foundBy = "The researcher's lead"
            proposal.level = .show
            proposal.reading = HuntReadings.kinds(beat).first
            return proposal
        }
    }

    /// The finder's proposals with what FindGood knows of each source: the channel from its own
    /// YouTube listing, and its tier for the beats it serves (the finder's own word is only a claim).
    static func judged(_ proposals: [Hunter.Proposal], listings: [Hunter.Listing], sheet: BeatSheet, sources: SourceList) -> [Hunter.Proposal] {
        let byId = Dictionary(listings.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        return proposals.map { proposal in
            var proposal = proposal
            let organisations = Classifier.unique(proposal.beats.compactMap { sheet.beat($0) }.flatMap { SourceList.organisations($0, sheet: sheet) })
            var who = SourceList.Identity(url: proposal.url, title: proposal.title, channel: proposal.channel ?? proposal.publisher,
                                          handle: proposal.channelHandle, sourceKind: proposal.sourceKind)
            if let id = Candidate.youTubeId(proposal.url), let listing = byId[id] {
                who = listing.identity
                proposal.channel = proposal.channel ?? listing.channel
                proposal.channelHandle = listing.handle ?? proposal.channelHandle
                proposal.channelId = listing.channelId
                proposal.verified = listing.verified
                proposal.foundBy = proposal.foundBy ?? Self.foundBy(listing)
            }
            proposal.verdict = sources.judge(who, organisations: organisations)
            proposal.blocked = sources.blocked(who)
            return proposal
        }
    }

    /// How a YouTube listing came up, in words: "YouTube search “…”", or "Searched inside RTÉ News: “…”".
    static func foundBy(_ listing: Hunter.Listing) -> String {
        let parts = listing.query.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
        if parts.count == 2, parts[0].hasPrefix("@") {
            return "Searched inside \(listing.channel ?? parts[0]): “\(parts[1])”"
        }
        return "YouTube search “\(listing.query)”"
    }

    /// The fetch-and-check work for candidates, shared by every hunt in the run.
    struct Work: Sendable {
        let run: FindRun
        let book: ProjectBook
        let fetcher: Fetcher
        let reader: AIPool
        let brief: Brief
        /// The source list as it stands: an uploader the found check blocks is blocked for every hunt in the run at once.
        let blocks: SourceBook
        let locale: Locale?
        let onDrive: [String: String]
        let events: @Sendable (Event) -> Void
        let fetchLimit: Limiter
        let checkLimit: Limiter
        /// A site's turn is taken before a fetch slot, so clips queued for one busy site never hold
        /// slots another site could use.
        let siteLimits: SiteLimits
        /// Reading fetched files into the library (scenes, contact sheets, transcript), apart from the
        /// download places (`DownloadSlots`), so a busy Mac never piles up more than a few at once.
        let tally: HuntTally
        /// (A `var` with a default, so callers that build a Work themselves needn't name it.)
        var readLimit = Limiter(4)
        /// Gather's live board for a hunt (`HuntBoard`); nil for work nobody watches.
        var board: HuntBoard? = nil

        func process(_ ids: [String]) async throws {
            try await withThrowingTaskGroup(of: Void.self) { group in
                for id in Set(ids) { group.addTask { try await one(id) } }
                try await group.waitForAll()
            }
        }

        /// One candidate, by one worker at a time: another hunt proposing the same video while
        /// it's in hand only adds its beats, and they're checked when this pass ends.
        func one(_ id: String) async throws {
            guard await book.claim(id) else { return }
            do {
                repeat {
                    try await pass(id)
                } while await book.finish(id)
            } catch {
                await book.release(id)
                throw error
            }
        }

        private func pass(_ id: String) async throws {
            guard let found = await book.project.candidate(id), found.blocked == nil else { return }
            // A stock library, or an uploader blocked since it was proposed: never fetched or checked.
            if found.status == .proposed || found.status == .fetched, let why = await blocks.list.blocked(found.identity) {
                await block(found, why: why)
                return
            }
            var ready = found
            if found.status == .proposed {
                // A site resting on every route isn't waited for: the clip is parked for later.
                let site = HostGate.site(found.url)
                if let until = await fetcher.gate.wakes(site, among: fetcher.routes) {
                    await park(found, site: site, until: until)
                    return
                }
                // The site's turn and a fetch slot are held for the download only (`DownloadSlots`).
                await board?.waiting(found)
                let slots = await DownloadSlots.take([await siteLimits.limiter(site), fetchLimit])
                let step: FetchStep
                do {
                    // Its beats got what they need while it waited for its turn: not downloaded.
                    if await skipDone(id) { step = .skipped }
                    else { step = try await fetch(found, downloaded: { await slots.give(); await board?.reading(id) }).map(FetchStep.fetched) ?? .failed }
                } catch { await slots.give(); await board?.fetched(id, problem: nil); throw error }
                await slots.give()
                switch step {
                case .failed: await board?.fetched(id, problem: await book.project.candidate(id)?.problem)
                default: await board?.fetched(id, problem: nil)
                }
                switch step {
                case .skipped:
                    return
                case .failed:
                    // A newsroom page with several videos: each is its own candidate now.
                    let expanded = await book.takeExpanded(id)
                    if !expanded.isEmpty { try await process(expanded) }
                    return
                case .fetched(let fetched):
                    ready = fetched
                }
            }
            // A clip checked before and offered for more beats keeps its record and verdicts: only the
            // beats its check never judged are looked at (`check`).
            guard ready.status == .fetched || !ready.unjudged.isEmpty else { return }
            let candidate = ready
            await board?.checkQueued(candidate)
            do {
                try await checkLimit.with {
                    // Its beats got what they need while it waited: not looked at, left for Hunt Again.
                    if await skipDone(id) { return }
                    await board?.checking(id)
                    try await check(candidate)
                }
            } catch { await board?.checked(id); throw error }
            await board?.checked(id)
        }

        /// What came of waiting for a download slot.
        enum FetchStep: Sendable { case skipped, failed, fetched(Candidate) }

        /// Skip-when-done (Simon, 2026-10-07): every beat the candidate would be fetched or checked for
        /// already has what it needs, so the download (or the look) is left undone and the candidate
        /// stays as it is, a proposal (or fetched, unchecked) for Hunt Again. Never skips a clip being
        /// checked again (a stale or sent clip's second look).
        func skipDone(_ id: String) async -> Bool {
            guard await !book.isRechecking(id) else { return false }
            let project = await book.project
            guard let candidate = project.candidate(id), FindRun.beatsAllDone(candidate, in: project) else { return false }
            await book.leaveForLater(id, why: candidate.status == .proposed
                                     ? "Not fetched: its beats had what they need by then. Hunt Again can take it."
                                     : "Not checked: its beats had what they need by then. Hunt Again can take it.")
            events(.note("\(candidate.title ?? candidate.url): left for later, its beats have what they need."))
            return true
        }

        /// Into the library as a record; nil when it couldn't be (the reason is on the candidate).
        func fetch(_ candidate: Candidate, downloaded: @escaping @Sendable () async -> Void = {}) async throws -> Candidate? {
            var candidate = candidate
            let library = run.library
            if let recordId = onDrive[candidate.id], let record = try? library.record(recordId) {
                if let origin = record.origin { candidate.takeSource(from: origin) }
                // A meme you saved: hunts never offer one (docs/OWN_MEDIA.md section 3).
                if record.isMeme {
                    candidate.status = .skipped
                    candidate.problem = FindRun.memeProblem
                    candidate.parked = nil
                    await book.put(candidate)
                    return nil
                }
                // In the library already, and vertical: never checked for a landscape video.
                if !record.fits(await book.project.picture) {
                    candidate.status = .skipped
                    candidate.problem = FindRun.verticalProblem
                    candidate.parked = nil
                    await book.put(candidate)
                    return nil
                }
                // A creator's clip already in the library stays there, never used for a hunt.
                if candidate.knownTier == .creator {
                    candidate.status = .skipped
                    candidate.problem = FindRun.creatorProblem(candidate.tierReason)
                    candidate.parked = nil
                    await book.put(candidate)
                    return nil
                }
                candidate.recordId = recordId
                // Proposed from the web, but found for an earlier video: the found library's.
                candidate.fromLibrary = true
                candidate.status = .fetched
                await book.put(candidate)
                return candidate
            }
            // A creator's video (Tier 3) is left on the web without spending a request on it: creators
            // are not a source (Simon, 2026-10-07).
            if candidate.knownTier == .creator {
                candidate.status = .skipped
                candidate.problem = FindRun.creatorProblem(candidate.tierReason)
                candidate.parked = nil
                await book.put(candidate)
                return nil
            }
            let project = await book.project
            let folder = library.root.appendingPathComponent("Found", isDirectory: true).appendingPathComponent(project.id, isDirectory: true)
            var attempts = 0
            let id = candidate.id
            while true {
                attempts += 1
                try Task.checkCancellation()
                await board?.trying(id, attempt: attempts)
                do {
                    events(.note("Fetching \(candidate.title ?? candidate.url)…" + (attempts > 1 ? " (try \(attempts))" : "")))
                    var fetched = try await fetcher.fetch(candidate, into: folder, judge: await judge(candidate, project: project), downloaded: downloaded) { [board] stage in
                        await board?.stage(id, stage)
                    }
                    await downloaded()
                    // A small photo-round still: under 500 pixels, AI enhanced for an old subject or left out; else, where
                    // Real-ESRGAN is installed and it is on, made bigger without inventing anything. The original is kept beside it.
                    if fetched.media == .still, candidate.photoRound == true {
                        let name = candidate.title ?? candidate.url
                        let old = candidate.beats.contains { project.sheet?.beat($0).map { StillSize.isOld($0, sheet: project.sheet) } ?? false }
                        // Only a beat with no footage is worth an AI redraw (about a minute and 20,000 tokens); a backup isn't.
                        let only = candidate.beats.contains { id in project.sheet?.beat(id).map { PhotoRound.hasNoFootage($0, in: project) } ?? false }
                        switch await StillEnhance.run(fetched.file, old: old, backup: !only, with: run.options.enhancing) {
                        case .enhanced(let done):
                            fetched.file = done.file
                            candidate.upscaled = done.label
                            let made = StillSize.words(width: done.madeWidth, height: done.madeHeight)
                            fetched.info.notes = [fetched.info.notes, "\(done.label) to \(made) by \(run.options.enhancing?.engine ?? "AI"): details may be invented; "
                                                  + "the original is beside it: \(done.original.lastPathComponent)"].compactMap { $0 }.joined(separator: " ")
                            events(.note("\(name): \(done.label) to \(made) (\(run.options.enhancing?.engine ?? "AI"), \(Int(done.seconds.rounded())) s)."))
                        case .dropped(let why):
                            events(.note("\(name): \(why)"))
                            throw Fetcher.Failure.smallStill(why)
                        case .asItIs:
                            if run.options.upscaleRare, let done = try? await StillUpscale.upscale(fetched.file, below: run.options.stillMinPixels) {
                                fetched.file = done.file
                                candidate.upscaled = done.label
                                fetched.info.notes = [fetched.info.notes, "\(done.label) (\(done.engine), nothing invented); the original is beside it: \(done.original.lastPathComponent)"]
                                    .compactMap { $0 }.joined(separator: " ")
                                events(.note("\(name): \(done.label) (\(done.engine))."))
                            }
                        }
                    }
                    let record: ClipRecord
                    do {
                        let wanted = candidate
                        record = try await readLimit.with { try await ingest(fetched, candidate: wanted, project: project) }
                    } catch {
                        // Not in the library after all (stopped, or unreadable): the file goes, so a
                        // later try doesn't leave a twin beside it.
                        try? FileManager.default.removeItem(at: fetched.file)
                        throw error
                    }
                    candidate.recordId = record.id
                    candidate.media = fetched.media
                    candidate.durationSeconds = record.media?.durationSeconds
                    candidate.title = candidate.title ?? fetched.info.title
                    candidate.takeSource(from: fetched.info)
                    candidate.status = .fetched
                    candidate.problem = nil
                    await book.put(candidate, fetched: true)
                    return candidate
                } catch Fetcher.Failure.resting(let site, let until) {
                    await park(candidate, site: site, until: until)
                    return nil
                } catch Fetcher.Failure.blocked(let site, let detail) {
                    if let until = await fetcher.gate.restingUntil(site) { events(.resting(site: site, until: until)) }
                    // The next try goes out the next route; with every route resting, it parks.
                    if attempts <= 2 * fetcher.routes.count + 1 {
                        events(.note("\(candidate.title ?? candidate.url): \(site) pushed back (\(detail)); trying again on the next route."))
                        await board?.retry(id, why: "\(site) pushed back")
                        continue
                    }
                    candidate.status = .failed
                    candidate.problem = "\(site) kept refusing: \(detail)"
                } catch Fetcher.Failure.routeDown(let name) {
                    events(.note("\(name) can't be reached; it's skipped for a few minutes."))
                    if attempts <= 2 * fetcher.routes.count + 1 {
                        await board?.retry(id, why: "\(name) can't be reached")
                        continue
                    }
                    candidate.status = .failed
                    candidate.problem = "\(name) can't be reached."
                } catch Fetcher.Failure.tooLong(let seconds) {
                    candidate.status = .skipped
                    candidate.durationSeconds = seconds
                    candidate.problem = Fetcher.Failure.tooLong(seconds).localizedDescription
                } catch Fetcher.Failure.stock(let why) {
                    candidate.status = .skipped
                    candidate.blocked = why
                    candidate.problem = why
                } catch Fetcher.Failure.smallStill(let why) {
                    // Too small to use: deleted again, never checked.
                    candidate.status = .skipped
                    candidate.problem = why
                } catch Fetcher.Failure.vertical(let why) {
                    // Vertical, for a landscape video: left on the web (or thrown out once fetched), never checked.
                    candidate.status = .skipped
                    candidate.problem = why
                } catch Fetcher.Failure.creator(let why) {
                    // Left on the web for good: the site showed it is a creator's.
                    candidate.status = .skipped
                    candidate.tier = .creator
                    candidate.tierReason = why
                    candidate.problem = FindRun.creatorProblem(why)
                } catch Fetcher.Failure.gallery(let videos, let credit) {
                    candidate.status = .skipped
                    candidate.problem = Fetcher.Failure.gallery(videos, credit: credit).localizedDescription
                    candidate.parked = nil
                    await book.put(candidate)
                    await book.expand(candidate.id, videos: videos, credit: credit)
                    events(.note("\(candidate.title ?? candidate.url): \(videos.count) videos on the page, each fetched on its own."))
                    return nil
                } catch Fetcher.Failure.signIn(let note) {
                    // Not a failure to hide: the creator fetches it by hand.
                    candidate.status = .skipped
                    candidate.problem = note
                    events(.note(note))
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    candidate.status = .failed
                    candidate.problem = error.localizedDescription
                }
                if candidate.status == .failed {
                    events(.note("Couldn't fetch \(candidate.title ?? candidate.url): \(candidate.problem ?? "no reason given")"))
                }
                // Settled, one way or the other: no longer waiting.
                candidate.parked = nil
                await book.put(candidate)
                return nil
            }
        }

        /// How the fetcher judges a candidate's source: the organisations its beats name. A creator's
        /// video is never fetched (`creatorsToo` stays off).
        func judge(_ candidate: Candidate, project: FindProject) async -> Fetcher.Judge {
            let beats = candidate.beats.compactMap { project.sheet?.beat($0) }
            let organisations = Classifier.unique(beats.flatMap { SourceList.organisations($0, sheet: project.sheet) })
            var judge = Fetcher.Judge(sources: await blocks.list, organisations: organisations)
            // A landscape video's hunt turns a vertical video away: by the site's size before the download, by the file's after.
            judge.picture = project.picture
            // A still too small for the video is turned away once its file shows its size (`StillSize`).
            judge.stillMinPixels = run.least(for: candidate, project: project)
            return judge
        }

        /// Never used, and why; left where it was (unfetched, or in the library unchecked).
        func block(_ candidate: Candidate, why: String) async {
            var candidate = candidate
            candidate.status = candidate.status == .proposed ? .skipped : .checked
            candidate.matches = []
            candidate.blocked = why
            candidate.problem = why
            candidate.parked = nil
            await book.put(candidate)
            events(.note("\(candidate.title ?? candidate.url): \(why)."))
        }

        /// Left for later rather than waited for: still proposed, marked with its site, and said so.
        func park(_ candidate: Candidate, site: String, until: Date) async {
            var candidate = candidate
            candidate.parked = site
            candidate.problem = "Fetched later: \(FindRun.siteName(site)) is resting on every route until \(until.formatted(date: .omitted, time: .shortened))."
            await book.put(candidate)
            await tally.rested(site)
            events(.parked(site: site, until: until))
        }

        /// The fetched file as an Overlay record: its media, the free local facts, transcript and
        /// sheet for a video; the picture as its own sheet for a still. Where it came from goes on it.
        func ingest(_ fetched: Fetcher.Fetched, candidate: Candidate, project: FindProject) async throws -> ClipRecord {
            let library = run.library
            let values = try fetched.file.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            let relative = String(fetched.file.standardizedFileURL.path.dropFirst(library.root.path.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            let source = ClipRecord.Source(root: library.root.path, relativePath: relative, byteSize: Int64(values.fileSize ?? 0),
                                           modified: values.contentModificationDate ?? Date())
            let id = try Fingerprint.id(of: fetched.file, byteSize: source.byteSize)
            var record: ClipRecord
            // The record as read (or as the free pass saved it): the save below lays only this step's changes over it.
            var read: ClipRecord?
            if fetched.media == .still {
                read = try library.record(id)
                record = read ?? ClipRecord(id: id, source: source)
                record.source = source
                record.media = try FoundCheck.stillSheet(fetched.file, to: library.sheetURL(id))
                record.sheet = FoundCheck.stillLayout()
            } else {
                var options = Pipeline.Options()
                options.localOnly = true
                options.sheetPlan = .paged
                options.transcribe = run.options.transcribe || (run.options.transcribeVoices && Quotes.wantsVoice(candidate, sheet: project.sheet))
                (record, _) = try await Pipeline(library: library, options: options).process(SourceFile(url: fetched.file, source: source), brief: brief, ai: nil, locale: locale, knownId: id)
                read = record
                // The folder is the project, not a camera; found footage has no camera of ours.
                record.facts?.camera = ""
                // Split into its shots at once (docs/SHOT_LANGUAGE.md), so its options start and end on real cuts,
                // framed clear of any logo bug or captions. Free and local; the AI describes them later. A video
                // that can't be split is offered as before.
                if ShotIndexer.needsFinding(record), let media = record.media,
                   let found = try? await ShotFinder.find(url: fetched.file, media: media, own: false, coarseChanges: record.facts?.visual?.changes ?? []) {
                    record.shotIndex = found.index
                    ShotPrints.save(found.prints, id: id, in: library)
                    // Small solid logos painted out into a copy beside it, which its options use (`ShotCleaner`).
                    if ShotCleaner.due(record, file: fetched.file), let painted = try? await ShotIndexer.clean(record, file: fetched.file, library: library) {
                        record = painted
                    }
                }
            }
            var origin = ClipRecord.Origin(url: candidate.url)
            origin.publisher = fetched.info.publisher ?? candidate.publisher ?? fetched.info.uploader
            origin.channel = fetched.info.channel ?? candidate.channel
            origin.title = fetched.info.title ?? candidate.title
            origin.published = fetched.info.published ?? candidate.published
            origin.project = project.id
            origin.sourceKind = candidate.sourceKind ?? (fetched.info.publisher != nil ? "archive" : nil)
            origin.credit = fetched.info.credit ?? candidate.credit
            origin.channelId = fetched.info.channelId ?? candidate.channelId
            origin.handle = fetched.info.handle ?? candidate.handle
            origin.verified = fetched.info.verified ?? candidate.verified
            origin.followers = fetched.info.followers
            origin.tier = fetched.info.tier ?? candidate.tier
            origin.tierReason = fetched.info.tierReason ?? candidate.tierReason
            origin.foundBy = candidate.foundBy
            origin.page = candidate.foundOn
            if let notes = fetched.info.notes { origin.notes = notes }
            else if Candidate.key(fetched.info.url) != candidate.id { origin.notes = "Video: \(fetched.info.url)" }
            record.origin = origin
            record.library = ClipRecord.LibraryCopy(relativePath: relative, copiedAt: Date())
            record.problem = nil
            return try library.save(record, changedFrom: read)
        }

        func check(_ candidate: Candidate) async throws {
            // As it is now: beats may have joined while it waited for its turn.
            var candidate = await book.project.candidate(candidate.id) ?? candidate
            // Checked, or its problem noted: either way no longer waiting.
            candidate.parked = nil
            let library = run.library
            guard let recordId = candidate.recordId, var record = try library.record(recordId) else {
                candidate.status = .failed
                candidate.problem = "The fetched file's record is missing."
                await book.put(candidate)
                return
            }
            let checkedFrom = record
            let project = await book.project
            guard let sheet = project.sheet else { return }
            // The last door (`FoundCheck`): a vertical video is never looked at for a landscape video.
            guard record.fits(project.picture) else {
                candidate.status = .skipped
                candidate.problem = FindRun.verticalProblem
                await book.put(candidate)
                return
            }
            let beats = candidate.beats.compactMap { sheet.beat($0) }
            guard !beats.isEmpty else {
                candidate.status = .checked
                await book.put(candidate)
                return
            }
            // Checked before and offered for more beats (Simon, 2026-10-07): the record and its
            // verdicts stand, and only the beats its check never judged are asked about.
            let partial = candidate.status == .checked && !candidate.unjudged.isEmpty && record.classification != nil
            let judging = partial ? candidate.unjudged.compactMap { sheet.beat($0) } : beats
            // A long video often has something for other beats too: on a first check every beat is
            // offered, so each stretch lands where it fits, not only where the finder aimed it.
            let others = partial ? [] : sheet.beats.filter { !$0.skip && !candidate.beats.contains($0.id) }
            events(.note("Checking \(record.origin?.title ?? record.source.filename)\(partial ? " for \(judging.count) more beat\(judging.count == 1 ? "" : "s")" : "")…"))
            do {
                let (reply, ai, usage) = try await FindRun.askWithUsage(reader,
                    // Fit only when the library's description is kept anyway (`keepingDescription`) (hunt-prompts).
                    FoundCheck.task(record: record, sheets: library.sheetURLs(record), brief: brief, beats: judging, others: others, sheet: sheet,
                                    describe: record.classification?.description.isEmpty ?? true, hint: candidate.startHint))
                let fresh = Classifier.classification(reply.clip, ai: ai, brief: brief, usage: usage, promptVersion: FoundCheck.promptVersion)
                record.classification = reply.hasStockWatermark ? fresh : FindRun.keepingDescription(record.classification, fresh)
                // What kind of video it is, kept on the record so the found library knows it next time.
                if let kind = reply.videoKind, record.origin != nil, kind != .photo { record.origin?.videoKind = kind }
                candidate.videoKind = reply.videoKind ?? candidate.videoKind
                record.problem = nil
                // The check took a while: only its verdict is laid over the record as it is now.
                record = try library.save(record, changedFrom: checkedFrom)
                if reply.hasStockWatermark {
                    // Thrown out, whatever the AI's tier: no beats, never offered, and its uploader blocked.
                    var who = candidate.identity
                    if let origin = record.origin {
                        who.channel = who.channel ?? origin.channel ?? origin.publisher
                        who.channelId = who.channelId ?? origin.channelId
                        who.handle = who.handle ?? origin.handle
                    }
                    let uploader = await blocks.block(who, library: library) ? who.channel ?? who.handle ?? SourceList.domain(who.url) : nil
                    candidate.status = .checked
                    candidate.matches = []
                    candidate.blocked = FoundCheck.stockReason + (uploader.map { "; \($0) is blocked from now on" } ?? "")
                    candidate.problem = candidate.blocked
                    events(.note("\(record.origin?.title ?? record.source.filename): \(candidate.blocked!)."))
                    await book.put(candidate)
                    return
                }
                if candidate.knownTier != .media, FoundCheck.looksLikeACreators(reply) {
                    // A video that turns out to be a creator's own (the creator in frame, a vlog) or a spotter's: a creator's
                    // clip after all (Tier 4), never offered or counted (Simon, 2026-10-12 and 2026-10-15). An interview isn't one.
                    candidate.tier = .creator
                    candidate.tierReason = FoundCheck.creatorReason(reply)
                    candidate.status = .checked
                    candidate.matches = []
                    candidate.problem = FindRun.creatorProblem(candidate.tierReason)
                    events(.note("\(record.origin?.title ?? record.source.filename): \(candidate.problem!)."))
                    await book.put(candidate)
                    return
                }
                let judged = Set(judging.map(\.id))
                if partial {
                    candidate.matches = candidate.matches.filter { !judged.contains($0.beat) } + reply.matches.filter { judged.contains($0.beat) }
                    candidate.checkedBeats = Classifier.unique((candidate.checkedBeats ?? []) + judging.map(\.id))
                } else {
                    candidate.matches = reply.matches
                    candidate.checkedBeats = (beats + others).map(\.id)
                }
                // Beats it turned out to serve join the ones it was proposed for.
                candidate.beats = Classifier.unique(candidate.beats + reply.matches.filter { $0.fit.counts }.map(\.beat))
                candidate.status = .checked
                candidate.problem = nil
                events(.note(Self.verdict(record.origin?.title ?? record.source.filename, matches: reply.matches.filter { judged.contains($0.beat) || !partial },
                                          by: ai.modelLabel)))
            } catch let error as CodexVisionError {
                if case .rateLimited(let detail) = error { throw PipelineStop.rateLimited(detail) }
                // A clip checked before keeps its standing; its new beats wait for another look.
                if !partial { candidate.problem = "Couldn't check it: \(error.localizedDescription)" }
                events(.note("Couldn't check \(record.origin?.title ?? record.source.filename): \(error.localizedDescription)"))
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                if !partial { candidate.problem = "Couldn't check it: \(error.localizedDescription)" }
                events(.note("Couldn't check \(record.origin?.title ?? record.source.filename): \(error.localizedDescription)"))
            }
            await book.put(candidate)
        }

        /// The check's verdict in the log: "Air India 787 landing: B012 exact, B013 close (Sonnet 5.5)", or
        /// that it fits none of its beats.
        static func verdict(_ title: String, matches: [Candidate.BeatMatch], by model: String) -> String {
            let fits = matches.filter { $0.fit != .none }.map { "\($0.beat) \($0.fit.rawValue)" }
            return "\(title): " + (fits.isEmpty ? "fits none of its beats" : fits.joined(separator: ", ")) + " (checked by \(model))"
        }
    }

    /// "Codex GPT-6.1 Sol · medium": who does a job, for the live board.
    public static func words(_ choice: AIChoice) -> String { "\(choice.cli.displayName) \(choice.summary)" }

    /// The found check's classification for a clip, keeping the library's description when it
    /// already has one (Simon, 2026-10-07): a found-library clip looked at for new beats isn't
    /// described again. Only the check's version moves on, and what the old one left empty (the
    /// people it names, say) is filled in.
    static func keepingDescription(_ old: ClipRecord.Classification?, _ fresh: ClipRecord.Classification) -> ClipRecord.Classification {
        guard var kept = old, !kept.description.isEmpty else { return fresh }
        kept.promptVersion = fresh.promptVersion
        for (key, values) in fresh.facets where !values.isEmpty && (kept.facets[key] ?? []).isEmpty { kept.facets[key] = values }
        return kept
    }

    /// Why a creator's clip was left on the web, as the creator reads it.
    /// Why a vertical clip is left out of a landscape video's hunt.
    static let verticalProblem = "Vertical video: this video is landscape, so it isn’t used."

    static func creatorProblem(_ why: String?) -> String {
        "Left on the web: creators aren't a source" + (why.map { " (\($0))" } ?? "") + "."
    }

    /// Every beat the candidate would be fetched or checked for is done (`FindProject.satisfied`):
    /// the beats its check never judged, for a clip checked before; else all of its beats.
    static func beatsAllDone(_ candidate: Candidate, in project: FindProject) -> Bool {
        guard let sheet = project.sheet else { return false }
        let ids = candidate.status == .checked ? candidate.unjudged : candidate.beats
        let beats = ids.compactMap { sheet.beat($0) }.filter { !$0.skip }
        guard !beats.isEmpty else { return false }
        return beats.allSatisfy { project.satisfied($0) }
    }

    // MARK: AI

    static func pool(_ primary: AIChoice, _ fallback: AIChoice?, web: Bool) async throws -> AIPool {
        var first: AIClient?, second: AIClient?
        if let installation = await CodexVision.detect(primary.cli), installation.isReady {
            first = AIClient(installation: installation, options: primary.options, timeout: web ? 900 : 600, web: web)
        }
        if let fallback, fallback.cli != primary.cli, let installation = await CodexVision.detect(fallback.cli), installation.isReady {
            second = AIClient(installation: installation, options: fallback.options, timeout: web ? 900 : 600, web: web)
        }
        guard let client = first ?? second else {
            throw FindGoodError.invalid("Neither \(primary.cli.displayName) nor \(fallback?.cli.displayName ?? "a fallback") was found. Install one and sign in.")
        }
        return AIPool(primary: client, fallback: first == nil ? nil : second)
    }

    /// Runs a task on the pool's current AI, moving to the fallback on a usage limit.
    static func ask<Output: Sendable>(_ pool: AIPool, _ task: CodexTask<Output>, note: (String) -> Void) async throws -> Output {
        try await askWithUsage(pool, task, note: note).0
    }

    static func askWithUsage<Output: Sendable>(_ pool: AIPool, _ task: CodexTask<Output>, note: (String) -> Void = { _ in }) async throws -> (Output, AIClient, AIClient.Usage) {
        while true {
            let ai = await pool.current
            do {
                let (output, usage) = try await ai.perform(task)
                return (output, ai, usage)
            } catch CodexVisionError.rateLimited(let detail) {
                guard let next = await pool.exhausted(ai) else { throw PipelineStop.rateLimited(detail) }
                if next.switched { note("\(ai.installation.cli.displayName) hit its usage limit; carrying on with \(next.client.installation.cli.displayName).") }
            }
        }
    }
}

/// The project while a hunt works on it: every change saved to the drive at once and reported,
/// so the app shows progress live and a stop loses nothing.
public actor ProjectBook {
    public private(set) var project: FindProject
    private let store: FindProjects
    private let events: @Sendable (FindRun.Event) -> Void
    private var runIndex: Int?

    public init(_ project: FindProject, store: FindProjects, events: @escaping @Sendable (FindRun.Event) -> Void) {
        self.project = project; self.store = store; self.events = events
    }

    private func changed() {
        try? store.save(project)
        events(.project(project))
    }

    /// The creator's edits while a hunt runs go through here, so neither side writes over the other.
    public func edit(_ change: @Sendable (inout FindProject) -> Void) {
        change(&project)
        changed()
    }

    func startRun() {
        // A run the app or the command line never got to finish (it quit, or crashed) stopped then.
        for index in project.runs.indices where project.runs[index].status == .running {
            project.runs[index].status = .stopped
            project.runs[index].note = project.runs[index].note ?? "ended without finishing"
        }
        project.runs.append(FindProject.Run())
        runIndex = project.runs.count - 1
        changed()
    }

    func finishRun(_ status: FindProject.Run.Status, note: String?) {
        guard let index = runIndex else { return }
        project.runs[index].status = status
        project.runs[index].finished = Date()
        project.runs[index].note = note
        changed()
    }

    func tried(_ beat: String, _ queries: [String]) {
        guard !queries.isEmpty else { return }
        project.tried[beat] = Classifier.unique((project.tried[beat] ?? []) + queries)
        changed()
    }

    /// Candidates a worker has in hand, and those given new beats meanwhile.
    private var inHand: Set<String> = []
    private var again: Set<String> = []
    /// Candidates being checked again in full (`recheck`): never skipped as done.
    private var rechecking: Set<String> = []

    func isRechecking(_ id: String) -> Bool { rechecking.contains(id) }

    /// True when the caller may work on the candidate; false when another worker has it.
    func claim(_ id: String) -> Bool { inHand.insert(id).inserted }

    /// A pass is done: true (and the candidate is still the caller's) when beats were added
    /// meanwhile, so it should be checked again for them.
    func finish(_ id: String) -> Bool {
        if again.remove(id) != nil, let index = project.candidates.firstIndex(where: { $0.id == id }) {
            // Checked: it stays checked, and the next pass looks only at the beats its check never
            // judged (none: nothing to do). Checked before `checkedBeats` was kept: checked again.
            if project.candidates[index].status == .checked, project.candidates[index].blocked == nil, project.candidates[index].checkedBeats == nil {
                project.candidates[index].status = .fetched
            }
            return true
        }
        inHand.remove(id)
        rechecking.remove(id)
        return false
    }

    func release(_ id: String) {
        inHand.remove(id)
        again.remove(id)
        rechecking.remove(id)
    }

    /// Skip-when-done: the candidate is left as it is, for Hunt Again, with why (a checked one keeps its standing).
    func leaveForLater(_ id: String, why: String) {
        guard let index = project.candidates.firstIndex(where: { $0.id == id }) else { return }
        if project.candidates[index].status != .checked { project.candidates[index].problem = why }
        project.candidates[index].parked = nil
        changed()
    }

    /// A checked candidate offered for `added` beats: true when its check judged them all already,
    /// so its verdicts stand and nothing is looked at again. One checked before `checkedBeats` was
    /// kept takes its beats and matches as what it was judged for.
    private func judgedAlready(_ index: Int, _ added: [String]) -> Bool {
        guard project.candidates[index].status == .checked else { return false }
        if project.candidates[index].checkedBeats == nil {
            project.candidates[index].checkedBeats = Classifier.unique(project.candidates[index].beats + project.candidates[index].matches.map(\.beat))
        }
        let judged = Set(project.candidates[index].checkedBeats ?? [])
        return added.allSatisfy(judged.contains)
    }

    /// New proposals become candidates; one already known gains the new beats (and is checked
    /// again for them). Returns the ids with work to do, each once.
    func propose(_ proposals: [Hunter.Proposal]) -> [String] {
        var work: [String] = []
        for proposal in proposals {
            let key = Candidate.key(proposal.url)
            if let index = project.candidates.firstIndex(where: { $0.id == key }) {
                let added = proposal.beats.filter { !project.candidates[index].beats.contains($0) }
                guard !added.isEmpty, project.candidates[index].blocked == nil else { continue }
                label(index, proposal.reading, beats: added)
                // Checked already for these beats (its first check judged the whole sheet): the
                // verdicts stand, nothing is looked at again (Simon, 2026-10-07).
                let judged = judgedAlready(index, added)
                project.candidates[index].beats += added
                if judged { continue }
                if inHand.contains(key) {
                    again.insert(key)
                    continue
                }
                // A checked clip stays checked: the run looks only at its new beats.
                let status = project.candidates[index].status
                if [.proposed, .fetched, .checked].contains(status), !work.contains(key) { work.append(key) }
            } else {
                var candidate = Candidate(url: proposal.url, media: proposal.media, beats: proposal.beats)
                candidate.title = proposal.title
                candidate.publisher = proposal.publisher
                candidate.channel = proposal.channel
                candidate.published = proposal.published
                candidate.sourceKind = proposal.sourceKind
                candidate.why = proposal.why
                candidate.foundBy = proposal.foundBy
                candidate.startHint = proposal.start
                candidate.handle = proposal.channelHandle
                candidate.channelId = proposal.channelId
                candidate.verified = proposal.verified
                candidate.tier = proposal.verdict?.tier
                candidate.tierReason = proposal.verdict?.reason
                candidate.readings = Self.readings(proposal.reading, beats: proposal.beats, sheet: project.sheet)
                // A web photo's file keeps the page it is on, as where it came from.
                candidate.foundOn = proposal.page
                if candidate.tier == .creator {
                    // On the record, so it isn't proposed again; never fetched (creators aren't a source).
                    candidate.status = .skipped
                    candidate.problem = FindRun.creatorProblem(candidate.tierReason)
                    project.candidates.append(candidate)
                    continue
                }
                if let why = proposal.blocked {
                    // On the record, so it isn't proposed again; never fetched.
                    candidate.status = .skipped
                    candidate.blocked = why
                    candidate.problem = why
                    project.candidates.append(candidate)
                    continue
                }
                project.candidates.append(candidate)
                work.append(key)
            }
        }
        changed()
        return work
    }

    /// The reading a proposal answers, for those of its beats that have it: `[beat: kind]`, nil when none.
    static func readings(_ kind: Beat.Reading.Kind?, beats: [String], sheet: BeatSheet?) -> [String: String]? {
        guard let kind else { return nil }
        let labelled = beats.filter { id in sheet?.beat(id).map { HuntReadings.kinds($0).contains(kind) } ?? false }
        return labelled.isEmpty ? nil : Dictionary(labelled.map { ($0, kind.rawValue) }, uniquingKeysWith: { a, _ in a })
    }

    /// Notes the reading a known candidate was proposed again for, for its new beats.
    private func label(_ index: Int, _ kind: Beat.Reading.Kind?, beats: [String]) {
        guard let more = Self.readings(kind, beats: beats, sheet: project.sheet) else { return }
        project.candidates[index].readings = (project.candidates[index].readings ?? [:]).merging(more) { old, _ in old }
    }

    /// A clip already in the library, offered for `beats`: a new candidate ready to check, or more
    /// beats for one the project has. Returns its id when it needs checking.
    /// `readings`: the reading it was picked for, by beat (`FindRun.foundReadings`).
    func adopt(url: String, recordId: String, media: Candidate.Media, origin: ClipRecord.Origin?, beats: [String],
               readings: [String: String] = [:]) -> String? {
        let key = Candidate.key(url)
        let picked = readings.filter { beats.contains($0.key) }
        if let index = project.candidates.firstIndex(where: { $0.id == key }) {
            let added = beats.filter { !project.candidates[index].beats.contains($0) }
            guard !added.isEmpty, project.candidates[index].decision != .reject, project.candidates[index].blocked == nil else { return nil }
            let fresh = picked.filter { added.contains($0.key) }
            if !fresh.isEmpty { project.candidates[index].readings = (project.candidates[index].readings ?? [:]).merging(fresh) { old, _ in old } }
            let judged = judgedAlready(index, added)
            project.candidates[index].beats += added
            if project.candidates[index].recordId == nil { project.candidates[index].recordId = recordId }
            if let origin { project.candidates[index].takeSource(from: origin) }
            if project.candidates[index].status == .failed { project.candidates[index].status = .fetched }
            changed()
            // A checked clip keeps its verdicts; only beats its check never judged are looked at.
            if project.candidates[index].status == .checked { return judged ? nil : key }
            return project.candidates[index].status == .fetched ? key : nil
        }
        var candidate = Candidate(url: url, media: media, beats: beats)
        candidate.title = origin?.title
        if let origin { candidate.takeSource(from: origin) }
        candidate.recordId = recordId
        candidate.status = .fetched
        candidate.fromLibrary = true
        if !picked.isEmpty { candidate.readings = picked }
        candidate.why = "Already in the Overlay library"
        candidate.foundBy = "Already in the Overlay library" + (origin?.foundBy.map { " (first by \($0.prefix(1).lowercased() + $0.dropFirst()))" } ?? "")
        project.candidates.append(candidate)
        changed()
        return key
    }

    /// Videos found on a newsroom page, waiting to be taken up as candidates of their own.
    private var expanded: [String: [String]] = [:]

    /// The videos on a newsroom page become candidates for the page's beats, with its publisher,
    /// its licence wording as their credit, and the page as where they were found.
    func expand(_ pageId: String, videos: [String], credit: String?) {
        guard let page = project.candidates.first(where: { $0.id == pageId }) else { return }
        var ids: [String] = []
        for video in videos {
            let key = Candidate.key(video)
            if let index = project.candidates.firstIndex(where: { $0.id == key }) {
                let added = page.beats.filter { !project.candidates[index].beats.contains($0) }
                guard !added.isEmpty, project.candidates[index].blocked == nil else { continue }
                let judged = judgedAlready(index, added)
                project.candidates[index].beats += added
                if judged { continue }
                if inHand.contains(key) {
                    again.insert(key)
                    continue
                }
                if [.proposed, .fetched, .checked].contains(project.candidates[index].status), !ids.contains(key) { ids.append(key) }
                continue
            }
            var candidate = Candidate(url: video, media: .video, beats: page.beats)
            candidate.publisher = page.publisher
            candidate.sourceKind = "official"
            candidate.foundOn = page.url
            candidate.credit = credit
            candidate.why = "On \(page.title ?? page.url)"
            candidate.foundBy = "On \(page.publisher.map { "\($0)'s page" } ?? "a newsroom page"): \(page.title ?? page.url)"
            project.candidates.append(candidate)
            ids.append(key)
        }
        expanded[pageId] = ids
        changed()
    }

    func takeExpanded(_ pageId: String) -> [String] { expanded.removeValue(forKey: pageId) ?? [] }

    /// Checked candidates to be checked again: back to fetched, so the run checks them from their
    /// saved sheets. One a worker has in hand is left alone.
    func recheck(_ ids: [String]) {
        for index in project.candidates.indices where ids.contains(project.candidates[index].id) && !inHand.contains(project.candidates[index].id) {
            guard project.candidates[index].status == .checked else { continue }
            project.candidates[index].status = .fetched
            // A full look again, every beat judged afresh, and never skipped as done.
            project.candidates[index].checkedBeats = nil
            rechecking.insert(project.candidates[index].id)
        }
        changed()
    }

    func put(_ candidate: Candidate, fetched: Bool = false) {
        guard let index = project.candidates.firstIndex(where: { $0.id == candidate.id }) else { return }
        // Beats added while it was being fetched stay.
        var candidate = candidate
        candidate.beats = Classifier.unique(project.candidates[index].beats + candidate.beats)
        candidate.decision = project.candidates[index].decision
        project.candidates[index] = candidate
        if fetched, let run = runIndex { project.runs[run].fetched += 1 }
        changed()
    }

    /// Everything still to fetch or check for `only` those beats, parked for later with `why`
    /// (clips already parked keep their reason). Returns how many are parked now.
    func parkAll(only: Set<String>?, why: String) -> Int {
        var count = 0
        for index in project.candidates.indices {
            let candidate = project.candidates[index]
            guard candidate.status == .proposed || candidate.status == .fetched, candidate.decision != .reject,
                  only.map({ !$0.isDisjoint(with: candidate.beats) }) ?? true else { continue }
            if candidate.parked == nil {
                project.candidates[index].parked = HostGate.site(candidate.url)
                project.candidates[index].problem = why
            }
            count += 1
        }
        inHand = []
        again = []
        rechecking = []
        changed()
        return count
    }
}

/// What a hunt noticed along the way, for its outcome: sites resting on every route (and the
/// searches they cost), and whether it reached its time limit.
actor HuntTally {
    private(set) var resting: [String: Int] = [:]
    private(set) var deadline = false

    func rested(_ site: String) { if resting[site] == nil { resting[site] = 0 } }
    func skipped(_ site: String) { resting[site, default: 0] += 1 }
    func reachedDeadline() { deadline = true }
}

/// The source list while a run works. An uploader the found check blocks is saved to the library's
/// list and blocked here at once, so no other hunt in the run fetches from it.
actor SourceBook {
    private(set) var list: SourceList

    init(_ list: SourceList) { self.list = list }

    /// Blocks the uploader; true when it is newly blocked.
    func block(_ who: SourceList.Identity, library: Library) -> Bool {
        var next = list
        guard next.block(who) else { return false }
        list = library.blockSource(who) ?? next
        return true
    }
}

/// One limiter per site, as many at once as the gate lets the site have.
actor SiteLimits {
    private var limiters: [String: Limiter] = [:]
    /// Downloads at once for a site: the fetcher's setting (`Fetcher.downloadsAtOnce`), else the gate's rule.
    private let atOnce: @Sendable (String) -> Int

    init(atOnce: @escaping @Sendable (String) -> Int = { HostGate.rule($0).atOnce }) { self.atOnce = atOnce }

    func limiter(_ site: String) -> Limiter {
        if let limiter = limiters[site] { return limiter }
        let limiter = Limiter(atOnce(site))
        limiters[site] = limiter
        return limiter
    }
}

extension FindRun {
    /// The beat's options and its parked clips together would meet its target, so searching for it
    /// again now would only find more of what's waiting.
    static func parkedWouldCover(_ beat: Beat, in project: FindProject) -> Bool {
        let waiting = parked(in: project, only: [beat.id])
        guard !waiting.isEmpty else { return false }
        return project.satisfied(beat, adding: waiting)
    }
}

/// At most `limit` at once; the rest wait their turn.
actor Limiter {
    private let limit: Int
    private var running = 0
    private var waiting: [CheckedContinuation<Void, Never>] = []

    init(_ limit: Int) { self.limit = max(1, limit) }

    func acquire() async {
        if running < limit { running += 1; return }
        await withCheckedContinuation { waiting.append($0) }
    }

    func release() {
        if waiting.isEmpty { running -= 1 } else { waiting.removeFirst().resume() }
    }

    nonisolated func with<T: Sendable>(_ body: @Sendable () async throws -> T) async throws -> T {
        await acquire()
        do {
            let value = try await body()
            await release()
            return value
        } catch {
            await release()
            throw error
        }
    }
}

/// Words worth searching the B-roll library for: the beat's nouns, not its grammar.
public enum OwnFootage {
    static let stop: Set<String> = ["the", "a", "an", "of", "in", "on", "at", "to", "and", "or", "with", "from", "for", "by", "as", "its", "his",
                                    "her", "their", "is", "are", "was", "were", "be", "being", "into", "over", "that", "this", "these", "those",
                                    "footage", "archive", "archival", "official", "news", "report", "video", "shot", "shots", "clip", "showing",
                                    "shows", "show", "view", "b-roll", "broll", "era", "period", "style", "e.g", "eg", "like", "some", "any"]

    /// Every airline the library names, lowercased.
    public static func airlines(_ records: [ClipRecord]) -> Set<String> {
        Set(records.flatMap { $0.classification?.facets["airlines"] ?? [] }.map { $0.lowercased() }.filter { $0.count > 2 })
    }

    /// Everyday words a script's sentences are full of, left out of its context's terms.
    static let common: Set<String> = ["about", "after", "again", "all", "also", "back", "because", "been", "before", "but", "can", "could",
                                      "did", "does", "down", "even", "every", "first", "had", "has", "have", "here", "how", "just", "last",
                                      "made", "make", "many", "more", "most", "much", "new", "not", "now", "one", "only", "other", "our",
                                      "out", "same", "said", "says", "she", "so", "than", "then", "there", "they", "them", "thing", "things",
                                      "through", "time", "two", "very", "way", "well", "what", "when", "where", "which", "while", "who",
                                      "why", "will", "would", "year", "years", "you", "your", "it's", "didn't", "don't", "get", "got",
                                      "going", "into", "it’s", "let", "lot", "really", "right", "still", "take", "think", "today", "want",
                                      "went", "him"]
    /// At most this many context words count, each a quarter of a see word, a full point at most.
    static let contextTermLimit = 12
    static let contextWeight = 0.25

    /// The beat's context's distinctive words that the beat itself doesn't already say: low-weight
    /// terms for the shortlist, so a clip that fits the section ranks above one that only shares a word.
    static func contextTerms(_ context: String?, besides beat: [String]) -> [String] {
        guard let context, !context.isEmpty else { return [] }
        let own = Set(beat)
        return Array(terms(context).filter { !own.contains($0) && !common.contains($0) && $0.count > 3 }.prefix(contextTermLimit))
    }

    /// What `hits` context words add to a clip's score: never more than one see word.
    static func contextScore(_ hits: Int) -> Double { min(1, Double(hits) * contextWeight) }

    /// Distinctive lowercase words, no years or grammar; an aircraft model keeps its dash ("777-300er").
    static func terms(_ text: String) -> [String] {
        let words = text.lowercased().split { !$0.isLetter && !$0.isNumber && $0 != "-" }.map(String.init)
            .filter { $0.count > 2 && !stop.contains($0) && Int($0) == nil }
        var seen = Set<String>()
        return words.filter { seen.insert($0).inserted }
    }
}

/// The web batches in flight in one round, for "Searching for B088–B097…": from the first beat of the
/// earliest batch still being worked to the last beat of the latest, in the round's beat order.
actor InFlight {
    private let rank: [String: Int]
    private var batches: [[String]] = []

    init(order: [String]) { rank = Dictionary(order.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first }) }

    /// A batch starts: the note for everything in flight now.
    func start(_ beats: [String]) -> String {
        batches.append(beats)
        return note ?? "Searching for \(Self.label(beats))…"
    }

    /// A batch is done (fetched and checked): the note for what's still in flight, nil when nothing is.
    func finish(_ beats: [String]) -> String? {
        if let at = batches.firstIndex(of: beats) { batches.remove(at: at) }
        return note
    }

    var note: String? {
        let beats = batches.flatMap { $0 }.sorted { (rank[$0] ?? .max, $0) < (rank[$1] ?? .max, $1) }
        guard !beats.isEmpty else { return nil }
        return "Searching for \(Self.label(beats))…"
    }

    static func label(_ beats: [String]) -> String {
        guard let first = beats.first, let last = beats.last else { return "" }
        return first == last ? first : "\(first)–\(last)"
    }
}
