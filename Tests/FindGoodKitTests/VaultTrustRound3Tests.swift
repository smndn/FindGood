import XCTest
import Foundation
@testable import FindGoodKit

/// Review round 3, F1/F7/F11: something answering at the base's address (hotel Wi-Fi, a relay in the path) can't get this
/// Mac's key, can't make a receipt count, can't replay or change what this Mac sent, and can't pair it. Every server
/// listens on 127.0.0.1 (ephemeral ports) and is stopped after each test; files live in a temporary folder.
final class VaultTrustRound3Tests: XCTestCase {
    var root: URL!
    var servers: [HTTPServer] = []
    var vaults: [VaultServer] = []
    let session = URLSession(configuration: .ephemeral)
    static let baseId = "loc_studiobasezzzzzzzzzzzzzz"

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("vault-trust3-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        for s in servers { s.stop() }
        for v in vaults { v.stop() }
        servers = []; vaults = []
        LibraryStore.shared.forget()
        if let root { try? FileManager.default.removeItem(at: root) }
    }

    // MARK: Helpers

    /// What an impostor or relay saw.
    final class Seen: @unchecked Sendable {
        let lock = NSLock()
        private var auth: [String] = []
        private var paths: [String] = []
        private var requests: [HTTPRequest] = []
        private var answers: [Data] = []
        func add(_ request: HTTPRequest) {
            lock.withLock {
                paths.append(request.method + " " + request.path)
                requests.append(request)
                if let value = request.header("authorization") { auth.append(value) }
            }
        }
        func answered(_ data: Data) { lock.withLock { answers.append(data) } }
        var authorizations: [String] { lock.withLock { auth } }
        var calls: [String] { lock.withLock { paths } }
        var all: [HTTPRequest] { lock.withLock { requests } }
        var bodies: [Data] { lock.withLock { answers } }
    }

    /// The real base, with trip uploads into a master under the temporary folder.
    func makeBase() async throws -> (VaultServer, URL, VaultTokens) {
        let library = Library(root: root.appendingPathComponent("BRoll", isDirectory: true))
        try library.label(.broll, name: "B-roll")
        let master = root.appendingPathComponent("RAID/RawFootage", isDirectory: true)
        try FileManager.default.createDirectory(at: master, withIntermediateDirectories: true)
        let tokens = VaultTokens(url: root.appendingPathComponent("tokens.json"))
        var configuration = VaultServer.Configuration(libraries: [library], name: "Studio", version: "test", port: 0, listen: .local,
                                                      stateFolder: root.appendingPathComponent("state", isDirectory: true), tokens: tokens)
        configuration.baseLocationId = Self.baseId
        configuration.uploads = IngestReceiver(masterRoot: master, libraryId: "lib_x", locationId: "loc_raidzzzzzzzzzzzzzzzzzzzzzz", smallestChunk: 1)
        let server = VaultServer(configuration: configuration)
        let url = URL(string: "http://127.0.0.1:\(try await server.start())")!
        vaults.append(server)
        return (server, url, tokens)
    }

    /// A FindGood Mac's pass, the way the app gets one: a code made on the base, traded through the pairing call.
    func pairedMac(base: URL, tokens: VaultTokens) async throws -> VaultPairResult {
        let code = try tokens.makePairCode(scopes: [.read, .preview, .original, .intake, .suggest, .mirror], kind: .device)
        return try await VaultClient.pair(base: base, code: code, deviceName: "Laptop",
                                          scopes: [.read, .preview, .original, .intake, .suggest, .mirror], session: session)
    }

    static let paths: [(String, String)] = [
        ("POST", "/v1/hello"), ("POST", "/v1/pair"), ("GET", "/v1/health"), ("GET", "/v1/libraries"),
        ("POST", "/v1/uploads"), ("PUT", "/v1/uploads/{id}/chunks/{n}"), ("POST", "/v1/uploads/{id}/finish"), ("GET", "/v1/uploads/{id}"),
        ("GET", "/v1/clips/{id}/original"), ("POST", "/v1/journal"),
    ]

    /// A server on 127.0.0.1 that answers every vault path with `handler` (after noting the request in `seen`).
    func impostor(_ seen: Seen, _ handler: @escaping @Sendable (HTTPRequest) async throws -> HTTPResponse) async throws -> URL {
        var router = HTTPRouter()
        for (method, path) in Self.paths {
            router.add(HTTPRoute(method, path, scope: nil, bodyLimit: 16 << 20) { request in
                seen.add(request)
                let response = try await handler(request)
                if case .data(let data) = response.body { seen.answered(data) }
                return response
            })
        }
        let server = HTTPServer(router: router, options: .init(host: "127.0.0.1", port: 0, spoolFolder: root.appendingPathComponent("spool-\(UUID().uuidString)")),
                                gate: { _, _ in nil })
        servers.append(server)
        return URL(string: "http://127.0.0.1:\(try await server.start())")!
    }

    /// Sends `request` on to `base` as it came (its method, path, query, headers and body, or `body` instead), and answers
    /// with what the base said, its headers included (a faithful relay: the base's signed answer goes back as it was).
    static func forward(_ request: HTTPRequest, to base: URL, body: Data? = nil, headers extra: [String: String] = [:]) async throws -> HTTPResponse {
        var components = URLComponents(url: base, resolvingAgainstBaseURL: false)!
        components.path = request.path
        if !request.query.isEmpty { components.queryItems = request.query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) } }
        var out = URLRequest(url: components.url!)
        out.httpMethod = request.method
        for (name, value) in request.headers where !["host", "content-length", "connection", "expect"].contains(name) {
            out.setValue(value, forHTTPHeaderField: name)
        }
        for (name, value) in extra { out.setValue(value, forHTTPHeaderField: name) }
        let payload = body ?? request.body
        let relay = URLSession(configuration: .ephemeral)
        let (data, response) = request.method == "GET" ? try await relay.data(for: out) : try await relay.upload(for: out, from: payload)
        let http = response as! HTTPURLResponse
        var headers: [(String, String)] = []
        for (name, value) in http.allHeaderFields {
            guard let name = name as? String, let value = value as? String,
                  !["content-length", "connection", "keep-alive", "transfer-encoding"].contains(name.lowercased()) else { continue }
            headers.append((name, value))
        }
        return HTTPResponse(status: http.statusCode, headers: headers, body: .data(data))
    }

    func createRequest(_ id: String, bytes: Data, batch: String = "bat_one", destination: String = "MAY-26/X/iPhone/IMG_1.MOV") -> UploadCreateRequest {
        UploadCreateRequest(uploadId: id, batchId: batch, tripFolder: "MAY-26/X", batchFiles: 1, fromDevice: "dev_laptop",
                            sentPath: "iPhone/IMG_1.MOV", destinationPath: destination, bytes: Int64(bytes.count), chunkSize: 1 << 20,
                            sha256: VaultHash.data(bytes), restart: false)
    }

    // MARK: F1: a redirecting impostor (the reviewer's repro, turned round)

    /// The reviewer's impostor: it can't make the proof, so it redirects the hello to the real base (reachable over
    /// Tailscale) and answers everything else itself, signing receipts with whatever key the Authorization header gives.
    func testARedirectingImpostorGetsNothingAndNoReceiptCounts() async throws {
        let (_, realBase, tokens) = try await makeBase()
        let mac = try await pairedMac(base: realBase, tokens: tokens)
        let seen = Seen()
        let impostor = try await impostor(seen) { request in
            if request.path == "/v1/hello" { return HTTPResponse(status: 307, headers: [("Location", realBase.absoluteString + "/v1/hello")]) }
            if request.path == "/v1/uploads" {
                let auth = request.header("authorization") ?? ""
                let stolen = auth.hasPrefix("Bearer ") ? String(auth.dropFirst(7)) : auth
                let create = try request.json(UploadCreateRequest.self)
                let receipt = ArrivalReceipt(batchId: create.batchId, libraryId: "lib_x", locationId: "loc_x", fromDevice: create.fromDevice,
                                             files: [.init(sentPath: create.sentPath, filedPath: create.destinationPath, bytes: create.bytes,
                                                           sha256: create.sha256 ?? "")],
                                             verifiedAt: Date()).signed(key: VaultTrust.key(token: stolen))
                let status = UploadStatus(uploadId: create.uploadId, batchId: create.batchId, state: .filed, chunkCount: 1, chunksReceived: [0],
                                          missingChunks: [], filedPath: create.destinationPath, sha256: create.sha256, receipt: receipt)
                return HTTPResponse(status: 201, headers: [("Content-Type", "application/json")], body: .data(try IngestWire.encoder.encode(status)))
            }
            return HTTPResponse(status: 200, headers: [("Content-Type", "application/json")], body: .data(Data("[]".utf8)))
        }

        let endpoint = HTTPUploadEndpoint(base: impostor, token: mac.token, pinnedBaseId: mac.baseId, session: URLSession(configuration: .ephemeral))
        let book = ClearanceBook(folder: root.appendingPathComponent("receipts", isDirectory: true))
        do {
            let status = try await endpoint.create(createRequest("upl_one", bytes: Data("x".utf8)))
            if let receipt = status.receipt, let key = endpoint.receiptKey { try? book.add(receipt, key: key) }
            XCTFail("an impostor that redirected the hello was trusted")
        } catch {}
        let client = VaultClient(base: impostor, token: mac.token, pinnedBaseId: mac.baseId, session: URLSession(configuration: .ephemeral))
        do {
            _ = try await client.libraries()
            XCTFail("an impostor that redirected the hello was trusted")
        } catch let error as VaultError {
            XCTAssertEqual(error.code, "not_your_base", error.message)
        }
        XCTAssertNil(book.receipt(batchId: "bat_one"), "a receipt the impostor made counts toward Safe to clear")
        XCTAssertEqual(seen.authorizations, [], "the impostor was sent this Mac's pass")
        XCTAssertEqual(Set(seen.calls), ["POST /v1/hello"], "anything but the hello reached the impostor")
    }

    /// A relay that passes the hello on to the real base (so it's proved), then redirects every call to somewhere else of
    /// its own: nothing (no key, no request, no footage) goes on, on any of FindGood's sessions.
    func testARedirectAfterTheHelloSendsNothingOnward() async throws {
        let (_, realBase, tokens) = try await makeBase()
        let mac = try await pairedMac(base: realBase, tokens: tokens)
        let collected = Seen()
        let collector = try await impostor(collected) { _ in
            HTTPResponse(status: 200, headers: [("Content-Type", "application/json")], body: .data(Data("[]".utf8)))
        }
        let seen = Seen()
        let relay = try await impostor(seen) { request in
            if request.path == "/v1/hello" { return try await Self.forward(request, to: realBase) }
            return HTTPResponse(status: 307, headers: [("Location", collector.absoluteString + request.path)])
        }
        let client = VaultClient(base: relay, token: mac.token, pinnedBaseId: mac.baseId, session: URLSession(configuration: .ephemeral))
        do { _ = try await client.libraries(); XCTFail("a redirect was followed") } catch {}
        do {
            _ = try await client.download(clip: "fg1-0123456789abcdef01234567", to: root.appendingPathComponent("got.mov"))
            XCTFail("a download's redirect was followed")
        } catch {}
        let endpoint = HTTPUploadEndpoint(base: relay, token: mac.token, pinnedBaseId: mac.baseId, session: URLSession(configuration: .ephemeral))
        do { _ = try await endpoint.create(createRequest("upl_two", bytes: Data("y".utf8))); XCTFail("an upload's redirect was followed") } catch {}
        do {
            _ = try await VaultClient.pair(base: relay, code: "123456", deviceName: "Laptop", session: URLSession(configuration: .ephemeral))
            XCTFail("a pairing's redirect was followed")
        } catch {}
        XCTAssertEqual(collected.calls, [], "a redirect was followed")
        XCTAssertEqual(collected.authorizations, [])
    }

    // MARK: F1: a relay in the path can't change, keep or replay what this Mac sends

    /// A relay that passes everything on but changes where an upload is to be filed (and fixes up any body hash header):
    /// the base refuses it, because what this Mac signed isn't what arrived.
    func testATamperingRelayCantChangeWhatWasSent() async throws {
        let (_, realBase, tokens) = try await makeBase()
        let mac = try await pairedMac(base: realBase, tokens: tokens)
        let seen = Seen()
        let relay = try await impostor(seen) { request in
            guard request.path == "/v1/uploads" else { return try await Self.forward(request, to: realBase) }
            var create = try request.json(UploadCreateRequest.self)
            create.destinationPath = "MAY-26/X/elsewhere/IMG_1.MOV"
            let body = try IngestWire.encoder.encode(create)
            return try await Self.forward(request, to: realBase, body: body, headers: ["X-Content-SHA256": VaultHash.data(body)])
        }
        let endpoint = HTTPUploadEndpoint(base: relay, token: mac.token, pinnedBaseId: mac.baseId, session: URLSession(configuration: .ephemeral))
        do {
            _ = try await endpoint.create(createRequest("upl_three", bytes: Data("z".utf8)))
            XCTFail("the base took an upload a relay changed on the way")
        } catch {}
        XCTAssertFalse(seen.authorizations.contains { $0.hasPrefix("Bearer ") }, "the relay was sent this Mac's pass")
    }

    /// A relay that passes everything on faithfully changes nothing: the receipt is the base's own and counts.
    func testAFaithfulRelayStillGetsTheBasesOwnReceipt() async throws {
        let (_, realBase, tokens) = try await makeBase()
        let mac = try await pairedMac(base: realBase, tokens: tokens)
        let seen = Seen()
        let relay = try await impostor(seen) { request in try await Self.forward(request, to: realBase) }
        let endpoint = HTTPUploadEndpoint(base: relay, token: mac.token, pinnedBaseId: mac.baseId, session: URLSession(configuration: .ephemeral))
        let bytes = Data("a trip file".utf8)
        _ = try await endpoint.create(createRequest("upl_four", bytes: bytes))
        _ = try await endpoint.putChunk(uploadId: "upl_four", index: 0, data: bytes, sha256: VaultHash.data(bytes))
        let done = try await endpoint.finish(uploadId: "upl_four", UploadFinishRequest(sha256: VaultHash.data(bytes), batchFiles: 1))
        let receipt = try XCTUnwrap(done.receipt)
        let book = ClearanceBook(folder: root.appendingPathComponent("receipts", isDirectory: true))
        try book.add(receipt, key: try XCTUnwrap(endpoint.receiptKey))
        XCTAssertNotNil(book.receipt(batchId: "bat_one"))
        XCTAssertFalse(seen.authorizations.contains { $0.hasPrefix("Bearer ") }, "the relay was sent this Mac's pass")
    }

    /// Something that recorded this Mac's requests on the way sends them again, word for word: the base refuses them.
    func testACapturedRequestCantBeSentAgain() async throws {
        let (_, realBase, tokens) = try await makeBase()
        let mac = try await pairedMac(base: realBase, tokens: tokens)
        let seen = Seen()
        let relay = try await impostor(seen) { request in try await Self.forward(request, to: realBase) }
        let client = VaultClient(base: relay, token: mac.token, pinnedBaseId: mac.baseId, session: URLSession(configuration: .ephemeral))
        _ = try await client.libraries()
        let endpoint = HTTPUploadEndpoint(base: relay, token: mac.token, pinnedBaseId: mac.baseId, session: URLSession(configuration: .ephemeral))
        _ = try await endpoint.create(createRequest("upl_five", bytes: Data("five".utf8)))

        for path in ["/v1/libraries", "/v1/uploads"] {
            let captured = try XCTUnwrap(seen.all.last { $0.path == path })
            let again = try await Self.forward(captured, to: realBase)
            XCTAssertEqual(again.status, 401, "\(path) sent again was taken")
        }
    }

    // MARK: F1: a FindGood Mac's pass never travels

    func testAFindGoodMacsPassIsNeverTakenAsBearer() async throws {
        let (_, realBase, tokens) = try await makeBase()
        let mac = try await pairedMac(base: realBase, tokens: tokens)
        var request = URLRequest(url: realBase.appendingPathComponent("v1/libraries"))
        request.setValue("Bearer \(mac.token)", forHTTPHeaderField: "Authorization")
        let (_, response) = try await session.data(for: request)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 401, "a FindGood Mac's pass was taken as a bearer token")

        // A token made for an app (CutGood, an agent) still works with Bearer until the app signs its requests.
        let app = try tokens.add(name: "CutGood", scopes: [.read]).secret
        request.setValue("Bearer \(app)", forHTTPHeaderField: "Authorization")
        let (_, appResponse) = try await session.data(for: request)
        XCTAssertEqual((appResponse as? HTTPURLResponse)?.statusCode, 200)
    }

    // MARK: F7: pairing

    /// The code and the new pass never cross the network as they are: someone who records the exchange sees neither.
    func testPairingNeverShowsTheCodeOrThePassOnTheWire() async throws {
        let (_, realBase, tokens) = try await makeBase()
        let seen = Seen()
        let relay = try await impostor(seen) { request in try await Self.forward(request, to: realBase) }
        let code = try tokens.makePairCode(scopes: [.read, .intake], kind: .device)
        let paired = try await VaultClient.pair(base: relay, code: code, deviceName: "Laptop", session: session)
        XCTAssertEqual(paired.baseId, Self.baseId)
        let sent = try XCTUnwrap(seen.all.first { $0.path == "/v1/pair" })
        XCTAssertFalse(String(decoding: sent.body, as: UTF8.self).contains(code), "the code crossed the network")
        for answer in seen.bodies {
            XCTAssertFalse(String(decoding: answer, as: UTF8.self).contains(paired.token), "the new pass crossed the network")
        }
        // And the pass it got works with the base.
        let libraries = try await VaultClient(base: realBase, token: paired.token, pinnedBaseId: paired.baseId, session: session).libraries()
        XCTAssertFalse(libraries.isEmpty)
    }

    /// Something answering the pairing that doesn't know the code (it hands out its own pass and base id): not paired.
    func testSomethingThatDoesntKnowTheCodeCantPairThisMac() async throws {
        let seen = Seen()
        let impostor = try await impostor(seen) { request in
            let answer: [String: Any] = [
                "token": "fgt_" + String(repeating: "x", count: 52), "tokenId": "tok_impostorzzzzzzzzzzzzzzzzz", "name": "Laptop",
                "scopes": ["read", "intake"], "base": "Studio", "baseId": "loc_impostorzzzzzzzzzzzzzzzz", "kind": "device",
                "nonce": String(repeating: "a", count: 64), "sealedToken": Data(repeating: 7, count: 80).base64EncodedString(),
                "proof": String(repeating: "b", count: 64),
            ]
            return HTTPResponse(status: 201, headers: [("Content-Type", "application/json")], body: .data(try JSONSerialization.data(withJSONObject: answer)))
        }
        do {
            _ = try await VaultClient.pair(base: impostor, code: "123456", deviceName: "Laptop", session: session)
            XCTFail("a pairing answered by something that doesn't know the code was taken")
        } catch let error as VaultError {
            XCTAssertEqual(error.message, "Couldn't confirm this is your home base. Check you're on your home network or Tailscale.")
        }
    }

    /// Something at the address refuses this Mac's pass without proving it's the base: FindGood never says to pair again
    /// (pairing through it would pin it).
    func testAnUnprovedRefusalNeverSaysPairAgain() async throws {
        let seen = Seen()
        let impostor = try await impostor(seen) { _ in .error(VaultError.unauthorized("That key isn't paired with this base.")) }
        let token = "fgt_" + String(repeating: "q", count: 52)
        let client = VaultClient(base: impostor, token: token, pinnedBaseId: Self.baseId, session: session)
        do {
            _ = try await client.libraries()
            XCTFail("an unproved base was trusted")
        } catch let error as VaultError {
            XCTAssertEqual(error.code, "not_your_base")
            XCTAssertEqual(error.message, "Couldn't confirm this is your home base. Check you're on your home network or Tailscale.")
        }
        let endpoint = HTTPUploadEndpoint(base: impostor, token: token, pinnedBaseId: Self.baseId, session: session)
        do {
            _ = try await endpoint.status(uploadId: "upl_x")
            XCTFail("an unproved base was trusted")
        } catch {
            let words = (error as? LocalizedError)?.errorDescription ?? "\(error)"
            XCTAssertFalse(words.lowercased().contains("pair"), words)
            XCTAssertTrue(words.contains("Couldn't confirm this is your home base"), words)
        }
        XCTAssertEqual(seen.authorizations, [])
    }

    // MARK: F11: receipts on this Mac

    /// A receipt file put in the receipts folder by anything else on this Mac doesn't count when FindGood starts.
    func testAReceiptDroppedIntoTheFolderDoesntCountAtLaunch() throws {
        let folder = root.appendingPathComponent("receipts", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let forged = ArrivalReceipt(batchId: "bat_forged", libraryId: "lib_x", locationId: "loc_x", fromDevice: "dev_laptop",
                                    files: [.init(sentPath: "a.mov", filedPath: "MAY-26/a.mov", bytes: 1, sha256: String(repeating: "a", count: 64))],
                                    verifiedAt: Date())
        var withAnySignature = forged
        withAnySignature.signature = "x"
        try IngestWire.encoder.encode(withAnySignature).write(to: folder.appendingPathComponent("bat_forged.json"))
        let otherKey = forged.signed(key: VaultTrust.key(token: "fgt_someoneelse"))
        var other = otherKey
        other.batchId = "bat_otherkey"
        try IngestWire.encoder.encode(other.signed(key: VaultTrust.key(token: "fgt_someoneelse"))).write(to: folder.appendingPathComponent("bat_otherkey.json"))

        let book = ClearanceBook(folder: folder)
        XCTAssertNil(book.receipt(batchId: "bat_forged"), "a receipt signed \"x\" counted")
        XCTAssertNil(book.receipt(batchId: "bat_otherkey"), "a receipt the book can't check counted")
    }

    /// The book seals what it keeps with its own key (the app's is in the Keychain): another key reads nothing back, a
    /// sealed receipt changed on disk doesn't count, and a bare receipt from before the seal is never taken in, even when
    /// this Mac's pass signed it (round 4, M2: that pass is from before signing, so anyone who saw it could have).
    func testTheBookKeepsReceiptsOnlyUnderItsOwnSealAndNeverTakesInBareOnes() throws {
        let folder = root.appendingPathComponent("receipts", isDirectory: true)
        let bookKey = Data(repeating: 1, count: 32), otherBookKey = Data(repeating: 2, count: 32)
        let pass = VaultTrust.key(token: "fgt_laptop")
        func receipt(_ batch: String) -> ArrivalReceipt {
            ArrivalReceipt(batchId: batch, libraryId: "lib_x", locationId: "loc_x", fromDevice: "dev_laptop",
                           files: [.init(sentPath: "a.mov", filedPath: "MAY-26/a.mov", bytes: 1, sha256: String(repeating: "a", count: 64))],
                           verifiedAt: Date(timeIntervalSince1970: 1_790_000_000))
        }
        try ClearanceBook(folder: folder, key: bookKey).add(receipt("bat_kept").signed(key: pass), key: pass)
        XCTAssertNotNil(ClearanceBook(folder: folder, key: bookKey).receipt(batchId: "bat_kept"), "kept across launches")
        XCTAssertNil(ClearanceBook(folder: folder, key: otherBookKey).receipt(batchId: "bat_kept"), "another key read it back")

        // Changed on disk (a file swapped in, or edited): its seal no longer checks.
        let file = folder.appendingPathComponent("bat_kept.json")
        let edited = String(decoding: try Data(contentsOf: file), as: UTF8.self).replacingOccurrences(of: String(repeating: "a", count: 64),
                                                                                                    with: String(repeating: "c", count: 64))
        try Data(edited.utf8).write(to: file)
        XCTAssertNil(ClearanceBook(folder: folder, key: bookKey).receipt(batchId: "bat_kept"), "an edited receipt counted")

        // From before the seal: a bare receipt isn't taken in, whoever signed it.
        try IngestWire.encoder.encode(receipt("bat_old").signed(key: pass)).write(to: folder.appendingPathComponent("bat_old.json"))
        try IngestWire.encoder.encode(receipt("bat_stray").signed(key: VaultTrust.key(token: "fgt_other"))).write(to: folder.appendingPathComponent("bat_stray.json"))
        let book = ClearanceBook(folder: folder, key: bookKey)
        XCTAssertNil(book.receipt(batchId: "bat_old"), "a bare receipt signed with a pass from before signing counted")
        XCTAssertNil(book.receipt(batchId: "bat_stray"))
    }

    // MARK: Signed requests on the base

    /// A request signed by hand, the way docs/API.md says, to `base`.
    func signed(_ method: String, _ path: String, base: URL, tokenId: String, token: String, body: Data? = nil, now: Date = Date(),
                declare: String? = nil) async throws -> (Int, Data) {
        var request = URLRequest(url: base.appendingPathComponent(path))
        request.httpMethod = method
        VaultRequestSignature.sign(&request, key: VaultTrust.key(token: token), tokenId: tokenId,
                                   bodySHA256: body.map(VaultHash.data) ?? VaultRequestSignature.emptyBodySHA256, now: now)
        if let declare { request.setValue(declare.isEmpty ? nil : declare, forHTTPHeaderField: VaultRequestSignature.bodyHeader) }
        let (data, response) = if let body { try await session.upload(for: request, from: body) } else { try await session.data(for: request) }
        return ((response as? HTTPURLResponse)?.statusCode ?? 0, data)
    }

    func errorCode(_ data: Data) -> String? { try? VaultJSON.decoder.decode(VaultErrorBody.self, from: data).error }

    func testASignedRequestOffTheClockIsRefusedInPlainWords() async throws {
        let (_, realBase, tokens) = try await makeBase()
        let (secret, token) = try tokens.add(name: "Laptop", scopes: [.read], kind: .device)
        let (ok, _) = try await signed("GET", "v1/libraries", base: realBase, tokenId: token.id, token: secret)
        XCTAssertEqual(ok, 200)
        for skew in [-6.0 * 60, 6.0 * 60] {
            let (status, data) = try await signed("GET", "v1/libraries", base: realBase, tokenId: token.id, token: secret, now: Date().addingTimeInterval(skew))
            XCTAssertEqual(status, 401)
            XCTAssertEqual(errorCode(data), "clock_skew")
            XCTAssertTrue(String(decoding: data, as: UTF8.self).contains("5 minutes"))
        }
        let (near, _) = try await signed("GET", "v1/libraries", base: realBase, tokenId: token.id, token: secret, now: Date().addingTimeInterval(-4 * 60))
        XCTAssertEqual(near, 200, "four minutes off is within the window")
    }

    /// The signature covers the query exactly as it goes on the wire, encoded characters and all.
    func testASignedRequestWithAQueryThatNeedsEncodingChecks() async throws {
        let (_, realBase, tokens) = try await makeBase()
        let mac = try await pairedMac(base: realBase, tokens: tokens)
        let client = VaultClient(base: realBase, token: mac.token, pinnedBaseId: mac.baseId, session: session)
        _ = try await client.facets(library: "B-roll")
        for name in ["Flight Formula B-roll", "a+b&c=d/é?", "100%"] {
            do {
                _ = try await client.facets(library: name)
            } catch let error as VaultError {
                XCTAssertNotEqual(error.status, 401, "\(name): \(error.message)")
            }
        }
        _ = try await client.changes(since: 0, limit: 10, library: "B-roll", detail: true)
    }

    func testABodyThatIsntTheOneSignedIsRefused() async throws {
        let (_, realBase, tokens) = try await makeBase()
        let (secret, token) = try tokens.add(name: "Laptop", scopes: [.read, .suggest], kind: .device)
        let search = try VaultJSON.encoder.encode(VaultSearchRequest(text: "wing"))
        let (good, _) = try await signed("POST", "v1/search", base: realBase, tokenId: token.id, token: secret, body: search)
        XCTAssertEqual(good, 200)
        // Signed over one body, another sent with the first one's hash declared: the head checks, the body doesn't.
        var request = URLRequest(url: realBase.appendingPathComponent("v1/search"))
        request.httpMethod = "POST"
        VaultRequestSignature.sign(&request, key: VaultTrust.key(token: secret), tokenId: token.id, bodySHA256: VaultHash.data(search))
        let (_, swapped) = try await session.upload(for: request, from: try VaultJSON.encoder.encode(VaultSearchRequest(text: "other")))
        XCTAssertEqual((swapped as? HTTPURLResponse)?.statusCode, 422)
        // A body with no hash declared can't be checked at the head: refused.
        let (missing, data) = try await signed("POST", "v1/search", base: realBase, tokenId: token.id, token: secret, body: search, declare: "")
        XCTAssertEqual(missing, 400, String(decoding: data, as: UTF8.self))
        // Another path than the one signed: refused.
        var moved = URLRequest(url: realBase.appendingPathComponent("v1/libraries"))
        VaultRequestSignature.sign(&moved, key: VaultTrust.key(token: secret), tokenId: token.id, bodySHA256: VaultRequestSignature.emptyBodySHA256)
        moved.url = realBase.appendingPathComponent("v1/backup")
        let (_, elsewhere) = try await session.data(for: moved)
        XCTAssertEqual((elsewhere as? HTTPURLResponse)?.statusCode, 401)
    }

    /// `findgood tokens add` makes app tokens (Bearer allowed); pairing makes device tokens; a token from before kinds
    /// is a device's (it must sign). An app pairing never gets `mirror`.
    func testTokenKindsDecideWhoMaySendBearer() async throws {
        let (_, realBase, tokens) = try await makeBase()
        XCTAssertEqual(try tokens.add(name: "CutGood", scopes: [.read]).token.kind, .app)
        let device = try tokens.add(name: "Old Laptop", scopes: [.read], kind: .device)

        // A tokens file from before kinds: the field isn't there.
        let file = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: tokens.url)) as? [String: Any])
        var list = try XCTUnwrap(file["tokens"] as? [[String: Any]])
        for i in list.indices { list[i].removeValue(forKey: "kind") }
        var older = file
        older["tokens"] = list
        try JSONSerialization.data(withJSONObject: older).write(to: tokens.url)
        let legacy = VaultTokens(url: tokens.url)
        XCTAssertTrue(legacy.list().allSatisfy { $0.kind == nil && $0.effectiveKind == .device && !$0.mayUseBearer })
        XCTAssertEqual(legacy.authorize("Bearer \(device.secret)", scope: .read).failureStatus, 401)

        // Signed, the same token checks, but a pass from before kinds is legacy and does nothing but get replaced
        // (fix 6, M2): refused in the words the Mac shows.
        let (status, data) = try await signed("GET", "v1/libraries", base: realBase, tokenId: device.token.id, token: device.secret)
        XCTAssertEqual(status, 403)
        XCTAssertEqual(try VaultJSON.decoder.decode(VaultErrorBody.self, from: data).error, "legacy_pass")

        // An app pairing: kind app, never mirror, and Bearer works for it.
        let code = try tokens.makePairCode(scopes: [.read, .mirror])
        let app = try await VaultClient.pair(base: realBase, code: code, deviceName: "CutGood", scopes: [.read, .mirror], kind: .app, session: session)
        XCTAssertEqual(app.kind, .app)
        XCTAssertEqual(app.scopes, [.read])
        var request = URLRequest(url: realBase.appendingPathComponent("v1/libraries"))
        request.setValue("Bearer \(app.token)", forHTTPHeaderField: "Authorization")
        let (_, response) = try await session.data(for: request)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
    }

    /// Wrong codes slow their sender down and never cancel the waiting code (round 4, L3), and a pairing request
    /// carrying the code itself (an older FindGood) is refused without using it up.
    func testPairingSlowsWrongCodesAndRefusesTheCodeInTheClear() async throws {
        let (_, realBase, tokens) = try await makeBase()
        let code = try tokens.makePairCode(scopes: [.read])
        var old = URLRequest(url: realBase.appendingPathComponent("v1/pair"))
        old.httpMethod = "POST"
        let (oldData, oldResponse) = try await session.upload(for: old, from: Data(#"{"code":"\#(code)","deviceName":"Old"}"#.utf8))
        XCTAssertEqual((oldResponse as? HTTPURLResponse)?.statusCode, 400)
        XCTAssertTrue(String(decoding: oldData, as: UTF8.self).contains("update it"))

        let wrong = code == "000000" ? "000001" : "000000"
        var statuses: [Int] = []
        for _ in 0..<(VaultTokens.PairingThrottle.freeTries + 2) {
            do { _ = try await VaultClient.pair(base: realBase, code: wrong, deviceName: "Laptop", session: session) } catch let error as VaultError {
                statuses.append(error.status)
            }
        }
        XCTAssertEqual(statuses, Array(repeating: 403, count: VaultTokens.PairingThrottle.freeTries) + [429, 429])
        // From here (waiting), even the right code waits; the code itself was never cancelled.
        do {
            _ = try await VaultClient.pair(base: realBase, code: code, deviceName: "Laptop", session: session)
            XCTFail("a code was tried from an address that has to wait")
        } catch let error as VaultError { XCTAssertEqual(error.status, 429) }
        XCTAssertNoThrow(try tokens.pair(code: code, deviceName: "Laptop"), "the waiting code was cancelled")
    }

    // MARK: F14: a proof holds on the network it was made on

    func testAProofIsForgottenWhenTheNetworkChangesOrACallCantGetThrough() async throws {
        let (_, realBase, tokens) = try await makeBase()
        let mac = try await pairedMac(base: realBase, tokens: tokens)
        let seen = Seen()
        let relay = try await impostor(seen) { request in try await Self.forward(request, to: realBase) }
        let client = VaultClient(base: relay, token: mac.token, pinnedBaseId: mac.baseId, session: URLSession(configuration: .ephemeral))
        func hellos() -> Int { seen.calls.filter { $0 == "POST /v1/hello" }.count }
        _ = try await client.libraries()
        _ = try await client.libraries()
        XCTAssertEqual(hellos(), 1, "proved once while on the same network")
        XCTAssertEqual(client.provedBaseId, Self.baseId)
        VaultNetworkWatch.shared.noteChange()
        _ = try await client.libraries()
        XCTAssertEqual(hellos(), 2, "the network changed, so the base was proved again first")
        XCTAssertTrue(try XCTUnwrap(client.proof).isProved)

        // A download that can't get through (the relay is gone) forgets the proof too.
        servers.forEach { $0.stop() }
        do {
            _ = try await client.download(clip: "fg1-0123456789abcdef01234567", to: root.appendingPathComponent("got.mov"))
            XCTFail("a download from nowhere worked")
        } catch {}
        XCTAssertFalse(try XCTUnwrap(client.proof).isProved)
    }
}

private extension Result {
    var failureStatus: Int? { if case .failure(let error) = self { (error as? VaultError)?.status } else { nil } }
}
