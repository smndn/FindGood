import XCTest
@testable import FindGoodKit
import CutGoodCore

/// The finder is told what the script says around each beat and what the video is about, and the free
/// shortlist leans on it a little; without them, the prompts are as before.
final class BeatContextPromptTests: XCTestCase {
    let around = "Qantas flew the Kangaroo Route to London in four days. The Super Constellation carried sleeper berths. Passengers stopped in Singapore and Karachi."

    func beat(context: String?) -> Beat {
        var beat = Beat(id: "B001", line: 1, words: "The Super Constellation carried sleeper berths.", see: "A Qantas Super Constellation in flight",
                        match: ["Qantas", "Lockheed Super Constellation"], queries: ["qantas super constellation"])
        beat.context = context
        return beat
    }

    func sheet(_ beat: Beat, topic: String?) -> BeatSheet {
        var sheet = BeatSheet(beats: [beat], script: "")
        sheet.topic = topic
        return sheet
    }

    func record(_ id: String, _ description: String) -> ClipRecord {
        var record = ClipRecord(id: id, source: .init(root: "/r", relativePath: "\(id).MOV", byteSize: 1, modified: .distantPast))
        record.media = .init(durationSeconds: 30, width: 1920, height: 1080)
        record.classification = .init(tier: .definitely, kind: .bRoll, confidence: 1, description: description, tags: [], facets: ["airlines": ["Qantas"]],
                                      quality: 4, shot: .init(type: "wide", motion: "static", creatorInFrame: false), reason: "", model: "m", effort: nil,
                                      briefId: "b", at: Date())
        record.library = .init(relativePath: "\(id).MOV", copiedAt: Date())
        return record
    }

    func prompts(_ beat: Beat, topic: String?) -> [String: String] {
        let sheet = sheet(beat, topic: topic)
        var project = FindProject(name: "Test")
        project.sheet = sheet
        let found = record("fg1-x", "A propliner")
        let layout = ClipRecord.Sheet(layoutVersion: 1, columns: 4, rows: 4, timesSeconds: [1, 2, 3])
        let list = OwnPicks.Shortlist(beat: beat, hits: [SearchHit(record: record("own", "Qantas Super Constellation model"), shot: nil)])
        return ["own picks": OwnPicks.prompt([list], sheet: sheet, brief: .aviation),
                "web finder": Hunter.prompt(beats: [beat], sheet: sheet, project: project, listings: [], known: []),
                "found check": FoundCheck.prompt(record: found, media: found.media!, layout: layout, brief: .aviation, beats: [beat], sheet: sheet)]
    }

    func testEveryPromptCarriesTheContextAndTopic() {
        for (name, prompt) in prompts(beat(context: around), topic: "Qantas · The Kangaroo Route") {
            XCTAssertTrue(prompt.contains("context (what this part of the video is about): \"Qantas flew the Kangaroo Route"), "\(name): no context")
            XCTAssertTrue(prompt.contains("What the video is about: Qantas · The Kangaroo Route"), "\(name): no topic")
            XCTAssertTrue(prompt.contains("It never widens the beat"), "\(name): no rule")
            XCTAssertTrue(prompt.contains("show: A Qantas Super Constellation in flight"), "\(name): the beat's own picture still leads")
        }
    }

    func testWithoutContextThePromptsAreAsBefore() {
        for (name, prompt) in prompts(beat(context: nil), topic: nil) {
            XCTAssertFalse(prompt.contains("context (what this part"), name)
            XCTAssertFalse(prompt.contains("What the video is about:"), name)
            XCTAssertFalse(prompt.contains("It never widens the beat"), name)
        }
        // A topic alone: said, with no rule about context.
        for (name, prompt) in prompts(beat(context: nil), topic: "Qantas") {
            XCTAssertTrue(prompt.contains("What the video is about: Qantas"), name)
            XCTAssertFalse(prompt.contains("It never widens the beat"), name)
        }
    }

    func testTheContextLineIsCapped() {
        let long = String(repeating: "Context ", count: 200)
        XCTAssertLessThan(ContextLine.text(beat(context: long), limit: 400)!.count, 470)
        XCTAssertLessThan(OwnPicks.beatText(beat(context: long), sheet: sheet(beat(context: long), topic: nil)).count, 1_400)
    }

    func testTheShortlistLeansOnTheContextOnlyALittle() {
        let catalog: ([ClipRecord]) -> SearchCatalog = { SearchCatalog(records: $0, brief: .aviation) }
        let records = [record("plain", "Qantas Super Constellation parked on the apron"),
                       record("fits", "Qantas Super Constellation parked at Singapore, Kangaroo Route stop")]
        // Same must and see words: the one that fits the section goes first.
        let withContext = FindRun.ownFootage(for: beat(context: around), sheet: sheet(beat(context: around), topic: nil), catalog: catalog(records), records: records)
        XCTAssertEqual(withContext.map(\.record.id), ["fits", "plain"])

        // Context alone never shortlists a clip, and never outweighs one more word of what the beat must show.
        let off = [record("context-only", "Qantas jet at Singapore and Karachi on the Kangaroo Route to London"),
                   record("better", "Qantas Super Constellation in flight")]
        let hits = FindRun.ownFootage(for: beat(context: around), sheet: sheet(beat(context: around), topic: nil), catalog: catalog(off), records: off)
        XCTAssertEqual(hits.first?.record.id, "better")
        XCTAssertLessThanOrEqual(OwnFootage.contextScore(50), 1)
        XCTAssertFalse(OwnFootage.contextTerms(around, besides: OwnFootage.terms("qantas super constellation")).contains("qantas"))
        XCTAssertLessThanOrEqual(OwnFootage.contextTerms(String(repeating: "alpha beta gamma delta epsilon zeta theta iota kappa lambda omicron sigma omega ", count: 3) + "upsilon",
                                                         besides: []).count, OwnFootage.contextTermLimit)
    }

    func testAHuntFromGoodJunkGetsItsContextBack() {
        // CutGood folds it into the note; Good Junk keeps only its own fields; FindGood takes it back out.
        var sent = BeatContext.folded(beat(context: around))
        sent.context = nil
        XCTAssertTrue(sent.note?.hasPrefix("Context: ") == true)
        let received = BeatContext.received(sheet(sent, topic: nil), script: nil, topic: BeatContext.topic(video: "Qantas", segment: "The Kangaroo Route"))
        XCTAssertEqual(received.beats[0].context, around)
        XCTAssertNil(received.beats[0].note)
        XCTAssertEqual(received.topic, "Qantas · The Kangaroo Route")
    }
}
