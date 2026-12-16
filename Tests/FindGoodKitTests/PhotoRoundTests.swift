import XCTest
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
@testable import FindGoodKit
import CutGoodCore

/// The photo round (Simon, 2026-10-09): one still-image round for a footage beat with nothing at all, before it
/// is given up on; originals only, big enough for the video, landscape first; gave_up still sent when nothing
/// usable turns up. Since 2026-10-15 every footage beat gets one, a backup beside its footage.
final class PhotoRoundTests: XCTestCase {
    let beats = ["B001", "B002", "B003", "B004"].enumerated().map { Beat(id: $1, line: $0 + 1, words: "w", see: "s") }

    func option(_ id: String, beat: String = "B001", fit: Candidate.Fit, media: Candidate.Media = .video, photoRound: Bool = false) -> Candidate {
        var candidate = Candidate(url: "https://example.org/\(id)", media: media, beats: [beat])
        candidate.status = .checked; candidate.tier = .media; candidate.recordId = id
        candidate.matches = [Candidate.BeatMatch(beat: beat, fit: fit)]
        candidate.checkedBeats = beats.map(\.id)
        if photoRound { candidate.photoRound = true }
        return candidate
    }

    func project(_ candidates: [Candidate], beats: [Beat]? = nil, quota: HuntQuota? = HuntQuota(own: 2, found: 2, total: 4)) -> FindProject {
        var project = FindProject(name: "Photos")
        project.sheet = BeatSheet(beats: beats ?? self.beats, script: "")
        project.candidates = candidates
        project.quota = quota
        project.quota?.roundsOver = true
        return project
    }

    // MARK: Which beats

    func testThePhotoRoundIsForEveryFootageBeatABackupWhereThereIsFootage() {
        var still = beats[3]
        still.want = .still
        var p = project([option("weak", beat: "B002", fit: .close), option("loose", beat: "B003", fit: .loose)],
                        beats: [beats[0], beats[1], beats[2], still])
        // Simon, 2026-10-15: "always have a picture for every beat… as a backup". B002 has one weak video: it gets a backup.
        // B003's loose clip counts for nothing. B004 wants a still: the rounds hunt those already.
        XCTAssertEqual(PhotoRound.beats(p, only: nil).map(\.id), ["B001", "B002", "B003"])
        XCTAssertEqual(PhotoRound.beats(p, only: nil).filter { PhotoRound.hasNoFootage($0, in: p) }.map(\.id), ["B001", "B003"],
                       "only these may have a tiny photo redrawn by AI")
        XCTAssertEqual(PhotoRound.beats(p, only: ["B003"]).map(\.id), ["B003"])
        // Your own B-roll counts as footage: a beat with one of your own gets a backup.
        p.quota?.ownHad = ["B001": 1]
        XCTAssertEqual(PhotoRound.beats(p, only: nil).map(\.id), ["B001", "B002", "B003"])
        XCTAssertFalse(PhotoRound.hasNoFootage(beats[0], in: p))
        // Given up on as unfilmable: no photo round.
        p.giveUp([Hunter.Unfilmable(beat: "B003", reason: "A clause of a document")])
        XCTAssertEqual(PhotoRound.beats(p, only: nil).map(\.id), ["B001", "B002"])
        // Once a hunt, and never for a Gather hunt (no quota).
        var q = project([])
        q.quota?.photosTried = ["B001", "B002"]
        XCTAssertEqual(PhotoRound.beats(q, only: nil).map(\.id), ["B003", "B004"])
        XCTAssertEqual(PhotoRound.beats(project([], quota: nil), only: nil).map(\.id), [])
        // Stills already found count: one still leaves room for one more, two leave none.
        let one = project([option("s", beat: "B001", fit: .exact, media: .still)])
        XCTAssertTrue(PhotoRound.beats(one, only: nil).map(\.id).contains("B001"))
        let two = project([option("s", beat: "B001", fit: .exact, media: .still), option("t", beat: "B001", fit: .close, media: .still)])
        XCTAssertFalse(PhotoRound.beats(two, only: nil).map(\.id).contains("B001"))
    }

    func testItSearchesTheReadingsInOrderThenTheSubject() {
        var beat = beats[0]
        beat.readings = [Beat.Reading(kind: .idea, subject: "a route map", queries: []),
                         Beat.Reading(kind: .context, subject: "Kingsford Smith Airport", queries: []),
                         Beat.Reading(kind: .literal, subject: "Qantas Boeing 707", queries: ["qantas 707"]),
                         Beat.Reading(kind: .broader, subject: "Qantas", queries: [])]
        beat.subject = BeatSubject(kind: .aircraft, name: "Boeing 707", mustShow: .specific)
        // Literal, broader, context, whatever order the sheet lists them in; never the idea; three searches at most.
        XCTAssertEqual(PhotoRound.queries(beat), ["Qantas Boeing 707", "Qantas", "Kingsford Smith Airport"])
        beat.readings = Array(beat.readings!.prefix(3))
        XCTAssertEqual(PhotoRound.queries(beat), ["Qantas Boeing 707", "Kingsford Smith Airport", "Boeing 707"], "then the subject's name")
        // Without readings: its subject's name, the words it's anchored on, then its search ideas.
        var plain = beats[1]
        plain.subject = BeatSubject(kind: .person, name: "Hudson Fysh", mustShow: .specific)
        plain.anchor = "Fysh"
        plain.queries = ["hudson fysh portrait", "Hudson Fysh"]
        XCTAssertEqual(PhotoRound.queries(plain), ["Hudson Fysh", "Fysh", "hudson fysh portrait"])
    }

    // MARK: Originals, size and shape

    func testCommonsGivesTheOriginalFileWithItsSizeAndLicence() throws {
        let json = """
        {"query":{"pages":{
          "11":{"title":"File:Qantas 707 small.jpg","index":2,"imageinfo":[{"url":"https://upload.wikimedia.org/wikipedia/commons/a/ab/Small.jpg",
                "descriptionurl":"https://commons.wikimedia.org/wiki/File:Small.jpg","width":640,"height":480,"mime":"image/jpeg"}]},
          "10":{"title":"File:Qantas 707 at Mascot.jpg","index":1,"imageinfo":[{"url":"https://upload.wikimedia.org/wikipedia/commons/c/cd/Qantas_707.jpg",
                "descriptionurl":"https://commons.wikimedia.org/wiki/File:Qantas_707.jpg","width":2400,"height":1600,"mime":"image/jpeg",
                "extmetadata":{"LicenseShortName":{"value":"CC BY-SA 2.0"},"Artist":{"value":"<a href=\\"x\\">Jane Smith</a>"}}}]},
          "12":{"title":"File:Diagram.svg","index":3,"imageinfo":[{"url":"https://upload.wikimedia.org/x.svg","width":4000,"height":3000,"mime":"image/svg+xml"}]}
        }}}
        """
        let photos = WikimediaCommons.parse(Data(json.utf8), query: "qantas 707")
        XCTAssertEqual(photos.map(\.title), ["Qantas 707 at Mascot.jpg", "Qantas 707 small.jpg"], "in the search's order, pictures only")
        XCTAssertEqual(photos[0].url, "https://upload.wikimedia.org/wikipedia/commons/c/cd/Qantas_707.jpg", "the original file, not a thumbnail")
        XCTAssertEqual(photos[0].width, 2400)
        XCTAssertEqual(photos[0].licence, "CC BY-SA 2.0")
        XCTAssertEqual(photos[0].artist, "Jane Smith")
        XCTAssertEqual(photos[0].credit, "Photo: Jane Smith, CC BY-SA 2.0, Wikimedia Commons")
        XCTAssertTrue(photos[0].row.contains("2400×1600"))
        // A thumbnail's address is turned back into its original's; a file page is known as one.
        XCTAssertEqual(WikimediaCommons.original(ofThumb: "https://upload.wikimedia.org/wikipedia/commons/thumb/c/cd/Qantas_707.jpg/800px-Qantas_707.jpg"),
                       "https://upload.wikimedia.org/wikipedia/commons/c/cd/Qantas_707.jpg")
        XCTAssertNil(WikimediaCommons.original(ofThumb: "https://upload.wikimedia.org/wikipedia/commons/c/cd/Qantas_707.jpg"))
        XCTAssertEqual(WikimediaCommons.fileName(ofPage: "https://commons.wikimedia.org/wiki/File:Qantas_707.jpg"), "File:Qantas_707.jpg")
        XCTAssertNil(WikimediaCommons.fileName(ofPage: "https://commons.wikimedia.org/wiki/Category:Qantas"))
        // The search request asks for the original's address and size.
        let request = WikimediaCommons.searchRequest("qantas 707", count: 16)
        XCTAssertTrue(request.url!.absoluteString.contains("iiprop=url%7Csize"))
    }

    func testAStillUnderTheMinimumIsRejectedAndOneTooThinOnceCroppedToo() {
        XCTAssertEqual(StillSize.defaultMinPixels, 1000)
        XCTAssertTrue(StillSize.usable(width: 1200, height: 800, min: 1000, picture: .landscape))
        XCTAssertFalse(StillSize.usable(width: 999, height: 700, min: 1000, picture: .landscape), "under 1000 on its long edge")
        // A portrait headshot is allowed: cropped to 16:9 it keeps its width.
        XCTAssertTrue(StillSize.usable(width: 800, height: 1200, min: 1000, picture: .landscape))
        // A thin strip is tiny once cropped to the frame.
        XCTAssertFalse(StillSize.usable(width: 1100, height: 200, min: 1000, picture: .landscape))
        XCTAssertEqual(StillSize.cropped(width: 2400, height: 1600, picture: .landscape).height, 1350)
        XCTAssertTrue(Fetcher.smallStillNote(900, 600, min: 1000).contains("900×600"))
        // The setting on this Mac (CutGood's), else 1000.
        let defaults = UserDefaults(suiteName: "findgood-photo-tests-\(UUID().uuidString)")!
        XCTAssertEqual(StillSize.minPixels(cutGood: defaults), 1000)
        defaults.set(1600, forKey: StillSize.settingKey)
        XCTAssertEqual(StillSize.minPixels(cutGood: defaults), 1600)
        XCTAssertEqual(StillSize.rareMinPixels(normal: 1000, cutGood: defaults), 600)
        defaults.set(700, forKey: StillSize.rareSettingKey)
        XCTAssertEqual(StillSize.rareMinPixels(normal: 1000, cutGood: defaults), 700)
    }

    func testAnOldSubjectTakesASmallerPhoto() {
        let sheet = BeatSheet(beats: beats, people: [Person(id: "fysh", name: "Hudson Fysh", role: "Qantas founder, chairman until 1966")], script: "")
        var old = beats[0]; old.words = "In 1971 the 747 arrived."
        var nineties = beats[1]; nineties.see = "A 1998 Ansett 767 at Melbourne"
        var now = beats[2]; now.words = "The 2019 order"
        var person = beats[3]; person.people = ["fysh"]
        XCTAssertEqual(StillSize.minPixels(for: old, sheet: sheet, normal: 1000, rare: 600), 600)
        XCTAssertEqual(StillSize.minPixels(for: nineties, sheet: sheet, normal: 1000, rare: 600), 800)
        XCTAssertEqual(StillSize.minPixels(for: now, sheet: sheet, normal: 1000, rare: 600), 1000)
        XCTAssertEqual(StillSize.minPixels(for: person, sheet: sheet, normal: 1000, rare: 600), 600, "the cast's role names 1966")
        XCTAssertEqual(StillSize.minPixels(for: beats[0], sheet: sheet, normal: 1000, rare: 600), 1000, "nothing says it is old")
        var historic = beats[0]; historic.see = "A vintage biplane on a dirt strip"
        XCTAssertEqual(StillSize.minPixels(for: historic, sheet: sheet, normal: 1000, rare: 600), 600)
        var decade = beats[0]; decade.readings = [Beat.Reading(kind: .literal, subject: "1960s Qantas 707", queries: [])]
        XCTAssertEqual(StillSize.latestYear(decade, sheet: sheet), 1969)
        XCTAssertEqual(StillSize.oldBecause(old, sheet: sheet), "names 1971")
        XCTAssertNil(StillSize.oldBecause(now, sheet: sheet))
    }

    func testAPortraitPhotoRanksAfterALandscapeOneForALandscapeVideo() {
        var p = project([option("portrait", fit: .exact, media: .still), option("landscape", fit: .close, media: .still)])
        p.picture = .landscape
        let sizes = ["portrait": (1200, 1800), "landscape": (2400, 1600)]
        let sent = GoodJunkWorker.stillsLast(p.options(for: "B001"), beat: beats[0], project: p, ownVideos: 0) { sizes[$0.recordId ?? ""] }
        XCTAssertEqual(sent.map(\.candidate.recordId), ["landscape", "portrait"])
        XCTAssertLessThan(StillSize.rank(width: 2400, height: 1600, picture: .landscape), StillSize.rank(width: 1200, height: 1800, picture: .landscape))
        XCTAssertEqual(StillSize.rank(width: 1200, height: 1800, picture: .portrait), 0, "a vertical video takes portraits first")
    }

    // MARK: Giving up

    func testGaveUpIsStillReportedWhenThePhotoRoundFindsNothing() {
        var p = project([])
        p.quota?.photosTried = ["B001"]
        let given = GoodJunkWorker.gaveUp(p, beats: [beats[0], beats[1]], own: [:])
        XCTAssertEqual(given.map(\.beat), ["B001", "B002"])
        XCTAssertEqual(given[0].reason, .nothing_found)
        XCTAssertTrue(given[0].note.contains("no photo either"), "after a photo round")
        XCTAssertFalse(given[1].note.contains("photo"))
        // A photo found: not given up on, and the log says so.
        p.candidates = [option("photo", fit: .close, media: .still, photoRound: true)]
        XCTAssertEqual(GoodJunkWorker.gaveUp(p, beats: [beats[0]], own: [:]), [])
        XCTAssertEqual(PhotoRound.outcome(beats[0], in: p, library: Library(root: FileManager.default.temporaryDirectory)),
                       "B001: found a photo (example.org).")
        XCTAssertEqual(PhotoRound.outcome(beats[1], in: p, library: Library(root: FileManager.default.temporaryDirectory)),
                       "B002: no photo either; given up.")
    }

    // MARK: The finder's request

    func testTheFinderIsAskedForOriginalStillsOnly() throws {
        let photo = WikimediaCommons.Photo(url: "https://upload.wikimedia.org/c/q.jpg", page: "https://commons.wikimedia.org/wiki/File:q.jpg",
                                           title: "Qantas 707", width: 2400, height: 1600, licence: "CC BY 2.0", artist: "J", query: "qantas 707")
        let p = project([])
        let prompt = PhotoRound.prompt(beats: [beats[0]], sheet: p.sheet!, project: p, photos: ["B001": [photo]], minPixels: ["B001": 600])
        XCTAssertTrue(prompt.contains("ORIGINAL image file"))
        XCTAssertTrue(prompt.contains("https://upload.wikimedia.org/c/q.jpg | Qantas 707 | 2400×1600"))
        XCTAssertTrue(prompt.contains("at least 600 pixels on the long edge (an old subject"))
        // Every proposal a still, two a beat at most.
        let reply = """
        {"proposals":[{"url":"https://a.org/1.jpg","media":"video","beats":["B001"],"level":"show","title":"1","publisher":"x","source_kind":"official","tier":1,"why":"y"},
        {"url":"https://a.org/2.jpg","media":"still","beats":["B001"],"level":"show","title":"2","publisher":"x","source_kind":"official","tier":1,"why":"y"},
        {"url":"https://a.org/3.jpg","media":"still","beats":["B001"],"level":"show","title":"3","publisher":"x","source_kind":"official","tier":1,"why":"y"}],
        "unfilmable":[{"beat":"B001","reason":"no"}],"searched":["q"]}
        """
        let task = PhotoRound.task(beats: [beats[0]], sheet: p.sheet!, project: p, photos: [:], minPixels: [:])
        let parsed = try task.parse(reply)
        XCTAssertEqual(parsed.proposals.map(\.url), ["https://a.org/1.jpg", "https://a.org/2.jpg"])
        XCTAssertTrue(parsed.proposals.allSatisfy { $0.media == .still })
        XCTAssertEqual(parsed.unfilmable, [], "the photo round never gives a beat up as unfilmable")
        // Without the finder, Commons' best stand in, landscape first.
        let tall = WikimediaCommons.Photo(url: "https://upload.wikimedia.org/c/t.jpg", page: "", title: "t", width: 1200, height: 1800, licence: nil, artist: nil, query: "q")
        let stand = PhotoRound.fromCommons(["B001": [tall, photo]], picture: .landscape)
        XCTAssertEqual(stand.map(\.url), [photo.url, tall.url])
        XCTAssertEqual(stand.first?.publisher, "Wikimedia Commons")
    }

    // MARK: The open web, as a backup (Simon, 2026-10-09: "use plain google images too as a backup")

    func testTheOpenWebIsTheSameRequestsLastAskWithEachPhotosPage() throws {
        let p = project([])
        let prompt = PhotoRound.prompt(beats: [beats[0]], sheet: p.sheet!, project: p, photos: [:], minPixels: ["B001": 1000])
        XCTAssertTrue(prompt.contains("Only for a beat where none of those has a usable photo: search the open web broadly"))
        XCTAssertTrue(prompt.contains("DIRECT address of the photo's image file"))
        XCTAssertTrue(prompt.contains("always give its page"))
        XCTAssertFalse(prompt.lowercased().contains("google"), "never Google Images")
        XCTAssertTrue(PhotoRound.schema.contains(#""page":{"type":"string"}"#))
        XCTAssertNoThrow(try JSONSerialization.jsonObject(with: Data(PhotoRound.schema.utf8)))
        // Each web photo keeps the page it is on; a page that is the file itself, or not a web address, isn't kept.
        let reply = """
        {"proposals":[{"url":"https://cdn.airliners.net/photos/airliners/1/2/3/123.jpg","media":"still","beats":["B001"],"level":"show","title":"Qantas 707",
        "publisher":"Jane Smith","source_kind":"web","tier":2,"page":"https://www.airliners.net/photo/Qantas/123","why":"2400×1600"},
        {"url":"https://a.org/2.jpg","media":"still","beats":["B001"],"level":"show","title":"2","publisher":"x","source_kind":"official","tier":1,"page":"https://a.org/2.jpg","why":"y"}],
        "unfilmable":[],"searched":["qantas 707 photo"]}
        """
        let parsed = try PhotoRound.task(beats: [beats[0]], sheet: p.sheet!, project: p, photos: [:], minPixels: [:]).parse(reply)
        XCTAssertEqual(parsed.proposals.map(\.page), ["https://www.airliners.net/photo/Qantas/123", nil])
        XCTAssertEqual(WebPhoto.site(page: parsed.proposals[0].page, file: parsed.proposals[0].url), "airliners.net")
        XCTAssertEqual(WebPhoto.site(page: nil, file: "https://www.jetphotos.com/full/5/1.jpg"), "jetphotos.com")
        XCTAssertNil(WebPhoto.site(page: "https://commons.wikimedia.org/wiki/File:q.jpg", file: "https://upload.wikimedia.org/c/q.jpg"), "Commons has its own credit")
    }

    func testAResizedWebCopyIsTriedAtItsFullSizeFirst() {
        XCTAssertEqual(WebPhoto.fullSize("https://history.example.com/wp-content/uploads/2019/05/qantas-707-300x200.jpg"),
                       "https://history.example.com/wp-content/uploads/2019/05/qantas-707.jpg")
        XCTAssertEqual(WebPhoto.fullSize("https://i0.wp.com/example.com/a.jpg?resize=300%2C200&ssl=1"), "https://i0.wp.com/example.com/a.jpg?ssl=1")
        XCTAssertEqual(WebPhoto.fullSize("https://news.example.com/img.jpg?w=640"), "https://news.example.com/img.jpg")
        XCTAssertNil(WebPhoto.fullSize("https://www.airliners.net/photo/123.jpg"), "nothing says it is resized")
        XCTAssertNil(WebPhoto.fullSize("https://upload.wikimedia.org/wikipedia/commons/thumb/c/cd/Q.jpg/800px-Q.jpg?w=800"), "Commons has its own way")
    }

    func testAWebPhotoMeetsTheSameSizeRules() {
        // The one check every fetched still meets, wherever it came from.
        var judge = Fetcher.Judge(sources: .builtIn)
        judge.picture = .landscape
        judge.stillMinPixels = 1000
        guard case .smallStill(let why)? = Fetcher.stillTooSmall(width: 900, height: 600, judge: judge) else { return XCTFail("too small") }
        XCTAssertTrue(why.contains("900×600"))
        XCTAssertNil(Fetcher.stillTooSmall(width: 2400, height: 1600, judge: judge))
        if case .smallStill? = Fetcher.stillTooSmall(width: 1100, height: 200, judge: judge) {} else { XCTFail("a thin strip is too small once cropped") }
        // Without a minimum, the old 400-pixel floor; an old subject's lower floor lets a smaller one through to be enhanced.
        if case .failed? = Fetcher.stillTooSmall(width: 399, height: 300, judge: nil) {} else { XCTFail("under 400 wide") }
        judge.stillMinPixels = 300
        XCTAssertNil(Fetcher.stillTooSmall(width: 420, height: 300, judge: judge))
        if case .failed? = Fetcher.stillTooSmall(width: 250, height: 200, judge: judge) {} else { XCTFail("under the floor") }
    }

    // MARK: Upscaling

    func testRealESRGANIsTheOnlyFaithfulUpscaleAndNeverLanczosAlone() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("findgood-upscale-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("Qantas 707.jpg")
        try Self.writeJPEG(width: 640, height: 480, to: file)
        let without = try await StillUpscale.upscale(file, below: 1000, tool: nil)
        XCTAssertNil(without, "no Real-ESRGAN on this Mac: left as it is, never resampled alone")
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
        XCTAssertEqual(StillUpscale.label(factor: 3, width: 640, height: 480), "Upscaled 3× from 640×480")
        XCTAssertEqual(StillUpscale.label(factor: 2.5, width: 768, height: 512), "Upscaled 2.5× from 768×512")
        XCTAssertFalse(StillUpscale.enabled(cutGood: UserDefaults(suiteName: "findgood-photo-tests-\(UUID().uuidString)")), "off unless set")
    }

    // MARK: AI enhance (Simon, 2026-10-09: automatically, for photos under 500 px)

    /// A stub enhancer: counts its calls and writes a bigger picture (or fails, as told).
    actor Calls { var count = 0; func add() { count += 1 } }
    func stub(_ calls: Calls, fail: Error? = nil, writes: Bool = true) -> StillEnhance {
        StillEnhance(engine: "Codex") { input, output, prompt in
            await calls.add()
            XCTAssertTrue(prompt.contains("Do not add, remove, move or invent"), "a faithful prompt")
            XCTAssertTrue(prompt.contains(output.path))
            if let fail { throw fail }
            if writes { try PhotoRoundTests.writeJPEG(width: 1920, height: 1371, to: output) }
        }
    }

    func folder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("findgood-enhance-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        return folder
    }

    func testEnhanceRunsOnlyUnder500PixelsAndOnlyForAnOldSubject() async throws {
        let folder = try folder(), calls = Calls()
        // 500 or more: as it is, never sent to Codex.
        let big = folder.appendingPathComponent("big.jpg")
        try Self.writeJPEG(width: 600, height: 400, to: big)
        let asItIs = await StillEnhance.run(big, old: true, with: stub(calls))
        XCTAssertEqual(asItIs, .asItIs)
        XCTAssertTrue(FileManager.default.fileExists(atPath: big.path))
        // Under 500 for a newer subject: left out, its file gone, never sent.
        let newer = folder.appendingPathComponent("newer.jpg")
        try Self.writeJPEG(width: 420, height: 300, to: newer)
        guard case .dropped(let why) = await StillEnhance.run(newer, old: false, with: stub(calls)) else { return XCTFail("dropped") }
        XCTAssertTrue(why.contains("420×300") && why.contains("only for an old subject"), why)
        XCTAssertFalse(FileManager.default.fileExists(atPath: newer.path))
        // No Codex on this Mac: left out too.
        let none = folder.appendingPathComponent("none.jpg")
        try Self.writeJPEG(width: 420, height: 300, to: none)
        guard case .dropped(let noCodex) = await StillEnhance.run(none, old: true, with: nil) else { return XCTFail("dropped") }
        XCTAssertTrue(noCodex.contains("can't be AI enhanced"), noCodex)
        let zero = await calls.count
        XCTAssertEqual(zero, 0)
        // Under 500 for an old subject: enhanced, labelled, the original kept beside it.
        let old = folder.appendingPathComponent("Qantas 707 1959.jpg")
        try Self.writeJPEG(width: 420, height: 300, to: old)
        guard case .enhanced(let done) = await StillEnhance.run(old, old: true, with: stub(calls)) else { return XCTFail("enhanced") }
        let one = await calls.count
        XCTAssertEqual(one, 1)
        XCTAssertEqual(done.label, "AI enhanced from 420×300")
        XCTAssertEqual(done.file.path, old.path, "the enhanced JPEG in its place")
        XCTAssertEqual(StillEnhance.size(done.file)?.0, 1920)
        XCTAssertEqual(done.madeWidth, 1920)
        XCTAssertTrue(FileManager.default.fileExists(atPath: done.original.path), "the original is kept beside it")
        XCTAssertEqual(done.original.lastPathComponent, ".Qantas 707 1959.original.jpg")
        XCTAssertEqual(StillEnhance.size(done.original)?.0, 420)
    }

    func testAFailedEnhanceDropsThePhotoAndNeverStopsTheHunt() async throws {
        let folder = try folder(), calls = Calls()
        for (fail, writes, words) in [(CodexVisionError.rateLimited("You've hit your usage limit") as Error?, true, "Codex hit its usage limit"),
                                      (CodexVisionError.failed("timed out after 180 s"), true, "timed out after 180 s"),
                                      (nil, false, "Codex made no bigger picture")] {
            let file = folder.appendingPathComponent("\(UUID().uuidString).jpg")
            try Self.writeJPEG(width: 420, height: 300, to: file)
            guard case .dropped(let why) = await StillEnhance.run(file, old: true, with: stub(calls, fail: fail, writes: writes)) else { return XCTFail("dropped") }
            XCTAssertEqual(why, "Couldn't AI enhance 420×300 (\(words)), so it's left out.")
            XCTAssertFalse(FileManager.default.fileExists(atPath: file.path), "the photo is gone")
            let left = try FileManager.default.contentsOfDirectory(atPath: folder.path)
            XCTAssertEqual(left, [], "no original left behind either")
        }
        // Codex itself, through the runner: one that never answers is stopped at its time limit; one signed out says so.
        let tools = folder.appendingPathComponent("tools", isDirectory: true)
        try FileManager.default.createDirectory(at: tools, withIntermediateDirectories: true)
        func fake(_ name: String, _ script: String) throws -> CodexInstallation {
            let url = tools.appendingPathComponent(name)
            try Data(("#!/bin/sh\n" + script).utf8).write(to: url)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
            return CodexInstallation(executable: url, environment: ProcessInfo.processInfo.environment, version: "0.160.0", supportsOutputFile: true)
        }
        let photo = folder.appendingPathComponent("p.jpg")
        try Self.writeJPEG(width: 420, height: 300, to: photo)
        let slow = StillEnhance.codex(try fake("slow", "sleep 30\n"), choice: .finder, timeout: 1)
        let started = Date()
        guard case .dropped(let slowWhy) = await StillEnhance.run(photo, old: true, with: slow) else { return XCTFail("dropped") }
        XCTAssertEqual(slowWhy, "Couldn't AI enhance 420×300 (timed out after 1 s), so it's left out.")
        XCTAssertLessThan(Date().timeIntervalSince(started), 15, "stopped, not waited out")
        try Self.writeJPEG(width: 420, height: 300, to: photo)
        let out = StillEnhance.codex(try fake("out", "echo 'Error: Not logged in. Run codex login.' >&2\nexit 1\n"), choice: .finder)
        guard case .dropped(let outWhy) = await StillEnhance.run(photo, old: true, with: out) else { return XCTFail("dropped") }
        XCTAssertTrue(outWhy.contains("Codex is signed out"), outWhy)
    }

    /// Seen live: Codex made the picture with its image tool, then threw it away and resized the photo with ffmpeg. What
    /// is kept is always the image tool's own picture, found by the session it printed; with none, the photo is left out.
    func testTheImageToolsOwnPictureIsKeptNeverAResizedCopy() async throws {
        let folder = try folder()
        let codexHome = folder.appendingPathComponent("codex-home", isDirectory: true), tools = folder.appendingPathComponent("tools", isDirectory: true)
        try FileManager.default.createDirectory(at: tools, withIntermediateDirectories: true)
        let made = tools.appendingPathComponent("made.png")
        try Self.writeJPEG(width: 1947, height: 808, to: made)
        let session = "01a11ccf-d69e-70c1-b5fb-9d6b0e770b49"
        func fake(_ script: String) throws -> CodexInstallation {
            let url = tools.appendingPathComponent("codex-\(UUID().uuidString)")
            try Data(("#!/bin/sh\n" + script).utf8).write(to: url)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
            var environment = ProcessInfo.processInfo.environment
            environment["CODEX_HOME"] = codexHome.path
            return CodexInstallation(executable: url, environment: environment, version: "0.160.0", supportsOutputFile: true)
        }
        // A resized copy where it was asked to save, and the image tool's picture in its session's folder: the tool's is kept.
        let good = try fake("""
        echo "session id: \(session)" >&2
        mkdir -p "$CODEX_HOME/generated_images/\(session)"
        cp "\(made.path)" "$CODEX_HOME/generated_images/\(session)/exec-1.png"
        sips -s format png -z 277 660 photo.jpg --out enhanced.png >/dev/null 2>&1
        echo done
        """)
        let photo = folder.appendingPathComponent("p.jpg")
        try Self.writeJPEG(width: 330, height: 137, to: photo)
        guard case .enhanced(let done) = await StillEnhance.run(photo, old: true, with: StillEnhance.codex(good, choice: .finder)) else { return XCTFail("enhanced") }
        XCTAssertEqual(done.madeWidth, 1947, "the image tool's picture, not the 660-pixel resize")
        XCTAssertEqual(done.label, "AI enhanced from 330×137")
        // Only a resize, no picture from the image tool: left out.
        try Self.writeJPEG(width: 330, height: 137, to: photo)
        let resized = try fake("echo 'session id: 99999999-2222-3333-4444-555555555555' >&2\nsips -s format png -z 797 1920 photo.jpg --out enhanced.png >/dev/null 2>&1\n")
        guard case .dropped(let why) = await StillEnhance.run(photo, old: true, with: StillEnhance.codex(resized, choice: .finder)) else { return XCTFail("dropped") }
        XCTAssertEqual(why, "Couldn't AI enhance 330×137 (Codex made no picture with its image tool), so it's left out.")
        XCTAssertEqual(StillEnhance.session("OpenAI Codex v0.160.0\n--------\nworkdir: /tmp\nsession id: \(session)\n"), session)
    }

    func testTheOldSubjectFloorIs300WhileEnhancingAndCodexIsAskedFaithfully() {
        let sheet = BeatSheet(beats: beats, script: "")
        var old = beats[0]; old.words = "In 1959 the 707 arrived."
        var nineties = beats[1]; nineties.see = "A 1998 Ansett 767"
        XCTAssertTrue(StillSize.isOld(old, sheet: sheet))
        XCTAssertFalse(StillSize.isOld(nineties, sheet: sheet))
        XCTAssertEqual(StillSize.minPixels(for: old, sheet: sheet, normal: 1000, rare: 600, enhancing: true), 300)
        XCTAssertEqual(StillSize.minPixels(for: old, sheet: sheet, normal: 1000, rare: 600, enhancing: false), 600, "without enhancing, 600 as before")
        XCTAssertEqual(StillSize.minPixels(for: nineties, sheet: sheet, normal: 1000, rare: 600, enhancing: true), 800, "only the old tier goes lower")
        XCTAssertTrue(StillEnhance.enabled(cutGood: UserDefaults(suiteName: "findgood-photo-tests-\(UUID().uuidString)")), "on unless set off")
        // The run's own floor follows whether an enhancer is there.
        var options = FindRun.Options()
        options.stillMinPixels = 1000; options.stillMinPixelsRare = 600
        options.enhancer = StillEnhance(engine: "Codex") { _, _, _ in }
        let run = FindRun(library: Library(root: FileManager.default.temporaryDirectory), options: options)
        XCTAssertEqual(run.least(for: old, sheet: sheet), 300)
        options.enhanceRare = false
        XCTAssertEqual(FindRun(library: run.library, options: options).least(for: old, sheet: sheet), 600)
        // codex exec with its image tool on, in the scratch folder, the photo attached, the prompt from stdin.
        let args = StillEnhance.arguments(input: URL(fileURLWithPath: "/tmp/s/photo.jpg"), folder: URL(fileURLWithPath: "/tmp/s"),
                                          choice: AIChoice(.codex, "gpt-6-sol", .medium))
        XCTAssertEqual(args, ["exec", "--skip-git-repo-check", "--enable", "image_generation", "-C", "/tmp/s", "-s", "workspace-write",
                              "-m", "gpt-6-sol", "-c", "model_reasoning_effort=medium", "-i", "/tmp/s/photo.jpg", "-"])
        let prompt = StillEnhance.prompt(output: URL(fileURLWithPath: "/tmp/s/enhanced.png"), width: 420, height: 300)
        XCTAssertTrue(prompt.contains("about 1920 pixels wide"))
        XCTAssertTrue(prompt.contains("registration"))
        XCTAssertTrue(prompt.contains("Only sharpen, denoise"))
    }

    func testTheEnhancedLabelGoesWithThePhotoAndRealPhotosComeFirst() {
        let real = option("real", fit: .close, media: .still, photoRound: true)
        var ai = option("ai", fit: .exact, media: .still, photoRound: true)
        ai.upscaled = StillEnhance.label(width: 420, height: 300)
        XCTAssertTrue(ai.aiEnhanced)
        XCTAssertFalse(real.aiEnhanced)
        var p = project([ai, real])
        p.picture = .landscape
        let sent = GoodJunkWorker.stillsLast(p.options(for: "B001"), beat: beats[0], project: p, ownVideos: 0)
        XCTAssertEqual(sent.map(\.candidate.recordId), ["real", "ai"], "a real photo before an AI-enhanced one")
        let only = project([ai])
        XCTAssertEqual(PhotoRound.outcome(beats[0], in: only, library: Library(root: FileManager.default.temporaryDirectory)),
                       "B001: found a photo (example.org, AI enhanced from 420×300).")
    }

    static func writeJPEG(width: Int, height: Int, to url: URL) throws {
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(CGColor(red: 0.2, green: 0.4, blue: 0.8, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let image = context.makeImage()!
        let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw FindGoodError.invalid("couldn't write the test picture") }
    }
}
