import SwiftUI
import FindGoodKit

// MARK: - What to look for

/// A brief being written in plain words: the words, the preset they started from, and the person's own changes to
/// the filters they make (a hint rewritten, a filter taken off), kept across re-drafts.
struct VaultBriefEditing: Equatable {
    var preset: BriefPreset.ID
    var words: String
    /// The library's brief as saved; shown as is until the words change.
    var original: Brief?
    var hints: [String: String] = [:]
    var removed: Set<String> = []
    /// The AI's sharper draft of these exact words, when asked for.
    var refined: BriefDraft?
    var refinedWords: String?

    init(preset: BriefPreset.ID, words: String? = nil) {
        self.preset = preset
        self.words = words ?? BriefPresets.preset(preset).words
    }

    /// An existing library's: its own brief, in words, under the preset it is closest to.
    init(brief: Brief) {
        original = brief
        words = BriefDrafter.words(for: brief)
        let keys = Set(brief.facets.map(\.key))
        preset = BriefPresets.all.max { a, b in
            keys.intersection(a.facets.map(\.key)).count < keys.intersection(b.facets.map(\.key)).count
        }?.id ?? .general
    }

    private var wordsChanged: Bool { original.map { BriefDrafter.words(for: $0) != words } ?? true }

    var draft: BriefDraft {
        var draft: BriefDraft
        if let refined, refinedWords == words { draft = refined }
        else if !wordsChanged, let original { draft = BriefDraft(brief: original) }
        else { draft = BriefDrafter.draft(words: words, preset: preset) }
        draft.brief.facets = draft.brief.facets.filter { !removed.contains($0.key) }.map { facet in
            var facet = facet
            if let hint = hints[facet.key], !hint.isEmpty { facet.hint = hint }
            return facet
        }
        return draft
    }

    mutating func choose(_ preset: BriefPreset.ID) {
        self.preset = preset
        words = BriefPresets.preset(preset).words
        removed = []; hints = [:]
    }
}

/// Plain words, presets, and the filters they make: step 2 of a new library, and "What to look for…".
struct VaultLibrariesBriefEditor: View {
    @Binding var editing: VaultBriefEditing
    var canRefine = false
    var refine: (() -> Void)?
    var refining = false
    @FocusState private var wordsFocused: Bool

    init(editing: Binding<VaultBriefEditing>, canRefine: Bool = false, refine: (() -> Void)? = nil, refining: Bool = false) {
        _editing = editing; self.canRefine = canRefine; self.refine = refine; self.refining = refining
    }

    var body: some View {
        VaultToneReader { tone in
            let draft = editing.draft
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 7) {
                    Eyebrow("Start from", tone: tone.muted)
                    HStack(spacing: 6) {
                        ForEach(BriefPresets.all) { preset in presetButton(preset, tone) }
                    }
                }
                VStack(alignment: .leading, spacing: 7) {
                    Eyebrow("In plain words", tone: tone.muted)
                    TextField("Aircraft type and airline, the airport, cabin class", text: $editing.words, axis: .vertical)
                        .textFieldStyle(.plain)
                        .font(.system(size: 15))
                        .lineLimit(2...4)
                        .focused($wordsFocused)
                        .padding(.horizontal, 12).padding(.vertical, 10)
                        .background(RoundedRectangle(cornerRadius: Metrics.radius).fill(tone.field))
                        .overlay(RoundedRectangle(cornerRadius: Metrics.radius).stroke(wordsFocused ? tone.accent.opacity(0.6) : tone.rule))
                        .accessibilityLabel("What to look out for, in plain words")
                    Text("What matters in this footage, with commas between. Each becomes a filter.")
                        .font(.system(size: 11.5)).foregroundStyle(tone.muted)
                }
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .firstTextBaseline) {
                        Eyebrow("Filters it makes · \(draft.brief.facets.count)", tone: tone.muted)
                        Spacer()
                        if canRefine, let refine {
                            Button(action: refine) {
                                HStack(spacing: 5) {
                                    if refining { ProgressView().controlSize(.mini) } else { Image(systemName: "sparkles") }
                                    Text(refining ? "Sharpening…" : "Sharpen with AI")
                                }
                            }
                            .buttonStyle(.pill(tone.quiet, compact: true))
                            .disabled(refining || draft.brief.facets.isEmpty)
                            .help("Asks the AI to write each filter's instructions more carefully. Takes a few seconds; uses a little of your plan.")
                        }
                    }
                    if draft.brief.facets.isEmpty {
                        Text("No filters yet. Write what to look out for above, or start from a preset.")
                            .font(.system(size: 12)).foregroundStyle(tone.muted).padding(.vertical, 6)
                    } else {
                        // A long list scrolls inside the sheet, so the sheet fits a laptop's screen.
                        ScrollView {
                            VStack(spacing: 0) {
                                ForEach(Array(draft.brief.facets.enumerated()), id: \.element.key) { index, facet in
                                    if index > 0 { Rule(color: tone.rule) }
                                    facetRow(facet, new: draft.newFacets.contains(facet.key), tone)
                                }
                            }
                        }
                        .scrollIndicators(.automatic)
                        .frame(height: min(372, CGFloat(draft.brief.facets.count) * 50 + 4))
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                        .background(RoundedRectangle(cornerRadius: 8).fill(tone.card))
                        .overlay(RoundedRectangle(cornerRadius: 8).stroke(tone.rule))
                    }
                }
                VStack(alignment: .leading, spacing: 7) {
                    Eyebrow("Always worked out, for every clip", tone: tone.muted)
                    FlowLayout(spacing: 5) {
                        ForEach(BriefBasic.all) { basic in VaultFacetChip(title: basic.title, fixed: true).help(basic.detail) }
                    }
                    if !draft.basics.isEmpty {
                        Text(basicsNote(draft.basics)).font(.system(size: 11.5)).foregroundStyle(tone.muted)
                    }
                }
            }
        }
    }

    private func presetButton(_ preset: BriefPreset, _ tone: VaultTone) -> some View {
        let selected = editing.preset == preset.id
        return Button { editing.choose(preset.id) } label: {
            HStack(spacing: 5) {
                Image(systemName: preset.symbol).font(.system(size: 10.5))
                Text(preset.title)
            }
            .font(.system(size: 12, weight: .semibold))
            .padding(.horizontal, 11).frame(height: 27)
            .foregroundStyle(selected ? tone.paper : tone.ink.opacity(0.8))
            .background(Capsule().fill(selected ? tone.ink : Color.clear))
            .overlay(Capsule().stroke(selected ? Color.clear : tone.ink.opacity(0.22)))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help(preset.words)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityLabel("Start from \(preset.title)")
    }

    private func facetRow(_ facet: Brief.Facet, new: Bool, _ tone: VaultTone) -> some View {
        HStack(alignment: .top, spacing: 12) {
            VaultFacetChip(title: facet.title, new: new).frame(width: 128, alignment: .leading).padding(.top, 1)
            VStack(alignment: .leading, spacing: 3) {
                TextField("What goes in this filter", text: Binding(
                    get: { editing.hints[facet.key] ?? facet.hint },
                    set: { editing.hints[facet.key] = $0 }), axis: .vertical)
                    .textFieldStyle(.plain).font(.system(size: 12)).foregroundStyle(tone.ink.opacity(0.82))
                    .lineLimit(1...3)
                    .accessibilityLabel("What goes in \(facet.title)")
                if let values = facet.values {
                    Text("One of: " + values.joined(separator: ", ")).font(.system(size: 10.5)).foregroundStyle(tone.faint).lineLimit(1)
                }
            }
            Button { editing.removed.insert(facet.key) } label: { Image(systemName: "xmark").font(.system(size: 9, weight: .bold)) }
                .buttonStyle(.plain).foregroundStyle(tone.faint).padding(.top, 4)
                .help("Take this filter off").accessibilityLabel("Take \(facet.title) off")
        }
        .padding(.horizontal, 12).padding(.vertical, 9)
    }

    private func basicsNote(_ basics: [String]) -> String {
        let list = basics.count == 1 ? basics[0] : basics.dropLast().joined(separator: ", ") + " and " + basics.last!
        return basics.count == 1
            ? "\(list) is worked out for every clip anyway, so it isn't a filter of its own."
            : "\(list) are worked out for every clip anyway, so they aren't filters of their own."
    }
}

/// "What to look for…" on an existing library: the editor, and plainly what saving will do.
struct VaultLibrariesBriefSheet: View {
    @ObservedObject var model: VaultLibrariesModel
    let library: VaultLibrarySummary
    @State private var editing: VaultBriefEditing
    @State private var refining = false
    @Environment(\.dismiss) private var dismiss

    init(model: VaultLibrariesModel, library: VaultLibrarySummary, editing: VaultBriefEditing? = nil) {
        self.model = model; self.library = library
        _editing = State(initialValue: editing ?? library.brief.map(VaultBriefEditing.init(brief:)) ?? VaultBriefEditing(preset: .general))
    }

    private var changed: Bool { editing.draft.brief.id != library.brief?.id }
    private var clips: Int { library.total?.count ?? 0 }

    var body: some View {
        VaultSheet(eyebrow: library.name, title: "What to look for", width: 680) {
            VStack(alignment: .leading, spacing: 14) {
                VaultLibrariesBriefEditor(editing: $editing, canRefine: model.source.canRefine, refine: refine, refining: refining)
                if changed && clips > 0 {
                    VaultNote(symbol: "arrow.clockwise", text: "Saving this means FindGood reads all \(LibraryWords.count(clips)) clips again, a few at a time. Search keeps working meanwhile, and the new filters fill in as it goes.", caution: true)
                }
            }
        } actions: {
            VaultToneReader { tone in
                Button("Cancel") { dismiss() }.buttonStyle(.pill(tone.quiet, compact: true)).keyboardShortcut(.cancelAction)
                Spacer()
                Button(changed && clips > 0 ? "Save and Read Again" : "Save") {
                    Task { await model.setBrief(library.id, editing.draft.brief) }
                }
                .buttonStyle(.pill(tone.primary, compact: true))
                .disabled(!changed || editing.draft.brief.facets.isEmpty)
                .keyboardShortcut(.defaultAction)
            }
        }
    }

    private func refine() {
        refining = true
        let words = editing.words, draft = editing.draft
        Task {
            defer { refining = false }
            if let better = try? await model.source.refine(draft, words: words, library: library.name) {
                editing.refined = better; editing.refinedWords = words; editing.hints = [:]
            }
        }
    }
}

// MARK: - Rename

/// Renaming a library: the new name, and plainly what doesn't change.
struct VaultLibrariesRenameSheet: View {
    @ObservedObject var model: VaultLibrariesModel
    let library: VaultLibrarySummary
    @State private var name: String
    @FocusState private var focused: Bool
    @Environment(\.dismiss) private var dismiss

    init(model: VaultLibrariesModel, library: VaultLibrarySummary, name: String? = nil) {
        self.model = model; self.library = library
        _name = State(initialValue: name ?? library.name)
    }

    private var trimmed: String { name.trimmingCharacters(in: .whitespaces) }
    private var taken: Bool { model.libraries.contains { $0.id != library.id && $0.name.caseInsensitiveCompare(trimmed) == .orderedSame } }

    var body: some View {
        VaultSheet(eyebrow: "Rename", title: library.name, width: 500) {
            VaultToneReader { tone in
                VStack(alignment: .leading, spacing: 16) {
                    VaultField(label: "New name", placeholder: library.name, text: $name,
                               note: taken ? "Another library is called that." : nil)
                        .focused($focused)
                        .onSubmit(save)
                    VStack(alignment: .leading, spacing: 8) {
                        promise("CutGood projects keep working.", "They find the library by its ID, and by its old name too.", tone)
                        promise("The folder on the drive isn't renamed.", "Files and folders stay exactly where they are.", tone)
                    }
                    if !library.formerNames.isEmpty {
                        Text("Was called " + library.formerNames.map { "“\($0)”" }.joined(separator: ", ") + ".")
                            .font(.system(size: 11.5)).foregroundStyle(tone.muted)
                    }
                }
            }
        } actions: {
            VaultToneReader { tone in
                Button("Cancel") { dismiss() }.buttonStyle(.pill(tone.quiet, compact: true)).keyboardShortcut(.cancelAction)
                Spacer()
                Button("Rename", action: save).buttonStyle(.pill(tone.primary, compact: true))
                    .disabled(trimmed.isEmpty || trimmed == library.name || taken)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .onAppear { focused = true }
    }

    private func promise(_ title: String, _ detail: String, _ tone: VaultTone) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 9) {
            Image(systemName: "checkmark.circle.fill").font(.system(size: 12)).foregroundStyle(tone.good)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.system(size: 13, weight: .semibold))
                Text(detail).font(.system(size: 12)).foregroundStyle(tone.muted)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func save() {
        guard !trimmed.isEmpty, trimmed != library.name, !taken else { return }
        Task { await model.rename(library.id, to: trimmed) }
    }
}

// MARK: - Set Up for the Vault

/// Confirms the archive folder (for B-roll) before giving a pre-vault library its permanent ID and locations registry.
/// Never turns a travel copy into an add-only master.
struct VaultLibrariesSetUpSheet: View {
    @ObservedObject var model: VaultLibrariesModel
    let library: VaultLibrarySummary
    @State private var masterPath: String
    @Environment(\.dismiss) private var dismiss

    init(model: VaultLibrariesModel, library: VaultLibrarySummary) {
        self.model = model
        self.library = library
        _masterPath = State(initialValue: library.setUpMasterPath ?? "")
    }

    private var trimmedMaster: String { masterPath.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        VaultSheet(eyebrow: "Set up for the vault", title: library.name, width: 540) {
            VaultToneReader { tone in
                VStack(alignment: .leading, spacing: 14) {
                    Text("FindGood gives this library a permanent ID and records its drives in .findgood. No footage is touched.")
                        .font(.system(size: 13)).foregroundStyle(tone.ink.opacity(0.85))
                        .fixedSize(horizontal: false, vertical: true)
                    if library.kind == .ownFootage {
                        VStack(alignment: .leading, spacing: 8) {
                            Eyebrow("Archive folder (add-only master)", tone: tone.muted)
                            HStack(spacing: 8) {
                                Text(trimmedMaster.isEmpty ? "No archive folder chosen" : trimmedMaster)
                                    .font(trimmedMaster.isEmpty ? .system(size: 12) : Palette.mono(11))
                                    .foregroundStyle(trimmedMaster.isEmpty ? tone.muted : tone.ink)
                                    .lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.horizontal, 10).padding(.vertical, 7)
                                    .background(RoundedRectangle(cornerRadius: 6).fill(tone.field))
                                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(tone.rule))
                                Button("Choose…") { chooseMaster() }.buttonStyle(.pill(tone.quiet, compact: true))
                                if !trimmedMaster.isEmpty {
                                    Button("Clear") { masterPath = "" }.buttonStyle(.pill(tone.quiet, compact: true))
                                }
                            }
                            if trimmedMaster.isEmpty {
                                VaultNote(symbol: "externaldrive", text: "Without an archive folder, this library folder is set up as a travel copy only — never as a master.", caution: false)
                            } else {
                                VaultNote(symbol: "checkmark.shield", text: "Confirm this is the raw footage archive FindGood scans (not this library folder or a travel copy). FindGood will mark it add-only.", caution: false)
                            }
                        }
                    } else {
                        VaultNote(symbol: "checkmark.shield", text: "This library holds its own files, so its folder becomes its master.", caution: false)
                    }
                }
            }
        } actions: {
            VaultToneReader { tone in
                Button("Cancel") { dismiss() }.buttonStyle(.pill(tone.quiet, compact: true)).keyboardShortcut(.cancelAction)
                Spacer()
                Button(actionTitle) {
                    Task {
                        let chosen = library.kind == .ownFootage ? (trimmedMaster.isEmpty ? nil : trimmedMaster) : nil
                        await model.setUp(library.id, master: chosen)
                    }
                }
                .buttonStyle(.pill(tone.primary, compact: true))
                .keyboardShortcut(.defaultAction)
            }
        }
    }

    private var actionTitle: String {
        if library.kind == .ownFootage {
            return trimmedMaster.isEmpty ? "Set Up as Travel Copy" : "Confirm Master & Set Up"
        }
        return "Set Up"
    }

    private func chooseMaster() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.message = "Choose the raw footage archive folder FindGood scans (never the library folder or a travel copy)."
        panel.prompt = "Choose"
        if panel.runModal() == .OK, let url = panel.url { masterPath = url.path }
    }
}
