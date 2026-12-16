import XCTest
@testable import FindGoodKit
import CutGoodCore

/// Good Junk as a URL stub: every request recorded, each answered by `respond`.
private final class StubGoodJunk: URLProtocol {
    nonisolated(unsafe) static var respond: ((URLRequest, Data?) -> (Int, String))?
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
        let (status, text) = Self.respond?(request, body) ?? (200, #"{"ok":true}"#)
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1",
                                                              headerFields: ["content-type": "application/json"])!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(text.utf8)); client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

final class HuntCapsTests: XCTestCase {
    var root: URL!
    override func setUp() {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("findgood-caps-\(UUID().uuidString)")
        StubGoodJunk.seen = []; StubGoodJunk.respond = nil
    }
    override func tearDown() { try? FileManager.default.removeItem(at: root); StubGoodJunk.respond = nil }

    func client() -> GoodJunkClient {
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [StubGoodJunk.self]
        return GoodJunkClient(configuration: config, token: { "gj" })
    }

    func testHeldCompletionRetainsItsDurableStateUntilAcknowledged() async throws {
        let state = root.appendingPathComponent("worker.json")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Data(#"{"workerId":"worker_1"}"#.utf8).write(to: state)
        let overlay = Library(root: root.appendingPathComponent("overlay"))
        try overlay.prepare()
        let worker = GoodJunkWorker(client: client(), libraries: .init(overlay: overlay), stateURL: state)
        let entry = GoodJunkWorker.Held(hunt: Self.hunt(), name: "Test", projectId: "missing", beats: ["B001"], since: Date(), sent: 3)
        await worker.hold(entry)
        let success = "{\"hunt\":" + String(decoding: try JSONEncoder().encode(entry.hunt), as: UTF8.self) + "}"
        // A progress failure and a completion failure both leave the hunt retryable.
        StubGoodJunk.respond = { _, _ in (503, #"{"error":{"code":"unavailable","message":"Try later"}}"#) }
        await worker.renewHeld(events: { _ in })
        var held = await worker.held
        XCTAssertEqual(held.count, 1)
        var restored = GoodJunkWorker(client: client(), libraries: .init(overlay: overlay), stateURL: state)
        held = await restored.held
        XCTAssertEqual(held.count, 1, "failure survives a relaunch")
        StubGoodJunk.respond = { request, _ in
            request.url!.path.hasSuffix("/done") ? (503, #"{"error":{"code":"unavailable"}}"#) : (200, success)
        }
        await worker.renewHeld(events: { _ in })
        held = await worker.held
        XCTAssertEqual(held.count, 1, "completion itself must be acknowledged")
        StubGoodJunk.respond = { _, _ in (200, success) }
        await worker.renewHeld(events: { _ in })
        held = await worker.held
        XCTAssertTrue(held.isEmpty)
        restored = GoodJunkWorker(client: client(), libraries: .init(overlay: overlay), stateURL: state)
        held = await restored.held
        XCTAssertTrue(held.isEmpty)
    }

    static func hunt(_ id: String = "hunt_1", caps: HuntCaps? = .standard) -> GJHunt {
        var hunt = GJHunt(id: id, production_id: "prod_1", segment_id: "seg_1", segment_version: 1, kind: "full", beat_count: 2, status: "claimed",
                          worker_name: "Simon's Mac Studio", progress: nil, error: nil, created_at: "", updated_at: "", finished_at: nil, results: 0)
        hunt.options = GJHuntOptions(videos: 3, stills: 2, caps: caps)
        return hunt
    }

    func record(_ id: String, in library: Library) throws -> ClipRecord {
        var record = ClipRecord(id: id, source: .init(root: "/r", relativePath: "Found/\(id).mp4", byteSize: 1, modified: .distantPast))
        record.library = .init(relativePath: "Found/\(id).mp4", copiedAt: Date())
        record.origin = .init(url: "https://example.org/\(id)", fetched: Date())
        try library.save(record)
        return record
    }

    func checked(_ id: String, beat: String, fit: Candidate.Fit, tier: SourceTier) -> Candidate {
        var candidate = Candidate(url: "https://example.org/\(id)", media: .video, beats: [beat])
        candidate.status = .checked; candidate.tier = tier; candidate.recordId = id
        candidate.matches = [Candidate.BeatMatch(beat: beat, fit: fit)]
        return candidate
    }

    /// The results bodies posted, in order: (beat, clip) pairs.
    func posted() -> [(beat: String, clip: String)] {
        struct Body: Decodable { let results: [GJResultInput] }
        return StubGoodJunk.seen.filter { $0.path.hasSuffix("/results") }.flatMap { request in
            ((try? JSONDecoder().decode(Body.self, from: request.body ?? Data()))?.results ?? []).map { ($0.beat_id, $0.clip_id) }
        }
    }

    func project(_ candidates: [Candidate], beats: [Beat]) -> FindProject {
        var project = FindProject(name: "Test")
        project.sheet = BeatSheet(beats: beats, script: "")
        project.candidates = candidates
        return project
    }

    // MARK: Caps

    func testTheCapsDefaultToTwoOwnAndFourInAllAndAreSentAndReadBack() throws {
        // CutGood's default is 4 in all (two of your own, two found).
        XCTAssertEqual(HuntCaps.standard, HuntCaps(own: 2, total: 4, fallback: 2, more: false))
        XCTAssertEqual(HuntCaps.standard.others(afterOwn: 2), 2)
        XCTAssertEqual(HuntCaps.standard.others(afterOwn: 0), 4)
        XCTAssertEqual(HuntCaps.standard.others(afterOwn: 4), 2, "never more than `own` of your own count")
        let json = try JSONEncoder().encode(GJHuntOptions(videos: 3, stills: 2, caps: .standard))
        XCTAssertEqual(try JSONDecoder().decode(GJHuntOptions.self, from: json).caps, .standard)
        // An older CutGood (or a Good Junk that drops them) sends none: every fit is posted, as before.
        let old = try JSONDecoder().decode(GJHuntOptions.self, from: Data(#"{"videos":3,"stills":2}"#.utf8))
        XCTAssertNil(old.caps)
        XCTAssertFalse(String(decoding: json, as: UTF8.self).contains("more"), "more is sent only for Hunt Again")
    }

    func testOwnBrollIsCappedAtTwoBestFirstAndAMadeBeatsFallbackAtItsOwnCap() {
        let beat = Beat(id: "B001", line: 1, words: "a", see: "An Air India 777")
        var made = Beat(id: "B002", line: 2, words: "b", see: "Map of the routes", want: .map)
        made.speed = .linger
        func hit(_ id: String) -> SearchHit {
            var record = ClipRecord(id: id, source: .init(root: "/r", relativePath: "\(id).MOV", byteSize: 1, modified: .distantPast))
            record.library = .init(relativePath: "\(id).MOV", copiedAt: Date())
            return SearchHit(record: record, shot: nil)
        }
        let lists = [OwnPicks.Shortlist(beat: beat, hits: ["a", "b", "c"].map(hit)), OwnPicks.Shortlist(beat: made, hits: ["d", "e", "f"].map(hit))]
        var outcome = OwnPicks.Outcome()
        outcome.picks["B001"] = [OwnPicks.Pick(beat: "B001", clip: "a", fit: .loose, why: ""), OwnPicks.Pick(beat: "B001", clip: "b", fit: .exact, why: ""),
                                 OwnPicks.Pick(beat: "B001", clip: "c", fit: .close, why: "")]
        outcome.unanswered = ["B002"]
        let capped = GoodJunkWorker.brollResults(lists, outcome: outcome, libraryName: "B-roll", caps: HuntCaps(own: 2, total: 5, fallback: 1))
        XCTAssertEqual(capped.filter { $0.beat_id == "B001" }.map(\.clip_id), ["b", "c"], "the two best by fit")
        XCTAssertEqual(capped.filter { $0.beat_id == "B002" }.map(\.clip_id), ["d"], "a made beat's fallback takes its own cap")
        // No caps (an older CutGood): every pick, and the keyword top three.
        let all = GoodJunkWorker.brollResults(lists, outcome: outcome, libraryName: "B-roll")
        XCTAssertEqual(all.filter { $0.beat_id == "B001" }.count, 3)
        XCTAssertEqual(all.filter { $0.beat_id == "B002" }.count, 3)
    }

    func testFoundOptionsFillTheTotalBesideOwnBrollBestFirstAndNeverACreator() async throws {
        let overlay = Library(root: root.appendingPathComponent("overlay"))
        for id in ["m1", "m2", "m3", "i1", "c1", "c2"] { _ = try record(id, in: overlay) }
        let worker = GoodJunkWorker(client: client(), libraries: .init(overlay: overlay), stateURL: root.appendingPathComponent("state.json"))
        let beats = [Beat(id: "B001", line: 1, words: "a", see: "x"), Beat(id: "B002", line: 2, words: "b", see: "y")]
        let project = project([
            checked("c1", beat: "B001", fit: .exact, tier: .creator),
            checked("i1", beat: "B001", fit: .exact, tier: .institution),
            checked("m1", beat: "B001", fit: .close, tier: .media),
            checked("m2", beat: "B001", fit: .exact, tier: .media),
            checked("m3", beat: "B001", fit: .loose, tier: .media),
            checked("c2", beat: "B002", fit: .close, tier: .creator),
        ], beats: beats)
        let hunt = Self.hunt()
        await worker.setCaps(hunt.id, HuntCaps(own: 2, total: 5, fallback: 2))
        // Two of your own were sent for B001: three found ones fill it to five.
        await worker.setOwnPosted(hunt.id, ["B001": 2])
        let sent = try await worker.postOptions(project, beats: beats, hunt: hunt, workerId: "w1")
        XCTAssertEqual(sent, 3)
        XCTAssertEqual(posted().filter { $0.beat == "B001" }.map(\.clip), ["i1", "m2", "m1"],
                       "fit first, not who posted it (2026-10-17); the creator left out")
        XCTAssertEqual(posted().filter { $0.beat == "B002" }.map(\.clip), [], "never a creator, even with nothing else (Simon, 2026-10-07)")
        // Sent again later in the same hunt: nothing more, the beat has its five.
        StubGoodJunk.seen = []
        let again = try await worker.postOptions(project, beats: beats, hunt: hunt, workerId: "w1")
        XCTAssertEqual(again, 0)
    }

    func testWithoutCapsEveryFitIsPostedAsBefore() async throws {
        let overlay = Library(root: root.appendingPathComponent("overlay"))
        for id in ["m1", "m2", "m3", "i1", "c1"] { _ = try record(id, in: overlay) }
        let worker = GoodJunkWorker(client: client(), libraries: .init(overlay: overlay), stateURL: root.appendingPathComponent("state.json"))
        let beats = [Beat(id: "B001", line: 1, words: "a", see: "x")]
        let project = project(["m1", "m2", "m3", "i1"].map { checked($0, beat: "B001", fit: .close, tier: .media) }
                              + [checked("c1", beat: "B001", fit: .exact, tier: .creator)], beats: beats)
        let sent = try await worker.postOptions(project, beats: beats, hunt: Self.hunt(caps: nil), workerId: "w1")
        XCTAssertEqual(sent, 4, "every fit but the creator's")
    }

    func testHuntAgainOffersTheNextBestNeverOneOfferedBefore() async throws {
        let overlay = Library(root: root.appendingPathComponent("overlay"))
        for id in ["m1", "m2", "m3"] {
            var r = try record(id, in: overlay)
            if id != "m3" { r.markFound(.init(productionId: "prod_1", segmentId: "seg_1", beatId: "B001")); try overlay.save(r) }
        }
        let worker = GoodJunkWorker(client: client(), libraries: .init(overlay: overlay), stateURL: root.appendingPathComponent("state.json"))
        let beats = [Beat(id: "B001", line: 1, words: "a", see: "x")]
        let project = project(["m1", "m2", "m3"].map { checked($0, beat: "B001", fit: .exact, tier: .media) }, beats: beats)
        let hunt = Self.hunt(caps: HuntCaps(more: true))
        _ = try await worker.postOptions(project, beats: beats, hunt: hunt, workerId: "w1")
        XCTAssertEqual(posted().map(\.clip), ["m3"])
    }

    // MARK: Your own and the found library first (Simon, 2026-10-06)

    func testTheFoundQuotaIsSentAndOlderCapsReadWithTwo() throws {
        XCTAssertEqual(HuntCaps.standard.found, 2)
        let caps = HuntCaps(own: 1, found: 3, total: 6, fallback: 0)
        XCTAssertEqual(try JSONDecoder().decode(HuntCaps.self, from: JSONEncoder().encode(caps)), caps)
        // Caps saved before `found`.
        let older = try JSONDecoder().decode(HuntCaps.self, from: Data(#"{"own":2,"total":5,"fallback":2,"more":false}"#.utf8))
        XCTAssertEqual(older, HuntCaps(own: 2, found: 2, total: 5, fallback: 2))
        // Through the hunt's options: sent, and read back.
        let options = GJHuntOptions(videos: 3, stills: 2, caps: caps)
        XCTAssertEqual(try JSONDecoder().decode(GJHuntOptions.self, from: JSONEncoder().encode(options)).caps, caps)
        // Good Junk passes own/total/fallback through and drops found: 2, or this Mac's CutGood setting.
        let dropped = try JSONDecoder().decode(GJHuntOptions.self, from: Data(#"{"videos":3,"stills":2,"own":2,"total":5,"fallback":2}"#.utf8))
        XCTAssertEqual(dropped.caps?.found, 2)
        let suite = "HuntCapsTests.\(UUID().uuidString)"
        let cutGood = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { cutGood.removePersistentDomain(forName: suite) }
        XCTAssertEqual(GoodJunkWorker.caps(dropped, cutGood: cutGood)?.found, 2)
        cutGood.set(1, forKey: "overlay.hunt.found")
        XCTAssertEqual(GoodJunkWorker.caps(dropped, cutGood: cutGood)?.found, 1, "CutGood's setting on this Mac")
        XCTAssertEqual(GoodJunkWorker.caps(options, cutGood: cutGood)?.found, 3, "what the hunt sent wins")
        XCTAssertNil(GoodJunkWorker.caps(GJHuntOptions(videos: 3, stills: 2), cutGood: cutGood), "no caps: every fit, as before")
    }

    func library(_ id: String, beat: String, fit: Candidate.Fit = .exact) -> Candidate {
        var candidate = checked(id, beat: beat, fit: fit, tier: .media)
        candidate.fromLibrary = true
        return candidate
    }

    func testHuntAgainNeverCountsWhatWasOfferedBefore() {
        let beat = Beat(id: "B001", line: 1, words: "w", see: "s")
        var project = project([library("l1", beat: "B001"), library("l2", beat: "B001", fit: .close)], beats: [beat])
        project.quota = HuntQuota(own: 2, found: 2, total: 4)
        XCTAssertTrue(project.satisfied(beat), "an exact and a close")
        project.quota?.offered = ["B001/l1"]
        XCTAssertFalse(project.satisfied(beat), "offered before: the next best is looked for")
        XCTAssertTrue(project.wantsLibrary(beat))
        XCTAssertEqual(project.quotaCounts(beat).library, 1)
    }

    func testFoundLibraryOptionsGoOutFirstUpToTheirQuotaMarkedFoundEarlier() async throws {
        let overlay = Library(root: root.appendingPathComponent("overlay"))
        for id in ["w1", "w2", "w3", "l1", "l2", "l3"] { _ = try record(id, in: overlay) }
        // Offered for another video before: found earlier, though this project took it from the web.
        var reused = try overlay.record("w3")!
        reused.markFound(.init(productionId: "prod_0", segmentId: "seg_0", beatId: "B009"))
        try overlay.save(reused)
        let worker = GoodJunkWorker(client: client(), libraries: .init(overlay: overlay), stateURL: root.appendingPathComponent("state.json"))
        let beats = [Beat(id: "B001", line: 1, words: "a", see: "x")]
        let project = project([checked("w1", beat: "B001", fit: .exact, tier: .media), checked("w2", beat: "B001", fit: .exact, tier: .media),
                               checked("w3", beat: "B001", fit: .exact, tier: .media),
                               library("l1", beat: "B001", fit: .close), library("l2", beat: "B001", fit: .close), library("l3", beat: "B001", fit: .close)],
                              beats: beats)
        let hunt = Self.hunt()
        await worker.setCaps(hunt.id, HuntCaps(own: 2, total: 5, fallback: 2))
        await worker.setOwnPosted(hunt.id, ["B001": 2])
        _ = try await worker.postOptions(project, beats: beats, hunt: hunt, workerId: "w1")
        XCTAssertEqual(posted().map(\.clip), ["l1", "l2", "w1"], "two found first, then the web's best fills the room beside your two")
        struct Body: Decodable { let results: [GJResultInput] }
        let results = StubGoodJunk.seen.filter { $0.path.hasSuffix("/results") }.flatMap { (try? JSONDecoder().decode(Body.self, from: $0.body ?? Data()))?.results ?? [] }
        func earlier(_ clip: String) -> Bool {
            guard case .object(let meta)? = results.first(where: { $0.clip_id == clip })?.meta else { return false }
            return meta["found_earlier"] == .bool(true)
        }
        XCTAssertTrue(earlier("l1"))
        XCTAssertFalse(earlier("w1"), "fresh from the web")
        XCTAssertTrue(GoodJunkWorker.foundEarlier(project.candidates[2], record: reused, hunt: hunt))
    }

    func testOnlyYourOwnCheckedExactOrClosePicksCountTowardOwn() {
        func own(_ beat: String, _ clip: String, fit: String, checked: Bool) -> GJResultInput {
            GJResultInput(beat_id: beat, rank: 100, clip_id: clip, library_kind: "broll", library_name: "B-roll", relative_path: "\(clip).MOV",
                          media: "video", title: nil, source_url: nil, fit: fit, moments: [], duration: nil, meta: .object(["checked": .bool(checked)]))
        }
        let counts = GoodJunkWorker.goodOwn([own("B001", "a", fit: "exact", checked: true), own("B001", "b", fit: "close", checked: true),
                                             own("B002", "c", fit: "loose", checked: true), own("B002", "d", fit: "close", checked: false),
                                             own("B003", "e", fit: "exact", checked: true)],
                                            beats: [Beat(id: "B001", line: 1, words: "a", see: "x"), Beat(id: "B002", line: 2, words: "b", see: "y")])
        XCTAssertEqual(counts, ["B001": 2], "a loose pick, an unchecked keyword match and a made beat's fallback don't count")
    }

    // MARK: A made beat's fallback

    func testMadeBeatsAreHuntedLightlyFiftyFiftyBeatsAsFootage() {
        var animation = Beat(id: "B001", line: 1, words: "a", see: "Animation of a satellite", want: .animation)
        var fifty = Beat(id: "B002", line: 2, words: "b", see: "The 747 cockpit", want: .animation)
        fifty.alsoFootage = true
        let footage = Beat(id: "B003", line: 3, words: "c", see: "A 747 landing")
        var skipped = Beat(id: "B004", line: 4, words: "d", see: "Map", want: .map); skipped.skip = true
        let sheet = BeatSheet(beats: [animation, fifty, footage, skipped], script: "")
        XCTAssertEqual(sheet.huntable.map(\.id), ["B002", "B003"])
        XCTAssertEqual(sheet.fallbacks.map(\.id), ["B001"])
        XCTAssertEqual(CoverageTarget().need(fifty).any, 3, "a 50/50 beat is hunted as an ordinary beat")
        XCTAssertEqual(CoverageTarget().need(animation).any, 0, "a made beat's fallback never sends the web hunt after it")
        // As a hunt sends it: the 50/50 beat as its footage half; made beats only with a fallback.
        let sent = sheet.huntSheet(sheet.beats, fallback: true)
        XCTAssertEqual(sent.beats.map(\.id), ["B001", "B002", "B003"])
        XCTAssertEqual(sent.beats[1].want, .either)
        XCTAssertEqual(sheet.huntSheet(sheet.beats, fallback: false).beats.map(\.id), ["B002", "B003"])
        animation.alsoFootage = nil
        XCTAssertFalse(String(decoding: try! JSONEncoder().encode(animation), as: UTF8.self).contains("alsoFootage"))
    }

    func testAMadeBeatsFallbackComesFromTheOverlayLibraryOnlyWhenYourOwnHadNothingAndNeverACreator() async throws {
        let overlay = Library(root: root.appendingPathComponent("overlay"))
        func found(_ id: String, _ description: String, tier: SourceTier) throws {
            var record = try record(id, in: overlay)
            record.origin?.tier = tier
            record.classification = .init(tier: .definitely, kind: .bRoll, confidence: 1, description: description, tags: [], facets: [:],
                                          quality: 4, shot: .init(type: "wide", motion: "static", creatorInFrame: false), reason: "", model: "m", effort: nil,
                                          briefId: "b", at: Date())
            try overlay.save(record)
        }
        try found("sat-news", "Satellite in orbit above the earth, news report", tier: .media)
        try found("sat-creator", "Satellite in orbit above the earth, explainer", tier: .creator)
        try found("lounge", "Airport lounge", tier: .media)
        let worker = GoodJunkWorker(client: client(), libraries: .init(overlay: overlay), stateURL: root.appendingPathComponent("state.json"))
        let made = Beat(id: "B001", line: 1, words: "a", see: "Satellite in orbit above the earth", want: .animation)
        let other = Beat(id: "B002", line: 2, words: "b", see: "Satellite in orbit above the earth", want: .animation)
        let sheet = BeatSheet(beats: [made, other], script: "")
        let results = await worker.overlayFallback([made, other], sheet: sheet, have: ["B002"], limit: 2)
        XCTAssertEqual(results.map(\.clip_id), ["sat-news"])
        XCTAssertEqual(results.first?.beat_id, "B001")
        XCTAssertEqual(results.first?.library_kind, "overlay")
    }

    // MARK: Stopped from CutGood

    func testACancelledHuntStopsAndPostsNothingMore() async throws {
        let overlay = Library(root: root.appendingPathComponent("overlay"))
        try FileManager.default.createDirectory(at: overlay.root, withIntermediateDirectories: true)
        try JSONEncoder().encode(["workerId": "w1"]).write(to: root.appendingPathComponent("state.json"))
        let sheet = #"{"contract":"goodjunk.beats.v1","beats":[{"id":"B001","line":1,"words":"a","see":"A 747","match":[],"people":[],"want":"video","queries":[],"skip":false}],"people":[],"languages":[]}"#
        let job = #"{"id":"hunt_1","production_id":"prod_1","segment_id":"seg_1","segment_version":1,"kind":"full","beat_count":1,"status":"claimed","worker_name":"Simon's Mac Studio","progress":null,"error":null,"created_at":"","updated_at":"","finished_at":null,"results":0,"options":{"videos":3,"stills":2,"own":2,"total":5,"fallback":2}"#
        StubGoodJunk.respond = { request, _ in
            let path = request.url?.path ?? ""
            if path.hasSuffix("/claim") { return (200, #"{"hunt":"# + job + #","beats":"# + sheet + "}}") }
            if path.hasSuffix("/progress") { return (409, #"{"error":"lease_lost","message":"The hunt was paused from CutGood."}"#) }
            if path.contains("/productions/") { return (404, #"{"error":"not_found"}"#) }
            return (200, #"{"ok":true}"#)
        }
        let worker = GoodJunkWorker(client: client(), libraries: .init(overlay: overlay), stateURL: root.appendingPathComponent("state.json"))
        let events = EventLog()
        let worked = try await worker.claimAndHunt { event in events.add(event) }
        XCTAssertTrue(worked)
        let stopped = events.all.compactMap { event -> String? in if case .stopped(_, _, let reason) = event { return reason }; return nil }
        XCTAssertEqual(stopped, ["Paused from CutGood"])
        let paths = StubGoodJunk.seen.map(\.path)
        XCTAssertFalse(paths.contains { $0.hasSuffix("/results") || $0.hasSuffix("/finish") }, "nothing posted or finished once it was cancelled: \(paths)")
        XCTAssertEqual(GoodJunkWorker.stopReason(GoodJunkError(status: 409, code: "lease_lost", message: "The hunt was cancelled.")), "Cancelled from CutGood")
        XCTAssertEqual(GoodJunkWorker.stopReason(GoodJunkError(status: 409, code: "lease_lost", message: "Another Mac has this hunt now, or its lease ran out.")),
                       "Taken by another Mac")
    }

    func testAStopStopsTheRunningHuntAtOnce() async {
        let stop = StopBox()
        let work = Task { try await Task.sleep(for: .seconds(30)) }
        await stop.onStop { work.cancel() }
        let started = Date()
        await stop.stop(GoodJunkError(status: 409, code: "lease_lost", message: "The hunt was cancelled."))
        _ = await work.result
        XCTAssertLessThan(Date().timeIntervalSince(started), 5)
        XCTAssertTrue(work.isCancelled)
        // A stop that came first stops what is handed to it later.
        let later = Task { try await Task.sleep(for: .seconds(30)) }
        await stop.onStop { later.cancel() }
        XCTAssertTrue(later.isCancelled)
    }

    // MARK: The urgent lane

    static let findSheet = #"{"contract":"goodjunk.beats.v1","beats":[{"id":"F1","line":1,"words":"a 747","see":"A Qantas 747 taking off","match":[],"people":[],"want":"video","queries":[],"skip":false}],"people":[],"languages":[]}"#
    static func findJob(urgent: String = "true") -> String {
        #"{"id":"hunt_find","production_id":"prod_reel","segment_id":"seg_reel","segment_version":1,"kind":"full","beat_count":1,"status":"claimed","worker_name":"Simon's Mac Studio","progress":null,"error":null,"created_at":"","updated_at":"","finished_at":null,"results":0,"urgent":"# + urgent + #","options":{"videos":4,"stills":1,"total":4}"#
    }

    func testAFindIsClaimedInItsOwnLaneAndLeavesTheHuntBeingWorkedAlone() async throws {
        let overlay = Library(root: root.appendingPathComponent("overlay"))
        try overlay.label(.overlay, name: "Overlay SSD")
        try JSONEncoder().encode(["workerId": "w1"]).write(to: root.appendingPathComponent("state.json"))
        StubGoodJunk.respond = { request, _ in
            let path = request.url?.path ?? ""
            if path.hasSuffix("/claim") { return (200, #"{"hunt":"# + Self.findJob() + #","beats":"# + Self.findSheet + "}}") }
            if path.hasSuffix("/progress") { return (409, #"{"error":"lease_lost","message":"The hunt was cancelled."}"#) }
            if path.contains("/productions/") { return (404, #"{"error":"not_found"}"#) }
            return (200, #"{"ok":true}"#)
        }
        let worker = GoodJunkWorker(client: client(), libraries: .init(overlay: overlay), stateURL: root.appendingPathComponent("state.json"))
        let events = EventLog()
        let worked = try await worker.claimAndFind { event in events.add(event) }
        XCTAssertTrue(worked)
        let claim = try XCTUnwrap(StubGoodJunk.seen.first { $0.path == "/v1/hunts/claim" }?.body)
        XCTAssertEqual((try JSONSerialization.jsonObject(with: claim) as? [String: Any])?["kinds"] as? [String], ["urgent"])
        let notes = events.all.compactMap { event -> String? in if case .note(let text) = event { return text }; return nil }
        XCTAssertFalse(notes.isEmpty)
        XCTAssertTrue(notes.allSatisfy { $0.hasPrefix(GoodJunkWorker.urgentNotePrefix) && GatherProgress.aside($0) }, "\(notes)")
        XCTAssertEqual(notes.last, "Find for CutGood: Cancelled from CutGood. Stopped here; nothing more is sent for it.")
        XCTAssertFalse(events.all.contains { event in
            switch event { case .claimed, .stopped, .finished, .progress, .waiting: return true; default: return false }
        }, "Gather's strip stays on the hunt it's searching")
        XCTAssertFalse(FileManager.default.fileExists(atPath: GoodJunkWorker.currentURL(root.appendingPathComponent("state.json")).path),
                       "the hunt being worked, kept for a relaunch, is the hunt lane's own")
        let current = await worker.current, urgent = await worker.urgentHunt
        XCTAssertNil(current); XCTAssertNil(urgent)
    }

    func testAnOrdinaryHuntHandedToTheUrgentLaneGoesBackAndTheLaneRests() async throws {
        let overlay = Library(root: root.appendingPathComponent("overlay"))
        try overlay.label(.overlay, name: "Overlay SSD")
        try JSONEncoder().encode(["workerId": "w1"]).write(to: root.appendingPathComponent("state.json"))
        StubGoodJunk.respond = { request, _ in
            if request.url?.path.hasSuffix("/claim") == true { return (200, #"{"hunt":"# + Self.findJob(urgent: "false") + #","beats":"# + Self.findSheet + "}}") }
            return (200, #"{"ok":true}"#)
        }
        let worker = GoodJunkWorker(client: client(), libraries: .init(overlay: overlay), stateURL: root.appendingPathComponent("state.json"))
        let first = try await worker.claimAndFind { _ in }
        let second = try await worker.claimAndFind { _ in }
        XCTAssertFalse(first); XCTAssertFalse(second)
        XCTAssertEqual(StubGoodJunk.seen.map(\.path), ["/v1/hunts/claim", "/v1/hunts/hunt_find/release"], "given back once, then the lane rests")
    }

    func testAGoodJunkThatDoesntKnowFindsRestsTheUrgentLaneAndTheHuntLaneLeavesFindsToIt() async throws {
        let overlay = Library(root: root.appendingPathComponent("overlay"))
        try overlay.label(.overlay, name: "Overlay SSD")
        try JSONEncoder().encode(["workerId": "w1"]).write(to: root.appendingPathComponent("state.json"))
        StubGoodJunk.respond = { _, _ in (400, #"{"error":"invalid_kinds","message":"kinds is a list of: full, top-up, link."}"#) }
        let worker = GoodJunkWorker(client: client(), libraries: .init(overlay: overlay), stateURL: root.appendingPathComponent("state.json"))
        let notes = EventLog()
        let first = try await worker.claimAndFind { notes.add($0) }
        let second = try await worker.claimAndFind { notes.add($0) }
        XCTAssertFalse(first); XCTAssertFalse(second)
        XCTAssertEqual(StubGoodJunk.seen.count, 1, "it rests: no second ask")
        XCTAssertEqual(notes.all.count, 1)

        StubGoodJunk.seen = []
        StubGoodJunk.respond = { _, _ in (200, #"{"hunt":null}"#) }
        _ = try await worker.claimAndHunt { _ in }
        let claim = try XCTUnwrap(StubGoodJunk.seen.first { $0.path == "/v1/hunts/claim" }?.body)
        XCTAssertEqual((try JSONSerialization.jsonObject(with: claim) as? [String: Any])?["kinds"] as? [String], ["full", "top-up"])
    }

    func testAFindSearchesWithALighterHandBesideTheHunt() {
        var options = FindRun.Options()
        options.hunts = 4; options.fetches = 4; options.checks = 5
        let light = GoodJunkWorker.urgentOptions(options)
        XCTAssertEqual(light.hunts, 2); XCTAssertEqual(light.fetches, 2); XCTAssertEqual(light.checks, 3)
        XCTAssertEqual(light.deadline, 20 * 60)
        options.checks = 1
        XCTAssertEqual(GoodJunkWorker.urgentOptions(options).checks, 1, "never more than the settings")
    }
}

private final class EventLog: @unchecked Sendable {
    private let lock = NSLock()
    private var events: [GoodJunkWorker.Event] = []
    func add(_ event: GoodJunkWorker.Event) { lock.lock(); events.append(event); lock.unlock() }
    var all: [GoodJunkWorker.Event] { lock.lock(); defer { lock.unlock() }; return events }
}
