import Foundation
import Darwin

/// The Ingest page's queue (the same thing as `UploadQueue`): `IngestQueue.Snapshot` is what the page draws.
public typealias IngestQueue = UploadQueue

/// Sends planned trips to the home base, one file at a time, a few 64 MB chunks in flight (docs/VAULT.md, "Ingest
/// and arrival receipts").
///
/// Its state lives in a file in Application Support, saved after every chunk the base confirms, so it carries on
/// after sleep, a dropped connection, a crash or a relaunch, sending only what the base doesn't have. Pause is
/// instant and keeps everything sent. A phone hotspot or Low Data Mode waits ("Waiting for a better connection")
/// unless sending on those is allowed. Each file's SHA-256 is worked out once, from the trip drive, before it is sent;
/// the base checks every chunk and then the whole file against it. Receipts go to the `ClearanceBook`.
///
/// It only reads the trip drive. It never deletes, moves or changes a file there.
public actor UploadQueue {
    public struct Options: Codable, Equatable, Sendable {
        /// Chunks of one file sent at once.
        public var chunksInFlight: Int
        /// Bytes per second; nil for as fast as the connection goes.
        public var maxBytesPerSecond: Int64?
        /// Send over a phone hotspot or with Low Data Mode on.
        public var sendOnExpensiveConnections: Bool
        /// The first wait after a failure, in seconds; it doubles up to `retryDelayCap`.
        public var retryDelay: Double
        public var retryDelayCap: Double
        /// Times a chunk the base found damaged is sent again before the file waits and starts over.
        public var chunkRetries: Int

        public init(chunksInFlight: Int = 2, maxBytesPerSecond: Int64? = nil, sendOnExpensiveConnections: Bool = false,
                    retryDelay: Double = 2, retryDelayCap: Double = 120, chunkRetries: Int = 4) {
            self.chunksInFlight = chunksInFlight; self.maxBytesPerSecond = maxBytesPerSecond
            self.sendOnExpensiveConnections = sendOnExpensiveConnections; self.retryDelay = retryDelay
            self.retryDelayCap = retryDelayCap; self.chunkRetries = chunkRetries
        }
    }

    /// The network as `NWPathMonitor` sees it (`UploadConnectionWatcher`).
    public enum Connection: String, Codable, Sendable { case good, expensive, offline }

    /// One dropped folder in the queue.
    public struct Batch: Codable, Equatable, Identifiable, Sendable {
        public var id: String
        public var trip: TripName
        public var sourceRoot: String
        public var created: Date
        public var bundles: [CaptureBundle]
        public var jobs: [TransferJob]
        public var receipt: ArrivalReceipt?
        /// Jobs to start over on the base (a copy that failed its final check is put aside there first).
        public var restart: Set<String>
        /// Where the base filed each file that arrived (`UploadStatus.filedPath`), by job id.
        public var filedAt: [String: String]?
        /// Files an earlier batch of the same dropped folder already filed on the base, by job id: the base reads its
        /// copy back instead of taking the bytes again (`UploadCreateRequest.alreadyFiledAt`).
        public var proofs: [String: String]?
        /// Why the base won't carry this batch on (it was begun before this Mac was paired again, or its pass was taken
        /// back), in plain words. Its unfinished files wait as failed until it is sent again (`sendAgain`).
        public var stranded: String?
        /// The base's drive is too full to take this trip: the base's words, naming the drive. Its unsent files wait,
        /// paused, and nothing of it is sent or retried until Resume (`resume`): trying again wouldn't make room.
        public var full: String?
    }

    public struct Snapshot: Equatable, Sendable {
        public enum Activity: Equatable, Sendable {
            case idle
            /// Working out a file's SHA-256 before it goes: the file's name and how far, 0…1.
            case hashing(String, Double)
            case sending(String)
            /// The base is reading the file back.
            case checking(String)
            case paused
            case waitingForConnection
            case waitingForBetterConnection
            case waitingForDrive
            /// Can't reach the base, or it had a problem; plain words.
            case waitingForBase(String)
            /// The base's drive is full: the trip is paused until Resume. The base's words, naming the drive and how
            /// much more it needs (`Snapshot.words` adds what to do).
            case baseFull(String)
            case done
        }

        public struct BatchSummary: Equatable, Identifiable, Sendable {
            public var id: String
            public var trip: TripName
            public var sourceRoot: String
            public var filesTotal: Int
            public var filesArrived: Int
            public var filesFailed: Int
            public var bytesTotal: Int64
            public var bytesSent: Int64
            public var hasReceipt: Bool
            /// "3 of 12 arrived".
            public var words: String
            /// The recordings as planned for this batch (`ClearanceBook.status` takes them with this batch's id and
            /// folder; two cards reuse names, so never another batch's).
            public var bundles: [CaptureBundle]
            /// As `Batch.stranded`.
            public var stranded: String?
            /// As `Batch.full`.
            public var full: String?
        }

        public var batches: [BatchSummary]
        /// Every job of every batch, in send order. `ClearanceBook.status(for:batchId:sourceRoot:jobs:)` takes these.
        public var jobs: [TransferJob]
        /// Every batch's recordings, one after another (the same id can be in two batches: use `BatchSummary.bundles`).
        public var bundles: [CaptureBundle]
        public var activity: Activity
        /// The one line for the top of the page: "Paused", "Waiting for a better connection", "Sending 4 of 12"…
        public var words: String
        public var paused: Bool
        public var connection: Connection
        public var currentJobId: String?
        public var filesTotal: Int
        public var filesArrived: Int
        public var bytesTotal: Int64
        public var bytesSent: Int64
        /// Measured over the last little while; nil until there is something to measure.
        public var bytesPerSecond: Double?
        /// At the measured speed.
        public var secondsLeft: Double?
        public var options: Options
    }

    struct Saved: Codable {
        var schema = "findgood.ingest-queue.v1"
        var batches: [Batch]
        var paused: Bool
        var options: Options
    }

    enum SourceProblem: Error {
        /// The trip drive isn't attached (its folder is gone).
        case driveMissing
        /// The file is gone or different; plain words.
        case changed(String)
    }

    public nonisolated let stateURL: URL
    public nonisolated let deviceId: String
    private let endpoint: any UploadEndpoint
    private let clearance: ClearanceBook?
    private var batches: [Batch] = []
    private var options: Options
    private var paused = false
    private var connection: Connection = .good
    private var activity: Snapshot.Activity = .idle
    private var runTask: Task<Void, Never>?
    private var generation = 0
    private var failures = 0
    private var currentJobId: String?
    private let limiter: RateLimiter
    private var meter = SpeedMeter()
    private var watchers: [UUID: AsyncStream<Snapshot>.Continuation] = [:]

    public static var defaultStateURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("FindGood", isDirectory: true).appendingPathComponent("ingest", isDirectory: true)
            .appendingPathComponent("queue.json")
    }

    /// Picks up the saved queue at `stateURL` (paused stays paused). `options` replaces the saved ones when given.
    /// Call `start()` to begin sending.
    public init(stateURL: URL = UploadQueue.defaultStateURL, endpoint: any UploadEndpoint, deviceId: String,
                options: Options? = nil, clearance: ClearanceBook? = nil) {
        self.stateURL = stateURL; self.endpoint = endpoint; self.deviceId = deviceId; self.clearance = clearance
        let saved = (try? Data(contentsOf: stateURL)).flatMap { try? IngestWire.decoder.decode(Saved.self, from: $0) }
        batches = saved?.batches ?? []
        paused = saved?.paused ?? false
        self.options = options ?? saved?.options ?? Options()
        limiter = RateLimiter(bytesPerSecond: self.options.maxBytesPerSecond)
        for b in batches.indices {
            for j in batches[b].jobs.indices where [.sending, .checking].contains(batches[b].jobs[j].state) {
                batches[b].jobs[j].state = paused ? .paused : .waiting
            }
        }
        if paused { activity = .paused } else if let full = batches.lazy.compactMap(\.full).first { activity = .baseFull(full) }
    }

    // MARK: - What the page calls

    /// Adds a planned trip (already in the queue: nothing changes).
    ///
    /// With `carryOver` (the trip dropped again), what an earlier batch of the same folder knows about a file is used:
    /// its SHA-256 when the file is still at the size and date it was worked out at (it isn't read again), and, when it
    /// already arrived, where the base filed it, so the base checks that copy instead of taking the bytes twice. Without
    /// it (a recording sent again because it changed on the trip drive), every file is worked out and sent afresh.
    public func add(_ plan: IngestPlan, carryOver: Bool = true) throws {
        guard !batches.contains(where: { $0.id == plan.batchId }) else { return }
        var jobs = plan.jobs
        var proofs: [String: String] = [:]
        if carryOver {
            let root = ClearanceBook.standard(plan.sourceRoot)
            for index in jobs.indices {
                let path = ClearanceBook.standard(jobs[index].sourcePath)
                guard let (batch, old) = latestJob(at: path, root: root) else { continue }
                if Self.hashStillGood(old), old.bytes == jobs[index].bytes {
                    jobs[index].sha256 = old.sha256
                    jobs[index].sourceModified = old.sourceModified
                }
                if old.state == .arrived { proofs[jobs[index].id] = Self.filedPath(old, in: batch) }
            }
            jobs = Self.provenFirst(jobs, proofs)
        }
        batches.append(Batch(id: plan.batchId, trip: plan.trip, sourceRoot: plan.sourceRoot, created: plan.created,
                             bundles: plan.bundles, jobs: jobs, receipt: nil, restart: [], proofs: proofs.isEmpty ? nil : proofs))
        try save()
        notify()
        kick()
    }

    /// Sends a batch again as a new one (new batch and upload ids), for a batch the base won't carry on (begun before
    /// this Mac was paired again). Files that already arrived are checked on the base where they were filed, not sent
    /// twice; the rest go as usual (a file still as it was when it was hashed isn't read again). Nothing is deleted
    /// anywhere; the old batch leaves the queue. Returns the new batch's id.
    @discardableResult
    public func sendAgain(batchId: String) throws -> String? {
        guard let b = batches.firstIndex(where: { $0.id == batchId }) else { return nil }
        let old = batches[b]
        if let current = currentJobId, old.jobs.contains(where: { $0.id == current }) { stopRunning() }
        let newId = VaultID.make("bat")
        var proofs: [String: String] = [:]
        var jobs: [TransferJob] = []
        for job in old.jobs {
            var fresh = job
            fresh.id = VaultID.make("xfr")
            fresh.batchId = newId
            fresh.chunksDone = []
            fresh.state = paused ? .paused : .waiting
            fresh.problem = nil
            if job.state == .arrived {
                proofs[fresh.id] = Self.filedPath(job, in: old)
            } else if !Self.hashStillGood(job) {
                fresh.sha256 = nil
                fresh.sourceModified = nil
                if let now = ClearanceBook.onDisk(job.sourcePath) { fresh.bytes = now.bytes }
            }
            jobs.append(fresh)
        }
        batches[b] = Batch(id: newId, trip: old.trip, sourceRoot: old.sourceRoot, created: Date(), bundles: old.bundles,
                           jobs: Self.provenFirst(jobs, proofs), receipt: nil, restart: [], proofs: proofs.isEmpty ? nil : proofs)
        failures = 0
        if case .waitingForBase = activity { activity = .idle }
        try save()
        notify()
        kick()
        return newId
    }

    /// The newest job, in a batch of the dropped folder `root`, for the file at `path` (both standardized).
    private func latestJob(at path: String, root: String) -> (Batch, TransferJob)? {
        for batch in batches.reversed() where ClearanceBook.standard(batch.sourceRoot) == root {
            if let job = batch.jobs.first(where: { ClearanceBook.standard($0.sourcePath) == path }) { return (batch, job) }
        }
        return nil
    }

    /// A job's SHA-256 still speaks for the file on the trip drive: the file is at the size and date it had when it was
    /// worked out.
    static func hashStillGood(_ job: TransferJob) -> Bool {
        guard job.sha256 != nil, let at = job.sourceModified, let now = ClearanceBook.onDisk(job.sourcePath) else { return false }
        return now.bytes == job.bytes && abs(now.modified - at) <= 0.000_001
    }

    /// Where the base filed an arrived job: as it said, else as its receipt says, else where it was meant to go (the
    /// base checks the file there before it counts).
    static func filedPath(_ job: TransferJob, in batch: Batch) -> String {
        if let filed = batch.filedAt?[job.id] { return filed }
        let root = batch.sourceRoot.hasSuffix("/") ? batch.sourceRoot : batch.sourceRoot + "/"
        let sent = job.sourcePath.hasPrefix(root) ? String(job.sourcePath.dropFirst(root.count)) : (job.sourcePath as NSString).lastPathComponent
        return batch.receipt?.files.first { $0.sentPath == sent }?.filedPath ?? job.destinationPath
    }

    /// Files the base already has go first, so each recording's one name on the base is settled from them.
    static func provenFirst(_ jobs: [TransferJob], _ proofs: [String: String]) -> [TransferJob] {
        proofs.isEmpty ? jobs : jobs.filter { proofs[$0.id] != nil } + jobs.filter { proofs[$0.id] == nil }
    }

    /// What the queue says about a batch begun before this Mac was paired again.
    public static let strandedWords = "This trip was begun before this Mac was paired with the home base again (or its pass was taken back), so the base won't carry it on. Send it again: files already on the base are checked there, not sent twice."

    /// The base won't carry this batch on: its unfinished files wait, failed, until it is sent again.
    private func strand(_ batchId: String) {
        guard let b = batches.firstIndex(where: { $0.id == batchId }) else { return }
        batches[b].stranded = Self.strandedWords
        for j in batches[b].jobs.indices where batches[b].jobs[j].state != .arrived {
            batches[b].jobs[j].state = .failed
            batches[b].jobs[j].problem = Self.strandedWords
        }
        try? save()
        notify()
    }

    /// What the queue says when the base is too full for a trip: the base's own words (which drive, how much more it
    /// needs) and what to do.
    public static func fullWords(_ why: String) -> String {
        "The home base is full. \(why) This trip is paused: make room there, then press Resume."
    }

    /// The base has no room for this batch: its unsent files wait, paused, until Resume. Nothing is failed or retried.
    private func holdForSpace(_ batchId: String, _ why: String) {
        guard let b = batches.firstIndex(where: { $0.id == batchId }) else { return }
        batches[b].full = why
        for j in batches[b].jobs.indices where ![.arrived, .failed].contains(batches[b].jobs[j].state) {
            batches[b].jobs[j].state = .paused
            batches[b].jobs[j].problem = Self.fullWords(why)
        }
        activity = .baseFull(why)
        try? save()
        notify()
    }

    /// Begins (or carries on) sending, unless paused or waiting for a connection.
    public func start() { kick() }

    /// Stops at once. Everything the base has confirmed stays confirmed.
    public func pause() {
        paused = true
        let current = currentJobId
        stopRunning()
        if let current { update(current) { if ![.arrived, .failed].contains($0.state) { $0.state = .paused } } }
        activity = .paused
        try? save()
        notify()
    }

    /// Carries on sending, a trip the base was too full for included (it is asked again; if there's still no room, it
    /// waits again).
    public func resume() {
        paused = false
        for b in batches.indices {
            let wasFull = batches[b].full != nil
            batches[b].full = nil
            for j in batches[b].jobs.indices where batches[b].jobs[j].state == .paused {
                batches[b].jobs[j].state = .waiting
                if wasFull { batches[b].jobs[j].problem = nil }
            }
        }
        failures = 0
        activity = .idle
        try? save()
        notify()
        kick()
    }

    /// Bytes per second, or nil for no limit. Applies to the next chunk.
    public func setSpeedLimit(_ bytesPerSecond: Int64?) {
        options.maxBytesPerSecond = bytesPerSecond
        limiter.setRate(bytesPerSecond)
        try? save()
        notify()
    }

    public func setOptions(_ new: Options) {
        options = new
        limiter.setRate(new.maxBytesPerSecond)
        try? save()
        notify()
        if isBlocked { stopRunning(); activity = blockedActivity; notify() } else { kick() }
    }

    /// From `UploadConnectionWatcher`.
    public func setConnection(_ new: Connection) {
        guard new != connection else { return }
        connection = new
        if isBlocked {
            stopRunning()
            activity = blockedActivity
            notify()
        } else {
            if [.waitingForConnection, .waitingForBetterConnection].contains(activity) { activity = .idle }
            failures = 0
            notify()
            kick()
        }
    }

    /// Sends a failed file again. A file the base found different is worked out afresh from the trip drive and
    /// started over there (its old copy is kept aside on the base). A file of a batch the base won't carry on sends the
    /// whole batch again (`sendAgain`).
    public func retry(jobId: String) {
        guard let (b, j) = find(jobId), batches[b].jobs[j].state == .failed else { return }
        if batches[b].stranded != nil { _ = try? sendAgain(batchId: batches[b].id); return }
        batches[b].jobs[j].state = .waiting
        batches[b].jobs[j].problem = nil
        batches[b].jobs[j].sha256 = nil
        batches[b].jobs[j].sourceModified = nil
        batches[b].jobs[j].chunksDone = []
        batches[b].restart.insert(jobId)
        try? save()
        notify()
        kick()
    }

    /// Takes a file out of its batch (it isn't sent; nothing is deleted anywhere). The batch's receipt then covers the rest.
    public func leaveOut(jobId: String) {
        guard let (b, j) = find(jobId), batches[b].jobs[j].state != .arrived else { return }
        if currentJobId == jobId { stopRunning() }
        batches[b].jobs.remove(at: j)
        try? save()
        notify()
        kick()
    }

    /// Takes a whole batch out of the queue. Nothing is deleted anywhere; its receipt, if any, stays in the book.
    public func remove(batchId: String) {
        guard let b = batches.firstIndex(where: { $0.id == batchId }) else { return }
        if let current = currentJobId, batches[b].jobs.contains(where: { $0.id == current }) { stopRunning() }
        batches.remove(at: b)
        try? save()
        notify()
        kick()
    }

    public var snapshot: Snapshot { makeSnapshot() }

    /// The snapshot now, then again after every change.
    public func updates() -> AsyncStream<Snapshot> {
        let id = UUID()
        let (stream, continuation) = AsyncStream.makeStream(of: Snapshot.self, bufferingPolicy: .bufferingNewest(1))
        watchers[id] = continuation
        continuation.yield(makeSnapshot())
        continuation.onTermination = { [weak self] _ in Task { await self?.dropWatcher(id) } }
        return stream
    }

    /// Returns once nothing is being sent (all done, paused, or waiting for a connection).
    public func waitUntilIdle() async {
        while let task = runTask { await task.value; if runTask == task { break } }
    }

    /// Stops sending, as quitting does. The saved state is kept.
    public func shutdown() async {
        let task = runTask
        stopRunning()
        await task?.value
    }

    // MARK: - Running

    private var isBlocked: Bool {
        paused || connection == .offline || (connection == .expensive && !options.sendOnExpensiveConnections)
    }

    private var blockedActivity: Snapshot.Activity {
        paused ? .paused : connection == .offline ? .waitingForConnection : .waitingForBetterConnection
    }

    private func kick() {
        guard runTask == nil else { return }
        guard !isBlocked else { activity = blockedActivity; notify(); return }
        guard nextJobId() != nil || batches.contains(where: { needsReceipt($0) }) else { return }
        generation += 1
        let gen = generation
        runTask = Task { await self.run(gen) }
    }

    private func stopRunning() {
        runTask?.cancel()
        runTask = nil
        generation += 1
        currentJobId = nil
    }

    private func run(_ gen: Int) async {
        while !Task.isCancelled, generation == gen, !isBlocked {
            guard let jobId = nextJobId() else { break }
            currentJobId = jobId
            do {
                try await send(jobId)
                failures = 0
            } catch is CancellationError {
                return
            } catch let error as UploadError {
                switch error {
                case .refused(let why): fail(jobId, why)
                case .notYours:
                    // Begun with another token: this batch can't be carried on from here; it waits to be sent again.
                    if let batch = job(jobId)?.batchId { strand(batch) }
                case .noSpace(let why):
                    // The base's drive is full: trying again won't make room, so the trip waits, paused, for Resume.
                    if let batch = job(jobId)?.batchId { holdForSpace(batch, why) }
                case .notFound:
                    // The base lost its copy: begin the file again.
                    update(jobId) { $0.chunksDone = [] }
                    guard await wait(after: nil) else { return }
                case .chunkRejected(let why), .transient(let why):
                    guard await wait(after: why) else { return }
                }
            } catch SourceProblem.driveMissing {
                activity = .waitingForDrive
                notify()
                guard await wait(after: nil) else { return }
            } catch SourceProblem.changed(let why) {
                fail(jobId, why)
            } catch {
                guard await wait(after: "Something went wrong (\(error.localizedDescription)). Trying again soon.") else { return }
            }
        }
        guard generation == gen, !Task.isCancelled else { return }
        currentJobId = nil
        for batch in batches where needsReceipt(batch) { await fetchReceipt(batch.id) }
        guard generation == gen else { return }
        if !isBlocked {
            let jobs = batches.flatMap(\.jobs)
            if let full = batches.lazy.compactMap(\.full).first {
                activity = .baseFull(full)
            } else {
                activity = !jobs.isEmpty && jobs.allSatisfy({ $0.state == .arrived }) ? .done : .idle
            }
        }
        runTask = nil
        meter = SpeedMeter()
        notify()
    }

    /// Waits before trying again, longer each time. False when stopped meanwhile.
    private func wait(after problem: String?) async -> Bool {
        failures += 1
        if let problem { activity = .waitingForBase(problem); notify() }
        let delay = min(options.retryDelayCap, options.retryDelay * pow(2, Double(min(failures - 1, 16))))
        do { try await Task.sleep(for: .seconds(delay * Double.random(in: 0.8...1.2))) } catch { return false }
        return true
    }

    private func send(_ jobId: String) async throws {
        guard var job = job(jobId) else { throw CancellationError() }
        let url = URL(fileURLWithPath: job.sourcePath)
        let name = url.lastPathComponent
        try checkSource(job)
        if job.sha256 == nil {
            activity = .hashing(name, 0)
            notify()
            let total = max(job.bytes, 1)
            let before = ClearanceBook.onDisk(job.sourcePath)
            let sha = try await IngestHash.file(url) { [weak self] done in await self?.hashing(name, Double(done) / Double(total)) }
            // The hash speaks for the file as it was while it was read: Safe to clear later needs it still like that.
            guard let before, let after = ClearanceBook.onDisk(job.sourcePath), before == after else {
                throw SourceProblem.changed("\(name) changed on the trip drive while it was being read.")
            }
            update(jobId) { $0.sha256 = sha; $0.sourceModified = after.modified }
            try save()
            guard let fresh = self.job(jobId) else { throw CancellationError() }
            job = fresh
        } else if job.sourceModified == nil, let now = ClearanceBook.onDisk(job.sourcePath) {
            // Hashed before it was queued: the base checks the bytes against that hash; from here the file must stay as it is.
            update(jobId) { $0.sourceModified = now.modified }
            try save()
            guard let fresh = self.job(jobId) else { throw CancellationError() }
            job = fresh
        }
        guard let sha = job.sha256 else { throw CancellationError() }
        try checkSource(job)
        guard let batch = batches.first(where: { $0.id == job.batchId }) else { throw CancellationError() }
        // The recording it belongs to, so the base files every file of it under one name.
        let siblings = batch.jobs.filter { $0.bundleId == job.bundleId }
        let bundle = siblings.count > 1
            ? siblings.map { UploadCreateRequest.BundleFile(destinationPath: $0.destinationPath, alreadyFiledAt: batch.proofs?[$0.id]) } : nil
        let request = UploadCreateRequest(uploadId: job.id, batchId: job.batchId, tripFolder: batch.trip.folder, batchFiles: batch.jobs.count,
                                          fromDevice: deviceId, sentPath: sentPath(job, batch), destinationPath: job.destinationPath,
                                          bytes: job.bytes, chunkSize: job.chunkSize, sha256: sha, restart: batch.restart.contains(jobId),
                                          bundleId: bundle == nil ? nil : job.bundleId, bundle: bundle, alreadyFiledAt: batch.proofs?[jobId])
        var status = try await endpoint.create(request)
        if request.restart, let b = batches.firstIndex(where: { $0.id == job.batchId }) { batches[b].restart.remove(jobId); try save() }
        var rounds = 0, polls = 0
        while true {
            try Task.checkCancellation()
            switch status.state {
            case .filed:
                await arrived(jobId, status)
                return
            case .mismatch:
                fail(jobId, status.problem ?? "The copy on the base didn't match the file on the trip drive.")
                return
            case .checking:
                update(jobId) { $0.state = .checking }
                activity = .checking(name)
                notify()
                polls += 1
                try await Task.sleep(for: .seconds(min(15, options.retryDelay * Double(polls))))
                status = try await endpoint.status(uploadId: jobId)
            case .receiving:
                rounds += 1
                guard rounds <= options.chunkRetries + 2 else {
                    throw UploadError.transient(status.problem ?? "The base keeps asking for the same pieces of \(name).")
                }
                update(jobId) { $0.chunksDone = status.chunksReceived.sorted() }
                try save()
                let missing = status.missingChunks.sorted()
                if !missing.isEmpty {
                    update(jobId) { $0.state = .sending }
                    activity = .sending(name)
                    notify()
                    try await sendChunks(jobId, missing)
                }
                update(jobId) { $0.state = .checking }
                activity = .checking(name)
                notify()
                status = try await endpoint.finish(uploadId: jobId, .init(sha256: sha, batchFiles: batches.first { $0.id == job.batchId }?.jobs.count))
            }
        }
    }

    private func sendChunks(_ jobId: String, _ missing: [Int]) async throws {
        guard let job = job(jobId) else { throw CancellationError() }
        let path = job.sourcePath, chunkSize = job.chunkSize, bytes = job.bytes
        let endpoint = self.endpoint, limiter = self.limiter, retries = options.chunkRetries
        let inFlight = max(1, options.chunksInFlight)
        meter.start()
        try await withThrowingTaskGroup(of: (Int, Int).self) { group in
            var waiting = missing[...]
            for _ in 0..<inFlight {
                guard let index = waiting.popFirst() else { break }
                group.addTask { try await Self.sendChunk(endpoint, jobId, path, index, chunkSize, bytes, limiter, retries) }
            }
            while let (index, size) = try await group.next() {
                try self.chunkConfirmed(jobId, index, size)
                if let next = waiting.popFirst() {
                    group.addTask { try await Self.sendChunk(endpoint, jobId, path, next, chunkSize, bytes, limiter, retries) }
                }
            }
        }
    }

    /// Reads one chunk from the trip drive, works out its SHA-256 and sends it; sends it again if the base found it
    /// damaged. Returns the chunk's index and size.
    private static func sendChunk(_ endpoint: any UploadEndpoint, _ uploadId: String, _ path: String, _ index: Int, _ chunkSize: Int,
                                  _ bytes: Int64, _ limiter: RateLimiter, _ retries: Int) async throws -> (Int, Int) {
        var attempt = 0
        while true {
            try Task.checkCancellation()
            let offset = Int64(index) * Int64(chunkSize)
            let length = Int(min(Int64(chunkSize), max(0, bytes - offset)))
            let data = try readChunk(path, offset: offset, length: length)
            let sha = IngestHash.sha256(data)
            try await limiter.take(data.count)
            do {
                _ = try await endpoint.putChunk(uploadId: uploadId, index: index, data: data, sha256: sha)
                return (index, data.count)
            } catch UploadError.chunkRejected(let why) {
                attempt += 1
                if attempt > retries { throw UploadError.chunkRejected(why) }
            }
        }
    }

    static func readChunk(_ path: String, offset: Int64, length: Int) throws -> Data {
        let fd = open(path, O_RDONLY)
        guard fd >= 0 else { throw SourceProblem.changed("\((path as NSString).lastPathComponent) isn't on the trip drive any more.") }
        defer { close(fd) }
        var data = Data(count: length)
        var got = 0
        try data.withUnsafeMutableBytes { raw in
            while got < length {
                let n = pread(fd, raw.baseAddress! + got, length - got, off_t(offset) + off_t(got))
                if n < 0 { throw SourceProblem.driveMissing }
                if n == 0 { throw SourceProblem.changed("\((path as NSString).lastPathComponent) got shorter on the trip drive since it was planned.") }
                got += n
            }
        }
        return data
    }

    private func checkSource(_ job: TransferJob) throws {
        let fm = FileManager.default
        guard let size = ClearanceBook.sizeOnDisk(job.sourcePath) else {
            let root = batches.first { $0.id == job.batchId }?.sourceRoot ?? (job.sourcePath as NSString).deletingLastPathComponent
            if !fm.fileExists(atPath: root) { throw SourceProblem.driveMissing }
            throw SourceProblem.changed("\((job.sourcePath as NSString).lastPathComponent) isn't on the trip drive any more.")
        }
        guard size == job.bytes else {
            throw SourceProblem.changed("\((job.sourcePath as NSString).lastPathComponent) changed on the trip drive since it was planned.")
        }
    }

    private func chunkConfirmed(_ jobId: String, _ index: Int, _ size: Int) throws {
        update(jobId) { if !$0.chunksDone.contains(index) { $0.chunksDone.append(index); $0.chunksDone.sort() } }
        meter.add(size)
        try save()
        notify()
    }

    private func hashing(_ name: String, _ fraction: Double) {
        activity = .hashing(name, min(1, fraction))
        notify()
    }

    private func arrived(_ jobId: String, _ status: UploadStatus) async {
        update(jobId) { job in
            job.state = .arrived
            job.problem = nil
            job.chunksDone = Array(0..<job.chunkCount)
        }
        if let filed = status.filedPath, let (b, _) = find(jobId) {
            batches[b].filedAt = (batches[b].filedAt ?? [:]).merging([jobId: filed]) { _, new in new }
        }
        if let receipt = status.receipt { keep(receipt) }
        try? save()
        notify()
    }

    private func needsReceipt(_ batch: Batch) -> Bool {
        batch.receipt == nil && batch.stranded == nil && !batch.jobs.isEmpty && batch.jobs.allSatisfy { $0.state == .arrived }
    }

    /// Asks the base for a batch's receipt (after a file was left out, or the receipt didn't come with the last file).
    /// A base that no longer answers for the batch (this Mac was paired again) leaves it to be sent again.
    private func fetchReceipt(_ batchId: String) async {
        guard let batch = batches.first(where: { $0.id == batchId }), let job = batch.jobs.last(where: { $0.state == .arrived }),
              let sha = job.sha256 else { return }
        do {
            let status = try await endpoint.finish(uploadId: job.id, .init(sha256: sha, batchFiles: batch.jobs.count))
            if let receipt = status.receipt {
                keep(receipt)
                try? save()
            }
        } catch UploadError.notFound, UploadError.notYours {
            strand(batchId)
        } catch {}
    }

    /// Keeps a receipt only when the base signed it with this endpoint's key (`ClearanceBook.add`): anything else (a
    /// device that merely answered at the base's address, echoing the hashes back) is ignored, and the receipt is asked
    /// for again.
    private func keep(_ receipt: ArrivalReceipt) {
        guard let b = batches.firstIndex(where: { $0.id == receipt.batchId }), let key = endpoint.receiptKey,
              receipt.signatureChecks(key: key) else { return }
        batches[b].receipt = receipt
        try? clearance?.add(receipt, key: key)
    }

    private func fail(_ jobId: String, _ why: String) {
        update(jobId) { $0.state = .failed; $0.problem = why }
        try? save()
        notify()
    }

    // MARK: - State

    private func nextJobId() -> String? {
        for batch in batches where batch.stranded == nil && batch.full == nil {
            if let job = batch.jobs.first(where: { ![.arrived, .failed].contains($0.state) }) { return job.id }
        }
        return nil
    }

    private func find(_ jobId: String) -> (Int, Int)? {
        for b in batches.indices { if let j = batches[b].jobs.firstIndex(where: { $0.id == jobId }) { return (b, j) } }
        return nil
    }

    private func job(_ jobId: String) -> TransferJob? { find(jobId).map { batches[$0.0].jobs[$0.1] } }

    private func update(_ jobId: String, _ change: (inout TransferJob) -> Void) {
        guard let (b, j) = find(jobId) else { return }
        change(&batches[b].jobs[j])
    }

    /// The path as sent: below the dropped folder.
    private func sentPath(_ job: TransferJob, _ batch: Batch) -> String {
        let root = batch.sourceRoot.hasSuffix("/") ? batch.sourceRoot : batch.sourceRoot + "/"
        return job.sourcePath.hasPrefix(root) ? String(job.sourcePath.dropFirst(root.count)) : (job.sourcePath as NSString).lastPathComponent
    }

    private func save() throws {
        try FileManager.default.createDirectory(at: stateURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try IngestWire.encoder.encode(Saved(batches: batches, paused: paused, options: options)).write(to: stateURL, options: .atomic)
    }

    private func dropWatcher(_ id: UUID) { watchers[id] = nil }

    private func notify() {
        guard !watchers.isEmpty else { return }
        let snapshot = makeSnapshot()
        for watcher in watchers.values { watcher.yield(snapshot) }
    }

    private func makeSnapshot() -> Snapshot {
        var summaries: [Snapshot.BatchSummary] = []
        var sentAll: Int64 = 0, totalAll: Int64 = 0, arrivedAll = 0, filesAll = 0, failedAll = 0
        for batch in batches {
            let arrived = batch.jobs.filter { $0.state == .arrived }.count
            let failed = batch.jobs.filter { $0.state == .failed }.count
            let total = batch.jobs.reduce(Int64(0)) { $0 + $1.bytes }
            let sent = batch.jobs.reduce(Int64(0)) { $0 + Self.bytesSent($1) }
            var words = "\(arrived) of \(batch.jobs.count) arrived"
            if failed > 0 { words += " · \(failed) \(failed == 1 ? "needs" : "need") a look" }
            if arrived == batch.jobs.count, !batch.jobs.isEmpty { words += batch.receipt == nil ? " · waiting for the receipt" : " · receipt in" }
            if batch.stranded != nil { words += " · begun before pairing again: send it again" }
            if batch.full != nil { words += " · paused: the home base is full" }
            summaries.append(.init(id: batch.id, trip: batch.trip, sourceRoot: batch.sourceRoot, filesTotal: batch.jobs.count,
                                   filesArrived: arrived, filesFailed: failed, bytesTotal: total, bytesSent: sent,
                                   hasReceipt: batch.receipt != nil, words: words, bundles: batch.bundles, stranded: batch.stranded,
                                   full: batch.full))
            sentAll += sent; totalAll += total; arrivedAll += arrived; filesAll += batch.jobs.count; failedAll += failed
        }
        let speed = meter.bytesPerSecond
        let left = speed.flatMap { $0 > 0 ? Double(totalAll - sentAll) / $0 : nil }
        let words: String
        switch activity {
        case .paused: words = "Paused"
        case .waitingForBetterConnection: words = "Waiting for a better connection"
        case .waitingForConnection: words = "Waiting for a connection"
        case .waitingForDrive: words = "Waiting for the trip drive"
        case .waitingForBase(let why): words = why
        case .baseFull(let why): words = Self.fullWords(why)
        case .hashing(let name, _): words = "Getting \(name) ready"
        case .sending: words = "Sending \(min(filesAll, arrivedAll + 1)) of \(filesAll)"
        case .checking(let name): words = "The base is checking \(name)"
        case .idle, .done:
            words = filesAll == 0 ? "Nothing to send"
                : "\(arrivedAll) of \(filesAll) arrived" + (failedAll > 0 ? " · \(failedAll) \(failedAll == 1 ? "needs" : "need") a look" : "")
        }
        return Snapshot(batches: summaries, jobs: batches.flatMap(\.jobs), bundles: batches.flatMap(\.bundles), activity: activity,
                        words: words, paused: paused, connection: connection, currentJobId: currentJobId, filesTotal: filesAll,
                        filesArrived: arrivedAll, bytesTotal: totalAll, bytesSent: sentAll,
                        bytesPerSecond: activity == .paused ? nil : speed, secondsLeft: activity == .paused ? nil : left, options: options)
    }

    static func bytesSent(_ job: TransferJob) -> Int64 {
        job.state == .arrived ? job.bytes : min(job.bytes, Int64(job.chunksDone.count) * Int64(job.chunkSize))
    }
}

/// Keeps sending at or under a speed: each chunk waits for its turn, so over a minute the average holds.
final class RateLimiter: @unchecked Sendable {
    private let lock = NSLock()
    private var rate: Double?
    private var next = ContinuousClock.now

    init(bytesPerSecond: Int64?) { setRate(bytesPerSecond) }

    func setRate(_ bytesPerSecond: Int64?) {
        lock.withLock { rate = bytesPerSecond.flatMap { $0 > 0 ? Double($0) : nil } }
    }

    func take(_ bytes: Int) async throws {
        let start: ContinuousClock.Instant? = lock.withLock {
            guard let rate else { return nil }
            let now = ContinuousClock.now
            let start = max(now, next)
            next = start + .milliseconds(Int64((Double(bytes) / rate * 1000).rounded(.up)))
            return start > now ? start : nil
        }
        if let start { try await Task.sleep(until: start, clock: .continuous) }
    }
}

/// Speed over the last 20 seconds of confirmed chunks.
struct SpeedMeter {
    private var samples: [(at: ContinuousClock.Instant, bytes: Int)] = []
    private var since: ContinuousClock.Instant?
    static let window: Duration = .seconds(20)

    mutating func start() { if since == nil { since = .now } }

    mutating func add(_ bytes: Int) {
        let now = ContinuousClock.now
        samples.append((now, bytes))
        samples.removeAll { now - $0.at > Self.window }
    }

    var bytesPerSecond: Double? {
        guard let last = samples.last?.at, let since else { return nil }
        let from = max(since, last - Self.window)
        let span = last - from
        let seconds = Double(span.components.seconds) + Double(span.components.attoseconds) / 1e18
        guard seconds > 0.05 else { return nil }
        return Double(samples.reduce(0) { $0 + $1.bytes }) / seconds
    }
}
