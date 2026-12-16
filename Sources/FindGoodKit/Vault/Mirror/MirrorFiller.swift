import Foundation
import CryptoKit
import Darwin

/// Outcome of running a `MirrorPlan` through `MirrorFiller`.
public struct FillResult: Equatable, Sendable {
    public struct Failure: Equatable, Sendable {
        public var clipId: String
        public var reason: String
        public init(clipId: String, reason: String) {
            self.clipId = clipId
            self.reason = reason
        }
    }

    public var copied: [String]
    public var alreadyPresent: [String]
    public var failed: [Failure]
    public var evicted: [String]
    public var evictionRefused: [Failure]
    /// Locations in Trash where evicted files were moved (useful for reporting and test cleanup).
    public var trashedURLs: [URL]

    public init(
        copied: [String] = [],
        alreadyPresent: [String] = [],
        failed: [Failure] = [],
        evicted: [String] = [],
        evictionRefused: [Failure] = [],
        trashedURLs: [URL] = []
    ) {
        self.copied = copied
        self.alreadyPresent = alreadyPresent
        self.failed = failed
        self.evicted = evicted
        self.evictionRefused = evictionRefused
        self.trashedURLs = trashedURLs
    }
}

/// Copies planned clips onto a mirror drive and safely evicts unwanted clips.
///
/// Safety guarantees:
/// - Copies go to a hidden `.partial` file, are flushed with `F_FULLFSYNC`, read back for full SHA-256 verification
///   against the source's hash, moved atomically into place, and only then receive their `.findgood.json` sidecar.
/// - Never overwrites a different file already at the destination path.
/// - Cancellation mid-copy cleans up the `.partial` file and leaves nothing visible behind.
/// - Eviction re-checks that another location holds a verified original with matching SHA-256 and always uses
///   `FileManager.trashItem` — never `removeItem` on media.
public final class MirrorFiller: @unchecked Sendable {
    public enum Event: Equatable, Sendable {
        case copyStarted(clipId: String, relativePath: String, totalBytes: Int64)
        case copyProgress(clipId: String, bytesCopied: Int64, totalBytes: Int64)
        case copied(clipId: String, relativePath: String, sha256: String, bytes: Int64)
        case alreadyPresent(clipId: String, relativePath: String, sha256: String)
        case copyFailed(clipId: String, relativePath: String, reason: String)
        case evicted(clipId: String, relativePath: String, trashedURL: URL?)
        case evictionRefused(clipId: String, reason: String)
        case cancelled(clipId: String?)
    }

    public let mirrorLibrary: Library
    public let mirrorLocationId: String
    public let stateStore: MirrorStateStore
    public let hasher: FileHasher
    public let chunkSize: Int
    /// Optional fresh lookup used to re-verify another copy exists right before trashing a file.
    public let recordLookup: (@Sendable (String) throws -> VaultClipRecord?)?
    /// Optional journal to append `.evictLocal` entries when files are evicted.
    public let journal: MirrorJournal?
    /// Trash operation (defaults to `FileManager.default.trashItem`). Never calls `removeItem` on media.
    public let trashFile: @Sendable (URL) throws -> URL?

    /// Internal test hook invoked on the `.partial` file right after `F_FULLFSYNC` and before read-back SHA-256 verification.
    var beforeVerifyPartial: (@Sendable (URL) throws -> Void)?

    public init(
        mirrorLibrary: Library,
        mirrorLocationId: String,
        stateStore: MirrorStateStore? = nil,
        hasher: @escaping FileHasher = MirrorHash.sha256(of:),
        chunkSize: Int = 1 << 20,
        recordLookup: (@Sendable (String) throws -> VaultClipRecord?)? = nil,
        journal: MirrorJournal? = nil,
        trashFile: @escaping @Sendable (URL) throws -> URL? = MirrorFiller.defaultTrash
    ) {
        self.mirrorLibrary = mirrorLibrary
        self.mirrorLocationId = mirrorLocationId
        self.stateStore = stateStore ?? MirrorStateStore(library: mirrorLibrary)
        self.hasher = hasher
        self.chunkSize = max(1024, chunkSize)
        self.recordLookup = recordLookup
        self.journal = journal
        self.trashFile = trashFile
    }

    public static func defaultTrash(_ url: URL) throws -> URL? {
        var resulting: NSURL?
        try FileManager.default.trashItem(at: url, resultingItemURL: &resulting)
        return resulting as URL?
    }

    /// Executes a `MirrorPlan`: evicts unwanted clips first (re-checking safety), then copies planned additions.
    public func execute(
        plan: MirrorPlan,
        sources: [String: URL],
        libraryId: String = "",
        deviceId: String = "",
        events: @escaping @Sendable (Event) -> Void = { _ in }
    ) async throws -> FillResult {
        try mirrorLibrary.refuseIfMusic("fill mirror footage into")
        var result = FillResult()

        // 1. Evict first to free space within the drive budget.
        for clip in plan.toEvict {
            try Task.checkCancellation()
            let outcome = try evict(clip: clip, libraryId: libraryId, deviceId: deviceId, events: events)
            switch outcome {
            case .evicted(let trashed):
                result.evicted.append(clip.id)
                result.trashedURLs.append(contentsOf: trashed)
            case .refused(let reason):
                result.evictionRefused.append(.init(clipId: clip.id, reason: reason))
            }
        }

        // 2. Copy planned additions from verified source locations.
        for clip in plan.toAdd {
            if Task.isCancelled {
                events(.cancelled(clipId: clip.id))
                throw CancellationError()
            }
            guard let (sourceRoot, sourceLoc) = pickSource(for: clip, sources: sources) else {
                let reason = "No attached source location holds \(clip.record.source.relativePath)."
                events(.copyFailed(clipId: clip.id, relativePath: clip.record.source.relativePath, reason: reason))
                result.failed.append(.init(clipId: clip.id, reason: reason))
                continue
            }
            do {
                let copyOutcome = try await copyClip(
                    clip,
                    from: sourceRoot,
                    sourceLocation: sourceLoc,
                    libraryId: libraryId,
                    deviceId: deviceId,
                    events: events
                )
                switch copyOutcome {
                case .copied: result.copied.append(clip.id)
                case .alreadyPresent: result.alreadyPresent.append(clip.id)
                }
            } catch is CancellationError {
                events(.cancelled(clipId: clip.id))
                throw CancellationError()
            } catch {
                let reason = error.localizedDescription
                events(.copyFailed(clipId: clip.id, relativePath: clip.record.source.relativePath, reason: reason))
                result.failed.append(.init(clipId: clip.id, reason: reason))
            }
        }

        return result
    }

    public enum CopyOutcome: Equatable, Sendable {
        case copied(sha256: String, bytes: Int64)
        case alreadyPresent(sha256: String)
    }

    /// Copies a single clip from `sourceRoot` into the mirror at the same relative path, with full verification.
    public func copyClip(
        _ clip: VaultClipRecord,
        from sourceRoot: URL,
        sourceLocation: ClipLocation? = nil,
        libraryId: String = "",
        deviceId: String = "",
        events: @escaping @Sendable (Event) -> Void = { _ in }
    ) async throws -> CopyOutcome {
        try Task.checkCancellation()

        let relativePath = clip.record.source.relativePath
        let sourceRelPath = sourceLocation?.path ?? relativePath
        let sourceURL = sourceRoot.appendingPathComponent(sourceRelPath)
        let destinationURL = mirrorLibrary.root.appendingPathComponent(relativePath)
        let fm = FileManager.default

        guard fm.fileExists(atPath: sourceURL.path) else {
            throw FindGoodError.invalid("Source file is missing: \(sourceURL.path)")
        }

        let sourceValues = try sourceURL.resourceValues(forKeys: [.fileSizeKey])
        let totalBytes = Int64(sourceValues.fileSize ?? 0)
        let expectedRecordHash = sourceLocation?.sha256 ?? clip.sha256

        // Never overwrite a different file already sitting at the destination path.
        if fm.fileExists(atPath: destinationURL.path) {
            let existingHash = try hasher(destinationURL)
            let referenceHash = try expectedRecordHash ?? hasher(sourceURL)
            if existingHash == referenceHash {
                try finalizeMetadata(
                    clip: clip,
                    relativePath: relativePath,
                    sha256: existingHash,
                    bytes: totalBytes,
                    destinationURL: destinationURL,
                    libraryId: libraryId,
                    deviceId: deviceId
                )
                events(.alreadyPresent(clipId: clip.id, relativePath: relativePath, sha256: existingHash))
                return .alreadyPresent(sha256: existingHash)
            } else {
                throw FindGoodError.invalid("A different file is already at \(relativePath) on the mirror; refusing to overwrite it.")
            }
        }

        events(.copyStarted(clipId: clip.id, relativePath: relativePath, totalBytes: totalBytes))

        let parentDir = destinationURL.deletingLastPathComponent()
        try fm.createDirectory(at: parentDir, withIntermediateDirectories: true)
        let partialURL = parentDir.appendingPathComponent(".\(destinationURL.lastPathComponent).partial")

        // Remove any stale hidden partial from a previous interrupted run (never committed media).
        if fm.fileExists(atPath: partialURL.path) {
            try? fm.removeItem(at: partialURL)
        }

        var partialStillExists = true
        defer {
            if partialStillExists, fm.fileExists(atPath: partialURL.path) {
                try? fm.removeItem(at: partialURL)
            }
        }

        // Stream source -> hidden .partial in chunks while hashing the source bytes and checking cancellation.
        let (sourceHash, bytesCopied) = try streamToPartial(
            clipId: clip.id,
            from: sourceURL,
            to: partialURL,
            totalBytes: totalBytes,
            events: events
        )

        try Task.checkCancellation()

        // If the record already carried an expected SHA-256, confirm the source matched it too.
        if let expectedRecordHash, !expectedRecordHash.isEmpty, sourceHash != expectedRecordHash {
            throw FindGoodError.invalid("Source file for \(relativePath) did not match its expected SHA-256.")
        }

        // Optional test hook before read-back verification (e.g., to flip a byte in .partial).
        if let beforeVerifyPartial {
            try beforeVerifyPartial(partialURL)
        }

        try Task.checkCancellation()

        // Read back the full .partial file from disk and compare its SHA-256 with the source's.
        let copiedHash = try hasher(partialURL)
        guard copiedHash == sourceHash else {
            throw FindGoodError.invalid("Copied file for \(relativePath) failed SHA-256 verification (corrupted copy).")
        }

        try Task.checkCancellation()

        // Double-check destination did not appear concurrently before moving into place.
        if fm.fileExists(atPath: destinationURL.path) {
            throw FindGoodError.invalid("A file appeared at \(relativePath) while copying; refusing to overwrite it.")
        }

        try fm.moveItem(at: partialURL, to: destinationURL)
        partialStillExists = false

        // Sidecar and mirror state are written only AFTER the verified media file is in place.
        try finalizeMetadata(
            clip: clip,
            relativePath: relativePath,
            sha256: copiedHash,
            bytes: bytesCopied,
            destinationURL: destinationURL,
            libraryId: libraryId,
            deviceId: deviceId
        )

        events(.copied(clipId: clip.id, relativePath: relativePath, sha256: copiedHash, bytes: bytesCopied))
        return .copied(sha256: copiedHash, bytes: bytesCopied)
    }

    public enum EvictOutcome: Equatable, Sendable {
        case evicted(trashedURLs: [URL])
        case refused(reason: String)
    }

    /// Evicts one clip from the mirror using `FileManager.trashItem` ONLY after checking again that another
    /// location holds a verified original with the same SHA-256. Never calls `removeItem` on media.
    public func evict(
        clip: VaultClipRecord,
        libraryId: String = "",
        deviceId: String = "",
        events: @escaping @Sendable (Event) -> Void = { _ in }
    ) throws -> EvictOutcome {
        try Task.checkCancellation()

        // Re-read the latest record if a fresh lookup was provided.
        let latest = try recordLookup?(clip.id) ?? clip
        let state = try stateStore.load(
            defaultLibraryId: libraryId,
            defaultLocationId: mirrorLocationId,
            defaultDeviceId: deviceId
        )
        let held = state.heldClips[clip.id]

        let relativePath = held?.relativePath
            ?? latest.locations.first(where: { $0.at == mirrorLocationId && $0.role == .original })?.path
            ?? latest.record.source.relativePath
        let mediaURL = mirrorLibrary.root.appendingPathComponent(relativePath)

        // Determine the SHA-256 to match against another location.
        var expectedHash = held?.sha256
            ?? latest.locations.first(where: { $0.at == mirrorLocationId && $0.role == .original })?.sha256
            ?? latest.sha256
        if expectedHash == nil, FileManager.default.fileExists(atPath: mediaURL.path) {
            expectedHash = try hasher(mediaURL)
        }

        // Safety check: refuse if only-copy or no other location holds a verified original with the same SHA-256.
        guard let expectedHash, !expectedHash.isEmpty else {
            let reason = "Refused to evict \(clip.id): no SHA-256 available to confirm another verified copy."
            events(.evictionRefused(clipId: clip.id, reason: reason))
            return .refused(reason: reason)
        }

        let anotherVerified = latest.locations.contains { loc in
            loc.at != mirrorLocationId && loc.isVerifiedOriginal && loc.sha256 == expectedHash
        }
        guard anotherVerified, !latest.onlyCopy else {
            let reason = "Refused to evict \(clip.id): this mirror holds the only verified copy."
            events(.evictionRefused(clipId: clip.id, reason: reason))
            return .refused(reason: reason)
        }

        var trashed: [URL] = []
        let fm = FileManager.default

        if fm.fileExists(atPath: mediaURL.path) {
            if let trashedMedia = try trashFile(mediaURL) {
                trashed.append(trashedMedia)
            }
        }

        let sidecarURL = mirrorLibrary.root.appendingPathComponent(relativePath + ".findgood.json")
        if fm.fileExists(atPath: sidecarURL.path) {
            if let trashedSidecar = try trashFile(sidecarURL) {
                trashed.append(trashedSidecar)
            }
        }

        try stateStore.update(
            defaultLibraryId: libraryId,
            defaultLocationId: mirrorLocationId,
            defaultDeviceId: deviceId
        ) { state in
            state.heldClips.removeValue(forKey: clip.id)
        }

        if let journal {
            try journal.append(
                libraryId: libraryId,
                clipId: clip.id,
                baseRev: latest.rev,
                op: .evictLocal(locationId: mirrorLocationId)
            )
        }

        events(.evicted(clipId: clip.id, relativePath: relativePath, trashedURL: trashed.first))
        return .evicted(trashedURLs: trashed)
    }

    // MARK: - Low-level copy & metadata helpers

    private func streamToPartial(
        clipId: String,
        from sourceURL: URL,
        to partialURL: URL,
        totalBytes: Int64,
        events: @escaping @Sendable (Event) -> Void
    ) throws -> (sha256: String, bytesCopied: Int64) {
        let srcFD = open(sourceURL.path, O_RDONLY)
        guard srcFD >= 0 else {
            throw FindGoodError.unreadable(sourceURL.path)
        }
        defer { close(srcFD) }

        let dstFD = open(partialURL.path, O_WRONLY | O_CREAT | O_TRUNC, 0o644)
        guard dstFD >= 0 else {
            throw FindGoodError.invalid("Could not create partial file \(partialURL.path): \(String(cString: strerror(errno)))")
        }
        defer { close(dstFD) }

        var buffer = [UInt8](repeating: 0, count: chunkSize)
        var hasher = SHA256()
        var copied: Int64 = 0

        while true {
            try Task.checkCancellation()

            let readCount = buffer.withUnsafeMutableBytes { raw -> Int in
                guard let base = raw.baseAddress else { return 0 }
                while true {
                    let n = Darwin.read(srcFD, base, raw.count)
                    if n < 0 && errno == EINTR { continue }
                    return n
                }
            }
            if readCount < 0 {
                throw FindGoodError.invalid("Failed reading \(sourceURL.path): \(String(cString: strerror(errno)))")
            }
            if readCount == 0 { break }

            hasher.update(bufferPointer: UnsafeRawBufferPointer(start: buffer, count: readCount))

            try buffer.withUnsafeBytes { raw in
                guard let base = raw.baseAddress else { return }
                var offset = 0
                while offset < readCount {
                    let written = Darwin.write(dstFD, base.advanced(by: offset), readCount - offset)
                    if written < 0 {
                        if errno == EINTR { continue }
                        throw FindGoodError.invalid("Failed writing \(partialURL.path): \(String(cString: strerror(errno)))")
                    }
                    offset += written
                }
            }

            copied += Int64(readCount)
            events(.copyProgress(clipId: clipId, bytesCopied: copied, totalBytes: totalBytes))
        }

        try Task.checkCancellation()

        // Flush to stable storage before closing and verifying.
        if fcntl(dstFD, F_FULLFSYNC) != 0 {
            if errno == ENOTSUP {
                guard fsync(dstFD) == 0 else {
                    throw FindGoodError.invalid("Failed syncing \(partialURL.path): \(String(cString: strerror(errno)))")
                }
            } else {
                throw FindGoodError.invalid("F_FULLFSYNC failed for \(partialURL.path): \(String(cString: strerror(errno)))")
            }
        }

        let digest = hasher.finalize().map { String(format: "%02x", $0) }.joined()
        return (digest, copied)
    }

    private func finalizeMetadata(
        clip: VaultClipRecord,
        relativePath: String,
        sha256: String,
        bytes: Int64,
        destinationURL: URL,
        libraryId: String,
        deviceId: String
    ) throws {
        var sidecarRecord = clip.record
        sidecarRecord.library = ClipRecord.LibraryCopy(
            relativePath: relativePath,
            copiedAt: sidecarRecord.library?.copiedAt ?? Date()
        )
        let sidecarURL = mirrorLibrary.root.appendingPathComponent(relativePath + ".findgood.json")
        try MirrorSidecar.writeIfChanged(record: sidecarRecord, sha256: sha256, to: sidecarURL)

        let onlyCopy = !clip.hasOtherVerifiedOriginal(excluding: mirrorLocationId, matching: sha256)
        try stateStore.update(
            defaultLibraryId: libraryId,
            defaultLocationId: mirrorLocationId,
            defaultDeviceId: deviceId
        ) { state in
            state.heldClips[clip.id] = HeldClip(
                clipId: clip.id,
                relativePath: relativePath,
                sha256: sha256,
                bytes: bytes,
                verifiedAt: Date(),
                onlyCopy: onlyCopy
            )
        }
    }

    private func pickSource(for clip: VaultClipRecord, sources: [String: URL]) -> (URL, ClipLocation?)? {
        // Prefer a verified original at an attached non-mirror location.
        if let verified = clip.locations.first(where: {
            $0.at != mirrorLocationId && $0.isVerifiedOriginal && sources[$0.at] != nil
        }), let root = sources[verified.at] {
            return (root, verified)
        }
        // Fallback: any attached non-mirror original location.
        if let anyLoc = clip.locations.first(where: {
            $0.at != mirrorLocationId && $0.role == .original && sources[$0.at] != nil
        }), let root = sources[anyLoc.at] {
            return (root, anyLoc)
        }
        return nil
    }
}
