import XCTest
@testable import FindGoodKit
import CutGoodCore

/// How hard to look (Simon, 2026-10-17; docs/HUNT_RULES.md, "How hard to look"): a quick beat goes to the web only when
/// your own and the found library have nothing; a beat to dig for is hunted for its real subject only, from different
/// directions, a round more, never padded, and said plainly when nothing real turns up.
final class HuntEffortTests: XCTestCase {
    func beat(_ id: String, effort: Beat.Effort? = nil) -> Beat {
        var beat = Beat(id: id, line: 1, words: "Declan Ryan told reporters the new airline would undercut everyone.",
                        see: "Declan Ryan announcing the airline", match: ["Declan Ryan"], queries: ["declan ryan airline launch"])
        beat.effort = effort
        return beat
    }

    func option(_ id: String, beat: String, fit: Candidate.Fit = .exact, kind: FootageKind = .news, media: Candidate.Media = .video) -> Candidate {
        var candidate = Candidate(url: "https://example.org/\(id)", media: media, beats: [beat])
        candidate.status = .checked; candidate.tier = .media; candidate.recordId = id
        candidate.matches = [Candidate.BeatMatch(beat: beat, fit: fit)]
        candidate.videoKind = media == .still ? nil : kind
        return candidate
    }

    func project(_ beats: [Beat], _ candidates: [Candidate] = [], quota: HuntQuota? = HuntQuota(own: 2, found: 2, total: 4)) -> FindProject {
        var project = FindProject(name: "Effort")
        project.sheet = BeatSheet(beats: beats, script: "")
        project.candidates = candidates
        project.quota = quota
        return project
    }

    // MARK: The beat as hunted

    func testABeatToDigForKeepsOnlyItsRealSubject() {
        var dig = beat("B001", effort: .dig)
        dig.fallback = "Any Ryanair plane at Dublin"
        dig.general = "A Ryanair 737"
        dig.findability = .rare
        dig.readings = [Beat.Reading(kind: .literal, subject: "Declan Ryan", queries: ["declan ryan interview"]),
                        Beat.Reading(kind: .broader, subject: "Ryan family", queries: ["tony ryan"]),
                        Beat.Reading(kind: .context, subject: "Ryanair", queries: ["ryanair 1985"])]
        let hunted = HuntEffort.prepared(dig)
        XCTAssertNil(hunted.fallback); XCTAssertNil(hunted.general); XCTAssertNil(hunted.findability)
        XCTAssertEqual(hunted.readings?.map(\.kind), [.literal], "no broader or context reading: those are substitutes")
        // No literal reading: its own show is the subject, not a wider one.
        dig.readings = [Beat.Reading(kind: .context, subject: "Ryanair", queries: [])]
        XCTAssertNil(HuntEffort.prepared(dig).readings)
        // Any other beat as it is.
        var normal = beat("B002")
        normal.fallback = "Any Ryanair plane"
        XCTAssertEqual(HuntEffort.prepared(normal), normal)
        XCTAssertEqual(HuntEffort.prepared(beat("B003", effort: .quick)), beat("B003", effort: .quick))
    }

    func testEffortRidesInTheMetaThroughGoodJunk() throws {
        let sheet = BeatSheet(beats: [beat("B001", effort: .dig), beat("B002", effort: .normal), beat("B003")], script: "")
        let wire = try JSONSerialization.jsonObject(with: sheet.contractJSON()) as! [String: Any]
        // Good Junk keeps only its own beat fields and `meta`.
        let kept = Set(["id", "line", "words", "see", "match", "people", "want", "queries", "skip", "note", "alsoFootage", "meta"])
        var back = wire
        back["beats"] = (wire["beats"] as! [[String: Any]]).map { $0.filter { kept.contains($0.key) } }
        let read = try JSONDecoder().decode(BeatSheet.self, from: JSONSerialization.data(withJSONObject: back))
        XCTAssertEqual(read.beats.map(\.effort), [.dig, nil, nil], "normal isn't sent")
    }

    // MARK: Done

    func testABeatToDigForAimsForEightWhileTheRoundsGoOn() {
        let dig = beat("B001", effort: .dig)
        let two = [option("a", beat: "B001"), option("b", beat: "B001", fit: .close)]
        var p = project([dig], two)
        XCTAssertFalse(p.satisfied(dig), "two good isn't enough for a beat to dig for")
        XCTAssertEqual(Hunter.standing(dig, project: p), "has 2 options (own 0, found 0, web 2); needs 6 more videos, from different directions")
        p.candidates += (0..<4).map { option("c\($0)", beat: "B001", kind: .interview) }
        XCTAssertFalse(p.satisfied(dig), "six isn't enough to stop digging")
        p.candidates += (0..<2).map { option("p\($0)", beat: "B001", kind: .commercial) }
        XCTAssertTrue(p.satisfied(dig), "eight good")
        // Once the rounds are over the plain rule stands.
        var over = project([dig], two)
        over.quota?.roundsOver = true
        XCTAssertTrue(over.satisfied(dig))
        // A normal beat is done at two, as always.
        XCTAssertTrue(project([beat("B001")], two).satisfied(beat("B001")))
    }

    // MARK: Rounds

    func testQuickGoesToTheWebOnlyWithNothingAndDigGoesEveryRoundAndTheExtraOne() {
        let quick = beat("B001", effort: .quick), dig = beat("B002", effort: .dig), normal = beat("B003")
        var p = project([quick, dig, normal], [option("d1", beat: "B002"), option("n1", beat: "B003", fit: .close)])
        // Nothing of its own: the quick beat goes to round 1.
        XCTAssertEqual(FindRun.webGaps(p, round: 1, only: nil, searched: []).map(\.id), ["B001", "B002", "B003"])
        // One of your own: it stops there.
        p.quota?.ownHad = ["B001": 1]
        XCTAssertEqual(FindRun.webGaps(p, round: 1, only: nil, searched: []).map(\.id), ["B002", "B003"])
        p.quota?.ownHad = [:]
        // Round 2: never the quick beat; the dig beat though it has an option; the normal one only with nothing.
        XCTAssertEqual(FindRun.webGaps(p, round: 2, only: nil, searched: ["B001", "B002", "B003"]).map(\.id), ["B002"])
        // The round a dig adds is for it alone.
        p.candidates.removeAll { $0.recordId == "n1" }
        XCTAssertEqual(FindRun.webGaps(p, round: 2, only: nil, searched: ["B001", "B002", "B003"]).map(\.id), ["B002", "B003"])
        XCTAssertEqual(FindRun.webGaps(p, round: 3, only: nil, searched: ["B001", "B002", "B003"], extra: true).map(\.id), ["B002"])
    }

    func testABeatToDigForSearchesMoreAndDownEachRoadOfItsResearch() {
        var dig = beat("B001", effort: .dig)
        dig.research = Beat.Research(story: "Declan Ryan launched the airline in 1985.", pictures: [
            .init(kind: "interview", what: "Declan interviewed", searches: ["declan ryan interview 1985", "declan ryan rte"]),
            .init(kind: "news", what: "The launch news", searches: ["ryanair launch 1985 news", "ryanair first flight waterford"]),
            .init(kind: "photo", what: "Press photos", searches: ["declan ryan photo"]),
            .init(kind: "archive", what: "The first flight", searches: ["waterford gatwick 1985"]),
        ])
        XCTAssertEqual(HuntEffort.researchSearches(dig),
                       ["declan ryan interview 1985", "ryanair launch 1985 news", "waterford gatwick 1985", "declan ryan rte", "ryanair first flight waterford"],
                       "each road's first search, then each one's second; photos are the photo round's")
        let searches = FindRun.youTubeSearches(dig, tried: [], sources: .builtIn, organisations: [])
        XCTAssertEqual(searches.count, HuntEffort.digSearches)
        XCTAssertEqual(searches.prefix(3).map(\.query), ["declan ryan interview 1985", "ryanair launch 1985 news", "waterford gatwick 1985"])
        var normal = dig
        normal.effort = nil
        XCTAssertEqual(FindRun.youTubeSearches(normal, tried: [], sources: .builtIn, organisations: []).count, FindRun.searchesPerRound)
        XCTAssertEqual(HuntEffort.researchSearches(normal), FindProject.researchSearches(normal), "best picture first, as before")
    }

    // MARK: The finder

    func testTheFinderIsToldToDigAndMayProposeMore() throws {
        let dig = beat("B001", effort: .dig), normal = beat("B002")
        let p = project([dig, normal])
        let prompt = Hunter.prompt(beats: [dig, normal], sheet: p.sheet!, project: p, listings: [], known: [])
        XCTAssertTrue(prompt.contains("  how hard to look: dig"))
        XCTAssertTrue(prompt.contains("Come at it from different directions"))
        XCTAssertTrue(prompt.contains("Propose up to 8 for it, no more than 2 from one direction"))
        XCTAssertFalse(Hunter.prompt(beats: [normal], sheet: p.sheet!, project: p, listings: [], known: []).contains("Come at it from different directions"))

        let proposals = (0..<6).map { #"{"url": "https://example.org/v\#($0)", "media": "video", "beats": ["B001", "B002"], "level": "show", "title": "t", "publisher": "p", "source_kind": "news", "tier": 1, "why": "w"}"# }
        let reply = #"{"proposals": ["# + proposals.joined(separator: ",") + #"], "unfilmable": [], "searched": []}"#
        let parsed = try Hunter.parse(reply, beats: ["B001", "B002"], caps: ["B001": HuntEffort.proposals(dig), "B002": HuntEffort.proposals(normal)])
        XCTAssertEqual(parsed.proposals.filter { $0.beats.contains("B001") }.count, 6, "all six: room for eight")
        XCTAssertEqual(parsed.proposals.filter { $0.beats.contains("B002") }.count, Hunter.perBeat)
    }

    // MARK: Sending

    func testADigBeatsOptionsGoTwoFromEachDirectionFirst() {
        let kinds = ["news", "news", "news", "interview", "interview", "interview", "photo"]
        let ordered = HuntEffort.directions(Array(kinds.enumerated())) { $0.element }
        XCTAssertEqual(ordered.map(\.offset), [0, 3, 6, 1, 4, 2, 5], "one of each, then a second of each, then the rest")
        XCTAssertEqual(HuntEffort.total(beat("B001", effort: .dig), 4), 8)
        XCTAssertEqual(HuntEffort.total(beat("B001"), 4), 4)
    }

    func testABeatDugForWithNothingRealSaysWhatItTried() {
        let dig = beat("B001", effort: .dig), normal = beat("B002")
        var p = project([dig, normal])
        p.tried = ["B001": ["declan ryan interview 1985", "Moving Image Archive: declan ryan", "ryanair launch 1985 news"]]
        let given = GoodJunkWorker.gaveUp(p, beats: [dig, normal], own: [:])
        XCTAssertEqual(given.map(\.beat), ["B001", "B002"])
        XCTAssertEqual(given[0].reason, .nothing_found)
        XCTAssertEqual(given[0].note, "Dug through every round and found nothing real. Tried: declan ryan interview 1985 | ryanair launch 1985 news")
        XCTAssertNotEqual(given[1].note, given[0].note)
        XCTAssertLessThanOrEqual(HuntEffort.nothingNote(tried: (0..<20).map { "a very long search for something \($0)" }).count, 200)
    }

    func testAQuickBeatWithFootageGetsNoBackupPhotos() {
        let quick = beat("B001", effort: .quick), normal = beat("B002"), empty = beat("B003", effort: .quick)
        let p = project([quick, normal, empty], [option("q", beat: "B001"), option("n", beat: "B002")])
        XCTAssertEqual(PhotoRound.beats(p, only: nil).map(\.id), ["B002", "B003"], "a quick beat with nothing still gets its photo")
    }
}
