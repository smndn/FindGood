import SwiftUI
import AppKit
import FindGoodKit

/// Every library, by organisation: what's in it, where its files are, and what FindGood looks for in it.
struct VaultLibrariesPage: View {
    @ObservedObject var model: VaultLibrariesModel
    /// Opens a library's search (the Search window's tab for its kind).
    var open: (VaultLibrarySummary) -> Void = { _ in }

    var body: some View {
        VaultToneReader { tone in
            VStack(spacing: 0) {
                header(tone)
                Rule(color: tone.rule)
                if model.libraries.isEmpty {
                    VStack(spacing: 0) {
                        VaultStorageMapPanel(map: model.map, act: perform)
                            .padding(.horizontal, 32).padding(.top, 22)
                            .frame(maxWidth: 1360)
                        EmptyState(title: "No libraries yet",
                                   detail: "A library is a body of footage with its own organisation, its own drives and its own idea of what to look for.",
                                   onScreen: tone.dark, action: ("New Library…", { model.sheet = .newLibrary }))
                    }
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 34) {
                            VaultStorageMapPanel(map: model.map, act: perform)
                            ForEach(model.groups, id: \.title) { group in
                                section(group.title, group.libraries, tone)
                            }
                        }
                        .padding(.horizontal, 32).padding(.top, 26).padding(.bottom, 40)
                        .frame(maxWidth: 1360)
                        .frame(maxWidth: .infinity)
                    }
                }
            }
            .background(tone.paper)
            .foregroundStyle(tone.ink)
            .sheet(item: $model.sheet) { sheet in
                switch sheet {
                case .newLibrary: VaultNewLibrarySheet(model: model)
                case .rename(let id): if let library = model.library(id) { VaultLibrariesRenameSheet(model: model, library: library) }
                case .brief(let id): if let library = model.library(id) { VaultLibrariesBriefSheet(model: model, library: library) }
                case .locations(let id): if let library = model.library(id) { VaultLibrariesLocationsSheet(model: model, library: library) }
                case .setUp(let id): if let library = model.library(id) { VaultLibrariesSetUpSheet(model: model, library: library) }
                case .needsALook(let id): if let library = model.library(id) { VaultNeedsALookSheet(model: model, library: library) }
                }
            }
            .alert("FindGood", isPresented: Binding(get: { model.problem != nil }, set: { if !$0 { model.problem = nil } })) {
                Button("OK") { model.problem = nil }
            } message: { Text(model.problem ?? "") }
            .alert("Set up \(setUpName) for the vault?", isPresented: Binding(get: { model.confirmSetUp != nil }, set: { if !$0 { model.confirmSetUp = nil } })) {
                Button("Set Up") { if let id = model.confirmSetUp { Task { await model.setUp(id) } } }
                Button("Cancel", role: .cancel) { model.confirmSetUp = nil }
            } message: {
                Text("FindGood gives it a permanent ID and a list of its drives, written in its .findgood folder. No footage is touched.")
            }
            .alert("Saved", isPresented: Binding(get: { model.briefSaved != nil }, set: { if !$0 { model.briefSaved = nil } })) {
                Button("Open Gather") { model.briefSaved = nil; openWindow(id: "gather") }
                Button("Later", role: .cancel) { model.briefSaved = nil }
            } message: {
                Text("Clips already read in \(model.briefSaved ?? "it") keep what was found before. Read them again from Gather, which shows the cost first.")
            }
            .onAppear { model.refresh() }
        }
    }

    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings

    /// A setup step's button: a Settings tab, or Set Up for the Vault on a library.
    private func perform(_ action: VaultStorageMap.Step.Action) {
        switch action {
        case .settings(let tab):
            UserDefaults.standard.set(tab, forKey: VaultSettingsTab.key)
            openSettings()
        case .setUp(let id):
            model.sheet = .setUp(id)
        }
    }

    private var setUpName: String { model.confirmSetUp.flatMap { model.library($0)?.name }.map { "“\($0)”" } ?? "it" }

    private func header(_ tone: VaultTone) -> some View {
        HStack(alignment: .center, spacing: 16) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Libraries").font(Palette.display(34)).accessibilityAddTraits(.isHeader)
                Text(summary).font(.system(size: 13)).foregroundStyle(tone.muted)
            }
            Spacer()
            Button { model.sheet = .newLibrary } label: { Label("New Library…", systemImage: "plus") }
                .buttonStyle(.pill(tone.primary))
                .keyboardShortcut("n", modifiers: [.command, .shift])
                .help("Make a library: what it is, what to look for, and where its files live (⇧⌘N)")
        }
        .padding(.horizontal, 32).padding(.top, 22).padding(.bottom, 18)
    }

    /// "5 libraries · 21,492 clips · Every location connected" or what's off. On a travel Mac the home base's drives
    /// are at home, as they should be, and the travel drive only counts when it should be plugged in; on the home base
    /// a travel drive is away with the laptop.
    private var summary: String {
        let clips = model.libraries.filter { $0.kind != .music }.compactMap(\.total?.count).reduce(0, +)
        let role = model.thisMac.role
        let off = Set(model.libraries.flatMap(\.locations).filter { summary in
            guard !summary.online, summary.holds != .notSetUp, summary.location.kind == .volume else { return false }
            switch summary.location.role {
            case .master: return !role.isTravelMac
            case .mirror: return role.isTravelMac
            case .backup: return false
            }
        }.map(\.location.name))
        let n = model.libraries.count
        if n == 0 { return "Nothing set up yet" }
        var parts = ["\(n) \(n == 1 ? "library" : "libraries")", "\(LibraryWords.count(clips)) \(clips == 1 ? "clip" : "clips")"]
        parts.append(off.isEmpty ? "Every drive connected" : off.sorted().joined(separator: " and ") + (off.count == 1 ? " is off" : " are off"))
        return parts.joined(separator: "  ·  ")
    }

    private func section(_ title: String, _ libraries: [VaultLibrarySummary], _ tone: VaultTone) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(title).font(Palette.displayItalic(21)).accessibilityAddTraits(.isHeader)
                Text("\(libraries.count) \(libraries.count == 1 ? "LIBRARY" : "LIBRARIES")").font(Palette.mono(9.5)).tracking(1.4).foregroundStyle(tone.muted)
                Rule(color: tone.rule).frame(maxWidth: .infinity).alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] }
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 520, maximum: 680), spacing: 18, alignment: .top)], alignment: .leading, spacing: 18) {
                ForEach(libraries) { library in
                    VaultLibraryCard(library: library, model: model, open: { open(library) })
                }
            }
        }
    }
}

/// One library: its kind, name and numbers, where its files are, what it looks for, and what can be done with it.
struct VaultLibraryCard: View {
    let library: VaultLibrarySummary
    @ObservedObject var model: VaultLibrariesModel
    let open: () -> Void
    @State private var hovering = false

    var body: some View {
        VaultToneReader { tone in
            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 8) {
                        VaultKindBadge(kind: library.kind)
                        if library.readOnly {
                            Text("READ ONLY").font(Palette.mono(9.5)).tracking(1.3).foregroundStyle(tone.muted)
                        }
                        Spacer()
                        if let former = library.formerNames.last {
                            Text("Was “\(former)”").font(.system(size: 11)).foregroundStyle(tone.faint)
                                .help("CutGood projects that used “\(former)” still find it.")
                        }
                    }
                    Text(library.name).font(Palette.display(27)).lineLimit(1).minimumScaleFactor(0.8)
                    numbers(tone)
                }
                .padding(.horizontal, 20).padding(.top, 18).padding(.bottom, 16)

                Rule(color: tone.rule).padding(.horizontal, 20)

                VStack(alignment: .leading, spacing: 14) {
                    VStack(alignment: .leading, spacing: 4) {
                        Eyebrow("Where it lives", tone: tone.muted)
                        VaultLibraryPartsView(parts: VaultLibraryPart.parts(of: library, role: model.thisMac.role))
                    }
                    lookingFor(tone)
                }
                .padding(.horizontal, 20).padding(.vertical, 16)

                Spacer(minLength: 0)
                actions(tone)
            }
            .frame(maxWidth: .infinity, minHeight: 300, alignment: .topLeading)
            .background(RoundedRectangle(cornerRadius: 10).fill(tone.card))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(hovering ? tone.ink.opacity(0.28) : tone.rule))
            .onHover { hovering = $0 }
            .animation(Metrics.hover, value: hovering)
            .accessibilityElement(children: .contain)
            .accessibilityLabel("\(library.name), \(library.kind.title)" + (library.org.map { ", \($0.name)" } ?? ""))
        }
    }

    // MARK: Numbers

    @ViewBuilder private func numbers(_ tone: VaultTone) -> some View {
        if let total = library.total, total.count > 0 {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline, spacing: 26) {
                    stat(LibraryWords.count(total.count), library.kind.items(total.count), tone)
                    if let seconds = total.seconds, seconds > 0 {
                        let words = LibraryWords.hours(seconds).split(separator: " ")
                        stat(String(words[0]), String(words.dropFirst().joined(separator: " ")), tone)
                    }
                    if let bytes = total.bytes, bytes > 0 {
                        let words = LibraryWords.size(bytes).split(separator: " ")
                        stat(String(words[0]), String(words[1]), tone)
                    }
                }
                let extras = extraLines
                if !extras.isEmpty {
                    Text(extras.joined(separator: "   ·   ")).font(.system(size: 12)).foregroundStyle(tone.muted)
                }
            }
        } else if library.kind == .publicDomain {
            Text("Searched on the warehouse, by the shot. Shared by every organisation.").font(.system(size: 13)).foregroundStyle(tone.muted)
        } else {
            Text(library.kind == .music ? "No tracks yet." : "Nothing in it yet. Bring footage in from Ingest, and FindGood reads it here.")
                .font(.system(size: 13)).foregroundStyle(tone.muted)
        }
    }

    private func stat(_ value: String, _ label: String, _ tone: VaultTone) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            Text(value).font(Palette.display(30)).monospacedDigit()
            Text(label).font(.system(size: 12, weight: .medium)).foregroundStyle(tone.muted)
        }
        .accessibilityElement(children: .combine)
    }

    /// "12,652 kept · 98 hours · 1.9 TB", "906 360° recordings · 4.3 TB".
    private var extraLines: [String] {
        var lines: [String] = []
        if let kept = library.kept {
            lines.append(([LibraryWords.count(kept.count) + " kept"] + [kept.seconds.map(LibraryWords.hours), kept.bytes.map(LibraryWords.size)].compactMap { $0 })
                .joined(separator: ", "))
        }
        if let r = library.recordings360 {
            lines.append(LibraryWords.count(r.count) + " 360° recordings" + (r.bytes.map { ", " + LibraryWords.size($0) } ?? ""))
        }
        return lines
    }

    // MARK: Looks for

    @ViewBuilder private func lookingFor(_ tone: VaultTone) -> some View {
        if let brief = library.brief {
            VStack(alignment: .leading, spacing: 8) {
                Eyebrow("Looks for", tone: tone.muted)
                let shown = brief.facets.prefix(7)
                FlowLayout(spacing: 5) {
                    ForEach(Array(shown), id: \.key) { VaultFacetChip(title: $0.title) }
                    if brief.facets.count > shown.count {
                        Text("+\(brief.facets.count - shown.count) more").font(.system(size: 11.5, weight: .medium)).foregroundStyle(tone.muted)
                            .frame(height: 22)
                            .help(brief.facets.dropFirst(shown.count).map(\.title).joined(separator: ", "))
                    }
                }
            }
        } else if library.kind == .music {
            VStack(alignment: .leading, spacing: 8) {
                Eyebrow("Found by", tone: tone.muted)
                FlowLayout(spacing: 5) { ForEach(["How it sounds", "Mood", "Instruments", "Tempo", "Used in"], id: \.self) { VaultFacetChip(title: $0, fixed: true) } }
            }
        }
    }

    // MARK: Actions

    private func actions(_ tone: VaultTone) -> some View {
        HStack(spacing: 6) {
            Button("Open", action: open).buttonStyle(.pill(tone.primary, compact: true))
                .help("Search \(library.name)")
                .accessibilityLabel("Open \(library.name)")
            if !library.readOnly {
                Button("Rename…") { model.sheet = .rename(library.id) }.buttonStyle(.pill(tone.quiet, compact: true))
                    .accessibilityLabel("Rename \(library.name)")
                if library.kind != .music {
                    Button("What to Look For…") { model.sheet = .brief(library.id) }.buttonStyle(.pill(tone.quiet, compact: true))
                        .accessibilityLabel("What to look for in \(library.name)")
                }
            }
            Button("Locations…") { model.sheet = .locations(library.id) }.buttonStyle(.pill(tone.quiet, compact: true))
                .accessibilityLabel("Where \(library.name)'s files are")
            if library.needsALookCount > 0 && !library.readOnly {
                Button("Needs a Look (\(library.needsALookCount))…") { model.sheet = .needsALook(library.id) }
                    .buttonStyle(.pill(tone.quiet, compact: true))
                    .help("Sync conflicts and delete requests waiting for your decision")
                    .accessibilityLabel("\(library.needsALookCount) items need a look in \(library.name)")
            }
            if library.needsSetUp && !library.readOnly {
                Button("Set Up for the Vault…") { model.sheet = .setUp(library.id) }.buttonStyle(.pill(tone.quiet, compact: true))
                    .help("Give it a permanent ID and a list of its drives, so every Mac and app finds it")
                    .accessibilityLabel("Set up \(library.name) for the vault")
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 20).padding(.vertical, 12)
        .background(UnevenRoundedRectangle(bottomLeadingRadius: 10, bottomTrailingRadius: 10).fill(tone.shelf.opacity(tone.dark ? 0.6 : 0.7)))
        .overlay(alignment: .top) { Rule(color: tone.rule) }
    }
}

/// Where a library's files are: each location, what it's for, where it is, and whether it's there now.
struct VaultLibrariesLocationsSheet: View {
    @ObservedObject var model: VaultLibrariesModel
    let library: VaultLibrarySummary
    @Environment(\.dismiss) private var dismiss

    init(model: VaultLibrariesModel, library: VaultLibrarySummary) { self.model = model; self.library = library }

    var body: some View {
        VaultSheet(eyebrow: library.name, title: "Where its files are", width: 580) {
            VaultToneReader { tone in
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(library.locations.enumerated()), id: \.element.id) { index, summary in
                        if index > 0 { Rule(color: tone.rule) }
                        row(summary, tone)
                    }
                    if let catalogue = library.catalogue {
                        Rule(color: tone.rule)
                        catalogueRow(catalogue, tone)
                    }
                }
                .background(RoundedRectangle(cornerRadius: 8).fill(tone.card))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(tone.rule))
            }
        } actions: {
            VaultToneReader { tone in
                // INTEGRATION: adding and changing locations writes `.findgood/locations.json` (locations registry).
                Text("Every copy is checked against the original, byte for byte, before it counts.")
                    .font(.system(size: 11.5)).foregroundStyle(tone.muted)
                Spacer()
                Button("Done") { dismiss() }.buttonStyle(.pill(tone.primary, compact: true)).keyboardShortcut(.defaultAction)
            }
        }
    }

    private func row(_ summary: VaultLocationSummary, _ tone: VaultTone) -> some View {
        let location = summary.location
        return HStack(alignment: .top, spacing: 12) {
            VaultDot(on: summary.online, dashed: summary.holds == .notSetUp).padding(.top, 6)
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(location.name).font(.system(size: 14, weight: .semibold))
                    Text(role(location)).font(.system(size: 12)).foregroundStyle(tone.muted)
                }
                Text(state(summary)).font(.system(size: 12)).foregroundStyle(summary.online ? tone.ink.opacity(0.85) : tone.caution)
                if let root = location.root ?? location.addresses?.first {
                    Text(root).font(Palette.mono(10.5)).foregroundStyle(tone.faint).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                }
                if let share = summary.share {
                    VaultLibrariesMeter(share: share).frame(width: 220).padding(.top, 4)
                }
            }
            Spacer(minLength: 0)
            if location.kind == .volume, let root = location.root, summary.online {
                Button { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: root)]) } label: { Image(systemName: "folder") }
                    .buttonStyle(.plain).foregroundStyle(tone.muted).help("Show in Finder")
                    .accessibilityLabel("Show \(location.name) in Finder")
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 13)
        .accessibilityElement(children: .combine)
    }

    /// The catalogue: where the library's brain is on this Mac.
    private func catalogueRow(_ catalogue: VaultCataloguePlace, _ tone: VaultTone) -> some View {
        HStack(alignment: .top, spacing: 12) {
            VaultDot(on: catalogue.online).padding(.top, 6)
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(catalogue.drive ?? "This Mac").font(.system(size: 14, weight: .semibold))
                    Text("Catalogue (.findgood)").font(.system(size: 12)).foregroundStyle(tone.muted)
                }
                Text(catalogue.online ? VaultWhereWords.catalogue : "Switched off right now.")
                    .font(.system(size: 12)).foregroundStyle(catalogue.online ? tone.ink.opacity(0.85) : tone.caution)
                    .fixedSize(horizontal: false, vertical: true)
                Text(catalogue.path).font(Palette.mono(10.5)).foregroundStyle(tone.faint).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
            }
            Spacer(minLength: 0)
            if catalogue.online {
                Button { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: catalogue.path)]) } label: { Image(systemName: "folder") }
                    .buttonStyle(.plain).foregroundStyle(tone.muted).help("Show in Finder")
                    .accessibilityLabel("Show the catalogue in Finder")
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 13)
        .accessibilityElement(children: .combine)
    }

    private func role(_ location: VaultLocation) -> String {
        switch location.role {
        case .master: location.kind == .remote ? "Read only, over the network" : location.addOnly == true ? "Master archive · add-only" : "Master archive"
        case .mirror: "Travel mirror · cached subset"
        case .backup: "Drive backup · footage only"
        }
    }

    private func state(_ summary: VaultLocationSummary) -> String {
        switch summary.holds {
        case .notSetUp: return "Not set up on this Mac yet. Set Google Drive up in Settings, and backing up starts overnight."
        case _ where !summary.online: return summary.location.kind == .volume ? "Switched off right now." : "Can't be reached right now."
        case .everything: return "Every original. FindGood only ever adds files here; nothing is moved or deleted."
        case .bytes(let bytes): return "\(LibraryWords.size(bytes)) of the clips you keep, a copy of the catalogue, and changes waiting to sync."
        case .backup(let done, let total): return "\(LibraryWords.size(done)) of \(LibraryWords.size(total)) backed up so far. Footage only; nothing is deleted there. Google allows 750 GB a day."
        case .readOnly: return "Searched where it is. Nothing is copied here unless you take a clip."
        }
    }
}

/// A thin progress line.
struct VaultLibrariesMeter: View {
    let share: Double
    var body: some View {
        VaultToneReader { tone in
            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    Capsule().fill(tone.ink.opacity(0.08))
                    Capsule().fill(tone.good).frame(width: max(3, geometry.size.width * share))
                }
            }
            .frame(height: 4)
            .accessibilityLabel("\(LibraryWords.percent(share)) done")
        }
    }
}
