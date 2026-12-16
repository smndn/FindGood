import Foundation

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

    /// Notes that a finished export result was completely downloaded, removes its media file to free disk space,
    /// and writes a marker so housekeeping removes the job folder too.
    func markDownloaded(_ id: String) {
        let file: URL? = lock.withLock {
            let f = files.removeValue(forKey: id)
            return f
        }
        let dir = folder.appendingPathComponent(id, isDirectory: true)
        if FileManager.default.fileExists(atPath: dir.path) {
            FileManager.default.createFile(atPath: dir.appendingPathComponent(HomeBaseHousekeeping.downloadedMarker).path, contents: Data())
        }
        if let file {
            try? FileManager.default.removeItem(at: file)
        }
    }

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
