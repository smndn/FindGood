import Foundation
import CutGoodCore
import CutGoodShots

/// Runs one `CodexTask` through the signed-in CLI, like CutGood's `CodexVisionRunner`, but
/// also reads how many tokens the request used, so a run can say what indexing costs. One
/// retry carrying the failure reason; a usage limit or unknown model is thrown at once.
public struct AIClient: ShotAI {
    public var installation: CodexInstallation
    public var options: CodexOptions
    public var timeout: TimeInterval
    /// Lets the model search and read the web (Codex's live search; Claude Code's WebSearch
    /// and WebFetch): for the finder, never for reading sheets.
    public var web = false
    /// Requests asked again after running out of time: one for the finder (`web`), whose searches
    /// sometimes run long; none for reading sheets.
    public var timeoutRetries: Int

    public init(installation: CodexInstallation, options: CodexOptions, timeout: TimeInterval = 600, web: Bool = false, timeoutRetries: Int? = nil) {
        self.installation = installation; self.options = options; self.timeout = timeout; self.web = web
        self.timeoutRetries = timeoutRetries ?? (web ? 1 : 0)
    }

    /// The wording of a request that ran out of time (`CodexVisionError.failed`).
    static func timedOut(_ timeout: TimeInterval) -> String { "timed out after \(Int(timeout)) s" }

    static func isTimeout(_ error: Error) -> Bool {
        if case CodexVisionError.failed(let detail) = error { return detail.hasPrefix("timed out after") }
        return false
    }

    /// The model as recorded on a classification.
    public var modelLabel: String { options.model ?? installation.label }

    /// What a request used: tokens, and for Claude Code the API-equivalent price it reports.
    public typealias Usage = ShotUsage

    public func perform<Output: Sendable>(_ task: CodexTask<Output>) async throws -> (Output, Usage) {
        guard installation.isReady else { throw CodexVisionError.notInstalled }
        var failure: String?
        var spent = 0, counted = false, cost: Double?
        var timeoutsLeft = timeoutRetries
        var attempt = 0
        while attempt < 2 {
            attempt += 1
            try Task.checkCancellation()
            let prompt = task.fullPrompt + (failure.map { "\n\nYour previous reply failed: \($0). Reply again with only valid JSON." } ?? "")
            let text: String, usage: Usage
            do {
                (text, usage) = try await AICallLog.$job.withValue(task.job?.rawValue ?? AICallLog.job) {
                    try await ask(prompt: prompt, images: task.images)
                }
            } catch where Self.isTimeout(error) && timeoutsLeft > 0 {
                // Ran out of time: asked once more, without using up the retry for a bad reply.
                timeoutsLeft -= 1
                attempt -= 1
                continue
            }
            if let tokens = usage.tokens { spent += tokens; counted = true }
            if let price = usage.costUSD { cost = (cost ?? 0) + price }
            do {
                return (try task.parse(text), Usage(tokens: counted ? spent : nil, costUSD: cost))
            } catch let error as CodexVisionError {
                if case .invalidReply(let reason) = error { failure = reason } else { throw error }
            }
        }
        throw CodexVisionError.failed("\(installation.cli.displayName) failed after a retry: \(failure ?? "no reply")")
    }

    /// One `codex exec` or `claude -p`, kept in the AI call log (`AICallLog`) with what it was asked.
    func ask(prompt: String, images: [URL]) async throws -> (String, Usage) {
        let started = Date()
        let engine = "\(installation.cli.displayName) on this Mac" + (web ? ", searching the web" : "")
        do {
            let answer = try await askOnce(prompt: prompt, images: images)
            AICallLog.record(started: started, engine: engine, model: options.model, effort: options.reasoningEffort?.rawValue,
                             prompt: prompt, images: images.map(\.lastPathComponent), reply: answer.0, error: nil)
            return answer
        } catch {
            AICallLog.record(started: started, engine: engine, model: options.model, effort: options.reasoningEffort?.rawValue,
                             prompt: prompt, images: images.map(\.lastPathComponent), reply: nil, error: error)
            throw error
        }
    }

    /// One `codex exec` or `claude -p` in a scratch folder, images copied in under plain names.
    private func askOnce(prompt: String, images: [URL]) async throws -> (String, Usage) {
        if installation.cli == .claudeCode { return try await askClaude(prompt: prompt, images: images) }
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("findgood-ai-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }
        var paths: [String] = []
        for (index, image) in images.enumerated() {
            let copy = scratch.appendingPathComponent("sheet-\(index + 1).jpg")
            try FileManager.default.copyItem(at: image, to: copy)
            paths.append(copy.path)
        }
        let output = installation.cli == .codex && installation.supportsOutputFile ? scratch.appendingPathComponent("last-message.txt") : nil
        var arguments = installation.cli.arguments(prompt: prompt, images: paths, outputFile: output?.path, options: options)
        if web { arguments.insert("--search", at: 0) }
        // Through FindGood's own runner, so a stop or a timeout ends Codex and what it started.
        let input = scratch.appendingPathComponent("in")
        FileManager.default.createFile(atPath: input.path, contents: nil)
        let result = try await Self.run(installation.executable, arguments: arguments, environment: installation.environment,
                                        input: input, directory: scratch, timeout: timeout)
        if result.timedOut { throw CodexVisionError.failed(Self.timedOut(timeout)) }
        let detail = Self.tail(result.stderr.isEmpty ? result.stdout : result.stderr)
        guard result.status == 0 else { try fail(status: result.status, detail: detail) }
        let text = output.flatMap { try? String(contentsOf: $0, encoding: .utf8) }.flatMap { $0.isEmpty ? nil : $0 } ?? result.stdout
        return (text, Usage(tokens: Self.codexTokens(result.stdout + "\n" + result.stderr), costUSD: nil))
    }

    private func fail(status: Int32, detail: String) throws -> Never {
        // Claude Code also words it "You've hit your limit" or "out of extra usage".
        let lowered = detail.lowercased()
        if CodexVision.looksRateLimited(detail) || ["hit your limit", "out of extra usage", "weekly limit", "session limit"].contains(where: lowered.contains) {
            throw CodexVisionError.rateLimited(detail)
        }
        if CodexVision.looksLikeUnknownModel(detail) { throw CodexVisionError.unknownModel(model: options.model, detail: detail) }
        throw CodexVisionError.failed("\(installation.cli.executableName) exited \(status): \(detail)")
    }

    /// Claude Code in one turn: the sheet goes inside the message (stream-json input) rather than
    /// being fetched with the Read tool, which doubled the request. Stripped to what a sheet read
    /// needs: a one-line system prompt instead of the coding one, no tools, no MCP servers, no
    /// settings files. Uses the signed-in subscription (`--bare` would need an API key).
    func askClaude(prompt: String, images: [URL]) async throws -> (String, Usage) {
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("findgood-ai-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }
        var content: [[String: Any]] = try images.map { url in
            ["type": "image", "source": ["type": "base64", "media_type": "image/jpeg", "data": try Data(contentsOf: url).base64EncodedString()]]
        }
        content.append(["type": "text", "text": prompt])
        let message: [String: Any] = ["type": "user", "message": ["role": "user", "content": content]]
        let input = scratch.appendingPathComponent("in.jsonl")
        try (JSONSerialization.data(withJSONObject: message) + Data("\n".utf8)).write(to: input)
        var arguments = ["-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose",
                         "--system-prompt", "You are FindGood, a footage librarian. Answer with only the JSON asked for.",
                         "--strict-mcp-config", "--setting-sources", ""]
        arguments += web ? ["--tools", "WebSearch,WebFetch", "--allowedTools", "WebSearch,WebFetch"] : ["--tools", ""]
        if let model = options.model, CodexOptions.isValidModel(model) { arguments += ["--model", model] }
        if let effort = options.reasoningEffort { arguments += ["--effort", effort.rawValue] }
        let ran = try await Self.run(installation.executable, arguments: arguments, environment: installation.environment,
                                     input: input, directory: scratch, timeout: timeout)
        if ran.timedOut { throw CodexVisionError.failed(Self.timedOut(timeout)) }
        let (status, stdout, stderr) = (ran.status, ran.stdout, ran.stderr)
        // The last `result` line carries the answer and its usage.
        let result = stdout.split(whereSeparator: \.isNewline).reversed().lazy
            .compactMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
            .first { $0["type"] as? String == "result" }
        if status == 0, let result, result["is_error"] as? Bool != true, let text = result["result"] as? String {
            let usage = result["usage"] as? [String: Any] ?? [:]
            let tokens = ["input_tokens", "output_tokens", "cache_read_input_tokens", "cache_creation_input_tokens"]
                .compactMap { (usage[$0] as? NSNumber)?.intValue }.reduce(0, +)
            return (text, Usage(tokens: tokens, costUSD: (result["total_cost_usd"] as? NSNumber)?.doubleValue))
        }
        try fail(status: status, detail: Self.tail((result?["result"] as? String) ?? (stderr.isEmpty ? stdout : stderr)))
    }

    /// What a child process left: its exit status (128 plus the signal when it was killed), what it
    /// printed, and whether it ran out of time.
    struct Ran: Sendable {
        var status: Int32
        var stdout: String
        var stderr: String
        var timedOut = false
    }

    /// A child process with its stdin from a file, stopped on cancel or after `timeout` seconds:
    /// asked to stop, then made to, with everything it started (`ChildProcess`).
    static func run(_ executable: URL, arguments: [String], environment: [String: String], input: URL, directory: URL,
                    timeout: TimeInterval) async throws -> Ran {
        try Task.checkCancellation()
        let out = directory.appendingPathComponent("stdout.txt"), err = directory.appendingPathComponent("stderr.txt")
        let child = try ChildProcess(executable, arguments: arguments, environment: environment, input: input, output: out, error: err, directory: directory)
        let status = await withTaskCancellationHandler {
            let timer = DispatchWorkItem { child.stop(timedOut: true) }
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: timer)
            let status = await child.wait()
            timer.cancel()
            return status
        } onCancel: { child.stop() }
        try Task.checkCancellation()
        let read = { (url: URL) in String(decoding: (try? Data(contentsOf: url)) ?? Data(), as: UTF8.self) }
        var stderr = read(err)
        if child.timedOut { stderr += "\nERROR: timed out after \(Int(timeout)) s" }
        return Ran(status: status, stdout: read(out), stderr: stderr, timedOut: child.timedOut)
    }

    static func tail(_ text: String, _ count: Int = 300) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.count > count ? "…" + String(trimmed.suffix(count)) : trimmed
    }

    /// Codex ends its log with `tokens used` and the count on the next line: `26,667`.
    static func codexTokens(_ log: String) -> Int? {
        guard let range = log.range(of: "tokens used", options: [.caseInsensitive, .backwards]) else { return nil }
        let digits = log[range.upperBound...].drop { !$0.isNumber }.prefix { $0.isNumber || $0 == "," }
        return Int(digits.replacingOccurrences(of: ",", with: ""))
    }

}

/// A child process in a process group of its own, so stopping it stops whatever it started too
/// (yt-dlp's ffmpeg and token helper, the AI's tools). Stopping asks first (SIGTERM) and, if
/// anything in the group is still there `grace` seconds later, insists (SIGKILL): a child that
/// ignores the polite signal can't hold a hunt forever. Signals the parent ignores (the command
/// line ignores SIGTERM to catch it itself) are back to their defaults in the child.
final class ChildProcess: @unchecked Sendable {
    /// Seconds between asking and insisting.
    nonisolated(unsafe) static var grace: TimeInterval = 5

    let pid: pid_t
    private let lock = NSLock()
    private var status: Int32?
    private var waiting: [CheckedContinuation<Int32, Never>] = []
    private var stopping = false
    private var ranOut = false

    /// True when it was stopped for running out of time.
    var timedOut: Bool { lock.lock(); defer { lock.unlock() }; return ranOut }

    init(_ executable: URL, arguments: [String], environment: [String: String], input: URL, output: URL, error: URL, directory: URL) throws {
        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_addopen(&actions, 0, input.path, O_RDONLY, 0)
        posix_spawn_file_actions_addopen(&actions, 1, output.path, O_WRONLY | O_CREAT | O_TRUNC, 0o644)
        posix_spawn_file_actions_addopen(&actions, 2, error.path, O_WRONLY | O_CREAT | O_TRUNC, 0o644)
        posix_spawn_file_actions_addchdir(&actions, directory.path)
        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        // Its own group (stopped whole), none of the parent's open files, default signals.
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK))
        posix_spawnattr_setpgroup(&attributes, 0)
        var all = sigset_t(), none = sigset_t()
        sigfillset(&all)
        sigemptyset(&none)
        posix_spawnattr_setsigdefault(&attributes, &all)
        posix_spawnattr_setsigmask(&attributes, &none)
        let argv = ([executable.path] + arguments).map { strdup($0) } + [nil]
        let envp = environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer { (argv + envp).forEach { free($0) } }
        var pid: pid_t = 0
        let failed = posix_spawn(&pid, executable.path, &actions, &attributes, argv, envp)
        guard failed == 0 else {
            throw FindGoodError.invalid("Couldn't start \(executable.lastPathComponent): \(String(cString: strerror(failed)))")
        }
        self.pid = pid
        // Reaped on a thread of its own: waitpid blocks until it exits.
        Thread.detachNewThread { [self] in
            var raw: Int32 = 0
            while waitpid(pid, &raw, 0) == -1, errno == EINTR {}
            let signal = raw & 0x7f
            finished(signal == 0 ? (raw >> 8) & 0xff : 128 + signal)
        }
    }

    private func finished(_ code: Int32) {
        lock.lock()
        status = code
        let resume = waiting
        waiting = []
        lock.unlock()
        for continuation in resume { continuation.resume(returning: code) }
    }

    /// The exit status, once it has exited.
    func wait() async -> Int32 {
        await withCheckedContinuation { continuation in
            lock.lock()
            if let status {
                lock.unlock()
                continuation.resume(returning: status)
                return
            }
            waiting.append(continuation)
            lock.unlock()
        }
    }

    /// SIGTERM to the whole group now, SIGKILL to whatever of it is left `grace` seconds later.
    func stop(timedOut: Bool = false, grace: TimeInterval = ChildProcess.grace) {
        lock.lock()
        let already = stopping || status != nil
        if !already {
            stopping = true
            ranOut = timedOut
        }
        lock.unlock()
        guard !already else { return }
        let group = pid
        kill(-group, SIGTERM)
        DispatchQueue.global().asyncAfter(deadline: .now() + grace) {
            // A group outlives its leader while anything it started is left.
            kill(-group, SIGKILL)
        }
    }
}
