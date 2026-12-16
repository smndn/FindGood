import XCTest
@testable import CutGoodCore

private final class RunnerProtocol: URLProtocol {
    nonisolated(unsafe) static var handler: ((URLRequest) -> (Int, String, String))?
    nonisolated(unsafe) static var bodies: [Data] = []
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        if let stream = request.httpBodyStream {
            stream.open(); var data = Data(); var buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable { let n = stream.read(&buffer, maxLength: buffer.count); if n <= 0 { break }; data.append(buffer, count: n) }
            Self.bodies.append(data)
        } else if let body = request.httpBody { Self.bodies.append(body) }
        let (status, type, body) = Self.handler!(request)
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil,
            headerFields: ["Content-Type": type])!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

final class RunnerAIEditTests: XCTestCase {
    private let words = [
        TranscriptWord(id: "w1", text: "So", startUs: 0, endUs: 200_000, sourceIndex: 0),
        TranscriptWord(id: "w2", text: "um", startUs: 300_000, endUs: 500_000, sourceIndex: 1),
        TranscriptWord(id: "w3", text: "so", startUs: 600_000, endUs: 800_000, sourceIndex: 2),
        TranscriptWord(id: "w4", text: "today", startUs: 900_000, endUs: 1_200_000, sourceIndex: 3),
    ]

    override func tearDown() { RunnerProtocol.handler = nil; RunnerProtocol.bodies = [] }

    func testThePromptCarriesTheWordsStyleAndContext() {
        let prompt = AICutPrompt.build(words: words, style: .tightEnergetic, script: "So today.", cuttingNotes: "lose the ums", takeNotes: nil)
        XCTAssertTrue(prompt.contains(#"{"endUs":500000,"id":"w2","startUs":300000,"text":"um"}"#))
        XCTAssertTrue(prompt.contains("STYLE — tight-energetic"))
        XCTAssertTrue(prompt.contains(#""cuttingNotes":"lose the ums""#))
        XCTAssertTrue(prompt.contains(#""scriptContext":"So today.""#))
        XCTAssertFalse(prompt.contains("takeInstructions"))
    }

    func testRepliesBecomeSuggestionsMergedWhereTheyTouch() throws {
        let reply = """
        Here you go:
        ```json
        {"cuts":[{"startWordId":"w1","endWordId":"w1","reason":"false start"},{"startWordId":"w2","endWordId":"w2","reason":"filler"}]}
        ```
        """
        let suggestions = try AICutPrompt.suggestions(from: reply, words: words)
        XCTAssertEqual(suggestions.schemaVersion, "cutgood.ai.cuts.v1")
        XCTAssertEqual(suggestions.cuts.map(\.startWordId), ["w1"])
        XCTAssertEqual(suggestions.cuts.first?.endWordId, "w2")
        XCTAssertEqual(suggestions.cuts.first?.reason, "false start; filler")
        XCTAssertEqual(try AICutPrompt.suggestions(from: #"{"cuts":[]}"#, words: words).cuts.count, 0)
    }

    func testBadRepliesAreRefused() {
        XCTAssertThrowsError(try AICutPrompt.suggestions(from: "I think you should cut the um.", words: words))
        XCTAssertThrowsError(try AICutPrompt.suggestions(from: #"{"cuts":[{"startWordId":"w9","endWordId":"w9","reason":"x"}]}"#, words: words))
        XCTAssertThrowsError(try AICutPrompt.suggestions(from: #"{"cuts":[{"startWordId":"w3","endWordId":"w2","reason":"x"}]}"#, words: words))
        XCTAssertThrowsError(try AICutPrompt.suggestions(from:
            #"{"cuts":[{"startWordId":"w2","endWordId":"w3","reason":"a"},{"startWordId":"w3","endWordId":"w4","reason":"b"}]}"#, words: words))
    }
}
