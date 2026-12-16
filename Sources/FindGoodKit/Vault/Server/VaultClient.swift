import Foundation

/// How a transfer is going, for a progress bar and for `RouteSpeeds`.
public struct VaultTransferProgress: Sendable, Equatable {
    public var bytesDone: Int64
    /// Nil when the base didn't say.
    public var bytesTotal: Int64?
    /// Measured over this transfer so far (resumed bytes not counted).
    public var bytesPerSecond: Double
}

/// What a download fetched.
public struct VaultDownload: Sendable, Equatable {
    public var file: URL
    /// The file's size now.
    public var bytes: Int64
    /// Bytes moved by this call (less than `bytes` when it resumed).
    public var transferred: Int64
    public var seconds: Double
    public var bytesPerSecond: Double
    /// When an expected SHA-256 was given, it matched (a mismatch throws).
    public var sha256: String?
}

/// Talks to a home base: a typed call for every endpoint, Range downloads to a file that resume where they stopped, and
/// the speed of each transfer measured (for routes). Used by the app, the mirror and ingest parts, and `findgood mcp`.
public final class VaultClient: VaultCalls, @unchecked Sendable {
    public let base: URL
    /// Kept on this Mac: it never goes on the network. Each request is signed with its key instead (`VaultRequestSignature`).
    public let token: String?
    /// The base id this Mac was paired with (`VaultPairResult.baseId`): a base that says another is refused.
    public let pinnedBaseId: String?
    let session: URLSession
    /// Proves the base (`POST /v1/hello`) before anything goes to it, and signs each request; nil without a token.
    let proof: VaultBaseProof?

    /// With a token, every call first proves the base holds the token's key (and, with `pinnedBaseId`, is the one this
    /// Mac paired with), once per `VaultBaseProof.lifetime` on the network it was proved on, and again after a call that
    /// couldn't reach it (`VaultTrust`); then it's signed. `tokenId` (from pairing) is learned from the hello when not given.
    /// No call follows a redirect (`VaultHTTP`).
    public init(base: URL, token: String?, tokenId: String? = nil, pinnedBaseId: String? = nil, session: URLSession = URLSession(configuration: .ephemeral)) {
        self.base = base; self.token = token; self.pinnedBaseId = pinnedBaseId; self.session = session
        proof = token.map { VaultBaseProof(base: base, token: $0, tokenId: tokenId, pinnedBaseId: pinnedBaseId) }
    }

    /// From `FINDGOOD_URL`, `FINDGOOD_TOKEN`, and optionally `FINDGOOD_TOKEN_ID` and (to pin it) `FINDGOOD_BASE_ID`; nil
    /// without the address.
    public static func fromEnvironment(_ environment: [String: String] = ProcessInfo.processInfo.environment) -> VaultClient? {
        guard let text = environment["FINDGOOD_URL"], let url = URL(string: text), url.scheme != nil else { return nil }
        return VaultClient(base: url, token: environment["FINDGOOD_TOKEN"], tokenId: environment["FINDGOOD_TOKEN_ID"],
                           pinnedBaseId: environment["FINDGOOD_BASE_ID"])
    }

    /// The base id the last good hello proved (nil before one).
    public var provedBaseId: String? { proof?.provedBaseId }

    /// Proves the base before the token is sent (no-op without a token, or when proved lately).
    func proveBase() async throws {
        try await proof?.ensure(session: session)
    }

    // MARK: Plumbing

    func url(_ path: String, query: [String: String] = [:]) -> URL {
        var components = URLComponents(url: base, resolvingAgainstBaseURL: false)!
        components.path = (components.path.hasSuffix("/") ? String(components.path.dropLast()) : components.path) + path
        if !query.isEmpty { components.queryItems = query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) } }
        return components.url!
    }

    /// A request for `path`. It's signed when it's sent (`raw`, `uploadFile`, `download`), once the base is proved.
    func request(_ method: String, _ path: String, query: [String: String] = [:]) -> URLRequest {
        var request = URLRequest(url: url(path, query: query))
        request.httpMethod = method
        return request
    }

    /// Sends and decodes; an error answer throws its `VaultError`.
    func send<T: Decodable>(_ request: URLRequest, body: Data? = nil, as type: T.Type) async throws -> T {
        let (data, response) = try await raw(request, body: body)
        guard (200..<300).contains(response.statusCode) else { throw Self.error(data, status: response.statusCode) }
        do { return try VaultJSON.decoder.decode(T.self, from: data) } catch {
            throw VaultError.internal("The base's answer couldn't be read: \(VaultJSON.describe(error))")
        }
    }

    func send<T: Decodable, B: Encodable>(_ method: String, _ path: String, json: B, as type: T.Type) async throws -> T {
        var request = request(method, path)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        return try await send(request, body: try VaultJSON.encoder.encode(json), as: type)
    }

    /// Sends `request` signed (with a token) and takes the answer only when the base signed it for this request
    /// (`VaultBaseProof.accept`): a made-up or changed answer throws `not_your_base` in FindGood's own words.
    func raw(_ request: URLRequest, body: Data? = nil) async throws -> (Data, HTTPURLResponse) {
        try await proveBase()
        var request = request
        let signature = try proof?.sign(&request, bodySHA256: body.map(VaultHash.data) ?? VaultRequestSignature.emptyBodySHA256)
        let (data, response) = try await sent { try await VaultHTTP.send(self.session, request, body: body) }
        if let proof, let signature { try proof.accept(response, body: data, for: signature) }
        return (data, response)
    }

    /// Runs a send: a redirect, or a call that couldn't reach the base, means the network may have changed, so the
    /// base is proved again before anything goes out next.
    private func sent(_ send: () async throws -> (Data, HTTPURLResponse), what: String? = nil) async throws -> (Data, HTTPURLResponse) {
        do {
            let (data, response) = try await send()
            if response.statusCode == 401 { proof?.forget() }
            return (data, response)
        } catch let error as VaultError {
            proof?.forget()
            throw error
        } catch {
            proof?.forget()
            throw VaultError.unavailable(what.map { "Couldn't send \($0) to the base: " } ?? "Couldn't reach the base at \(base.absoluteString): "
                + error.localizedDescription)
        }
    }

    static func error(_ data: Data, status: Int) -> VaultError {
        if let body = try? VaultJSON.decoder.decode(VaultErrorBody.self, from: data) { return VaultError(status: status, code: body.error, message: body.message) }
        return VaultError(status: status, code: "http_\(status)", message: "The base said \(status) \(HTTPResponse.reason(status)).")
    }

    // MARK: Calls

    public func health() async throws -> VaultHealth { try await send(request("GET", "/v1/health"), as: VaultHealth.self) }

    /// Trades a pairing code (shown on the base) for a token, without the code or the token crossing the network
    /// (`VaultPairing`): it sends a proof of the code, and opens the token the base sealed with a key only the code gives.
    /// An answer that doesn't prove the base knew the code is refused ("Couldn't confirm this is your home base…").
    /// `scopes`: what this device wants (nil: what the code allows, never `mirror`; FindGood on a Mac that keeps a mirror
    /// asks for it). The token's kind is the one the code was made for (`VaultTokens.makePairCode`); `kind`, when given,
    /// is what this device is (`device`: FindGood, signs every request; `app`), and a code made for the other is refused.
    ///
    /// Only over Tailscale or to this Mac itself (`VaultPairingRoute`): a `*.ts.net` name or a Tailscale address this Mac
    /// reaches through Tailscale, or `localhost`. Anything else throws `pair_over_tailscale` in plain words before a byte
    /// is sent (whoever sees the proof could try every code offline). A `*.ts.net` name is paired at the Tailscale
    /// address it leads to.
    public static func pair(base: URL, code: String, deviceName: String?, scopes: [VaultScope]? = nil, kind: VaultTokens.Kind? = nil,
                            session: URLSession = URLSession(configuration: .ephemeral), route: VaultPairingRoute = .system) async throws -> VaultPairResult {
        let base = try route.target(base)
        let codeKey = VaultPairing.codeKey(code)
        let nonce = VaultTrust.makeNonce()
        let ask = VaultPairRequest(nonce: nonce, codeProof: VaultPairing.codeProof(codeKey: codeKey, nonce: nonce, kind: kind ?? .device, scopes: scopes,
                                                                                   deviceName: deviceName),
                                   deviceName: deviceName, scopes: scopes, kind: kind)
        let client = VaultClient(base: base, token: nil, session: session)
        var request = client.request("POST", "/v1/pair")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let (data, response) = try await client.raw(request, body: try VaultJSON.encoder.encode(ask))
        guard (200..<300).contains(response.statusCode) else {
            // Nothing proves who refused: FindGood's own words, never the answer's.
            let code = (try? VaultJSON.decoder.decode(VaultErrorBody.self, from: data))?.error
            throw VaultPairing.refusal(status: response.statusCode, code: code, asked: kind)
        }
        guard let answer = try? VaultJSON.decoder.decode(VaultPairAnswer.self, from: data), VaultTrust.isNonce(answer.nonce) else {
            throw VaultPairing.unproved
        }
        let transcript = VaultPairing.transcript(deviceNonce: nonce, baseNonce: answer.nonce, baseId: answer.baseId, tokenId: answer.tokenId,
                                                 kind: answer.kind, scopes: answer.scopes, name: answer.name, base: answer.base)
        guard let token = VaultPairing.open(sealed: answer.sealedToken, proof: answer.proof, codeKey: codeKey, deviceNonce: nonce,
                                            baseNonce: answer.nonce, transcript: transcript) else {
            throw VaultPairing.unproved
        }
        return VaultPairResult(token: token, tokenId: answer.tokenId, name: answer.name, scopes: answer.scopes, base: answer.base,
                               baseId: answer.baseId, kind: answer.kind)
    }

    public func libraries() async throws -> [VaultLibrarySummary] { try await send(request("GET", "/v1/libraries"), as: [VaultLibrarySummary].self) }

    public func search(_ request: VaultSearchRequest) async throws -> VaultSearchResult {
        try await send("POST", "/v1/search", json: request, as: VaultSearchResult.self)
    }

    public func facets(library: String?) async throws -> VaultFacets {
        try await send(request("GET", "/v1/facets", query: library.map { ["library": $0] } ?? [:]), as: VaultFacets.self)
    }

    public func clip(_ id: String, detail: Bool = false) async throws -> VaultClip {
        try await send(request("GET", "/v1/clips/\(Self.segment(id))", query: detail ? ["detail": "1"] : [:]), as: VaultClip.self)
    }

    public func sheet(_ id: String, page: Int) async throws -> Data {
        let (data, response) = try await raw(request("GET", "/v1/clips/\(Self.segment(id))/sheet/\(page).jpg"))
        guard response.statusCode == 200 else { throw Self.error(data, status: response.statusCode) }
        return data
    }

    public func transcript(_ id: String) async throws -> VaultTranscript {
        try await send(request("GET", "/v1/clips/\(Self.segment(id))/transcript"), as: VaultTranscript.self)
    }

    public func resolve(_ request: VaultResolveRequest) async throws -> RouteChoice {
        try await send("POST", "/v1/resolve", json: request, as: RouteChoice.self)
    }

    public func export(_ id: String, _ request: VaultExportRequest) async throws -> VaultJob {
        try await send("POST", "/v1/clips/\(Self.segment(id))/export", json: request, as: VaultJob.self)
    }

    public func job(_ id: String) async throws -> VaultJob { try await send(request("GET", "/v1/jobs/\(Self.segment(id))"), as: VaultJob.self) }

    /// Sends the file as the whole body (streamed from disk) with its provenance in a header. The file is read once first
    /// for the SHA-256 the request's signature covers.
    public func intake(file: URL, provenance: VaultIntakeProvenance) async throws -> VaultIntakeResult {
        var request = request("POST", "/v1/intake")
        request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        request.setValue(try VaultJSON.encoder.encode(provenance).base64EncodedString(), forHTTPHeaderField: "X-FindGood-Provenance")
        let (data, response) = try await uploadFile(request, file: file, bodySHA256: try VaultHash.file(file).hex)
        guard (200..<300).contains(response.statusCode) else { throw Self.error(data, status: response.statusCode) }
        return try VaultJSON.decoder.decode(VaultIntakeResult.self, from: data)
    }

    public func recordUse(_ id: String, _ use: VaultUsageRequest) async throws -> VaultUsageResult {
        try await send("POST", "/v1/clips/\(Self.segment(id))/usage", json: use, as: VaultUsageResult.self)
    }

    public func suggest(_ id: String, _ suggestion: VaultSuggestion) async throws -> VaultSuggestResult {
        try await send("POST", "/v1/clips/\(Self.segment(id))/suggest", json: suggestion, as: VaultSuggestResult.self)
    }

    /// The change feed (see `VaultService.changes`): `library` to follow one library, `after` to go on from a long
    /// answer, `detail` for whole records.
    public func changes(since: Int, limit: Int? = nil, library: String? = nil, after: String? = nil, detail: Bool = false) async throws -> VaultChanges {
        var query = ["since": String(since)]
        if let limit { query["limit"] = String(limit) }
        if let library { query["library"] = library }
        if let after { query["after"] = after }
        if detail { query["detail"] = "1" }
        return try await send(request("GET", "/v1/changes", query: query), as: VaultChanges.self)
    }

    public func startUpload(_ start: UploadCreateRequest) async throws -> UploadStatus {
        try await send("POST", "/v1/uploads", json: start, as: UploadStatus.self)
    }

    /// Sends one chunk (a file on disk, or a stretch of one) with its SHA-256; the base refuses a chunk that arrives damaged.
    public func sendChunk(upload: String, index: Int, file: URL, range: Range<Int64>? = nil) async throws -> UploadStatus {
        var request = request("PUT", "/v1/uploads/\(Self.segment(upload))/chunks/\(index)")
        request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        var source = file
        var scratch: URL?
        if let range {
            // URLSession streams a whole file; a stretch goes through a scratch copy of just that stretch.
            let copy = FileManager.default.temporaryDirectory.appendingPathComponent("findgood-chunk-\(UUID().uuidString)")
            try Self.copy(file, range: range, to: copy)
            source = copy; scratch = copy
        }
        defer { if let scratch { try? FileManager.default.removeItem(at: scratch) } }
        // The chunk's SHA-256 is what its signature covers too.
        let hash = try VaultHash.file(source).hex
        request.setValue(hash, forHTTPHeaderField: IngestWire.chunkHashHeader)
        let (data, response) = try await uploadFile(request, file: source, bodySHA256: hash)
        guard (200..<300).contains(response.statusCode) else { throw Self.error(data, status: response.statusCode) }
        return try VaultJSON.decoder.decode(UploadStatus.self, from: data)
    }

    public func finishUpload(_ id: String, _ finish: UploadFinishRequest) async throws -> UploadStatus {
        try await send("POST", "/v1/uploads/\(Self.segment(id))/finish", json: finish, as: UploadStatus.self)
    }

    public func uploadStatus(_ id: String) async throws -> UploadStatus {
        try await send(request("GET", "/v1/uploads/\(Self.segment(id))"), as: UploadStatus.self)
    }

    public func sendJournal(_ batch: VaultJournalBatch) async throws -> VaultJournalResult {
        try await send("POST", "/v1/journal", json: batch, as: VaultJournalResult.self)
    }

    public func backup() async throws -> [BackupStatus] { try await send(request("GET", "/v1/backup"), as: [BackupStatus].self) }

    // MARK: Downloads

    public enum Rendition: String, Sendable { case original, preview }

    /// The clip's original (or browse copy) into `file`. With `range` (bytes, from the start of the file), only those
    /// bytes. With `resume`, bytes already in `file` are kept and only the rest asked for. `expectedSHA256` (whole files)
    /// is checked at the end; a mismatch throws and the file is left for a fresh try.
    public func download(clip id: String, rendition: Rendition = .original, to file: URL, range: Range<Int64>? = nil, resume: Bool = true,
                         expectedSHA256: String? = nil, progress: (@Sendable (VaultTransferProgress) -> Void)? = nil) async throws -> VaultDownload {
        try await download(path: "/v1/clips/\(Self.segment(id))/\(rendition.rawValue)", to: file, range: range, resume: resume, expectedSHA256: expectedSHA256, progress: progress)
    }

    /// An export's file.
    public func downloadJobResult(_ jobId: String, to file: URL, resume: Bool = true, expectedSHA256: String? = nil,
                                  progress: (@Sendable (VaultTransferProgress) -> Void)? = nil) async throws -> VaultDownload {
        try await download(path: "/v1/jobs/\(Self.segment(jobId))/result", to: file, range: nil, resume: resume, expectedSHA256: expectedSHA256, progress: progress)
    }

    func download(path: String, to file: URL, range: Range<Int64>?, resume: Bool, expectedSHA256: String?,
                  progress: (@Sendable (VaultTransferProgress) -> Void)?) async throws -> VaultDownload {
        try await proveBase()
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        if !resume { try? FileManager.default.removeItem(at: file) }
        if !FileManager.default.fileExists(atPath: file.path) { FileManager.default.createFile(atPath: file.path, contents: nil) }
        let have = ((try? FileManager.default.attributesOfItem(atPath: file.path)[.size]) as? NSNumber)?.int64Value ?? 0
        let first = (range?.lowerBound ?? 0) + have
        var request = request("GET", path)
        if let range {
            guard first < range.upperBound else { return try finish(file, transferred: 0, seconds: 0, expectedSHA256: expectedSHA256) }
            request.setValue("bytes=\(first)-\(range.upperBound - 1)", forHTTPHeaderField: "Range")
        } else if have > 0 {
            request.setValue("bytes=\(first)-", forHTTPHeaderField: "Range")
        }
        // The base may read a file it has no hash for before it answers (to sign it): give it time.
        request.timeoutInterval = max(request.timeoutInterval, 300)
        let signature = try proof?.sign(&request)
        let delegate = RangeDownload(file: file, offset: have, expectedStart: first, progress: progress)
        let downloads = URLSession(configuration: session.configuration, delegate: delegate, delegateQueue: nil)
        defer { downloads.finishTasksAndInvalidate() }
        let started = Date()
        do { try await delegate.run(downloads.dataTask(with: request)) } catch {
            // The network may have changed: prove the base again before anything goes out next.
            proof?.forget()
            // What arrived of an answer that stopped part way was never signed for: kept to pick up from only when the
            // whole file's SHA-256 is checked at the end.
            if signature != nil, expectedSHA256 == nil { delegate.discardThisAnswer() }
            throw error
        }
        let seconds = Date().timeIntervalSince(started)
        if let status = delegate.status, (300..<400).contains(status) {
            proof?.forget()
            throw VaultHTTP.redirected(host: base.host ?? base.absoluteString, status: status)
        }
        // Only the base's own answer to this request counts: anything else is thrown away, in FindGood's own words.
        if let proof, let signature, let status = delegate.status,
           !proof.answerChecks(status: status, header: delegate.answer, contentRange: delegate.contentRange, bodySHA256: delegate.bodySHA256, for: signature) {
            delegate.discardThisAnswer()
            proof.forget()
            throw VaultBaseProof.unconfirmed
        }
        if let status = delegate.status, !(200..<300).contains(status) {
            if status == 401 { proof?.forget() }
            // A whole file asked for from where it already ends: nothing was missing.
            if status == 416, range == nil, have > 0, delegate.totalFromContentRange == have {
                return try finish(file, transferred: 0, seconds: seconds, expectedSHA256: expectedSHA256)
            }
            throw Self.error(delegate.errorBody, status: status)
        }
        return try finish(file, transferred: delegate.transferred, seconds: seconds, expectedSHA256: expectedSHA256)
    }

    private func finish(_ file: URL, transferred: Int64, seconds: Double, expectedSHA256: String?) throws -> VaultDownload {
        let bytes = ((try? FileManager.default.attributesOfItem(atPath: file.path)[.size]) as? NSNumber)?.int64Value ?? 0
        var hash: String?
        if let expected = expectedSHA256?.lowercased() {
            let got = try VaultHash.file(file).hex
            guard got == expected else {
                throw VaultError.conflict("\(file.lastPathComponent) didn't arrive whole: its SHA-256 doesn't match. Delete it and fetch it again.")
            }
            hash = got
        }
        return VaultDownload(file: file, bytes: bytes, transferred: transferred, seconds: seconds,
                             bytesPerSecond: seconds > 0 ? Double(transferred) / seconds : 0, sha256: hash)
    }

    // MARK: Helpers

    /// A path segment with anything that isn't safe in one escaped.
    static func segment(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))) ?? value
    }

    /// Uploads a file from disk (streamed by URLSession, never read whole), signed over `bodySHA256` (its SHA-256).
    func uploadFile(_ request: URLRequest, file: URL, bodySHA256: String) async throws -> (Data, HTTPURLResponse) {
        try await proveBase()
        var request = request
        let signature = try proof?.sign(&request, bodySHA256: bodySHA256)
        let (data, response) = try await sent({ try await VaultHTTP.send(self.session, request, file: file) }, what: file.lastPathComponent)
        if let proof, let signature { try proof.accept(response, body: data, for: signature) }
        return (data, response)
    }

    static func copy(_ file: URL, range: Range<Int64>, to destination: URL) throws {
        let input = try FileHandle(forReadingFrom: file)
        defer { try? input.close() }
        FileManager.default.createFile(atPath: destination.path, contents: nil)
        let output = try FileHandle(forWritingTo: destination)
        defer { try? output.close() }
        try input.seek(toOffset: UInt64(range.lowerBound))
        var left = range.upperBound - range.lowerBound
        while left > 0, let chunk = try input.read(upToCount: Int(min(left, 4 << 20))), !chunk.isEmpty {
            try output.write(contentsOf: chunk)
            left -= Int64(chunk.count)
        }
    }
}

/// One Range download into a file: appends what arrives after the bytes already there (206 from where asked), or
/// starts the file again when the base sends the whole thing (200), and measures the speed as it goes.
final class RangeDownload: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    let file: URL
    let offset: Int64
    let expectedStart: Int64
    let progress: (@Sendable (VaultTransferProgress) -> Void)?
    private var handle: FileHandle?
    private var continuation: CheckedContinuation<Void, Error>?
    private let lock = NSLock()
    private(set) var status: Int?
    private(set) var transferred: Int64 = 0
    private(set) var errorBody = Data()
    private(set) var totalFromContentRange: Int64?
    /// The answer's `X-FindGood-Answer` and `Content-Range`, for checking it's the base's own (`VaultBaseProof`).
    private(set) var answer: String?
    private(set) var contentRange: String?
    private var hasher = ContentHash.Running()
    private var total: Int64?
    private var base: Int64 = 0
    private var started = Date()
    private var lastReport = Date.distantPast
    private var problem: Error?

    /// The SHA-256 of the body this answer brought: the bytes written for a 2xx, else the error's body.
    var bodySHA256: String { handleOpened ? hasher.hex : VaultHash.data(errorBody) }
    private var handleOpened = false

    /// Takes the file back to how it was before this answer (the bytes it had for a 206, nothing for a 200 that started
    /// it again), when bytes of this answer were written.
    func discardThisAnswer() {
        guard handleOpened, let handle = try? FileHandle(forWritingTo: file) else { return }
        defer { try? handle.close() }
        try? handle.truncate(atOffset: UInt64(base))
        transferred = 0
    }

    init(file: URL, offset: Int64, expectedStart: Int64, progress: (@Sendable (VaultTransferProgress) -> Void)?) {
        self.file = file; self.offset = offset; self.expectedStart = expectedStart; self.progress = progress
    }

    func run(_ task: URLSessionDataTask) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            lock.withLock { self.continuation = continuation }
            task.resume()
        }
    }

    /// A redirect is never followed (`VaultHTTP`): the 3xx comes back as the answer, and `download` refuses it.
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard let http = response as? HTTPURLResponse else { completionHandler(.cancel); return }
        status = http.statusCode
        let contentRange = http.value(forHTTPHeaderField: "Content-Range")
        self.contentRange = contentRange
        answer = http.value(forHTTPHeaderField: VaultAnswerSignature.header)
        if let contentRange, let slash = contentRange.lastIndex(of: "/") { totalFromContentRange = Int64(contentRange[contentRange.index(after: slash)...]) }
        guard (200..<300).contains(http.statusCode) else { completionHandler(.allow); return }
        do {
            let handle = try FileHandle(forWritingTo: file)
            if http.statusCode == 206 {
                // Only append when the base sends exactly from where the file ends.
                let start = contentRange.flatMap { $0.split(separator: " ").last?.split(separator: "-").first }.flatMap { Int64($0) }
                guard start == expectedStart else {
                    problem = VaultError.internal("The base sent a different stretch than was asked for.")
                    completionHandler(.cancel); return
                }
                try handle.seekToEnd()
                base = offset
            } else {
                try handle.truncate(atOffset: 0)
                base = 0
            }
            self.handle = handle
            handleOpened = true
            let length = http.expectedContentLength
            total = length >= 0 ? base + length : nil
            started = Date()
            completionHandler(.allow)
        } catch {
            problem = error
            completionHandler(.cancel)
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard let handle else { errorBody.append(data.prefix(max(0, (64 << 10) - errorBody.count))); return }
        do { try handle.write(contentsOf: data) } catch { problem = error; dataTask.cancel(); return }
        hasher.update(data)
        transferred += Int64(data.count)
        let now = Date()
        if let progress, now.timeIntervalSince(lastReport) > 0.25 {
            lastReport = now
            let seconds = max(0.001, now.timeIntervalSince(started))
            progress(VaultTransferProgress(bytesDone: base + transferred, bytesTotal: total, bytesPerSecond: Double(transferred) / seconds))
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        try? handle?.synchronize()
        try? handle?.close()
        handle = nil
        let seconds = max(0.001, Date().timeIntervalSince(started))
        if status.map({ (200..<300).contains($0) }) == true {
            progress?(VaultTransferProgress(bytesDone: base + transferred, bytesTotal: total, bytesPerSecond: Double(transferred) / seconds))
        }
        let continuation = lock.withLock { () -> CheckedContinuation<Void, Error>? in defer { self.continuation = nil }; return self.continuation }
        if let problem { continuation?.resume(throwing: problem) }
        else if let error { continuation?.resume(throwing: VaultError.unavailable("The download stopped: \(error.localizedDescription). Ask again to pick up where it stopped.")) }
        else { continuation?.resume() }
    }
}
