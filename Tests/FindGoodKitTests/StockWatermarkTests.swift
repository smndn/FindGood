import XCTest
@testable import FindGoodKit
import CutGoodCore

/// Stock library footage is never used: the libraries' own sites are never fetched, the found check
/// throws out a clip with a stock watermark in its frames and blocks its uploader, and clips checked
/// before that are checked again. Nothing here reaches a real site or an AI.
final class StockWatermarkTests: XCTestCase {
    let list = SourceList.builtIn

    func scratch(_ name: String) -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("findgood-\(name)-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    func youTube(_ channel: String?, handle: String? = nil, id: String? = nil) -> SourceList.Identity {
        SourceList.Identity(url: "https://www.youtube.com/watch?v=Er8dOor4wCM", title: "Ryanair 737 landing", channel: channel, channelId: id, handle: handle)
    }

    // MARK: The stock libraries

    func testStockLibrariesAreNeverASource() {
        let blocked = [
            ("https://www.gettyimages.com/detail/video/ryanair-boeing-737-stock-footage/180580595", "Getty Images"),
            ("https://www.gettyimages.co.uk/detail/video/ryanair/180580595", "Getty Images"),
            ("https://media.gettyimages.com/id/180580595/video/ryanair.mp4", "Getty Images"),
            ("https://www.gettyimages.com.au/videos/qantas", "Getty Images"),
            ("https://www.istockphoto.com/video/plane-gm123", "iStock"),
            ("https://www.shutterstock.com/video/clip-1234", "Shutterstock"),
            ("https://www.alamy.com/stock-photo-qantas.html", "Alamy"),
            ("https://www.pond5.com/stock-footage/item/1234", "Pond5"),
            ("https://www.storyblocks.com/video/stock/plane", "Storyblocks"),
            ("https://stock.adobe.com/au/video/plane/1234", "Adobe Stock")
        ]
        for (url, name) in blocked {
            XCTAssertEqual(list.blocked(.init(url: url)), "Stock library preview: \(name)", url)
        }
        // A video embedded from a stock library's page is blocked by the page too.
        XCTAssertEqual(list.blocked(.init(url: "https://cdn.example.com/v.mp4", page: "https://www.gettyimages.de/detail/video/x/1")),
                       "Stock library preview: Getty Images")
        // Adobe itself is not a stock library; nor is a word in the path.
        XCTAssertNil(list.blocked(.init(url: "https://www.adobe.com/products/premiere.html")))
        XCTAssertNil(list.blocked(.init(url: "https://www.bbc.co.uk/news/gettyimages-shutterstock")))
    }

    func testNewsAndFilmArchivesAreNotBlocked() {
        // Their previews can carry a small logo, but they stay Tier 1.
        for url in ["https://apnews.com/video/qantas", "https://www.aparchive.com/metadata/youtube/abc", "https://www.reuters.com/video/watch/idOV1",
                    "https://www.reutersconnect.com/item/qantas", "https://www.britishpathe.com/asset/12345/", "https://www.nfsa.gov.au/collection/curated/qantas"] {
            XCTAssertNil(list.blocked(.init(url: url)), url)
            XCTAssertEqual(list.judge(.init(url: url)).tier, .media, url)
        }
        XCTAssertNil(list.blocked(youTube("British Pathé", handle: "@britishpathe")))
        XCTAssertNil(list.blocked(youTube("AP Archive", handle: "@APArchive")))
        XCTAssertNil(list.blocked(youTube("Reuters", handle: "@Reuters")))
        // Nor is a channel named for a stock library: only the list says so, never a guess at a name.
        XCTAssertNil(list.blocked(youTube("Getty Images", handle: "@GettyImages")))
    }

    // MARK: The blocked list

    func testTheBlockedListIsKeptInSourcesJSON() throws {
        let library = Library(root: scratch("blocked"))
        // A file from before has no blocked list: it reads, empty, and isn't rewritten for it.
        _ = try library.sources()
        var old = try SourceList.load(library.sourcesURL)
        old.blocked = []
        let encoder = JSONEncoder()
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: encoder.encode(old)) as? [String: Any])
        json["blocked"] = nil
        try JSONSerialization.data(withJSONObject: json).write(to: library.sourcesURL)
        let read = try library.sources()
        XCTAssertEqual(read.blocked, [])
        XCTAssertEqual(read.channels, SourceList.builtIn.channels)
        // A hand-added entry: a channel, and a site.
        var edited = read
        edited.blocked = [.init("@GettyImages", "Getty Images", tier: .creator, kind: "stock"), .init("stockclips.example", "Stock Clips", tier: .creator)]
        try edited.save(library.sourcesURL)
        let back = try library.sources()
        XCTAssertEqual(back, edited, "round trip")
        XCTAssertEqual(back.blocked(youTube("Getty Images", handle: "@GettyImages")), "Blocked: Getty Images")
        XCTAssertEqual(back.blocked(.init(url: "https://www.stockclips.example/v/1")), "Blocked: Stock Clips")
        XCTAssertNil(back.blocked(youTube("BBC News", handle: "@BBCNews")))
    }

    func testAClipWithAStockWatermarkBlocksItsUploaderOnly() throws {
        var sources = list
        // A creator's channel: blocked, by id, and its handle too.
        let reuploader = youTube("Plane Clips 4K", handle: "@planeclips4k", id: "UCplaneclips")
        XCTAssertTrue(sources.block(reuploader))
        XCTAssertFalse(sources.block(reuploader), "once")
        XCTAssertEqual(sources.blocked(youTube("Plane Clips 4K", id: "UCplaneclips")), "Blocked: Plane Clips 4K posted footage with a stock library's watermark")
        XCTAssertNotNil(sources.blocked(youTube(nil, handle: "@planeclips4k")))
        // A listed broadcaster, an archive or the subject's own: only the clip goes.
        XCTAssertFalse(sources.block(youTube("AP Archive", handle: "@APArchive")))
        XCTAssertFalse(sources.block(youTube("BBC News", handle: "@BBCNews")))
        XCTAssertFalse(sources.block(.init(url: "https://www.britishpathe.com/asset/1/")))
        XCTAssertFalse(sources.block(.init(url: "https://www.movingimagearchive.com/sources/qantas-1950-abc")))
        XCTAssertFalse(sources.block(.init(url: "https://www.qantasnewsroom.com.au/media/video-1")))
        // An unlisted site: the site. An open video host without an account: nothing.
        XCTAssertTrue(sources.block(.init(url: "https://aviationclips.example/watch/9")))
        XCTAssertNotNil(sources.blocked(.init(url: "https://www.aviationclips.example/other")))
        XCTAssertFalse(sources.block(.init(url: "https://vimeo.com/123456")))
        XCTAssertNil(sources.blocked(.init(url: "https://vimeo.com/999")))
        // Through the library, it is saved.
        let library = Library(root: scratch("block"))
        XCTAssertNotNil(library.blockSource(reuploader))
        XCTAssertEqual(try SourceList.load(library.sourcesURL).blocked.map(\.id), ["UCplaneclips"])
        XCTAssertNil(library.blockSource(reuploader), "already blocked")
    }

    // MARK: The found check

    func reply(issues: [String], tier: String = "likely") -> String {
        """
        {"tier":"\(tier)","kind":"b-roll","confidence":0.8,"description":"Ryanair 737 landing.","tags":["ryanair"],"quality":4,"hero":false,
         "light":"day","weather":"clear","people":"none","mood":"calm","issues":[\(issues.map { "\"\($0)\"" }.joined(separator: ","))],"creator_in_frame":false,
         "facets":{},"shots":[{"start_s":0,"end_s":20,"description":"Landing","subjects":["737"],"size":"wide","motion":"pan","role":"cutaway","quality":4,"hero":false}],
         "reason":"r","beats":[{"beat_id":"B001","fit":"exact","start_s":2,"end_s":12,"note":"Ryanair 737; watermark"},
                               {"beat_id":"B002","fit":"close","start_s":12,"end_s":18,"note":""}]}
        """
    }

    func testAStockWatermarkInTheFramesThrowsTheClipOut() throws {
        let media = ClipRecord.Media(durationSeconds: 20, width: 1920, height: 1080)
        let stock = try FoundCheck.reply(reply(issues: ["stock-watermark", "obstructed"]), brief: .aviation, media: media, changes: [], frames: 12,
                                         beats: ["B001", "B002"])
        XCTAssertTrue(stock.hasStockWatermark)
        XCTAssertEqual(stock.clip.tier, .reject, "decided in code, not by the AI's tier")
        XCTAssertEqual(stock.matches, [], "no beat matches")
        // A TV channel's corner logo is only obstructed: the clip stays.
        let bug = try FoundCheck.reply(reply(issues: ["obstructed"]), brief: .aviation, media: media, changes: [], frames: 12, beats: ["B001", "B002"])
        XCTAssertFalse(bug.hasStockWatermark)
        XCTAssertEqual(bug.clip.tier, .likely)
        XCTAssertEqual(bug.matches.map(\.fit), [.exact, .close])
        // Your own footage's classifier keeps its list: it never reads stock-watermark.
        XCTAssertFalse(Classifier.issueNames.contains("stock-watermark"))
        XCTAssertEqual(try Classifier.parse(reply(issues: ["stock-watermark"]), brief: .aviation, duration: 20, changes: [], frames: 12).issues, [])
        XCTAssertFalse(Classifier.schema(brief: .aviation).contains("stock-watermark"))
        XCTAssertTrue(Classifier.schema(brief: .aviation, issues: FoundCheck.issueNames).contains("\"stock-watermark\""))
        XCTAssertEqual(FoundCheck.promptVersion, "findgood.found.v8")
        XCTAssertFalse(FoundCheck.needsRecheck("findgood.found.v6"), "a v6 check stands")
        XCTAssertFalse(FoundCheck.needsRecheck("findgood.found.v4"), "a v4 check stands")
    }

    func testTheCheckIsToldWhatAStockWatermarkLooksLike() throws {
        var record = ClipRecord(id: "fg1-x", source: .init(root: "/r", relativePath: "Found/x.mp4", byteSize: 1, modified: .distantPast))
        let media = ClipRecord.Media(durationSeconds: 60, width: 1280, height: 720)
        record.media = media
        let layout = ClipRecord.Sheet(layoutVersion: SheetLayout.version, columns: 4, rows: 3, timesSeconds: Array(stride(from: 0.0, to: 60, by: 5)), pages: 1, plan: .standard)
        let beat = Beat(id: "B001", line: 1, words: "Ryanair grew fast", see: "A Ryanair 737")
        let prompt = FoundCheck.prompt(record: record, media: media, layout: layout, brief: .aviation, beats: [beat], sheet: BeatSheet(beats: [beat], script: ""))
        XCTAssertTrue(prompt.contains("\"stock-watermark\""))
        XCTAssertTrue(prompt.contains("Getty Images, iStock, Shutterstock, Alamy, Pond5, Storyblocks, Adobe Stock"))
        XCTAssertTrue(prompt.contains("long clip number in a corner"))
        XCTAssertTrue(prompt.contains("A TV channel's corner logo"))
        XCTAssertFalse(prompt.contains("—"))
    }

    // MARK: Unknown uploaders, judged by the picture (Simon, 2026-10-12)

    func testAnUnknownUploaderIsJudgedByItsPictureAndOldRecordsAreReadAgain() {
        // Stored numbers keep their meaning: a creator is still 3 (saved records, CutGood's isCreator), unknown is the new 4.
        XCTAssertEqual(SourceTier.creator.rawValue, 3)
        XCTAssertEqual(SourceTier.unknown.rawValue, 4)
        XCTAssertEqual([SourceTier.creator, .unknown, .institution, .media].sorted(), [.media, .institution, .unknown, .creator],
                       "trust order: unknown above creator")
        XCTAssertEqual(SourceTier.unknown.order, 3)
        // Saved before today: a creator only for being unknown reads as unknown; a real creator stays one.
        XCTAssertEqual(SourceTier.reread(.creator, reason: "Unknown YouTube channel: Airline Ads 2004"), .unknown)
        XCTAssertEqual(SourceTier.reread(.creator, reason: "Unknown site: oldads.net"), .unknown)
        XCTAssertEqual(SourceTier.reread(.creator, reason: "Reads like a creator's video (\"vlog\"): Sam"), .creator)
        XCTAssertEqual(SourceTier.reread(.creator, reason: "Turned down before: Plane Pal"), .creator)
        XCTAssertNil(SourceTier.reread(nil, reason: "Unknown site: x"))
        var origin = ClipRecord.Origin(url: "https://www.youtube.com/watch?v=Er8dOor4wCM")
        origin.tier = .creator
        origin.tierReason = "Unknown YouTube channel: Airline Ads 2004"
        XCTAssertEqual(origin.effectiveTier, .unknown)
        var candidate = Candidate(url: "https://www.youtube.com/watch?v=Er8dOor4wCM", media: .video, beats: ["B001"])
        candidate.tier = .creator
        candidate.tierReason = "Unknown YouTube channel: Airline Ads 2004"
        XCTAssertEqual(candidate.knownTier, .unknown)
        XCTAssertEqual(candidate.sourceTier, .unknown)
        XCTAssertTrue(candidate.sourceTier.counts)
    }

    func testTheCheckAsksWhetherAnUnknownUploadersVideoIsACreatorsOwn() throws {
        var record = ClipRecord(id: "fg1-x", source: .init(root: "/r", relativePath: "Found/x.mp4", byteSize: 1, modified: .distantPast))
        let media = ClipRecord.Media(durationSeconds: 60, width: 640, height: 480)
        record.media = media
        let layout = ClipRecord.Sheet(layoutVersion: SheetLayout.version, columns: 4, rows: 3, timesSeconds: Array(stride(from: 0.0, to: 60, by: 5)), pages: 1, plan: .standard)
        let beat = Beat(id: "B001", line: 1, words: "American Airlines sold it hard in 2004", see: "A 2004 American Airlines TV commercial")
        let sheet = BeatSheet(beats: [beat], script: "")
        var origin = ClipRecord.Origin(url: "https://www.youtube.com/watch?v=Er8dOor4wCM")
        origin.tier = .media
        record.origin = origin
        let known = FoundCheck.prompt(record: record, media: media, layout: layout, brief: .aviation, beats: [beat], sheet: sheet)
        XCTAssertTrue(known.contains("creator_in_frame: false."), "a known source: never a creator")
        origin.tier = .unknown
        record.origin = origin
        let unknown = FoundCheck.prompt(record: record, media: media, layout: layout, brief: .aviation, beats: [beat], sheet: sheet)
        XCTAssertTrue(unknown.contains("creator_in_frame: true when this is a personal video"))
        XCTAssertTrue(unknown.contains("An old commercial, a news report, a newsreel"))
        // Every video says what kind it is; a still doesn't.
        XCTAssertTrue(unknown.contains("video_kind"))
        XCTAssertTrue(unknown.contains("spotter (an enthusiast filming aircraft"))
        record.sheet = layout
        let task = try FoundCheck.task(record: record, sheets: [], brief: .aviation, beats: [beat], sheet: sheet)
        XCTAssertTrue(task.schema.contains(#""video_kind":{"enum":["commercial","official","news","archive","interview","talk","footage","spotter","personal"]}"#))
        XCTAssertFalse(unknown.contains("—"))
        // The reply decides: a vlog is a creator's; an old commercial is footage.
        let vlog = try FoundCheck.reply(reply(issues: []).replacingOccurrences(of: "\"creator_in_frame\":false", with: "\"creator_in_frame\":true"),
                                        brief: .aviation, media: media, changes: [], frames: 12, beats: ["B001", "B002"])
        XCTAssertTrue(FoundCheck.looksLikeACreators(vlog))
        // Someone talking to camera is not enough (Simon, 2026-10-15): an interview is what a beat about a person wants.
        let interview = try FoundCheck.reply(reply(issues: []).replacingOccurrences(of: "\"kind\":\"b-roll\"", with: "\"kind\":\"talking-to-camera\"")
                                                .replacingOccurrences(of: "\"creator_in_frame\":false", with: "\"creator_in_frame\":false,\"video_kind\":\"interview\""),
                                             brief: .aviation, media: media, changes: [], frames: 12, beats: ["B001", "B002"])
        XCTAssertEqual(interview.videoKind, .interview)
        XCTAssertFalse(FoundCheck.looksLikeACreators(interview))
        // A spotter's clip or a creator's own video is, whoever put it up.
        for (kind, reason) in [("spotter", "The picture is a spotter's clip"), ("personal", "The picture is a creator's own video")] {
            let found = try FoundCheck.reply(reply(issues: []).replacingOccurrences(of: "\"creator_in_frame\":false", with: "\"creator_in_frame\":false,\"video_kind\":\"\(kind)\""),
                                             brief: .aviation, media: media, changes: [], frames: 12, beats: ["B001", "B002"])
            XCTAssertTrue(FoundCheck.looksLikeACreators(found), kind)
            XCTAssertEqual(FoundCheck.creatorReason(found), reason)
        }
        let ad = try FoundCheck.reply(reply(issues: ["obstructed"]).replacingOccurrences(of: "\"creator_in_frame\":false", with: "\"creator_in_frame\":false,\"video_kind\":\"commercial\""),
                                      brief: .aviation, media: media, changes: [], frames: 12, beats: ["B001", "B002"])
        XCTAssertEqual(ad.videoKind, .commercial)
        XCTAssertFalse(FoundCheck.looksLikeACreators(ad))
        XCTAssertEqual(ad.matches.map(\.fit), [.exact, .close], "a low-resolution old ad still fits")
    }

    func testTheFinderIsToldAnyonesRealFootageIsFineButNeverAVlogOrASpotter() {
        let beat = Beat(id: "B001", line: 1, words: "w", see: "A 2004 American Airlines commercial")
        var project = FindProject(name: "Test")
        project.sheet = BeatSheet(beats: [beat], script: "")
        let prompt = Hunter.prompt(beats: [beat], sheet: project.sheet!, project: project, listings: [], known: [])
        XCTAssertTrue(prompt.contains("anyone's upload of the real thing: an old commercial"))
        XCTAssertTrue(prompt.contains("Judge a video by what it shows, not by who posted it"))
        XCTAssertTrue(prompt.contains("personal videos (vlogs, reviews, trip reports, reactions, walkarounds"))
        XCTAssertFalse(prompt.contains("talking to camera"), "interviews are footage")
    }

    // MARK: In the hunt

    func testAProposalFromAStockLibraryIsNeverFetchedOrOffered() async throws {
        var project = FindProject(name: "Test")
        let sheet = BeatSheet(beats: [Beat(id: "B001", line: 1, words: "a", see: "A Ryanair 737")], script: "")
        project.sheet = sheet
        project.target = CoverageTarget(videos: 1, stills: 0)
        let getty = Hunter.Proposal(url: "https://www.gettyimages.co.uk/detail/video/ryanair/180580595", media: .video, beats: ["B001"], title: "Ryanair 737",
                                    publisher: "Getty Images", channel: nil, published: nil, sourceKind: "agency", why: "w", tier: 1, channelHandle: nil)
        let bbc = Hunter.Proposal(url: "https://www.bbc.co.uk/news/av/business-1", media: .video, beats: ["B001"], title: "Ryanair results",
                                  publisher: "BBC", channel: nil, published: nil, sourceKind: "broadcaster", why: "w", tier: 1, channelHandle: nil)
        let judged = FindRun.judged([getty, bbc], listings: [], sheet: sheet, sources: list)
        XCTAssertEqual(judged[0].blocked, "Stock library preview: Getty Images")
        XCTAssertNil(judged[1].blocked)
        let book = ProjectBook(project, store: FindProjects(library: Library(root: scratch("propose"))), events: { _ in })
        let ids = await book.propose(judged)
        XCTAssertEqual(ids, [Candidate.key(bbc.url)], "only the BBC's is fetched")
        let proposed = await book.project
        let candidate = try XCTUnwrap(proposed.candidate(Candidate.key(getty.url)))
        XCTAssertEqual(candidate.status, .skipped)
        XCTAssertEqual(candidate.blocked, "Stock library preview: Getty Images")
        XCTAssertEqual(candidate.problem, candidate.blocked)
        // Proposed again for another beat: still nothing to do.
        var again = judged[0]
        again.beats = ["B002"]
        let more = await book.propose([again])
        XCTAssertEqual(more, [])
    }

    func testABlockedClipIsNotAnOption() {
        var project = FindProject(name: "Test")
        project.sheet = BeatSheet(beats: [Beat(id: "B001", line: 1, words: "a", see: "A Ryanair 737")], script: "")
        project.target = CoverageTarget(videos: 1, stills: 0)
        var clip = Candidate(url: "https://www.youtube.com/watch?v=aaaaaaaaaaa", media: .video, beats: ["B001"])
        clip.status = .checked
        clip.tier = .media
        clip.matches = [Candidate.BeatMatch(beat: "B001", fit: .exact)]
        project.candidates = [clip]
        XCTAssertEqual(project.options(for: "B001").count, 1)
        XCTAssertTrue(project.gaps.isEmpty)
        project.candidates[0].blocked = FoundCheck.stockReason
        XCTAssertEqual(project.options(for: "B001").count, 0)
        XCTAssertEqual(project.gaps.map(\.id), ["B001"], "the beat is short again")
        // Candidates saved before this field still read.
        let encoded = try! JSONEncoder().encode(clip)
        var json = try! JSONSerialization.jsonObject(with: encoded) as! [String: Any]
        json["blocked"] = nil
        XCTAssertNil(try JSONDecoder().decode(Candidate.self, from: JSONSerialization.data(withJSONObject: json)).blocked)
    }

    // MARK: Clips found before

    func testClipsCheckedWithAnEarlierCheckAreCheckedAgain() async throws {
        var project = FindProject(name: "Test")
        project.sheet = BeatSheet(beats: [Beat(id: "B001", line: 1, words: "a", see: "A Ryanair 737"), Beat(id: "B002", line: 2, words: "b", see: "Dublin")], script: "")
        func clip(_ letter: Character, record: String?, fit: Candidate.Fit = .exact, beat: String = "B001") -> Candidate {
            var candidate = Candidate(url: "https://www.youtube.com/watch?v=\(String(repeating: letter, count: 11))", media: .video, beats: [beat])
            candidate.status = .checked
            candidate.recordId = record
            candidate.matches = [Candidate.BeatMatch(beat: beat, fit: fit)]
            return candidate
        }
        let v3 = clip("a", record: "r-v3")
        let v4 = clip("b", record: "r-v4")
        let unstamped = clip("c", record: "r-none")
        let loose = clip("d", record: "r-v3b", fit: .loose)
        var turnedDown = clip("e", record: "r-v3c")
        turnedDown.decision = .reject
        var blocked = clip("f", record: "r-v3d")
        blocked.blocked = FoundCheck.stockReason
        let otherBeat = clip("g", record: "r-v3e", beat: "B002")
        let noRecord = clip("h", record: nil)
        var notChecked = clip("i", record: "r-v3f")
        notChecked.status = .skipped
        let missing = clip("j", record: "r-gone")
        project.candidates = [v3, v4, unstamped, loose, turnedDown, blocked, otherBeat, noRecord, notChecked, missing]
        let versions = ["r-v3": "findgood.found.v3", "r-v4": FoundCheck.promptVersion, "r-none": "", "r-v3b": "findgood.found.v3", "r-v3c": "findgood.found.v3",
                        "r-v3d": "findgood.found.v3", "r-v3e": "findgood.found.v3", "r-v3f": "findgood.found.v3"]
        let all = FindRun.stale(in: project, only: nil) { versions[$0] }
        XCTAssertEqual(all, [v3.id, unstamped.id, otherBeat.id], "still offered, checked before v4, with a saved check")
        XCTAssertEqual(FindRun.stale(in: project, only: ["B001"]) { versions[$0] }, [v3.id, unstamped.id], "only the run's beats")
        // Back to fetched: the run checks them again from their saved sheets, nothing fetched.
        let book = ProjectBook(project, store: FindProjects(library: Library(root: scratch("recheck"))), events: { _ in })
        await book.recheck(all)
        let after = await book.project
        XCTAssertEqual(after.candidate(v3.id)?.status, .fetched)
        XCTAssertEqual(after.candidate(v3.id)?.recordId, "r-v3")
        XCTAssertEqual(after.candidate(v4.id)?.status, .checked)
        XCTAssertEqual(after.candidate(loose.id)?.status, .checked)
        // Once checked with v4 it is not stale again.
        var next = after
        for index in next.candidates.indices where next.candidates[index].status == .fetched { next.candidates[index].status = .checked }
        XCTAssertEqual(FindRun.stale(in: next, only: nil) { _ in FoundCheck.promptVersion }, [])
    }
}
