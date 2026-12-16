import XCTest
import AVFoundation
import CryptoKit
@testable import CutGoodCore

private final class SyncProtocol: URLProtocol {
    static var respond: ((URLRequest) throws -> (Int, [String: String], Data))?
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        do {
            let (status, headers, data) = try Self.respond!(request)
            client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data); client?.urlProtocolDidFinishLoading(self)
        } catch { client?.urlProtocol(self, didFailWithError: error) }
    }
    override func stopLoading() {}
}

final class SyncTests: XCTestCase {
    var directory: URL!
    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("cutgood-sync-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { SyncProtocol.respond = nil; try FileManager.default.removeItem(at: directory) }
    func json(_ object: Any) throws -> Data { try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes]) }
    func body(_ request: URLRequest) throws -> [String: Any] {
        if let data = request.httpBody { return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any]) }
        let stream = try XCTUnwrap(request.httpBodyStream); stream.open(); defer { stream.close() }
        var data = Data(), buffer = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable { let count = stream.read(&buffer, maxLength: buffer.count); if count <= 0 { break }; data.append(buffer, count: count) }
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }
    func receipt(_ document: Any, id: String = "edit", revision: Int64 = 1, actor: String = "user") throws -> Data {
        try json(["formatVersion": "cutgood.metadata.v1", "editId": id, "revision": revision, "document": document,
                  "documentSha256": SHA256.hash(data: json(document)).hex, "createdAt": "2026-09-08T00:00:00Z", "createdByUserId": actor, "idempotentReplay": true])
    }
    func testRevisionHashesPreserveNullsSettingsAndSafeIntegers() throws {
        let hash = String(repeating: "b", count: 64)
        let raw: [String: Any] = ["schemaVersion": "cutgood.engine.edit.v1", "settings": [:], "ranges": [["id": "range", "assetId": "source", "sourceSha256": hash, "sourceDurationUs": Contract.maxSafeInteger, "startUs": 0, "endUs": Contract.maxSafeInteger, "transcriptId": NSNull(), "transcriptSha256": NSNull(), "correctionRevision": NSNull()]]]
        let revision = try JSONDecoder().decode(EditRevision.self, from: receipt(raw))
        XCTAssertEqual(revision.document.durationUs, Contract.maxSafeInteger)
        var bad = try XCTUnwrap(JSONSerialization.jsonObject(with: receipt(raw)) as? [String: Any]); bad["documentSha256"] = hash
        XCTAssertThrowsError(try JSONDecoder().decode(EditRevision.self, from: json(bad)))
    }
    func testRemoteUnknownOperationsAndInvalidReceiptFailClosed() throws {
        let raw: [String: Any] = ["schemaVersion": "cutgood.engine.edit.v1", "ranges": [], "speed": 2]
        XCTAssertThrowsError(try JSONDecoder().decode(EditRevision.self, from: receipt(raw)))
        XCTAssertThrowsError(try JSONDecoder().decode(EditRevision.self, from: receipt(["schemaVersion": "cutgood.engine.edit.v1", "ranges": []], id: "../escape")))
    }
}
