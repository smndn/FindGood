import SwiftUI
import AppKit
import FindGoodKit

/// Search: the footage on one library's drive (B-roll or Overlay, never mixed), read only. Words,
/// the filters they seem to name, and filters you can search; results as shots or clips.
struct SearchMode: View {
    @EnvironmentObject private var model: ReviewModel
    @EnvironmentObject private var results: Results

    var body: some View {
        HStack(spacing: 0) {
            FilterRail().frame(width: 250)
            Rule(vertical: true)
            VStack(spacing: 0) {
                SearchBar()
                Rule()
                content
            }
            .frame(minWidth: 520)
            Rule(vertical: true)
            Group {
                if case .clip(let hit, let seconds) = results.opened {
                    ClipDetail(record: hit.record, shot: hit.shot, startAt: seconds).id("opened-" + hit.id + "-\(seconds ?? 0)")
                } else if case .missing(let link) = results.opened {
                    MissingClip(link: link)
                } else if let hit = results.selectedHit {
                    ClipDetail(record: hit.record, shot: hit.shot, quote: hit.quote).id(hit.id)
                } else {
                    EmptyState(title: "Nothing chosen", detail: "Pick a result to see it here.")
                }
            }
            .frame(width: 400)
        }
    }

    @ViewBuilder private var content: some View {
        let kind = results.library
        let url = kind == .broll ? model.libraryURL : model.overlayURL
        let memes = results.scope == .memes
        let clips = memes ? model.memeCount : model.onDrive[kind]?.count ?? 0
        if url == nil {
            EmptyState(title: "No \(kind.title) library yet",
                       detail: kind == .broll ? "Choose the drive holding your own footage." :
                        "Choose any drive or folder to hold footage found online. Gather fills it, project by project.",
                       onScreen: true, action: ("Choose a folder…", { model.choose(kind) }))
                .background(Palette.screen)
        } else if model.loading != nil && kind == .broll {
            Palette.screen
        } else if clips == 0, memes {
            EmptyState(title: "No memes yet",
                       detail: "Memes you drop or paste in CutGood land here, described so you can search them.",
                       onScreen: true, action: model.drives.overlay ? ("Paste a Link", { model.pasteLink() }) : nil)
                .background(Palette.screen)
        } else if clips == 0 {
            EmptyState(title: kind == .overlay ? "The Overlay library is empty" : "Nothing on the drive yet",
                       detail: kind == .overlay ? "Footage found in Gather, from the web, lands here with where it came from."
                        : (model.drives.broll ? "Bring trips in from the archive in Gather." : "Connect the \(model.brollInfo?.name ?? "B-roll") drive."),
                       onScreen: true)
                .background(Palette.screen)
        } else if results.hits.isEmpty {
            EmptyState(title: "Nothing matches", detail: "Try fewer words, or take a filter off.", onScreen: true,
                       action: results.query.isEmpty ? nil : ("Clear the search", { results.clearSearch() }))
                .background(Palette.screen)
        } else {
            ResultsGrid()
        }
    }
}

struct SearchBar: View {
    @EnvironmentObject private var model: ReviewModel
    @EnvironmentObject private var results: Results
    @FocusState private var focused: Bool

    var body: some View {
        let spoken = results.shelf == .spoken
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: spoken ? "quote.bubble" : "magnifyingglass").font(.system(size: 15, weight: .medium)).foregroundStyle(Palette.muted)
                TextField(spoken ? "What was said: “the seat”, qsuite, lounge…" : "Qantas A380 at sunset, Qsuite, window takeoff…", text: $results.query.text)
                    .textFieldStyle(.plain).font(.system(size: 17))
                    .focused($focused)
                if !results.query.text.isEmpty {
                    Button { results.query.text = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(Palette.muted) }.buttonStyle(.plain)
                }
                Button { results.shelf = spoken ? .onDrive : .spoken } label: {
                    Text("Said").font(.system(size: 11, weight: .semibold))
                        .padding(.horizontal, 9).frame(height: 22)
                        .foregroundStyle(spoken ? Palette.paper : Palette.muted)
                        .background(Capsule().fill(spoken ? Palette.blue : Color.clear))
                        .overlay(Capsule().stroke(spoken ? Palette.blue : Palette.ink.opacity(0.2)))
                }
                .buttonStyle(.plain)
                .help(spoken ? "Search what the clips show" : "Search what was said in the clips instead")
            }
            .padding(.leading, 14).padding(.trailing, 8).frame(height: 42)
            .background(RoundedRectangle(cornerRadius: 21).fill(Color.white.opacity(0.7)))
            .overlay(RoundedRectangle(cornerRadius: 21).stroke(focused ? Palette.blue : Palette.ink.opacity(0.2), lineWidth: focused ? 1.5 : 1))
            .onAppear { focused = true }

            let chosen = results.facets.flatMap { facet in
                (results.query.chosen[facet.id] ?? []).sorted().map { (id: "\(facet.id)=\($0)", facet: facet, value: $0) }
            }
            if !results.hints.isEmpty || !chosen.isEmpty || results.query.from != nil {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(chosen, id: \.id) { item in
                            Chip(text: Format.value(item.value, facet: item.facet.id)) { results.toggle(item.value, in: item.facet.id) }
                                .help(item.facet.title)
                        }
                        if let from = results.query.from, let to = results.query.to {
                            Chip(text: "\(from) → \(to)") { results.query.from = nil; results.query.to = nil }
                        }
                        if !results.hints.isEmpty {
                            if !chosen.isEmpty { Rule(vertical: true).frame(height: 16).padding(.horizontal, 4) }
                            ForEach(results.hints) { hint in
                                Chip(text: "\(hint.facetTitle): \(Format.value(hint.value, facet: hint.facet))", suggested: true) { results.apply(hint) }
                                    .help("Filter by this instead of the words “\(hint.words.joined(separator: " "))”")
                            }
                        }
                    }
                }
            }

            HStack(spacing: 14) {
                CapsuleSwitch(options: [.init(title: "Shots", value: true, help: "Each shot inside a clip"),
                                        .init(title: "Clips", value: false, help: "Whole clips")], selection: $results.showShots)
                    .disabled(spoken)
                Menu {
                    Picker("Order", selection: $results.order) {
                        Text("Best first").tag(ClipSearch.Order.best)
                        Text("Newest first").tag(ClipSearch.Order.newest)
                        Text("Biggest first").tag(ClipSearch.Order.biggest)
                    }
                    .pickerStyle(.inline)
                    Picker("Quality", selection: $results.query.minimumQuality) {
                        Text("Any quality").tag(0)
                        ForEach(2...5, id: \.self) { Text("\($0) and up").tag($0) }
                    }
                    .pickerStyle(.inline)
                    Toggle("Hero shots only", isOn: $results.query.heroOnly)
                } label: {
                    Text(refineLabel).font(.system(size: 12, weight: .medium))
                }
                .menuStyle(.button).buttonStyle(.plain).fixedSize()
                Spacer()
                Text(countLabel).font(Palette.mono(11)).foregroundStyle(Palette.muted)
                if !results.query.isEmpty { Button("Clear") { results.clearSearch() }.buttonStyle(.pill(.quiet, compact: true)) }
            }
        }
        .padding(.horizontal, 18).padding(.vertical, 14)
    }

    private var countLabel: String {
        let clips = Set(results.hits.map(\.record.id)).count
        if results.shelf == .spoken { return "\(Format.count(results.hits.count)) moments" }
        return results.showShots ? "\(Format.count(results.hits.count)) shots · \(Format.count(clips)) clips" : "\(Format.count(clips)) clips"
    }

    private var refineLabel: String {
        var parts = [results.order == .best ? "Best first" : results.order == .newest ? "Newest first" : "Biggest first"]
        if results.query.minimumQuality > 0 { parts.append("\(results.query.minimumQuality)+ quality") }
        if results.query.heroOnly { parts.append("hero") }
        return parts.joined(separator: " · ") + "  ▾"
    }
}

/// The filters: a box to find any value, Place (countries with their airports and cities), the
/// few filters most searches need, and the rest under More.
struct FilterRail: View {
    @EnvironmentObject private var model: ReviewModel
    @EnvironmentObject private var results: Results
    @State private var find = ""
    @State private var expanded: Set<String> = []
    @State private var more = false
    @State private var dates = false
    @State private var from = Date(timeIntervalSinceNow: -90 * 86_400)
    @State private var to = Date()

    /// Shown by default, in this order; Place stands in for region, country, airport and location.
    static let core = ["airlines", "aircraft", "cabin_class", "setting", "light", "camera", "month"]
    static let placeFacets: Set<String> = ["region", "country", "airport", "location"]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "line.3.horizontal.decrease").font(.system(size: 11)).foregroundStyle(Palette.muted)
                TextField("Find a filter…", text: $find).textFieldStyle(.plain).font(.system(size: 12))
                if !find.isEmpty { Button { find = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(Palette.muted) }.buttonStyle(.plain) }
            }
            .padding(.horizontal, 10).frame(height: 30)
            .background(RoundedRectangle(cornerRadius: Metrics.radius).fill(Color.white.opacity(0.6)))
            .overlay(RoundedRectangle(cornerRadius: Metrics.radius).stroke(Palette.rule))
            .padding(14)
            Rule()
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    if find.isEmpty { browse } else { found }
                }
                .padding(16)
            }
        }
        .background(Palette.shelf)
    }

    // MARK: Browsing

    @ViewBuilder private var browse: some View {
        place
        let facets = results.facets
        ForEach(Self.core.compactMap { id in facets.first { $0.id == id } }) { facet in
            if let counts = results.facetCounts[facet.id], !counts.isEmpty { section(facet, counts) }
        }
        let rest = facets.filter { !Self.core.contains($0.id) && !Self.placeFacets.contains($0.id) && !(results.facetCounts[$0.id] ?? []).isEmpty }
        if !rest.isEmpty {
            Button { withAnimation(Metrics.move) { more.toggle() } } label: {
                HStack(spacing: 6) {
                    Image(systemName: more ? "chevron.down" : "chevron.right").font(.system(size: 9, weight: .bold))
                    Eyebrow(more ? "Fewer filters" : "More filters", tone: Palette.blue)
                }
            }
            .buttonStyle(.plain)
            if more {
                dateRange
                ForEach(rest) { facet in section(facet, results.facetCounts[facet.id] ?? []) }
            }
        }
    }

    /// Countries, most first; each opens to its airports and cities.
    @ViewBuilder private var place: some View {
        let countries = results.facetCounts["country"] ?? []
        if !countries.isEmpty {
            let children = model.catalogs[results.kind]?.placesByCountry ?? [:]
            let open = expanded.contains("place")
            VStack(alignment: .leading, spacing: 1) {
                Eyebrow("Place").padding(.bottom, 4)
                ForEach(open ? countries : Array(countries.prefix(6)), id: \.value) { country in
                    let unfolded = expanded.contains("country=" + country.value)
                    let under = placeRows(children[country.value] ?? [])
                    HStack(spacing: 0) {
                        row("country", country.value, country.count)
                        if !under.isEmpty {
                            Button { toggleExpanded("country=" + country.value) } label: {
                                Image(systemName: unfolded ? "chevron.down" : "chevron.right").font(.system(size: 9, weight: .bold))
                                    .foregroundStyle(Palette.muted).frame(width: 20, height: 20).contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    if unfolded {
                        ForEach(under, id: \.1) { facet, value, count in row(facet, value, count).padding(.leading, 20) }
                    }
                }
                if countries.count > 6 { more("place", countries.count) }
            }
        }
    }

    /// A country's airports and cities with their counts, most first.
    private func placeRows(_ children: [SearchCatalog.PlaceChild]) -> [(String, String, Int)] {
        children.compactMap { child in
            results.facetCounts[child.facet]?.first { $0.value == child.value }.map { (child.facet, child.value, $0.count) }
        }
        .sorted { $0.2 > $1.2 }
    }

    private func section(_ facet: SearchFacet, _ counts: [SearchCatalog.FacetCount]) -> some View {
        let chosen = results.query.chosen[facet.id] ?? []
        let open = expanded.contains(facet.id)
        // Chosen values always show, even past the first six.
        let shown = open ? counts : Array(counts.prefix(6)) + counts.dropFirst(6).filter { chosen.contains($0.value) }
        return VStack(alignment: .leading, spacing: 1) {
            Eyebrow(facet.title).padding(.bottom, 4)
            ForEach(shown, id: \.value) { item in row(facet.id, item.value, item.count) }
            if counts.count > 6 { more(facet.id, counts.count) }
        }
    }

    private func more(_ id: String, _ count: Int) -> some View {
        Button(expanded.contains(id) ? "Fewer" : "All \(count)") { toggleExpanded(id) }
            .buttonStyle(.plain).font(.system(size: 11, weight: .medium)).foregroundStyle(Palette.blue).padding(.top, 3)
    }

    private func toggleExpanded(_ id: String) {
        if expanded.contains(id) { expanded.remove(id) } else { expanded.insert(id) }
    }

    private func row(_ facet: String, _ value: String, _ count: Int) -> some View {
        let on = results.query.chosen[facet]?.contains(value) ?? false
        return Button { results.toggle(value, in: facet) } label: {
            HStack(spacing: 8) {
                RoundedRectangle(cornerRadius: 3).fill(on ? Palette.blue : Color.clear).frame(width: 12, height: 12)
                    .overlay(RoundedRectangle(cornerRadius: 3).stroke(on ? Palette.blue : Palette.muted.opacity(0.45)))
                    .overlay { if on { Image(systemName: "checkmark").font(.system(size: 7, weight: .heavy)).foregroundStyle(.white) } }
                Text(Format.value(value, facet: facet)).font(.system(size: 12, weight: on ? .semibold : .regular)).lineLimit(1)
                Spacer()
                Text(Format.count(count)).font(Palette.mono(10)).foregroundStyle(Palette.muted)
            }
            .padding(.vertical, 3)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: Finding a filter

    /// Every filter value containing the typed words, grouped by filter.
    @ViewBuilder private var found: some View {
        let needle = find.lowercased().trimmingCharacters(in: .whitespaces)
        let groups: [(SearchFacet, [SearchCatalog.FacetCount])] = results.facets.compactMap { facet in
            let matches = (results.facetCounts[facet.id] ?? []).filter { Format.value($0.value, facet: facet.id).lowercased().contains(needle) }
            return matches.isEmpty ? nil : (facet, matches)
        }
        if groups.isEmpty {
            Text("No filter has “\(find)”.").font(.system(size: 12)).foregroundStyle(Palette.muted)
        } else {
            ForEach(groups, id: \.0.id) { facet, matches in
                VStack(alignment: .leading, spacing: 1) {
                    Eyebrow(facet.title).padding(.bottom, 4)
                    ForEach(matches.prefix(12), id: \.value) { item in row(facet.id, item.value, item.count) }
                }
            }
        }
    }

    private var dateRange: some View {
        VStack(alignment: .leading, spacing: 6) {
            Toggle(isOn: $dates) { Eyebrow("Date range") }.toggleStyle(.switch).controlSize(.mini)
            if dates {
                DatePicker("From", selection: $from, displayedComponents: .date).font(.system(size: 12))
                DatePicker("To", selection: $to, displayedComponents: .date).font(.system(size: 12))
            }
        }
        .controlSize(.small)
        .onChange(of: dates) { _, _ in applyDates() }
        .onChange(of: from) { _, _ in applyDates() }
        .onChange(of: to) { _, _ in applyDates() }
    }

    private func applyDates() {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        results.query.from = dates ? formatter.string(from: from) : nil
        results.query.to = dates ? formatter.string(from: to) : nil
    }
}

/// A link from CutGood named a clip that isn't in either library: say so, and offer its page.
struct MissingClip: View {
    let link: ClipLink

    var body: some View {
        EmptyState(title: "This clip isn't in your libraries yet",
                   detail: link.source.map { "It came from \(Self.host($0)). It may be on a drive that isn't connected, or not fetched yet." }
                    ?? "It may be on a drive that isn't connected.",
                   action: link.source.map { url in ("Open Link", { NSWorkspace.shared.open(url) }) })
    }

    static func host(_ url: URL) -> String {
        let host = url.host?.lowercased() ?? url.absoluteString
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }
}
