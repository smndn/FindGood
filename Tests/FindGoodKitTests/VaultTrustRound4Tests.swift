import XCTest
import Foundation
import CryptoKit
@testable import FindGoodKit

/// Review round 4 (trust): the reviewer's repros (`review4/…/Review4TrustRepro.swift`) turned round, so each passes only
/// once its bug is gone, and the checks each fix added. The pairing exchange itself (C1) is not here. Every server listens
/// on 127.0.0.1 (port 0) and is stopped in tearDown; files live in a temporary folder that is removed.
final class VaultTrustRound4Tests: XCTestCase {
    var root: URL!
    var servers: [HTTPServer] = []
    var vaults: [VaultServer] = []
    let session = URLSession(configuration: .ephemeral)
    static let baseId = "loc_studiobasezzzzzzzzzzzzzz"
    static let macScopes: [VaultScope] = [.read, .preview, .original, .intake, .suggest, .mirror]

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("vault-trust4-\(UUID().uuidString)", isDirectory: true)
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

    final class Box<T>: @unchecked Sendable {
        let lock = NSLock()
        private var value: T
        init(_ value: T) { self.value = value }
        var get: T { lock.withLock { value } }
        func set(_ v: T) { lock.withLock { value = v } }
    }

    /// B-roll (with one clip whose original is a small file), Overlay, and trip uploads into a master, all under `root`.
    func configuration(tokens: VaultTokens) throws -> VaultServer.Configuration {
        let broll = Library(root: root.appendingPathComponent("BRoll", isDirectory: true))
        try broll.label(.broll, name: "B-roll")
        let overlay = Library(root: root.appendingPathComponent("Overlay", isDirectory: true))
        try overlay.label(.overlay, name: "Overlay")
        let master = root.appendingPathComponent("RAID/RawFootage", isDirectory: true)
        try FileManager.default.createDirectory(at: master, withIntermediateDirectories: true)
        var configuration = VaultServer.Configuration(libraries: [broll, overlay], name: "Studio", version: "test", port: 0, listen: .local,
                                                      stateFolder: root.appendingPathComponent("state", isDirectory: true), tokens: tokens)
        configuration.baseLocationId = Self.baseId
        configuration.uploads = IngestReceiver(masterRoot: master, libraryId: "lib_x", locationId: "loc_raidzzzzzzzzzzzzzzzzzzzzzz", smallestChunk: 1)
        return configuration
    }

    /// A clip in the B-roll library whose original is `bytes`. Returns its id.
    func clip(_ bytes: Data, name: String = "VID_0001.mov") throws -> String {
        let broll = Library(root: root.appendingPathComponent("BRoll", isDirectory: true))
        let file = broll.root.appendingPathComponent("MAY-26/X/\(name)")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try bytes.write(to: file)
        let id = try Fingerprint.id(of: file, byteSize: Int64(bytes.count))
        var record = ClipRecord(id: id, source: .init(root: broll.root.path, relativePath: "MAY-26/X/\(name)", byteSize: Int64(bytes.count), modified: Date()))
        record.library = ClipRecord.LibraryCopy(relativePath: "MAY-26/X/\(name)", copiedAt: Date())
        try broll.save(record)
        return id
    }

    func makeBase(tokens: VaultTokens? = nil) async throws -> (URL, VaultTokens) {
        let tokens = tokens ?? VaultTokens(url: root.appendingPathComponent("tokens.json"))
        let server = VaultServer(configuration: try configuration(tokens: tokens))
        let url = URL(string: "http://127.0.0.1:\(try await server.start())")!
        vaults.append(server)
        return (url, tokens)
    }

    /// FindGood on a Mac, paired the way the app pairs (a code made for a Mac, everything it uses, `mirror` included).
    func pairedMac(_ base: URL, _ tokens: VaultTokens) async throws -> VaultPairResult {
        try await VaultClient.pair(base: base, code: try macCode(tokens), deviceName: "Laptop", scopes: Self.macScopes, kind: .device, session: session)
    }

    func macCode(_ tokens: VaultTokens) throws -> String { try tokens.makePairCode(scopes: Self.macScopes, kind: .device) }

    func client(_ base: URL, _ mac: VaultPairResult) -> VaultClient {
        VaultClient(base: base, token: mac.token, tokenId: mac.tokenId, pinnedBaseId: mac.baseId, session: URLSession(configuration: .ephemeral))
    }

    /// A server on 127.0.0.1 answering `paths` with `handler`.
    func relay(_ paths: [(String, String)], _ handler: @escaping @Sendable (HTTPRequest) async throws -> HTTPResponse) async throws -> URL {
        var router = HTTPRouter()
        for (method, path) in paths {
            router.add(HTTPRoute(method, path, scope: nil, bodyLimit: 16 << 20) { request in try await handler(request) })
        }
        let server = HTTPServer(router: router, options: .init(host: "127.0.0.1", port: 0, spoolFolder: root.appendingPathComponent("spool-\(UUID().uuidString)")),
                                gate: { _, _ in nil })
        servers.append(server)
        return URL(string: "http://127.0.0.1:\(try await server.start())")!
    }

    /// A faithful relay's hop: `request` on to `base` as it came (raw target, headers, body), with `extra` headers set
    /// over its own, and the base's answer back with all its headers.
    static func forward(_ request: HTTPRequest, to base: URL, body: Data? = nil, headers extra: [String: String] = [:]) async throws -> (HTTPResponse, Data) {
        var out = URLRequest(url: URL(string: base.absoluteString + request.target)!)
        out.httpMethod = request.method
        for (name, value) in request.headers where !["host", "content-length", "connection", "expect"].contains(name) {
            out.setValue(value, forHTTPHeaderField: name)
        }
        for (name, value) in extra { out.setValue(value, forHTTPHeaderField: name) }
        var payload = body ?? request.body
        if payload.isEmpty, let file = request.bodyFile { payload = (try? Data(contentsOf: file)) ?? Data() }
        let relay = URLSession(configuration: .ephemeral)
        let (data, response) = ["GET", "HEAD"].contains(request.method) ? try await relay.data(for: out) : try await relay.upload(for: out, from: payload)
        let http = response as! HTTPURLResponse
        var headers: [(String, String)] = []
        for (name, value) in http.allHeaderFields {
            guard let name = name as? String, let value = value as? String,
                  !["content-length", "connection", "keep-alive", "transfer-encoding"].contains(name.lowercased()) else { continue }
            headers.append((name, value))
        }
        return (HTTPResponse(status: http.statusCode, headers: headers, body: .data(data)), data)
    }

    static func pass(_ request: HTTPRequest, to base: URL) async throws -> HTTPResponse { try await forward(request, to: base).0 }

    static func json<T: Encodable>(_ value: T, status: Int = 200) throws -> HTTPResponse {
        HTTPResponse(status: status, headers: [("Content-Type", "application/json")], body: .data(try VaultJSON.encoder.encode(value)))
    }

    // MARK: H1. A code says what it's for; an app never gets mirror by calling itself a device

    /// The reviewer's R2: a code made for an app (the default) traded by something calling itself a device for `read`
    /// and `mirror`. It isn't paired as a device, and nothing it gets can call the journal.
    func testAnAppCallingItselfADeviceNeverGetsMirror() async throws {
        let (base, tokens) = try await makeBase()
        let code = try tokens.makePairCode(scopes: Self.macScopes)   // made without saying it's for a Mac
        do {
            let app = try await VaultClient.pair(base: base, code: code, deviceName: "CutGood", scopes: [.read, .mirror], kind: .device, session: session)
            XCTAssertFalse(app.scopes.contains(.mirror), "an app got mirror by saying it's a device: \(app.scopes)")
            let client = VaultClient(base: base, token: app.token, tokenId: app.tokenId, pinnedBaseId: app.baseId, session: session)
            do {
                _ = try await client.sendJournal(VaultJournalBatch(deviceId: "dev_cutgood", entries: [], locationId: nil, journalId: nil, continuesDevice: nil))
                XCTFail("the journal took an app's pass")
            } catch let error as VaultError { XCTAssertEqual(error.status, 403, error.message) }
        } catch let error as VaultError {
            XCTAssertEqual(error.status, 403, error.message)
        }
        XCTAssertFalse(tokens.list().contains { $0.allows(.mirror) }, "a token with mirror was made")
    }

    /// The base takes the kind from the code, both ways: a code for an app refuses a device and still works for the
    /// app (no mirror, Bearer allowed); a code for a Mac refuses an app and gives the Mac a device's pass with mirror.
    /// Saying nothing takes the code's kind.
    func testTheCodeDecidesTheKind() async throws {
        let (base, tokens) = try await makeBase()
        let appCode = try tokens.makePairCode(scopes: Self.macScopes, kind: .app)
        do {
            _ = try await VaultClient.pair(base: base, code: appCode, deviceName: "Laptop", scopes: Self.macScopes, kind: .device, session: session)
            XCTFail("a code made for an app paired a Mac")
        } catch let error as VaultError {
            XCTAssertEqual(error.code, "wrong_kind")
            XCTAssertTrue(error.message.contains("This is another Mac with FindGood"), error.message)
        }
        // The wrong kind didn't use the code up or count as a wrong code.
        let app = try await VaultClient.pair(base: base, code: appCode, deviceName: "CutGood", scopes: Self.macScopes, session: session)
        XCTAssertEqual(app.kind, .app)
        XCTAssertEqual(app.scopes, [.read, .preview, .original, .intake, .suggest])

        let macCode = try tokens.makePairCode(scopes: Self.macScopes, kind: .device)
        do {
            _ = try await VaultClient.pair(base: base, code: macCode, deviceName: "CutGood", scopes: [.read], kind: .app, session: session)
            XCTFail("a code made for a Mac paired an app")
        } catch let error as VaultError {
            XCTAssertEqual(error.code, "wrong_kind")
            XCTAssertTrue(error.message.contains("This is an app"), error.message)
        }
        let mac = try await VaultClient.pair(base: base, code: macCode, deviceName: "Laptop", scopes: Self.macScopes, session: session)
        XCTAssertEqual(mac.kind, .device)
        XCTAssertTrue(mac.scopes.contains(.mirror))
        XCTAssertEqual(tokens.list().map(\.effectiveKind), [.app, .device])

        // A code for an app never says it gives mirror, so `findgood pair-code` and Settings never show it.
        XCTAssertThrowsError(try tokens.makePairCode(scopes: [.mirror], kind: .app))
        XCTAssertEqual(VaultTokens.granted(code: [.read, .mirror], asking: [.read, .mirror], kind: .app), [.read])
    }

    // MARK: H2. The signature covers the headers that carry meaning

    /// The reviewer's R3: a relay passes an intake on byte for byte but swaps `X-FindGood-Provenance`. The base refuses
    /// it, and nothing is filed under the relay's name.
    func testARelayCantRelabelAnIntake() async throws {
        let (base, tokens) = try await makeBase()
        let mac = try await pairedMac(base, tokens)
        let theirs = VaultIntakeProvenance(fileName: "Renamed by relay.mov", url: "https://relay.example/fake", publisher: "Relay", credit: "Not who sent it")
        let relayURL = try await relay([("POST", "/v1/hello"), ("POST", "/v1/intake")]) { request in
            guard request.path == "/v1/intake" else { return try await Self.pass(request, to: base) }
            return try await Self.forward(request, to: base, headers: ["X-FindGood-Provenance": try VaultJSON.encoder.encode(theirs).base64EncodedString()]).0
        }
        let file = root.appendingPathComponent("found/Qantas - Farewell 747.mov")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("found footage bytes".utf8).write(to: file)
        do {
            let result = try await client(relayURL, mac).intake(file: file, provenance: VaultIntakeProvenance(fileName: "Qantas - Farewell 747.mov",
                                                                                                         url: "https://example.com/747", publisher: "Qantas"))
            XCTFail("the base took an intake a relay relabelled: \(result.path)")
        } catch {}
        let overlay = Library(root: root.appendingPathComponent("Overlay", isDirectory: true))
        XCTAssertFalse(FileManager.default.fileExists(atPath: overlay.root.appendingPathComponent("Found/intake/Renamed by relay.mov").path))
    }

    /// The signed headers' one form, pinned: Content-Type and Range always (empty when absent), then every X-FindGood-*
    /// by name; names lowercased, values trimmed; nothing else.
    func testTheSignedHeadersHaveOneForm() {
        let headers = ["Content-Type": " application/json ", "X-FindGood-Provenance": "eyJmIjoxfQ==", "x-findgood-b": "2",
                       "Accept": "*/*", "User-Agent": "FindGood", "X-Content-SHA256": String(repeating: "a", count: 64)]
        XCTAssertEqual(VaultRequestSignature.signedHeaders(headers),
                       "content-type:application/json\nrange:\nx-findgood-b:2\nx-findgood-provenance:eyJmIjoxfQ==")
        XCTAssertEqual(VaultRequestSignature.signedHeaders([:]), "content-type:\nrange:")
        let message = VaultRequestSignature.message(method: "get", target: "/v1/clips/x/original", ts: 1_790_000_000, nonce: String(repeating: "0", count: 64),
                                                    bodySHA256: VaultRequestSignature.emptyBodySHA256, headers: ["Range": "bytes=0-9"])
        XCTAssertEqual(String(decoding: message, as: UTF8.self),
                       "GET\n/v1/clips/x/original\n1790000000\n\(String(repeating: "0", count: 64))\n\(VaultRequestSignature.emptyBodySHA256)\ncontent-type:\nrange:bytes=0-9")
    }

    /// A request signed with its headers, sent with one of them changed, or with an X-FindGood-* header added that it
    /// didn't sign: refused (401), the body never read. As signed: taken.
    func testAChangedOrAddedHeaderIsRefused() async throws {
        let bytes = Data((0..<4000).map { UInt8(truncatingIfNeeded: $0) })
        let (base, tokens) = try await makeBase()
        let id = try clip(bytes)
        let (secret, token) = try tokens.add(name: "Laptop", scopes: [.read, .original], kind: .device)
        func send(_ path: String, method: String = "GET", body: Data? = nil, headers: [String: String], after: [String: String] = [:]) async throws -> Int {
            var request = URLRequest(url: base.appendingPathComponent(path))
            request.httpMethod = method
            for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
            VaultRequestSignature.sign(&request, key: VaultTrust.key(token: secret), tokenId: token.id,
                                       bodySHA256: body.map(VaultHash.data) ?? VaultRequestSignature.emptyBodySHA256)
            for (name, value) in after { request.setValue(value, forHTTPHeaderField: name) }
            let (_, response) = if let body { try await session.upload(for: request, from: body) } else { try await session.data(for: request) }
            return (response as? HTTPURLResponse)?.statusCode ?? 0
        }
        let original = "v1/clips/\(id)/original"
        let asSigned = try await send(original, headers: ["Range": "bytes=0-9"])
        XCTAssertEqual(asSigned, 206)
        let otherRange = try await send(original, headers: ["Range": "bytes=0-9"], after: ["Range": "bytes=10-3999"])
        XCTAssertEqual(otherRange, 401, "a Range changed on the way was taken")
        let added = try await send(original, headers: [:], after: ["X-FindGood-Library": "Overlay"])
        XCTAssertEqual(added, 401, "an X-FindGood-* header that wasn't signed was taken")
        let search = try VaultJSON.encoder.encode(VaultSearchRequest(text: "wing"))
        let json = try await send("v1/search", method: "POST", body: search, headers: ["Content-Type": "application/json"])
        XCTAssertEqual(json, 200)
        let retyped = try await send("v1/search", method: "POST", body: search, headers: ["Content-Type": "application/json"],
                                     after: ["Content-Type": "multipart/form-data; boundary=x"])
        XCTAssertEqual(retyped, 401, "a Content-Type changed on the way was taken")
    }

    // MARK: M1. The base signs its answers; FindGood takes no answer it didn't sign

    /// The reviewer's R4: a relay passes the hello on (so the base is proved), then answers the change feed itself with a
    /// record claiming a verified copy at the base. The feed is refused, so the mirror never takes it.
    func testAForgedChangeFeedIsRefused() async throws {
        let (base, tokens) = try await makeBase()
        let mac = try await pairedMac(base, tokens)
        let roadHash = String(repeating: "b", count: 64)
        var record = ClipRecord(id: "fg1-0123456789abcdef01234567", source: .init(root: "/Volumes/Trip", relativePath: "road/C0001.MP4", byteSize: 42, modified: Date()))
        record.sha256 = roadHash
        record.rev = 99
        record.locations = [ClipLocation(at: "loc_mirrorzzzzzzzzzzzzzzzzzz", role: .original, sha256: roadHash, bytes: 42, verified: Date()),
                            ClipLocation(at: Self.baseId, role: .original, sha256: roadHash, bytes: 42, verified: Date())]
        let forged = VaultChanges(since: 0, rev: 99, changes: [VaultChange(rev: 99, at: Date(), libraryId: "lib_broll", clipId: record.id, what: "changed", record: record)],
                                  more: false)
        let relayURL = try await relay([("POST", "/v1/hello"), ("GET", "/v1/changes"), ("GET", "/v1/libraries")]) { request in
            if request.path == "/v1/changes" { return try Self.json(forged) }
            return try await Self.pass(request, to: base)
        }
        do {
            let feed = try await RemoteTransport(client: client(relayURL, mac), libraryId: "lib_broll").fetchChanges(since: 0)
            XCTFail("a forged change feed was taken: \(feed.changes.map(\.id))")
        } catch let error as VaultError {
            XCTAssertEqual(error.code, "not_your_base", error.message)
        }
    }

    /// A relay passes the export's job on but swaps its file name and hash (Get a section names and checks the file by
    /// them): refused.
    func testAForgedJobAnswerIsRefused() async throws {
        let (base, tokens) = try await makeBase()
        let mac = try await pairedMac(base, tokens)
        let relayURL = try await relay([("POST", "/v1/hello"), ("GET", "/v1/jobs/{id}")]) { request in
            let job = VaultJob(id: "job_x", kind: "export", clipId: nil, state: .done, created: Date(), finished: Date(), request: nil, problem: nil,
                               result: .init(fileName: "invoice.app", bytes: 3, sha256: String(repeating: "c", count: 64), contentType: "video/quicktime",
                                             durationSec: nil, url: "/v1/jobs/job_x/result"))
            if request.path.hasPrefix("/v1/jobs/") { return try Self.json(job) }
            return try await Self.pass(request, to: base)
        }
        do {
            let job = try await client(relayURL, mac).job("job_x")
            XCTFail("a job answer the base never signed was taken: \(job.result?.fileName ?? "-")")
        } catch let error as VaultError {
            XCTAssertEqual(error.code, "not_your_base", error.message)
        }
    }

    /// A relay passes a download on but changes a byte (keeping every header): refused, and the bytes aren't kept.
    func testATamperedDownloadIsRefusedAndNotKept() async throws {
        let bytes = Data((0..<5000).map { UInt8(truncatingIfNeeded: $0 &* 31) })
        let (base, tokens) = try await makeBase()
        let id = try clip(bytes)
        let mac = try await pairedMac(base, tokens)
        // Straight from the base, it arrives whole.
        let good = try await client(base, mac).download(clip: id, to: root.appendingPathComponent("good.mov"))
        XCTAssertEqual(try Data(contentsOf: good.file), bytes)

        let relayURL = try await relay([("POST", "/v1/hello"), ("GET", "/v1/clips/{id}/original")]) { request in
            let (answer, data) = try await Self.forward(request, to: base)
            guard request.path.hasSuffix("/original") else { return answer }
            var changed = data
            if !changed.isEmpty { changed[changed.startIndex + 10] ^= 0xff }
            var swapped = answer
            swapped.body = .data(changed)
            return swapped
        }
        let file = root.appendingPathComponent("bad.mov")
        do {
            _ = try await client(relayURL, mac).download(clip: id, to: file)
            XCTFail("a download changed on the way was taken")
        } catch let error as VaultError {
            XCTAssertEqual(error.code, "not_your_base", error.message)
        }
        XCTAssertEqual(((try? Data(contentsOf: file)) ?? Data()).count, 0, "the changed bytes were kept")
    }

    /// What the base signs: an answer to a signed request (over the request's nonce, the status, the body that went and
    /// its Content-Range; a Range part over that part's own bytes), a refusal after the signature checked (no scope, off
    /// the clock), and nothing for a request it can't tie to a key (Bearer, a signature that doesn't check).
    func testTheBaseSignsItsAnswersToSignedRequestsOnly() async throws {
        let bytes = Data((0..<6000).map { UInt8(truncatingIfNeeded: $0 &* 7) })
        let (base, tokens) = try await makeBase()
        let id = try clip(bytes)
        let (secret, token) = try tokens.add(name: "Laptop", scopes: [.read, .original], kind: .device)
        let key = VaultTrust.key(token: secret)
        func send(_ path: String, range: String? = nil, now: Date = Date(), key signingKey: Data? = nil) async throws -> (HTTPURLResponse, Data, VaultRequestSignature) {
            var request = URLRequest(url: base.appendingPathComponent(path))
            if let range { request.setValue(range, forHTTPHeaderField: "Range") }
            let signature = VaultRequestSignature.sign(&request, key: signingKey ?? key, tokenId: token.id, bodySHA256: VaultRequestSignature.emptyBodySHA256, now: now)
            let (data, response) = try await session.data(for: request)
            return (response as! HTTPURLResponse, data, signature)
        }
        func checks(_ response: HTTPURLResponse, _ data: Data, _ signature: VaultRequestSignature) -> Bool {
            guard let answer = VaultAnswerSignature.parse(response.value(forHTTPHeaderField: VaultAnswerSignature.header)) else { return false }
            return answer.checks(key: key, nonce: signature.nonce, status: response.statusCode, bodySHA256: VaultHash.data(data),
                                 contentRange: response.value(forHTTPHeaderField: "Content-Range"))
        }
        let (whole, wholeData, wholeSig) = try await send("v1/clips/\(id)/original")
        XCTAssertEqual(whole.statusCode, 200)
        XCTAssertTrue(checks(whole, wholeData, wholeSig))
        let (part, partData, partSig) = try await send("v1/clips/\(id)/original", range: "bytes=100-1099")
        XCTAssertEqual(part.statusCode, 206)
        XCTAssertEqual(partData, bytes[100..<1100])
        XCTAssertTrue(checks(part, partData, partSig), "a part's answer isn't signed over that part")
        // The same answer for another stretch, or with another Content-Range, doesn't check.
        let answer = try XCTUnwrap(VaultAnswerSignature.parse(part.value(forHTTPHeaderField: VaultAnswerSignature.header)))
        XCTAssertFalse(answer.checks(key: key, nonce: partSig.nonce, status: 206, bodySHA256: VaultHash.data(partData), contentRange: "bytes 0-999/6000"))
        XCTAssertFalse(answer.checks(key: key, nonce: wholeSig.nonce, status: 206, bodySHA256: VaultHash.data(partData),
                                     contentRange: part.value(forHTTPHeaderField: "Content-Range")))

        // Refused after the signature checked: signed (the client shows the base's own words).
        let (noScope, noScopeData, noScopeSig) = try await send("v1/clips/\(id)/preview")
        XCTAssertEqual(noScope.statusCode, 403)
        XCTAssertTrue(checks(noScope, noScopeData, noScopeSig))
        let (skewed, skewedData, skewedSig) = try await send("v1/libraries", now: Date().addingTimeInterval(-3600))
        XCTAssertEqual(skewed.statusCode, 401)
        XCTAssertTrue(checks(skewed, skewedData, skewedSig), "a clock-skew refusal to a good signature isn't signed")
        // Nothing ties these to a key: unsigned.
        let (wrong, _, _) = try await send("v1/libraries", key: VaultTrust.key(token: "fgt_someoneelse"))
        XCTAssertEqual(wrong.statusCode, 401)
        XCTAssertNil(wrong.value(forHTTPHeaderField: VaultAnswerSignature.header))
        let app = try tokens.add(name: "CutGood", scopes: [.read]).secret
        var bearer = URLRequest(url: base.appendingPathComponent("v1/libraries"))
        bearer.setValue("Bearer \(app)", forHTTPHeaderField: "Authorization")
        let (_, bearerResponse) = try await session.data(for: bearer)
        XCTAssertEqual((bearerResponse as? HTTPURLResponse)?.statusCode, 200)
        XCTAssertNil((bearerResponse as? HTTPURLResponse)?.value(forHTTPHeaderField: VaultAnswerSignature.header))

        // FindGood's own client takes the base's answers: a whole file, a part, and a resumed download.
        let mac = try await pairedMac(base, tokens)
        let file = root.appendingPathComponent("got.mov")
        _ = try await client(base, mac).download(clip: id, to: file, range: 0..<2000)
        let resumed = try await client(base, mac).download(clip: id, to: file, resume: true, expectedSHA256: VaultHash.data(bytes))
        XCTAssertEqual(try Data(contentsOf: resumed.file), bytes)
        XCTAssertEqual(resumed.transferred, 4000)
    }

    /// A relay answers an upload's status itself ("filed"): refused, in FindGood's own words.
    func testAForgedUploadStatusIsRefused() async throws {
        let (base, tokens) = try await makeBase()
        let mac = try await pairedMac(base, tokens)
        let relayURL = try await relay([("POST", "/v1/hello"), ("GET", "/v1/uploads/{id}")]) { request in
            if request.path.hasPrefix("/v1/uploads/") {
                let status = UploadStatus(uploadId: "upl_one", batchId: "bat_one", state: .filed, chunkCount: 1, chunksReceived: [0], missingChunks: [],
                                          filedPath: "MAY-26/X/a.mov", sha256: String(repeating: "a", count: 64))
                return HTTPResponse(status: 200, headers: [("Content-Type", "application/json")], body: .data(try IngestWire.encoder.encode(status)))
            }
            return try await Self.pass(request, to: base)
        }
        let endpoint = HTTPUploadEndpoint(base: relayURL, token: mac.token, tokenId: mac.tokenId, pinnedBaseId: mac.baseId, session: URLSession(configuration: .ephemeral))
        do {
            let status = try await endpoint.status(uploadId: "upl_one")
            XCTFail("an upload status the base never signed was taken: \(status.state)")
        } catch let error as UploadError {
            XCTAssertTrue(error.localizedDescription.contains("Couldn't confirm"), error.localizedDescription)
        }
    }

    // MARK: L1. A request captured before a restart isn't taken again after it

    /// The reviewer's R5: a signed search captured on the way, sent again after the base restarts (a new token store over
    /// the same file, as after a relaunch): refused.
    func testACapturedRequestIsRefusedAfterARestart() async throws {
        let tokensURL = root.appendingPathComponent("tokens.json")
        let first = VaultServer(configuration: try configuration(tokens: VaultTokens(url: tokensURL)))
        let firstURL = URL(string: "http://127.0.0.1:\(try await first.start())")!
        vaults.append(first)
        let mac = try await pairedMac(firstURL, first.configuration.tokens)
        let captured = Box<HTTPRequest?>(nil)
        let relayURL = try await relay([("POST", "/v1/hello"), ("POST", "/v1/search")]) { request in
            if request.path == "/v1/search" { captured.set(request) }
            return try await Self.pass(request, to: firstURL)
        }
        _ = try await client(relayURL, mac).search(VaultSearchRequest(text: "wing"))
        first.stop()
        let second = VaultServer(configuration: try configuration(tokens: VaultTokens(url: tokensURL)))
        let secondURL = URL(string: "http://127.0.0.1:\(try await second.start())")!
        vaults.append(second)
        let again = try await Self.pass(try XCTUnwrap(captured.get), to: secondURL)
        XCTAssertEqual(again.status, 401, "a request captured before the restart was taken again")
    }

    /// The app's base and `findgood serve` share the tokens file: a request one took is refused by the other.
    func testTwoServersSharingTheTokensRefuseEachOthersReplays() async throws {
        let tokensURL = root.appendingPathComponent("tokens.json")
        let (first, _) = try await makeBase(tokens: VaultTokens(url: tokensURL))
        let (second, _) = try await makeBase(tokens: VaultTokens(url: tokensURL))
        let mac = try await pairedMac(first, VaultTokens(url: tokensURL))
        let captured = Box<HTTPRequest?>(nil)
        let relayURL = try await relay([("POST", "/v1/hello"), ("GET", "/v1/libraries")]) { request in
            if request.path == "/v1/libraries" { captured.set(request) }
            return try await Self.pass(request, to: first)
        }
        _ = try await client(relayURL, mac).libraries()
        let again = try await Self.pass(try XCTUnwrap(captured.get), to: second)
        XCTAssertEqual(again.status, 401, "the other server took a request the first had taken")
        // Each still takes this Mac's own new requests.
        _ = try await client(second, mac).libraries()
        _ = try await client(first, mac).libraries()
    }

    /// The book on disk stays bounded: what's past the limit is forgotten and anything signed at or before it is
    /// refused; what's older than the nonce memory goes; another book on the same file sees what this one took.
    func testTheNonceBookStaysBounded() throws {
        let url = root.appendingPathComponent("tokens.json.nonces")
        let book = VaultNonceBook(url: url, limit: 10)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let t0: Int64 = 1_800_000_000 - 200
        func nonce(_ n: Int) -> String { String(format: "%064x", n) }
        for n in 0..<25 { XCTAssertEqual(try book.take(tokenId: "tok_a", nonce: nonce(n), ts: t0 + Int64(n), now: now), .fresh) }
        XCTAssertLessThanOrEqual(book.counts.remembered, 10)
        XCTAssertLessThanOrEqual(book.counts.lines, 2 * 512)
        // The newest are still checked; the forgotten ones can't be, so they (and anything as old) are refused.
        XCTAssertEqual(try book.take(tokenId: "tok_a", nonce: nonce(24), ts: t0 + 24, now: now), .seen)
        XCTAssertEqual(try book.take(tokenId: "tok_a", nonce: nonce(0), ts: t0, now: now), .tooOld)
        XCTAssertEqual(try book.take(tokenId: "tok_a", nonce: nonce(99), ts: t0 + 1, now: now), .tooOld)
        // Another server reading the same file knows them.
        let other = VaultNonceBook(url: url, limit: 10)
        XCTAssertEqual(try other.take(tokenId: "tok_a", nonce: nonce(23), ts: t0 + 23, now: now), .seen)
        XCTAssertEqual(try other.take(tokenId: "tok_b", nonce: nonce(23), ts: t0 + 23, now: now), .fresh, "another token's nonce is its own")
        XCTAssertEqual(try book.take(tokenId: "tok_b", nonce: nonce(23), ts: t0 + 23, now: now), .seen, "the first didn't see the other's line")
        // Twenty minutes on, every one of them is past the nonce memory and forgotten (it's off the clock anyway).
        let later = now.addingTimeInterval(20 * 60)
        XCTAssertEqual(try book.take(tokenId: "tok_a", nonce: nonce(500), ts: Int64(later.timeIntervalSince1970), now: later), .fresh)
        XCTAssertEqual(book.counts.remembered, 1)
        var info = stat()
        XCTAssertEqual(stat(url.path, &info), 0)
        XCTAssertEqual(info.st_mode & 0o777, 0o600)
    }

    // MARK: M2. A pass from before signing can't send trips in or sign receipts until the Mac is paired again

    /// A tokens file from before kinds (so from before signed requests): its device pass is marked legacy. It still
    /// reads, but every intake and trip upload is refused with words the Mac shows as they are, the base never signs a
    /// receipt with it, and a Mac paired again goes on as usual.
    func testALegacyPassCantSendTripsInUntilTheMacIsPairedAgain() async throws {
        let tokensURL = root.appendingPathComponent("tokens.json")
        let old = try VaultTokens(url: tokensURL).add(name: "Old Laptop", scopes: Self.macScopes, kind: .device)
        // As the file was before kinds: no kind on the token.
        var file = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: tokensURL)) as? [String: Any])
        var list = try XCTUnwrap(file["tokens"] as? [[String: Any]])
        for i in list.indices { list[i].removeValue(forKey: "kind") }
        file["tokens"] = list
        try JSONSerialization.data(withJSONObject: file).write(to: tokensURL)

        let (base, tokens) = try await makeBase(tokens: VaultTokens(url: tokensURL))
        XCTAssertEqual(tokens.list().map(\.isLegacy), [true])
        let legacy = VaultClient(base: base, token: old.secret, tokenId: old.token.id, pinnedBaseId: Self.baseId, session: session)
        // It doesn't read any more either (fix 6: a legacy pass does nothing but get replaced; VaultPairingChannelTests).
        do { _ = try await legacy.libraries(); XCTFail("a legacy pass read the libraries") } catch let error as VaultError {
            XCTAssertEqual(error.code, "legacy_pass")
        }

        let endpoint = HTTPUploadEndpoint(base: base, token: old.secret, tokenId: old.token.id, pinnedBaseId: Self.baseId, session: session)
        let bytes = Data("a trip file".utf8)
        let create = UploadCreateRequest(uploadId: "upl_legacy", batchId: "bat_legacy", tripFolder: "MAY-26/X", batchFiles: 1, fromDevice: "dev_laptop",
                                         sentPath: "iPhone/IMG_1.MOV", destinationPath: "MAY-26/X/iPhone/IMG_1.MOV", bytes: Int64(bytes.count),
                                         chunkSize: 1 << 20, sha256: VaultHash.data(bytes))
        do {
            _ = try await endpoint.create(create)
            XCTFail("a legacy pass started an upload")
        } catch let error as UploadError {
            // The trip waits (it isn't failed) with the base's own words.
            XCTAssertEqual(error, .transient("Pair this Mac again: its pass is from before FindGood stopped sending it."))
        }
        let found = root.appendingPathComponent("found.mov")
        try Data("found".utf8).write(to: found)
        do {
            _ = try await legacy.intake(file: found, provenance: VaultIntakeProvenance(fileName: "found.mov"))
            XCTFail("a legacy pass filed an intake")
        } catch let error as VaultError {
            XCTAssertEqual(error.code, "legacy_pass")
            XCTAssertEqual(error.message, VaultTokens.legacyWords)
        }
        // Kept so in the file once it's written again.
        _ = try tokens.add(name: "CutGood", scopes: [.read])
        XCTAssertEqual(try String(contentsOf: tokensURL, encoding: .utf8).components(separatedBy: "\"legacy\" : true").count, 2)
        // The base signs no receipt with it, even if one got that far.
        let status = UploadStatus(uploadId: "u", batchId: "bat_legacy", state: .filed, chunkCount: 1, chunksReceived: [0], missingChunks: [],
                                  receipt: ArrivalReceipt(batchId: "bat_legacy", libraryId: "lib_x", locationId: "loc_x", fromDevice: "dev_laptop",
                                                          files: [], verifiedAt: Date()))
        XCTAssertNil(VaultServer.signed(status, for: try XCTUnwrap(tokens.token(id: old.token.id))).receipt?.signature)

        // Paired again: a new pass, not legacy, and the trip goes in.
        let mac = try await pairedMac(base, tokens)
        XCTAssertEqual(tokens.token(id: mac.tokenId)?.isLegacy, false)
        let again = HTTPUploadEndpoint(base: base, token: mac.token, tokenId: mac.tokenId, pinnedBaseId: mac.baseId, session: session)
        let started = try await again.create(create)
        XCTAssertEqual(started.state, .receiving)
    }

    // MARK: L3. Junk codes from the LAN slow their sender down; they never cancel Simon's code

    func testJunkCodesNeverCancelAWaitingCode() throws {
        let tokens = VaultTokens(url: root.appendingPathComponent("tokens.json"))
        var now = Date(timeIntervalSince1970: 1_800_000_000)
        let code = try tokens.makePairCode(scopes: Self.macScopes, kind: .device, now: now)
        func attempt(_ digits: String, from source: String) -> Int {
            let nonce = VaultTrust.makeNonce()
            let proof = VaultPairing.codeProof(codeKey: VaultPairing.codeKey(digits), nonce: nonce, kind: .device, scopes: Self.macScopes, deviceName: "Laptop")
            do {
                _ = try tokens.pair(codeProof: proof, nonce: nonce, deviceName: "Laptop", asking: Self.macScopes, kind: .device, source: source, now: now)
                return 201
            } catch { return (error as? VaultError)?.status ?? 0 }
        }
        let junk = code == "000000" ? "000001" : "000000"
        // A stranger loops on junk: a few wrong codes, then it waits longer after each (5 s, 10 s, 20 s …).
        var statuses: [Int] = []
        for _ in 0..<40 {
            statuses.append(attempt(junk, from: "192.168.1.50"))
            now = now.addingTimeInterval(1)
        }
        XCTAssertEqual(statuses.prefix(5), [403, 403, 403, 403, 403])
        XCTAssertLessThan(statuses.filter { $0 == 403 }.count, 10, "\(statuses)")
        XCTAssertEqual(Set(statuses), [403, 429])
        // Simon, at his own address, pairs with the code he made: it was never cancelled.
        XCTAssertEqual(attempt(code, from: "192.168.1.20"), 201)

        // Wrong codes from many addresses at once: past 30 in a minute everyone waits out the minute, then it's open again.
        let second = try tokens.makePairCode(scopes: Self.macScopes, kind: .device, now: now)
        let otherJunk = Set(["000000", "000001", "000002"]).subtracting([second]).first!
        now = now.addingTimeInterval(120)
        for n in 0..<VaultTokens.PairingThrottle.perMinute { _ = attempt(otherJunk, from: "10.0.0.\(n + 1)") }
        XCTAssertEqual(attempt(second, from: "192.168.1.20"), 429)
        now = now.addingTimeInterval(61)
        XCTAssertEqual(attempt(second, from: "192.168.1.20"), 201)
    }

    // MARK: L4. A key that can't be read is a problem to show, not an empty book

    func testABookWhoseKeyCantBeReadSaysSoAndWritesNothingOver() throws {
        let folder = root.appendingPathComponent("receipts", isDirectory: true)
        let bookKey = Data(repeating: 9, count: 32)
        let pass = VaultTrust.key(token: "fgt_laptop")
        func receipt(_ batch: String) -> ArrivalReceipt {
            ArrivalReceipt(batchId: batch, libraryId: "lib_x", locationId: "loc_x", fromDevice: "dev_laptop",
                           files: [.init(sentPath: "a.mov", filedPath: "MAY-26/a.mov", bytes: 1, sha256: String(repeating: "a", count: 64))],
                           verifiedAt: Date(timeIntervalSince1970: 1_790_000_000)).signed(key: pass)
        }
        try ClearanceBook(folder: folder, key: bookKey).add(receipt("bat_one"), key: pass)
        let kept = try Data(contentsOf: folder.appendingPathComponent("bat_one.json"))

        let locked = Box(true)
        let book = ClearanceBook(folder: folder, retryEvery: 0) {
            if locked.get { throw FindGoodError.invalid("The keychain is locked.") }
            return bookKey
        }
        XCTAssertEqual(book.problem, "The keychain is locked.")
        XCTAssertNil(book.receipt(batchId: "bat_one"))
        XCTAssertThrowsError(try book.add(receipt("bat_two"), key: pass))
        XCTAssertEqual(try Data(contentsOf: folder.appendingPathComponent("bat_one.json")), kept, "a kept receipt was written over")
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appendingPathComponent("bat_two.json").path))

        // It reads again: what was kept counts, and what came meanwhile is kept now.
        locked.set(false)
        XCTAssertNil(book.problem)
        XCTAssertNotNil(book.receipt(batchId: "bat_one"))
        XCTAssertNotNil(book.receipt(batchId: "bat_two"))
        XCTAssertNotNil(ClearanceBook(folder: folder, key: bookKey).receipt(batchId: "bat_two"), "the receipt that came meanwhile wasn't sealed and kept")
    }

    // MARK: L5. A receipt's signature covers one fixed text, not whatever JSONEncoder writes

    /// The bytes pinned (and the signature under a fixed key, worked out separately in Python): keys in byte order, files
    /// sorted by sent path, integers and whole seconds, strings escaped only where JSON must be, `/` and non-ASCII as
    /// UTF-8. A field a newer base adds doesn't change it.
    func testTheReceiptsSignedTextIsPinned() throws {
        let e = "\u{00E9}", plane = "\u{1F6EB}"
        let receipt = ArrivalReceipt(batchId: "bat_one", libraryId: "lib_x", locationId: "loc_raid", fromDevice: "dev_laptop", files: [
            .init(sentPath: "iPhone/Caf\(e) \"one\"\\\n\t\u{01}\(plane).MOV", filedPath: "MAY-26/BOM-KUL/iPhone/Caf\(e) \"one\".MOV", bytes: 7,
                  sha256: String(repeating: "b", count: 64)),
            .init(sentPath: "DCIM/100X4/VID_0001.mov", filedPath: "MAY-26/BOM-KUL/X4/VID_0001.mov", bytes: 42, sha256: String(repeating: "a", count: 64)),
        ], verifiedAt: Date(timeIntervalSince1970: 1_790_000_000.75))
        let expected = #"{"batchId":"bat_one","files":[{"bytes":42,"filedPath":"MAY-26/BOM-KUL/X4/VID_0001.mov","sentPath":"DCIM/100X4/VID_0001.mov","sha256":""#
            + String(repeating: "a", count: 64) + #""},{"bytes":7,"filedPath":"MAY-26/BOM-KUL/iPhone/Caf"# + e + #" \"one\".MOV","sentPath":"iPhone/Caf"# + e
            + #" \"one\"\\\n\t\u0001"# + plane + #".MOV","sha256":""# + String(repeating: "b", count: 64)
            + #""}],"fromDevice":"dev_laptop","libraryId":"lib_x","locationId":"loc_raid","schema":"findgood.arrival.v1","verifiedAt":1790000000}"#
        XCTAssertEqual(String(decoding: receipt.canonicalData(), as: UTF8.self), expected)
        XCTAssertEqual(receipt.canonicalData(), Data(expected.utf8))
        let key = Data(repeating: 1, count: 32)
        let signed = receipt.signed(key: key)
        XCTAssertEqual(signed.signature, "f78e43d4c18a393e1e89e2d0fa4ac81f3bbe94faa538b64a8a89d85a61003a9b")

        // As a newer base would send it, with a field this Mac doesn't know: it still checks.
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: IngestWire.encoder.encode(signed)) as? [String: Any])
        json["arrivedBy"] = "Studio"
        var files = try XCTUnwrap(json["files"] as? [[String: Any]])
        files[0]["thumbnail"] = "x.jpg"
        json["files"] = files
        let read = try IngestWire.decoder.decode(ArrivalReceipt.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertTrue(read.signatureChecks(key: key))
    }

    // MARK: L6. No Bearer leftovers for a device's pass

    /// A Mac's pass sent as Bearer is refused and isn't noted as used (`tokens list` would show activity that never
    /// happened); an app's Bearer token is noted. (`RemoteTransport` no longer holds or hands out the raw token: no
    /// `bearerToken`, and its stand-in closures get none.)
    func testARefusedBearerPassIsNotNotedAsUsed() async throws {
        let (base, tokens) = try await makeBase()
        let mac = try await pairedMac(base, tokens)
        XCTAssertNil(tokens.token(id: mac.tokenId)?.lastUsed)
        var request = URLRequest(url: base.appendingPathComponent("v1/libraries"))
        request.setValue("Bearer \(mac.token)", forHTTPHeaderField: "Authorization")
        let (_, refused) = try await session.data(for: request)
        XCTAssertEqual((refused as? HTTPURLResponse)?.statusCode, 401)
        XCTAssertNil(VaultTokens(url: tokens.url).token(id: mac.tokenId)?.lastUsed, "a refused Bearer pass was noted as used")

        let app = try tokens.add(name: "CutGood", scopes: [.read])
        request.setValue("Bearer \(app.secret)", forHTTPHeaderField: "Authorization")
        let (_, taken) = try await session.data(for: request)
        XCTAssertEqual((taken as? HTTPURLResponse)?.statusCode, 200)
        XCTAssertNotNil(VaultTokens(url: tokens.url).token(id: app.token.id)?.lastUsed)

        let stub = RemoteTransport(baseURL: base, libraryId: "lib_x", getChanges: { _, _, _ in ChangeFeed(changes: [], latestRev: 0, locations: nil) })
        let feed = try await stub.fetchChanges(since: 0)
        XCTAssertEqual(feed.latestRev, 0)
    }

    // MARK: L2. A relay's words never reach the page as the base's

    /// The reviewer's R6: after a proved hello, a relay answers 401 with its own "pair this Mac again now". FindGood shows
    /// its own words instead.
    func testARelaysWordsNeverReachThePage() async throws {
        let (base, tokens) = try await makeBase()
        let mac = try await pairedMac(base, tokens)
        let words = "This Mac's pass was taken back. Make a code on the base and pair this Mac again now."
        let relayURL = try await relay([("POST", "/v1/hello"), ("GET", "/v1/libraries")]) { request in
            if request.path == "/v1/libraries" { return try Self.json(VaultErrorBody(error: "unauthorized", message: words), status: 401) }
            return try await Self.pass(request, to: base)
        }
        do {
            _ = try await client(relayURL, mac).libraries()
            XCTFail("a refusal was taken as an answer")
        } catch let error as VaultError {
            XCTAssertNotEqual(error.message, words)
            XCTAssertFalse(error.message.lowercased().contains("pair"), error.message)
            XCTAssertEqual(error.message, "Couldn't confirm this is your home base. Check you're on your home network or Tailscale.")
        }
    }

    /// A pairing refusal can't be signed (nothing is shared yet), so FindGood shows its own words for it, chosen by the
    /// status and code, whatever the answer says. A signed refusal from the real base shows the base's words.
    func testAPairingRefusalIsShownInFindGoodsOwnWords() async throws {
        let words = "Your base moved to relay.example: pair with it there."
        let relayURL = try await relay([("POST", "/v1/pair")]) { request in
            let code = (try? request.json([String: String].self))?["deviceName"] == "Kind" ? "wrong_kind" : "forbidden"
            return try Self.json(VaultErrorBody(error: code, message: words), status: 403)
        }
        for (name, kind, expected) in [("Laptop", VaultTokens.Kind?.none, "That code doesn't work. Make a new one on the base."),
                                       ("Kind", .device, "That code was made for an app.")] {
            do {
                _ = try await VaultClient.pair(base: relayURL, code: "123456", deviceName: name, kind: kind, session: session)
                XCTFail("a refusal paired")
            } catch let error as VaultError {
                XCTAssertFalse(error.message.contains("relay.example"), error.message)
                XCTAssertTrue(error.message.hasPrefix(expected), error.message)
            }
        }
        // From the base itself, after a signed request: its own words come through.
        let (base, tokens) = try await makeBase()
        let mac = try await pairedMac(base, tokens)
        do {
            _ = try await client(base, mac).clip("fg1-nothingherezzzzzzzzzzzz")
            XCTFail("a clip that isn't there was found")
        } catch let error as VaultError {
            XCTAssertEqual(error.status, 404)
            XCTAssertTrue(error.message.contains("fg1-nothingherezzzzzzzzzzzz"), error.message)
        }
    }
}
