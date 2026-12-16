import Foundation
import CutGoodCore

// What FindGood's long jobs show while they run (Simon, 2026-10-08: "make sure throughout the app
// that we always have too much information available to the user and then we can trim it back
// later"): each job's `ProcessStatus` (CutGoodCore), worked out here from what the job already
// says, so the views only show it and the tests can check it. Indexing and copying the archive is
// an `ArchiveJob`; a hunt says where it is as a `FindRun.Live`, read off its `HuntBoard` once a
// second, and `HuntStatus` turns that and the hunt's notes into the status Gather shows.

// MARK: The archive

/// An archive job (classifying, the free pass, one clip, copying kept clips) as it goes: how many
/// clips are done of how many, what each clip in hand is doing, and what went wrong.
public struct ArchiveJob: Equatable, Sendable {
    public enum Kind: Equatable, Sendable { case classify, freePass, one, copy, shots }

    public var kind: Kind
    /// "Classifying 3 trips", "Copying 41 kept clips".
    public var title: String
    /// What does the work: "Claude Code Opus 5.5 · medium (backup: Codex GPT-6.1 Sol · medium) · 6 clips at once".
    public var engine: String?
    public var startedAt: Date
    /// When it ended, with how it ended (`outcome`), or nil while it runs.
    public var finishedAt: Date?
    public var outcome: String?
    /// Clips (and their bytes) the run found to go through; nil until the scan says.
    public var total: Int?
    public var bytes: Int64?
    /// Clips finished, those with new work, those already done before, and those that failed.
    public var done = 0
    public var fresh = 0
    public var failed = 0
    public var bytesDone: Int64 = 0
    /// Each clip in hand and its step now, by its path in the source.
    public var working: [String: String] = [:]
    /// The last clip that failed, and why.
    public var lastFailure: String?
    /// The usage limit moved the run to its backup: to what, and the limit's words.
    public var switchedTo: String?
    public var switchReason: String?
    /// The run stopped at a usage limit with nowhere else to go.
    public var paused: String?
    /// This run's AI answers, tokens and API-equivalent dollars.
    public var spentClips = 0
    public var spentTokens = 0
    public var spentCost = 0.0

    public init(kind: Kind, title: String, engine: String? = nil, startedAt: Date = Date(), total: Int? = nil, bytes: Int64? = nil) {
        self.kind = kind; self.title = title; self.engine = engine; self.startedAt = startedAt; self.total = total; self.bytes = bytes
    }

    public var isRunning: Bool { finishedAt == nil }

    /// What the pipeline said. `index` in its events is the clip's place in the list, not how many
    /// are done (six at once finish out of order), so the count here is of clips finished.
    public mutating func apply(_ event: Pipeline.Event) {
        switch event {
        case .scanned(let files, let bytes):
            total = files; self.bytes = bytes
        case .step(let file, let step):
            working[file.source.relativePath] = step
        case .finished(let record, let fresh, _, _):
            done += 1; bytesDone += record.source.byteSize
            if fresh { self.fresh += 1 }
            working[record.source.relativePath] = nil
        case .failed(let file, let reason, _, _):
            done += 1; failed += 1; bytesDone += file.source.byteSize
            working[file.source.relativePath] = nil
            lastFailure = "\(file.source.relativePath): \(reason)"
        case .paused(let detail):
            paused = detail
        case .switched(let to, let reason):
            switchedTo = to; switchReason = reason
        }
    }

    /// What the shot index said (`ShotIndexer`).
    public mutating func apply(shots event: ShotIndexer.Event) {
        switch event {
        case .scanned(let clips):
            total = clips
        case .step(let id, let title, let what):
            working[id] = "\(title): \(what)"
        case .finished(let record, _, _):
            done += 1; fresh += 1
            working[record.id] = nil
        case .failed(let id, let title, let reason, _, _):
            done += 1; failed += 1
            working[id] = nil
            lastFailure = "\(title): \(reason)"
        case .paused(let detail):
            paused = detail
        case .switched(let to, let reason):
            switchedTo = to; switchReason = reason
        }
    }

    /// What the copier said.
    public mutating func apply(_ event: Copier.Event) {
        switch event {
        case .started(let record, _, _):
            working = [record.source.relativePath: "Copying \(ProcessStatus.bytes(record.source.byteSize))"]
        case .copied(let record, _, _):
            done += 1; bytesDone += record.source.byteSize
            working[record.source.relativePath] = nil
        case .skipped(let record, let reason, _, _):
            done += 1; failed += 1; bytesDone += record.source.byteSize
            working[record.source.relativePath] = nil
            lastFailure = "\(record.source.relativePath): \(reason)"
        }
    }

    public mutating func finish(_ outcome: String, at date: Date = Date()) {
        finishedAt = date; self.outcome = outcome; working = [:]
    }

    /// The job as Gather shows it.
    public var status: ProcessStatus {
        let state: ProcessStatus.State = isRunning ? (total == nil ? .waiting : .running)
            : paused != nil ? .paused : (outcome?.hasPrefix("Failed") ?? false) || (outcome?.hasPrefix("Copy stopped") ?? false) ? .failed : .done
        var status = ProcessStatus(title: title, state: state, engine: engine, startedAt: startedAt)
        // The clip in hand, or the first of several by name, with its step.
        let inHand = working.sorted { $0.key < $1.key }
        if let first = inHand.first {
            let name = (first.key as NSString).lastPathComponent
            status.step = inHand.count == 1 ? "\(name): \(first.value)" : "\(inHand.count) clips at once · \(name): \(first.value)"
        } else if isRunning, total == nil {
            status.step = "Looking through the source for clips"
        } else if !isRunning {
            status.step = outcome
        }
        status.progress = kind == .copy && bytes != nil ? .bytes(bytesDone, of: bytes) : .count(done, of: total, "clip")
        var notes: [String] = []
        if let total {
            var line = "\(done) of \(total) clips done"
            if kind != .copy, done > 0 { line += ": \(fresh) with new work, \(done - fresh - failed) already done" }
            if failed > 0 { line += kind == .copy ? ", \(failed) skipped" : ", \(failed) failed" }
            notes.append(line)
        }
        if let bytes { notes.append("\(ProcessStatus.bytes(bytesDone)) of \(ProcessStatus.bytes(bytes))" + (kind == .copy ? " copied" : " gone through")) }
        if inHand.count > 1 || (inHand.count == 1 && status.step == nil) {
            notes.append("In hand now:")
            notes += inHand.map { "  \(($0.key as NSString).lastPathComponent): \($0.value)" }
        }
        if spentClips > 0 {
            notes.append("\(spentClips) classified · \(spentTokens / spentClips) tokens a clip" + (spentCost > 0 ? String(format: " · $%.2f API-equivalent", spentCost) : ""))
        }
        if let switchedTo { notes.append("Carrying on with \(switchedTo) after a usage limit" + (switchReason.map { ": \($0)" } ?? ".")) }
        if let lastFailure { notes.append("Last failure: \(lastFailure)") }
        status.notes = notes
        if let paused {
            status.problem = .init("The AI hit its usage limit: \(paused)", whatToDo: "Start it again later; it carries on where it left off.")
        } else if !isRunning, let outcome, status.state == .failed {
            status.problem = .init(outcome, whatToDo: "Check the drives are connected, then start it again; clips already done are kept.")
        }
        return status
    }
}

// MARK: A hunt, live

extension FindRun {
    /// Where a hunt is this second: its round, the beats being searched, each download with its bytes,
    /// the clips waiting for or being checked, and what failed lately. Sent (`Event.live`) at most
    /// once a second and only when something changed, so only the views that show it redraw.
    public struct Live: Equatable, Sendable {
        public struct Download: Equatable, Sendable, Identifiable {
            public enum Stage: String, Equatable, Sendable {
                /// Waiting for a place at the site or a download slot.
                case waiting
                case lookingUp
                case downloading
                /// Converting to a format macOS plays, on this Mac.
                case converting
                /// Off the site; its scenes, contact sheet and frames being read into the library.
                case reading
            }
            public var id: String
            public var title: String
            public var site: String
            public var beats: [String]
            public var stage: Stage
            /// The route it goes out on: "this Mac", "Warehouse".
            public var route: String?
            /// Its try at the download (more than one after a site pushed back or a route was down).
            public var attempt: Int
            public var bytes: Int64
            /// About how big, when the site said.
            public var expected: Int64?
            public var since: Date
            /// Why the last try didn't work, when it was tried again.
            public var lastTry: String?

            public init(id: String, title: String, site: String, beats: [String], stage: Stage = .waiting, route: String? = nil, attempt: Int = 1,
                        bytes: Int64 = 0, expected: Int64? = nil, since: Date = Date(), lastTry: String? = nil) {
                self.id = id; self.title = title; self.site = site; self.beats = beats; self.stage = stage; self.route = route
                self.attempt = attempt; self.bytes = bytes; self.expected = expected; self.since = since; self.lastTry = lastTry
            }

            /// "Downloading via this Mac · 34.2 MB of about 80 MB · try 2 (youtube.com asked FindGood to slow down)".
            public var words: String {
                var parts: [String]
                switch stage {
                case .waiting: parts = ["Waiting for a download slot"]
                case .lookingUp: parts = ["Looking it up" + (route.map { " via \($0)" } ?? "")]
                case .downloading:
                    parts = ["Downloading" + (route.map { " via \($0)" } ?? "")]
                    parts.append(ProcessStatus.bytes(bytes) + (expected.map { " of about \(ProcessStatus.bytes($0))" } ?? ""))
                case .converting: parts = ["Converting it on this Mac"]
                case .reading: parts = ["Reading it into the library"]
                }
                if attempt > 1 { parts.append("try \(attempt)" + (lastTry.map { " (last: \($0))" } ?? "")) }
                return parts.joined(separator: " · ")
            }
        }

        public struct Check: Equatable, Sendable, Identifiable {
            public var id: String
            public var title: String
            public var beats: [String]
            /// Being looked at now; else queued for a place (`Options.checks` at once).
            public var running: Bool
            public var since: Date
            public init(id: String, title: String, beats: [String], running: Bool = false, since: Date = Date()) {
                self.id = id; self.title = title; self.beats = beats; self.running = running; self.since = since
            }
        }

        public var round: Int?
        public var rounds: Int
        /// The beats the finder is searching for now.
        public var searching: [String] = []
        public var downloads: [Download] = []
        public var checks: [Check] = []
        /// The last few things that failed, newest last: "Title: why".
        public var failures: [String] = []
        /// What does each job: "Codex GPT-6.1 Sol · medium".
        public var finder: String?
        public var clipCheck: String?
        public var checker: String?
        /// When the hunt stops by itself and finishes with what it has (`Options.deadline`).
        public var deadline: Date?

        public init(rounds: Int, finder: String? = nil, clipCheck: String? = nil, checker: String? = nil, deadline: Date? = nil) {
            self.rounds = rounds; self.finder = finder; self.clipCheck = clipCheck; self.checker = checker; self.deadline = deadline
        }

        public var checksRunning: Int { checks.filter(\.running).count }
        public var checksQueued: Int { checks.count - checksRunning }
        public var downloadsMoving: [Download] { downloads.filter { $0.stage != .waiting } }
        public var downloadsWaiting: Int { downloads.count - downloadsMoving.count }

        /// "Round 2 of 2".
        public var roundWords: String? { round.map { "Round \($0) of \(max($0, rounds))" } }

        /// One beat's part in the hunt now, nil when it has none: "searching · 1 downloading (34 MB) · 2 checks queued".
        public func beatWords(_ beat: String) -> String? {
            var parts: [String] = []
            if searching.contains(beat) { parts.append("searching") }
            let mine = downloads.filter { $0.beats.contains(beat) }
            let moving = mine.filter { $0.stage != .waiting }
            if !moving.isEmpty {
                let bytes = moving.reduce(Int64(0)) { $0 + $1.bytes }
                parts.append("\(moving.count) downloading" + (bytes > 0 ? " (\(ProcessStatus.bytes(bytes)))" : ""))
            }
            if mine.count > moving.count { parts.append("\(mine.count - moving.count) waiting to download") }
            let checks = self.checks.filter { $0.beats.contains(beat) }
            let running = checks.filter(\.running).count
            if running > 0 { parts.append("\(running) being checked") }
            if checks.count > running { parts.append("\(checks.count - running) check\(checks.count - running == 1 ? "" : "s") queued") }
            return parts.isEmpty ? nil : parts.joined(separator: " · ")
        }

        /// Its facts, one per line, for the open disclosure.
        public var lines: [String] {
            var lines: [String] = []
            if let roundWords { lines.append(roundWords) }
            if !searching.isEmpty { lines.append("Searching the web for \(InFlight.label(searching))") }
            if downloads.isEmpty { lines.append("No downloads now") }
            for download in downloads.sorted(by: { ($0.stage == .waiting ? 1 : 0, $0.since) < ($1.stage == .waiting ? 1 : 0, $1.since) }) {
                lines.append("↓ \(download.title) (\(download.site), for \(download.beats.joined(separator: ", "))): \(download.words)")
            }
            if !checks.isEmpty {
                lines.append("Checks: \(checksRunning) running, \(checksQueued) queued")
                for check in checks.filter(\.running) { lines.append("✓ Checking \(check.title) for \(check.beats.joined(separator: ", "))") }
            }
            for failure in failures { lines.append("Failed: \(failure)") }
            return lines
        }
    }
}

/// A hunt's live board: the work updates it as it goes (round, searches, downloads, checks) and the
/// hunt reads it once a second (`snapshot`), counting the bytes downloads have written so far.
actor HuntBoard {
    private var live: FindRun.Live
    private var scratch: [String: URL] = [:]

    init(_ live: FindRun.Live) { self.live = live }

    func round(_ round: Int) { live.round = round }

    func searching(_ beats: [String]) { live.searching = Classifier.unique(live.searching + beats) }
    func searched(_ beats: [String]) { live.searching.removeAll { beats.contains($0) } }

    /// A candidate waits for a place to download from its site.
    func waiting(_ candidate: Candidate) {
        guard !live.downloads.contains(where: { $0.id == candidate.id }) else { return }
        live.downloads.append(.init(id: candidate.id, title: candidate.title ?? candidate.url, site: HostGate.site(candidate.url), beats: candidate.beats))
    }

    func trying(_ id: String, attempt: Int) {
        guard let index = live.downloads.firstIndex(where: { $0.id == id }) else { return }
        live.downloads[index].attempt = attempt
        if live.downloads[index].stage == .waiting { live.downloads[index].stage = .lookingUp }
    }

    func stage(_ id: String, _ stage: Fetcher.Stage) {
        guard let index = live.downloads.firstIndex(where: { $0.id == id }) else { return }
        switch stage {
        case .lookingUp(let route):
            live.downloads[index].stage = .lookingUp; live.downloads[index].route = route
        case .downloading(let route, let folder, let expected):
            live.downloads[index].stage = .downloading; live.downloads[index].route = route
            live.downloads[index].expected = expected; live.downloads[index].bytes = 0
            scratch[id] = folder
        case .converting:
            live.downloads[index].stage = .converting; scratch[id] = nil
        }
    }

    /// Off the site: being read into the library.
    func reading(_ id: String) {
        guard let index = live.downloads.firstIndex(where: { $0.id == id }) else { return }
        live.downloads[index].stage = .reading
        scratch[id] = nil
    }

    func retry(_ id: String, why: String) {
        guard let index = live.downloads.firstIndex(where: { $0.id == id }) else { return }
        live.downloads[index].lastTry = why
    }

    /// The fetch ended, one way or the other; `problem` when it didn't work.
    func fetched(_ id: String, problem: String?) {
        if let download = live.downloads.first(where: { $0.id == id }), let problem { failed("\(download.title): \(problem)") }
        live.downloads.removeAll { $0.id == id }
        scratch[id] = nil
    }

    func checkQueued(_ candidate: Candidate) {
        guard !live.checks.contains(where: { $0.id == candidate.id }) else { return }
        live.checks.append(.init(id: candidate.id, title: candidate.title ?? candidate.url, beats: candidate.beats))
    }

    func checking(_ id: String) {
        guard let index = live.checks.firstIndex(where: { $0.id == id }) else { return }
        live.checks[index].running = true; live.checks[index].since = Date()
    }

    func checked(_ id: String) { live.checks.removeAll { $0.id == id } }

    func failed(_ line: String) { live.failures = Array((live.failures + [line]).suffix(5)) }

    /// The board now, each download's bytes read off its scratch folder.
    func snapshot() -> FindRun.Live {
        for (id, folder) in scratch {
            if let index = live.downloads.firstIndex(where: { $0.id == id }) { live.downloads[index].bytes = Fetcher.bytesSoFar(folder) }
        }
        return live
    }
}

// MARK: A hunt from CutGood, as Gather shows it

public enum HuntStatus {
    /// The status of the hunt this Mac is searching for CutGood: the stage and the beats it is on, beats
    /// done of all, which AI does each job, the round, every download with its bytes, the checks
    /// running and queued, a stall in words, and the hunts held open and next in the queue.
    public static func make(name: String, done: Int, total: Int, started: Date?, claims: Int = 1, notes: [String], live: FindRun.Live?,
                            models: [String] = [], stall: String? = nil, next: String? = nil, own: Int = 0,
                            held: [(name: String, clips: Int)] = []) -> ProcessStatus {
        let now = GatherProgress.stage(notes)
        var status = ProcessStatus(title: "Hunting \(name)", state: .running, progress: .count(done, of: total, "beat"), startedAt: started)
        status.step = now.stage.words + (now.beats.map { " · \($0)" } ?? "")
        if let round = live?.round ?? GatherProgress.round(notes) {
            status.step = (status.step ?? "") + " · Round \(round)" + (live.map { " of \(max(round, $0.rounds))" } ?? "")
        }
        status.engine = models.isEmpty ? nil : models.joined(separator: " · ")
        var lines: [String] = ["\(done) of \(total) beats have enough options"]
        if own > 0 { lines.append("\(own) option\(own == 1 ? "" : "s") from your own B-roll") }
        if let live {
            lines += live.lines.filter { !$0.hasPrefix("Round ") }
            if let deadline = live.deadline { lines.append("Stops by itself at \(deadline.formatted(date: .omitted, time: .shortened)) and sends what it has") }
        }
        if claims > 1 { lines.append("Taken \(claims) times") }
        for hunt in held { lines.append("Held open: \(hunt.name), \(hunt.clips) clip\(hunt.clips == 1 ? "" : "s") waiting for a resting site") }
        if let next { lines.append("Next: \(next)") }
        status.notes = lines
        if let stall {
            status.problem = .init(stall, whatToDo: "A download or a check may be stuck. Show Log says what it did last.")
        }
        return status
    }
}

extension GatherProgress {
    /// The round the hunt is on, from its notes (newest last): "Round 2: …" is round 2, "Hunting for
    /// 12 beats…" round 1. Nil before the web search starts.
    public static func round(_ notes: [String]) -> Int? {
        for note in notes.reversed() {
            if note.hasPrefix("Took ") { return nil }
            if note.hasPrefix("Round "), let number = Int(note.dropFirst("Round ".count).prefix { $0.isNumber }) { return number }
            if note.hasPrefix("Hunting for ") { return 1 }
        }
        return nil
    }
}

// MARK: A Find run in the app

public enum FindStatus {
    /// A Find run on one of your projects (breaking a script into beats, or hunting): what it's doing
    /// now, which AI does each job, beats with options of all, the hunt's live board, the sites resting,
    /// and the project's last runs; how it ended once it has.
    public static func make(title: String, running: Bool, started: Date?, outcome: String?, paused: String? = nil, live: FindRun.Live?,
                            project: FindProject?, resting: [String: Date] = [:], parked: [String: Date] = [:], models: [String] = [],
                            now: Date = Date()) -> ProcessStatus {
        let state: ProcessStatus.State = running ? .running : paused != nil ? .paused
            : (outcome?.hasPrefix("Failed") ?? false) ? .failed : (outcome?.hasPrefix("Stopped") ?? false) ? .paused : .done
        var status = ProcessStatus(title: title.hasSuffix("…") ? String(title.dropLast()) : title, state: state, startedAt: started)
        status.engine = models.isEmpty ? nil : models.joined(separator: " · ")
        if running, let live {
            var step: [String] = []
            if !live.searching.isEmpty { step.append("Searching the web for \(InFlight.label(live.searching))") }
            else if !live.downloadsMoving.isEmpty { step.append("Downloading \(live.downloadsMoving.count)") }
            else if live.checksRunning > 0 { step.append("Checking \(live.checksRunning) clip\(live.checksRunning == 1 ? "" : "s")") }
            if let round = live.roundWords { step.append(round) }
            status.step = step.isEmpty ? nil : step.joined(separator: " · ")
        } else if !running {
            status.step = outcome
        }
        if let project, project.sheet != nil {
            let beats = (project.sheet?.beats ?? []).filter { !$0.skip }.count
            status.progress = .count(beats - project.gaps.count, of: beats, "beat")
        }
        var notes: [String] = []
        if running, let live { notes += live.lines }
        for (site, until) in parked.sorted(by: { $0.key < $1.key }) where until > now {
            notes.append("\(FindRun.capitalised(FindRun.siteName(site))) is resting on every route until \(until.formatted(date: .omitted, time: .shortened)); its clips wait for later")
        }
        for (site, until) in resting.sorted(by: { $0.key < $1.key }) where until > now {
            notes.append("\(site) is resting until \(until.formatted(date: .omitted, time: .shortened)) after it asked FindGood to slow down; the next route takes over")
        }
        if let project, !project.runs.isEmpty {
            notes.append("Last runs:")
            for run in project.runs.suffix(3).reversed() { notes.append("  " + runWords(run, now: now)) }
        }
        status.notes = notes
        if let paused {
            status.problem = .init("Both AIs hit their usage limits: \(paused)", whatToDo: "Hunt again later to carry on where it left off.")
        } else if state == .failed, let outcome {
            status.problem = .init(outcome, whatToDo: "Hunt again to carry on where it left off; what was found is kept.")
        }
        return status
    }

    /// "8 Oct 9:40 pm · finished after 47 min · 12 clips fetched · YouTube was resting…".
    public static func runWords(_ run: FindProject.Run, now: Date = Date()) -> String {
        var parts = [run.started.formatted(date: .abbreviated, time: .shortened)]
        let length = GatherProgress.duration((run.finished ?? now).timeIntervalSince(run.started))
        switch run.status {
        case .running: parts.append("running for \(length)")
        case .finished: parts.append("finished after \(length)")
        case .stopped: parts.append("stopped after \(length)")
        case .failed: parts.append("failed after \(length)")
        }
        parts.append("\(run.fetched) clip\(run.fetched == 1 ? "" : "s") fetched")
        if let note = run.note, !note.isEmpty { parts.append(note) }
        return parts.joined(separator: " · ")
    }
}
