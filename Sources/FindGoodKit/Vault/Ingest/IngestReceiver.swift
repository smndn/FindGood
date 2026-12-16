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
/// safe; the next call picks up from the state files in staging.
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

    private var uploads: [String: UploadState] = [:]
    private var batches: [String: BatchState] = [:]

    /// Largest chunk the base takes (the sender uses 64 MB).
    public static let maxChunkSize = 256 << 20
    static let videoExtensions: Set<String> = ["mov", "mp4", "m4v", "insv", "mxf", "mts", "m2ts", "avi", "mkv", "360", "braw", "crm", "r3d"]

    /// `masterRoot` is the folder destinations start from (the RAID's RawFootage).
    public init(masterRoot: URL, libraryId: String, locationId: String, now: @escaping @Sendable () -> Date = { Date() },
                onFiled: (@Sendable (Filed) -> Void)? = nil) {
        self.masterRoot = masterRoot.standardizedFileURL
        self.libraryId = libraryId; self.locationId = locationId; self.now = now; self.onFiled = onFiled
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

    public func create(_ request: UploadCreateRequest) throws -> UploadStatus {
        try Self.check(request)
        if var upload = try loadUpload(request.uploadId) {
            guard upload.request.batchId == request.batchId else { throw UploadError.refused("That upload belongs to another batch.") }
            let sameFile = upload.request.bytes == request.bytes && upload.request.chunkSize == request.chunkSize
                && upload.request.destinationPath == request.destinationPath
            if request.restart, upload.state != .filed, upload.state != .checking {
                try setAside(&upload, keepingRequest: request)
            } else if !sameFile, upload.state != .filed {
                throw UploadError.refused("That upload was started for a different file. Start it over.")
            }
            try noteBatch(request)
            return try status(of: upload)
        }
        try FileManager.default.createDirectory(at: batchFolder(request.batchId), withIntermediateDirectories: true)
        let upload = UploadState(request: request, chunkHashes: Array(repeating: nil, count: Self.chunkCount(request)), state: .receiving)
        let part = partURL(upload)
        if !FileManager.default.fileExists(atPath: part.path) {
            let fd = open(part.path, O_WRONLY | O_CREAT | O_EXCL, 0o644)
            guard fd >= 0 else { throw UploadError.transient("The base couldn't make room for \(request.sentPath) (\(String(cString: strerror(errno)))).") }
            close(fd)
        }
        try save(upload)
        try noteBatch(request)
        return try status(of: upload)
    }

    public func putChunk(uploadId: String, index: Int, data: Data, sha256: String) throws -> UploadStatus {
        guard var upload = try loadUpload(uploadId) else { throw UploadError.notFound("The base doesn't know that upload.") }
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
    public func putChunk(uploadId: String, index: Int, file: URL, sha256: String) throws -> UploadStatus {
        guard var upload = try loadUpload(uploadId) else { throw UploadError.notFound("The base doesn't know that upload.") }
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

    public func finish(uploadId: String, _ request: UploadFinishRequest) async throws -> UploadStatus {
        guard var upload = try loadUpload(uploadId) else { throw UploadError.notFound("The base doesn't know that upload.") }
        if let files = request.batchFiles, var batch = try loadBatch(upload.request.batchId), batch.batchFiles != files {
            batch.batchFiles = files
            try save(batch)
            try writeReceiptIfComplete(upload.request.batchId)
        }
        if upload.state == .filed || upload.state == .checking { return try status(of: upload) }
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
        try file(&upload)
        return try status(of: upload)
    }

    public func status(uploadId: String) throws -> UploadStatus {
        guard let upload = try loadUpload(uploadId) else { throw UploadError.notFound("The base doesn't know that upload.") }
        return try status(of: upload)
    }

    // MARK: - Filing

    /// Moves a checked copy to its place under the master. Never over anything: a taken name gets " 2", " 3"…
    private func file(_ upload: inout UploadState) throws {
        let part = partURL(upload)
        try Self.fullSync(part)
        let wanted = upload.request.destinationPath
        var candidate = wanted, attempt = 1
        while true {
            let target = masterRoot.appendingPathComponent(candidate)
            let parent = target.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
            guard Self.isInside(parent, masterRoot) else {
                throw UploadError.refused("\(wanted) leads outside the master folder.")
            }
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
        let folder = arrivalsFolder(tripFolder: batch.tripFolder, batchId: batchId)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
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
        guard let batches = try? FileManager.default.contentsOfDirectory(atPath: incoming.path) else { return nil }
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

    /// After a stop: a check that was running runs again, and a move that was under way is found out.
    private func recover(_ upload: inout UploadState) throws {
        if upload.state == .checking { upload.state = .receiving }
        if let target = upload.filingTo, upload.state != .filed {
            let part = partURL(upload)
            let filed = masterRoot.appendingPathComponent(target)
            if FileManager.default.fileExists(atPath: part.path) {
                upload.filingTo = nil
            } else if let size = (try? FileManager.default.attributesOfItem(atPath: filed.path))?[.size] as? NSNumber,
                      size.int64Value == upload.request.bytes, upload.verifiedSha256 != nil {
                uploads[upload.request.uploadId] = upload
                try markFiled(&upload, at: target)
                return
            }
        }
        try save(upload)
    }

    private func loadBatch(_ batchId: String) throws -> BatchState? {
        if let batch = batches[batchId] { return batch }
        let url = batchFolder(batchId).appendingPathComponent("batch.json")
        guard let data = try? Data(contentsOf: url) else { return nil }
        let batch = try IngestWire.decoder.decode(BatchState.self, from: data)
        batches[batchId] = batch
        return batch
    }

    private func noteBatch(_ request: UploadCreateRequest) throws {
        guard var batch = try loadBatch(request.batchId) else {
            try save(BatchState(batchId: request.batchId, tripFolder: request.tripFolder, fromDevice: request.fromDevice,
                                batchFiles: request.batchFiles, files: [:], receipt: nil))
            return
        }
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

    static func chunkCount(_ request: UploadCreateRequest) -> Int {
        request.bytes == 0 ? 1 : Int((request.bytes + Int64(request.chunkSize) - 1) / Int64(request.chunkSize))
    }

    static func check(_ request: UploadCreateRequest) throws {
        guard isSafeId(request.uploadId), isSafeId(request.batchId) else { throw UploadError.refused("That isn't an upload or batch id.") }
        guard isSafeRelative(request.destinationPath) else { throw UploadError.refused("\(request.destinationPath) isn't a place in the master folder.") }
        guard isSafeRelative(request.tripFolder) else { throw UploadError.refused("\(request.tripFolder) isn't a trip folder.") }
        guard request.bytes >= 0, request.chunkSize > 0, request.chunkSize <= maxChunkSize else { throw UploadError.refused("That file's size or pieces don't add up.") }
        guard request.batchFiles > 0 else { throw UploadError.refused("A batch needs at least one file.") }
    }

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
        let folder = folder.resolvingSymlinksInPath().standardizedFileURL.path
        let root = root.resolvingSymlinksInPath().standardizedFileURL.path
        return folder == root || folder.hasPrefix(root + "/")
    }

    private func write(_ data: Data, at offset: Int64, to url: URL) throws {
        let fd = open(url.path, O_WRONLY)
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
    public func start(_ request: UploadCreateRequest, from token: VaultTokens.Token) async throws -> UploadStatus {
        try Self.answer { try create(request) }
    }

    public func receiveChunk(upload: String, index: Int, file: URL, sha256: String) async throws -> UploadStatus {
        try Self.answer { try putChunk(uploadId: upload, index: index, file: file, sha256: sha256) }
    }

    public func finish(upload: String, _ request: UploadFinishRequest) async throws -> UploadStatus {
        do { return try await finish(uploadId: upload, request) } catch { throw Self.vaultError(error) }
    }

    public func status(upload: String) async throws -> UploadStatus {
        try Self.answer { try status(uploadId: upload) }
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
        }
        return VaultError(status: upload.httpStatus, code: code, message: upload.errorDescription ?? "That didn't work.")
    }
}
