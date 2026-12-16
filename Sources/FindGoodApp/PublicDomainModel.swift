import SwiftUI
import AVFoundation
import FindGoodKit

/// The Public Domain tab (⌘5): the private vault on Warehouse (`PublicDomainArchive`, docs/PUBLIC_DOMAIN_VAULT.md),
/// searched by what a shot shows or what is said in it. Nothing here touches a drive until a shot is saved; the vault
/// is only on the tailnet, so when it can't be reached the tab says so and nothing waits on it.
@MainActor
final class PublicDomainShelf: ObservableObject {
    /// The years a search is held to.
    enum Era: String, CaseIterable, Identifiable {
        case any, before1930, thirties, forties, fifties, sixties, seventies, eighties, later
        var id: String { rawValue }
        var title: String {
            switch self {
            case .any: "Any year"
            case .before1930: "Before 1930"
            case .thirties: "1930s"
            case .forties: "1940s"
            case .fifties: "1950s"
            case .sixties: "1960s"
            case .seventies: "1970s"
            case .eighties: "1980s"
            case .later: "1990 on"
            }
        }
        var years: ClosedRange<Int>? {
            switch self {
            case .any: nil
            case .before1930: 1850...1929
            case .thirties: 1930...1939
            case .forties: 1940...1949
            case .fifties: 1950...1959
            case .sixties: 1960...1969
            case .seventies: 1970...1979
            case .eighties: 1980...1989
            case .later: 1990...2030
            }
        }
    }

    /// The vault's state, as the rail shows it.
    enum Status: Equatable {
        case off, checking, up(PublicDomainArchive.Health), unreachable(String)
    }

    /// Whether the preview player streams the whole film (seeked to the shot) or only the isolated shot cut.
    enum PlayMode: String, CaseIterable, Identifiable {
        case full, shot
        var id: String { rawValue }
        var title: String {
            switch self {
            case .full: "Full Film"
            case .shot: "Selected Shot"
            }
        }
    }

    @Published var text = ""
    @Published var mode: PublicDomainArchive.Mode = .hybrid { didSet { if mode != oldValue { searchSoon(now: true) } } }
    @Published var playMode: PlayMode = .full { didSet { if playMode != oldValue { loadPlayer() } } }
    @Published var collection: String? { didSet { if collection != oldValue { searchSoon(now: true) } } }
    @Published var era: Era = .any { didSet { if era != oldValue { searchSoon(now: true) } } }
    @Published private(set) var shots: [PublicDomainArchive.Shot] = []
    @Published private(set) var searching = false
    /// What went wrong with the last search, in plain words.
    @Published private(set) var problem: String?
    @Published private(set) var status: Status = .checking
    @Published private(set) var stats: PublicDomainArchive.Stats?
    @Published var selection: String? { didSet { if selection != oldValue { loadSource() } } }
    /// The chosen shot's film, once read.
    @Published private(set) var source: PublicDomainArchive.Source?
    /// Saving the chosen shot: what it's doing, and where the last one went.
    @Published private(set) var saving: String?
    @Published private(set) var saved: [String: URL] = [:]
    let player = AVPlayer()

    /// The vault's address, as Settings has it (`FindGoodSettings.publicDomainURL`).
    var base: String { FindGoodSettings().publicDomainURL }
    var isOff: Bool { base.isEmpty }
    var isBrowsingRecent: Bool { text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var selected: PublicDomainArchive.Shot? { shots.first { $0.id == selection } }

    private var vaultTask: Task<Void, Never>?
    private var vaultGeneration = 0
    private var searchTask: Task<Void, Never>?
    private var sourceTask: Task<Void, Never>?
    private var generation = 0
    private var loadedPlayerURL: URL?

    // MARK: The vault

    /// Asks the vault how it is and what it holds (the rail's status and collections).
    func checkVault() {
        vaultTask?.cancel()
        vaultGeneration += 1
        let gen = vaultGeneration
        guard !isOff else {
            searchTask?.cancel()
            sourceTask?.cancel()
            generation += 1
            player.pause()
            player.replaceCurrentItem(with: nil)
            loadedPlayerURL = nil
            shots = []; problem = nil; searching = false; selection = nil; source = nil
            status = .off; stats = nil
            return
        }
        status = .checking
        let base = base
        vaultTask = Task { [weak self] in
            do {
                let health = try await PublicDomainArchive.health(baseURL: base)
                guard let self, !Task.isCancelled, self.vaultGeneration == gen else { return }
                self.status = .up(health)
                if self.shots.isEmpty && !self.searching { self.searchSoon(now: true) }
                let stats = try? await PublicDomainArchive.stats(baseURL: base)
                guard !Task.isCancelled, self.vaultGeneration == gen else { return }
                self.stats = stats
            } catch {
                guard let self, !Task.isCancelled, self.vaultGeneration == gen else { return }
                self.status = .unreachable(Self.words(error))
            }
        }
    }

    static func words(_ error: Error) -> String {
        if let url = error as? URLError {
            switch url.code {
            case .timedOut, .cannotFindHost, .cannotConnectToHost, .notConnectedToInternet, .networkConnectionLost, .dnsLookupFailed:
                return "Warehouse isn't answering. It is only reachable on the tailnet: check Tailscale is connected."
            default: return url.localizedDescription
            }
        }
        return error.localizedDescription
    }

    // MARK: Searching

    /// Searches again a moment after typing stops (or now, for a filter or Return).
    /// When the search field is empty, pre-populates the grid with recent shots so the vault is immediately browsable.
    func searchSoon(now: Bool = false) {
        searchTask?.cancel()
        generation += 1
        let query = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !isOff else {
            shots = []; problem = nil; searching = false; selection = nil
            return
        }
        let generation = generation, base = base, mode = mode, years = era.years, selectedCollection = collection, collections = selectedCollection.map { [$0] } ?? []
        searching = true
        searchTask = Task { [weak self] in
            if !now && !query.isEmpty { try? await Task.sleep(for: .milliseconds(350)) }
            guard !Task.isCancelled else { return }
            do {
                let found: [PublicDomainArchive.Shot]
                if query.isEmpty {
                    found = try await PublicDomainArchive.recent(years: years, collection: selectedCollection, count: 60, baseURL: base)
                } else {
                    found = try await PublicDomainArchive.search(query, years: years, mode: mode, collections: collections, count: 60, baseURL: base)
                }
                guard let self, !Task.isCancelled, self.generation == generation else { return }
                self.shots = found
                self.problem = nil
                if self.selection == nil || !found.contains(where: { $0.id == self.selection }) { self.selection = found.first?.id }
                if case .unreachable = self.status { self.checkVault() }
            } catch {
                guard let self, self.generation == generation, !Task.isCancelled else { return }
                self.shots = []
                self.selection = nil
                self.problem = Self.words(error)
                if error is URLError { self.status = .unreachable(Self.words(error)) }
            }
            if let self, self.generation == generation { self.searching = false }
        }
    }

    func clear() { text = ""; collection = nil; era = .any; searchSoon(now: true) }

    // MARK: The chosen shot

    /// Reads the chosen shot's film (its transcript and provenance) and loads it into the preview player.
    private func loadSource() {
        sourceTask?.cancel()
        source = nil
        loadPlayer()
        guard let shot = selected else { return }
        let base = shot.base, slug = shot.sourceSlug, id = shot.id
        sourceTask = Task { [weak self] in
            let source = try? await PublicDomainArchive.fetchSource(slug: slug, baseURL: base)
            guard let self, !Task.isCancelled, self.selection == id else { return }
            self.source = source
        }
    }

    /// Loads either the full film (seeked to `shot.start` so you can watch past the cut and scrub) or the isolated shot.
    private func loadPlayer() {
        player.pause()
        guard let shot = selected else {
            player.replaceCurrentItem(with: nil)
            loadedPlayerURL = nil
            return
        }
        switch playMode {
        case .full:
            guard let url = shot.sourceDownloadURL ?? PublicDomainArchive.sourceDownload(base: shot.base, slug: shot.sourceSlug) else {
                player.replaceCurrentItem(with: nil)
                loadedPlayerURL = nil
                return
            }
            if loadedPlayerURL != url {
                loadedPlayerURL = url
                player.replaceCurrentItem(with: AVPlayerItem(url: url))
            }
            let target = CMTime(seconds: max(0, shot.start), preferredTimescale: 600)
            player.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero)
        case .shot:
            guard let url = PublicDomainArchive.clipDownload(base: shot.base, id: shot.id, pad: 0) else {
                player.replaceCurrentItem(with: nil)
                loadedPlayerURL = nil
                return
            }
            loadedPlayerURL = url
            player.replaceCurrentItem(with: AVPlayerItem(url: url))
        }
    }

    /// Saves the chosen shot (cut with two seconds either side) into `folder`, named from its film; the Overlay
    /// library's Yours folder takes it in with its provenance kept in the name and credit.
    func save(_ shot: PublicDomainArchive.Shot, into folder: URL, done: @escaping (Result<URL, Error>) -> Void) {
        saving = "Saving \(shot.sourceTitle)…"
        let stem = Self.filename(shot)
        Task { [weak self] in
            do {
                let destination = Self.unique(folder.appendingPathComponent(stem + ".mp4"))
                let download = try await PublicDomainArchive.downloadClip(shotId: shot.id, baseURL: shot.base, to: destination)
                self?.saved[shot.id] = download.file
                self?.saving = nil
                done(.success(download.file))
            } catch {
                self?.saving = nil
                done(.failure(error))
            }
        }
    }

    /// "Public Domain - Aeronautics and Space Report 1977 (806-810)".
    static func filename(_ shot: PublicDomainArchive.Shot) -> String {
        let title = shot.sourceTitle.replacingOccurrences(of: "[/\\\\:*?\"<>|\\n\\r\\t]+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
        return "\(PublicDomainArchive.publisher) - \(title.prefix(90)) (\(Int(shot.start))-\(Int(shot.end.rounded(.up))))"
    }

    static func unique(_ url: URL) -> URL {
        var candidate = url, n = 2
        let stem = url.deletingPathExtension().lastPathComponent, ext = url.pathExtension, folder = url.deletingLastPathComponent()
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = folder.appendingPathComponent("\(stem) \(n).\(ext)")
            n += 1
        }
        return candidate
    }

    /// Strips basic HTML markup (e.g. Internet Archive `<br />` and `<a>` tags) for plain-text display.
    static func plainText(_ html: String) -> String {
        html
            .replacingOccurrences(of: #"<br\s*/?>"#, with: "\n", options: [.regularExpression, .caseInsensitive])
            .replacingOccurrences(of: #"<[^>]+>"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// For snapshots and tests: these results, without asking the vault.
    func showFixture(_ shots: [PublicDomainArchive.Shot], text: String, health: PublicDomainArchive.Health?, stats: PublicDomainArchive.Stats? = nil) {
        searchTask?.cancel()
        self.text = text
        self.shots = shots
        status = health.map { .up($0) } ?? .unreachable("Warehouse isn't answering.")
        self.stats = stats
        selection = shots.first?.id
    }
}
