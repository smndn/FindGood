import XCTest
@testable import FindGoodKit
import CutGoodCore

/// Source tiers: how a channel or site is judged, what it means for coverage and ranking, how
/// the finder sees it, and what the source list learns. Nothing here reaches a real site.
final class SourceTierTests: XCTestCase {
    let list = SourceList.builtIn

    func scratch(_ name: String) -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("findgood-\(name)-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    func youTube(_ title: String, channel: String?, handle: String? = nil, id: String? = nil, verified: Bool? = nil) -> SourceList.Identity {
        SourceList.Identity(url: "https://www.youtube.com/watch?v=Er8dOor4wCM", title: title, channel: channel, channelId: id, handle: handle, verified: verified)
    }

    // MARK: Rules

    func testAListedChannelTakesItsTier() {
        let bbc = list.judge(youTube("Qantas grounds its 747s", channel: "BBC News", handle: "@BBCNews", verified: true))
        XCTAssertEqual(bbc.tier, .media)
        XCTAssertEqual(bbc.reason, "Listed: BBC News (broadcaster)")
        // Listed by name only: the name yt-dlp reports is enough.
        XCTAssertEqual(list.judge(youTube("Sydney Airport chaos", channel: "7NEWS Australia")).tier, .media)
        // An archive, by handle, whatever the channel calls itself today.
        XCTAssertEqual(list.judge(youTube("Qantas 1958", channel: "British Pathe", handle: "@britishpathe")).tier, .media)
        // A listed channel keeps its tier even with a creator word in the title.
        XCTAssertEqual(list.judge(youTube("The A380 explained", channel: "DW News", handle: "@DWNews")).tier, .media)
        // Sites: a subdomain of a listed one, and the Moving Image Archive.
        XCTAssertEqual(list.judge(.init(url: "https://www.abc.net.au/news/2020-07-22/qantas-747-farewell/12345")).tier, .media)
        XCTAssertEqual(list.judge(.init(url: "https://www.movingimagearchive.com/sources/qantas-1950-abc")).tier, .media)
        XCTAssertEqual(list.judge(.init(url: "https://commons.wikimedia.org/wiki/File:Qantas.jpg")).tier, .institution)
        XCTAssertEqual(list.judge(.init(url: "https://www.atsb.gov.au/media/news-items/2020/x")).tier, .institution, "a government site is Tier 2 unlisted")
    }

    /// Simon, 2026-10-15: two spotters' clips the finder had itself called creators' were counted for a Tiger Airways beat.
    func testAYouTubeVideoTheFinderCallsACreatorsIsACreatorsWhateverItsTitle() {
        var spotter = youTube("Tiger Airways Airbus A 320 Take off / Landing at Airbus Plant Hamburg Finkenwerder", channel: "inselvideo",
                              handle: "@inselvideo", verified: true)
        XCTAssertEqual(list.judge(spotter, organisations: ["Tiger Airways"]).tier, .unknown, "its title has no creator's words")
        spotter.sourceKind = "creator"
        let verdict = list.judge(spotter, organisations: ["Tiger Airways"])
        XCTAssertEqual(verdict.tier, .creator)
        XCTAssertEqual(verdict.reason, "The finder calls it a creator's video: inselvideo")
        // The subject's own verified channel, a listed channel and a site are judged as before.
        var own = youTube("Tiger Airways TV Commercial", channel: "Tiger Airways", verified: true)
        own.sourceKind = "creator"
        XCTAssertEqual(list.judge(own, organisations: ["Tiger Airways"]).tier, .media)
        var bbc = youTube("Tiger Airways grounded", channel: "BBC News", handle: "@BBCNews")
        bbc.sourceKind = "creator"
        XCTAssertEqual(list.judge(bbc).tier, .media)
    }

    func testAnUnknownChannelIsUnknownJudgedByItsPictureUnlessItIsTheSubjectsOwnVerifiedChannel() {
        let orgs = ["Virgin Atlantic", "Boeing 787-9"]
        let own = list.judge(youTube("Our new Upper Class Suite", channel: "Virgin Atlantic", handle: "@virginatlantic", verified: true), organisations: orgs)
        XCTAssertEqual(own.tier, .media)
        XCTAssertTrue(own.reason.contains("Virgin Atlantic's own verified channel"), own.reason)
        // The same name without the badge could be anyone's.
        XCTAssertEqual(list.judge(youTube("Our new Upper Class Suite", channel: "Virgin Atlantic", verified: false), organisations: orgs).tier, .unknown)
        // The badge alone is not enough.
        let badge = list.judge(youTube("Virgin Atlantic Upper Class", channel: "Sam Chui", handle: "@SamChui", verified: true), organisations: orgs)
        XCTAssertEqual(badge.tier, .unknown, "unlisted, so fetched and judged by what it shows (Simon, 2026-10-12, 2026-10-17)")
        XCTAssertEqual(badge.reason, "YouTube channel nobody listed: Sam Chui; judged by what it shows")
        XCTAssertTrue(SourceTier.unknown.counts, "an unknown uploader's clip counts once the check has looked at it")
        XCTAssertFalse(SourceTier.creator.counts)
        // "Boeing" is named inside "Boeing 787-9"; a channel adding a company word still matches.
        XCTAssertEqual(list.judge(youTube("787 first flight", channel: "Boeing Commercial Airplanes", verified: true), organisations: ["Boeing 787-9"]).tier, .media)
        XCTAssertEqual(list.judge(youTube("787 first flight", channel: "Boeing Spotter Dan", verified: true), organisations: ["Boeing 787-9"]).tier, .unknown)
        // An unknown site named after the subject is its own; another unknown site is not.
        XCTAssertEqual(list.judge(.init(url: "https://www.virgin-atlantic.com/media"), organisations: ["Virgin Atlantic"]).tier, .media,
                       "the subject's own site, dashes and all")
        XCTAssertEqual(list.judge(youTube("IndiGo A321neo delivery", channel: "IndiGo Airlines", verified: true), organisations: ["Indigo Partners"]).tier, .unknown,
                       "another company sharing a word of the name is not the subject")
        XCTAssertEqual(list.judge(.init(url: "https://media.rex.com.au/videos/1", sourceKind: "official"), organisations: ["Rex Airlines"]).tier, .institution,
                       "under four letters never matches; the finder's word makes it Tier 2 at most")
        XCTAssertEqual(list.judge(.init(url: "https://news.indigopartners.com/franke"), organisations: ["Indigo Partners"]).tier, .media)
        XCTAssertEqual(list.judge(.init(url: "https://someblog.net/post", sourceKind: "creator")).tier, .creator)
        XCTAssertEqual(list.judge(.init(url: "https://vimeo.com/12345", channel: "Some Filmmaker", sourceKind: "official")).tier, .unknown,
                       "an unknown account on a video host is unknown whatever the finder says: its picture decides")
        XCTAssertEqual(list.judge(.init(url: "https://someblog.net/post")).tier, .unknown, "an unknown site: judged by its picture")
        XCTAssertEqual(SourceTier.legacy("re-upload"), .unknown, "a re-upload is judged by its picture")
        XCTAssertEqual(SourceTier.legacy("creator"), .creator)
    }

    func testCreatorWordsInATitleForceTheCreatorTier() {
        let orgs = ["Qantas"]
        for title in ["Qantas A380 Business Class Review", "I flew Qantas First to London", "QANTAS TRIP REPORT | SYD-LHR", "Qantas lounge vlog",
                      "POV: landing in Sydney", "Qantas First Class Experience", "Unboxing the Qantas amenity kit"] {
            let verdict = list.judge(youTube(title, channel: "Qantas Airways", verified: true), organisations: orgs)
            XCTAssertEqual(verdict.tier, .creator, title)
            XCTAssertTrue(verdict.reason.hasPrefix("Reads like a creator's video"), verdict.reason)
        }
        XCTAssertNil(SourceList.creatorWords("Qantas reviews its fleet plan"), "a company reviewing something is news, not a review")
        XCTAssertNil(SourceList.creatorWords("Tourism Australia campaign"), "'tour' inside 'Tourism' is no tour")
        XCTAssertEqual(SourceList.creatorWords("My first time in Qantas First"), "my first")
    }

    func testKeepsAreLearnedAndRejectsDenied() {
        var list = SourceList.builtIn
        let spotter = youTube("Qantas 747 last landing", channel: "YSSY Spotting", handle: "@yssyspotting", id: "UCspotter0000000000000aa", verified: false)
        XCTAssertEqual(list.judge(spotter).tier, .unknown, "an unknown channel: its picture decides (Simon, 2026-10-12)")
        // Turned down: denied, and said so.
        XCTAssertTrue(list.learn(spotter, decision: .reject, tier: .creator))
        XCTAssertFalse(list.learn(spotter, decision: .reject, tier: .creator), "once")
        XCTAssertEqual(list.judge(spotter).reason, "Turned down before: YSSY Spotting")
        // A Tier 1 source turned down once is not denied: the clip was wrong, not the channel.
        let bbc = youTube("x", channel: "BBC News", handle: "@BBCNews")
        XCTAssertFalse(list.learn(bbc, decision: .reject, tier: .media))
        // Kept after all: learned at Tier 2 (not verified, the finder never called it news), and off the denylist.
        XCTAssertTrue(list.learn(spotter, decision: .keep, tier: .creator))
        XCTAssertTrue(list.denied.isEmpty)
        let learned = list.judge(spotter)
        XCTAssertEqual(learned.tier, .institution)
        XCTAssertEqual(learned.reason, "Learned from a keep: YSSY Spotting")
        // A verified one kept is learned at Tier 1; a listed one kept changes nothing.
        let local = youTube("Rex Saab 340 retirement", channel: "Riverina Local News", handle: "@riverinanews", id: "UClocal00000000000000000a", verified: true)
        XCTAssertTrue(list.learn(local, decision: .keep, tier: .creator))
        XCTAssertEqual(list.judge(local).tier, .media)
        XCTAssertFalse(list.learn(bbc, decision: .keep, tier: .media))
        XCTAssertEqual(list.learned.map(\.kind), ["learned", "learned"])
    }

    func testTheListIsKeptInTheLibraryAndGainsNewBuiltIns() throws {
        let library = Library(root: scratch("sources"))
        let fresh = try library.sources()
        XCTAssertEqual(fresh, .builtIn)
        XCTAssertTrue(FileManager.default.fileExists(atPath: library.sourcesURL.path))
        // A list from before: what's in it stays, built-ins it lacks are added.
        var old = SourceList(channels: [.init("@mychannel", "Mine", tier: .institution)], learned: [.init("UCx", "Kept", tier: .media)])
        old.version = 0
        try old.save(library.sourcesURL)
        let updated = try library.sources()
        XCTAssertEqual(updated.version, SourceList.currentVersion)
        XCTAssertEqual(updated.channels.first?.id, "@mychannel")
        XCTAssertTrue(updated.channels.contains { $0.id == "@BBCNews" })
        XCTAssertEqual(updated.learned.map(\.id), ["UCx"])
        // A hand-edited file missing lists still reads.
        try Data(#"{"version":1,"channels":[{"id":"@x","name":"X","tier":2}]}"#.utf8).write(to: library.sourcesURL)
        XCTAssertEqual(try library.sources().channels.map(\.id), ["@x"])
        // Learning through the library saves it.
        XCTAssertTrue(library.learnSource(youTube("t", channel: "Nobody", id: "UCnobody"), decision: .reject, tier: .creator))
        XCTAssertEqual(try SourceList.load(library.sourcesURL).denied.map(\.id), ["UCnobody"])
    }

    // MARK: Coverage and ranking

    func checked(_ url: String, fit: Candidate.Fit, tier: SourceTier?, kind: String? = nil) -> Candidate {
        var candidate = Candidate(url: url, media: .video, beats: ["B001"])
        candidate.status = .checked
        candidate.tier = tier
        candidate.sourceKind = kind
        candidate.matches = [Candidate.BeatMatch(beat: "B001", fit: fit)]
        return candidate
    }

    func testCreatorsAreFlaggedNotCounted() {
        var project = FindProject(name: "Test")
        let beat = Beat(id: "B001", line: 1, words: "Qantas retired its last 747", see: "The last Qantas 747 taking off", match: ["Qantas"])
        project.sheet = BeatSheet(beats: [beat], script: "")
        project.target = CoverageTarget(videos: 2, stills: 0)
        project.candidates = [
            checked("https://www.youtube.com/watch?v=aaaaaaaaaaa", fit: .exact, tier: .creator),
            checked("https://www.youtube.com/watch?v=bbbbbbbbbbb", fit: .close, tier: .media),
            checked("https://www.youtube.com/watch?v=ccccccccccc", fit: .exact, tier: .institution),
            // From before tiers: the finder's label decides. A re-upload is an unknown uploader, judged by its picture (2026-10-12).
            checked("https://www.youtube.com/watch?v=ddddddddddd", fit: .exact, tier: nil, kind: "re-upload")
        ]
        // Fit first, then trust; creators are never options at all, an unknown uploader's checked clip is.
        XCTAssertEqual(project.options(for: "B001").map { $0.candidate.url.suffix(11) }, ["ccccccccccc", "ddddddddddd", "bbbbbbbbbbb"])
        let coverage = project.coverage(beat)
        XCTAssertEqual(coverage.videos, 3, "everything but the creator's counts")
        XCTAssertTrue(coverage.met)
        project.candidates.removeAll { $0.url.hasSuffix("ccccccccccc") || $0.url.hasSuffix("ddddddddddd") }
        XCTAssertEqual(project.coverage(beat).videos, 1)
        XCTAssertEqual(project.gaps.map(\.id), ["B001"], "creators never make a beat covered, so the hunt keeps looking")
        XCTAssertEqual(SourceTier.legacy("official"), .media)
        XCTAssertEqual(SourceTier.legacy(nil), .institution)
    }

    func testCreatorsAreNeverProposedFetchedOrCounted() async throws {
        var project = FindProject(name: "Test")
        project.sheet = BeatSheet(beats: [Beat(id: "B001", line: 1, words: "a", see: "A Qantas 747")], script: "")
        project.target = CoverageTarget(videos: 1, stills: 0)
        // A creator clip in the library from before: never offered, never counted.
        project.candidates = [checked("https://www.youtube.com/watch?v=aaaaaaaaaaa", fit: .exact, tier: .creator)]
        project.quota = HuntQuota(own: 2, found: 2, total: 4)
        XCTAssertTrue(project.options(for: "B001").isEmpty)
        XCTAssertTrue(project.hasNoOptions(project.sheet!.beats[0]))
        XCTAssertEqual(project.gaps.map(\.id), ["B001"])
        // The finder proposes a creator's video anyway: kept on the record, never fetched.
        let creator = Hunter.Proposal(url: "https://www.youtube.com/watch?v=eeeeeeeeeee", media: .video, beats: ["B001"], title: "Qantas 747 review",
                                      publisher: nil, channel: "Plane Pal", published: nil, sourceKind: "creator", why: "w", tier: 3, channelHandle: "@planepal")
        let judged = FindRun.judged([creator], listings: [], sheet: project.sheet!, sources: list)
        XCTAssertEqual(judged[0].verdict?.tier, .creator)
        let book = ProjectBook(project, store: FindProjects(library: Library(root: scratch("creators"))), events: { _ in })
        let ids = await book.propose(judged)
        XCTAssertEqual(ids, [], "nothing to fetch")
        let left = await book.project.candidate(Candidate.key(creator.url))
        XCTAssertEqual(left?.status, .skipped)
        XCTAssertEqual(left?.problem?.hasPrefix("Left on the web: creators aren't a source"), true)
        XCTAssertEqual(Fetcher.Judge(sources: list).creatorsToo, false)
    }

    // MARK: The finder's view

    func testListingsCarryTheChannelAndTheirTier() {
        let lines = """
        {"id":"Er8dOor4wCM","title":"Qantas farewells its last 747","channel":"ABC News (Australia)","channel_id":"UCVgO39Bk5sMo66-6o6Spn6Q","uploader_id":"@abcnewsaustralia","channel_is_verified":true,"duration":125,"view_count":48000}
        {"id":"Xr8dOor4wCM","title":"Qantas 747 Business Class Review","channel":"Plane Pal","uploader_id":"@planepal","duration":900}
        {"id":"tooshort","title":"Not a video id"}
        """
        let listings = Hunter.listings(lines, query: "qantas 747 farewell")
        XCTAssertEqual(listings.count, 2)
        XCTAssertEqual(listings[0].channelId, "UCVgO39Bk5sMo66-6o6Spn6Q")
        XCTAssertEqual(listings[0].handle, "@abcnewsaustralia")
        XCTAssertEqual(listings[0].verified, true)
        var judged = listings
        for index in judged.indices { judged[index].tier = list.judge(judged[index].identity, organisations: ["Qantas"]).tier }
        XCTAssertEqual(judged.map(\.tier), [.media, .creator], "a review's title makes it a creator's")
        XCTAssertEqual(judged[0].row,
                       "- https://www.youtube.com/watch?v=Er8dOor4wCM | Qantas farewells its last 747 | ABC News (Australia) (@abcnewsaustralia, verified) | known | 2:05 | 48000 views")
        XCTAssertTrue(judged[1].row.contains("| Plane Pal (@planepal) | personal or spotter |"), "never shown to the finder, but said for what it is")
        // A channel's own search lists its videos with the channel on the playlist only: the scope fills in the handle.
        let scoped = Hunter.listings(#"{"id":"Er8dOor4wCM","title":"A380 farewell","playlist_channel":"Qantas","playlist_channel_id":"UCq"}"#,
                                     query: "@qantas: a380 farewell", scope: "@qantas")
        XCTAssertEqual(scoped.first?.channel, "Qantas")
        XCTAssertEqual(scoped.first?.handle, "@qantas")
        XCTAssertEqual(list.judge(scoped[0].identity).tier, .media)
        XCTAssertEqual(Hunter.channelSearchURL(handle: "qantas", query: "a380 farewell"), "https://www.youtube.com/@qantas/search?query=a380%20farewell")
    }

    func testTheFinderSeesTiersSubjectsAndNewsrooms() {
        var project = FindProject(name: "Test")
        var beat = Beat(id: "B001", line: 1, words: "Bill Franke, the Indigo Partners founder, bought into Qantas", see: "Bill Franke", match: ["Qantas"],
                        people: ["bill-franke"], queries: ["bill franke interview"])
        beat.subject = BeatSubject(kind: .person, name: "Bill Franke", personIds: ["bill-franke"], mustShow: .specific)
        beat.anchor = "Bill Franke"
        let sheet = BeatSheet(beats: [beat], people: [Person(id: "bill-franke", name: "Bill Franke", aliases: ["William Franke"], role: "founder of Indigo Partners")],
                              script: "")
        project.sheet = sheet
        let listing = Hunter.Listing(id: "Er8dOor4wCM", title: "Bill Franke on Frontier", channel: "CNBC", duration: 300, query: "bill franke interview",
                                     handle: "@CNBC", verified: true, tier: .media)
        let prompt = Hunter.prompt(beats: [beat], sheet: sheet, project: project, listings: [listing], known: [])
        XCTAssertTrue(prompt.contains("Results (address | title | channel (@handle, verified) | known or unlisted | length | views):\n- https://www.youtube.com/watch?v=Er8dOor4wCM | Bill Franke on Frontier | CNBC (@CNBC, verified) | known | 5:00"))
        XCTAssertTrue(prompt.contains("Judge a video by what it shows, not by who posted it"))
        XCTAssertTrue(prompt.contains("Judge each result by its title and what it would show, not by its channel"))
        XCTAssertTrue(prompt.contains("at most 3 proposals a beat, best first"))
        XCTAssertTrue(prompt.contains("anyone's upload of the real thing"), "anyone's real footage is offered, judged by what it shows")
        XCTAssertTrue(prompt.contains("Two things are never used, whoever posts them"))
        XCTAssertTrue(prompt.contains("MUST SHOW (person, specific): Bill Franke (also William Franke; founder of Indigo Partners): their face: an interview, a press photo, a conference, or a named lower-third"))
        XCTAssertTrue(prompt.contains("lands on the words: \"Bill Franke\""))
        XCTAssertTrue(prompt.contains("- Qantas: https://www.qantasnewsroom.com.au/ | site:qantas.com (newsroom OR press OR media) video | YouTube @qantas"))
        XCTAssertTrue(prompt.contains(FindProject.defaultPrompt))
        XCTAssertFalse(prompt.contains("ranks with YouTube"))
        XCTAssertTrue(Hunter.schema.contains(#""tier":{"enum":[1,2]}"#) && Hunter.schema.contains(#""channel_handle""#))
        XCTAssertEqual(Hunter.promptVersion, "findgood.hunt.v7")

        let reply = """
        {"proposals":[{"url":"https://www.youtube.com/watch?v=Er8dOor4wCM","media":"video","beats":["B001"],"title":"T","publisher":"CNBC","source_kind":"news","tier":"1","channel_handle":"CNBC","why":"w"},
                      {"url":"https://www.youtube.com/watch?v=Xr8dOor4wCM","media":"video","beats":["B001"],"title":"Bill Franke reacts","publisher":"Fan","source_kind":"official","tier":1,"why":"w"}],"searched":[]}
        """
        let parsed = try! Hunter.parse(reply, beats: ["B001"])
        XCTAssertEqual(parsed.proposals.map(\.tier), [1, 1])
        XCTAssertEqual(parsed.proposals[0].channelHandle, "@CNBC")
        // The finder's tier is a claim: FindGood judges each from its own listing, or from what it was told.
        let judged = FindRun.judged(parsed.proposals, listings: [listing], sheet: sheet, sources: list)
        XCTAssertEqual(judged.map { $0.verdict?.tier }, [.media, .creator])
        XCTAssertEqual(judged[0].verified, true)
    }

    func testTheLastOfTheSearchesIsInsideTheSubjectsOwnChannel() {
        let beat = Beat(id: "B001", line: 1, words: "w", see: "s", match: ["Qantas", "Boeing 747-400"], queries: ["qantas 747 farewell", "qantas 747 last flight", "vh-oej"])
        let searches = FindRun.youTubeSearches(beat, tried: [], sources: list, organisations: SourceList.organisations(beat, sheet: nil))
        XCTAssertEqual(searches.count, 3, "never more than three a round")
        XCTAssertEqual(searches[0], .init(query: "qantas 747 farewell", scope: nil, tried: "qantas 747 farewell"))
        XCTAssertEqual(searches[1], .init(query: "qantas 747 last flight", scope: nil, tried: "qantas 747 last flight"))
        XCTAssertEqual(searches[2], .init(query: "vh-oej", scope: "@qantas", tried: "@qantas: vh-oej"), "an idea not searched across YouTube this round")
        // Tried already: ordinary searches.
        XCTAssertEqual(FindRun.youTubeSearches(beat, tried: ["@qantas: vh-oej"], sources: list, organisations: ["Qantas"]).map(\.scope), [nil, nil, nil])
        // No known channel: as before.
        let plain = Beat(id: "B002", line: 2, words: "w", see: "s", match: ["Rex"], queries: ["a", "b", "c"])
        XCTAssertEqual(FindRun.youTubeSearches(plain, tried: [], sources: list, organisations: ["Rex"]).map(\.query), ["a", "b", "c"])
        XCTAssertEqual(list.channelSearch(for: ["BBC News"])?.handle, "@BBCNews", "a broadcaster the beat names has its channel searched too")
    }

    // MARK: Fetching

    func testTheSitesOwnLookDecidesTheTier() {
        let object: [String: Any] = ["webpage_url": "https://www.youtube.com/watch?v=Er8dOor4wCM", "title": "Qantas Business Class Review", "uploader": "Plane Pal",
                                     "channel": "Plane Pal", "channel_id": "UCpal", "uploader_id": "@planepal", "channel_is_verified": true,
                                     "channel_follower_count": 120000, "duration": 600]
        let info = Fetcher.info(object, url: "https://youtu.be/Er8dOor4wCM")
        XCTAssertEqual(info.channelId, "UCpal")
        XCTAssertEqual(info.handle, "@planepal")
        XCTAssertEqual(info.verified, true)
        XCTAssertEqual(info.followers, 120000)
        var candidate = Candidate(url: "https://youtu.be/Er8dOor4wCM", media: .video, beats: ["B001"])
        candidate.sourceKind = "official"
        let verdict = Fetcher.Judge(sources: list, organisations: ["Qantas"]).verdict(info, candidate: candidate, url: candidate.url)
        XCTAssertEqual(verdict.tier, .creator, "the finder's 'official' doesn't stand against the channel and title")
        XCTAssertEqual(Fetcher.Failure.creator(verdict.reason).localizedDescription, "Creator channel: creators aren't a source, so it is left on the web (\(verdict.reason)).")
        // On a listed newsroom, an embed from an unlisted channel is the subject's own.
        var embed = Candidate(url: "https://www.youtube.com/watch?v=Xr8dOor4wCM", media: .video, beats: ["B001"])
        embed.foundOn = "https://www.qantasnewsroom.com.au/media-releases/a380-returns/"
        var other = info
        other.title = "A380 returns to service"
        XCTAssertEqual(Fetcher.Judge(sources: list).verdict(other, candidate: embed, url: embed.url).reason, "Found on Qantas's newsroom")
    }

    static let gallery = """
    <html><head><title>Video gallery | Qantas News Room</title></head><body>
    <h1>Video gallery</h1>
    <p>All footage is for editorial use only. Please credit Qantas.</p>
    <iframe src="https://www.youtube.com/embed/Er8dOor4wCM"></iframe>
    <iframe src="https://www.youtube.com/embed/Xr8dOor4wCM?rel=0"></iframe>
    <iframe src="https://player.vimeo.com/video/123456"></iframe>
    <a href="https://www.youtube.com/watch?v=Zr8dOor4wCM">A link, not a player</a>
    </body></html>
    """

    func testANewsroomGalleryBecomesOneCandidatePerVideo() async throws {
        let page = "https://www.qantasnewsroom.com.au/media-centre/video-gallery/"
        XCTAssertEqual(list.newsroom(for: page)?.org, "Qantas")
        XCTAssertNil(list.newsroom(for: "https://www.someblog.net/qantas"))
        let players = Fetcher.embeds(in: Self.gallery, base: page)
        XCTAssertEqual(players, ["https://www.youtube.com/watch?v=Er8dOor4wCM", "https://www.youtube.com/watch?v=Xr8dOor4wCM", "https://vimeo.com/123456"])
        XCTAssertEqual(Fetcher.licence(Self.gallery), "All footage is for editorial use only")
        XCTAssertFalse(Fetcher.needsSignIn(Self.gallery))
        XCTAssertTrue(Fetcher.needsSignIn(#"<form><input type="email"><input type="password" name="p"></form>"#))
        XCTAssertTrue(Fetcher.needsSignIn("<p>Please log in to download high-resolution video.</p>"))

        var project = FindProject(name: "Test")
        project.sheet = BeatSheet(beats: [Beat(id: "B001", line: 1, words: "a", see: "Qantas A380", match: ["Qantas"])], script: "")
        var gallery = Candidate(url: page, media: .video, beats: ["B001"])
        gallery.publisher = "Qantas"
        gallery.title = "Video gallery"
        project.candidates = [gallery]
        let book = ProjectBook(project, store: FindProjects(library: Library(root: scratch("gallery"))), events: { _ in })
        await book.expand(gallery.id, videos: players, credit: Fetcher.licence(Self.gallery))
        let ids = await book.takeExpanded(gallery.id)
        XCTAssertEqual(ids.count, 3)
        let expandedProject = await book.project
        let first = try XCTUnwrap(expandedProject.candidate(ids[0]))
        XCTAssertEqual(first.foundOn, page)
        XCTAssertEqual(first.publisher, "Qantas")
        XCTAssertEqual(first.credit, "All footage is for editorial use only")
        XCTAssertEqual(first.beats, ["B001"])
        XCTAssertEqual(list.judge(first.identity).tier, .media)
        let none = await book.takeExpanded(gallery.id)
        XCTAssertEqual(none, [])
    }

    // MARK: Reuse and migration

    func testAClipFromTheLibraryKeepsWhereItCameFrom() async throws {
        var project = FindProject(name: "Test")
        project.sheet = BeatSheet(beats: [Beat(id: "B001", line: 1, words: "a", see: "Qantas 747")], script: "")
        let book = ProjectBook(project, store: FindProjects(library: Library(root: scratch("adopt"))), events: { _ in })
        var origin = ClipRecord.Origin(url: "https://www.youtube.com/watch?v=Er8dOor4wCM")
        origin.title = "Qantas farewells its last 747"
        origin.publisher = "ABC News (Australia)"
        origin.channel = "ABC News (Australia)"
        origin.handle = "@abcnewsaustralia"
        origin.sourceKind = "broadcaster"
        origin.credit = "ABC"
        origin.tier = .media
        origin.tierReason = "Listed: ABC News (Australia) (broadcaster)"
        let id = await book.adopt(url: origin.url, recordId: "fg1-abc", media: .video, origin: origin, beats: ["B001"])
        let adopted = await book.project
        let candidate = try XCTUnwrap(adopted.candidate(try XCTUnwrap(id)))
        XCTAssertEqual(candidate.title, origin.title)
        XCTAssertEqual(candidate.publisher, "ABC News (Australia)")
        XCTAssertEqual(candidate.sourceKind, "broadcaster")
        XCTAssertEqual(candidate.handle, "@abcnewsaustralia")
        XCTAssertEqual(candidate.tier, .media)
        XCTAssertEqual(candidate.tierReason, origin.tierReason)
        XCTAssertEqual(candidate.status, .fetched)
        // Origins and candidates from before tiers still read.
        let old = #"{"url":"https://x.org/a","fetched":0,"sourceKind":"news"}"#
        XCTAssertNil(try JSONDecoder().decode(ClipRecord.Origin.self, from: Data(old.utf8)).tier)
    }

    func testAnEarlierDefaultPromptGivesWayToTheNewOne() throws {
        XCTAssertEqual(FindProject.earlierDefaultPrompts.count, 4)
        for earlier in FindProject.earlierDefaultPrompts {
            XCTAssertEqual(FindProject.migratedPrompt(earlier), FindProject.defaultPrompt)
            XCTAssertEqual(FindProject.migratedPrompt(earlier + "\n"), FindProject.defaultPrompt, "trailing space is no edit")
        }
        XCTAssertTrue(FindProject.earlierDefaultPrompts[0].hasPrefix("You are finding footage for a Flight Formula video: an aviation and travel documentary channel. Look anywhere"))
        let own = FindProject.earlierDefaultPrompts[0] + "\nAlso try the Qantas Heritage Collection."
        XCTAssertEqual(FindProject.migratedPrompt(own), own, "the creator's own words stay")
        XCTAssertEqual(FindProject.migratedPrompt(FindProject.defaultPrompt), FindProject.defaultPrompt)
        XCTAssertFalse(FindProject.defaultPrompt.contains("—"), "plain punctuation")
        // v4: the default keeps only taste; where to look is the finder's own prompt (`Hunter.prompt`).
        for words in ["Tier 1", "Tier 3", "YouTube is a host, not a source", "press b-roll"] {
            XCTAssertFalse(FindProject.defaultPrompt.contains(words), words)
        }
        XCTAssertTrue(FindProject.defaultPrompt.contains("Never pass off a near miss as exact"))
    }

    // MARK: Checking

    func testTheCheckIsToldWhatABeatMustShow() throws {
        var beat = Beat(id: "B001", line: 1, words: "Bill Franke", see: "Bill Franke", people: ["bill-franke"])
        beat.subject = BeatSubject(kind: .person, name: "Bill Franke", personIds: ["bill-franke"], mustShow: .specific)
        let sheet = BeatSheet(beats: [beat], people: [Person(id: "bill-franke", name: "Bill Franke")], script: "")
        var record = ClipRecord(id: "fg1-x", source: ClipRecord.Source(root: "/", relativePath: "Found/x.mp4", byteSize: 1, modified: Date()))
        record.media = ClipRecord.Media(durationSeconds: 60, width: 1920, height: 1080)
        let layout = ClipRecord.Sheet(layoutVersion: 1, columns: 4, rows: 4, timesSeconds: [1, 2, 3])
        let prompt = FoundCheck.prompt(record: record, media: record.media!, layout: layout, brief: Brief.aviation, beats: [beat], sheet: sheet)
        XCTAssertTrue(prompt.contains("MUST SHOW (person, specific): Bill Franke: their face"))
        XCTAssertTrue(prompt.contains("only when that person can be identified: named in the title, a caption or a lower-third, or plainly them in the frames"))
        let picks = OwnPicks.beatText(beat, sheet: sheet)
        XCTAssertTrue(picks.contains("MUST SHOW (person, specific): Bill Franke"))
        var illustrative = beat
        illustrative.subject = BeatSubject(kind: .aircraft, name: "Boeing 747", mustShow: .illustrative)
        XCTAssertEqual(SubjectLine.text(illustrative, sheet: sheet), "MUST SHOW (aircraft, illustrative): Boeing 747: footage of the kind will do, it need not be that one")
        XCTAssertNil(SubjectLine.text(Beat(id: "B002", line: 1, words: "w", see: "s"), sheet: sheet))
    }

    func testFoundFootageNamesItsPeopleWithoutStalingTheLibrary() {
        var saved = Brief.aviation
        saved.facets.removeAll { $0.key == "named_people" }
        let asked = saved.withNamedPeople
        XCTAssertTrue(asked.facets.contains { $0.key == "named_people" })
        XCTAssertEqual(asked.withNamedPeople, asked, "added once")
        XCTAssertTrue(Brief.aviation.facets.contains { $0.key == "named_people" }, "a new library's brief has it")
        // The parse keeps it; the record keeps the library's own brief id.
        let reply = #"{"tier":"likely","facets":{"named_people":["Bill Franke"],"airlines":["Frontier Airlines"]}}"#
        let parsed = try? Classifier.parse(reply, brief: asked, duration: 10, changes: [], frames: 4)
        XCTAssertEqual(parsed?.facets["named_people"], ["Bill Franke"])
        XCTAssertNil((try? Classifier.parse(reply, brief: saved, duration: 10, changes: [], frames: 4))?.facets["named_people"])
    }

    /// The seam with CutGood's v3 beats: a sheet sent as the contract comes back with its mention, subject
    /// and group, through FindGood's own project file too, and the finder still says what it must show.
    func testAV3SheetFromTheContractKeepsItsMentionSubjectAndGroup() throws {
        var franke = Beat(id: "B001", line: 1, words: "headed by two guys, Bill Franke", see: "Bill Franke", people: ["bill-franke"])
        franke.anchor = "Bill Franke"
        franke.subject = BeatSubject(kind: .person, name: "Bill Franke", personIds: ["bill-franke"], mustShow: .specific)
        franke.group = "G001"
        var bonderman = Beat(id: "B002", line: 1, words: "and David Bonderman", see: "David Bonderman")
        bonderman.anchor = "David Bonderman"
        bonderman.subject = BeatSubject(kind: .person, name: "David Bonderman", mustShow: .specific)
        bonderman.group = "G001"
        let plane = Beat(id: "B003", line: 2, words: "They flew it hard.", see: "A jet taking off")
        let sheet = BeatSheet(beats: [franke, bonderman, plane], people: [Person(id: "bill-franke", name: "Bill Franke")], script: "")
        let back = try BeatSheet.fromContract(sheet.contractJSON())
        XCTAssertEqual(back.beats.map(\.anchor), ["Bill Franke", "David Bonderman", nil])
        XCTAssertEqual(back.beats.map(\.subject), [franke.subject, bonderman.subject, nil])
        XCTAssertEqual(back.beats.map(\.group), ["G001", "G001", nil])
        XCTAssertEqual(back.beats.map(\.isSpecific), [true, true, false])
        var project = FindProject(name: "Seam")
        project.sheet = back
        let saved = try JSONDecoder().decode(FindProject.self, from: JSONEncoder().encode(project))
        XCTAssertEqual(saved.sheet?.beats.map(\.anchor), ["Bill Franke", "David Bonderman", nil])
        XCTAssertEqual(saved.sheet?.beats.map(\.group), ["G001", "G001", nil])
        XCTAssertEqual(SubjectLine.anchor(back.beats[1]), "lands on the words: \"David Bonderman\"")
        XCTAssertTrue(SubjectLine.text(back.beats[0], sheet: back)?.hasPrefix("MUST SHOW (person, specific): Bill Franke") ?? false)
        XCTAssertNil(SubjectLine.text(back.beats[2], sheet: back), "an illustrative beat with no subject prints no MUST SHOW line")
    }
}
