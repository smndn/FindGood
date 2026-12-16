import SwiftUI
import AppKit
import FindGoodKit

/// The Music tab (⌘4): the music CutGood made, newest first, found by how it sounds. Filters on the left, the tracks
/// on paper (there's no picture to show), and the chosen track's whole story on the right. One track plays at a time.
struct MusicTab: View {
    @EnvironmentObject private var model: ReviewModel
    @EnvironmentObject private var music: MusicShelf

    var body: some View {
        Group {
            if let library = music.library, music.connected, music.info?.kind == .music, music.tracks?.isEmpty == true {
                EmptyState(title: "No music yet",
                           detail: "Every track CutGood makes is filed in \(music.info?.name ?? library.root.lastPathComponent), with what it sounds like and the videos that used it, ready to find again.",
                           action: ("Show in Finder", { NSWorkspace.shared.activateFileViewerSelecting([library.root]) }))
            } else if let library = music.library, music.connected, music.info?.kind == .music {
                HStack(spacing: 0) {
                    MusicRail().frame(width: 230)
                    Rule(vertical: true)
                    VStack(spacing: 0) {
                        MusicSearchBar()
                        Rule()
                        tracks(library)
                    }
                    .frame(minWidth: 520)
                    Rule(vertical: true)
                    Group {
                        if let track = music.selectedTrack {
                            MusicDetail(record: track).id(track.id)
                        } else {
                            EmptyState(title: "Nothing chosen", detail: "Pick a track to see it here.")
                        }
                    }
                    .frame(width: 390)
                }
            } else {
                missing
            }
        }
        .background(Palette.paper)
        .onDisappear { music.player.pause() }
    }

    @ViewBuilder private func tracks(_ library: Library) -> some View {
        if music.tracks == nil {
            Palette.paper
        } else if music.shown.isEmpty {
            EmptyState(title: "Nothing matches", detail: "Try fewer words, or take a filter off.", action: ("Clear the search", { music.clearSearch() }))
        } else {
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(music.shown, id: \.id) { record in
                        MusicRow(record: record, file: MusicTracks.fileURL(record, in: library), selected: record.id == music.selection, player: music.player)
                            .onTapGesture { music.selection = record.id }
                        Rule()
                    }
                }
            }
        }
    }

    /// No Music library yet, or its drive isn't here: said plainly, with what to do.
    @ViewBuilder private var missing: some View {
        if let library = music.library, !music.connected {
            EmptyState(title: "The Music drive isn't connected",
                       detail: "Connect the drive holding \(music.info?.name ?? library.root.lastPathComponent) (\(library.root.path)) to hear its tracks.",
                       action: ("Choose another folder…", { model.choose(.music) }))
        } else if let library = music.library, music.info?.kind != .music {
            EmptyState(title: "\(library.root.lastPathComponent) isn't a Music library",
                       detail: "Choose the Music library CutGood files its tracks in.", action: ("Choose a folder…", { model.choose(.music) }))
        } else if music.besideOverlay != nil {
            EmptyState(title: "No Music library yet",
                       detail: "CutGood makes one beside the Overlay library the first time it files a track. You can make it now, or choose a folder.",
                       action: ("Make the Music library", {
                           do { try music.makeBesideOverlay() } catch { model.alert = error.localizedDescription }
                       }))
        } else {
            EmptyState(title: "No Music library yet",
                       detail: "CutGood files the music it makes in a Music library beside the Overlay library. Choose the Overlay library first, or a folder for the music.",
                       action: ("Choose a folder…", { model.choose(.music) }))
        }
    }
}

/// The words, and how many tracks they leave.
struct MusicSearchBar: View {
    @EnvironmentObject private var music: MusicShelf
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").font(.system(size: 15, weight: .medium)).foregroundStyle(Palette.muted)
                TextField("Playful pizzicato, calm piano, made for Qantas…", text: $music.query.text)
                    .textFieldStyle(.plain).font(.system(size: 17))
                    .focused($focused)
                if !music.query.text.isEmpty {
                    Button { music.query.text = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(Palette.muted) }
                        .buttonStyle(.plain).help("Clear the words")
                }
            }
            .padding(.horizontal, 14).frame(height: 42)
            .background(RoundedRectangle(cornerRadius: 21).fill(Color.white.opacity(0.7)))
            .overlay(RoundedRectangle(cornerRadius: 21).stroke(focused ? Palette.blue : Palette.ink.opacity(0.2), lineWidth: focused ? 1.5 : 1))
            .onAppear { focused = true }
            HStack(spacing: 14) {
                Text("Words match what it sounds like, the vibe and prompt, and the videos.").font(.system(size: 12)).foregroundStyle(Palette.muted)
                Spacer()
                Text(countLabel).font(Palette.mono(11)).foregroundStyle(Palette.muted)
                if !music.query.isEmpty { Button("Clear") { music.clearSearch() }.buttonStyle(.pill(.quiet, compact: true)) }
            }
        }
        .padding(.horizontal, 18).padding(.vertical, 14)
    }

    private var countLabel: String {
        let shown = music.shown.count, all = music.tracks?.count ?? 0
        let tracks = all == 1 ? "track" : "tracks"
        return shown == all ? "\(Format.count(all)) \(tracks)" : "\(Format.count(shown)) of \(Format.count(all)) \(tracks)"
    }
}

/// The library, what the take-in is doing, and the two filters: used or not, and who made it.
struct MusicRail: View {
    @EnvironmentObject private var model: ReviewModel
    @EnvironmentObject private var music: MusicShelf

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                VStack(alignment: .leading, spacing: 6) {
                    Eyebrow("Library")
                    Menu {
                        if let library = music.library {
                            Text(library.root.path)
                            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([library.root]) }
                            Button("Look again") { music.reload() }
                            Divider()
                        }
                        Button("Choose another folder…") { model.choose(.music) }
                    } label: {
                        HStack(spacing: 7) {
                            Circle().fill(Palette.keep).frame(width: 7, height: 7)
                            Text(music.info?.name ?? music.library?.root.lastPathComponent ?? "Music").font(.system(size: 13, weight: .semibold))
                            Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold)).foregroundStyle(Palette.muted)
                        }
                    }
                    .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                    .help(music.library?.root.path ?? "")
                    if let status = music.status {
                        HStack(spacing: 6) {
                            if !status.hasPrefix("Couldn't") { ProgressView().controlSize(.mini) }
                            Text(status).font(.system(size: 11)).foregroundStyle(Palette.muted).lineLimit(3)
                        }
                    }
                }
                VStack(alignment: .leading, spacing: 1) {
                    Eyebrow("Used").padding(.bottom, 4)
                    row("All", count: music.useCounts[.any] ?? 0, on: music.query.use == .any) { music.query.use = .any }
                    row("Used in a video", count: music.useCounts[.used] ?? 0, on: music.query.use == .used) { music.query.use = .used }
                        .help("Sent to Final Cut in a video, as CutGood marked it")
                    row("Not used yet", count: music.useCounts[.unused] ?? 0, on: music.query.use == .unused) { music.query.use = .unused }
                }
                if !music.makers.isEmpty {
                    VStack(alignment: .leading, spacing: 1) {
                        Eyebrow("Made with").padding(.bottom, 4)
                        row("Any", count: music.makers.reduce(0) { $0 + $1.count }, on: music.query.maker == nil) { music.query.maker = nil }
                        ForEach(music.makers, id: \.name) { maker in
                            row(maker.name, count: maker.count, on: music.query.maker == maker.name) {
                                music.query.maker = music.query.maker == maker.name ? nil : maker.name
                            }
                        }
                    }
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Palette.shelf)
    }

    /// One choice, with a round mark: a filter has one value at a time.
    private func row(_ title: String, count: Int, on: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Circle().fill(on ? Palette.blue : Color.clear).frame(width: 12, height: 12)
                    .overlay(Circle().stroke(on ? Palette.blue : Palette.muted.opacity(0.45)))
                    .overlay { if on { Circle().fill(.white).frame(width: 4, height: 4) } }
                Text(title).font(.system(size: 12, weight: on ? .semibold : .regular)).lineLimit(1)
                Spacer()
                Text(Format.count(count)).font(Palette.mono(10)).foregroundStyle(Palette.muted)
            }
            .padding(.vertical, 3)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// One track: play, what it sounds like, its mood and instruments, tempo, length and maker, what it was made for and
/// where it was used. Drag it out as its file, into Final Cut or CutGood.
struct MusicRow: View {
    let record: ClipRecord
    let file: URL?
    let selected: Bool
    /// The tab's one player: a row redraws when the track playing changes, not as it plays.
    @ObservedObject var player: MusicPlayer

    var body: some View {
        let track = record.music
        HStack(alignment: .top, spacing: 14) {
            MusicPlayButton(record: record, file: file, size: 34)
            VStack(alignment: .leading, spacing: 7) {
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    MusicHeadline(record: record, size: 14)
                    Spacer(minLength: 8)
                    Text(MusicWords.facts(record)).font(Palette.mono(11)).foregroundStyle(Palette.muted).fixedSize()
                }
                MusicTags(record: record, limit: 7)
                HStack(spacing: 10) {
                    if let made = MusicWords.madeFor(track?.madeFor) {
                        Text("Made for \(made)").font(.system(size: 12)).foregroundStyle(Palette.muted).lineLimit(1)
                    }
                    Spacer(minLength: 8)
                    MusicUsedBadge(record: record)
                }
                if player.current == record.id { MusicScrubBar(clock: player.clock, length: record.media?.durationSeconds).padding(.top, 2) }
            }
        }
        .padding(.horizontal, 18).padding(.vertical, 13)
        .background(selected ? Palette.blue.opacity(0.07) : Color.clear)
        .overlay(alignment: .leading) { if selected { Rectangle().fill(Palette.blue).frame(width: 3) } }
        .contentShape(Rectangle())
        .onDrag { file.flatMap { NSItemProvider(contentsOf: $0) } ?? NSItemProvider() }
        .help("Drag into Final Cut or CutGood")
    }
}

/// Play/pause for one track: stops whichever other track was playing.
struct MusicPlayButton: View {
    @EnvironmentObject private var music: MusicShelf
    let record: ClipRecord
    let file: URL?
    var size: CGFloat = 34

    var body: some View {
        MusicPlayButtonBody(player: music.player, record: record, file: file, size: size)
    }
}

private struct MusicPlayButtonBody: View {
    @ObservedObject var player: MusicPlayer
    let record: ClipRecord
    let file: URL?
    let size: CGFloat

    var body: some View {
        let playing = player.isPlaying(record.id)
        Button {
            if let file { player.toggle(record.id, file: file) }
        } label: {
            Image(systemName: playing ? "pause.fill" : "play.fill")
                .font(.system(size: size * 0.33, weight: .bold))
                .offset(x: playing ? 0 : size * 0.03)
                .foregroundStyle(playing ? Palette.paper : Palette.ink)
                .frame(width: size, height: size)
                .background(Circle().fill(playing ? Palette.ink : Color.white.opacity(0.7)))
                .overlay(Circle().stroke(Palette.ink.opacity(playing ? 0 : 0.25)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(file == nil)
        .help(playing ? "Pause" : "Play")
        .accessibilityLabel(playing ? "Pause" : "Play")
    }
}

/// The playing track's place in it: drag along the bar to move, with the time and length beside.
struct MusicScrubBar: View {
    @ObservedObject var clock: PlayerClock
    /// The track's length as recorded, until the player knows it.
    var length: Double?
    @State private var scrub: Double?

    private var duration: Double { clock.duration > 0 ? clock.duration : length ?? 0 }

    var body: some View {
        HStack(spacing: 10) {
            GeometryReader { proxy in
                let share = duration > 0 ? min(1, max(0, (scrub ?? clock.time) / duration)) : 0
                ZStack(alignment: .leading) {
                    Capsule().fill(Palette.ink.opacity(0.12)).frame(height: 4)
                    Capsule().fill(Palette.blue).frame(width: max(4, proxy.size.width * share), height: 4)
                    Circle().fill(Palette.blue).frame(width: 10, height: 10).offset(x: max(0, proxy.size.width * share - 5))
                }
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        guard clock.duration > 0 else { return }
                        let seconds = min(1, max(0, value.location.x / max(1, proxy.size.width))) * clock.duration
                        scrub = seconds
                        clock.seek(seconds)
                    }
                    .onEnded { _ in scrub = nil })
            }
            .frame(height: 14)
            Text("\(PlayerView.clock(scrub ?? clock.time)) / \(PlayerView.clock(duration))")
                .font(Palette.mono(10)).foregroundStyle(Palette.muted).fixedSize()
        }
        .help("Drag to move through the track")
    }
}

/// What a track sounds like, as heard; else the vibe it was asked for (in italics, marked as not heard); else its file.
struct MusicHeadline: View {
    let record: ClipRecord
    var size: CGFloat = 14
    var lines = 2
    /// "not heard yet" after a vibe (the detail says it in a sentence instead).
    var marked = true

    var body: some View {
        if let heard = record.music?.heard?.description, !heard.isEmpty {
            Text(heard).font(.system(size: size, weight: .medium)).lineLimit(lines).fixedSize(horizontal: false, vertical: true)
        } else if let vibe = record.music?.vibe, !vibe.isEmpty {
            (Text(vibe.prefix(1).uppercased() + vibe.dropFirst()).font(Palette.displayItalic(size + 3))
             + Text(marked ? "   not heard yet" : "").font(Palette.mono(size - 4)).foregroundColor(Palette.muted))
                .lineLimit(lines)
                .help("Not listened to yet: these are the words it was asked for")
        } else {
            Text((record.source.filename as NSString).deletingPathExtension).font(Palette.displayItalic(size + 3)).foregroundStyle(Palette.muted)
                .lineLimit(lines)
                .help("Put here by hand: nothing is known about how it sounds")
        }
    }
}

/// Mood (tinted) then instruments, wrapping.
struct MusicTags: View {
    let record: ClipRecord
    var limit = 99

    var body: some View {
        let heard = record.music?.heard
        let moods = heard?.mood ?? [], instruments = heard?.instruments ?? []
        if !moods.isEmpty || !instruments.isEmpty {
            FlowLayout(spacing: 5) {
                ForEach(Array(moods.prefix(limit).enumerated()), id: \.offset) { _, mood in
                    Text(mood).font(.system(size: 11, weight: .medium)).foregroundStyle(Palette.blue)
                        .padding(.horizontal, 8).frame(height: 20)
                        .background(Capsule().fill(Palette.blue.opacity(0.1)))
                }
                ForEach(Array(instruments.prefix(max(0, limit - moods.count)).enumerated()), id: \.offset) { _, instrument in
                    Text(instrument).font(.system(size: 11))
                        .padding(.horizontal, 8).frame(height: 20)
                        .background(Capsule().fill(Palette.ink.opacity(0.06)))
                }
            }
        }
    }
}

/// "Used in 2", with the videos (and segments) on hover; nothing for a track not used yet.
struct MusicUsedBadge: View {
    let record: ClipRecord

    var body: some View {
        let videos = MusicSearch.videos(record)
        if !videos.isEmpty {
            HStack(spacing: 5) {
                Image(systemName: "checkmark").font(.system(size: 8, weight: .heavy))
                Text("USED IN \(videos.count)").font(Palette.mono(10)).tracking(1)
            }
            .foregroundStyle(Palette.keep)
            .padding(.horizontal, 8).frame(height: 20)
            .background(Capsule().fill(Palette.keep.opacity(0.1)))
            .help(MusicWords.uses(record).joined(separator: "\n"))
        }
    }
}

/// The chosen track in full: playing it, what was heard, what was asked for, the video it was made for and where it
/// was used, and its file.
struct MusicDetail: View {
    @EnvironmentObject private var music: MusicShelf
    let record: ClipRecord

    var body: some View {
        let track = record.music
        let file = music.fileURL(record)
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack(spacing: 12) {
                    MusicPlayButton(record: record, file: file, size: 44)
                    MusicDetailClock(player: music.player, id: record.id, length: record.media?.durationSeconds)
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: Metrics.radius).fill(Palette.shelf))
                .overlay(RoundedRectangle(cornerRadius: Metrics.radius).stroke(Palette.rule))
                .onDrag { file.flatMap { NSItemProvider(contentsOf: $0) } ?? NSItemProvider() }
                .help("Drag the track into Final Cut or CutGood")

                VStack(alignment: .leading, spacing: 8) {
                    if let heard = track?.heard?.description, !heard.isEmpty {
                        Text(heard).font(Palette.display(19)).fixedSize(horizontal: false, vertical: true)
                    } else {
                        MusicHeadline(record: record, size: 16, lines: 4, marked: false)
                        Text(track?.vibe == nil ? "Nothing is known about how this one sounds: it has no note from CutGood."
                             : "Not listened to yet, so these are the words it was asked for.")
                            .font(.system(size: 12)).foregroundStyle(Palette.muted)
                    }
                    Text(MusicWords.facts(record, day: true)).font(Palette.mono(11)).foregroundStyle(Palette.muted)
                    MusicTags(record: record)
                }

                if let heard = track?.heard {
                    let traits = MusicWords.traits(heard)
                    if !traits.isEmpty { Text(traits).font(.system(size: 12)).foregroundStyle(Palette.ink.opacity(0.8)) }
                    section("How it goes", heard.changes)
                    section("Good for", heard.goodFor.map { $0.joined(separator: " · ") })
                    section("Weak spots", heard.weakSpots.map { $0.joined(separator: " · ") })
                }

                if let track, track.vibe != nil || track.prompt != nil {
                    VStack(alignment: .leading, spacing: 6) {
                        Eyebrow("Asked for")
                        // Not heard, the vibe is already the headline.
                        if let vibe = track.vibe, track.heard != nil { Text("“\(vibe)”").font(Palette.displayItalic(16)) }
                        if let why = track.why, !why.isEmpty { Text(why).font(.system(size: 12)) }
                        if let prompt = track.prompt, !prompt.isEmpty {
                            Text(prompt).font(.system(size: 12)).foregroundStyle(Palette.muted).textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        if let exclude = track.exclude, !exclude.isEmpty {
                            Text("Leave out: \(exclude)").font(.system(size: 12)).foregroundStyle(Palette.muted)
                        }
                    }
                }

                if let made = MusicWords.madeFor(track?.madeFor, stretch: true) {
                    VStack(alignment: .leading, spacing: 6) {
                        Eyebrow("Made for")
                        Text(made).font(.system(size: 13))
                    }
                }

                VStack(alignment: .leading, spacing: 6) {
                    Eyebrow("Used in")
                    let uses = MusicWords.uses(record, dated: true)
                    if uses.isEmpty {
                        Text("Not used in a video yet.").font(.system(size: 13)).foregroundStyle(Palette.muted)
                    } else {
                        ForEach(Array(uses.enumerated()), id: \.offset) { _, use in
                            Label(use, systemImage: "checkmark").font(.system(size: 13)).foregroundStyle(Palette.ink)
                                .labelStyle(UsedLabelStyle())
                        }
                    }
                }

                VStack(alignment: .leading, spacing: 6) {
                    Eyebrow("File")
                    Text(record.source.filename).font(.system(size: 12)).foregroundStyle(Palette.muted).textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 8) {
                        Text([record.media?.codec, Format.size(record.source.byteSize)].compactMap { $0 }.joined(separator: " · "))
                            .font(Palette.mono(10)).foregroundStyle(Palette.muted)
                        Spacer()
                        Button("Show in Finder") { if let file { NSWorkspace.shared.activateFileViewerSelecting([file]) } }
                            .buttonStyle(.pill(.quiet, compact: true))
                            .disabled(file == nil)
                            .help("Select the track's file in Finder, ready to drag into another app")
                    }
                    if let problem = record.problem { Text(problem).font(.system(size: 12)).foregroundStyle(Palette.danger) }
                }
            }
            .padding(20)
        }
        .background(Palette.paper)
    }

    @ViewBuilder private func section(_ title: String, _ text: String?) -> some View {
        if let text, !text.isEmpty {
            VStack(alignment: .leading, spacing: 5) {
                Eyebrow(title)
                Text(text).font(.system(size: 13)).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

private struct UsedLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 7) {
            configuration.icon.font(.system(size: 9, weight: .heavy)).foregroundStyle(Palette.keep)
            configuration.title
        }
    }
}

/// The detail's player line: the scrub bar while this track is the one loaded, else its length.
private struct MusicDetailClock: View {
    @ObservedObject var player: MusicPlayer
    let id: String
    let length: Double?

    var body: some View {
        if player.current == id {
            MusicScrubBar(clock: player.clock, length: length)
        } else {
            Text(length.map { "0:00 / \(PlayerView.clock($0))" } ?? "").font(Palette.mono(10)).foregroundStyle(Palette.muted)
            Spacer()
        }
    }
}

/// The words the tab uses for a track.
enum MusicWords {
    /// "92 BPM · 1:21 · Lyria 3.5", with the day it was made when `day`.
    static func facts(_ record: ClipRecord, day: Bool = false) -> String {
        var parts: [String] = []
        if let tempo = record.music?.tempo { parts.append("\(Int(tempo.rounded())) BPM") }
        if let seconds = record.media?.durationSeconds, seconds > 0 { parts.append(PlayerView.clock(seconds)) }
        if let maker = record.music?.maker { parts.append(maker) }
        if day { parts.append(MusicTracks.made(record).formatted(date: .abbreviated, time: .omitted)) }
        return parts.joined(separator: " · ")
    }

    /// "Qantas A380 · The upper deck", and the stretch ("0:00–0:29") when `stretch`; nil when it wasn't made for one.
    static func madeFor(_ made: ClipRecord.Music.MadeFor?, stretch: Bool = false) -> String? {
        guard let made, let video = made.videoTitle ?? made.videoId else { return nil }
        var words = [video, made.segmentTitle ?? made.segmentId].compactMap { $0 }.joined(separator: " · ")
        if stretch, let from = made.fromSeconds, let to = made.toSeconds, to > from {
            words += ", \(PlayerView.clock(from))–\(PlayerView.clock(to))"
        }
        return words
    }

    /// Each use, "Qantas A380 · The upper deck", oldest first; with the day when `dated`.
    static func uses(_ record: ClipRecord, dated: Bool = false) -> [String] {
        (record.usage ?? []).map { use in
            let place = [use.project, use.segmentTitle].compactMap { $0 }.joined(separator: " · ")
            guard dated, use.at > .distantPast else { return place }
            return place + ", \(use.how == "sent" ? "sent " : "")\(use.at.formatted(date: .abbreviated, time: .omitted))"
        }
    }

    /// "Medium energy · sparse · no drums · no vocals".
    static func traits(_ heard: ClipRecord.Music.Heard) -> String {
        var parts: [String] = []
        if let energy = heard.energy { parts.append("\(energy.capitalized) energy") }
        if let density = heard.density { parts.append(density) }
        if let drums = heard.hasDrums { parts.append(drums ? "drums" : "no drums") }
        if let vocals = heard.hasVocals { parts.append(vocals ? "vocals" : "no vocals") }
        return parts.joined(separator: " · ")
    }
}
