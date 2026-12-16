import SwiftUI
import Combine
import ClerkKit
import CutGoodCore
import FindGoodKit

/// The optional Good Junk sign-in (GoodJunk repo, DESIGN.md section 7). Everything else FindGood does
/// works signed out; signed in, it can take hunts CutGood queued: it heartbeats with the drives it
/// has, claims a hunt when the Overlay drive is attached and FindGood isn't hunting already, and posts
/// the options back. Nothing touches the network at launch unless this Mac signed in before.
@MainActor final class GoodJunkModel: ObservableObject {
    enum Phase: Equatable { case signedOut, signingIn, signedIn }

    /// The shared Good Junk Clerk instance (a publishable key: public by design).
    static let publishableKey = "pk_test_bG92aW5nLW1hY2F3LTM1MTUuY2xlcmsuYWNjb3VudHMuZGV2JA"
    /// FindGood's own Keychain service. The login Keychain ties an item to the app that saved it, so
    /// sharing one service with CutGood made macOS ask for the login password when either opened.
    static let keychainService = "app.goodjunk.clerk." + (Bundle.main.bundleIdentifier ?? "org.cutgood.findgood")
    static let template = "findgood"
    private static let signedInBeforeKey = "goodjunk.signedInBefore"
    private static let takeHuntsKey = FindGoodSettings.takeHuntsKey

    @Published private(set) var phase: Phase = .signedOut
    @Published private(set) var email: String?
    @Published var error: String?
    @Published var takeHunts = UserDefaults.standard.object(forKey: GoodJunkModel.takeHuntsKey) as? Bool ?? true {
        didSet { UserDefaults.standard.set(takeHunts, forKey: Self.takeHuntsKey); restartWorker() }
    }
    /// What the worker is doing, for Gather's strip: "Hunting Air India · Segment 2 · 3/12".
    @Published private(set) var status: String?
    /// The link being saved for CutGood, in plain words ("Downloading … from YouTube"); nil when none is.
    @Published private(set) var linkStatus: String?
    @Published private(set) var current: (hunt: GJHunt, name: String)?
    @Published private(set) var progress: (done: Int, total: Int)?
    /// The worker's last notes, newest last (the whole of them, with times, is in `log`).
    private(set) var recent: [String] = []
    /// Everything the worker said, each line with its time (Show Log): watched only by the views that show it.
    let log = ProcessLog()
    /// The hunt's live board (round, downloads with their bytes, checks): watched only by the hunt's
    /// views, so a download's bytes never redraw Gather.
    let huntWatch = Watch<FindRun.Live?>(nil)
    /// Where the search is, from its notes: changed only when the stage, the beats or the round do.
    struct Place: Equatable {
        var stage: GatherProgress.Stage = .ownBroll
        var beats: String?
        var round: Int?
    }
    @Published private(set) var place = Place()
    /// When the hunt being searched was first taken (Good Junk's `first_claimed_at`), for its time so
    /// far: a relaunch doesn't start the clock again.
    @Published private(set) var started: Date?
    /// How many times it has been taken (shown when more than once).
    @Published private(set) var claims = 1
    /// When a beat last got its options in this search (or it was taken), for "No progress for 20 min".
    @Published private(set) var lastProgress: Date?
    /// The notes of the hunt being searched, from when it was taken: its own buffer, so a long hunt's
    /// start never scrolls out of `recent`. Not published: what the views read of them is `place`.
    private(set) var currentNotes: [String] = [] { didSet { notesChanged() } }
    /// Options from your own B-roll sent for the hunt being searched, per beat.
    @Published private(set) var own: [String: Int] = [:]
    /// The name this Mac's worker goes by in Good Junk.
    private(set) var thisMac = Host.current().localizedName ?? "FindGood"

    /// Hunts held open for clips waiting on a resting site, by hunt id: name and how many wait.
    @Published private(set) var waiting: [String: (name: String, clips: Int)] = [:]

    /// Every segment this person hunts for, in queue order, from Good Junk (goodjunk.overlay.v1); nil
    /// before the first answer, or from a Good Junk without it.
    @Published private(set) var overview: GJHuntsOverview?
    /// The CutGood segment shown in Gather instead of a Find project.
    @Published var selectedSegment: String?
    private var overviewTask: Task<Void, Never>?

    private(set) static var configured = false
    private var workerTask: Task<Void, Never>?
    private var worker: GoodJunkWorker?
    private var routesWatch: AnyCancellable?
    private weak var review: ReviewModel?
    /// How long a hunt stays open for its waiting clips (`defaults write org.cutgood.findgood heldHuntHours 8`).
    private static var holdFor: TimeInterval {
        let hours = UserDefaults.standard.double(forKey: "heldHuntHours")
        return hours > 0 ? hours * 3600 : 8 * 3600
    }

    static func configure() {
        guard !configured, Bundle.main.bundleIdentifier != nil else { return }
        Clerk.configure(publishableKey: publishableKey, options: .init(keychainConfig: .init(service: keychainService)))
        configured = true
    }

    func attach(_ review: ReviewModel) {
        self.review = review
        // Routes added or reordered reach the running worker for its next hunt, without stopping this one.
        // So does a new Public Domain vault address.
        routesWatch = review.$routes.dropFirst().map { _ in () }.merge(with: review.$publicDomainURL.dropFirst().map { _ in () }).sink { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, let worker = self.worker, let options = self.review?.findOptions() else { return }
                await worker.setOptions(options)
            }
        }
    }

    /// At launch: only an install that signed in before configures Clerk and asks for its session,
    /// so FindGood signed out never touches the Keychain or the network for it.
    func restore() async {
        guard UserDefaults.standard.bool(forKey: Self.signedInBeforeKey) else { return }
        Self.configure()
        guard Self.configured else { return }
        do {
            if Clerk.shared.session == nil { _ = try await Clerk.shared.refreshClient() }
            if Clerk.shared.session != nil { signedIn() } else { UserDefaults.standard.removeObject(forKey: Self.signedInBeforeKey) }
        } catch { /* offline: stays signed out until next time */ }
    }

    func signIn() {
        Self.configure()
        guard Self.configured, let bundle = Bundle.main.bundleIdentifier else {
            error = "This build can't sign in (run the app bundle, not the bare binary)."; return
        }
        phase = .signingIn; error = nil
        Task {
            do {
                _ = try await Clerk.shared.auth.startHostedAuth(redirectUrl: "\(bundle)://oauth2redirect")
                guard Clerk.shared.session != nil else { throw FindGoodError.invalid("Sign-in finished without a session.") }
                UserDefaults.standard.set(true, forKey: Self.signedInBeforeKey)
                // A brand-new person: let Good Junk record them, then the token carries their access.
                _ = try? await GoodJunkClient(token: { try await self.token(template: "goodjunk-api") }).productions()
                signedIn()
            } catch {
                phase = .signedOut
                self.error = "Couldn't sign in: \(error.localizedDescription)"
            }
        }
    }

    func handle(_ url: URL) async { if Self.configured { _ = try? await Clerk.shared.handle(url) } }

    func signOut() {
        workerTask?.cancel(); workerTask = nil; review?.workerProjectId = nil
        overviewTask?.cancel(); overviewTask = nil; overview = nil; selectedSegment = nil
        UserDefaults.standard.removeObject(forKey: Self.signedInBeforeKey)
        phase = .signedOut; email = nil; status = nil; current = nil; progress = nil
        Task { try? await Clerk.shared.auth.signOut() }
    }

    private func signedIn() {
        phase = .signedIn
        email = Clerk.shared.user?.primaryEmailAddress?.emailAddress
        restartWorker()
        followOverview()
    }

    // MARK: The queue, as Good Junk has it

    /// Reads the overview now and every 30 seconds while signed in.
    func followOverview() {
        overviewTask?.cancel()
        guard phase == .signedIn else { return }
        overviewTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refreshOverview()
                try? await Task.sleep(for: .seconds(30))
            }
        }
    }

    /// One read of every segment this person hunts for. A Good Junk without the call leaves the list out.
    func refreshOverview() async {
        let client = GoodJunkClient { [weak self] in
            guard let self else { throw CancellationError() }
            return try await self.token()
        }
        do {
            overview = try await client.huntsOverview(beats: true)
        } catch let error as GoodJunkError where error.status == 404 {
            overview = nil
        } catch {
            // Offline: the last answer stays.
        }
    }

    /// The hunted segment's count as CutGood shows it too ("44 of 86 beats have options"), from the last overview.
    private func sharedCount(_ hunt: GJHunt) -> String? {
        let segment = overview?.productions.lazy.flatMap(\.segments).first { $0.segment_id == hunt.segment_id }
        guard let segment, segment.counts.footage > 0 else { return nil }
        return "\(segment.counts.found) of \(segment.counts.footage) beats have options"
    }

    /// Why this Mac won't take a hunt now, in words; nil when it takes them.
    var blocked: String? {
        guard phase == .signedIn else { return "Not signed in to Good Junk" }
        if !takeHunts { return "Take hunts from CutGood is off" }
        if review?.overlayURL == nil { return "No Overlay library chosen" }
        if review?.drives.overlay == false { return "The Overlay drive isn't connected" }
        return nil
    }

    /// Every CutGood segment's status as it really is on this Mac (`GatherProgress.statuses`).
    var statuses: [String: GatherProgress.Status] {
        guard let overview else { return [:] }
        return GatherProgress.statuses(overview, context: .init(thisMac: thisMac, searching: current?.hunt.segment_id, blocked: blocked))
    }

    private func notesChanged() {
        let found = GatherProgress.stage(huntNotes)
        let next = Place(stage: found.stage, beats: found.beats, round: GatherProgress.round(huntNotes))
        if next != place { place = next }
    }

    /// The hunt being searched as Gather shows it (`HuntStatus`): with the live board when there is one.
    func huntStatus(live: FindRun.Live?, now: Date = Date()) -> ProcessStatus {
        guard let current else {
            var status = ProcessStatus(title: "Hunts from CutGood", state: blocked == nil ? .waiting : .paused, step: blocked ?? self.status)
            status.notes = waiting.values.map { "Held open: \($0.name), \($0.clips) clip\($0.clips == 1 ? "" : "s") waiting for a resting site" }.sorted()
            return status
        }
        let models = review.map { ["Finder \(FindRun.words($0.finder))", "Clip checks \(FindRun.words($0.clipCheck))", "Beats and your B-roll \(FindRun.words($0.checker))"] } ?? []
        return HuntStatus.make(name: current.name, done: progress?.done ?? 0, total: progress?.total ?? current.hunt.beat_count, started: started, claims: claims,
                               notes: huntNotes, live: live, models: models, stall: stall(now: now), next: nextUp, own: own.values.reduce(0, +),
                               held: waiting.values.map { ($0.name, $0.clips) }.sorted { $0.0 < $1.0 })
    }

    /// The strip's second line while searching: "Searching the web · B088–B092 · Next: Segment 2".
    var stripDetail: String {
        let now = place
        var parts = [now.stage.words + (now.beats.map { " · \($0)" } ?? "") + (now.round.map { " · Round \($0)" } ?? "")]
        if let stall = stall() { parts.append(stall) }
        if let next = nextUp { parts.append("Next: \(next)") }
        return parts.joined(separator: " · ")
    }

    /// The segment searched after this one.
    var nextUp: String? {
        let statuses = self.statuses
        var best: (position: Int, name: String)?
        for production in overview?.productions ?? [] {
            for segment in production.segments where statuses[segment.segment_id]?.kind == .queued {
                let position = segment.work.position ?? Int.max
                let name = production.id == current?.hunt.production_id ? segment.title : "\(production.title) · \(segment.title)"
                if best == nil || position < best!.position { best = (position, name) }
            }
        }
        return best?.name
    }

    /// Notes since this Mac took the hunt it is searching.
    var huntNotes: [String] { current == nil ? [] : currentNotes }

    /// "No progress for 22 min" when the search here has gone that long without a beat getting its options.
    func stall(now: Date = Date()) -> String? {
        guard current != nil, let lastProgress else { return nil }
        return GatherProgress.stalled(since: lastProgress, now: now)
    }

    /// The selected CutGood segment with its production, from the last overview.
    var selected: (production: GJHuntsOverview.Production, segment: GJOverlaySegment)? {
        guard let id = selectedSegment else { return nil }
        for production in overview?.productions ?? [] {
            if let segment = production.segments.first(where: { $0.segment_id == id }) { return (production, segment) }
        }
        return nil
    }

    nonisolated func token(template: String = GoodJunkModel.template) async throws -> String {
        guard let session = await Clerk.shared.session else { throw FindGoodError.invalid("Sign in with Good Junk first.") }
        guard let token = try await session.getToken(Session.GetTokenOptions(template: template)), !token.isEmpty else {
            throw FindGoodError.invalid("Your Good Junk sign-in has expired. Sign in again.")
        }
        return token
    }

    /// Snapshots only (`GatherFixture`): a signed-in Gather with a made-up queue and hunt, no network, no worker.
    func showFixture(overview: GJHuntsOverview, hunt: GJHunt, name: String, done: Int, total: Int, started: Date, notes: [String], searching: Bool,
                     live: FindRun.Live? = nil) {
        phase = .signedIn; email = "simon@cutgood.org"
        self.overview = overview; thisMac = GatherFixture.thisMac
        guard searching else { status = "Nothing to search right now"; recent = notes; return }
        current = (hunt, name); progress = (done, total)
        recent = notes; currentNotes = notes; self.started = started; lastProgress = started; thisMac = GatherFixture.thisMac
        own = Dictionary(uniqueKeysWithValues: (1...47).map { (String(format: "B%03d", $0), 1 + $0 % 2) })
        huntWatch.value = live
        for note in notes { log.add(note, at: started) }
        status = "Hunting \(name) · from CutGood · " + (sharedCount(hunt) ?? "\(done)/\(total) beats have enough")
    }

    // MARK: The worker

    /// Starts (or stops) taking hunts, with the Overlay and B-roll drives Gather has chosen.
    func restartWorker() {
        guard !GatherFixture.isOn else { return }
        workerTask?.cancel(); workerTask = nil; review?.workerProjectId = nil
        guard phase == .signedIn, takeHunts, let review, let overlay = review.overlayLibrary else {
            status = phase == .signedIn && review?.overlayLibrary == nil ? "Choose the Overlay library to take hunts from CutGood." : nil
            return
        }
        let client = GoodJunkClient { [weak self] in
            guard let self else { throw CancellationError() }
            return try await self.token()
        }
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        let worker = GoodJunkWorker(client: client, libraries: .init(overlay: overlay, broll: review.library),
                                    name: Host.current().localizedName ?? "FindGood", version: version, options: review.findOptions())
        status = "Nothing to search right now"
        self.worker = worker
        let holdFor = Self.holdFor
        workerTask = Task { [weak self] in
            await worker.setBusyCheck { [weak self] in await MainActor.run { self?.review?.findRunning ?? false } }
            await worker.setHoldFor(holdFor)
            await worker.run { event in Task { @MainActor [weak self] in self?.handle(event) } }
        }
        // A clean quit gives the hunt back to CutGood's queue (it carries on after the relaunch).
        AppDelegate.beforeQuit = { [weak worker] in await worker?.prepareToQuit() }
    }

    private func handle(_ event: GoodJunkWorker.Event) {
        switch event {
        case .note(let text):
            log.add(text, level: text.hasPrefix("Couldn't") ? .warning : .info)
            recent = Array((recent + [text]).suffix(200))
            if current != nil { currentNotes = Array((currentNotes + [text]).suffix(400)) }
        case .own(let huntId, let beats):
            if current?.hunt.id == huntId { own = beats }
        case .live(let huntId, let live):
            if current?.hunt.id == huntId { huntWatch.value = live }
        case .claimed(let hunt, let name):
            Task { await refreshOverview() }
            current = (hunt, name); progress = (0, hunt.beat_count); own = [:]
            started = GatherProgress.started(hunt); claims = max(1, hunt.claims ?? 1); lastProgress = Date()
            status = "Hunting \(name) · from CutGood · " + (sharedCount(hunt) ?? "0/\(hunt.beat_count) beats have enough")
            let took = "Took \(name) from CutGood: \(hunt.beat_count) beats."
            recent.append(took); currentNotes = [took]; log.add(took); huntWatch.value = nil
        case .project(let project):
            // The hunt's project, live: it shows in the rail and its beats and footage fill in as they come.
            // A held hunt's project (the held lane, beside the search) is updated, never made the one searched.
            guard let review else { return }
            let first = !review.projects.contains { $0.id == project.id }
            let searched = current.map { GoodJunkWorker.projectId(productionId: $0.hunt.production_id, segmentId: $0.hunt.segment_id) == project.id } ?? false
            if searched { review.workerProjectId = project.id }
            review.showWorkerProject(project)
            if first, searched, !review.findRunning { review.projectId = project.id }
        case .progress(_, let done, let total):
            if progress?.done != done { lastProgress = Date() }
            progress = (done, total)
            if let current { status = "Hunting \(current.name) · from CutGood · " + (sharedCount(current.hunt) ?? "\(done)/\(total) beats have enough") }
        case .finished(let hunt, let results, let failed, let note):
            Task { await refreshOverview() }
            let held = waiting.removeValue(forKey: hunt.id)
            let name = held?.name ?? current?.name ?? "the hunt"
            status = failed.map { "\(name): \($0)" } ?? "Sent \(results) options for \(name) to CutGood" + (note.map { ". \($0)" } ?? "")
            log.add(status ?? "", level: failed == nil ? .info : .error)
            if held == nil {
                current = nil; progress = nil; started = nil; huntWatch.value = nil
                review?.workerProjectId = nil
            }
            review?.reloadOverlay()
        case .waiting(let hunt, let name, let clips, let note):
            waiting[hunt.id] = (name, clips)
            status = "\(name): sent to CutGood. \(note)"
            log.add("\(name): sent to CutGood and held open for \(clips) clip\(clips == 1 ? "" : "s"). \(note)")
            current = nil; progress = nil; started = nil; huntWatch.value = nil
            review?.workerProjectId = nil
            review?.reloadOverlay()
        case .stopped(let hunt, let name, let reason):
            // Paused or cancelled in CutGood: said in Gather's strip, not dropped silently.
            waiting[hunt.id] = nil
            status = "\(name): \(reason). Nothing more is sent for it."
            recent.append("\(name): \(reason).")
            log.add("\(name): \(reason). Nothing more is sent for it.", level: .warning)
            current = nil; progress = nil; started = nil; huntWatch.value = nil
            review?.workerProjectId = nil
            review?.reloadOverlay()
        case .link(let words):
            linkStatus = words
            if let words { log.add(words) }
        case .linked(let record):
            review?.tookLink(record)
        case .resting(let site, let until):
            recent.append("\(site) asked FindGood to slow down; resting until \(until.formatted(date: .omitted, time: .shortened)).")
            log.add(recent.last!, level: .warning)
        }
    }
}

/// Gather's strip for hunts from CutGood: sign in, take hunts or not, and what's happening: the hunt
/// being searched in full (`HuntStatus`, one click to open), the hunts held open, and the whole log.
struct GoodJunkStrip: View {
    @EnvironmentObject private var goodJunk: GoodJunkModel

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "binoculars").font(.system(size: 12, weight: .semibold)).foregroundStyle(Palette.muted)
            switch goodJunk.phase {
            case .signedOut:
                Text("Hunts from CutGood: sign in with Good Junk to take them. Everything else works without an account.")
                    .font(.system(size: 12)).foregroundStyle(Palette.muted).lineLimit(1)
                Spacer()
                Button("Sign in with Good Junk") { goodJunk.signIn() }.buttonStyle(.pill(.ink, compact: true))
            case .signingIn:
                ProgressView().controlSize(.small)
                Text("Signing in…").font(.system(size: 12)).foregroundStyle(Palette.muted)
                Spacer()
            case .signedIn:
                Toggle("Take hunts from CutGood", isOn: $goodJunk.takeHunts).toggleStyle(.switch).controlSize(.small)
                    .font(.system(size: 12, weight: .medium))
                    .help("When on, this Mac searches for footage for the segments CutGood sends, one at a time, in the order they were sent.")
                Rule(vertical: true).frame(height: 18)
                if goodJunk.current != nil {
                    HuntStripStatus(watch: goodJunk.huntWatch)
                } else {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(goodJunk.blocked.map { $0 == "Take hunts from CutGood is off" ? "Off · CutGood's segments wait until this is on" : "Not taking hunts: \($0.lowercasedFirst)" }
                             ?? goodJunk.status ?? "")
                            .font(.system(size: 12)).foregroundStyle(goodJunk.blocked == nil ? Palette.muted : Palette.danger).lineLimit(1)
                        ForEach(goodJunk.waiting.sorted { $0.value.name < $1.value.name }, id: \.key) { _, held in
                            Text("Held open: \(held.name), \(held.clips) clip\(held.clips == 1 ? "" : "s") waiting for a resting site")
                                .font(.system(size: 11)).foregroundStyle(Palette.muted).lineLimit(1)
                        }
                        ProcessLastLine(log: goodJunk.log)
                    }
                }
                Spacer()
                ProcessLogButton(title: "Hunts from CutGood", log: goodJunk.log)
                Menu(goodJunk.email ?? "Good Junk") {
                    Button("Sign out") { goodJunk.signOut() }
                }
                .menuStyle(.borderlessButton).fixedSize().font(.system(size: 12))
            }
        }
        .padding(.horizontal, 16).frame(minHeight: 36).padding(.vertical, 5)
        .background(Palette.shelf)
        .alert("Good Junk", isPresented: Binding(get: { goodJunk.error != nil }, set: { if !$0 { goodJunk.error = nil } })) {
            Button("OK") { goodJunk.error = nil }
        } message: { Text(goodJunk.error ?? "") }
    }
}

/// The hunt being searched, in the strip: watches the live board on its own.
struct HuntStripStatus: View {
    @EnvironmentObject private var goodJunk: GoodJunkModel
    @ObservedObject var watch: Watch<FindRun.Live?>

    var body: some View {
        ProcessStatusView(goodJunk.huntStatus(live: watch.value), log: goodJunk.log)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}
