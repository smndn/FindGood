import Foundation

/// Where a capture bundle on the trip drive stands.
public enum ClearanceStatus: Equatable, Sendable {
    /// No file of it is in the queue.
    case notSent
    /// On its way: 0…1 of its bytes confirmed by the base.
    case sending(Double)
    /// Every file is in a receipt, but the files on the trip drive can't be compared now (the drive isn't attached,
    /// or they were already cleared).
    case arrived(ArrivalReceipt)
    /// Every file is in its own batch's receipt with the SHA-256 worked out from these very files, and they are still
    /// here as they were when that was worked out (same size, same date).
    case safeToClear
    /// Something doesn't agree; plain words.
    case mismatch(String)

    /// For the Ingest page: "Safe to clear", "Sending 40%"…
    public var words: String {
        switch self {
        case .notSent: "Not sent"
        case .sending(let progress): "Sending \(Int((progress * 100).rounded(.down)))%"
        case .arrived: "Arrived"
        case .safeToClear: "Safe to clear"
        case .mismatch(let why): why
        }
    }
}

/// Keeps the base's arrival receipts on this Mac and says which bundles are **Safe to clear** (docs/VAULT.md).
///
/// A bundle is safe to clear only when every one of its files has a SHA-256 (worked out here, from the trip drive)
/// that its own batch's receipt says arrived and was read back whole on the base, and the file is still on the trip
/// drive at the size and date it had when that SHA-256 was worked out. A bundle is always asked about within its batch
/// and dropped folder: two cards reuse the same names, and one card's receipt never speaks for another's files. It
/// never deletes or moves anything: clearing is Finder's job, and `filesToReveal` gives the files to show there.
public final class ClearanceBook: @unchecked Sendable {
    public let folder: URL
    private let lock = NSLock()
    private var byBatch: [String: ArrivalReceipt] = [:]

    public static var defaultFolder: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("FindGood", isDirectory: true).appendingPathComponent("ingest", isDirectory: true)
            .appendingPathComponent("receipts", isDirectory: true)
    }

    /// Receipts are kept in `folder` (`<batchId>.json`) and read back at start: only signed ones (each was checked when
    /// it was added).
    public init(folder: URL = ClearanceBook.defaultFolder) {
        self.folder = folder
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        for name in names where name.hasSuffix(".json") && !name.hasPrefix(".") {
            if let data = try? Data(contentsOf: folder.appendingPathComponent(name)),
               let receipt = try? IngestWire.decoder.decode(ArrivalReceipt.self, from: data), receipt.signature != nil {
                byBatch[receipt.batchId] = receipt
            }
        }
    }

    public var receipts: [ArrivalReceipt] { lock.withLock { byBatch.values.sorted { $0.verifiedAt < $1.verifiedAt } } }

    public func receipt(batchId: String) -> ArrivalReceipt? { lock.withLock { byBatch[batchId] } }

    /// Keeps a receipt (a newer one for the same batch replaces the older), only when the base signed it with `key` (the
    /// uploading token's, `UploadEndpoint.receiptKey`): nothing but the base can say footage arrived.
    public func add(_ receipt: ArrivalReceipt, key: Data) throws {
        guard receipt.signatureChecks(key: key) else {
            throw FindGoodError.invalid("That receipt isn't signed by the home base this Mac is paired with, so it doesn't count.")
        }
        guard IngestReceiver.isSafeId(receipt.batchId) else { throw FindGoodError.invalid("That receipt has no proper batch id.") }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try IngestWire.encoder.encode(receipt).write(to: folder.appendingPathComponent(receipt.batchId + ".json"), options: .atomic)
        lock.withLock { byBatch[receipt.batchId] = receipt }
    }

    /// Where `bundle` stands: the bundle as planned for batch `batchId` from the folder `sourceRoot` (`IngestPlan`, or the
    /// queue's `Batch`), and the queue's jobs (`UploadQueue.Snapshot.jobs`; only that batch's are looked at). Checks the
    /// files on the trip drive are still there as they were when they were hashed; never reads them whole.
    public func status(for bundle: CaptureBundle, batchId: String, sourceRoot: String, jobs: [TransferJob]) -> ClearanceStatus {
        let mine = Self.jobs(for: bundle, batchId: batchId, jobs: jobs)
        guard !mine.isEmpty else { return .notSent }
        let receipt = lock.withLock { byBatch[batchId] }
        var allArrived = true, allHere = true
        var sent: Int64 = 0, total: Int64 = 0
        for member in bundle.members {
            let path = Self.path(of: member, under: sourceRoot)
            guard let job = mine.first(where: { Self.standard($0.sourcePath) == path }) else {
                return .mismatch("\(member.relativePath) isn't in the queue.")
            }
            total += max(job.bytes, 1)
            sent += job.state == .arrived ? max(job.bytes, 1) : min(job.bytes, Int64(job.chunksDone.count) * Int64(job.chunkSize))
            if job.state == .failed, let problem = job.problem { return .mismatch(problem) }
            if let known = member.sha256, let hashed = job.sha256, known != hashed {
                return .mismatch("\(member.relativePath) changed since it was looked at.")
            }
            guard let sha = job.sha256, let receipt, receipt.batchId == batchId,
                  let filed = receipt.files.first(where: { $0.sentPath == member.relativePath }) else {
                allArrived = false
                continue
            }
            guard filed.sha256 == sha, filed.bytes == job.bytes else {
                return .mismatch("\(member.relativePath) arrived different from the file on the trip drive.")
            }
            switch Self.onDisk(job.sourcePath) {
            case nil: allHere = false
            case let file?:
                if file.bytes != job.bytes {
                    return .mismatch("\(member.relativePath) has changed on the trip drive since it was sent.")
                }
                // The SHA-256 speaks for the file only as it was when it was worked out.
                guard let hashedAt = job.sourceModified else { allHere = false; continue }
                if abs(file.modified - hashedAt) > 0.000_001 {
                    return .mismatch("\(member.relativePath) has changed on the trip drive since it was sent.")
                }
            }
        }
        guard allArrived, let receipt else { return .sending(total > 0 ? Double(sent) / Double(total) : 0) }
        return allHere ? .safeToClear : .arrived(receipt)
    }

    /// The bundle's files on the trip drive (in batch `batchId`, from `sourceRoot`), to show in Finder. Clearing them is
    /// left to Simon.
    public func filesToReveal(for bundle: CaptureBundle, batchId: String, sourceRoot: String, jobs: [TransferJob]) -> [URL] {
        let wanted = Set(bundle.members.map { Self.path(of: $0, under: sourceRoot) })
        return Self.jobs(for: bundle, batchId: batchId, jobs: jobs).map { Self.standard($0.sourcePath) }.filter { wanted.contains($0) }
            .map { URL(fileURLWithPath: $0) }.filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    static func jobs(for bundle: CaptureBundle, batchId: String, jobs: [TransferJob]) -> [TransferJob] {
        jobs.filter { $0.batchId == batchId && $0.bundleId == bundle.id }
    }

    /// A path as every Safe to clear comparison spells it (standardized).
    public static func standard(_ path: String) -> String { URL(fileURLWithPath: path).standardizedFileURL.path }

    static func path(of member: CaptureBundle.Member, under sourceRoot: String) -> String {
        standard(URL(fileURLWithPath: sourceRoot, isDirectory: true).appendingPathComponent(member.relativePath).path)
    }

    /// A file's size and last change (seconds since 1970, as the file system has it), or nil when it isn't there.
    public static func onDisk(_ path: String) -> (bytes: Int64, modified: Double)? {
        var info = stat()
        guard stat(path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return nil }
        return (Int64(info.st_size), Double(info.st_mtimespec.tv_sec) + Double(info.st_mtimespec.tv_nsec) / 1_000_000_000)
    }

    static func sizeOnDisk(_ path: String) -> Int64? {
        (try? FileManager.default.attributesOfItem(atPath: path)[.size] as? NSNumber)?.int64Value
    }
}
