import Foundation
import Darwin

/// A file's size and last change on the trip drive, as the file system has them (`ClearanceBook.onDisk`).
public struct TripFileStamp: Codable, Equatable, Sendable {
    public var bytes: Int64
    /// Seconds since 1970, to the nanosecond the file system keeps.
    public var modified: Double
    public init(bytes: Int64, modified: Double) { self.bytes = bytes; self.modified = modified }
}

/// A dropped trip folder as it is on the trip drive now: its recordings (grouped as `CaptureBundler` groups them), each
/// file's size and date, and anything in the folder FindGood doesn't send. Only looks: lists folders and `stat`s files,
/// never opens or hashes one, so it is cheap enough to take again whenever the Ingest page looks.
public struct TripScan: Equatable, Sendable {
    /// The dropped folder, standardized.
    public var root: String
    public var bundles: [CaptureBundle]
    /// Each file's size and date, by its path below `root`.
    public var stamps: [String: TripFileStamp]
    /// Below `root`: what's in the folder but isn't sent (a package such as a Photos library, a hidden file that isn't
    /// the Mac's own bookkeeping). Clearing the folder would lose it, so the folder is never called clear while any is there.
    public var notSent: [String]
    /// Read from the drive just now. False for a stand-in made from the queue's plans while the drive can't be read:
    /// then nothing is ever called clear.
    public var complete: Bool
    public var at: Date

    public init(root: String, bundles: [CaptureBundle], stamps: [String: TripFileStamp], notSent: [String] = [], complete: Bool, at: Date = Date()) {
        self.root = root; self.bundles = bundles; self.stamps = stamps; self.notSent = notSent; self.complete = complete; self.at = at
    }

    /// The Mac's own bookkeeping, never footage.
    static let macFiles: Set<String> = [".DS_Store", ".localized", ".Spotlight-V100", ".fseventsd", ".Trashes", ".TemporaryItems",
                                        ".DocumentRevisions-V100", ".apdisk", ".VolumeIcon.icns", ".com.apple.timemachine.donotpresent"]

    /// Walks `folder` now. Throws when it can't be read in full (a walk cut short must not look like a whole card).
    public static func take(_ folder: URL, now: Date = Date()) throws -> TripScan {
        let root = folder.standardizedFileURL
        let keys: [URLResourceKey] = [.isRegularFileKey, .isDirectoryKey, .isPackageKey, .isHiddenKey, .isSymbolicLinkKey]
        var failure: Error?
        guard let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys, options: [.skipsPackageDescendants],
                                                          errorHandler: { _, error in failure = error; return false }) else {
            throw FindGoodError.unreadable(root.path)
        }
        var members: [CaptureBundle.Member] = []
        var stamps: [String: TripFileStamp] = [:]
        var notSent: [String] = []
        for case let url as URL in walker {
            let relative = String(url.standardizedFileURL.path.dropFirst(root.path.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            let name = url.lastPathComponent
            let values = try url.resourceValues(forKeys: Set(keys))
            if values.isSymbolicLink == true { continue }
            if name.hasPrefix(".") || values.isHidden == true {
                if values.isDirectory == true { walker.skipDescendants() }
                if !name.hasPrefix("._"), !macFiles.contains(name) { notSent.append(relative) }
                continue
            }
            if values.isDirectory == true {
                if values.isPackage == true { notSent.append(relative) }
                continue
            }
            guard values.isRegularFile == true, let on = ClearanceBook.onDisk(url.path) else { continue }
            stamps[relative] = TripFileStamp(bytes: on.bytes, modified: on.modified)
            members.append(CaptureBundle.Member(relativePath: relative, role: .primary, bytes: on.bytes))
        }
        if let failure { throw failure }
        return TripScan(root: root.path, bundles: CaptureBundler.group(members), stamps: stamps, notSent: notSent.sorted(), complete: true, at: now)
    }

    /// A stand-in from what the queue planned for `root` (newest plan of each recording), for when the drive can't be read:
    /// the recordings are shown, and nothing is called clear.
    public static func planned(root: String, queue: UploadQueue.Snapshot) -> TripScan {
        let root = ClearanceBook.standard(root)
        var seen: [String: CaptureBundle] = [:]
        var order: [String] = []
        for batch in queue.batches where ClearanceBook.standard(batch.sourceRoot) == root {
            for bundle in batch.bundles {
                if seen[bundle.id] == nil { order.append(bundle.id) }
                seen[bundle.id] = bundle
            }
        }
        return TripScan(root: root, bundles: order.compactMap { seen[$0] }, stamps: [:], complete: false)
    }
}

/// Every recording on a dropped trip folder now, against the queue and its receipts: the one place the Ingest page gets
/// **Safe to clear** from (docs/VAULT.md, "Ingest and arrival receipts").
///
/// A recording found on the folder is Safe to clear only when each of its files is in a batch of this folder (the newest
/// one that has it), that batch's recording is Safe to clear by `ClearanceBook.status` (its own receipt, its own jobs,
/// size and date unchanged since hashing), and the file is still as it was when it was hashed. A file in no batch is new
/// since the last plan (not sent); a file not as it was when it was hashed, or planned, is flagged as changed. The trip
/// is clear (`allSafe`) only when every recording found now is Safe to clear and nothing else is in the folder.
public struct TripCheck: Equatable, Sendable {
    public struct Row: Equatable, Identifiable, Sendable {
        /// The recording as found on the folder now.
        public var bundle: CaptureBundle
        /// The kit's word on it.
        public var status: ClearanceStatus
        /// The jobs of its files, from the batches that have them.
        public var jobs: [TransferJob]
        /// The batches its files are in (oldest first).
        public var batchIds: [String]
        /// Its files below the folder that no batch has (new since the last plan).
        public var unsent: [String]
        /// Its files below the folder that aren't as they were when they were hashed (or planned).
        public var changed: [String]
        /// Some of it is in a batch the base won't carry on (`UploadQueue.Batch.stranded`).
        public var stranded: Bool
        /// The receipt of the newest batch it is in, once there is one.
        public var receipt: ArrivalReceipt?
        public var id: String { bundle.id }
    }

    public var root: String
    public var rows: [Row]
    /// As `TripScan.notSent`.
    public var notSent: [String]
    /// Read from the drive just now (`TripScan.complete`).
    public var complete: Bool

    /// Every recording found on the folder now is Safe to clear, there was at least one, and nothing else is in it.
    public var allSafe: Bool { complete && !rows.isEmpty && notSent.isEmpty && rows.allSatisfy { $0.status == .safeToClear } }

    /// Recordings a drop sends: found now with a file no batch has, and nothing changed. Sent whole (the files an
    /// earlier batch already filed are checked on the base, not sent twice).
    public var toSend: [CaptureBundle] { rows.filter { !$0.unsent.isEmpty && $0.changed.isEmpty }.map(\.bundle) }

    public static func check(_ scan: TripScan, queue: UploadQueue.Snapshot, book: ClearanceBook) -> TripCheck {
        let root = ClearanceBook.standard(scan.root)
        let batches = queue.batches.filter { ClearanceBook.standard($0.sourceRoot) == root }
        let order = Dictionary(batches.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { a, _ in a })
        // Each file's newest job in a batch of this folder (batches are in the order they were added).
        var cover: [String: (batch: UploadQueue.Snapshot.BatchSummary, job: TransferJob)] = [:]
        // Each recording's jobs by batch, worked out once: the book looks only at those (not every job in the queue,
        // for every recording, which grows with every old trip left in the queue).
        var byBundle: [String: [TransferJob]] = [:]
        for job in queue.jobs {
            guard let index = order[job.batchId] else { continue }
            byBundle[job.batchId + "\u{0}" + job.bundleId, default: []].append(job)
            let path = ClearanceBook.standard(job.sourcePath)
            if let had = cover[path], (order[had.batch.id] ?? 0) > index { continue }
            cover[path] = (batches[index], job)
        }
        let rows = scan.bundles.map { found -> Row in
            var row = Row(bundle: found, status: .notSent, jobs: [], batchIds: [], unsent: [], changed: [], stranded: false, receipt: nil)
            var parts: [(batch: UploadQueue.Snapshot.BatchSummary, bundleId: String)] = []
            var hashedChange = false
            for member in found.members {
                let path = ClearanceBook.path(of: member, under: root)
                guard let (batch, job) = cover[path] else { row.unsent.append(member.relativePath); continue }
                row.jobs.append(job)
                if !parts.contains(where: { $0.batch.id == batch.id && $0.bundleId == job.bundleId }) { parts.append((batch, job.bundleId)) }
                if !row.batchIds.contains(batch.id) { row.batchIds.append(batch.id) }
                if batch.stranded != nil { row.stranded = true }
                if let stamp = scan.stamps[member.relativePath], changed(job, stamp) {
                    row.changed.append(member.relativePath)
                    if job.sha256 != nil { hashedChange = true }
                }
            }
            row.batchIds.sort { (order[$0] ?? 0) < (order[$1] ?? 0) }
            row.receipt = row.batchIds.last.flatMap { book.receipt(batchId: $0) }
            let statuses = parts.map { part -> ClearanceStatus in
                guard let planned = part.batch.bundles.first(where: { $0.id == part.bundleId }) else {
                    return .mismatch("\((found.id as NSString).lastPathComponent) isn't in its batch any more.")
                }
                return book.status(for: planned, batchId: part.batch.id, sourceRoot: part.batch.sourceRoot,
                                   jobs: byBundle[part.batch.id + "\u{0}" + part.bundleId] ?? [])
            }
            row.status = combine(row, statuses, hashedChange: hashedChange)
            return row
        }
        return TripCheck(root: root, rows: rows, notSent: scan.notSent, complete: scan.complete)
    }

    /// The file isn't as it was when its job's SHA-256 was worked out (or, before that, when it was planned).
    static func changed(_ job: TransferJob, _ stamp: TripFileStamp) -> Bool {
        if stamp.bytes != job.bytes { return true }
        guard job.sha256 != nil, let at = job.sourceModified else { return false }
        return abs(stamp.modified - at) > 0.000_001
    }

    /// One word for a recording whose files may be in more than one batch: a change or mismatch first, then not sent,
    /// then on its way, then arrived; Safe to clear only when every part is.
    static func combine(_ row: Row, _ statuses: [ClearanceStatus], hashedChange: Bool) -> ClearanceStatus {
        if let first = row.changed.first {
            let name = (first as NSString).lastPathComponent
            return .mismatch(hashedChange
                ? "\(name) has changed on the trip drive since it was sent, so it isn't safe to clear. Send it again to file the new copy beside the old one."
                : "\(name) has changed on the trip drive since it was planned. Send it again once it has finished copying.")
        }
        if let mismatch = statuses.first(where: { if case .mismatch = $0 { true } else { false } }) { return mismatch }
        if !row.unsent.isEmpty || statuses.isEmpty { return .notSent }
        if statuses.allSatisfy({ $0 == .safeToClear }) { return .safeToClear }
        if let sending = statuses.first(where: { if case .sending = $0 { true } else { false } }) { return sending }
        if statuses.contains(.notSent) { return .notSent }
        for status in statuses { if case .arrived = status { return status } }
        return .sending(0)
    }
}
