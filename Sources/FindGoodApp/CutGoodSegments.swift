import SwiftUI
import CutGoodCore
import FindGoodKit

/// Gather's "From CutGood" list (docs/OVERLAY_PROGRESS.md): every segment of each production this Mac
/// hunts for, once, in queue order, from Good Junk's overview, with where it really is on this Mac
/// (`GatherProgress.statuses`): searching now, queued behind another, done… A segment's Find project on the
/// drive is folded into its row; only your own projects are listed apart.
struct CutGoodRailSection: View {
    @EnvironmentObject private var goodJunk: GoodJunkModel

    var body: some View {
        if let overview = goodJunk.overview, !overview.productions.isEmpty {
            let statuses = goodJunk.statuses
            VStack(alignment: .leading, spacing: 2) {
                Eyebrow("From CutGood").padding(.horizontal, 8).padding(.bottom, 2)
                ForEach(overview.productions) { production in
                    Text(production.title).font(.system(size: 12, weight: .semibold)).foregroundStyle(Palette.muted).lineLimit(1)
                        .padding(.horizontal, 8).padding(.top, 8).padding(.bottom, 2)
                    ForEach(production.segments) { segment in
                        CutGoodQueueRow(production: production, segment: segment, status: statuses[segment.segment_id])
                    }
                }
            }
            .padding(.bottom, 8)
        }
    }
}

struct CutGoodQueueRow: View {
    @EnvironmentObject private var model: ReviewModel
    @EnvironmentObject private var goodJunk: GoodJunkModel
    let production: GJHuntsOverview.Production
    let segment: GJOverlaySegment
    let status: GatherProgress.Status?

    var body: some View {
        let projectId = GoodJunkWorker.projectId(productionId: production.id, segmentId: segment.segment_id)
        let chosen = goodJunk.selectedSegment == segment.segment_id || (goodJunk.selectedSegment == nil && model.projectId == projectId)
        let kind = status?.kind ?? .notStarted
        Button {
            goodJunk.selectedSegment = segment.segment_id
        } label: {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(segment.title).font(.system(size: 13, weight: chosen ? .semibold : .regular)).lineLimit(1)
                    Spacer(minLength: 4)
                    StatusMark(kind: kind)
                }
                Text(status?.title ?? segment.queueLine())
                    .font(.system(size: 11, weight: kind == .searching ? .semibold : .regular))
                    .foregroundStyle(StatusMark.tint(kind)).lineLimit(1)
                if segment.counts.footage > 0, segment.counts.found > 0 || kind == .done {
                    HStack(spacing: 8) {
                        CutGoodBar(found: segment.counts.found, of: segment.counts.footage, tint: kind == .searching ? Palette.blue : Palette.ink.opacity(0.6))
                            .frame(height: 3)
                        Text("\(segment.counts.found)/\(segment.counts.footage)").font(Palette.mono(10)).foregroundStyle(Palette.muted)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 7).padding(.horizontal, 8)
            .background(RoundedRectangle(cornerRadius: 4).fill(chosen ? Palette.ink.opacity(0.06) : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help([status?.detail, segment.counts.footage > 0 ? "\(segment.counts.found) of \(segment.counts.footage) beats have options." : nil]
            .compactMap { $0 }.joined(separator: " "))
    }
}

/// A segment's state as a small mark: a spinner only when this Mac is searching it.
struct StatusMark: View {
    let kind: GatherProgress.Status.Kind

    var body: some View {
        switch kind {
        case .searching: ProgressView().controlSize(.mini)
        case .elsewhere: Image(systemName: "desktopcomputer").font(.system(size: 10)).foregroundStyle(Palette.blue)
        case .queued: Image(systemName: "clock").font(.system(size: 10)).foregroundStyle(Palette.muted)
        case .blocked: Image(systemName: "pause.circle").font(.system(size: 11)).foregroundStyle(Palette.danger)
        case .held: Image(systemName: "hourglass").font(.system(size: 10)).foregroundStyle(Palette.muted)
        case .paused: Image(systemName: "pause.circle").font(.system(size: 11)).foregroundStyle(Palette.muted)
        case .done: Image(systemName: "checkmark.circle.fill").font(.system(size: 11)).foregroundStyle(Palette.keep)
        case .unsent, .notStarted: EmptyView()
        }
    }

    static func tint(_ kind: GatherProgress.Status.Kind) -> Color {
        switch kind {
        case .searching, .elsewhere: Palette.blue
        case .blocked: Palette.danger
        case .queued, .held: Palette.ink
        default: Palette.muted
        }
    }
}

/// Footage beats with options, of all footage beats.
struct CutGoodBar: View {
    let found: Int
    let of: Int
    var tint = Palette.ink.opacity(0.75)
    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(Palette.rule)
                Capsule().fill(tint).frame(width: of > 0 ? proxy.size.width * CGFloat(min(found, of)) / CGFloat(of) : 0)
            }
        }
        .accessibilityLabel("\(found) of \(of)")
    }
}

/// One CutGood segment, whole: where it is, how far the search has got, and every beat with its state.
struct CutGoodSegmentView: View {
    @EnvironmentObject private var model: ReviewModel
    @EnvironmentObject private var goodJunk: GoodJunkModel
    let production: GJHuntsOverview.Production
    let segment: GJOverlaySegment
    @State private var open: Set<GatherProgress.Group> = Set(GatherProgress.Group.allCases).subtracting([.skipped])

    private var projectId: String { GoodJunkWorker.projectId(productionId: production.id, segmentId: segment.segment_id) }
    private var project: FindProject? { model.projects.first { $0.id == projectId } }
    private var status: GatherProgress.Status? { goodJunk.statuses[segment.segment_id] }
    private var searchingHere: Bool { status?.kind == .searching }
    private var allIds: [String] { (segment.beats ?? []).map(\.id) }
    /// The beats the web search here is on now, and its stage.
    private var now: (stage: GatherProgress.Stage, label: String?, ids: [String]) {
        let found = goodJunk.place
        return (found.stage, found.beats, found.beats.map { GatherProgress.beatIds($0, among: allIds) } ?? [])
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0, pinnedViews: []) {
                header.padding(Metrics.gutter)
                Rule()
                beatList
            }
        }
        .background(Palette.paper)
    }

    // MARK: Header

    private var header: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                Eyebrow("\(production.title) · from CutGood")
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text(segment.title).font(Palette.display(28)).lineLimit(1)
                    if let status {
                        HStack(spacing: 6) {
                            StatusMark(kind: status.kind)
                            Text(status.title).font(.system(size: 13, weight: .semibold)).foregroundStyle(StatusMark.tint(status.kind))
                        }
                    }
                    Spacer()
                    if project != nil {
                        Button { goodJunk.selectedSegment = nil; model.projectId = projectId } label: { Label("See the clips", systemImage: "film.stack") }
                            .buttonStyle(.pill(.quiet, compact: true))
                            .help("The clips found for each beat, to watch, keep or turn down")
                    }
                }
                if let status, status.kind != .searching { Text(status.detail).font(.system(size: 13)).foregroundStyle(Palette.muted) }
            }
            if searchingHere, let progress = goodJunk.progress { searchPanel(done: progress.done, total: progress.total) }
            numbers
        }
    }

    /// How far the search this Mac is running has got: the hunt's status in full (open from the start),
    /// with the beats it's on now.
    private func searchPanel(done: Int, total: Int) -> some View {
        let now = self.now
        let first = now.ids.first.flatMap { id in segment.beats?.first { $0.id == id } }
        return VStack(alignment: .leading, spacing: 10) {
            HuntPanelStatus(watch: goodJunk.huntWatch)
            if let label = now.label {
                (Text("Now: ").foregroundStyle(Palette.muted) + Text(label).font(Palette.mono(12)) + Text(first.map { " — \($0.see ?? $0.words ?? "")" } ?? ""))
                    .font(.system(size: 13)).lineLimit(1).help(now.stage.help)
            }
        }
        .padding(16)
        .background(RoundedRectangle(cornerRadius: Metrics.radius).fill(Palette.shelf))
        .overlay(RoundedRectangle(cornerRadius: Metrics.radius).stroke(Palette.rule))
    }

    /// The whole segment's numbers, in words.
    private var numbers: some View {
        let c = segment.counts
        let withOptions = (segment.beats ?? []).filter { $0.state == "has_options" || $0.state == "chosen" }.map(\.id)
        let sources = GatherProgress.sources(withOptions: withOptions, without: max(0, c.footage - c.found), project: project, own: searchingHere ? goodJunk.own : [:])
        let rest = GatherProgress.counts(segment).dropFirst(c.footage > 0 ? 1 : 0)
        return VStack(alignment: .leading, spacing: 5) {
            if c.footage > 0 {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text("\(c.found) of \(c.footage)").font(Palette.display(22))
                    Text("beats have options").font(.system(size: 14))
                }
                CutGoodBar(found: c.found, of: c.footage).frame(height: 4).frame(maxWidth: 520)
                if withOptions.count > 0 && (sources.own + sources.found + sources.web) > 0 {
                    Text(sources.words).font(.system(size: 13))
                        .help("Each beat counted once, by the first place it has options from: your own B-roll, then clips downloaded for earlier videos (the found library), then the web. A beat stops at two good options.")
                }
            }
            if !rest.isEmpty { Text(rest.joined(separator: " · ")).font(.system(size: 12)).foregroundStyle(Palette.muted) }
            if let review = GatherProgress.reviewLine(segment) {
                Text(review).font(.system(size: 12)).foregroundStyle(Palette.muted)
                    .help("Beats CutGood will ask you to look at: the best option isn't an exact match, it's a creator's clip, or nothing was found.")
            }
        }
    }

    // MARK: Beats

    private var beatList: some View {
        let groups = GatherProgress.groups(segment.beats ?? [], searched: searchingHere || status?.kind == .elsewhere, now: Set(now.ids))
        return ForEach(groups, id: \.group) { entry in
            let isOpen = open.contains(entry.group)
            Button {
                if isOpen { open.remove(entry.group) } else { open.insert(entry.group) }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "chevron.right").font(.system(size: 9, weight: .bold)).rotationEffect(.degrees(isOpen ? 90 : 0))
                        .foregroundStyle(Palette.muted)
                    Text(entry.group.title).font(.system(size: 13, weight: .semibold))
                    Text("\(entry.beats.count)").font(Palette.mono(11)).foregroundStyle(Palette.muted)
                    Spacer()
                }
                .padding(.horizontal, Metrics.gutter).padding(.top, 16).padding(.bottom, 8)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if isOpen {
                ForEach(entry.beats) { beat in
                    beatRow(beat, group: entry.group)
                    Rule().padding(.leading, Metrics.gutter)
                }
            }
        }
    }

    private func beatRow(_ beat: GJOverlayBeat, group: GatherProgress.Group) -> some View {
        let quiet = group == .skipped || group == .made
        let detail: String? = {
            if group == .options {
                let own = searchingHere ? goodJunk.own[beat.id] ?? 0 : 0
                // Where they came from, when this Mac knows it for all of them.
                let known = (project?.options(for: beat.id).count ?? 0) + own
                let from = known >= (beat.options ?? 0) ? GatherProgress.optionSources(beat.id, project: project, own: own) : nil
                let flags = (beat.flags ?? []).map(CutGoodQueue.flagWords)
                let parts = [from].compactMap { $0 } + flags
                return parts.isEmpty ? nil : parts.joined(separator: " · ")
            }
            return nil
        }()
        return HStack(alignment: .firstTextBaseline, spacing: 14) {
            Text(beat.id).font(Palette.mono(11)).foregroundStyle(Palette.muted).frame(width: 40, alignment: .leading)
            VStack(alignment: .leading, spacing: 3) {
                Text(beat.words ?? "").font(.system(size: 13)).lineLimit(2)
                if let see = beat.see, !see.isEmpty {
                    (Text("Should show  ").font(.system(size: 10, weight: .semibold)).foregroundStyle(Palette.muted.opacity(0.8))
                     + Text(see).font(.system(size: 12)).foregroundStyle(Palette.muted))
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            VStack(alignment: .trailing, spacing: 2) {
                HStack(spacing: 5) {
                    beatMark(group)
                    Text(GatherProgress.beatWords(beat, group: group)).font(.system(size: 12, weight: group == .now || group == .options ? .medium : .regular))
                        .foregroundStyle(group == .now ? Palette.blue : group == .nothing ? Palette.danger : Palette.ink)
                }
                if let detail { Text(detail).font(.system(size: 11)).foregroundStyle(Palette.muted).lineLimit(1) }
                if let hunting = huntWords(beat.id) { Text(hunting).font(.system(size: 11)).foregroundStyle(Palette.muted).lineLimit(2).multilineTextAlignment(.trailing) }
                if searchingHere { BeatLiveLine(beat: beat.id, watch: goodJunk.huntWatch, searchingSaid: group == .now) }
            }
            .frame(width: 260, alignment: .trailing)
        }
        .opacity(quiet ? 0.55 : 1)
        .padding(.horizontal, Metrics.gutter).padding(.vertical, 9)
        .background(group == .now ? Palette.blue.opacity(0.05) : .clear)
    }

    /// What the hunt here has for a beat: the readings it looks for and the options found so far
    /// ("Readings: literal, broader · 2 options so far: literal exact, broader close").
    private func huntWords(_ id: String) -> String? {
        guard let project, let beat = project.sheet?.beat(id) else { return nil }
        var parts: [String] = []
        let kinds = HuntReadings.kinds(beat)
        if !kinds.isEmpty { parts.append("Readings: " + kinds.map(\.rawValue).joined(separator: ", ")) }
        let options = project.options(for: id)
        if !options.isEmpty {
            let each = options.map { option in [option.candidate.label(option.match)?.rawValue, option.match.fit.rawValue].compactMap { $0 }.joined(separator: " ") }
            parts.append("\(options.count) option\(options.count == 1 ? "" : "s") so far: " + each.joined(separator: ", "))
        }
        if let own = project.quota?.ownReadings[id], !own.isEmpty {
            parts.append("Your B-roll: " + own.sorted { $0.key.rawValue < $1.key.rawValue }.map { "\($0.value) \($0.key.rawValue)" }.joined(separator: ", "))
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    @ViewBuilder private func beatMark(_ group: GatherProgress.Group) -> some View {
        switch group {
        case .now: ProgressView().controlSize(.mini)
        case .upNext, .waiting: Image(systemName: "clock").font(.system(size: 10)).foregroundStyle(Palette.muted)
        case .nothing: Image(systemName: "xmark.circle").font(.system(size: 11)).foregroundStyle(Palette.danger)
        case .options: Image(systemName: "checkmark.circle.fill").font(.system(size: 11)).foregroundStyle(Palette.keep)
        case .made: Image(systemName: "wand.and.stars").font(.system(size: 10)).foregroundStyle(Palette.muted)
        case .skipped: Image(systemName: "minus.circle").font(.system(size: 10)).foregroundStyle(Palette.muted)
        }
    }
}

/// The hunt being searched, in the segment's panel: its status open from the start, watching the live board on its own.
struct HuntPanelStatus: View {
    @EnvironmentObject private var goodJunk: GoodJunkModel
    @ObservedObject var watch: Watch<FindRun.Live?>

    var body: some View {
        ProcessStatusView(goodJunk.huntStatus(live: watch.value), log: goodJunk.log, startsOpen: true)
    }
}

/// A beat's part in the hunt this second ("searching · 1 downloading (34 MB) · 2 checks queued"), off
/// the live board: only these small lines redraw as downloads move, not the beat list.
struct BeatLiveLine: View {
    let beat: String
    @ObservedObject var watch: Watch<FindRun.Live?>
    /// The row says "Searching now" already: only the downloads and checks are added.
    var searchingSaid = false

    var body: some View {
        let words = watch.value?.beatWords(beat).map { searchingSaid ? $0.replacingOccurrences(of: "searching", with: "").trimmingCharacters(in: CharacterSet(charactersIn: " ·")) : $0 }
        if let words, !words.isEmpty {
            Text(words).font(.system(size: 11, weight: .medium)).foregroundStyle(Palette.blue).lineLimit(1)
        }
    }
}
