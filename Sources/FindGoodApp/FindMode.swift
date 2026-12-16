import SwiftUI
import FindGoodKit
import CutGoodCore

/// Find: projects that go looking for footage anywhere online (official channels, news sites
/// national and local, archives, YouTube…) for a script or beat sheet, and fetch it into the
/// Overlay library. The finder agent itself comes next; this is where its projects, the script
/// and its prompt live.
struct FindMode: View {
    @EnvironmentObject private var model: ReviewModel
    @EnvironmentObject private var goodJunk: GoodJunkModel

    var body: some View {
        if model.overlayURL == nil {
            EmptyState(title: "Choose the Overlay library",
                       detail: "Found footage lives in its own library, apart from your B-roll: any drive or folder you dedicate to it. Find projects are kept on it too.",
                       action: ("Choose a folder…", { model.choose(.overlay) }))
        } else if !model.drives.overlay {
            EmptyState(title: "The Overlay drive isn't connected",
                       detail: "Connect \(model.overlayURL!.path) to see its Find projects.",
                       action: ("Look again", { model.reloadOverlay() }))
        } else {
            HStack(spacing: 0) {
                ProjectRail().frame(width: 260)
                Rule(vertical: true)
                if let demo = GatherFixture.playerDemo {
                    // Snapshots only: a clip in the player, AVKit's controls (`--fixture-player-native`) or FindGood's.
                    VStack {
                        Group {
                            if CommandLine.arguments.contains("--fixture-player-native") {
                                PlayerSurface(player: demo, controls: .floating)
                            } else {
                                PlayerView(player: demo)
                            }
                        }
                        .aspectRatio(16 / 9, contentMode: .fit).frame(maxHeight: 380)
                        .background(Palette.screen).clipShape(RoundedRectangle(cornerRadius: Metrics.radius))
                        Spacer()
                    }
                    .padding(24).frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let shown = goodJunk.selected {
                    CutGoodSegmentView(production: shown.production, segment: shown.segment).id(shown.segment.segment_id)
                } else if let project = model.project {
                    VStack(spacing: 0) {
                        // A CutGood segment's clips: the way back to the segment.
                        if let segment = segmentShown(project) {
                            HStack(spacing: 10) {
                                Button { goodJunk.selectedSegment = segment.segment.segment_id } label: {
                                    Label("\(segment.production.title) · \(segment.segment.title)", systemImage: "chevron.left")
                                }
                                .buttonStyle(.pill(.quiet, compact: true))
                                Text("The clips found for this segment's beats, from CutGood's hunts.").font(.system(size: 12)).foregroundStyle(Palette.muted)
                                Spacer()
                            }
                            .padding(.horizontal, 24).padding(.vertical, 8)
                            .background(Palette.shelf)
                            Rule()
                        }
                        ProjectView(project: project).id(project.id)
                    }
                } else {
                    EmptyState(title: "No projects yet",
                               detail: "Start one per video or segment: paste its script or beat sheet, and the finder goes looking for footage for each beat.")
                }
            }
        }
    }
}

extension FindMode {
    /// The CutGood segment a Find project belongs to, when Good Junk lists it.
    func segmentShown(_ project: FindProject) -> (production: GJHuntsOverview.Production, segment: GJOverlaySegment)? {
        for production in goodJunk.overview?.productions ?? [] {
            for segment in production.segments where GoodJunkWorker.projectId(productionId: production.id, segmentId: segment.segment_id) == project.id {
                return (production, segment)
            }
        }
        return nil
    }
}

struct ProjectRail: View {
    @EnvironmentObject private var model: ReviewModel
    @EnvironmentObject private var goodJunk: GoodJunkModel
    @State private var naming = false
    @State private var name = ""
    @FocusState private var nameFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                Eyebrow("Projects on \(model.overlayInfo?.name ?? model.overlayURL?.lastPathComponent ?? "")")
                if naming {
                    TextField("Project name", text: $name)
                        .textFieldStyle(.roundedBorder)
                        .focused($nameFocused)
                        .onSubmit { create() }
                        .onExitCommand { naming = false; name = "" }
                    HStack {
                        Button("Create") { create() }.buttonStyle(.pill(.ink, compact: true))
                        Button("Cancel") { naming = false; name = "" }.buttonStyle(.pill(.quiet, compact: true))
                    }
                } else {
                    Button { naming = true; nameFocused = true } label: { Label("New project", systemImage: "plus") }
                        .buttonStyle(.pill(.ink, compact: true))
                }
            }
            .padding(16)
            Rule()
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    // Every CutGood segment, in queue order, even before a hunt for it is taken.
                    CutGoodRailSection()
                    // Each CutGood segment shows once, above (its Find project folded in); your own projects apart.
                    let listed = listedSegments
                    let yours = model.projects.filter { $0.sheet?.source == nil && !listed.contains($0.id) }
                    let earlier = model.projects.filter { $0.sheet?.source != nil && !listed.contains($0.id) }
                    if !yours.isEmpty || earlier.isEmpty {
                        Eyebrow("Your projects").padding(.horizontal, 8).padding(.top, listed.isEmpty ? 0 : 10).padding(.bottom, 4)
                        if yours.isEmpty {
                            Text("Projects you start with New project show here.").font(.system(size: 11)).foregroundStyle(Palette.muted).padding(.horizontal, 8)
                        }
                        ForEach(yours) { project in row(project) }
                    }
                    if !earlier.isEmpty {
                        Eyebrow(listed.isEmpty ? "From CutGood" : "Earlier from CutGood").padding(.horizontal, 8).padding(.top, 10).padding(.bottom, 4)
                        ForEach(earlier) { project in row(project) }
                    }
                }
                .padding(10)
            }
        }
        .background(Palette.shelf)
    }

    /// The Find projects of the segments in the From CutGood list.
    private var listedSegments: Set<String> {
        Set((goodJunk.overview?.productions ?? []).flatMap { production in
            production.segments.map { GoodJunkWorker.projectId(productionId: production.id, segmentId: $0.segment_id) }
        })
    }

    private func create() {
        model.newProject(named: name.trimmingCharacters(in: .whitespaces))
        naming = false
        name = ""
    }

    private func row(_ project: FindProject) -> some View {
        let chosen = model.projectId == project.id && goodJunk.selectedSegment == nil
        let beats = (project.sheet?.beats ?? []).filter { !$0.skip }
        let covered = beats.count - project.gaps.count
        return Button { goodJunk.selectedSegment = nil; model.projectId = project.id } label: {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(project.name).font(.system(size: 13, weight: chosen ? .semibold : .regular)).lineLimit(1)
                    if model.findProjectId == project.id || goodJunk.current.map({ GoodJunkWorker.projectId(productionId: $0.hunt.production_id, segmentId: $0.hunt.segment_id) }) == project.id {
                        ProgressView().controlSize(.mini)
                    }
                }
                Text(beats.isEmpty ? "No beats yet" : "\(covered) of \(beats.count) beats have enough clips")
                    .font(.system(size: 11)).foregroundStyle(Palette.muted).lineLimit(1)
                Text(project.updated.formatted(date: .abbreviated, time: .omitted)).font(Palette.mono(10)).foregroundStyle(Palette.muted.opacity(0.8))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 7).padding(.horizontal, 8)
            .background(RoundedRectangle(cornerRadius: 4).fill(chosen ? Palette.ink.opacity(0.06) : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button("Delete project", role: .destructive) { model.deleteProject(project.id) }
        }
    }
}

