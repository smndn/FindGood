import XCTest
@testable import FindGoodKit
import CutGoodCore

/// Findable hunts: the finder's ladder and caps, beats given up on, the lighter found check, and one
/// more try for a finder that ran out of time.
final class HuntPromptTests: XCTestCase {
    func beat(_ id: String, see: String = "A Qantas Boeing 747 taking off from Sydney", match: [String] = ["Qantas", "Boeing 747"]) -> Beat {
        Beat(id: id, line: 1, words: "Qantas flew the 747 out of Sydney.", see: see, match: match, queries: ["qantas 747 sydney"])
    }

    func project(_ beats: [Beat]) -> FindProject {
        var project = FindProject(name: "Test")
        project.sheet = BeatSheet(beats: beats, script: "")
        return project
    }

    func checked(_ url: String, beat: String, fit: Candidate.Fit = .exact, tier: SourceTier = .media, library: Bool? = nil) -> Candidate {
        var candidate = Candidate(url: url, media: .video, beats: [beat])
        candidate.status = .checked
        candidate.tier = tier
        candidate.fromLibrary = library
        candidate.recordId = "r-\(url.suffix(3))"
        candidate.matches = [.init(beat: beat, fit: fit, start: 0, end: 5)]
        return candidate
    }

    // MARK: The finder's prompt

    func testTheFinderIsToldTheLadderTheCapAndWhatEachBeatHas() {
        var b = beat("B001")
        b.fallback = "Any Qantas 747 in the 1980s livery"
        b.general = "A Boeing 747 taking off"
        b.findability = .rare
        var p = project([b])
        p.candidates = [checked("https://www.bbc.co.uk/news/av-1", beat: "B001", library: true)]
        let prompt = Hunter.prompt(beats: [b], sheet: p.sheet!, project: p, listings: [], known: [])
        XCTAssertTrue(prompt.contains("at most 3 proposals a beat, best first"))
        XCTAssertTrue(prompt.contains("Once a beat has 2 proposals you are confident are exact, stop looking for it."))
        XCTAssertTrue(prompt.contains("has 1 option (own 0, found 1, web 0); needs 2 more videos"), prompt)
        XCTAssertTrue(prompt.contains("  fallback: Any Qantas 747 in the 1980s livery"))
        XCTAssertTrue(prompt.contains("  general: A Boeing 747 taking off"))
        XCTAssertTrue(prompt.contains("  findability: rare"))
        XCTAssertTrue(prompt.contains("findability rare: at most 3 searches at a level"))
        XCTAssertTrue(prompt.contains("1. show:") && prompt.contains("2. fallback:") && prompt.contains("3. general:"))
        XCTAssertTrue(prompt.contains("Prefer videos under 10 minutes") && prompt.contains("give start_s"))
        XCTAssertTrue(prompt.contains("Wikimedia Commons") && prompt.contains("media kit"))
        XCTAssertTrue(prompt.contains("unfilmable") && prompt.contains("a document passage, a quote, an abstract list"))
        XCTAssertTrue(prompt.contains("3 to 5 seconds"))
        for key in ["\"level\":{\"enum\":[\"show\",\"fallback\",\"general\"]}", "\"start_s\"", "\"unfilmable\"", "\"tier\":{\"enum\":[1,2]}"] {
            XCTAssertTrue(Hunter.schema.contains(key), key)
        }
        XCTAssertEqual(Hunter.promptVersion, "findgood.hunt.v7")
    }

    func testACommonBeatSaysNothingOfFindabilityAndAQuotaSetsTheNeed() {
        let b = beat("B001")
        var p = project([b])
        // The done rule: one good of your own, exact, so one more makes two.
        p.quota = HuntQuota(own: 2, found: 1, total: 5, ownHad: ["B001": 1], ownExact: ["B001": 1])
        let prompt = Hunter.prompt(beats: [b], sheet: p.sheet!, project: p, listings: [], known: [])
        XCTAssertFalse(prompt.contains("  findability:"))
        XCTAssertFalse(prompt.contains("  fallback:"))
        XCTAssertTrue(prompt.contains("has 1 option (own 1, found 0, web 0); needs 1 more video\n"), prompt)
        // A close one beside: done, nothing more.
        p.candidates = [checked("https://www.reuters.com/v/1", beat: "B001", fit: .close)]
        XCTAssertEqual(Hunter.standing(b, project: p), "has 2 options (own 1, found 0, web 1); needs nothing more")
    }

    /// CutGood's research before the hunt (Simon, 2026-10-12) is the first thing the finder reads for a beat, and the check
    /// is told the era and the lookalikes.
    func testTheFinderAndTheCheckReadTheResearch() {
        var b = beat("B001")
        b.research = Beat.Research(story: "Branson announced the A380 order at the 2007 Paris Air Show.", era: "2007",
                                   pictures: [.init(kind: "archive", what: "Branson at Le Bourget", source: "AP archive", searches: ["Branson Paris Air Show 2007"])],
                                   leads: [.init(url: "https://www.youtube.com/watch?v=Er8dOor4wCM", what: "AP: Branson at Le Bourget")], avoid: ["Virgin Australia"])
        let p = project([b])
        let prompt = Hunter.prompt(beats: [b], sheet: p.sheet!, project: p, listings: [], known: [])
        XCTAssertTrue(prompt.contains("  research: Branson announced the A380 order at the 2007 Paris Air Show. (era: 2007)"))
        XCTAssertTrue(prompt.contains("    1. archive: Branson at Le Bourget (likely at: AP archive); search: Branson Paris Air Show 2007"))
        XCTAssertTrue(prompt.contains("leads to look at first: https://www.youtube.com/watch?v=Er8dOor4wCM (AP: Branson at Le Bourget)"))
        XCTAssertTrue(prompt.contains("Start there: open its leads first"))
        XCTAssertTrue(prompt.contains("never propose a lookalike it names"))
        XCTAssertFalse(Hunter.prompt(beats: [beat("B001")], sheet: p.sheet!, project: p, listings: [], known: []).contains("  research:"), "none: no line")
    }

    func testNoPromptOffersCreatorsAndTheTasteRulesAreSaidOnce() {
        let b = beat("B001")
        let p = project([b])
        let prompt = Hunter.prompt(beats: [b], sheet: p.sheet!, project: p, listings: [], known: []) + Hunter.schema
        for text in [prompt, FindProject.defaultPrompt] {
            XCTAssertNil(text.range(of: "creator", options: .caseInsensitive), "no creator option")
        }
        // Anywhere, judged by what it shows (2026-10-17); the two hard rules: no personal videos, no spotters' clips.
        XCTAssertTrue(prompt.contains("Where to look: anywhere."))
        XCTAssertTrue(prompt.contains("Judge a video by what it shows, not by who posted it"))
        XCTAssertTrue(prompt.contains("Two things are never used, whoever posts them: personal videos"))
        XCTAssertTrue(prompt.contains("spotters' clips (enthusiasts filming planes at an airport)"))
        for text in [prompt, FindProject.defaultPrompt] {
            XCTAssertNil(text.range(of: "tier 4", options: .caseInsensitive), "creators are never named to the finder")
        }
        // Each instruction once: in the finder's prompt, not in the default as well.
        for once in ["Where to look: anywhere.", "Two things are never used", "Moving Image Archive (movingimagearchive.com",
                     "Never pass off a near miss as exact"] {
            XCTAssertEqual(prompt.components(separatedBy: once).count - 1, 1, once)
        }
        XCTAssertFalse(FindProject.defaultPrompt.contains("Where to look: anywhere"))
        XCTAssertFalse(FindProject.defaultPrompt.contains("Tier 1"))
        XCTAssertFalse(FindProject.defaultPrompt.contains("find their face"))
    }

    func testAProjectOnTheLastDefaultTakesTheNewOne() {
        let last = FindProject.earlierDefaultPrompts.last!
        XCTAssertTrue(last.contains("Tier 3, a last resort"))
        XCTAssertEqual(FindProject.migratedPrompt(last), FindProject.defaultPrompt)
        XCTAssertEqual(FindProject.migratedPrompt("My own words"), "My own words")
        XCTAssertEqual(FindProject.migratedPrompt(FindProject.defaultPrompt), FindProject.defaultPrompt)
    }

    // MARK: The finder's reply

    func testAReplyIsCappedAtThreeABeatAndGivesUpOnUnfilmableBeats() throws {
        func item(_ n: Int, _ beats: [String], level: String = "show", start: Double? = nil) -> String {
            #"{"url":"https://www.bbc.co.uk/v/\#(n)","media":"video","beats":\#(beats),"level":"\#(level)","title":"t","publisher":"BBC","#
                + #""source_kind":"broadcaster","tier":1,"why":"shows it""# + (start.map { #","start_s":\#($0)"# } ?? "") + "}"
        }
        let items = [item(1, ["B001"]), item(2, ["B001", "B002"]), item(3, ["B001"], level: "fallback"), item(4, ["B001", "B002"], start: 754),
                     item(5, ["B001"]), item(6, ["B003"])]
        let text = #"{"proposals":[\#(items.joined(separator: ","))],"unfilmable":[{"beat":"b003","reason":"A passage of the annual report"}],"searched":["q"]}"#
        let reply = try Hunter.parse(text, beats: ["B001", "B002", "B003"])
        XCTAssertEqual(reply.proposals.map(\.url.last), ["1", "2", "3", "4"])
        XCTAssertEqual(reply.proposals.map(\.beats), [["B001"], ["B001", "B002"], ["B001"], ["B002"]], "B001 full after three; B003 given up")
        XCTAssertEqual(reply.proposals[2].level, .fallback)
        XCTAssertTrue(reply.proposals[2].why?.hasPrefix("[fallback] ") == true)
        XCTAssertEqual(reply.proposals[3].start, 754)
        XCTAssertTrue(reply.proposals[3].why?.contains("(the moment is about 12:34 in)") == true, reply.proposals[3].why ?? "")
        XCTAssertEqual(reply.unfilmable, [Hunter.Unfilmable(beat: "B003", reason: "A passage of the annual report")])
        // An older reply without the new fields still reads.
        let old = try Hunter.parse(#"{"proposals":[\#(item(1, ["B001"]))],"searched":[]}"#, beats: ["B001"])
        XCTAssertEqual(old.unfilmable, [])
        XCTAssertEqual(old.proposals.count, 1)
    }

    // MARK: Giving up

    func testAnUnfilmableBeatIsMarkedLeftOutAndReported() throws {
        let a = beat("B001"), b = beat("B002", see: "The clause in the 1947 agreement"), c = beat("B003")
        var p = project([a, b, c])
        p.target = CoverageTarget(videos: 1, stills: 1)
        p.candidates = [checked("https://www.qantasnewsroom.com.au/v/1", beat: "B003")]
        p.giveUp([Hunter.Unfilmable(beat: "B002", reason: "A clause of a document: nothing to film"), Hunter.Unfilmable(beat: "B999", reason: "x")])
        XCTAssertEqual(Array(p.unfilmable.keys), ["B002"])
        XCTAssertTrue(p.isUnfilmable(b))
        XCTAssertEqual(p.gaps.map(\.id), ["B001"], "given up on and satisfied beats are not short")
        // Saved and read back.
        let read = try FileIO.decoder.decode(FindProject.self, from: FileIO.encoder.encode(p))
        XCTAssertEqual(read.unfilmable["B002"]?.reason, "A clause of a document: nothing to film")
        XCTAssertTrue(read.isUnfilmable(b))
        // Made again to show something else: hunted again.
        var changed = b
        changed.see = "The signing of the 1947 agreement"
        XCTAssertFalse(p.isUnfilmable(changed))

        // While hunting only the unfilmable; once the rounds are over, the empty ones too (your own B-roll counts).
        let during = GoodJunkWorker.gaveUp(p, beats: [a, b, c], own: nil)
        XCTAssertEqual(during, [GJGaveUp(beat: "B002", reason: .unfilmable, note: "A clause of a document: nothing to film")])
        let done = GoodJunkWorker.gaveUp(p, beats: [a, b, c], own: [:])
        XCTAssertEqual(done.map(\.beat), ["B001", "B002"])
        XCTAssertEqual(done[0].reason, .nothing_found)
        XCTAssertEqual(GoodJunkWorker.gaveUp(p, beats: [a, b, c], own: ["B001": 1]).map(\.beat), ["B002"])
        // A creator's clip is not a counted option.
        p.candidates.append(checked("https://www.youtube.com/watch?v=aaaaaaaaaaa", beat: "B001", tier: .creator))
        XCTAssertEqual(GoodJunkWorker.gaveUp(p, beats: [a], own: [:]).map(\.reason), [.nothing_found])
    }

    func testGaveUpIsSentWithProgressOnlyWhenThereIsAny() throws {
        func json(_ body: GJHuntProgressBody) throws -> [String: Any] {
            let object = try JSONSerialization.jsonObject(with: JSONEncoder().encode(body)) as! [String: Any]
            return object["progress"] as! [String: Any]
        }
        let plain = try json(GJHuntProgressBody(workerId: "w", stage: "hunting", beatsDone: 1, beatsTotal: 4))
        XCTAssertNil(plain["gave_up"])
        XCTAssertEqual(plain["beats_done"] as? Int, 1)
        let long = String(repeating: "word ", count: 80)
        let list = (0..<450).map { GJGaveUp(beat: String(format: "B%03d", $0), reason: $0 == 0 ? .unfilmable : .nothing_found, note: long) }
        let progress = try json(GJHuntProgressBody(workerId: "w", stage: "done", beatsDone: 2, beatsTotal: 4, note: "n", gaveUp: list))
        let sent = progress["gave_up"] as! [[String: Any]]
        XCTAssertEqual(sent.count, 400)
        XCTAssertEqual(sent[0]["beat"] as? String, "B000")
        XCTAssertEqual(sent[0]["reason"] as? String, "unfilmable")
        XCTAssertEqual(sent[1]["reason"] as? String, "nothing_found")
        XCTAssertLessThanOrEqual((sent[0]["note"] as! String).count, 200)
    }

    // MARK: Beats' new fields

    func testABeatReadsItsFallbackGeneralAndFindability() throws {
        let json = #"{"id":"B001","line":3,"words":"w","see":"s","match":[],"people":[],"want":"video","queries":[],"skip":false,"#
            + #""fallback":"Any Qantas 747","general":"A 747","findability":"rare"}"#
        let beat = try JSONDecoder().decode(Beat.self, from: Data(json.utf8))
        XCTAssertEqual(beat.fallback, "Any Qantas 747")
        XCTAssertEqual(beat.general, "A 747")
        XCTAssertEqual(beat.findability, .rare)
        let odd = try JSONDecoder().decode(Beat.self, from: Data(json.replacingOccurrences(of: "\"rare\"", with: "\"someday\"").utf8))
        XCTAssertEqual(odd.findability, .common, "an unknown value reads as common")
        let bare = try JSONDecoder().decode(Beat.self, from: Data(#"{"id":"B001","line":3,"words":"w","see":"s","match":[],"people":[],"want":"video","queries":[],"skip":false}"#.utf8))
        XCTAssertNil(bare.fallback); XCTAssertNil(bare.general); XCTAssertNil(bare.findability)
        let written = String(decoding: try JSONEncoder().encode(bare), as: UTF8.self)
        XCTAssertFalse(written.contains("fallback") || written.contains("findability") || written.contains("general"), "not written when absent")
    }

    // MARK: The found check

    func testTheCheckOffersAtMostThirtyRelatedBeats() {
        let found = beat("B075")
        var others = (1...150).filter { $0 != 75 }.map { beat(String(format: "B%03d", $0), match: ["Something \($0)"]) }
        others[4].match = ["Boeing 747"]  // B005: far away, shares a must-match term
        let picked = FoundCheck.related(others, to: [found])
        XCTAssertEqual(picked.count, FoundCheck.otherLimit)
        let ids = picked.map(\.id)
        XCTAssertTrue(ids.contains("B005"), "a beat sharing a must-match term")
        for near in ["B072", "B073", "B074", "B076", "B077", "B078"] { XCTAssertTrue(ids.contains(near), near) }
        XCTAssertFalse(ids.contains("B001"))
        XCTAssertEqual(ids, ids.sorted(), "in script order")
        XCTAssertEqual(FoundCheck.related(Array(others.prefix(10)), to: [found]).count, 10, "a short list is offered whole")

        var record = ClipRecord(id: "f", source: .init(root: "/r", relativePath: "f.mp4", byteSize: 1, modified: .distantPast))
        record.media = .init(durationSeconds: 60, width: 1920, height: 1080)
        let layout = ClipRecord.Sheet(layoutVersion: 1, columns: 4, rows: 4, timesSeconds: [1, 2, 3])
        let sheet = BeatSheet(beats: [found] + others, script: "")
        let prompt = FoundCheck.prompt(record: record, media: record.media!, layout: layout, brief: .aviation, beats: [found], others: others, sheet: sheet)
        XCTAssertEqual(prompt.components(separatedBy: "\n- B").count - 1, 31, "the found-for beat and thirty others")
        XCTAssertTrue(prompt.contains("A date or year in must-match is established by the title, publisher or published date, not only the frames."))
        XCTAssertTrue(prompt.contains("The subject right with details off is close, not loose."))
        XCTAssertTrue(prompt.contains("Two jobs, fit first."))
        XCTAssertTrue(prompt.contains("a one-line description, a few tags, facets left empty, and at most 8 shots"))
        XCTAssertTrue(prompt.contains("note: what is seen at that moment"))
        XCTAssertLessThan(prompt.range(of: "say how it fits")!.lowerBound, prompt.range(of: "describe it for the Overlay library")!.lowerBound)
    }

    func testAClipTheLibraryAlreadyDescribesIsCheckedForFitOnly() {
        var record = ClipRecord(id: "f", source: .init(root: "/r", relativePath: "f.mp4", byteSize: 1, modified: .distantPast))
        record.media = .init(durationSeconds: 60, width: 1920, height: 1080)
        let layout = ClipRecord.Sheet(layoutVersion: 1, columns: 4, rows: 4, timesSeconds: [1, 2, 3])
        let b = beat("B001")
        let sheet = BeatSheet(beats: [b], script: "")
        let full = FoundCheck.prompt(record: record, media: record.media!, layout: layout, brief: .aviation, beats: [b], sheet: sheet)
        let fit = FoundCheck.prompt(record: record, media: record.media!, layout: layout, brief: .aviation, beats: [b], sheet: sheet, describe: false)
        XCTAssertTrue(full.contains("describe it for the Overlay library") && !full.contains("already describes it"))
        XCTAssertTrue(fit.contains("the Overlay library already describes it, so don't describe it again"))
        XCTAssertFalse(fit.contains("description: one or two sentences"))
        XCTAssertTrue(fit.contains("stock-watermark"), "a stock watermark is still looked for")
        XCTAssertTrue(fit.contains("say how it fits") && fit.contains("B001: narration"))
        XCTAssertLessThan(fit.count, full.count)
    }

    func testFootageThatFitsNoBeatKeepsAFewShots() throws {
        let shots = (0..<12).map { #"{"start_s":\#($0 * 10),"end_s":\#($0 * 10 + 8),"description":"s"}"# }.joined(separator: ",")
        func text(_ fit: String) -> String {
            #"{"tier":"likely","kind":"b-roll","description":"d","tags":[],"facets":{},"issues":[],"shots":[\#(shots)],"#
                + #""beats":[{"beat_id":"B001","fit":"\#(fit)","start_s":1,"end_s":6,"note":"a 747 rolling"}]}"#
        }
        let media = ClipRecord.Media(durationSeconds: 120, width: 1920, height: 1080)
        let loose = try FoundCheck.reply(text("loose"), brief: .aviation, media: media, changes: [], frames: 24, beats: ["B001"])
        XCTAssertEqual(loose.clip.shots.count, FoundCheck.unfitShots)
        let close = try FoundCheck.reply(text("close"), brief: .aviation, media: media, changes: [], frames: 24, beats: ["B001"])
        XCTAssertEqual(close.clip.shots.count, 12)
        XCTAssertEqual(close.matches.first?.note, "a 747 rolling", "the moment note is kept")
    }

    // MARK: A finder that runs out of time

    func fakeCLI(_ name: String) throws -> (URL, URL) {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("findgood-timeout-\(name)-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let script = folder.appendingPathComponent("codex"), mark = folder.appendingPathComponent("tried")
        try "#!/bin/sh\nif [ -f \"$MARK\" ]; then echo '{\"ok\":true}'; else touch \"$MARK\"; exec sleep 30; fi\n"
            .write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        return (script, mark)
    }

    func client(_ script: URL, mark: URL, web: Bool) -> AIClient {
        AIClient(installation: CodexInstallation(cli: .codex, executable: script, environment: ["MARK": mark.path], version: "1", supportsOutputFile: false),
                 options: CodexOptions(), timeout: 1, web: web)
    }

    func testTheFinderIsAskedOnceMoreAfterATimeout() async throws {
        let (script, mark) = try fakeCLI("finder")
        let task = CodexTask(prompt: "p", schema: "{}") { text in try CodexVision.extractJSON(text) as? [String: Any] != nil }
        let finder = client(script, mark: mark, web: true)
        XCTAssertEqual(finder.timeoutRetries, 1)
        let (ok, _) = try await finder.perform(task)
        XCTAssertTrue(ok)
    }

    func testAReaderIsNotAskedAgainAfterATimeout() async throws {
        let (script, mark) = try fakeCLI("reader")
        let task = CodexTask(prompt: "p", schema: "{}") { _ in true }
        let reader = client(script, mark: mark, web: false)
        XCTAssertEqual(reader.timeoutRetries, 0)
        do {
            _ = try await reader.perform(task)
            XCTFail("a reader's timeout is thrown")
        } catch {
            XCTAssertTrue(AIClient.isTimeout(error), "\(error)")
        }
    }
}
