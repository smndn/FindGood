import XCTest
import CryptoKit
@testable import CutGoodCore

private final class FixtureProtocol: URLProtocol {
    static var respond: ((URLRequest) throws -> (Int, String, Data))?
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        do {
            guard let respond = Self.respond else { throw CoreError.invalid("Missing offline transport fixture") }
            let (status, type, body) = try respond(request)
            let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": type])!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: body)
            client?.urlProtocolDidFinishLoading(self)
        } catch { client?.urlProtocol(self, didFailWithError: error) }
    }
    override func stopLoading() {}
}

final class APIContractTests: XCTestCase {
    override func tearDown() { FixtureProtocol.respond = nil }
    private func client() -> APIClient {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [FixtureProtocol.self]
        return APIClient(token: { "offline.fixture.token" }, configuration: configuration)
    }
    func testOAuthTransportUsesBearerWithoutLegacyCookieOrForgedAssertion() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [FixtureProtocol.self]
        FixtureProtocol.respond = { request in
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer offline.oauth.token")
            XCTAssertNil(request.value(forHTTPHeaderField: "Cookie"))
            XCTAssertNil(request.value(forHTTPHeaderField: "Cf-Access-Jwt-Assertion"))
            return (200, "application/json", Data(#"{"user":{"id":"u","email":"user@example.test","globalAdmin":false},"organizations":[],"invitations":[]}"#.utf8))
        }
        let client = APIClient(token: { "offline.oauth.token" }, authentication: .oauthBearer, configuration: configuration)
        let me = try await client.me()
        XCTAssertEqual(me.user.id, "u")
    }
    private func transcriptObject() -> [String: Any] {
        ["schemaVersion": "cutgood.engine.transcript.v1", "transcriptId": "t", "jobId": "j",
         "assetId": "a", "projectId": "p", "sourceSha256": String(repeating: "a", count: 64),
         "provider": "elevenlabs", "model": "scribe_v2", "settings": ["language": "en", "vocabulary": []],
         "text": "Fixture", "transcriptSha256": SHA256.hash(data: Data("Fixture".utf8)).map { String(format: "%02x", $0) }.joined(),
         "words": [["id": "t:w0", "text": "Fixture", "startUs": NSNull(), "endUs": 500_000,
                    "sourceIndex": 0, "sourceStartSeconds": NSNull(), "sourceEndSeconds": 0.5,
                    "speaker": NSNull(), "confidence": NSNull(), "type": "word", "flags": ["timing_missing"]]],
         "timing": ["unit": "microseconds", "origin": "source-audio-start", "flags": ["timing_missing"]],
         "providerRequestId": NSNull(), "provenance": ["durationUs": 1_000_000, "cost": NSNull(), "costBasis": "unknown"],
         "createdAt": "2026-09-08T00:00:00Z"]
    }
    func testPublicTranscriptOmitsPrivateLocatorAndPreservesMissingTiming() async throws {
        let fixture = transcriptObject()
        FixtureProtocol.respond = { request in
            XCTAssertEqual(request.url?.absoluteString, "https://api.cutgood.org/api/projects/p/transcripts/t")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Cookie"), "CF_Authorization=offline.fixture.token")
            XCTAssertNil(request.value(forHTTPHeaderField: "Cf-Access-Jwt-Assertion"))
            return (200, "application/json", try JSONSerialization.data(withJSONObject: ["transcript": fixture]))
        }
        let transcript = try await client().transcript(projectId: "p", transcriptId: "t")
        let source = LocalSource(id: "a", filename: "fixture.wav", relativePath: "Media/a.wav", sha256: String(repeating: "a", count: 64), byteSize: 1, durationUs: 1_000_000, sampleRateHz: 48_000, channels: 1, frameCount: 48_000)
        try transcript.validate(source: source)
        XCTAssertNil(transcript.rawResponseKey); XCTAssertNil(transcript.words[0].interval)
        XCTAssertEqual(transcript.words[0].endUs, 500_000)
        XCTAssertEqual(transcript.words[0].flags, ["timing_missing"])
        XCTAssertEqual(try JSONDecoder().decode(Transcript.self, from: JSONEncoder().encode(transcript)), transcript)
        var mismatched = source; mismatched.sha256 = String(repeating: "b", count: 64)
        XCTAssertThrowsError(try transcript.validate(source: mismatched))
    }
    func testLoginHTMLAndMismatchedTranscriptAreRejected() async throws {
        FixtureProtocol.respond = { _ in (200, "text/html", Data("<html>Sign in</html>".utf8)) }
        do { _ = try await client().me(); XCTFail("Login page accepted as an account") } catch {}
        var fixture = transcriptObject(); fixture["projectId"] = "another-project"
        FixtureProtocol.respond = { _ in (200, "application/json", try JSONSerialization.data(withJSONObject: ["transcript": fixture])) }
        do { _ = try await client().transcript(projectId: "p", transcriptId: "t"); XCTFail("Cross-project response accepted") } catch {}
    }
    private func body(_ request: URLRequest) throws -> [String: Any] {
        let data = try XCTUnwrap(request.httpBody ?? request.httpBodyStream.map { stream -> Data in
            stream.open(); defer { stream.close() }
            var data = Data(); var buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable { let count = stream.read(&buffer, maxLength: buffer.count); if count <= 0 { break }; data.append(buffer, count: count) }
            return data
        })
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }
    func testCollectionAwareCreateAndArchivedLists() async throws {
        FixtureProtocol.respond = { request in
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.url?.path, "/api/organizations/org1/projects")
            XCTAssertEqual(try self.body(request) as NSDictionary, ["collectionId": "col1", "name": "Episode", "mediaMode": "local"] as NSDictionary)
            return (201, "application/json", Data(#"{"project":{"id":"proj1","organization_id":"org1","collection_id":"col1","name":"Episode","media_mode":"local","archived_at":null}}"#.utf8))
        }
        let created = try await client().createProject(organizationId: "org1", CreateProjectRequest(collectionId: "col1", name: " Episode ", mediaMode: "local"))
        XCTAssertEqual(created.collection_id, "col1")
        FixtureProtocol.respond = { request in
            XCTAssertEqual(request.url?.query, "archived=true")
            return (200, "application/json", Data(#"{"collections":[{"id":"col9","organization_id":"org1","name":"Old","archived_at":"2026-09-20T00:00:00Z"}]}"#.utf8))
        }
        let archivedCollections = try await client().collections(organizationId: "org1", archived: true)
        XCTAssertEqual(archivedCollections.map(\.id), ["col9"])
        FixtureProtocol.respond = { request in
            XCTAssertNil(request.url?.query)
            return (200, "application/json", Data(#"{"projects":[{"id":"p9","organization_id":"org1","collection_id":"col1","name":"Old","media_mode":"local","archived_at":"2026-09-20T00:00:00Z"}]}"#.utf8))
        }
        do { _ = try await client().projects(organizationId: "org1"); XCTFail("Archived project accepted as active") } catch {}
    }

    // MARK: 401: one retry with a forced token

    /// The token provider's `forceRefresh` flags, in order, and the tokens it handed out.
    private final class Tokens: @unchecked Sendable {
        private let lock = NSLock()
        private(set) var forced: [Bool] = []
        var failForced = false
        func next(_ force: Bool) throws -> String {
            lock.lock(); defer { lock.unlock() }
            forced.append(force)
            if force && failForced { throw CoreError.invalid("Sign in to CutGood.") }
            return force ? "fresh.token" : "cached.token"
        }
    }
    private func bearerClient(_ tokens: Tokens) -> APIClient {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [FixtureProtocol.self]
        return APIClient(tokenProvider: { try tokens.next($0) }, authentication: .oauthBearer, configuration: configuration)
    }
    private static let me = Data(#"{"user":{"id":"u","email":"user@example.test","globalAdmin":false},"organizations":[]}"#.utf8)
    private static let refused = Data(#"{"error":{"code":"authentication_required","message":"Sign in through Clerk."}}"#.utf8)

    func testA401IsSentOnceMoreWithAForcedTokenAndThenSucceeds() async throws {
        let tokens = Tokens(); var sent: [String] = []
        FixtureProtocol.respond = { request in
            let bearer = request.value(forHTTPHeaderField: "Authorization") ?? ""; sent.append(bearer)
            return bearer == "Bearer cached.token" ? (401, "application/json", Self.refused) : (200, "application/json", Self.me)
        }
        let me = try await bearerClient(tokens).me()
        XCTAssertEqual(me.user.id, "u")
        XCTAssertEqual(sent, ["Bearer cached.token", "Bearer fresh.token"], "exactly one retry, with the forced token")
        XCTAssertEqual(tokens.forced, [false, true])
    }

    func testA401ThatSurvivesTheForcedTokenIsReportedAfterOneRetry() async throws {
        let tokens = Tokens(); var sent = 0
        FixtureProtocol.respond = { _ in sent += 1; return (401, "application/json", Self.refused) }
        do { _ = try await bearerClient(tokens).me(); XCTFail("accepted a refused request") }
        catch let error as APIError {
            XCTAssertEqual(error.status, 401); XCTAssertEqual(error.code, "authentication_required")
            XCTAssertEqual(error.message, "Sign in through Clerk.")
        }
        XCTAssertEqual(sent, 2); XCTAssertEqual(tokens.forced, [false, true])
    }

    /// No fresh token (Clerk has no session): the 401 is reported as it came, so the app asks
    /// Clerk about the session instead of retrying with nothing.
    func testNoForcedTokenReportsTheOriginal401WithoutResending() async throws {
        let tokens = Tokens(); tokens.failForced = true; var sent = 0
        FixtureProtocol.respond = { _ in sent += 1; return (401, "application/json", Self.refused) }
        do { _ = try await bearerClient(tokens).me(); XCTFail("accepted a refused request") }
        catch let error as APIError { XCTAssertEqual(error.status, 401) }
        XCTAssertEqual(sent, 1)
    }

    func testOtherFailuresAreNeverResent() async throws {
        let tokens = Tokens(); var sent = 0
        FixtureProtocol.respond = { _ in sent += 1; return (409, "application/json", Data(#"{"error":{"code":"CONFLICT","message":"Operation could not complete."}}"#.utf8)) }
        do { _ = try await bearerClient(tokens).me(); XCTFail() }
        catch let error as APIError {
            XCTAssertEqual(error.code, "CONFLICT")
            XCTAssertEqual(error.localizedDescription, "Server conflict (CONFLICT): Operation could not complete. The saved request is retained.")
        }
        XCTAssertEqual(sent, 1); XCTAssertEqual(tokens.forced, [false])
    }

    func testAConflictNamesTheStepAndTheServersWords() {
        let error = APIError(status: 409, code: "CONFLICT", message: "Upload has not completed; an interrupted claim may need reconciliation", path: "/api/projects/p/uploads/copy/finalize")
        XCTAssertEqual(error.localizedDescription, "Server conflict (CONFLICT) at the upload check: Upload has not completed; an interrupted claim may need reconciliation. The saved request is retained.")
        XCTAssertEqual(APIError(status: 409, code: "X", path: "/api/projects/p/assets/copy/jobs").step, "job submission")
        XCTAssertEqual(APIError(status: 409, code: "X", path: "/api/projects/p/jobs/job").step, "the job status")
        XCTAssertEqual(APIError(status: 409, code: "X", path: "/api/projects/p/uploads/copy/bytes").step, "the upload")
    }

    /// The API answered an upload-check mismatch with its generic line only; the clip then says
    /// what was measured instead. The server's own words, when it sends them, still win.
    func testAMeasuredMismatchIsNamedWhenTheServerSendsOnlyItsGenericLine() {
        let path = "/api/projects/p/uploads/copy/finalize"
        let generic = APIError(status: 409, code: "MEDIA_DURATION_MISMATCH", message: APIError.genericServerMessage, path: path)
        XCTAssertEqual(generic.localizedDescription, "Server conflict (MEDIA_DURATION_MISMATCH) at the upload check: the server measured a different length for the uploaded audio than CutGood declared. Nothing was transcribed or charged. The saved request is retained.")
        XCTAssertEqual(APIError(status: 409, code: "MEDIA_SIZE_MISMATCH", path: path).localizedDescription,
                       "Server conflict (MEDIA_SIZE_MISMATCH) at the upload check: the server received a different number of bytes than CutGood declared. Nothing was transcribed or charged. The saved request is retained.")
        XCTAssertEqual(APIError(status: 409, code: "MEDIA_DURATION_MISMATCH", message: "Measured 1 µs long.", path: path).localizedDescription,
                       "Server conflict (MEDIA_DURATION_MISMATCH) at the upload check: Measured 1 µs long. The saved request is retained.")
        XCTAssertEqual(APIError(status: 409, code: "CONFLICT", message: APIError.genericServerMessage, path: path).localizedDescription,
                       "Server conflict (CONFLICT) at the upload check: Operation could not complete. Check the error code and reload before retrying. The saved request is retained.")
    }

    func testJWTExpiryIsReadWithoutVerification() {
        let payload = Data(#"{"exp":1790000000,"sub":"u"}"#.utf8).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        XCTAssertEqual(JWTClaims.expiry(of: "eyJhbGciOiJSUzI1NiJ9.\(payload).sig"), Date(timeIntervalSince1970: 1_790_000_000))
        XCTAssertNil(JWTClaims.expiry(of: "offline.fixture.token"))
        XCTAssertNil(JWTClaims.expiry(of: "not-a-jwt"))
    }
}
