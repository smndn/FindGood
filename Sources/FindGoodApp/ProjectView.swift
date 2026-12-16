import SwiftUI
import AVKit
import FindGoodKit
import CutGoodCore

/// One Find project, in three steps: the script, the beats it breaks into, and the footage
/// found for each beat.
struct ProjectView: View {
    @EnvironmentObject private var model: ReviewModel
    @EnvironmentObject private var goodJunk: GoodJunkModel
    let project: FindProject
    @State private var name = ""
    @State private var confirmingDelete = false
    @State private var showingRoutes = false

    var body: some View {
        VStack(spacing: 0) {
            header
            Rule()
            Group {
                switch model.projectPage {
                case .script: ScriptPage(project: project)
                case .beats: BeatsPage(project: project)
                case .footage: FootagePage(project: project)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            if model.workerProjectId == project.id, goodJunk.current != nil {
                // Hunted for CutGood by this Mac's worker: its hunt, live, where the Find bar would be.
                Rule()
                WorkerHuntBar(watch: goodJunk.huntWatch)
            } else if model.findJob != nil || model.findOutcome != nil {
                Rule()
                FindBar(watch: model.findLive)
            }
        }
        .onAppear {
            name = project.name
            if project.sheet == nil { model.projectPage = .script }
            if CommandLine.arguments.contains("--show-routes") { showingRoutes = true }
        }
        .sheet(isPresented: $showingRoutes) { RoutesSheet().environmentObject(model) }
        .confirmationDialog("Delete \(project.name)?", isPresented: $confirmingDelete) {
            Button("Delete the project", role: .destructive) { model.deleteProject(project.id) }
        } message: {
            Text("The project's script, beats and hunt go. Clips it fetched stay in the Overlay library.")
        }
    }

    private var beats: [Beat] { (project.sheet?.beats ?? []).filter { !$0.skip } }

    private var header: some View {
        HStack(spacing: 16) {
            TextField("Project name", text: $name)
                .textFieldStyle(.plain).font(Palette.display(24)).frame(minWidth: 160, maxWidth: 360)
                .onChange(of: name) { _, value in if value != project.name { model.updateProject { $0.name = value } } }
            Spacer(minLength: 8)
            CapsuleSwitch(options: [
                .init(title: "Script", value: ReviewModel.ProjectPage.script, help: "The script, and how the finder should look"),
                .init(title: project.sheet == nil ? "Beats" : "Beats · \(beats.count)", value: .beats, help: "What the viewer should see, line by line"),
                .init(title: project.sheet == nil ? "Footage" : "Footage · \(beats.count - project.gaps.count)/\(beats.count)", value: .footage,
                      help: "What was found for each beat")
            ], selection: $model.projectPage)
            Spacer(minLength: 8)
            AIChoiceMenu(job: .finder, role: "Finder", detail: "Searches the web for footage for each beat.", choice: $model.finder)
                .disabled(model.findProjectId != nil)
            AIChoiceMenu(job: .checker, role: "Checker", detail: "Breaks the script into beats and picks from your B-roll. Found clips are checked by the clip checker in Settings.", choice: $model.checker)
                .disabled(model.findProjectId != nil)
            action
            Menu {
                Section("YouTube sign-in") {
                    Picker("Borrow the sign-in from", selection: $model.cookiesFrom) {
                        Text("None").tag("")
                        Text("Safari").tag("safari")
                        Text("Chrome").tag("chrome")
                        Text("Firefox").tag("firefox")
                        Text("Brave").tag("brave")
                    }
                }
                Button("Download routes…") { showingRoutes = true }
                Divider()
                Button("Delete this project…", role: .destructive) { confirmingDelete = true }.disabled(model.findProjectId == project.id)
            } label: { Image(systemName: "ellipsis.circle") }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .help("More: YouTube sign-in for fewer bot checks, delete")
        }
        .padding(.horizontal, 24).frame(height: 58)
    }

    @ViewBuilder private var action: some View {
        if model.findProjectId == project.id {
            Button("Stop") { model.stopFind() }.buttonStyle(.pill(.quiet))
        } else if project.sheet == nil || model.projectPage == .script {
            Button { model.breakIntoBeats() } label: { Label(project.sheet == nil ? "Break into beats" : "Break again", systemImage: "text.line.first.and.arrowtriangle.forward") }
                .buttonStyle(.pill(project.sheet == nil ? .blue : .quiet))
                .disabled(model.findRunning || project.script.split(whereSeparator: \.isWhitespace).count < 5)
                .help(model.findRunning ? "Another project is running." : "Breaks the script into beats: what the viewer should see, line by line")
        } else {
            let short = project.gaps.count
            Button { model.hunt() } label: {
                Label(short == 0 ? "All covered" : "Hunt \(short) beat\(short == 1 ? "" : "s")", systemImage: "sparkle.magnifyingglass")
            }
            .buttonStyle(.pill(.blue))
            .disabled(model.findRunning || short == 0)
            .help(model.findRunning ? "Another project is running." : "Searches, fetches whole videos into the Overlay library and checks them, for every beat still short of options")
        }
    }
}

/// What a Find run is doing (`FindStatus`): the step, the AI for each job, beats with options, the
/// hunt's downloads and checks, the sites resting, the project's last runs, and the whole log.
struct FindBar: View {
    @EnvironmentObject private var model: ReviewModel
    @ObservedObject var watch: Watch<FindRun.Live?>

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                ProcessStatusView(model.findStatus(live: watch.value), log: model.findLog)
                if let parked = model.parked.filter({ $0.value > Date() }).min(by: { $0.value < $1.value }) {
                    Text("\(FindRun.siteName(parked.key).capitalizedFirst) is resting on every route until \(parked.value.formatted(date: .omitted, time: .shortened)); its clips wait for later and the hunt carries on.")
                        .font(.system(size: 11)).foregroundStyle(Palette.muted).lineLimit(1).padding(.leading, 21)
                }
            }
            if model.findJob != nil { Button("Stop") { model.stopFind() }.buttonStyle(.pill(.quiet, compact: true)) }
        }
        .padding(.horizontal, 20).padding(.vertical, 10)
        .background(Palette.shelf)
    }
}

/// The worker's hunt for CutGood, at the foot of its project: the same status Gather's strip shows.
struct WorkerHuntBar: View {
    @EnvironmentObject private var goodJunk: GoodJunkModel
    @ObservedObject var watch: Watch<FindRun.Live?>

    var body: some View {
        ProcessStatusView(goodJunk.huntStatus(live: watch.value), log: goodJunk.log)
            .padding(.horizontal, 20).padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Palette.shelf)
    }
}

// MARK: - Script

struct ScriptPage: View {
    @EnvironmentObject private var model: ReviewModel
    let project: FindProject
    @State private var script = ""
    @State private var prompt = ""
    @State private var showingPrompt = false

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    if project.sheetIsStale {
                        Label("The script has changed since it was broken into beats. Break it again to bring the beats up to date; what was found stays.",
                              systemImage: "exclamationmark.triangle")
                            .font(.system(size: 12)).foregroundStyle(Palette.muted)
                    }
                    section("Script", detail: "The whole script, or the segment to find footage for. Headings and stage directions (*Roll FF*) are fine: they're left out.") {
                        editor($script, font: Palette.display(16), minHeight: 360, placeholder: "Paste the script…")
                            .onChange(of: script) { _, value in if value != project.script { model.updateProject { $0.script = value } } }
                    }
                    DisclosureGroup(isExpanded: $showingPrompt) {
                        VStack(alignment: .leading, spacing: 8) {
                            editor($prompt, font: .system(size: 12, design: .monospaced), minHeight: 220, placeholder: "")
                                .onChange(of: prompt) { _, value in if value != project.prompt { model.updateProject { $0.prompt = value } } }
                            if prompt != FindProject.defaultPrompt {
                                Button("Back to the default") { prompt = FindProject.defaultPrompt }.buttonStyle(.pill(.quiet, compact: true))
                            }
                        }
                        .padding(.top, 8)
                    } label: {
                        Text("HOW TO LOOK").font(Palette.mono(10)).tracking(1.6)
                    }
                }
                .padding(.horizontal, 36).padding(.vertical, 28)
                .frame(maxWidth: 820, alignment: .leading)
            }
            .frame(maxWidth: .infinity)
            Rule(vertical: true)
            FindGuide().frame(width: 300)
        }
        .onAppear { script = project.script; prompt = project.prompt }
    }

    private func section(_ title: String, detail: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title.uppercased()).font(Palette.mono(10)).tracking(1.6)
            Text(detail).font(.system(size: 12)).foregroundStyle(Palette.muted)
            content()
        }
    }

    private func editor(_ text: Binding<String>, font: Font, minHeight: CGFloat, placeholder: String) -> some View {
        TextEditor(text: text)
            .font(font)
            .scrollContentBackground(.hidden)
            .padding(10)
            .frame(minHeight: minHeight)
            .background(RoundedRectangle(cornerRadius: Metrics.radius).fill(Color.white.opacity(0.6)))
            .overlay(RoundedRectangle(cornerRadius: Metrics.radius).stroke(Palette.rule))
            .overlay(alignment: .topLeading) {
                if text.wrappedValue.isEmpty && !placeholder.isEmpty {
                    Text(placeholder).font(font).foregroundStyle(Palette.muted.opacity(0.6)).padding(.horizontal, 15).padding(.vertical, 10)
                        .allowsHitTesting(false)
                }
            }
    }
}

/// How Find goes, beside the script.
struct FindGuide: View {
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Eyebrow("How Find works")
                step(1, "Paste the script", "The whole thing or one segment.")
                step(2, "Break it into beats", "What the viewer should see for each line, with what must match: aircraft, airline, era, place, person. Read them and fix any.")
                step(3, "Your B-roll first", "Each beat shows clips from your own library that could serve it.")
                step(4, "Hunt", "The finder searches anywhere, FindGood fetches whole videos at their best quality, politely, so no site blocks it.")
                step(5, "Checked, not trusted", "Every video is watched against its beats: exact, close or loose, and the moment to take. Three good video options a beat.")
                step(6, "Choose", "Keep or reject options beat by beat. Whole videos stay in the Overlay library; the moments are notes.")
            }
            .padding(20)
        }
        .background(Palette.shelf)
    }

    private func step(_ number: Int, _ title: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Text(String(format: "%02d", number)).font(Palette.mono(10)).foregroundStyle(Palette.blue).frame(width: 18, alignment: .leading)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.system(size: 13, weight: .semibold))
                Text(text).font(.system(size: 12)).foregroundStyle(Palette.muted).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

// MARK: - Beats

struct BeatsPage: View {
    @EnvironmentObject private var model: ReviewModel
    let project: FindProject

    var body: some View {
        if let sheet = project.sheet {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    summary(sheet).padding(.bottom, 14)
                    ForEach(sheet.beats) { beat in
                        BeatRow(beat: beat, sheet: sheet, coverage: project.coverage(beat), own: model.ownFootage[beat.id]?.count ?? 0)
                        Rule()
                    }
                }
                .padding(.horizontal, 36).padding(.vertical, 24)
                .frame(maxWidth: 1100, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
        } else {
            EmptyState(title: "No beats yet", detail: "Break the script into beats first: what the viewer should see for each line.",
                       action: model.findRunning ? nil : ("Break into beats", { model.breakIntoBeats() }))
        }
    }

    private func summary(_ sheet: BeatSheet) -> some View {
        let live = sheet.beats.filter { !$0.skip }
        let stills = live.filter { $0.want == .still }.count
        return VStack(alignment: .leading, spacing: 6) {
            Text("\(sheet.beats.count) beats · \(live.count) to find footage for" + (stills > 0 ? " · \(stills) want stills" : ""))
                .font(Palette.display(20))
            if !sheet.people.isEmpty {
                Text("People: " + sheet.people.map(\.name).joined(separator: ", ")).font(.system(size: 12)).foregroundStyle(Palette.muted)
            }
            if !sheet.languages.isEmpty {
                Text("Also searched in " + sheet.languages.joined(separator: ", ")).font(.system(size: 12)).foregroundStyle(Palette.muted)
            }
            if project.sheetIsStale {
                Label("The script has changed since these beats were made.", systemImage: "exclamationmark.triangle")
                    .font(.system(size: 12)).foregroundStyle(Palette.danger)
            }
        }
    }
}

/// One beat, to read and correct: what to show, video or still, or nothing to find.
struct BeatRow: View {
    @EnvironmentObject private var model: ReviewModel
    let beat: Beat
    let sheet: BeatSheet
    let coverage: FindProject.Coverage
    let own: Int
    @State private var see = ""
    @FocusState private var editing: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 18) {
            VStack(alignment: .leading, spacing: 3) {
                Text(beat.id).font(Palette.mono(11))
                Text("line \(beat.line)").font(Palette.mono(10)).foregroundStyle(Palette.muted)
            }
            .frame(width: 58, alignment: .leading)
            VStack(alignment: .leading, spacing: 7) {
                Text("“\(beat.words)”").font(Palette.displayItalic(15)).foregroundStyle(beat.skip ? Palette.muted : Palette.ink)
                    .fixedSize(horizontal: false, vertical: true)
                if !beat.skip {
                    TextField("What should be on screen", text: $see, axis: .vertical)
                        .textFieldStyle(.plain).font(.system(size: 13)).lineLimit(1...4)
                        .focused($editing)
                        .onChange(of: see) { _, value in
                            if value != beat.see { model.editBeat(beat.id) { $0.see = value } }
                        }
                    if !beat.match.isEmpty || !beat.people.isEmpty {
                        FlowTags(tags: beat.match + beat.people.compactMap { sheet.person($0)?.name })
                    }
                    if let note = beat.note { Text(note).font(.system(size: 11)).foregroundStyle(Palette.muted) }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            VStack(alignment: .trailing, spacing: 8) {
                Picker("", selection: Binding(get: { beat.skip ? "skip" : beat.want.rawValue }, set: { value in
                    model.editBeat(beat.id) { beat in
                        if value == "skip" { beat.skip = true } else { beat.skip = false; beat.want = Beat.Want(rawValue: value) ?? .video }
                    }
                })) {
                    ForEach(Beat.Want.footage, id: \.self) { Text($0.title).tag($0.rawValue) }
                    Divider()
                    Text("Nothing to find").tag("skip")
                }
                .labelsHidden().fixedSize()
                if !beat.skip {
                    CoverageDots(coverage: coverage)
                    if own > 0 { Text("\(own) in your B-roll").font(Palette.mono(10)).foregroundStyle(Palette.keep) }
                }
            }
            .frame(width: 150, alignment: .trailing)
        }
        .padding(.vertical, 14)
        .onAppear { see = beat.see }
        // While typing, the field is the truth: a hunt's update carrying older text mustn't undo keystrokes.
        .onChange(of: beat.see) { _, value in if !editing, value != see { see = value } }
    }
}

/// Small grey tags that wrap.
struct FlowTags: View {
    let tags: [String]

    init(tags: [String]) {
        var seen = Set<String>()
        self.tags = tags.filter { seen.insert($0.lowercased()).inserted }
    }

    var body: some View {
        FlowLayout(spacing: 5) {
            ForEach(tags, id: \.self) { tag in
                Text(tag).font(.system(size: 11)).padding(.horizontal, 7).frame(height: 20)
                    .background(Capsule().fill(Palette.ink.opacity(0.06)))
            }
        }
    }
}

struct FlowLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(proposal.width ?? .infinity, subviews)
        return CGSize(width: rows.map(\.width).max() ?? 0, height: rows.map(\.height).reduce(0, +) + spacing * CGFloat(max(0, rows.count - 1)))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in arrange(bounds.width, subviews) {
            var x = bounds.minX
            for index in row.items {
                let size = subviews[index].sizeThatFits(.unspecified)
                subviews[index].place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
            y += row.height + spacing
        }
    }

    private func arrange(_ width: CGFloat, _ subviews: Subviews) -> [(items: [Int], width: CGFloat, height: CGFloat)] {
        var rows: [(items: [Int], width: CGFloat, height: CGFloat)] = []
        var current: (items: [Int], width: CGFloat, height: CGFloat) = ([], 0, 0)
        for index in subviews.indices {
            let size = subviews[index].sizeThatFits(.unspecified)
            if !current.items.isEmpty, current.width + spacing + size.width > width {
                rows.append(current)
                current = ([], 0, 0)
            }
            current.width += (current.items.isEmpty ? 0 : spacing) + size.width
            current.height = max(current.height, size.height)
            current.items.append(index)
        }
        if !current.items.isEmpty { rows.append(current) }
        return rows
    }
}

/// One dot per option a beat needs, filled as they're found.
struct CoverageDots: View {
    let coverage: FindProject.Coverage

    var body: some View {
        let need = coverage.needVideos + coverage.needStills + coverage.needAny
        let have = min(need, coverage.videos + coverage.stills)
        HStack(spacing: 3) {
            ForEach(0..<max(need, 1), id: \.self) { index in
                Circle().fill(index < have ? Palette.keep : Palette.ink.opacity(0.12)).frame(width: 7, height: 7)
            }
            if coverage.videos + coverage.stills > need { Text("+\(coverage.videos + coverage.stills - need)").font(Palette.mono(9)).foregroundStyle(Palette.muted) }
        }
        .help("\(coverage.videos) video and \(coverage.stills) still options, of \(need) wanted")
    }
}

// MARK: - Footage

struct FootagePage: View {
    @EnvironmentObject private var model: ReviewModel
    let project: FindProject
    @State private var onlyShort = false

    var body: some View {
        if let sheet = project.sheet {
            HStack(spacing: 0) {
                beatList(sheet).frame(width: 320)
                Rule(vertical: true)
                if let id = model.selectedBeat, let beat = sheet.beat(id) {
                    BeatFootage(project: project, beat: beat, sheet: sheet).id(beat.id)
                } else {
                    EmptyState(title: "Choose a beat", detail: "Each beat shows what was found for it, and what your own B-roll has.")
                }
            }
            .onAppear { if model.selectedBeat == nil { model.selectedBeat = sheet.beats.first { !$0.skip }?.id } }
        } else {
            EmptyState(title: "No beats yet", detail: "Break the script into beats, then hunt for footage for them.",
                       action: model.findRunning ? nil : ("Break into beats", { model.breakIntoBeats() }))
        }
    }

    private func beatList(_ sheet: BeatSheet) -> some View {
        let beats = sheet.beats.filter { !$0.skip && (!onlyShort || !project.coverage($0).met) }
        return VStack(spacing: 0) {
            HStack {
                CapsuleSwitch(options: [.init(title: "All beats", value: false), .init(title: "Still short · \(project.gaps.count)", value: true)],
                              selection: $onlyShort)
                Spacer()
            }
            .padding(12)
            Rule()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 1) {
                    ForEach(beats) { beat in beatRow(beat) }
                }
                .padding(8)
            }
        }
        .background(Palette.shelf)
    }

    private func beatRow(_ beat: Beat) -> some View {
        let chosen = model.selectedBeat == beat.id
        let coverage = project.coverage(beat)
        let own = model.ownFootage[beat.id]?.count ?? 0
        return Button { model.selectedBeat = beat.id; model.selectedOption = nil } label: {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    Text(beat.id).font(Palette.mono(10)).foregroundStyle(Palette.muted)
                    if beat.want == .still { Image(systemName: "photo").font(.system(size: 9)).foregroundStyle(Palette.muted) }
                    Spacer()
                    if own > 0 { Text("B-roll \(own)").font(Palette.mono(9)).foregroundStyle(Palette.keep) }
                    CoverageDots(coverage: coverage)
                }
                Text(beat.see).font(.system(size: 12, weight: chosen ? .semibold : .regular)).lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.vertical, 8).padding(.horizontal, 10)
            .background(RoundedRectangle(cornerRadius: 5).fill(chosen ? Palette.ink.opacity(0.07) : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// One beat's footage: the options found, your own B-roll, and what else was tried.
struct BeatFootage: View {
    @EnvironmentObject private var model: ReviewModel
    let project: FindProject
    let beat: Beat
    let sheet: BeatSheet

    var body: some View {
        let options = project.options(for: beat.id)
        let others = project.candidates.filter { candidate in
            candidate.beats.contains(beat.id) && !options.contains { $0.candidate.id == candidate.id }
        }
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                heading
                if let id = model.selectedOption, let option = options.first(where: { $0.candidate.id == id }) {
                    OptionPreview(candidate: option.candidate, match: option.match).id(id)
                }
                VStack(alignment: .leading, spacing: 10) {
                    Eyebrow("From the web · \(options.count)")
                    if options.isEmpty {
                        Text(model.findProjectId == project.id ? "Hunting…" : "Nothing yet. Hunt for this beat to look.")
                            .font(.system(size: 12)).foregroundStyle(Palette.muted)
                    } else {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 210, maximum: 300), spacing: 14)], alignment: .leading, spacing: 16) {
                            ForEach(options, id: \.candidate.id) { option in
                                OptionCard(candidate: option.candidate, match: option.match, selected: model.selectedOption == option.candidate.id)
                                    .onTapGesture { model.selectedOption = option.candidate.id }
                            }
                        }
                    }
                }
                if let own = model.ownFootage[beat.id], !own.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        Eyebrow("Your B-roll · \(own.count)", tone: Palette.keep)
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 170, maximum: 230), spacing: 12)], alignment: .leading, spacing: 14) {
                            ForEach(own) { hit in OwnCard(hit: hit) }
                        }
                    }
                }
                if !others.isEmpty { alsoTried(others) }
            }
            .padding(.horizontal, 28).padding(.vertical, 22)
        }
    }

    private var heading: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text("\(beat.id) · line \(beat.line)").font(Palette.mono(10)).foregroundStyle(Palette.muted)
                Spacer()
                Button { model.hunt(beats: [beat.id]) } label: { Label("Hunt this beat", systemImage: "sparkle.magnifyingglass") }
                    .buttonStyle(.pill(.quiet, compact: true))
                    .disabled(model.findRunning)
            }
            Text("“\(beat.words)”").font(Palette.displayItalic(19)).fixedSize(horizontal: false, vertical: true)
            Text(beat.see).font(.system(size: 13)).fixedSize(horizontal: false, vertical: true)
            if !beat.match.isEmpty || !beat.people.isEmpty {
                FlowTags(tags: beat.match + beat.people.compactMap { sheet.person($0)?.name })
            }
        }
    }

    private func alsoTried(_ candidates: [Candidate]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Eyebrow("Also tried · \(candidates.count)")
            ForEach(candidates) { candidate in
                let match = candidate.matches.first { $0.beat == beat.id }
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(status(candidate, match)).font(Palette.mono(10)).foregroundStyle(Palette.muted).frame(width: 78, alignment: .leading)
                    VStack(alignment: .leading, spacing: 2) {
                        Text([candidate.publisher, candidate.title].compactMap { $0 }.joined(separator: " · ").nilIfEmpty ?? candidate.url)
                            .font(.system(size: 12)).lineLimit(1)
                        if let why = match?.note.nilIfEmpty ?? candidate.problem ?? candidate.why {
                            Text(why).font(.system(size: 11)).foregroundStyle(Palette.muted).lineLimit(2)
                        }
                    }
                    Spacer()
                    ShowInFinderButton(record: model.record(for: candidate))
                        .font(.system(size: 11)).foregroundStyle(Palette.muted)
                    if let url = URL(string: candidate.url) {
                        Button { NSWorkspace.shared.open(url) } label: { Image(systemName: "arrow.up.right.square") }
                            .buttonStyle(.plain).foregroundStyle(Palette.muted).help("Open the page")
                    }
                }
            }
        }
    }

    private func status(_ candidate: Candidate, _ match: Candidate.BeatMatch?) -> String {
        if candidate.decision == .reject { return "REJECTED" }
        switch candidate.status {
        case .proposed: return candidate.parked == nil ? "WAITING" : "LATER"
        case .fetched: return "CHECKING"
        case .failed: return "FAILED"
        case .skipped: return "LEFT"
        case .checked: return match?.fit == .loose ? "LOOSE" : "NO FIT"
        }
    }
}

extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
    /// "the Moving Image Archive" → "The Moving Image Archive", to start a sentence.
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}

extension Candidate.Fit {
    var title: String { rawValue.capitalized }
    var color: Color {
        switch self {
        case .exact: Palette.keep
        case .close: Color(red: 0.85, green: 0.62, blue: 0.18)
        case .loose, .none: Palette.muted
        }
    }
}

/// One option: the frame at its moment, how well it fits, where it's from.
struct OptionCard: View {
    @EnvironmentObject private var model: ReviewModel
    let candidate: Candidate
    let match: Candidate.BeatMatch
    let selected: Bool

    var body: some View {
        let record = model.record(for: candidate)
        VStack(alignment: .leading, spacing: 7) {
            Group {
                if let record {
                    SheetFrame(record: record, index: ReviewModel.frameIndex(record, at: ((match.start ?? 0) + (match.end ?? 0)) / 2) ?? 0)
                } else {
                    Color.black.aspectRatio(16 / 9, contentMode: .fit)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 4))
            .opacity(candidate.decision == .reject ? 0.35 : 1)
            // Top right: the sheet's own timestamp sits top left.
            .overlay(alignment: .topTrailing) {
                HStack(spacing: 4) {
                    if let decision = candidate.decision {
                        Image(systemName: decision == .keep ? "checkmark" : "xmark").font(.system(size: 9, weight: .bold)).foregroundStyle(.white)
                            .frame(width: 18, height: 18).background(Circle().fill(decision == .keep ? Palette.keep : Palette.danger))
                    }
                    Text(match.fit.title).font(.system(size: 10, weight: .bold)).foregroundStyle(.white)
                        .padding(.horizontal, 6).frame(height: 17).background(Capsule().fill(match.fit.color))
                }
                .padding(6)
            }
            .overlay(alignment: .bottomLeading) {
                Text(moment).font(Palette.mono(10)).foregroundStyle(.white)
                    .padding(.horizontal, 5).frame(height: 17).background(RoundedRectangle(cornerRadius: 3).fill(.black.opacity(0.6))).padding(6)
            }
            Text([candidate.publisher, candidate.title].compactMap { $0 }.joined(separator: " · ")).font(.system(size: 12, weight: .semibold)).lineLimit(1)
            Text(match.note).font(.system(size: 11)).foregroundStyle(Palette.muted).lineLimit(3)
                .frame(maxWidth: .infinity, minHeight: 28, alignment: .topLeading)
            ShowInFinderButton(record: record)
                .font(.system(size: 11)).foregroundStyle(Palette.muted)
        }
        .padding(7)
        .background(RoundedRectangle(cornerRadius: Metrics.radius).fill(selected ? Palette.blue.opacity(0.1) : Color.clear))
        .overlay(RoundedRectangle(cornerRadius: Metrics.radius).stroke(selected ? Palette.blue : Palette.rule, lineWidth: selected ? 2 : 1))
        .contentShape(Rectangle())
    }

    /// `0:42–0:51 of 12:40`, or "Still".
    private var moment: String {
        guard candidate.media == .video, let start = match.start, let end = match.end else { return "Still" }
        return "\(Format.length(start))–\(Format.length(end))" + (candidate.durationSeconds.map { " of \(Format.length($0))" } ?? "")
    }
}

/// The chosen option, playing from its moment, with keep and reject.
struct OptionPreview: View {
    @EnvironmentObject private var model: ReviewModel
    let candidate: Candidate
    let match: Candidate.BeatMatch
    @State private var player: AVPlayer?
    @State private var file: URL?

    var body: some View {
        let record = model.record(for: candidate)
        VStack(alignment: .leading, spacing: 10) {
            Group {
                if let player {
                    PlayerView(player: player)
                } else if let record {
                    SheetFrame(record: record, index: ReviewModel.frameIndex(record, at: match.start ?? 0) ?? 0, fill: false)
                } else {
                    Color.black
                }
            }
            .aspectRatio(16 / 9, contentMode: .fit).frame(maxHeight: 380)
            .background(Palette.screen)
            .clipShape(RoundedRectangle(cornerRadius: Metrics.radius))
            HStack(spacing: 10) {
                Button { model.decide(candidate.id, candidate.decision == .keep ? nil : .keep) } label: { Label("Keep", systemImage: "checkmark") }
                    .buttonStyle(.pill(candidate.decision == .keep ? .ink : .quiet, compact: true))
                Button { model.decide(candidate.id, candidate.decision == .reject ? nil : .reject) } label: { Label("Reject", systemImage: "xmark") }
                    .buttonStyle(.pill(candidate.decision == .reject ? .ink : .quiet, compact: true))
                if let start = match.start, let player {
                    Button { Task { await player.seek(to: CMTime(seconds: start, preferredTimescale: 600)); player.play() } } label: {
                        Label("Play the moment", systemImage: "play.fill")
                    }
                    .buttonStyle(.pill(.quiet, compact: true))
                }
                Spacer()
                if let url = URL(string: candidate.url) {
                    Button { NSWorkspace.shared.open(url) } label: { Image(systemName: "arrow.up.right.square") }.buttonStyle(.plain).help("Open where it was found")
                }
                if let file {
                    Button { NSWorkspace.shared.activateFileViewerSelecting([file]) } label: { Image(systemName: "folder") }.buttonStyle(.plain).help("Show in Finder")
                }
            }
            VStack(alignment: .leading, spacing: 3) {
                Text([candidate.publisher, candidate.title].compactMap { $0 }.joined(separator: " · ")).font(.system(size: 13, weight: .semibold))
                Text(match.note).font(.system(size: 12)).foregroundStyle(Palette.muted).fixedSize(horizontal: false, vertical: true)
                let details = [candidate.sourceKind, candidate.published, record?.media.map { "\($0.width)×\($0.height)" }].compactMap { $0 }
                if !details.isEmpty { Text(details.joined(separator: " · ")).font(Palette.mono(10)).foregroundStyle(Palette.muted) }
            }
            // The same video's moments for other beats: one long video often serves several.
            let elsewhere = candidate.matches.filter { $0.beat != match.beat && $0.fit.counts }.sorted { ($0.start ?? 0) < ($1.start ?? 0) }
            if !elsewhere.isEmpty {
                VStack(alignment: .leading, spacing: 5) {
                    Eyebrow("Also serves \(elsewhere.count) other beat\(elsewhere.count == 1 ? "" : "s")")
                    ForEach(Array(elsewhere.enumerated()), id: \.offset) { _, other in
                        Button { model.selectedBeat = other.beat; model.selectedOption = candidate.id } label: {
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                Text(other.beat).font(Palette.mono(10)).foregroundStyle(Palette.blue)
                                Text(other.start.map { "\(Format.length($0))–\(Format.length(other.end ?? $0))" } ?? "Still").font(Palette.mono(10))
                                    .foregroundStyle(Palette.muted)
                                Text(other.note).font(.system(size: 11)).lineLimit(1)
                                Spacer(minLength: 0)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            if let shots = record?.classification?.shots, shots.count > 1 {
                DisclosureGroup {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(Array(shots.enumerated()), id: \.offset) { _, shot in
                            Button {
                                Task { await player?.seek(to: CMTime(seconds: shot.start, preferredTimescale: 600)); player?.play() }
                            } label: {
                                HStack(alignment: .firstTextBaseline, spacing: 8) {
                                    Text("\(Format.length(shot.start))–\(Format.length(shot.end))").font(Palette.mono(10)).foregroundStyle(Palette.muted)
                                        .frame(width: 96, alignment: .leading)
                                    Text(shot.description).font(.system(size: 11)).lineLimit(2)
                                    Spacer(minLength: 0)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.top, 6)
                } label: {
                    Text("WHAT'S IN IT · \(shots.count) SECTIONS").font(Palette.mono(10)).tracking(1.4).foregroundStyle(Palette.muted)
                }
            }
        }
        .task {
            guard let record, let url = await model.locateMedia(record) else { return }
            file = url
            guard candidate.media == .video else { return }
            let player = AVPlayer(url: url)
            await player.seek(to: CMTime(seconds: match.start ?? 0, preferredTimescale: 600))
            self.player = player
        }
        .onDisappear { player?.pause() }
    }
}

/// A clip from your own B-roll that could serve the beat.
struct OwnCard: View {
    let hit: SearchHit

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            SheetFrame(record: hit.record, index: ReviewModel.frameIndex(hit.record, at: hit.shot.map { ($0.start + $0.end) / 2 } ?? 0) ?? 0)
                .clipShape(RoundedRectangle(cornerRadius: 4))
            Text(hit.shot?.description ?? hit.record.classification?.description ?? hit.record.source.filename)
                .font(.system(size: 11)).foregroundStyle(Palette.muted).lineLimit(2)
            ShowInFinderButton(record: hit.record)
                .font(.system(size: 11)).foregroundStyle(Palette.muted)
        }
    }
}

/// Which AI does a job, as a small capsule ("FINDER ✦ GPT-6.1-Sol · Medium") that opens the picker both
/// apps share: the engine, the models its CLI offers, and the efforts the chosen model takes.
struct AIChoiceMenu: View {
    @EnvironmentObject private var model: ReviewModel
    let job: FindGoodModels.Job
    let role: String
    let detail: String
    @Binding var choice: AIChoice
    @State private var hovering = false
    @State private var open = false

    var body: some View {
        Button { open.toggle() } label: {
            HStack(spacing: 6) {
                Text(role.uppercased()).font(Palette.mono(9)).tracking(1.2).foregroundStyle(Palette.muted)
                Image(systemName: icon(choice.cli)).font(.system(size: 10, weight: .semibold)).foregroundStyle(Palette.blue)
                Text("\(name) · \(effortName(choice.effort))").font(.system(size: 12, weight: .medium)).lineLimit(1)
                Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold)).foregroundStyle(Palette.muted)
            }
            .padding(.horizontal, 11).frame(height: 28)
            .background(Capsule().fill(Palette.ink.opacity(hovering || open ? 0.07 : 0.035)))
            .overlay(Capsule().stroke(Palette.rule))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .fixedSize()
        .onHover { hovering = $0 }
        .animation(Metrics.hover, value: hovering)
        .help("\(role): \(detail)")
        .popover(isPresented: $open, arrowEdge: .bottom) { picker }
        .task {
            // `--open-picker Finder`: for checking the picker's layout.
            let arguments = CommandLine.arguments
            if let at = arguments.firstIndex(of: "--open-picker"), at + 1 < arguments.count, arguments[at + 1] == role {
                try? await Task.sleep(for: .seconds(2))
                open = true
            }
        }
    }

    /// The picker both apps share (`ModelChoicePicker`), under the job's name; its backup is in Settings.
    private var picker: some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 3) {
                Text(role).font(Palette.display(18))
                Text(detail).font(.system(size: 11)).foregroundStyle(Palette.muted).fixedSize(horizontal: false, vertical: true)
            }
            ModelChoicePicker(choice: $choice, setup: model.pickerSetup(for: job))
        }
        .padding(16)
        .frame(width: 420)
        .background(Palette.paper)
    }

    private func icon(_ cli: VisionCLI) -> String { cli == .codex ? "circle.hexagongrid" : "sparkle" }

    private var name: String {
        model.modelLists[choice.cli]?.models.first { $0.id == choice.model }?.name ?? (choice.model.isEmpty ? choice.cli.displayName : choice.model)
    }

    private func effortName(_ effort: CodexOptions.ReasoningEffort?) -> String {
        switch effort {
        case nil: "Auto"
        case .xhigh?: "X-High"
        case let value?: value.rawValue.capitalized
        }
    }
}

