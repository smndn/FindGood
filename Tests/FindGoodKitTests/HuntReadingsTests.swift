import XCTest
@testable import FindGoodKit
import CutGoodCore

/// Good Junk as a URL stub for the readings tests: every request recorded, answered `{"ok":true}`.
private final class ReadingsGoodJunk: URLProtocol {
    nonisolated(unsafe) static var seen: [(path: String, body: Data?)] = []
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        var body = request.httpBody
        if body == nil, let stream = request.httpBodyStream {
            stream.open(); defer { stream.close() }
            var data = Data(); var buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable { let n = stream.read(&buffer, maxLength: 4096); if n <= 0 { break }; data.append(buffer, count: n) }
            body = data
        }
        Self.seen.append((request.url?.path ?? "", body))
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1",
                                                              headerFields: ["content-type": "application/json"])!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(#"{"ok":true}"#.utf8)); client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

/// v8 hunting by readings (docs/BEATS_V8.md item 6, docs/HUNT_RULES.md "Readings"): searched narrowest
/// first, the done rule by readings, `idea` never hunted, every option labelled with its reading, and a
/// beat without readings hunted exactly as before.
final class HuntReadingsTests: XCTestCase {
    static let readings: [Beat.Reading] = [
        .init(kind: .literal, subject: "Qantas A380", queries: ["Qantas A380", "Qantas superjumbo"]),
        .init(kind: .broader, subject: "Qantas", queries: ["Qantas plane"]),
        .init(kind: .context, subject: "Sydney airport", queries: ["Sydney airport terminal"]),
        .init(kind: .idea, subject: "the Kangaroo Route on a map", queries: ["kangaroo route map"]),
    ]

    var beat: Beat {
        var beat = Beat(id: "B001", line: 1, words: "Qantas flew its A380 to Sydney", see: "A Qantas A380 at Sydney", match: ["Qantas", "A380"],
                        queries: ["old query"])
        beat.readings = Self.readings
        return beat
    }
    let plain = Beat(id: "B002", line: 2, words: "The lounge is busy", see: "The Qantas lounge at Sydney", match: ["Qantas"], queries: ["qantas lounge"])

    func project(_ candidates: [Candidate] = [], beats: [Beat]? = nil, quota: HuntQuota? = HuntQuota(own: 2, found: 2, total: 4)) -> FindProject {
        var project = FindProject(name: "Readings")
        project.sheet = BeatSheet(beats: beats ?? [beat, plain], script: "")
        project.candidates = candidates
        project.quota = quota
        return project
    }

    func option(_ id: String, beat: String = "B001", fit: Candidate.Fit = .close, reading: Beat.Reading.Kind? = nil, proposed: String? = nil) -> Candidate {
        var candidate = Candidate(url: "https://example.org/\(id)", media: .video, beats: [beat])
        candidate.status = .checked; candidate.tier = .media; candidate.recordId = id
        candidate.matches = [Candidate.BeatMatch(beat: beat, fit: fit, reading: reading)]
        if let proposed { candidate.readings = [beat: proposed] }
        return candidate
    }

    func clip(_ id: String, _ description: String, airline: String, aircraft: String) -> ClipRecord {
        var record = ClipRecord(id: id, source: .init(root: "/r", relativePath: "\(id).MOV", byteSize: 1, modified: .distantPast))
        record.media = .init(durationSeconds: 20, width: 3840, height: 2160)
        record.classification = .init(tier: .definitely, kind: .bRoll, confidence: 1, description: description, tags: [],
                                      facets: ["airlines": [airline], "aircraft": [aircraft]], quality: 4,
                                      shot: .init(type: "wide", motion: "static", creatorInFrame: false), shots: [],
                                      reason: "", model: "m", effort: nil, briefId: "b", at: Date())
        record.library = .init(relativePath: "\(id).MOV", copiedAt: Date())
        return record
    }

    // MARK: Search order

    func testReadingsAreSearchedNarrowestFirstAndAnIdeaNever() {
        XCTAssertEqual(HuntReadings.kinds(beat), [.literal, .broader, .context], "the idea is the animation maker's")
        XCTAssertEqual(HuntReadings.queries(beat), ["Qantas A380", "Qantas plane", "Sydney airport terminal", "Qantas superjumbo"],
                       "each reading's first search, narrowest first, then the seconds")
        // YouTube: three searches a round (2026-10-15), the literal's, the broader's and the context's, never the beat's old ideas.
        let searches = FindRun.youTubeSearches(beat, tried: [], sources: .builtIn, organisations: [])
        XCTAssertEqual(searches.map(\.query), ["Qantas A380", "Qantas plane", "Sydney airport terminal"])
        XCTAssertEqual(FindRun.youTubeSearches(beat, tried: ["Qantas A380", "Qantas plane", "Sydney airport terminal"], sources: .builtIn, organisations: []).map(\.query),
                       ["Qantas superjumbo"], "the next round goes on to what is left")
        XCTAssertEqual(Hunter.archiveQuery(beat, tried: []), "Qantas A380", "the archive is asked for the narrowest subject")

        // Your own B-roll: each reading searched on its own, one shortlist, literal first, each clip labelled.
        let records = [clip("lit", "Qantas A380 taking off", airline: "Qantas", aircraft: "Airbus A380"),
                       clip("broad", "Qantas Boeing 737 plane taxiing", airline: "Qantas", aircraft: "Boeing 737"),
                       clip("ctx", "Sydney airport terminal at dusk with an Emirates A380", airline: "Emirates", aircraft: "Airbus A380")]
        let sheet = BeatSheet(beats: [beat], script: "")
        let lists = OwnPicks.shortlist(sheet, catalog: SearchCatalog(records: records, brief: .aviation), records: records)
        XCTAssertEqual(lists.first?.hits.map(\.record.id), ["lit", "broad", "ctx"])
        XCTAssertEqual(lists.first?.readings, ["lit": .literal, "broad": .broader, "ctx": .context])
        // Without readings the literal's airline filter would have left the Emirates clip out, as it still does for a plain beat.
        var old = beat; old.readings = nil
        let before = OwnPicks.shortlist(BeatSheet(beats: [old], script: ""), catalog: SearchCatalog(records: records, brief: .aviation), records: records)
        XCTAssertFalse(before.flatMap(\.hits).contains { $0.record.id == "ctx" })
        XCTAssertEqual(before.first?.readings, [:])
    }

    func testTheMergedShortlistGivesEachReadingItsShareThenFills() {
        func hits(_ ids: [String]) -> [SearchHit] {
            ids.map { SearchHit(record: clip($0, $0, airline: "Qantas", aircraft: "A380"), shot: nil) }
        }
        let merged = HuntReadings.merged([(.literal, hits(["a", "b", "c", "d", "e"])), (.broader, hits(["b", "f"])), (.context, hits(["g"]))], size: 6)
        XCTAssertEqual(merged.hits.map(\.record.id), ["a", "b", "f", "g", "c", "d"], "two each in turn, then the rest narrowest first")
        XCTAssertEqual(merged.readings["b"], .literal, "a clip two readings found is the narrowest's")
        XCTAssertEqual(merged.readings["f"], .broader)
        XCTAssertEqual(merged.readings["g"], .context)
    }

    func testTheFinderIsGivenTheReadingsTheirSearchesAndWhatEachStillNeeds() {
        let p = project()
        let prompt = Hunter.prompt(beats: [beat, plain], sheet: p.sheet!, project: p, listings: [], known: [])
        for text in ["readings, narrowest first (label each proposal with the one it shows):",
                     "  - literal: Qantas A380 · searches: Qantas A380 | Qantas superjumbo", "  - broader: Qantas · searches: Qantas plane",
                     "  - context: Sydney airport · searches: Sydney airport terminal", "add at most one search of your own per reading",
                     "The first reading that finds anything wants two proposals", "reading (for a beat with readings: literal, broader or context);",
                     "needs 2 literal, 1 broader (videos)", "search ideas: qantas lounge"] {
            XCTAssertTrue(prompt.contains(text), "missing: \(text)")
        }
        XCTAssertFalse(prompt.contains("search ideas: old query"), "a beat with readings searches by them, not its old ideas")
        XCTAssertFalse(prompt.contains("kangaroo route"), "an idea reading is never hunted")
        // The finder's label is read back; an idea or nonsense is no label.
        let reply = try? Hunter.parse(#"{"proposals":[{"url":"https://a.org/1","media":"video","beats":["B001"],"level":"show","reading":"broader","title":"t","publisher":"p","source_kind":"news","tier":1,"why":"w"},{"url":"https://a.org/2","media":"video","beats":["B001"],"level":"show","reading":"idea","title":"t","publisher":"p","source_kind":"news","tier":1,"why":"w"}],"unfilmable":[],"searched":[]}"#, beats: ["B001"])
        XCTAssertEqual(reply?.proposals.map(\.reading), [.broader, nil])
        // A proposal's reading is kept on the candidate for the beats that have it.
        XCTAssertEqual(ProjectBook.readings(.broader, beats: ["B001", "B002"], sheet: p.sheet), ["B001": "broader"])
        XCTAssertNil(ProjectBook.readings(.broader, beats: ["B002"], sheet: p.sheet), "a beat without readings gets no label")
    }

    // MARK: The done rule by readings

    func testTwoFromTheFirstReadingOneFromEachOtherCappedAtFour() {
        var p = project([option("l1", reading: .literal), option("l2", fit: .exact, proposed: "literal")])
        XCTAssertFalse(p.satisfied(beat), "two literal is not enough while broader and context have nothing")
        XCTAssertEqual(Hunter.standing(beat, project: p), "has 2 options (own 0, found 0, web 2); needs 1 broader, 1 context (videos)")
        p.candidates.append(option("b1", reading: .broader))
        XCTAssertFalse(p.satisfied(beat))
        p.candidates.append(option("c1", reading: .context))
        XCTAssertTrue(p.satisfied(beat), "two literal, one broader, one context")
        XCTAssertEqual(Hunter.standing(beat, project: p), "has 4 options (own 0, found 0, web 4); needs nothing more")

        // The first reading that finds anything aims for two: nothing literal yet, broader takes the two.
        let wide = project([option("b1", reading: .broader), option("b2", reading: .broader), option("c1", reading: .context)])
        XCTAssertEqual(HuntReadings.aims([.literal, .broader, .context], good: [.broader: 2, .context: 1]), [.literal: 1, .broader: 2, .context: 1])
        XCTAssertFalse(wide.satisfied(beat), "the literal still wants its one while the rounds go on")
        // The cap of four stands whatever the readings: four literal is done.
        let four = project((1...4).map { option("l\($0)", reading: .literal) })
        XCTAssertTrue(four.satisfied(beat))
        // Your own B-roll counts by its reading; one of no known reading counts for the first.
        var own = project([option("b1", reading: .broader), option("c1", reading: .context)])
        own.quota?.ownHad = ["B001": 2]
        own.quota?.ownReadings = ["B001": [.literal: 1]]
        XCTAssertTrue(own.satisfied(beat), "one literal labelled and one of your own unlabelled make the literal's two")
        // Once the rounds are over, the plain rule stands: two good options.
        var over = project([option("l1", reading: .literal), option("l2", reading: .literal)])
        XCTAssertFalse(over.satisfied(beat))
        over.quota?.roundsOver = true
        XCTAssertTrue(over.satisfied(beat))
        // The check's reading wins over what it was proposed for.
        XCTAssertEqual(option("x", reading: .context, proposed: "literal").label(Candidate.BeatMatch(beat: "B001", fit: .close, reading: .context)), .context)
        XCTAssertEqual(option("y", proposed: "broader").label(Candidate.BeatMatch(beat: "B001", fit: .close)), .broader)
    }

    /// `overlay.hunt.readings` = "two": two in all, the first reading that finds anything and the next one that does.
    func testTheTwoRuleWantsTwoInAllFromTwoReadings() {
        let kinds: [HuntReadings.Kind] = [.literal, .broader, .context]
        XCTAssertEqual(HuntReadings.aims(kinds, good: [:], rule: .two), [.literal: 1, .broader: 1, .context: 0], "nothing yet: the narrowest and the next")
        XCTAssertEqual(HuntReadings.aims(kinds, good: [.literal: 1, .context: 1], rule: .two), [.literal: 1, .broader: 0, .context: 1],
                       "the next reading that finds anything")
        XCTAssertEqual(HuntReadings.aims(kinds, good: [.broader: 2], rule: .two), [.literal: 0, .broader: 1, .context: 1])
        XCTAssertEqual(HuntReadings.aims([.literal], good: [:], rule: .two), [.literal: 2], "one reading: two of it")
        XCTAssertFalse(HuntReadings.done(kinds, good: [.literal: 3], rule: .two), "two of one reading is not enough")
        XCTAssertTrue(HuntReadings.done(kinds, good: [.literal: 1, .context: 1], rule: .two))
        XCTAssertTrue(HuntReadings.done(kinds, good: [.broader: 1, .context: 1], rule: .two), "the literal found nothing: not wanted")
        XCTAssertFalse(HuntReadings.done(kinds, good: [:], rule: .two))
        XCTAssertEqual(HuntReadings.wanted(kinds, good: [.literal: 2], rule: .two).map(\.kind), [.broader])
        XCTAssertEqual(HuntReadings.ordered(["l1", "l2", "b1", "c1"], kinds: kinds, have: [:], counted: 0, rule: .two) {
            ["l": .literal, "b": .broader, "c": .context][String($0.prefix(1))]
        }, ["l1", "b1", "l2", "c1"], "one of each of the two readings first")
        // The same with the default rule: two literal, then the others.
        XCTAssertEqual(HuntReadings.ordered(["l1", "l2", "b1", "c1"], kinds: kinds, have: [:], counted: 0, rule: .varied) {
            ["l": .literal, "b": .broader, "c": .context][String($0.prefix(1))]
        }, ["l1", "l2", "b1", "c1"])
        XCTAssertFalse(HuntReadings.done(kinds, good: [.literal: 1, .context: 1], rule: .varied))
    }

    /// The setting: CutGood's `overlay.hunt.readings`, "varied" when unset or unknown.
    func testTheReadingsRuleIsOneSetting() throws {
        let name = "findgood-readings-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        XCTAssertEqual(HuntReadings.Rule.standard, .varied)
        XCTAssertEqual(HuntReadings.Rule.saved(defaults), .varied)
        defaults.set("two", forKey: HuntReadings.Rule.key)
        XCTAssertEqual(HuntReadings.Rule.saved(defaults), .two)
        defaults.set("Two ", forKey: "overlay.hunt.readings")
        XCTAssertEqual(HuntReadings.Rule.saved(defaults), .two)
        defaults.set("most", forKey: HuntReadings.Rule.key)
        XCTAssertEqual(HuntReadings.Rule.saved(defaults), .varied)
        XCTAssertEqual(HuntReadings.Rule.saved(nil), .varied)
    }

    func testABeatWithOnlyAnIdeaOrNoReadingsHuntsExactlyAsBefore() {
        var idea = beat
        idea.readings = [Self.readings[3]]
        for b in [plain, idea] {
            let p = project([option("a", beat: b.id), option("b", beat: b.id, fit: .exact)], beats: [b])
            XCTAssertTrue(p.satisfied(b), "two good options, as before")
            XCTAssertEqual(Hunter.standing(b, project: project([], beats: [b])), "has 0 options (own 0, found 0, web 0); needs 2 more videos")
            let prompt = Hunter.prompt(beats: [b], sheet: p.sheet!, project: p, listings: [], known: [])
            XCTAssertFalse(prompt.contains("readings"), "no readings in the finder's prompt")
            XCTAssertFalse(prompt.contains("reading (for a beat"))
            XCTAssertEqual(FindRun.youTubeSearches(b, tried: [], sources: .builtIn, organisations: []).map(\.query), Array(b.queries.prefix(3)))
            XCTAssertEqual(HuntReadings.ordered(["x", "y"], kinds: HuntReadings.kinds(b), have: [:], counted: 0) { _ in .context }, ["x", "y"])
        }
        let ownPrompt = OwnPicks.prompt([OwnPicks.Shortlist(beat: plain, hits: [])], sheet: BeatSheet(beats: [plain], script: ""), brief: .aviation)
        XCTAssertFalse(ownPrompt.contains("reading"))
    }

    // MARK: Labels

    func testOwnPicksAreOrderedByReadingAndLabelled() throws {
        let records = [clip("lit", "Qantas A380", airline: "Qantas", aircraft: "A380"), clip("broad", "Qantas 737", airline: "Qantas", aircraft: "737"),
                       clip("ctx", "Sydney airport, an Emirates A380", airline: "Emirates", aircraft: "A380")]
        let list = OwnPicks.Shortlist(beat: beat, hits: records.map { SearchHit(record: $0, shot: nil) },
                                      readings: ["lit": .literal, "broad": .broader, "ctx": .context])
        // The AI's reading, else the search's; a context clip may be another airline's.
        let sheet = BeatSheet(beats: [beat], script: "")
        let task = OwnPicks.task([list], sheet: sheet, brief: .aviation)
        XCTAssertTrue(task.prompt.contains("give each pick its reading"))
        XCTAssertTrue(task.prompt.contains("\n    - context: Sydney airport · searches: Sydney airport terminal"))
        let reply = try task.parse(#"{"beats":[{"beat_id":"B001","picks":[{"clip":"c3","fit":"exact","start_s":0,"end_s":5,"why":"airport"},{"clip":"c2","fit":"exact","start_s":0,"end_s":5,"why":"737","reading":"broader"},{"clip":"c1","fit":"close","start_s":0,"end_s":5,"why":"A380"}]}]}"#)
        XCTAssertEqual(reply["B001"]?.map(\.clip), ["ctx", "broad", "lit"])
        XCTAssertEqual(reply["B001"]?.map(\.reading), [.context, .broader, .literal], "the search's reading where the AI gave none")
        var outcome = OwnPicks.Outcome()
        outcome.picks = reply
        let results = GoodJunkWorker.brollResults([list], outcome: outcome, libraryName: "B-roll", caps: HuntCaps(own: 2, total: 4))
        XCTAssertEqual(results.map(\.clip_id), ["lit", "broad"], "narrowest reading first, then fit")
        XCTAssertEqual(results.map { result -> String? in
            guard case .object(let meta)? = result.meta, case .string(let kind)? = meta["reading"] else { return nil }
            return kind
        }, ["literal", "broader"])
        let picked = results.map { ($0.beat_id, $0.library_kind, Optional(Beat.Reading.Kind.broader)) }
        XCTAssertEqual(GoodJunkWorker.ownReadings(picked, beats: [beat, plain]), ["B001": [.broader: 2]])
        // A plain beat's picks carry no reading.
        let plainList = OwnPicks.Shortlist(beat: plain, hits: [SearchHit(record: records[0], shot: nil)])
        var plainOutcome = OwnPicks.Outcome()
        plainOutcome.picks["B002"] = [OwnPicks.Pick(beat: "B002", clip: "lit", fit: .exact, why: "")]
        XCTAssertEqual(GoodJunkWorker.brollResults([plainList], outcome: plainOutcome, libraryName: "B-roll").first?.meta,
                       .object(["checked": .bool(true), "why": .string(""), "picked_by": .string("ai"), "width": .number(3840), "height": .number(2160)]))
    }

    func testTheCheckNamesTheReadingItSaw() throws {
        let matches = try FoundCheck.matches(#"{"beats":[{"beat_id":"B001","fit":"exact","start_s":1,"end_s":6,"note":"a Qantas 737","reading":"broader"},{"beat_id":"B002","fit":"close","start_s":1,"end_s":6,"note":"lounge"}]}"#,
                                             beats: ["B001", "B002"], duration: 30)
        XCTAssertEqual(matches.map(\.reading), [.broader, nil])
        // Its prompt gives the readings and how to judge them only when a beat has some.
        XCTAssertTrue(FoundCheck.readingsRule.contains("any Qantas aircraft is exact for broader"))
    }

    func testOptionsAreSentByReadingShareEachLabelled() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("findgood-readings-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        ReadingsGoodJunk.seen = []
        let overlay = Library(root: root.appendingPathComponent("overlay"))
        for id in ["l1", "l2", "l3", "b1", "c1", "p1"] {
            var record = ClipRecord(id: id, source: .init(root: "/r", relativePath: "Found/\(id).mp4", byteSize: 1, modified: .distantPast))
            record.library = .init(relativePath: "Found/\(id).mp4", copiedAt: Date())
            record.origin = .init(url: "https://example.org/\(id)", fetched: Date())
            try overlay.save(record)
        }
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [ReadingsGoodJunk.self]
        let worker = GoodJunkWorker(client: GoodJunkClient(configuration: config, token: { "gj" }), libraries: .init(overlay: overlay),
                                    stateURL: root.appendingPathComponent("state.json"))
        let p = project([option("l1", fit: .exact, reading: .literal), option("l2", fit: .exact, reading: .literal), option("l3", fit: .exact, reading: .literal),
                         option("b1", reading: .broader), option("c1", proposed: "context"), option("p1", beat: "B002", fit: .exact)])
        var hunt = GJHunt(id: "hunt_r", production_id: "prod_1", segment_id: "seg_1", segment_version: 1, kind: "full", beat_count: 2, status: "claimed",
                          worker_name: "Mac", progress: nil, error: nil, created_at: "", updated_at: "", finished_at: nil, results: 0)
        hunt.options = GJHuntOptions(videos: 3, stills: 2, caps: HuntCaps(own: 2, found: 2, total: 4))
        await worker.setCaps(hunt.id, HuntCaps(own: 2, found: 2, total: 4))
        let sent = try await worker.postOptions(p, beats: [beat, plain], hunt: hunt, workerId: "w1")
        XCTAssertEqual(sent, 5)
        struct Body: Decodable { let results: [GJResultInput] }
        let results = ReadingsGoodJunk.seen.filter { $0.path.hasSuffix("/results") }
            .flatMap { (try? JSONDecoder().decode(Body.self, from: $0.body ?? Data()))?.results ?? [] }
        let first = results.filter { $0.beat_id == "B001" }
        XCTAssertEqual(first.map(\.clip_id), ["l1", "l2", "b1", "c1"], "two literal, one broader, one context: not a third literal")
        func reading(_ result: GJResultInput) -> String? {
            guard case .object(let meta)? = result.meta, case .string(let kind)? = meta["reading"] else { return nil }
            return kind
        }
        XCTAssertEqual(first.map(reading), ["literal", "literal", "broader", "context"])
        XCTAssertEqual(results.filter { $0.beat_id == "B002" }.map(reading), [nil], "a beat without readings is sent unlabelled")
    }

    /// Simon, 2026-10-15: each option says what kind of video it is, and the photo round's backups go beside a full beat.
    func testOptionsCarryTheirKindAndBackupPhotosHaveTheirOwnRoom() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("findgood-kinds-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        ReadingsGoodJunk.seen = []
        let overlay = Library(root: root.appendingPathComponent("overlay"))
        for id in ["v1", "v2", "v3", "v4", "v5", "s1", "s2", "s3"] {
            var record = ClipRecord(id: id, source: .init(root: "/r", relativePath: "Found/\(id).mp4", byteSize: 1, modified: .distantPast))
            record.library = .init(relativePath: "Found/\(id).mp4", copiedAt: Date())
            record.origin = .init(url: "https://example.org/\(id)", fetched: Date())
            if id.hasPrefix("s") {
                var media = ClipRecord.Media(durationSeconds: 0, width: 2400, height: 1600)
                media.codec = "still"
                record.media = media
            } else {
                record.media = .init(durationSeconds: 60, width: 1920, height: 1080)
                record.origin?.videoKind = id == "v2" ? .news : nil
            }
            try overlay.save(record)
        }
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [ReadingsGoodJunk.self]
        let worker = GoodJunkWorker(client: GoodJunkClient(configuration: config, token: { "gj" }), libraries: .init(overlay: overlay),
                                    stateURL: root.appendingPathComponent("state.json"))
        var candidates = ["v1", "v2", "v3", "v4", "v5"].map { option($0, beat: "B002", fit: .exact) }
        candidates[0].videoKind = .commercial
        for id in ["s1", "s2", "s3"] {
            var photo = option(id, beat: "B002")
            photo.media = .still
            photo.photoRound = true
            candidates.append(photo)
        }
        var p = project(candidates)
        p.quota?.roundsOver = true
        var hunt = GJHunt(id: "hunt_k", production_id: "prod_1", segment_id: "seg_1", segment_version: 1, kind: "full", beat_count: 1, status: "claimed",
                          worker_name: "Mac", progress: nil, error: nil, created_at: "", updated_at: "", finished_at: nil, results: 0)
        hunt.options = GJHuntOptions(videos: 3, stills: 2, caps: HuntCaps(own: 2, found: 2, total: 4))
        await worker.setCaps(hunt.id, HuntCaps(own: 2, found: 2, total: 4))
        _ = try await worker.postOptions(p, beats: [plain], hunt: hunt, workerId: "w1")
        struct Body: Decodable { let results: [GJResultInput] }
        let results = ReadingsGoodJunk.seen.filter { $0.path.hasSuffix("/results") }
            .flatMap { (try? JSONDecoder().decode(Body.self, from: $0.body ?? Data()))?.results ?? [] }
        func kind(_ result: GJResultInput) -> String? {
            guard case .object(let meta)? = result.meta, case .string(let kind)? = meta["video_kind"] else { return nil }
            return kind
        }
        XCTAssertEqual(results.map(\.clip_id), ["v1", "v2", "v3", "v4", "s1", "s2"], "four videos fill the total; two backup photos go beside them")
        XCTAssertEqual(results.map(kind), ["commercial", "news", nil, nil, "photo", "photo"], "the candidate's kind, else the record's")
    }
}
