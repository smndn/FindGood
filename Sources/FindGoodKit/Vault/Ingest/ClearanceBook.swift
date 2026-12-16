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
    /// Every file is in a receipt with the SHA-256 worked out from these very files, and they are still here as sent.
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
/// that a receipt says arrived and was read back whole on the base. It never deletes or moves anything: clearing is
/// Finder's job, and `filesToReveal` gives the files to show there.
public final class ClearanceBook: @unchecked Sendable {
    public let folder: URL
    private let lock = NSLock()
    private var byBatch: [String: ArrivalReceipt] = [:]

    public static var defaultFolder: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("FindGood", isDirectory: true).appendingPathComponent("ingest", isDirectory: true)
            .appendingPathComponent("receipts", isDirectory: true)
    }

    /// Receipts are kept in `folder` (`<batchId>.json`) and read back at start.
    public init(folder: URL = ClearanceBook.defaultFolder) {
        self.folder = folder
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        for name in names where name.hasSuffix(".json") && !name.hasPrefix(".") {
            if let data = try? Data(contentsOf: folder.appendingPathComponent(name)),
               let receipt = try? IngestWire.decoder.decode(ArrivalReceipt.self, from: data) {
                byBatch[receipt.batchId] = receipt
            }
        }
    }

    public var receipts: [ArrivalReceipt] { lock.withLock { byBatch.values.sorted { $0.verifiedAt < $1.verifiedAt } } }

    public func receipt(batchId: String) -> ArrivalReceipt? { lock.withLock { byBatch[batchId] } }

    /// Keeps a receipt (a newer one for the same batch replaces the older).
    public func add(_ receipt: ArrivalReceipt) throws {
        guard IngestReceiver.isSafeId(receipt.batchId) else { throw FindGoodError.invalid("That receipt has no proper batch id.") }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try IngestWire.encoder.encode(receipt).write(to: folder.appendingPathComponent(receipt.batchId + ".json"), options: .atomic)
        lock.withLock { byBatch[receipt.batchId] = receipt }
    }

    /// Where `bundle` stands, from the queue's jobs (`UploadQueue.Snapshot.jobs`). Checks the files on the trip drive
    /// are still there at the size sent; never reads them whole.
    public func status(for bundle: CaptureBundle, jobs: [TransferJob]) -> ClearanceStatus {
        let mine = jobs.filter { $0.bundleId == bundle.id }
        guard !mine.isEmpty else { return .notSent }
        let receipts = lock.withLock { byBatch }
        var covering: ArrivalReceipt?
        var allArrived = true, allHere = true
        var sent: Int64 = 0, total: Int64 = 0
        for member in bundle.members {
            guard let job = mine.first(where: { $0.sourcePath.hasSuffix("/" + member.relativePath) || $0.sourcePath == member.relativePath }) else {
                return mine.isEmpty ? .notSent : .mismatch("\(member.relativePath) isn't in the queue.")
            }
            total += max(job.bytes, 1)
            sent += job.state == .arrived ? max(job.bytes, 1) : min(job.bytes, Int64(job.chunksDone.count) * Int64(job.chunkSize))
            if job.state == .failed, let problem = job.problem { return .mismatch(problem) }
            if let known = member.sha256, let hashed = job.sha256, known != hashed {
                return .mismatch("\(member.relativePath) changed since it was looked at.")
            }
            guard let sha = job.sha256, let receipt = receipts[job.batchId],
                  let filed = receipt.files.first(where: { $0.sentPath == sentPath(of: job, member: member) }) else {
                allArrived = false
                continue
            }
            guard filed.sha256 == sha, filed.bytes == job.bytes else {
                return .mismatch("\(member.relativePath) arrived different from the file on the trip drive.")
            }
            covering = receipt
            switch Self.sizeOnDisk(job.sourcePath) {
            case nil: allHere = false
            case let size? where size != job.bytes:
                return .mismatch("\(member.relativePath) has changed on the trip drive since it was sent.")
            default: break
            }
        }
        guard allArrived, let receipt = covering else { return .sending(total > 0 ? Double(sent) / Double(total) : 0) }
        return allHere ? .safeToClear : .arrived(receipt)
    }

    /// The bundle's files on the trip drive, to show in Finder. Clearing them is left to Simon.
    public func filesToReveal(for bundle: CaptureBundle, jobs: [TransferJob]) -> [URL] {
        jobs.filter { $0.bundleId == bundle.id }.map { URL(fileURLWithPath: $0.sourcePath) }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    private func sentPath(of job: TransferJob, member: CaptureBundle.Member) -> String { member.relativePath }

    static func sizeOnDisk(_ path: String) -> Int64? {
        (try? FileManager.default.attributesOfItem(atPath: path)[.size] as? NSNumber)?.int64Value
    }
}
