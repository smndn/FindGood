import SwiftUI
import FindGoodKit

/// Ingest › Send home, for real: a dropped trip folder is grouped into recordings (`CaptureBundler`), planned
/// (`IngestPlanner`) and sent by the `UploadQueue` to the home base: over HTTP to the paired base, or straight into
/// `HomeBase.shared.receiver()` when this Mac is the base. Arrival receipts go into the `ClearanceBook`; each recording's
/// state comes from `IngestBundleState.derive` over the kit's `ClearanceBook.status`. With no base, the folder is still listed and nothing is sent.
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
    private var batchId: String?
    /// The folder dropped last (standardized path), so an older trip in the queue isn't shown over it.
    private var openedRoot: String?
    private var last: UploadQueue.Snapshot?
    private var starred: Set<String> = []

    init(destination: @escaping @MainActor () async -> Destination?, stateURL: URL = UploadQueue.defaultStateURL,
         clearance: ClearanceBook = ClearanceBook(), deviceId: @escaping () -> String = { VaultLink.device().id }, watchConnection: Bool = true) {
        self.destination = destination; self.stateURL = stateURL; self.clearance = clearance
        self.deviceId = deviceId; self.watchConnection = watchConnection
    }

    /// The app's: the home base on this Mac, else the paired one. (Tests pass their own link, base and folders.)
    static func app(link: VaultLink = .shared, homeBase: HomeBase = .shared, isBase: @escaping () -> Bool = { HomeBaseSettings.load().isOn },
                    stateURL: URL = UploadQueue.defaultStateURL, clearance: ClearanceBook = ClearanceBook(),
                    deviceId: @escaping () -> String = { VaultLink.device().id }, watchConnection: Bool = true) -> VaultIngestLive {
        VaultIngestLive(destination: {
            if isBase(), let receiver = await homeBase.receiver() {
                return Destination(endpoint: LocalUploadEndpoint(receiver: receiver), name: "this Mac", route: "on this Mac", client: nil)
            }
            guard let base = link.base, let token = link.secrets.token() else { return nil }
            return Destination(endpoint: HTTPUploadEndpoint(base: base.url, token: token, pinnedBaseId: base.baseId), name: base.name,
                               route: VaultLink.route(base.url), client: VaultClient(base: base.url, token: token, pinnedBaseId: base.baseId))
        }, stateURL: stateURL, clearance: clearance, deviceId: deviceId, watchConnection: watchConnection)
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

    /// The queue for the current destination, made the first time it's needed (or when the base changed).
    private func ensureQueue() async -> UploadQueue? {
        guard let found = await destination() else { return queue }
        if let queue, current?.name == found.name, current?.route == found.route { return queue }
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
                self.show(snapshot)
            }
        }
        await made.start()
        return made
    }

    // MARK: A folder dropped

    func open(folder: URL) {
        starred = []
        batchId = nil
        openedRoot = folder.standardizedFileURL.path
        Task {
            let found = await Task.detached(priority: .userInitiated) { () -> ([CaptureBundle], TripName, String?) in
                do {
                    let bundles = try CaptureBundler.bundles(in: folder)
                    return (bundles, IngestPlanner.suggestTrip(folder: folder, bundles: bundles), nil)
                } catch {
                    return ([], IngestPlanner.suggestTrip(folder: folder, bundles: []), error.localizedDescription)
                }
            }.value
            let (bundles, trip, problem) = found
            show(folder: folder, bundles: bundles, trip: trip)
            if let problem { model?.transfer = IngestTransfer(phase: .waitingForConnection("Couldn't read the folder: \(problem)")); return }
            guard !bundles.isEmpty else { return }
            await send(folder: folder, bundles: bundles, trip: trip)
        }
    }

    private func send(folder: URL, bundles: [CaptureBundle], trip: TripName) async {
        guard let queue = await ensureQueue() else {
            model?.transfer = IngestTransfer(phase: .noBase, bytesTotal: bundles.reduce(0) { $0 + $1.bytes })
            return
        }
        // The same trip dropped again carries on; it is never queued twice (the base would file a second copy).
        let root = folder.standardizedFileURL.path
        if let already = await queue.snapshot.batches.first(where: { URL(fileURLWithPath: $0.sourceRoot).standardizedFileURL.path == root }) {
            batchId = already.id
            show(await queue.snapshot)
            await queue.start()
            return
        }
        do {
            let plan = try IngestPlanner.plan(folder: folder, trip: trip, bundles: bundles, starred: starred)
            batchId = plan.batchId
            try await queue.add(plan)
            await queue.start()
        } catch {
            model?.transfer = IngestTransfer(phase: .waitingForConnection("Couldn't start sending: \(error.localizedDescription)"))
        }
    }

    /// The trip before anything is sent: every recording waiting.
    private func show(folder: URL, bundles: [CaptureBundle], trip: TripName) {
        guard let model else { return }
        let name = Self.words(trip)
        model.trip = IngestTrip(name: name, suggestedName: name, folder: folder,
                                cameras: Self.cameras(bundles, trip: trip) { _ in .waiting }, filedOn: current.map { "\($0.name)" })
        model.transfer = IngestTransfer(phase: .idle, bytesTotal: bundles.reduce(0) { $0 + $1.bytes }, base: current?.name, route: current?.route)
    }

    // MARK: The queue as it goes

    private func show(_ snapshot: UploadQueue.Snapshot) {
        last = snapshot
        guard let model else { return }
        // The trip shown: the one dropped now, else the newest still in the queue.
        let batch = snapshot.batches.first { $0.id == batchId }
            ?? (batchId == nil ? snapshot.batches.last { openedRoot == nil || URL(fileURLWithPath: $0.sourceRoot).standardizedFileURL.path == openedRoot } : nil)
        guard let batch else { return }
        batchId = batch.id
        let jobs = snapshot.jobs.filter { $0.batchId == batch.id }
        let ids = Set(jobs.map(\.bundleId))
        let bundles = snapshot.bundles.filter { ids.contains($0.id) }
        let receipt = clearance.receipt(batchId: batch.id)
        let folder = URL(fileURLWithPath: batch.sourceRoot, isDirectory: true)
        let keepName = model.trip?.folder.standardizedFileURL.path == folder.standardizedFileURL.path ? model.trip?.name : nil
        var trip = IngestTrip(name: keepName ?? Self.words(batch.trip), suggestedName: Self.words(batch.trip), folder: folder,
                              cameras: Self.cameras(bundles, trip: batch.trip) {
                                  IngestBundleState.derive($0, jobs: jobs, clearance: clearance.status(for: $0, batchId: batch.id, sourceRoot: batch.sourceRoot, jobs: jobs))
                              },
                              filedOn: current.map { $0.route == "on this Mac" ? "this Mac" : $0.name })
        for c in trip.cameras.indices {
            for b in trip.cameras[c].bundles.indices {
                let state = trip.cameras[c].bundles[b].state
                if state == .safeToClear || state == .arrived { trip.cameras[c].bundles[b].receipt = receipt }
                trip.cameras[c].bundles[b].starred = starred.contains(trip.cameras[c].bundles[b].id)
            }
        }
        model.trip = trip

        var transfer = IngestTransfer()
        transfer.bytesTotal = batch.bytesTotal
        transfer.bytesSent = batch.bytesSent
        transfer.bitsPerSecond = snapshot.bytesPerSecond.map { $0 * 8 }
        transfer.speedLimit = snapshot.options.maxBytesPerSecond.map { Int((Double($0) * 8 / 1e6).rounded()) }
        transfer.base = current?.name
        transfer.route = current?.route
        let allSafe = !trip.bundles.isEmpty && trip.bundles.allSatisfy { $0.state == .safeToClear }
        switch snapshot.activity {
        case _ where allSafe: transfer.phase = .done
        case .paused: transfer.phase = .paused
        case .waitingForConnection: transfer.phase = .waitingForConnection("No internet connection.")
        case .waitingForBetterConnection: transfer.phase = .waitingForConnection("This connection is metered, so FindGood waits for a better one.")
        case .waitingForDrive: transfer.phase = .waitingForConnection("The trip drive isn't attached.")
        case .waitingForBase(let words): transfer.phase = .waitingForConnection(words)
        case .done: transfer.phase = allSafe ? .done : .sending
        case .idle: transfer.phase = snapshot.paused ? .paused : (batch.bytesSent >= batch.bytesTotal && batch.hasReceipt ? .done : .sending)
        case .hashing, .sending, .checking: transfer.phase = .sending
        }
        model.transfer = transfer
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

    private func replanIfUnsent(trip newTrip: TripName?) {
        guard let queue, let batchId, let last, let batch = last.batches.first(where: { $0.id == batchId }) else { return }
        let jobs = last.jobs.filter { $0.batchId == batchId }
        guard batch.bytesSent == 0, jobs.allSatisfy({ $0.chunksDone.isEmpty && ($0.state == .waiting || $0.state == .paused) }) else { return }
        let ids = Set(jobs.map(\.bundleId))
        let bundles = last.bundles.filter { ids.contains($0.id) }
        let folder = URL(fileURLWithPath: batch.sourceRoot, isDirectory: true)
        let trip = newTrip ?? batch.trip
        self.batchId = nil
        Task {
            await queue.remove(batchId: batchId)
            await send(folder: folder, bundles: bundles, trip: trip)
        }
    }

    func retry(bundle: String) {
        guard let queue, let last else { return }
        let failed = last.jobs.filter { $0.bundleId == bundle && $0.state == .failed }.map(\.id)
        Task { for id in failed { await queue.retry(jobId: id) } }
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
