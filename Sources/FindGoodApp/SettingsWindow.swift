import AppKit
import SwiftUI
import FindGoodKit
import CutGoodCore

/// FindGood › Settings (⌘,): which AI does each job, in one place. The project header's Finder and
/// Checker menus, Gather's classifier popover and its "Take hunts from CutGood" switch change the same
/// settings (`FindGoodSettings`'s keys, through the same models), so each shows what the other set.
struct SettingsWindow: View {
    @EnvironmentObject private var model: ReviewModel
    @EnvironmentObject private var goodJunk: GoodJunkModel

    var body: some View {
        Form {
            Section {
                ModelListStatus()
            } header: {
                Text("Models")
            } footer: {
                Hint(SettingsWindow.limitNote)
            }
            Section {
                JobPicker(job: .finder, choice: $model.finder)
            } header: {
                Text("Finding footage on the web")
            } footer: {
                VStack(alignment: .leading, spacing: 4) {
                    Hint("Searches the web for footage for each beat. Codex can search the web as it goes.")
                    WhereItRuns(cli: model.finder.cli)
                }
            }
            Section {
                LabeledContent("Web searches at once") {
                    HStack(spacing: 8) {
                        Text("\(model.webSearches)").monospacedDigit()
                        Stepper("Web searches at once", value: $model.webSearches, in: FindGoodSettings.webSearchesRange).labelsHidden()
                    }
                }
            } footer: {
                Hint("How many groups of beats the finder searches for together. More is quicker; downloads still go a few at a time, and a site that asks FindGood to slow down is always rested.")
            }
            Section {
                TextField("Address", text: $model.publicDomainURL, prompt: Text(FindGoodSettings.defaultPublicDomainURL))
                    .font(.system(size: 12, design: .monospaced))
            } header: {
                Text("Public Domain vault")
            } footer: {
                Hint("The private vault on Warehouse, searched first in hunts and in the Public Domain tab (⌘5). Only reachable on the tailnet; off it, hunts skip it. Empty turns it off.")
            }
            Section {
                JobPicker(job: .clipCheck, choice: $model.clipCheck)
            } header: {
                Text("Checking found clips")
            } footer: {
                VStack(alignment: .leading, spacing: 4) {
                    Hint("Watches each clip the finder brings in against its beat. Many quick looks, so Sonnet is the default.")
                    WhereItRuns(cli: model.clipCheck.cli)
                }
            }
            Section {
                JobPicker(job: .checker, choice: $model.checker)
            } header: {
                Text("Breaking scripts & picking from your B-roll")
            } footer: {
                VStack(alignment: .leading, spacing: 4) {
                    Hint("Breaks a script into beats and picks the best of your own B-roll for each.")
                    WhereItRuns(cli: model.checker.cli)
                }
            }
            Section {
                JobPicker(job: .classifier, choice: $model.classifier)
            } header: {
                Text("Describing library clips")
            } footer: {
                VStack(alignment: .leading, spacing: 4) {
                    Hint("Reads each archive clip's contact sheet and says what's in it, so Search can find it.")
                    WhereItRuns(cli: model.classifier.cli, place: "Runs on this Mac, for the drives connected to it.")
                }
            }
            Section {
                JobPicker(job: .shots, choice: $model.shots)
                Toggle("Describe new downloads' shots after each hunt", isOn: $model.describeNewShots)
            } header: {
                Text("Describing shots")
            } footer: {
                VStack(alignment: .leading, spacing: 4) {
                    Hint("Each clip is split into its shots on this Mac. The AI then sorts them (B-roll, talking, graphics) and describes the B-roll ones, so beats and Quick Find get the exact shot.")
                    WhereItRuns(cli: model.shots.cli, place: "Runs on this Mac, for the drives connected to it.")
                }
            }
            Section {
                Toggle("If one runs out, use the other subscription", isOn: $model.useFallback)
            } footer: {
                Hint("When Claude Code or Codex hits its usage limit, the job carries on with the other one instead of stopping, on the backup shown under each job.")
            }
            Section {
                Toggle("Take hunts from CutGood", isOn: $goodJunk.takeHunts)
            } footer: {
                Hint(goodJunk.phase == .signedIn
                     ? "This Mac searches for footage for the segments CutGood sends, one at a time, with the choices above."
                     : "Sign in with Good Junk in Gather to take hunts from CutGood. They use the choices above.")
            }
        }
        .formStyle(.grouped)
        // As tall as the screen has room for and no taller; the form scrolls inside. (It took its whole height, about
        // 1,500 points, so on a laptop its foot was under the Dock and couldn't be scrolled to: Simon, 2026-10-17.)
        .frame(width: 560, height: height ?? Self.fitted())
        // Opening Settings asks the CLIs again, so a new model shows up.
        .task { model.loadModels() }
    }

    /// The window's height; nil fits it to the screen (`fitted`). Layout drawings set it.
    var height: CGFloat? = nil

    /// The most the window is opened at.
    static let tallest: CGFloat = 860

    /// `tallest`, or less on a screen with less room: the title bar and a margin come off what the menu bar and Dock
    /// leave, so the whole window is always on screen.
    static func fitted(screen: NSRect? = NSScreen.main?.visibleFrame) -> CGFloat {
        guard let screen else { return tallest }
        return max(360, min(tallest, screen.height - 28 - 32))
    }

    /// Said once at the top of the Models settings, here and in CutGood.
    static let limitNote = "When one subscription hits its limit, move a job to the other engine here; runs pick up the new choice on their next request."
}

/// One plain line under a section.
private struct Hint: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text).font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
}

/// Where a job's AI runs and whose plan it uses.
private struct WhereItRuns: View {
    let cli: VisionCLI
    var place = "Runs on this Mac (the one that takes hunts from CutGood)."
    var body: some View { Hint("\(place) \(AIChoice.subscription(cli)).") }
}

/// Where each CLI's model list came from, and Refresh.
private struct ModelListStatus: View {
    @EnvironmentObject private var model: ReviewModel
    var body: some View {
        ForEach(VisionCLI.asked.reversed(), id: \.self) { cli in
            LabeledContent(cli.displayName) {
                Text(model.modelLists[cli]?.describe() ?? "Not asked yet").foregroundStyle(.secondary)
            }
        }
        HStack {
            Spacer()
            if model.refreshingModels { ProgressView().controlSize(.small) }
            Button("Refresh") { model.loadModels() }.disabled(model.refreshingModels)
        }
    }
}

/// One job's engine, model and effort (the picker CutGood shares), and under it the backup it moves to
/// at a usage limit while "use the other subscription" is on.
struct JobPicker: View {
    @EnvironmentObject private var model: ReviewModel
    let job: FindGoodModels.Job
    @Binding var choice: AIChoice

    var body: some View {
        ModelChoicePicker(choice: $choice, setup: model.pickerSetup(for: job))
        if model.useFallback {
            let other: VisionCLI = choice.cli == .codex ? .claudeCode : .codex
            VStack(alignment: .leading, spacing: 0) {
                Text("If \(choice.cli.displayName) runs out").font(.system(size: 12, weight: .semibold))
                ModelChoicePicker(choice: Binding(get: { model.backup(job) }, set: { model.setBackup($0, for: job) }),
                                  setup: model.pickerSetup(for: job, engines: [other], backup: true))
            }
        }
    }
}

extension ReviewModel {
    /// What a job's picker offers in FindGood: this Mac's lists (`CLIModelStore`, shared with CutGood), an
    /// installed CLI, a model always chosen; Claude Code's effort can be its own, except the classifier's,
    /// which is always set. Another engine starts on its usual model (the finder's for Codex, the checker's
    /// for Claude Code). A backup only offers the other engine and says it is the default until chosen.
    func pickerSetup(for job: FindGoodModels.Job, engines: [VisionCLI] = [.claudeCode, .codex], backup: Bool = false) -> ModelPickerSetup {
        let lists = Dictionary(uniqueKeysWithValues: VisionCLI.allCases.map { ($0, modelLists[$0] ?? CLIModelStore.list($0, listed: [])) })
        let ownBackup = backup && FindGoodSettings().hasOwnBackup(job)
        return ModelPickerSetup(
            engines: engines, lists: lists,
            defaultEffort: job == .classifier ? [] : [.claudeCode],
            unavailable: Dictionary(uniqueKeysWithValues: VisionCLI.allCases.compactMap { aiReady[$0] == false ? ($0, "not installed") : nil }),
            start: { cli in
                let usual = (cli == .codex ? AIChoice.finder : AIChoice.checker).model
                let start = lists[cli]?.models.first { $0.id == usual } ?? lists[cli]?.models.first
                return AIChoice(cli, start?.id ?? "", start?.defaultEffort ?? .medium)
            },
            note: backup && !ownBackup ? "The usual backup until you choose another." : nil,
            refreshing: refreshingModels,
            refresh: backup ? nil : { [weak self] in self?.loadModels() },
            isSet: !backup || ownBackup,
            reset: backup ? { [weak self] in self?.setBackup(nil, for: job) } : nil,
            resetTitle: backup ? "Use the Usual Backup" : nil)
    }
}
