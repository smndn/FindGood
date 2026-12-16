import SwiftUI
import AVKit
import UniformTypeIdentifiers
import FindGoodKit
import CutGoodCore

// MARK: - Results

/// The footage grid, on the dark screen. Arrow keys move; in Review, K keeps, R rejects, U undoes.
struct ResultsGrid: View {
    @EnvironmentObject private var results: Results
    @FocusState private var focused: Bool

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 220), spacing: 14)], spacing: 18) {
                    ForEach(results.hits) { hit in
                        HitCard(hit: hit, selected: hit.id == results.selection)
                            .id(hit.id)
                            .onTapGesture { results.selection = hit.id; focused = true }
                    }
                }
                .padding(18)
            }
            .onChange(of: results.selection) { _, id in if let id { withAnimation(.easeOut(duration: 0.15)) { proxy.scrollTo(id) } } }
        }
        .background(Palette.screen)
        .environment(\.colorScheme, .dark)
        // Keys belong to the grid only, so typing in the search field is never a keep or reject.
        .focusable()
        .focusEffectDisabled()
        .focused($focused)
        .onKeyPress(.rightArrow) { results.move(1); return .handled }
        .onKeyPress(.leftArrow) { results.move(-1); return .handled }
        .onKeyPress(.downArrow) { results.move(1); return .handled }
        .onKeyPress(.upArrow) { results.move(-1); return .handled }
        // Edit › Paste on the Memes tab: the link on the clipboard is saved into Memes.
        .onPasteCommand(of: [UTType.url, .plainText], validator: { providers in
            results.surface == .search && results.scope == .memes ? providers : nil
        }) { _ in results.app?.pasteLink() }
        .onKeyPress(characters: .init(charactersIn: "kKrRxXuU")) { press in
            guard results.surface == .review else { return .ignored }
            switch press.characters.lowercased() {
            case "k": results.decide(.keep)
            case "r", "x": results.decide(.reject)
            default: results.decide(nil, advance: false)
            }
            return .handled
        }
        .onAppear { if results.surface == .review { focused = true } }
    }
}

/// One result: the picture and one line. Hovering skims through the clip (or the shot).
struct HitCard: View {
    @EnvironmentObject private var results: Results
    let hit: SearchHit
    let selected: Bool
    /// 0…1 across the thumbnail while the pointer is over it.
    @State private var skim: Double?

    var body: some View {
        let record = hit.record, c = record.classification
        VStack(alignment: .leading, spacing: 8) {
            thumbnail
                .clipShape(RoundedRectangle(cornerRadius: 4))
                .opacity(record.review?.decision == .reject && results.surface == .review ? 0.35 : 1)
                .overlay(alignment: .bottomLeading) {
                    Text(length).font(Palette.mono(10)).foregroundStyle(.white)
                        .padding(.horizontal, 5).frame(height: 17).background(RoundedRectangle(cornerRadius: 3).fill(.black.opacity(0.6)))
                        .padding(6)
                }
                .overlay(alignment: .topTrailing) {
                    HStack(spacing: 4) {
                        if hit.quote != nil { badge("quote.bubble.fill") }
                        if hit.shot?.hero ?? c?.hero ?? false { badge("star.fill") }
                        if results.surface == .review { DecisionBadge(record: record) }
                    }
                    .padding(6)
                }
                .overlay(alignment: .bottom) { skimBar }
                .overlay { GeometryReader { geometry in Color.clear.contentShape(Rectangle()).onContinuousHover { phase in
                    switch phase {
                    case .active(let point): skim = max(0, min(1, point.x / max(1, geometry.size.width)))
                    case .ended: skim = nil
                    }
                } } }
            Text(hit.quote.map { "“\($0.text)”" } ?? hit.shot?.description ?? c?.description ?? record.origin?.title ?? record.source.filename)
                .font(.system(size: 12)).foregroundStyle(Palette.onScreen.opacity(0.9)).lineLimit(2)
                .frame(maxWidth: .infinity, minHeight: 30, alignment: .topLeading)
            ShowInFinderButton(record: record)
                .font(.system(size: 11)).foregroundStyle(Palette.onScreen.opacity(0.8))
        }
        .padding(7)
        .background(RoundedRectangle(cornerRadius: Metrics.radius).fill(selected ? Palette.blue.opacity(0.25) : Color.clear))
        .overlay(RoundedRectangle(cornerRadius: Metrics.radius).stroke(selected ? Palette.blue : .clear, lineWidth: 2))
        .contentShape(Rectangle())
    }

    /// How long the shot (or the quote, or the clip) runs.
    private var length: String {
        if hit.record.media?.durationSeconds == 0 { return "Still" }
        if let quote = hit.quote { return Format.length(quote.start) }
        if let shot = hit.shot { return Format.length(shot.end - shot.start) }
        return Format.length(hit.record.media?.durationSeconds ?? 0)
    }

    private func badge(_ symbol: String) -> some View {
        Image(systemName: symbol).font(.system(size: 9)).foregroundStyle(.white)
            .frame(width: 18, height: 18).background(Circle().fill(.black.opacity(0.55)))
    }

    /// The sheet frames the card skims across: the shot's own, else the whole clip's.
    private var skimFrames: [Int] {
        guard let times = hit.record.sheet?.timesSeconds, !times.isEmpty else { return [] }
        if let span = hit.shot.map({ ($0.start, $0.end) }) ?? hit.quote.map({ ($0.start, $0.end) }) {
            let inside = times.indices.filter { times[$0] >= span.0 - 0.5 && times[$0] <= span.1 + 0.5 }
            if inside.count > 1 { return inside }
        }
        return Array(times.indices)
    }

    /// The frame under the pointer while skimming, else the shot's (or quote's, or clip's) middle.
    private var thumbnail: some View {
        let record = hit.record, frames = skimFrames
        let resting = hit.quote.flatMap { ReviewModel.frameIndex(record, at: $0.start) }
            ?? hit.shot.flatMap { ReviewModel.frameIndex(record, at: ($0.start + $0.end) / 2) }
            ?? (record.sheet?.timesSeconds.count ?? 0) / 2
        let index = skim.flatMap { skim in frames.isEmpty ? nil : frames[min(frames.count - 1, Int(skim * Double(frames.count)))] } ?? resting
        return SheetFrame(record: record, index: index)
    }

    @ViewBuilder private var skimBar: some View {
        if let skim {
            GeometryReader { geometry in
                Rectangle().fill(Palette.blue).frame(width: 2).offset(x: skim * (geometry.size.width - 2))
            }
            .frame(height: 3)
            .allowsHitTesting(false)
        }
    }
}

/// Check which companions are here only when Finder is requested.
@MainActor private func revealCapture(_ record: ClipRecord, at url: URL) async {
    let files = await Task.detached(priority: .userInitiated) {
        record.filesToReveal(at: url)
    }.value
    NSWorkspace.shared.activateFileViewerSelecting(files)
}

/// Resolve the whole media file when requested, without waking drives for every visible card.
struct ShowInFinderButton: View {
    @EnvironmentObject private var model: ReviewModel
    let record: ClipRecord?
    @State private var locating = false
    @State private var unavailable = false

    var body: some View {
        Button {
            guard let record else { return }
            locating = true
            Task {
                let url = await model.locateMedia(record)
                locating = false
                if let url {
                    await revealCapture(record, at: url)
                } else {
                    unavailable = true
                }
            }
        } label: {
            Label("Show in Finder", systemImage: "folder")
        }
        .buttonStyle(.plain)
        .disabled(record == nil || locating)
        .help(record == nil ? "This file hasn't been downloaded yet" : "Select the whole file in Finder")
        .alert("File unavailable", isPresented: $unavailable) {
            Button("OK", role: .cancel) { }
        } message: {
            Text("Connect the drive holding this file and try again. The file may have been moved or deleted.")
        }
    }
}

/// A keep or reject, in Review.
struct DecisionBadge: View {
    let record: ClipRecord

    var body: some View {
        if let decision = record.review?.decision {
            Image(systemName: decision == .keep ? "checkmark" : "xmark")
                .font(.system(size: 9, weight: .bold)).foregroundStyle(.white)
                .frame(width: 18, height: 18)
                .background(Circle().fill(decision == .keep ? Palette.keep : Palette.danger))
        } else if record.library != nil {
            Image(systemName: "externaldrive.fill").font(.system(size: 9)).foregroundStyle(.white)
                .frame(width: 18, height: 18).background(Circle().fill(.black.opacity(0.55)))
                .help("On the drive")
        }
    }
}

// MARK: - Detail

/// The chosen clip: the picture, what it shows, and its shots. Everything technical is one
/// click away, behind ⓘ.
struct ClipDetail: View {
    @EnvironmentObject private var model: ReviewModel
    @EnvironmentObject private var results: Results
    let record: ClipRecord
    let shot: ClipRecord.ShotSpan?
    var quote: ClipTranscript.Segment? = nil
    /// Where to start playing, when a link asked (Open in FindGood from CutGood).
    var startAt: Double? = nil
    @State private var player: AVPlayer?
    @State private var media: URL?
    @AppStorage("detail.more") private var showingMore = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                picture
                if results.surface == .review { decisionButtons }
                if results.surface == .review, let why = record.skipped, record.classification == nil {
                    HStack {
                        Label(why, systemImage: "speaker.wave.2").font(.system(size: 12)).foregroundStyle(Palette.muted)
                        Spacer()
                        Button("Classify anyway") { model.classifyAnyway(record) }.buttonStyle(.pill(.quiet, compact: true)).disabled(model.job != nil)
                    }
                }
                VStack(alignment: .leading, spacing: 6) {
                    Text(record.classification?.description ?? record.origin?.title ?? record.source.filename)
                        .font(Palette.display(18)).fixedSize(horizontal: false, vertical: true)
                    HStack(alignment: .firstTextBaseline) {
                        Text(summaryLine).font(.system(size: 12)).foregroundStyle(Palette.muted)
                        Spacer(minLength: 8)
                        buttons
                    }
                }
                if let origin = record.origin { originSection(origin) }
                if let quote { quoteSection(quote) }
                VaultClipWhere(record: record, section: shot.map { min($0.start, $0.end)...max($0.start, $0.end) })
                if record.classification != nil || ExtrasShots.has(record, root: model.home(record)?.root) { shots }
                if showingMore { more }
            }
            .padding(20)
        }
        .background(Palette.paper)
        // Finding the file touches the drive, so it happens off the main thread.
        .task {
            guard let url = await model.locateMedia(record), !Task.isCancelled else { return }
            media = url
            // A still shows as its picture, not in a player.
            guard (record.media?.durationSeconds ?? 0) > 0 else { return }
            let player: AVPlayer
            if record.is360 {
                let playback = await Task.detached(priority: .userInitiated) { record.playbackURL(at: url) }.value
                guard let playback, !Task.isCancelled else { return }
                player = AVPlayer(playerItem: AVPlayerItem(asset: Capture360.asset(playback)))
            } else {
                player = AVPlayer(url: url)
            }
            player.isMuted = true
            let start = startAt ?? quote?.start ?? shot?.start ?? ClipSearch.shots(record, root: model.home(record)?.root).first?.start ?? 0
            await player.seek(to: CMTime(seconds: start, preferredTimescale: 600))
            guard !Task.isCancelled else { player.pause(); return }
            self.player = player
        }
        .onDisappear { player?.pause() }
    }

    /// Airline · aircraft · place · day · camera: the few facts worth seeing at a glance.
    private var summaryLine: String {
        let facets = record.classification?.facets ?? [:]
        let place = record.places.first.map { [$0.airport, $0.city].compactMap { $0 }.joined(separator: " · ") }
        let parts: [String?] = [facets["airlines"]?.first, facets["aircraft"]?.first, place, record.facts?.day.map(Format.day), record.facts?.camera]
        return parts.compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "  ·  ")
    }

    @ViewBuilder private var picture: some View {
        if let player {
            PlayerView(player: player).aspectRatio(aspect, contentMode: .fit).frame(maxHeight: 340)
                .background(Palette.screen)
                .clipShape(RoundedRectangle(cornerRadius: Metrics.radius))
        } else {
            ZStack {
                SheetFrame(record: record, index: (record.sheet?.timesSeconds.count ?? 0) / 2, fill: false)
                if model.drives.broll == false && record.origin == nil || model.drives.overlay == false && record.origin != nil {
                    Text("The drive holding this clip isn't connected.")
                        .font(.system(size: 12, weight: .medium)).foregroundStyle(Palette.onScreen)
                        .padding(.horizontal, 10).padding(.vertical, 6).background(Capsule().fill(.black.opacity(0.6)))
                }
            }
            .frame(maxWidth: .infinity).aspectRatio(16 / 9, contentMode: .fit)
            .background(Palette.screen)
            .clipShape(RoundedRectangle(cornerRadius: Metrics.radius))
        }
    }

    private var aspect: CGFloat {
        guard let media = record.media, media.height > 0 else { return 16 / 9 }
        return CGFloat(media.width) / CGFloat(media.height)
    }

    private var decisionButtons: some View {
        HStack(spacing: 8) {
            Button { results.decide(.keep) } label: { Label("Keep", systemImage: "checkmark") }.buttonStyle(.pill(.ink, compact: true))
            Button { results.decide(.reject) } label: { Label("Reject", systemImage: "xmark") }.buttonStyle(.pill(.quiet, compact: true))
            if record.review != nil { Button("Undo") { results.decide(nil, advance: false) }.buttonStyle(.pill(.quiet, compact: true)) }
            Spacer()
        }
    }

    /// Show in Finder, and the details toggle.
    private var buttons: some View {
        HStack(spacing: 4) {
            if let url = media {
                Button { Task { await revealCapture(record, at: url) } } label: { Label("Show in Finder", systemImage: "folder") }
                    .help("Show in Finder")
            }
            Button { withAnimation(Metrics.move) { showingMore.toggle() } } label: {
                Image(systemName: showingMore ? "info.circle.fill" : "info.circle")
            }
            .help(showingMore ? "Hide the details" : "Show the details: tier, facts, sounds, file")
        }
        .buttonStyle(.plain)
        .font(.system(size: 14))
        .foregroundStyle(Palette.muted)
    }

    private func originSection(_ origin: ClipRecord.Origin) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text([origin.publisher, origin.channel, origin.published].compactMap { $0 }.joined(separator: " · "))
                .font(.system(size: 12, weight: .medium))
            if let url = URL(string: origin.url) { Link(origin.url, destination: url).font(.system(size: 12)).lineLimit(1).truncationMode(.middle) }
            if let credit = origin.credit { Text("Credit: \(credit)").font(.system(size: 12)) }
        }
    }

    private func quoteSection(_ quote: ClipTranscript.Segment) -> some View {
        Button { play(from: quote.start) } label: {
            Text("“\(quote.text)”").font(Palette.displayItalic(16)).multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
        }
        .buttonStyle(.plain)
    }

    /// The clip's shots, a click plays from one. An Extras recording's are the clips CutGood marked in it, each
    /// with its words (`ExtrasShots`): there can be hundreds, so they're drawn as they scroll into view.
    private var shots: some View {
        let root = model.home(record)?.root
        let shots = ClipSearch.shots(record, root: root)
        let extras = ExtrasShots.has(record, root: root)
        return LazyVStack(alignment: .leading, spacing: 4) {
            if shots.count > 1 || extras {
                Eyebrow(extras ? "\(shots.count) \(shots.count == 1 ? "clip" : "clips") marked by CutGood" : "\(shots.count) shots").padding(.bottom, 2)
            }
            ForEach(Array(shots.enumerated()), id: \.offset) { _, span in
                Button { play(from: span.start) } label: {
                    HStack(alignment: .top, spacing: 10) {
                        if record.sheet != nil {
                            SheetFrame(record: record, index: ReviewModel.frameIndex(record, at: (span.start + span.end) / 2) ?? 0)
                                .frame(width: 80, height: 45).clipShape(RoundedRectangle(cornerRadius: 3))
                        }
                        VStack(alignment: .leading, spacing: 2) {
                            Text(Format.length(span.start)).font(Palette.mono(10)).foregroundStyle(Palette.muted)
                            Text(span.description).font(.system(size: 12)).multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(5)
                    .background(RoundedRectangle(cornerRadius: Metrics.radius).fill(span == shot ? Palette.blue.opacity(0.1) : .clear))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func play(from seconds: Double) {
        player?.seek(to: CMTime(seconds: seconds, preferredTimescale: 600))
        player?.play()
    }

    /// Everything else, for when it matters: how FindGood judged the clip, every filter it's under,
    /// what the Mac worked out, what was said, and the file.
    private var more: some View {
        VStack(alignment: .leading, spacing: 14) {
            Rule()
            if let c = record.classification {
                VStack(alignment: .leading, spacing: 4) {
                    Text("\(c.tier.title) · \(Format.value(c.kind.rawValue, facet: "kind"))" + (c.hero ? " · hero" : "") + " · quality \(c.quality)/5")
                        .font(.system(size: 12, weight: .semibold))
                    if !c.reason.isEmpty { Text(c.reason).font(.system(size: 12)).foregroundStyle(Palette.muted).fixedSize(horizontal: false, vertical: true) }
                }
                table(facetLines(c))
            }
            table(factLines)
            if let transcript = record.transcript, !transcript.segments.isEmpty {
                VStack(alignment: .leading, spacing: 3) {
                    Eyebrow("What was said")
                    ForEach(Array(transcript.segments.enumerated()), id: \.offset) { _, segment in
                        Button { play(from: segment.start) } label: {
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                Text(Format.length(segment.start)).font(Palette.mono(10)).foregroundStyle(Palette.muted).frame(width: 48, alignment: .leading)
                                Text(segment.text).font(.system(size: 12)).multilineTextAlignment(.leading)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            file
        }
    }

    private func facetLines(_ c: ClipRecord.Classification) -> [(String, String)] {
        let brief = record.origin == nil ? model.brief : model.overlayBrief
        return brief.facets.compactMap { facet -> (String, String)? in
            let values = c.facets[facet.key] ?? []
            return values.isEmpty ? nil : (facet.title, values.map { Format.value($0, facet: facet.key) }.joined(separator: ", "))
        }
    }

    /// What the Mac worked out, one labelled line each; empty ones left out.
    private var factLines: [(String, String)] {
        let f = record.facts
        var lines: [(String, String)] = []
        func add(_ title: String, _ value: String?) { if let value, !value.isEmpty { lines.append((title, value)) } }
        add("Place", record.places.map { [$0.airport, $0.city, $0.countryName].compactMap { $0 }.joined(separator: ", ") }.joined(separator: "\n"))
        add("Camera", f?.camera)
        let time: String? = record.media?.recordedLocal.map { String($0.dropFirst(11).prefix(5)) }
        add("When", [f?.day, time].compactMap { $0 }.joined(separator: " "))
        if let sun = f?.sun { add("Sun", String(format: "%.0f° · %@", sun.elevation, sun.light)) }
        if let c = record.classification { add("Light", [c.light, c.weather, c.mood].compactMap { $0 }.joined(separator: " · ")) }
        if let speech = f?.speech {
            add("Voice", String(format: "%.0f%% of the clip", speech.share * 100))
            add("Sounds", speech.sounds.joined(separator: ", "))
        }
        if let issues = record.classification?.issues, !issues.isEmpty { add("Issues", issues.joined(separator: ", ")) }
        return lines
    }

    private func table(_ rows: [(String, String)]) -> some View {
        Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 5) {
            ForEach(rows, id: \.0) { title, value in
                GridRow {
                    Text(title.uppercased()).font(Palette.mono(9)).tracking(1).foregroundStyle(Palette.muted)
                    Text(value).font(.system(size: 12)).textSelection(.enabled)
                }
            }
        }
    }

    private var file: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(record.source.relativePath).font(Palette.mono(10)).textSelection(.enabled)
            if let media = record.media {
                Text("\(media.width)×\(media.height)" + (media.fps.map { String(format: " · %.0f fps", $0) } ?? "")
                     + " · \(Format.length(media.durationSeconds)) · \(Format.size(record.source.byteSize))")
            }
            if let c = record.classification {
                Text("\(c.model) \(c.effort ?? "") · \(c.promptVersion ?? "findgood.classify.v1")" + (c.tokens.map { " · \($0) tokens" } ?? ""))
            }
            if let origin = record.origin {
                Text("Fetched \(origin.fetched.formatted(date: .abbreviated, time: .omitted))" + (origin.project.map { " for \($0)" } ?? "")
                     + (origin.sourceKind.map { " · \($0)" } ?? ""))
            }
        }
        .font(.system(size: 11)).foregroundStyle(Palette.muted)
    }
}

/// One frame of a clip's contact sheet, 16:9. Shows at once when it's in memory; otherwise it's
/// read in the background, keeping the last frame up meanwhile so skimming never flashes.
struct SheetFrame: View {
    @EnvironmentObject private var model: ReviewModel
    let record: ClipRecord
    let index: Int
    var fill = true
    @State private var loaded: NSImage?
    @State private var loadedKey: String?

    var body: some View {
        let key = model.frameKey(record)
        let image = model.cachedFrame(record, index: index) ?? (loadedKey == key ? loaded : nil)
        Color.black.aspectRatio(16 / 9, contentMode: .fit)
            .overlay {
                if record.is360, record.sheet == nil, let problem = record.problem {
                    Text(problem).font(.system(size: 12)).foregroundStyle(Palette.onScreen)
                } else if let image {
                    Image(nsImage: image).resizable().aspectRatio(contentMode: fill ? .fill : .fit)
                } else if record.sheet == nil {
                    Image(systemName: "film").foregroundStyle(Palette.onScreen.opacity(0.3))
                }
            }
            .clipped()
            .task(id: "\(key)@\(index)") {
                if loadedKey != key { loaded = nil; loadedKey = key }
                guard model.cachedFrame(record, index: index) == nil, let image = await model.loadFrame(record, index: index) else { return }
                guard !Task.isCancelled else { return }
                loaded = image
            }
    }
}
