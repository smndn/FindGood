import SwiftUI
import AVKit
import FindGoodKit
import CutGoodCore

/// The Search window: the footage on the drives. A paper header (wordmark, B-roll, Overlay or Memes,
/// Gather) over the search.
struct SearchWindow: View {
    @EnvironmentObject private var model: ReviewModel
    @EnvironmentObject private var results: Results
    @Environment(\.openWindow) private var openWindow
    /// The Libraries page (VaultLibrariesPage), the header's last tab.
    @ObservedObject var libraries: VaultLibrariesModel

    init(libraries: VaultLibrariesModel? = nil) { self.libraries = libraries ?? .shared }

    /// A header tab: one of the searches, or Libraries.
    private enum Place: Hashable { case scope(Results.Scope), libraries }

    private var place: Binding<Place> {
        Binding(get: { libraries.isShowing ? .libraries : .scope(results.scope) },
                set: { place in
                    switch place {
                    case .libraries: libraries.isShowing = true
                    case .scope(let scope): libraries.isShowing = false; results.scope = scope
                    }
                })
    }

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                HStack(spacing: 14) {
                    Wordmark(height: 20)
                    Spacer()
                    if results.scope == .memes && !libraries.isShowing { PasteLinkButton() }
                    GatherButton()
                }
                CapsuleSwitch(options: [
                    .init(title: "B-roll", value: Place.scope(.broll), help: "Your own footage (⌘1)"),
                    .init(title: "Overlay", value: .scope(.overlay), help: "Footage found online (⌘2)"),
                    .init(title: "Memes", value: .scope(.memes), help: "Memes you saved, in the Overlay library's Memes folder (⌘3)"),
                    .init(title: "Music", value: .scope(.music), help: "The music CutGood made, found by how it sounds (⌘4)"),
                    .init(title: "Public Domain", value: .scope(.publicDomain), help: "The private Public Domain vault on Warehouse, searched by the shot (⌘5)"),
                    .init(title: "Libraries", value: .libraries, help: "Every library: where its files are and what FindGood looks for (⌘6)")
                ], selection: place)
            }
            // Room for the window's buttons, which sit over the header.
            .padding(.leading, 84).padding(.trailing, 16)
            .frame(height: 50)
            Rule()
            if libraries.isShowing {
                VaultLibrariesPage(model: libraries) { library in place.wrappedValue = .scope(library.kind.scope) }
            } else {
                switch results.scope {
                case .music: MusicTab()
                case .publicDomain: PublicDomainTab()
                default: SearchMode()
                }
            }
        }
        .background(Palette.paper)
        .foregroundStyle(Palette.ink)
        // The header is the title bar: the window's buttons sit at its left.
        .ignoresSafeArea(.container, edges: .top)
        .overlay {
            if let loading = model.loading {
                // What the loader says now, from where, and for how long.
                ProcessStatusView(ProcessStatus(title: "Opening the B-roll library", step: loading, engine: model.libraryURL?.path,
                                                startedAt: model.loadingSince), startsOpen: true)
                .frame(width: 460)
                .padding(24)
                .background(RoundedRectangle(cornerRadius: Metrics.radius).fill(Palette.paper))
                .overlay(RoundedRectangle(cornerRadius: Metrics.radius).stroke(Palette.rule))
            }
        }
        .modifier(AlertOnError())
        .onAppear { if CommandLine.arguments.contains("--gather") { openWindow(id: "gather") } }
    }
}

/// Opens Gather; while a run is going it shows what the run is doing: the archive job with how far it
/// has got, else the hunt this Mac is searching for CutGood, else a Find run.
struct GatherButton: View {
    @EnvironmentObject private var model: ReviewModel
    @EnvironmentObject private var goodJunk: GoodJunkModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button { openWindow(id: "gather") } label: {
            HStack(spacing: 7) {
                if model.job != nil {
                    ProgressView().controlSize(.mini)
                    JobSummary(watch: model.jobWatch).frame(maxWidth: 300)
                } else if let current = goodJunk.current {
                    ProgressView().controlSize(.mini)
                    Text("Hunting \(current.name)" + (goodJunk.progress.map { " · \($0.done) of \($0.total) beats" } ?? ""))
                        .lineLimit(1).truncationMode(.middle).frame(maxWidth: 300)
                } else if let find = model.findJob {
                    ProgressView().controlSize(.mini)
                    Text(find).lineLimit(1).frame(maxWidth: 300)
                } else if let link = goodJunk.linkStatus ?? model.takeInStatus {
                    // Your own files and links: brief, beside nothing bigger.
                    if !link.hasPrefix("Couldn't") { ProgressView().controlSize(.mini) }
                    Text(link).lineLimit(1).truncationMode(.middle).frame(maxWidth: 300)
                } else {
                    Image(systemName: "tray.and.arrow.down")
                    Text("Gather")
                }
            }
        }
        .buttonStyle(.pill(.quiet, compact: true))
        .help(helpText)
    }

    private var helpText: String {
        var lines = ["Bring footage in: from the archive into B-roll, and from the web into Overlay (⇧⌘G)."]
        if let job = model.jobWatch.value, job.isRunning { lines.append(job.status.summary) }
        if let current = goodJunk.current { lines.append("Hunting \(current.name) for CutGood: \(goodJunk.stripDetail)") }
        if let find = model.findJob { lines.append(find) }
        if let link = goodJunk.linkStatus { lines.append(link) }
        if let takeIn = model.takeInStatus { lines.append(takeIn) }
        return lines.joined(separator: "\n")
    }
}

/// The archive job in a line: "Classifying 3 trips · 7 of 19 clips".
struct JobSummary: View {
    @ObservedObject var watch: Watch<ArchiveJob?>
    var body: some View {
        Text(watch.value.map { [$0.title, $0.status.progress?.words].compactMap { $0 }.joined(separator: " · ") } ?? "")
            .lineLimit(1).truncationMode(.middle)
    }
}

struct AlertOnError: ViewModifier {
    @EnvironmentObject private var model: ReviewModel

    func body(content: Content) -> some View {
        content.alert("FindGood", isPresented: Binding(get: { model.alert != nil }, set: { if !$0 { model.alert = nil } })) {
            Button("OK") { model.alert = nil }
        } message: {
            Text(model.alert ?? "")
        }
    }
}

/// One library's drive: connected or not, its name, and what can be done with it.
struct DriveBadge: View {
    @EnvironmentObject private var model: ReviewModel
    @EnvironmentObject private var music: MusicShelf
    let kind: LibraryInfo.Kind
    @Binding var editingBrief: Bool
    /// Just the kind and whether its drive is there; the name is in the menu and on hover.
    var compact = false

    var body: some View {
        let (url, info, connected): (URL?, LibraryInfo?, Bool) = switch kind {
        case .broll: (model.libraryURL, model.brollInfo, model.drives.broll)
        case .overlay: (model.overlayURL, model.overlayInfo, model.drives.overlay)
        case .music: (music.library?.root, music.info, music.connected)
        }
        Menu {
            if let url {
                Text(url.path)
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }.disabled(!connected)
                if kind == .broll { Button("Edit the brief…") { editingBrief = true }.disabled(!connected) }
                Divider()
            }
            Button(url == nil ? "Choose the \(kind.title) library…" : "Choose another folder…") { model.choose(kind) }
            if url != nil {
                Button("Look again") {
                    switch kind {
                    case .broll: model.reload()
                    case .overlay: model.reloadOverlay()
                    case .music: music.reload()
                    }
                    model.refreshDrives()
                }
            }
        } label: {
            HStack(spacing: 7) {
                Circle().fill(connected ? Palette.keep : Palette.rule).frame(width: 7, height: 7)
                Text(kind.title.uppercased()).font(Palette.mono(10)).tracking(1.2).foregroundStyle(Palette.muted)
                if !compact || url == nil {
                    Text(url == nil ? "Choose…" : connected ? (info?.name ?? url!.lastPathComponent) : "\(url!.lastPathComponent) · not connected")
                        .font(.system(size: 12, weight: .medium)).foregroundStyle(url == nil ? Palette.blue : Palette.ink)
                }
            }
            .padding(.horizontal, 11).frame(height: 26)
            .overlay(Capsule().stroke(Palette.ink.opacity(0.18)))
            .contentShape(Capsule())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(helpText(name: compact ? (info?.name ?? url?.lastPathComponent) : nil))
    }

    private func helpText(name: String?) -> String {
        let what: String = switch kind {
        case .broll: "Your own footage, distilled from the archive"
        case .overlay: "Footage found online, pruned as videos are finished"
        case .music: "The music CutGood makes, kept to use again"
        }
        return name.map { "\($0): \(what)" } ?? what
    }
}

// MARK: - Job bar and brief

/// The archive job at the foot of Gather, once one has run: what it's doing now (each clip's step),
/// with what, how far through, the time and about how long is left, the last line, failures in full,
/// and its whole log. Watches only the job (`jobWatch`), so Gather isn't redrawn per clip.
struct JobBar: View {
    @ObservedObject var watch: Watch<ArchiveJob?>
    let log: ProcessLog
    let stop: () -> Void

    var body: some View {
        if let job = watch.value {
            VStack(spacing: 0) {
                Rule()
                JobBarContent(job: job, log: log, stop: stop)
            }
        }
    }
}

struct JobBarContent: View {
    let job: ArchiveJob
    let log: ProcessLog
    var startsOpen = false
    let stop: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            ProcessStatusView(job.status, log: log, startsOpen: startsOpen)
            if job.isRunning { Button("Stop") { stop() }.buttonStyle(.pill(.quiet, compact: true)) }
        }
        .padding(.horizontal, 20).padding(.vertical, 10)
        .background(Palette.shelf)
    }
}

struct BriefEditor: View {
    @EnvironmentObject private var model: ReviewModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("The brief").font(Palette.display(28))
            Text("What the AI is told about this footage. FindGood's rules on tiers, clip length and shots stay fixed around it. Each facet below becomes a filter. Changing the brief lets the next run ask again about clips it has already classified.")
                .font(.system(size: 13)).foregroundStyle(Palette.muted)
            TextField("Name", text: $model.brief.name).textFieldStyle(.roundedBorder)
            TextEditor(text: $model.brief.text).font(.system(size: 13)).frame(minHeight: 170)
                .scrollContentBackground(.hidden).padding(8)
                .background(RoundedRectangle(cornerRadius: Metrics.radius).fill(Color.white.opacity(0.6)))
                .overlay(RoundedRectangle(cornerRadius: Metrics.radius).stroke(Palette.rule))
            Eyebrow("Facets · each one is a filter")
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach($model.brief.facets, id: \.key) { $facet in
                        HStack(alignment: .firstTextBaseline) {
                            Text(facet.title).font(.system(size: 13, weight: .semibold)).frame(width: 120, alignment: .leading)
                            VStack(alignment: .leading, spacing: 2) {
                                TextField("What goes in this list", text: $facet.hint).textFieldStyle(.roundedBorder)
                                if let values = facet.values { Text("Only: " + values.joined(separator: ", ")).font(.system(size: 11)).foregroundStyle(Palette.muted) }
                            }
                        }
                    }
                }
            }
            .frame(maxHeight: 240)
            HStack {
                Text("The model and effort are set in Ingest.").font(.system(size: 12)).foregroundStyle(Palette.muted)
                Spacer()
                Button("Aviation preset") { model.brief = .aviation }.buttonStyle(.pill(.quiet, compact: true))
                Button("Save") {
                    if let library = model.library { try? model.brief.save(library.briefURL) }
                    dismiss()
                }
                .buttonStyle(.pill(.ink, compact: true))
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 760)
        .background(Palette.paper)
    }
}

extension Tier {
    /// Muted, so they read on both paper and the screen.
    var color: Color {
        switch self {
        case .definitely: Color(red: 0.20, green: 0.62, blue: 0.38)
        case .likely: Color(red: 0.33, green: 0.66, blue: 0.62)
        case .unsure: Color(red: 0.85, green: 0.66, blue: 0.20)
        case .unlikely: Color(red: 0.86, green: 0.47, blue: 0.24)
        case .reject: Color(red: 0.78, green: 0.26, blue: 0.24)
        }
    }
}
