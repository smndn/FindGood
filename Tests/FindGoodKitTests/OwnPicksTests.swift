import XCTest
@testable import FindGoodKit
import CutGoodCore

final class OwnPicksTests: XCTestCase {
    func shot(_ start: Double, _ end: Double, _ description: String) -> ClipRecord.ShotSpan {
        .init(start: start, end: end, description: description, subjects: [], size: "wide", motion: "static", role: "establishing", quality: 4, hero: false)
    }

    func clip(_ id: String, _ description: String, airline: String = "Air India", aircraft: String = "Boeing 777", duration: Double = 30,
              shots: [ClipRecord.ShotSpan]? = nil) -> ClipRecord {
        var record = ClipRecord(id: id, source: .init(root: "/r", relativePath: "MAY-26/DEL-BOM/\(id).MOV", byteSize: 1, modified: .distantPast))
        record.media = .init(durationSeconds: duration, width: 3840, height: 2160)
        record.classification = .init(tier: .definitely, kind: .bRoll, confidence: 1, description: description, tags: [],
                                      facets: ["airlines": [airline], "aircraft": [aircraft], "airports": ["DEL"]], quality: 4,
                                      shot: .init(type: "wide", motion: "static", creatorInFrame: false),
                                      shots: shots ?? [shot(0, 12, "\(description), wide"), shot(12, duration, "\(description), close")],
                                      reason: "", model: "m", effort: nil, briefId: "b", at: Date())
        record.facts = Facts(version: Facts.currentVersion, camera: "iPhone 17 Pro", month: "2026-05", day: "2026-05-27", orientation: .horizontal,
                             slowMotion: false, routeAirports: ["DEL", "BOM"], gpsPlace: nil, sun: nil, speech: nil, visual: nil)
        record.library = .init(relativePath: "MAY-26/DEL-BOM/\(id).MOV", copiedAt: Date())
        return record
    }

    var sheet: BeatSheet {
        var sheet = BeatSheet(beats: [
            Beat(id: "B001", line: 1, words: "Air India's 777s still fly to Delhi", see: "An Air India Boeing 777 taking off from Delhi",
                 match: ["Air India", "Boeing 777"], people: ["jrd"]),
            Beat(id: "B002", line: 2, words: "The lounge is busy", see: "The Air India lounge at Delhi", match: ["Air India"]),
        ], script: "")
        sheet.people = [Person(id: "jrd", name: "J. R. D. Tata", aliases: ["JRD"], role: "the airline's founder")]
        return sheet
    }

    func lists(_ records: [ClipRecord]) -> [OwnPicks.Shortlist] {
        [OwnPicks.Shortlist(beat: sheet.beats[0], hits: records.map { SearchHit(record: $0, shot: nil) }),
         OwnPicks.Shortlist(beat: sheet.beats[1], hits: records.suffix(1).map { SearchHit(record: $0, shot: nil) })]
    }

    // MARK: Shortlist and prompt

    func testTheShortlistIsWiderThanTheOldTopThree() {
        let records = (1...30).map { clip("t\($0)", "Air India Boeing 777 taking off at Delhi, take \($0)") }
            + [clip("q", "Qantas Boeing 777 taking off", airline: "Qantas")]
        let lists = OwnPicks.shortlist(sheet, catalog: SearchCatalog(records: records, brief: .aviation), records: records)
        XCTAssertEqual(lists.first?.beat.id, "B001")
        XCTAssertEqual(lists.first?.hits.count, OwnPicks.shortlistSize)
        XCTAssertFalse(lists.flatMap(\.hits).contains { $0.record.id == "q" }, "another airline's 777 still isn't shortlisted")
    }

    func testThePromptCarriesTheBeatsAndWhatEachClipIs() {
        let records = [clip("fg1-takeoff", "Air India Boeing 777 taking off from Delhi runway 29"), clip("fg1-lounge", "Air India lounge at Delhi T3")]
        let prompt = OwnPicks.prompt(lists(records), sheet: sheet, brief: .aviation)
        for text in ["B001", "Air India's 777s still fly to Delhi", "An Air India Boeing 777 taking off from Delhi", "must match: Air India; Boeing 777",
                     "J. R. D. Tata (also JRD), the airline's founder", "wants: video",
                     "[c1] Air India Boeing 777 taking off from Delhi runway 29", "0-12 Air India Boeing 777 taking off from Delhi runway 29, wide",
                     "airline: Air India", "aircraft: Boeing 777", "airport: DEL", "length 30 s", "shot 2026-05-27", "camera: iPhone 17 Pro", "trip: DEL-BOM",
                     "never picked", "candidates: c1, c2", "candidates: c2"] {
            XCTAssertTrue(prompt.contains(text), "missing: \(text)")
        }
        XCTAssertFalse(prompt.contains("fg1-takeoff"), "clips go by short names")
        XCTAssertEqual(prompt.components(separatedBy: "[c2]").count, 2, "a clip on two beats' lists is described once")
    }

    // MARK: Reply

    func testMessyRepliesAreReadAndCleanedUp() throws {
        let records = [clip("fg1-a", "Air India 777 takeoff"), clip("fg1-b", "Air India 777 taxiing"), clip("fg1-c", "Air India 777 at the gate"),
                       clip("fg1-d", "Air India 777 landing"), clip("fg1-lounge", "Air India lounge")]
        let task = OwnPicks.task(lists(records), sheet: sheet, brief: .aviation)
        let reply = try task.parse("""
        Here you go:
        ```json
        {"beats":[{"beat_id":"b001","picks":[
          {"clip":"[c1]","fit":"Exact","start_s":-5,"end_s":999,"why":"The takeoff."},
          {"clip":"c99","fit":"close","start_s":0,"end_s":5,"why":"not on the list"},
          {"clip":"fg1-b","fit":"close","start_s":20,"end_s":14,"why":"By its id, times reversed."},
          {"clip":"c1","fit":"close","start_s":1,"end_s":4,"why":"again"},
          {"clip":"c3","fit":"none","start_s":0,"end_s":0,"why":"doesn't fit"},
          {"clip":"c3","fit":"loose","why":"no times"},
          {"clip":"c4","fit":"close","start_s":3,"end_s":6,"why":"a fourth"}]},
         {"beat_id":"B002","picks":[{"clip":"c1","fit":"exact","start_s":0,"end_s":5,"why":"not this beat's candidate"}]},
         {"beat_id":"B777","picks":[{"clip":"c1","fit":"exact","start_s":0,"end_s":5,"why":"no such beat"}]}]}
        ```
        """)
        let picks = try XCTUnwrap(reply["B001"])
        XCTAssertEqual(picks.map(\.clip), ["fg1-a", "fg1-b", "fg1-c"], "unknown ids, repeats and none are dropped; three at most")
        XCTAssertEqual(picks.map(\.fit), [.exact, .close, .loose])
        XCTAssertEqual(picks[0].start, 0); XCTAssertEqual(picks[0].end, 30, "clamped to the clip")
        XCTAssertEqual(picks[1].start, 14); XCTAssertEqual(picks[1].end, 20)
        XCTAssertEqual(picks[2].start, 0); XCTAssertEqual(picks[2].end, 12, "no times: the first shot")
        XCTAssertEqual(picks[0].why, "The takeoff.")
        XCTAssertEqual(reply["B002"], [], "answered, but nothing of its own fits")
        XCTAssertNil(reply["B777"])
        // A flat list of picks, each naming its beat, reads too; no list at all asks again.
        let flat = try task.parse(#"{"picks":[{"beat_id":"B002","clip":"c5","fit":"close","start_s":2,"end_s":2.5,"why":"lounge"}]}"#)
        XCTAssertEqual(flat["B002"]?.first?.clip, "fg1-lounge")
        XCTAssertEqual(flat["B002"]?.first?.start, 0); XCTAssertEqual(flat["B002"]?.first?.end, 12, "a sliver grows to its shot")
        XCTAssertThrowsError(try task.parse(#"{"answer":"none"}"#))
        XCTAssertThrowsError(try task.parse("I couldn't decide."))
    }

    func testAPickThatBreaksAMustMatchIsDropped() throws {
        // Even if the keyword search let another airline's clip through and the AI picked it.
        let records = [clip("fg1-qantas", "Qantas Boeing 777 taking off", airline: "Qantas"), clip("fg1-ai", "Air India Boeing 777 taking off")]
        let task = OwnPicks.task(lists(records), sheet: sheet, brief: .aviation)
        let reply = try task.parse(#"{"beats":[{"beat_id":"B001","picks":[{"clip":"c1","fit":"exact","start_s":0,"end_s":5,"why":"a 777"},{"clip":"c2","fit":"exact","start_s":0,"end_s":5,"why":"right"}]}]}"#)
        XCTAssertEqual(reply["B001"]?.map(\.clip), ["fg1-ai"])
    }

    // MARK: Batching and fallback

    func testLargeHuntsGoInSeveralRequestsAndEveryBeatOnce() async throws {
        let beats = (1...12).map { Beat(id: String(format: "B%03d", $0), line: $0, words: "line \($0)", see: "Air India 777 number \($0)", match: ["Air India"]) }
        let sheet = BeatSheet(beats: beats, script: "")
        let lists = beats.enumerated().map { index, beat in
            OwnPicks.Shortlist(beat: beat, hits: (0..<5).map { SearchHit(record: clip("fg1-\(index)-\($0)", "Air India 777 clip \(index)-\($0)"), shot: nil) })
        }
        let groups = OwnPicks.batches(lists, sheet: sheet, budget: 4_000)
        XCTAssertGreaterThan(groups.count, 1)
        XCTAssertEqual(groups.flatMap { $0.map(\.beat.id) }, beats.map(\.id), "in order, each once")
        XCTAssertEqual(OwnPicks.batches(lists, sheet: sheet, budget: OwnPicks.budget).count, 1)
        for group in groups { XCTAssertLessThan(OwnPicks.prompt(group, sheet: sheet, brief: .aviation).count, 4_000 + Brief.aviation.text.count + 2_000) }

        let asked = Counter()
        let started = Started()
        let outcome = try await OwnPicks.pick(lists, sheet: sheet, brief: .aviation, budget: 4_000, started: { await started.add($0) }) { task in
            // Each request answers the first beat it names with its first clip; the second request fails.
            if await asked.add() == 2 { throw CodexVisionError.failed("timed out") }
            let beat = try XCTUnwrap(task.prompt.range(of: #"- B\d{3}:"#, options: .regularExpression).map { String(task.prompt[$0].dropFirst(2).dropLast()) })
            let reply = try task.parse(#"{"beats":[{"beat_id":"\#(beat)","picks":[{"clip":"c1","fit":"close","start_s":1,"end_s":5,"why":"ok"}]}]}"#)
            return (reply, AIClient.Usage(tokens: 1_000, costUSD: 0.01), "claude-opus-5-5")
        }
        XCTAssertEqual(outcome.requests, groups.count)
        // Each batch says its beats as it goes out (GoodJunkWorker posts them as "Searching for …").
        let batches = await started.batches
        XCTAssertEqual(Set(batches.map { $0.joined(separator: ",") }), Set(groups.map { $0.map(\.beat.id).joined(separator: ",") }))
        XCTAssertEqual(outcome.tokens, 1_000 * (groups.count - 1))
        XCTAssertEqual(outcome.model, "claude-opus-5-5")
        XCTAssertEqual(outcome.picks.count, groups.count - 1)
        XCTAssertEqual(outcome.picks.count + outcome.unanswered.count, beats.count, "every beat is either answered or falls back")
        XCTAssertEqual(outcome.problems, ["timed out"])
    }

    func testPicksAreCheckedAndTheFallbackIsTheOldKeywordTopThree() {
        let records = (1...5).map { clip("fg1-\($0)", "Air India 777 \($0)") }
        let lists = [OwnPicks.Shortlist(beat: sheet.beats[0], hits: records.map { SearchHit(record: $0, shot: $0.classification!.shots[0]) }),
                     OwnPicks.Shortlist(beat: sheet.beats[1], hits: records.map { SearchHit(record: $0, shot: nil) })]
        var outcome = OwnPicks.Outcome()
        outcome.picks["B001"] = [OwnPicks.Pick(beat: "B001", clip: "fg1-4", fit: .exact, start: 2, end: 8, why: "Takeoff from 29.")]
        outcome.unanswered = ["B002"]
        outcome.model = "claude-opus-5-5"
        let results = GoodJunkWorker.brollResults(lists, outcome: outcome, libraryName: "B-roll")
        let picked = results.filter { $0.beat_id == "B001" }
        XCTAssertEqual(picked.map(\.clip_id), ["fg1-4"])
        XCTAssertEqual(picked[0].fit, "exact")
        XCTAssertEqual(picked[0].moments, [GJMoment(start: 2, end: 8, note: "Takeoff from 29.")])
        XCTAssertEqual(picked[0].meta, .object(["checked": .bool(true), "why": .string("Takeoff from 29."), "picked_by": .string("ai"), "model": .string("claude-opus-5-5"),
                                                    "width": .number(3840), "height": .number(2160)]), "with its size, so CutGood knows its shape")
        let fallback = results.filter { $0.beat_id == "B002" }
        XCTAssertEqual(fallback.map(\.clip_id), ["fg1-1", "fg1-2", "fg1-3"])
        XCTAssertTrue(fallback.allSatisfy { $0.fit == "close" && $0.meta == .object(["checked": .bool(false), "width": .number(3840), "height": .number(2160)]) && $0.moments.isEmpty })
        // Answered with nothing: nothing posted.
        outcome.picks["B001"] = []
        XCTAssertTrue(GoodJunkWorker.brollResults(lists, outcome: outcome, libraryName: "B-roll").allSatisfy { $0.beat_id == "B002" })
    }

    func testTheWorkerFallsBackWhenTheAIIsUnavailable() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("findgood-ownpicks-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let broll = Library(root: root.appendingPathComponent("broll"))
        for record in [clip("fg1-a", "Air India Boeing 777 taking off at Delhi"), clip("fg1-b", "Air India lounge at Delhi")] { try broll.save(record) }
        let worker = GoodJunkWorker(client: GoodJunkClient(token: { "" }), libraries: .init(overlay: Library(root: root.appendingPathComponent("overlay")), broll: broll),
                                    stateURL: root.appendingPathComponent("state.json"))
        await worker.setPickOwn { _, _, _ in throw PipelineStop.rateLimited("weekly limit") }
        let fallback = try await worker.brollOptions(for: sheet)
        XCTAssertFalse(fallback.isEmpty)
        XCTAssertTrue(fallback.allSatisfy { $0.meta == .object(["checked": .bool(false), "width": .number(3840), "height": .number(2160)]) && $0.fit == "close" })

        await worker.setPickOwn { lists, sheet, brief in
            try await OwnPicks.pick(lists, sheet: sheet, brief: brief) { task in
                (try task.parse(#"{"beats":[{"beat_id":"B001","picks":[{"clip":"c1","fit":"exact","start_s":0,"end_s":6,"why":"Takeoff."}]},{"beat_id":"B002","picks":[]}]}"#),
                 AIClient.Usage(tokens: 5_000, costUSD: nil), "claude-opus-5-5")
            }
        }
        let picked = try await worker.brollOptions(for: sheet)
        XCTAssertEqual(picked.map(\.clip_id), ["fg1-a"])
        XCTAssertEqual(picked.first?.fit, "exact")
    }
}

extension OwnPicksTests {
    func testHuntAgainOffersTheNextBestOfYourOwnNeverOneOfferedBefore() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("findgood-ownagain-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let broll = Library(root: root.appendingPathComponent("broll"))
        let overlay = Library(root: root.appendingPathComponent("overlay"))
        for record in [clip("fg1-a", "Air India Boeing 777 taking off at Delhi"), clip("fg1-b", "Air India Boeing 777 climbing out of Delhi"),
                       clip("fg1-c", "Air India Boeing 777 at the Delhi gate")] { try broll.save(record) }
        let worker = GoodJunkWorker(client: GoodJunkClient(token: { "" }), libraries: .init(overlay: overlay, broll: broll),
                                    stateURL: root.appendingPathComponent("state.json"))
        await worker.setPickOwn { _, _, _ in throw PipelineStop.rateLimited("weekly limit") }
        let beat = sheet.beats[0]
        let first = try await worker.brollOptions(for: sheet, beats: [beat], caps: .standard)
        XCTAssertEqual(first.count, 2)
        // Offered: noted on your own B-roll, as on found clips, and read back for Hunt Again.
        let hunt = HuntCapsTests.hunt(caps: HuntCaps(more: true))
        await worker.markOffered(first, hunt: hunt)
        let offered = GoodJunkWorker.offered(hunt, in: [overlay, broll])
        XCTAssertEqual(offered, Set(first.map { "B001/\($0.clip_id)" }))
        let again = try await worker.brollOptions(for: sheet, beats: [beat], caps: hunt.options?.caps, excluding: offered)
        XCTAssertEqual(again.map(\.clip_id), ["fg1-a", "fg1-b", "fg1-c"].filter { id in !first.contains { $0.clip_id == id } })
        // Another segment's Hunt Again leaves them in.
        let elsewhere = GJHunt(id: "h", production_id: "prod_9", segment_id: "seg_9", segment_version: 1, kind: "full", beat_count: 1,
                               status: "claimed", worker_name: nil, progress: nil, error: nil, created_at: "", updated_at: "", finished_at: nil, results: 0)
        XCTAssertEqual(GoodJunkWorker.offered(elsewhere, in: [broll]), [])
    }
}

private actor Counter {
    private(set) var count = 0
    func add() -> Int { count += 1; return count }
}

private actor Started {
    private(set) var batches: [[String]] = []
    func add(_ beats: [String]) { batches.append(beats) }
}

extension OwnPicksTests {
    func testYourOwnVerticalClipsAreNeverShortlistedForALandscapeVideo() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("findgood-ownvertical-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let broll = Library(root: root.appendingPathComponent("broll"))
        var upright = clip("fg1-up", "Air India Boeing 777 taking off at Delhi, filmed upright")
        upright.media = .init(durationSeconds: 30, width: 1080, height: 1920)
        for record in [upright, clip("fg1-a", "Air India Boeing 777 taking off at Delhi")] { try broll.save(record) }
        let worker = GoodJunkWorker(client: GoodJunkClient(token: { "" }), libraries: .init(overlay: Library(root: root.appendingPathComponent("overlay")), broll: broll),
                                    stateURL: root.appendingPathComponent("state.json"))
        let asked = Asked()
        await worker.setPickOwn { lists, _, _ in
            await asked.add(lists.flatMap { $0.hits.map(\.record.id) })
            var none = OwnPicks.Outcome(); none.unanswered = Set(lists.map(\.beat.id)); return none
        }
        let landscape = try await worker.brollOptions(for: sheet, beats: [sheet.beats[0]], picture: .landscape)
        let shortlisted = await asked.ids
        XCTAssertFalse(shortlisted.contains("fg1-up"), "never sent to the AI")
        XCTAssertFalse(landscape.contains { $0.clip_id == "fg1-up" })
        // Each option says its size, so CutGood knows its shape.
        let option = try XCTUnwrap(landscape.first { $0.clip_id == "fg1-a" })
        guard case .object(let meta)? = option.meta else { return XCTFail("no meta") }
        XCTAssertEqual(meta["width"], .number(3840)); XCTAssertEqual(meta["height"], .number(2160))
        // A project of no shape (FindGood's own) takes it.
        let anyShape = try await worker.brollOptions(for: sheet, beats: [sheet.beats[0]])
        XCTAssertTrue(anyShape.contains { $0.clip_id == "fg1-up" })
    }
}

private actor Asked {
    private(set) var ids: [String] = []
    func add(_ more: [String]) { ids += more }
}
