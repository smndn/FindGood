import Foundation

// The trip upload conversation between the app and the home base (docs/VAULT.md, "Ingest and arrival receipts"):
//
//   POST /v1/uploads                    UploadCreateRequest → UploadStatus (the same upload again just says where it got to)
//   PUT  /v1/uploads/{id}/chunks/{n}    the chunk's bytes, header X-Chunk-SHA256 → UploadStatus
//   POST /v1/uploads/{id}/finish        UploadFinishRequest → UploadStatus (filed, or what is missing, or why not)
//   GET  /v1/uploads/{id}               → UploadStatus
//
// Bodies are JSON from `IngestWire.encoder`; errors are `{"error": "plain words"}` with 400 (refused), 404 (no such
// upload), 422 (chunk didn't match its SHA-256) or 5xx.

/// Start (or pick up again) the upload of one file of a batch. The upload's id is the sender's `TransferJob.id`, so
/// asking again after a relaunch, sleep or a dropped connection answers with the chunks the base already has.
public struct UploadCreateRequest: Codable, Equatable, Sendable {
    public var uploadId: String
    public var batchId: String
    /// `MAY-26/BOM-KUL-ADL`: where the batch's arrival receipt goes, under the master root.
    public var tripFolder: String
    /// How many files the whole batch has; the receipt is written when that many are filed. The latest value wins.
    public var batchFiles: Int
    public var fromDevice: String
    /// As sent: the path below the dropped folder.
    public var sentPath: String
    /// Under the master root.
    public var destinationPath: String
    public var bytes: Int64
    public var chunkSize: Int
    public var sha256: String?
    /// Start this file over: a copy that failed its final check is put aside (kept, never deleted) and the chunks
    /// are asked for again.
    public var restart: Bool
    /// The recording (capture bundle) this file belongs to, when it has more than one file: the sender's bundle id and
    /// every file of it in this batch. The base files them all under one name: when any one's name is taken, every one
    /// gets the same " 2" (never just some), so a 360 recording's lens files stay a pair.
    public var bundleId: String?
    public var bundle: [BundleFile]?
    /// Where an earlier batch already filed this very file (`UploadStatus.filedPath`), e.g. a trip begun before this
    /// Mac was paired again. The base reads that file back in full; when it matches `sha256` it counts as filed there
    /// and isn't sent or filed again. Otherwise it is sent as usual. Must be this file's own place or a numbered one.
    public var alreadyFiledAt: String?

    /// One file of a recording, as the base needs it to choose the recording's one name.
    public struct BundleFile: Codable, Equatable, Sendable {
        /// Under the master root, as planned.
        public var destinationPath: String
        /// As `UploadCreateRequest.alreadyFiledAt`, for that file.
        public var alreadyFiledAt: String?
        public init(destinationPath: String, alreadyFiledAt: String? = nil) {
            self.destinationPath = destinationPath; self.alreadyFiledAt = alreadyFiledAt
        }
    }

    public init(uploadId: String, batchId: String, tripFolder: String, batchFiles: Int, fromDevice: String, sentPath: String,
                destinationPath: String, bytes: Int64, chunkSize: Int, sha256: String? = nil, restart: Bool = false,
                bundleId: String? = nil, bundle: [BundleFile]? = nil, alreadyFiledAt: String? = nil) {
        self.uploadId = uploadId; self.batchId = batchId; self.tripFolder = tripFolder; self.batchFiles = batchFiles
        self.fromDevice = fromDevice; self.sentPath = sentPath; self.destinationPath = destinationPath; self.bytes = bytes
        self.chunkSize = chunkSize; self.sha256 = sha256; self.restart = restart
        self.bundleId = bundleId; self.bundle = bundle; self.alreadyFiledAt = alreadyFiledAt
    }
}

/// The sender's full-file SHA-256, to check the read-back copy against.
public struct UploadFinishRequest: Codable, Equatable, Sendable {
    public var sha256: String
    public var batchFiles: Int?
    public init(sha256: String, batchFiles: Int? = nil) { self.sha256 = sha256; self.batchFiles = batchFiles }
}

/// Where one upload is on the base.
public struct UploadStatus: Codable, Equatable, Sendable {
    public enum State: String, Codable, Sendable {
        /// Taking chunks.
        case receiving
        /// Reading the whole file back.
        case checking
        /// Checked and moved to `filedPath`.
        case filed
        /// The read-back copy didn't match the sender's SHA-256. Not filed; the copy stays in staging.
        case mismatch
    }
    public var uploadId: String
    public var batchId: String
    public var state: State
    public var chunkCount: Int
    public var chunksReceived: [Int]
    public var missingChunks: [Int]
    /// Under the master root, once filed.
    public var filedPath: String?
    public var sha256: String?
    /// Plain words for a person.
    public var problem: String?
    /// The batch's receipt, once every one of its files is filed.
    public var receipt: ArrivalReceipt?

    public init(uploadId: String, batchId: String, state: State, chunkCount: Int, chunksReceived: [Int], missingChunks: [Int],
                filedPath: String? = nil, sha256: String? = nil, problem: String? = nil, receipt: ArrivalReceipt? = nil) {
        self.uploadId = uploadId; self.batchId = batchId; self.state = state; self.chunkCount = chunkCount
        self.chunksReceived = chunksReceived; self.missingChunks = missingChunks; self.filedPath = filedPath
        self.sha256 = sha256; self.problem = problem; self.receipt = receipt
    }
}

/// Why a call to the base didn't work, sorted by what the sender should do about it.
public enum UploadError: LocalizedError, Equatable, Sendable {
    /// Won't work by trying again (a bad path, a size that doesn't fit). HTTP 400.
    case refused(String)
    /// The base doesn't know this upload (it lost its staging). Create it again. HTTP 404.
    case notFound(String)
    /// The chunk's bytes didn't match its SHA-256 on arrival. Send it again. HTTP 422.
    case chunkRejected(String)
    /// The network or the base, for now. Try again after a wait.
    case transient(String)
    /// The upload, or its batch, was begun with another token (this Mac was paired again, or its pass was taken back):
    /// it can't be carried on from here. Send the batch again as a new one. HTTP 409, code `not_yours`.
    case notYours(String)
    /// The base's drive is too full to take the file (HTTP 507, code `insufficient_storage`). Trying again won't help
    /// until someone makes room: the trip waits, paused (`UploadQueue`).
    case noSpace(String)

    public var errorDescription: String? {
        switch self {
        case .refused(let why), .notFound(let why), .chunkRejected(let why), .transient(let why), .notYours(let why), .noSpace(let why): why
        }
    }

    public var httpStatus: Int {
        switch self {
        case .refused: 400
        case .notFound: 404
        case .chunkRejected: 422
        case .transient: 503
        case .notYours: 409
        case .noSpace: 507
        }
    }
}

/// How the sender talks to the base. `HTTPUploadEndpoint` for the endpoints above; `LocalUploadEndpoint` calls an
/// `IngestReceiver` directly (tests, and the base taking in a drive plugged into itself).
public protocol UploadEndpoint: Sendable {
    func create(_ request: UploadCreateRequest) async throws -> UploadStatus
    func putChunk(uploadId: String, index: Int, data: Data, sha256: String) async throws -> UploadStatus
    func finish(uploadId: String, _ request: UploadFinishRequest) async throws -> UploadStatus
    func status(uploadId: String) async throws -> UploadStatus
    /// The key the base signs this endpoint's receipts with (`ArrivalReceipt.signed`): a receipt counts only when its
    /// signature checks with it (`ClearanceBook.add`). Nil: none counts.
    var receiptKey: Data? { get }
}

public extension UploadEndpoint {
    var receiptKey: Data? { nil }
}

/// JSON for the upload conversation and receipts: ISO 8601 dates, sorted keys.
public enum IngestWire {
    public static var encoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return encoder
    }
    public static var decoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
    public static let chunkHashHeader = "X-Chunk-SHA256"
}

/// Calls the receiver in this process. Its receipts are signed here, with a key of its own made for this endpoint.
public struct LocalUploadEndpoint: UploadEndpoint {
    public let receiver: IngestReceiver
    public let receiptKey: Data?
    public init(receiver: IngestReceiver) {
        self.receiver = receiver
        receiptKey = Data((0..<32).map { _ in UInt8.random(in: 0...255) })
    }
    public func create(_ request: UploadCreateRequest) async throws -> UploadStatus { signed(try await receiver.create(request)) }
    public func putChunk(uploadId: String, index: Int, data: Data, sha256: String) async throws -> UploadStatus {
        signed(try await receiver.putChunk(uploadId: uploadId, index: index, data: data, sha256: sha256))
    }
    public func finish(uploadId: String, _ request: UploadFinishRequest) async throws -> UploadStatus {
        signed(try await receiver.finish(uploadId: uploadId, request))
    }
    public func status(uploadId: String) async throws -> UploadStatus { signed(try await receiver.status(uploadId: uploadId)) }
    private func signed(_ status: UploadStatus) -> UploadStatus {
        guard let receipt = status.receipt, let receiptKey else { return status }
        var status = status
        status.receipt = receipt.signed(key: receiptKey)
        return status
    }
}

/// The base's upload endpoints over HTTP (LAN or Tailscale address, e.g. `http://studio.local:7788`). Every call is
/// signed with the token's key (`VaultRequestSignature`), never sent with the token, and never follows a redirect.
public struct HTTPUploadEndpoint: UploadEndpoint {
    public var base: URL
    /// Kept on this Mac: it never goes on the network.
    public var token: String?
    public var session: URLSession
    /// Proves the base (`POST /v1/hello`) before anything goes to it, and signs each call (`VaultTrust`); `pinnedBaseId`
    /// is the base this Mac paired with.
    let proof: VaultBaseProof?

    public init(base: URL, token: String? = nil, tokenId: String? = nil, pinnedBaseId: String? = nil, session: URLSession = .shared) {
        self.base = base; self.token = token; self.session = session
        proof = token.map { VaultBaseProof(base: base, token: $0, tokenId: tokenId, pinnedBaseId: pinnedBaseId) }
    }

    /// The base signs this Mac's receipts with its token's key.
    public var receiptKey: Data? { token.map(VaultTrust.key(token:)) }

    public func create(_ request: UploadCreateRequest) async throws -> UploadStatus {
        try await call("POST", "v1/uploads", body: try IngestWire.encoder.encode(request), json: true)
    }

    /// The chunk's signature covers its `X-Chunk-SHA256` (the base checks the bytes against it), so it isn't hashed twice.
    public func putChunk(uploadId: String, index: Int, data: Data, sha256: String) async throws -> UploadStatus {
        try await call("PUT", "v1/uploads/\(uploadId)/chunks/\(index)", body: data, json: false,
                       headers: [IngestWire.chunkHashHeader: sha256], bodySHA256: sha256)
    }

    public func finish(uploadId: String, _ request: UploadFinishRequest) async throws -> UploadStatus {
        try await call("POST", "v1/uploads/\(uploadId)/finish", body: try IngestWire.encoder.encode(request), json: true)
    }

    public func status(uploadId: String) async throws -> UploadStatus {
        try await call("GET", "v1/uploads/\(uploadId)", body: nil, json: false)
    }

    private func call(_ method: String, _ path: String, body: Data?, json: Bool, headers: [String: String] = [:],
                      bodySHA256: String? = nil) async throws -> UploadStatus {
        // Nothing (not a request, not a byte of footage) goes to something that hasn't proved it's this Mac's base. It
        // waits and tries again (the trip stays queued): away from home, the base's Tailscale address answers.
        do { try await proof?.ensure(session: session) } catch let error as VaultError {
            throw UploadError.transient(error.message)
        }
        var request = URLRequest(url: base.appendingPathComponent(path))
        request.httpMethod = method
        request.timeoutInterval = 120
        if json { request.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        else if body != nil { request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type") }
        for (key, value) in headers { request.setValue(value, forHTTPHeaderField: key) }
        let signature: VaultRequestSignature?
        do {
            signature = try proof?.sign(&request, bodySHA256: bodySHA256 ?? body.map(VaultHash.data) ?? VaultRequestSignature.emptyBodySHA256)
        } catch let error as VaultError {
            throw UploadError.transient(error.message)
        }
        let data: Data, response: HTTPURLResponse
        do {
            (data, response) = try await VaultHTTP.send(session, request, body: body)
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch let error as VaultError {
            // Redirected: whatever answers there now isn't to be trusted; prove the base again first next time.
            proof?.forget()
            throw UploadError.transient(error.message)
        } catch {
            proof?.forget()
            throw UploadError.transient("Can't reach the home base (\(error.localizedDescription)).")
        }
        // Only the base's own answer to this request counts (its status, its receipt, its words): anything else is made
        // up or changed on the way. The trip waits, and the base is proved again before the next try.
        if let proof, let signature {
            do { try proof.accept(response, body: data, for: signature) } catch let error as VaultError {
                throw UploadError.transient(error.message)
            }
        }
        let code = response.statusCode
        if (200..<300).contains(code) {
            do { return try IngestWire.decoder.decode(UploadStatus.self, from: data) }
            catch { throw UploadError.transient("The home base sent an answer FindGood couldn't read.") }
        }
        // The base answers `{"error": "<code>", "message": "<plain words>"}`; an older one sent the words as `error`.
        struct Problem: Decodable { let error: String; let message: String? }
        let problem = try? JSONDecoder().decode(Problem.self, from: data)
        let why = problem?.message ?? problem?.error ?? "The home base said \(code)."
        if problem?.error == "not_yours" { throw UploadError.notYours(why) }
        // This Mac's pass is from before signing ("Pair this Mac again…"): the trip waits, with those words, and goes on
        // once the Mac is paired again (a new pass remakes the queue).
        if problem?.error == "legacy_pass" { throw UploadError.transient(why) }
        if code == 507 || problem?.error == "insufficient_storage" { throw UploadError.noSpace(why) }
        switch code {
        case 400, 403, 409, 413: throw UploadError.refused(why)
        // Not the file's fault: the trip waits (nothing is failed) and the base is proved again before the next try.
        // Nothing proves who refused, so the words never say to pair again; a clock that's off says so.
        case 401:
            proof?.forget()
            throw UploadError.transient(problem?.error == "clock_skew" ? why : VaultBaseProof.unconfirmed.message)
        case 404: throw UploadError.notFound(why)
        case 422: throw UploadError.chunkRejected(why)
        default: throw UploadError.transient(why)
        }
    }
}
