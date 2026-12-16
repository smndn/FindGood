import Foundation
import CutGoodCore

/// FindGood's AI settings as UserDefaults keeps them: one place for the keys the Settings window, the
/// project header's Finder and Checker menus, Gather's classifier popover and its Good Junk strip all
/// read and write, so they always agree.
public struct FindGoodSettings {
    // The AI jobs' keys and defaults are `FindGoodModels`' (CutGoodCore), so CutGood reads them the same way.
    public static let finderKey = FindGoodModels.Job.finder.key
    public static let checkerKey = FindGoodModels.Job.checker.key
    public static let clipCheckKey = FindGoodModels.Job.clipCheck.key
    public static let shotsKey = FindGoodModels.Job.shots.key
    public static let describeNewShotsKey = "describeNewShots"
    public static let webSearchesKey = "webSearchesAtOnce"
    /// "Web searches at once": 1 to 4.
    public static let webSearchesRange = 1...4
    public static let classifierModelKey = FindGoodModels.classifierModelKey
    public static let classifierEffortKey = FindGoodModels.classifierEffortKey
    public static let classifierCLIKey = FindGoodModels.classifierCLIKey
    public static let useFallbackKey = FindGoodModels.useFallbackKey
    public static let takeHuntsKey = "goodjunk.takeHunts"
    /// How much a hunt does at once (docs/HUNT_WORKER.md): clip checks, YouTube downloads, YouTube searches.
    public static let checksKey = "checksAtOnce"
    public static let checksRange = 1...8
    public static let youTubeDownloadsKey = "youTubeDownloadsAtOnce"
    public static let youTubeDownloadsRange = 1...2
    public static let youTubeSearchesKey = "youTubeSearchesAtOnce"
    public static let youTubeSearchesRange = 1...4
    /// The private Public Domain vault on Warehouse (docs/PUBLIC_DOMAIN_VAULT.md), searched first in hunts and in its tab.
    public static let publicDomainURLKey = "publicDomainURL"
    public static let defaultPublicDomainURL = "http://warehouse:8082"

    /// The classifier's models from the built-in lists, by name.
    public static var classifierModels: [(id: String, name: String)] { classifierModels(from: [:]) }
    /// The classifier's models from the lists the CLIs gave (`CLIModelStore`), the built-in ones where
    /// a CLI has none: Claude Code's (its aliases too, now its CLI is kept with the choice), then Codex's.
    public static func classifierModels(from lists: [VisionCLI: CLIModelList]) -> [(id: String, name: String)] {
        let claude = lists[.claudeCode]?.models ?? CLIModelStore.builtIn(.claudeCode)
        let codex = lists[.codex]?.models ?? CLIModelStore.builtIn(.codex)
        return claude.map { ($0.id, "Claude " + $0.name) } + codex.map { ($0.id, "Codex " + $0.name) }
    }
    /// Opus 5.5 at medium measured best (docs/MODEL_COMPARISON.md).
    public static let defaultClassifierModel = FindGoodModels.Job.classifier.defaultChoice.model

    public var defaults: UserDefaults
    public init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    /// Searches the web for footage for each beat.
    public var finder: AIChoice {
        get { saved(Self.finderKey) ?? .finder }
        nonmutating set { save(newValue, Self.finderKey) }
    }
    /// Breaks scripts into beats and picks from your own B-roll.
    public var checker: AIChoice {
        get { saved(Self.checkerKey) ?? .checker }
        nonmutating set { save(newValue, Self.checkerKey) }
    }
    /// Checks each found clip against its beats. Unset (everyone before this setting) is the Sonnet default.
    public var clipCheck: AIChoice {
        get { saved(Self.clipCheckKey) ?? .clipCheck }
        nonmutating set { save(newValue, Self.clipCheckKey) }
    }
    /// Sorts each clip's shots and describes the B-roll ones (`ShotDescriber`).
    public var shots: AIChoice {
        get { saved(Self.shotsKey) ?? .shots }
        nonmutating set { save(newValue, Self.shotsKey) }
    }
    /// Describe the shots of new downloads after each hunt, without being asked (on unless turned off).
    public var describeNewShots: Bool {
        get { defaults.object(forKey: Self.describeNewShotsKey) as? Bool ?? true }
        nonmutating set { defaults.set(newValue, forKey: Self.describeNewShotsKey) }
    }
    /// Finder requests at once.
    public var webSearches: Int {
        get {
            let value = defaults.integer(forKey: Self.webSearchesKey)
            return value == 0 ? FindRun.Options().hunts : min(max(value, Self.webSearchesRange.lowerBound), Self.webSearchesRange.upperBound)
        }
        nonmutating set { defaults.set(min(max(newValue, Self.webSearchesRange.lowerBound), Self.webSearchesRange.upperBound), forKey: Self.webSearchesKey) }
    }
    /// Describes the archive's clips from their contact sheets: its CLI, model and effort. Kept as the plain
    /// strings it always was (`model`, `effort`), and its CLI (`classifierCLI`) so a Claude alias runs through
    /// Claude Code; without one, a model starting "claude" does.
    public var classifier: AIChoice {
        get { FindGoodModels.choice(.classifier, in: values) }
        nonmutating set {
            classifierModel = newValue.model
            classifierEffort = newValue.effort ?? .medium
            defaults.set(newValue.cli.rawValue, forKey: Self.classifierCLIKey)
        }
    }
    /// A retired model saved here is read as its replacement (`RetiredModels`).
    public var classifierModel: String {
        get { defaults.string(forKey: Self.classifierModelKey).map(RetiredModels.current) ?? Self.defaultClassifierModel }
        nonmutating set { defaults.set(newValue, forKey: Self.classifierModelKey) }
    }
    public var classifierEffort: CodexOptions.ReasoningEffort {
        get { CodexOptions.ReasoningEffort(rawValue: defaults.string(forKey: Self.classifierEffortKey) ?? "") ?? .medium }
        nonmutating set { defaults.set(newValue.rawValue, forKey: Self.classifierEffortKey) }
    }
    /// The backup each job moves to when its subscription hits the limit: one chosen in Settings while it is
    /// on the other subscription, else that subscription's usual model (`FindGoodModels.backup`).
    public func backup(_ job: FindGoodModels.Job) -> AIChoice { FindGoodModels.backup(job, in: values) }
    public func setBackup(_ choice: AIChoice?, for job: FindGoodModels.Job) {
        if let choice, let data = try? JSONEncoder().encode(choice) { defaults.set(data, forKey: job.backupKey) } else { defaults.removeObject(forKey: job.backupKey) }
    }
    /// True once a backup is chosen for `job` (still on the other subscription).
    public func hasOwnBackup(_ job: FindGoodModels.Job) -> Bool {
        defaults.data(forKey: job.backupKey).flatMap { try? JSONDecoder().decode(AIChoice.self, from: $0) }.map { $0.cli != FindGoodModels.choice(job, in: values).cli } ?? false
    }

    /// The hunt's AIs as saved: the finder, the checker and the clip check, each with its backup while
    /// "use the other subscription" is on. The app's runs and the `findgood beats`/`hunt` command both
    /// start from these; a command-line flag can still change one.
    public func applyChoices(to options: inout FindRun.Options) {
        options.hunter = finder
        options.hunterFallback = useFallback ? backup(.finder) : nil
        options.reader = checker
        options.readerFallback = useFallback ? backup(.checker) : nil
        options.clipChecker = clipCheck
        options.clipCheckerFallback = useFallback ? backup(.clipCheck) : nil
    }

    /// The classifier's run as saved: its CLI and model, and its backup while "use the other subscription" is on.
    public func applyClassifier(to options: inout Pipeline.Options) {
        let choice = classifier
        options.cli = choice.cli
        options.codex = CodexOptions(model: choice.model, reasoningEffort: choice.effort)
        options.fallback = useFallback ? { let backup = backup(.classifier); return (backup.cli, backup.options) }() : nil
    }

    /// Every value in the preferences, as FindGood's jobs are read from them.
    private var values: [String: Any] { defaults.dictionaryRepresentation() }

    /// At a usage limit, carry on with the other subscription.
    public var useFallback: Bool {
        get { defaults.object(forKey: Self.useFallbackKey) as? Bool ?? true }
        nonmutating set { defaults.set(newValue, forKey: Self.useFallbackKey) }
    }
    /// Take hunts from CutGood (through Good Junk) on this Mac.
    public var takeHunts: Bool {
        get { defaults.object(forKey: Self.takeHuntsKey) as? Bool ?? true }
        nonmutating set { defaults.set(newValue, forKey: Self.takeHuntsKey) }
    }

    /// Clip checks at once (an AI request each); 5 unless set.
    public var checks: Int {
        get { number(Self.checksKey, Self.checksRange) ?? FindRun.Options().checks }
        nonmutating set { defaults.set(Self.clamp(newValue, Self.checksRange), forKey: Self.checksKey) }
    }
    /// YouTube downloads at once, per route; 2 unless set. The shared process gate also caps total YouTube jobs at two.
    public var youTubeDownloads: Int {
        get { number(Self.youTubeDownloadsKey, Self.youTubeDownloadsRange) ?? Fetcher.defaultYouTubeDownloads }
        nonmutating set { defaults.set(Self.clamp(newValue, Self.youTubeDownloadsRange), forKey: Self.youTubeDownloadsKey) }
    }
    /// YouTube searches at once, per route, in a lane of their own; 2 unless set.
    public var youTubeSearches: Int {
        get { number(Self.youTubeSearchesKey, Self.youTubeSearchesRange) ?? Fetcher.defaultYouTubeSearches }
        nonmutating set { defaults.set(Self.clamp(newValue, Self.youTubeSearchesRange), forKey: Self.youTubeSearchesKey) }
    }

    /// The Public Domain vault's address: `http://warehouse:8082` unless set; spaces and a trailing `/` come off.
    /// Set empty, the vault is off (hunts and the tab don't ask it).
    public var publicDomainURL: String {
        get { defaults.string(forKey: Self.publicDomainURLKey).map(PublicDomainArchive.normalized) ?? Self.defaultPublicDomainURL }
        nonmutating set { defaults.set(PublicDomainArchive.normalized(newValue), forKey: Self.publicDomainURLKey) }
    }

    /// These settings' limits on a hunt's options: checks, YouTube's downloads and searches at once, and the
    /// Public Domain vault's address.
    public func applyLimits(to options: inout FindRun.Options) {
        options.checks = checks
        options.fetch.downloadsAtOnce["youtube.com"] = youTubeDownloads
        options.fetch.searchesAtOnce["youtube.com"] = youTubeSearches
        options.fetch.publicDomainURL = publicDomainURL
    }

    private func number(_ key: String, _ range: ClosedRange<Int>) -> Int? {
        let value = defaults.integer(forKey: key)
        return value == 0 ? nil : Self.clamp(value, range)
    }
    private static func clamp(_ value: Int, _ range: ClosedRange<Int>) -> Int { min(max(value, range.lowerBound), range.upperBound) }

    /// The choice saved under `key`, a retired model read as its replacement (`RetiredModels`).
    private func saved(_ key: String) -> AIChoice? {
        defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(AIChoice.self, from: $0) }?.current
    }
    private func save(_ choice: AIChoice, _ key: String) {
        defaults.set(try? JSONEncoder().encode(choice), forKey: key)
    }

    /// "Claude Opus 5.5", "Codex GPT-6.1 Sol": a classifier model by name.
    public static func classifierName(_ model: String) -> String {
        classifierModels.first { $0.id == model }?.name ?? model
    }
}

extension AIChoice {
    /// "GPT-6.1 Sol · medium", "Opus 5.5 · medium", "Claude Code" for the CLI's default: for Gather's line.
    public var summary: String {
        let named = AIChoice.models(cli, listed: []).first { $0.id == model }?.name
            ?? Self.codexNames[model] ?? (model.isEmpty ? cli.displayName : model)
        return [named, effort?.rawValue].compactMap { $0 }.joined(separator: " · ")
    }
    static var codexNames: [String: String] { Dictionary(CLIModelStore.builtIn(.codex).map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a }) }
}
