import XCTest
@testable import CutGoodCore

private final class FeedbackProtocol: URLProtocol {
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

/// Pick feedback (goodjunk.hunts.v1, "Pick feedback"; Simon 2026-10-15): the body CutGood posts, the list FindGood
/// reads back (leniently), an option as a pick, and the fixture's record of what was posted.
final class PickFeedbackTests: XCTestCase {
    override func tearDown() { FeedbackProtocol.respond = nil }

    func client() -> GoodJunkClient {
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [FeedbackProtocol.self]
        return GoodJunkClient(configuration: config, token: { "gj.token" })
    }

    func testTheListReadsLeniently() async throws {
        FeedbackProtocol.respond = { request, _ in
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(request.url?.path, "/v1/feedback")
            XCTAssertEqual(request.url?.query, "reason=uploader&since=2026-10-01T00:00:00Z&limit=50")
            return (200, Data("""
            {"feedback":[
              {"id":"pfb_3","production_id":"prd_1","segment_id":"seg_1","hunt_id":"hunt_9","beat_id":"B005","action":"swapped","reason":"uploader",
               "note":null,"pick":{"channel":"inselvideo","handle":"@inselvideo","kind":"spotter","tier":"high","rank":"first","judge_place":1},
               "instead":{"made":"animation"},"created_by":"jk_1","created_at":"2026-10-15 12:00:00"},
              {"id":"pfb_2","production_id":"prd_1","segment_id":"seg_1","hunt_id":null,"beat_id":"B004","action":"loved","reason":"bored",
               "pick":"not an object","instead":7,"created_by":"jk_1","created_at":"2026-10-15 11:00:00"},
              "not a row",
              {"id":"pfb_1","production_id":"prd_1","segment_id":"seg_1","beat_id":"B003","action":"kept","reason":null,"pick":{"kind":12,"clip_id":"c3"}}
            ]}
            """.utf8))
        }
        let list = try await client().feedback(reason: .uploader, since: "2026-10-01T00:00:00Z", limit: 50)
        XCTAssertEqual(list.map(\.id), ["pfb_3", "pfb_2", "pfb_1"], "a row that isn't one is left out, the rest kept in order")
        XCTAssertEqual(list[0].action, .swapped)
        XCTAssertEqual(list[0].reason, .uploader)
        XCTAssertEqual(list[0].hunt_id, "hunt_9")
        XCTAssertEqual(list[0].created_by, "jk_1")
        XCTAssertEqual(list[0].created_at, "2026-10-15 12:00:00")
        XCTAssertEqual(list[0].pick, GJPickRef(channel: "inselvideo", handle: "@inselvideo", kind: .spotter, judge_place: 1), "wrong-typed fields read as nil")
        XCTAssertEqual(list[0].instead?.made, "animation")
        XCTAssertNil(list[1].action, "an action this CutGood doesn't know")
        XCTAssertNil(list[1].reason)
        XCTAssertEqual(list[1].pick, GJPickRef())
        XCTAssertNil(list[1].instead)
        XCTAssertEqual(list[2].action, .kept)
        XCTAssertNil(list[2].pick.kind)
        XCTAssertEqual(list[2].pick.clip_id, "c3")

        // Nothing asked: no query at all.
        FeedbackProtocol.respond = { request, _ in
            XCTAssertNil(request.url?.query)
            return (200, Data(#"{"feedback":[]}"#.utf8))
        }
        let none = try await client().feedback(since: "")
        XCTAssertTrue(none.isEmpty)
    }
}
