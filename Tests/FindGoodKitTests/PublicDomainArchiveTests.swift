import XCTest
@testable import FindGoodKit
import CutGoodCore

final class PublicDomainArchiveTests: XCTestCase {
    let base = "http://warehouse:8082"

    /// As `POST /api/search` answers (apps/public-domain/src/public_domain/server.py): two shots, a repeat, a broken entry.
    let searchReply = """
    {"query":"propeller airliner taking off","mode":"hybrid","total":3,"offset":0,"limit":24,"clips":[
    {"id":"sh-0001","sourceId":"src-1","sourceSlug":"aeronautics-and-space-report-1977","sourceTitle":"Aeronautics and Space Report 1977",
     "sourceYear":1977,"sourceDurationSeconds":875.0,"width":640,"height":480,"startSeconds":806.64,"endSeconds":809.61,"durationSeconds":2.97,
     "score":1.0,"visualScore":0.31,"textScore":null,"transcript":"The new airliner climbs away","aiUse":"broll",
     "aiDescription":"A four-engined propeller airliner lifts off a runway","aiSummary":null,
     "thumbnailUrl":"/api/clips/sh-0001/thumb.jpg","sheetUrl":"/api/sources/aeronautics-and-space-report-1977/sheet.jpg",
     "clipDownloadUrl":"/api/clips/sh-0001/download","sourceDownloadUrl":"/api/sources/aeronautics-and-space-report-1977/download",
     "provenance":{"archive":"internet_archive","collection":"prelinger","creator":"NASA","originalUrl":"https://archive.org/details/AeronauticsAndSpaceReport1977",
                   "rightsStatus":"public_domain","rightsBasis":"US federal government work","credit":"NASA, via the Internet Archive (Prelinger)"}},
    {"id":"sh-0002","sourceId":"src-2","sourceSlug":"universal-newsreel-1950","sourceTitle":"Universal Newsreel 1950","sourceYear":1950,
     "startSeconds":12,"endSeconds":18.5,"score":0.8,"thumbnailUrl":"http://warehouse:8082/api/clips/sh-0002/thumb.jpg",
     "provenance":{"archive":"nara","collection":"universal_newsreels","creator":"Universal","rightsStatus":"public_domain","credit":null}},
    {"id":"sh-0002","sourceSlug":"universal-newsreel-1950","startSeconds":1,"endSeconds":2},
    {"id":"broken"}]}
    """

    let sourceReply = """
    {"id":"src-1","slug":"aeronautics-and-space-report-1977","title":"Aeronautics and Space Report 1977","description":"NASA's yearly report.",
     "year":1977,"durationSeconds":875.0,"width":640,"height":480,
     "provenance":{"archive":"internet_archive","collection":"prelinger","creator":"NASA","originalUrl":"https://archive.org/details/AeronauticsAndSpaceReport1977",
                   "rightsStatus":"public_domain","rightsBasis":"US federal government work","credit":"NASA, via the Internet Archive (Prelinger)"},
     "shots":[{"id":"sh-0000","startSeconds":0,"endSeconds":13.7},{"id":"sh-0001","startSeconds":806.64,"endSeconds":809.61}],
     "transcript":[{"start":0,"end":4,"text":"Nineteen seventy-seven."},{"start":4,"end":8,"text":"A year in the air."}]}
    """

    func testSearchResultsAreReadFromTheVaultsReply() throws {
        let shots = try PublicDomainArchive.parse(Data(searchReply.utf8), query: "propeller airliner taking off", base: base + "/")
        XCTAssertEqual(shots.map(\.id), ["sh-0001", "sh-0002"], "repeats and broken entries are dropped")
        let first = shots[0]
        XCTAssertEqual(first.sourceTitle, "Aeronautics and Space Report 1977")
        XCTAssertEqual(first.sourceYear, 1977)
        XCTAssertEqual(first.start, 806.64); XCTAssertEqual(first.end, 809.61)
        XCTAssertEqual(first.width, 640)
        XCTAssertEqual(first.visualScore, 0.31); XCTAssertNil(first.textScore)
        XCTAssertEqual(first.summary, "A four-engined propeller airliner lifts off a runway")
        XCTAssertEqual(first.thumbnailURL?.absoluteString, "http://warehouse:8082/api/clips/sh-0001/thumb.jpg", "relative links resolve on the vault")
        XCTAssertEqual(first.clipDownloadURL?.absoluteString, "http://warehouse:8082/api/clips/sh-0001/download")
        XCTAssertEqual(first.url, "http://warehouse:8082/sources/aeronautics-and-space-report-1977?clip=sh-0001")
        XCTAssertEqual(first.provenance.rightsBasis, "US federal government work")
        XCTAssertEqual(shots[1].thumbnailURL?.absoluteString, "http://warehouse:8082/api/clips/sh-0002/thumb.jpg")
        XCTAssertThrowsError(try PublicDomainArchive.parse(Data("<html>busy</html>".utf8), query: "x", base: base))
    }

    func testTheSearchRequest() throws {
        let request = try XCTUnwrap(PublicDomainArchive.request("a DC-3 on a grass field", years: 1935...1949, mode: .visual,
                                                                collections: ["prelinger"], count: 8, base: base + "/"))
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.url?.absoluteString, "http://warehouse:8082/api/search")
        XCTAssertEqual(request.timeoutInterval, 15)
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: Any])
        XCTAssertEqual(body["query"] as? String, "a DC-3 on a grass field")
        XCTAssertEqual(body["mode"] as? String, "visual")
        XCTAssertEqual(body["limit"] as? Int, 8); XCTAssertEqual(body["offset"] as? Int, 0)
        XCTAssertEqual(body["yearMin"] as? Int, 1935); XCTAssertEqual(body["yearMax"] as? Int, 1949)
        XCTAssertEqual(body["collections"] as? [String], ["prelinger"])
        let open = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(XCTUnwrap(PublicDomainArchive.request("x", years: nil, base: base)).httpBody)) as? [String: Any])
        XCTAssertNil(open["yearMin"]); XCTAssertNil(open["collections"]); XCTAssertEqual(open["mode"] as? String, "hybrid")

        let recent = try XCTUnwrap(PublicDomainArchive.recentRequest(years: 1990...2030, collection: "ryanair", count: 60, base: base + "/"))
        XCTAssertEqual(recent.url?.path, "/api/clips/recent")
        let queryItems = Dictionary(uniqueKeysWithValues: (URLComponents(url: try XCTUnwrap(recent.url), resolvingAgainstBaseURL: false)?.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        XCTAssertEqual(queryItems["limit"], "60")
        XCTAssertEqual(queryItems["collection"], "ryanair")
        XCTAssertEqual(queryItems["yearMin"], "1990")
        XCTAssertEqual(queryItems["yearMax"], "2030")
        XCTAssertEqual(queryItems["cleanOnly"], "true")
    }

    func testProvenanceAndCredit() throws {
        let source = try PublicDomainArchive.parseSource(Data(sourceReply.utf8))
        XCTAssertEqual(source.slug, "aeronautics-and-space-report-1977")
        XCTAssertEqual(source.durationSeconds, 875)
        XCTAssertEqual(source.shot("sh-0001")?.start, 806.64)
        XCTAssertEqual(source.transcript, "Nineteen seventy-seven. A year in the air.")
        XCTAssertEqual(source.provenance.creditLine, "NASA, via the Internet Archive (Prelinger)", "the vault's own credit first")
        let composed = PublicDomainArchive.Provenance(archive: "nara", collection: "universal_newsreels", creator: "Universal", rightsStatus: "public_domain")
        XCTAssertEqual(composed.creditLine, "Public Domain / Universal / universal_newsreels / nara (public domain)")
        XCTAssertEqual(PublicDomainArchive.Provenance(rightsStatus: "publicdomain").rights, "public domain")

        let health = try PublicDomainArchive.parseHealth(Data(#"{"ok":true,"sources":12,"indexed":10,"shots":3400,"embedded":3300,"storage":{"vaultFreeBytes":4000000000000,"vaultTotalBytes":4900000000000}}"#.utf8))
        XCTAssertEqual(health, PublicDomainArchive.Health(ok: true, sources: 12, indexed: 10, shots: 3400, embedded: 3300, vaultFreeBytes: 4_000_000_000_000, vaultTotalBytes: 4_900_000_000_000))
        let stats = try PublicDomainArchive.parseStats(Data(#"{"sources_total":12,"by_collection":[{"archive":"internet_archive","collection":"prelinger","films":8,"indexed":7,"enriched":2}],"shots_total":3400,"shots_embedded":3300}"#.utf8))
        XCTAssertEqual(stats.sourcesTotal, 12); XCTAssertEqual(stats.shotsEmbedded, 3300)
        XCTAssertEqual(stats.collections.first?.id, "internet_archive/prelinger")
    }

    func testAddressesAndKeys() {
        let shot = "http://warehouse:8082/sources/aeronautics-and-space-report-1977?clip=sh-0001"
        XCTAssertEqual(PublicDomainArchive.address(shot), .page(slug: "aeronautics-and-space-report-1977", clip: "sh-0001"))
        XCTAssertEqual(PublicDomainArchive.address("http://warehouse:8082/api/sources/aeronautics-and-space-report-1977/download"),
                       .page(slug: "aeronautics-and-space-report-1977", clip: nil))
        XCTAssertEqual(PublicDomainArchive.address("http://WAREHOUSE:8082/api/clips/sh-0001/download?pad=2.0"), .shot(id: "sh-0001"))
        XCTAssertEqual(PublicDomainArchive.address("http://warehouse:8082/api/clips/sh-0001/thumb.jpg"), .shot(id: "sh-0001"))
        XCTAssertNil(PublicDomainArchive.address("http://warehouse:8083/sources/x"), "another service on Warehouse")
        XCTAssertNil(PublicDomainArchive.address("https://www.movingimagearchive.com/sources/x?clip=y"))
        XCTAssertNil(PublicDomainArchive.address("https://www.youtube.com/watch?v=dQw4w9WgXcQ"))
        XCTAssertEqual(PublicDomainArchive.address("http://vault.local:9000/sources/s?clip=c", base: "http://vault.local:9000/"), .page(slug: "s", clip: "c"))

        // The key keeps the vault's http address (no https rewrite) and the shot: one shot is one clip.
        XCTAssertEqual(Candidate.key(shot), shot)
        XCTAssertEqual(Candidate.key("http://warehouse:8082/api/sources/aeronautics-and-space-report-1977?clip=sh-0001&utm_source=x"), shot)
        XCTAssertNotEqual(Candidate.key(shot), Candidate.key("http://warehouse:8082/sources/aeronautics-and-space-report-1977?clip=sh-0002"))
        XCTAssertEqual(Candidate(url: shot, media: .video, beats: ["B001"]).id, shot)
        XCTAssertEqual(PublicDomainArchive.normalized("  http://warehouse:8082/// "), "http://warehouse:8082")
    }

    func testVaultSourcesAreTierOneAndNeverBlocked() {
        var list = SourceList.builtIn
        let shot = "http://warehouse:8082/sources/universal-newsreel-1950?clip=sh-0002"
        let verdict = list.judge(SourceList.Identity(url: shot, title: "Universal Newsreel 1950", channel: "Public Domain"))
        XCTAssertEqual(verdict.tier, .media)
        XCTAssertEqual(verdict.reason, "Public Domain vault (Warehouse)")
        XCTAssertFalse(list.block(SourceList.Identity(url: shot, channel: "Public Domain")))
    }

    func testThePlanTakesTheShotAloneOrTheWholeFilm() throws {
        let source = try PublicDomainArchive.parseSource(Data(sourceReply.utf8))
        let url = "http://warehouse:8082/sources/aeronautics-and-space-report-1977?clip=sh-0001"
        let address = try XCTUnwrap(PublicDomainArchive.address(url))
        // A shot named: just the shot, frame-accurate, with its place in the film, original and rights in the notes.
        let shot = try XCTUnwrap(PublicDomainArchive.plan(address, source: source, pageURL: url, base: base, longest: 600))
        XCTAssertFalse(shot.whole)
        XCTAssertEqual(shot.download.absoluteString, "http://warehouse:8082/api/clips/sh-0001/download?pad=2.0")
        XCTAssertTrue(shot.notes.contains("806.6–809.6 s in the film"), shot.notes)
        XCTAssertTrue(shot.notes.contains("Original: https://archive.org/details/AeronauticsAndSpaceReport1977"), shot.notes)
        XCTAssertTrue(shot.notes.contains("Rights: public domain (US federal government work)"), shot.notes)
        // No shot named, within the limit: the whole film.
        let whole = try XCTUnwrap(PublicDomainArchive.plan(.page(slug: source.slug, clip: nil), source: source, pageURL: "p", base: base, longest: 45 * 60))
        XCTAssertTrue(whole.whole)
        XCTAssertEqual(whole.download.absoluteString, "http://warehouse:8082/api/sources/aeronautics-and-space-report-1977/download")
        // No shot named, over the limit: left alone.
        XCTAssertNil(PublicDomainArchive.plan(.page(slug: source.slug, clip: nil), source: source, pageURL: "p", base: base, longest: 600))
        // A shot by id alone.
        XCTAssertEqual(PublicDomainArchive.plan(.shot(id: "sh-9"), source: nil, pageURL: "p", base: base, longest: 600)?.download.absoluteString,
                       "http://warehouse:8082/api/clips/sh-9/download?pad=2.0")
    }

    func testTheFinderIsGivenTheVaultFirst() throws {
        var project = FindProject(name: "Test")
        let beat = Beat(id: "B001", line: 1, words: "Qantas flew Constellations", see: "A Qantas Lockheed Constellation taking off", match: ["Qantas", "1950s"],
                        queries: ["qantas constellation 1950s"])
        project.sheet = BeatSheet(beats: [beat], script: "")
        let vault = try PublicDomainArchive.parse(Data(searchReply.utf8), query: "A Qantas Lockheed Constellation taking off", base: base)
        let prompt = Hunter.prompt(beats: [beat], sheet: project.sheet!, project: project, listings: [], vault: vault, known: [])
        XCTAssertTrue(prompt.contains("- http://warehouse:8082/sources/aeronautics-and-space-report-1977?clip=sh-0001 | Aeronautics and Space Report 1977 | 1977 | shot at 806.6–809.6 s in the film | prelinger | shows: A four-engined propeller airliner lifts off a runway | searched: A Qantas Lockheed Constellation taking off"), prompt)
        let vaultAt = try XCTUnwrap(prompt.range(of: "FindGood searched its own private Public Domain vault first"))
        let archiveAt = try XCTUnwrap(prompt.range(of: "FindGood searched the Moving Image Archive for these beats too."))
        XCTAssertLessThan(vaultAt.lowerBound, archiveAt.lowerBound, "the vault comes before the Moving Image Archive")
        XCTAssertTrue(prompt.contains("FindGood's own private Public Domain vault first"), "and in where the finder looks")
        XCTAssertTrue(Hunter.prompt(beats: [beat], sheet: project.sheet!, project: project, listings: [], known: [])
            .contains("Results (address | film | year | where the shot is | collection | what it shows | search):\nnone"))

        // The vault's searches are kept apart from the Moving Image Archive's.
        XCTAssertEqual(Hunter.archiveQuery(beat, tried: [Hunter.archiveTried(beat.see)], mark: Hunter.vaultTried), beat.see)
        XCTAssertEqual(Hunter.archiveQuery(beat, tried: [Hunter.vaultTried(beat.see)], mark: Hunter.vaultTried), "qantas constellation 1950s")
        XCTAssertEqual(Hunter.vaultTried("x"), "Public Domain: x")
    }

    func testOffTheTailnetNothingWaitsOrFails() async throws {
        // Turned off: no request at all.
        let none = try await PublicDomainArchive.search("anything", baseURL: "")
        XCTAssertTrue(none.isEmpty)
        let blank = try await PublicDomainArchive.search("   ", baseURL: base)
        XCTAssertTrue(blank.isEmpty)
        // Nothing listening: a quick failure (a URLError the hunt notes), never a long wait.
        let started = Date()
        do {
            _ = try await PublicDomainArchive.search("a DC-3", baseURL: "http://127.0.0.1:9")
            XCTFail("nothing answers on port 9")
        } catch {
            XCTAssertTrue(error is URLError, "\(error)")
        }
        do {
            _ = try await PublicDomainArchive.health(baseURL: "http://127.0.0.1:9")
            XCTFail("nothing answers on port 9")
        } catch {}
        XCTAssertLessThan(Date().timeIntervalSince(started), 13)

        // After a failure the hunt leaves the vault alone for a while; an answer clears that.
        let unreachable = PublicDomainArchive.Unreachable()
        let resting0 = await unreachable.resting()
        XCTAssertFalse(resting0)
        await unreachable.failed()
        let resting1 = await unreachable.resting()
        XCTAssertTrue(resting1)
        let later = await unreachable.resting(now: Date().addingTimeInterval(301))
        XCTAssertFalse(later)
        await unreachable.answered()
        let resting2 = await unreachable.resting()
        XCTAssertFalse(resting2)
    }
}
