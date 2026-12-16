#if canImport(SwiftUI) && os(macOS)
import SwiftUI

// The one model picker both apps show, for any job (CutGood's Settings › AI, the board's Cutting
// popover and the Shorts page; FindGood's Settings, its project header and Gather): the engine, a model
// from the live list, an effort that model takes, a model the list no longer has kept and said so, where
// the list came from and how old it is, and Refresh. Each job says what it offers in `ModelPickerSetup`.

/// What one job's picker offers and how its choice behaves.
public struct ModelPickerSetup {
    /// The engines it can use, in order; one hides the engine row (a backup is always the other one).
    public var engines: [VisionCLI]
    /// The models each engine offers (`CLIModelStore` for this Mac, `RunnerChoice.list` for the runner).
    public var lists: [VisionCLI: CLIModelList]
    /// The words of the "leave it to the CLI" model, for each engine that has one ("Default (whatever the runner
    /// uses)"); an engine without one must have a model chosen.
    public var defaultModel: [VisionCLI: String]
    /// Engines whose effort can be left to the CLI ("Default effort").
    public var defaultEffort: Set<VisionCLI>
    /// Why an engine can't be used here ("not installed"), said beside its name.
    public var unavailable: [VisionCLI: String]
    /// Where another engine starts: its remembered model, or its default.
    public var start: (VisionCLI) -> ModelChoice
    /// False before a list has really been asked (the runner hasn't answered): nothing is flagged yet.
    public var flagsUnlisted: Bool
    /// A line about the list, after where it came from ("The queue’s Mac can’t be asked…").
    public var note: String?
    public var refreshing: Bool
    public var refresh: (() -> Void)?
    /// The job whose choice this one takes until it has its own ("Making beats"), and whether it has.
    public var follows: String?
    public var isSet: Bool
    /// Forgets this job's own choice, so it follows `follows` again (or takes its default), and its words.
    public var reset: (() -> Void)?
    public var resetTitle: String?

    public init(engines: [VisionCLI] = [.claudeCode, .codex], lists: [VisionCLI: CLIModelList],
                defaultModel: [VisionCLI: String] = [:], defaultEffort: Set<VisionCLI> = [.claudeCode],
                unavailable: [VisionCLI: String] = [:], start: ((VisionCLI) -> ModelChoice)? = nil, flagsUnlisted: Bool = true,
                note: String? = nil, refreshing: Bool = false, refresh: (() -> Void)? = nil,
                follows: String? = nil, isSet: Bool = true, reset: (() -> Void)? = nil, resetTitle: String? = nil) {
        self.engines = engines; self.lists = lists; self.defaultModel = defaultModel; self.defaultEffort = defaultEffort
        self.unavailable = unavailable; self.flagsUnlisted = flagsUnlisted; self.note = note
        self.refreshing = refreshing; self.refresh = refresh; self.follows = follows; self.isSet = isSet; self.reset = reset
        self.resetTitle = resetTitle ?? follows.map { "Same as \($0)" }
        let lists = lists, defaultModel = defaultModel, defaultEffort = defaultEffort
        // Another engine starts on its default model, else its first, at the effort that model recommends.
        self.start = start ?? { cli in
            if defaultModel[cli] != nil { return ModelChoice(cli, "", defaultEffort.contains(cli) ? nil : CLIModelStore.usualEfforts(cli).first) }
            let first = lists[cli]?.models.first
            return ModelChoice(cli, first?.id ?? "", first?.defaultEffort ?? (defaultEffort.contains(cli) ? nil : first?.efforts.first))
        }
    }

    public func list(_ cli: VisionCLI) -> CLIModelList { lists[cli] ?? CLIModelStore.list(cli, listed: []) }

    /// The models to offer for `choice`'s engine, each with whether the list has it.
    public func models(for choice: ModelChoice) -> [(model: CLIModel, listed: Bool)] {
        let list = list(choice.cli)
        return list.models(keeping: choice.model).map { ($0, !flagsUnlisted || list.isListed($0.id)) }
    }
    /// The efforts `choice`'s model takes.
    public func efforts(for choice: ModelChoice) -> [CodexOptions.ReasoningEffort] {
        ModelChoice.efforts(choice.cli, model: choice.model, in: lists[choice.cli])
    }
    /// `choice` with another engine, model or effort, kept to what that model takes.
    public func setting(engine cli: VisionCLI, on choice: ModelChoice) -> ModelChoice { cli == choice.cli ? choice : start(cli) }
    public func setting(model id: String, on choice: ModelChoice) -> ModelChoice {
        choice.choosing(model: id, in: lists[choice.cli], defaultEffort: defaultEffort.contains(choice.cli))
    }
    public func setting(effort: CodexOptions.ReasoningEffort?, on choice: ModelChoice) -> ModelChoice {
        guard effort != nil || defaultEffort.contains(choice.cli) || efforts(for: choice).isEmpty else { return choice }
        var next = choice
        next.effort = effort
        return next
    }

    /// Where the list came from, the note, and whom it follows: the line under the picker.
    public func sourceLine(_ choice: ModelChoice, now: Date = Date()) -> String {
        var parts = [list(choice.cli).describe(now: now) + "."]
        if let note { parts.append(note) }
        if let follows, !isSet { parts.append("Same as \(follows) until you change it.") }
        return parts.joined(separator: " ")
    }
}

/// One job's engine, model and effort as rows, with where the list came from and Refresh under them.
public struct ModelChoicePicker: View {
    @Binding var choice: ModelChoice
    let setup: ModelPickerSetup

    public init(choice: Binding<ModelChoice>, setup: ModelPickerSetup) {
        _choice = choice; self.setup = setup
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if setup.engines.count > 1 {
                row("Engine") {
                    Picker("Engine", selection: Binding(get: { choice.cli }, set: { choice = setup.setting(engine: $0, on: choice) })) {
                        ForEach(setup.engines, id: \.self) { cli in
                            Text(cli.displayName + (setup.unavailable[cli].map { " (\($0))" } ?? "")).tag(cli)
                        }
                    }
                    .pickerStyle(.segmented).labelsHidden().fixedSize()
                }
            }
            row(setup.engines.count > 1 ? "Model" : setup.engines.first?.displayName ?? "Model") {
                HStack(spacing: 8) {
                    ModelChoiceModelPicker(choice: $choice, setup: setup)
                    ModelChoiceEffortPicker(choice: $choice, setup: setup)
                }
            }
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(setup.sourceLine(choice))
                    .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
                if setup.isSet, let reset = setup.reset, let title = setup.resetTitle {
                    Button(title, action: reset).buttonStyle(.link).font(.system(size: 11)).fixedSize()
                }
                if setup.refreshing { ProgressView().controlSize(.mini) }
                if let refresh = setup.refresh {
                    Button("Refresh", action: refresh).buttonStyle(.link).font(.system(size: 11)).fixedSize().disabled(setup.refreshing)
                        .help("Ask again for the models on offer.")
                }
            }
        }
        .padding(.vertical, 8)
    }

    private func row<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: 10) {
            Text(title).font(.system(size: 12, weight: .medium)).frame(width: 88, alignment: .leading)
            content()
            Spacer(minLength: 0)
        }
    }
}

/// The model menu alone: the default (when the job has one), the list, a model no longer listed flagged.
public struct ModelChoiceModelPicker: View {
    @Binding var choice: ModelChoice
    let setup: ModelPickerSetup
    public init(choice: Binding<ModelChoice>, setup: ModelPickerSetup) { _choice = choice; self.setup = setup }

    public var body: some View {
        Picker("Model", selection: Binding(get: { choice.model }, set: { choice = setup.setting(model: $0, on: choice) })) {
            if let label = setup.defaultModel[choice.cli] {
                Text(label).tag("")
                Divider()
            }
            ForEach(setup.models(for: choice), id: \.model.id) { option in
                Text(option.listed ? option.model.name : "\(option.model.name) (no longer listed)").tag(option.model.id)
            }
        }
        .labelsHidden().fixedSize()
        .help(choice.cli == .claudeCode ? "An alias (Opus, Sonnet) always runs the newest of its family." : "The models Codex offers.")
    }
}

/// The effort menu alone: only what the chosen model takes.
public struct ModelChoiceEffortPicker: View {
    @Binding var choice: ModelChoice
    let setup: ModelPickerSetup
    public init(choice: Binding<ModelChoice>, setup: ModelPickerSetup) { _choice = choice; self.setup = setup }

    public var body: some View {
        let efforts = setup.efforts(for: choice)
        if efforts.isEmpty {
            Text("No effort setting").font(.system(size: 11)).foregroundStyle(.secondary)
                .help("This model doesn’t take an effort.")
        } else {
            Picker("Effort", selection: Binding(get: { choice.effort }, set: { choice = setup.setting(effort: $0, on: choice) })) {
                if setup.defaultEffort.contains(choice.cli) { Text(ModelWords.effortName(nil)).tag(CodexOptions.ReasoningEffort?.none) }
                ForEach(efforts, id: \.self) { effort in Text(ModelWords.effortName(effort)).tag(CodexOptions.ReasoningEffort?.some(effort)) }
                // An effort saved earlier that this model doesn't list, kept so the menu shows it.
                if let effort = choice.effort, !efforts.contains(effort) { Text(ModelWords.effortName(effort)).tag(CodexOptions.ReasoningEffort?.some(effort)) }
            }
            .labelsHidden().fixedSize()
            .help("How hard the model thinks. Lower is quicker and uses less of the plan.")
        }
    }
}
#endif
