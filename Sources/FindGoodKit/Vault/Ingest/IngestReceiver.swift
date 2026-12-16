import Foundation
import Darwin

/// The home base's side of a trip upload (docs/VAULT.md, "Ingest and arrival receipts").
///
/// Chunks land in `<master>/.incoming/<batchId>/<uploadId>.part` at their offsets, each checked against its SHA-256
/// on arrival. `finish` reads the whole file back from the disk (`F_NOCACHE`), compares its SHA-256 with the
/// sender's, flushes it (`F_FULLFSYNC`) and only then moves it to its place under the master root with
/// `renamex_np(RENAME_EXCL)`: a name already taken gets " 2", nothing is ever overwritten. When every file of a batch
/// is filed, `arrival.json` and `ARRIVAL.txt` go in `<master>/<trip folder>/.findgood-arrivals/<batchId>/`.
///
/// It writes nowhere else, and deletes nothing: a copy that fails its check stays in staging. Stopping anywhere is
/// safe; the next call picks up from the state files in staging. Every folder it uses under the master is walked from
/// the master's real path first: a link (or a file) on the way is refused before anything is made or written.
///
/// An upload, and its batch, belong to whoever began them (`owner`: the token's id over HTTP, nil in this process):
/// anyone else is told there is no such upload, and can't add files to the batch.
///
/// The service's `UploadReceiving` (POST/PUT/GET `/v1/uploads…`) maps one to one onto `create`, `putChunk`,
/// `finish` and `status`; `UploadError.httpStatus` gives the status code for each failure.
public actor IngestReceiver {
    /// Emitted after a batch's receipt is written: its filed video files, so the base can queue indexing and
    /// transcripts.
    public struct Filed: Sendable, Equatable {
        public var batchId: String
        public var tripFolder: String
        /// Under the master root.
        public var videos: [String]
        public var receipt: ArrivalReceipt
    }

    public nonisolated let masterRoot: URL
    public nonisolated let libraryId: String
    public nonisolated let locationId: String
    private let onFiled: (@Sendable (Filed) -> Void)?
    private let now: @Sendable () -> Date
    /// The smallest piece taken (`minChunkSize`; tests send smaller).
    let smallestChunk: Int
    /// How full the master's drive is (`DiskSpace`): a file it has no room for, with the reserve kept free, is refused
    /// when it begins and at every piece (space can go while a trip is on its way).
    public nonisolated let space: DiskSpace

    private var uploads: [String: UploadState] = [:]
    private var batches: [String: BatchState] = [:]

    /// Largest chunk the base takes (the sender uses 64 MB).
    public static let maxChunkSize = 256 << 20
    /// Smallest chunk the base takes: a file is never more pieces than it can keep track of.
    public static let minChunkSize = 1 << 20
    /// The biggest single file taken: 4 TB.
    public static let maxFileBytes: Int64 = 1 << 42
    /// The most pieces one file may be (4 TB at 32 MB, 128 GB at 1 MB).
    public static let maxChunks = 1 << 17
    /// The most files one batch may say it has.
    public static let maxBatchFiles = 1_000_000
    static let videoExtensions: Set<String> = ["mov", "mp4", "m4v", "insv", "mxf", "mts", "m2ts", "avi", "mkv", "360", "braw", "crm", "r3d"]

    /// `masterRoot` is the folder destinations start from (the RAID's RawFootage).
    public init(masterRoot: URL, libraryId: String, locationId: String, space: DiskSpace = .system, now: @escaping @Sendable () -> Date = { Date() },
                onFiled: (@Sendable (Filed) -> Void)? = nil) {
        self.init(masterRoot: masterRoot, libraryId: libraryId, locationId: locationId, smallestChunk: Self.minChunkSize, space: space, now: now, onFiled: onFiled)
    }

    init(masterRoot: URL, libraryId: String, locationId: String, smallestChunk: Int, space: DiskSpace = .system,
         now: @escaping @Sendable () -> Date = { Date() }, onFiled: (@Sendable (Filed) -> Void)? = nil) {
        self.masterRoot = masterRoot.standardizedFileURL
        self.libraryId = libraryId; self.locationId = locationId; self.now = now; self.onFiled = onFiled
        self.smallestChunk = max(1, smallestChunk)
        self.space = space
    }

    // MARK: - State in staging

    struct UploadState: Codable, Equatable {
        var request: UploadCreateRequest
        /// One per chunk: its SHA-256 once it arrived and matched.
        var chunkHashes: [String?]
        var state: UploadStatus.State
        var problem: String?
        var filedPath: String?
        /// Set just before the move, so a stop in the middle can tell whether it happened.
        var filingTo: String?
        /// The SHA-256 the read-back copy matched.
        var verifiedSha256: String?
        /// Copies that failed their final check and were put aside (kept) when the file was started over.
        var setAside: Int = 0
        /// Who began it: the id of the token it came in with; nil when it was begun in this process.
        var owner: String?
        /// Being checked against the file already at this place (`UploadCreateRequest.alreadyFiledAt`) instead of sent.
        var proving: String?

        var chunkCount: Int { chunkHashes.count }
    }

    struct BatchState: Codable, Equatable {
        var batchId: String
        var tripFolder: String
        var fromDevice: String
        var batchFiles: Int
        /// By upload id.
        var files: [String: ArrivalReceipt.File]
        var receipt: ArrivalReceipt?
        /// Who began the batch (as `UploadState.owner`): only they can add files to it.
        var owner: String?
        /// Each recording's one number on the base (1: its own names; 2: " 2" on every file…), by the sender's bundle
        /// id. Chosen once, before the first of its files is filed, so all of them get the same one.
        var bundleSuffix: [String: Int]?
    }

    var incoming: URL { masterRoot.appendingPathComponent(".incoming", isDirectory: true) }
    func batchFolder(_ batchId: String) -> URL { incoming.appendingPathComponent(batchId, isDirectory: true) }
    func partURL(_ upload: UploadState) -> URL { batchFolder(upload.request.batchId).appendingPathComponent(upload.request.uploadId + ".part") }
    func stateURL(_ batchId: String, _ uploadId: String) -> URL { batchFolder(batchId).appendingPathComponent(uploadId + ".json") }
    func arrivalsFolder(tripFolder: String, batchId: String) -> URL {
        masterRoot.appendingPathComponent(tripFolder, isDirectory: true).appendingPathComponent(".findgood-arrivals", isDirectory: true)
            .appendingPathComponent(batchId, isDirectory: true)
    }

    // MARK: - The four calls

    /// `owner`: the token's id over HTTP; nil in this process.
    public func create(_ request: UploadCreateRequest, owner: String? = nil) throws -> UploadStatus {
        try Self.check(request, smallestChunk: smallestChunk)
        if var upload = try loadUpload(request.uploadId) {
            guard upload.owner == owner else { throw Self.notYours }
            guard upload.request.batchId == request.batchId else { throw UploadError.refused("That upload belongs to another batch.") }
            // Room for what is still to come (all of it when it starts over; the old copy is kept aside).
            if request.restart, upload.state != .filed, upload.state != .checking {
                try checkRoom(request.bytes)
            } else if upload.state == .receiving {
                try checkRoom(Self.bytesStillToCome(upload))
            }
            let sameFile = upload.request.bytes == request.bytes && upload.request.chunkSize == request.chunkSize
                && upload.request.destinationPath == request.destinationPath
            if request.restart, upload.state != .filed, upload.state != .checking {
                try setAside(&upload, keepingRequest: request)
            } else if !sameFile, upload.state != .filed {
                throw UploadError.refused("That upload was started for a different file. Start it over.")
            }
            try noteBatch(request, owner: owner)
            return try status(of: upload)
        }
        if let batch = try loadBatch(request.batchId), batch.owner != owner { throw Self.notYours }
        // Every folder this file will need, proved inside the master before anything is made: its own place, its
        // trip's receipt folder and staging.
        try checkFolders(Self.parent(of: request.destinationPath))
        try checkFolders(request.tripFolder)
        // Room on the master for the whole file, before anything is made. The copy is staged in `.incoming` on the same
        // drive and moved (renamed) into place, so it takes its size once. A file an earlier batch filed is read back
        // instead of sent; it is asked about at its pieces if that copy doesn't match.
        if request.alreadyFiledAt == nil || request.sha256 == nil { try checkRoom(request.bytes) }
        _ = try folder(".incoming/" + request.batchId)
        try noteBatch(request, owner: owner)
        // A recording's one number, chosen before any of its files is filed.
        let suffix = try recordingSuffix(for: request)
        var upload = UploadState(request: request, chunkHashes: Array(repeating: nil, count: Self.chunkCount(request)), state: .receiving)
        upload.owner = owner
        // Already filed by an earlier batch: read that copy back (off the actor) instead of taking the bytes again.
        if let hint = Self.usableProof(request, suffix: suffix), (try? checkFolders(Self.parent(of: hint))) != nil {
            upload.state = .checking
            upload.proving = hint
            upload.problem = "Checking the copy already on the base."
            try save(upload)
            startProof(of: upload, at: hint)
            return try status(of: upload)
        }
        try makePart(upload)
        try save(upload)
        return try status(of: upload)
    }

    private func makePart(_ upload: UploadState) throws {
        let part = partURL(upload)
        guard !FileManager.default.fileExists(atPath: part.path) else { return }
        let fd = open(part.path, O_WRONLY | O_CREAT | O_EXCL, 0o644)
        guard fd >= 0 else {
            throw UploadError.transient("The base couldn't make room for \(upload.request.sentPath) (\(String(cString: strerror(errno)))).")
        }
        close(fd)
    }

    // MARK: - A file the base already has

    /// The place `request` says an earlier batch filed it, when it may be used: the file's own name or a numbered one,
    /// in its own folder, with the number its recording is filed under (when it is one), and a SHA-256 to check it by.
    static func usableProof(_ request: UploadCreateRequest, suffix: Int?) -> String? {
        guard let hint = request.alreadyFiledAt, request.sha256 != nil, isSafeRelative(hint),
              let n = suffixNumber(hint, of: request.destinationPath) else { return nil }
        if let suffix, suffix != n { return nil }
        return hint
    }

    /// Reads the file at `hint` back in full, past the file cache, away from the actor; `proved` takes the answer.
    private func startProof(of upload: UploadState, at hint: String) {
        let url = masterRoot.appendingPathComponent(hint), root = Self.realPath(masterRoot)
        let bytes = upload.request.bytes, uploadId = upload.request.uploadId
        Task.detached(priority: .utility) { [weak self] in
            var readBack: String?
            var info = stat()
            if let root, let real = Self.realPath(url), real.hasPrefix(root + "/"),
               lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG, Int64(info.st_size) == bytes {
                readBack = try? ContentHash.digest(of: url).sha256
            }
            await self?.proved(uploadId, readBack: readBack)
        }
    }

    /// The copy already on the base matched: the upload is filed there, nothing sent. Otherwise it is taken as usual.
    private func proved(_ uploadId: String, readBack: String?) {
        guard var upload = uploads[uploadId], upload.state == .checking, let hint = upload.proving else { return }
        upload.proving = nil
        if let readBack, readBack == upload.request.sha256?.lowercased() {
            upload.verifiedSha256 = readBack
            upload.chunkHashes = upload.chunkHashes.map { _ in readBack }
            do { try markFiled(&upload, at: hint); return } catch {
                // Filed (saved first); the receipt is written again at the next finish.
                if upload.state == .filed { return }
            }
        }
        upload.state = .receiving
        upload.problem = nil
        do {
            try makePart(upload)
        } catch {
            upload.problem = (error as? LocalizedError)?.errorDescription
        }
        try? save(upload)
    }

    /// 1 when `path` is `wanted` itself, n when it is `wanted` numbered n (`IMG_1 2.MOV`), else nil.
    static func suffixNumber(_ path: String, of wanted: String) -> Int? {
        if path == wanted { return 1 }
        guard parent(of: path) == parent(of: wanted) else { return nil }
        let url = URL(fileURLWithPath: wanted), ext = url.pathExtension
        let stem = ext.isEmpty ? url.lastPathComponent : String(url.lastPathComponent.dropLast(ext.count + 1))
        let name = (path as NSString).lastPathComponent
        let head = stem + " ", tail = ext.isEmpty ? "" : "." + ext
        guard name.count > head.count + tail.count, name.hasPrefix(head), name.hasSuffix(tail) else { return nil }
        let middle = name.dropFirst(head.count).dropLast(tail.count)
        guard !middle.hasPrefix("0"), middle.utf8.allSatisfy({ (48...57).contains($0) }), let n = Int(middle), (2..<1000).contains(n) else { return nil }
        return n
    }

    /// `path` under the number `n` (1 is the name itself).
    static func named(_ path: String, _ n: Int) -> String { n <= 1 ? path : numbered(path, n) }

    // MARK: - A recording's one number

    /// The number `request`'s recording is filed under, chosen now if it hasn't been; nil for a file on its own.
    private func recordingSuffix(for request: UploadCreateRequest) throws -> Int? {
        guard let key = request.bundleId, let files = request.bundle, files.count > 1 else { return nil }
        guard var batch = try loadBatch(request.batchId) else { return nil }
        if let n = batch.bundleSuffix?[key] { return n }
        let n = try chooseSuffix(files)
        batch.bundleSuffix = (batch.bundleSuffix ?? [:]).merging([key: n]) { old, _ in old }
        try save(batch)
        return n
    }

    /// The smallest number under which every file of the recording is free on the master. When an earlier batch already
    /// filed some of them, under one number, and the rest are free under it too, that number (so they aren't filed twice).
    private func chooseSuffix(_ files: [UploadCreateRequest.BundleFile]) throws -> Int {
        let (root, parts, missingFrom) = try checkFolders(Self.parent(of: files[0].destinationPath))
        func free(_ relative: String) -> Bool {
            guard missingFrom == parts.count else { return true }
            var info = stat()
            return lstat(root.appendingPathComponent(relative).path, &info) != 0 && errno == ENOENT
        }
        let hinted = files.filter { $0.alreadyFiledAt != nil }
        let numbers = Set(hinted.map { file in file.alreadyFiledAt.flatMap { Self.suffixNumber($0, of: file.destinationPath) } ?? 0 })
        if numbers.count == 1, let k = numbers.first, k >= 1,
           files.filter({ $0.alreadyFiledAt == nil }).allSatisfy({ free(Self.named($0.destinationPath, k)) }) {
            return k
        }
        for n in 1..<1000 where files.allSatisfy({ free(Self.named($0.destinationPath, n)) }) { return n }
        throw UploadError.refused("Too many files are already called \(files[0].destinationPath).")
    }

    public func putChunk(uploadId: String, index: Int, data: Data, sha256: String, owner: String? = nil) throws -> UploadStatus {
        var upload = try owned(uploadId, by: owner)
        switch upload.state {
        case .filed, .checking: return try status(of: upload)
        case .mismatch: throw UploadError.refused("That file didn't match when it was checked. Start it over.")
        case .receiving: break
        }
        guard upload.chunkHashes.indices.contains(index) else { throw UploadError.refused("There is no piece \(index) of that file.") }
        let offset = Int64(index) * Int64(upload.request.chunkSize)
        let expected = Int(min(Int64(upload.request.chunkSize), max(0, upload.request.bytes - offset)))
        guard data.count == expected else {
            throw UploadError.chunkRejected("Piece \(index) arrived the wrong size (\(data.count) bytes, not \(expected)); send it again.")
        }
        try checkRoom(Self.bytesStillToCome(upload))
        guard IngestHash.sha256(data) == sha256.lowercased() else {
            throw UploadError.chunkRejected("Piece \(index) arrived damaged; send it again.")
        }
        try write(data, at: offset, to: partURL(upload))
        upload.chunkHashes[index] = sha256.lowercased()
        upload.problem = nil
        try save(upload)
        return try status(of: upload)
    }

    /// A chunk that arrived as a file (the home base's server spools each body to disk): its bytes are copied into the
    /// upload's copy at their place, hashed as they go, before this returns (the server deletes the file after).
    public func putChunk(uploadId: String, index: Int, file: URL, sha256: String, owner: String? = nil) throws -> UploadStatus {
        var upload = try owned(uploadId, by: owner)
        switch upload.state {
        case .filed, .checking: return try status(of: upload)
        case .mismatch: throw UploadError.refused("That file didn't match when it was checked. Start it over.")
        case .receiving: break
        }
        guard upload.chunkHashes.indices.contains(index) else { throw UploadError.refused("There is no piece \(index) of that file.") }
        let offset = Int64(index) * Int64(upload.request.chunkSize)
        let expected = min(Int64(upload.request.chunkSize), max(0, upload.request.bytes - offset))
        let size = (try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? NSNumber)?.int64Value ?? -1
        guard size == expected else {
            throw UploadError.chunkRejected("Piece \(index) arrived the wrong size (\(size) bytes, not \(expected)); send it again.")
        }
        try checkRoom(Self.bytesStillToCome(upload))
        guard let input = FileHandle(forReadingAtPath: file.path) else { throw UploadError.transient("The base couldn't read the piece it was sent.") }
        defer { try? input.close() }
        var hasher = ContentHash.Running()
        var done: Int64 = 0
        while done < expected {
            guard let piece = try input.read(upToCount: Int(min(Int64(ContentHash.readSize), expected - done))), !piece.isEmpty else { break }
            hasher.update(piece)
            try write(piece, at: offset + done, to: partURL(upload))
            done += Int64(piece.count)
        }
        guard done == expected, hasher.hex == sha256.lowercased() else {
            throw UploadError.chunkRejected("Piece \(index) arrived damaged; send it again.")
        }
        upload.chunkHashes[index] = sha256.lowercased()
        upload.problem = nil
        try save(upload)
        return try status(of: upload)
    }

    public func finish(uploadId: String, _ request: UploadFinishRequest, owner: String? = nil) async throws -> UploadStatus {
        var upload = try owned(uploadId, by: owner)
        if let files = request.batchFiles {
            guard (1...Self.maxBatchFiles).contains(files) else { throw UploadError.refused("A batch has at least one file.") }
            if var batch = try loadBatch(upload.request.batchId), batch.batchFiles != files {
                batch.batchFiles = files
                try save(batch)
                try writeReceiptIfComplete(upload.request.batchId)
            }
        }
        if upload.state == .filed {
            // Its receipt, if writing it didn't work last time.
            try writeReceiptIfComplete(upload.request.batchId)
            return try status(of: upload)
        }
        if upload.state == .checking { return try status(of: upload) }
        // The base stopped in the middle of moving this file into place: whatever is there now counts only once it is
        // read back in full and matches.
        if upload.state == .receiving, upload.filingTo != nil, !Self.exists(partURL(upload)) {
            return try await confirmMove(&upload)
        }
        let missing = upload.chunkHashes.indices.filter { upload.chunkHashes[$0] == nil }
        if !missing.isEmpty {
            upload.state = .receiving
            upload.problem = missing.count == 1 ? "Still waiting for 1 piece." : "Still waiting for \(missing.count) pieces."
            try save(upload)
            return try status(of: upload)
        }
        upload.state = .checking
        upload.problem = nil
        try save(upload)

        // Flush, then read the whole file back from the disk. Off the actor: other uploads keep going meanwhile.
        let part = partURL(upload), chunkSize = upload.request.chunkSize, bytes = upload.request.bytes
        let readBack: (size: Int64, whole: String, chunks: [String])
        do {
            readBack = try await Task.detached(priority: .utility) {
                try Self.fullSync(part)
                let size = (try FileManager.default.attributesOfItem(atPath: part.path)[.size] as? NSNumber)?.int64Value ?? -1
                let hashes = try IngestHash.readBack(part, chunkSize: chunkSize)
                return (size, hashes.whole, hashes.chunks)
            }.value
        } catch {
            upload.state = .receiving
            upload.problem = "The base couldn't read the file back to check it. It will try again."
            try save(upload)
            throw UploadError.transient(upload.problem!)
        }
        let expectedChunks = upload.chunkHashes.compactMap { $0 }
        if readBack.size != bytes || readBack.chunks.count != expectedChunks.count {
            upload.state = .mismatch
            upload.problem = "The copy on the base is the wrong size (\(readBack.size) bytes, not \(bytes)). It wasn't filed; it stays in .incoming/\(upload.request.batchId)."
            try save(upload)
            return try status(of: upload)
        }
        let bad = readBack.chunks.indices.filter { readBack.chunks[$0] != expectedChunks[$0] }
        if !bad.isEmpty {
            for index in bad { upload.chunkHashes[index] = nil }
            upload.state = .receiving
            upload.problem = bad.count == 1 ? "1 piece didn't read back right; it will be sent again."
                : "\(bad.count) pieces didn't read back right; they will be sent again."
            try save(upload)
            return try status(of: upload)
        }
        guard readBack.whole == request.sha256.lowercased() else {
            upload.state = .mismatch
            upload.problem = "The copy on the base doesn't match the file on the trip drive (the drive's file may have changed while it was sent). It wasn't filed; it stays in .incoming/\(upload.request.batchId)."
            try save(upload)
            return try status(of: upload)
        }
        upload.verifiedSha256 = readBack.whole
        do { try file(&upload) } catch {
            // Not moved: the checked copy waits in staging and the next finish tries again.
            if upload.state != .filed {
                upload.state = .receiving
                upload.filingTo = nil
                upload.problem = (error as? LocalizedError)?.errorDescription
                try? save(upload)
            }
            throw error
        }
        return try status(of: upload)
    }

    public func status(uploadId: String, owner: String? = nil) throws -> UploadStatus {
        try status(of: try owned(uploadId, by: owner))
    }

    /// What anyone but an upload's owner is told: the same as for an upload that isn't there.
    static var unknown: UploadError { .notFound("The base doesn't know that upload.") }
    /// Beginning (or starting over) an upload or batch someone else began.
    static var notYours: UploadError {
        .notYours("That file was begun from another device (or before this Mac was paired again), so it can't be carried on from here.")
    }

    /// Refuses (`noSpace`, 507) when `bytes` more wouldn't fit on the master's drive with the reserve kept free.
    private func checkRoom(_ bytes: Int64) throws {
        if let short = space.shortfall(bytes, at: masterRoot) { throw UploadError.noSpace(short.words) }
    }

    /// The bytes of the pieces the base hasn't got yet: what the staged copy still grows by.
    static func bytesStillToCome(_ upload: UploadState) -> Int64 {
        let size = Int64(upload.request.chunkSize), bytes = upload.request.bytes
        return upload.chunkHashes.indices.reduce(Int64(0)) { total, index in
            guard upload.chunkHashes[index] == nil else { return total }
            return total + min(size, max(0, bytes - Int64(index) * size))
        }
    }

    private func owned(_ uploadId: String, by owner: String?) throws -> UploadState {
        guard let upload = try loadUpload(uploadId), upload.owner == owner else { throw Self.unknown }
        return upload
    }

    // MARK: - Filing

    /// Moves a checked copy to its place under the master. Never over anything: a taken name gets " 2", " 3"… A file of
    /// a recording goes under its recording's one number instead (`fileInRecording`).
    private func file(_ upload: inout UploadState) throws {
        let part = partURL(upload)
        try Self.fullSync(part)
        let wanted = upload.request.destinationPath
        var candidate = wanted, attempt = 1
        // Its folder, walked from the master and made only once every folder already there is proved inside.
        let parent = try folder(Self.parent(of: wanted))
        if let key = upload.request.bundleId, let files = upload.request.bundle, files.count > 1 {
            try fileInRecording(&upload, part: part, parent: parent, key: key, files: files)
            return
        }
        while true {
            let target = parent.appendingPathComponent((candidate as NSString).lastPathComponent)
            upload.filingTo = candidate
            try save(upload)
            if renamex_np(part.path, target.path, UInt32(RENAME_EXCL)) == 0 {
                try? Self.fullSync(parent)
                break
            }
            let code = errno
            upload.filingTo = nil
            try save(upload)
            guard code == EEXIST else {
                throw UploadError.transient("The base couldn't file \(wanted) (\(String(cString: strerror(code)))).")
            }
            attempt += 1
            guard attempt < 1000 else { throw UploadError.refused("Too many files are already called \(wanted).") }
            candidate = Self.numbered(wanted, attempt)
        }
        try markFiled(&upload, at: candidate)
    }

    /// Files one file of a recording under the recording's number, so every file of it shares one name pattern. A name
    /// taken since the number was chosen: while nothing of the recording is filed under it yet, a new number is chosen
    /// for all of it; once something is, this file is refused rather than filed apart (nothing is overwritten, and the
    /// checked copy waits in staging).
    private func fileInRecording(_ upload: inout UploadState, part: URL, parent: URL, key: String, files: [UploadCreateRequest.BundleFile]) throws {
        let wanted = upload.request.destinationPath
        for _ in 0..<4 {
            guard var batch = try loadBatch(upload.request.batchId) else { throw UploadError.transient("The base lost its notes on this batch.") }
            let n: Int
            if let fixed = batch.bundleSuffix?[key] {
                n = fixed
            } else {
                n = try chooseSuffix(files)
                batch.bundleSuffix = (batch.bundleSuffix ?? [:]).merging([key: n]) { old, _ in old }
                try save(batch)
            }
            let candidate = Self.named(wanted, n)
            let target = parent.appendingPathComponent((candidate as NSString).lastPathComponent)
            upload.filingTo = candidate
            try save(upload)
            if renamex_np(part.path, target.path, UInt32(RENAME_EXCL)) == 0 {
                try? Self.fullSync(parent)
                try markFiled(&upload, at: candidate)
                return
            }
            let code = errno
            upload.filingTo = nil
            try save(upload)
            guard code == EEXIST else {
                throw UploadError.transient("The base couldn't file \(wanted) (\(String(cString: strerror(code)))).")
            }
            let names = Set(files.map { Self.named($0.destinationPath, n) })
            guard !batch.files.values.contains(where: { names.contains($0.filedPath) }) else {
                throw UploadError.refused("\((wanted as NSString).lastPathComponent) can't be filed beside the rest of its recording: \(candidate) was taken on the base meanwhile. Nothing was overwritten; the checked copy waits in .incoming/\(upload.request.batchId).")
            }
            batch.bundleSuffix?[key] = nil
            try save(batch)
        }
        throw UploadError.transient("The base couldn't settle one name for \(wanted)'s recording; it will try again.")
    }

    private func markFiled(_ upload: inout UploadState, at path: String) throws {
        upload.state = .filed
        upload.filedPath = path
        upload.filingTo = nil
        upload.problem = nil
        try save(upload)
        guard var batch = try loadBatch(upload.request.batchId) else { return }
        batch.files[upload.request.uploadId] = .init(sentPath: upload.request.sentPath, filedPath: path, bytes: upload.request.bytes,
                                                     sha256: upload.verifiedSha256 ?? upload.request.sha256 ?? "")
        try save(batch)
        try writeReceiptIfComplete(batch.batchId)
    }

    /// `IMG_1.MOV` → `IMG_1 2.MOV`; `README` → `README 2`.
    static func numbered(_ path: String, _ n: Int) -> String {
        let url = URL(fileURLWithPath: path)
        let ext = url.pathExtension
        let stem = ext.isEmpty ? url.lastPathComponent : String(url.lastPathComponent.dropLast(ext.count + 1))
        let name = ext.isEmpty ? "\(stem) \(n)" : "\(stem) \(n).\(ext)"
        let folder = (path as NSString).deletingLastPathComponent
        return folder.isEmpty ? name : folder + "/" + name
    }

    // MARK: - Receipts

    private func writeReceiptIfComplete(_ batchId: String) throws {
        guard var batch = try loadBatch(batchId), batch.files.count >= batch.batchFiles, !batch.files.isEmpty else { return }
        let files = batch.files.values.sorted { $0.sentPath < $1.sentPath }
        if let old = batch.receipt, old.files == files { return }
        let receipt = ArrivalReceipt(batchId: batchId, libraryId: libraryId, locationId: locationId, fromDevice: batch.fromDevice,
                                     files: files, verifiedAt: now())
        let folder = try folder(batch.tripFolder + "/.findgood-arrivals/" + batchId)
        try Self.writeAtomically(try IngestWire.encoder.encode(receipt), to: folder.appendingPathComponent("arrival.json"))
        try Self.writeAtomically(Data(Self.plainReceipt(receipt).utf8), to: folder.appendingPathComponent("ARRIVAL.txt"))
        batch.receipt = receipt
        try save(batch)
        let videos = files.map(\.filedPath).filter { Self.videoExtensions.contains(($0 as NSString).pathExtension.lowercased()) }
        onFiled?(Filed(batchId: batchId, tripFolder: batch.tripFolder, videos: videos, receipt: receipt))
    }

    /// `ARRIVAL.txt`: the receipt in plain words, for a person looking in Finder.
    static func plainReceipt(_ receipt: ArrivalReceipt) -> String {
        let total = receipt.files.reduce(Int64(0)) { $0 + $1.bytes }
        let when = DateFormatter.localizedString(from: receipt.verifiedAt, dateStyle: .medium, timeStyle: .short)
        var lines = [
            "FindGood arrival receipt",
            "",
            "\(receipt.files.count) \(receipt.files.count == 1 ? "file" : "files"), \(ByteCountFormatter.string(fromByteCount: total, countStyle: .file)), from \(receipt.fromDevice).",
            "Every file was read back in full on \(when) and matched the SHA-256 worked out on the trip drive.",
            "It is safe to clear these files from the trip drive.",
            "",
            "Batch \(receipt.batchId) · library \(receipt.libraryId) · location \(receipt.locationId)",
            ""
        ]
        for file in receipt.files {
            lines.append(file.sentPath)
            lines.append("  \(ByteCountFormatter.string(fromByteCount: file.bytes, countStyle: .file)) (\(file.bytes) bytes)")
            lines.append("  filed at \(file.filedPath)")
            lines.append("  SHA-256 \(file.sha256)")
            lines.append("")
        }
        return lines.joined(separator: "\n")
    }

    // MARK: - Loading, saving, picking up after a stop

    private func loadUpload(_ uploadId: String) throws -> UploadState? {
        if let upload = uploads[uploadId] { return upload }
        guard Self.isSafeId(uploadId) else { throw UploadError.refused("That isn't an upload id.") }
        guard Self.isRealFolder(incoming), let batches = try? FileManager.default.contentsOfDirectory(atPath: incoming.path) else { return nil }
        for batchId in batches where Self.isSafeId(batchId) {
            let url = stateURL(batchId, uploadId)
            guard let data = try? Data(contentsOf: url) else { continue }
            guard var upload = try? IngestWire.decoder.decode(UploadState.self, from: data) else {
                throw UploadError.transient("The base couldn't read its notes on that upload.")
            }
            try recover(&upload)
            uploads[uploadId] = upload
            return upload
        }
        return nil
    }

    /// After a stop: a check that was running runs again. A move that was under way and never happened (the copy is
    /// still in staging) is forgotten; one that may have happened is left for `finish`, which reads the file at its
    /// place back in full before it counts (its size proves nothing).
    private func recover(_ upload: inout UploadState) throws {
        // A check of a copy already on the base was cut off: the file is sent as usual instead.
        if upload.proving != nil {
            upload.proving = nil
            upload.problem = nil
            upload.chunkHashes = upload.chunkHashes.map { _ in nil }
            if upload.state == .checking { upload.state = .receiving }
            try makePart(upload)
        }
        if upload.state == .checking { upload.state = .receiving }
        if upload.filingTo != nil, upload.state == .receiving, Self.exists(partURL(upload)) {
            upload.filingTo = nil
        }
        try save(upload)
    }

    /// The copy left staging while it was being filed, and the base stopped before it noted where it went. It counts as
    /// filed only when the file at that place is a plain file inside the master, the right size, and reads back (past
    /// the file cache) with the SHA-256 the copy was checked against. Otherwise it is left as it is, and the upload is a
    /// mismatch: starting it over sends the file again, and it is filed beside (never over) whatever is there.
    private func confirmMove(_ upload: inout UploadState) async throws -> UploadStatus {
        guard let target = upload.filingTo else { return try status(of: upload) }
        upload.state = .checking
        upload.problem = nil
        try save(upload)
        let url = masterRoot.appendingPathComponent(target)
        let inside = (try? checkFolders(Self.parent(of: target))) != nil
        let bytes = upload.request.bytes
        var readBack: String?
        if inside {
            readBack = try? await Task.detached(priority: .utility) { () -> String? in
                var info = stat()
                guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG, Int64(info.st_size) == bytes else { return nil }
                return try ContentHash.digest(of: url).sha256
            }.value
        }
        if let expected = upload.verifiedSha256, let readBack, readBack == expected {
            try markFiled(&upload, at: target)
            return try status(of: upload)
        }
        upload.state = .mismatch
        upload.filingTo = nil
        upload.problem = "The base stopped while it was filing \(upload.request.sentPath), and the file at \(target) isn't the copy it checked. Nothing was changed there; send this file again."
        try save(upload)
        return try status(of: upload)
    }

    private func loadBatch(_ batchId: String) throws -> BatchState? {
        if let batch = batches[batchId] { return batch }
        let url = batchFolder(batchId).appendingPathComponent("batch.json")
        guard let data = try? Data(contentsOf: url) else { return nil }
        let batch = try IngestWire.decoder.decode(BatchState.self, from: data)
        batches[batchId] = batch
        return batch
    }

    private func noteBatch(_ request: UploadCreateRequest, owner: String?) throws {
        guard var batch = try loadBatch(request.batchId) else {
            try save(BatchState(batchId: request.batchId, tripFolder: request.tripFolder, fromDevice: request.fromDevice,
                                batchFiles: request.batchFiles, files: [:], receipt: nil, owner: owner))
            return
        }
        guard batch.owner == owner else { throw Self.notYours }
        guard batch.batchFiles != request.batchFiles else { return }
        batch.batchFiles = request.batchFiles
        try save(batch)
        try writeReceiptIfComplete(request.batchId)
    }

    private func setAside(_ upload: inout UploadState, keepingRequest request: UploadCreateRequest) throws {
        let part = partURL(upload)
        upload.setAside += 1
        let kept = batchFolder(upload.request.batchId).appendingPathComponent("\(upload.request.uploadId).set-aside-\(upload.setAside).part")
        if FileManager.default.fileExists(atPath: part.path) {
            guard renamex_np(part.path, kept.path, UInt32(RENAME_EXCL)) == 0 else {
                throw UploadError.transient("The base couldn't put the old copy aside (\(String(cString: strerror(errno)))).")
            }
        }
        let fd = open(part.path, O_WRONLY | O_CREAT | O_EXCL, 0o644)
        guard fd >= 0 else { throw UploadError.transient("The base couldn't start \(request.sentPath) over.") }
        close(fd)
        var fresh = request
        fresh.restart = false
        upload.request = fresh
        upload.chunkHashes = Array(repeating: nil, count: Self.chunkCount(fresh))
        upload.state = .receiving
        upload.problem = nil
        upload.verifiedSha256 = nil
        upload.filingTo = nil
        try save(upload)
    }

    private func save(_ upload: UploadState) throws {
        uploads[upload.request.uploadId] = upload
        try Self.writeAtomically(try IngestWire.encoder.encode(upload), to: stateURL(upload.request.batchId, upload.request.uploadId))
    }

    private func save(_ batch: BatchState) throws {
        batches[batch.batchId] = batch
        try Self.writeAtomically(try IngestWire.encoder.encode(batch), to: batchFolder(batch.batchId).appendingPathComponent("batch.json"))
    }

    private func status(of upload: UploadState) throws -> UploadStatus {
        let received = upload.chunkHashes.indices.filter { upload.chunkHashes[$0] != nil }
        let missing = upload.chunkHashes.indices.filter { upload.chunkHashes[$0] == nil }
        let receipt = upload.state == .filed ? try loadBatch(upload.request.batchId)?.receipt : nil
        return UploadStatus(uploadId: upload.request.uploadId, batchId: upload.request.batchId, state: upload.state,
                            chunkCount: upload.chunkCount, chunksReceived: received, missingChunks: missing,
                            filedPath: upload.filedPath, sha256: upload.verifiedSha256, problem: upload.problem, receipt: receipt)
    }

    // MARK: - Rules and file helpers

    /// Pieces in a file of `bytes` (an empty file is one empty piece). `chunkSize` must be more than 0; never overflows.
    static func chunkCount(bytes: Int64, chunkSize: Int) -> Int64 {
        guard bytes > 0 else { return 1 }
        let size = Int64(max(1, chunkSize))
        return bytes / size + (bytes % size == 0 ? 0 : 1)
    }

    static func chunkCount(_ request: UploadCreateRequest) -> Int {
        Int(chunkCount(bytes: request.bytes, chunkSize: request.chunkSize))
    }

    static func check(_ request: UploadCreateRequest, smallestChunk: Int = minChunkSize) throws {
        guard isSafeId(request.uploadId), isSafeId(request.batchId) else { throw UploadError.refused("That isn't an upload or batch id.") }
        guard isSafeRelative(request.destinationPath) else { throw UploadError.refused("\(request.destinationPath) isn't a place in the master folder.") }
        guard isSafeRelative(request.tripFolder) else { throw UploadError.refused("\(request.tripFolder) isn't a trip folder.") }
        guard request.chunkSize >= smallestChunk, request.chunkSize <= maxChunkSize else {
            throw UploadError.refused("Pieces must be 1 MB to 256 MB; this upload's are \(request.chunkSize) bytes.")
        }
        guard request.bytes >= 0, request.bytes <= maxFileBytes else { throw UploadError.refused("That file's size doesn't add up (\(request.bytes) bytes).") }
        guard chunkCount(bytes: request.bytes, chunkSize: request.chunkSize) <= Int64(maxChunks) else {
            throw UploadError.refused("That file would be too many pieces; send it in bigger ones.")
        }
        guard request.batchFiles > 0, request.batchFiles <= maxBatchFiles else { throw UploadError.refused("A batch needs at least one file.") }
        guard request.sha256.map(isHex) ?? true else { throw UploadError.refused("That file's SHA-256 isn't 64 hex characters.") }
        guard !request.sentPath.isEmpty, request.sentPath.count <= 1024, !request.sentPath.contains("\0"),
              request.fromDevice.count <= 200 else { throw UploadError.refused("That file's name or device is too long.") }
        if let files = request.bundle {
            let folder = parent(of: request.destinationPath)
            guard let key = request.bundleId, !key.isEmpty, key.count <= 1024, !key.contains("\0"), (1...256).contains(files.count),
                  files.allSatisfy({ isSafeRelative($0.destinationPath) && parent(of: $0.destinationPath) == folder }),
                  files.contains(where: { $0.destinationPath == request.destinationPath }),
                  Set(files.map(\.destinationPath)).count == files.count else {
                throw UploadError.refused("That file's recording doesn't add up: its files must sit in one folder beside it.")
            }
        }
    }

    static func isHex(_ text: String) -> Bool {
        text.count == 64 && text.allSatisfy { $0.isHexDigit && $0.isASCII }
    }

    /// The folder part of a path under the master (`""` for one at the top).
    static func parent(of path: String) -> String { (path as NSString).deletingLastPathComponent }

    /// Lowercase letters, digits, `_` and `-`: safe as a file name.
    static func isSafeId(_ id: String) -> Bool {
        !id.isEmpty && id.count <= 80 && id.allSatisfy { ("a"..."z").contains($0) || ("0"..."9").contains($0) || $0 == "_" || $0 == "-" }
    }

    /// Below a root, without `..`, without hidden parts (so never into `.incoming`, `.findgood` or a receipt folder).
    static func isSafeRelative(_ path: String) -> Bool {
        guard !path.isEmpty, path.count <= 1024, !path.hasPrefix("/"), !path.contains("\0") else { return false }
        return path.split(separator: "/", omittingEmptySubsequences: false).allSatisfy { !$0.isEmpty && !$0.hasPrefix(".") }
    }

    static func isInside(_ folder: URL, _ root: URL) -> Bool {
        guard let folder = realPath(folder), let root = realPath(root) else { return false }
        return folder == root || folder.hasPrefix(root + "/")
    }

    /// Every link on the way resolved (`realpath`); nil when it isn't there.
    static func realPath(_ url: URL) -> String? {
        guard let resolved = Darwin.realpath(url.path, nil) else { return nil }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    /// Something is at `url` itself (a link counts, whether or not it leads anywhere).
    static func exists(_ url: URL) -> Bool {
        var info = stat()
        return lstat(url.path, &info) == 0
    }

    /// A folder, not a link to one.
    static func isRealFolder(_ url: URL) -> Bool {
        var info = stat()
        return lstat(url.path, &info) == 0 && info.st_mode & S_IFMT == S_IFDIR
    }

    // MARK: - Folders under the master

    /// Walks `relative`'s folders down from the master's real path, without making anything: each one already there
    /// must be a real folder (not a link, not a file). Returns the master's real path and the folders, and the index of
    /// the first one that isn't there yet (`parts.count` when all are).
    @discardableResult
    func checkFolders(_ relative: String) throws -> (root: URL, parts: [String], missingFrom: Int) {
        guard let rootPath = Self.realPath(masterRoot), Self.isRealFolder(URL(fileURLWithPath: rootPath)) else {
            throw UploadError.transient("The master folder \(masterRoot.path) isn't there. Is the drive connected?")
        }
        let root = URL(fileURLWithPath: rootPath, isDirectory: true)
        let parts = relative.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        guard parts.allSatisfy({ $0 != "." && $0 != ".." && !$0.contains("\0") }) else {
            throw UploadError.refused("\(relative) leads outside the master folder.")
        }
        var url = root
        for (index, part) in parts.enumerated() {
            url = url.appendingPathComponent(part, isDirectory: true)
            var info = stat()
            if lstat(url.path, &info) != 0 {
                guard errno == ENOENT else {
                    throw UploadError.transient("The base couldn't look at \(relative) (\(String(cString: strerror(errno)))).")
                }
                return (root, parts, index)
            }
            guard info.st_mode & S_IFMT == S_IFDIR else {
                let what = info.st_mode & S_IFMT == S_IFLNK ? "a link" : "a file"
                throw UploadError.refused("\(relative) leads outside the master folder (\(parts[0...index].joined(separator: "/")) is \(what)).")
            }
        }
        return (root, parts, parts.count)
    }

    /// `relative`'s folder under the master, made if need be. Nothing is made until every folder already there is
    /// proved to be a real folder inside the master; each new one is made inside one that was. The answer is under the
    /// master's real path.
    func folder(_ relative: String) throws -> URL {
        let (root, parts, missingFrom) = try checkFolders(relative)
        var url = root
        for (index, part) in parts.enumerated() {
            url = url.appendingPathComponent(part, isDirectory: true)
            guard index >= missingFrom else { continue }
            if mkdir(url.path, 0o755) != 0 {
                let code = errno
                // Made meanwhile: it still has to be a real folder.
                guard code == EEXIST, Self.isRealFolder(url) else {
                    if code == EEXIST { throw UploadError.refused("\(relative) leads outside the master folder.") }
                    throw UploadError.transient("The base couldn't make the folder \(relative) (\(String(cString: strerror(code)))).")
                }
            }
        }
        guard Self.isInside(url, root) else { throw UploadError.refused("\(relative) leads outside the master folder.") }
        return url
    }

    private func write(_ data: Data, at offset: Int64, to url: URL) throws {
        let fd = open(url.path, O_WRONLY | O_NOFOLLOW)
        guard fd >= 0 else { throw UploadError.transient("The base couldn't open its copy (\(String(cString: strerror(errno)))).") }
        defer { close(fd) }
        var written = 0
        try data.withUnsafeBytes { raw in
            while written < raw.count {
                let n = pwrite(fd, raw.baseAddress! + written, raw.count - written, off_t(offset) + off_t(written))
                guard n > 0 else { throw UploadError.transient("The base couldn't write the piece (\(String(cString: strerror(errno)))).") }
                written += n
            }
        }
    }

    /// Asks the drive itself to put the bytes down (`F_FULLFSYNC`), not just the OS.
    static func fullSync(_ url: URL) throws {
        let fd = open(url.path, O_RDONLY)
        guard fd >= 0 else { throw FindGoodError.unreadable(url.path) }
        defer { close(fd) }
        if fcntl(fd, F_FULLFSYNC) != 0 { _ = fsync(fd) }
    }

    /// Written beside itself and renamed into place: never a half-written file, and nothing outside its folder
    /// (Foundation's `.atomic` may use a temporary folder at the top of the volume).
    static func writeAtomically(_ data: Data, to url: URL) throws {
        let temp = url.deletingLastPathComponent().appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString).tmp")
        try data.write(to: temp)
        try fullSync(temp)
        guard rename(temp.path, url.path) == 0 else {
            throw UploadError.transient("The base couldn't save \(url.lastPathComponent) (\(String(cString: strerror(errno)))).")
        }
    }
}

// MARK: - The home base's `/v1/uploads…`

extension IngestReceiver: UploadReceiving {
    // Each upload belongs to the token that began it (`token.id`); any other token, admin too, is told it isn't there.

    public func start(_ request: UploadCreateRequest, from token: VaultTokens.Token) async throws -> UploadStatus {
        try Self.answer { try create(request, owner: token.id) }
    }

    public func receiveChunk(upload: String, index: Int, file: URL, sha256: String, from token: VaultTokens.Token) async throws -> UploadStatus {
        try Self.answer { try putChunk(uploadId: upload, index: index, file: file, sha256: sha256, owner: token.id) }
    }

    public func finish(upload: String, _ request: UploadFinishRequest, from token: VaultTokens.Token) async throws -> UploadStatus {
        do { return try await finish(uploadId: upload, request, owner: token.id) } catch { throw Self.vaultError(error) }
    }

    public func status(upload: String, from token: VaultTokens.Token) async throws -> UploadStatus {
        try Self.answer { try status(uploadId: upload, owner: token.id) }
    }

    private static func answer(_ body: () throws -> UploadStatus) throws -> UploadStatus {
        do { return try body() } catch { throw vaultError(error) }
    }

    /// The base's error for an upload problem: its status and plain words.
    static func vaultError(_ error: Error) -> Error {
        guard let upload = error as? UploadError else { return error }
        let code = switch upload {
        case .refused: "refused"
        case .notFound: "not_found"
        case .chunkRejected: "unprocessable"
        case .transient: "unavailable"
        case .notYours: "not_yours"
        case .noSpace: "insufficient_storage"
        }
        return VaultError(status: upload.httpStatus, code: code, message: upload.errorDescription ?? "That didn't work.")
    }
}
