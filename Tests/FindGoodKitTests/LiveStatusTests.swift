import XCTest
import CutGoodCore
@testable import FindGoodKit

/// What FindGood's long jobs show while they run (`LiveStatus.swift`): the archive job, a hunt's live
/// board, and the statuses Gather builds from them.
final class LiveStatusTests: XCTestCase {
    private func file(_ path: String, bytes: Int64 = 1_000) -> SourceFile {
        SourceFile(url: URL(fileURLWithPath: "/src/" + path), source: .init(root: "/src", relativePath: path, byteSize: bytes, modified: Date()))
    }

    private func record(_ path: String, bytes: Int64 = 1_000) -> ClipRecord {
        ClipRecord(id: path, source: .init(root: "/src", relativePath: path, byteSize: bytes, modified: Date()))
    }

    // MARK: The archive

    func testIndexingCountsClipsFinishedNotTheirPlaceInTheList() {
        var job = ArchiveJob(kind: .classify, title: "Classifying 2 trips")
        job.apply(.scanned(files: 19, bytes: 19_000))
        // Six at once finish out of order: the sixth clip first, then the first.
        job.apply(.finished(record("trip/c6.mov"), fresh: true, index: 6, of: 19))
        job.apply(.finished(record("trip/c1.mov"), fresh: false, index: 1, of: 19))
        XCTAssertEqual(job.done, 2)
        XCTAssertEqual(job.status.progress?.words, "2 of 19 clips")
        XCTAssertEqual(job.status.state, .running)
        XCTAssertTrue(job.status.notes.contains("2 of 19 clips done: 1 with new work, 1 already done"))
    }

    func testEachClipInHandSaysItsStep() {
        var job = ArchiveJob(kind: .classify, title: "Classifying")
        XCTAssertEqual(job.status.state, .waiting)
        XCTAssertEqual(job.status.step, "Looking through the source for clips")
        job.apply(.scanned(files: 3, bytes: 3_000))
        job.apply(.step(file("a/GX01.MP4"), "Drawing the contact sheet"))
        XCTAssertEqual(job.status.step, "GX01.MP4: Drawing the contact sheet")
        job.apply(.step(file("a/GX02.MP4"), "Asking Claude Code claude-opus-5-5"))
        XCTAssertEqual(job.status.step, "2 clips at once · GX01.MP4: Drawing the contact sheet")
        XCTAssertTrue(job.status.notes.contains("  GX02.MP4: Asking Claude Code claude-opus-5-5"))
        job.apply(.failed(file("a/GX01.MP4"), reason: "Could not be opened", index: 1, of: 3))
        XCTAssertEqual(job.status.step, "GX02.MP4: Asking Claude Code claude-opus-5-5")
        XCTAssertEqual(job.failed, 1)
        XCTAssertTrue(job.status.notes.contains("Last failure: a/GX01.MP4: Could not be opened"))
    }

    func testAUsageLimitIsSaidInFullAndTheRunEndsPaused() {
        var job = ArchiveJob(kind: .classify, title: "Classifying", engine: "Claude Code Opus 5.5 · medium")
        job.apply(.scanned(files: 3, bytes: 3_000))
        job.apply(.switched(to: "Codex GPT-6 Sol", reason: "5-hour limit"))
        job.apply(.paused("weekly limit"))
        job.finish("Classifying finished.")
        let status = job.status
        XCTAssertEqual(status.state, .paused)
        XCTAssertEqual(status.problem?.reason, "The AI hit its usage limit: weekly limit")
        XCTAssertNotNil(status.problem?.whatToDo)
        XCTAssertTrue(status.notes.contains("Carrying on with Codex GPT-6 Sol after a usage limit: 5-hour limit"))
        XCTAssertEqual(status.engine, "Claude Code Opus 5.5 · medium")
    }

    func testAFailedRunSaysWhatToDo() {
        var job = ArchiveJob(kind: .freePass, title: "Free pass")
        job.finish("Failed: The source is not connected.")
        XCTAssertEqual(job.status.state, .failed)
        XCTAssertEqual(job.status.problem?.reason, "Failed: The source is not connected.")
    }

    func testCopyingCountsBytes() {
        var job = ArchiveJob(kind: .copy, title: "Copying 2 kept clips", total: 2, bytes: 3_000_000_000)
        job.apply(.started(record("big.mov", bytes: 2_000_000_000), index: 1, of: 2))
        XCTAssertEqual(job.status.step, "big.mov: Copying 2 GB")
        job.apply(.copied(record("big.mov", bytes: 2_000_000_000), index: 1, of: 2))
        XCTAssertEqual(job.status.progress?.unit, .bytes)
        XCTAssertEqual(job.status.progress?.words, "2 GB of 3 GB")
        job.apply(.skipped(record("small.mov", bytes: 1_000_000_000), reason: "The source is not connected", index: 2, of: 2))
        XCTAssertTrue(job.status.notes.contains("2 of 2 clips done, 1 skipped"))
        job.finish("Copy finished.")
        XCTAssertEqual(job.status.state, .done)
    }

    // MARK: Rounds

    func testRoundFromNotes() {
        XCTAssertNil(GatherProgress.round(["Took X from CutGood: 12 beats.", "47 beats have B-roll of your own."]))
        XCTAssertEqual(GatherProgress.round(["Took X from CutGood: 12 beats.", "Hunting for 12 beats…", "Searching for B001–B003…"]), 1)
        XCTAssertEqual(GatherProgress.round(["Hunting for 12 beats…", "Round 2: 4 beats with nothing yet…", "Fetching A…"]), 2)
        // A new hunt's notes start again.
        XCTAssertNil(GatherProgress.round(["Round 2: 4 beats with nothing yet…", "Took Y from CutGood: 3 beats."]))
    }

    // MARK: The live board

    func testBoardCountsDownloadBytesAndChecks() async throws {
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent(".fetching-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }
        let board = HuntBoard(FindRun.Live(rounds: 2, finder: "Codex GPT-6 Sol · medium"))
        await board.round(1)
        await board.searching(["B001", "B002"])
        var clip = Candidate(url: "https://www.youtube.com/watch?v=abc", media: .video, beats: ["B001"])
        clip.title = "A380 landing"
        var other = Candidate(url: "https://example.com/v.mp4", media: .video, beats: ["B002"])
        other.title = "Gate"
        await board.waiting(clip)
        await board.waiting(other)
        await board.trying(clip.id, attempt: 1)
        await board.stage(clip.id, .downloading(route: "this Mac", scratch: scratch, expected: 10_000_000))
        try Data(count: 1_234_567).write(to: scratch.appendingPathComponent("video.f137.mp4.part"))
        try Data(count: 1_000).write(to: scratch.appendingPathComponent("video.f140.m4a.part"))
        await board.checkQueued(other)
        await board.checkQueued(clip)
        await board.checking(other.id)
        var live = await board.snapshot()
        XCTAssertEqual(live.round, 1)
        XCTAssertEqual(live.roundWords, "Round 1 of 2")
        XCTAssertEqual(live.downloads.first { $0.id == clip.id }?.bytes, 1_235_567)
        XCTAssertEqual(live.downloads.first { $0.id == clip.id }?.stage, .downloading)
        XCTAssertEqual(live.downloadsWaiting, 1)
        XCTAssertEqual(live.checksRunning, 1)
        XCTAssertEqual(live.checksQueued, 1)
        XCTAssertEqual(live.beatWords("B001"), "searching · 1 downloading (1.2 MB) · 1 check queued")
        XCTAssertEqual(live.beatWords("B002"), "searching · 1 waiting to download · 1 being checked")
        XCTAssertNil(live.beatWords("B003"))
        XCTAssertTrue(live.lines.contains("Checks: 1 running, 1 queued"))
        XCTAssertTrue(live.lines.contains { $0.hasPrefix("↓ A380 landing (youtube.com, for B001): Downloading via this Mac · 1.2 MB of about 10 MB") })

        // Tried again on another route: the try and why show.
        await board.retry(clip.id, why: "youtube.com pushed back")
        await board.trying(clip.id, attempt: 2)
        live = await board.snapshot()
        XCTAssertTrue(live.downloads.first { $0.id == clip.id }!.words.hasSuffix("try 2 (last: youtube.com pushed back)"))

        // A failed fetch leaves the board and is said; a finished check leaves too.
        await board.fetched(other.id, problem: "No video player on that page.")
        await board.checked(other.id)
        await board.searched(["B001", "B002"])
        live = await board.snapshot()
        XCTAssertEqual(live.downloads.map(\.id), [clip.id])
        XCTAssertEqual(live.failures, ["Gate: No video player on that page."])
        XCTAssertEqual(live.checks.map(\.id), [clip.id])
        XCTAssertTrue(live.searching.isEmpty)
    }

    func testDownloadWords() {
        var download = FindRun.Live.Download(id: "a", title: "T", site: "youtube.com", beats: ["B1"])
        XCTAssertEqual(download.words, "Waiting for a download slot")
        download.stage = .downloading; download.route = "Warehouse"; download.bytes = 5_000_000
        XCTAssertEqual(download.words, "Downloading via Warehouse · 5 MB")
        download.stage = .converting
        XCTAssertEqual(download.words, "Converting it on this Mac")
    }

    func testVerdictLine() {
        let matches = [Candidate.BeatMatch(beat: "B012", fit: .exact), Candidate.BeatMatch(beat: "B013", fit: .none), Candidate.BeatMatch(beat: "B014", fit: .close)]
        XCTAssertEqual(FindRun.Work.verdict("Clip", matches: matches, by: "sonnet"), "Clip: B012 exact, B014 close (checked by sonnet)")
        XCTAssertEqual(FindRun.Work.verdict("Clip", matches: [], by: "sonnet"), "Clip: fits none of its beats (checked by sonnet)")
    }

    // MARK: Statuses

    func testHuntStatusSaysEverything() {
        var live = FindRun.Live(rounds: 2, finder: "Codex GPT-6 Sol · medium", deadline: Date(timeIntervalSince1970: 1_800_000_000))
        live.round = 2
        live.searching = ["B004"]
        live.downloads = [.init(id: "a", title: "A380 landing", site: "youtube.com", beats: ["B004"], stage: .downloading, route: "this Mac", bytes: 2_000_000)]
        live.checks = [.init(id: "b", title: "Gate", beats: ["B004"])]
        let started = Date().addingTimeInterval(-600)
        let status = HuntStatus.make(name: "Air India · Segment 2", done: 3, total: 12, started: started, claims: 2,
                                     notes: ["Took Air India · Segment 2 from CutGood: 12 beats.", "Hunting for 9 beats…", "Round 2: 4 beats with nothing yet…", "Searching for B004…"],
                                     live: live, models: ["Finder Codex GPT-6 Sol · medium", "Clip checks Claude Code Sonnet 5.5 · medium"],
                                     stall: "No progress for 22 min", next: "Segment 3", own: 5, held: [("Qantas · Segment 1", 3)])
        XCTAssertEqual(status.title, "Hunting Air India · Segment 2")
        XCTAssertEqual(status.state, .running)
        XCTAssertEqual(status.step, "Searching the web · B004 · Round 2 of 2")
        XCTAssertEqual(status.progress?.words, "3 of 12 beats")
        XCTAssertEqual(status.engine, "Finder Codex GPT-6 Sol · medium · Clip checks Claude Code Sonnet 5.5 · medium")
        XCTAssertEqual(status.startedAt, started)
        XCTAssertEqual(status.problem?.reason, "No progress for 22 min")
        for line in ["3 of 12 beats have enough options", "5 options from your own B-roll", "Searching the web for B004",
                     "Checks: 0 running, 1 queued", "Taken 2 times", "Held open: Qantas · Segment 1, 3 clips waiting for a resting site", "Next: Segment 3"] {
            XCTAssertTrue(status.notes.contains(line), line)
        }
        XCTAssertTrue(status.notes.contains { $0.hasPrefix("↓ A380 landing") && $0.contains("2 MB") })
        XCTAssertTrue(status.notes.contains { $0.hasPrefix("Stops by itself at ") })

        // Without a live board (a relaunch, before the first second): the round still comes from the notes.
        let bare = HuntStatus.make(name: "X", done: 0, total: 4, started: nil, notes: ["Took X from CutGood: 4 beats.", "Round 2: 1 beats with nothing yet…", "Fetching Y…"], live: nil)
        XCTAssertEqual(bare.step, "Downloading clips · Round 2")
        XCTAssertNil(bare.problem)
    }

    func testFindStatus() {
        var project = FindProject(name: "Test")
        var run = FindProject.Run(started: Date(timeIntervalSince1970: 1_000), status: .finished)
        run.finished = Date(timeIntervalSince1970: 1_000 + 47 * 60)
        run.fetched = 12
        run.note = "YouTube was resting on every route."
        project.runs = [run]
        let models = ["Finder Codex GPT-6 Sol · medium"]
        var live = FindRun.Live(rounds: 2)
        live.round = 1
        live.searching = ["B001", "B002", "B003"]
        let running = FindStatus.make(title: "Hunting…", running: true, started: Date(), outcome: nil, live: live, project: project,
                                      parked: ["youtube.com": Date().addingTimeInterval(600)], models: models)
        XCTAssertEqual(running.title, "Hunting")
        XCTAssertEqual(running.state, .running)
        XCTAssertEqual(running.step, "Searching the web for B001–B003 · Round 1 of 2")
        XCTAssertEqual(running.engine, "Finder Codex GPT-6 Sol · medium")
        XCTAssertTrue(running.notes.contains { $0.hasPrefix("YouTube is resting on every route until") })
        XCTAssertTrue(running.notes.contains("  " + FindStatus.runWords(run)))
        XCTAssertTrue(FindStatus.runWords(run).contains("finished after 47 min · 12 clips fetched · YouTube was resting on every route."))

        let paused = FindStatus.make(title: "Hunting…", running: false, started: nil, outcome: "Paused", paused: "weekly limit", live: nil, project: project)
        XCTAssertEqual(paused.state, .paused)
        XCTAssertEqual(paused.problem?.reason, "Both AIs hit their usage limits: weekly limit")

        let failed = FindStatus.make(title: "Hunting…", running: false, started: nil, outcome: "Failed: The project is gone.", live: nil, project: nil)
        XCTAssertEqual(failed.state, .failed)
        XCTAssertEqual(failed.step, "Failed: The project is gone.")
        XCTAssertNotNil(failed.problem?.whatToDo)
    }
}
