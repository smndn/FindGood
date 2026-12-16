import Foundation

// The vision tier (CUTTING_ROOM_PLAN.md §5.1's seam, opened): a contact sheet of each clip
// goes to the user's own `codex` CLI, signed in with his subscription, which says what the
// pictures show. Ported from FirstCutPro (`engine/firstcut_engine/ai_runner.py`, and
// `analysis.py` `contact_sheet_layout` and `classify_visuals`). Everything here is
// platform-neutral: the sheet layout, the prompt, the reply parser, finding the executable
// and running it. The sheet itself is drawn by `ContactSheet` (AVFoundation, macOS).

/// What Codex saw in a clip's contact sheet. Stored on the clip; it decides the clip's kind
/// unless the user overrode it (`ShootClassification.classify`).
public struct ClipVision: Codable, Equatable, Sendable {
    public var kind: ClipKind
    /// 0…1, how sure Codex was of `kind`.
    public var confidence: Double
    public var personVisible: Bool
    public var speakingToCamera: Bool
    public var timelapse: Bool
    /// One sentence on what the clip shows.
    public var description: String
    /// The phase of the trip, shared by many clips: "Airport security", "Boarding".
    public var segment: String
    /// One to eight words of clip-specific detail.
    public var notes: String
    /// Where in the trip the clip was filmed, from `TripStage`'s fixed vocabulary; nil for
    /// clips looked at before stages were asked for (prompt v1).
    public var stage: TripStage?
    /// Three to six short keywords of what is in the shot ("wing view", "seat pitch"), for
    /// searching in Final Cut. Empty before prompt v2.
    public var tags: [String]
    /// The CLI that looked, with its version: `codex-cli 0.46.0`.
    public var model: String
    /// `CodexVision.sheetSignature(for:)` when it looked; a changed clip, sheet layout or
    /// prompt asks again.
    public var sheetSignature: String
    public var analysedAt: Date

    public init(kind: ClipKind, confidence: Double, personVisible: Bool, speakingToCamera: Bool, timelapse: Bool, description: String,
                segment: String, notes: String, stage: TripStage? = nil, tags: [String] = [], model: String, sheetSignature: String,
                analysedAt: Date = Date()) {
        self.kind = kind; self.confidence = confidence; self.personVisible = personVisible; self.speakingToCamera = speakingToCamera
        self.timelapse = timelapse; self.description = description; self.segment = segment; self.notes = notes
        self.stage = stage; self.tags = tags
        self.model = model; self.sheetSignature = sheetSignature; self.analysedAt = analysedAt
    }

    enum CodingKeys: String, CodingKey {
        case kind, confidence, personVisible, speakingToCamera, timelapse, description, segment, notes, stage, tags, model, sheetSignature, analysedAt
    }
    /// A vision saved under prompt v1 has no `stage` or `tags`; it reads with none.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        kind = try c.decode(ClipKind.self, forKey: .kind); confidence = try c.decode(Double.self, forKey: .confidence)
        personVisible = try c.decode(Bool.self, forKey: .personVisible); speakingToCamera = try c.decode(Bool.self, forKey: .speakingToCamera)
        timelapse = try c.decode(Bool.self, forKey: .timelapse); description = try c.decode(String.self, forKey: .description)
        segment = try c.decode(String.self, forKey: .segment); notes = try c.decode(String.self, forKey: .notes)
        stage = try c.decodeIfPresent(TripStage.self, forKey: .stage); tags = try c.decodeIfPresent([String].self, forKey: .tags) ?? []
        model = try c.decode(String.self, forKey: .model); sheetSignature = try c.decode(String.self, forKey: .sheetSignature)
        analysedAt = try c.decode(Date.self, forKey: .analysedAt)
    }
}

/// Where in a flight or travel day a clip was filmed: a fixed, ordered vocabulary, so every
/// shoot sorts the same way and Final Cut's keyword list reads in trip order.
public enum TripStage: String, Codable, CaseIterable, Identifiable, Sendable {
    case beforeAirport, checkIn, security, lounge, gate, boarding, taxiTakeoff, cruise, mealService, descentLanding, arrival, destination, other
    public var id: String { rawValue }
}

/// Asking Codex what the pictures show: the prompt, its schema, the reply parser and the
/// rate-limit check, all pure; the executable and the runner below.
public enum CodexVision {
    /// Seconds one `codex exec` may take before it is stopped.
    public static let timeout: TimeInterval = 240

    // MARK: Prompt

    /// The rule for any schema-bound request, vision or text.
    public static func responseRule(schema: String) -> String {
        "\n\nRespond with ONLY a fenced ```json code block matching the required schema. No prose before or after.\nRequired JSON Schema:\n" + schema
    }

    // MARK: Reply

    /// The last fenced ```json block, else the first balanced `{…}` or `[…]` (FirstCutPro's `extract_json`).
    public static func extractJSON(_ text: String) throws -> Any {
        let fence = try NSRegularExpression(pattern: "```json\\s*(.*?)```", options: [.caseInsensitive, .dotMatchesLineSeparators])
        let nsText = text as NSString
        if let match = fence.matches(in: text, range: NSRange(location: 0, length: nsText.length)).last {
            return try container(nsText.substring(with: match.range(at: 1)).trimmingCharacters(in: .whitespacesAndNewlines))
        }
        let characters = Array(text)
        for start in characters.indices where characters[start] == "{" || characters[start] == "[" {
            if let candidate = balanced(characters, from: start) { return try container(candidate) }
        }
        throw CodexVisionError.invalidReply("the reply held no JSON object")
    }

    private static func container(_ text: String) throws -> Any {
        guard let value = try? JSONSerialization.jsonObject(with: Data(text.utf8)), value is [Any] || value is [String: Any] else {
            throw CodexVisionError.invalidReply("the reply's JSON did not parse")
        }
        return value
    }

    /// The balanced value opening at `start`, strings and escapes respected; nil when it never closes.
    private static func balanced(_ characters: [Character], from start: Int) -> String? {
        var stack: [Character] = [characters[start]]
        var inString = false, escaped = false
        for index in (start + 1)..<characters.count {
            let character = characters[index]
            if inString {
                if escaped { escaped = false } else if character == "\\" { escaped = true } else if character == "\"" { inString = false }
                continue
            }
            switch character {
            case "\"": inString = true
            case "{", "[": stack.append(character)
            case "}", "]":
                guard stack.last == (character == "}" ? "{" : "[") else { return nil }
                stack.removeLast()
                if stack.isEmpty { return String(characters[start...index]) }
            default: break
            }
        }
        return nil
    }

    // MARK: Rate limits

    /// FirstCutPro's `RATE_LIMIT_MARKERS`; `429` only as a number of its own, so a clip called
    /// `IMG_0429.MOV` is not a rate limit.
    static let rateLimitMarkers = ["rate limit", "rate-limit", "ratelimit", "quota exceeded", "usage limit", "limit reached",
                                   "too many requests", "resource exhausted", "resource_exhausted", "out of capacity", "try again later"]

    /// Error text from a CLI asked for a model it does not have: `model_not_found`, "The model
    /// `astra` does not exist", "unknown model", "unsupported model", "invalid model".
    public static func looksLikeUnknownModel(_ text: String) -> Bool {
        let lowered = text.lowercased()
        if ["model_not_found", "unknown model", "unsupported model", "invalid model", "model not found", "no such model"].contains(where: { lowered.contains($0) }) { return true }
        // Claude Code: `API Error: 404 {"type":"not_found_error","message":"model: claude-x"}`,
        // or "There's an issue with the selected model (x). It may not exist…".
        if lowered.contains("not_found_error") && lowered.contains("model") { return true }
        return lowered.range(of: "model[^\\n]{0,80}(does not exist|doesn't exist|may not exist|not found|is not supported|not available|unknown)", options: .regularExpression) != nil
    }

    public static func looksRateLimited(_ text: String) -> Bool {
        let lowered = text.lowercased()
        return rateLimitMarkers.contains { lowered.contains($0) } || lowered.range(of: "(^|[^0-9a-z_])429([^0-9a-z_]|$)", options: .regularExpression) != nil
    }
}

public enum CodexVisionError: LocalizedError, Equatable, Sendable {
    /// No `codex` (or `claude`) executable was found, or it did not answer `--version`.
    case notInstalled
    /// The subscription's usage limit: pause and resume later rather than fail the clips.
    case rateLimited(String)
    /// The reply could not be used (retried once before this reaches the caller as `failed`).
    case invalidReply(String)
    /// The CLI does not know the model it was asked for: fix the name in Settings. Not retried.
    case unknownModel(model: String?, detail: String)
    case failed(String)

    public var errorDescription: String? {
        switch self {
        case .notInstalled: "Neither Codex nor Claude Code was found. Install one and sign in, then check again in Settings."
        case .rateLimited(let detail): "The AI’s usage limit was reached: \(detail)"
        case .invalidReply(let reason): "The AI’s reply could not be used: \(reason)."
        case .unknownModel(let model, let detail):
            "The AI does not know the model \(model.map { "“\($0)”" } ?? "it was asked for"). Check the model name in Settings. (\(detail))"
        case .failed(let reason): reason
        }
    }
}

// MARK: - The executable

/// Which model the CLI runs and how hard it thinks: `codex exec -m <model> -c
/// model_reasoning_effort=<effort>`, or `claude --model <model> --effort <effort>`. Nil leaves
/// the CLI's own default (its config file).
public struct CodexOptions: Codable, Equatable, Sendable {
    /// The levels Codex passes as `model_reasoning_effort` and Claude Code as `--effort`. Which
    /// ones a model takes comes from `CLIModelCatalog`; `ultra` is Codex-only.
    public enum ReasoningEffort: String, Codable, CaseIterable, Sendable { case low, medium, high, xhigh, max, ultra, persistent }
    public var model: String?
    public var reasoningEffort: ReasoningEffort?
    public init(model: String? = nil, reasoningEffort: ReasoningEffort? = nil) { self.model = model; self.reasoningEffort = reasoningEffort }
    /// Simon's choice for every pass: GPT-6 Astra at low effort. `gpt-6-astra` is the id the
    /// Codex CLI takes with ChatGPT sign-in (it is hidden from Codex's /model picker during
    /// rollout but runs when named). Settings may change either.
    public static let standard = CodexOptions(model: CodexOptions.astraModel, reasoningEffort: .low)
    public static let astraModel = "gpt-6-astra"
    /// A model name the CLI can take as one argument: no spaces, not an option.
    public static func isValidModel(_ model: String) -> Bool {
        model.range(of: "^[A-Za-z0-9][A-Za-z0-9._:/-]{0,99}$", options: .regularExpression) != nil
    }
    /// `self`, with the gaps filled from `fallback`: the user's choice wins, a task's default fills in.
    public func filled(from fallback: CodexOptions) -> CodexOptions {
        CodexOptions(model: model ?? fallback.model, reasoningEffort: reasoningEffort ?? fallback.reasoningEffort)
    }
}

/// The command-line tools that can look at pictures and edit transcripts, each signed in with
/// the user's own subscription: OpenAI's Codex, or Anthropic's Claude Code. The prompts,
/// schemas and parsers are shared; only finding and invoking the tool differ.
public enum VisionCLI: String, Codable, CaseIterable, Sendable {
    case codex
    case claudeCode
    /// Google's Antigravity CLI (`agy`), with its own Google sign-in: Gemini. CutGood Next runs agent rounds on it over
    /// the Agent Client Protocol (`agy acp`); it isn't one of the CLIs a one-shot vision pass is asked on.
    case antigravity

    public var executableName: String {
        switch self {
        case .codex: "codex"
        case .claudeCode: "claude"
        case .antigravity: "agy"
        }
    }

    /// As Settings and notices name it.
    public var displayName: String {
        switch self {
        case .codex: "Codex"
        case .claudeCode: "Claude Code"
        case .antigravity: "Antigravity"
        }
    }

    /// The CLIs a one-shot pass runs on and whose model lists are asked for: Codex and Claude Code. Antigravity runs
    /// only CutGood Next's agent rounds, on its built-in list.
    public static let asked: [VisionCLI] = [.codex, .claudeCode]

    /// Codex: `codex exec --skip-git-repo-check -s read-only -i <sheet>… --output-last-message
    /// <file> <prompt>`: read-only sandbox, no git checks (it runs in a scratch folder), images
    /// attached in order. Without `--output-last-message` (an old CLI), `--` ends the image list
    /// before the prompt. `options` add `-m <model>` (an invalid name is left out) and
    /// `-c model_reasoning_effort=…`.
    ///
    /// Claude Code (FirstCutPro's `ai_runner._invoke`): `claude -p <prompt> --output-format json
    /// [--model <model>] [--allowedTools Read]`. It cannot take images as arguments, so their
    /// absolute paths are listed at the end of the prompt, in order, and it may read them.
    /// `outputFile` does not apply; the effort goes as `--effort` (not `ultra`, which it lacks).
    public func arguments(prompt: String, images: [String], outputFile: String?, options: CodexOptions = CodexOptions()) -> [String] {
        switch self {
        case .codex:
            var arguments = ["exec", "--skip-git-repo-check", "-s", "read-only"]
            if let model = options.model, CodexOptions.isValidModel(model) { arguments += ["-m", model] }
            if let effort = options.reasoningEffort { arguments += ["-c", "model_reasoning_effort=\(effort.rawValue)"] }
            for image in images { arguments += ["-i", image] }
            if let outputFile { arguments += ["--output-last-message", outputFile] } else { arguments.append("--") }
            return arguments + [prompt]
        case .claudeCode:
            let text = images.isEmpty ? prompt : prompt + Self.imageNote(images)
            var arguments = ["-p", text, "--output-format", "json"]
            if let model = options.model, CodexOptions.isValidModel(model) { arguments += ["--model", model] }
            if let effort = options.reasoningEffort, CLIModelCatalog.claudeEfforts.contains(effort) { arguments += ["--effort", effort.rawValue] }
            if !images.isEmpty { arguments += ["--allowedTools", "Read"] }
            return arguments
        case .antigravity:
            // `agy -p`: print mode, the model named as Antigravity takes it ("gemini-4-neon-high"). Pictures are named
            // by path, as for Claude Code.
            let text = images.isEmpty ? prompt : prompt + Self.imageNote(images)
            var arguments = ["-p", text]
            if let model = options.model, CodexOptions.isValidModel(model) {
                arguments += ["--model", CLIModelStore.antigravityModelId(model, effort: options.reasoningEffort)]
            }
            return arguments
        }
    }

    /// The paths Claude Code may open, in the order the prompt names them (a clip record's sheet, a reel's frames).
    static func imageNote(_ images: [String]) -> String {
        "\n\nImage files available to read, in order (as the prompt above names them):\n" + images.map { "- \($0)" }.joined(separator: "\n")
    }

    /// Claude Code's `--output-format json` wrapper: the model's text in `result`, and
    /// `is_error` when the run failed (a usage limit, a bad model). Nil when stdout is not
    /// such a wrapper (an older CLI printing plain text).
    public static func claudeResult(_ stdout: String) -> (text: String, isError: Bool)? {
        guard let data = stdout.trimmingCharacters(in: .whitespacesAndNewlines).data(using: .utf8),
              let wrapper = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let result = wrapper["result"] as? String else { return nil }
        let failed = (wrapper["is_error"] as? Bool) == true || (wrapper["subtype"] as? String).map { $0 != "success" } == true
        return (result, failed)
    }
}

/// A found `codex` or `claude`: where it is, the environment it runs in, and what it said about itself.
public struct CodexInstallation: Equatable, Sendable {
    public var cli: VisionCLI
    public var executable: URL
    public var environment: [String: String]
    /// `codex --version`'s first line; nil when it did not answer.
    public var version: String?
    /// `codex exec --help` lists `--output-last-message`. Always false for Claude Code, whose
    /// reply comes back in its JSON wrapper on stdout.
    public var supportsOutputFile: Bool
    /// Why a found executable cannot be used (it would not start, say).
    public var problem: String?

    public init(cli: VisionCLI = .codex, executable: URL, environment: [String: String], version: String?, supportsOutputFile: Bool, problem: String? = nil) {
        self.cli = cli; self.executable = executable; self.environment = environment; self.version = version
        self.supportsOutputFile = supportsOutputFile; self.problem = problem
    }

    /// It answered `--version`, so it can be asked.
    public var isReady: Bool { version != nil }
    /// For `ClipVision.model`.
    public var label: String { version ?? cli.rawValue }
}

extension CodexVision {
    /// Where a GUI app looks, in order, before asking the login shell. Finder-launched apps get
    /// launchd's minimal PATH, so `which` alone would miss every one of these. Claude Code's own
    /// installer puts it in `~/.local/bin` (native) or `~/.claude/local` (the older local install).
    public static func candidates(home: String, cli: VisionCLI = .codex) -> [String] {
        let name = cli.executableName
        let local = cli == .claudeCode ? [home + "/.local/bin/claude", home + "/.claude/local/claude"] : [home + "/.local/bin/" + name]
        return local + ["/opt/homebrew/bin/" + name, "/usr/local/bin/" + name, home + "/.npm-global/bin/" + name, home + "/.volta/bin/" + name]
    }

    /// `~/.nvm/versions/node/<version>/bin/<name>`, newest version first: nvm's setup usually
    /// lives in `.zshrc`, which a non-interactive login shell does not read.
    public static func nvmCandidates(home: String, list: (String) -> [String], cli: VisionCLI = .codex) -> [String] {
        let versions = home + "/.nvm/versions/node"
        return list(versions).sorted { $0.localizedStandardCompare($1) == .orderedDescending }.map { "\(versions)/\($0)/bin/\(cli.executableName)" }
    }

    /// What the user's login shell knows: its PATH and where `command -v codex` and
    /// `command -v claude` point.
    public struct LoginShell: Equatable, Sendable {
        public var path: String?
        public var codex: String?
        public var claude: String?
        public init(path: String? = nil, codex: String? = nil, claude: String? = nil) { self.path = path; self.codex = codex; self.claude = claude }
        public func executable(for cli: VisionCLI) -> String? {
            switch cli {
            case .codex: codex
            case .claudeCode: claude
            case .antigravity: nil
            }
        }
    }

    static let pathMarker = "__CUTGOOD_PATH__=", codexMarker = "__CUTGOOD_CODEX__=", claudeMarker = "__CUTGOOD_CLAUDE__="
    /// Markers, because a login shell's profile may print its own lines first.
    public static let loginShellScript = "printf '%s%s\\n' '\(pathMarker)' \"$PATH\"; printf '%s%s\\n' '\(codexMarker)' \"$(command -v codex 2>/dev/null)\"; "
        + "printf '%s%s\\n' '\(claudeMarker)' \"$(command -v claude 2>/dev/null)\""

    public static func parseLoginShell(_ output: String) -> LoginShell {
        var shell = LoginShell()
        // `command -v` names an alias or function without a slash; only a path is usable.
        func path(_ line: String, _ marker: String) -> String? {
            let value = String(line.dropFirst(marker.count)).trimmingCharacters(in: .whitespaces)
            return value.hasPrefix("/") ? value : nil
        }
        for line in output.split(whereSeparator: \.isNewline).map(String.init) {
            if line.hasPrefix(pathMarker) { shell.path = String(line.dropFirst(pathMarker.count)) }
            if line.hasPrefix(codexMarker) { shell.codex = path(line, codexMarker) }
            if line.hasPrefix(claudeMarker) { shell.claude = path(line, claudeMarker) }
        }
        return shell
    }

    /// The first executable candidate, then nvm's, then the login shell's; nil when none is.
    public static func locate(home: String, isExecutable: (String) -> Bool, list: (String) -> [String] = { _ in [] }, loginShell: LoginShell?,
                              cli: VisionCLI = .codex) -> URL? {
        let paths = candidates(home: home, cli: cli) + nvmCandidates(home: home, list: list, cli: cli) + [loginShell?.executable(for: cli)].compactMap { $0 }
        return paths.first(where: isExecutable).map { URL(fileURLWithPath: $0) }
    }

    /// The child's environment. `codex` is usually a Node script (`#!/usr/bin/env node`), so PATH
    /// must reach `node`: the executable's own folder (and its symlink target's, for npm's
    /// `lib/node_modules` layout), then the login shell's PATH, then the app's, then the usual
    /// Homebrew and system folders. HOME is kept: the CLI's sign-in lives in `~/.codex`.
    public static func environment(executable: URL, loginPath: String?, base: [String: String], home: String) -> [String: String] {
        var environment = base
        let split = { (path: String?) -> [String] in (path ?? "").split(separator: ":").map(String.init) }
        var folders: [String] = [executable.deletingLastPathComponent().path, executable.resolvingSymlinksInPath().deletingLastPathComponent().path]
        folders += split(loginPath)
        folders += split(base["PATH"])
        folders += ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin"]
        var seen = Set<String>()
        environment["PATH"] = folders.filter { !$0.isEmpty && seen.insert($0).inserted }.joined(separator: ":")
        if environment["HOME"]?.isEmpty ?? true { environment["HOME"] = home }
        environment["NO_COLOR"] = "1"
        return environment
    }
}

#if os(macOS) || os(Linux)
extension CodexVision {
    /// What a child process left behind.
    public struct ProcessResult: Equatable, Sendable {
        public var status: Int32
        public var stdout: String
        public var stderr: String
        public var timedOut: Bool
    }

    /// Runs a child to completion without a shell: stdin is /dev/null, stdout and stderr go to
    /// files in `scratch` (a pipe could fill and block the child), and it is stopped after
    /// `timeout` seconds. Blocks its thread, so callers run it through `BlockingWork`;
    /// `child` is where the running process is published for cancellation.
    static func runSync(_ executable: URL, arguments: [String], environment: [String: String]?, directory: URL?, scratch: URL,
                        timeout: TimeInterval, child: Child) throws -> ProcessResult {
        let out = scratch.appendingPathComponent("stdout-\(UUID().uuidString).txt"), err = scratch.appendingPathComponent("stderr-\(UUID().uuidString).txt")
        _ = FileManager.default.createFile(atPath: out.path, contents: nil)
        _ = FileManager.default.createFile(atPath: err.path, contents: nil)
        defer { try? FileManager.default.removeItem(at: out); try? FileManager.default.removeItem(at: err) }
        let outHandle = try FileHandle(forWritingTo: out), errHandle = try FileHandle(forWritingTo: err)
        defer { try? outHandle.close(); try? errHandle.close() }
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        if let environment { process.environment = environment }
        if let directory { process.currentDirectoryURL = directory }
        process.standardInput = FileHandle.nullDevice; process.standardOutput = outHandle; process.standardError = errHandle
        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }
        try process.run()
        child.started(process)
        // Waits in short slices so a cancel is noticed; a child that outlives its SIGTERM by
        // `grace` seconds (a Node wrapper busy with its own child, say) is killed.
        let deadline = Date().addingTimeInterval(timeout), grace: TimeInterval = 3
        var timedOut = false, stoppedAt: Date?
        while exited.wait(timeout: .now() + 0.1) == .timedOut {
            if stoppedAt == nil, child.isCancelled || Date() >= deadline {
                timedOut = !child.isCancelled
                stoppedAt = Date()
                process.terminate()
            } else if let stoppedAt, Date().timeIntervalSince(stoppedAt) >= grace {
                kill(process.processIdentifier, SIGKILL)
                exited.wait()
                break
            }
        }
        if child.isCancelled { throw CancellationError() }
        let read = { (url: URL) in String(decoding: (try? Data(contentsOf: url)) ?? Data(), as: UTF8.self) }
        return ProcessResult(status: process.terminationStatus, stdout: read(out), stderr: read(err), timedOut: timedOut)
    }

    /// The running child, handed between the waiting thread and the task that may cancel it.
    final class Child: @unchecked Sendable {
        private let lock = NSLock()
        private var process: Process?
        private var cancelled = false
        var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return cancelled }
        /// A cancel that arrived before the launch stops the child as soon as it exists.
        func started(_ process: Process) {
            lock.lock(); self.process = process; let stop = cancelled; lock.unlock()
            if stop, process.isRunning { process.terminate() }
        }
        func cancel() {
            lock.lock(); cancelled = true; let running = process; lock.unlock()
            if let running, running.isRunning { running.terminate() }
        }
    }

    /// `runSync` on `BlockingWork`'s threads; cancelling the awaiting task terminates the child.
    public static func run(_ executable: URL, arguments: [String], environment: [String: String]? = nil, directory: URL? = nil,
                           timeout: TimeInterval) async throws -> ProcessResult {
        let child = Child()
        return try await BlockingWork.run(onCancel: { child.cancel() }) { cancellation in
            try cancellation.check()
            let scratch = try scratchDirectory()
            defer { try? FileManager.default.removeItem(at: scratch) }
            return try runSync(executable, arguments: arguments, environment: environment, directory: directory, scratch: scratch, timeout: timeout, child: child)
        }
    }

    static func scratchDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("cutgood-vision-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// Asks `/bin/zsh -l` for its PATH and `command -v codex`. Blocking; nil when it fails.
    public static func readLoginShell(shell: String = "/bin/zsh", timeout: TimeInterval = 10) -> LoginShell? {
        guard FileManager.default.isExecutableFile(atPath: shell), let scratch = try? scratchDirectory() else { return nil }
        defer { try? FileManager.default.removeItem(at: scratch) }
        guard let result = try? runSync(URL(fileURLWithPath: shell), arguments: ["-lc", loginShellScript], environment: nil, directory: nil,
                                        scratch: scratch, timeout: timeout, child: Child()), !result.timedOut else { return nil }
        return parseLoginShell(result.stdout)
    }

    /// Finds `codex` (or `claude`), builds its environment and asks it for its version, and
    /// Codex whether it can write its last message to a file. Nil when there is no executable
    /// at all. `login` is the login shell's answer when the caller already has it.
    public static func detect(_ cli: VisionCLI = .codex, home: String = NSHomeDirectory(), base: [String: String] = ProcessInfo.processInfo.environment,
                              shell: String = "/bin/zsh", login known: LoginShell? = nil) async -> CodexInstallation? {
        let login: LoginShell?
        if let known { login = known } else { login = try? await BlockingWork.run { _ in readLoginShell(shell: shell) } }
        let list = { (path: String) in (try? FileManager.default.contentsOfDirectory(atPath: path)) ?? [] }
        guard let executable = locate(home: home, isExecutable: { FileManager.default.isExecutableFile(atPath: $0) }, list: list, loginShell: login, cli: cli)
        else { return nil }
        let env = environment(executable: executable, loginPath: login?.path, base: base, home: home)
        var installation = CodexInstallation(cli: cli, executable: executable, environment: env, version: nil, supportsOutputFile: false)
        do {
            let version = try await run(executable, arguments: ["--version"], environment: env, timeout: 20)
            let line = version.stdout.split(whereSeparator: \.isNewline).first.map { String($0).trimmingCharacters(in: .whitespaces) } ?? ""
            guard version.status == 0, !line.isEmpty else {
                installation.problem = "It did not answer --version: " + tail(version.stderr.isEmpty ? version.stdout : version.stderr, 300)
                return installation
            }
            // `claude --version` says `1.0.113 (Claude Code)`; name it so the label reads on its own.
            installation.version = cli == .claudeCode && !line.lowercased().contains("claude") ? "\(line) (Claude Code)" : line
            guard cli == .codex else { return installation }
            let help = try await run(executable, arguments: ["exec", "--help"], environment: env, timeout: 20)
            installation.supportsOutputFile = help.status == 0 && help.stdout.contains("--output-last-message")
        } catch {
            installation.problem = "It could not be started: \(error.localizedDescription)"
        }
        return installation
    }

    /// Every CLI this Mac has, found in parallel with one login-shell read: what Settings
    /// offers. A CLI that is not there is absent.
    public static func detectAll(home: String = NSHomeDirectory(), base: [String: String] = ProcessInfo.processInfo.environment,
                                 shell: String = "/bin/zsh") async -> [VisionCLI: CodexInstallation] {
        let login = try? await BlockingWork.run { _ in readLoginShell(shell: shell) }
        async let codex = detect(.codex, home: home, base: base, shell: shell, login: login ?? LoginShell())
        async let claude = detect(.claudeCode, home: home, base: base, shell: shell, login: login ?? LoginShell())
        var found: [VisionCLI: CodexInstallation] = [:]
        if let codex = await codex { found[.codex] = codex }
        if let claude = await claude { found[.claudeCode] = claude }
        return found
    }

    static func tail(_ text: String, _ count: Int = 600) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.count > count ? "…" + String(trimmed.suffix(count)) : trimmed
    }
}

#endif

/// Asks the CLI about one batch of clips (FirstCutPro's `run_task`): the prompt with its schema,
/// the sheets attached in order, one retry carrying the failure reason, and a usage limit
/// reported as `rateLimited` so the caller pauses instead of failing the clips.
/// One schema-bound request to the CLI: a prompt, the JSON Schema its reply must match, the
/// images attached in order (none for a text pass) and the parser that validates the reply. A
/// parser throws `CodexVisionError.invalidReply` to have the runner retry once with the reason.
public struct CodexTask<Output: Sendable>: Sendable {
    public var prompt: String
    public var schema: String
    public var images: [URL]
    /// The task's own defaults (the editor pass asks for low effort); the runner's options win.
    public var options: CodexOptions
    public var parse: @Sendable (String) throws -> Output
    /// The job its calls are kept under (`AICallLog`); the asking task's when nil.
    public var job: AIJob?
    public init(prompt: String, schema: String, images: [URL] = [], options: CodexOptions = CodexOptions(),
                parse: @escaping @Sendable (String) throws -> Output) {
        self.prompt = prompt; self.schema = schema; self.images = images; self.options = options; self.parse = parse
    }
    /// What is sent: the prompt with the response rule and its schema.
    public var fullPrompt: String { prompt + CodexVision.responseRule(schema: schema) }

    /// The same task, its calls kept under `job`.
    public func job(_ job: AIJob) -> CodexTask {
        var task = self
        task.job = job
        return task
    }
}

#if os(macOS) || os(Linux)
/// The runner is not only for pictures: the rough cut's text passes (`RoughCutAI`) go through it
/// too, and not only for Codex: the installation's `cli` may be Claude Code.
public typealias CodexRunner = CodexVisionRunner

public struct CodexVisionRunner: Sendable {
    public var installation: CodexInstallation
    public var timeout: TimeInterval
    /// The user's model and effort; each wins over a task's own default. A task's defaults are
    /// Codex's (`astra`), so for Claude Code only the user's choice applies.
    public var options: CodexOptions

    public init(installation: CodexInstallation, timeout: TimeInterval = CodexVision.timeout, options: CodexOptions = .standard) {
        self.installation = installation; self.timeout = timeout; self.options = options
    }

    /// Runs any task: one retry carrying the failure reason, a usage limit thrown at once.
    public func perform<Output: Sendable>(_ task: CodexTask<Output>) async throws -> Output {
        guard installation.isReady else { throw CodexVisionError.notInstalled }
        let base = task.fullPrompt
        var failure: String?
        for _ in 0..<2 {
            try Task.checkCancellation()
            let prompt = base + (failure.map { "\n\nYour previous reply failed: \($0). Reply again with only valid JSON." } ?? "")
            do {
                let effective = installation.cli == .codex ? options.filled(from: task.options) : options
                let reply = try await AICallLog.$job.withValue(task.job?.rawValue ?? AICallLog.job) {
                    try await ask(prompt: prompt, sheets: task.images, options: effective)
                }
                return try task.parse(reply)
            } catch let error as CodexVisionError {
                if case .rateLimited = error { throw error }
                if case .unknownModel = error { throw error }
                failure = Self.reason(error)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                failure = Self.reason(error)
            }
        }
        throw CodexVisionError.failed("Codex failed after a retry: \(failure ?? "no reply")")
    }

    static func reason(_ error: Error) -> String {
        switch error as? CodexVisionError {
        case .invalidReply(let reason)?, .failed(let reason)?: reason
        default: error.localizedDescription
        }
    }

    /// One `codex exec` (or `claude -p`) in a scratch folder: the sheets copied in under plain
    /// names (no commas or spaces for the CLI to split on), Codex's last message written to a
    /// file when it can, Claude Code's read from its JSON wrapper.
    func ask(prompt: String, sheets: [URL], options: CodexOptions = CodexOptions()) async throws -> String {
        let started = Date()
        let engine = "\(installation.cli.displayName) on this Mac"
        do {
            let reply = try await askOnce(prompt: prompt, sheets: sheets, options: options)
            AICallLog.record(started: started, engine: engine, model: options.model, effort: options.reasoningEffort?.rawValue,
                             prompt: prompt, images: sheets.map(\.lastPathComponent), reply: reply, error: nil)
            return reply
        } catch {
            AICallLog.record(started: started, engine: engine, model: options.model, effort: options.reasoningEffort?.rawValue,
                             prompt: prompt, images: sheets.map(\.lastPathComponent), reply: nil, error: error)
            throw error
        }
    }

    private func askOnce(prompt: String, sheets: [URL], options: CodexOptions) async throws -> String {
        let scratch = try CodexVision.scratchDirectory()
        defer { try? FileManager.default.removeItem(at: scratch) }
        var images: [String] = []
        for (index, sheet) in sheets.enumerated() {
            let copy = scratch.appendingPathComponent("sheet-\(index + 1).jpg")
            try FileManager.default.copyItem(at: sheet, to: copy)
            images.append(copy.path)
        }
        let output = installation.supportsOutputFile ? scratch.appendingPathComponent("last-message.txt") : nil
        let arguments = installation.cli.arguments(prompt: prompt, images: images, outputFile: output?.path, options: options)
        let result = try await CodexVision.run(installation.executable, arguments: arguments, environment: installation.environment,
                                               directory: scratch, timeout: timeout)
        try Task.checkCancellation()
        if result.timedOut { throw CodexVisionError.failed("timed out after \(Int(timeout)) s") }
        if installation.cli == .claudeCode { return try claudeReply(result, model: options.model) }
        guard result.status == 0 else {
            let detail = CodexVision.tail(result.stderr.isEmpty ? result.stdout : result.stderr)
            // Only a failed run's own error is read for a limit: codex echoes the prompt, and a
            // clip's name could hold a marker.
            if CodexVision.looksRateLimited(detail) { throw CodexVisionError.rateLimited(CodexVision.tail(detail, 300)) }
            if CodexVision.looksLikeUnknownModel(detail) { throw CodexVisionError.unknownModel(model: options.model, detail: CodexVision.tail(detail, 300)) }
            throw CodexVisionError.failed("\(installation.cli.executableName) exited \(result.status): \(detail)")
        }
        if let output, let text = try? String(contentsOf: output, encoding: .utf8), !text.isEmpty { return text }
        return result.stdout
    }

    /// Claude Code's reply: the wrapper's `result`, or the failure it reports. Only a failed
    /// run's own text is read for a usage limit or a bad model; a good reply may quote anything.
    func claudeReply(_ result: CodexVision.ProcessResult, model: String?) throws -> String {
        let wrapper = VisionCLI.claudeResult(result.stdout)
        if result.status == 0, let wrapper, !wrapper.isError { return wrapper.text }
        if result.status == 0, wrapper == nil { return result.stdout }
        let detail = CodexVision.tail(wrapper?.text ?? (result.stderr.isEmpty ? result.stdout : result.stderr + "\n" + result.stdout))
        if CodexVision.looksRateLimited(detail) { throw CodexVisionError.rateLimited(CodexVision.tail(detail, 300)) }
        if CodexVision.looksLikeUnknownModel(detail) { throw CodexVisionError.unknownModel(model: model, detail: CodexVision.tail(detail, 300)) }
        throw CodexVisionError.failed(result.status == 0 ? "claude reported an error: \(detail)" : "claude exited \(result.status): \(detail)")
    }
}
#endif
