import Foundation

/// The base's change feed (`GET /v1/changes?since=`): every change to a clip record gets the next revision number, kept
/// in `changes.jsonl` in the base's state folder. Changes the base makes itself (a use, an intake) are logged as they
/// happen; changes the rest of FindGood makes are found by a scan of the catalogs' modification dates (at most every few
/// seconds), in modification order.
///
/// INTEGRATION: once core lands `ClipRecord.rev`, the base's revision counter is the record's: log the record's `rev`
/// here and drop the scan.
final class VaultChangeLog: @unchecked Sendable {
    struct State: Codable {
        var rev = 0
        /// The catalog file's modification date as last logged, by clip id.
        var seen: [String: Date] = [:]
    }

    private let logURL: URL
    private let stateURL: URL
    private let lock = NSLock()
    private var state: State
    private var entries: [VaultChange]
    private var lastRevById: [String: Int] = [:]
    private var lastScan = Date.distantPast
    /// The shortest time between two scans.
    var scanEvery: TimeInterval = 3

    init(stateFolder: URL) {
        logURL = stateFolder.appendingPathComponent("changes.jsonl")
        stateURL = stateFolder.appendingPathComponent("changes-state.json")
        state = (try? Data(contentsOf: stateURL)).flatMap { try? VaultJSON.decoder.decode(State.self, from: $0) } ?? State()
        let decoder = VaultJSON.decoder
        entries = ((try? String(contentsOf: logURL, encoding: .utf8)) ?? "").split(separator: "\n").compactMap {
            try? decoder.decode(VaultChange.self, from: Data($0.utf8))
        }
        if let last = entries.last, last.rev > state.rev { state.rev = last.rev }
        for entry in entries { lastRevById[entry.clipId] = entry.rev }
    }

    var rev: Int { lock.withLock { state.rev } }

    func rev(of clipId: String) -> Int? { lock.withLock { lastRevById[clipId] } }

    /// Logs a change the base made; `modified` is the catalog file's date after it, so the next scan doesn't log it again.
    @discardableResult
    func append(libraryId: String, clipId: String, what: String, modified: Date?) -> Int {
        lock.withLock {
            let rev = add(libraryId: libraryId, clipId: clipId, what: what, modified: modified)
            save()
            return rev
        }
    }

    /// Finds records changed since they were last logged. The first scan logs every record as `added`.
    func scan(_ libraries: [(id: String, library: Library)], force: Bool = false) {
        lock.withLock {
            guard force || Date().timeIntervalSince(lastScan) >= scanEvery else { return }
            lastScan = Date()
            var found: [(Date, String, String)] = []
            for (id, library) in libraries {
                let files = (try? FileManager.default.contentsOfDirectory(at: library.catalog, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
                for url in files where url.pathExtension == "json" {
                    guard let date = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate else { continue }
                    let clipId = url.deletingPathExtension().lastPathComponent
                    if let seen = state.seen[clipId], seen >= date { continue }
                    found.append((date, id, clipId))
                }
            }
            guard !found.isEmpty else { return }
            for (date, libraryId, clipId) in found.sorted(by: { $0.0 < $1.0 }) {
                add(libraryId: libraryId, clipId: clipId, what: state.seen[clipId] == nil ? "added" : "changed", modified: date)
            }
            save()
        }
    }

    func changes(since: Int, limit: Int) -> VaultChanges {
        lock.withLock {
            let newer = entries.filter { $0.rev > since }
            let page = Array(newer.prefix(limit))
            return VaultChanges(since: since, rev: page.last?.rev ?? state.rev, changes: page, more: newer.count > page.count)
        }
    }

    // The lock is held.
    private func add(libraryId: String, clipId: String, what: String, modified: Date?) -> Int {
        state.rev += 1
        let change = VaultChange(rev: state.rev, at: Date(), libraryId: libraryId, clipId: clipId, what: what)
        entries.append(change)
        lastRevById[clipId] = change.rev
        if let modified { state.seen[clipId] = max(modified, state.seen[clipId] ?? .distantPast) }
        if let line = try? VaultJSON.encoder.encode(change) {
            try? FileManager.default.createDirectory(at: logURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            if let handle = try? FileHandle(forWritingTo: logURL) {
                defer { try? handle.close() }
                _ = try? handle.seekToEnd()
                try? handle.write(contentsOf: line + Data("\n".utf8))
            } else {
                try? (line + Data("\n".utf8)).write(to: logURL)
            }
        }
        return change.rev
    }

    private func save() {
        try? VaultJSON.encoder.encode(state).write(to: stateURL, options: .atomic)
    }
}

/// Background work on the base (exports): each job in `jobs/<id>/` with its `job.json` and its result file. A job left
/// running when the base stopped reads as failed.
final class VaultJobs: @unchecked Sendable {
    let folder: URL
    private let lock = NSLock()
    private var jobs: [String: VaultJob] = [:]
    private var files: [String: URL] = [:]
    /// At most this many run at once; the rest wait.
    private let gate: AsyncGate

    init(folder: URL, concurrent: Int = 2) {
        self.folder = folder
        gate = AsyncGate(limit: concurrent)
        let found = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        for dir in found {
            guard var job = (try? Data(contentsOf: dir.appendingPathComponent("job.json"))).flatMap({ try? VaultJSON.decoder.decode(VaultJob.self, from: $0) }) else { continue }
            if job.state == .queued || job.state == .running {
                job.state = .failed
                job.problem = "The base stopped before it finished. Ask again."
                job.finished = Date()
            }
            jobs[job.id] = job
            if let name = job.result?.fileName { files[job.id] = dir.appendingPathComponent(name) }
        }
    }

    var waiting: Int { lock.withLock { jobs.values.filter { $0.state == .queued || $0.state == .running }.count } }

    func job(_ id: String) -> VaultJob? { lock.withLock { jobs[id] } }

    /// The finished job's file.
    func resultFile(_ id: String) -> URL? { lock.withLock { jobs[id]?.state == .done ? files[id] : nil } }

    /// Queues `work`, which writes its file into the folder it is given and says what it made.
    func start(kind: String, clipId: String?, request: VaultExportRequest?,
               work: @escaping @Sendable (URL) async throws -> (file: URL, contentType: String, duration: Double?)) -> VaultJob {
        let id = VaultID.make("job")
        let job = VaultJob(id: id, kind: kind, clipId: clipId, state: .queued, created: Date(), request: request)
        let dir = folder.appendingPathComponent(id, isDirectory: true)
        update(job, dir: dir)
        Task {
            await gate.enter()
            var running = job
            running.state = .running
            update(running, dir: dir)
            do {
                let made = try await work(dir)
                let (hash, bytes) = try VaultHash.file(made.file)
                running.state = .done
                running.result = VaultJob.Result(fileName: made.file.lastPathComponent, bytes: bytes, sha256: hash, contentType: made.contentType,
                                                 durationSec: made.duration, url: "/v1/jobs/\(id)/result")
                lock.withLock { files[id] = made.file }
            } catch {
                running.state = .failed
                running.problem = VaultError.from(error).message
            }
            running.finished = Date()
            update(running, dir: dir)
            await gate.leave()
        }
        return job
    }

    private func update(_ job: VaultJob, dir: URL) {
        lock.withLock { jobs[job.id] = job }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? VaultJSON.encoder.encode(job).write(to: dir.appendingPathComponent("job.json"), options: .atomic)
    }
}

/// Lets at most `limit` callers through at once.
actor AsyncGate {
    private let limit: Int
    private var inside = 0
    private var waiting: [CheckedContinuation<Void, Never>] = []
    init(limit: Int) { self.limit = max(1, limit) }
    func enter() async {
        if inside < limit { inside += 1; return }
        await withCheckedContinuation { waiting.append($0) }
    }
    func leave() {
        if waiting.isEmpty { inside -= 1 } else { waiting.removeFirst().resume() }
    }
}
