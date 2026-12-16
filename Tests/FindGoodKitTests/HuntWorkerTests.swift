import XCTest
@testable import CutGoodDownloads
@testable import FindGoodKit
import CutGoodCore

/// The hunt worker's robustness (docs/HUNT_WORKER.md): carrying on with a hunt after a relaunch, the
/// held lane beside the hunt, truthful wait notes, Gather's reading of the notes and timings, and how
/// much runs at once (download places, the search lane, counted run locks). Nothing reaches a real site.
final class HuntWorkerTests: XCTestCase {
    func scratch(_ name: String) -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("findgood-\(name)-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    func hunt(_ id: String = "hunt_1", claims: Int? = nil, first: String? = nil, claimed: String? = nil) -> GJHunt {
        var hunt = GJHunt(id: id, production_id: "prod_1", segment_id: "seg_1", segment_version: 1, kind: "full", beat_count: 3, status: "claimed",
                          worker_name: "Studio", progress: nil, error: nil, created_at: "", updated_at: "", finished_at: nil, results: 0)
        hunt.claims = claims; hunt.first_claimed_at = first; hunt.claimed_at = claimed
        return hunt
    }

    func current(_ id: String = "hunt_1", posted: [String] = [], own: [String: Int] = [:], ownDone: Bool = false) -> GoodJunkWorker.Current {
        GoodJunkWorker.Current(huntId: id, productionId: "prod_1", segmentId: "seg_1", projectId: "prod-1-seg-1", name: "Qantas · 747",
                               since: Date(timeIntervalSince1970: 1_000), posted: posted, ownPosted: own, ownDone: ownDone)
    }

    // MARK: Carrying on after a relaunch

    func testTheHuntBeingWorkedIsReadBackAtLaunch() throws {
        let folder = scratch("current")
        let state = folder.appendingPathComponent("worker.json")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(current(posted: ["B001/clip_a"], ownDone: true)).write(to: GoodJunkWorker.currentURL(state))
        XCTAssertEqual(GoodJunkWorker.currentURL(state).lastPathComponent, "goodjunk-current.json")
        XCTAssertEqual(GoodJunkWorker.readCurrent(GoodJunkWorker.currentURL(state)), current(posted: ["B001/clip_a"], ownDone: true))
        XCTAssertNil(GoodJunkWorker.readCurrent(folder.appendingPathComponent("none.json")))
    }

    func testAResumedHuntNeverPicksOwnBrollAgainNorSendsAnOptionTwice() {
        // Good Junk couldn't be asked: what this Mac saved is enough.
        let saved = current(posted: ["B001/clip_a", "B002/clip_b"], own: ["B001": 2], ownDone: true)
        let alone = GoodJunkWorker.resuming(saved, hunt: hunt(), fromGoodJunk: nil)
        XCTAssertTrue(alone.resumed)
        XCTAssertTrue(alone.ownDone)
        XCTAssertEqual(alone.posted, ["B001/clip_a", "B002/clip_b"])
        XCTAssertEqual(alone.ownPosted, ["B001": 2])
        XCTAssertEqual(alone.sent, ["B001": 3, "B002": 1])

        // Both: the union, each option counted once.
        var goodJunk = GoodJunkWorker.Resume()
        goodJunk.resumed = true; goodJunk.ownDone = true
        goodJunk.posted = ["B001/clip_a", "B003/clip_c"]
        goodJunk.ownPosted = ["B001": 2]
        goodJunk.sent = ["B001": 3, "B003": 1]
        let both = GoodJunkWorker.resuming(saved, hunt: hunt(), fromGoodJunk: goodJunk)
        XCTAssertEqual(both.posted, ["B001/clip_a", "B002/clip_b", "B003/clip_c"])
        XCTAssertEqual(both.sent, ["B001": 3, "B002": 1, "B003": 1])

        // Own B-roll done with but nothing sent (there was none): still not asked again.
        let none = GoodJunkWorker.resuming(current(ownDone: true), hunt: hunt(), fromGoodJunk: nil)
        XCTAssertTrue(none.resumed)
        XCTAssertTrue(none.ownDone)
    }

    func testWhatWasSavedForAnotherHuntCountsForNothing() {
        let other = GoodJunkWorker.resuming(current("hunt_old", posted: ["B001/clip_a"], ownDone: true), hunt: hunt("hunt_new"), fromGoodJunk: nil)
        XCTAssertEqual(other, GoodJunkWorker.Resume())
        XCTAssertEqual(GoodJunkWorker.resuming(nil, hunt: hunt(), fromGoodJunk: nil), GoodJunkWorker.Resume())
    }

    func testARelaunchSaysWhetherItsHuntCameBack() {
        XCTAssertNil(GoodJunkWorker.resumeNote(nil, claimed: hunt()))
        XCTAssertEqual(GoodJunkWorker.resumeNote(current(posted: ["B001/a", "B002/b"], own: ["B001": 1]), claimed: hunt(claims: 3)),
                       "Resuming Qantas · 747 after a relaunch (taken 3 times now): carrying on from its project on the Overlay drive; the 3 options already sent aren't sent again.")
        XCTAssertEqual(GoodJunkWorker.resumeNote(current(), claimed: hunt(claims: 1)),
                       "Resuming Qantas · 747 after a relaunch: carrying on from its project on the Overlay drive.")
        XCTAssertEqual(GoodJunkWorker.resumeNote(current("hunt_old"), claimed: hunt("hunt_new")),
                       "Qantas · 747 wasn't handed back (finished, paused or taken by another Mac meanwhile); starting the next hunt.")
    }

    // MARK: The held lane

    func testTheHeldLaneSkipsProjectsBeingWorkedAndGoesOldestFirst() {
        let base = hunt()
        let older = GoodJunkWorker.Held(hunt: base, name: "A", projectId: "p-a", beats: ["B001"], since: Date(timeIntervalSince1970: 100), sent: 0)
        let newer = GoodJunkWorker.Held(hunt: hunt("hunt_2"), name: "B", projectId: "p-b", beats: ["B001"], since: Date(timeIntervalSince1970: 200), sent: 0)
        let searched = GoodJunkWorker.Held(hunt: hunt("hunt_3"), name: "C", projectId: "p-c", beats: ["B001"], since: Date(timeIntervalSince1970: 50), sent: 0)
        XCTAssertEqual(GoodJunkWorker.heldTurn([newer, searched, older], busy: ["p-c"]).map(\.name), ["A", "B"])
        XCTAssertEqual(GoodJunkWorker.heldTurn([newer, older], busy: []).map(\.name), ["A", "B"])
        XCTAssertTrue(GoodJunkWorker.heldTurn([searched], busy: ["p-c"]).isEmpty)
    }

    func testTheWaitNoteSaysWhatIsRestingAndWhatTheTimeLimitLeft() {
        func parked(_ url: String, _ site: String, timeLimit: Bool = false) -> Candidate {
            var candidate = Candidate(url: url, media: .video, beats: ["B001"])
            candidate.parked = site
            candidate.problem = timeLimit ? "Fetched later: the hunt reached its time limit first." : "Fetched later: YouTube is resting on every route."
            return candidate
        }
        let youTube = parked("https://youtu.be/AAAAAAAAAA1", "youtube.com")
        let late = parked("https://www.abc.net.au/news/1", "abc.net.au", timeLimit: true)
        let late2 = parked("https://www.abc.net.au/news/2", "abc.net.au", timeLimit: true)
        XCTAssertEqual(GoodJunkWorker.waitingNote([late, late2], resting: []),
                       "2 clips left at the hunt's time limit are fetched next; this hunt stays open for them.")
        XCTAssertEqual(GoodJunkWorker.waitingNote([youTube, late], resting: ["youtube.com"]),
                       "1 clip waits for YouTube, resting on every route; 1 clip left at the hunt's time limit is fetched next; this hunt stays open for them.")
        XCTAssertEqual(GoodJunkWorker.waitingNote([youTube], resting: []),
                       "1 clip whose site is awake again is fetched next; this hunt stays open for it.")
    }

    // MARK: Gather

    func testSendingWhileTheHuntGoesOnKeepsTheBeatsBeingSearched() {
        let notes = ["Took X", "Searching for B088–B092…", "Fetching Scoot 787 delivery…", "Sent 4 more options to CutGood."]
        let now = GatherProgress.stage(notes)
        XCTAssertEqual(now.stage, .downloading, "the periodic send says nothing of where the search is")
        XCTAssertEqual(now.beats, "B088–B092")
        XCTAssertEqual(GatherProgress.groups([GJOverlayBeat(id: "B001", state: "hunting"), GJOverlayBeat(id: "B090", state: "hunting")], searched: true,
                                             now: Set(GatherProgress.beatIds(now.beats!, among: ["B001", "B088", "B089", "B090", "B091", "B092"])))
            .map { "\($0.group)" }, ["now", "upNext"])
        // The hunt's own last word is still a send.
        XCTAssertEqual(GatherProgress.stage(["Took X", "Sent 40 options for X to CutGood; 3 of 4 beats have enough."]).stage, .sending)
    }

    func testTheHeldLanesNotesAreNotTheSearchs() {
        let notes = ["Took X", "Searching for B007…", GoodJunkWorker.heldNote("Air India · Segment 2", "Fetching 4 clips that waited for a route…"),
                     GoodJunkWorker.heldNote("Air India · Segment 2", "Checking Boeing 787 tour…")]
        XCTAssertEqual(notes[2], "Waiting clips for Air India · Segment 2: Fetching 4 clips that waited for a route…")
        let now = GatherProgress.stage(notes)
        XCTAssertEqual(now.stage, .web)
        XCTAssertEqual(now.beats, "B007")
    }

    func testTheClockRunsFromTheFirstClaimAndSaysHowOftenItWasTaken() {
        let first = GatherProgress.started(hunt(first: "2026-10-07T01:00:00.250Z", claimed: "2026-10-07T03:00:00Z"))
        XCTAssertEqual(first.timeIntervalSince1970, GatherProgress.date("2026-10-07T01:00:00Z")!.timeIntervalSince1970 + 0.25, accuracy: 0.001)
        let fallback = GatherProgress.started(hunt(claimed: "2026-10-07T03:00:00Z"))
        XCTAssertEqual(fallback, GatherProgress.date("2026-10-07T03:00:00Z"))
        let now = Date()
        XCTAssertEqual(GatherProgress.started(hunt(), now: now), now)
        XCTAssertEqual(GatherProgress.timing(started: now, now: now.addingTimeInterval(65 * 60), done: 1, total: 9, claims: 3), "Running 1 h 5 min · taken 3 times")
        XCTAssertEqual(GatherProgress.timing(started: now, now: now.addingTimeInterval(65 * 60), done: 1, total: 9, claims: 1), "Running 1 h 5 min")
    }

    func testAStalledSearchSaysSoAfterFifteenMinutes() {
        let last = Date()
        XCTAssertNil(GatherProgress.stalled(since: last, now: last.addingTimeInterval(14 * 60)))
        XCTAssertEqual(GatherProgress.stalled(since: last, now: last.addingTimeInterval(22 * 60)), "No progress for 22 min")
    }

    // MARK: How much at once

    func testSearchesHaveALaneOfTheirOwnBesideDownloads() async throws {
        let fetcher = Fetcher(tools: FetchTools.Paths(ytDlp: URL(fileURLWithPath: "/nonexistent"), deno: nil, ffmpeg: nil, pot: nil, plugins: nil),
                              gate: HostGate(), options: Fetcher.Options())
        XCTAssertEqual(fetcher.lane(["--flat-playlist", "--dump-json"], url: "ytsearch6:qantas a380", site: "youtube.com").lane, .search)
        XCTAssertEqual(fetcher.lane(["--flat-playlist", "--dump-json"], url: "https://www.youtube.com/@Qantas/search?query=a380", site: "youtube.com").lane, .search)
        XCTAssertEqual(fetcher.lane(["-J", "--skip-download"], url: "https://youtu.be/AAAAAAAAAA1", site: "youtube.com").lane, .download)
        XCTAssertEqual(fetcher.lane(["-J"], url: "https://youtu.be/AAAAAAAAAA1", site: "youtube.com via Warehouse").atOnce, 2)
        XCTAssertEqual(fetcher.downloadsAtOnce("youtube.com"), 2)
        XCTAssertEqual(fetcher.downloadsAtOnce("youtube.com via Warehouse"), 2)
        XCTAssertEqual(fetcher.downloadsAtOnce("movingimagearchive.com"), 1)
        XCTAssertFalse(HostGate.apart(HostGate.rule("movingimagearchive.com"), .search), "a small site's searches share its one place")

        // Every download place taken: a search still gets its turn (after the site's pause), a download doesn't.
        let gate = HostGate()
        try await gate.enter("youtube.com", lane: .download, atOnce: 1)
        let search = Task { try await gate.enter("youtube.com", lane: .search, atOnce: 1) }
        let started = Date()
        try await search.value
        XCTAssertLessThan(Date().timeIntervalSince(started), 10)
        let flight = await gate.inFlight("youtube.com")
        XCTAssertEqual(flight.downloads, 1)
        XCTAssertEqual(flight.searches, 1)
        let download = Task { try await gate.enter("youtube.com", lane: .download, atOnce: 1) }
        try await Task.sleep(for: .milliseconds(300))
        let still = await gate.inFlight("youtube.com")
        XCTAssertEqual(still.downloads, 1, "the second download waits for a place")
        download.cancel()
        await gate.leave("youtube.com", lane: .search)
        await gate.leave("youtube.com", lane: .download)
        let after = await gate.inFlight("youtube.com")
        XCTAssertEqual(after.downloads, 0)
        XCTAssertEqual(after.searches, 0)
        // A rest is the site's, whichever lane pushed back.
        try await gate.enter("youtube.com", lane: .search)
        await gate.leave("youtube.com", lane: .search, blocked: true)
        do {
            try await gate.enter("youtube.com", lane: .download)
            XCTFail("resting")
        } catch RouteFailure.blocked {}
    }

    func testDownloadPlacesAreGivenBackOnceTheFileIsOff() async throws {
        let site = Limiter(1), fetches = Limiter(4)
        let first = await DownloadSlots.take([site, fetches])
        let holding = await first.holding
        XCTAssertTrue(holding)
        let second = Task { await DownloadSlots.take([site, fetches]) }
        try await Task.sleep(for: .milliseconds(200))
        // Off the site: the next download starts while this one is read.
        await first.give()
        await first.give()
        let next = await second.value
        let nextHolding = await next.holding
        XCTAssertTrue(nextHolding)
        await next.give()
        let third = await DownloadSlots.take([site, fetches])
        await third.give()
    }

    func testTheRunLockIsCountedWithinOneProcess() throws {
        let library = Library(root: scratch("lock"))
        try RunLock.take(library, what: "hunting")
        try RunLock.take(library, what: "fetching clips that waited")
        XCTAssertEqual(RunLock.holds(library), 2)
        XCTAssertNil(RunLock.heldElsewhere(library), "this process's own holds never stop it")
        RunLock.release(library)
        XCTAssertNotNil(RunLock.holder(library), "the hunt still holds it")
        RunLock.release(library)
        XCTAssertNil(RunLock.holder(library))
        XCTAssertEqual(RunLock.holds(library), 0)
        RunLock.release(library)
        XCTAssertEqual(RunLock.holds(library), 0)
    }

    func testLimitsAreSettingsWithSensibleDefaults() {
        let defaults = UserDefaults(suiteName: "findgood-limits-\(UUID().uuidString)")!
        let settings = FindGoodSettings(defaults: defaults)
        var options = FindRun.Options()
        settings.applyLimits(to: &options)
        XCTAssertEqual(options.checks, 5)
        XCTAssertEqual(options.fetch.downloadsAtOnce["youtube.com"], 2)
        XCTAssertEqual(options.fetch.searchesAtOnce["youtube.com"], 2)
        settings.checks = 99; settings.youTubeDownloads = 2; settings.youTubeSearches = 0
        settings.applyLimits(to: &options)
        XCTAssertEqual(options.checks, 8)
        XCTAssertEqual(options.fetch.downloadsAtOnce["youtube.com"], 2)
        XCTAssertEqual(options.fetch.searchesAtOnce["youtube.com"], 1)
    }
}
