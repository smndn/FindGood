import SwiftUI
import AVKit
import AppKit
import FindGoodKit

/// The Public Domain tab (⌘5): the private vault on Warehouse. Filters and the vault's state on the left, the shots on
/// the screen in the middle, and the chosen shot on the right: it plays, with what is said in it, where it came from,
/// and Save to Overlay.
struct PublicDomainTab: View {
    @EnvironmentObject private var model: ReviewModel
    @EnvironmentObject private var vault: PublicDomainShelf

    var body: some View {
        HStack(spacing: 0) {
            PublicDomainRail().frame(width: 240)
            Rule(vertical: true)
            VStack(spacing: 0) {
                PublicDomainSearchBar()
                Rule()
                content
            }
            .frame(minWidth: 520)
            Rule(vertical: true)
            Group {
                if let shot = vault.selected {
                    PublicDomainDetail(shot: shot).id(shot.id)
                } else {
                    EmptyState(title: "Nothing chosen", detail: "Pick a shot to see it here.")
                }
            }
            .frame(width: 400)
        }
        .background(Palette.paper)
        .onAppear { vault.checkVault() }
        .onDisappear { vault.player.pause() }
    }

    @ViewBuilder private var content: some View {
        if vault.isOff {
            EmptyState(title: "The vault is turned off",
                       detail: "Set the Public Domain vault's address in Settings (http://warehouse:8082) to search it.", onScreen: true)
                .background(Palette.screen)
        } else if let problem = vault.problem {
            EmptyState(title: "The vault didn't answer", detail: problem, onScreen: true,
                       action: ("Try Again", { vault.checkVault(); vault.searchSoon(now: true) }))
                .background(Palette.screen)
        } else if vault.shots.isEmpty, !vault.searching {
            EmptyState(title: vault.isBrowsingRecent ? "Nothing indexed yet" : "Nothing matches",
                       detail: vault.isBrowsingRecent ? "Try taking a collection or year filter off." : "Try other words, another mode, or take a filter off.",
                       onScreen: true,
                       action: ("Clear filters", { vault.clear() }))
                .background(Palette.screen)
        } else {
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 220), spacing: 14)], spacing: 18) {
                    ForEach(vault.shots) { shot in
                        PublicDomainCard(shot: shot, selected: shot.id == vault.selection)
                            .onTapGesture { vault.selection = shot.id }
                    }
                }
                .padding(18)
            }
            .background(Palette.screen)
            .overlay(alignment: .top) { if vault.searching { ProgressView().controlSize(.small).padding(8).tint(Palette.onScreen) } }
        }
    }
}

/// The words, the mode, and how many shots came back.
struct PublicDomainSearchBar: View {
    @EnvironmentObject private var vault: PublicDomainShelf
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").font(.system(size: 15, weight: .medium)).foregroundStyle(Palette.muted)
                TextField("A propeller airliner taking off, a 1950s newsreel crowd…", text: $vault.text)
                    .textFieldStyle(.plain).font(.system(size: 17))
                    .focused($focused)
                    .onSubmit { vault.searchSoon(now: true) }
                    .onChange(of: vault.text) { vault.searchSoon() }
                if !vault.text.isEmpty {
                    Button { vault.text = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(Palette.muted) }
                        .buttonStyle(.plain).help("Clear the words")
                }
            }
            .padding(.horizontal, 14).frame(height: 42)
            .background(RoundedRectangle(cornerRadius: 21).fill(Color.white.opacity(0.7)))
            .overlay(RoundedRectangle(cornerRadius: 21).stroke(focused ? Palette.blue : Palette.ink.opacity(0.2), lineWidth: focused ? 1.5 : 1))
            .onAppear { focused = true }
            HStack(spacing: 14) {
                Picker("Mode", selection: $vault.mode) {
                    ForEach(PublicDomainArchive.Mode.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
                .help("Hybrid: what it shows and what is said. Visual: what it shows. Transcript: what is said.")
                Spacer()
                Text(countLabel).font(Palette.mono(11)).foregroundStyle(Palette.muted)
            }
        }
        .padding(.horizontal, 18).padding(.vertical, 14)
    }

    private var countLabel: String {
        if vault.searching { return vault.isBrowsingRecent ? "Loading recent…" : "Searching…" }
        let n = vault.shots.count
        if n == 0 { return "" }
        let prefix = vault.isBrowsingRecent ? "Recent · " : ""
        return "\(prefix)\(Format.count(n)) shot\(n == 1 ? "" : "s")"
    }
}

/// The vault's state, and the filters: years and collection.
struct PublicDomainRail: View {
    @EnvironmentObject private var vault: PublicDomainShelf

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                VStack(alignment: .leading, spacing: 6) {
                    Eyebrow("Vault")
                    statusLine
                    Text(vault.isOff ? "Off in Settings" : vault.base).font(Palette.mono(10)).foregroundStyle(Palette.muted)
                        .lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                    if !vault.isOff { Button("Look again") { vault.checkVault() }.buttonStyle(.pill(.quiet, compact: true)) }
                }
                VStack(alignment: .leading, spacing: 1) {
                    Eyebrow("Years").padding(.bottom, 4)
                    ForEach(PublicDomainShelf.Era.allCases) { era in
                        row(era.title, count: nil, on: vault.era == era) { vault.era = era }
                    }
                }
                if let stats = vault.stats, !stats.collections.isEmpty {
                    let merged = Self.mergedCollections(stats.collections)
                    let totalIndexed = merged.reduce(0) { $0 + $1.indexed }
                    VStack(alignment: .leading, spacing: 1) {
                        Eyebrow("Collection").padding(.bottom, 4)
                        row("Any", count: totalIndexed > 0 ? totalIndexed : stats.sourcesTotal, on: vault.collection == nil) { vault.collection = nil }
                        ForEach(merged) { c in
                            let label = c.collection.replacingOccurrences(of: "_", with: " ")
                            row(label, count: c.indexed, on: vault.collection == c.collection) {
                                vault.collection = vault.collection == c.collection ? nil : c.collection
                            }
                            .help("\(c.indexed) indexed, \(c.enriched) described")
                        }
                    }
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Palette.shelf)
    }

    private struct MergedCollection: Identifiable {
        var collection: String
        var indexed: Int
        var enriched: Int
        var id: String { collection }
    }

    private static func mergedCollections(_ raw: [PublicDomainArchive.Stats.Collection]) -> [MergedCollection] {
        var byName: [String: MergedCollection] = [:]
        for c in raw {
            let key = c.collection.isEmpty ? c.archive : c.collection
            guard !key.isEmpty, c.indexed > 0 else { continue }
            if var existing = byName[key] {
                existing.indexed += c.indexed
                existing.enriched += c.enriched
                byName[key] = existing
            } else {
                byName[key] = MergedCollection(collection: key, indexed: c.indexed, enriched: c.enriched)
            }
        }
        return byName.values.sorted { ($0.indexed, $1.collection) > ($1.indexed, $0.collection) }
    }

    @ViewBuilder private var statusLine: some View {
        switch vault.status {
        case .off:
            dot(Palette.rule, "Turned off")
        case .checking:
            HStack(spacing: 6) { ProgressView().controlSize(.mini); Text("Asking Warehouse…").font(.system(size: 12)) }
        case .up(let health):
            VStack(alignment: .leading, spacing: 3) {
                dot(Palette.keep, "Warehouse")
                Text("\(Format.count(health.indexed > 0 ? health.indexed : health.sources)) films · \(Format.count(health.shots)) shots").font(.system(size: 11)).foregroundStyle(Palette.muted)
                if let free = health.vaultFreeBytes {
                    Text("\(Format.size(free)) free").font(.system(size: 11)).foregroundStyle(Palette.muted)
                }
            }
        case .unreachable(let why):
            VStack(alignment: .leading, spacing: 3) {
                dot(Palette.danger, "Not reachable")
                Text(why).font(.system(size: 11)).foregroundStyle(Palette.muted).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func dot(_ color: Color, _ text: String) -> some View {
        HStack(spacing: 7) {
            Circle().fill(color).frame(width: 7, height: 7)
            Text(text).font(.system(size: 13, weight: .semibold))
        }
    }

    private func row(_ title: String, count: Int?, on: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Circle().fill(on ? Palette.blue : Color.clear).frame(width: 12, height: 12)
                    .overlay(Circle().stroke(on ? Palette.blue : Palette.muted.opacity(0.45)))
                    .overlay { if on { Circle().fill(.white).frame(width: 4, height: 4) } }
                Text(title).font(.system(size: 12, weight: on ? .semibold : .regular)).lineLimit(1)
                Spacer()
                if let count { Text(Format.count(count)).font(Palette.mono(10)).foregroundStyle(Palette.muted) }
            }
            .padding(.vertical, 3)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// One shot on the screen: its keyframe, film, year and length.
struct PublicDomainCard: View {
    let shot: PublicDomainArchive.Shot
    let selected: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Color.white.opacity(0.06)
                .aspectRatio(16 / 9, contentMode: .fit)
                .overlay {
                    AsyncImage(url: shot.thumbnailURL) { phase in
                        if let image = phase.image {
                            image.resizable().aspectRatio(contentMode: .fill)
                        }
                    }
                }
                .clipped()
                .clipShape(RoundedRectangle(cornerRadius: Metrics.radius))
                .overlay(RoundedRectangle(cornerRadius: Metrics.radius).stroke(selected ? Palette.blue : Color.clear, lineWidth: 2.5))
                .overlay(alignment: .bottomTrailing) {
                    Text(Format.length(shot.duration)).font(Palette.mono(10)).foregroundStyle(.white)
                        .padding(.horizontal, 5).padding(.vertical, 2).background(Capsule().fill(.black.opacity(0.6))).padding(6)
                }
            Text(shot.sourceTitle).font(.system(size: 12, weight: .medium)).foregroundStyle(Palette.onScreen).lineLimit(2)
            Text([shot.sourceYear.map(String.init), shot.provenance.collection ?? shot.provenance.archive].compactMap { $0 }.joined(separator: " · "))
                .font(Palette.mono(10)).foregroundStyle(Palette.onScreen.opacity(0.55)).lineLimit(1)
        }
        .contentShape(Rectangle())
        .help(shot.summary ?? shot.sourceTitle)
    }
}

/// The chosen shot: it plays, with what it shows and says, where it came from and its rights, and Save to Overlay.
struct PublicDomainDetail: View {
    @EnvironmentObject private var model: ReviewModel
    @EnvironmentObject private var vault: PublicDomainShelf
    let shot: PublicDomainArchive.Shot

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 8) {
                    VideoPlayer(player: vault.player)
                        .aspectRatio(16 / 9, contentMode: .fit)
                        .background(Palette.screen)
                        .clipShape(RoundedRectangle(cornerRadius: Metrics.radius))
                    HStack {
                        Picker("Playback", selection: $vault.playMode) {
                            ForEach(PublicDomainShelf.PlayMode.allCases) { Text($0.title).tag($0) }
                        }
                        .pickerStyle(.segmented).labelsHidden().fixedSize()
                        .help("Full Film: stream the whole film starting at this shot. Selected Shot: play only this exact cut.")
                        Spacer()
                        if vault.playMode == .full, let total = shot.sourceDuration ?? vault.source?.durationSeconds {
                            Text("Film \(Format.length(total))").font(Palette.mono(10)).foregroundStyle(Palette.muted)
                        }
                    }
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text(shot.sourceTitle).font(Palette.display(22)).fixedSize(horizontal: false, vertical: true)
                    Text(facts).font(Palette.mono(11)).foregroundStyle(Palette.muted)
                }
                actions
                if let summary = shot.aiDescription ?? shot.aiSummary {
                    section("Shows") { Text(summary).font(.system(size: 13)).fixedSize(horizontal: false, vertical: true) }
                }
                if let words = shot.transcript ?? vault.source?.transcript.map({ String($0.prefix(600)) }) {
                    section(shot.transcript == nil ? "Said in the film" : "Said in the shot") {
                        Text(words).font(.system(size: 13)).foregroundStyle(Palette.ink.opacity(0.85)).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                    }
                }
                section("Where it came from") {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(shot.provenance.creditLine).font(.system(size: 13, weight: .medium)).textSelection(.enabled)
                        if let creator = shot.provenance.creator { line("Made by", creator) }
                        if let archive = shot.provenance.archive { line("Archive", archive) }
                        if let collection = shot.provenance.collection { line("Collection", collection) }
                        if let rights = shot.provenance.rights { line("Rights", rights + (shot.provenance.rightsBasis.map { " (\($0))" } ?? "")) }
                        if let original = shot.provenance.originalUrl, let url = URL(string: original) {
                            Link(original, destination: url).font(.system(size: 12)).lineLimit(1).truncationMode(.middle)
                        }
                    }
                }
                if let description = vault.source?.description {
                    let clean = PublicDomainShelf.plainText(description)
                    if !clean.isEmpty {
                        section("The film") { Text(clean).font(.system(size: 12)).foregroundStyle(Palette.muted).lineLimit(8) }
                    }
                }
            }
            .padding(18)
        }
    }

    private var facts: String {
        var parts: [String] = []
        if let year = shot.sourceYear { parts.append(String(year)) }
        parts.append(String(format: "%@–%@ in the film", Format.length(shot.start), Format.length(shot.end)))
        if let w = shot.width, let h = shot.height { parts.append("\(w)×\(h)") }
        return parts.joined(separator: " · ")
    }

    @ViewBuilder private var actions: some View {
        HStack(spacing: 10) {
            if let file = vault.saved[shot.id] {
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([file]) }.buttonStyle(.pill(.quiet, compact: true))
            } else if let saving = vault.saving {
                ProgressView().controlSize(.small)
                Text(saving).font(.system(size: 12)).foregroundStyle(Palette.muted).lineLimit(1)
            } else {
                Button("Save Clip to Overlay") { save() }
                    .buttonStyle(.pill(.ink, compact: true))
                    .disabled(model.overlayURL == nil || !model.drives.overlay)
                    .help(model.overlayURL == nil ? "Choose the Overlay library first." : "Cut this shot (with 2 s either side) on Warehouse and file it in the Overlay library's Yours folder.")
            }
            Spacer()
        }
    }

    private func save() {
        guard let overlay = model.overlayURL else { return }
        let folder = overlay.appendingPathComponent(OwnMedia.yoursFolder, isDirectory: true)
        vault.save(shot, into: folder) { result in
            if case .failure(let error) = result { model.alert = "Couldn't save the shot: \(PublicDomainShelf.words(error))" }
        }
    }

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Eyebrow(title)
            content()
        }
    }

    private func line(_ label: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(label).font(Palette.mono(10)).foregroundStyle(Palette.muted).frame(width: 74, alignment: .leading)
            Text(value).font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
        }
    }
}
