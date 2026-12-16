import XCTest
@testable import CutGoodDownloads
@testable import FindGoodKit
import CutGoodCore

/// Routes, the shared gate (resting, routes put away, rests kept on disk), parking instead of
/// waiting, the hunt's time limit, and stopping child processes for good. Nothing here reaches a
/// real site.
final class RoutesTests: XCTestCase {
    let warehouse = Route(proxy: "socks5h://warehouse:1080", name: "Warehouse")!
    let iPhone = Route(proxy: "socks5h://127.0.0.1:1081", name: "iPhone")!
    var routes: [Route] { [.home, warehouse, iPhone] }

    func scratch(_ name: String) -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("findgood-\(name)-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    func block(_ gate: HostGate, _ key: String) async throws {
        try await gate.enter(key)
        await gate.leave(key, blocked: true)
    }

    // MARK: Routes

    func testRoutesAreNamedAndParsed() {
        XCTAssertEqual(warehouse.name, "Warehouse")
        XCTAssertEqual(warehouse.key("youtube.com"), "youtube.com via Warehouse")
        XCTAssertEqual(Route(argument: "iPhone=socks5h://127.0.0.1:1081"), iPhone)
        XCTAssertEqual(Route(argument: "socks5h://warehouse:1080")?.name, "warehouse", "no name: the host")
        XCTAssertEqual(Route(proxy: "socks5h://warehouse:1080", name: "  ")?.name, "warehouse")
        XCTAssertNil(Route(argument: "Warehouse=warehouse:1080"))
        XCTAssertEqual(warehouse.endpoint, Route.Endpoint(socks: true, socks4: false, host: "warehouse", port: 1080))
        XCTAssertEqual(Route(proxy: "http://user:p%40ss@isp.example.net")?.endpoint?.port, 8080)
        XCTAssertEqual(Route(proxy: "http://user:p%40ss@isp.example.net")?.endpoint?.password, "p@ss")
        XCTAssertNil(Route.home.endpoint)
    }

    func testDirectRequestsGoThroughTheRoutesProxy() {
        XCTAssertTrue(Route.home.session === URLSession.shared, "this Mac goes direct")
        let dictionary = warehouse.session.configuration.connectionProxyDictionary ?? [:]
        XCTAssertEqual(dictionary[kCFNetworkProxiesSOCKSProxy as String] as? String, "warehouse")
        XCTAssertEqual(dictionary[kCFNetworkProxiesSOCKSPort as String] as? Int, 1080)
        XCTAssertTrue(warehouse.session === warehouse.session, "one session per proxy")
        let http = Route.proxyDictionary(Route(proxy: "http://isp.example.net:3128")!.endpoint!)
        XCTAssertEqual(http[kCFNetworkProxiesHTTPSProxy as String] as? String, "isp.example.net")
        XCTAssertEqual(http[kCFNetworkProxiesHTTPSPort as String] as? Int, 3128)
    }

    func testTheSavedListKeepsNamesAndOrderAndReadsTheOldOne() throws {
        let suite = "findgood-routes-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(["socks5h://100.1.2.3:1080"], forKey: "routes")
        XCTAssertEqual(Route.saved(defaults).map(\.name), ["100.1.2.3"], "a list from before names reads as routes named by host")
        Route.save([iPhone, warehouse], defaults)
        XCTAssertEqual(Route.saved(defaults), [iPhone, warehouse])
    }

    func testAKeyBelongsToItsRoute() {
        XCTAssertTrue(Route.home.owns("youtube.com"))
        XCTAssertFalse(Route.home.owns("youtube.com via Warehouse"))
        XCTAssertTrue(warehouse.owns("youtube.com via Warehouse"))
        XCTAssertTrue(warehouse.owns(warehouse.downKey))
        XCTAssertFalse(warehouse.owns("youtube.com via iPhone"))
        XCTAssertFalse(Route.home.owns(warehouse.downKey))
    }

    // MARK: The gate

    func testASiteOnAnyRouteKeepsItsOwnManners() {
        XCTAssertEqual(HostGate.site(ofKey: "youtube.com via Warehouse"), "youtube.com")
        XCTAssertEqual(HostGate.rule("youtube.com via Warehouse").spacing, HostGate.rule("youtube.com").spacing,
                       "a proxy's key once got the default spacing")
        XCTAssertEqual(HostGate.rule("movingimagearchive.com via iPhone").atOnce, 1)
        XCTAssertEqual(HostGate.rest("youtube.com via iPhone", strikes: 1), 1800)
        XCTAssertEqual(HostGate.rest("bbc.co.uk via Warehouse", strikes: 2), 600)
    }

    func testRoutesAreUsedInOrderAndARestingSiteIsNeverWaitedFor() async throws {
        let gate = HostGate()
        var chosen = await gate.route(for: "youtube.com", among: routes)
        XCTAssertEqual(chosen, .home, "this Mac first")
        try await block(gate, "youtube.com")
        chosen = await gate.route(for: "youtube.com", among: routes)
        XCTAssertEqual(chosen, warehouse, "then the routes in the order listed")
        try await block(gate, warehouse.key("youtube.com"))
        chosen = await gate.route(for: "youtube.com", among: routes)
        XCTAssertEqual(chosen, iPhone)
        try await block(gate, iPhone.key("youtube.com"))
        chosen = await gate.route(for: "youtube.com", among: routes)
        XCTAssertNil(chosen, "every route resting: no route, so nothing waits")
        let wakes = await gate.wakes("youtube.com", among: routes)
        let soonest = await gate.restingUntil("youtube.com")
        XCTAssertEqual(wakes, soonest, "the first rest to end")
        let other = await gate.route(for: "bbc.co.uk", among: routes)
        XCTAssertEqual(other, .home, "other sites carry on from this Mac")
        let none = await gate.wakes("bbc.co.uk", among: routes)
        XCTAssertNil(none)

        // A turn at a resting key is refused at once, not waited out.
        let started = Date()
        do {
            try await gate.enter("youtube.com")
            XCTFail("a resting key gives no turn")
        } catch RouteFailure.blocked {}
        XCTAssertLessThan(Date().timeIntervalSince(started), 1)
    }

    func testTheFetcherSaysWhenEveryRouteRests() async throws {
        let gate = HostGate()
        var options = Fetcher.Options()
        options.routes = [warehouse]
        let fetcher = Fetcher(tools: FetchTools.Paths(ytDlp: URL(fileURLWithPath: "/x/yt-dlp"), deno: nil, ffmpeg: nil, pot: nil, plugins: nil), gate: gate, options: options)
        XCTAssertEqual(fetcher.routes, [.home, warehouse])
        let first = try await fetcher.route(forSite: "youtube.com")
        XCTAssertEqual(first, .home)
        try await block(gate, "youtube.com")
        try await block(gate, warehouse.key("youtube.com"))
        do {
            _ = try await fetcher.route(forSite: "youtube.com")
            XCTFail("every route is resting")
        } catch Fetcher.Failure.resting(let site, let until) {
            XCTAssertEqual(site, "youtube.com")
            XCTAssertGreaterThan(until.timeIntervalSinceNow, 1700)
        }
        // A search for it is skipped the same way, before any process starts.
        do {
            _ = try await Hunter.searchYouTube("qantas 747", fetcher: fetcher)
            XCTFail("no search while YouTube rests everywhere")
        } catch Fetcher.Failure.resting {}
    }

    func testARouteThatCantBeReachedIsSkippedBriefly() async throws {
        let gate = HostGate()
        await gate.down(iPhone)
        await gate.down(.home)
        var chosen = await gate.route(for: "bbc.co.uk", among: [.home, iPhone, warehouse])
        XCTAssertEqual(chosen, .home, "this Mac is never put away")
        try await block(gate, "bbc.co.uk")
        chosen = await gate.route(for: "bbc.co.uk", among: [.home, iPhone, warehouse])
        XCTAssertEqual(chosen, warehouse, "the unplugged iPhone is skipped")
        let away = await gate.restingUntil(iPhone.downKey)
        XCTAssertEqual(try XCTUnwrap(away).timeIntervalSinceNow, HostGate.away, accuracy: 5)
        XCTAssertLessThanOrEqual(HostGate.away, 5 * 60, "a few minutes, not hours")
    }

    func testAProxyThatIsntThereIsUnreachable() async {
        // Nothing listens on port 1 here: refused at once, not a site's failure.
        let missing = Route(proxy: "socks5h://127.0.0.1:1", name: "Missing")!
        let reached = await missing.reachable(within: 3)
        XCTAssertFalse(reached)
        let home = await Route.home.reachable()
        XCTAssertTrue(home)
    }

    func testRestsSurviveARelaunchAndAreShared() async throws {
        let file = scratch("rests").appendingPathComponent("rests.json")
        let app = HostGate(saving: file)
        try await block(app, "youtube.com")
        try await block(app, warehouse.key("youtube.com"))
        await app.down(iPhone)

        // FindGood again, after a relaunch: straight to a route that isn't resting.
        let relaunched = HostGate(saving: file)
        let chosen = await relaunched.route(for: "youtube.com", among: [.home, warehouse])
        XCTAssertNil(chosen, "both routes still resting after the relaunch")
        let skipped = await relaunched.route(for: "youtube.com", among: [.home, iPhone])
        XCTAssertNil(skipped, "the iPhone, put away, still skipped")
        let until = await relaunched.restingUntil("youtube.com")
        XCTAssertGreaterThan(try XCTUnwrap(until).timeIntervalSinceNow, 1700)

        // Another FindGood (the command-line worker) saving its own rest keeps this one's.
        let worker = HostGate(saving: file)
        try await block(worker, "bbc.co.uk")
        let saved = HostGate.read(file)
        XCTAssertNotNil(saved["youtube.com"])
        XCTAssertNotNil(saved["bbc.co.uk"])
        XCTAssertEqual(saved["youtube.com"]?.strikes, 1)

        // A gate without a file keeps nothing.
        let memory = HostGate()
        try await block(memory, "vimeo.com")
        XCTAssertNil(HostGate.read(file)["vimeo.com"])
    }

    func testStrikesKeptOnDiskMakeTheNextRestLonger() async throws {
        let file = scratch("strikes").appendingPathComponent("rests.json")
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        // An hour-long rest that ended a minute ago, after two strikes.
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try encoder.encode(["youtube.com": HostGate.Saved(until: Date().addingTimeInterval(-60), strikes: 2)]).write(to: file)
        let gate = HostGate(saving: file)
        let awake = await gate.route(for: "youtube.com", among: [.home])
        XCTAssertEqual(awake, .home)
        try await block(gate, "youtube.com")
        let until = await gate.restingUntil("youtube.com")
        XCTAssertEqual(try XCTUnwrap(until).timeIntervalSinceNow, 2 * 3600, accuracy: 10, "a third strike: two hours")
    }

    // MARK: Parking

    func project(_ candidates: [Candidate]) -> FindProject {
        var project = FindProject(name: "Test")
        project.sheet = BeatSheet(beats: [Beat(id: "B001", line: 1, words: "a", see: "A Qantas 747 at Sydney"),
                                          Beat(id: "B002", line: 2, words: "b", see: "The Mascot terminal")], script: "")
        project.candidates = candidates
        return project
    }

    func candidate(_ url: String, beats: [String] = ["B001"], status: Candidate.Status = .proposed, parked: String? = nil) -> Candidate {
        var candidate = Candidate(url: url, media: .video, beats: beats)
        candidate.status = status
        candidate.parked = parked
        return candidate
    }

    func work(_ book: ProjectBook, gate: HostGate, routes: [Route], events: @escaping @Sendable (FindRun.Event) -> Void) -> FindRun.Work {
        var options = Fetcher.Options()
        options.routes = routes
        let fetcher = Fetcher(tools: FetchTools.Paths(ytDlp: URL(fileURLWithPath: "/nonexistent/yt-dlp"), deno: nil, ffmpeg: nil, pot: nil, plugins: nil), gate: gate, options: options)
        let reader = AIClient(installation: CodexInstallation(executable: URL(fileURLWithPath: "/nonexistent/codex"), environment: [:], version: nil,
                                                              supportsOutputFile: false), options: CodexOptions())
        return FindRun.Work(run: FindRun(library: Library(root: scratch("library"))), book: book, fetcher: fetcher, reader: AIPool(primary: reader, fallback: nil),
                            brief: .aviation, blocks: SourceBook(.builtIn), locale: nil, onDrive: [:], events: events, fetchLimit: Limiter(4), checkLimit: Limiter(3),
                            siteLimits: SiteLimits(), tally: HuntTally())
    }

    func testACreatorsVideoKnownFromTheListingIsLeftOnTheWebWithoutARequest() async throws {
        var creator = candidate("https://www.youtube.com/watch?v=Er8dOor4wCM")
        creator.tier = .creator
        creator.channelId = "UCspotter"
        creator.tierReason = "Reads like a creator's video (\"trip report\"): YSSY Spotting"
        // Saved before 2026-10-12 as a creator only for being unknown: judged by its picture now, so it is fetched.
        var unknown = candidate("https://www.youtube.com/watch?v=Xr8dOor4wCM")
        unknown.tier = .creator
        unknown.tierReason = "Unknown YouTube channel: Airline Ads 2004"
        let book = ProjectBook(project([creator, unknown]), store: FindProjects(library: Library(root: scratch("creator"))), events: { _ in })
        let work = work(book, gate: HostGate(), routes: []) { _ in }
        try await work.process([creator.id, unknown.id])
        let left = await book.project.candidate(creator.id)
        XCTAssertEqual(left?.status, .skipped)
        XCTAssertEqual(left?.problem, "Left on the web: creators aren't a source (Reads like a creator's video (\"trip report\"): YSSY Spotting).")
        let tried = await book.project.candidate(unknown.id)
        XCTAssertNotEqual(tried?.status, .skipped, "an unknown uploader is fetched (here it fails only for want of yt-dlp)")
        // Proposed again later: still never fetched, whatever its beat has.
        try await work.process([creator.id])
        let again = await book.project.candidate(creator.id)
        XCTAssertEqual(again?.status, .skipped)
    }

    func testAClipForASiteRestingEverywhereIsParkedNotWaitedFor() async throws {
        let gate = HostGate()
        try await block(gate, "youtube.com")
        try await block(gate, warehouse.key("youtube.com"))
        let youtube = candidate("https://www.youtube.com/watch?v=Er8dOor4wCM")
        let book = ProjectBook(project([youtube]), store: FindProjects(library: Library(root: scratch("park"))), events: { _ in })
        let seen = Events()
        let work = work(book, gate: gate, routes: [warehouse]) { event in seen.add(event) }
        let started = Date()
        try await work.process([youtube.id])
        XCTAssertLessThan(Date().timeIntervalSince(started), 2, "parked at once, no fetch slot held, nothing waited out")
        let current = await book.project
        let parked = try XCTUnwrap(current.candidate(youtube.id))
        XCTAssertEqual(parked.status, .proposed, "still to be fetched")
        XCTAssertEqual(parked.parked, "youtube.com")
        XCTAssertTrue(parked.problem?.hasPrefix("Fetched later: YouTube is resting on every route until") == true, parked.problem ?? "")
        XCTAssertTrue(seen.all.contains { if case .parked("youtube.com", _) = $0 { return true }; return false })
        let tally = await work.tally.resting
        XCTAssertEqual(tally, ["youtube.com": 0])

        // Not ready while YouTube rests; a fetched one waiting for its check always is.
        var project = await book.project
        project.candidates.append(candidate("https://vimeo.com/1", status: .fetched, parked: "vimeo.com"))
        let ready = await FindRun.parkedReady(project, only: nil, gate: gate, routes: [.home, warehouse])
        XCTAssertEqual(ready, [Candidate.key("https://vimeo.com/1")])
        // Once a route wakes (a new list with the iPhone in it), it's ready.
        let woke = await FindRun.parkedReady(project, only: nil, gate: gate, routes: [.home, warehouse, iPhone])
        XCTAssertEqual(Set(woke), [youtube.id, Candidate.key("https://vimeo.com/1")])
    }

    func testTheTimeLimitParksWhatsLeft() async throws {
        let left = [candidate("https://vimeo.com/1"), candidate("https://vimeo.com/2", status: .fetched),
                    candidate("https://vimeo.com/3", status: .checked), candidate("https://youtu.be/Er8dOor4wCM", parked: "youtube.com"),
                    candidate("https://vimeo.com/4", beats: ["B002"])]
        let book = ProjectBook(project(left), store: FindProjects(library: Library(root: scratch("deadline"))), events: { _ in })
        let count = await book.parkAll(only: ["B001"], why: "Fetched later: the hunt reached its time limit first.")
        XCTAssertEqual(count, 3, "the proposed, the fetched and the one already parked; not the checked, nor another beat's")
        let project = await book.project
        XCTAssertEqual(project.candidate(Candidate.key("https://vimeo.com/2"))?.parked, "vimeo.com")
        XCTAssertEqual(project.candidate(Candidate.key("https://youtu.be/Er8dOor4wCM"))?.problem, nil, "one parked before keeps its reason")
        XCTAssertNil(project.candidate(Candidate.key("https://vimeo.com/4"))?.parked)
        XCTAssertEqual(FindRun.parked(in: project, only: ["B001"]).count, 3)
        XCTAssertEqual(FindRun.parked(in: project).count, 3)
    }

    func testABeatItsParkedClipsWouldCoverIsntSearchedAgain() {
        let three = (1...3).map { candidate("https://youtu.be/AAAAAAAAAA\($0)", parked: "youtube.com") }
        let all = project(three)
        XCTAssertTrue(FindRun.parkedWouldCover(all.sheet!.beats[0], in: all))
        let one = project([three[0]])
        XCTAssertFalse(FindRun.parkedWouldCover(one.sheet!.beats[0], in: one), "one waiting clip of three wanted: still searched")
    }

    func testTheOutcomeSaysWhatWasLeftInPlainWords() {
        var outcome = FindRun.Outcome()
        XCTAssertNil(outcome.note, "nothing left, nothing said")
        outcome.resting = ["youtube.com": 4]
        outcome.parked = ["youtube.com": 6]
        XCTAssertEqual(outcome.note, "YouTube was resting on every route, so its searches were skipped. 6 clips will be fetched later.")
        outcome.resting = ["youtube.com": 0, MovingImageArchive.site: 0]
        outcome.parked = ["youtube.com": 1]
        XCTAssertEqual(outcome.note, "The Moving Image Archive and YouTube were resting on every route. 1 clip will be fetched later.")
        outcome = FindRun.Outcome()
        outcome.deadline = true
        outcome.limit = 3 * 3600
        outcome.parked = ["vimeo.com": 2]
        XCTAssertEqual(outcome.note, "The hunt reached its 3-hour limit and finished with what it had. 2 clips will be fetched later.")
        XCTAssertLessThanOrEqual(outcome.note!.count, 300, "Good Junk keeps 300 characters of a note")
    }

    func testTheTimeLimitStopsTheWork() async throws {
        let stopped = Events()
        let started = Date()
        let finished = try await FindRun.within(0.3) {
            do { try await Task.sleep(for: .seconds(30)) } catch { stopped.add(.note("stopped")); throw error }
        }
        XCTAssertFalse(finished)
        XCTAssertLessThan(Date().timeIntervalSince(started), 3)
        XCTAssertEqual(stopped.all.count, 1, "the work was cancelled, not left running")
        let quick = try await FindRun.within(30) {}
        XCTAssertTrue(quick)
    }

    // MARK: Held hunts

    func testAHeldHuntIsKeptAcrossALaunchAndSaysWhatItWaitsFor() async throws {
        let folder = scratch("worker")
        let hunt = GJHunt(id: "hunt_1", production_id: "prod_1", segment_id: "seg_1", segment_version: 2, kind: "full", beat_count: 2, status: "running",
                          worker_name: "Studio", progress: nil, error: nil, created_at: "", updated_at: "", finished_at: nil, results: 0)
        let client = GoodJunkClient { "token" }
        let worker = GoodJunkWorker(client: client, libraries: .init(overlay: Library(root: folder)), stateURL: folder.appendingPathComponent("worker.json"))
        await worker.hold(.init(hunt: hunt, name: "Qantas · 747", projectId: "prod-1-seg-1", beats: ["B001", "B002"], since: Date(), sent: 5))
        await worker.hold(.init(hunt: hunt, name: "Qantas · 747", projectId: "prod-1-seg-1", beats: ["B001", "B002"], since: Date(), sent: 7))
        let again = GoodJunkWorker(client: client, libraries: .init(overlay: Library(root: folder)), stateURL: folder.appendingPathComponent("worker.json"))
        let held = await again.held
        XCTAssertEqual(held.map(\.hunt.id), ["hunt_1"], "one entry per hunt")
        XCTAssertEqual(held.first?.sent, 7)
        let waiting = [candidate("https://youtu.be/AAAAAAAAAA1", parked: "youtube.com"), candidate("https://youtu.be/AAAAAAAAAA2", parked: "youtube.com")]
        XCTAssertEqual(GoodJunkWorker.waitingNote(waiting, resting: ["youtube.com"]), "2 clips wait for YouTube, resting on every route; this hunt stays open for them.")
        XCTAssertEqual(GoodJunkWorker.hours(8 * 3600), "8 hours")
    }

    // MARK: Stopping child processes

    func run(_ script: String, timeout: TimeInterval) async throws -> AIClient.Ran {
        let folder = scratch("child")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let input = folder.appendingPathComponent("in")
        FileManager.default.createFile(atPath: input.path, contents: nil)
        return try await AIClient.run(URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", script], environment: ["PATH": "/usr/bin:/bin"],
                                      input: input, directory: folder, timeout: timeout)
    }

    func testAChildThatIgnoresTheStopIsKilledWithWhatItStarted() async throws {
        ChildProcess.grace = 0.5
        defer { ChildProcess.grace = 5 }
        let pidFile = scratch("grandchild")
        let started = Date()
        // Both the shell and the sleep it starts ignore SIGTERM, like a stuck yt-dlp and its ffmpeg.
        let ran = try await run("trap '' TERM; sleep 60 & echo $! > \(pidFile.path); wait", timeout: 0.5)
        XCTAssertLessThan(Date().timeIntervalSince(started), 5, "killed after the grace, not left running")
        XCTAssertTrue(ran.timedOut)
        XCTAssertEqual(ran.status, 128 + SIGKILL)
        XCTAssertTrue(ran.stderr.contains("timed out after 0 s"))
        let grandchild = try XCTUnwrap(Int32(String(contentsOf: pidFile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)))
        var gone = false
        for _ in 0..<40 where !gone {
            gone = kill(grandchild, 0) != 0
            if !gone { try await Task.sleep(for: .milliseconds(100)) }
        }
        XCTAssertTrue(gone, "the child it started went too")
    }

    func testAChildThatListensStopsAtOnceAndCancellingStopsIt() async throws {
        ChildProcess.grace = 5
        var started = Date()
        let ran = try await run("sleep 60", timeout: 0.3)
        XCTAssertLessThan(Date().timeIntervalSince(started), 3, "SIGTERM is enough for a child that listens")
        XCTAssertEqual(ran.status, 128 + SIGTERM)

        started = Date()
        let task = Task { try await run("trap '' TERM; sleep 60", timeout: 600) }
        try await Task.sleep(for: .milliseconds(300))
        ChildProcess.grace = 0.5
        defer { ChildProcess.grace = 5 }
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("cancelled")
        } catch is CancellationError {}
        XCTAssertLessThan(Date().timeIntervalSince(started), 4)

        let fine = try await run("echo hello; echo there >&2; exit 3", timeout: 10)
        XCTAssertEqual(fine.status, 3)
        XCTAssertEqual(fine.stdout, "hello\n")
        XCTAssertEqual(fine.stderr, "there\n")
        XCTAssertFalse(fine.timedOut)
    }
}

/// Events seen, from any thread.
final class Events: @unchecked Sendable {
    private let lock = NSLock()
    private var seen: [FindRun.Event] = []
    func add(_ event: FindRun.Event) { lock.lock(); seen.append(event); lock.unlock() }
    var all: [FindRun.Event] { lock.lock(); defer { lock.unlock() }; return seen }
}
