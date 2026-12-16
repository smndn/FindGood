import SwiftUI
import FindGoodKit

/// One window's view onto clips. The Search window has one: a library's clips on its drive, by
/// words and filters. Gather's Review has another: a tier or shelf of the B-roll library, to keep
/// or reject. Each keeps its own search and selection, so one never disturbs the other.
@MainActor
final class Results: ObservableObject {
    enum Surface: Sendable { case search, review }

    enum Shelf: Hashable, Sendable {
        /// Search: the library's clips on its drive, by what they show, or by what was said.
        case onDrive, spoken
        /// Review, always the B-roll library.
        case tier(Tier), kept, library, skipped, problems

        var isSearch: Bool { self == .onDrive || self == .spoken }
    }

    let surface: Surface
    weak var app: ReviewModel?

    /// Which library Search looks in; Review is always B-roll.
    @Published var library: LibraryInfo.Kind = .broll { didSet { if library != oldValue { opened = nil; refresh(resetSelection: true) } } }
    /// Search's Memes tab: the Overlay library's Memes shelf (docs/OWN_MEDIA.md section 3), not a library of
    /// its own. The Overlay tab shows the rest of that library.
    @Published var memes = false { didSet { if memes != oldValue { opened = nil; refresh(resetSelection: true) } } }

    /// Search's Music tab: the Music library (`MusicTab`), searched on its own; this window's footage search
    /// stays as it was beneath it.
    @Published var musicTab = false
    /// Search's Public Domain tab: the private vault on Warehouse (`PublicDomainTab`), searched over the tailnet.
    @Published var publicDomainTab = false

    /// Search's tabs: B-roll, Overlay, Memes (the Overlay library's Memes shelf), Music and Public Domain.
    enum Scope: Hashable, Sendable { case broll, overlay, memes, music, publicDomain }
    var scope: Scope {
        get { publicDomainTab ? .publicDomain : musicTab ? .music : library == .broll ? .broll : memes ? .memes : .overlay }
        set {
            musicTab = newValue == .music
            publicDomainTab = newValue == .publicDomain
            guard newValue != .music, newValue != .publicDomain else { return }
            memes = newValue == .memes
            library = newValue == .broll ? .broll : .overlay
        }
    }
    @Published var shelf: Shelf { didSet { if shelf != oldValue { refresh(resetSelection: true) } } }
    @Published var query = SearchQuery() { didSet { if query != oldValue { refresh(typing: query.text != oldValue.text) } } }
    @Published var showShots = true { didSet { refresh(resetSelection: true) } }
    @Published var order: ClipSearch.Order = .best { didSet { refresh() } }
    @Published private(set) var hits: [SearchHit] = []
    /// Each filter's values with what picking them would leave, from the last search.
    @Published private(set) var facetCounts: [String: [SearchCatalog.FacetCount]] = [:]
    /// Filters the typed words seem to name.
    @Published private(set) var hints: [QueryHint] = []
    @Published var selection: String? {
        // A result chosen by hand takes the detail pane back from a clip opened by a link.
        didSet { if !choosingBySearch, selection != oldValue, let opened, selection != opened.selection { self.opened = nil } }
    }
    /// A clip opened from a link (CutGood's Open in FindGood), in the detail pane until another
    /// result is chosen, whether or not the search shows it.
    @Published private(set) var opened: Opened?
    private var choosingBySearch = false

    enum Opened {
        case clip(SearchHit, seconds: Double?)
        /// The link named a clip that isn't in either library.
        case missing(ClipLink)

        var selection: String? { if case .clip(let hit, _) = self { return hit.id } else { return nil } }
    }
    private var searchTask: Task<Void, Never>?

    init(surface: Surface) {
        self.surface = surface
        shelf = surface == .search ? .onDrive : .tier(.definitely)
    }

    var kind: LibraryInfo.Kind { surface == .search ? library : .broll }
    var facets: [SearchFacet] { SearchFacet.all(brief: app.map { kind == .overlay ? $0.overlayBrief : $0.brief } ?? .aviation) }
    var selectedHit: SearchHit? { hits.first { $0.id == selection } }

    /// The records a shelf starts from, before words and filters. Search sees copied B-roll, raw
    /// 360 recordings (even those still waiting for a preview), and everything in Overlay.
    nonisolated static func base(_ shelf: Shelf, _ records: [ClipRecord]) -> [ClipRecord] {
        switch shelf {
        case .onDrive: records.filter { $0.library != nil || $0.origin != nil || $0.is360 }
        case .spoken: records.filter { ($0.library != nil || $0.origin != nil || $0.is360) && $0.hasTranscript }
        case .tier(let tier): records.filter { $0.classification?.tier == tier }
        case .kept: records.filter { $0.keeps && $0.library == nil }
        case .library: records.filter { $0.library != nil }
        case .skipped: records.filter { $0.skipped != nil && $0.classification == nil }
        case .problems: records.filter { $0.problem != nil && $0.classification == nil }
        }
    }

    /// The Overlay library's clips on one side of the Memes shelf: only memes, or everything else.
    nonisolated static func shelved(_ records: [ClipRecord], memes: Bool) -> [ClipRecord] {
        records.filter { $0.isMeme == memes }
    }

    /// Runs the search, the filter counts and the hints off the main thread, so typing never waits
    /// on them; a newer keystroke cancels an older search. Review shelves are whole clips, biggest first.
    func refresh(resetSelection: Bool = false, typing: Bool = false) {
        guard let app else { return }
        searchTask?.cancel()
        let shelf = shelf, query = query, shots = showShots, order = order, kind = kind
        let catalog = app.catalogs[kind] ?? .empty
        let vocabulary = app.vocabularies[kind]
        let records = kind == .broll ? app.records : Results.shelved(app.overlayRecords, memes: surface == .search && memes)
        let mode: SearchCatalog.Kind = shelf == .spoken ? .spoken : shelf.isSearch ? .search : .review
        let classifiedOnly = shelf.isSearch ? kind == .broll : shelf != .skipped && shelf != .problems
        searchTask = Task.detached(priority: .userInitiated) { [weak self] in
            // A short pause while typing, so each keystroke doesn't start a whole search.
            if typing { try? await Task.sleep(for: .milliseconds(80)) }
            guard !Task.isCancelled else { return }
            let base = Results.base(shelf, records)
            let result = catalog.run(base, query, kind: mode, shots: shots, order: order, classifiedOnly: classifiedOnly, counting: shelf.isSearch)
            let hints = mode == .search ? vocabulary?.hints(query.text, chosen: query.chosen, limit: 6) ?? [] : []
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard let self, !Task.isCancelled else { return }
                self.hits = result.hits
                self.facetCounts = result.counts
                self.hints = hints
                self.choosingBySearch = true
                if let opened = self.opened?.selection {
                    self.selection = opened
                } else if resetSelection || self.selection == nil || !result.hits.contains(where: { $0.id == self.selection }) {
                    self.selection = result.hits.first?.id
                }
                self.choosingBySearch = false
            }
        }
    }

    /// Shows a clip opened by a link: its library, the clip in the detail pane at the moment.
    func open(_ record: ClipRecord, in kind: LibraryInfo.Kind, shot: ClipRecord.ShotSpan?, seconds: Double?) {
        if surface == .search { musicTab = false; publicDomainTab = false; memes = kind == .overlay && record.isMeme; library = kind }
        let hit = SearchHit(record: record, shot: shot)
        opened = .clip(hit, seconds: seconds)
        choosingBySearch = true
        selection = hits.contains { $0.id == hit.id } ? hit.id : (hits.contains { $0.id == record.id } ? record.id : hit.id)
        choosingBySearch = false
    }

    /// Says a link's clip isn't in the libraries.
    func openMissing(_ link: ClipLink) {
        if surface == .search, let kind = link.library, kind.isFootage { musicTab = false; publicDomainTab = false; memes = false; library = kind }
        opened = .missing(link)
    }

    func toggle(_ value: String, in facet: String) {
        var chosen = query.chosen[facet] ?? []
        if chosen.contains(value) { chosen.remove(value) } else { chosen.insert(value) }
        query.chosen[facet] = chosen.isEmpty ? nil : chosen
    }

    /// Turns the words into the filter they name.
    func apply(_ hint: QueryHint) {
        var next = query
        next.chosen[hint.facet, default: []].insert(hint.value)
        next.text = QueryVocabulary.removing(hint, from: next.text)
        query = next
    }

    func clearSearch() { query = SearchQuery() }

    func move(_ step: Int) {
        let order = hits.map(\.id)
        guard !order.isEmpty else { return }
        let at = selection.flatMap { order.firstIndex(of: $0) } ?? 0
        selection = order[min(order.count - 1, max(0, at + step))]
    }

    // MARK: Review

    /// Keep or reject the chosen clip (Review only), then move on to the next.
    func decide(_ decision: ClipRecord.Review.Decision?, advance: Bool = true) {
        guard surface == .review, let app, let id = selection, let hit = hits.first(where: { $0.id == id }) else { return }
        let order = hits.map(\.id)
        app.setReview(decision, for: hit.record.id)
        if advance, let at = order.firstIndex(of: id), at + 1 < order.count { selection = order[at + 1] }
    }

    /// Accepts FindGood's suggestion for every undecided clip on the shelf.
    func acceptSuggestions() {
        guard surface == .review, let app else { return }
        app.acceptSuggestions(for: Set(hits.map(\.record.id)))
    }
}
