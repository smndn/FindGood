import SwiftUI
import AVFoundation
import FindGoodKit

/// The Music library (MUSIC_LIBRARY.md): the folder chosen for it, else the `Music` library CutGood makes beside the
/// Overlay library. What CutGood files in its `Made/` is taken in on its own (`MusicTakeIn`), on launch and whenever
/// that folder changes, and the Music tab searches it.
@MainActor
final class MusicShelf: ObservableObject {
    /// The folder chosen for the Music library (`music` in FindGood's settings); nil to look beside the Overlay library.
    @Published private(set) var chosenURL: URL?
    /// The Music library in use, if any, what it says it is, and whether its drive is there.
    @Published private(set) var library: Library?
    @Published private(set) var info: LibraryInfo?
    @Published private(set) var connected = false
    /// Every track on the drive, newest first; nil until the library has been read.
    @Published private(set) var tracks: [ClipRecord]?
    @Published var query = MusicQuery() { didSet { if query != oldValue { refresh() } } }
    /// The tracks the search and filters leave, newest first.
    @Published private(set) var shown: [ClipRecord] = []
    /// How many each filter value would leave, given the others.
    @Published private(set) var useCounts: [MusicQuery.Use: Int] = [:]
    @Published private(set) var makers: [(name: String, count: Int)] = []
    @Published var selection: String?
    /// What the take-in is doing, in plain words ("Taking in 2 tracks…"); nil when it has nothing to do.
    @Published private(set) var status: String?
    let player = MusicPlayer()

    private var texts: [String: String] = [:]
    private var takeIn: MusicTakeIn?
    private var watch: OwnMediaWatch?
    private var takeInRoot: URL?
    private var beside: [URL?] = []
    private var locating = 0

    init() {
        if let path = UserDefaults.standard.string(forKey: "music") { chosenURL = URL(fileURLWithPath: path, isDirectory: true) }
    }

    var selectedTrack: ClipRecord? { shown.first { $0.id == selection } }

    /// A track's file in the library.
    func fileURL(_ record: ClipRecord) -> URL? { library.flatMap { MusicTracks.fileURL(record, in: $0) } }

    // MARK: Finding the library

    /// Finds the Music library again (the libraries or the drives changed), off the main thread. A library that is new
    /// or newly connected is read, and its take-in started.
    func locate(overlay: URL?, broll: URL?) {
        beside = [overlay, broll]
        locating += 1
        let generation = locating, chosen = chosenURL, beside = beside
        Task.detached(priority: .utility) { [weak self] in
            let found = MusicShelf.find(chosen: chosen, beside: beside)
            await MainActor.run { self?.located(found, generation: generation) }
        }
    }

    /// The chosen folder, else the first `Music` library beside one of `beside`.
    nonisolated static func find(chosen: URL?, beside: [URL?]) -> (library: Library, info: LibraryInfo?, connected: Bool)? {
        if let chosen {
            let library = Library(root: chosen)
            let connected = FileManager.default.fileExists(atPath: chosen.path)
            return (library, connected ? library.info() : nil, connected)
        }
        for url in beside.compactMap({ $0 }) {
            let library = Library(root: url.deletingLastPathComponent().appendingPathComponent("Music", isDirectory: true))
            if let info = library.info(), info.kind == .music { return (library, info, true) }
        }
        return nil
    }

    private func located(_ found: (library: Library, info: LibraryInfo?, connected: Bool)?, generation: Int) {
        guard generation == locating else { return }
        let usable = found.map { $0.connected && $0.info?.kind == .music } ?? false
        let changed = found?.library.root != library?.root || usable != (connected && info?.kind == .music)
        library = found?.library
        info = found?.info ?? (found?.connected == false ? info : nil)
        connected = found?.connected ?? false
        guard changed else { return }
        player.stop()
        if usable {
            tracks = nil
            refresh()
            reload()
            startTakeIn()
        } else {
            stopTakeIn()
            show([])
        }
    }

    /// Points the Music library at a folder (already labelled as one by `ReviewModel.choose`).
    func choose(_ url: URL) {
        chosenURL = url
        UserDefaults.standard.set(url.path, forKey: "music")
        locate(overlay: beside.first ?? nil, broll: beside.dropFirst().first ?? nil)
    }

    /// Where a Music library beside the Overlay library would go, when there is an Overlay library.
    var besideOverlay: URL? { (beside.first ?? nil).map { $0.deletingLastPathComponent().appendingPathComponent("Music", isDirectory: true) } }

    /// Makes the Music library beside the Overlay library, as CutGood would on its first track.
    func makeBesideOverlay() throws {
        guard let url = besideOverlay else { throw FindGoodError.invalid("Choose the Overlay library first: the Music library goes beside it.") }
        try Library(root: url).label(.music, name: "Music")
        choose(url)
    }

    // MARK: Tracks

    /// Reads the library's tracks off the main thread (only those whose files are there).
    func reload() {
        guard let library, connected else { return }
        let root = library.root
        Task.detached(priority: .userInitiated) { [weak self] in
            let records = MusicTracks.present(library.loadRecords(refreshingSnapshot: true), in: library)
            await MainActor.run {
                guard let self, self.library?.root == root else { return }
                self.show(records)
            }
        }
    }

    /// Shows these tracks (all of them; the search narrows them).
    func show(_ records: [ClipRecord]) {
        tracks = records.sorted { MusicTracks.made($0) > MusicTracks.made($1) }
        texts = Dictionary(records.map { ($0.id, MusicSearch.text($0)) }, uniquingKeysWith: { a, _ in a })
        refresh()
    }

    /// A track taken in, new or changed, shown at once (the same track again changes nothing).
    func took(_ record: ClipRecord) {
        if tracks?.contains(record) == true { return }
        var list = (tracks ?? []).filter { $0.id != record.id && $0.library?.relativePath != record.library?.relativePath }
        list.append(record)
        show(list)
    }

    /// The search again: cheap (a few hundred tracks, their words read once), so it runs as you type.
    private func refresh() {
        let all = tracks ?? []
        let text: (ClipRecord) -> String = { [texts] in texts[$0.id] ?? MusicSearch.text($0) }
        shown = MusicSearch.filter(all, query, text: text)
        var counts: [MusicQuery.Use: Int] = [:]
        for use in MusicQuery.Use.allCases {
            var other = query
            other.use = use
            counts[use] = MusicSearch.filter(all, other, text: text).count
        }
        useCounts = counts
        var anyMaker = query
        anyMaker.maker = nil
        makers = MusicSearch.makers(MusicSearch.filter(all, anyMaker, text: text))
        if selection == nil || !shown.contains(where: { $0.id == selection }) { selection = shown.first?.id }
    }

    func clearSearch() { query = MusicQuery() }

    // MARK: Taking in

    private func startTakeIn() {
        guard let library else { return }
        if takeInRoot == library.root, let takeIn {
            Task { await takeIn.look(library, because: .launch) }
            return
        }
        stopTakeIn()
        takeInRoot = library.root
        let root = library.root
        let takeIn = MusicTakeIn { event in Task { @MainActor [weak self] in self?.takeInEvent(event, root: root) } }
        self.takeIn = takeIn
        watch = OwnMediaWatch(library: library, folders: [MusicTracks.madeFolder]) { Task { await takeIn.look(library, because: .watch) } }
        Task { await takeIn.look(library, because: .launch) }
    }

    private func stopTakeIn() {
        watch?.stop()
        watch = nil
        takeIn = nil
        takeInRoot = nil
        status = nil
    }

    private func takeInEvent(_ event: MusicTakeIn.Event, root: URL) {
        guard library?.root == root else { return }
        switch event {
        case .status(let words):
            if status != words { status = words }
        case .done(let record, _):
            took(record)
        case .failed(let name, let reason):
            // Said for a while under the library's name, never as an alert: it's tried again on the next launch.
            let words = "Couldn't take in \(name): \(reason)"
            status = words
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(12))
                if self?.status == words { self?.status = nil }
            }
        }
    }

    /// For snapshots and tests: a library with these tracks, without reading a drive.
    func showFixture(_ records: [ClipRecord], library: Library, name: String = "Music") {
        locating += 1
        stopTakeIn()
        self.library = library
        info = LibraryInfo(kind: .music, name: name)
        connected = true
        show(records)
    }
}

/// One track playing at a time, for the whole tab: a row's play button starts it (stopping any other), and the
/// clock drives the scrub bar of the track that's playing.
@MainActor
final class MusicPlayer: ObservableObject {
    /// The track loaded, by record id, and whether it's playing.
    @Published var current: String?
    @Published private(set) var playing = false
    let player = AVPlayer()
    let clock = PlayerClock()
    private var status: NSKeyValueObservation?

    init() {
        status = player.observe(\.timeControlStatus, options: [.new]) { [weak self] player, _ in
            let playing = player.timeControlStatus != .paused
            Task { @MainActor in if self?.playing != playing { self?.playing = playing } }
        }
    }

    func isPlaying(_ id: String) -> Bool { current == id && playing }

    /// Plays this track from where it was, or pauses it; another track stops the one playing.
    func toggle(_ id: String, file: URL) {
        if current == id, player.currentItem != nil {
            clock.toggle()
            return
        }
        player.replaceCurrentItem(with: AVPlayerItem(url: file))
        current = id
        clock.attach(player)
        player.play()
    }

    func pause() { player.pause() }

    func stop() {
        player.pause()
        player.replaceCurrentItem(with: nil)
        clock.detach()
        current = nil
    }
}
