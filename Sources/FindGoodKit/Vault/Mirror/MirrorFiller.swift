import Foundation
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
/// - Every path on the mirror (from a record, the mirror's state or a journal) is checked first (`MirrorPaths.file`):
///   inside the mirror's folder, through real folders only. A link is never followed, so nothing is ever written or
///   trashed on another drive.
/// - Copies go to a hidden `.partial` file of their own (a unique name per copy, so two runs never share one), written
///   and read back past the file cache (`F_NOCACHE`), flushed with `F_FULLFSYNC`, checked by full SHA-256 against the
///   source's hash, moved into place with `renamex_np(RENAME_EXCL)`, and only then given their `.findgood.json` sidecar.
/// - Never overwrites a different file already at the destination path.
/// - Cancellation mid-copy cleans up the `.partial` file and leaves nothing visible behind.
/// - Eviction reads the file on the mirror in full and goes ahead only when another location holds a verified original
///   with that same SHA-256 (never the record's word for what is on the mirror), and always uses `FileManager.trashItem`
///   — never `removeItem` on media.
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

        // 1. Evict first to free space within the drive budget. One clip that can't be checked never stops the rest.
        for clip in plan.toEvict {
            try Task.checkCancellation()
            let outcome: EvictOutcome
            do {
                outcome = try evict(clip: clip, libraryId: libraryId, deviceId: deviceId, events: events)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                let reason = "Refused to evict \(clip.id): \(Self.words(error))"
                events(.evictionRefused(clipId: clip.id, reason: reason))
                result.evictionRefused.append(.init(clipId: clip.id, reason: reason))
                continue
            }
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

    /// One file of a clip on its way to the mirror: the primary, or another member of a 360 recording.
    struct BundleFile {
        var source: URL
        var destination: URL
        /// The relative path on the mirror, for messages.
        var relativePath: String
        var expected: String?
    }

    /// The clip's files: its own, and for a 360 recording (`record.capture360`) every other member of the recording,
    /// which sit beside it (the lens files and the preview). Paths that would leave a folder, or reach the mirror's through
    /// a link, are refused.
    func bundleFiles(_ clip: VaultClipRecord, sourceRoot: URL, sourceRelPath: String, relativePath: String,
                     expected: String?) throws -> [BundleFile] {
        let source = try VaultPath.file(sourceRelPath, under: sourceRoot)
        let destination = try MirrorPaths.file(relativePath, under: mirrorLibrary.root)
        var files = [BundleFile(source: source, destination: destination, relativePath: relativePath, expected: expected)]
        for member in Self.otherMembers(of: clip, beside: relativePath) {
            files.append(BundleFile(source: source.deletingLastPathComponent().appendingPathComponent(member.name),
                                    destination: try MirrorPaths.file(member.path, under: mirrorLibrary.root), relativePath: member.path,
                                    expected: member.sha256))
        }
        return files
    }

    /// A 360 recording's other members (not the primary), each by its name beside the primary at `relativePath`, with the
    /// hash its arrival receipt proved (when there was one).
    static func otherMembers(of clip: VaultClipRecord, beside relativePath: String) -> [(name: String, path: String, sha256: String?)] {
        guard let bundle = clip.record.capture360?.bundle else { return [] }
        let folder = (relativePath as NSString).deletingLastPathComponent
        return bundle.members.filter { $0.relativePath != bundle.id }.compactMap { member in
            let name = (member.relativePath as NSString).lastPathComponent
            guard !name.isEmpty, name != ".", name != "..", !name.hasPrefix(".") else { return nil }
            return (name, folder.isEmpty ? name : folder + "/" + name, member.sha256)
        }
    }

    /// Copies a single clip from `sourceRoot` into the mirror at the same relative path, with full verification. A
    /// 360 recording comes over whole: every member is copied to a hidden `.partial`, read back and checked, and only
    /// when all of them are right are they moved into place. Nothing of it appears if any one fails.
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
        let expectedRecordHash = sourceLocation?.sha256 ?? clip.sha256
        let files = try bundleFiles(clip, sourceRoot: sourceRoot, sourceRelPath: sourceRelPath, relativePath: relativePath, expected: expectedRecordHash)
        let fm = FileManager.default

        for file in files where !fm.fileExists(atPath: file.source.path) {
            throw FindGoodError.invalid(file.relativePath == relativePath ? "Source file is missing: \(file.source.path)"
                                        : "\(file.relativePath) is missing beside \(relativePath), so the 360 recording isn't whole there.")
        }
        let totalBytes = files.reduce(Int64(0)) { $0 + Int64((try? $1.source.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }

        // Never overwrite a different file already sitting at a destination path.
        var present: [Int: String] = [:]
        for (index, file) in files.enumerated() where MirrorPaths.exists(file.destination) {
            guard MirrorPaths.isRegularFile(file.destination) else {
                throw FindGoodError.invalid("Something that isn't a file is already at \(file.relativePath) on the mirror; refusing to touch it.")
            }
            let existingHash = try hasher(file.destination)
            let referenceHash = try file.expected ?? hasher(file.source)
            guard existingHash == referenceHash else {
                throw FindGoodError.invalid("A different file is already at \(file.relativePath) on the mirror; refusing to overwrite it.")
            }
            present[index] = existingHash
        }
        if present.count == files.count, let primaryHash = present[0] {
            try finalizeMetadata(clip: clip, relativePath: relativePath, sha256: primaryHash, bytes: totalBytes,
                                 memberHashes: memberHashes(files, present), libraryId: libraryId, deviceId: deviceId)
            events(.alreadyPresent(clipId: clip.id, relativePath: relativePath, sha256: primaryHash))
            return .alreadyPresent(sha256: primaryHash)
        }

        events(.copyStarted(clipId: clip.id, relativePath: relativePath, totalBytes: totalBytes))

        // Only this copy's own partials: each has a name no other run uses.
        var partials: [(index: Int, partial: URL)] = []
        defer {
            for item in partials where MirrorPaths.isRegularFile(item.partial) { try? fm.removeItem(at: item.partial) }
        }
        var hashes = present
        var copiedBytes: Int64 = 0
        for (index, file) in files.enumerated() where present[index] == nil {
            let parentDir = file.destination.deletingLastPathComponent()
            try fm.createDirectory(at: parentDir, withIntermediateDirectories: true)
            // The folders made: check again that none on the way is a link.
            _ = try MirrorPaths.file(file.relativePath, under: mirrorLibrary.root)
            Self.removeStalePartials(of: file.destination)
            let partialURL = Self.partialURL(for: file.destination)

            // Stream source -> hidden .partial in chunks while hashing the source bytes and checking cancellation.
            let size = Int64((try? file.source.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
            let (sourceHash, bytesCopied) = try streamToPartial(clipId: clip.id, from: file.source, to: partialURL, totalBytes: size, events: events)
            partials.append((index, partialURL))
            try Task.checkCancellation()

            // If the record already carried an expected SHA-256, confirm the source matched it too.
            if let expected = file.expected, !expected.isEmpty, sourceHash != expected {
                throw FindGoodError.invalid("Source file for \(file.relativePath) did not match its expected SHA-256.")
            }
            // Optional test hook before read-back verification (e.g., to flip a byte in .partial).
            if let beforeVerifyPartial { try beforeVerifyPartial(partialURL) }
            try Task.checkCancellation()

            // Read back the full .partial file from the drive (written and read past the file cache) and compare its
            // SHA-256 with the source's.
            let copiedHash = try hasher(partialURL)
            guard copiedHash == sourceHash else {
                throw FindGoodError.invalid("Copied file for \(file.relativePath) failed SHA-256 verification (corrupted copy).")
            }
            hashes[index] = copiedHash
            copiedBytes += bytesCopied
        }
        try Task.checkCancellation()

        // Every file checked: only now move them into place, never over anything that appeared meanwhile (checked first
        // for all of them, then each move refuses a taken name itself).
        for item in partials where MirrorPaths.exists(files[item.index].destination) {
            throw FindGoodError.invalid("A file appeared at \(files[item.index].relativePath) while copying; refusing to overwrite it.")
        }
        while let item = partials.first {
            let destination = try MirrorPaths.file(files[item.index].relativePath, under: mirrorLibrary.root)
            guard renamex_np(item.partial.path, destination.path, UInt32(RENAME_EXCL)) == 0 else {
                let code = errno
                throw FindGoodError.invalid(code == EEXIST
                    ? "A file appeared at \(files[item.index].relativePath) while copying; refusing to overwrite it."
                    : "The copy of \(files[item.index].relativePath) couldn't be moved into place: \(String(cString: strerror(code))).")
            }
            partials.removeFirst()
        }
        let primaryHash = hashes[0] ?? ""

        // Sidecar and mirror state are written only AFTER the verified media files are in place.
        try finalizeMetadata(clip: clip, relativePath: relativePath, sha256: primaryHash, bytes: totalBytes,
                             memberHashes: memberHashes(files, hashes), libraryId: libraryId, deviceId: deviceId)

        events(.copied(clipId: clip.id, relativePath: relativePath, sha256: primaryHash, bytes: copiedBytes))
        return .copied(sha256: primaryHash, bytes: copiedBytes)
    }

    public enum EvictOutcome: Equatable, Sendable {
        case evicted(trashedURLs: [URL])
        case refused(reason: String)
    }

    /// Evicts one clip from the mirror using `FileManager.trashItem` ONLY after reading the file on the mirror in full and
    /// finding another location (not another mirror) that holds a verified original with that same SHA-256. The record's
    /// hash is never taken for what is on the mirror. A 360 recording's other members are each read too, and must be the
    /// files its receipt (or FindGood's own copy) proved. Every path is checked first (`MirrorPaths.file`): inside the
    /// mirror, no link on the way. Never calls `removeItem` on media.
    public func evict(
        clip: VaultClipRecord,
        libraryId: String = "",
        deviceId: String = "",
        events: @escaping @Sendable (Event) -> Void = { _ in }
    ) throws -> EvictOutcome {
        try Task.checkCancellation()
        func refuse(_ why: String) -> EvictOutcome {
            let reason = "Refused to evict \(clip.id): \(why)"
            events(.evictionRefused(clipId: clip.id, reason: reason))
            return .refused(reason: reason)
        }

        // Re-read the latest record if a fresh lookup was provided.
        let latest = try recordLookup?(clip.id) ?? clip
        let state = try stateStore.load(
            defaultLibraryId: libraryId,
            defaultLocationId: mirrorLocationId,
            defaultDeviceId: deviceId
        )
        let held = state.heldClips[clip.id]
        let root = mirrorLibrary.root

        // Safety rule 3 before anything is read: the only copy stays.
        if latest.onlyCopy || held?.onlyCopy == true {
            return refuse("this mirror holds the only verified copy.")
        }

        let relativePath = held?.relativePath
            ?? latest.locations.first(where: { $0.at == mirrorLocationId && $0.role == .original })?.path
            ?? latest.record.source.relativePath
        let mediaURL: URL
        do {
            mediaURL = try MirrorPaths.file(relativePath, under: root)
        } catch {
            return refuse(Self.words(error))
        }
        guard MirrorPaths.isRegularFile(mediaURL) else {
            return refuse("\(relativePath) isn't a file on this mirror, so there is nothing FindGood can check.")
        }

        // What is on the mirror, read in full now (past the file cache).
        let localHash = try hasher(mediaURL)
        try Task.checkCancellation()
        if let held, held.sha256 != localHash {
            return refuse("\(relativePath) has changed since FindGood copied and checked it.")
        }
        if let recordHash = latest.sha256, !recordHash.isEmpty, recordHash != localHash {
            return refuse("\(relativePath) on this mirror isn't this clip's bytes.")
        }
        // Another place holds those same bytes, verified: not this mirror, not another mirror (a cache, evicted in turn).
        let mirrors = Set(((try? mirrorLibrary.locations())?.locations ?? []).filter { $0.role == .mirror }.map(\.id))
        let anotherVerified = latest.locations.contains { loc in
            loc.at != mirrorLocationId && !mirrors.contains(loc.at) && loc.isVerifiedOriginal && loc.sha256 == localHash
        }
        guard anotherVerified else {
            return refuse("no other location holds a verified copy of the bytes on this mirror.")
        }

        // A 360 recording leaves whole, and only when every other member on the mirror is the file that was proved.
        var doomed: [(path: String, url: URL)] = [(relativePath, mediaURL)]
        for member in Self.otherMembers(of: latest, beside: relativePath) {
            let url: URL
            do {
                url = try MirrorPaths.file(member.path, under: root)
            } catch {
                return refuse(Self.words(error))
            }
            guard MirrorPaths.exists(url) else { continue }
            guard MirrorPaths.isRegularFile(url), let expected = member.sha256 ?? held?.memberHashes?[member.name] else {
                return refuse("FindGood has no proof for \(member.name), so the 360 recording stays whole.")
            }
            guard try hasher(url) == expected else {
                return refuse("\(member.name) on this mirror isn't the file that was proved, so the 360 recording stays whole.")
            }
            doomed.append((member.path, url))
        }
        let sidecarPath = relativePath + ".findgood.json"
        if let sidecar = try? MirrorPaths.file(sidecarPath, under: root), MirrorPaths.isRegularFile(sidecar) {
            doomed.append((sidecarPath, sidecar))
        }
        try Task.checkCancellation()

        // Checked again right before: still plain files, still inside the mirror.
        for item in doomed {
            guard (try? MirrorPaths.file(item.path, under: root)) == item.url, MirrorPaths.isRegularFile(item.url) else {
                return refuse("\(item.path) changed while FindGood was checking it.")
            }
        }
        var trashed: [URL] = []
        for item in doomed {
            if let gone = try trashFile(item.url) { trashed.append(gone) }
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

    /// A partial past this age is left over from a run that stopped (a copy in progress writes to its own every moment).
    static let stalePartialAge: TimeInterval = 6 * 3600

    /// A hidden name beside `destination` that only this copy uses: `.<name>.<UUID>.partial`.
    static func partialURL(for destination: URL) -> URL {
        destination.deletingLastPathComponent().appendingPathComponent(".\(destination.lastPathComponent).\(UUID().uuidString).partial")
    }

    /// Removes partials of `destination` that an earlier, interrupted run left (older than `stalePartialAge`). A partial
    /// another run is writing now is never touched.
    static func removeStalePartials(of destination: URL) {
        let folder = destination.deletingLastPathComponent()
        let prefix = ".\(destination.lastPathComponent)."
        let cutoff = Date().addingTimeInterval(-stalePartialAge)
        for name in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [] where name.hasPrefix(prefix) && name.hasSuffix(".partial") {
            let url = folder.appendingPathComponent(name)
            guard MirrorPaths.isRegularFile(url),
                  let modified = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date,
                  modified < cutoff else { continue }
            try? FileManager.default.removeItem(at: url)
        }
    }

    /// Plain words for an error.
    static func words(_ error: Error) -> String {
        (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
    }

    /// Each copied member's hash by its name (a 360 recording), kept with the held clip as proof for a later eviction.
    private func memberHashes(_ files: [BundleFile], _ hashes: [Int: String]) -> [String: String]? {
        guard files.count > 1 else { return nil }
        var byName: [String: String] = [:]
        for index in files.indices.dropFirst() { byName[files[index].destination.lastPathComponent] = hashes[index] }
        return byName
    }

    /// Copies `sourceURL` into a new partial (made here: never one that already exists, never through a link), both read
    /// and written past the file cache so the read-back that follows comes from the drive. A failed or cancelled copy
    /// removes its partial.
    private func streamToPartial(
        clipId: String,
        from sourceURL: URL,
        to partialURL: URL,
        totalBytes: Int64,
        events: @escaping @Sendable (Event) -> Void
    ) throws -> (sha256: String, bytesCopied: Int64) {
        let srcFD = open(sourceURL.path, O_RDONLY | O_CLOEXEC)
        guard srcFD >= 0 else {
            throw FindGoodError.unreadable(sourceURL.path)
        }
        defer { close(srcFD) }
        _ = fcntl(srcFD, F_NOCACHE, 1)

        let dstFD = open(partialURL.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o644)
        guard dstFD >= 0 else {
            throw FindGoodError.invalid("Could not create partial file \(partialURL.path): \(String(cString: strerror(errno)))")
        }
        var finished = false
        defer {
            close(dstFD)
            if !finished { unlink(partialURL.path) }
        }
        _ = fcntl(dstFD, F_NOCACHE, 1)

        var buffer = [UInt8](repeating: 0, count: chunkSize)
        var hasher = ContentHash.Running()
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

            buffer.withUnsafeBytes { raw in hasher.update(UnsafeRawBufferPointer(rebasing: raw[0..<readCount])) }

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

        let digest = hasher.hex
        finished = true
        return (digest, copied)
    }

    private func finalizeMetadata(
        clip: VaultClipRecord,
        relativePath: String,
        sha256: String,
        bytes: Int64,
        memberHashes: [String: String]?,
        libraryId: String,
        deviceId: String
    ) throws {
        var sidecarRecord = clip.record
        sidecarRecord.library = ClipRecord.LibraryCopy(
            relativePath: relativePath,
            copiedAt: sidecarRecord.library?.copiedAt ?? Date()
        )
        let sidecarURL = try MirrorPaths.file(relativePath + ".findgood.json", under: mirrorLibrary.root)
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
                onlyCopy: onlyCopy,
                memberHashes: memberHashes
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
