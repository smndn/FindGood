import XCTest
@testable import CutGoodCore

private final class GoodJunkProtocol: URLProtocol {
    static var respond: ((URLRequest, Data?) throws -> (Int, Data))?
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        do {
            var body = request.httpBody
            if body == nil, let stream = request.httpBodyStream {
                stream.open(); defer { stream.close() }
                var data = Data(); let size = 4096; var buffer = [UInt8](repeating: 0, count: size)
                while stream.hasBytesAvailable { let n = stream.read(&buffer, maxLength: size); if n <= 0 { break }; data.append(buffer, count: n) }
                body = data
            }
            let (status, data) = try Self.respond!(request, body)
            client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: ["content-type": "application/json"])!, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data); client?.urlProtocolDidFinishLoading(self)
        } catch { client?.urlProtocol(self, didFailWithError: error) }
    }
    override func stopLoading() {}
}

final class GoodJunkTests: XCTestCase {
    override func tearDown() { GoodJunkProtocol.respond = nil }

    func client() -> GoodJunkClient {
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [GoodJunkProtocol.self]
        return GoodJunkClient(configuration: config, token: { "gj.token" })
    }

    static let detail = """
    {"production":{"id":"prod_1","org_id":"jorg_1","org_name":"Flight Formula","title":"Air India","created_by":"jk_1",
      "created_at":"2026-09-29T00:00:00Z","updated_at":"2026-09-29T00:00:00Z","archived_at":null},
     "segments":[
      {"id":"seg_a","production_id":"prod_1","key":"doc_a","position":0,"title":"Cold Open","status":"draft","created_at":"","updated_at":"",
       "version":{"id":"segv_1","n":2,"title":"Cold Open","text_markdown":"# Cold Open\\n\\nThe plane **left** at 1:38.","sha256":"ab","words":6,
        "source":{"app":"writegood"},"sent_by":"jk_1","sent_at":"2026-09-29T00:00:00Z"}},
      {"id":"seg_b","production_id":"prod_1","key":"doc_b","position":1,"title":"Outro","status":"dropped","created_at":"","updated_at":"","version":null}],
     "links":[
      {"id":"lnk_1","production_id":"prod_1","segment_id":null,"app":"cutgood","kind":"project","external_id":"proj_9","meta":null,"created_by":"jk_1","created_at":"","updated_at":""},
      {"id":"lnk_2","production_id":"prod_1","segment_id":"seg_a","app":"cutgood","kind":"take","external_id":"take_7","meta":{"name":"Take 1"},"created_by":"jk_1","created_at":"","updated_at":""}],
     "role":"editor"}
    """

    func testVoiceListenPostsTheBodyAsGivenAndSaysWhyItFailed() async throws {
        GoodJunkProtocol.respond = { request, body in
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.url?.path, "/v1/voice/listen")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer gj.token")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
            XCTAssertEqual(body, Data(#"{"mode":"cut"}"#.utf8))
            return (200, Data(#"{"model":"gemini-4-neon","findings":[]}"#.utf8))
        }
        let reply = try await client().voiceListen(Data(#"{"mode":"cut"}"#.utf8))
        XCTAssertEqual(String(data: reply, encoding: .utf8), #"{"model":"gemini-4-neon","findings":[]}"#)

        GoodJunkProtocol.respond = { _, _ in (429, Data(#"{"error":"daily_limit","message":"Today's hosted limit is used up."}"#.utf8)) }
        do { _ = try await client().voiceListen(Data("{}".utf8)); XCTFail("refused") }
        catch let error as GoodJunkError { XCTAssertEqual(error, GoodJunkError(status: 429, code: "daily_limit", message: "Today's hosted limit is used up.")) }
    }

    func testErrorsCarryGoodJunksCodeAndMessage() async throws {
        GoodJunkProtocol.respond = { _, _ in (403, Data(#"{"error":"forbidden","message":"You need to be an editor here."}"#.utf8)) }
        do {
            _ = try await client().productions()
            XCTFail("expected an error")
        } catch let error as GoodJunkError {
            XCTAssertEqual(error, GoodJunkError(status: 403, code: "forbidden", message: "You need to be an editor here."))
            XCTAssertEqual(error.localizedDescription, "You need to be an editor here.")
        }
    }

    func testScriptReadingDropsTheRepeatedTitleAndMarkup() {
        let md = "# Cold Open\n\nThe plane **left** Ahmedabad\nat 1:38.\n\n## A beat\n\n- Then [this](https://x) happened."
        XCTAssertEqual(ScriptReading.paragraphs(md, title: "Cold open"), ["The plane left Ahmedabad at 1:38.", "A beat", "Then this happened."])
        XCTAssertEqual(ScriptReading.paragraphs(md, title: "Other"), ["Cold Open", "The plane left Ahmedabad at 1:38.", "A beat", "Then this happened."])
        XCTAssertEqual(ScriptReading.paragraphs("# Segment 2", title: "Segment 2"), [])
    }

    func testAWorkerWithdrawsOptionsItSentBefore() async throws {
        GoodJunkProtocol.respond = { request, body in
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.url?.absoluteString, "https://api.goodjunk.app/v1/hunts/withdraw")
            let sent = try XCTUnwrap(try JSONSerialization.jsonObject(with: XCTUnwrap(body)) as? [String: Any])
            XCTAssertEqual(sent["worker_id"] as? String, "wkr_1")
            XCTAssertEqual(sent["production_id"] as? String, "prod_1")
            XCTAssertEqual(sent["segment_id"] as? String, "seg_1")
            let list = try XCTUnwrap(sent["withdrawals"] as? [[String: String]])
            XCTAssertEqual(list, [["beat_id": "B001", "clip_id": "ovl_getty", "reason": "Thrown out: a stock library's watermark is in the picture"]])
            return (200, Data(#"{"ok":true,"withdrawn":2}"#.utf8))
        }
        let changed = try await client().withdrawResults(workerId: "wkr_1", productionId: "prod_1", segmentId: "seg_1",
                                                         withdrawals: [GJWithdrawal(beat_id: "B001", clip_id: "ovl_getty", reason: "Thrown out: a stock library's watermark is in the picture")])
        XCTAssertEqual(changed, 2)
    }
}
