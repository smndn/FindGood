import Foundation

/// A model the Codex or Claude Code CLI offers, as its picker names it.
public struct CLIModel: Codable, Equatable, Hashable, Sendable, Identifiable {
    /// What the CLI takes as `-m` / `--model`: `gpt-6-astra`, `opus`.
    public var id: String
    public var name: String
    /// The effort levels this model accepts, lowest first.
    public var efforts: [CodexOptions.ReasoningEffort]
    public var defaultEffort: CodexOptions.ReasoningEffort?
    public init(id: String, name: String, efforts: [CodexOptions.ReasoningEffort], defaultEffort: CodexOptions.ReasoningEffort? = nil) {
        self.id = id; self.name = name; self.efforts = efforts; self.defaultEffort = defaultEffort
    }
}

/// Reads the models each CLI offers. Codex prints its catalog (`codex debug models`). Claude
/// Code has no command that lists them: its own model list on disk (`readClaudeCatalog`) gives the
/// named versions, and its `--help` aliases (`fable`, `opus`, `sonnet`), which always point at the
/// latest model of each family, add any family it doesn't name.
public enum CLIModelCatalog {
    /// `claude --effort`'s levels, as its `--help` lists them.
    public static let claudeEfforts: [CodexOptions.ReasoningEffort] = [.low, .medium, .high, .xhigh, .max]

    /// The models Codex's own picker shows (`visibility: list`), in its order.
    public static func parseCodex(_ text: String) -> [CLIModel] {
        guard let data = text.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rows = root["models"] as? [[String: Any]] else { return [] }
        return rows.filter { ($0["visibility"] as? String ?? "list") == "list" }
            .sorted { ($0["priority"] as? Int ?? .max) < ($1["priority"] as? Int ?? .max) }
            .compactMap { row in
                guard let slug = row["slug"] as? String, CodexOptions.isValidModel(slug) else { return nil }
                let efforts = (row["supported_reasoning_levels"] as? [[String: Any]] ?? [])
                    .compactMap { ($0["effort"] as? String).flatMap(CodexOptions.ReasoningEffort.init(rawValue:)) }
                return CLIModel(id: slug, name: row["display_name"] as? String ?? slug,
                                efforts: efforts.isEmpty ? [.low, .medium, .high] : efforts,
                                defaultEffort: (row["default_reasoning_level"] as? String).flatMap(CodexOptions.ReasoningEffort.init(rawValue:)))
            }
    }

    /// The aliases `claude --help` names under `--model` ("an alias for the latest model (e.g.
    /// 'fable', 'opus', or 'sonnet')").
    public static func parseClaudeHelp(_ text: String) -> [CLIModel] {
        guard let start = text.range(of: "--model <model>") else { return [] }
        let tail = text[start.upperBound...]
        let end = tail.range(of: "full name")?.lowerBound ?? tail.index(tail.startIndex, offsetBy: min(400, tail.count))
        let block = String(tail[..<end])
        guard let pattern = try? NSRegularExpression(pattern: "'([a-z][a-z0-9.-]*)'") else { return [] }
        var seen = Set<String>()
        return pattern.matches(in: block, range: NSRange(block.startIndex..., in: block)).compactMap { match in
            guard let range = Range(match.range(at: 1), in: block) else { return nil }
            let alias = String(block[range])
            guard seen.insert(alias).inserted, CodexOptions.isValidModel(alias) else { return nil }
            return CLIModel(id: alias, name: alias.prefix(1).uppercased() + alias.dropFirst(), efforts: claudeEfforts)
        }
    }

    /// The models Claude Code's own `/model` picker offers, as it keeps them on disk
    /// (`~/.claude/cache/model-catalog/*.json`, fetched by Claude Code from Anthropic): each model's
    /// id, name and the efforts it takes, its recommended effort as the default. Claude Code has no
    /// command that lists models, so this file is the closest to a live list. Main models first,
    /// then the older ones it keeps under "more". Nil when the file isn't one.
    public static func parseClaudeCatalog(_ data: Data) -> ClaudeCatalog? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let catalog = root["catalog"] as? [String: Any], let config = catalog["config"] as? [String: Any],
              let rows = config["models"] as? [[String: Any]] else { return nil }
        let models: [CLIModel] = rows.enumerated()
            .sorted { (($0.element["section"] as? String ?? "main") == "main" ? 0 : 1, $0.offset) < (($1.element["section"] as? String ?? "main") == "main" ? 0 : 1, $1.offset) }
            .compactMap { _, row in
                guard let id = row["id"] as? String, CodexOptions.isValidModel(id) else { return nil }
                let thinking = row["thinking"] as? [String: Any] ?? [:]
                let options = (thinking["effort_options"] as? [[String: Any]] ?? [])
                let efforts = options.compactMap { ($0["id"] as? String).flatMap(CodexOptions.ReasoningEffort.init(rawValue:)) }
                let recommended = options.first { $0["badge"] != nil }.flatMap { ($0["id"] as? String).flatMap(CodexOptions.ReasoningEffort.init(rawValue:)) }
                return CLIModel(id: id, name: row["name"] as? String ?? id,
                                efforts: (thinking["type"] as? String) == "none" ? [] : (efforts.isEmpty ? claudeEfforts : efforts),
                                defaultEffort: recommended)
            }
        guard !models.isEmpty else { return nil }
        let fetched = (root["fetchedAt"] as? Double).map { Date(timeIntervalSince1970: $0 / 1000) }
        return ClaudeCatalog(models: models, fetched: fetched, surface: catalog["surface"] as? String)
    }

    /// Claude Code's own model list on this Mac (`parseClaudeCatalog`), read only: the newest kept for Claude
    /// Code itself (`cc`), else the newest of any. `folder` is Claude Code's settings folder
    /// (`CLAUDE_CONFIG_DIR`, else `~/.claude`).
    public static func readClaudeCatalog(in folder: URL) -> ClaudeCatalog? {
        let directory = folder.appendingPathComponent("cache/model-catalog", isDirectory: true)
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        let catalogs = files.filter { $0.pathExtension == "json" }.compactMap { (try? Data(contentsOf: $0)).flatMap(parseClaudeCatalog) }
        let newest = { (a: ClaudeCatalog, b: ClaudeCatalog) in (a.fetched ?? .distantPast) < (b.fetched ?? .distantPast) }
        return catalogs.filter { $0.surface == "cc" }.max(by: newest) ?? catalogs.max(by: newest)
    }

    /// Claude Code's settings folder for an installation: its `CLAUDE_CONFIG_DIR`, else `~/.claude`.
    public static func claudeFolder(environment: [String: String]) -> URL {
        if let folder = environment["CLAUDE_CONFIG_DIR"], !folder.isEmpty { return URL(fileURLWithPath: folder, isDirectory: true) }
        #if os(macOS)
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude", isDirectory: true)
        #else
        return URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true).appendingPathComponent(".claude", isDirectory: true)
        #endif
    }

    #if os(macOS) || os(Linux)
    /// What a CLI said when asked for its models: the models, or why there are none.
    public struct Answer: Equatable, Sendable {
        public var models: [CLIModel]
        /// "timed out after 20 s", "exited with code 1: unknown command", "listed nothing it could read".
        public var problem: String?
        /// How long it took to answer.
        public var seconds: Double
        public init(models: [CLIModel], problem: String? = nil, seconds: Double = 0) { self.models = models; self.problem = problem; self.seconds = seconds }
    }

    /// The command asked: `codex debug models`, `claude --help`.
    public static func arguments(_ cli: VisionCLI) -> [String] {
        switch cli {
        case .codex: ["debug", "models"]
        case .claudeCode: ["--help"]
        case .antigravity: ["models"]
        }
    }
    public static let askTimeout: TimeInterval = 20

    /// Asks the installed CLI, keeping why it said nothing (`problemWords`).
    public static func ask(_ installation: CodexInstallation) async -> Answer {
        let started = Date()
        let result: CodexVision.ProcessResult
        do {
            result = try await CodexVision.run(installation.executable, arguments: arguments(installation.cli),
                                               environment: installation.environment, timeout: askTimeout)
        } catch {
            return Answer(models: [], problem: "couldn’t be started: \(error.localizedDescription)", seconds: Date().timeIntervalSince(started))
        }
        let seconds = Date().timeIntervalSince(started)
        let models = result.status == 0 && !result.timedOut
            ? (installation.cli == .codex ? parseCodex(result.stdout) : installation.cli == .claudeCode ? parseClaudeHelp(result.stdout) : CLIModelStore.builtIn(.antigravity)) : []
        return Answer(models: models, problem: models.isEmpty ? problemWords(result) : nil, seconds: seconds)
    }

    /// Why a CLI's answer has no models, in words: it timed out, it stopped with an error (and the end of
    /// what it said), it said nothing, or nothing it said read as a model.
    public static func problemWords(_ result: CodexVision.ProcessResult) -> String {
        func tail(_ text: String) -> String? {
            let lines = text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            guard !lines.isEmpty else { return nil }
            return String(lines.suffix(2).joined(separator: " ").prefix(300))
        }
        if result.timedOut { return "timed out after \(Int(askTimeout)) s" }
        if result.status != 0 {
            return "exited with code \(result.status)" + (tail(result.stderr).map { ": " + $0 } ?? tail(result.stdout).map { ": " + $0 } ?? "")
        }
        if result.stdout.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return "answered with nothing" }
        return "listed nothing CutGood could read as a model"
    }
    #endif
}

/// Claude Code's own model list as it keeps it on disk (`CLIModelCatalog.parseClaudeCatalog`).
public struct ClaudeCatalog: Equatable, Sendable {
    public var models: [CLIModel]
    /// When Claude Code fetched it.
    public var fetched: Date?
    /// `cc` for Claude Code itself, `ccd` for the desktop app.
    public var surface: String?
    public init(models: [CLIModel], fetched: Date? = nil, surface: String? = nil) {
        self.models = models; self.fetched = fetched; self.surface = surface
    }
}
