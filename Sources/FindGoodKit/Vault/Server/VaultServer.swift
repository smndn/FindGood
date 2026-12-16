import Foundation

/// The home base's service (docs/VAULT.md, docs/API.md): the vault's HTTP API and MCP on one port, run by
/// `findgood serve` and by the app's home base mode. Listens only on this Mac unless told otherwise.
public final class VaultServer: @unchecked Sendable {
    public struct Configuration: Sendable {
        public enum Listen: String, Sendable, CaseIterable {
            /// 127.0.0.1 only (the default).
            case local
            /// Every interface, but only this Mac, the local network and Tailscale may connect.
            case lan
            /// Every interface, anyone who can reach it (still needs a token).
            case all
        }

        public var libraries: [Library]
        public var name: String
        public var version: String
        public var port: UInt16
        public var listen: Listen
        /// Jobs, the change feed, known hashes and upload scratch: Application Support/FindGood/HomeBase by default.
        public var stateFolder: URL
        public var tokens: VaultTokens
        public var uploads: (any UploadReceiving)?
        public var journal: (any JournalApplying)?
        public var backup: (any BackupReporting)?
        public var previews: (any PreviewMaking)?
        /// How fast each route has been on this Mac, for ordering routes (`resolve`).
        public var routeSpeeds: RouteSpeeds = .shared
        /// How drives are found (tests pass their own).
        public var volumes: VolumeLookup = .system
        /// The base's own location id, when a library's `locations.json` doesn't list the base yet.
        public var baseLocationId = "loc_base"
        /// The biggest JSON body taken.
        public var jsonLimit: Int64 = 16 << 20
        /// The biggest upload chunk taken (chunks are 64 MB).
        public var chunkLimit: Int64 = 256 << 20
        /// The biggest single intake.
        public var intakeLimit: Int64 = 64 << 30
        /// How full the base's drives are, and the room kept free on each (`DiskSpace`): bodies spooled into the state
        /// folder and intakes filed into the Overlay library are refused (507) when they wouldn't fit.
        public var space: DiskSpace = .system
        /// Which way a connection came (`VaultPairingChannel`): pairing, which hands out a pass, is taken only over
        /// Tailscale or on this Mac itself. Tests stand in a LAN or Tailscale peer here.
        public var pairingChannel: VaultPairingChannel = .system

        public init(libraries: [Library], name: String = Host.current().localizedName ?? "FindGood base", version: String = VaultServer.version,
                    port: UInt16 = 7788, listen: Listen = .local, stateFolder: URL = VaultServer.defaultStateFolder, tokens: VaultTokens = VaultTokens(url: VaultTokens.defaultURL),
                    uploads: (any UploadReceiving)? = nil, journal: (any JournalApplying)? = nil, backup: (any BackupReporting)? = nil,
                    previews: (any PreviewMaking)? = nil) {
            self.libraries = libraries; self.name = name; self.version = version; self.port = port; self.listen = listen
            self.stateFolder = stateFolder; self.tokens = tokens; self.uploads = uploads; self.journal = journal; self.backup = backup; self.previews = previews
        }
    }

    public static var defaultStateFolder: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("FindGood", isDirectory: true).appendingPathComponent("HomeBase", isDirectory: true)
    }

    /// The app's version when running inside it, else the CLI's build.
    public static var version: String { Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev" }

    public let configuration: Configuration
    public let service: VaultService
    /// The SHA-256 of files and parts the base sends, for signing its answers (`VaultAnswerKey`).
    let fileHashes = VaultFileHashes()
    private var http: HTTPServer?
    public private(set) var port: UInt16?

    public init(configuration: Configuration) {
        self.configuration = configuration
        service = VaultService(configuration: configuration)
    }

    /// Starts listening. Returns the port (useful with port 0). First gives each library its permanent id and makes this
    /// base the one that counts revisions in it (`Library.claimRevisions`), carrying on above the change feed of a base
    /// from before the counter.
    ///
    /// A library it can't claim (its `revision.json` can't be read, say) stops it before it listens, with the plain words
    /// (`VaultError` code `cant_start`): a base that went on without counting would never tell mirrors what changed.
    @discardableResult
    public func start() async throws -> UInt16 {
        do {
            try service.claim(floor: VaultStateMigration.run(stateFolder: configuration.stateFolder, libraries: configuration.libraries))
        } catch {
            throw VaultError(status: 503, code: "cant_start", message: (error as? LocalizedError)?.errorDescription ?? "\(error)")
        }
        let tokens = configuration.tokens
        let (host, accepts): (String?, @Sendable (String) -> Bool) = switch configuration.listen {
        case .local: ("127.0.0.1", { _ in true })
        case .lan: (nil, HTTPServer.isNearby)
        case .all: (nil, { _ in true })
        }
        var options = HTTPServer.Options(host: host, port: configuration.port, spoolFolder: configuration.stateFolder.appendingPathComponent("incoming-bodies", isDirectory: true), accepts: accepts)
        options.space = configuration.space
        // Bodies left from a run that stopped mid-upload (only the server's own files; nothing else in the folder).
        HomeBaseHousekeeping.clearSpools(in: options.spoolFolder)
        let server = HTTPServer(router: routes(), options: options) { request, route in
            guard let scope = route.scope else { return nil }
            let header = request.header("authorization")
            // What a signature covers (`VaultRequestSignature`): the request line's target, the body's SHA-256 as the head
            // declares it (a request with no body signs the empty one), and the headers the base acts on (Content-Type,
            // Range, every X-FindGood-*), so one a relay added or changed never checks.
            let declared = request.header(route.bodyHashHeader)?.lowercased()
                ?? (request.bodyBytes == 0 ? VaultRequestSignature.emptyBodySHA256 : nil)
            let signed = VaultTokens.SignedRequest(method: request.method, target: request.target, bodySHA256: declared, headers: request.headers)
            let (result, answerKey): (Result<VaultTokens.Token, VaultError>, VaultAnswerKey?) = header == nil && route.tokenOptional
                ? (.failure(.unauthorized()), nil) : tokens.authenticate(header, scope: scope, request: signed)
            // The signature checked: every answer to it is signed (`HTTPConnection.signed`), a refusal too.
            request.answerKey = answerKey
            switch result {
            case .success(let token) where token.isLegacy:
                // Never let through (`authenticate` refuses it first): a pass from before signing does nothing.
                return VaultTokens.legacyRefusal
            case .failure(let error) where error.code == VaultTokens.legacyRefusal.code:
                // A pass from before signing may have been seen on the way: it can do nothing but be replaced, health
                // included (not taken as no token), until the Mac is paired again. Signed, so the Mac shows these words.
                return error
            case .success(let token):
                request.token = token
                // The body must then be the one signed (`HTTPConnection.bodyProblem`).
                if VaultRequestSignature.isSigned(header) { request.expectedBodySHA256 = declared }
                return nil
            case .failure(let error):
                return route.tokenOptional ? nil : error
            }
        }
        let port = try await server.start()
        http = server
        self.port = port
        return port
    }

    public func stop() {
        http?.stop()
        http = nil
        port = nil
    }

    // MARK: Routes

    func routes() -> HTTPRouter {
        let service = service
        let configuration = configuration
        var router = HTTPRouter()
        let fileHashes = fileHashes
        func add(_ method: String, _ pattern: String, _ scope: VaultScope?, tokenOptional: Bool = false, limit: Int64? = nil, streams: Bool = false,
                 bodyHash: String = VaultRequestSignature.bodyHeader, beforeBody: (@Sendable (HTTPRequest) -> VaultError?)? = nil,
                 _ handler: @escaping @Sendable (HTTPRequest) async throws -> HTTPResponse) {
            // A signed request's answer is signed over its body (`VaultAnswerKey`): a file's SHA-256 is the one the route
            // knows for exactly those bytes, else it's read once here (and kept while the file stays as it is).
            let signing: @Sendable (HTTPRequest) async throws -> HTTPResponse = { request in
                var response: HTTPResponse
                do { response = try await handler(request) } catch { response = .error(error) }
                if request.answerKey != nil, response.bodySHA256 == nil, case .file(let url, let offset, let length) = response.body {
                    do { response.bodySHA256 = try await fileHashes.sha256(url, offset: offset, length: length) } catch {
                        response = .error(VaultError.notFound("That file isn't there any more."))
                    }
                }
                return response
            }
            router.add(HTTPRoute(method, pattern, scope: scope, tokenOptional: tokenOptional, bodyLimit: limit ?? configuration.jsonLimit, streamsBody: streams,
                                 bodyHashHeader: bodyHash, beforeBody: beforeBody, handler: signing))
        }
        @Sendable func base(_ request: HTTPRequest) -> String? { request.header("host").map { "http://\($0)" } }
        @Sendable func clipId(_ request: HTTPRequest) -> String { request.params["id"] ?? "" }

        add("GET", "/v1/health", .read, tokenOptional: true) { request in
            .json(await service.health(scopes: request.token?.scopes))
        }
        // Pairing (`VaultPairing`): the device proves it knows the code; the new token goes back sealed with a key only
        // the code gives, with a proof over the exchange. Neither the code nor the token crosses the network.
        // The code is short enough to try every one offline against a proof that was seen, so a pairing is taken only
        // over Tailscale or on this Mac itself, judged by the connection's own addresses (`VaultPairingChannel`), before
        // the body is read, and a refused one never counts as a wrong code.
        let channel = configuration.pairingChannel
        add("POST", "/v1/pair", nil, limit: 4096, beforeBody: { request in
            channel.refusal(remote: request.remote, local: request.local)
        }) { request in
            if let refusal = channel.refusal(remote: request.remote, local: request.local) { throw refusal }
            if let fields = (try? JSONSerialization.jsonObject(with: request.body)) as? [String: Any], fields["code"] != nil, fields["codeProof"] == nil {
                throw VaultError.badRequest("This FindGood is older than the home base: update it, then pair again. (Pairing never sends the code itself now.)")
            }
            let body = try request.json(VaultPairRequest.self)
            guard VaultTrust.isNonce(body.nonce) else { throw VaultError.badRequest("nonce is 32 to 128 hex characters (lowercase).") }
            guard VaultHash.isHex(body.codeProof) else { throw VaultError.badRequest("codeProof is 64 hex characters.") }
            // The token's kind is the code's (`makePairCode`), never what the request says; a request that says another is
            // refused (`wrong_kind`).
            // Wrong codes from an address slow it down (429), never cancel a waiting code (`VaultTokens.PairingThrottle`).
            let (secret, token, codeKey) = try configuration.tokens.pair(codeProof: body.codeProof, nonce: body.nonce, deviceName: body.deviceName,
                                                                          asking: body.scopes, kind: body.kind, source: request.remote ?? "unknown")
            let kind = token.effectiveKind
            let baseNonce = VaultTrust.makeNonce()
            let transcript = VaultPairing.transcript(deviceNonce: body.nonce, baseNonce: baseNonce, baseId: configuration.baseLocationId,
                                                     tokenId: token.id, kind: kind, scopes: token.scopes, name: token.name, base: configuration.name)
            let (sealed, proof) = try VaultPairing.seal(token: secret, codeKey: codeKey, deviceNonce: body.nonce, baseNonce: baseNonce, transcript: transcript)
            return .json(VaultPairAnswer(tokenId: token.id, name: token.name, scopes: token.scopes, kind: kind, base: configuration.name,
                                         baseId: configuration.baseLocationId, nonce: baseNonce, sealedToken: sealed, proof: proof), status: 201)
        }
        // No token: a client proves the base before it sends anything (`VaultTrust`).
        add("POST", "/v1/hello", nil, limit: 4096) { request in
            let body = try request.json(VaultHelloRequest.self)
            guard VaultTrust.isNonce(body.nonce) else { throw VaultError.badRequest("nonce is 32 to 128 hex characters (lowercase).") }
            guard VaultHash.isHex(body.keyId), let (token, key) = configuration.tokens.list().lazy
                .compactMap({ token in VaultTrust.key(hash: token.hash).map { (token, $0) } })
                .first(where: { VaultTrust.same(VaultTrust.keyId(key: $0.1), body.keyId.lowercased()) }) else {
                throw VaultError.unauthorized("That key isn't paired with this base.")
            }
            return .json(VaultHelloResult(baseId: configuration.baseLocationId, tokenId: token.id,
                                          proof: VaultTrust.proof(key: key, nonce: body.nonce, baseId: configuration.baseLocationId, tokenId: token.id)))
        }
        add("GET", "/v1/libraries", .read) { _ in .json(try await service.libraries()) }
        add("POST", "/v1/search", .read) { request in .json(try await service.search(try request.json(VaultSearchRequest.self))) }
        add("GET", "/v1/facets", .read) { request in .json(try await service.facets(library: request.query["library"])) }
        add("GET", "/v1/clips/{id}", .read) { request in
            .json(try await service.clip(clipId(request), detail: ["1", "true", "yes"].contains(request.query["detail"] ?? "")))
        }
        add("GET", "/v1/clips/{id}/sheet/{page}", .read) { request in
            let raw = request.params["page"] ?? "1"
            guard let page = Int(raw.hasSuffix(".jpg") ? String(raw.dropLast(4)) : raw), page >= 1 else { throw VaultError.badRequest("A sheet page is a number: 1.jpg, 2.jpg…") }
            return .file(try service.sheetFile(clipId(request), page: page), type: "image/jpeg", range: request.header("range"))
        }
        add("GET", "/v1/clips/{id}/transcript", .read) { request in .json(try await service.transcript(clipId(request))) }
        add("GET", "/v1/clips/{id}/original", .original) { request in
            let file = try service.original(clipId(request))
            var response = HTTPResponse.file(file, type: VaultService.contentType(file), range: request.header("range"),
                                             extraHeaders: [("Content-Disposition", Self.contentDisposition(file.lastPathComponent))])
            // The whole file: its known SHA-256, so it isn't read twice before it's sent.
            if response.status == 200 { response.bodySHA256 = service.knownSHA256(clipId(request), file: file) }
            return response
        }
        add("GET", "/v1/clips/{id}/preview", .preview) { request in
            let file = try await service.preview(clipId(request))
            return .file(file, type: VaultService.contentType(file), range: request.header("range"))
        }
        add("POST", "/v1/resolve", .read) { request in
            .json(try await service.resolve(try request.json(VaultResolveRequest.self), baseAddress: base(request)))
        }
        add("POST", "/v1/clips/{id}/export", .original) { request in
            .json(try await service.export(clipId(request), try request.json(VaultExportRequest.self)), status: 202)
        }
        add("GET", "/v1/jobs/{id}", .read) { request in .json(try await service.job(request.params["id"] ?? "")) }
        add("GET", "/v1/jobs/{id}/result", .original) { request in
            let id = request.params["id"] ?? ""
            let (file, type, sha256) = try service.jobResult(id)
            // Kept until it is a day old, however it is read (in parts, again, resumed): never removed on a read.
            var response = HTTPResponse.file(file, type: type, range: request.header("range"))
            // The whole export: the SHA-256 the job worked out when it made it.
            if response.status == 200 { response.bodySHA256 = sha256 }
            return response
        }
        add("POST", "/v1/clips/{id}/usage", .suggest) { request in
            .json(try await service.recordUse(clipId(request), try request.json(VaultUsageRequest.self)))
        }
        add("POST", "/v1/clips/{id}/suggest", .suggest) { request in
            .json(try service.suggest(clipId(request), try request.json(VaultSuggestion.self), from: request.token?.name ?? "unknown"), status: 202)
        }
        add("GET", "/v1/changes", .read) { request in
            let since = Int(request.query["since"] ?? "0") ?? 0
            return .json(try service.changes(since: since, limit: Int(request.query["limit"] ?? "") ?? 1000, library: request.query["library"],
                                             after: request.query["after"], detail: ["1", "true", "yes"].contains(request.query["detail"] ?? "")))
        }
        // Refused before the body is read when the Overlay library's drive has no room for it.
        add("POST", "/v1/intake", .intake, limit: configuration.intakeLimit, streams: true, beforeBody: { request in
            service.intakeSpaceProblem(bytes: request.bodyBytes, library: Self.intakeLibraryHint(request))
        }) { request in
            try await Self.intake(request, service: service)
        }

        // Parts the other streams provide.
        add("POST", "/v1/uploads", .intake) { request in
            guard let uploads = configuration.uploads else { throw VaultError.notYet() }
            guard let token = request.token else { throw VaultError.unauthorized() }
            return .json(Self.signed(try await uploads.start(try request.json(UploadCreateRequest.self), from: token), for: token), status: 201)
        }
        // A chunk's signature covers its X-Chunk-SHA256 (checked against the bytes below), so it isn't hashed twice.
        add("PUT", "/v1/uploads/{id}/chunks/{n}", .intake, limit: configuration.chunkLimit, streams: true,
            bodyHash: IngestWire.chunkHashHeader) { request in
            guard let uploads = configuration.uploads else { throw VaultError.notYet() }
            guard let token = request.token else { throw VaultError.unauthorized() }
            guard let index = Int(request.params["n"] ?? ""), index >= 0 else { throw VaultError.badRequest("A chunk number is 0 or more.") }
            guard let wanted = request.header("x-chunk-sha256")?.lowercased(), VaultHash.isHex(wanted) else {
                throw VaultError.badRequest("Send the chunk's SHA-256 in X-Chunk-SHA256 (64 hex characters).")
            }
            if request.bodyBytes == 0 {
                // An empty file's one chunk: no body was spooled, so the receiver gets an empty file of its own.
                guard wanted == VaultHash.data(Data()) else {
                    throw VaultError.unprocessable("Chunk \(index) arrived damaged (its SHA-256 doesn't match): send it again.")
                }
                return .json(Self.signed(try await Self.withEmptyFile(in: configuration.stateFolder) { file in
                    try await uploads.receiveChunk(upload: request.params["id"] ?? "", index: index, file: file, sha256: wanted, from: token)
                }, for: token))
            }
            guard let file = request.bodyFile, let arrived = request.bodySHA256 else { throw VaultError.badRequest("The chunk was empty.") }
            guard arrived == wanted else { throw VaultError.unprocessable("Chunk \(index) arrived damaged (its SHA-256 doesn't match): send it again.") }
            return .json(Self.signed(try await uploads.receiveChunk(upload: request.params["id"] ?? "", index: index, file: file, sha256: arrived, from: token),
                                     for: token))
        }
        add("POST", "/v1/uploads/{id}/finish", .intake) { request in
            guard let uploads = configuration.uploads else { throw VaultError.notYet() }
            guard let token = request.token else { throw VaultError.unauthorized() }
            return .json(Self.signed(try await uploads.finish(upload: request.params["id"] ?? "", try request.json(UploadFinishRequest.self), from: token),
                                     for: token))
        }
        add("GET", "/v1/uploads/{id}", .intake) { request in
            guard let uploads = configuration.uploads else { throw VaultError.notYet() }
            guard let token = request.token else { throw VaultError.unauthorized() }
            return .json(Self.signed(try await uploads.status(upload: request.params["id"] ?? "", from: token), for: token))
        }
        add("POST", "/v1/journal", .mirror) { request in
            guard let journal = configuration.journal else { throw VaultError.notYet() }
            guard let token = request.token else { throw VaultError.unauthorized() }
            return .json(try await journal.apply(try request.json(VaultJournalBatch.self), from: token))
        }
        add("GET", "/v1/backup", .read) { _ in
            guard let backup = configuration.backup else { throw VaultError.notYet() }
            return .json(try await backup.backupStatus())
        }
        add("POST", "/mcp", .read) { request in
            let token = request.token
            let mcp = VaultMCP(calls: VaultTokenCalls(service: service, token: token, baseAddress: base(request)), allows: { token?.allows($0) ?? false },
                               localFiles: false, version: configuration.version)
            let body = request.body
            guard let answer = await mcp.handle(body) else { return HTTPResponse(status: 202) }
            return .data(answer, type: "application/json")
        }
        add("GET", "/mcp", .read) { _ in
            HTTPResponse.error(VaultError(status: 405, code: "method_not_allowed", message: "This base answers MCP with plain JSON: POST /mcp."))
        }
        return router
    }

    /// The status with its receipt signed with the uploading token's key (`ArrivalReceipt.signed`): only the base, which
    /// keeps that key, can say footage arrived.
    static func signed(_ status: UploadStatus, for token: VaultTokens.Token) -> UploadStatus {
        guard let receipt = status.receipt else { return status }
        var status = status
        // Never with a legacy pass (whoever saw it could sign the same), even if one got this far.
        guard !token.isLegacy, let key = VaultTrust.key(hash: token.hash) else {
            status.receipt?.signature = nil
            return status
        }
        status.receipt = receipt.signed(key: key)
        return status
    }

    /// Runs `body` with a new empty file in the server's spool folder, removed after.
    static func withEmptyFile<T>(in stateFolder: URL, _ body: (URL) async throws -> T) async throws -> T {
        let folder = stateFolder.appendingPathComponent("incoming-bodies", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("body-\(UUID().uuidString)")
        guard FileManager.default.createFile(atPath: file.path, contents: Data()) else {
            throw VaultError.unavailable("The base has nowhere to put that upload.")
        }
        defer { try? FileManager.default.removeItem(at: file) }
        return try await body(file)
    }

    /// `POST /v1/intake`: the file as the whole body with its provenance in `X-FindGood-Provenance` (JSON, or base64 of
    /// JSON), or `multipart/form-data` with a `provenance` part (JSON) and a `file` part.
    static func intake(_ request: HTTPRequest, service: VaultService) async throws -> HTTPResponse {
        let from = request.token?.name ?? "unknown"
        guard let body = request.bodyFile, request.bodyBytes > 0 else {
            throw VaultError.notYet("This base can't fetch addresses yet: send the file itself.")
        }
        let type = request.header("content-type") ?? ""
        if type.lowercased().hasPrefix("multipart/form-data") {
            guard let boundary = Multipart.boundary(type) else { throw VaultError.badRequest("The multipart body has no boundary.") }
            let parts = try Multipart.parts(of: body, boundary: boundary)
            guard let provenancePart = parts.first(where: { $0.name == "provenance" }), let filePart = parts.first(where: { $0.name == "file" }) else {
                throw VaultError.badRequest("Send two parts: “provenance” (JSON) and “file”.")
            }
            guard provenancePart.length <= 1 << 20 else { throw VaultError.tooLarge("The provenance part is too big.") }
            var json = try Multipart.read(provenancePart, from: body)
            // The file part's own name stands in when the provenance doesn't give one.
            if let name = filePart.fileName, var fields = (try? JSONSerialization.jsonObject(with: json)) as? [String: Any],
               (fields["fileName"] as? String ?? "").isEmpty {
                fields["fileName"] = name
                json = try JSONSerialization.data(withJSONObject: fields)
            }
            let provenance = try decodeProvenance(json)
            let extracted = body.deletingLastPathComponent().appendingPathComponent("intake-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: extracted) }
            let hash = try Multipart.copy(filePart, from: body, to: extracted)
            return .json(try await service.intakeInBackground(file: extracted, sha256: hash, provenance: provenance, from: from), status: 201)
        }
        guard let header = request.header("x-findgood-provenance") else {
            throw VaultError.badRequest("Say where it came from: X-FindGood-Provenance (JSON with at least fileName), or send multipart.")
        }
        let provenance = try decodeProvenance(Data(header.utf8))
        return .json(try await service.intakeInBackground(file: body, sha256: request.bodySHA256, provenance: provenance, from: from), status: 201)
    }

    /// `Content-Disposition` for a file sent inline (RFC 6266): `filename` is the name in plain printable ASCII (anything
    /// else, `"` and `\` become `_`), and `filename*` (RFC 5987) the exact name, UTF-8 and percent-encoded. Nothing in a
    /// file's name (APFS allows CR and LF) can end the header or start another.
    static func contentDisposition(_ name: String) -> String {
        let plain = String(String.UnicodeScalarView(name.unicodeScalars.map { scalar -> Unicode.Scalar in
            (0x20..<0x7f).contains(scalar.value) && scalar != "\"" && scalar != "\\" ? scalar : "_"
        }))
        // RFC 5987 attr-char: letters, digits and !#$&+-.^_`|~; every other byte is %XX.
        let attr = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789!#$&+-.^_`|~")
        let exact = name.addingPercentEncoding(withAllowedCharacters: attr) ?? plain.addingPercentEncoding(withAllowedCharacters: attr) ?? "file"
        return "inline; filename=\"\(plain)\"; filename*=UTF-8''\(exact)"
    }

    /// The library an intake names in its `X-FindGood-Provenance` header, when it does (a multipart body's is only known
    /// once it is read; the default Overlay library is asked about then).
    static func intakeLibraryHint(_ request: HTTPRequest) -> String? {
        guard let header = request.header("x-findgood-provenance") else { return nil }
        return (try? decodeProvenance(Data(header.utf8)))?.library
    }

    static func decodeProvenance(_ data: Data) throws -> VaultIntakeProvenance {
        var raw = data
        let text = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !text.hasPrefix("{") {
            let b64 = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
            let padded = b64 + String(repeating: "=", count: (4 - b64.count % 4) % 4)
            guard let decoded = Data(base64Encoded: padded) else { throw VaultError.badRequest("The provenance isn't JSON or base64 JSON.") }
            raw = decoded
        }
        do { return try VaultJSON.decoder.decode(VaultIntakeProvenance.self, from: raw) } catch {
            throw VaultError.badRequest("The provenance couldn't be read: \(VaultJSON.describe(error))")
        }
    }
}

/// The service's calls under one token's name (suggestions and intakes say who sent them; resolve knows the base's
/// address), for the MCP tools behind `POST /mcp`.
struct VaultTokenCalls: VaultCalls {
    let service: VaultService
    let token: VaultTokens.Token?
    let baseAddress: String?
    var who: String { token?.name ?? "unknown" }
    func libraries() async throws -> [VaultLibrarySummary] { try await service.libraries() }
    func search(_ request: VaultSearchRequest) async throws -> VaultSearchResult { try await service.search(request) }
    func clip(_ id: String, detail: Bool) async throws -> VaultClip { try await service.clip(id, detail: detail) }
    func sheet(_ id: String, page: Int) async throws -> Data { try await service.sheet(id, page: page) }
    func transcript(_ id: String) async throws -> VaultTranscript { try await service.transcript(id) }
    func resolve(_ request: VaultResolveRequest) async throws -> RouteChoice { try await service.resolve(request, baseAddress: baseAddress) }
    func export(_ id: String, _ request: VaultExportRequest) async throws -> VaultJob { try await service.export(id, request) }
    func job(_ id: String) async throws -> VaultJob { try await service.job(id) }
    func intake(file: URL, provenance: VaultIntakeProvenance) async throws -> VaultIntakeResult {
        try await service.intakeInBackground(file: file, sha256: nil, provenance: provenance, from: who)
    }
    func recordUse(_ id: String, _ use: VaultUsageRequest) async throws -> VaultUsageResult { try await service.recordUse(id, use) }
    func suggest(_ id: String, _ suggestion: VaultSuggestion) async throws -> VaultSuggestResult { try service.suggest(id, suggestion, from: who) }
}

/// `multipart/form-data` read from a file on disk, a megabyte at a time: where each part's bytes are, never all of it in memory.
enum Multipart {
    struct Part {
        var name: String?
        var fileName: String?
        var contentType: String?
        var offset: Int64
        var length: Int64
    }

    static func boundary(_ contentType: String) -> String? {
        for piece in contentType.split(separator: ";") {
            let kv = piece.trimmingCharacters(in: .whitespaces).split(separator: "=", maxSplits: 1)
            if kv.count == 2, kv[0].lowercased() == "boundary" { return kv[1].trimmingCharacters(in: CharacterSet(charactersIn: "\"")) }
        }
        return nil
    }

    static func parts(of file: URL, boundary: String) throws -> [Part] {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        let size = Int64(try handle.seekToEnd())
        let delimiter = Data("\r\n--\(boundary)".utf8)
        // Every place the delimiter starts; the first boundary has no CRLF before it, so look for it at 0 on its own.
        var marks: [Int64] = []
        try handle.seek(toOffset: 0)
        let opening = Data("--\(boundary)".utf8)
        guard try handle.read(upToCount: opening.count) == opening else { throw VaultError.badRequest("The multipart body doesn't start with its boundary.") }
        marks.append(-2)   // as if "\r\n" came before it
        var position: Int64 = 0
        let window = 1 << 20
        while position < size {
            try handle.seek(toOffset: UInt64(position))
            guard let chunk = try handle.read(upToCount: window + delimiter.count), !chunk.isEmpty else { break }
            var from = chunk.startIndex
            while let found = chunk.range(of: delimiter, in: from..<chunk.endIndex) {
                let at = position + Int64(found.lowerBound - chunk.startIndex)
                if at < position + Int64(window), marks.last != at { marks.append(at) }
                from = found.upperBound
            }
            position += Int64(window)
        }
        var parts: [Part] = []
        for (a, b) in zip(marks, marks.dropFirst()) {
            let start = a + Int64(delimiter.count)          // just after the boundary
            try handle.seek(toOffset: UInt64(start))
            guard let peek = try handle.read(upToCount: 16 << 10) else { continue }
            if peek.starts(with: Data("--".utf8)) { break }   // the closing boundary
            guard let headEnd = peek.range(of: Data("\r\n\r\n".utf8)) else { throw VaultError.badRequest("A multipart part's headers are too long or unfinished.") }
            let headText = String(data: peek[peek.startIndex..<headEnd.lowerBound], encoding: .utf8) ?? ""
            var part = Part(offset: start + Int64(headEnd.upperBound - peek.startIndex), length: 0)
            part.length = b - part.offset
            for line in headText.components(separatedBy: "\r\n") {
                let lower = line.lowercased()
                if lower.hasPrefix("content-disposition:") {
                    part.name = value("name", in: line)
                    part.fileName = value("filename", in: line)
                } else if lower.hasPrefix("content-type:") {
                    part.contentType = line.split(separator: ":", maxSplits: 1).last.map { $0.trimmingCharacters(in: .whitespaces) }
                }
            }
            guard part.length >= 0 else { continue }
            parts.append(part)
        }
        return parts
    }

    private static func value(_ key: String, in line: String) -> String? {
        for piece in line.split(separator: ";") {
            let kv = piece.trimmingCharacters(in: .whitespaces).split(separator: "=", maxSplits: 1)
            if kv.count == 2, kv[0].lowercased() == key { return kv[1].trimmingCharacters(in: CharacterSet(charactersIn: "\"")) }
        }
        return nil
    }

    static func read(_ part: Part, from file: URL) throws -> Data {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        try handle.seek(toOffset: UInt64(part.offset))
        return try handle.read(upToCount: Int(part.length)) ?? Data()
    }

    /// Copies the part's bytes to `destination`; returns their SHA-256.
    static func copy(_ part: Part, from file: URL, to destination: URL) throws -> String {
        let input = try FileHandle(forReadingFrom: file)
        defer { try? input.close() }
        FileManager.default.createFile(atPath: destination.path, contents: nil)
        let output = try FileHandle(forWritingTo: destination)
        defer { try? output.close() }
        try input.seek(toOffset: UInt64(part.offset))
        var left = part.length
        var hasher = ContentHash.Running()
        while left > 0 {
            guard let chunk = try input.read(upToCount: Int(min(left, 4 << 20))), !chunk.isEmpty else { break }
            try output.write(contentsOf: chunk)
            hasher.update(chunk)
            left -= Int64(chunk.count)
        }
        return hasher.hex
    }
}
