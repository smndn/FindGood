import XCTest
import CutGoodCore
@testable import FindGoodKit

/// A hunt taken again carries on from what it sent; web batches run side by side and say which are in flight.
final class HuntSpeedTests: XCTestCase {
    private func result(_ beat: String, _ clip: String, kind: String = "overlay", fit: String = "exact", withdrawn: String? = nil) -> GJHuntResult {
        var meta: GJResultMeta?
        if let withdrawn { meta = GJResultMeta(); meta?.withdrawn = withdrawn }
        return GJHuntResult(id: "\(beat)-\(clip)", beat_id: beat, clip_id: clip, library_kind: kind, fit: fit, meta: meta)
    }

    private var beats: [Beat] { (1...4).map { Beat(id: String(format: "B%03d", $0), line: $0, words: "w", see: "s") } }

    func testAHuntTakenAgainKnowsWhatItSent() {
        let fresh = GoodJunkWorker.resume([], beats: beats)
        XCTAssertFalse(fresh.resumed)
        XCTAssertFalse(fresh.ownDone)

        let earlier = [
            result("B001", "own-a", kind: "broll"), result("B001", "own-b", kind: "broll", fit: "loose"),
            result("B001", "web-1"), result("B001", "web-2"), result("B001", "web-3"),
            result("B002", "web-4"), result("B002", "web-gone", withdrawn: "Thrown out: a stock watermark"),
            result("B999", "other-segment"),
        ]
        let resume = GoodJunkWorker.resume(earlier, beats: beats)
        XCTAssertTrue(resume.resumed)
        XCTAssertTrue(resume.ownDone, "own options go first, so your own B-roll isn't asked again")
        XCTAssertEqual(resume.ownPosted, ["B001": 2])
        XCTAssertEqual(resume.ownHad, ["B001": 1], "only exact and close count for the quota")
        XCTAssertEqual(resume.posted, ["B001/web-1", "B001/web-2", "B001/web-3", "B002/web-4"], "never sent twice; a withdrawn one isn't counted")
        XCTAssertEqual(resume.sent, ["B001": 5, "B002": 1])

        // Overlay options alone still mean your own B-roll was done (it found nothing to send).
        XCTAssertTrue(GoodJunkWorker.resume([result("B003", "web-9")], beats: beats).ownDone)
    }

    func testOnlyTheBeatsStillShortAreWorkedAgain() {
        var project = FindProject(name: "Seg")
        project.sheet = BeatSheet(beats: beats, script: "")
        let caps = HuntCaps(own: 2, found: 2, total: 5, fallback: 0, more: false)
        // B002 has an exact of your own (done by the done rule), B001 has its five sent.
        project.quota = HuntQuota(own: 2, found: 0, total: 5, ownHad: ["B002": 2], ownExact: ["B002": 1])
        var resume = GoodJunkWorker.Resume()
        XCTAssertEqual(GoodJunkWorker.done(beats, project: project, resume: resume, caps: caps), [], "a first claim works every beat")
        resume.resumed = true
        resume.sent = ["B001": 5, "B003": 2]
        XCTAssertEqual(GoodJunkWorker.done(beats, project: project, resume: resume, caps: caps), ["B001", "B002"])
    }

    func testTheNoteNamesTheEarliestBatchInFlight() async {
        let order = (1...9).map { String(format: "B%03d", $0) }
        let inFlight = InFlight(order: order)
        let first = await inFlight.start(["B001", "B002", "B003"])
        XCTAssertEqual(first, "Searching for B001–B003…")
        let second = await inFlight.start(["B004", "B005", "B006"])
        XCTAssertEqual(second, "Searching for B001–B006…")
        _ = await inFlight.start(["B007", "B008", "B009"])
        // The middle batch finishes first: the earliest in flight is still B001.
        let afterMiddle = await inFlight.finish(["B004", "B005", "B006"])
        XCTAssertEqual(afterMiddle, "Searching for B001–B009…")
        let afterFirst = await inFlight.finish(["B001", "B002", "B003"])
        XCTAssertEqual(afterFirst, "Searching for B007–B009…")
        let none = await inFlight.finish(["B007", "B008", "B009"])
        XCTAssertNil(none)
        // CutGood and Gather read the earliest beat from it.
        XCTAssertEqual(GatherProgress.stage(["Searching for B001–B009…"]).beats, "B001–B009")
        XCTAssertEqual(BatchNotes.batch(in: "Searching for B007–B009…", beats: order), "Searching for B007–B009…")
    }

    func testClipChecksAndWebSearchesSettings() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "findgood-speed-\(UUID().uuidString)"))
        let settings = FindGoodSettings(defaults: defaults)
        // Someone who set a checker before still gets Sonnet for clip checks; the checker keeps Opus.
        settings.checker = AIChoice(.claudeCode, "claude-opus-5-5", .high)
        XCTAssertEqual(settings.clipCheck, AIChoice(.claudeCode, "claude-sonnet-5-5", .medium))
        XCTAssertEqual(settings.checker.model, "claude-opus-5-5")
        settings.clipCheck = AIChoice(.codex, "gpt-6.1-sol", .low)
        XCTAssertEqual(FindGoodSettings(defaults: defaults).clipCheck, AIChoice(.codex, "gpt-6.1-sol", .low))
        XCTAssertNotNil(defaults.data(forKey: "clipCheckAI"))

        XCTAssertEqual(settings.webSearches, 3)
        settings.webSearches = 9
        XCTAssertEqual(settings.webSearches, 4)
        settings.webSearches = 0
        XCTAssertEqual(settings.webSearches, 1)
        settings.webSearches = 2
        XCTAssertEqual(FindGoodSettings(defaults: defaults).webSearches, 2)
        XCTAssertEqual(FindRun.Options().clipChecker.model, "claude-sonnet-5-5")
        XCTAssertEqual(FindRun.Options().reader.model, "claude-opus-5-5")
    }
}
