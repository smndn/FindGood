import SwiftUI
import FindGoodKit

/// Gather: bringing footage in. From the archive: trips on the RAID are classified, reviewed and
/// copied into the B-roll library. From the web: Find projects fetch footage into the Overlay
/// library. The drives and the brief live here too; Search stays clean.
struct GatherWindow: View {
    @EnvironmentObject private var model: ReviewModel
    @State private var editingBrief = false
    /// The header's width: narrow, the drive badges leave their names to the menu and hover.
    @State private var headerWidth: CGFloat = 1600

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                HStack(spacing: 14) {
                    Text("Gather").font(Palette.display(22))
                    AIInUse()
                    Spacer()
                    DriveBadge(kind: .broll, editingBrief: $editingBrief, compact: headerWidth < 1500)
                    DriveBadge(kind: .overlay, editingBrief: $editingBrief, compact: headerWidth < 1500)
                    DriveBadge(kind: .music, editingBrief: $editingBrief, compact: headerWidth < 1500)
                }
                CapsuleSwitch(options: [
                    .init(title: "From the archive", value: ReviewModel.GatherTab.archive, help: "Trips on the RAID into the B-roll library"),
                    .init(title: "From the web", value: .web, help: "Find projects: footage from anywhere online into the Overlay library")
                ], selection: $model.gatherTab)
            }
            .padding(.leading, 84).padding(.trailing, 16)
            .frame(height: 50)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { headerWidth = $0 }
            Rule()
            if model.gatherTab == .web {
                GoodJunkStrip()
                Rule()
            }
            Group {
                switch model.gatherTab {
                case .archive: IngestMode()
                case .web: FindMode()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            JobBar(watch: model.jobWatch, log: model.jobLog) { model.stop() }
        }
        .background(Palette.paper)
        .foregroundStyle(Palette.ink)
        .ignoresSafeArea(.container, edges: .top)
        .sheet(isPresented: $editingBrief) { BriefEditor().environmentObject(model) }
        .modifier(AlertOnError())
        .onAppear { if model.gatherTab == .archive, model.trips.isEmpty { model.scanSource() } }
    }
}

/// Which AI finds, checks and classifies, beside Gather's title: "Finder GPT-6.1 Sol · medium  Checks Sonnet 5.5 · medium  Classifier Opus 5.5 · medium".
/// Opens Settings, where they're chosen.
struct AIInUse: View {
    @EnvironmentObject private var model: ReviewModel
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        Button { openSettings() } label: {
            HStack(spacing: 10) {
                part("Finder", model.finder.summary)
                part("Checks", model.clipCheck.summary)
                part("Classifier", model.classifier.summary)
            }
        }
        .buttonStyle(.plain)
        .help("Finder: \(model.finder.cli.displayName) \(model.finder.summary), searching the web, \(model.webSearches) at once. Checks: \(model.clipCheck.cli.displayName) \(model.clipCheck.summary), each clip found. Beats and your B-roll: \(model.checker.cli.displayName) \(model.checker.summary). Classifier: \(ReviewModel.engineWords(FindGoodSettings())), each archive clip, \(model.jobs) at once. Click to change them in Settings.")
        .accessibilityLabel("AI in use. Finder \(model.finder.summary), clip checks \(model.clipCheck.summary), classifier \(model.classifier.summary). Opens Settings.")
    }

    private func part(_ role: String, _ what: String) -> some View {
        HStack(spacing: 4) {
            Text(role.uppercased()).font(Palette.mono(9)).tracking(1.2).foregroundStyle(Palette.muted)
            Text(what).font(.system(size: 11)).foregroundStyle(Palette.ink).lineLimit(1)
        }
    }
}
