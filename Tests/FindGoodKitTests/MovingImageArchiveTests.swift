import XCTest
@testable import FindGoodKit
import CutGoodCore

final class MovingImageArchiveTests: XCTestCase {
    /// As the site answered on 2026-09-30 (two of its 24 clips, and a repeat).
    let searchReply = """
    {"hasMore":true,"method":"openclip","clips":[
    {"id":"f21e21f3-a6e5-5c6a-8492-a0cada9eae8f","sourceId":"a9733962-e2dd-5f97-bf86-b215fefe1e0e","sourceSlug":"aeronautics-and-space-report-1977-a9733962",
     "sourceTitle":"Aeronautics and Space Report 1977","sourceYear":1977,"position":95,"startSeconds":806.64,"endSeconds":809.61,
     "durationSeconds":2.97,"videoUrl":"https://pub-075ff01374c04555b51c9bc50f258b42.r2.dev/sources/a9733962-e2dd-5f97-bf86-b215fefe1e0e/v4-conditional-luna-1/clips/f21e21f3-a6e5-5c6a-8492-a0cada9eae8f.mp4",
     "thumbnailUrl":"https://pub-075ff01374c04555b51c9bc50f258b42.r2.dev/x.jpg","colorMode":"color","aspectRatio":"4:3","matchTimestampSeconds":807.64,"score":0.266966},
    {"id":"f8b900f1-79ee-5f7c-8924-a166aa940a0a","sourceId":"ba885d36-0e45-5742-9a93-4c8fb2370afe","sourceSlug":"career-america-the-federal-government-time-ba885d36",
     "sourceTitle":"Career America: The Federal Government Time","sourceYear":1991,"position":114,"startSeconds":462.229,"endSeconds":466.9,
     "durationSeconds":4.67,"videoUrl":"https://pub-075ff01374c04555b51c9bc50f258b42.r2.dev/y.mp4","colorMode":"color","aspectRatio":"4:3","score":0.266917},
    {"id":"f8b900f1-79ee-5f7c-8924-a166aa940a0a","sourceSlug":"career-america-the-federal-government-time-ba885d36","startSeconds":1,"endSeconds":2},
    {"id":"broken"}],
    "ranking":{"durationPenalty30":0.02}}
    """

    /// A film's page as the site sends it: its data in a script string, quotes escaped.
    let page = #"""
    <html><head><title>Aeronautics And Space Report 1977 A9733962 — Moving Image Archive</title></head><body>
    <script>self.__next_f.push([1,"{\"clips\":[{\"id\":\"d3f7053d-693b-53f8-bbc5-6664bddd4459\",\"sourceId\":\"a9733962\",\"sourceSlug\":\"aeronautics-and-space-report-1977-a9733962\",\"sourceTitle\":\"Aeronautics and Space Report 1977\",\"sourceYear\":1977,\"position\":0,\"startSeconds\":0,\"endSeconds\":13.714},{\"id\":\"f21e21f3-a6e5-5c6a-8492-a0cada9eae8f\",\"sourceId\":\"a9733962\",\"sourceSlug\":\"aeronautics-and-space-report-1977-a9733962\",\"sourceTitle\":\"Aeronautics and Space Report 1977\",\"sourceYear\":1977,\"position\":95,\"startSeconds\":806.64,\"endSeconds\":809.61}],\"initialClipId\":\"f21e21f3-a6e5-5c6a-8492-a0cada9eae8f\",\"sourceUrl\":\"https://pub-075ff01374c04555b51c9bc50f258b42.r2.dev/sources/a9733962/source.mp4\",\"runningTime\":\"14 min 35 sec\",\"metadata\":{\"creator\":\"NASA\",\"source_url\":\"https://archive.org/details/AeronauticsAndSpaceReport1977\",\"source_date\":null,\"original_collection\":\"Ephemeral Films (Internet Archive collection)\",\"public_domain_status\":\"public_domain\"}}"])</script>
    </body></html>
    """#

    func testSearchResultsAreReadFromTheSitesReply() throws {
        let shots = try MovingImageArchive.parse(Data(searchReply.utf8), query: "propeller airliner taking off")
        XCTAssertEqual(shots.map(\.id), ["f21e21f3-a6e5-5c6a-8492-a0cada9eae8f", "f8b900f1-79ee-5f7c-8924-a166aa940a0a"], "repeats and broken entries are dropped")
        XCTAssertEqual(shots[0].sourceTitle, "Aeronautics and Space Report 1977")
        XCTAssertEqual(shots[0].sourceYear, 1977)
        XCTAssertEqual(shots[0].start, 806.64); XCTAssertEqual(shots[0].end, 809.61)
        XCTAssertEqual(shots[0].url, "https://www.movingimagearchive.com/sources/aeronautics-and-space-report-1977-a9733962?clip=f21e21f3-a6e5-5c6a-8492-a0cada9eae8f")
        XCTAssertThrowsError(try MovingImageArchive.parse(Data("<html>busy</html>".utf8), query: "x"))
    }

    func testTheSearchRequestIsTheOneTheSiteSends() throws {
        let request = MovingImageArchive.request("a DC-3 on a grass field", years: 1935...1949)
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.url?.absoluteString, "https://www.movingimagearchive.com/api/search")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: Any])
        XCTAssertEqual(body["query"] as? String, "a DC-3 on a grass field")
        XCTAssertEqual(body["color"] as? String, "all"); XCTAssertEqual(body["aspectRatio"] as? String, "all")
        XCTAssertEqual(body["offset"] as? Int, 0)
        XCTAssertEqual(body["yearMin"] as? Int, 1935); XCTAssertEqual(body["yearMax"] as? Int, 1949)
        let open = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(MovingImageArchive.request("x", years: nil).httpBody)) as? [String: Any])
        XCTAssertNil(open["yearMin"]); XCTAssertNil(open["yearMax"])
    }

    func testYearsComeFromTheBeatsEra() {
        func beat(_ see: String, match: [String] = []) -> Beat { Beat(id: "B001", line: 1, words: "In 2024 we flew", see: see, match: match) }
        XCTAssertEqual(MovingImageArchive.years(for: beat("A Qantas Constellation", match: ["Qantas", "1950s"])), 1950...1959)
        XCTAssertEqual(MovingImageArchive.years(for: beat("The first 747 lands at Heathrow in 1970")), 1968...1972)
        XCTAssertEqual(MovingImageArchive.years(for: beat("x", match: ["1930s", "1946"])), 1930...1948)
        XCTAssertNil(MovingImageArchive.years(for: beat("An airliner taking off")), "no era, no range; the narration's year doesn't count")
        XCTAssertEqual(MovingImageArchive.years(for: beat("x", match: ["2010s"])), 2010...2019)
        XCTAssertEqual(MovingImageArchive.years(for: beat("x", match: ["1889"])), 1891...1891, "clamped to what the site takes")
    }

    func testAddressesAndKeys() {
        let shot = "https://www.movingimagearchive.com/sources/aeronautics-and-space-report-1977-a9733962?clip=f21e21f3"
        XCTAssertEqual(MovingImageArchive.address(shot), .page(slug: "aeronautics-and-space-report-1977-a9733962", clip: "f21e21f3"))
        XCTAssertEqual(MovingImageArchive.address("https://www.movingimagearchive.com/api/clips/f21e21f3/download"), .shot(id: "f21e21f3"))
        XCTAssertEqual(MovingImageArchive.address("https://pub-075ff01374c04555b51c9bc50f258b42.r2.dev/sources/a/v4/clips/f21e21f3.mp4"), .shot(id: "f21e21f3"))
        XCTAssertNil(MovingImageArchive.address("https://www.youtube.com/watch?v=dQw4w9WgXcQ"))
        // Two shots of one film are one candidate: the film is fetched whole.
        XCTAssertEqual(Candidate.key(shot), Candidate.key("https://movingimagearchive.com/sources/aeronautics-and-space-report-1977-a9733962?clip=other"))
        // Its files and pages share one polite gate.
        XCTAssertEqual(HostGate.site("https://pub-075ff01374c04555b51c9bc50f258b42.r2.dev/sources/a/clips/b.mp4"), "movingimagearchive.com")
        XCTAssertEqual(HostGate.site(shot), "movingimagearchive.com")
        XCTAssertEqual(HostGate.rule("movingimagearchive.com").atOnce, 1)
    }

    func testTheFilmsPageGivesItsLengthRightsAndTheShot() throws {
        let source = MovingImageArchive.source(html: page, clip: "f21e21f3-a6e5-5c6a-8492-a0cada9eae8f")
        XCTAssertEqual(source.title, "Aeronautics and Space Report 1977")
        XCTAssertEqual(source.year, 1977)
        XCTAssertEqual(source.runningSeconds, 875)
        XCTAssertEqual(source.creator, "NASA")
        XCTAssertEqual(source.originalLink, "https://archive.org/details/AeronauticsAndSpaceReport1977")
        XCTAssertEqual(source.rights, "public_domain")
        XCTAssertEqual(source.shot?.start, 806.64); XCTAssertEqual(source.shot?.end, 809.61)
        XCTAssertEqual(source.credit, "Moving Image Archive / NASA / Ephemeral Films (Internet Archive collection) (public domain)")
        XCTAssertEqual(MovingImageArchive.seconds("1 hr 2 min 5 sec"), 3725)
        XCTAssertEqual(MovingImageArchive.seconds("48 sec"), 48)
        XCTAssertNil(MovingImageArchive.seconds("unknown"))

        // Within the limit: the whole film, the shot noted.
        let url = "https://www.movingimagearchive.com/sources/aeronautics-and-space-report-1977-a9733962?clip=f21e21f3-a6e5-5c6a-8492-a0cada9eae8f"
        let address = try XCTUnwrap(MovingImageArchive.address(url))
        let whole = try XCTUnwrap(MovingImageArchive.plan(address, source: source, pageURL: url, longest: 45 * 60))
        XCTAssertTrue(whole.whole)
        XCTAssertEqual(whole.download.absoluteString, "https://www.movingimagearchive.com/api/sources/aeronautics-and-space-report-1977-a9733962/download")
        XCTAssertTrue(whole.notes.contains("806.6–809.6 s in the film"), whole.notes)
        XCTAssertTrue(whole.notes.contains("Rights: public domain"))
        // Over the limit: only the shot.
        let shot = try XCTUnwrap(MovingImageArchive.plan(address, source: source, pageURL: url, longest: 600))
        XCTAssertFalse(shot.whole)
        XCTAssertEqual(shot.download.absoluteString, "https://www.movingimagearchive.com/api/clips/f21e21f3-a6e5-5c6a-8492-a0cada9eae8f/download")
        XCTAssertTrue(shot.notes.contains("over the limit"))
        // A film's page with no shot named and over the limit: left on the web.
        XCTAssertNil(MovingImageArchive.plan(.page(slug: "s", clip: nil), source: source, pageURL: "p", longest: 600))
    }

    func testTheFinderIsGivenTheArchiveAheadOfArchiveOrg() throws {
        var project = FindProject(name: "Test")
        let beat = Beat(id: "B001", line: 1, words: "Qantas flew Constellations", see: "A Qantas Lockheed Constellation taking off", match: ["Qantas", "1950s"],
                        queries: ["qantas constellation 1950s"])
        project.sheet = BeatSheet(beats: [beat], script: "")
        let shots = try MovingImageArchive.parse(Data(searchReply.utf8), query: "A Qantas Lockheed Constellation taking off")
        let prompt = Hunter.prompt(beats: [beat], sheet: project.sheet!, project: project, listings: [], archive: shots, known: [])
        XCTAssertTrue(prompt.contains("https://www.movingimagearchive.com/sources/aeronautics-and-space-report-1977-a9733962?clip=f21e21f3-a6e5-5c6a-8492-a0cada9eae8f | Aeronautics and Space Report 1977 | 1977 | shot at 806.6–809.6 s in the film | color"))
        XCTAssertTrue(prompt.contains("FindGood searched the Moving Image Archive for these beats too."))
        XCTAssertTrue(prompt.contains("the Moving Image Archive (movingimagearchive.com: public-domain films from 1915 to 2008, newsreels, aviation, industrial and space, searchable by the shot and free to reuse) and any other film archive"))
        XCTAssertTrue(Hunter.prompt(beats: [beat], sheet: project.sheet!, project: project, listings: [], known: []).contains("Results (address | film | year | where the shot is | colour | search):\nnone"))

        // What to search: the described shot first, then the beat's ideas, each once.
        XCTAssertEqual(Hunter.archiveQuery(beat, tried: []), "A Qantas Lockheed Constellation taking off")
        XCTAssertEqual(Hunter.archiveQuery(beat, tried: [Hunter.archiveTried(beat.see)]), "qantas constellation 1950s")
        XCTAssertNil(Hunter.archiveQuery(beat, tried: [Hunter.archiveTried(beat.see), Hunter.archiveTried("qantas constellation 1950s")]))
    }
}
