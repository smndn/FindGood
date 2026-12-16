import Foundation
import CutGoodCore

/// FindGood as a Good Junk worker (GoodJunk repo: DESIGN.md section 7, docs/contracts/goodjunk.hunts.v1.md).
///
/// Signed in, a FindGood Mac heartbeats with the libraries it has attached, claims hunts that CutGood
/// queued, and turns each into a Find project on the Overlay drive
/// (`.findgood/projects/<production>-<segment>/`) whose beats come from the job. It runs the usual
/// hunt (your own B-roll, picked by the AI from its descriptions, then the Overlay library, then the web, then the check), posts each beat's
/// options with a thumbnail, and notes `foundFor` on every clip it offered. Footage stays on the drive.
///
/// One hunt is worked at a time, and none waits on a resting site. When a hunt ends with clips
/// parked (every route to their site was resting, or it reached its time limit), it isn't
/// reported done: it's held open, its lease renewed with a note saying what waits, while the
/// next hunt goes ahead. A lane of its own (`heldLane`) fetches and checks the parked clips whose
/// site has woken, beside whatever hunt runs, and sends their options to the same hunt, so CutGood,
/// still following it, gets them. Once nothing waits, or after `holdFor`, the hunt is reported done.
///
/// The hunt being worked is kept on disk too (`Current`, goodjunk-current.json): after a relaunch
/// Good Junk hands this Mac its own unfinished hunt back first, and it carries on from the project
/// on the Overlay drive and what it already sent, never from scratch. A cancelled run or a clean
/// quit gives the hunt back to the queue (`release`) rather than leaving it to wait out its lease.
///
/// Docs: docs/HUNT_WORKER.md.
///
/// Everything else FindGood does works without an account; only this needs one.
public actor GoodJunkWorker {
    public enum Event: Sendable {
        case note(String)
        case claimed(GJHunt, name: String)
        case progress(huntId: String, done: Int, total: Int)
        /// Reported to Good Junk as finished; `note` says what it left, in plain words.
        case finished(GJHunt, results: Int, failed: String?, note: String?)
        /// Searched and sent, but `clips` wait for a resting site: held open for them.
        case waiting(GJHunt, name: String, clips: Int, note: String)
        case resting(site: String, until: Date)
        /// The hunt's Find project as it now stands (after every change), for showing it live.
        case project(FindProject)
        /// Stopped from CutGood (Pause Hunting, Clear and Start Again) or taken by another Mac: nothing
        /// more is fetched, checked or sent for it. `reason` in plain words: "Paused from CutGood".
        case stopped(GJHunt, name: String, reason: String)
        /// Options from your own B-roll sent for the hunt, per beat.
        case own(huntId: String, beats: [String: Int])
        /// Where the hunt's search is now (`FindRun.Live`): its round, downloads and checks.
        case live(huntId: String, FindRun.Live)
        /// The link being saved for CutGood, in plain words ("Downloading … from YouTube"); nil once it's done.
        case link(String?)
        /// A link saved into the Overlay library (`Memes/` or `Yours/`), for the take-in to describe.
        case linked(ClipRecord)
    }

    /// What Gather says of a hunt that went away, from Good Junk's `lease_lost` message.
    public static func stopReason(_ error: GoodJunkError) -> String {
        let said = (error.message ?? "").lowercased()
        if said.contains("paused") { return "Paused from CutGood" }
        if said.contains("cancelled") { return "Cancelled from CutGood" }
        if said.contains("finished") { return "Finished" }
        return "Taken by another Mac"
    }

    /// A hunt held open while its parked clips wait for a route. Kept on disk, so a relaunch
    /// carries on with it while its lease lasts.
    struct Held: Codable, Sendable {
        var hunt: GJHunt
        var name: String
        var projectId: String
        var beats: [String]
        var since: Date
        var sent: Int
    }

    /// The hunt this Mac is working, kept on disk so a relaunch carries on with it: which hunt and
    /// segment, and what it already sent, so nothing is picked or sent twice even when Good Junk
    /// can't be asked (`resuming`).
    struct Current: Codable, Sendable, Equatable {
        var huntId: String
        var productionId: String
        var segmentId: String
        var projectId: String
        var name: String
        /// When this Mac first took it.
        var since: Date
        /// `beat/clip` of the Overlay options sent.
        var posted: [String] = []
        /// Your own B-roll options sent, per beat.
        var ownPosted: [String: Int] = [:]
        /// Your own B-roll was picked and sent (or there was none to send): not asked again.
        var ownDone = false
    }

    public struct Libraries: Sendable {
        public var overlay: Library
        public var broll: Library?
        /// A Music library is never searched for B-roll.
        public init(overlay: Library, broll: Library? = nil) {
            self.overlay = overlay
            self.broll = broll?.info()?.kind == .music ? nil : broll
        }
    }

    public let client: GoodJunkClient
    public let libraries: Libraries
    public let name: String
    public let version: String?
    public var options: FindRun.Options
    /// Where this Mac keeps its worker id between launches.
    public let stateURL: URL
    public private(set) var workerId: String?
    public private(set) var current: GJHunt?
    /// How long a hunt with parked clips stays open for them before it's reported done with what
    /// it has; 0 reports it at once (the parked clips then come the next time those beats are hunted).
    public var holdFor: TimeInterval = 8 * 3600
    public func setHoldFor(_ seconds: TimeInterval) { holdFor = seconds }
    /// New settings (routes changed, say), for the next hunt and the next batch of waiting clips.
    public func setOptions(_ options: FindRun.Options) { self.options = options }
    /// Hunts held open for their parked clips, oldest first.
    private(set) var held: [Held] = []
    private var heldURL: URL { stateURL.deletingLastPathComponent().appendingPathComponent("goodjunk-held.json") }
    /// The hunt being worked, as last saved; nil when none is.
    private(set) var saved: Current?
    private var currentURL: URL { Self.currentURL(stateURL) }
    static func currentURL(_ stateURL: URL) -> URL { stateURL.deletingLastPathComponent().appendingPathComponent("goodjunk-current.json") }
    /// Projects being worked now (the hunt's, a held hunt's batch, a sweep's recheck): no two runs on one project at once.
    private var busyProjects: Set<String> = []
    private var finishingHeld: Set<String> = []
    /// Quitting: the hunt was given back, and the run's end changes nothing more on disk.
    private var quitting = false
    /// True while this app is busy with the Overlay library itself (a hunt you started): no claiming then.
    public var isBusy: (@Sendable () async -> Bool)?
    public func setBusyCheck(_ check: (@Sendable () async -> Bool)?) { isBusy = check }
    /// Links rest until then: the Good Junk this Mac talks to handed a hunt to the link lane (it doesn't know `kinds`).
    var linksPausedUntil: Date?
    /// How a claimed link is fetched and filed; nil: `Fetcher`, as hunts fetch (tests put a stub here).
    var saveLink: SaveLink?
    func setSaveLink(_ save: SaveLink?) { saveLink = save }
    /// Deliveries rest until then: the Good Junk this Mac talks to can't send files yet (DeliveryLane.swift).
    var deliveriesPausedUntil: Date?
    func setDeliveriesPaused(_ until: Date?) { deliveriesPausedUntil = until }
    /// How a claimed delivery's file is made; nil: `DeliveryExport.make` (tests put a stub here).
    var makeDelivery: MakeDelivery?
    func setMakeDelivery(_ make: MakeDelivery?) { makeDelivery = make }
    /// The find the urgent lane is working (UrgentLane.swift), beside the hunt; nil when none is.
    var urgentHunt: GJHunt?
    func setUrgentHunt(_ hunt: GJHunt?) { urgentHunt = hunt }
    /// Finds rest until then: the Good Junk this Mac talks to handed the urgent lane an ordinary hunt.
    var urgentPausedUntil: Date?
    func setUrgentPaused(_ until: Date?) { urgentPausedUntil = until }
    /// Projects being worked now: the urgent lane takes its own, never one a run has.
    func projectIsBusy(_ project: String) -> Bool { busyProjects.contains(project) }
    func setBusy(project: String, _ busy: Bool) { if busy { busyProjects.insert(project) } else { busyProjects.remove(project) } }
    /// Forgets what a hunt sent, once it's over.
    func forget(_ huntId: String) { posted[huntId] = nil; ownPosted[huntId] = nil; capsFor[huntId] = nil }
    var isQuitting: Bool { quitting }
    /// How often a delivery's lease is renewed while it's exported and sent (its lease is 10 minutes).
    var deliveryRenewEvery: Duration = .seconds(120)
    func setDeliveryRenewEvery(_ every: Duration) { deliveryRenewEvery = every }

    public static var defaultStateURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("FindGood", isDirectory: true).appendingPathComponent("goodjunk-worker.json")
    }

    public init(client: GoodJunkClient, libraries: Libraries, name: String = Host.current().localizedName ?? "FindGood",
                version: String? = nil, options: FindRun.Options = FindRun.Options(), stateURL: URL = GoodJunkWorker.defaultStateURL) {
        self.client = client; self.libraries = libraries; self.name = name; self.version = version; self.options = options; self.stateURL = stateURL
        struct State: Decodable { let workerId: String }
        workerId = (try? Data(contentsOf: stateURL)).flatMap { try? JSONDecoder().decode(State.self, from: $0) }?.workerId
        held = Self.readHeld(stateURL.deletingLastPathComponent().appendingPathComponent("goodjunk-held.json"))
        saved = Self.readCurrent(Self.currentURL(stateURL))
    }

    static func readCurrent(_ url: URL) -> Current? {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? Data(contentsOf: url)).flatMap { try? decoder.decode(Current.self, from: $0) }
    }

    /// Keeps the hunt being worked on disk (nil: none is).
    private func saveCurrent(_ current: Current?) {
        saved = current
        guard let current else { try? FileManager.default.removeItem(at: currentURL); return }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try? FileManager.default.createDirectory(at: currentURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? encoder.encode(current).write(to: currentURL, options: .atomic)
    }

    /// Where this Mac keeps how far it has read Good Junk's pick feedback (`learnFromFeedback`).
    private var feedbackURL: URL { stateURL.deletingLastPathComponent().appendingPathComponent("goodjunk-feedback.json") }

    /// The uploaders Simon turned down in CutGood as random uploaders or spotters (Good Junk's pick feedback, CutGood
    /// 0.22.0) are denied in the source list, so their clips are never offered again; read since the last hunt. Quiet
    /// when Good Junk can't be asked: the next hunt reads them.
    func learnFromFeedback(events: @Sendable (Event) -> Void) async {
        struct Read: Codable { var since: String }
        let since = (try? Data(contentsOf: feedbackURL)).flatMap { try? JSONDecoder().decode(Read.self, from: $0) }?.since
        guard let rows = try? await client.feedback(reason: .uploader, since: since, limit: 500), !rows.isEmpty else { return }
        var names: [String] = []
        for row in rows {
            let pick = row.pick
            guard let url = pick.source_url else { continue }
            let who = SourceList.Identity(url: url, title: pick.title, channel: pick.channel, handle: pick.handle)
            if libraries.overlay.learnSource(who, decision: .reject, tier: .creator) { names.append(pick.channel ?? pick.handle ?? url) }
        }
        if let newest = rows.compactMap(\.created_at).max() {
            try? FileManager.default.createDirectory(at: feedbackURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? JSONEncoder().encode(Read(since: newest)).write(to: feedbackURL, options: .atomic)
        }
        if !names.isEmpty {
            events(.note("Learned from CutGood: \(names.joined(separator: ", ")) won't be offered again (you turned \(names.count == 1 ? "it" : "them") down as a random uploader or spotter)."))
        }
    }

    /// Notes what the hunt being worked has sent, on disk at once.
    private func savePosted(_ huntId: String) {
        guard var current = saved, current.huntId == huntId else { return }
        current.posted = (posted[huntId] ?? []).sorted()
        current.ownPosted = ownPosted[huntId] ?? current.ownPosted
        saveCurrent(current)
    }

    /// How a claimed hunt carries on: from what Good Junk says it has (`fromGoodJunk`, nil when it
    /// couldn't be asked) and what this Mac saved while working it before a relaunch, when that was
    /// this hunt. Options either knows were sent are never sent again; your own B-roll is never
    /// picked again once either says it was.
    static func resuming(_ saved: Current?, hunt: GJHunt, fromGoodJunk: Resume?) -> Resume {
        var resume = fromGoodJunk ?? Resume()
        guard let saved, saved.huntId == hunt.id else { return resume }
        let posted = Set(saved.posted)
        let fresh = posted.subtracting(resume.posted)
        resume.posted.formUnion(posted)
        for key in fresh { if let beat = key.split(separator: "/").first { resume.sent[String(beat), default: 0] += 1 } }
        for (beat, count) in saved.ownPosted where count > (resume.ownPosted[beat] ?? 0) {
            resume.sent[beat, default: 0] += count - (resume.ownPosted[beat] ?? 0)
            resume.ownPosted[beat] = count
        }
        if saved.ownDone || !resume.posted.isEmpty { resume.ownDone = true }
        if resume.ownDone || !resume.posted.isEmpty || !resume.ownPosted.isEmpty { resume.resumed = true }
        return resume
    }

    /// What to say of a claim after a relaunch: the hunt this Mac was working handed back, or another
    /// in its place (the one it had finished, was paused or was taken meanwhile). Nil when nothing was saved.
    static func resumeNote(_ saved: Current?, claimed hunt: GJHunt) -> String? {
        guard let saved else { return nil }
        if saved.huntId == hunt.id {
            let sent = saved.posted.count + saved.ownPosted.values.reduce(0, +)
            let claims = (hunt.claims ?? 0) > 1 ? " (taken \(hunt.claims!) times now)" : ""
            return "Resuming \(saved.name) after a relaunch\(claims): carrying on from its project on the Overlay drive"
                + (sent > 0 ? "; the \(sent) option\(sent == 1 ? "" : "s") already sent aren't sent again." : ".")
        }
        return "\(saved.name) wasn't handed back (finished, paused or taken by another Mac meanwhile); starting the next hunt."
    }

    static func readHeld(_ url: URL) -> [Held] {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? Data(contentsOf: url)).flatMap { try? decoder.decode([Held].self, from: $0) } ?? []
    }

    private func saveHeld() {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try? FileManager.default.createDirectory(at: heldURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? encoder.encode(held).write(to: heldURL, options: .atomic)
    }

    // MARK: Heartbeat

    /// Tells Good Junk this Mac is here and what it has attached. Registers it the first time.
    @discardableResult
    public func heartbeat() async throws -> String {
        var list: [GJWorkerLibrary] = []
        for library in [libraries.overlay] + (libraries.broll.map { [$0] } ?? []) {
            let info = library.info()
            // Music is never footage to hunt with.
            if info?.kind == .music { continue }
            let attached = FileManager.default.fileExists(atPath: library.root.path)
            let clips = attached ? (try? FileManager.default.contentsOfDirectory(atPath: library.catalog.path).count) : nil
            list.append(GJWorkerLibrary(id: info?.name ?? library.root.lastPathComponent, name: info?.name ?? library.root.lastPathComponent,
                                        kind: (info?.kind ?? .broll) == .overlay ? "overlay" : "broll", attached: attached, clips: clips))
        }
        let worker = try await client.heartbeat(workerId: workerId, name: name, version: version, libraries: list)
        if worker.id != workerId {
            workerId = worker.id
            try? FileManager.default.createDirectory(at: stateURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? JSONEncoder().encode(["workerId": worker.id]).write(to: stateURL, options: .atomic)
        }
        return worker.id
    }

    // MARK: Hunting

    /// The kinds the hunt lane claims: not links (the link lane's) nor finds (the urgent lane's).
    static let huntKinds = ["full", "top-up"]

    /// Claims the next hunt and works it to the end. False when there was nothing to do.
    public func claimAndHunt(events: @escaping @Sendable (Event) -> Void) async throws -> Bool {
        let id: String
        if let known = workerId { id = known } else { id = try await heartbeat() }
        guard FileManager.default.fileExists(atPath: libraries.overlay.root.path) else {
            events(.note("Attach the Overlay drive to take hunts from CutGood."))
            return false
        }
        guard libraries.overlay.info()?.kind != .music else {
            events(.note("\(libraries.overlay.root.lastPathComponent) is the Music library. Choose the Overlay library to take hunts from CutGood."))
            return false
        }
        // Another run on the Overlay library (the command line, or a hunt started in the app) goes first.
        // This Mac's own held lane may hold it meanwhile: that never stops a hunt.
        if RunLock.heldElsewhere(libraries.overlay) != nil { return false }
        if let isBusy, await isBusy() { return false }
        // After a relaunch Good Junk hands back this Mac's own unfinished hunt first. Full and top-up hunts only: finds
        // (urgent hunts) are the urgent lane's, beside this one.
        guard let (hunt, sheet) = try await client.claimHunt(workerId: id, kinds: Self.huntKinds) else {
            if let saved {
                events(.note("\(saved.name) wasn't handed back (finished, paused or taken by another Mac meanwhile)."))
                saveCurrent(nil)
            }
            return false
        }
        if let note = Self.resumeNote(saved, claimed: hunt) { events(.note(note)) }
        if saved?.huntId != hunt.id {
            saveCurrent(Current(huntId: hunt.id, productionId: hunt.production_id, segmentId: hunt.segment_id,
                                projectId: Self.projectId(productionId: hunt.production_id, segmentId: hunt.segment_id),
                                name: "CutGood hunt", since: Date()))
        }
        // Taken again (its lease ran out while FindGood was away): this run takes over from the hold.
        if held.contains(where: { $0.hunt.id == hunt.id }) {
            held.removeAll { $0.hunt.id == hunt.id }
            saveHeld()
        }
        current = hunt
        currentName = saved?.huntId == hunt.id && saved?.name != "CutGood hunt" ? saved!.name : "CutGood hunt"
        let projectId = Self.projectId(productionId: hunt.production_id, segmentId: hunt.segment_id)
        busyProjects.insert(projectId)
        defer { current = nil; busyProjects.remove(projectId) }
        do {
            try await work(hunt, sheet: sheet, workerId: id, events: events)
            saveCurrent(nil)
        } catch let error as GoodJunkError where error.code == "lease_lost" {
            posted[hunt.id] = nil; ownPosted[hunt.id] = nil
            saveCurrent(nil)
            let reason = Self.stopReason(error)
            events(.note("\(currentName): \(reason.lowercased().hasPrefix("taken") ? reason : reason + ".") Stopped here; nothing more is sent for it."))
            events(.stopped(hunt, name: currentName, reason: reason))
        } catch is CancellationError {
            // Stopped here (Take hunts off, signed out, quitting): the hunt goes back to the queue at once
            // rather than waiting out its lease. Quitting keeps it on disk, to carry on with after the relaunch.
            if !quitting {
                await release(hunt, workerId: id, events: events)
                saveCurrent(nil)
            }
            throw CancellationError()
        } catch {
            saveCurrent(nil)
            events(.note("The hunt failed: \(error.localizedDescription)"))
            try? await client.finishHunt(hunt.id, workerId: id, failed: error.localizedDescription)
            events(.finished(hunt, results: 0, failed: error.localizedDescription, note: nil))
        }
        return true
    }

    /// Gives the hunt back to Good Junk's queue (`POST /v1/hunts/:id/release`), outside any cancelled
    /// task so the request still goes. A Good Junk without the call leaves it to its lease, as before.
    func release(_ hunt: GJHunt, workerId: String, name given: String? = nil, events: @escaping @Sendable (Event) -> Void) async {
        let client = self.client
        let name = given ?? currentName
        let outcome = await Task.detached { () -> String in
            do {
                try await client.releaseHunt(hunt.id, workerId: workerId)
                return "Gave \(name) back to CutGood's queue; it carries on from here when it's taken again."
            } catch let error as GoodJunkError where error.status == 404 && error.code != "hunt_not_found" {
                return "Stopped \(name); it goes back to the queue when its lease runs out (Good Junk can't take it back yet)."
            } catch let error as GoodJunkError where error.code == "lease_lost" {
                return "Stopped \(name); it was no longer this Mac's."
            } catch {
                return "Stopped \(name); couldn't give it back (\(error.localizedDescription)), so it returns to the queue when its lease runs out."
            }
        }.value
        events(.note(outcome))
    }

    /// FindGood is quitting cleanly: the hunt being worked goes back to the queue now, and stays saved on
    /// disk (`Current`), so after the relaunch it carries on from where it was if it's handed back.
    public func prepareToQuit(events: @escaping @Sendable (Event) -> Void = { _ in }) async {
        quitting = true
        guard let workerId else { return }
        if let hunt = urgentHunt { await release(hunt, workerId: workerId, name: "the find for CutGood", events: Self.urgentEvents(events)) }
        guard let hunt = current else { return }
        await release(hunt, workerId: workerId, events: events)
    }

    /// Heartbeats every minute and takes hunts as they come, until cancelled. The clips held hunts
    /// are waiting for are worked in a lane of their own (`heldLane`) beside the hunts, a few at a
    /// time, so a resting site's clips land while other hunts go on, and every `sweepEvery` (and after
    /// each hunt) it withdraws options it sent that it has thrown out since (`sweepSent`). Held hunts'
    /// leases are renewed every two minutes throughout. Links pasted in CutGood (`linkLane`), options
    /// CutGood asked for as files (`deliveryLane`) and finds asked mid-round (`urgentLane`) have lanes of their own too.
    public func run(poll: Duration = .seconds(30), events: @escaping @Sendable (Event) -> Void) async {
        let keepalive = Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(120))
                if Task.isCancelled { break }
                await self.renewHeld(events: events)
            }
        }
        let lane = Task { await self.heldLane(poll: poll, events: events) }
        // Links pasted in CutGood never wait behind a hunt (hunts run for hours): a lane of their own.
        let links = Task { await self.linkLane(poll: poll, events: events) }
        // A file CutGood's agent is waiting for mid-round: a quick lane of its own, never behind a hunt.
        let deliveries = Task { await self.deliveryLane(poll: min(poll, .seconds(15)), events: events) }
        // A find CutGood's agent asked for mid-round: one at a time in a lane of its own, never behind a long hunt.
        let urgent = Task { await self.urgentLane(poll: min(poll, .seconds(15)), events: events) }
        defer { keepalive.cancel(); lane.cancel(); links.cancel(); deliveries.cancel(); urgent.cancel() }
        var lastBeat = Date.distantPast
        var lastSweep = Date.distantPast
        while !Task.isCancelled {
            do {
                if Date().timeIntervalSince(lastBeat) > 60 { try await heartbeat(); lastBeat = Date() }
                if try await claimAndHunt(events: events) {
                    // What that hunt threw out (a stock watermark on a second look) is withdrawn at once.
                    try await sweepSent(recheck: 0, events: events)
                    describeNewShots(events: events)
                    continue
                }
                if Date().timeIntervalSince(lastSweep) > sweepEvery {
                    lastSweep = Date()
                    try await sweepSent(events: events)
                }
            } catch is CancellationError {
                return
            } catch {
                events(.note("Good Junk: \(error.localizedDescription)"))
            }
            try? await Task.sleep(for: poll)
        }
    }

    // MARK: Withdrawing what was sent

    /// Between two sweeps of the clips sent to CutGood, while idle.
    public var sweepEvery: TimeInterval = 10 * 60
    /// At most this many clips sent to CutGood are checked again per sweep (an AI request each, from
    /// their saved contact sheets): about 36 an hour while idle.
    public var recheckPerSweep = 6

    /// Sends withdrawals to Good Junk; tests put a stub here.
    public typealias SendWithdrawals = @Sendable (_ workerId: String, _ productionId: String, _ segmentId: String, _ withdrawals: [GJWithdrawal]) async throws -> Void
    var sendWithdrawals: SendWithdrawals?
    func setSendWithdrawals(_ send: SendWithdrawals?) { sendWithdrawals = send }
    /// Checks clips again in a project (by candidate id); tests put a stub here. Nil uses `FindRun.recheck`.
    public typealias Recheck = @Sendable (_ projectId: String, _ candidateIds: [String]) async throws -> Void
    var recheckClips: Recheck?
    func setRecheck(_ recheck: Recheck?) { recheckClips = recheck }

    /// One sweep of the clips this Mac sent to CutGood (`foundFor` on the Overlay drive): up to
    /// `recheck` of those checked with an earlier found check are checked again (`Withdrawals.toRecheck`),
    /// then every option whose clip is thrown out now is withdrawn from the hunts it was sent for
    /// (`Withdrawals.pending`), and noted on its sidecar once Good Junk has it. One Good Junk couldn't
    /// take (offline) waits for the next sweep. Returns how many were checked and withdrawn.
    @discardableResult
    public func sweepSent(recheck limit: Int? = nil, events: @escaping @Sendable (Event) -> Void = { _ in }) async throws -> (rechecked: Int, withdrawn: Int) {
        let overlay = libraries.overlay
        guard let workerId, FileManager.default.fileExists(atPath: overlay.root.path), RunLock.heldElsewhere(overlay) == nil else { return (0, 0) }
        if let isBusy, await isBusy() { return (0, 0) }
        let store = FindProjects(library: overlay)
        var projects: [String: FindProject?] = [:]
        func project(_ productionId: String, _ segmentId: String) -> FindProject? {
            let id = Self.projectId(productionId: productionId, segmentId: segmentId)
            if let known = projects[id] { return known }
            let found = store.project(id)
            projects[id] = found
            return found
        }
        func candidate(_ productionId: String, _ segmentId: String, _ recordId: String) -> Candidate? {
            project(productionId, segmentId)?.candidates.first { $0.recordId == recordId }
        }
        var sources = (try? overlay.sources()) ?? .builtIn
        var records = overlay.loadRecords().filter { !($0.foundFor ?? []).isEmpty }

        // 1. Clips sent but checked before today's found check: checked again from their contact sheets.
        let stale = Withdrawals.toRecheck(records, sources: sources, limit: limit ?? recheckPerSweep) { record in
            (record.foundFor ?? []).contains { entry in candidate(entry.productionId, entry.segmentId, record.id)?.status == .checked }
        }
        var rechecked = 0
        if !stale.isEmpty {
            // By project: each clip in the first project that has it, checked.
            var byProject: [String: [String]] = [:]
            for record in stale {
                for entry in record.foundFor ?? [] {
                    guard let p = project(entry.productionId, entry.segmentId), let c = p.candidates.first(where: { $0.recordId == record.id }),
                          c.status == .checked else { continue }
                    byProject[p.id, default: []].append(c.id)
                    break
                }
            }
            events(.note("Checking \(stale.count) clip\(stale.count == 1 ? "" : "s") sent to CutGood again, for stock library watermarks…"))
            for (projectId, ids) in byProject.sorted(by: { $0.key < $1.key }) where !busyProjects.contains(projectId) {
                busyProjects.insert(projectId)
                defer { busyProjects.remove(projectId) }
                do {
                    try await recheck(projectId, ids, events: events)
                    rechecked += ids.count
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    events(.note("Couldn't check the clips sent to CutGood again: \(error.localizedDescription)"))
                    break
                }
            }
            // What the checks changed: records, projects and the blocked list.
            projects = [:]
            sources = (try? overlay.sources()) ?? .builtIn
            records = overlay.loadRecords().filter { !($0.foundFor ?? []).isEmpty }
        }

        // 2. Every option whose clip is thrown out now, withdrawn from the hunts it was sent for.
        let pending = Withdrawals.pending(records, sources: sources, candidate: candidate)
        guard !pending.isEmpty else { return (rechecked, 0) }
        let send: SendWithdrawals = sendWithdrawals ?? { [client] workerId, production, segment, list in
            try await client.withdrawResults(workerId: workerId, productionId: production, segmentId: segment, withdrawals: list)
        }
        var done: [Withdrawals.Pending] = []
        let groups = Dictionary(grouping: pending) { "\($0.productionId)\n\($0.segmentId)" }
        for key in groups.keys.sorted() {
            let group = groups[key]!
            do {
                try await send(workerId, group[0].productionId, group[0].segmentId,
                               group.map { GJWithdrawal(beat_id: $0.beatId, clip_id: $0.clipId, reason: $0.reason) })
                done += group
            } catch let error as GoodJunkError where error.code == "production_not_found" || error.code == "invalid_withdrawals" {
                // The production is gone, or no longer this person's to edit: nothing there to withdraw.
                // (A Good Junk without this call answers a plain 404, and that is tried again later.)
                events(.note("Couldn't withdraw \(group.count) option\(group.count == 1 ? "" : "s") from CutGood: \(error.message ?? error.code)."))
                done += group
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                // Offline: tried again on the next sweep.
                events(.note("Couldn't reach Good Junk to withdraw \(group.count) option\(group.count == 1 ? "" : "s"); trying again later."))
            }
        }
        for recordId in Set(done.map(\.clipId)) {
            guard let record = try? overlay.record(recordId) else { continue }
            try? overlay.save(Withdrawals.marked(record, done))
        }
        let sent = done.count
        if sent > 0 {
            let clips = Set(done.map(\.clipId)).count
            events(.note("Withdrew \(sent) option\(sent == 1 ? "" : "s") (\(clips) clip\(clips == 1 ? "" : "s")) from CutGood: \(done[0].reason)."))
        }
        return (rechecked, sent)
    }

    private func recheck(_ projectId: String, _ ids: [String], events: @escaping @Sendable (Event) -> Void) async throws {
        if let recheckClips { return try await recheckClips(projectId, ids) }
        let store = FindProjects(library: libraries.overlay)
        guard let project = store.project(projectId) else { return }
        let book = ProjectBook(project, store: store) { event in if case .project(let p) = event { events(.project(p)) } }
        _ = try await FindRun(library: libraries.overlay, options: options).recheck(book, ids: ids) { event in
            if case .note(let text) = event { events(.note(text)) }
        }
    }

    // MARK: Held hunts

    /// The held lane: works the clips held hunts wait for, a batch at a time, beside whatever hunt is
    /// running (never waiting for it to end), until cancelled. Rests `poll` when nothing was ready.
    func heldLane(poll: Duration = .seconds(30), events: @escaping @Sendable (Event) -> Void) async {
        while !Task.isCancelled {
            let worked: Bool
            do { worked = try await workHeld(events: events) } catch is CancellationError { return } catch { worked = false }
            if !worked { try? await Task.sleep(for: max(poll, .seconds(30))) }
        }
    }

    /// The held hunts the lane may take a batch for now, oldest first: not one whose project a run is
    /// working (the hunt being searched, a sweep), so two runs never write over one project.
    static func heldTurn(_ held: [Held], busy: Set<String>) -> [Held] {
        held.filter { !busy.contains($0.projectId) }.sorted { $0.since < $1.since }
    }

    /// How the held lane's notes read in the log: "Waiting clips for Air India · Segment 2: Fetching…",
    /// so Gather never takes them for the hunt being searched.
    public static func heldNote(_ name: String, _ text: String) -> String { "\(heldNotePrefix)\(name): \(text)" }
    public static let heldNotePrefix = "Waiting clips for "

    /// One batch for the hunts held open: parked clips whose site has a route awake again are
    /// fetched and checked, and their options sent to their hunt. A held hunt with nothing left
    /// waiting is reported done; one held past `holdFor` is reported done with what it has. True
    /// when it fetched or checked anything.
    public func workHeld(events: @escaping @Sendable (Event) -> Void) async throws -> Bool {
        guard let workerId, !held.isEmpty, FileManager.default.fileExists(atPath: libraries.overlay.root.path),
              RunLock.heldElsewhere(libraries.overlay) == nil else { return false }
        if let isBusy, await isBusy() { return false }
        let store = FindProjects(library: libraries.overlay)
        for entry in Self.heldTurn(held, busy: busyProjects) {
            guard held.contains(where: { $0.hunt.id == entry.hunt.id }), !busyProjects.contains(entry.projectId), !finishingHeld.contains(entry.hunt.id) else { continue }
            // One project file, not every project's (this runs every half minute while a hunt is held).
            guard let project = store.project(entry.projectId) ?? store.all().first(where: { $0.id == entry.projectId }) else {
                await finishHeld(entry, project: nil, note: nil, events: events)
                continue
            }
            busyProjects.insert(entry.projectId)
            defer { busyProjects.remove(entry.projectId) }
            let only = Set(entry.beats)
            let book = ProjectBook(project, store: store) { event in if case .project(let p) = event { events(.project(p)) } }
            var worked = 0
            let name = entry.name
            do {
                worked = try await FindRun(library: libraries.overlay, options: options).workParked(book, beats: only, limit: 4) { event in
                    switch event {
                    case .note(let text): events(.note(Self.heldNote(name, text)))
                    case .resting(let site, let until), .parked(let site, let until): events(.resting(site: site, until: until))
                    case .project, .paused, .live: break
                    }
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                events(.note("Couldn't fetch the clips \(entry.name) is waiting for: \(error.localizedDescription)"))
            }
            let now = await book.project
            let beats = (now.sheet?.huntable ?? []).filter { only.contains($0.id) }
            do {
                if worked > 0 {
                    let sent = try await postOptions(now, beats: beats, hunt: entry.hunt, workerId: workerId)
                    if let index = held.firstIndex(where: { $0.hunt.id == entry.hunt.id }) { held[index].sent += sent; saveHeld() }
                    if sent > 0 { events(.note(Self.heldNote(entry.name, "sent \(sent) more option\(sent == 1 ? "" : "s") to CutGood."))) }
                }
                let left = FindRun.parked(in: now, only: only).count
                if left == 0 {
                    await finishHeld(entry, project: now, note: "Every clip that waited has been fetched and checked.", events: events)
                } else if Date().timeIntervalSince(entry.since) > holdFor {
                    await finishHeld(entry, project: now, note: "\(left) clip\(left == 1 ? "" : "s") still waited for a route after \(Self.hours(holdFor)); they'll come when these beats are hunted again.", events: events)
                }
            } catch let error as GoodJunkError where error.code == "lease_lost" {
                drop(entry, events: events)
            }
            if worked > 0 { return true }
        }
        return false
    }

    /// Renews every held hunt's lease, with a note on what it's waiting for; reports done the ones
    /// held past `holdFor`, and lets go of any whose lease was lost.
    func renewHeld(events: @escaping @Sendable (Event) -> Void) async {
        guard let workerId else { return }
        let store = FindProjects(library: libraries.overlay)
        for entry in held {
            let project = store.project(entry.projectId) ?? store.all().first { $0.id == entry.projectId }
            let only = Set(entry.beats)
            let waiting = project.map { FindRun.parked(in: $0, only: only) } ?? []
            // A batch may have saved its final check but still be uploading the options.
            // Continue renewing its lease; the batch finishes after posting those options.
            let busy = busyProjects.contains(entry.projectId) || finishingHeld.contains(entry.hunt.id)
            if waiting.isEmpty, !busy {
                await finishHeld(entry, project: project, note: project == nil ? nil : "Every clip that waited has been fetched and checked.", events: events)
                continue
            }
            if Date().timeIntervalSince(entry.since) > holdFor, !busy {
                let left = waiting.count
                await finishHeld(entry, project: project, note: "\(left) clip\(left == 1 ? "" : "s") still waited for a route after \(Self.hours(holdFor)); they'll come when these beats are hunted again.", events: events)
                continue
            }
            let done = project.map { p in (p.sheet?.huntable ?? []).filter { only.contains($0.id) && p.coverage($0).met }.count } ?? 0
            // Which of their sites are resting on every route now: the rest were left at the time limit.
            var resting = Set<String>()
            for site in Set(waiting.map { $0.parked ?? HostGate.site($0.url) }) {
                if await options.gate.wakes(site, among: [.home] + options.fetch.routes) != nil { resting.insert(site) }
            }
            do {
                try await client.huntProgress(entry.hunt.id, workerId: workerId, stage: "waiting", beatsDone: done, beatsTotal: entry.beats.count,
                                              note: Self.waitingNote(waiting, resting: resting))
            } catch let error as GoodJunkError where error.code == "lease_lost" {
                drop(entry, events: events)
            } catch {
                // Offline for now: tried again in two minutes, while the lease lasts.
            }
        }
    }

    /// What a held hunt waits for, truthfully: "6 clips wait for YouTube, resting on every route; this
    /// hunt stays open for them." Only clips whose site rests on every route now (`resting`) are said
    /// to wait for it; the rest were left when the hunt reached its time limit (or their site has woken
    /// since) and are fetched next: "3 clips left at the hunt's time limit are fetched next".
    static func waitingNote(_ waiting: [Candidate], resting: Set<String>) -> String {
        func clips(_ n: Int) -> String { "\(n) clip\(n == 1 ? "" : "s")" }
        let site = { (candidate: Candidate) in candidate.parked ?? HostGate.site(candidate.url) }
        let rests = waiting.filter { resting.contains(site($0)) }
        let others = waiting.filter { !resting.contains(site($0)) }
        var parts: [String] = []
        if !rests.isEmpty {
            let sites = Set(rests.map(site)).sorted().map(FindRun.siteName)
            parts.append("\(clips(rests.count)) \(rests.count == 1 ? "waits" : "wait") for \(FindRun.list(sites)), resting on every route")
        }
        if !others.isEmpty {
            let timeLimit = others.contains { ($0.problem ?? "").contains("time limit") }
            let why = timeLimit ? "left at the hunt's time limit" : "whose site is awake again"
            parts.append("\(clips(others.count)) \(why) \(others.count == 1 ? "is" : "are") fetched next")
        }
        return FindRun.capitalised(parts.joined(separator: "; ")) + "; this hunt stays open for \(waiting.count == 1 ? "it" : "them")."
    }

    static func hours(_ seconds: TimeInterval) -> String {
        let hours = Int((seconds / 3600).rounded())
        return hours == 1 ? "an hour" : "\(hours) hours"
    }

    /// Keeps a hunt open for its parked clips (in place of one with the same id).
    func hold(_ entry: Held) {
        held.removeAll { $0.hunt.id == entry.hunt.id }
        held.append(entry)
        saveHeld()
    }

    /// The hunt's lease is gone (it was cancelled, or ran out): let go of it. Its clips stay parked
    /// in the project, for the next time those beats are hunted.
    private func drop(_ entry: Held, events: @escaping @Sendable (Event) -> Void) {
        held.removeAll { $0.hunt.id == entry.hunt.id }
        saveHeld()
        posted[entry.hunt.id] = nil
        events(.note("\(entry.name) is no longer this Mac's to finish; its waiting clips stay in the project for next time."))
    }

    /// Reports a held hunt done, with a note on how it ended.
    private func finishHeld(_ entry: Held, project: FindProject?, note: String?, events: @escaping @Sendable (Event) -> Void) async {
        // Keep the durable entry until the server acknowledges completion. A temporary
        // network failure must leave it available for renewal and retry.
        guard held.contains(where: { $0.hunt.id == entry.hunt.id }), let workerId,
              finishingHeld.insert(entry.hunt.id).inserted else { return }
        defer { finishingHeld.remove(entry.hunt.id) }
        let only = Set(entry.beats)
        let done = project.map { p in (p.sheet?.huntable ?? []).filter { only.contains($0.id) && p.coverage($0).met }.count } ?? 0
        let given = project.map { p in Self.gaveUp(p, beats: (p.sheet?.huntable ?? []).filter { only.contains($0.id) }, own: ownPosted[entry.hunt.id]) } ?? []
        do {
            // Also covers a previous batch whose result upload failed after its final check.
            if let project {
                let beats = (project.sheet?.huntable ?? []).filter { only.contains($0.id) }
                let sent = try await postOptions(project, beats: beats, hunt: entry.hunt, workerId: workerId)
                if let index = held.firstIndex(where: { $0.hunt.id == entry.hunt.id }) { held[index].sent += sent; saveHeld() }
            }
            try await client.huntProgress(entry.hunt.id, workerId: workerId, stage: "done", beatsDone: done, beatsTotal: entry.beats.count, note: note,
                                          gaveUp: given)
            try await client.finishHunt(entry.hunt.id, workerId: workerId, failed: nil)
        } catch let error as GoodJunkError where error.code == "lease_lost" {
            drop(entry, events: events)
            return
        } catch {
            events(.note("Couldn't finish \(entry.name) yet; it will be retried: \(error.localizedDescription)"))
            return
        }
        let sent = held.first(where: { $0.hunt.id == entry.hunt.id })?.sent ?? entry.sent
        held.removeAll { $0.hunt.id == entry.hunt.id }
        saveHeld()
        posted[entry.hunt.id] = nil
        ownPosted[entry.hunt.id] = nil
        capsFor[entry.hunt.id] = nil
        events(.finished(entry.hunt, results: sent, failed: nil, note: note))
        events(.note("Finished \(entry.name): \(done) of \(entry.beats.count) beats have enough." + (note.map { " " + $0 } ?? "")))
    }

    /// The beats a hunt gave up on, for `gave_up`: those the finder said no camera could show, and, when
    /// `own` is known (the hunt's rounds are over), those with no counted option and none of your own.
    static func gaveUp(_ project: FindProject, beats: [Beat], own: [String: Int]?) -> [GJGaveUp] {
        let list = beats.compactMap { beat -> GJGaveUp? in
            if project.isUnfilmable(beat), let given = project.unfilmable[beat.id] {
                return GJGaveUp(beat: beat.id, reason: .unfilmable, note: given.reason)
            }
            guard let own, (own[beat.id] ?? 0) == 0, (project.quota?.ownHad[beat.id] ?? 0) == 0,
                  !project.options(for: beat.id).contains(where: { $0.candidate.sourceTier.counts }) else { return nil }
            // Dug for (`HuntEffort`): what it tried, and CutGood leaves it to Simon.
            if HuntEffort.effort(beat) == .dig {
                return GJGaveUp(beat: beat.id, reason: .nothing_found, note: HuntEffort.nothingNote(tried: project.tried[beat.id] ?? []))
            }
            // After the photo round (`PhotoRound`): no photo either, so CutGood animates it.
            let photo = project.quota?.photosTried.contains(beat.id) == true
            return GJGaveUp(beat: beat.id, reason: .nothing_found, note: photo ? noPhotoNote : "Nothing usable from official, media or archive sources after every round.")
        }
        return Array(list.prefix(GJGaveUp.listLimit))
    }

    /// A beat given up on after its photo round too. CutGood reads "no photo" in it (`GaveUp.photoTried`).
    static let noPhotoNote = "Nothing usable from official, media or archive sources after every round, and no photo either."

    /// The project folder for a production's segment: `<production>-<segment>`.
    public static func projectId(productionId: String, segmentId: String) -> String {
        FindProject.slug("\(productionId) \(segmentId)")
    }

    /// Works a claimed hunt to the end. `urgent`: a find from the urgent lane, beside the hunt being worked, so it
    /// leaves that hunt's name alone, searches with a lighter hand (`urgentOptions`) and is never held open.
    func work(_ hunt: GJHunt, sheet jobSheet: BeatSheet, workerId: String, urgent: Bool = false,
              events: @escaping @Sendable (Event) -> Void) async throws {
        let overlay = libraries.overlay
        let detail = try? await client.production(hunt.production_id)
        let segment = detail?.segments.first { $0.id == hunt.segment_id }
        let name = [detail?.production.title, segment?.title].compactMap { $0 }.joined(separator: " · ")
        let label = name.isEmpty ? (saved?.huntId == hunt.id ? saved!.name : urgent ? "the find for CutGood" : "CutGood hunt") : name
        if !urgent { currentName = label }
        if var current = saved, current.huntId == hunt.id, current.name != label { current.name = label; saveCurrent(current) }
        events(.claimed(hunt, name: label))
        events(.note("Hunting \(jobSheet.huntable.count) beat\(jobSheet.huntable.count == 1 ? "" : "s") for \(label), from CutGood."))
        await learnFromFeedback(events: events)

        // The job's beats become a Find project on the Overlay drive. Hunting the same segment again
        // keeps what was found before.
        let store = FindProjects(library: overlay)
        let projectId = Self.projectId(productionId: hunt.production_id, segmentId: hunt.segment_id)
        var project = store.project(projectId) ?? store.all().first { $0.id == projectId } ?? {
            var fresh = FindProject(name: label)
            fresh.id = projectId
            return fresh
        }()
        project.name = label
        // A project made with an earlier default prompt (never edited) takes today's: a segment hunted
        // before keeps its finds, not its old instructions.
        project.prompt = FindProject.migratedPrompt(project.prompt)
        if let text = segment?.version?.text_markdown { project.script = ScriptReading.text(text, title: segment?.title) }
        var sheet = jobSheet
        sheet.contract = nil
        if sheet.source == nil, let version = hunt.segment_version {
            sheet.source = BeatSource(productionId: hunt.production_id, segmentId: hunt.segment_id, segmentVersion: version)
        }
        sheet.script = BeatSheet.fingerprint(project.script)
        // What the script says around each beat: CutGood's, out of the note it rode in through Good Junk,
        // else found in the segment's script here; and what the video is about.
        sheet = BeatContext.received(sheet, script: project.script, topic: BeatContext.topic(video: detail?.production.title, segment: segment?.title))
        // How hard to look (`HuntEffort`): a beat to dig for is hunted for its real subject only.
        sheet.beats = sheet.beats.map(HuntEffort.prepared)
        // The segment's beats so far stay; this hunt's are added (or replace their older copies). Beats
        // made again in CutGood replace the old ones instead (`sheetChange`). The hunt works only its own.
        let taken = Self.taking(sheet, into: project)
        project = taken.project
        // The video's shape: a landscape video's hunt turns vertical videos away (an older CutGood's hunt is for one).
        project.picture = sheet.picture ?? .landscape
        if taken.change == .replace { events(.note("CutGood made \(label)'s beats again: the old beats are let go, the clips stay in the library.")) }
        let caps = Self.caps(hunt.options)
        capsFor[hunt.id] = caps
        if let o = hunt.options {
            var target = CoverageTarget(videos: o.videos, stills: o.stills)
            // Enough found options beside your own two: the hunt stops looking for a beat once it has them.
            if let caps {
                let room = max(1, caps.total - caps.own)
                target.videos = min(target.videos, room); target.stills = min(target.stills, room)
            }
            project.target = target
        }
        try store.save(project)
        events(.project(project))

        let beats = sheet.huntable
        // Made beats (a map, an animation) get a couple of your own clips to offer beside the animation.
        let fallbacks = (caps?.fallback ?? 0) > 0 ? sheet.fallbacks : []
        let total = beats.count
        // Taken again (its lease ran out mid-hunt, FindGood was updated or relaunched): it carries on from
        // what it already sent, never from scratch (`Resume`).
        // What this Mac saved while working it (`Current`) counts too, so a relaunch never picks your own
        // B-roll again or sends an option twice, even when Good Junk can't be asked just now.
        var fromGoodJunk: Resume?
        // Exact picks of your own already sent, for the finder's word on what a beat has.
        var resumedOwnExact: [String: Int] = [:]
        // And their readings, for the done rule by readings (`HuntReadings`).
        var resumedOwnReadings: [String: [Beat.Reading.Kind: Int]] = [:]
        if hunt.results > 0 || saved?.huntId == hunt.id, let earlier = try? await client.hunt(hunt.id).results {
            fromGoodJunk = Self.resume(earlier, beats: beats + fallbacks)
            resumedOwnExact = Self.ownExact(earlier, beats: beats)
            resumedOwnReadings = Self.ownReadings(earlier.filter { $0.meta?.withdrawn == nil && ($0.fit == "exact" || $0.fit == "close") }
                .map { ($0.beat_id, $0.library_kind, $0.reading) }, beats: beats)
        }
        let resume = Self.resuming(saved, hunt: hunt, fromGoodJunk: fromGoodJunk)
        if let caps {
            project.quota = HuntQuota(own: caps.own, found: caps.found, total: caps.total, ownHad: resume.ownHad, ownExact: resumedOwnExact, offered: [])
            project.quota?.ownReadings = resumedOwnReadings
        }
        let resumedDone = Self.done(beats, project: project, resume: resume, caps: caps)
        let short = beats.filter { !resumedDone.contains($0.id) }
        if resume.resumed {
            events(.note("Picking up where it left off: \(resumedDone.count) of \(total) beats already have their options; \(short.count) to go."))
            events(.progress(huntId: hunt.id, done: resumedDone.count, total: total))
        }
        try await client.huntProgress(hunt.id, workerId: workerId, stage: "library", beatsDone: resumedDone.count, beatsTotal: total,
                                      note: resume.resumed ? "Picking up where it left off" : "Searching your own B-roll")
        // Each batch of beats as it starts goes to Good Junk as "Searching for B088–B092…": CutGood takes a
        // later beat named there to mean the earlier ones are done being hunted (`BatchNotes`).
        let batchStage = StageBox("library", done: resumedDone.count)
        let batchNotes = BatchNotes { [client] note in
            let (stage, done) = await batchStage.value
            try? await client.huntProgress(hunt.id, workerId: workerId, stage: stage, beatsDone: done, beatsTotal: total, note: note)
        }

        // Hunt Again: what was offered for this segment before is never offered (or counted) again.
        let offered: Set<String> = caps?.more == true ? Self.offered(hunt, in: [libraries.overlay] + (libraries.broll.map { [$0] } ?? [])) : []

        // Your own B-roll first: the free search shortlists, the AI picks from the clips' descriptions.
        // Offered as options straight away; on Hunt Again too, the next best of your own.
        // Your own B-roll was picked and sent before it was taken again: not asked a second time.
        var results = resume.ownDone ? [] : try await brollOptions(for: sheet, beats: beats + fallbacks, caps: caps, excluding: offered, picture: project.picture,
                                                                   searching: { await batchNotes.searching($0) }, events: events)
        if resume.ownDone {
            ownPosted[hunt.id] = resume.ownPosted
        } else if !fallbacks.isEmpty {
            results += overlayFallback(fallbacks, sheet: sheet, have: Set(results.map(\.beat_id)), limit: caps?.fallback ?? 0, excluding: offered,
                                       picture: project.picture)
        }
        events(.own(huntId: hunt.id, beats: Dictionary(grouping: results.filter { $0.library_kind == "broll" }, by: \.beat_id).mapValues(\.count)))
        if !results.isEmpty {
            events(.note("\(Set(results.map(\.beat_id)).count) beats have B-roll of your own."))
            try await client.postResults(hunt.id, workerId: workerId, results: results)
            for result in results where result.library_kind == "broll" { ownPosted[hunt.id, default: [:]][result.beat_id, default: 0] += 1 }
            markOffered(results.filter { $0.library_kind == "broll" }, hunt: hunt)
        }
        // Your own B-roll is done with for this hunt: a relaunch doesn't ask the AI for it again.
        if var current = saved, current.huntId == hunt.id {
            current.ownDone = true
            current.ownPosted = ownPosted[hunt.id] ?? [:]
            saveCurrent(current)
        }

        // Then the found library (the Overlay library's clips from earlier videos), checked against
        // these beats; the web only for beats your own and the found library leave short.
        if let caps {
            project.quota = HuntQuota(own: caps.own, found: caps.found, total: caps.total,
                                      ownHad: Self.goodOwn(results, beats: beats).merging(resume.ownHad) { max($0, $1) },
                                      ownExact: Self.goodOwn(results, beats: beats, exactOnly: true).merging(resumedOwnExact) { max($0, $1) }, offered: offered)
            let picked = results.filter { result in
                guard case .object(let meta)? = result.meta, meta["checked"] == .bool(true) else { return false }
                return result.fit == "exact" || result.fit == "close"
            }
            project.quota?.ownReadings = Self.ownReadings(picked.map { result in
                guard case .object(let meta)? = result.meta, case .string(let kind)? = meta["reading"] else { return (result.beat_id, result.library_kind, nil) }
                return (result.beat_id, result.library_kind, HuntReadings.kind(kind))
            }, beats: beats).merging(resumedOwnReadings) { mine, _ in mine }
        }
        posted[hunt.id] = resume.posted
        // A beat counts as done once the project has its options, or it had them when the hunt was taken again.
        let doneCount: @Sendable (FindProject) -> Int = { p in beats.filter { resumedDone.contains($0.id) || p.satisfied($0) }.count }
        // Cancelled in CutGood (Pause Hunting): Good Junk answers the next write `lease_lost`, and the
        // hunt stops there, its downloads and AI requests with it.
        let stop = StopBox()
        let reported = Reported()
        // Every change to the project, as the book saves it: shown live, and the beats done counted, so
        // Gather's "This search: N of M" and Good Junk's progress move as beats get their options.
        let changed: @Sendable (FindProject) -> Void = { [client] p in
            events(.project(p))
            let done = doneCount(p)
            Task {
                await batchStage.set(done: done)
                guard await reported.changed(done) else { return }
                events(.progress(huntId: hunt.id, done: done, total: total))
                do {
                    try await client.huntProgress(hunt.id, workerId: workerId, stage: "hunting", beatsDone: done, beatsTotal: total,
                                                  gaveUp: Self.gaveUp(p, beats: short, own: nil))
                } catch let error as GoodJunkError where error.code == "lease_lost" {
                    await stop.stop(error)
                } catch {}
            }
        }
        let book = ProjectBook(project, store: store) { event in if case .project(let p) = event { changed(p) } }
        let lease = Task { [client] in
            // Progress renews the 10-minute lease; keep it alive between beats, and send the options
            // beats have so far, so CutGood shows them while the hunt goes on.
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(120))
                if Task.isCancelled { break }
                let now = await book.project
                do {
                    let sent = try await self.postOptions(now, beats: beats, hunt: hunt, workerId: workerId)
                    if sent > 0 { events(.note("Sent \(sent) more option\(sent == 1 ? "" : "s") to CutGood.")) }
                    let done = doneCount(now)
                    try await client.huntProgress(hunt.id, workerId: workerId, stage: "hunting", beatsDone: done, beatsTotal: total,
                                                  gaveUp: Self.gaveUp(now, beats: short, own: nil))
                } catch let error as GoodJunkError where error.code == "lease_lost" {
                    await stop.stop(error)
                    break
                } catch {}
            }
        }
        defer { lease.cancel() }
        var huntOptions = urgent ? Self.urgentOptions(options) : options
        // No transcripts while hunting: the found check reads the frames (hunt-rules, 2026-10-07).
        huntOptions.transcribe = false
        let runner = FindRun(library: overlay, options: huntOptions)
        var paused: String?
        let pausedBox = Paused()
        let running = Task {
            // Only the beats still short go through the found library and the web again.
            try await runner.hunt(book, beats: Set(short.map(\.id))) { event in
                switch event {
                case .note(let text):
                    events(.note(text))
                    if let note = BatchNotes.batch(in: text, beats: short.map(\.id)) {
                        Task { await batchStage.set("hunting"); await batchNotes.post(note) }
                    }
                case .resting(let site, let until), .parked(let site, let until): events(.resting(site: site, until: until))
                case .paused(let detail): Task { await pausedBox.set(detail) }
                case .live(let live): events(.live(huntId: hunt.id, live))
                // The book reports every change (`changed`); the run never sends the project itself.
                case .project: break
                }
            }
        }
        await stop.onStop { running.cancel() }
        let outcome: FindRun.Outcome
        do {
            outcome = try await withTaskCancellationHandler { try await running.value } onCancel: { running.cancel() }
        } catch {
            if let lost = await stop.error { throw lost }
            throw error
        }
        if let lost = await stop.error { throw lost }
        paused = await pausedBox.value
        lease.cancel()
        await batchNotes.close()

        // Each beat's options: whatever wasn't sent while hunting.
        let finished = await book.project
        try await postOptions(finished, beats: beats, hunt: hunt, workerId: workerId)
        let totalSent = results.count + (posted[hunt.id]?.count ?? 0)

        let done = doneCount(finished)
        let failure = paused.map { "Paused: the AI hit its usage limit (\($0)). Hunt again later." }
        // Clips parked for a resting site: the hunt stays open for them while the next one goes ahead.
        let waiting = FindRun.parked(in: finished, only: Set(beats.map(\.id)))
        if !waiting.isEmpty, holdFor > 0, failure == nil, !urgent {
            let note = [outcome.note, "This hunt stays open for them."].compactMap { $0 }.joined(separator: " ")
            try await client.huntProgress(hunt.id, workerId: workerId, stage: "waiting", beatsDone: done, beatsTotal: total, note: note,
                                          gaveUp: Self.gaveUp(finished, beats: short, own: nil))
            hold(Held(hunt: hunt, name: label, projectId: projectId, beats: beats.map(\.id), since: Date(), sent: totalSent))
            events(.waiting(hunt, name: label, clips: waiting.count, note: note))
            events(.note("Sent \(totalSent) option\(totalSent == 1 ? "" : "s") for \(label) to CutGood; \(done) of \(total) beats have enough. "
                         + "\(waiting.count) clip\(waiting.count == 1 ? "" : "s") wait for a route; the next hunt goes ahead meanwhile."))
            return
        }
        // Beats given up on: unfilmable, or every round over with nothing counted (your own B-roll counts).
        // A paused hunt's rounds didn't all run: only the unfilmable ones then.
        let given = Self.gaveUp(finished, beats: short, own: failure == nil ? ownPosted[hunt.id] ?? [:] : nil)
        posted[hunt.id] = nil; ownPosted[hunt.id] = nil; capsFor[hunt.id] = nil
        try await client.huntProgress(hunt.id, workerId: workerId, stage: "done", beatsDone: done, beatsTotal: total, note: outcome.note,
                                      gaveUp: given)
        try await client.finishHunt(hunt.id, workerId: workerId, failed: failure)
        events(.finished(hunt, results: totalSent, failed: failure, note: outcome.note))
        events(.note("Sent \(totalSent) option\(totalSent == 1 ? "" : "s") for \(label) to CutGood; \(done) of \(total) beats have enough."))
    }

    /// Options (beat and clip) already sent, per hunt.
    private var posted: [String: Set<String>] = [:]
    /// Your own B-roll options sent, per hunt and beat: the found ones fill up to `HuntCaps.total` beside them.
    private var ownPosted: [String: [String: Int]] = [:]
    func setOwnPosted(_ huntId: String, _ counts: [String: Int]) { ownPosted[huntId] = counts }
    func setCaps(_ huntId: String, _ caps: HuntCaps?) { capsFor[huntId] = caps }
    /// The name of the hunt being worked, for saying it stopped.
    private var currentName = "CutGood hunt"
    /// The caps each hunt asked for (nil: post every fit, as before).
    private var capsFor: [String: HuntCaps] = [:]

    /// Sends the checked Overlay options not sent yet (exact and close first), each with a thumbnail,
    /// and notes foundFor on each clip. Returns how many were new.
    @discardableResult
    func postOptions(_ project: FindProject, beats: [Beat], hunt: GJHunt, workerId: String) async throws -> Int {
        let overlay = libraries.overlay
        let overlayName = overlay.info()?.name ?? overlay.root.lastPathComponent
        var results: [GJResultInput] = []
        var offered: [String: [ClipRecord.FoundFor]] = [:]
        let sources = (try? overlay.sources()) ?? .builtIn
        let caps = capsFor[hunt.id] ?? hunt.options?.caps
        for beat in beats {
            // A beat that must show a named thing waits for its research's first search before its found options go, so
            // the found library's clips don't take its room first (`FindProject.awaitsResearch`).
            if project.awaitsResearch(beat) { continue }
            // With caps: what is left of the total beside your own B-roll, less what this hunt sent already. The photo
            // round's photos have their own room (`PhotoRound.perBeat`): a backup never takes a video's place.
            let sent = posted[hunt.id]?.filter { $0.hasPrefix(beat.id + "/") } ?? []
            let photosSent = project.candidates.filter { $0.photoRound == true && $0.recordId.map { sent.contains("\(beat.id)/\($0)") } ?? false }.count
            // A dig beat's room is its six (`HuntEffort.total`).
            var room = caps.map { $0.others(afterOwn: ownPosted[hunt.id]?[beat.id] ?? 0) + HuntEffort.total(beat, $0.total) - $0.total - (sent.count - photosSent) } ?? .max
            var photoRoom = PhotoRound.perBeat - photosSent
            // Never a creator's clip (`options(for:)` leaves them out). The found library's first, then
            // the web's; with caps, a still for a video beat only after the rounds, and only while
            // there are fewer than two videos (`stillsLast`).
            var all = Self.libraryFirst(project.options(for: beat.id), found: caps?.found)
            // A beat with readings: each reading's share first, so the room goes to different readings (`HuntReadings.ordered`).
            let kinds = HuntReadings.kinds(beat)
            if !kinds.isEmpty {
                let own = project.quota?.ownReadings[beat.id] ?? [:]
                all = HuntReadings.ordered(all, kinds: kinds, have: own, counted: own.values.reduce(0, +)) { $0.candidate.label($0.match) }
            }
            // A dig beat: two from each direction (kind of footage) before a third of one (`HuntEffort.directions`).
            if HuntEffort.effort(beat) == .dig { all = HuntEffort.directions(all) { $0.candidate.kindOrFootage.rawValue } }
            if caps != nil {
                all = Self.stillsLast(all, beat: beat, project: project, ownVideos: ownPosted[hunt.id]?[beat.id] ?? 0) { candidate in
                    guard let id = candidate.recordId, let media = try? overlay.record(id)?.media, media.width > 0 else { return nil }
                    return (media.width, media.height)
                }
            }
            let least = StillSize.minPixels()
            for (rank, option) in all.enumerated() {
                let backup = option.candidate.photoRound == true
                guard backup ? photoRoom > 0 : room > 0 else { continue }
                guard let recordId = option.candidate.recordId, !(posted[hunt.id]?.contains("\(beat.id)/\(recordId)") ?? false),
                      let record = try? overlay.record(recordId), let copy = record.library else { continue }
                // Thrown out since (or withdrawn before): never offered again.
                guard Withdrawals.reason(record, sources: sources, candidate: option.candidate) == nil,
                      !record.isWithdrawn(productionId: hunt.production_id, segmentId: hunt.segment_id, beatId: beat.id) else { continue }
                // A vertical video is never offered for a landscape video (checked before the size was known).
                guard record.fits(project.picture) else { continue }
                // A still too small for the video is never offered (`StillSize`).
                // A photo-round still under 500 pixels is sent only AI enhanced (`StillEnhance`), so the old-subject floor is 500 here.
                let floor = option.candidate.photoRound == true
                    ? max(StillEnhance.below, StillSize.minPixels(for: beat, sheet: project.sheet, normal: least, rare: StillSize.rareMinPixels(normal: least), enhancing: true))
                    : least
                guard option.candidate.upscaled != nil || record.stillBigEnough(floor, picture: project.picture) else { continue }
                // Hunt Again: the next best, never one offered for this beat before.
                if caps?.more == true, (record.foundFor ?? []).contains(where: {
                    $0.productionId == hunt.production_id && $0.segmentId == hunt.segment_id && $0.beatId == beat.id
                }) { continue }
                if backup { photoRoom -= 1 } else { room -= 1 }
                let still = option.candidate.media == .still || record.media?.codec == "still"
                // The checker's stretches as the indexed shots they overlap most: real cut points, each shot's crop, and up to
                // two more shots of the same video for the beat when the check found them (docs/SHOT_LANGUAGE.md).
                // The copy with its logos painted out, when there is one; its crops keep clear of only what painting can't remove.
                let offeredPath = record.offeredPath(in: overlay.root) ?? copy.relativePath
                let file = overlay.root.appendingPathComponent(offeredPath)
                func frame(_ moment: GJMoment) -> Double? { moment.start.map { $0 + min(0.5, max(0, ((moment.end ?? $0) - $0) / 4)) } }
                var shots: (moments: [GJMoment], meta: [String: JSONValue], shots: [String?])?
                if !still {
                    let wanted = ([option.match] + option.candidate.matches
                        .filter { $0.beat == beat.id && $0.fit.counts && $0 != option.match }.sorted { $0.fit.rank < $1.fit.rank })
                        .map { ClipRecord.Wanted(start: $0.start, end: $0.end, note: $0.note, fit: $0.fit.rawValue) }
                    shots = record.asShots(wanted, limit: 1 + min(2, max(0, room)))
                    if let found = shots, found.moments.count > 1 {
                        var thumbs: [String?] = [nil]
                        for (k, moment) in found.moments.enumerated().dropFirst() {
                            var thumb: String?
                            if let jpeg = try? await Thumbnail.jpeg(of: file, at: frame(moment), still: false) {
                                thumb = try? await client.putThumb(hunt.id, workerId: workerId, name: "\(beat.id)-\(record.id)-\(found.shots[k] ?? "\(k)")", jpeg: jpeg)
                            }
                            thumbs.append(thumb)
                        }
                        shots = record.asShots(wanted, limit: found.moments.count, thumbs: thumbs)
                        room -= found.moments.count - 1
                    }
                }
                let shot = (moment: shots?.moments.first ?? GJMoment(start: option.match.start, end: option.match.end, note: option.match.note),
                            meta: shots?.meta ?? [:])
                var thumbKey: String?
                if let jpeg = try? await Thumbnail.jpeg(of: file, at: frame(shot.moment) ?? option.match.start, still: still) {
                    thumbKey = try? await client.putThumb(hunt.id, workerId: workerId, name: "\(beat.id)-\(record.id)", jpeg: jpeg)
                }
                var meta: [String: JSONValue] = [:]
                if let publisher = record.origin?.publisher ?? option.candidate.publisher { meta["publisher"] = .string(publisher) }
                if let credit = record.origin?.credit { meta["credit"] = .string(credit) }
                if let kind = option.candidate.sourceKind ?? record.origin?.sourceKind { meta["source_kind"] = .string(kind) }
                let tier = option.candidate.knownTier ?? record.origin?.effectiveTier ?? option.candidate.sourceTier
                meta["tier"] = .number(Double(tier.rawValue))
                if let reason = option.candidate.tierReason ?? record.origin?.tierReason { meta["tier_reason"] = .string(reason) }
                // From the found library: downloaded for an earlier video, not fresh from the web.
                if Self.foundEarlier(option.candidate, record: record, hunt: hunt) { meta["found_earlier"] = .bool(true) }
                if let channel = record.origin?.channel ?? option.candidate.channel { meta["channel"] = .string(channel) }
                if let handle = record.origin?.handle ?? option.candidate.handle { meta["channel_handle"] = .string(handle) }
                // v8: the reading that found it, the label CutGood shows beside the fit.
                if let kind = option.candidate.label(option.match), kinds.contains(kind) { meta["reading"] = .string(kind.rawValue) }
                // Found in the photo round: the picture for a beat with no video, else a backup (CutGood says so).
                if option.candidate.photoRound == true { meta["photo_round"] = .bool(true) }
                // What kind of video it is (a commercial, the news, an interview…), which CutGood shows and its judges choose by.
                if let kind: FootageKind = still ? .photo : option.candidate.videoKind ?? record.origin?.videoKind { meta["video_kind"] = .string(kind.rawValue) }
                if let upscaled = option.candidate.upscaled { meta["upscaled"] = .string(upscaled) }
                // A photo-round still from anywhere but Commons: the page and site it came from, as web photos are often copyrighted.
                let page = option.candidate.foundOn ?? record.origin?.url ?? option.candidate.url
                if option.candidate.photoRound == true, still, let site = WebPhoto.site(page: page, file: option.candidate.url) {
                    meta["source_site"] = .string(site)
                    meta["source_page"] = .string(page)
                }
                // Where it came from, all of it (Simon, 2026-10-17: "make it clear where it came from… keep track of all of this"):
                // how it was come by, the page it was on, when it was published and fetched, why the finder picked it.
                Self.addProvenance(&meta, candidate: option.candidate, record: record)
                meta.merge(record.sizeMeta) { a, _ in a }
                meta.merge(shot.meta) { a, _ in a }
                meta = Self.fitted(meta)
                results.append(GJResultInput(beat_id: beat.id, rank: rank, clip_id: record.id, library_kind: "overlay", library_name: overlayName,
                                             relative_path: offeredPath, media: still ? "still" : "video",
                                             title: option.candidate.title ?? record.origin?.title, source_url: option.candidate.url,
                                             fit: option.match.fit.rawValue, moments: shots?.moments ?? [shot.moment],
                                             duration: record.media?.durationSeconds, thumb_key: thumbKey, meta: meta.isEmpty ? nil : .object(meta)))
                offered[record.id, default: []].append(ClipRecord.FoundFor(productionId: hunt.production_id, segmentId: hunt.segment_id, beatId: beat.id))
            }
        }
        guard !results.isEmpty else { return 0 }
        try await client.postResults(hunt.id, workerId: workerId, results: results)
        for result in results { posted[hunt.id, default: []].insert("\(result.beat_id)/\(result.clip_id)") }
        savePosted(hunt.id)
        // foundFor in each offered clip's sidecar: found for one production, there for every later one.
        for (recordId, entries) in offered {
            guard var record = try? overlay.record(recordId) else { continue }
            for entry in entries { record.markFound(entry) }
            try? overlay.save(record)
        }
        return results.count
    }

    /// The shot describer at work on new downloads (docs/SHOT_LANGUAGE.md), nil when it isn't.
    private var describing: Task<Void, Never>?

    /// Sorts and describes the shots of what hunts downloaded in the last two days, in the background, when Settings
    /// allows it (`FindGoodSettings.describeNewShots`). One at a time; a later hunt's clips wait for the next call.
    /// Their shots were found at download, free (`FindRun.ingest`); this is the AI half.
    func describeNewShots(events: @escaping @Sendable (Event) -> Void) {
        guard describing == nil, FindGoodSettings().describeNewShots else { return }
        let overlay = libraries.overlay
        let since = Date().addingTimeInterval(-2 * 24 * 3600)
        let ids = Set(overlay.loadRecords().filter { record in
            (record.origin?.fetched ?? .distantPast) > since && ShotIndexer.covers(record) && ShotDescriber.needsAI(record)
        }.map(\.id))
        guard !ids.isEmpty else { return }
        describing = Task {
            defer { Task { await self.doneDescribing() } }
            guard let clients = await ShotIndexer.clients() else { return }
            events(.note("Describing the shots of \(ids.count) new download\(ids.count == 1 ? "" : "s") with \(clients.ai.modelLabel)…"))
            try? await ShotIndexer(library: overlay).run(ids: ids, ai: clients.ai, fallback: clients.fallback) { event in
                if case .paused(let detail) = event { events(.note("Describing shots stopped at a usage limit (\(detail)); it carries on after the next hunt.")) }
            }
            let described = ids.count - overlay.loadRecords().filter { ids.contains($0.id) && ShotDescriber.needsAI($0) }.count
            events(.note("Described the shots of \(described) new download\(described == 1 ? "" : "s")."))
        }
    }

    private func doneDescribing() { describing = nil }

    /// Picks your own B-roll from a shortlist. Nil uses FindGood's usual route for reading (the
    /// checker, Claude Code, moving to Codex at its limit); tests put a stub here.
    public typealias PickOwn = @Sendable ([OwnPicks.Shortlist], BeatSheet, Brief) async throws -> OwnPicks.Outcome
    var pickOwn: PickOwn?
    func setPickOwn(_ pick: PickOwn?) { pickOwn = pick }

    /// Your own B-roll for each beat, as options. The free search shortlists about twenty clips a
    /// beat, and the AI picks up to three from their descriptions, shot lists and facts: posted
    /// with its fit, moment and why, checked. Beats it couldn't answer (no AI, over the limit, a
    /// reply that wouldn't parse) get the keyword search's top three, unchecked, as before.
    /// `excluding`: `beat/clip` already offered (Hunt Again), left off each beat's shortlist. `picture`: the
    /// video's shape; a landscape video's vertical clips are never shortlisted, so never sent to the AI.
    func brollOptions(for sheet: BeatSheet, beats: [Beat]? = nil, caps: HuntCaps? = nil, excluding offered: Set<String> = [],
                      picture: PictureShape? = nil,
                      searching: @escaping @Sendable ([String]) async -> Void = { _ in },
                      events: @escaping @Sendable (Event) -> Void = { _ in }) async throws -> [GJResultInput] {
        guard let broll = libraries.broll, FileManager.default.fileExists(atPath: broll.root.path) else { return [] }
        let records = broll.loadRecords().filter { $0.library != nil && $0.fits(picture) }
        guard !records.isEmpty else { return [] }
        let brief = (try? broll.brief()) ?? .aviation
        let catalog = SearchCatalog(records: records, brief: brief)
        let lists = OwnPicks.shortlist(sheet, beats: beats, catalog: catalog, records: records).compactMap { list -> OwnPicks.Shortlist? in
            guard !offered.isEmpty else { return list }
            var kept = list
            kept.hits = list.hits.filter { !offered.contains("\(list.beat.id)/\($0.record.id)") }
            return kept.hits.isEmpty ? nil : kept
        }
        guard !lists.isEmpty else { return [] }
        let outcome: OwnPicks.Outcome
        do {
            let pick: PickOwn = pickOwn ?? { [options] lists, sheet, brief in
                let pool = try await FindRun.pool(options.reader, options.readerFallback, web: false)
                return try await OwnPicks.pick(lists, sheet: sheet, brief: brief, started: searching) { task in
                    let (reply, ai, usage) = try await FindRun.askWithUsage(pool, task) { events(.note($0)) }
                    return (reply, usage, ai.modelLabel)
                }
            }
            events(.note("Picking your own B-roll for \(lists.count) beat\(lists.count == 1 ? "" : "s")…"))
            outcome = try await pick(lists, sheet, brief)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            events(.note("Couldn't ask the AI to pick your own B-roll (\(error.localizedDescription)); offering the search's best matches, unchecked."))
            var none = OwnPicks.Outcome()
            none.unanswered = Set(lists.map(\.beat.id))
            outcome = none
        }
        if outcome.requests > 0 {
            let tokens = outcome.tokens.map { ", \($0.formatted()) tokens" } ?? ""
            let cost = outcome.costUSD.map { String(format: ", $%.2f API-equivalent", $0) } ?? ""
            events(.note("Picked your own B-roll for \(outcome.picks.count) beat\(outcome.picks.count == 1 ? "" : "s") in \(outcome.requests) request\(outcome.requests == 1 ? "" : "s")\(tokens)\(cost)."))
            for problem in outcome.problems { events(.note("Picking your own B-roll: \(problem)")) }
            if !outcome.unanswered.isEmpty {
                events(.note("\(outcome.unanswered.count) beat\(outcome.unanswered.count == 1 ? "" : "s") got the search's best matches instead, unchecked."))
            }
        }
        return Self.brollResults(lists, outcome: outcome, libraryName: broll.info()?.name ?? broll.root.lastPathComponent, caps: caps)
    }

    /// A made beat's footage fallback where your own B-roll had nothing good: up to `limit` clips the
    /// Overlay library already holds (found for earlier videos, never a creator's), by the free search,
    /// unchecked. Never the web.
    func overlayFallback(_ beats: [Beat], sheet: BeatSheet, have: Set<String>, limit: Int, excluding offered: Set<String> = [],
                         picture: PictureShape? = nil) -> [GJResultInput] {
        let overlay = libraries.overlay
        guard limit > 0, FileManager.default.fileExists(atPath: overlay.root.path) else { return [] }
        let sources = (try? overlay.sources()) ?? .builtIn
        let records = overlay.loadRecords().filter { record in
            record.origin != nil && record.library != nil && !record.isMeme && record.review?.decision != .reject && record.classification != nil
                && record.origin?.effectiveTier != .creator && Withdrawals.reason(record, sources: sources, candidate: nil) == nil && record.fits(picture)
        }
        guard !records.isEmpty else { return [] }
        let catalog = SearchCatalog(records: records, brief: (try? overlay.brief()) ?? .aviation)
        let name = overlay.info()?.name ?? overlay.root.lastPathComponent
        var results: [GJResultInput] = []
        for beat in beats where !have.contains(beat.id) {
            let hits = FindRun.ownFootage(for: beat, sheet: sheet, catalog: catalog, records: records, limit: limit + offered.count)
                .filter { !offered.contains("\(beat.id)/\($0.record.id)") }.prefix(limit)
            for (rank, hit) in hits.enumerated() {
                guard let copy = hit.record.library else { continue }
                let still = hit.record.media?.codec == "still"
                let shot = still ? nil : hit.shot.map { hit.record.asShot(start: $0.start, end: $0.end, note: $0.description) }
                let moment = still ? GJMoment(start: nil, end: nil) : shot?.moment
                var meta: [String: JSONValue] = ["checked": .bool(false), "fallback": .bool(true), "found_earlier": .bool(true)]
                meta.merge(shot?.meta ?? [:]) { a, _ in a }
                if let tier = hit.record.origin?.effectiveTier { meta["tier"] = .number(Double(tier.rawValue)) }
                if let publisher = hit.record.origin?.publisher { meta["publisher"] = .string(publisher) }
                meta.merge(hit.record.sizeMeta) { a, _ in a }
                results.append(GJResultInput(beat_id: beat.id, rank: 200 + rank, clip_id: hit.record.id, library_kind: "overlay", library_name: name,
                                             relative_path: hit.record.offeredPath(in: overlay.root) ?? copy.relativePath, media: still ? "still" : "video",
                                             title: hit.record.origin?.title ?? hit.record.classification?.description, source_url: hit.record.origin?.url,
                                             fit: "close", moments: moment.map { [$0] } ?? [], duration: hit.record.media?.durationSeconds,
                                             meta: .object(meta)))
            }
        }
        return results
    }

    /// The caps a hunt asks for, mapped onto the done rule (docs/HUNT_RULES.md). `found` is newer than
    /// Good Junk's pass-through: a hunt that arrives without it takes CutGood's own setting on this Mac
    /// (`overlay.hunt.found`), else 2. `total` is the most options sent for a beat: CutGood's old
    /// default of 5, sent when `overlay.hunt.total` was never set on this Mac, is read as today's 4
    /// (`HuntQuota.standardTotal`); a total set by hand stands.
    static func caps(_ options: GJHuntOptions?, cutGood: UserDefaults? = UserDefaults(suiteName: "org.cutgood.mac")) -> HuntCaps? {
        guard var caps = options?.caps else { return nil }
        if options?.found == nil, let set = cutGood?.object(forKey: "overlay.hunt.found") as? Int { caps.found = max(0, min(10, set)) }
        if caps.total == HuntQuota.oldStandardTotal, cutGood?.object(forKey: "overlay.hunt.total") == nil { caps.total = HuntQuota.standardTotal }
        return caps
    }

    /// A video beat's options with its stills last, sent only once the hunt's rounds are over: a still is the last
    /// resort and never takes a video's place (Simon, 2026-10-07). The photo round's photos always go, up to
    /// `PhotoRound.perBeat` with their own room (a backup, Simon 2026-10-15); any other still only while the beat has
    /// fewer than the done rule's two videos (your own `ownVideos` among them). A still beat's options as they are.
    /// The stills go real before AI enhanced, then in the video's shape (a portrait photo after a landscape one for a landscape video,
    /// `StillSize.rank`), then fit as before, by `size` (the still's pixels, from its record; nil when unknown).
    static func stillsLast(_ options: [(candidate: Candidate, match: Candidate.BeatMatch)], beat: Beat, project: FindProject,
                           ownVideos: Int, size: (Candidate) -> (Int, Int)? = { _ in nil }) -> [(candidate: Candidate, match: Candidate.BeatMatch)] {
        let need = project.target.need(beat)
        if need.stills > 0, need.videos == 0, need.any == 0 { return options }
        let videos = options.filter { $0.candidate.media != .still }
        guard project.quota?.roundsOver == true else { return videos }
        // An AI-enhanced photo goes after every real one (`StillEnhance`): it may have details made up.
        let stills = options.filter { $0.candidate.media == .still }.enumerated().map { item in
            let pixels = size(item.element.candidate)
            return (option: item.element, ai: item.element.candidate.aiEnhanced ? 1 : 0,
                    rank: pixels.map { StillSize.rank(width: $0.0, height: $0.1, picture: project.picture) } ?? 0, offset: item.offset)
        }
        .sorted { ($0.ai, $0.rank, $0.offset) < ($1.ai, $1.rank, $1.offset) }.map(\.option)
        // The photo round's own (the picture for a beat with nothing, else a backup) always go, up to `PhotoRound.perBeat`;
        // any other still only while there are fewer than two videos.
        let others = stills.filter { $0.candidate.photoRound != true }.prefix(max(0, FindProject.goodEnough - ownVideos - videos.count))
        return videos + others + stills.filter { $0.candidate.photoRound == true }.prefix(PhotoRound.perBeat)
    }

    /// Exact picks of your own already sent for each beat (`GET /v1/hunts/:id`'s results), for the
    /// done rule when a hunt is taken again.
    static func ownExact(_ results: [GJHuntResult], beats: [Beat]) -> [String: Int] {
        let hunted = Set(beats.map(\.id))
        var counts: [String: Int] = [:]
        for result in results where result.library_kind == "broll" && hunted.contains(result.beat_id) && result.fit == "exact" && result.meta?.withdrawn == nil {
            counts[result.beat_id, default: 0] += 1
        }
        return counts
    }

    /// Your own B-roll that counts toward a beat's `own`: the AI's picks, exact or close (`exactOnly`: exact).
    static func goodOwn(_ results: [GJResultInput], beats: [Beat], exactOnly: Bool = false) -> [String: Int] {
        let hunted = Set(beats.map(\.id))
        var counts: [String: Int] = [:]
        for result in results where result.library_kind == "broll" && hunted.contains(result.beat_id)
            && (result.fit == "exact" || (!exactOnly && result.fit == "close")) {
            guard case .object(let meta)? = result.meta, meta["checked"] == .bool(true) else { continue }
            counts[result.beat_id, default: 0] += 1
        }
        return counts
    }

    /// Good options of your own by reading, per beat: `(beat, library kind, reading)` of each good own
    /// option sent (exact or close, checked), for the done rule by readings. Only beats with readings.
    static func ownReadings(_ options: [(beat: String, library: String, reading: Beat.Reading.Kind?)], beats: [Beat]) -> [String: [Beat.Reading.Kind: Int]] {
        let kinds = Dictionary(beats.map { ($0.id, HuntReadings.kinds($0)) }, uniquingKeysWith: { a, _ in a })
        var counts: [String: [Beat.Reading.Kind: Int]] = [:]
        for option in options where option.library == "broll" {
            guard let list = kinds[option.beat], !list.isEmpty else { continue }
            let kind = option.reading.flatMap { list.contains($0) ? $0 : nil } ?? list[0]
            counts[option.beat, default: [:]][kind, default: 0] += 1
        }
        return counts
    }

    /// What a hunt taken again had already sent to Good Junk (`GET /v1/hunts/:id`'s results).
    struct Resume: Equatable {
        /// It had sent something: it was worked before.
        var resumed = false
        /// Its own B-roll was picked and sent (own options are sent before anything from the web).
        var ownDone = false
        /// Good options of your own B-roll per beat (exact or close), for the quota.
        var ownHad: [String: Int] = [:]
        /// Own options sent per beat, for the room left beside them.
        var ownPosted: [String: Int] = [:]
        /// `beat/clip` of the Overlay options sent, never sent again.
        var posted: Set<String> = []
        /// Options sent per beat, own and Overlay, withdrawn ones not counted.
        var sent: [String: Int] = [:]
    }

    static func resume(_ results: [GJHuntResult], beats: [Beat]) -> Resume {
        let hunted = Set(beats.map(\.id))
        var resume = Resume()
        for result in results where hunted.contains(result.beat_id) && result.meta?.withdrawn == nil {
            resume.resumed = true
            resume.sent[result.beat_id, default: 0] += 1
            if result.library_kind == "broll" {
                resume.ownDone = true
                resume.ownPosted[result.beat_id, default: 0] += 1
                if result.fit == "exact" || result.fit == "close" { resume.ownHad[result.beat_id, default: 0] += 1 }
            } else {
                resume.posted.insert("\(result.beat_id)/\(result.clip_id)")
            }
        }
        // Overlay options are only sent after your own B-roll was picked, so either says it was done.
        if !resume.posted.isEmpty { resume.ownDone = true }
        return resume
    }

    /// The beats a hunt taken again needn't work: the project has their options (checked before), or
    /// Good Junk already holds as many as the hunt wants for them.
    static func done(_ beats: [Beat], project: FindProject, resume: Resume, caps: HuntCaps?) -> Set<String> {
        guard resume.resumed else { return [] }
        return Set(beats.filter { beat in
            if let caps, (resume.sent[beat.id] ?? 0) >= caps.total { return true }
            return project.satisfied(beat)
        }.map(\.id))
    }

    /// `beat/clip` for every clip already offered for this hunt's segment, in these libraries.
    static func offered(_ hunt: GJHunt, in libraries: [Library]) -> Set<String> {
        var pairs = Set<String>()
        for library in libraries where FileManager.default.fileExists(atPath: library.root.path) {
            for record in library.loadRecords() {
                for entry in record.foundFor ?? [] where entry.productionId == hunt.production_id && entry.segmentId == hunt.segment_id {
                    pairs.insert("\(entry.beatId)/\(record.id)")
                }
            }
        }
        return pairs
    }

    /// Notes foundFor on your own B-roll offered, so Hunt Again offers the next best of your own too.
    func markOffered(_ results: [GJResultInput], hunt: GJHunt) {
        guard let broll = libraries.broll, !results.isEmpty else { return }
        for (clip, list) in Dictionary(grouping: results, by: \.clip_id) {
            guard var record = try? broll.record(clip) else { continue }
            for result in list {
                record.markFound(ClipRecord.FoundFor(productionId: hunt.production_id, segmentId: hunt.segment_id, beatId: result.beat_id))
            }
            try? broll.save(record)
        }
    }

    /// Found-library options first, up to `found`, then the rest as ranked: the found library's
    /// share is kept for it before the web's clips take the room.
    static func libraryFirst(_ options: [(candidate: Candidate, match: Candidate.BeatMatch)], found: Int?) -> [(candidate: Candidate, match: Candidate.BeatMatch)] {
        guard let found, found > 0 else { return options }
        let first = options.enumerated().filter { $0.element.candidate.fromLibrary == true && $0.element.candidate.sourceTier.counts }.prefix(found).map(\.offset)
        let taken = Set(first)
        return first.map { options[$0] } + options.enumerated().filter { !taken.contains($0.offset) }.map(\.element)
    }

    /// The clip was in the Overlay library before this hunt wanted it: adopted from it, or offered
    /// for another segment before.
    static func foundEarlier(_ candidate: Candidate, record: ClipRecord, hunt: GJHunt) -> Bool {
        candidate.fromLibrary == true
            || (record.foundFor ?? []).contains { $0.productionId != hunt.production_id || $0.segmentId != hunt.segment_id }
    }

    /// A found option's provenance in its result's meta: `found_by`, `source_page` (the page it was on, when that isn't the
    /// video), `published`, `fetched` (the day FindGood downloaded it), `channel_url`, `why` (the finder's reason).
    static func addProvenance(_ meta: inout [String: JSONValue], candidate: Candidate, record: ClipRecord) {
        if let how = candidate.foundBy ?? record.origin?.foundBy { meta["found_by"] = .string(String(how.prefix(200))) }
        if meta["source_page"] == nil, let page = candidate.foundOn ?? record.origin?.page, page.hasPrefix("http"), page.count <= 2000,
           Candidate.key(page) != Candidate.key(candidate.url) {
            meta["source_page"] = .string(page)
        }
        if let published = candidate.published ?? record.origin?.published { meta["published"] = .string(String(published.prefix(40))) }
        if let fetched = record.origin?.fetched { meta["fetched"] = .string(String(ISO8601DateFormatter().string(from: fetched).prefix(10))) }
        if let id = record.origin?.channelId ?? candidate.channelId, id.hasPrefix("UC") {
            meta["channel_url"] = .string("https://www.youtube.com/channel/\(id)")
        } else if let handle = record.origin?.handle ?? candidate.handle, handle.hasPrefix("@") {
            meta["channel_url"] = .string("https://www.youtube.com/\(handle)")
        }
        if let why = candidate.why?.trimmingCharacters(in: .whitespacesAndNewlines), !why.isEmpty { meta["why"] = .string(String(why.prefix(300))) }
    }

    /// Good Junk refuses a whole batch for one result whose meta is over 4000 characters: the least needed go first
    /// until it fits (the finder's reason, the shots beyond the first, then the rest of the provenance).
    static func fitted(_ meta: [String: JSONValue], limit: Int = 3_900) -> [String: JSONValue] {
        func size(_ m: [String: JSONValue]) -> Int { (try? JSONEncoder().encode(JSONValue.object(m)).count) ?? .max }
        var out = meta
        for key in ["why", "shots", "tier_reason", "channel_url", "found_by", "source_page", "credit"] where size(out) > limit {
            out[key] = nil
        }
        return out
    }

    /// The options to post: the AI's picks where it answered (none, when it found nothing that
    /// fits), the keyword search's top three, unchecked, where it didn't.
    /// With `caps`: at most `own` a beat (a made beat's fallback, `fallback`), best first.
    static func brollResults(_ lists: [OwnPicks.Shortlist], outcome: OwnPicks.Outcome, libraryName name: String, caps: HuntCaps? = nil) -> [GJResultInput] {
        var results: [GJResultInput] = []
        for list in lists {
            let beat = list.beat
            let limit = caps.map { beat.hunts ? $0.own : $0.fallback } ?? .max
            // A beat with readings: the narrowest reading first (the first to find anything aims for two), then fit.
            let kinds = HuntReadings.kinds(beat)
            // A dig beat is never padded (`HuntEffort`): only checked picks that fit, no loose one, no unchecked keyword hits.
            let dig = HuntEffort.effort(beat) == .dig
            if var picks = outcome.picks[beat.id] {
                if dig { picks = picks.filter { $0.fit != .loose } }
                picks = Array(picks.enumerated().sorted {
                    (HuntReadings.rank($0.element.reading, in: kinds), $0.element.fit.rank, $0.offset)
                        < (HuntReadings.rank($1.element.reading, in: kinds), $1.element.fit.rank, $1.offset)
                }.map(\.element).prefix(limit))
                let records = Dictionary(list.hits.map { ($0.record.id, $0.record) }, uniquingKeysWith: { a, _ in a })
                // Good Junk keeps one result a clip: several picks of one clip (different shots) go as its moments.
                var seenClips = Set<String>()
                for (rank, pick) in picks.enumerated() where seenClips.insert(pick.clip).inserted {
                    guard let record = records[pick.clip], let copy = record.library else { continue }
                    let same = picks.filter { $0.clip == pick.clip && $0.start != nil }
                    let shot = pick.start == nil ? nil
                        : record.asShots(same.map { ClipRecord.Wanted(start: $0.start, end: $0.end, note: $0.why, fit: $0.fit.rawValue) })
                    let moment = shot?.moments.first
                    var meta: [String: JSONValue] = ["checked": .bool(true), "why": .string(pick.why), "picked_by": .string("ai")]
                    meta.merge(shot?.meta ?? [:]) { a, _ in a }
                    if let model = outcome.model { meta["model"] = .string(model) }
                    if let kind = pick.reading, kinds.contains(kind) { meta["reading"] = .string(kind.rawValue) }
                    meta.merge(record.sizeMeta) { a, _ in a }
                    results.append(GJResultInput(beat_id: beat.id, rank: 100 + rank, clip_id: record.id, library_kind: "broll", library_name: name,
                                                 relative_path: copy.relativePath, media: "video", title: record.classification?.description,
                                                 source_url: nil, fit: pick.fit.rawValue, moments: shot?.moments ?? moment.map { [$0] } ?? [],
                                                 duration: record.media?.durationSeconds, meta: .object(meta)))
                }
            } else if !dig {
                for (rank, hit) in list.hits.prefix(min(3, limit)).enumerated() {
                    guard let copy = hit.record.library else { continue }
                    let shot = hit.shot.map { hit.record.asShot(start: $0.start, end: $0.end, note: $0.description) }
                    let moment = shot?.moment
                    results.append(GJResultInput(beat_id: beat.id, rank: 100 + rank, clip_id: hit.record.id, library_kind: "broll", library_name: name,
                                                 relative_path: copy.relativePath, media: "video", title: hit.record.classification?.description,
                                                 source_url: nil, fit: "close", moments: moment.map { [$0] } ?? [], duration: hit.record.media?.durationSeconds,
                                                 meta: .object(["checked": .bool(false)].merging(list.readings[hit.record.id].map { ["reading": .string($0.rawValue)] } ?? [:]) { a, _ in a }
                                                    .merging(hit.record.sizeMeta) { a, _ in a }.merging(shot?.meta ?? [:]) { a, _ in a })))
                }
            }
        }
        return results
    }
}

/// Posts progress only when the count of finished beats moves.
/// The stage and beats done the next batch note is posted with.
private actor StageBox {
    private var stage: String
    private var done: Int
    init(_ stage: String, done: Int = 0) { self.stage = stage; self.done = done }
    var value: (String, Int) { (stage, done) }
    func set(_ stage: String) { self.stage = stage }
    func set(done: Int) { self.done = done }
}

/// "Searching for B088–B092…" posted to Good Junk each time a new batch of beats starts (own B-roll
/// picking, the found library, each web round), at most one post every `interval`: a batch that
/// starts sooner waits, and only the newest waiting one is posted when the time comes.
actor BatchNotes {
    let interval: TimeInterval
    private let send: @Sendable (String) async -> Void
    private var last: Date?
    private var pending: String?
    private var scheduled = false
    private var sent: String?

    init(interval: TimeInterval = 10, send: @escaping @Sendable (String) async -> Void) {
        self.interval = interval; self.send = send
    }

    /// "Searching for B088–B092…", or "Searching for B088…" for one beat; nil for none.
    static func note(_ beats: [String]) -> String? {
        guard let first = beats.first, let last = beats.last else { return nil }
        return "Searching for \(first == last ? first : "\(first)–\(last)")…"
    }

    /// The hunt's own notes that start a batch: a web search's "Searching for B088–B092…" as it is, and
    /// the found library's check, which is for every beat of the hunt.
    static func batch(in note: String, beats: [String]) -> String? {
        if note.hasPrefix("Searching for "), note.hasSuffix("…") { return note }
        if note.hasPrefix("Checking "), note.contains("already in the Overlay library") { return Self.note(beats) }
        return nil
    }

    func searching(_ beats: [String]) async { if let note = Self.note(beats) { await post(note) } }

    func post(_ note: String) async {
        pending = note
        await flush()
    }

    private func flush() async {
        guard !closed, let note = pending else { return }
        if let last, Date().timeIntervalSince(last) < interval {
            guard !scheduled else { return }
            scheduled = true
            let wait = interval - Date().timeIntervalSince(last)
            Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(max(0, wait) * 1_000_000_000))
                await self?.fire()
            }
            return
        }
        pending = nil
        guard note != sent else { return }
        last = Date(); sent = note
        await send(note)
    }

    private func fire() async { scheduled = false; if !closed { await flush() } }

    /// The hunt is ending: a batch still waiting is never posted over its last progress.
    func close() { closed = true; pending = nil }
    private var closed = false
}

private actor Reported {
    private var last = -1
    func changed(_ done: Int) -> Bool { defer { last = done }; return done != last }
}

private actor Paused {
    private(set) var value: String?
    func set(_ detail: String) { value = detail }
}

/// A hunt cancelled in CutGood: the first `lease_lost`, and what stops the hunt when it comes.
actor StopBox {
    private(set) var error: GoodJunkError?
    private var handlers: [@Sendable () -> Void] = []
    func stop(_ error: GoodJunkError) {
        guard self.error == nil else { return }
        self.error = error
        for handler in handlers { handler() }
        handlers = []
    }
    func onStop(_ handler: @escaping @Sendable () -> Void) {
        if error != nil { handler() } else { handlers.append(handler) }
    }
}
