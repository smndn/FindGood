import XCTest
@testable import FindGoodKit
import CutGoodCore

/// Finding, 2026-10-17 (Simon: "it should be very broad, very open, very able to just find anything… make it clear where
/// it came from"): any channel's real footage is as good, only personal videos and spotters' clips are out; a beat is
/// searched where its story happened, in that country's language, with no list of sources; the Moving Image Archive for
/// every beat; an aircraft type brings its maker; every find says how it was come by; a clip for someone speaking is
/// transcribed and the check shown where.
final class FindingTests: XCTestCase {
    func beat(_ id: String = "B001", words: String = "Ryanair started flying from Waterford in 1985.", see: String = "Ryanair's first flight, 1985",
              match: [String] = ["Ryanair"]) -> Beat {
        Beat(id: id, line: 1, words: words, see: see, match: match, queries: ["ryanair first flight 1985"])
    }

    // MARK: Where the story happened

    func testABeatIsSearchedWhereItsStoryHappenedInItsLanguage() {
        var b = beat(words: "Then Singapore Airlines watched Scoot take off from Changi.", see: "A Scoot 787 at Changi", match: ["Scoot"])
        XCTAssertEqual(Locality.countries(b), ["SG"], "a country named in the words")
        b.research = Beat.Research(story: "s", countries: ["jp", "SG", "XX"])
        XCTAssertEqual(Locality.countries(b), ["JP", "SG"], "the research's first, at most two, an unknown code left out")
        XCTAssertEqual(Locality.line(b), "  where: Japan, Singapore (also search in their languages and towards their broadcasters)")
        XCTAssertNil(Locality.line(beat(words: "Nobody knew.", see: "A plane", match: [])), "none named, none guessed")
        XCTAssertEqual(Locality.named(in: "From Dublin to London Stansted"), ["IE", "GB"], "big airports' cities, in order")
        // The finder is told, and asked to search there in that language; no list of sources is searched one by one.
        let p = { var p = FindProject(name: "T"); p.sheet = BeatSheet(beats: [b], script: ""); return p }()
        let prompt = Hunter.prompt(beats: [b], sheet: p.sheet!, project: p, listings: [], known: [])
        XCTAssertTrue(prompt.contains("  where: Japan, Singapore (also search in their languages and towards their broadcasters)"))
        XCTAssertTrue(prompt.contains("As well as all that, a beat says where its story happened"), "an addition to the broad search, not instead")
        XCTAssertTrue(FindRun.youTubeSearches(b, tried: [], sources: .builtIn, organisations: []).allSatisfy { $0.scope == nil })
    }

    func testTheMovingImageArchiveForEveryBeat() {
        XCTAssertTrue(MovingImageArchive.holds(beat(see: "The A350 delivery in 2019")), "no era rule: search broadly, judge what comes back")
        XCTAssertTrue(MovingImageArchive.holds(beat(see: "An A380 taking off")))
        XCTAssertEqual(FindRun.resultsPerSearch, 10, "each YouTube search lists more")
    }

    func testTheBroadcastersAreReal() {
        let list = SourceList.builtIn
        for (code, handle) in [("IE", "@rtenews"), ("AU", "@abcnewsaustralia"), ("NZ", "@rnznewzealand"), ("SG", "@channelnewsasia"), ("CA", "@CBCNews"),
                               ("MY", "@astroawani"), ("GB", "@BBCNews"), ("US", "@ABCNews")] {
            XCTAssertTrue(list.channels.contains { $0.country == code && $0.id == handle }, "\(code) \(handle)")
        }
        XCTAssertFalse(list.channels.contains { $0.id == "@SkyNewsAustralia" }, "no such handle: listed by name")
    }

    // MARK: Who posted it doesn't rank it

    func testAnUnlistedChannelsRealFootageIsAsGoodOnlyPersonalVideosAndSpottersAreOut() {
        let list = SourceList.builtIn
        let ryanair = list.judge(.init(url: "https://www.youtube.com/watch?v=aaaaaaaaaaa", title: "Ryanair Aircraft in Action!", channel: "Ryanair", verified: true),
                                 organisations: ["Scoot"])
        XCTAssertTrue(ryanair.tier.counts)
        XCTAssertFalse(ryanair.reason.contains("verified, but"), ryanair.reason)
        let vlog = list.judge(.init(url: "https://www.youtube.com/watch?v=bbbbbbbbbbb", title: "I flew Ryanair's cheapest seat (trip report)", channel: "Nobody"))
        XCTAssertEqual(vlog.tier, .creator)
        let spotter = list.judge(.init(url: "https://www.youtube.com/watch?v=ccccccccccc", title: "Plane spotting at Dublin", channel: "Spotter"))
        XCTAssertEqual(spotter.tier, .creator)
    }

    // MARK: Makers

    func testAnAircraftTypeBringsItsMaker() {
        XCTAssertEqual(SourceList.makers(in: "A Scoot 787-9 and an A380"), ["Airbus", "Boeing"])
        XCTAssertEqual(SourceList.makers(in: "An ATR 72 and a Dash 8"), ["ATR", "De Havilland Canada"])
        XCTAssertEqual(SourceList.makers(in: "Flight 7871 at gate 380"), [], "not a number that isn't a type")
        let b = beat(see: "A Ryanair 737 at Dublin", match: ["Ryanair"])
        XCTAssertTrue(SourceList.organisations(b, sheet: nil).contains("Boeing"))
        XCTAssertEqual(SourceList.builtIn.channelSearch(for: SourceList.organisations(b, sheet: nil))?.handle, "@Boeing")
    }

    // MARK: How it was come by

    func testEveryFindSaysHowItWasComeBy() {
        let b = beat()
        let sheet = BeatSheet(beats: [b], script: "")
        let plain = Hunter.Listing(id: "aaaaaaaaaaa", title: "Ryanair launch", query: "ryanair first flight 1985")
        let inside = Hunter.Listing(id: "bbbbbbbbbbb", title: "Ryanair 1985", channel: "RTÉ News", query: "@rtenews: ryanair 1985")
        XCTAssertEqual(FindRun.foundBy(plain), "YouTube search “ryanair first flight 1985”")
        XCTAssertEqual(FindRun.foundBy(inside), "Searched inside RTÉ News: “ryanair 1985”")
        let proposals = [Hunter.Proposal(url: "https://www.youtube.com/watch?v=bbbbbbbbbbb", media: .video, beats: ["B001"]),
                         Hunter.Proposal(url: "https://www.rte.ie/archives/1985/ryanair", media: .video, beats: ["B001"])]
        let judged = FindRun.judged(proposals, listings: [plain, inside], sheet: sheet, sources: .builtIn)
        XCTAssertEqual(judged[0].foundBy, "Searched inside RTÉ News: “ryanair 1985”")
        XCTAssertNil(judged[1].foundBy, "not from a listing: the web round says the finder's web search")
        var researched = b
        researched.research = Beat.Research(story: "s", leads: [.init(url: "https://www.youtube.com/watch?v=ccccccccccc", what: "Declan on RTÉ")])
        XCTAssertEqual(FindRun.leadProposals(researched).first?.foundBy, "The researcher's lead")
    }

    func testTheProvenanceRidesInTheMetaAndAlwaysFits() {
        var candidate = Candidate(url: "https://www.youtube.com/watch?v=aaaaaaaaaaa", media: .video, beats: ["B001"])
        candidate.foundBy = "Searched inside RTÉ News: “ryanair 1985”"
        candidate.foundOn = "https://www.rte.ie/archives/1985/ryanair"
        candidate.published = "2015-06-01"
        candidate.why = "RTÉ's report on the first flight"
        var record = ClipRecord(id: "r1", source: .init(root: "/x", relativePath: "r1.mp4", byteSize: 1, modified: .distantPast))
        var origin = ClipRecord.Origin(url: candidate.url, fetched: Date(timeIntervalSince1970: 1_792_000_000))
        origin.channelId = "UCaaaaaaaaaaaaaaaaaaaaaa"
        record.origin = origin
        var meta: [String: JSONValue] = [:]
        GoodJunkWorker.addProvenance(&meta, candidate: candidate, record: record)
        XCTAssertEqual(meta["found_by"], .string("Searched inside RTÉ News: “ryanair 1985”"))
        XCTAssertEqual(meta["source_page"], .string("https://www.rte.ie/archives/1985/ryanair"))
        XCTAssertEqual(meta["published"], .string("2015-06-01"))
        XCTAssertEqual(meta["fetched"], .string("2026-10-14"))
        XCTAssertEqual(meta["channel_url"], .string("https://www.youtube.com/channel/UCaaaaaaaaaaaaaaaaaaaaaa"))
        XCTAssertEqual(meta["why"], .string("RTÉ's report on the first flight"))
        // Over Good Junk's 4000: the least needed go first.
        meta["shots"] = .array((0..<40).map { _ in .object(["shot": .string(String(repeating: "s", count: 90))]) })
        let fitted = GoodJunkWorker.fitted(meta)
        XCTAssertLessThanOrEqual((try JSONEncoder().encode(JSONValue.object(fitted))).count, 3_900)
        XCTAssertNil(fitted["why"]); XCTAssertNil(fitted["shots"])
        XCTAssertNotNil(fitted["found_by"], "how it was found stays while there is room")
    }

    // MARK: Quotes

    func testAClipForSomeoneSpeakingIsTranscribedAndTheCheckToldWhere() {
        let person = beat(words: "Declan Ryan told reporters the new airline would undercut everyone by half.", see: "Declan Ryan on camera",
                          match: ["Declan Ryan"])
        XCTAssertTrue(Quotes.wantsVoice(person))
        XCTAssertFalse(Quotes.wantsVoice(beat(words: "The planes were painted white.", see: "A white 737", match: [])))
        var candidate = Candidate(url: "https://example.org/v", media: .video, beats: ["B001"])
        XCTAssertTrue(Quotes.wantsVoice(candidate, sheet: BeatSheet(beats: [person], script: "")))
        candidate.media = .still
        XCTAssertFalse(Quotes.wantsVoice(candidate, sheet: BeatSheet(beats: [person], script: "")), "a photo has nothing to say")

        var record = ClipRecord(id: "r1", source: .init(root: "/x", relativePath: "r1.mp4", byteSize: 1, modified: .distantPast))
        record.transcript = ClipTranscript(version: 1, engine: "test", locale: "en_AU", segments: [
            .init(start: 3, end: 8, text: "Welcome to the programme."),
            .init(start: 62, end: 70, text: "Declan Ryan says the airline will undercut everyone."),
            .init(start: 71, end: 76, text: "Fares by half, he told reporters in Waterford."),
            .init(start: 300, end: 305, text: "And now the weather."),
        ], at: Date())
        let lines = Quotes.lines(record.transcript, for: person, sheet: nil) ?? []
        XCTAssertEqual(lines.first?.start, 62)
        XCTAssertTrue(lines.first?.text.contains("Fares by half") == true, "the neighbouring line joined")
        let text = Quotes.checkText(record: record, beats: [person], sheet: nil, hint: 61) ?? ""
        XCTAssertTrue(text.contains("The finder says the moment is about 1:01 (61 s) in."))
        XCTAssertTrue(text.contains("[62 s] Declan Ryan says the airline will undercut everyone."))
        XCTAssertTrue(text.contains("start it at that line"))
        XCTAssertNil(Quotes.checkText(record: record, beats: [beat(words: "Planes.", see: "A plane", match: [])], sheet: nil, hint: nil))
    }
}
