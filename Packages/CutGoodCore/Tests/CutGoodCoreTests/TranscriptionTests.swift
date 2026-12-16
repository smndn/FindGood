import XCTest
import AVFoundation
import CryptoKit
@testable import CutGoodCore

private final class TranscriptionProtocol: URLProtocol {
    static var handler: ((URLRequest) throws -> (Int, [String: Any]))!
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        do {
            let (status, object) = try Self.handler(request)
            client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: try JSONSerialization.data(withJSONObject: object))
            client?.urlProtocolDidFinishLoading(self)
        } catch { client?.urlProtocol(self, didFailWithError: error) }
    }
    override func stopLoading() {}
}

@MainActor final class TranscriptionTests: XCTestCase {
    var root: URL!
    var file: URL!
    var source: LocalSource!
    var saved: TranscriptionAttempt!
    var paths = [String]()
    var bodies = [[String: Any]]()
    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        file = root.appendingPathComponent("original.wav")
        let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 48_000)!
        buffer.frameLength = 48_000
        for i in 0..<48_000 { buffer.floatChannelData![0][i] = Float(sin(Double(i) * 0.03) * 0.1) }
        do { let audio = try AVAudioFile(forWriting: file, settings: format.settings); try audio.write(from: buffer) }
        source = try AudioService.inspect(file)
        saved = try TranscriptionAttempt(userId: "user", organizationId: "org", projectId: "project", source: source, language: "en")
        paths = []; bodies = []
    }
    override func tearDownWithError() throws { TranscriptionProtocol.handler = nil; try FileManager.default.removeItem(at: root) }
    func client() -> APIClient {
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [TranscriptionProtocol.self]
        return APIClient(token: { "offline.token" }, configuration: config)
    }
    func readBody(_ request: URLRequest) throws -> Data {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open(); defer { stream.close() }
        var result = Data(); var buffer = [UInt8](repeating: 0, count: 4096)
        while true { let count = stream.read(&buffer, maxLength: buffer.count); if count <= 0 { break }; result.append(contentsOf: buffer.prefix(count)) }
        return result
    }
    func copyObject(expiry: String = "2099-09-08T01:00:00.000Z") -> [String: Any] {
        ["formatVersion": "cutgood.metadata.v1", "parentAssetId": "parent", "copyAssetId": "copy", "verification": "pending", "idempotentReplay": false,
         "upload": ["assetId": "copy", "state": "pending", "policy": ["automaticCleanup": false, "mediaMode": "local", "originalRetainedInCloud": false, "providerTransmissionRequired": true, "temporaryProcessingCopy": true, "temporaryExpiresAt": expiry, "cleanup": "delete-after-terminal-job-or-expiry", "warning": "Temporary encrypted copy required"]], "lifecycle": ["automaticCleanup": false]]
    }
    func transcriptObject() -> [String: Any] {
        ["schemaVersion": "cutgood.engine.transcript.v1", "transcriptId": "job:transcript:v1", "jobId": "job", "assetId": "parent", "projectId": "project", "sourceSha256": source.sha256,
         "provider": "elevenlabs", "model": "scribe_v2", "settings": ["language": "en", "vocabulary": []], "text": "Fixture", "transcriptSha256": SHA256.hash(data: Data("Fixture".utf8)).hex,
         "words": [["id": "job:transcript:v1:w0", "text": "Fixture", "sourceIndex": 0, "startUs": 0, "endUs": 900000, "flags": []]],
         "timing": ["unit": "microseconds", "origin": "source-audio-start", "flags": []],
         "provenance": ["durationUs": source.durationUs, "processingCopy": ["assetId": "copy", "parentAssetId": "parent", "verification": "full-encoded-audio-equality-v1", "sourceSha256": source.sha256, "byteSize": source.byteSize, "durationUs": source.durationUs, "sampleRateHz": source.sampleRateHz, "channels": source.channels, "verifiedAt": "2026-09-08T00:00:00.000Z", "temporaryExpiresAt": "2099-09-08T01:00:00.000Z"]], "createdAt": "2026-09-08T00:00:00.000Z"]
    }
    func success(_ request: URLRequest, state: String = "succeeded", dispatch: Bool = true, fixedToken: Bool = true) throws -> (Int, [String: Any]) {
        XCTAssertEqual(request.url?.host, "api.cutgood.org")
        if fixedToken { XCTAssertEqual(request.value(forHTTPHeaderField: "Cookie"), "CF_Authorization=offline.token") }
        XCTAssertNil(request.value(forHTTPHeaderField: "Cf-Access-Jwt-Assertion"))
        let path = request.url!.path; paths.append(path)
        if request.httpMethod != "GET" {
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-CutGood-CSRF"), "1")
            let bytes = try readBody(request)
            if request.httpMethod == "PUT" {
                XCTAssertEqual(bytes, try Data(contentsOf: file)); XCTAssertTrue(saved.uploadAttempted)
                XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "audio/wav")
            } else { bodies.append(try JSONSerialization.jsonObject(with: bytes) as! [String: Any]) }
        }
        if path.hasSuffix("/local-sources") {
            return (201, ["formatVersion": "cutgood.metadata.v1", "assetId": "parent", "sourceSha256": source.sha256, "durationUs": source.durationUs, "identityBasis": "client-attested", "availability": "relink-required", "idempotentReplay": false])
        }
        if path.hasSuffix("/processing-copies") { return (201, copyObject()) }
        if path.hasSuffix("/bytes") { return (200, ["uploaded": true]) }
        if path.hasSuffix("/finalize") { return (200, ["upload": ["assetId": "copy", "state": "ready", "sourceSha256": source.sha256, "verifiedBytes": source.byteSize, "durationUs": source.durationUs]]) }
        if path.hasSuffix("/assets/copy/jobs") {
            XCTAssertTrue(saved.jobSubmissionAttempted)
            return (202, ["job": ["jobId": "job", "requestId": "request", "state": "queued", "idempotentReplay": false], "execution": ["durableRunner": true, "dispatchAvailable": dispatch]])
        }
        if path.hasSuffix("/jobs/job") {
            return (200, ["job": ["jobId": "job", "assetId": "copy", "state": state, "usageState": "settled", "transcriptId": state == "succeeded" ? "job:transcript:v1" : NSNull(), "errorCode": NSNull(), "createdAt": "2026-09-08", "updatedAt": "2026-09-08"], "execution": ["durableRunner": true, "dispatchAvailable": dispatch]])
        }
        if path.hasSuffix("/transcripts/job:transcript:v1") { return (200, ["transcript": transcriptObject()]) }
        XCTFail("Unexpected route \(path)"); throw CoreError.invalid("Unexpected route")
    }
    func run(wait: @escaping () async throws -> Void = {}) async throws -> Transcript {
        try await TranscriptionRunner.run(attempt: saved, file: file, client: client(), authorize: {}, save: { a in
            // Actual disk round trip models close/reopen after every acknowledged step.
            let url = self.root.appendingPathComponent("attempt.json")
            try JSONEncoder().encode(a).write(to: url, options: .atomic)
            self.saved = try JSONDecoder().decode(TranscriptionAttempt.self, from: Data(contentsOf: url))
        }, progress: { _ in }, wait: wait)
    }
    func testRealContractSequenceAndExactEncodedBody() async throws {
        let initial = saved!
        TranscriptionProtocol.handler = { try self.success($0) }
        let transcript = try await run()
        XCTAssertEqual(transcript.assetId, "parent"); XCTAssertEqual(saved.jobId, "job")
        XCTAssertEqual(paths.count, 7)
        XCTAssertEqual(bodies[0]["requestKey"] as? String, initial.registrationKey)
        XCTAssertEqual(Set(bodies[0].keys), Set(["formatVersion", "requestKey", "originalFilename", "contentType", "sourceSha256", "byteSize", "durationUs", "sampleRateHz", "channels"]))
        XCTAssertEqual(bodies[1]["acknowledgesTemporaryStorage"] as? Bool, true)
        XCTAssertEqual(bodies[1]["acknowledgesProviderTransmission"] as? Bool, true)
        XCTAssertNil(bodies[1]["originalFilename"]); XCTAssertEqual(bodies[1]["temporaryTtlSeconds"] as? Int, 3600)
        XCTAssertEqual(bodies.last?["requestKey"] as? String, initial.jobKey)
        XCTAssertNil(bodies.last?["formatVersion"])
        XCTAssertEqual(try AudioService.hashFile(file), source.sha256)
    }
    func testLostRegistrationReceiptReplaysIdenticalKey() async throws {
        var lost = false
        TranscriptionProtocol.handler = { request in
            let result = try self.success(request)
            if request.url!.path.hasSuffix("/local-sources") && !lost { lost = true; throw URLError(.networkConnectionLost) }
            return result
        }
        do { _ = try await run(); XCTFail() } catch {}
        XCTAssertNil(saved.assetId)
        _ = try await run()
        XCTAssertEqual(bodies[0]["requestKey"] as? String, bodies[1]["requestKey"] as? String)
    }
    func testLostPutReceiptResumesFinalizeWithoutRepeatingBytes() async throws {
        TranscriptionProtocol.handler = { request in
            let result = try self.success(request)
            if request.httpMethod == "PUT" { throw URLError(.networkConnectionLost) }
            return result
        }
        do { _ = try await run(); XCTFail() } catch {}
        XCTAssertTrue(saved.uploadAttempted); XCTAssertFalse(saved.finalized)
        _ = try await run()
        XCTAssertEqual(paths.filter { $0.hasSuffix("/bytes") }.count, 1)
    }
    func testLostJobReceiptReplaysSameKeyAfterExpiry() async throws {
        var lost = false
        TranscriptionProtocol.handler = { request in
            let result = try self.success(request)
            if request.url!.path.hasSuffix("/assets/copy/jobs") && !lost { lost = true; throw URLError(.networkConnectionLost) }
            return result
        }
        do { _ = try await run(); XCTFail() } catch {}
        XCTAssertTrue(saved.jobSubmissionAttempted); XCTAssertNil(saved.jobId)
        let key = saved.jobKey
        // Expiration bypass is only for recovering an already attempted job envelope.
        saved.copy = try JSONDecoder().decode(ProcessingCopyReceipt.self, from: JSONSerialization.data(withJSONObject: copyObject(expiry: "2020-01-01T00:00:00.000Z")))
        TranscriptionProtocol.handler = { request in
            if request.url!.path.contains("/transcripts/") { throw URLError(.notConnectedToInternet) }
            return try self.success(request)
        }
        do { _ = try await run(); XCTFail() } catch {}
        XCTAssertEqual(saved.jobId, "job"); XCTAssertEqual(saved.jobKey, key)
        XCTAssertEqual(paths.filter { $0.hasSuffix("/assets/copy/jobs") }.count, 2)
    }
    func testUncertainJobNeverCreatesReplacement() async throws {
        TranscriptionProtocol.handler = { try self.success($0, state: "submission_uncertain") }
        for _ in 0..<2 { do { _ = try await run(); XCTFail() } catch { XCTAssertTrue(error.localizedDescription.contains("uncertain")) } }
        XCTAssertEqual(paths.filter { $0.hasSuffix("/assets/copy/jobs") }.count, 1)
        XCTAssertFalse(paths.contains { $0.hasSuffix("/recover") })
    }
    func testCancellationDuringPollPreservesJobAndResumeReadsOnly() async throws {
        TranscriptionProtocol.handler = { try self.success($0, state: "submitting") }
        let task = Task { try await self.run(wait: { try await Task.sleep(for: .seconds(20)) }) }
        for _ in 0..<200 { if saved.jobId != nil && saved.lastState == "submitting" { break }; try await Task.sleep(for: .milliseconds(5)) }
        task.cancel()
        do { _ = try await task.value; XCTFail() } catch {}
        XCTAssertEqual(saved.jobId, "job")
        paths = []
        TranscriptionProtocol.handler = { try self.success($0) }
        _ = try await run()
        XCTAssertEqual(paths.count, 2); XCTAssertTrue(paths[0].hasSuffix("/jobs/job"))
    }
    func testExpiredCopyStopsBeforeUpload() async throws {
        TranscriptionProtocol.handler = { request in
            if request.url!.path.hasSuffix("/processing-copies") { return (201, self.copyObject(expiry: "2020-01-01T00:00:00.000Z")) }
            return try self.success(request)
        }
        do { _ = try await run(); XCTFail() } catch { XCTAssertTrue(error.localizedDescription.contains("expired")) }
        XCTAssertFalse(saved.uploadAttempted); XCTAssertFalse(paths.contains { $0.hasSuffix("/bytes") })
    }
    // MARK: Tokens that expire during slow steps

    /// A Clerk-like token source: JWT-shaped tokens that expire `life` seconds after minting,
    /// a cache that hands the last one out until it is within `buffer` of expiry (ClerkKit keeps
    /// 10 s), and a forced mint on request.
    final class ExpiringTokens: @unchecked Sendable {
        let life: TimeInterval, buffer: TimeInterval
        private let lock = NSLock()
        private var cached: (token: String, expires: Date)?
        private(set) var forced = 0
        init(life: TimeInterval, buffer: TimeInterval) { self.life = life; self.buffer = buffer }
        func token(force: Bool) -> String {
            lock.lock(); defer { lock.unlock() }
            if !force, let cached, cached.expires.timeIntervalSinceNow > buffer { return cached.token }
            if force { forced += 1 }
            let expires = Date().addingTimeInterval(life)
            let claims = try! JSONSerialization.data(withJSONObject: ["exp": expires.timeIntervalSince1970, "jti": UUID().uuidString])
            let payload = claims.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
            let token = "eyJhbGciOiJub25lIn0.\(payload).sig"
            cached = (token, expires)
            return token
        }
        static func expired(_ request: URLRequest) -> Bool {
            let bearer = String((request.value(forHTTPHeaderField: "Authorization") ?? "").dropFirst("Bearer ".count))
            return JWTClaims.expiry(of: bearer).map { $0 <= Date() } ?? true
        }
    }
    /// The API as it behaves in production: the token is checked only once the whole request,
    /// body included, has arrived, so a slow upload's token must outlive the upload.
    func expiringServer(upload: @escaping () -> TimeInterval, copyDelay: TimeInterval = 0, refusedPuts: @escaping () -> Void = {}) {
        TranscriptionProtocol.handler = { request in
            if request.httpMethod == "PUT" { Thread.sleep(forTimeInterval: upload()) }
            if request.url!.path.hasSuffix("/processing-copies") { Thread.sleep(forTimeInterval: copyDelay) }
            if ExpiringTokens.expired(request) {
                if request.httpMethod == "PUT" { refusedPuts() }
                self.paths.append(request.url!.path)
                return (401, ["error": ["code": "authentication_required", "message": "Sign in through Clerk."]])
            }
            return try self.success(request, fixedToken: false)
        }
    }
    func run(tokens: ExpiringTokens) async throws -> Transcript {
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [TranscriptionProtocol.self]
        let client = APIClient(tokenProvider: { tokens.token(force: $0) }, authentication: .oauthBearer, configuration: config)
        return try await TranscriptionRunner.run(attempt: saved, file: file, client: client, authorize: {}, save: { a in
            let url = self.root.appendingPathComponent("attempt.json")
            try JSONEncoder().encode(a).write(to: url, options: .atomic)
            self.saved = try JSONDecoder().decode(TranscriptionAttempt.self, from: Data(contentsOf: url))
        }, progress: { _ in }, wait: {})
    }

    /// Simon's long clips: one chunk after another, each with a slow step before the upload
    /// and an upload that takes most of a token's life. The cached token would run out before
    /// an upload ended; the upload's own freshly minted token does not, and a request refused
    /// on the way (a cached token that ran out during the slow step) is sent once more.
    func testSlowChunkedUploadsOutliveCachedTokens() async throws {
        let tokens = ExpiringTokens(life: 2.4, buffer: 0.3)
        let lock = NSLock(); var refusedPuts = 0
        expiringServer(upload: { 1.6 }, copyDelay: 1.0, refusedPuts: { lock.lock(); refusedPuts += 1; lock.unlock() })
        for chunk in 0..<2 {
            if chunk > 0 { saved = try TranscriptionAttempt(userId: "user", organizationId: "org", projectId: "project", source: source, language: "en") }
            let transcript = try await run(tokens: tokens)
            XCTAssertEqual(transcript.assetId, "parent", "chunk \(chunk) transcribed")
            XCTAssertTrue(saved.finalized); XCTAssertEqual(saved.jobId, "job")
        }
        XCTAssertEqual(refusedPuts, 0, "no upload ever carried a token that ran out before it ended")
        XCTAssertEqual(paths.filter { $0.hasSuffix("/bytes") }.count, 2, "one PUT per chunk")
        XCTAssertGreaterThanOrEqual(tokens.forced, 2, "each upload starts with a newly minted token")
    }

    // MARK: Upload tickets

    static let ticket = "cgut_" + String(repeating: "T", count: 43)
    func copyObject(ticket: Any?) -> [String: Any] {
        var object = copyObject()
        if let ticket { object["uploadTicket"] = ticket }
        return object
    }
    var savedJSON: String { (try? String(contentsOf: root.appendingPathComponent("attempt.json"), encoding: .utf8)) ?? "" }

    /// The processing copy's ticket is decoded, sent on this run's PUT beside the bearer token,
    /// sent on no other request, and never saved with the attempt.
    func testUploadTicketIsSentOnlyOnThePutAndNeverSaved() async throws {
        let lock = NSLock(); var headers = [String: String?]()
        TranscriptionProtocol.handler = { request in
            lock.lock(); headers[request.httpMethod! + " " + request.url!.path] = request.value(forHTTPHeaderField: UploadTicket.header); lock.unlock()
            if request.httpMethod == "PUT" { XCTAssertEqual(request.value(forHTTPHeaderField: "Cookie"), "CF_Authorization=offline.token", "the bearer token goes too") }
            if request.url!.path.hasSuffix("/processing-copies") { _ = try self.success(request); return (201, self.copyObject(ticket: ["ticket": Self.ticket, "expiresAt": "2099-01-01T00:00:00.000Z"])) }
            return try self.success(request)
        }
        _ = try await run()
        XCTAssertEqual(headers["PUT /api/projects/project/uploads/copy/bytes"], .some(Self.ticket))
        XCTAssertEqual(headers.filter { $0.value != nil }.count, 1, "no other request carries the ticket")
        XCTAssertTrue(saved.finalized)
        XCTAssertFalse(savedJSON.isEmpty); XCTAssertFalse(savedJSON.contains(Self.ticket), "the ticket is never saved")
        XCTAssertFalse(String(describing: UploadTicket(ticket: Self.ticket, expiresAt: "x")).contains(Self.ticket), "printing a ticket hides it")
    }

    /// A server from before tickets answers none; one that cannot issue one answers null; a
    /// malformed one is ignored. Each uploads with the bearer token alone, as before.
    func testNoTicketFromAnOldServerMeansABearerOnlyUpload() async throws {
        var parent: TranscriptionAttempt = saved; parent.assetId = "parent"
        for answer in [nil, NSNull(), ["ticket": "bad ticket\r\nX: y", "expiresAt": "2099-01-01T00:00:00.000Z"], ["expiresAt": "2099"]] as [Any?] {
            TranscriptionProtocol.handler = { _ in (201, self.copyObject(ticket: answer)) }
            let created = try await client().createProcessingCopy(parent)
            XCTAssertNil(created.uploadTicket, "\(String(describing: answer))"); XCTAssertEqual(created.receipt.copyAssetId, "copy")
        }
        TranscriptionProtocol.handler = { _ in (201, self.copyObject(ticket: ["ticket": Self.ticket, "expiresAt": "2099-01-01T00:00:00.000Z"])) }
        let issued = try await client().createProcessingCopy(parent)
        XCTAssertEqual(issued.uploadTicket, UploadTicket(ticket: Self.ticket, expiresAt: "2099-01-01T00:00:00.000Z"))
        var puts = [String?]()
        TranscriptionProtocol.handler = { request in
            if request.httpMethod == "PUT" { puts.append(request.value(forHTTPHeaderField: UploadTicket.header)) }
            return try self.success(request)
        }
        _ = try await run()
        XCTAssertEqual(puts, [nil])
    }

    /// The API with tickets: a PUT with the ticket it issued is accepted whatever its bearer token
    /// says; one without (or with a refused ticket) falls back to the token, checked at the end.
    func ticketServer(upload: @escaping () -> TimeInterval, issue: Bool = true, honour: Bool = true, puts: @escaping (_ ticket: String?, _ expiredToken: Bool) -> Void = { _, _ in }) {
        TranscriptionProtocol.handler = { request in
            if request.httpMethod == "PUT" { Thread.sleep(forTimeInterval: upload()) }
            let sent = request.value(forHTTPHeaderField: UploadTicket.header)
            if request.httpMethod == "PUT" { puts(sent, ExpiringTokens.expired(request)) }
            if request.httpMethod == "PUT" && honour && sent == Self.ticket { self.paths.append(request.url!.path); return (200, ["uploaded": true]) }
            if ExpiringTokens.expired(request) {
                self.paths.append(request.url!.path)
                return (401, ["error": ["code": "authentication_required", "message": "Sign in through Clerk."]])
            }
            if request.url!.path.hasSuffix("/processing-copies") {
                _ = try self.success(request, fixedToken: false)
                return (201, self.copyObject(ticket: issue ? ["ticket": Self.ticket, "expiresAt": "2099-01-01T00:00:00.000Z"] : nil))
            }
            return try self.success(request, fixedToken: false)
        }
    }

    /// The upload that used to fail as UPLOAD_OUTLASTED_TOKEN: slower than a token lasts. With its
    /// ticket it lands although its token had run out by the time the body arrived.
    func testATicketUploadSucceedsAfterItsTokenExpired() async throws {
        let tokens = ExpiringTokens(life: 1.0, buffer: 0.2)
        var seen = [(String?, Bool)]()
        ticketServer(upload: { 1.5 }, puts: { seen.append(($0, $1)) })
        let transcript = try await run(tokens: tokens)
        XCTAssertEqual(transcript.assetId, "parent"); XCTAssertTrue(saved.finalized)
        XCTAssertEqual(seen.count, 1, "one PUT")
        XCTAssertEqual(seen.first?.0, Self.ticket); XCTAssertEqual(seen.first?.1, true, "its bearer token had expired")
        XCTAssertFalse(savedJSON.contains(Self.ticket))
    }

    /// A refused ticket (or none at all) is the bearer path exactly as before: a slow upload fails
    /// as UPLOAD_OUTLASTED_TOKEN and is not resent; the attempt may PUT again, and that resumed PUT
    /// (a new run, the copy already made) has no ticket and goes with its token.
    func testARefusedTicketFallsBackToTheBearerPath() async throws {
        let tokens = ExpiringTokens(life: 1.0, buffer: 0.2)
        var uploadSeconds = 1.5, seen = [String?]()
        ticketServer(upload: { uploadSeconds }, honour: false, puts: { ticket, _ in seen.append(ticket) })
        do { _ = try await run(tokens: tokens); XCTFail("an expired upload was accepted") }
        catch let error as APIError { XCTAssertEqual(error.code, APIError.uploadOutlastedToken) }
        XCTAssertEqual(seen, [Self.ticket], "sent once with its ticket, not resent")
        XCTAssertFalse(saved.uploadAttempted)
        uploadSeconds = 0.1
        _ = try await run(tokens: tokens)
        XCTAssertEqual(seen, [Self.ticket, nil], "the resumed attempt has no ticket and uses its token")
        XCTAssertTrue(saved.finalized)
    }

    /// A PUT refused with its ticket is retried once with a fresh token, as any 401 is, and the
    /// retry is a plain bearer request.
    func testA401RetryDropsTheTicket() async throws {
        var seen = [String?]()
        TranscriptionProtocol.handler = { request in
            if request.url!.path.hasSuffix("/processing-copies") { _ = try self.success(request); return (201, self.copyObject(ticket: ["ticket": Self.ticket, "expiresAt": "2099-01-01T00:00:00.000Z"])) }
            if request.httpMethod == "PUT" {
                seen.append(request.value(forHTTPHeaderField: UploadTicket.header))
                if seen.count == 1 { return (401, ["error": ["code": "authentication_required", "message": "Sign in through Clerk."]]) }
            }
            return try self.success(request)
        }
        _ = try await run()
        XCTAssertEqual(seen, [Self.ticket, nil]); XCTAssertTrue(saved.finalized)
    }

    func testQuotaAndSessionErrorsRetainRequestKeys() async throws {
        let key = saved.registrationKey
        for (status, code) in [(401, "unauthorized"), (403, "forbidden"), (409, "STORAGE_CAP_EXCEEDED"), (409, "TRANSCRIPTION_CAP_EXCEEDED"), (409, "CONCURRENCY_CAP_EXCEEDED"), (410, "SOURCE_EXPIRED"), (503, "PROVIDER_UNAVAILABLE")] {
            TranscriptionProtocol.handler = { _ in (status, ["error": ["code": code, "message": "Offline contract error"]]) }
            do { _ = try await run(); XCTFail() } catch let e as APIError { XCTAssertEqual(e.code, code); XCTAssertEqual(e.status, status) }
            XCTAssertEqual(saved.registrationKey, key); XCTAssertNil(saved.jobId)
        }
    }
    func testDisabledDispatchAndFailedJobAreActionable() async throws {
        TranscriptionProtocol.handler = { try self.success($0, state: "queued", dispatch: false) }
        do { _ = try await run(); XCTFail() } catch { XCTAssertTrue(error.localizedDescription.contains("dispatch is unavailable")) }
        TranscriptionProtocol.handler = { try self.success($0, state: "failed") }
        do { _ = try await run(); XCTFail() } catch { XCTAssertTrue(error.localizedDescription.contains("failed")) }
        XCTAssertEqual(paths.filter { $0.hasSuffix("/assets/copy/jobs") }.count, 1)
    }
    func testProvenanceTamperingRejected() async throws {
        TranscriptionProtocol.handler = { try self.success($0) }
        var transcript = try await run()
        transcript.provenance["processingCopy"] = .object(["assetId": .string("foreign")])
        XCTAssertThrowsError(try saved.validateTranscript(transcript))
        transcript = try JSONDecoder().decode(Transcript.self, from: JSONSerialization.data(withJSONObject: transcriptObject()))
        transcript.jobId = "foreign"
        XCTAssertThrowsError(try saved.validateTranscript(transcript))
    }
    func testATranscriptFromWhicheverProviderTheSiteChoseIsAccepted() async throws {
        TranscriptionProtocol.handler = { try self.success($0) }
        _ = try await run()
        var object = transcriptObject(); object["provider"] = "mai"; object["model"] = "microsoft/mai-transcribe-2"
        XCTAssertNoThrow(try saved.validateTranscript(JSONDecoder().decode(Transcript.self, from: JSONSerialization.data(withJSONObject: object))))
        object["provider"] = ""
        XCTAssertThrowsError(try saved.validateTranscript(JSONDecoder().decode(Transcript.self, from: JSONSerialization.data(withJSONObject: object))))
    }
    func testUnsupportedFormatAndChangedOriginalFailBeforeNetwork() async throws {
        let other = root.appendingPathComponent("original.aiff")
        try FileManager.default.copyItem(at: file, to: other)
        XCTAssertThrowsError(try TranscriptionRunner.validateWAV(source, file: other))
        let handle = try FileHandle(forWritingTo: file); try handle.seek(toOffset: 1000); try handle.write(contentsOf: Data([1,2,3,4])); try handle.close()
        TranscriptionProtocol.handler = { _ in XCTFail("Changed source reached network"); throw URLError(.unknown) }
        do { _ = try await run(); XCTFail() } catch {}
    }
    /// A caller's own check stands in for hashing the WAV here: asked at the start, before the PUT and before the
    /// transcript is taken, and a refusal stops the run before anything is sent.
    func testAGivenCheckStandsInForHashingTheWAV() async throws {
        TranscriptionProtocol.handler = { try self.success($0) }
        let checks = Checks()
        _ = try await TranscriptionRunner.run(attempt: saved, file: file, client: client(), authorize: {}, save: { self.saved = $0 },
                                              progress: { _ in }, wait: {}, verify: { source, _ in checks.add(source.sha256) })
        XCTAssertEqual(checks.all, [source.sha256, source.sha256, source.sha256])
        paths = []
        TranscriptionProtocol.handler = { _ in XCTFail("A refused check reached the network"); throw URLError(.unknown) }
        do {
            _ = try await TranscriptionRunner.run(attempt: try TranscriptionAttempt(userId: "user", organizationId: "org", projectId: "project", source: source, language: "en"),
                                                  file: file, client: client(), authorize: {}, save: { _ in }, progress: { _ in }, wait: {},
                                                  verify: { _, _ in throw CoreError.invalid("Media is missing or changed.") })
            XCTFail("refused")
        } catch {}
    }
    func testCancelledAuthorizationAndFailedCheckpointSendNothing() async throws {
        TranscriptionProtocol.handler = { _ in XCTFail("Authorization failure reached network"); throw URLError(.unknown) }
        do {
            _ = try await TranscriptionRunner.run(attempt: saved, file: file, client: client(), authorize: { throw CancellationError() }, save: { _ in }, progress: { _ in })
            XCTFail()
        } catch {}
        TranscriptionProtocol.handler = { try self.success($0) }
        do {
            _ = try await TranscriptionRunner.run(attempt: saved, file: file, client: client(), authorize: {}, save: { _ in throw CoreError.invalid("Disk full") }, progress: { _ in })
            XCTFail()
        } catch { XCTAssertTrue(error.localizedDescription.contains("Disk full")) }
        XCTAssertEqual(paths.count, 0)
    }
    func testLostCopyAndFinalizeReceiptsReplayWithoutNewUpload() async throws {
        var lostCopy = false; var lostFinalize = false
        TranscriptionProtocol.handler = { request in
            let result = try self.success(request)
            if request.url!.path.hasSuffix("/processing-copies") && !lostCopy { lostCopy = true; throw URLError(.networkConnectionLost) }
            if request.url!.path.hasSuffix("/finalize") && !lostFinalize { lostFinalize = true; throw URLError(.networkConnectionLost) }
            return result
        }
        let copyKey = saved.copyKey
        do { _ = try await run(); XCTFail() } catch {}
        XCTAssertNotNil(saved.assetId); XCTAssertNil(saved.copy)
        do { _ = try await run(); XCTFail() } catch {}
        XCTAssertTrue(saved.uploadAttempted); XCTAssertFalse(saved.finalized)
        _ = try await run()
        XCTAssertEqual(saved.copyKey, copyKey)
        XCTAssertEqual(paths.filter { $0.hasSuffix("/bytes") }.count, 1)
        XCTAssertEqual(paths.filter { $0.hasSuffix("/processing-copies") }.count, 2)
        XCTAssertEqual(paths.filter { $0.hasSuffix("/finalize") }.count, 2)
    }
    func testMismatchedCopyFinalizationAndStatusFailClosed() async throws {
        for stage in ["copy", "finalize", "status"] {
            saved = try TranscriptionAttempt(userId: "user", organizationId: "org", projectId: "project", source: source, language: "en")
            paths = []
            TranscriptionProtocol.handler = { request in
                var (status, result) = try self.success(request)
                let path = request.url!.path
                if stage == "copy" && path.hasSuffix("/processing-copies") { result["parentAssetId"] = "foreign" }
                if stage == "finalize" && path.hasSuffix("/finalize") {
                    var upload = result["upload"] as! [String: Any]; upload["verifiedBytes"] = 5; result["upload"] = upload
                }
                if stage == "status" && path.hasSuffix("/jobs/job") {
                    var job = result["job"] as! [String: Any]; job["assetId"] = "parent"; result["job"] = job
                }
                return (status, result)
            }
            do { _ = try await run(); XCTFail("Mismatched \(stage) accepted") } catch {}
            XCTAssertFalse(paths.contains { $0.contains("/transcripts/") })
            if stage != "status" { XCTAssertNil(saved.jobId) }
        }
    }
    func testInterruptedUploadConflictNeverRepeatsPutOrCreatesJob() async throws {
        TranscriptionProtocol.handler = { request in
            if request.url!.path.hasSuffix("/finalize") {
                self.paths.append(request.url!.path)
                return (409, ["error": ["code": "CONFLICT", "message": "Upload claim needs reconciliation"]])
            }
            let result = try self.success(request)
            if request.httpMethod == "PUT" { throw URLError(.cancelled) }
            return result
        }
        for _ in 0..<3 { do { _ = try await run(); XCTFail() } catch {} }
        XCTAssertEqual(paths.filter { $0.hasSuffix("/bytes") }.count, 1)
        XCTAssertEqual(paths.filter { $0.hasSuffix("/finalize") }.count, 2)
        XCTAssertNil(saved.jobId); XCTAssertTrue(saved.uploadAttempted)
    }

}

/// The checks a run asked for.
private final class Checks: @unchecked Sendable {
    private let lock = NSLock()
    private var list: [String] = []
    func add(_ sha: String) { lock.withLock { list.append(sha) } }
    var all: [String] { lock.withLock { list } }
}
