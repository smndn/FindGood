import Foundation

/// The models each CLI offers, as last asked, kept on disk so both apps (CutGood and FindGood) show
/// the same lists without asking every time: `~/Library/Application Support/CutGood/cli-models.json`.
/// Asked again when a Settings pane opens, at launch when older than a day, and by Refresh. A CLI that
/// isn't installed or doesn't answer gets the built-in list, and says so.
public struct CLIModelList: Codable, Equatable, Sendable {
    public enum Source: String, Codable, Sendable {
        /// What the CLI listed (Codex: `codex debug models`; Claude Code: its own model list on disk,
        /// else the built-in named versions, then its `--help` aliases). `origin` says which.
        case cli
        /// The built-in list (`CLIModelStore.builtIn`): the CLI isn't installed or didn't answer.
        case builtIn
    }
    public var cli: VisionCLI
    public var models: [CLIModel]
    public var source: Source
    public var refreshed: Date
    /// Why it is the built-in list: "isn't installed", "didn't answer".
    public var problem: String?
    /// Where a listed one came from when it isn't simply the CLI ("Claude Code’s own model list"); nil
    /// for the CLI itself. An older build reading the file skips it.
    public var origin: String?

    public init(cli: VisionCLI, models: [CLIModel], source: Source, refreshed: Date, problem: String? = nil, origin: String? = nil) {
        self.cli = cli; self.models = models; self.source = source; self.refreshed = refreshed; self.problem = problem; self.origin = origin
    }

    /// Older than `CLIModelStore.maxAge`: asked again at launch.
    public func isStale(now: Date = Date()) -> Bool { now.timeIntervalSince(refreshed) > CLIModelStore.maxAge }

    /// "From Codex, refreshed 2 h ago", "From Claude Code’s own model list, refreshed 2 h ago",
    /// "Built-in list; Codex didn't answer".
    public func describe(now: Date = Date()) -> String {
        switch source {
        case .cli: "From \(origin ?? cli.displayName), refreshed \(CLIModelStore.ago(refreshed, now: now))"
        case .builtIn: "Built-in list; \(cli.displayName) \(problem ?? "didn’t answer")"
        }
    }

    /// The models to offer, with `selected` (a model chosen earlier) kept when it is no longer listed,
    /// so it stays selected and can be flagged (`isListed`).
    public func models(keeping selected: String?) -> [CLIModel] {
        guard let selected, !selected.isEmpty, !isListed(selected) else { return models }
        return models + [CLIModel(id: selected, name: selected, efforts: CLIModelStore.usualEfforts(cli))]
    }
    /// False for a chosen model the list no longer has ("no longer listed"). Empty (the CLI's default) is listed.
    public func isListed(_ id: String?) -> Bool {
        guard let id, !id.isEmpty else { return true }
        return models.contains { $0.id == id }
    }
    /// A model's name as listed, else the id.
    public func name(_ id: String) -> String { models.first { $0.id == id }?.name ?? id }
}

public enum CLIModelStore {
    /// A day: older lists are asked again at launch.
    public static let maxAge: TimeInterval = 24 * 60 * 60
    public static let codexEfforts: [CodexOptions.ReasoningEffort] = [.low, .medium, .high, .xhigh]
    /// The efforts a model the list doesn't know is offered: Claude Code's `--effort` levels, Codex's usual four.
    /// The one place both apps' pickers fall back to, so they agree.
    public static func usualEfforts(_ cli: VisionCLI) -> [CodexOptions.ReasoningEffort] {
        switch cli {
        case .codex: codexEfforts
        case .claudeCode: CLIModelCatalog.claudeEfforts
        case .antigravity: antigravityEfforts
        }
    }

    /// Antigravity's thinking levels (Low, Medium, High, Extra).
    public static let antigravityEfforts: [CodexOptions.ReasoningEffort] = [.low, .medium, .high, .xhigh]

    /// The id Antigravity takes for a model at an effort: `gemini-4-neon` at high is `gemini-4-neon-high`; one already
    /// naming its level, or with no effort given, as it is.
    public static func antigravityModelId(_ model: String, effort: CodexOptions.ReasoningEffort?) -> String {
        let levels = antigravityEfforts.map(\.rawValue)
        if let last = model.split(separator: "-").last, levels.contains(String(last)) { return model }
        guard let effort else { return model }
        let level = antigravityEfforts.contains(effort) ? effort : (effort == .low ? .low : .high)
        return model + "-" + level.rawValue
    }
    /// Where a Claude Code list came from, as the Models settings say it.
    public static let claudeCatalogOrigin = "Claude Code’s own model list"
    public static let claudeHelpOrigin = "Claude Code’s help (aliases only; the named versions are built in)"

    /// Whether this is CutGood Beta (`org.cutgood.beta`): it keeps its own list and never writes the shared one. Tests
    /// (and NextKit's `NextAppSupport.betaOverride`) say.
    nonisolated(unsafe) public static var betaOverride: Bool?
    public static var isBeta: Bool { betaOverride ?? (Bundle.main.bundleIdentifier == "org.cutgood.beta") }

    /// The shared file CutGood and FindGood read and write; CutGood Beta's own in the beta.
    public static var defaultURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent(isBeta ? "CutGood Beta/cli-models.json" : "CutGood/cli-models.json")
    }

    /// The models when a CLI can't be asked. Claude Code's are also always first in its list: its CLI
    /// only names family aliases (`opus`, always the newest), so these pin the versions. Ids as the
    /// CLIs take them.
    public static func builtIn(_ cli: VisionCLI) -> [CLIModel] {
        switch cli {
        case .claudeCode:
            return [("claude-opus-5-5", "Opus 5.5"), ("claude-fable-5-1", "Fable 5.1"), ("claude-sonnet-5-5", "Sonnet 5.5"),
                    ("claude-sonnet-5", "Sonnet 5"), ("claude-haiku-4-5-20251001", "Haiku 4.5")]
                .map { CLIModel(id: $0.0, name: $0.1, efforts: CLIModelCatalog.claudeEfforts, defaultEffort: .medium) }
        case .codex:
            return [("gpt-6.1-sol", "GPT-6.1 Sol"), ("gpt-6-astra", "GPT-6 Astra")]
                .map { CLIModel(id: $0.0, name: $0.1, efforts: codexEfforts, defaultEffort: .medium) }
        case .antigravity:
            // `agy models` (1.5.18), Gemini only: Antigravity offers its Claude models over ACP only to named editors.
            // Gemini 4 Argon leaves the plans on 2026-11-30, so it isn't offered.
            return [CLIModel(id: "gemini-4-neon", name: "Gemini 4 Neon", efforts: antigravityEfforts, defaultEffort: .high),
                    CLIModel(id: "gemini-4-carbon", name: "Gemini 4 Carbon", efforts: [.low, .medium, .high], defaultEffort: .medium),
                    CLIModel(id: "gemini-4-hydrogen", name: "Gemini 4 Hydrogen", efforts: antigravityEfforts, defaultEffort: .high),
                    CLIModel(id: "gemini-3.8-flash", name: "Gemini 3.8 Flash", efforts: [.low, .medium, .high], defaultEffort: .medium)]
        }
    }

    /// The list for `cli` from what it answered: nil, it wasn't installed; empty, it didn't answer.
    /// Codex: its own list (its names, its default effort), less the retired models (`RetiredModels`).
    /// Claude Code: the named versions (from its
    /// own model list on disk, `catalog`, else the built-in ones), then any alias its `--help` lists for
    /// a family not named.
    /// `why`: what the CLI said when it gave no models ("timed out after 20 s"), added to "didn’t answer".
    public static func list(_ cli: VisionCLI, listed: [CLIModel]?, catalog: ClaudeCatalog? = nil, now: Date = Date(), why: String? = nil) -> CLIModelList {
        guard let listed else {
            return CLIModelList(cli: cli, models: builtIn(cli), source: .builtIn, refreshed: now, problem: "isn’t installed on this Mac")
        }
        let catalog = cli == .claudeCode ? catalog : nil
        guard !listed.isEmpty || catalog != nil else {
            return CLIModelList(cli: cli, models: builtIn(cli), source: .builtIn, refreshed: now, problem: "didn’t answer" + (why.map { " (\($0))" } ?? ""))
        }
        switch cli {
        case .codex, .antigravity: return CLIModelList(cli: cli, models: withoutRetired(listed), source: .cli, refreshed: now)
        case .claudeCode:
            return CLIModelList(cli: cli, models: merge(named: catalog?.models ?? builtIn(.claudeCode), aliases: listed), source: .cli, refreshed: now,
                                origin: catalog == nil ? claudeHelpOrigin : claudeCatalogOrigin)
        }
    }

    /// `models` less the retired ones (`RetiredModels`), which are never offered.
    public static func withoutRetired(_ models: [CLIModel]) -> [CLIModel] { models.filter { !RetiredModels.isRetired($0.id) } }

    /// Claude Code's named versions, then each alias (`opus`, `nova`) for a family none of them is
    /// (`claude-opus-5-5` is the opus family). The one rule for this Mac's list and the runner's.
    public static func merge(named: [CLIModel], aliases: [CLIModel]) -> [CLIModel] {
        let families = Set(named.compactMap { family($0.id) })
        let namedIds = Set(named.map(\.id))
        return named + aliases.filter { !families.contains($0.id) && !namedIds.contains($0.id) }
    }
    /// `opus` for `claude-opus-5-5`; nil for an id that isn't a named Claude version.
    public static func family(_ id: String) -> String? {
        let parts = id.split(separator: "-")
        guard parts.count > 1, parts[0] == "claude" else { return nil }
        return String(parts[1])
    }

    /// The saved lists; empty when there is no file or it can't be read. A model retired since the list was
    /// asked (`RetiredModels`) is left out.
    public static func load(from url: URL = defaultURL) -> [VisionCLI: CLIModelList] {
        guard let data = try? Data(contentsOf: url) else { return [:] }
        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
        guard var lists = try? decoder.decode([CLIModelList].self, from: data) else { return [:] }
        for index in lists.indices { lists[index].models = withoutRetired(lists[index].models) }
        return Dictionary(lists.map { ($0.cli, $0) }, uniquingKeysWith: { _, last in last })
    }

    public static func save(_ lists: [VisionCLI: CLIModelList], to url: URL = defaultURL) {
        let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601; encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(VisionCLI.allCases.compactMap { lists[$0] }) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }

    /// The saved list for each CLI, the built-in one where none is saved yet (not yet asked).
    public static func current(from url: URL = defaultURL) -> [VisionCLI: CLIModelList] {
        var lists = load(from: url)
        for cli in VisionCLI.allCases where lists[cli] == nil {
            lists[cli] = CLIModelList(cli: cli, models: builtIn(cli), source: .builtIn, refreshed: .distantPast, problem: "hasn’t been asked yet")
        }
        return lists
    }

    /// True when any saved list is missing or older than a day.
    public static func needsRefresh(_ lists: [VisionCLI: CLIModelList], now: Date = Date()) -> Bool {
        VisionCLI.asked.contains { lists[$0]?.isStale(now: now) ?? true }
    }

    #if os(macOS) || os(Linux)
    /// The log every refresh writes to, one line per CLI asked and per answer (Settings › AI, Show Log).
    public static let logKey = "models"

    /// Asks each CLI (found or not, `installations`) for its models and saves the lists. Each question
    /// and answer goes in the "models" log (`ProcessLogs`).
    public static func refresh(_ installations: [VisionCLI: CodexInstallation?], to url: URL = defaultURL,
                               logs: ProcessLogs = .shared) async -> [VisionCLI: CLIModelList] {
        var lists = load(from: url)
        logs.post(logKey, "Refreshing the model lists")
        for cli in VisionCLI.asked {
            guard let found = installations[cli] else { continue }
            guard let installation = found, installation.isReady else {
                lists[cli] = list(cli, listed: nil)
                let why = found?.problem.map { ": \($0)" } ?? ""
                logs.post(logKey, "\(cli.displayName) isn’t installed on this Mac\(why); its built-in list is used", level: .warning)
                continue
            }
            let command = ([installation.executable.lastPathComponent] + CLIModelCatalog.arguments(cli)).joined(separator: " ")
            logs.post(logKey, "Asking \(cli.displayName): \(command) (\(installation.executable.path)\(installation.version.map { ", \($0)" } ?? ""))")
            // Claude Code: its own model list on disk too, read only; never a paid request.
            let catalogFolder = CLIModelCatalog.claudeFolder(environment: installation.environment)
            let catalog = cli == .claudeCode ? CLIModelCatalog.readClaudeCatalog(in: catalogFolder) : nil
            if cli == .claudeCode {
                logs.post(logKey, catalog.map { "Read Claude Code’s own model list: \($0.models.count) models\($0.fetched.map { ", fetched \(ago($0))" } ?? "")" }
                    ?? "Claude Code’s own model list isn’t in \(catalogFolder.path)/cache/model-catalog; the built-in named versions are used")
            }
            let answer = await CLIModelCatalog.ask(installation)
            let made = list(cli, listed: answer.models, catalog: catalog, why: answer.problem)
            lists[cli] = made
            let took = String(format: "%.1f s", answer.seconds)
            if let problem = answer.problem {
                logs.post(logKey, "\(cli.displayName) \(problem) (after \(took))", level: made.source == .builtIn ? .error : .warning)
            } else {
                logs.post(logKey, "\(cli.displayName) answered in \(took): \(answer.models.count) \(answer.models.count == 1 ? "model" : "models")")
            }
            logs.post(logKey, "\(cli.displayName): \(made.describe(now: made.refreshed)), \(made.models.count) to choose from")
        }
        save(lists, to: url)
        logs.post(logKey, "Saved the lists to \(url.path)")
        return current(from: url)
    }

    /// Finds both CLIs, asks them, saves.
    public static func refresh(to url: URL = defaultURL) async -> [VisionCLI: CLIModelList] {
        let found = await CodexVision.detectAll()
        return await refresh(Dictionary(uniqueKeysWithValues: VisionCLI.asked.map { ($0, found[$0]) }), to: url)
    }
    #endif

    /// "just now", "5 min ago", "2 h ago", "3 days ago", "never".
    public static func ago(_ date: Date, now: Date = Date()) -> String {
        if date == .distantPast { return "never" }
        let seconds = max(0, now.timeIntervalSince(date))
        if seconds < 60 { return "just now" }
        if seconds < 3600 { return "\(Int(seconds / 60)) min ago" }
        if seconds < 86400 { return "\(Int(seconds / 3600)) h ago" }
        let days = Int(seconds / 86400)
        return days == 1 ? "1 day ago" : "\(days) days ago"
    }
}
