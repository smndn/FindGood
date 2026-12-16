import Foundation
import CutGoodCore

/// Which AI does a job: the CLI (Claude Code or Codex, each on its own subscription), the model,
/// and how hard it thinks. The one value both apps keep a choice in (`ModelChoice` in CutGoodCore), saved
/// as the same JSON as before (`cli`, `model`, `effort`).
public typealias AIChoice = ModelChoice

extension ModelChoice {
    /// Codex with live web search: how the hunting was done by hand (`FindGoodModels`, shared with CutGood).
    public static var finder: AIChoice { FindGoodModels.Job.finder.defaultChoice }
    /// The most accurate reader of contact sheets (docs/MODEL_COMPARISON.md).
    public static var checker: AIChoice { FindGoodModels.Job.checker.defaultChoice }
    /// Checking each found clip against its beats: many short looks, so the quicker Sonnet.
    public static var clipCheck: AIChoice { FindGoodModels.Job.clipCheck.defaultChoice }
    /// Sorts and describes shots (docs/SHOT_LANGUAGE.md): many small looks, so Sonnet.
    public static var shots: AIChoice { FindGoodModels.Job.shots.defaultChoice }

    /// The other subscription's usual model, for when this one hits its usage limit and no backup is chosen.
    public var fallback: AIChoice { FindGoodModels.defaultBackup(for: self) }

    /// `claude:claude-opus-5-5:high`, `codex:gpt-6.1-sol`: for the command line.
    public init?(argument: String) {
        let parts = argument.split(separator: ":").map(String.init)
        guard let first = parts.first else { return nil }
        let cli: VisionCLI = ["claude", "claudecode", "claude-code"].contains(first.lowercased()) ? .claudeCode
            : first.lowercased() == "codex" ? .codex : (first.hasPrefix("claude") ? .claudeCode : .codex)
        let named = ["claude", "claudecode", "claude-code", "codex"].contains(first.lowercased())
        let model = named ? (parts.count > 1 ? parts[1] : "") : first
        let effortText = named ? (parts.count > 2 ? parts[2] : nil) : (parts.count > 1 ? parts[1] : nil)
        self.init(cli, model, effortText.flatMap(CodexOptions.ReasoningEffort.init(rawValue:)) ?? .medium)
    }

    /// Claude Code's models by name (`CLIModelStore.builtIn`, shared with CutGood). Its `--help` only
    /// offers family aliases, which always mean the newest; these pin the version, so a run says
    /// exactly what did the work.
    public static var claudeModels: [CLIModel] { CLIModelStore.builtIn(.claudeCode) }

    /// Every model a CLI offers (`CLIModelStore.list`): Codex's own list, else the built-in one; for
    /// Claude Code the named models, then any alias its `--help` lists for a family not named.
    public static func models(_ cli: VisionCLI, listed: [CLIModel]) -> [CLIModel] {
        CLIModelStore.list(cli, listed: listed).models
    }

    /// Where a job's AI runs and whose plan it uses, for Settings: "Uses the Claude subscription (Claude Code)".
    public static func subscription(_ cli: VisionCLI) -> String { ModelWords.subscription(cli) }
}
