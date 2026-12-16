import SwiftUI
import AppKit
import FindGoodKit
import CutGoodCore

/// Everything both windows share: the two libraries and their records, the drives, and the jobs.
/// The Search window shows a library through `search`; the Gather window brings footage in
/// (from the archive into B-roll, from the web into Overlay) and reviews it through `review`.
/// The two libraries never mix. Runs belong to the app, so closing Gather doesn't stop them.
@MainActor
final class ReviewModel: ObservableObject {
    enum GatherTab: String, Hashable { case archive, web }
    enum IngestPage: Hashable { case send, trips, review }

    let search = Results(surface: .search)
    let review = Results(surface: .review)
    /// The Music library and the Music tab (`MusicShelf`): music, never footage, so kept apart from both libraries.
    let music = MusicShelf()
    /// The Public Domain tab (`PublicDomainShelf`): the private vault on Warehouse, searched over the tailnet.
    let publicDomain = PublicDomainShelf()
    @Published var gatherTab: GatherTab = .archive
    @Published var ingestPage: IngestPage = .trips { didSet { if ingestPage == .review, trips.isEmpty { scanSource() } } }

    @Published var libraryURL: URL? { didSet { UserDefaults.standard.set(libraryURL?.path, forKey: "library"); frames.removeAll(); reload() } }
    @Published var overlayURL: URL? { didSet { UserDefaults.standard.set(overlayURL?.path, forKey: "overlay"); frames.removeAll(); reloadOverlay() } }
    @Published var sourceURL: URL? { didSet { UserDefaults.standard.set(sourceURL?.path, forKey: "source"); refreshDrives() } }
    @Published private(set) var records: [ClipRecord] = [] { didSet { brollIds = Set(records.map(\.id)); recordsChanged(.broll) } }
    @Published var overlayRecords: [ClipRecord] = [] { didSet { overlayIds = Set(overlayRecords.map(\.id)); recordsChanged(.overlay) } }
    /// The clips changed since the catalog was last brought up to date, when every change came with them (`changing`);
    /// nil when one didn't (the catalog then compares each clip, cheaply, rather than trusting the list).
    private var catalogHints: [LibraryInfo.Kind: Set<String>?] = [:]
    private var hinting: (kind: LibraryInfo.Kind, ids: Set<String>)?

    /// Changes `kind`'s records saying which clips change, so the search catalog refiles only those.
    func changing(_ kind: LibraryInfo.Kind, _ ids: Set<String>, _ body: () -> Void) {
        hinting = (kind, ids)
        body()
        hinting = nil
    }
    @Published private(set) var brollInfo: LibraryInfo?
    @Published private(set) var overlayInfo: LibraryInfo?
    /// How many clips (and bytes) each review shelf holds, and each library on its drive; worked out
    /// when the records change, not per draw.
    @Published private(set) var stats: [Results.Shelf: ShelfStat] = [:]
    @Published private(set) var onDrive: [LibraryInfo.Kind: ShelfStat] = [:]
    /// Clips on the Overlay library's Memes shelf (the Memes tab); `onDrive[.overlay]` counts the rest.
    @Published private(set) var memeCount = 0
    /// What the take-in of your own files is doing, in plain words ("Describing 2 of your files…"), or the
    /// link being saved from Paste a Link; nil when neither is.
    @Published var takeInStatus: String?
    /// Takes in what lands in the Overlay library's `Yours/` and `Memes/` (`TakeIn`), and the watch on them.
    var takeIn: TakeIn?
    var ownMediaWatch: OwnMediaWatch?
    var takeInRoot: URL?
    @Published private(set) var classifiedBytes: Int64 = 0
    /// Which drives are connected, checked off the main thread (a sleeping disk can take seconds).
    @Published private(set) var drives = Drives()
    /// A run from outside the app (the overnight command line) holding the B-roll library, if any.
    @Published private(set) var outsideRun: RunLock.Holder?
    @Published var brief: Brief = .aviation
    @Published private(set) var overlayBrief: Brief = .aviation
    /// The archive job running now, by its title ("Classifying 3 trips…"); nil when none is.
    @Published private(set) var job: String?
    /// The archive job as it goes (or as it ended), for the job bar: watched apart from the model, so
    /// a clip finishing redraws the bar, not Gather.
    let jobWatch = Watch<ArchiveJob?>(nil)
    /// Every step of the archive jobs, each with its time (Show Log).
    let jobLog = ProcessLog()
    /// Something that went wrong and needs saying, shown once.
    @Published var alert: String?
    private var runStarted = Date()
    /// When the trips' counts were last worked out during a run: again every few seconds, not per clip.
    private var tripsSummarised = Date.distantPast
    // Settings, remembered between launches. Opus 5.5 at medium measured best (docs/MODEL_COMPARISON.md).
    // The keys are `FindGoodSettings`'s, shared with the Settings window.
    @Published var model = FindGoodSettings().classifierModel {
        didSet { if model != oldValue { FindGoodSettings().classifierModel = model } }
    }
    @Published var effort = FindGoodSettings().classifierEffort {
        didSet { if effort != oldValue { FindGoodSettings().classifierEffort = effort } }
    }
    /// The classifier's CLI, model and effort together, for the pickers (Settings and Gather).
    var classifier: AIChoice {
        get { FindGoodSettings().classifier }
        set {
            FindGoodSettings().classifier = newValue
            model = newValue.model
            effort = newValue.effort ?? .medium
            objectWillChange.send()
            refreshTakeInDescriber()
        }
    }
    /// Each job's backup at a usage limit (`FindGoodSettings.backup`), for the pickers.
    func backup(_ job: FindGoodModels.Job) -> AIChoice { FindGoodSettings().backup(job) }
    func setBackup(_ choice: AIChoice?, for job: FindGoodModels.Job) {
        objectWillChange.send()
        FindGoodSettings().setBackup(choice, for: job)
    }
    @Published var sheetPlan = SheetPlan(rawValue: UserDefaults.standard.string(forKey: "sheetPlan") ?? "") ?? .paged {
        didSet { UserDefaults.standard.set(sheetPlan.rawValue, forKey: "sheetPlan") }
    }
    /// When the chosen service hits its usage limit, carry on with the other subscription.
    @Published var useFallback = FindGoodSettings().useFallback {
        didSet { FindGoodSettings().useFallback = useFallback; if useFallback != oldValue { refreshTakeInDescriber() } }
    }
    @Published var jobs = max(1, UserDefaults.standard.integer(forKey: "jobs") == 0 ? 6 : UserDefaults.standard.integer(forKey: "jobs")) {
        didSet { UserDefaults.standard.set(jobs, forKey: "jobs") }
    }

    /// The source's trips and how far each has got; filled by `scanSource`.
    @Published private(set) var trips: [TripSummary] = []
    @Published private(set) var scanning = false
    @Published var chosenTrips: Set<String> = []
    private var sourceFiles: [SourceFile] = []
    private var task: Task<Void, Never>?
    let frames = FrameStore()
    private var overlayIds: Set<String> = []
    private var brollIds: Set<String> = []
    private var reloadGeneration = 0
    var overlayReloadGeneration = 0
    private(set) var catalogs: [LibraryInfo.Kind: SearchCatalog] = [:]
    private var pendingRecordChanges: Set<LibraryInfo.Kind> = []
    private var recordChangeTask: Task<Void, Never>?
    private var catalogRevisions: [LibraryInfo.Kind: Int] = [:]
    private let reviewWrites = DispatchQueue(label: "org.cutgood.findgood.review-writes", qos: .userInitiated)
    private var reviewRevisions: [String: Int] = [:]
    var foundRecordsTask: Task<Void, Never>?
    var foundRecordsGeneration = 0
    var findRunGeneration = 0
    private var statsTask: Task<Void, Never>?
    private var catalogTasks: [LibraryInfo.Kind: Task<Void, Never>] = [:]
    private var perClipByModel: [String: (tokens: Int, cost: Double)] = [:]

    struct ShelfStat: Equatable, Sendable {
        var count = 0
        var bytes: Int64 = 0
    }

    struct Drives: Equatable {
        var broll = false
        var overlay = false
        var source = false
    }
    private(set) var vocabularies: [LibraryInfo.Kind: QueryVocabulary] = [:]

    /// Find projects on the Overlay drive, newest first.
    @Published var projects: [FindProject] = []
    @Published var projectId: String? { didSet { if projectId != oldValue { saveProjectsNow(); selectedBeat = nil; selectedOption = nil; refreshOwnFootage() } } }
    /// Edits waiting to be written, one per project, so one project's typing never drops another's.
    private var pendingSaves: [String: Task<Void, Never>] = [:]
    /// Which part of the chosen project shows: its script, its beats, or the footage found.
    @Published var projectPage: ProjectPage = .script
    @Published var selectedBeat: String?
    /// The option (a candidate id) chosen under the selected beat.
    @Published var selectedOption: String?
    /// A Find run (beats or a hunt): what it is ("Hunting…"), when it started, and how the last one ended.
    @Published var findJob: String?
    @Published var findStarted: Date?
    @Published var findOutcome: String?
    @Published var findPaused: String?
    /// What it has said, each line with its time (Show Log), and the hunt's live board: watched apart,
    /// so a note or a download's bytes redraw the Find bar, not the project.
    let findLog = ProcessLog()
    let findLive = Watch<FindRun.Live?>(nil)
    /// Sites resting after they asked FindGood to slow down, and until when.
    @Published var resting: [String: Date] = [:]
    /// Sites resting on every route, whose clips the hunt parked for later, and until when.
    @Published var parked: [String: Date] = [:]
    /// Your own B-roll that could serve each beat of the chosen project.
    @Published var ownFootage: [String: [SearchHit]] = [:]
    var findTask: Task<Void, Never>?
    var findBook: ProjectBook?
    var findProjectId: String?
    /// The project a Good Junk worker is hunting for CutGood right now: shown live, not edited meanwhile.
    @Published var workerProjectId: String?
    var ownFootageTask: Task<Void, Never>?
    /// `--beat B012`: the beat to show once the Overlay library has loaded, for checking layouts.
    var launchBeat: String?
    /// `--hunt B004,B009`: hunt those beats once the Overlay library has loaded (checking the app's hunt end to end).
    var launchHunt: Set<String>?
    /// Other ways out to the web, named and in order, used when a site makes this Mac rest (the
    /// Download routes sheet). The command-line worker reads the same list.
    @Published var routes = DownloadPreferences.routes {
        didSet { Route.save(routes) }
    }
    /// How long one hunt may run before it finishes with what it has
    /// (`defaults write org.cutgood.findgood huntDeadlineHours 3`).
    var huntDeadline: TimeInterval {
        let hours = UserDefaults.standard.double(forKey: "huntDeadlineHours")
        return hours > 0 ? hours * 3600 : FindRun.Options().deadline
    }
    /// Browser whose YouTube sign-in the fetcher borrows, if any.
    @Published var cookiesFrom = UserDefaults.standard.string(forKey: "cookiesFrom") ?? "" {
        didSet { UserDefaults.standard.set(cookiesFrom, forKey: "cookiesFrom") }
    }

    enum ProjectPage: String, Hashable { case script, beats, footage }

    /// Who searches the web for footage, and who breaks scripts and checks what's found.
    @Published var finder = FindGoodSettings().finder { didSet { FindGoodSettings().finder = finder } }
    @Published var checker = FindGoodSettings().checker { didSet { FindGoodSettings().checker = checker } }
    /// Who checks each clip found against its beats (quicker than the checker).
    @Published var clipCheck = FindGoodSettings().clipCheck { didSet { FindGoodSettings().clipCheck = clipCheck } }
    /// Sorts and describes shots (docs/SHOT_LANGUAGE.md), and whether new downloads' shots are described after each hunt.
    @Published var shots = FindGoodSettings().shots { didSet { FindGoodSettings().shots = shots } }
    @Published var describeNewShots = FindGoodSettings().describeNewShots { didSet { FindGoodSettings().describeNewShots = describeNewShots } }
    /// Finder requests at once, 1–4.
    @Published var webSearches = FindGoodSettings().webSearches { didSet { FindGoodSettings().webSearches = webSearches } }
    /// The private Public Domain vault's address (`http://warehouse:8082`); empty turns it off.
    @Published var publicDomainURL = FindGoodSettings().publicDomainURL {
        didSet {
            let normalized = PublicDomainArchive.normalized(publicDomainURL)
            FindGoodSettings().publicDomainURL = normalized
            publicDomain.checkVault()
        }
    }
    /// The models each CLI offers on this Mac (`CLIModelStore`, the list CutGood shares, kept on disk
    /// with when it was asked), and whether each CLI is installed and signed in.
    @Published var modelLists: [VisionCLI: CLIModelList] = CLIModelStore.current()
    @Published var aiModels: [VisionCLI: [CLIModel]] = CLIModelStore.current().mapValues(\.models)
    @Published var aiReady: [VisionCLI: Bool] = [:]
    @Published var refreshingModels = false

    /// Asks both CLIs what they offer, in the background, and saves it. At launch only when the saved
    /// lists are more than a day old (`always: false`); a Settings window or Refresh always asks.
    func loadModels(always: Bool = true) {
        guard !refreshingModels, always || CLIModelStore.needsRefresh(modelLists) else { return }
        refreshingModels = true
        Task.detached { [weak self] in
            var found: [VisionCLI: CodexInstallation?] = [:], ready: [VisionCLI: Bool] = [:]
            for cli in VisionCLI.asked {
                let installation = await CodexVision.detect(cli)
                found[cli] = .some(installation)
                ready[cli] = installation?.isReady == true
            }
            let lists = await CLIModelStore.refresh(found), readiness = ready
            await MainActor.run {
                let changed = self?.aiReady != readiness
                self?.modelLists = lists
                self?.aiModels = lists.mapValues(\.models)
                self?.aiReady = readiness
                self?.refreshingModels = false
                // A CLI signed in or out: the take-in describes with what's there now.
                if changed { self?.refreshTakeInDescriber() }
            }
        }
    }

    init(startup: Bool = true) {
        search.app = self
        review.app = self
        guard startup else { return }
        let defaults = UserDefaults.standard
        let arguments = CommandLine.arguments
        func argument(_ name: String) -> String? { arguments.firstIndex(of: name).flatMap { arguments.indices.contains($0 + 1) ? arguments[$0 + 1] : nil } }
        if let path = argument("--source") ?? defaults.string(forKey: "source") { sourceURL = URL(fileURLWithPath: path, isDirectory: true) }
        if let path = argument("--library") ?? defaults.string(forKey: "library") { libraryURL = URL(fileURLWithPath: path, isDirectory: true) }
        if let path = argument("--overlay") ?? defaults.string(forKey: "overlay") { overlayURL = URL(fileURLWithPath: path, isDirectory: true) }
        reload()
        reloadOverlay()
        // For checking layouts from the command line: `--search qantas --filter airlines=IndiGo --clips --gather web`.
        if let text = argument("--search") { search.query.text = text }
        if let filter = argument("--filter") {
            let parts = filter.split(separator: "=", maxSplits: 1).map(String.init)
            if parts.count == 2 { search.query.chosen[parts[0]] = [parts[1]] }
        }
        if arguments.contains("--clips") { search.showShots = false }
        if arguments.contains("--overlay-tab") { search.library = .overlay }
        if arguments.contains("--music-tab") { search.scope = .music }
        if arguments.contains("--public-domain-tab") { search.scope = .publicDomain }
        if let tab = argument("--gather").flatMap(GatherTab.init(rawValue:)) { gatherTab = tab }
        if arguments.contains("--review") { ingestPage = .review }
        if arguments.contains("--send-home") { ingestPage = .send }
        if let page = argument("--project-page").flatMap(ProjectPage.init(rawValue:)) { projectPage = page }
        launchBeat = argument("--beat")
        launchHunt = argument("--hunt").map { Set($0.uppercased().split(separator: ",").map(String.init)) }
        if let tier = argument("--tier").flatMap(Tier.init(rawValue:)) { ingestPage = .review; review.shelf = .tier(tier) }
        refreshDrives()
        watchDrives()
        loadModels(always: false)
        if let text = argument("--typing-benchmark") { typingBenchmark(text) }
        if let count = argument("--memory-benchmark").flatMap(Int.init) { memoryBenchmark(count) }
        // Find edits still waiting to be written go to the drive before the app quits.
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.saveProjectsNow(); self?.flushReviewWrites() }
        }
    }

    var library: Library? { libraryURL.map(Library.init(root:)) }
    var overlayLibrary: Library? { overlayURL.map(Library.init(root:)) }

    /// Nil when loaded; otherwise what the loader is doing, shown instead of an empty window.
    @Published private(set) var loading: String?
    /// When the loading started, for its time so far.
    private(set) var loadingSince: Date?

    /// Loads the records off the main thread (a spinning drive can take a while), then shows them
    /// and refreshes the snapshot for next time. Reading never writes anything else.
    func reload() {
        catalogTasks[.broll]?.cancel()
        reloadGeneration += 1
        let generation = reloadGeneration
        guard let library else { records = []; brollInfo = nil; loading = nil; catalogs[.broll] = nil; return }
        let url = libraryURL
        let reviewWrites = reviewWrites
        // Nothing here touches the drive on the main thread: macOS can hold a first read of an
        // external drive while it asks for permission, and the window must still draw meanwhile.
        loading = "Opening the library… If macOS asks for access to the drive, click Allow."
        loadingSince = Date()
        Task.detached { [self] in
            // A reload must observe all reviews accepted before it was requested.
            reviewWrites.sync {}
            let info = library.info()
            let brief = library.savedBrief()
            let loaded = library.loadRecords(refreshingSnapshot: true) { note in Task { @MainActor in
                guard self.reloadGeneration == generation, self.libraryURL == url else { return }
                self.loading = note
            } }
            // Hints use the catalog's merged names, so a chip always matches its filter.
            let catalog = SearchCatalog(records: loaded, brief: brief)
            let vocabulary = QueryVocabulary(catalog: catalog)
            await MainActor.run {
                // Another library was chosen while this one loaded.
                guard self.libraryURL == url, self.reloadGeneration == generation else { return }
                self.brollInfo = info
                self.brief = brief
                self.vocabularies[.broll] = vocabulary
                self.catalogs[.broll] = catalog
                self.records = loaded
                self.loading = nil
                self.summariseTrips()
                self.refreshDrives()
                self.refreshOwnFootage()
            }
        }
    }

    /// A Find project a Good Junk worker is hunting, as it now stands: shown live in the rail and the project view.
    func showWorkerProject(_ project: FindProject) {
        if let index = projects.firstIndex(where: { $0.id == project.id }) { projects[index] = project }
        else { projects.insert(project, at: 0) }
    }

    func reloadOverlay() {
        invalidateFindRun()
        catalogTasks[.overlay]?.cancel()
        overlayReloadGeneration += 1
        let generation = overlayReloadGeneration
        guard let overlay = overlayLibrary else { overlayRecords = []; overlayInfo = nil; projects = []; catalogs[.overlay] = nil; return }
        let url = overlayURL
        Task.detached { [self] in
            let info = overlay.info()
            let brief = overlay.savedBrief()
            let loaded = overlay.loadRecords(refreshingSnapshot: true)
            // Hints use the catalog's merged names, so a chip always matches its filter.
            let catalog = SearchCatalog(records: loaded, brief: brief)
            let vocabulary = QueryVocabulary(catalog: catalog)
            let projects = FindProjects(library: overlay).all()
            await MainActor.run {
                guard self.overlayURL == url, self.overlayReloadGeneration == generation else { return }
                self.overlayInfo = info
                self.overlayBrief = brief
                self.vocabularies[.overlay] = vocabulary
                self.catalogs[.overlay] = catalog
                self.overlayRecords = loaded
                self.projects = projects
                if self.projectId == nil || !projects.contains(where: { $0.id == self.projectId }) { self.projectId = projects.first?.id }
                if let beat = self.launchBeat {
                    self.selectedBeat = beat
                    self.selectedOption = self.project?.options(for: beat).first?.candidate.id
                    self.launchBeat = nil
                }
                if let beats = self.launchHunt {
                    self.launchHunt = nil
                    self.hunt(beats: beats)
                }
                self.refreshDrives()
                self.refreshOwnFootage()
                self.startTakeIn()
            }
        }
    }

    /// Points B-roll, Overlay or Music at a folder. An empty folder becomes that library; a library of
    /// another kind is refused, because they never mix.
    func choose(_ kind: LibraryInfo.Kind) {
        let title = switch kind {
        case .broll: "Choose the B-roll library (your own footage)"
        case .overlay: "Choose the Overlay library (footage found online)"
        case .music: "Choose the Music library (the music CutGood makes)"
        }
        guard let url = chooseFolder(title) else { return }
        let chosen = Library(root: url)
        if let info = chosen.info(), info.kind != kind {
            alert = "\(url.lastPathComponent) is the \(info.kind.title) library. The libraries stay separate, so pick another folder."
            return
        }
        // Labelled now, unless it is a B-roll library from before labels (that is written on its next run).
        if !FileManager.default.fileExists(atPath: chosen.infoURL.path), kind == .overlay || chosen.info() == nil {
            do { try chosen.label(kind) } catch { alert = error.localizedDescription; return }
        }
        switch kind {
        case .broll: libraryURL = url
        case .overlay: overlayURL = url
        case .music: music.choose(url)
        }
    }

    // MARK: A clip opened by a link

    /// A link that came while a library was still opening: it is tried again once records are in.
    private var pendingLink: ClipLink?

    /// Opens the clip a link names (CutGood's Open in FindGood) in Search: its library, the clip in
    /// the detail pane, playing from the link's moment. A clip in neither library says so.
    func open(_ link: ClipLink) {
        for kind in link.kinds {
            if let record = link.record(in: kind == .broll ? records : overlayRecords) {
                pendingLink = nil
                search.open(record, in: kind, shot: link.shot(in: record), seconds: link.seconds)
                return
            }
        }
        if loading != nil || (library != nil && catalogs[.broll] == nil) || (overlayLibrary != nil && catalogs[.overlay] == nil) {
            pendingLink = link
            return
        }
        pendingLink = nil
        search.openMissing(link)
    }

    // MARK: Searching

    /// The library a record belongs to.
    func library(of kind: LibraryInfo.Kind) -> Library? {
        switch kind {
        case .broll: library
        case .overlay: overlayLibrary
        case .music: music.library
        }
    }

    /// Records changed: search again at once, and prepare them for searching again in the
    /// background (only needed when clips were added or classified, not for a keep or reject).
    private func recordsChanged(_ kind: LibraryInfo.Kind) {
        if let hinting, hinting.kind == kind {
            if case .some(.some(let known)) = catalogHints[kind] { catalogHints[kind] = .some(known.union(hinting.ids)) }
            else if catalogHints[kind] == nil { catalogHints[kind] = .some(hinting.ids) }
        } else {
            catalogHints[kind] = .some(nil)
        }
        if let link = pendingLink { DispatchQueue.main.async { [weak self] in if self?.pendingLink == link { self?.open(link) } } }
        catalogTasks[kind]?.cancel()
        pendingRecordChanges.insert(kind)
        guard recordChangeTask == nil else { return }
        recordChangeTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(200))
            guard !Task.isCancelled else { return }
            self?.flushRecordChanges()
        }
    }

    func flushRecordChanges() {
        recordChangeTask?.cancel()
        recordChangeTask = nil
        let changes = pendingRecordChanges
        pendingRecordChanges = []
        guard !changes.isEmpty else { return }
        search.refresh()
        review.refresh()
        refreshStats()
        for kind in changes { rebuildCatalog(kind) }
    }

    /// Brings the catalog up to the records: only the clips that changed are refiled (`SearchCatalog.update`), in the
    /// background; a newer update supersedes an older one still waiting.
    private func rebuildCatalog(_ kind: LibraryInfo.Kind) {
        let current = kind == .broll ? records : overlayRecords
        // Nil: some change didn't say which clips, so the catalog compares them all (a pointer comparison each).
        let hint: Set<String>? = catalogHints.removeValue(forKey: kind) ?? nil
        guard let catalog = catalogs[kind] else { return }
        let root = library(of: kind)?.root
        let revision = (catalogRevisions[kind] ?? 0) + 1
        catalogRevisions[kind] = revision
        catalogTasks[kind] = Task.detached(priority: .utility) { [weak self] in
            let changed = catalog.update(current, changed: hint, revision: revision)
            guard changed.changed + changed.removed > 0 else { return }
            let vocabulary = QueryVocabulary(catalog: catalog)
            await MainActor.run {
                guard let self else { return }
                guard self.library(of: kind)?.root == root, self.catalogRevisions[kind] == revision else { return }
                self.vocabularies[kind] = vocabulary
                if kind == .broll { self.refreshOwnFootage() }
                self.search.refresh()
                self.review.refresh()
            }
        }
    }

    /// Every shelf's size, and the classifier's measured cost a clip, in the background.
    private func refreshStats() {
        statsTask?.cancel()
        let overlay = overlayRecords, broll = records
        statsTask = Task.detached(priority: .utility) { [weak self] in
            func stat(_ clips: [ClipRecord]) -> ShelfStat { ShelfStat(count: clips.count, bytes: clips.reduce(0) { $0 + $1.source.byteSize }) }
            var stats: [Results.Shelf: ShelfStat] = [:]
            let shelves: [Results.Shelf] = Tier.allCases.map { .tier($0) } + [.kept, .library, .skipped, .problems]
            for shelf in shelves {
                guard !Task.isCancelled else { return }
                stats[shelf] = stat(Results.base(shelf, broll))
            }
            let overlayOnDrive = Results.base(.onDrive, overlay)
            let onDrive: [LibraryInfo.Kind: ShelfStat] = [.broll: stat(Results.base(.onDrive, broll)),
                                                         .overlay: stat(Results.shelved(overlayOnDrive, memes: false))]
            let memes = Results.shelved(overlayOnDrive, memes: true).count
            let classified = broll.filter { $0.classification != nil }.reduce(Int64(0)) { $0 + $1.source.byteSize }
            var perModel: [String: (tokens: Int, cost: Double)] = [:]
            let measured = Dictionary(grouping: broll.compactMap(\.classification).filter { $0.promptVersion == Classifier.promptVersion }, by: \.model)
            for (model, list) in measured {
                let tokens = list.compactMap(\.tokens), costs = list.compactMap(\.costUSD)
                perModel[model] = (tokens.isEmpty ? 9_000 : tokens.reduce(0, +) / tokens.count, costs.isEmpty ? 0 : costs.reduce(0, +) / Double(costs.count))
            }
            await MainActor.run {
                guard let self, !Task.isCancelled else { return }
                self.stats = stats
                self.onDrive = onDrive
                self.memeCount = memes
                self.classifiedBytes = classified
                self.perClipByModel = perModel
            }
        }
    }

    /// Checks which drives are connected, and whether a command-line run holds the B-roll library,
    /// off the main thread.
    func refreshDrives() {
        // The Music library sits beside the Overlay library: found again as drives come and go.
        music.locate(overlay: overlayURL, broll: libraryURL)
        let urls = (libraryURL, overlayURL, sourceURL), library = library
        Task.detached(priority: .utility) { [weak self] in
            func exists(_ url: URL?) -> Bool { url.map { FileManager.default.fileExists(atPath: $0.path) } ?? false }
            let drives = Drives(broll: exists(urls.0), overlay: exists(urls.1), source: exists(urls.2))
            let holder = library.flatMap { RunLock.holder($0) }.flatMap { $0.pid == getpid() ? nil : $0 }
            await MainActor.run {
                guard let self else { return }
                let overlayBack = drives.overlay && !self.drives.overlay
                if self.drives != drives { self.drives = drives }
                // The Overlay drive came back: a new watch on it, and a look for whatever arrived while it was away.
                if overlayBack, self.takeInRoot != nil { self.stopTakeIn(); self.startTakeIn(because: .launch) }
                // Every 15 s: only a change is published (each set redraws whatever watches the model).
                if self.outsideRun?.pid != holder?.pid || self.outsideRun?.what != holder?.what || self.outsideRun?.since != holder?.since {
                    self.outsideRun = holder
                }
            }
        }
    }

    /// Drives coming and going, and a slow check for runs from the command line.
    private func watchDrives() {
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification] {
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.refreshDrives() } }
        }
        Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(15))
                self?.refreshDrives()
            }
        }
    }

    func clipCount(_ shelf: Results.Shelf) -> Int { stats[shelf]?.count ?? 0 }
    func bytes(_ shelf: Results.Shelf) -> Int64 { stats[shelf]?.bytes ?? 0 }

    /// Development check: types `text` into the search as a person would (a key every 120 ms) and
    /// prints how long the main thread was ever held up, then quits.
    private func typingBenchmark(_ text: String) {
        Task { @MainActor in
            while records.isEmpty || catalogs[.broll] == nil { try? await Task.sleep(for: .milliseconds(100)) }
            let search = self.search
            try? await Task.sleep(for: .seconds(1))
            var gaps: [Double] = [], last = Date()
            let timer = Timer(timeInterval: 0.005, repeats: true) { _ in
                let now = Date(); gaps.append(now.timeIntervalSince(last)); last = now
            }
            RunLoop.main.add(timer, forMode: .common)
            let started = Date()
            for character in text {
                search.query.text.append(character)
                try? await Task.sleep(for: .milliseconds(120))
            }
            let typed = Date()
            while search.hits.isEmpty { try? await Task.sleep(for: .milliseconds(5)) }
            try? await Task.sleep(for: .seconds(1))
            timer.invalidate()
            let sorted = gaps.sorted()
            print(String(format: "typing benchmark: %d records, %d keys in %.1f s; longest main-thread stall %.0f ms, 99th %.0f ms; %d hits, %d filters counted",
                         records.count, text.count, typed.timeIntervalSince(started), (sorted.last ?? 0) * 1000,
                         (sorted.isEmpty ? 0 : sorted[Int(Double(sorted.count - 1) * 0.99)]) * 1000, search.hits.count, search.facetCounts.count))
            fflush(stdout)
            NSApp.terminate(nil)
        }
    }

    /// Development check: loads the thumbnails of the first `count` results, as scrolling through
    /// them would, and prints the app's memory before and after.
    private func memoryBenchmark(_ count: Int) {
        Task { @MainActor in
            let hits = { self.search.hits }
            while records.isEmpty || hits().isEmpty { try? await Task.sleep(for: .milliseconds(100)) }
            let loaded = Self.footprintMB()
            try? await Task.sleep(for: .seconds(8))
            let before = Self.footprintMB()
            print(String(format: "memory benchmark: %.0f MB as loading finished, %.0f MB settled", loaded, before))
            for hit in hits().prefix(count) {
                let index = hit.shot.flatMap { Self.frameIndex(hit.record, at: ($0.start + $0.end) / 2) } ?? 0
                _ = await loadFrame(hit.record, index: index)
            }
            print(String(format: "memory benchmark: %d records; %.0f MB loaded, %.0f MB after %d thumbnails", records.count, before, Self.footprintMB(), min(count, hits().count)))
            fflush(stdout)
            NSApp.terminate(nil)
        }
    }

    nonisolated static func footprintMB() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) } }
        return result == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : 0
    }

    // MARK: Decisions

    /// What FindGood would do if you accept its suggestion: keep the top two tiers, drop the
    /// bottom two, leave the 50/50s to you.
    static func suggestion(_ record: ClipRecord) -> ClipRecord.Review.Decision? {
        switch record.classification?.tier {
        case .definitely?, .likely?: .keep
        case .unlikely?, .reject?: .reject
        default: nil
        }
    }

    /// Records a keep or reject (Gather's Review) in the B-roll library.
    func setReview(_ decision: ClipRecord.Review.Decision?, for id: String) {
        enqueueReviews([(id, decision)], onlyUndecided: false)
    }

    /// Accepts suggestions in one ordered background transaction stream. Each write rereads the
    /// current record so classifications arriving during a slow save are never rolled back.
    func acceptSuggestions(for ids: Set<String>) {
        let decisions = records.filter { ids.contains($0.id) && $0.review == nil }
            .compactMap { record in Self.suggestion(record).map { (record.id, Optional($0)) } }
        enqueueReviews(decisions, onlyUndecided: true)
    }

    private func enqueueReviews(_ decisions: [(String, ClipRecord.Review.Decision?)], onlyUndecided: Bool) {
        guard let library, !decisions.isEmpty else { return }
        let loadGeneration = reloadGeneration
        let requests = decisions.map { id, decision in
            let revision = (reviewRevisions[id] ?? 0) + 1
            reviewRevisions[id] = revision
            return (id, decision, revision)
        }
        reviewWrites.async { [weak self] in
            var saved: [(ClipRecord, Int)] = []
            var failures: [String] = []
            do {
                try RunLock.take(library, what: "saving reviews")
                defer { RunLock.release(library) }
                for (id, decision, revision) in requests {
                    do {
                        // Read, decided and written under the catalogue's lock: a use, a copy or a hash saved meanwhile
                        // (by the home base, say) is never written over.
                        let written = try library.update(id) { record in
                            if !onlyUndecided || record.review == nil {
                                record.review = decision.map { ClipRecord.Review(decision: $0) }
                            }
                        }
                        guard let record = written else { throw FindGoodError.invalid("The clip \(id) is no longer in the library.") }
                        saved.append((record, revision))
                    } catch { failures.append(error.localizedDescription) }
                }
            } catch { failures.append(error.localizedDescription) }
            let completed = saved, errors = failures
            Task { @MainActor [weak self] in
                guard let self, self.library?.root == library.root, self.reloadGeneration == loadGeneration else { return }
                var updated = self.records
                for (record, revision) in completed where self.reviewRevisions[record.id] == revision {
                    if let index = updated.firstIndex(where: { $0.id == record.id }) {
                        // Only the durable decision belongs to this completion; newer ingest owns
                        // the rest of the UI record.
                        updated[index].review = record.review
                    }
                }
                self.changing(.broll, Set(completed.map(\.0.id))) { self.records = updated }
                self.flushRecordChanges()
                if let error = errors.first { self.alert = "Couldn't save \(errors.count) review(s): \(error)" }
            }
        }
    }

    /// A shutdown barrier: accepted reviews finish before the process exits.
    func flushReviewWrites() { reviewWrites.sync {} }

    /// Opens one trip's clips in Review.
    func openReview(trip name: String) {
        review.query = SearchQuery()
        review.query.chosen["trip"] = [name]
        gatherTab = .archive
        ingestPage = .review
        review.shelf = .tier(.definitely)
    }

    // MARK: Jobs

    /// Scans the source for trips and counts each against the library. The source is only read.
    func scanSource() {
        guard let sourceURL, !scanning else { return }
        scanning = true
        Task.detached { [self] in
            let files = (try? SourceScan.scan(root: sourceURL)) ?? []
            await MainActor.run {
                self.sourceFiles = files
                self.scanning = false
                self.summariseTrips()
            }
        }
    }

    var sourceConnected: Bool { drives.source }

    func summariseTrips() {
        trips = TripSummary.summarise(files: sourceFiles, records: records, brief: brief)
        chosenTrips = chosenTrips.filter { name in trips.contains { $0.name == name } }
    }

    /// Clips a run would send to the AI: in the chosen trips (or all), not yet classified with
    /// the current prompt and brief.
    var toClassify: Int {
        trips.filter { chosenTrips.isEmpty || chosenTrips.contains($0.name) }.reduce(0) { $0 + $1.clips - $1.classified - $1.skipped - $1.problems }
    }

    /// Tokens and API-equivalent dollars a clip, from the library's own history with the
    /// current prompt; the measured averages before there is any.
    var perClip: (tokens: Int, cost: Double) {
        let measured = perClipByModel[model]
        return (measured?.tokens ?? 9_000, measured.map(\.cost).flatMap { $0 > 0 ? $0 : nil } ?? (model.hasPrefix("claude") ? 0.10 : 0))
    }

    /// Runs the chosen trips (all when none are chosen): the free pass only, or the free pass
    /// and the AI.
    func index(localOnly: Bool = false) {
        guard let library, let sourceURL, job == nil else { return }
        if let other = outsideRun {
            var held = ArchiveJob(kind: localOnly ? .freePass : .classify, title: localOnly ? "Free pass" : "Classifying")
            held.finish("Failed: another run is working on this library (\(other.what)).")
            jobWatch.value = held
            jobLog.add("Another run is working on this library (\(other.what)). It must finish before a run starts here.", level: .error)
            return
        }
        do { try library.label(.broll) } catch { alert = error.localizedDescription; return }
        try? brief.save(library.briefURL)
        var options = Pipeline.Options()
        // The classifier's CLI, model and effort, and its backup at a usage limit, as Settings has them.
        FindGoodSettings().applyClassifier(to: &options)
        options.localOnly = localOnly
        options.sheetPlan = sheetPlan
        options.jobs = jobs
        let prefixes = trips.filter { chosenTrips.contains($0.name) }.map(\.prefix)
        let filter: (SourceFile) -> Bool = { file in prefixes.isEmpty || prefixes.contains { file.source.relativePath.hasPrefix($0) } }
        let title = (localOnly ? "Free pass: " : "Classifying ") + (prefixes.isEmpty ? sourceURL.lastPathComponent : "\(prefixes.count) trip\(prefixes.count == 1 ? "" : "s")")
        job = title + "…"
        runStarted = Date()
        let engine = (localOnly ? "This Mac only, no AI" : Self.engineWords(FindGoodSettings())) + " · \(jobs) clips at once"
        jobWatch.value = ArchiveJob(kind: localOnly ? .freePass : .classify, title: title, engine: engine, startedAt: runStarted)
        jobLog.add("Started \(title.lowercasedFirst) from \(sourceURL.path), with \(engine).")
        tripsSummarised = runStarted
        task = Task { [self] in
            do {
                try await Pipeline(library: library, options: options).run(source: sourceURL, filter: filter) { event in
                    Task { @MainActor in
                        guard self.library?.root == library.root else { return }
                        self.note(event)
                    }
                }
                try Task.checkCancellation()
                // Rebuilding SQLite prepares/inserts two rows per clip and touches the drive.
                // Keep the complete load/rebuild off the UI actor, including its final writes.
                try await Task.detached {
                    try Task.checkCancellation()
                    let everything = library.loadRecords(refreshingSnapshot: true)
                    try SearchIndex(library: library).rebuild(from: everything)
                }.value
                try Task.checkCancellation()
                guard self.library?.root == library.root else {
                    finish("Finished indexing the previous library.")
                    return
                }
                finish(localOnly ? "Free pass finished." : "Classifying finished.")
            } catch is CancellationError {
                finish("Stopped. Start it again to carry on where it left off.")
            } catch {
                finish("Failed: \(error.localizedDescription)")
            }
            summariseTrips()
        }
    }

    /// Sends one clip to the AI regardless of the pre-screen.
    func classifyAnyway(_ record: ClipRecord) {
        guard let library, job == nil, outsideRun == nil, !overlayIds.contains(record.id) else { return }
        var options = Pipeline.Options()
        FindGoodSettings().applyClassifier(to: &options)
        options.preScreen = false
        options.sheetPlan = sheetPlan
        let path = record.source.relativePath, root = URL(fileURLWithPath: record.source.root, isDirectory: true)
        job = "Classifying \(record.source.filename)…"
        runStarted = Date()
        jobWatch.value = ArchiveJob(kind: .one, title: "Classifying \(record.source.filename)", engine: Self.engineWords(FindGoodSettings()), startedAt: runStarted)
        jobLog.add("Classifying \(record.source.relativePath) whatever the pre-screen says.")
        task = Task { [self] in
            do {
                try await Pipeline(library: library, options: options).run(source: root, filter: { $0.source.relativePath == path }) { event in
                    Task { @MainActor in self.note(event) }
                }
                finish("Classified \(record.source.filename).")
            } catch {
                finish("Failed: \(error.localizedDescription)")
            }
        }
    }

    func copyKept() {
        guard let library, job == nil, outsideRun == nil else { return }
        let copier = Copier(library: library)
        let pending = copier.pending(records)
        guard !pending.isEmpty else { return }
        job = "Copying \(pending.count) clips…"
        let bytes = pending.reduce(Int64(0)) { $0 + $1.source.byteSize }
        jobWatch.value = ArchiveJob(kind: .copy, title: "Copying \(pending.count) kept clips", engine: "This Mac, into \(library.root.path)",
                                    total: pending.count, bytes: bytes)
        jobLog.add("Copying \(pending.count) kept clips (\(Format.size(bytes))) into \(library.root.path), biggest first.")
        // The model is main-actor bound and lives as long as the app, so the job holds it strongly.
        task = Task.detached { [self] in
            do {
                try RunLock.take(library, what: "copying")
                do {
                    defer { RunLock.release(library) }
                    try copier.copy(pending) { event in Task { @MainActor in
                        guard self.library?.root == library.root else { return }
                        self.copied(event)
                    } }
                }
                await finish("Copy finished.")
            } catch {
                await finish("Copy stopped: \(error.localizedDescription)")
            }
        }
    }

    func stop() { task?.cancel() }

    // MARK: Shots

    /// Finds the shots of a library's clips on this Mac and, with `describe`, has the AI sort them and describe the
    /// B-roll ones (docs/SHOT_LANGUAGE.md). Newest first; stopping keeps everything done so far, and starting again
    /// carries on. Clips on a drive that isn't plugged in are left for later.
    func indexShots(_ kind: LibraryInfo.Kind, describe: Bool = true) {
        guard let library = library(of: kind), job == nil else { return }
        let settings = FindGoodSettings()
        let title = (describe ? "Shots" : "Finding shots") + " in the \(kind.title) library"
        job = title + "…"
        runStarted = Date()
        let engine = (describe ? "\(settings.shots.cli.displayName) \(settings.shots.summary)" : "This Mac only, no AI") + " · 3 clips at once"
        jobWatch.value = ArchiveJob(kind: .shots, title: title, engine: engine, startedAt: runStarted)
        jobLog.add("Started \(describe ? "finding and describing" : "finding") shots in \(library.root.path), with \(engine).")
        task = Task { [self] in
            do {
                var ai: AIClient?, fallback: AIClient?
                if describe {
                    guard let clients = await ShotIndexer.clients(settings) else {
                        finish("Failed: \(settings.shots.cli.displayName) was not found or isn't signed in.")
                        return
                    }
                    (ai, fallback) = (clients.ai, clients.fallback)
                }
                try await ShotIndexer(library: library).run(ai: ai, fallback: fallback) { event in
                    Task { @MainActor in self.noteShots(event) }
                }
                try Task.checkCancellation()
                if kind == .overlay { reloadOverlay() } else { reload() }
                finish("Shots finished.")
            } catch is CancellationError {
                finish("Stopped. Start it again to carry on where it left off.")
            } catch {
                finish("Failed: \(error.localizedDescription)")
            }
        }
    }

    private func noteShots(_ event: ShotIndexer.Event) {
        jobWatch.value?.apply(shots: event)
        switch event {
        case .scanned(let clips):
            jobLog.add("\(clips) clip\(clips == 1 ? "" : "s") to split into shots or describe.")
        case .step:
            break
        case .finished(let record, _, _):
            let shots = record.shotIndex?.shots ?? []
            let broll = shots.filter(\.isBroll).count, sorted = shots.contains { $0.use != nil }
            jobLog.add("\(record.origin?.title ?? record.source.relativePath): \(shots.count) shot\(shots.count == 1 ? "" : "s")"
                       + (sorted ? ", \(broll) B-roll" : ""))
        case .failed(_, let title, let reason, _, _):
            jobLog.add("Failed \(title): \(reason)", level: .error)
        case .paused(let detail):
            jobLog.add("The AI hit its usage limit (\(detail)). Start again later to carry on.", level: .error)
        case .switched(let to, let reason):
            jobLog.add("Usage limit reached (\(reason)); carrying on with \(to).", level: .warning)
        }
    }

    private func copied(_ event: Copier.Event) {
        jobWatch.value?.apply(event)
        switch event {
        case .started(let record, let index, let total):
            jobLog.add("Copying \(index) of \(total): \(record.source.relativePath) (\(Format.size(record.source.byteSize)))")
        case .copied(let record, _, _):
            replace(record)
            jobLog.add("Copied \(record.source.relativePath)")
        case .skipped(let record, let reason, _, _):
            jobLog.add("Skipped \(record.source.relativePath): \(reason)", level: .warning)
        }
    }

    private func note(_ event: Pipeline.Event) {
        jobWatch.value?.apply(event)
        switch event {
        case .scanned(let files, let bytes):
            jobLog.add("Found \(files) clips, \(Format.size(bytes)).")
        case .step:
            // Each clip's step shows in the bar (what it's doing now); the log keeps what each clip came to.
            break
        case .finished(let record, let fresh, _, _):
            if fresh {
                replace(record)
                var line = "\(record.classification?.tier.title ?? (record.skipped != nil ? "Skipped" : "Analysed")): \(record.source.relativePath)"
                if let why = record.skipped, record.classification == nil { line += " (\(why))" }
                if let c = record.classification, c.promptVersion == Classifier.promptVersion, c.at > runStarted {
                    jobWatch.value?.spentClips += 1
                    jobWatch.value?.spentTokens += c.tokens ?? 0
                    jobWatch.value?.spentCost += c.costUSD ?? 0
                    line += " · \(c.tokens ?? 0) tokens"
                }
                jobLog.add(line)
            }
            // The trips' bars move as clips finish, a few times a minute rather than per clip.
            if Date().timeIntervalSince(tripsSummarised) > 5 {
                tripsSummarised = Date()
                summariseTrips()
            }
        case .failed(let file, let reason, _, _):
            jobLog.add("Failed \(file.source.relativePath): \(reason)", level: .error)
        case .paused(let detail):
            jobLog.add("The AI hit its usage limit (\(detail)). Start indexing again later to carry on.", level: .error)
        case .switched(let to, let reason):
            jobLog.add("Usage limit reached (\(reason)); carrying on with \(to).", level: .warning)
        }
    }

    /// "Claude Code Opus 5.5 · medium, then Codex GPT-6.1 Sol · medium at a usage limit": the classifier as Settings has it.
    static func engineWords(_ settings: FindGoodSettings) -> String {
        let classifier = settings.classifier
        var words = "\(classifier.cli.displayName) \(classifier.summary)"
        if settings.useFallback {
            let backup = settings.backup(.classifier)
            if backup.cli != classifier.cli { words += ", then \(backup.cli.displayName) \(backup.summary) at a usage limit" }
        }
        return words
    }

    private func replace(_ record: ClipRecord) {
        changing(.broll, [record.id]) {
            if let index = records.firstIndex(where: { $0.id == record.id }) { records[index] = record } else { records.append(record) }
        }
    }

    private func finish(_ message: String) {
        flushRecordChanges()
        job = nil
        jobWatch.value?.finish(message)
        jobLog.add(message, level: message.hasPrefix("Failed") || message.hasPrefix("Copy stopped") ? .error : .info)
        task = nil
        summariseTrips()
    }

    // MARK: Find

    var project: FindProject? { projects.first { $0.id == projectId } }

    func newProject(named name: String) {
        guard let overlay = overlayLibrary else { return }
        do {
            let project = try FindProjects(library: overlay).create(name: name.isEmpty ? "Untitled" : name)
            projects.insert(project, at: 0)
            projectId = project.id
        } catch { alert = "Couldn't create the project: \(error.localizedDescription)" }
    }

    /// Edits the chosen project; saved to the drive a moment after typing stops. While a hunt
    /// works on it, the edit goes through the hunt's book instead, so neither writes over the other.
    func updateProject(_ change: @escaping @Sendable (inout FindProject) -> Void) {
        guard let index = projects.firstIndex(where: { $0.id == projectId }), let overlay = overlayLibrary else { return }
        if projects[index].id == workerProjectId {
            alert = "FindGood is hunting this for CutGood right now. Change it when the hunt is done."
            return
        }
        change(&projects[index])
        let project = projects[index]
        if let book = findBook, findProjectId == project.id {
            Task { await book.edit(change) }
            return
        }
        pendingSaves[project.id]?.cancel()
        pendingSaves[project.id] = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled, let self else { return }
            self.pendingSaves[project.id] = nil
            do { try FindProjects(library: overlay).save(project) } catch { self.alert = "Couldn't save the project: \(error.localizedDescription)" }
        }
    }

    /// Writes every waiting edit now: on switching projects, and when the app quits.
    func saveProjectsNow() {
        guard let overlay = overlayLibrary else { return }
        for (id, task) in pendingSaves {
            task.cancel()
            if let project = projects.first(where: { $0.id == id }), findProjectId != id { try? FindProjects(library: overlay).save(project) }
        }
        pendingSaves = [:]
    }

    func deleteProject(_ id: String) {
        guard let overlay = overlayLibrary, findProjectId != id, workerProjectId != id else { return }
        pendingSaves.removeValue(forKey: id)?.cancel()
        do {
            try FindProjects(library: overlay).delete(id)
            projects.removeAll { $0.id == id }
            projectId = projects.first?.id
        } catch { alert = "Couldn't delete the project: \(error.localizedDescription)" }
    }

    // MARK: Files

    /// The library a record belongs to.
    func home(_ record: ClipRecord) -> Library? {
        // Ids fingerprint content and can occur in both libraries. Online provenance
        // distinguishes the Overlay copy; an archive clip must keep its B-roll home.
        record.origin != nil || (overlayIds.contains(record.id) && !brollIds.contains(record.id)) ? overlayLibrary : library
    }

    /// The frame of a record's contact sheet nearest a moment.
    nonisolated static func frameIndex(_ record: ClipRecord, at seconds: Double) -> Int? {
        guard let times = record.sheet?.timesSeconds, !times.isEmpty else { return nil }
        return times.enumerated().min { abs($0.element - seconds) < abs($1.element - seconds) }!.offset
    }

    /// The same content id can occur on either drive; layout changes regenerate its sheets.
    func frameKey(_ record: ClipRecord) -> String {
        let layout = record.sheet
        return "\(home(record)?.root.path ?? "")|\(record.id)|\(layout?.layoutVersion ?? 0)|\(layout?.plan.rawValue ?? "")|\(layout?.columns ?? 0)x\(layout?.rows ?? 0)|\(layout?.timesSeconds.description ?? "")"
    }

    /// A contact-sheet frame when it's already in memory; `loadFrame` fetches it otherwise.
    func cachedFrame(_ record: ClipRecord, index: Int) -> NSImage? { frames.cached(frameKey(record), index: index) }

    /// A contact-sheet frame, cut from its sheet: a thumbnail without decoding the video. The sheet
    /// is read off the main thread, from the Mac's own cache when it has one, else from the drive
    /// (and then kept in the cache, so the drive is read once).
    func loadFrame(_ record: ClipRecord, index: Int) async -> NSImage? {
        guard let layout = record.sheet, layout.timesSeconds.indices.contains(index), let library = home(record) else { return nil }
        return await frames.load(frameKey(record), index: index, layout: layout, sheetURL: { library.sheetURL(record.id, page: $0) })
    }

    /// The copy in the library when there is one, else the original on the source. Checked off the
    /// main thread: a spinning drive that has gone to sleep takes seconds to answer.
    func locateMedia(_ record: ClipRecord) async -> URL? {
        let copy = record.library.flatMap { copy in home(record).map { $0.root.appendingPathComponent(copy.relativePath) } }
        let original = URL(fileURLWithPath: record.source.root).appendingPathComponent(record.source.relativePath)
        return await Task.detached(priority: .userInitiated) {
            if let copy, FileManager.default.fileExists(atPath: copy.path) { return copy }
            return FileManager.default.fileExists(atPath: original.path) ? original : nil
        }.value
    }

    func chooseFolder(_ title: String) -> URL? {
        let panel = NSOpenPanel()
        panel.title = title
        panel.message = title
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        return panel.runModal() == .OK ? panel.url : nil
    }
}

/// One value that changes often (a job's progress, a hunt's live board), watched on its own so only
/// the views that show it redraw, never the window around them.
@MainActor final class Watch<Value>: ObservableObject {
    @Published var value: Value
    init(_ value: Value) { self.value = value }
}

enum Format {
    static func size(_ bytes: Int64) -> String { ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file) }
    static func length(_ seconds: Double) -> String { ContactSheetMaker.timecode(seconds) }
    static func count(_ n: Int) -> String { n.formatted(.number) }

    /// `2026-04-07` as "7 Apr 2026".
    static func day(_ day: String) -> String {
        let parts = day.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3, (1...12).contains(parts[1]) else { return day }
        return "\(parts[2]) \(DateFormatter().shortMonthSymbols[parts[1] - 1]) \(parts[0])"
    }

    /// `2026-05` as "May 2026"; other facet values as they are, with dashes spaced.
    static func value(_ value: String, facet: String) -> String {
        if facet == "month", value.count == 7, let month = Int(value.suffix(2)), (1...12).contains(month) {
            return "\(DateFormatter().monthSymbols[month - 1]) \(value.prefix(4))"
        }
        if ["cabin_class", "flight_phase", "setting", "kind", "light", "people", "weather"].contains(facet) {
            return value.replacingOccurrences(of: "-", with: " ").capitalized(with: nil)
        }
        return value
    }
}
