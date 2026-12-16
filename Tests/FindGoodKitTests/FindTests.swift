import XCTest
@testable import FindGoodKit
import CutGoodCore

final class FindTests: XCTestCase {
    func testOneVideoOneKey() {
        let ids = ["https://www.youtube.com/watch?v=Er8dOor4wCM&t=42s", "https://youtu.be/Er8dOor4wCM?si=abc", "https://m.youtube.com/shorts/Er8dOor4wCM",
                   "https://www.youtube-nocookie.com/embed/Er8dOor4wCM"]
        XCTAssertEqual(Set(ids.map(Candidate.key)), ["youtube:Er8dOor4wCM"])
        XCTAssertNil(Candidate.youTubeId("https://www.youtube.com/watch?v=short"))
        XCTAssertEqual(Candidate.key("https://www.bbc.co.uk/news/av/12345/?utm_source=x&fbclid=y#player"), "https://bbc.co.uk/news/av/12345")
        XCTAssertEqual(Candidate.key("http://archive.org/details/film?start=10"), "https://archive.org/details/film?start=10")
    }

    func testSitesAreNamedOnce() {
        XCTAssertEqual(HostGate.site("https://youtu.be/x"), "youtube.com")
        XCTAssertEqual(HostGate.site("https://rr3---sn.googlevideo.com/videoplayback"), "youtube.com")
        XCTAssertEqual(HostGate.site("https://www.bbc.co.uk/news"), "bbc.co.uk")
        XCTAssertEqual(HostGate.site("https://edition.cnn.com/videos"), "cnn.com")
        XCTAssertEqual(HostGate.rule("youtube.com").atOnce, 2)
    }

    func testARestingSiteWaitsAndOthersDont() async throws {
        let gate = HostGate()
        try await gate.enter("example.com")
        await gate.leave("example.com", blocked: true)
        let until = await gate.restingUntil("example.com")
        XCTAssertNotNil(until)
        XCTAssertGreaterThan(until!.timeIntervalSinceNow, 250, "a first strike rests the site about five minutes")
        let other = await gate.restingUntil("other.org")
        XCTAssertNil(other)
        let started = Date()
        try await gate.enter("other.org")
        XCTAssertLessThan(Date().timeIntervalSince(started), 1, "another site isn't held up")
    }

    func testArticlesGiveTheirOwnVideoNotLinks() {
        let html = """
        <meta property="og:title" content="Rare clip of JRD on the pink slip that shook Air India">
        <a href="https://www.youtube.com/watch?v=AAAAAAAAAAA">More videos</a>
        <iframe src="https://www.youtube.com/embed/BBBBBBBBBBB?rel=0"></iframe>
        <blockquote class="twitter-tweet"><p>JRD speaks</p><a href="https://twitter.com/someone/status/1756388565800345767?ref_src=twsrc">Feb 10</a></blockquote>
        <video src="/media/jrd.mp4"></video>
        """
        let found = Fetcher.embeds(in: html, base: "https://news.example.com/story/1")
        XCTAssertEqual(found.first, "https://news.example.com/media/jrd.mp4")
        XCTAssertTrue(found.contains("https://www.youtube.com/watch?v=BBBBBBBBBBB"))
        XCTAssertTrue(found.contains("https://twitter.com/someone/status/1756388565800345767"))
        XCTAssertFalse(found.contains { $0.contains("AAAAAAAAAAA") }, "a plain link to another video is not the story's video")
        XCTAssertTrue(Fetcher.isOwnPlayer("https://twitter.com/someone/status/1756388565800345767", html: html))
        XCTAssertFalse(Fetcher.isOwnPlayer("https://www.youtube.com/watch?v=BBBBBBBBBBB", html: html))
    }

    func testTitlesMustAgree() {
        let page = "The sacking was unpleasant: rare clip of JRD Tata on the pink slip that shook Air India"
        XCTAssertTrue(Fetcher.titlesAgree("JRD Tata on being sacked from Air India", page))
        XCTAssertFalse(Fetcher.titlesAgree("Big Shifts In Tourism Industry Post Covid. Madhavan Menon, Exec Chairman, Thomas Cook", page))
    }

    func testFileNamesAreSafeAndShort() {
        let name = Fetcher.filename(publisher: "BBC News", title: "Air India: the 1978 sacking / JRD's reply?", id: "youtube:Er8dOor4wCM")
        XCTAssertEqual(name, "BBC News - Air India the 1978 sacking JRD's reply [Er8dOor4wCM]")
        XCTAssertLessThan(Fetcher.filename(publisher: String(repeating: "a", count: 90), title: String(repeating: "b", count: 300), id: "https://x.org/1").count, 160)
    }

    func testBlockedAnswersAreSeen() {
        XCTAssertTrue(Fetcher.looksBlocked("ERROR: [youtube] abc: Sign in to confirm you’re not a bot."))
        XCTAssertTrue(Fetcher.looksBlocked("ERROR: HTTP Error 429: Too Many Requests"))
        XCTAssertFalse(Fetcher.looksBlocked("ERROR: Unsupported URL: https://example.com"))
        XCTAssertEqual(Fetcher.reason("[generic] x\nERROR: Unsupported URL: https://a.b"), "Unsupported URL: https://a.b")
    }

    // MARK: Beats

    let script = """
    # Segment 1

    JRD Tata had a fairly unusual upbringing. He was born in Paris in 1904.

    *drum roll*

    His father, R.D. Tata, was a partner in Tata Sons.
    """

    func testBeatsAreAnchoredToTheirLines() throws {
        let reply = """
        ```json
        {"beats":[
          {"line":7,"words":"His father, R.D. Tata, was a partner in Tata Sons.","see":"R.D. Tata portrait","match":["R.D. Tata"],"people":["rd-tata"],"want":"still","queries":["R.D. Tata"],"skip":false},
          {"line":1,"words":"JRD Tata had a fairly unusual upbringing.","see":"Young JRD","match":[],"people":["jrd-tata","nobody"],"want":"either","queries":[],"skip":false},
          {"line":3,"words":"","see":"nothing","match":[],"people":[],"want":"video","queries":[],"skip":false}
        ],"people":[{"id":"jrd-tata","name":"JRD Tata","aliases":["JRD"],"role":"Founder"},{"id":"RD Tata","name":"R.D. Tata","aliases":[],"role":"Father"}],
        "languages":["English","Hindi"]}
        ```
        """
        let part = BeatBreaker.Part(first: 1, last: 7)
        let parsed = try BeatBreaker.parse(reply, script: script, part: part)
        XCTAssertEqual(parsed.beats.count, 2, "a beat without words is dropped")
        XCTAssertEqual(parsed.beats.map(\.line), [7, 3], "the line where the words are, not where the model said")
        let sheet = BeatBreaker.join([parsed], script: script, model: "test")
        XCTAssertEqual(sheet.beats.map(\.id), ["B001", "B002"])
        XCTAssertEqual(sheet.beats.map(\.line), [3, 7], "in script order")
        XCTAssertEqual(sheet.beats[0].people, ["jrd-tata"], "people not on the list are dropped")
        XCTAssertEqual(sheet.people.map(\.id), ["jrd-tata", "rd-tata"])
        XCTAssertEqual(sheet.languages, ["Hindi"])
        XCTAssertEqual(sheet.script, BeatSheet.fingerprint(script))
    }

    func testLongScriptsGoInParts() {
        let paragraph = Array(repeating: "word", count: 300).joined(separator: " ")
        let long = Array(repeating: paragraph, count: 5).joined(separator: "\n\n")
        let parts = BeatBreaker.parts(long)
        XCTAssertEqual(parts.count, 2, "split at the first paragraph gap past 700 words")
        XCTAssertEqual(parts.first?.first, 1)
        XCTAssertEqual(parts.last?.last, 9)
        XCTAssertEqual(BeatBreaker.parts(script).count, 1)
    }

    // MARK: Coverage

    func testCoverageCountsCheckedFitsOnly() {
        var project = FindProject(name: "Test")
        project.sheet = BeatSheet(beats: [Beat(id: "B001", line: 1, words: "a b c", see: "x", want: .video),
                                          Beat(id: "B002", line: 2, words: "d e f", see: "y", want: .still),
                                          Beat(id: "B003", line: 3, words: "g", see: "z", skip: true)], script: "")
        func candidate(_ url: String, _ media: Candidate.Media = .video, fit: Candidate.Fit, beat: String = "B001", status: Candidate.Status = .checked) -> Candidate {
            var c = Candidate(url: url, media: media, beats: [beat])
            c.status = status
            c.matches = [.init(beat: beat, fit: fit, start: 1, end: 5)]
            return c
        }
        project.candidates = [candidate("https://a.com/1", fit: .exact), candidate("https://a.com/2", fit: .close), candidate("https://a.com/3", fit: .loose),
                              candidate("https://a.com/4", fit: .exact, status: .fetched), candidate("https://a.com/5.jpg", .still, fit: .exact, beat: "B002")]
        var rejected = candidate("https://a.com/6", fit: .exact)
        rejected.decision = .reject
        project.candidates.append(rejected)
        let first = project.coverage(project.sheet!.beats[0])
        XCTAssertEqual(first.videos, 2, "exact and close count; loose, unchecked and rejected don't")
        XCTAssertFalse(first.met)
        XCTAssertEqual(project.options(for: "B001").map(\.match.fit), [.exact, .close], "best fit first")
        XCTAssertFalse(project.coverage(project.sheet!.beats[1]).met, "a still beat wants two stills")
        XCTAssertEqual(project.gaps.map(\.id), ["B001", "B002"], "a beat with nothing to find is never short")
        project.target = CoverageTarget(videos: 2, stills: 1)
        XCTAssertEqual(project.gaps.map(\.id), [])
    }

    func testOldProjectsStillOpen() throws {
        let old = """
        {"schema":"findgood.project.v1","id":"x","name":"X","created":"2026-09-28T00:00:00Z","updated":"2026-09-28T00:00:00Z","script":"s","prompt":"p","runs":[]}
        """
        let project = try FileIO.decoder.decode(FindProject.self, from: Data(old.utf8))
        XCTAssertNil(project.sheet)
        XCTAssertEqual(project.candidates, [])
        XCTAssertEqual(project.target, CoverageTarget())
    }

    // MARK: Replies

    func testProposalsMustNameTheirBeats() throws {
        let reply = """
        {"proposals":[
          {"url":"https://www.youtube.com/watch?v=Er8dOor4wCM","media":"video","beats":["b001","B009"],"title":"T","publisher":"P","source_kind":"Official","why":"w"},
          {"url":"not a url","media":"video","beats":["B001"],"title":"","publisher":"","source_kind":"","why":""},
          {"url":"https://x.org/a.jpg","media":"still","beats":["B999"],"title":"","publisher":"","source_kind":"","why":""}
        ],"searched":["a","a","b"]}
        """
        let parsed = try Hunter.parse(reply, beats: ["B001", "B002"])
        XCTAssertEqual(parsed.proposals.count, 1)
        XCTAssertEqual(parsed.proposals[0].beats, ["B001"])
        XCTAssertEqual(parsed.proposals[0].sourceKind, "official")
        XCTAssertNil(parsed.proposals[0].tier, "no tier given: FindGood judges it anyway")
        XCTAssertEqual(parsed.searched, ["a", "b"])
    }

    func testMomentsStayInsideTheVideo() throws {
        let reply = """
        {"beats":[{"beat_id":"b001","fit":"exact","start_s":50,"end_s":80,"note":"n"},{"beat_id":"B002","fit":"close","start_s":10,"end_s":10.2,"note":""},
                  {"beat_id":"B003","fit":"none","start_s":0,"end_s":0,"note":"no"},{"beat_id":"B004","fit":"great","start_s":1,"end_s":2,"note":""}]}
        """
        let matches = try FoundCheck.matches(reply, beats: ["B001", "B002", "B003", "B004"], duration: 60)
        XCTAssertEqual(matches.count, 3)
        XCTAssertEqual(matches[0].start, 50)
        XCTAssertEqual(matches[0].end, 60, "clamped to the video")
        XCTAssertEqual(matches[1].start, 8, "a moment too short to use is widened")
        XCTAssertEqual(matches[1].end, 14)
        XCTAssertNil(matches[2].start, "no fit, no moment")
    }

    func testOwnFootageLooksForWhatMustMatch() {
        func record(_ id: String, _ description: String, airline: String) -> ClipRecord {
            var record = ClipRecord(id: id, source: .init(root: "/r", relativePath: "\(id).MOV", byteSize: 1, modified: .distantPast))
            record.classification = .init(tier: .definitely, kind: .bRoll, confidence: 1, description: description, tags: [], facets: ["airlines": [airline]],
                                          quality: 4, shot: .init(type: "wide", motion: "static", creatorInFrame: false), reason: "", model: "m", effort: nil,
                                          briefId: "b", at: Date())
            record.library = .init(relativePath: "\(id).MOV", copiedAt: Date())
            return record
        }
        let records = [record("a", "Air India Boeing 777 taking off at Delhi", airline: "Air India"),
                       record("b", "Qantas Boeing 777 taking off", airline: "Qantas"),
                       record("c", "Air India lounge at Delhi", airline: "Air India")]
        let catalog = SearchCatalog(records: records, brief: .aviation)
        let beat = Beat(id: "B001", line: 1, words: "", see: "An Air India widebody taking off", match: ["Air India", "Boeing 777"])
        let hits = FindRun.ownFootage(for: beat, sheet: BeatSheet(beats: [beat], script: ""), catalog: catalog, records: records)
        XCTAssertEqual(hits.map(\.record.id), ["a", "c"], "the one that matches most first; another airline's 777 isn't offered")
    }

    // MARK: Review fixes and choices

    func testAIChoicesFromTheCommandLine() {
        XCTAssertEqual(AIChoice(argument: "claude:claude-opus-5-5:high"), AIChoice(.claudeCode, "claude-opus-5-5", .high))
        XCTAssertEqual(AIChoice(argument: "codex:gpt-6-sol"), AIChoice(.codex, "gpt-6-sol", .medium))
        XCTAssertEqual(AIChoice(argument: "claude-sonnet-5"), AIChoice(.claudeCode, "claude-sonnet-5", .medium))
        XCTAssertEqual(AIChoice.finder.fallback.cli, .claudeCode, "the other subscription takes over")
        let claude = AIChoice.models(.claudeCode, listed: [CLIModel(id: "opus", name: "Opus", efforts: []), CLIModel(id: "mythos", name: "Mythos", efforts: [])])
        XCTAssertEqual(claude.map(\.id), ["claude-opus-5-5", "claude-fable-5-1", "claude-sonnet-5-5", "claude-sonnet-5", "claude-haiku-4-5-20251001", "mythos"],
                       "named models first; an alias only for a family not already named")
    }

    func testOneWorkerPerVideo() async {
        var project = FindProject(name: "Test")
        project.sheet = BeatSheet(beats: [Beat(id: "B001", line: 1, words: "a", see: "x"), Beat(id: "B002", line: 2, words: "b", see: "y")], script: "")
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("findgood-book-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let book = ProjectBook(project, store: FindProjects(library: Library(root: root)), events: { _ in })
        let url = "https://www.youtube.com/watch?v=Er8dOor4wCM"
        func proposal(_ link: String, _ beat: String) -> Hunter.Proposal {
            Hunter.Proposal(url: link, media: .video, beats: [beat], title: nil, publisher: nil, channel: nil, published: nil, sourceKind: nil, why: nil)
        }
        let ids = await book.propose([proposal(url, "B001"), proposal("https://youtu.be/Er8dOor4wCM", "B002")])
        XCTAssertEqual(ids, ["youtube:Er8dOor4wCM"], "the same video twice in one reply is one candidate")
        let first = await book.claim(ids[0])
        let second = await book.claim(ids[0])
        XCTAssertTrue(first)
        XCTAssertFalse(second, "a second worker doesn't fetch it again")
        var beats = await book.project.candidates[0].beats
        XCTAssertEqual(beats, ["B001", "B002"])
        // Another hunt adds a beat while it's in hand: no new work now, a second pass after.
        let later = await book.propose([proposal(url, "B003")])
        XCTAssertEqual(later, [])
        let again = await book.finish(ids[0])
        XCTAssertTrue(again)
        let done = await book.finish(ids[0])
        XCTAssertFalse(done)
        let free = await book.claim(ids[0])
        XCTAssertTrue(free, "released after its last pass")
        beats = await book.project.candidates[0].beats
        XCTAssertEqual(beats, ["B001", "B002", "B003"])
    }

    func testBreakingAgainMovesCandidatesToTheirBeats() {
        var project = FindProject(name: "Test")
        project.sheet = BeatSheet(beats: [Beat(id: "B001", line: 1, words: "Old opening.", see: "x", skip: true),
                                          Beat(id: "B002", line: 2, words: "JRD learns to fly.", see: "y", want: .still)], script: "")
        var candidate = Candidate(url: "https://a.org/1", media: .video, beats: ["B002"])
        candidate.matches = [.init(beat: "B002", fit: .exact)]
        project.candidates = [candidate]
        let sheet = BeatSheet(beats: [Beat(id: "B001", line: 1, words: "A new first line.", see: "n"),
                                      Beat(id: "B002", line: 2, words: "Old opening.", see: "x2"),
                                      Beat(id: "B003", line: 3, words: "JRD learns to fly!", see: "y2")], script: "")
        FindRun.apply(sheet, to: &project)
        XCTAssertEqual(project.candidates[0].beats, ["B003"], "the candidate follows its words to their new id")
        XCTAssertEqual(project.candidates[0].matches.map(\.beat), ["B003"])
        XCTAssertEqual(project.sheet?.beats.map(\.skip), [false, true, false], "choices carry over by words")
        XCTAssertEqual(project.sheet?.beats[2].want, .still)
    }

    // MARK: Routes

    func testProxiesBecomeRoutes() {
        let route = Route(proxy: " socks5h://100.101.102.103:1080 ")
        XCTAssertEqual(route?.name, "100.101.102.103")
        XCTAssertEqual(route?.key("youtube.com"), "youtube.com via 100.101.102.103")
        XCTAssertEqual(Route.home.key("youtube.com"), "youtube.com", "this Mac keeps the plain site name")
        XCTAssertNotNil(Route(proxy: "http://user:pass@isp.example.net:8080"))
        XCTAssertNil(Route(proxy: "100.1.2.3:1080"), "a proxy needs its scheme")
        XCTAssertNil(Route(proxy: "ftp://x.org"))
    }

    func testARestingRouteHandsOverToTheNext() async throws {
        let gate = HostGate()
        let second = Route(proxy: "socks5h://10.0.0.2:1080")!
        let routes = [Route.home, second]
        var chosen = await gate.route(for: "youtube.com", among: routes)
        XCTAssertEqual(chosen, .home, "this Mac first")
        try await gate.enter("youtube.com")
        await gate.leave("youtube.com", blocked: true)
        chosen = await gate.route(for: "youtube.com", among: routes)
        XCTAssertEqual(chosen, second, "YouTube rests this Mac; the next route takes over")
        let other = await gate.route(for: "bbc.co.uk", among: routes)
        XCTAssertEqual(other, .home, "other sites stay on this Mac")
        try await gate.enter(second.key("youtube.com"))
        await gate.leave(second.key("youtube.com"), blocked: true)
        chosen = await gate.route(for: "youtube.com", among: routes)
        XCTAssertNil(chosen, "all resting: none, so the caller moves on rather than waiting")
        XCTAssertEqual(HostGate.rest("youtube.com", strikes: 1), 1800, "YouTube's bot wall rests half an hour, then longer")
        XCTAssertEqual(HostGate.rest("youtube.com via x", strikes: 5), 6 * 3600)
        XCTAssertEqual(HostGate.rest("bbc.co.uk", strikes: 1), 300)
    }

    func testYtDlpGetsTheRouteAndTheTokenHelper() throws {
        let tools = FetchTools.Paths(ytDlp: URL(fileURLWithPath: "/x/yt-dlp"), deno: nil, ffmpeg: nil,
                                     pot: URL(fileURLWithPath: "/x/bgutil-pot"), plugins: URL(fileURLWithPath: "/x/plugins"))
        let fetcher = Fetcher(tools: tools, gate: HostGate())
        let arguments = try fetcher.ytDlp(["-J"], url: "https://youtu.be/Er8dOor4wCM", route: Route(proxy: "socks5h://10.0.0.2:1080")!)
        XCTAssertEqual(arguments.suffix(2), ["--", "https://youtu.be/Er8dOor4wCM"])
        XCTAssertTrue(arguments.joined(separator: " ").contains("--proxy socks5h://10.0.0.2:1080"))
        XCTAssertTrue(arguments.joined(separator: " ").contains("--plugin-dirs /x/plugins --extractor-args youtubepot-bgutilcli:cli_path=/x/bgutil-pot"))
        XCTAssertTrue(try fetcher.ytDlp([], url: "https://youtu.be/Er8dOor4wCM").contains(""), "this Mac explicitly clears inherited proxies")
    }
}
