import Foundation

// What a long piece of work shows while it runs, the same way in CutGood and FindGood (Simon,
// 2026-10-08: "make sure throughout the app that we always have too much information available to
// the user and then we can trim it back later"). Every process says, in one small component
// (`ProcessStatusView`): what it is doing now (the step), with what (the model and effort, the
// engine, the Mac or worker), how far through (n of m, a percentage, bytes), how long it has run and
// about how long is left, the last thing that happened, a failure in full (the reason and what to do)
// and when it is tried again, and its whole log with times one click away (Show Log).
//
// `ProcessStatus` is a value each process's model works out from what it already keeps (its step,
// its counts, its errors), so a view reads it like any other state. `ProcessLog` is the running log,
// kept apart on purpose: a new line redraws only the views that show the log (the last line and the
// Show Log sheet), never the page around them (docs/PLAYBACK_PERFORMANCE.md). `ProcessLogs.shared`
// keeps one log per process by key ("ingest:<shoot>", "voiceover:<segment>"), so the code that runs
// the work and the view that shows it find the same log without passing it about.

/// One process as it stands now: what the status component shows.
public struct ProcessStatus: Equatable, Sendable {
    public enum State: String, Codable, Equatable, Sendable {
        /// Queued or waiting on something before it can start (another job, a sign-in, a drive).
        case waiting
        case running
        /// Stopped by Simon or by the app (a drive away, offline): grey, never orange (UI rule 6).
        case paused
        case done
        /// Stopped with a problem; `problem` says why and what to do.
        case failed
    }

    /// How far through: a count of things, bytes, seconds of media, or a bare fraction.
    public struct Amount: Equatable, Sendable {
        public enum Unit: Equatable, Sendable {
            /// Things counted, with their name: ("clip", "clips").
            case items(String, String)
            case bytes
            /// Seconds of media done of the whole length.
            case seconds
            /// `done` is a fraction from 0 to 1 (`total` is 1).
            case fraction
        }
        public var done: Double
        /// Nil while the whole is not known yet: the words say only how many so far ("12 clips").
        public var total: Double?
        public var unit: Unit

        public init(done: Double, total: Double?, unit: Unit) { self.done = done; self.total = total; self.unit = unit }

        /// `done` of `total` things: "7 of 19 clips". The plural is the singular with an "s" unless given.
        public static func count(_ done: Int, of total: Int?, _ singular: String, plural: String? = nil) -> Amount {
            Amount(done: Double(done), total: total.map(Double.init), unit: .items(singular, plural ?? singular + "s"))
        }
        public static func bytes(_ done: Int64, of total: Int64?) -> Amount {
            Amount(done: Double(done), total: total.map(Double.init), unit: .bytes)
        }

        /// From 0 to 1, or nil when the whole is not known.
        public var fraction: Double? {
            guard let total, total > 0 else { return nil }
            return min(max(done / total, 0), 1)
        }

        /// "7 of 19 clips", "1 of 1 clip", "12 clips", "1.2 GB of 3.4 GB", "2:10 of 9:07", "45%".
        public var words: String {
            switch unit {
            case let .items(singular, plural):
                let done = Int(self.done.rounded())
                guard let total else { return "\(done) \(done == 1 ? singular : plural)" }
                let whole = Int(total.rounded())
                return "\(min(done, whole)) of \(whole) \(whole == 1 ? singular : plural)"
            case .bytes:
                let done = ProcessStatus.bytes(Int64(self.done))
                guard let total else { return done }
                return "\(done) of \(ProcessStatus.bytes(Int64(total)))"
            case .seconds:
                let done = ProcessStatus.clock(self.done)
                guard let total else { return done }
                return "\(done) of \(ProcessStatus.clock(total))"
            case .fraction:
                return "\(Int(((fraction ?? done) * 100).rounded(.down)))%"
            }
        }
    }

    /// A failure in full: what went wrong in the words it came with, and what Simon can do about it.
    public struct Problem: Equatable, Sendable {
        public var reason: String
        /// "Check the drive is plugged in, then Try Again." Nil when there is nothing to add.
        public var whatToDo: String?
        public init(_ reason: String, whatToDo: String? = nil) { self.reason = reason; self.whatToDo = whatToDo }
    }

    /// What the process is: "Transcribing the footage", "Making animations".
    public var title: String
    public var state: State
    /// What it is doing right now: "Clip 7: GX010457.MP4", "Listening for missed words".
    public var step: String?
    /// What does the work: "Claude Opus · thinks hard", "ElevenLabs Scribe", "On the Mac mini".
    public var engine: String?
    public var progress: Amount?
    /// When this run started, for the elapsed time and the estimate.
    public var startedAt: Date?
    /// The last thing that happened, for a process without a `ProcessLog` (a log's own last line wins).
    public var lastLine: String?
    public var problem: Problem?
    /// What happens next by itself: "Trying again at 9:05 pm (1 of 2)."
    public var retry: String?
    /// More facts for the open disclosure, one per line: "Recording 2 of 3", "Queue: 4 jobs ahead".
    public var notes: [String]

    public init(title: String, state: State = .running, step: String? = nil, engine: String? = nil, progress: Amount? = nil,
                startedAt: Date? = nil, lastLine: String? = nil, problem: Problem? = nil, retry: String? = nil, notes: [String] = []) {
        self.title = title; self.state = state; self.step = step; self.engine = engine; self.progress = progress
        self.startedAt = startedAt; self.lastLine = lastLine; self.problem = problem; self.retry = retry; self.notes = notes
    }

    public var isActive: Bool { state == .running || state == .waiting }

    /// The one line a small place shows: "Transcribing the footage · 7 of 19 clips".
    public var summary: String {
        [title, step.flatMap { $0.isEmpty ? nil : $0 }, progress?.words].compactMap { $0 }.joined(separator: " · ")
    }

    /// How long it has run, while it runs (or until it stopped, given `until`).
    public func elapsed(now: Date = Date()) -> TimeInterval? {
        guard let startedAt else { return nil }
        return max(0, now.timeIntervalSince(startedAt))
    }

    /// About how long is left, worked out from how far it is and how long that took. Only once the
    /// guess means something: at least 10 s run and 2% done, and still running.
    public func remaining(now: Date = Date()) -> TimeInterval? {
        guard state == .running, let fraction = progress?.fraction, fraction >= 0.02, fraction < 1,
              let elapsed = elapsed(now: now), elapsed >= 10 else { return nil }
        return elapsed * (1 - fraction) / fraction
    }

    /// "2:14", "2:14 · about 3 min left": the time words beside the progress.
    public func timeWords(now: Date = Date()) -> String? {
        guard isActive, let elapsed = elapsed(now: now) else { return nil }
        let left = remaining(now: now).map(Self.left)
        return [Self.clock(elapsed), left].compactMap { $0 }.joined(separator: " · ")
    }

    // MARK: Words

    /// One time format outside timelines (UI rule 8): "0:07", "4:05", "1:02:09".
    public static func clock(_ seconds: TimeInterval) -> String {
        let total = Int(max(0, seconds).rounded(.down))
        let (h, m, s) = (total / 3600, (total % 3600) / 60, total % 60)
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }

    /// "less than a minute left", "about 3 min left", "about 1 h 20 min left".
    public static func left(_ seconds: TimeInterval) -> String {
        if seconds < 60 { return "less than a minute left" }
        let minutes = Int((seconds / 60).rounded())
        if minutes < 60 { return "about \(minutes) min left" }
        let (h, m) = (minutes / 60, minutes % 60)
        return m == 0 ? "about \(h) h left" : "about \(h) h \(m) min left"
    }

    /// "812 KB", "1.2 GB": file sizes as Finder says them.
    public static func bytes(_ count: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: count, countStyle: .file)
    }
}

/// A process's running log: each line with its time, the newest last. Kept to `limit` lines (the
/// oldest go). Main-actor, like the views that show it; `post` adds a line from any thread.
@MainActor
public final class ProcessLog: ObservableObject {
    public enum Level: String, Sendable, Equatable { case info, warning, error }

    public struct Entry: Identifiable, Equatable, Sendable {
        public let id: Int
        public let at: Date
        public let text: String
        public let level: Level
    }

    @Published public private(set) var entries: [Entry] = []
    public let limit: Int
    private var nextId = 0

    public init(limit: Int = 2_000) { self.limit = max(1, limit) }

    /// Adds a line. The same words twice running are kept once (a status read every few seconds says
    /// the same thing until something changes); blank lines are dropped.
    public func add(_ text: String, level: Level = .info, at date: Date = Date()) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, entries.last.map({ $0.text != text || $0.level != level }) ?? true else { return }
        nextId += 1
        var entries = self.entries
        entries.append(Entry(id: nextId, at: date, text: text, level: level))
        if entries.count > limit { entries.removeFirst(entries.count - limit) }
        self.entries = entries
    }

    public var last: Entry? { entries.last }

    /// The whole log as text, a line each: "2026-10-08 21:40:05  Transcribing clip 3 of 19", errors
    /// marked. What Copy Log puts on the clipboard.
    public func text(timeZone: TimeZone = .current) -> String {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_GB_POSIX")
        format.timeZone = timeZone
        format.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return entries.map { entry in
            let mark = entry.level == .error ? "ERROR  " : entry.level == .warning ? "WARN  " : ""
            return "\(format.string(from: entry.at))  \(mark)\(entry.text)"
        }.joined(separator: "\n")
    }
}

/// One log per process, by key, for the life of the app: the code that runs the work adds to it and
/// the view that shows the work reads it. Keys say what and which: "ingest:<shoot id>",
/// "voiceover:<segment id>", "export:<video id>", "hunt:<hunt id>".
public final class ProcessLogs: @unchecked Sendable {
    public static let shared = ProcessLogs()
    @MainActor private var logs: [String: ProcessLog] = [:]

    public init() {}

    /// The log for `key`, made the first time it is asked for.
    @MainActor public func log(_ key: String) -> ProcessLog {
        if let log = logs[key] { return log }
        let log = ProcessLog()
        logs[key] = log
        return log
    }

    /// Adds a line to `key`'s log from any thread.
    public func post(_ key: String, _ text: String, level: ProcessLog.Level = .info) {
        let date = Date()
        Task { @MainActor in self.log(key).add(text, level: level, at: date) }
    }
}
