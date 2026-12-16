import XCTest
@testable import FindGoodKit
import CutGoodCore

/// The kind of footage first (Simon, 2026-10-15, on the Scoot video's Tiger Airways and Declan Ryan beats): the research's
/// pictures and the kind an editor reaches for are searched first, the research's leads are always looked at, a beat that
/// must show a named thing isn't done before its research is tried, spotters' clips are never used, and options go out
/// by kind before fit.
final class FootageKindTests: XCTestCase {
    /// B005 as it was hunted: an airline that must be shown, plane-only search ideas, and research.
    var tiger: Beat {
        var beat = Beat(id: "B005", line: 6, words: "Tiger Airways. Now, despite being the largest shareholder…", see: "Tiger Airways A320",
                        match: ["Tiger Airways"], queries: ["Tiger Airways A320", "Tiger Airways 9V-TA", "Tiger Airways", "Tiger Airways plane"])
        beat.subject = BeatSubject(kind: .airline, name: "Tiger Airways", mustShow: .specific)
        beat.anchor = "Tiger Airways"
        beat.research = Beat.Research(story: "TR108 left Changi for Bangkok on 15 September 2004.", era: "2004-2006", pictures: [
            .init(kind: "archive", what: "News footage of the TR108 launch at Changi", source: "Channel NewsAsia", searches: ["Tiger Airways launch 2004", "TR108 Bangkok 2004"]),
            .init(kind: "photo", what: "9V-TAC at Changi", searches: ["9V-TAC Tiger Airways 2006"]),
            .init(kind: "footage", what: "An original-livery A320 taxiing", searches: ["Tiger Airways A320 Changi 2006"]),
        ], leads: [
            .init(url: "https://commons.wikimedia.org/wiki/File:9V-TAC_A320-232_Tiger_Airways_SIN_02APR06_(5822406610).jpg", what: "9V-TAC at Changi"),
            .init(url: "https://commons.wikimedia.org/wiki/Category:Airbus_A320_of_Tiger_Airways_at_Singapore_Changi_Airport", what: "47 photos"),
            .init(url: "https://www.arabnews.com/node/255315", what: "AFP report"),
        ], avoid: [])
        return beat
    }

    /// B010: a company beat about a person, with the researcher's two interviews.
    var declan: Beat {
        var beat = Beat(id: "B010", line: 12, words: "Irelandia. Run mostly by Tony's son, Declan.", see: "Declan Ryan", match: ["Irelandia", "Declan Ryan"],
                        queries: ["Declan Ryan", "Declan Ryan Irelandia", "Declan Ryan interview"])
        beat.people = ["declan-ryan"]
        beat.subject = BeatSubject(kind: .company, name: "Irelandia", mustShow: .specific)
        beat.research = Beat.Research(story: "Declan Ryan ran Irelandia.", era: nil, pictures: [
            .init(kind: "interview", what: "Declan Ryan interviewed by Loren Moss", searches: ["Declan Ryan Viva Air interview", "Declan Ryan Loren Moss"]),
        ], leads: [
            .init(url: "https://www.youtube.com/watch?v=cUvqK1LBtaE", what: "Exclusive Interview: Declan Ryan, executive chairman of Viva Air"),
            .init(url: "https://www.youtube.com/watch?v=owxnXD23ymg", what: "#53 Declan Ryan, Irelandia"),
        ], avoid: [])
        return beat
    }

    // MARK: Searches

    func testTheResearchAndTheKindOfFootageAreSearchedBeforeThePlainIdeas() {
        let searches = FindRun.youTubeSearches(tiger, tried: [], sources: .builtIn, organisations: ["Tiger Airways"])
        XCTAssertEqual(searches.map(\.query), ["Tiger Airways launch 2004", "TR108 Bangkok 2004", "Tiger Airways A320 Changi 2006"],
                       "the research's pictures of footage, best first; never its photo's searches")
        let next = FindRun.youTubeSearches(tiger, tried: Set(searches.map(\.tried)), sources: .builtIn, organisations: ["Tiger Airways"])
        XCTAssertEqual(next.map(\.query), ["Tiger Airways commercial", "Tiger Airways A320", "Tiger Airways 9V-TA"])
        // A beat about a person asks for them interviewed.
        let person = FindRun.youTubeSearches(declan, tried: [], sources: .builtIn, organisations: [], people: ["Declan Ryan"])
        XCTAssertEqual(person.map(\.query), ["Declan Ryan Viva Air interview", "Declan Ryan Loren Moss", "Declan Ryan interview"])
        XCTAssertEqual(FindRun.kindSearches(declan, people: ["Declan Ryan"]), ["Declan Ryan interview", "Irelandia commercial"])
        var plane = tiger
        plane.subject = BeatSubject(kind: .aircraft, name: "Airbus A320", mustShow: .illustrative)
        XCTAssertEqual(FindRun.kindSearches(plane, people: []), [], "no commercial for an aircraft type")
    }

    func testTheResearchsLeadsThatCanBeFetchedAreAlwaysProposed() {
        let leads = FindRun.leadProposals(declan)
        XCTAssertEqual(leads.map(\.url), ["https://www.youtube.com/watch?v=cUvqK1LBtaE", "https://www.youtube.com/watch?v=owxnXD23ymg"])
        XCTAssertEqual(leads.map(\.media), [.video, .video])
        XCTAssertEqual(leads[0].beats, ["B010"])
        XCTAssertEqual(leads[0].level, .show)
        XCTAssertEqual(leads[0].why, "The researcher's lead: Exclusive Interview: Declan Ryan, executive chairman of Viva Air")
        // A Commons file is a still; a category page and an article are left to the finder.
        let photos = FindRun.leadProposals(tiger)
        XCTAssertEqual(photos.map(\.media), [.still])
        XCTAssertTrue(photos[0].url.contains("File:9V-TAC"))
    }

    // MARK: Done

    func testABeatThatMustShowANamedThingWaitsForItsResearch() {
        var project = FindProject(name: "Scoot")
        project.sheet = BeatSheet(beats: [tiger], script: "")
        project.quota = HuntQuota(own: 2, found: 2, total: 4, ownHad: ["B005": 2])
        // Two good of your own and two from the found library: before, that was done.
        project.candidates = ["a", "b"].map { id in
            var candidate = Candidate(url: "https://www.youtube.com/watch?v=\(id)", media: .video, beats: ["B005"])
            candidate.status = .checked; candidate.tier = .unknown; candidate.recordId = id; candidate.fromLibrary = true
            candidate.matches = [Candidate.BeatMatch(beat: "B005", fit: .close)]
            return candidate
        }
        XCTAssertEqual(FindProject.researchFirst(tiger), "Tiger Airways launch 2004")
        XCTAssertTrue(project.awaitsResearch(tiger))
        XCTAssertFalse(project.satisfied(tiger), "the launch news is looked for first")
        project.tried["B005"] = ["Tiger Airways launch 2004"]
        XCTAssertFalse(project.awaitsResearch(tiger))
        XCTAssertTrue(project.satisfied(tiger))
        // Once the rounds are over, nothing waits.
        project.tried = [:]
        project.quota?.roundsOver = true
        XCTAssertFalse(project.awaitsResearch(tiger))
        // An illustrative beat never waits.
        var loose = tiger
        loose.subject?.mustShow = .illustrative
        XCTAssertNil(FindProject.researchFirst(loose))
    }

    // MARK: Spotters and creators

    func testAFoundLibraryClipTheFinderOrTheCheckCalledACreatorsIsOne() {
        var origin = ClipRecord.Origin(url: "https://www.youtube.com/watch?v=oa3-SLcFCwQ")
        origin.tier = .unknown
        origin.tierReason = "Unknown YouTube channel: inselvideo (verified, but not an organisation the beat names); judged by its picture"
        XCTAssertEqual(origin.effectiveTier, .unknown)
        XCTAssertNil(origin.creatorReason)
        // The finder had called it a creator's when it found it (the Scoot video's two spotters' clips had this).
        origin.sourceKind = "creator"
        XCTAssertEqual(origin.effectiveTier, .creator)
        XCTAssertEqual(origin.creatorReason, "The finder calls it a creator's video")
        var candidate = Candidate(url: origin.url, media: .video, beats: ["B005"])
        candidate.takeSource(from: origin)
        XCTAssertEqual(candidate.knownTier, .creator)
        XCTAssertFalse(candidate.sourceTier.counts, "never offered or counted")
        // The check saw a spotter's clip.
        var seen = ClipRecord.Origin(url: origin.url)
        seen.tier = .unknown
        seen.videoKind = .spotter
        XCTAssertEqual(seen.effectiveTier, .creator)
        XCTAssertEqual(seen.creatorReason, "The picture is a spotter's clip")
        // A known source keeps its tier unless the check saw a spotter's or creator's video.
        var news = ClipRecord.Origin(url: "https://www.youtube.com/watch?v=x")
        news.tier = .media
        news.sourceKind = "creator"
        XCTAssertEqual(news.effectiveTier, .media)
        news.videoKind = .news
        XCTAssertEqual(news.effectiveTier, .media)
    }

    // MARK: Order

    func testOptionsGoOutByKindBeforeFit() {
        func option(_ id: String, fit: Candidate.Fit, kind: FootageKind?, media: Candidate.Media = .video, beat: String) -> Candidate {
            var candidate = Candidate(url: "https://example.org/\(id)", media: media, beats: [beat])
            candidate.status = .checked; candidate.tier = .media; candidate.recordId = id; candidate.videoKind = kind
            candidate.matches = [Candidate.BeatMatch(beat: beat, fit: fit)]
            return candidate
        }
        var project = FindProject(name: "Scoot")
        project.sheet = BeatSheet(beats: [tiger, declan], script: "")
        project.candidates = [
            option("plane", fit: .exact, kind: .footage, beat: "B005"), option("ad", fit: .close, kind: .commercial, beat: "B005"),
            option("photo", fit: .exact, kind: nil, media: .still, beat: "B005"), option("old", fit: .close, kind: .archive, beat: "B005"),
            option("logo", fit: .exact, kind: .footage, beat: "B010"), option("talk", fit: .close, kind: .interview, beat: "B010"),
            option("ad2", fit: .exact, kind: .commercial, beat: "B010"),
        ]
        XCTAssertEqual(project.options(for: "B005").map(\.candidate.recordId), ["ad", "old", "plane", "photo"])
        XCTAssertEqual(project.options(for: "B010").map(\.candidate.recordId), ["talk", "ad2", "logo"], "a beat about a person: them speaking first")
        XCTAssertTrue(FindProject.aboutAPerson(declan))
        XCTAssertFalse(FindProject.aboutAPerson(tiger))
    }
}
