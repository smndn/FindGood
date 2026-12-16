import Foundation

// Which AI does each job, in both apps (docs: Settings › AI in CutGood, Settings in FindGood). One
// value for a choice (`ModelChoice`), one rule for what a model takes (`ModelChoice.choosing`), the roles
// CutGood's own Mac jobs have (`LocalAIRole`) and FindGood's jobs with their defaults (`FindGoodModels`),
// so CutGood shows FindGood's choices without a copy that could drift. The picker both apps show is
// `ModelChoicePicker` (ModelPicker.swift).

/// Which AI does a job: the CLI (Claude Code or Codex, each on its own subscription), the model, and
/// how hard it thinks. Saved as JSON `{"cli", "model", "effort"}`, which is FindGood's `AIChoice`.
public struct ModelChoice: Codable, Equatable, Hashable, Sendable {
    public var cli: VisionCLI
    /// As the CLI takes it: `claude-opus-5-5`, `gpt-6.1-sol`; empty for the CLI's own default.
    public var model: String
    /// Nil leaves it to the CLI.
    public var effort: CodexOptions.ReasoningEffort?

    public init(_ cli: VisionCLI, _ model: String, _ effort: CodexOptions.ReasoningEffort? = .medium) {
        self.cli = cli; self.model = model; self.effort = effort
    }

    public var options: CodexOptions { CodexOptions(model: model.isEmpty ? nil : model, reasoningEffort: effort) }

    /// The efforts `model` takes in `list`: its own when listed, else the CLI's usual ones. Empty for a
    /// model that takes none (Haiku).
    public static func efforts(_ cli: VisionCLI, model: String, in list: CLIModelList?) -> [CodexOptions.ReasoningEffort] {
        list?.models.first { $0.id == model }?.efforts ?? CLIModelStore.usualEfforts(cli)
    }

    /// `self` on another model, with an effort that model takes: the same one when it can; else none,
    /// the CLI's own, when that is allowed (`defaultEffort`); else the model's recommended effort, else its
    /// lowest. The one rule every picker uses.
    public func choosing(model id: String, in list: CLIModelList?, defaultEffort: Bool) -> ModelChoice {
        let allowed = Self.efforts(cli, model: id, in: list)
        var next = ModelChoice(cli, id, effort)
        guard !allowed.isEmpty else { next.effort = nil; return next }
        if let effort, allowed.contains(effort) { return next }
        if defaultEffort { next.effort = nil; return next }
        let recommended = list?.models.first { $0.id == id }?.defaultEffort
        next.effort = recommended.flatMap { allowed.contains($0) ? $0 : nil } ?? allowed.first
        return next
    }
}

// MARK: - Retired models

/// Models no longer used, each with the one that takes its place. Simon, 2026-10-21: "We really should not
/// be using GPT-6 Sol", so GPT-6.1 Sol replaces it. A saved choice of a retired model is read as its
/// replacement (`ModelChoice.current`, `RunnerChoice.current`), so the next call uses it without anyone's
/// settings being rewritten, and the model lists leave retired ones out. Records of past work (sidecars,
/// the catalog, call logs) keep the model that did it.
public enum RetiredModels {
    public static let replacements: [String: String] = ["gpt-6-sol": "gpt-6.1-sol"]

    /// `id`'s replacement when it is retired, else `id` as given.
    public static func current(_ id: String) -> String {
        replacements[id.trimmingCharacters(in: .whitespacesAndNewlines)] ?? id
    }
    public static func isRetired(_ id: String) -> Bool {
        replacements[id.trimmingCharacters(in: .whitespacesAndNewlines)] != nil
    }
}

extension ModelChoice {
    /// `self` with a retired model read as its replacement (`RetiredModels`), at the same effort.
    public var current: ModelChoice {
        var next = self
        next.model = RetiredModels.current(model)
        return next
    }
}

// MARK: - Words

/// Models and efforts in plain words (UI rules 9): "Claude Opus · thinks hard", never a raw id such as
/// "gpt-6-astra · Low". Pure, so it is tested.
public enum ModelWords {
    /// "Claude Opus" for Claude Code's `opus`, "GPT-6 Astra" for Codex's `gpt-6-astra`; the CLI's own
    /// display name when it gives one ("GPT-5.2 Codex"); "Claude Code's choice" for the default.
    public static func model(_ id: String, listedName: String? = nil, cli: VisionCLI) -> String {
        let id = id.trimmingCharacters(in: .whitespacesAndNewlines)
        if id.isEmpty { return "\(cli.displayName)’s choice" }
        if cli == .claudeCode {
            let lower = id.lowercased()
            if let family = ["opus", "sonnet", "haiku", "fable"].first(where: { lower.contains($0) }) {
                return "Claude " + family.prefix(1).uppercased() + family.dropFirst()
            }
            return "Claude " + words(listedName ?? id)
        }
        return words(listedName ?? id)
    }

    /// `gpt-6-astra` → `GPT-6 Astra`; a name with capitals or spaces is already words.
    public static func words(_ raw: String) -> String {
        if raw.contains(" ") || raw != raw.lowercased() { return raw }
        var words: [String] = []
        for part in raw.split(whereSeparator: { $0 == "-" || $0 == "_" }).map(String.init) {
            if part == "gpt" { words.append("GPT"); continue }
            if part.first?.isNumber == true, let last = words.last, last == "GPT" { words[words.count - 1] = "GPT-\(part)"; continue }
            words.append(part.prefix(1).uppercased() + part.dropFirst())
        }
        return words.joined(separator: " ")
    }

    /// An effort in a picker: "Extra high effort", "Default effort".
    public static func effortName(_ effort: CodexOptions.ReasoningEffort?) -> String {
        switch effort {
        case nil: "Default effort"
        case .xhigh?: "Extra high effort"
        case let effort?: effort.rawValue.capitalized + " effort"
        }
    }

    /// "Codex · GPT-6.1 Sol · medium", the model by its listed name, flagged when the list no longer has it.
    public static func describe(_ choice: ModelChoice, lists: [VisionCLI: CLIModelList]) -> String {
        let list = lists[choice.cli] ?? CLIModelStore.list(choice.cli, listed: [])
        let model = choice.model.isEmpty ? nil : list.name(choice.model) + (list.isListed(choice.model) ? "" : " (no longer listed)")
        return [choice.cli.displayName, model, choice.effort?.rawValue].compactMap { $0 }.joined(separator: " · ")
    }

    /// Whose plan a CLI on this Mac uses: "Uses the Claude subscription (Claude Code)".
    public static func subscription(_ cli: VisionCLI) -> String {
        cli == .codex ? "Uses the ChatGPT subscription (Codex)" : "Uses the Claude subscription (Claude Code)"
    }
}

// MARK: - CutGood's jobs on this Mac

// MARK: - FindGood's jobs

/// FindGood's AI jobs, their keys in FindGood's preferences (`org.cutgood.findgood`) and their defaults:
/// the one place both FindGood (`FindGoodSettings`, `AIChoice`) and CutGood's read-only "In FindGood"
/// take them from.
public enum FindGoodModels {
    public static let domain = "org.cutgood.findgood"
    /// The classifier's choice is kept as two plain strings (its model and effort), and since 2026-10 the
    /// CLI too, so a Claude alias (`opus`) runs through Claude Code. Without it, a model starting
    /// "claude" runs through Claude Code and any other through Codex.
    public static let classifierModelKey = "model"
    public static let classifierEffortKey = "effort"
    public static let classifierCLIKey = "classifierCLI"
    public static let useFallbackKey = "useFallback"

    public enum Job: String, CaseIterable, Identifiable, Sendable {
        case finder, clipCheck, checker, classifier, shots
        public var id: String { rawValue }
        /// Where its choice is kept (the classifier's: `classifierModelKey`, `classifierEffortKey`).
        public var key: String {
            switch self {
            case .finder: "finderAI"
            case .clipCheck: "clipCheckAI"
            case .checker: "checkerAI"
            case .classifier: FindGoodModels.classifierModelKey
            case .shots: "shotsAI"
            }
        }
        /// Where its backup is kept, the model used when its subscription hits the limit.
        public var backupKey: String {
            switch self {
            case .finder: "finderAIBackup"
            case .clipCheck: "clipCheckAIBackup"
            case .checker: "checkerAIBackup"
            case .classifier: "classifierAIBackup"
            case .shots: "shotsAIBackup"
            }
        }
        /// The default when nothing is chosen. The finder: Codex with live web search, how the hunting was
        /// done by hand. The checker and the classifier: Opus 5.5 at medium, the most accurate reader of
        /// contact sheets (docs/MODEL_COMPARISON.md). The clip check: many short looks, so the quicker Sonnet.
        public var defaultChoice: ModelChoice {
            switch self {
            case .finder: ModelChoice(.codex, "gpt-6.1-sol", .medium)
            // Shots: many small, plain looks (about ten shots a call), where Sonnet read 280 test shots well.
            case .clipCheck, .shots: ModelChoice(.claudeCode, "claude-sonnet-5-5", .medium)
            case .checker, .classifier: ModelChoice(.claudeCode, "claude-opus-5-5", .medium)
            }
        }
    }

    /// The backup when none is chosen: the other subscription's usual model at medium (Opus 5.5 for a
    /// Codex job, GPT-6.1 Sol for a Claude Code one), as every job used before backups could be chosen.
    public static func defaultBackup(for primary: ModelChoice) -> ModelChoice {
        primary.cli == .codex ? Job.checker.defaultChoice : Job.finder.defaultChoice
    }

    /// The CLI a classifier model runs through when none was saved: Claude models through Claude Code.
    public static func classifierCLI(for model: String) -> VisionCLI { model.hasPrefix("claude") ? .claudeCode : .codex }

    /// `job`'s choice in `values` (FindGood's preferences as a dictionary), its default when unset. A retired
    /// model saved there is read as its replacement (`RetiredModels`).
    public static func choice(_ job: Job, in values: [String: Any]) -> ModelChoice {
        if job == .classifier {
            guard let model = values[classifierModelKey] as? String else { return job.defaultChoice }
            let cli = (values[classifierCLIKey] as? String).flatMap(VisionCLI.init(rawValue:)) ?? classifierCLI(for: model)
            return ModelChoice(cli, RetiredModels.current(model), (values[classifierEffortKey] as? String).flatMap(CodexOptions.ReasoningEffort.init(rawValue:)) ?? .medium)
        }
        return decode(values[job.key]) ?? job.defaultChoice
    }

    /// `job`'s backup in `values`: the saved one while it is on the other subscription, else the default.
    public static func backup(_ job: Job, in values: [String: Any]) -> ModelChoice {
        let primary = choice(job, in: values)
        if let saved = decode(values[job.backupKey]), saved.cli != primary.cli { return saved }
        return defaultBackup(for: primary)
    }

    static func decode(_ value: Any?) -> ModelChoice? {
        (value as? Data).flatMap { try? JSONDecoder().decode(ModelChoice.self, from: $0) }?.current
    }
}
