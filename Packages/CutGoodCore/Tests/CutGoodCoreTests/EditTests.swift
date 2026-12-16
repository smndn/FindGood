import XCTest
@testable import CutGoodCore

final class EditTests: XCTestCase {
    private var root: URL { URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent() }   // the CutGoodCore package
    private func fixture() throws -> [String: Any] {
        try JSONSerialization.jsonObject(with: Data(contentsOf: root.appendingPathComponent("Tests/Fixtures/conformance/edit-v1.json"))) as! [String: Any]
    }
    private func range(_ start: Int64 = 0, _ end: Int64 = 10_000_000, id: String = "clip") -> SourceRange {
        SourceRange(id: id, assetId: "take-a", sourceSha256: String(repeating: "a", count: 64), sourceDurationUs: 10_000_000, startUs: start, endUs: end)
    }
    func testDuplicateTranscriptWordIDsAreRejectedBeforeApplyingCuts() throws {
        let document = EditDocument(ranges: [range()])
        let words = [
            TranscriptWord(id: "duplicate", text: "one", startUs: 0, endUs: 1_000_000, sourceIndex: 0),
            TranscriptWord(id: "duplicate", text: "two", startUs: 1_000_000, endUs: 2_000_000, sourceIndex: 1)
        ]
        XCTAssertThrowsError(try document.removing(wordIDs: ["duplicate"], from: words))
    }
    func testExistingSharedInvalidIntervals() throws {
        for interval in try fixture()["invalidIntervals"] as! [[NSNumber]] {
            let object: [String: Any] = ["schemaVersion": "cutgood.engine.edit.v1", "ranges": [["id": "clip", "assetId": "take-a", "sourceSha256": String(repeating: "a", count: 64), "sourceDurationUs": 10_000_000, "startUs": interval[0], "endUs": interval[1]]]]
            let data = try JSONSerialization.data(withJSONObject: object)
            XCTAssertThrowsError(try JSONDecoder().decode(EditDocument.self, from: data), "\(interval)")
        }
    }
    func testExistingSharedExplicitCutAndGap() throws {
        let f = try fixture(), cut = f["cut"] as! [String: Any]
        let source = cut["sourceRange"] as! [Int64]
        let removed = (cut["remove"] as! [[Int64]]).map { TimeIntervalUs(startUs: $0[0], endUs: $0[1]) }
        let result = try EditDocument.cutSourceRange(range(source[0], source[1]), cuts: removed)
        XCTAssertEqual(result.ranges.map { [$0.startUs, $0.endUs] }, cut["expected"] as! [[Int64]])
        let gap = f["gap"] as! [String: Any]
        XCTAssertTrue((gap["automaticCuts"] as! [Any]).isEmpty)
        XCTAssertEqual(try EditDocument.cutSourceRange(range(), cuts: []).durationUs, 10_000_000)
    }
    func testUnsupportedFieldsSettingsVersionsAndNullSettings() throws {
        let valid = try JSONSerialization.jsonObject(with: JSONEncoder().encode(EditDocument(ranges: [range()]))) as! [String: Any]
        for addition: [String: Any] in [["schemaVersion": "v2"], ["settings": ["gain": 2]], ["settings": NSNull()], ["chunkOffsetUs": 1]] {
            let object = valid.merging(addition) { _, new in new }
            XCTAssertThrowsError(try JSONDecoder().decode(EditDocument.self, from: JSONSerialization.data(withJSONObject: object)))
        }
        var object = valid; var ranges = object["ranges"] as! [[String: Any]]; ranges[0]["offsetUs"] = 1; object["ranges"] = ranges
        XCTAssertThrowsError(try JSONDecoder().decode(EditDocument.self, from: JSONSerialization.data(withJSONObject: object)))
    }
    func testDuplicateIDsLimitOverflowAndPins() throws {
        XCTAssertThrowsError(try EditDocument(ranges: [range(), range()]).validate())
        XCTAssertThrowsError(try EditDocument(ranges: (0...500).map { range(id: "clip-\($0)") }).validate())
        var huge = range(); huge.sourceDurationUs = Contract.maxSafeInteger; huge.endUs = Contract.maxSafeInteger
        XCTAssertThrowsError(try EditDocument(ranges: [huge, range(id: "extra")]).validate())
        var pinned = range(); pinned.transcriptId = "transcript"
        XCTAssertThrowsError(try pinned.validate())
        pinned.transcriptSha256 = String(repeating: "b", count: 64); pinned.correctionRevision = 1
        XCTAssertNoThrow(try pinned.validate())
        let cut = try EditDocument.cutSourceRange(pinned, cuts: [.init(startUs: 2_000_000, endUs: 4_000_000)])
        XCTAssertTrue(cut.ranges.allSatisfy { $0.transcriptId == pinned.transcriptId && $0.correctionRevision == 1 })
    }
    func testOverlappingAndOutOfBoundsCutsRejected() {
        XCTAssertThrowsError(try EditDocument.cutSourceRange(range(), cuts: [.init(startUs: 0, endUs: 4), .init(startUs: 2, endUs: 6)]))
        XCTAssertThrowsError(try EditDocument.cutSourceRange(range(4, 10), cuts: [.init(startUs: 2, endUs: 5)]))
        XCTAssertThrowsError(try EditDocument.cutSourceRange(range(), cuts: [.init(startUs: 9, endUs: 10_000_001)]))
    }
    func testCutRepeatedSourceHasUniqueIDsAndPreservesOrder() throws {
        let doc = EditDocument(ranges: [range(id: "one"), range(id: "two")])
        let result = try doc.removing(assetId: "take-a", interval: .init(startUs: 2_000_000, endUs: 4_000_000))
        XCTAssertEqual(result.ranges.map(\.startUs), [0, 4_000_000, 0, 4_000_000])
        XCTAssertEqual(Set(result.ranges.map(\.id)).count, 4)
    }

    // MARK: Slivers between strikes

    /// "um so like right" over 10 s, each word 0.4 s with 0.3 s pauses from 1 s.
    private var strikeWords: [TranscriptWord] {
        ["Well", "um", "so", "like", "right", "then"].enumerated().map { k, text in
            let start = 1_000_000 + Int64(k) * 700_000
            return TranscriptWord(id: "w\(k)", text: text, startUs: start, endUs: start + 400_000, sourceIndex: k)
        }
    }
    private func interval(_ word: Int) -> TimeIntervalUs { strikeWords[word].interval! }

    /// The AI's word cut as `removing(wordIDs:from:)` makes it: "Well [um] [so] [like] right then",
    /// three strikes, and a fourth that took the pause after "right" but left a breath.
    func testDroppingSliversTakesEveryWordlessPieceBetweenTwoCuts() throws {
        var doc = EditDocument(ranges: [range()])
        for word in [1, 2, 3] { doc = try doc.removing(assetId: "take-a", interval: interval(word)) }
        doc = try doc.removing(assetId: "take-a", interval: .init(startUs: 4_250_000, endUs: 4_450_000))
        XCTAssertEqual(doc.ranges.count, 5)
        let clean = try doc.droppingSlivers(assetId: "take-a", words: strikeWords)
        XCTAssertEqual(clean.ranges.map { [$0.startUs, $0.endUs] }, [[0, 1_700_000], [3_500_000, 4_250_000], [4_450_000, 10_000_000]],
                       "the pauses between the strikes go, sound or not; the piece holding \"right\" stays")
        // Nothing to drop: unchanged, ids and all.
        XCTAssertEqual(try clean.droppingSlivers(assetId: "take-a", words: strikeWords), clean)
    }

    func testABlipBeforeTheFirstWordOrAfterTheLastIsASliverToo() throws {
        // 0–0.1 s and 0.19–0.28 s kept before "Well" (1.0 s); 9.6–10 s kept after "then" ends, past a cut.
        var doc = EditDocument(ranges: [range()])
        doc = try doc.removing(assetId: "take-a", interval: .init(startUs: 100_000, endUs: 190_000))
        doc = try doc.removing(assetId: "take-a", interval: .init(startUs: 280_000, endUs: 900_000))
        doc = try doc.removing(assetId: "take-a", interval: .init(startUs: 5_200_000, endUs: 9_600_000))
        XCTAssertEqual(try doc.droppingSlivers(assetId: "take-a", words: strikeWords).ranges.map { [$0.startUs, $0.endUs] }, [[900_000, 5_200_000]])
        // A first piece that runs on into the words is not one, and neither is a piece before a word.
        var lead = EditDocument(ranges: [range()])
        lead = try lead.removing(assetId: "take-a", interval: .init(startUs: 5_200_000, endUs: 5_300_000))
        XCTAssertEqual(try lead.droppingSlivers(assetId: "take-a", words: strikeWords).ranges.count, 2)
    }

    func testTheOldCutKeepsEverySliver() throws {
        var doc = EditDocument(ranges: [range()])
        for word in [1, 2] { doc = try doc.removing(assetId: "take-a", interval: interval(word)) }
        XCTAssertEqual(doc.ranges.map { [$0.startUs, $0.endUs] }, [[0, 1_700_000], [2_100_000, 2_400_000], [2_800_000, 10_000_000]])
    }
}
