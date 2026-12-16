import XCTest
@testable import FindGoodKit
import CutGoodCore

/// Simon's hunt rules (2026-10-07; two good options since 2026-10-08): the done rule, round 2 only for empty beats, no creators, the found
/// library picked from text first, nothing fetched or checked for beats already done, no repeat checks.
final class HuntRulesTests: XCTestCase {
    func scratch(_ name: String) -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("findgood-rules-\(name)-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    let beats = ["B001", "B002", "B003"].enumerated().map { Beat(id: $1, line: $0 + 1, words: "w", see: "s") }

    func option(_ id: String, beat: String = "B001", fit: Candidate.Fit, tier: SourceTier = .media, media: Candidate.Media = .video,
                library: Bool = false) -> Candidate {
        var candidate = Candidate(url: "https://example.org/\(id)", media: media, beats: [beat])
        candidate.status = .checked; candidate.tier = tier; candidate.recordId = id
        candidate.matches = [Candidate.BeatMatch(beat: beat, fit: fit)]
        candidate.checkedBeats = beats.map(\.id)
        if library { candidate.fromLibrary = true }
        return candidate
    }

    func project(_ candidates: [Candidate], quota: HuntQuota? = HuntQuota(own: 2, found: 2, total: 4)) -> FindProject {
        var project = FindProject(name: "Rules")
        project.sheet = BeatSheet(beats: beats, script: "")
        project.candidates = candidates
        project.quota = quota
        return project
    }

    // MARK: The done rule

    func testOneExactOfYourOwnIsNoLongerEnoughByItself() {
        var p = project([])
        p.quota?.ownHad = ["B001": 1]
        p.quota?.ownExact = ["B001": 1]
        XCTAssertFalse(p.satisfied(beats[0]), "one exact of your own alone is not enough any more")
        XCTAssertEqual(Hunter.standing(beats[0], project: p), "has 1 option (own 1, found 0, web 0); needs 1 more video")
        // Your own B-roll counts like any other: two of your own, close, are enough.
        p.quota?.ownHad = ["B001": 2]
        p.quota?.ownExact = [:]
        XCTAssertTrue(p.satisfied(beats[0]), "two good of your own")
        // One of your own and one from the web.
        var q = project([option("c", fit: .close)])
        q.quota?.ownHad = ["B001": 1]
        XCTAssertTrue(q.satisfied(beats[0]))
    }

    func testTwoGoodOptionsExactOrCloseFromAnyCountedSource() {
        var p = project([option("e", fit: .exact)])
        XCTAssertFalse(p.satisfied(beats[0]), "one exact alone is not enough")
        p.candidates.append(option("c", fit: .close, library: true))
        XCTAssertTrue(p.satisfied(beats[0]), "an exact and a close")
        // Two close are enough too: no third is hunted for.
        let two = project([option("c1", fit: .close), option("c2", fit: .close)])
        XCTAssertTrue(two.satisfied(beats[0]), "two close")
        XCTAssertEqual(Hunter.standing(beats[0], project: two), "has 2 options (own 0, found 0, web 2); needs nothing more")
        // Loose options and creators never count.
        let q = project([option("c1", fit: .close), option("l", fit: .loose), option("x", fit: .exact, tier: .creator)])
        XCTAssertFalse(q.satisfied(beats[0]))
        // An empty beat asks the finder for two, not three.
        XCTAssertEqual(Hunter.standing(beats[1], project: q), "has 0 options (own 0, found 0, web 0); needs 2 more videos")
    }

    func testAStillIsTheLastResortCountedOnlyOnceTheRoundsAreOver() {
        var p = project([option("c1", fit: .close), option("s", fit: .exact, media: .still)])
        XCTAssertFalse(p.satisfied(beats[0]), "a still never makes a video beat done while the rounds go on")
        XCTAssertEqual(p.doneCount(beats[0]).stills, 1)
        XCTAssertEqual(p.doneCount(beats[0]).exact, 0, "an exact still is not an exact video")
        p.quota?.roundsOver = true
        XCTAssertTrue(p.satisfied(beats[0]), "once the rounds are over it makes up the two")
        // With no video, two stills make it up at the end.
        var none = project([option("s1", fit: .close, media: .still), option("s2", fit: .close, media: .still)])
        XCTAssertFalse(none.satisfied(beats[0]))
        none.quota?.roundsOver = true
        XCTAssertTrue(none.satisfied(beats[0]))
        // A still beat counts stills first.
        var stillBeat = beats[1]; stillBeat.want = .still
        var sp = project([option("s1", beat: "B002", fit: .exact, media: .still), option("s2", beat: "B002", fit: .close, media: .still)])
        sp.sheet = BeatSheet(beats: [beats[0], stillBeat, beats[2]], script: "")
        XCTAssertTrue(sp.satisfied(stillBeat))
    }

    func testTheTotalIsAHardCap() {
        let p = project([option("c1", fit: .close)], quota: HuntQuota(own: 2, found: 2, total: 1))
        XCTAssertTrue(p.satisfied(beats[0]), "one in all is all a beat is ever sent")
        XCTAssertEqual(HuntQuota.standardTotal, 4)
    }

    func testTheTotalIsFourUnlessSetByHand() throws {
        let suite = "HuntRulesTests.\(UUID().uuidString)"
        let cutGood = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { cutGood.removePersistentDomain(forName: suite) }
        let old = GJHuntOptions(videos: 3, stills: 2, caps: HuntCaps(own: 2, found: 2, total: 5, fallback: 2))
        XCTAssertEqual(GoodJunkWorker.caps(old, cutGood: cutGood)?.total, 4, "CutGood's old default, never set: 4")
        cutGood.set(5, forKey: "overlay.hunt.total")
        XCTAssertEqual(GoodJunkWorker.caps(old, cutGood: cutGood)?.total, 5, "set by hand: it stands")
        let three = GJHuntOptions(videos: 3, stills: 2, caps: HuntCaps(own: 1, found: 1, total: 3, fallback: 2))
        XCTAssertEqual(GoodJunkWorker.caps(three, cutGood: nil)?.total, 3)
    }

    // MARK: Rounds

    func testRoundTwoGoesOnlyAfterBeatsWithNothing() {
        // B001 has one close (short, not empty); B002 has nothing; B003 is done.
        let p = project([option("c1", beat: "B001", fit: .close), option("e", beat: "B003", fit: .exact), option("c3", beat: "B003", fit: .close)])
        XCTAssertEqual(FindRun.webGaps(p, round: 1, only: nil, searched: []).map(\.id), ["B001", "B002"])
        XCTAssertEqual(FindRun.webGaps(p, round: 2, only: nil, searched: ["B001", "B002"]).map(\.id), ["B002"], "only the empty beat")
        // A still alone leaves a video beat empty for round 2.
        let stills = project([option("s", beat: "B001", fit: .exact, media: .still)])
        XCTAssertTrue(stills.hasNoOptions(beats[0]))
    }

    func testRoundOneLeavesBeatsTheFoundLibraryWouldCoverToItAndRoundTwoTakesThemIfNot() {
        var waiting = option("l1", beat: "B001", fit: .exact, library: true)
        waiting.status = .fetched; waiting.matches = []
        var second = option("l2", beat: "B001", fit: .exact, library: true)
        second.status = .fetched; second.matches = []
        let p = project([waiting, second])
        // B001: two found-library clips being looked at would make two.
        XCTAssertEqual(FindRun.webGaps(p, round: 1, only: nil, searched: [], waiting: [waiting, second]).map(\.id), ["B002", "B003"])
        XCTAssertEqual(FindRun.webGaps(p, round: 1, only: nil, searched: [], waiting: [waiting]).map(\.id), ["B001", "B002", "B003"],
                       "one waiting clip alone wouldn't make it done")
        // The look turned them down: B001 wasn't searched on the web yet, so round 2 takes it.
        XCTAssertEqual(FindRun.webGaps(p, round: 2, only: nil, searched: ["B002", "B003"]).map(\.id), ["B001", "B002", "B003"])
    }

    func testTheMovingImageArchiveForEveryBeatInItsYears() {
        func beat(_ see: String) -> Beat { Beat(id: "B001", line: 1, words: "w", see: see) }
        XCTAssertTrue(MovingImageArchive.holds(beat("A Pan Am 707 in the 1960s")))
        XCTAssertTrue(MovingImageArchive.holds(beat("The A350 delivery in 2019")), "every beat (2026-10-17: no era rule)")
        XCTAssertTrue(MovingImageArchive.holds(beat("An A380 taking off")))
        XCTAssertNil(MovingImageArchive.years(for: beat("An A380 taking off")), "with no years")
        // The research's era when the beat names none.
        var researched = beat("Ryanair's first flight")
        researched.research = Beat.Research(story: "s", era: "1985")
        XCTAssertEqual(MovingImageArchive.years(for: researched), 1983...1987)
    }

    // MARK: The found library, text first

    func testTheFoundLibraryTakesTheTextPicksBestTwoNeverLooseNorACreator() async {
        func record(_ id: String, _ description: String, tier: SourceTier = .media) -> ClipRecord {
            var record = ClipRecord(id: id, source: .init(root: "/r", relativePath: "Found/p/\(id).mp4", byteSize: 1, modified: .distantPast))
            record.classification = .init(tier: .definitely, kind: .bRoll, confidence: 1, description: description, tags: [], facets: [:],
                                          quality: 4, shot: .init(type: "wide", motion: "static", creatorInFrame: false), reason: "", model: "m", effort: nil,
                                          briefId: "b", at: Date())
            record.library = .init(relativePath: "Found/p/\(id).mp4", copiedAt: Date())
            record.origin = .init(url: "https://example.org/\(id)", fetched: .distantPast)
            record.origin?.tier = tier
            return record
        }
        let records = ["a", "b", "c", "d"].map { record($0, "Boeing 747 taking off from Sydney airport") }
            + [record("creator", "Boeing 747 taking off from Sydney airport, a spotter's video", tier: .creator)]
        var p = FindProject(name: "Found")
        p.sheet = BeatSheet(beats: [Beat(id: "B001", line: 1, words: "w", see: "A Boeing 747 taking off from Sydney airport")], script: "")
        p.quota = HuntQuota(own: 2, found: 2, total: 4)
        let book = ProjectBook(p, store: FindProjects(library: Library(root: scratch("found"))), events: { _ in })
        let seen = Seen()
        let ids = await FindRun.fromLibrary(book, only: nil, records: records, brief: .aviation) { lists in
            await seen.set(lists.flatMap { $0.hits.map(\.record.id) })
            var outcome = OwnPicks.Outcome()
            outcome.picks["B001"] = [OwnPicks.Pick(beat: "B001", clip: "a", fit: .loose, why: ""), OwnPicks.Pick(beat: "B001", clip: "b", fit: .close, why: ""),
                                     OwnPicks.Pick(beat: "B001", clip: "c", fit: .exact, why: ""), OwnPicks.Pick(beat: "B001", clip: "d", fit: .close, why: "")]
            return outcome
        }
        let shortlisted = await seen.ids
        XCTAssertFalse(shortlisted.contains("creator"), "a creator's clip is never shortlisted")
        XCTAssertEqual(Set(ids), Set(["c", "b"].map { Candidate.key("https://example.org/\($0)") }), "the exact first, then the first close; two only")
        // No answer from the pick: the free search's best two.
        let hits = records.prefix(3).map { SearchHit(record: $0, shot: nil) }
        let fallback = FindRun.foundPicks([OwnPicks.Shortlist(beat: p.sheet!.beats[0], hits: Array(hits))], outcome: nil, room: ["B001": 2])
        XCTAssertEqual(fallback, ["a": ["B001"], "b": ["B001"]])
    }

    func testAClipThatAlreadyHasADescriptionKeepsIt() {
        func classification(_ description: String, facets: [String: [String]] = [:]) -> ClipRecord.Classification {
            var c = ClipRecord.Classification(tier: .definitely, kind: .bRoll, confidence: 1, description: description, tags: [], facets: facets,
                                              quality: 4, shot: .init(type: "wide", motion: "static", creatorInFrame: false), reason: "", model: "m", effort: nil,
                                              briefId: "b", at: Date())
            c.promptVersion = "old"
            return c
        }
        var fresh = classification("New words", facets: ["named_people": ["Alan Joyce"]])
        fresh.promptVersion = FoundCheck.promptVersion
        let kept = FindRun.keepingDescription(classification("Old words"), fresh)
        XCTAssertEqual(kept.description, "Old words")
        XCTAssertEqual(kept.promptVersion, FoundCheck.promptVersion)
        XCTAssertEqual(kept.facets["named_people"], ["Alan Joyce"], "what the old one left empty is filled in")
        XCTAssertEqual(FindRun.keepingDescription(nil, fresh).description, "New words")
    }

    func testHuntsDontTranscribe() {
        XCTAssertFalse(FindRun.Options().transcribe)
    }

    // MARK: Skip when done, and no repeat checks

    func work(_ book: ProjectBook) -> FindRun.Work {
        let fetcher = Fetcher(tools: FetchTools.Paths(ytDlp: URL(fileURLWithPath: "/nonexistent/yt-dlp"), deno: nil, ffmpeg: nil, pot: nil, plugins: nil),
                              gate: HostGate(), options: Fetcher.Options())
        let reader = AIClient(installation: CodexInstallation(executable: URL(fileURLWithPath: "/nonexistent/codex"), environment: [:], version: nil,
                                                              supportsOutputFile: false), options: CodexOptions())
        return FindRun.Work(run: FindRun(library: Library(root: scratch("library"))), book: book, fetcher: fetcher, reader: AIPool(primary: reader, fallback: nil),
                            brief: .aviation, blocks: SourceBook(.builtIn), locale: nil, onDrive: [:], events: { _ in }, fetchLimit: Limiter(4),
                            checkLimit: Limiter(3), siteLimits: SiteLimits(), tally: HuntTally())
    }

    func testAClipWhoseBeatsAreDoneIsNeitherFetchedNorChecked() async throws {
        let proposed = Candidate(url: "https://www.bbc.co.uk/news/av/done", media: .video, beats: ["B001"])
        var fetched = Candidate(url: "https://www.bbc.co.uk/news/av/done-fetched", media: .video, beats: ["B001"])
        fetched.status = .fetched
        let wanted = Candidate(url: "https://www.bbc.co.uk/news/av/wanted", media: .video, beats: ["B002"])
        // B001 is done: an exact and a close. B002 has nothing.
        let p = project([option("e", fit: .exact), option("c", fit: .close), proposed, fetched, wanted])
        XCTAssertTrue(FindRun.beatsAllDone(proposed, in: p))
        XCTAssertFalse(FindRun.beatsAllDone(wanted, in: p))
        let book = ProjectBook(p, store: FindProjects(library: Library(root: scratch("skip"))), events: { _ in })
        try await work(book).process([proposed.id, fetched.id, wanted.id])
        let after = await book.project
        XCTAssertEqual(after.candidate(proposed.id)?.status, .proposed, "left un-fetched, a proposal for Hunt Again")
        XCTAssertEqual(after.candidate(proposed.id)?.problem?.hasPrefix("Not fetched"), true)
        XCTAssertEqual(after.candidate(fetched.id)?.status, .fetched, "left unchecked")
        XCTAssertEqual(after.candidate(wanted.id)?.status, .failed, "fetched (which fails here: no yt-dlp)")
    }

    func testAClipCheckedAgainIsNeverSkippedAsDone() async throws {
        let p = project([option("e", fit: .exact), option("c", fit: .close)])
        let book = ProjectBook(p, store: FindProjects(library: Library(root: scratch("recheck"))), events: { _ in })
        let id = Candidate.key("https://example.org/c")
        await book.recheck([id])
        let rechecking = await book.isRechecking(id)
        XCTAssertTrue(rechecking)
        let after = await book.project.candidate(id)
        XCTAssertEqual(after?.status, .fetched)
        XCTAssertNil(after?.checkedBeats, "a full look again")
    }

    func testACheckedClipOfferedForMoreBeatsKeepsItsVerdicts() async {
        var clip = option("v", fit: .exact)
        clip.checkedBeats = ["B001", "B002"]
        let p = project([clip])
        let book = ProjectBook(p, store: FindProjects(library: Library(root: scratch("again"))), events: { _ in })
        func proposal(_ beats: [String]) -> Hunter.Proposal {
            Hunter.Proposal(url: clip.url, media: .video, beats: beats, title: "t", publisher: nil, channel: nil, published: nil, sourceKind: "news", why: "w",
                            tier: 1, channelHandle: nil)
        }
        let judged = await book.propose([proposal(["B002"])])
        XCTAssertEqual(judged, [], "its check judged B002 already: nothing to look at")
        var now = await book.project.candidate(clip.id)
        XCTAssertEqual(now?.status, .checked)
        XCTAssertEqual(now?.beats, ["B001", "B002"])
        let fresh = await book.propose([proposal(["B003"])])
        XCTAssertEqual(fresh, [clip.id], "a beat its check never judged is looked at")
        now = await book.project.candidate(clip.id)
        XCTAssertEqual(now?.status, .checked, "still checked: still offered for B001 meanwhile")
        XCTAssertEqual(now?.unjudged, ["B003"])
        XCTAssertEqual(now?.matches.count, 1)
    }

    func testGalleryExpansionChecksOnlyPreviouslyUnjudgedBeats() async {
        var clip = option("gallery-video", fit: .exact)
        clip.checkedBeats = ["B001", "B002"]
        let page = Candidate(url: "https://example.org/gallery", media: .video, beats: ["B002", "B003"])
        let book = ProjectBook(project([clip, page]), store: FindProjects(library: Library(root: scratch("gallery"))), events: { _ in })

        await book.expand(page.id, videos: [clip.url, clip.url], credit: nil)
        let work = await book.takeExpanded(page.id)
        let now = await book.project.candidate(clip.id)
        XCTAssertEqual(work, [clip.id])
        XCTAssertEqual(now?.status, .checked)
        XCTAssertEqual(now?.unjudged, ["B003"])
        XCTAssertEqual(now?.matches, clip.matches)
    }

    func testGalleryExpansionRetainsAnInFlightFollowUp() async {
        var clip = option("busy-gallery-video", fit: .exact)
        clip.checkedBeats = ["B001"]
        let page = Candidate(url: "https://example.org/busy-gallery", media: .video, beats: ["B003"])
        let book = ProjectBook(project([clip, page]), store: FindProjects(library: Library(root: scratch("busy-gallery"))), events: { _ in })
        let claimed = await book.claim(clip.id)
        XCTAssertTrue(claimed)

        await book.expand(page.id, videos: [clip.url], credit: nil)
        // The ongoing check can return its older snapshot after expansion.
        await book.put(clip)
        let work = await book.takeExpanded(page.id)
        let followUp = await book.finish(clip.id)
        let now = await book.project.candidate(clip.id)
        XCTAssertEqual(work, [])
        XCTAssertTrue(followUp)
        XCTAssertEqual(now?.unjudged, ["B003"])
        let finished = await book.finish(clip.id)
        XCTAssertFalse(finished)
    }

    func testGalleryExpansionLeavesJudgedAndBlockedClipsAlone() async {
        let judged = option("judged-gallery-video", fit: .exact)
        var blocked = option("blocked-gallery-video", fit: .exact)
        blocked.blocked = "Stock preview"
        let page = Candidate(url: "https://example.org/judged-gallery", media: .video, beats: ["B002"])
        let book = ProjectBook(project([judged, blocked, page]), store: FindProjects(library: Library(root: scratch("judged-gallery"))), events: { _ in })

        await book.expand(page.id, videos: [judged.url, blocked.url], credit: nil)
        let work = await book.takeExpanded(page.id)
        let now = await book.project
        XCTAssertEqual(work, [])
        XCTAssertEqual(now.candidate(judged.id)?.beats, ["B001", "B002"])
        XCTAssertEqual(now.candidate(blocked.id)?.beats, ["B001"])
    }

    // MARK: Sending

    func testAStillGoesOutLastAndOnlyWhenVideosAreShort() {
        var p = project([option("v1", fit: .close), option("s", fit: .exact, media: .still)])
        let all = p.options(for: "B001")
        XCTAssertEqual(GoodJunkWorker.stillsLast(all, beat: beats[0], project: p, ownVideos: 0).map(\.candidate.recordId), ["v1"], "not while the rounds go on")
        p.quota?.roundsOver = true
        XCTAssertEqual(GoodJunkWorker.stillsLast(p.options(for: "B001"), beat: beats[0], project: p, ownVideos: 0).map(\.candidate.recordId), ["v1", "s"])
        XCTAssertEqual(GoodJunkWorker.stillsLast(p.options(for: "B001"), beat: beats[0], project: p, ownVideos: 1).map(\.candidate.recordId), ["v1"],
                       "two videos with your own one: no still")
        // The photo round's photos are backups (Simon, 2026-10-15): they go whatever the videos, two at most.
        var backups = [option("v1", fit: .close), option("v2", fit: .exact)]
        for id in ["p1", "p2", "p3"] {
            var photo = option(id, fit: .close, media: .still)
            photo.photoRound = true
            backups.append(photo)
        }
        var q = project(backups)
        q.quota?.roundsOver = true
        XCTAssertEqual(GoodJunkWorker.stillsLast(q.options(for: "B001"), beat: beats[0], project: q, ownVideos: 2).map(\.candidate.recordId),
                       ["v2", "v1", "p1", "p2"])
    }
}

private actor Seen {
    private(set) var ids: [String] = []
    func set(_ ids: [String]) { self.ids = ids }
}
