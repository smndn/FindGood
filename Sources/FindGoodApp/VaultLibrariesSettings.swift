import SwiftUI
import AppKit
import FindGoodKit

/// Settings › Libraries: where everything lives (three lines), what's left to set up, and every library as one row
/// that opens to show its parts and what can be done with it.
struct VaultLibrariesSettings: View {
    @ObservedObject var model: VaultLibrariesModel
    /// Opens a library's search in the Search window.
    var open: (VaultLibrarySummary) -> Void = { _ in }
    /// Switches Settings to another tab (`VaultSettingsTab`).
    var showTab: (String) -> Void = { _ in }
    /// The libraries opened to show their parts.
    @State var expanded: Set<String> = []

    var body: some View {
        Form {
            places
            if !toDo.isEmpty { setUp }
            if model.libraries.isEmpty {
                Section {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("No libraries yet").font(.system(size: 13, weight: .semibold))
                        Text("A library is a body of footage with its own organisation, its own drives and its own idea of what to look for.")
                            .font(.system(size: 11.5)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.vertical, 2)
                }
            }
            ForEach(model.groups, id: \.title) { group in
                Section(group.title) {
                    ForEach(group.libraries) { library in row(library) }
                }
            }
            Section {
                HStack {
                    Spacer()
                    Button("New Library…") { model.sheet = .newLibrary }
                        .keyboardShortcut("n", modifiers: [.command, .shift])
                        .help("Make a library: what it is, what to look for, and where its files live (⇧⌘N)")
                }
            }
        }
        .formStyle(.grouped)
        .modifier(VaultLibrariesSheets(model: model))
        .onAppear { model.refresh() }
    }

    // MARK: Where everything lives

    private var places: some View {
        let map = model.map
        let order: [VaultStorageMap.Place.Kind] = [.homeBase, .travelMirror, .driveBackup]
        return Section {
            ForEach(order.compactMap(map.place), id: \.id) { place in placeRow(place) }
        } header: {
            Text("Where everything lives")
        } footer: {
            VaultHint(VaultWhereWords.goodJunk)
        }
    }

    private func placeRow(_ place: VaultStorageMap.Place) -> some View {
        let caution = place.notes.contains(where: \.caution) || place.kind == .homeBase && {
            switch model.thisMac.role {
            case .homeBase(let running): !running
            case .travelMac(_, let reachable): !reachable
            case .standalone: false
            }
        }()
        return VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Image(systemName: place.symbol).font(.system(size: 12)).foregroundStyle(place.isSetUp ? Tone.blue : Color.secondary)
                    .frame(width: 18)
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 6) {
                        Text(place.title).font(.system(size: 13, weight: .semibold))
                        if place.isThisMac && place.title != "This Mac" {
                            Text("THIS MAC").font(Palette.mono(8.5)).tracking(1).foregroundStyle(Tone.blue)
                        }
                    }
                    Text(VaultWhereWords.short(place.kind)).font(.system(size: 11)).foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                HStack(spacing: 6) {
                    Text(place.subtitle).font(.system(size: 12)).foregroundStyle(place.isSetUp ? Color.primary : Color.secondary)
                        .lineLimit(1).truncationMode(.middle)
                    StatusDot(color: !place.isSetUp ? Color.secondary.opacity(0.4) : caution ? Tone.amber : Tone.keep)
                }
            }
            ForEach(place.notes, id: \.text) { note in
                Text(note.text).font(.system(size: 11)).foregroundStyle(note.caution ? Tone.amber : Color.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, 28)
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }

    // MARK: What's left

    private var toDo: [VaultStorageMap.Step] { model.map.steps.filter { $0.state == .next } }

    private var setUp: some View {
        Section("To finish setting up") {
            ForEach(toDo) { step in
                HStack(alignment: .center, spacing: 10) {
                    Image(systemName: "circle.dashed").font(.system(size: 12)).foregroundStyle(Tone.amber).frame(width: 18)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(step.title).font(.system(size: 12.5, weight: .semibold))
                        Text(step.detail).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 8)
                    if let action = step.action, let title = step.actionTitle {
                        Button(title.replacingOccurrences(of: "Settings › ", with: "")) { perform(action) }.controlSize(.small)
                    }
                }
                .padding(.vertical, 1)
            }
        }
    }

    private func perform(_ action: VaultStorageMap.Step.Action) {
        switch action {
        case .settings(let tab): showTab(tab)
        case .setUp(let id): model.sheet = .setUp(id)
        }
    }

    // MARK: A library

    private func row(_ library: VaultLibrarySummary) -> some View {
        DisclosureGroup(isExpanded: Binding(get: { expanded.contains(library.id) },
                                            set: { if $0 { expanded.insert(library.id) } else { expanded.remove(library.id) } })) {
            details(library)
        } label: {
            label(library)
        }
    }

    private func label(_ library: VaultLibrarySummary) -> some View {
        let status = VaultLibraryPart.status(of: library, role: model.thisMac.role)
        return HStack(alignment: .center, spacing: 10) {
            Image(systemName: library.kind.symbol).font(.system(size: 12)).foregroundStyle(Tone.blue).frame(width: 18)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(library.name).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                Text(numbers(library)).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 8)
            HStack(spacing: 6) {
                Text(status.text).font(.system(size: 11.5)).foregroundStyle(status.health == .caution ? Tone.amber : Color.secondary).lineLimit(1)
                StatusDot(color: color(status.health))
            }
        }
        .padding(.vertical, 2)
        .contentShape(Rectangle())
        .onTapGesture {
            withAnimation(Metrics.move) {
                if expanded.contains(library.id) { expanded.remove(library.id) } else { expanded.insert(library.id) }
            }
        }
        .accessibilityElement(children: .combine)
    }

    /// "Your own footage · 20,043 clips · 9.7 TB".
    private func numbers(_ library: VaultLibrarySummary) -> String {
        var parts = [library.kind.title]
        if let total = library.total, total.count > 0 {
            parts.append("\(LibraryWords.count(total.count)) \(library.kind.items(total.count))")
            if let bytes = total.bytes, bytes > 0 { parts.append(LibraryWords.size(bytes)) }
        }
        if library.readOnly { parts.append("read only") }
        return parts.joined(separator: " · ")
    }

    private func details(_ library: VaultLibrarySummary) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            VaultLibraryPartsView(parts: VaultLibraryPart.parts(of: library, role: model.thisMac.role))
            if let brief = library.brief, !brief.facets.isEmpty {
                (Text("Looks for  ").font(.system(size: 11, weight: .semibold)) + Text(brief.facets.map(\.title).joined(separator: ", ")).font(.system(size: 11)))
                    .foregroundStyle(.secondary).lineLimit(2)
            }
            if let former = library.formerNames.last {
                Text("Was “\(former)”. CutGood projects that used that name still find it.").font(.system(size: 11)).foregroundStyle(.secondary)
            }
            HStack(spacing: 6) {
                Button("Open") { open(library) }.help("Search \(library.name)")
                if !library.readOnly {
                    Button("Rename…") { model.sheet = .rename(library.id) }
                    if library.kind != .music {
                        Button("What to Look For…") { model.sheet = .brief(library.id) }
                    }
                    if library.needsALookCount > 0 {
                        Button("Needs a Look (\(library.needsALookCount))…") { model.sheet = .needsALook(library.id) }
                            .help("Sync conflicts and delete requests waiting for your decision")
                    }
                    if library.needsSetUp {
                        Button("Set Up for the Vault…") { model.sheet = .setUp(library.id) }
                            .help("Give it a permanent ID and a list of its drives, so every Mac and app finds it")
                    }
                }
                Spacer(minLength: 0)
            }
            .controlSize(.small)
        }
        .padding(.leading, 4).padding(.vertical, 4)
    }

    private func color(_ health: VaultLibraryPart.Health) -> Color {
        switch health {
        case .good: Tone.keep
        case .away: Tone.blue
        case .caution: Tone.amber
        case .none: Color.secondary.opacity(0.4)
        }
    }
}

/// The Libraries tab's sheets and alerts: New Library, Rename, What to look for, Set up, Needs a look.
struct VaultLibrariesSheets: ViewModifier {
    @ObservedObject var model: VaultLibrariesModel
    @Environment(\.openWindow) private var openWindow

    func body(content: Content) -> some View {
        content
            .sheet(item: $model.sheet) { sheet in
                switch sheet {
                case .newLibrary: VaultNewLibrarySheet(model: model)
                case .rename(let id): if let library = model.library(id) { VaultLibrariesRenameSheet(model: model, library: library) }
                case .brief(let id): if let library = model.library(id) { VaultLibrariesBriefSheet(model: model, library: library) }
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
    }

    private var setUpName: String { model.confirmSetUp.flatMap { model.library($0)?.name }.map { "“\($0)”" } ?? "it" }
}

/// A library's parts when its row is open: footage, catalogue, travel mirror and Drive backup, one line each.
struct VaultLibraryPartsView: View {
    let parts: [VaultLibraryPart]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(parts) { part in row(part) }
        }
    }

    private func row(_ part: VaultLibraryPart) -> some View {
        let none = part.health == .none
        return HStack(alignment: .top, spacing: 10) {
            Image(systemName: part.symbol).font(.system(size: 11)).foregroundStyle(none ? Color.secondary.opacity(0.5) : Color.secondary)
                .frame(width: 16).padding(.top, 1)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(part.title).font(.system(size: 12, weight: .medium)).foregroundStyle(none ? Color.secondary : Color.primary)
                    Text(part.place).font(.system(size: 12)).foregroundStyle(none ? Color.secondary : Color.primary).lineLimit(1)
                    ForEach(part.badges, id: \.self) { badge in
                        Text(badge.text).font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(badge.caution ? Tone.amber : Tone.blue)
                            .help(badge.caution ? "Clips whose only checked copy is on this travel drive. Send them home from Ingest."
                                                : "Changes made on this travel drive that the home base hasn't taken yet.")
                    }
                }
                Text(part.status).font(.system(size: 11))
                    .foregroundStyle(part.health == .caution ? Tone.amber : Color.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let share = part.share, share < 1 { VaultLibrariesMeter(share: share).frame(maxWidth: 200).padding(.top, 2) }
                if let path = part.path {
                    Text(path).font(.system(size: 10.5, design: .monospaced)).foregroundStyle(.tertiary)
                        .lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                }
            }
            Spacer(minLength: 0)
            if let path = part.path, path.hasPrefix("/"), part.health == .good {
                Button { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)]) } label: { Image(systemName: "folder") }
                    .buttonStyle(.borderless).foregroundStyle(.secondary).help("Show in Finder")
                    .accessibilityLabel("Show \(part.title.lowercased()) in Finder")
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(part.spoken)
    }
}

/// A thin progress line.
struct VaultLibrariesMeter: View {
    let share: Double
    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(0.08))
                Capsule().fill(Tone.keep).frame(width: max(3, geometry.size.width * share))
            }
        }
        .frame(height: 4)
        .accessibilityLabel("\(LibraryWords.percent(share)) done")
    }
}
