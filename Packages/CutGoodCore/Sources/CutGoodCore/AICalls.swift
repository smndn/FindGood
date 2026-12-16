import Foundation

// Every AI call's prompt and reply, kept on this Mac (Simon, 2026-10-12: "if models get better, or if we prompt
// terribly, then we should be able to find the root cause"). CutGood and FindGood both write here, one file a call
// and one index line a call, a folder a day, under Application Support/CutGood/AI Calls; Settings › AI lists each
// job's calls with what was sent and what came back. Kept 30 days and 1 GB at most, oldest days first.
//
// The calls are recorded where they leave the app (`CodexVisionRunner.ask`, `GoodJunkRunnerClient.run`, the
// researcher, FindGood's `AIClient`); which job one is for (`AIJob`) and what it was about ("Segment 3") come
// from the task that makes it (`AICallLog.$job`, `AICallLog.$context`).

/// One AI call: what was asked of whom, and what came back.
public struct AICall: Codable, Sendable, Identifiable, Equatable {
    public var id: String
    /// The job (`AIJob.rawValue`), or "" when the code that asked didn't say.
    public var job: String
    /// "CutGood" or "FindGood".
    public var app: String
    /// What it was about, in a few words ("Segment 3 · B012–B014"), when the job said.
    public var context: String?
    public var started: Date
    public var seconds: Double
    /// Who answered: "Claude Code on this Mac", "Codex on the runner (Mac mini)".
    public var engine: String
    public var model: String?
    public var effort: String?
    /// Everything sent, exactly.
    public var prompt: String
    /// The pictures sent with it, by name.
    public var images: [String]
    public var reply: String?
    /// Why it failed; nil when it answered.
    public var error: String?

    public init(id: String = UUID().uuidString, job: String, app: String, context: String? = nil, started: Date, seconds: Double,
                engine: String, model: String?, effort: String?, prompt: String, images: [String] = [], reply: String?, error: String?) {
        self.id = id; self.job = job; self.app = app; self.context = context; self.started = started; self.seconds = seconds
        self.engine = engine; self.model = model; self.effort = effort; self.prompt = prompt; self.images = images
        self.reply = reply; self.error = error
    }

    /// The line the day's index keeps: enough to list it without reading the whole call.
    public struct Summary: Codable, Sendable, Identifiable, Equatable, Hashable {
        public var id: String
        public var job: String
        public var app: String
        public var context: String?
        public var started: Date
        public var seconds: Double
        public var engine: String
        public var model: String?
        public var effort: String?
        public var promptCharacters: Int
        public var replyCharacters: Int?
        public var images: Int
        /// The failure's first 300 characters.
        public var error: String?
        /// The call's file, from the log's folder ("2026-10-12/093015-<id>.json").
        public var file: String

        public init(id: String, job: String, app: String, context: String?, started: Date, seconds: Double, engine: String, model: String?,
                    effort: String?, promptCharacters: Int, replyCharacters: Int?, images: Int, error: String?, file: String) {
            self.id = id; self.job = job; self.app = app; self.context = context; self.started = started; self.seconds = seconds
            self.engine = engine; self.model = model; self.effort = effort; self.promptCharacters = promptCharacters
            self.replyCharacters = replyCharacters; self.images = images; self.error = error; self.file = file
        }
    }

    func summary(file: String) -> Summary {
        Summary(id: id, job: job, app: app, context: context, started: started, seconds: seconds, engine: engine, model: model,
                effort: effort, promptCharacters: prompt.count, replyCharacters: reply?.count, images: images.count,
                error: error.map { String($0.prefix(300)) }, file: file)
    }
}

public enum AICallLog {
    /// The job the calls made in this task are for (`AIJob.rawValue`).
    @TaskLocal public static var job: String?
    /// What they are about ("Segment 3").
    @TaskLocal public static var context: String?

    static let indexName = "index.jsonl"

    /// A test's folder. Under XCTest nothing is kept without one, so tests never write into the real log.
    nonisolated(unsafe) public static var folderForTesting: URL?

    /// Application Support/CutGood/AI Calls, the same for CutGood and FindGood.
    public static var folder: URL {
        if let folderForTesting { return folderForTesting }
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return support.appendingPathComponent("CutGood", isDirectory: true).appendingPathComponent("AI Calls", isDirectory: true)
    }

    static var keeps: Bool { folderForTesting != nil || NSClassFromString("XCTestCase") == nil }

    /// "CutGood" or "FindGood", from the running app.
    public static var app: String {
        let id = Bundle.main.bundleIdentifier ?? ""
        return id.contains("findgood") || ProcessInfo.processInfo.processName.lowercased().contains("findgood") ? "FindGood" : "CutGood"
    }

    private static let queue = DispatchQueue(label: "cutgood.ai-calls", qos: .utility)

    /// Keeps one call, off the caller's thread; never throws (a call that can't be kept is only not kept).
    /// The job and context are the task's (`$job`, `$context`) unless given.
    public static func record(job: String? = nil, context: String? = nil, started: Date, engine: String, model: String?, effort: String?,
                              prompt: String, images: [String] = [], reply: String?, error: Error?) {
        record(AICall(job: job ?? Self.job ?? "", app: app, context: context ?? Self.context, started: started,
                      seconds: Date().timeIntervalSince(started), engine: engine, model: model, effort: effort, prompt: prompt,
                      images: images, reply: reply, error: error.map(describe)))
    }

    public static func record(_ call: AICall) {
        guard keeps else { return }
        let folder = folder
        queue.async { try? store(call, in: folder) }
    }

    static func describe(_ error: Error) -> String {
        if let error = error as? LocalizedError, let text = error.errorDescription { return text }
        return String(describing: error)
    }

    static let dayFormat: DateFormatter = {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd"; return f
    }()
    static let timeFormat: DateFormatter = {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "HHmmss"; return f
    }()

    static let encoder: JSONEncoder = {
        let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601; e.outputFormatting = [.sortedKeys]; return e
    }()

    static func store(_ call: AICall, in folder: URL) throws {
        let day = dayFormat.string(from: call.started)
        let dayFolder = folder.appendingPathComponent(day, isDirectory: true)
        try FileManager.default.createDirectory(at: dayFolder, withIntermediateDirectories: true)
        let name = "\(timeFormat.string(from: call.started))-\(call.id).json"
        try encoder.encode(call).write(to: dayFolder.appendingPathComponent(name), options: .atomic)
        var line = try encoder.encode(call.summary(file: day + "/" + name))
        line.append(0x0A)
        // O_APPEND, so CutGood and FindGood writing the same day never cut into each other's lines.
        let index = dayFolder.appendingPathComponent(indexName).path
        let fd = open(index, O_WRONLY | O_APPEND | O_CREAT, 0o644)
        guard fd >= 0 else { return }
        defer { close(fd) }
        _ = line.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
    }
}
