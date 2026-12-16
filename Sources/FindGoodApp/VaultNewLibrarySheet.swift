import SwiftUI
import AppKit
import FindGoodKit

/// A new library in three short steps: what it is, what to look out for, where its files live.
struct VaultNewLibrarySheet: View {
    enum Step: Int, CaseIterable {
        case what = 1, lookFor, files
        var label: String {
            switch self {
            case .what: "What it is"
            case .lookFor: "What to look for"
            case .files: "Where it lives"
            }
        }
        var title: String {
            switch self {
            case .what: "A new library"
            case .lookFor: "What should FindGood look out for?"
            case .files: "Where do its files live?"
            }
        }
    }

    @ObservedObject var model: VaultLibrariesModel
    @State private var step: Step
    @State private var draft: NewLibraryDraft
    @State private var editing: VaultBriefEditing
    @State private var refining = false
    @State private var creating = false
    @FocusState private var nameFocused: Bool
    @Environment(\.dismiss) private var dismiss

    init(model: VaultLibrariesModel, step: Step = .what, draft: NewLibraryDraft? = nil, editing: VaultBriefEditing? = nil) {
        self.model = model
        _step = State(initialValue: step)
        var start = draft ?? NewLibraryDraft()
        if start.org.isEmpty, let first = model.source.organisations.first { start.org = first.name; start.orgId = first.id }
        else if start.org.isEmpty, let typed = model.source.suggestedOrganisation { start.org = typed }
        _draft = State(initialValue: start)
        _editing = State(initialValue: editing ?? VaultBriefEditing(preset: start.preset, words: start.words.isEmpty ? nil : start.words))
    }

    var body: some View {
        VaultSheet(eyebrow: "New library", title: step.title, width: 700) {
            VStack(alignment: .leading, spacing: 20) {
                tracker
                Group {
                    switch step {
                    case .what: what
                    case .lookFor: lookFor
                    case .files: files
                    }
                }
                .frame(maxWidth: .infinity, alignment: .topLeading)
            }
        } actions: {
            VaultToneReader { tone in
                Button("Cancel") { dismiss() }.buttonStyle(.pill(tone.quiet, compact: true)).keyboardShortcut(.cancelAction)
                Spacer()
                if step != .what {
                    Button("Back") { withAnimation(Metrics.move) { step = Step(rawValue: step.rawValue - 1) ?? .what } }
                        .buttonStyle(.pill(tone.quiet, compact: true))
                }
                if step == .files {
                    Button { create() } label: {
                        HStack(spacing: 6) {
                            if creating { ProgressView().controlSize(.mini) }
                            Text("Create Library")
                        }
                    }
                    .buttonStyle(.pill(.blue, compact: true))
                    .disabled(!draft.canCreate || creating)
                    .keyboardShortcut(.defaultAction)
                } else {
                    Button("Next") { withAnimation(Metrics.move) { step = Step(rawValue: step.rawValue + 1) ?? .files } }
                        .buttonStyle(.pill(tone.primary, compact: true))
                        .disabled(step == .what ? !draft.canGoOn1 : editing.draft.brief.facets.isEmpty && draft.kind != .music)
                        .keyboardShortcut(.defaultAction)
                }
            }
        }
    }

    // MARK: Tracker

    private var tracker: some View {
        VaultToneReader { tone in
            HStack(spacing: 0) {
                ForEach(Step.allCases, id: \.self) { s in
                    let done = s.rawValue < step.rawValue, current = s == step
                    HStack(spacing: 7) {
                        ZStack {
                            Circle().fill(done ? tone.ink : current ? tone.accent : Color.clear)
                            Circle().stroke(done || current ? Color.clear : tone.ink.opacity(0.25))
                            if done { Image(systemName: "checkmark").font(.system(size: 8.5, weight: .bold)).foregroundStyle(tone.paper) }
                            else { Text("\(s.rawValue)").font(Palette.mono(10)).foregroundStyle(current ? Color.white : tone.muted) }
                        }
                        .frame(width: 18, height: 18)
                        Text(s.label).font(.system(size: 12, weight: current ? .semibold : .medium))
                            .foregroundStyle(current ? tone.ink : tone.muted)
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Step \(s.rawValue), \(s.label)" + (done ? ", done" : current ? ", now" : ""))
                    if s != .files {
                        Rectangle().fill(done ? tone.ink.opacity(0.5) : tone.rule).frame(height: 1).frame(maxWidth: 60).padding(.horizontal, 10)
                    }
                }
                Spacer(minLength: 0)
            }
        }
    }

    // MARK: 1 · What it is

    private var what: some View {
        VaultToneReader { tone in
            VStack(alignment: .leading, spacing: 20) {
                HStack(spacing: 10) {
                    ForEach(VaultLibrarySummary.Kind.makeable) { kind in kindTile(kind, tone) }
                }
                HStack(alignment: .top, spacing: 16) {
                    VaultField(label: "Name", placeholder: placeholderName, text: $draft.name,
                               note: "CutGood shows this name. You can change it later.")
                        .focused($nameFocused)
                    organisation(tone)
                }
            }
            .onAppear { nameFocused = draft.name.isEmpty }
        }
    }

    private var placeholderName: String {
        switch draft.kind {
        case .ownFootage: "Tech B-roll"
        case .foundOnline: "Tech Overlay"
        case .music: "Music"
        case .publicDomain: "Public Domain"
        }
    }

    private func kindTile(_ kind: VaultLibrarySummary.Kind, _ tone: VaultTone) -> some View {
        let selected = draft.kind == kind
        let detail: String = switch kind {
        case .ownFootage: "What you filmed. FindGood reads every clip and you keep the best."
        case .foundOnline: "Footage fetched from the web, with where each clip came from."
        case .music: "Tracks to use again, found by how they sound."
        case .publicDomain: ""
        }
        return Button { draft.kind = kind } label: {
            VStack(alignment: .leading, spacing: 7) {
                HStack {
                    Image(systemName: kind.symbol).font(.system(size: 18)).foregroundStyle(selected ? tone.accent : tone.muted)
                    Spacer()
                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 14)).foregroundStyle(selected ? tone.accent : tone.ink.opacity(0.2))
                }
                Text(kind.title).font(.system(size: 14, weight: .semibold)).foregroundStyle(tone.ink)
                Text(detail).font(.system(size: 11.5)).foregroundStyle(tone.muted).fixedSize(horizontal: false, vertical: true)
                    .multilineTextAlignment(.leading)
                Spacer(minLength: 0)
            }
            .padding(14)
            .frame(maxWidth: .infinity, minHeight: 128, alignment: .topLeading)
            .background(RoundedRectangle(cornerRadius: 8).fill(selected ? tone.accent.opacity(tone.dark ? 0.14 : 0.06) : tone.card))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(selected ? tone.accent : tone.rule, lineWidth: selected ? 1.5 : 1))
            .contentShape(RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityLabel(kind.title)
        .accessibilityHint(detail)
    }

    @ViewBuilder private func organisation(_ tone: VaultTone) -> some View {
        let orgs = model.source.organisations
        if orgs.isEmpty {
            VaultField(label: "Organisation", placeholder: "Who it belongs to", text: $draft.org,
                       note: "Sign in to Good Junk to pick from your organisations.")
        } else {
            VStack(alignment: .leading, spacing: 6) {
                Eyebrow("Organisation", tone: tone.muted)
                FlowLayout(spacing: 6) {
                    ForEach(orgs, id: \.name) { org in
                        let selected = draft.org == org.name
                        Button { draft.org = org.name; draft.orgId = org.id } label: {
                            Text(org.name).font(.system(size: 12.5, weight: .semibold))
                                .padding(.horizontal, 12).frame(height: 30)
                                .foregroundStyle(selected ? tone.paper : tone.ink.opacity(0.8))
                                .background(Capsule().fill(selected ? tone.ink : Color.clear))
                                .overlay(Capsule().stroke(selected ? Color.clear : tone.ink.opacity(0.22)))
                                .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(selected ? .isSelected : [])
                    }
                }
                Text("From your Good Junk account.").font(.system(size: 11.5)).foregroundStyle(tone.muted)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: 2 · What to look for

    @ViewBuilder private var lookFor: some View {
        if draft.kind == .music {
            VaultToneReader { tone in
                VStack(alignment: .leading, spacing: 12) {
                    Text("Music isn't looked at; it's listened to. Every track is found by how it sounds, from the note CutGood files with it.")
                        .font(.system(size: 13)).foregroundStyle(tone.muted).fixedSize(horizontal: false, vertical: true)
                    FlowLayout(spacing: 5) {
                        ForEach(["How it sounds", "Mood", "Instruments", "Tempo", "Who made it", "Used in"], id: \.self) { VaultFacetChip(title: $0, fixed: true) }
                    }
                }
            }
        } else {
            VaultLibrariesBriefEditor(editing: $editing, canRefine: model.source.canRefine, refine: refine, refining: refining)
        }
    }

    private func refine() {
        refining = true
        let words = editing.words, current = editing.draft, name = draft.name
        Task {
            defer { refining = false }
            if let better = try? await model.source.refine(current, words: words, library: name) {
                editing.refined = better; editing.refinedWords = words; editing.hints = [:]
            }
        }
    }

    // MARK: 3 · Where it lives

    private var files: some View {
        VaultToneReader { tone in
            VStack(alignment: .leading, spacing: 12) {
                place(symbol: "externaldrive.fill", title: "Master folder", detail: "Where the originals live. FindGood only ever adds files here; nothing is moved or deleted.",
                      path: $draft.masterPath, placeholder: "/Volumes/LocalRAID/…", chooser: true, enabled: .constant(true), optional: false, tone)
                place(symbol: "externaldrive", title: "Travel drive", detail: "A drive you take away. It carries the whole catalogue and the clips you choose.",
                      path: $draft.travelPath, placeholder: "/Volumes/…", chooser: true, enabled: $draft.travelDrive, optional: true, tone)
                place(symbol: "icloud", title: "Google Drive", detail: model.source.googleDriveReady
                      ? "A plain copy of the master's folders, as a backup. Google allows 750 GB a day, so a big library takes a while."
                      : "Not set up on this Mac yet. Set it up in Settings, then turn this on.",
                      path: $draft.drivePath, placeholder: "gdrive:Folder/RawFootage", chooser: false, enabled: $draft.googleDrive,
                      optional: true, disabled: !model.source.googleDriveReady, tone)
                summaryLine(tone).padding(.top, 4)
            }
        }
    }

    private func place(symbol: String, title: String, detail: String, path: Binding<String>, placeholder: String, chooser: Bool,
                       enabled: Binding<Bool>, optional: Bool, disabled: Bool = false, _ tone: VaultTone) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: symbol).font(.system(size: 16)).foregroundStyle(enabled.wrappedValue ? tone.accent : tone.muted)
                .frame(width: 22).padding(.top, 2)
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(title).font(.system(size: 14, weight: .semibold))
                    if optional { Text("OPTIONAL").font(Palette.mono(9)).tracking(1.2).foregroundStyle(tone.faint) }
                    Spacer()
                    if optional {
                        Toggle("", isOn: enabled).toggleStyle(.switch).controlSize(.mini).labelsHidden()
                            .disabled(disabled).accessibilityLabel(title)
                    }
                }
                Text(detail).font(.system(size: 12)).foregroundStyle(disabled ? tone.caution : tone.muted).fixedSize(horizontal: false, vertical: true)
                if enabled.wrappedValue {
                    HStack(spacing: 8) {
                        TextField(placeholder, text: path)
                            .textFieldStyle(.plain).font(Palette.mono(11.5))
                            .padding(.horizontal, 10).frame(height: 30)
                            .background(RoundedRectangle(cornerRadius: Metrics.radius).fill(tone.field))
                            .overlay(RoundedRectangle(cornerRadius: Metrics.radius).stroke(tone.rule))
                            .accessibilityLabel("\(title) folder")
                        if chooser {
                            Button("Choose…") { choose(path) }.buttonStyle(.pill(tone.quiet, compact: true))
                        }
                    }
                }
            }
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 8).fill(tone.card))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(tone.rule))
        .opacity(disabled ? 0.85 : 1)
    }

    private func summaryLine(_ tone: VaultTone) -> some View {
        let looks = draft.kind == .music ? "found by how it sounds" :
            "looks for " + editing.draft.brief.facets.prefix(5).map { $0.title.lowercased() }.joined(separator: ", ")
            + (editing.draft.brief.facets.count > 5 ? " and more" : "")
        return HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: draft.kind.symbol).font(.system(size: 11)).foregroundStyle(tone.accent)
            Text("\(draft.name.isEmpty ? "The library" : draft.name) · \(draft.org) · \(looks)")
                .font(.system(size: 12)).foregroundStyle(tone.muted).lineLimit(2)
        }
    }

    private func choose(_ path: Binding<String>) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Choose"
        if panel.runModal() == .OK, let url = panel.url { path.wrappedValue = url.path }
    }

    private func create() {
        creating = true
        var made = draft
        made.preset = editing.preset
        made.words = editing.words
        made.brief = editing.draft
        Task {
            await model.create(made)
            creating = false
        }
    }
}
