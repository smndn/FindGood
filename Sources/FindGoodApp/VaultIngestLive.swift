import SwiftUI
import FindGoodKit

/// Ingest › Send home, for real: a dropped trip folder is looked over (`TripScan`: its recordings, each file's size and
/// date), planned (`IngestPlanner`) and sent by the `UploadQueue` to the home base: over HTTP to the paired base, or
/// straight into `HomeBase.shared.receiver()` when this Mac is the base. Arrival receipts go into the `ClearanceBook`.
/// What the page shows comes from the kit's `TripCheck`: every recording on the folder now, each by
/// `ClearanceBook.status` in its own batch; "every recording found is safe to clear" and Reveal in Finder only when every one of them is
/// Safe to clear. Dropping the folder again sends what's new on it. With no base, the folder is listed and nothing is sent.
@MainActor final class VaultIngestLive: VaultIngestService {
    /// Where trips go, and what to call it on the page.
    struct Destination {
        var endpoint: any UploadEndpoint
        /// "Studio", "this Mac".
        var name: String
        /// "on this network", "over Tailscale", "on this Mac".
        var route: String
        /// For Test This Wi-Fi; nil when the base is this Mac.
        var client: VaultClient?
        /// Changes when the base, or this Mac's pass to it, changes (paired again): the queue is made again with it.
        var key: String = ""
    }

    private weak var model: VaultIngestModel?
    private let destination: @MainActor () async -> Destination?
    private let stateURL: URL
    private let clearance: ClearanceBook
    private let deviceId: () -> String
    private let watchConnection: Bool

    private var queue: UploadQueue?
    private var watcher: UploadConnectionWatcher?
    private var watching: Task<Void, Never>?
    private var current: Destination?
    /// The folder shown (standardized path): the one dropped last, else the newest trip in the queue.
    private var openedRoot: String?
    /// That folder as it was last looked at; nil when it couldn't be read.
    private var scan: TripScan?
    /// The kit's word on it, as shown.
    private var check: TripCheck?
    private var last: UploadQueue.Snapshot?
    private var starred: Set<String> = []
    /// Goes up with every drop, so an older look at the drive never lands over a newer one.
    private var generation = 0
    private var refreshing = false
    /// Drawing the page: one at a time, in order (each waits for the one before); the check itself runs off the main
    /// thread. Queue updates come about once a chunk, so they are thinned to a few a second, the newest winning.
    private var drawing: Task<Void, Never>?
    private var nextUpdate: UploadQueue.Snapshot?
    private var thinning = false
    /// The least time between two pages drawn for queue updates.
    static let updateGap: Duration = .milliseconds(250)

    init(destination: @escaping @MainActor () async -> Destination?, stateURL: URL = UploadQueue.defaultStateURL,
         clearance: ClearanceBook = ClearanceBook(), deviceId: @escaping () -> String = { VaultLink.device().id }, watchConnection: Bool = true) {
        self.destination = destination; self.stateURL = stateURL; self.clearance = clearance
        self.deviceId = deviceId; self.watchConnection = watchConnection
    }

    /// The app's: the home base on this Mac, else the paired one. (Tests pass their own link, base and folders.) The
    /// receipts are kept sealed with this Mac's own key (`VaultLink.clearanceBook`) unless a book is given.
    static func app(link: VaultLink = .shared, homeBase: HomeBase = .shared, isBase: @escaping () -> Bool = { HomeBaseSettings.load().isOn },
                    stateURL: URL = UploadQueue.defaultStateURL, clearance: ClearanceBook? = nil,
                    deviceId: @escaping () -> String = { VaultLink.device().id }, watchConnection: Bool = true) -> VaultIngestLive {
        VaultIngestLive(destination: {
            if isBase(), let receiver = await homeBase.receiver() {
                return Destination(endpoint: LocalUploadEndpoint(receiver: receiver), name: "this Mac", route: "on this Mac", client: nil,
                                   key: "this Mac")
            }
            guard let base = link.base, let token = link.secrets.token(), let endpoint = link.uploadEndpoint(), let client = link.client() else { return nil }
            // The pass itself never leaves this Mac; a short fingerprint of it tells a new pairing from the old.
            let pass = String(IngestHash.sha256(Data(token.utf8)).prefix(12))
            return Destination(endpoint: endpoint, name: base.name, route: VaultLink.route(base.url), client: client,
                               key: base.url.absoluteString + "#" + pass)
        }, stateURL: stateURL, clearance: clearance ?? link.clearanceBook(), deviceId: deviceId, watchConnection: watchConnection)
    }

    /// At launch: a trip left sending (saved in the queue, not finished) carries on in the background, without
    /// Ingest being opened, when there's somewhere to send it: this Mac is the home base (once it has started taking
    /// trips in) or it's paired with one. Makes the Ingest model (`make`), whose queue starts with its connection
    /// watcher. Returns the task doing it, or nil when there is nothing to carry on or nowhere to send it.
    @discardableResult
    static func resumeAtLaunch(stateURL: URL = UploadQueue.defaultStateURL, isBase: Bool = HomeBaseSettings.load().isOn,
                               paired: @MainActor () -> Bool = { VaultLink.shared.client() != nil },
                               baseTakesTrips: @escaping @MainActor () async -> Bool = { await HomeBase.shared.receiver() != nil },
                               make: @escaping @MainActor () -> VaultIngestModel = { VaultIngestModel.shared }) -> Task<Void, Never>? {
        guard UploadQueue.hasUnfinishedWork(at: stateURL) else { return nil }
        guard isBase || paired() else { return nil }
        return Task { @MainActor in
            if isBase {
                // The base starts with the app (Settings › Home base); give it up to a minute to take trips in.
                for _ in 0..<120 {
                    if await baseTakesTrips() { break }
                    try? await Task.sleep(for: .milliseconds(500))
                }
            }
            _ = make()
        }
    }

    func attach(_ model: VaultIngestModel) {
        self.model = model
        model.transfer = IngestTransfer(phase: .idle)
        // A trip already on its way (from before a quit) carries on from where it stopped.
        guard FileManager.default.fileExists(atPath: stateURL.path) else { return }
        Task { _ = await ensureQueue() }
    }

    /// The queue for the current destination, made the first time it's needed, or again when the base (or this Mac's
    /// pass to it) changed.
    private func ensureQueue() async -> UploadQueue? {
        guard let found = await destination() else { return queue }
        if let queue, current?.name == found.name, current?.route == found.route, current?.key == found.key { return queue }
        if let old = queue { await old.shutdown() }
        watcher?.stop()
        watching?.cancel()
        current = found
        let made = UploadQueue(stateURL: stateURL, endpoint: found.endpoint, deviceId: deviceId(), clearance: clearance)
        queue = made
        if watchConnection { watcher = UploadConnectionWatcher(queue: made) }
        watching = Task { [weak self] in
            for await snapshot in await made.updates() {
                guard let self else { return }
                self.renderSoon(snapshot)
            }
        }
        await made.start()
        return made
    }

    /// Looks at the folder on the drive, away from the main thread (sizes and dates only).
    private static func look(_ folder: URL) async -> Result<TripScan, Error> {
        await Task.detached(priority: .userInitiated) { Result { try TripScan.take(folder) } }.value
    }

    // MARK: A folder dropped

    /// Looks at the folder again, shows every recording on it now against what's been sent, and sends what's new: a
    /// recording with a file no batch has goes as a new batch (its files already on the base are checked there, not
    /// sent twice). A file changed since it was hashed is flagged, never sent again on its own or called safe.
    func open(folder: URL) {
        starred = []
        let root = folder.standardizedFileURL.path
        openedRoot = root
        scan = nil
        check = nil
        generation += 1
        let gen = generation
        Task {
            let looked = await Self.look(folder)
            guard gen == generation else { return }
            switch looked {
            case .failure(let error):
                let trip = IngestPlanner.suggestTrip(folder: folder, bundles: [])
                show(unsent: TripScan(root: root, bundles: [], stamps: [:], complete: false), folder: folder, trip: trip)
                model?.transfer = IngestTransfer(phase: .waitingForConnection("Couldn't read the folder: \(error.localizedDescription)"))
                return
            case .success(let found):
                scan = found
                guard let queue = await ensureQueue() else {
                    let trip = IngestPlanner.suggestTrip(folder: folder, bundles: found.bundles)
                    show(unsent: found, folder: folder, trip: trip)
                    model?.transfer = IngestTransfer(phase: .noBase, bytesTotal: found.bundles.reduce(0) { $0 + $1.bytes })
                    return
                }
                guard gen == generation else { return }
                let snapshot = await queue.snapshot
                // The trip it was sent as before (day 2 goes beside day 1), else what the folder suggests.
                let trip = snapshot.batches.last { ClearanceBook.standard($0.sourceRoot) == root }?.trip
                    ?? IngestPlanner.suggestTrip(folder: folder, bundles: found.bundles)
                if model?.trip?.folder.standardizedFileURL.path != root {
                    show(unsent: found, folder: folder, trip: trip)
                }
                // What's new goes in the queue first, so it shows as waiting, not as not sent.
                let book = clearance
                let toSend = await Task.detached(priority: .userInitiated) { TripCheck.check(found, queue: snapshot, book: book).toSend }.value
                guard gen == generation else { return }
                if toSend.isEmpty { await render(snapshot) }
                await send(toSend, folder: folder, trip: trip, queue: queue)
            }
        }
    }

    private func send(_ bundles: [CaptureBundle], folder: URL, trip: TripName, queue: UploadQueue, carryOver: Bool = true) async {
        if !bundles.isEmpty {
            do {
                let plan = try IngestPlanner.plan(folder: folder, trip: trip, bundles: bundles, starred: starred)
                try await queue.add(plan, carryOver: carryOver)
            } catch {
                model?.transfer = IngestTransfer(phase: .waitingForConnection("Couldn't start sending: \(error.localizedDescription)"))
                return
            }
        }
        await queue.start()
        await render(await queue.snapshot)
    }

    /// The trip before anything of it is in the queue (or with no base): every recording waiting, nothing clear.
    private func show(unsent found: TripScan, folder: URL, trip: TripName) {
        guard let model else { return }
        let name = Self.words(trip)
        model.trip = IngestTrip(name: name, suggestedName: name, folder: folder,
                                cameras: Self.cameras(found.bundles, trip: trip) { _ in .waiting }, filedOn: current.map { "\($0.name)" },
                                clearable: false, note: clearance.problem ?? Self.note(notSent: found.notSent))
        model.transfer = IngestTransfer(phase: .idle, bytesTotal: found.bundles.reduce(0) { $0 + $1.bytes }, base: current?.name, route: current?.route)
    }

    // MARK: Asking again

    func refresh() {
        guard !refreshing else { return }
        refreshing = true
        Task {
            _ = await recheck()
            refreshing = false
        }
    }

    /// Looks at the folder shown again (sizes and dates; nothing is hashed), picks up a base paired again, and draws the
    /// page from the kit's word. Whether the folder is clear now.
    func recheck() async -> Bool {
        let gen = generation
        let queue = await ensureQueue()
        guard gen == generation else { return false }
        if openedRoot == nil, let newest = await queue?.snapshot.batches.last { openedRoot = ClearanceBook.standard(newest.sourceRoot) }
        guard let root = openedRoot else { return false }
        let folder = URL(fileURLWithPath: root, isDirectory: true)
        let looked = await Self.look(folder)
        guard gen == generation, openedRoot == root else { return false }
        scan = try? looked.get()
        if let queue {
            await render(await queue.snapshot)
        } else if let scan {
            show(unsent: scan, folder: folder, trip: IngestPlanner.suggestTrip(folder: folder, bundles: scan.bundles))
            model?.transfer.phase = .noBase
        }
        return model?.trip?.folder.standardizedFileURL.path == root && model?.trip?.clearable == true
    }

    // MARK: The queue as it goes

    /// A queue update: drawn soon, at most one every `updateGap`, the newest snapshot winning (older ones waiting are
    /// dropped), so a busy queue never keeps the page busy.
    private func renderSoon(_ snapshot: UploadQueue.Snapshot) {
        nextUpdate = snapshot
        guard !thinning else { return }
        thinning = true
        Task { [weak self] in
            while let self, let next = self.nextUpdate {
                self.nextUpdate = nil
                await self.render(next)
                try? await Task.sleep(for: Self.updateGap)
            }
            self?.thinning = false
        }
    }

    /// Draws the page for `snapshot`, after any drawing already under way (so pages land in order).
    private func render(_ snapshot: UploadQueue.Snapshot) async {
        let previous = drawing
        let task = Task { [weak self] in
            await previous?.value
            await self?.draw(snapshot)
        }
        drawing = task
        await task.value
    }

    private func draw(_ snapshot: UploadQueue.Snapshot) async {
        last = snapshot
        guard model != nil else { return }
        // The trip shown: the folder dropped, else the newest still in the queue (carried on at launch), looked at soon.
        if openedRoot == nil, let newest = snapshot.batches.last {
            openedRoot = ClearanceBook.standard(newest.sourceRoot)
            refresh()
        }
        guard let root = openedRoot else { return }
        let batches = snapshot.batches.filter { ClearanceBook.standard($0.sourceRoot) == root }
        // Until the drive has been looked at (or while it can't be read), what was planned for it, never called clear.
        let found = scan.flatMap { $0.root == root ? $0 : nil } ?? TripScan.planned(root: root, queue: snapshot)
        guard !found.bundles.isEmpty || !batches.isEmpty else { return }
        // Sizes and dates of every file on the trip drive against every job: off the main thread.
        let book = clearance
        let gen = generation
        let check = await Task.detached(priority: .userInitiated) { TripCheck.check(found, queue: snapshot, book: book) }.value
        guard gen == generation, openedRoot == root, let model else { return }
        self.check = check
        let rows = Dictionary(check.rows.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let folder = URL(fileURLWithPath: root, isDirectory: true)
        let tripName = batches.last?.trip ?? IngestPlanner.suggestTrip(folder: folder, bundles: found.bundles)
        let keepName = model.trip?.folder.standardizedFileURL.path == root ? model.trip?.name : nil
        var trip = IngestTrip(name: keepName ?? Self.words(tripName), suggestedName: Self.words(tripName), folder: folder,
                              cameras: Self.cameras(check.rows.map(\.bundle), trip: tripName) { bundle in
                                  rows[bundle.id].map(IngestBundleState.derive) ?? .waiting
                              },
                              filedOn: current.map { $0.route == "on this Mac" ? "this Mac" : $0.name },
                              clearable: check.allSafe, note: clearance.problem ?? Self.note(check))
        for c in trip.cameras.indices {
            for b in trip.cameras[c].bundles.indices {
                let id = trip.cameras[c].bundles[b].id
                let state = trip.cameras[c].bundles[b].state
                if state == .safeToClear || state == .arrived { trip.cameras[c].bundles[b].receipt = rows[id]?.receipt }
                trip.cameras[c].bundles[b].starred = starred.contains(id)
                trip.cameras[c].bundles[b].sendsAgain = rows[id].map { $0.stranded || !$0.changed.isEmpty } ?? false
            }
        }
        model.trip = trip

        var transfer = IngestTransfer()
        transfer.bytesTotal = batches.reduce(0) { $0 + $1.bytesTotal }
        transfer.bytesSent = batches.reduce(0) { $0 + $1.bytesSent }
        transfer.bitsPerSecond = snapshot.bytesPerSecond.map { $0 * 8 }
        transfer.speedLimit = snapshot.options.maxBytesPerSecond.map { Int((Double($0) * 8 / 1e6).rounded()) }
        transfer.base = current?.name
        transfer.route = current?.route
        // Moving: a file of this trip waits its turn or is on its way.
        let moving = check.rows.flatMap(\.jobs).contains { [.waiting, .sending, .checking, .paused].contains($0.state) }
        switch snapshot.activity {
        case _ where check.allSafe: transfer.phase = .done
        case .paused: transfer.phase = .paused
        case .waitingForConnection: transfer.phase = .waitingForConnection("No internet connection.")
        case .waitingForBetterConnection: transfer.phase = .waitingForConnection("This connection is metered, so FindGood waits for a better one.")
        case .waitingForDrive: transfer.phase = .waitingForConnection("The trip drive isn't attached.")
        case .waitingForBase(let words): transfer.phase = .waitingForConnection(words)
        case .baseFull(let words): transfer.phase = .baseFull(words)
        case .hashing, .sending, .checking: transfer.phase = .sending
        case .idle, .done:
            // The receipts can't be checked (the Keychain can't be read right now): that, before anything else.
            transfer.phase = snapshot.paused ? .paused : moving ? .sending : .attention(clearance.problem ?? Self.attention(check))
        }
        model.transfer = transfer
    }

    /// What the folder holds that isn't sent, in a line; nil when nothing.
    static func note(notSent: [String]) -> String? {
        guard let first = notSent.first else { return nil }
        let name = (first as NSString).lastPathComponent
        let more = notSent.count > 1 ? " and \(notSent.count - 1) more" : ""
        return "The folder also holds \(name)\(more), which FindGood doesn't send. Keep the cards until it's dealt with."
    }

    static func note(_ check: TripCheck) -> String? {
        if !check.complete { return "The trip drive can't be read just now, so nothing on it can be checked. Plug it in to see what's safe to clear." }
        return note(notSent: check.notSent)
    }

    /// Why a trip that isn't moving isn't clear, in a line.
    static func attention(_ check: TripCheck) -> String {
        func count(_ n: Int, _ one: String, _ many: String) -> String { n == 1 ? "1 \(one)" : "\(n) \(many)" }
        let rows = check.rows
        if let note = note(check), !check.complete { return note }
        if rows.contains(where: \.stranded) {
            return "Part of this trip was begun before this Mac was paired again. Press Send Again on it: files already on the base are checked there, not sent twice."
        }
        let changed = rows.filter { !$0.changed.isEmpty }.count
        if changed > 0 { return "\(count(changed, "recording", "recordings")) changed on the trip drive since \(changed == 1 ? "it was" : "they were") sent. Keep the cards." }
        let unsent = rows.filter { !$0.unsent.isEmpty && $0.status == .notSent }.count
        if unsent > 0 { return "\(count(unsent, "new recording", "new recordings")) on the trip drive \(unsent == 1 ? "hasn't" : "haven't") been sent. Drop the folder again, or press Send New." }
        let problems = rows.filter { if case .mismatch = $0.status { true } else { false } }.count
        if problems > 0 { return "\(count(problems, "recording needs", "recordings need")) a look. Keep the cards." }
        if let note = note(check) { return note }
        if rows.contains(where: { if case .arrived = $0.status { true } else { false } }) {
            return "Everything arrived, but some files aren't on the trip drive as they were sent, so they can't be compared."
        }
        return "Waiting for the base's receipt."
    }

    // MARK: What the page asks

    func setPaused(_ paused: Bool) {
        guard let queue else { return }
        Task { if paused { await queue.pause() } else { await queue.resume() } }
    }

    /// Starred recordings go first. The queue's order is set when the trip is added, so a star changes the order only
    /// for a trip not yet sending (its plan is made again).
    func setStarred(_ isStarred: Bool, bundle: String) {
        if isStarred { starred.insert(bundle) } else { starred.remove(bundle) }
        model?.update(bundle) { $0.starred = isStarred }
        replanIfUnsent(trip: nil)
    }

    func setSpeedLimit(_ mbps: Int?) {
        model?.transfer.speedLimit = mbps
        guard let queue else { return }
        Task { await queue.setSpeedLimit(mbps.map { Int64(Double($0) * 1e6 / 8) }) }
    }

    /// "MAY-26 · MEL-MLE". Changes where the trip is filed while nothing of it has been sent.
    func rename(_ name: String) {
        guard let trip = Self.trip(name) else {
            model?.trip?.name = model?.trip?.suggestedName ?? name
            return
        }
        model?.trip?.name = Self.words(trip)
        replanIfUnsent(trip: trip)
    }

    /// The folder's newest batch, planned again (a star or a new name) while nothing of it has been sent.
    private func replanIfUnsent(trip newTrip: TripName?) {
        guard let queue, let root = openedRoot, let last,
              let batch = last.batches.last(where: { ClearanceBook.standard($0.sourceRoot) == root }) else { return }
        let jobs = last.jobs.filter { $0.batchId == batch.id }
        let untouched = jobs.allSatisfy { (job: TransferJob) -> Bool in
            job.chunksDone.isEmpty && (job.state == .waiting || job.state == .paused)
        }
        guard batch.bytesSent == 0, batch.stranded == nil, untouched else { return }
        let folder = URL(fileURLWithPath: batch.sourceRoot, isDirectory: true)
        let trip = newTrip ?? batch.trip
        Task {
            await queue.remove(batchId: batch.id)
            await send(batch.bundles, folder: folder, trip: trip, queue: queue)
        }
    }

    /// Try Again on a recording: a trip begun before this Mac was paired again goes again as a new batch (what already
    /// arrived is checked on the base, not sent twice); a recording changed on the trip drive since it was sent goes
    /// again whole, as itself now, filed beside the old copy; one not sent yet is sent; a failed file is sent again.
    func retry(bundle id: String) {
        guard let queue, let check, let row = check.rows.first(where: { $0.id == id }) else { return }
        let folder = URL(fileURLWithPath: check.root, isDirectory: true)
        if !row.unsent.isEmpty, row.changed.isEmpty, !row.stranded {
            open(folder: folder)
            return
        }
        Task {
            let snapshot = await queue.snapshot
            if row.stranded {
                for batchId in row.batchIds where snapshot.batches.first(where: { $0.id == batchId })?.stranded != nil {
                    _ = try? await queue.sendAgain(batchId: batchId)
                }
            } else if !row.changed.isEmpty {
                // The old batch no longer waits for it (so its receipt can come for the rest); the new one has it whole.
                for job in row.jobs where job.state != .arrived { await queue.leaveOut(jobId: job.id) }
                let trip = snapshot.batches.last { row.batchIds.contains($0.id) }?.trip
                    ?? IngestPlanner.suggestTrip(folder: folder, bundles: [row.bundle])
                await send([row.bundle], folder: folder, trip: trip, queue: queue, carryOver: false)
            } else {
                for job in row.jobs where job.state == .failed { await queue.retry(jobId: job.id) }
            }
            _ = await recheck()
        }
    }

    /// Times a short download from the base: the first few megabytes of a clip's browse copy.
    func testWifi() {
        guard let model else { return }
        model.wifi = .testing
        Task {
            guard let found = await destination() else {
                model.wifi = .failed("No home base to test against. Connect one in Settings › Home base.")
                return
            }
            guard let client = found.client else {
                model.wifi = .failed("This Mac is the home base, so trips go straight in.")
                return
            }
            do {
                let hits = try await client.search(VaultSearchRequest(text: "", limit: 1)).hits
                guard let clip = hits.first?.clipId else {
                    model.wifi = .failed("The home base has no clips to time a download with yet.")
                    return
                }
                let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("findgood-wifi-\(UUID().uuidString).part")
                defer { try? FileManager.default.removeItem(at: scratch) }
                let download = try await client.download(clip: clip, rendition: .preview, to: scratch, range: 0..<(8 << 20), resume: false)
                guard download.seconds > 0, download.transferred > 0 else {
                    model.wifi = .failed("Too little came back to measure. Try again.")
                    return
                }
                model.wifi = .measured(mbps: Double(download.transferred) * 8 / download.seconds / 1e6, at: Date())
            } catch {
                model.wifi = .failed(error.localizedDescription)
            }
        }
    }

    // MARK: Words

    /// "MAY-26 · MEL-MLE".
    static func words(_ trip: TripName) -> String { "\(trip.month) · \(trip.route)" }

    /// The trip from what was typed: "MAY-26 · MEL-MLE", "MAY-26 / MEL-MLE" or "MAY-26 MEL-MLE".
    static func trip(_ typed: String) -> TripName? {
        let parts = typed.uppercased().components(separatedBy: CharacterSet(charactersIn: "·/ ")).filter { !$0.isEmpty }
        guard parts.count >= 2 else { return nil }
        let trip = TripName(month: parts[0], route: parts.dropFirst().joined(separator: "-"))
        return trip.isValid ? trip : nil
    }

    /// The recordings by camera folder, each camera named from its recordings' kind and its folder.
    static func cameras(_ bundles: [CaptureBundle], trip: TripName, state: (CaptureBundle) -> IngestBundleState) -> [IngestCamera] {
        var order: [String] = []
        var byFolder: [String: [CaptureBundle]] = [:]
        for bundle in bundles {
            let folder = cameraFolder(bundle.id, trip: trip)
            if byFolder[folder] == nil { order.append(folder) }
            byFolder[folder, default: []].append(bundle)
        }
        return order.map { folder in
            let members = byFolder[folder] ?? []
            let kind = members.first { $0.kind != .single && $0.kind != .withSidecar }?.kind ?? members.first?.kind ?? .single
            return IngestCamera(id: folder.isEmpty ? "-" : folder, name: cameraName(folder: folder, kind: kind), kind: kind,
                                bundles: members.map { IngestBundle(bundle: $0, state: state($0)) })
        }
    }

    /// The camera folder a recording sits in (after any month and route folders), or "" for loose files.
    static func cameraFolder(_ relativePath: String, trip: TripName) -> String {
        var parts = relativePath.split(separator: "/").map(String.init)
        while parts.count > 1, let first = parts.first,
              first.caseInsensitiveCompare(trip.month) == .orderedSame || first.caseInsensitiveCompare(trip.route) == .orderedSame {
            parts.removeFirst()
        }
        return parts.count > 1 ? parts[0] : ""
    }

    /// "Insta360 X4", "DJI", "iPhone", or the folder's own name.
    static func cameraName(folder: String, kind: CaptureBundle.Kind) -> String {
        let brand: String? = switch kind {
        case .insta360: "Insta360"
        case .dji: "DJI"
        case .iphone: "iPhone"
        case .single, .withSidecar: nil
        }
        guard let brand else { return folder.isEmpty ? "Other files" : folder }
        if folder.isEmpty || folder.range(of: brand, options: .caseInsensitive) != nil { return folder.isEmpty ? brand : folder }
        return "\(brand) \(folder)"
    }
}
