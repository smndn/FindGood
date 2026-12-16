import XCTest
@testable import FindGoodKit

/// The search index (`SearchEngine`) must answer exactly what the plain pass over every clip answers: the same hits in
/// the same order and the same counts, for typed words, filters, quality and day bounds, each order, shots or clips,
/// and the spoken and review searches.
final class SearchEngineTests: XCTestCase {
    static let airlines = ["Qantas", "Qantas Airways", "Singapore Airlines", "Emirates", "IndiGo", "Air India", "Zürich Air", "Virgin Australia"]
    static let aircraft = ["Airbus A380", "Airbus A380-800", "Boeing 787-9", "Boeing 777-300ER", "Airbus A320neo"]
    static let words = ["apron", "golden hour", "taxi", "wing view", "rain on the window", "pushback tug", "night lights", "café crème", "über-long", "it's"]

    /// A library with a bit of everything search reads: descriptions, tags, facets, places, shots, transcripts, unclassified
    /// clips, music, and non-ASCII words.
    func library(_ count: Int, seed: Int = 7) -> [ClipRecord] {
        var rng = SystemRandomNumberGenerator()
        _ = rng
        var records: [ClipRecord] = []
        for n in 0..<count {
            let k = (n * 7919 + seed) % 10_007
            var record = ClipRecord(id: "fg1-\(n)", source: .init(root: "/raid", relativePath: "T\(n % 9)/R\(k % 13)/cam/\(n).MOV", byteSize: Int64(1_000 + k % 50 * 1000), modified: .distantPast))
            record.media = .init(durationSeconds: Double(5 + k % 40), width: 1920, height: 1080)
            record.media?.recorded = k % 6 == 0 ? nil : Date(timeIntervalSince1970: 1_780_000_000 + Double(k % 97) * 3600)
            if k % 11 != 0 {
                let airline = Self.airlines[k % Self.airlines.count], plane = Self.aircraft[k % Self.aircraft.count]
                let said = Self.words[k % Self.words.count]
                record.classification = .init(tier: Tier.allCases[k % 5], kind: .bRoll, confidence: 1,
                                              description: "\(airline) \(plane) \(said), clip \(n)", tags: [Self.words[(k + 3) % Self.words.count]],
                                              facets: ["airlines": [airline], "aircraft": [plane], "airports": [["SYD", "SIN", "DXB", "BOM"][k % 4]],
                                                       "cabin_class": k % 3 == 0 ? ["business"] : [], "location": k % 5 == 0 ? ["Sydney"] : []],
                                              quality: 1 + k % 5, hero: k % 17 == 0, light: ["day", "golden hour", "night"][k % 3], issues: k % 4 == 0 ? ["blur"] : [],
                                              shot: .init(type: "wide", motion: "static", creatorInFrame: false),
                                              shots: k % 7 == 0 ? [] : [.init(start: 0, end: 4, description: "\(airline) tail", subjects: ["tail"], size: "wide", motion: "static",
                                                            role: "establishing", quality: 1 + (k / 3) % 5, hero: k % 9 == 0),
                                                      .init(start: 4, end: 9, description: "\(plane) \(said)", subjects: ["aircraft"], size: "close", motion: "pan",
                                                            role: "cutaway", quality: 1 + (k / 5) % 5, hero: false)],
                                              reason: "", model: "m", effort: nil, briefId: "b", at: .distantPast)
            }
            record.library = k % 8 == 0 ? nil : .init(relativePath: record.source.relativePath, copiedAt: .distantPast)
            if k % 19 == 0 { record.music = ClipRecord.Music() }
            records.append(record)
        }
        return records
    }

    func assertSame(_ catalog: SearchCatalog, _ base: [ClipRecord], _ query: SearchQuery, kind: SearchCatalog.Kind, shots: Bool, order: ClipSearch.Order,
                    classifiedOnly: Bool, file: StaticString = #filePath, line: UInt = #line) {
        let new = catalog.run(base, query, kind: kind, shots: shots, order: order, classifiedOnly: classifiedOnly)
        let old = catalog.legacyRun(base, query, kind: kind, shots: shots, order: order, classifiedOnly: classifiedOnly)
        let what = "\(kind) \"\(query.text)\" \(query.chosen) q\(query.minimumQuality) hero \(query.heroOnly) \(order) shots \(shots)"
        XCTAssertEqual(new.hits.map(\.id), old.hits.map(\.id), what, file: file, line: line)
        XCTAssertEqual(Set(new.counts.keys), Set(old.counts.keys), what, file: file, line: line)
        for (facet, counts) in old.counts { XCTAssertEqual(new.counts[facet], counts, "\(what) \(facet)", file: file, line: line) }
    }

    func testTheIndexAnswersExactlyWhatThePlainPassAnswers() {
        let records = library(1_500)
        let catalog = SearchCatalog(records: records, brief: .aviation)
        let base = records.filter { $0.library != nil || $0.origin != nil }
        var queries: [SearchQuery] = []
        for text in ["", "q", "qa", "qantas", "qantas a3", "a380", "380-8", "golden", "hour golden", "zür", "zurich", "über", "café", "it", "s", "clip 1", "-", "nothing-here", "TAIL",
                     "rain window", "3", "787 9"] {
            var q = SearchQuery(); q.text = text; queries.append(q)
        }
        var filtered = SearchQuery(); filtered.chosen = ["airlines": ["Qantas"]]; queries.append(filtered)
        filtered.chosen["cabin_class"] = ["business"]; queries.append(filtered)
        filtered.text = "tail"; queries.append(filtered)
        var two = SearchQuery(); two.chosen = ["airlines": ["Emirates", "IndiGo"], "aircraft": ["Airbus A380"]]; queries.append(two)
        var quality = SearchQuery(); quality.minimumQuality = 4; quality.text = "a"; queries.append(quality)
        var hero = SearchQuery(); hero.heroOnly = true; queries.append(hero)
        var days = SearchQuery(); days.from = "2026-01-01"; days.to = "2026-06-30"; queries.append(days)
        var unknown = SearchQuery(); unknown.chosen = ["airlines": ["Nobody"]]; queries.append(unknown)
        for query in queries {
            for order in ClipSearch.Order.allCases {
                assertSame(catalog, base, query, kind: .search, shots: true, order: order, classifiedOnly: true)
            }
            assertSame(catalog, base, query, kind: .search, shots: false, order: .best, classifiedOnly: true)
            assertSame(catalog, records, query, kind: .search, shots: true, order: .best, classifiedOnly: false)
            assertSame(catalog, base, query, kind: .review, shots: false, order: .best, classifiedOnly: true)
            assertSame(catalog, base.filter { $0.transcript != nil }, query, kind: .spoken, shots: false, order: .best, classifiedOnly: false)
        }
    }

    func testRecordsTheCatalogDoesntKnowYetAreSearchedThePlainWay() {
        let records = library(300)
        let catalog = SearchCatalog(records: Array(records.prefix(200)), brief: .aviation)
        // The app shows a newly taken-in clip before its catalog is made again; one record changed since, too.
        var base = records
        base[3].classification?.description = "Brand new words here"
        for text in ["", "brand", "qantas", "clip 25"] {
            var query = SearchQuery(); query.text = text
            assertSame(catalog, base, query, kind: .search, shots: true, order: .best, classifiedOnly: true)
        }
    }

    func testTypingAWordLetterByLetterReusesWhatTheLastLetterFound() {
        let records = library(2_000)
        let catalog = SearchCatalog(records: records, brief: .aviation)
        var query = SearchQuery()
        for letter in "qantas" {
            query.text.append(letter)
            assertSame(catalog, records, query, kind: .search, shots: true, order: .best, classifiedOnly: true)
        }
    }

    func testACatalogMadeAgainAfterOneClipChangesReusesTheRestAndAnswersTheSame() {
        var records = library(800)
        let first = SearchCatalog(records: records, brief: .aviation)
        records[10].classification?.description = "A changed description about gliders"
        records[11].classification?.facets["airlines"] = ["Qantas Airways"]
        records.append(library(801)[800])
        let reused = SearchCatalog(records: records, brief: .aviation, reusing: first)
        let fresh = SearchCatalog(records: records, brief: .aviation)
        for text in ["", "gliders", "qantas", "clip 80"] {
            var query = SearchQuery(); query.text = text
            let a = reused.run(records, query, kind: .search, shots: true, order: .best, classifiedOnly: true)
            let b = fresh.legacyRun(records, query, kind: .search, shots: true, order: .best, classifiedOnly: true)
            XCTAssertEqual(a.hits.map(\.id), b.hits.map(\.id), text)
            for (facet, counts) in b.counts { XCTAssertEqual(a.counts[facet], counts, "\(text) \(facet)") }
        }
        XCTAssertEqual(reused.placesByCountry, fresh.placesByCountry)
    }

    /// Every way search reads a catalog, compared between two catalogs (and the plain pass of the first).
    func assertCatalogsAgree(_ a: SearchCatalog, _ b: SearchCatalog, _ records: [ClipRecord], _ what: String, file: StaticString = #filePath, line: UInt = #line) {
        let base = records.filter { $0.library != nil || $0.origin != nil }
        var queries: [SearchQuery] = []
        for text in ["", "qantas", "a38", "gliders", "golden hour", "zür", "clip 1", "tail"] { var q = SearchQuery(); q.text = text; queries.append(q) }
        var filtered = SearchQuery(); filtered.chosen = ["airlines": ["Qantas"], "cabin_class": ["business"]]; queries.append(filtered)
        var aircraft = SearchQuery(); aircraft.chosen = ["aircraft": ["Airbus A380"]]; aircraft.text = "a"; queries.append(aircraft)
        for query in queries {
            for (kind, shelf) in [(SearchCatalog.Kind.search, base), (.review, base), (.spoken, base.filter(\.hasTranscript))] {
                let x = a.run(shelf, query, kind: kind, shots: kind == .search, order: .best, classifiedOnly: kind != .spoken)
                let y = b.run(shelf, query, kind: kind, shots: kind == .search, order: .best, classifiedOnly: kind != .spoken)
                let z = a.legacyRun(shelf, query, kind: kind, shots: kind == .search, order: .best, classifiedOnly: kind != .spoken)
                let label = "\(what): \(kind) \"\(query.text)\" \(query.chosen)"
                XCTAssertEqual(x.hits.map(\.id), y.hits.map(\.id), label, file: file, line: line)
                XCTAssertEqual(x.hits.map(\.id), z.hits.map(\.id), label + " (plain pass)", file: file, line: line)
                XCTAssertEqual(x.hits.map { $0.quote?.text }, z.hits.map { $0.quote?.text }, label, file: file, line: line)
                XCTAssertEqual(Set(x.counts.keys), Set(y.counts.keys), label, file: file, line: line)
                for (facet, counts) in y.counts { XCTAssertEqual(x.counts[facet], counts, "\(label) \(facet)", file: file, line: line) }
                for (facet, counts) in z.counts { XCTAssertEqual(x.counts[facet], counts, "\(label) \(facet) (plain pass)", file: file, line: line) }
            }
        }
        XCTAssertEqual(a.placesByCountry, b.placesByCountry, what, file: file, line: line)
        for text in ["qantas a380", "singapore", "syd", "business"] {
            XCTAssertEqual(QueryVocabulary(catalog: a).hints(text), QueryVocabulary(records: records, facets: a.prepared).hints(text), "\(what) hints \(text)", file: file, line: line)
        }
    }

    func testAChangedClipIsRefiledAloneAndTheCatalogAnswersAsIfMadeAfresh() {
        var records = library(900)
        for i in records.indices where i % 3 == 0 {
            records[i].transcript = ClipTranscript(version: 1, engine: "test", locale: "en_AU",
                                                    segments: [.init(start: 0, end: 2, text: "Golden hour over the apron"), .init(start: 2, end: 4, text: "the Qantas A380 taxis")],
                                                    at: Date(timeIntervalSince1970: 0))
        }
        let catalog = SearchCatalog(records: records, brief: .aviation)
        let made = catalog.work.docs
        XCTAssertEqual(made, records.count)
        // Spoken search used once, so later changes keep its lines up to date too.
        _ = catalog.run(records.filter(\.hasTranscript), SearchQuery(), kind: .spoken, shots: false, order: .best, classifiedOnly: false)
        var rng = SystemRandomNumberGenerator()
        for round in 0..<12 {
            var changed = Set<String>()
            let i = Int.random(in: 0..<records.count, using: &rng)
            switch round % 6 {
            case 0: records[i].classification?.description = "A changed description about gliders \(round)"
            case 1: records[i].classification?.facets["airlines"] = ["Qantas Airways"]   // a spelling that merges with Qantas
            case 2: records[i].classification = nil                                         // unclassified now
            case 3: records[i].transcript = ClipTranscript(version: 1, engine: "test", locale: "en_AU", segments: [.init(start: 1, end: 3, text: "Gliders over Zürich")], at: Date(timeIntervalSince1970: 0))
            case 4: records.remove(at: i)                                                   // gone
            default:
                var added = library(1, seed: 900 + round)[0]
                added.id = "fg1-added-\(round)"
                records.append(added)
                changed.insert(added.id)
            }
            if round % 6 != 4 && round % 6 != 5 { changed.insert(records[i].id) }
            let hint: Set<String>? = round % 6 == 4 ? nil : changed
            let before = catalog.work.docs
            catalog.update(records, changed: hint)
            XCTAssertLessThanOrEqual(catalog.work.docs - before, 1, "round \(round): only the changed clip was worked out")
            assertCatalogsAgree(catalog, SearchCatalog(records: records, brief: .aviation), records, "round \(round)")
        }
        // The clips spelled the way a name is shown change to its other spelling: the name changes, and the clips that
        // had that spelling all along are refiled too.
        var counts: [String: Int] = [:]
        for record in records { for value in record.classification?.facets["airlines"] ?? [] where value.hasPrefix("Qantas") { counts[value, default: 0] += 1 } }
        let shown = SearchCatalog.mergedNames(counts, facet: "airlines")["Qantas"]!
        let other = shown == "Qantas" ? "Qantas Airways" : "Qantas"
        XCTAssertGreaterThan(counts[other] ?? 0, 0)
        let refiledBefore = catalog.work.refiled
        var flips = Set<String>()
        for i in records.indices where records[i].classification?.facets["airlines"] == [shown] { records[i].classification?.facets["airlines"] = [other]; flips.insert(records[i].id) }
        catalog.update(records, changed: flips)
        XCTAssertGreaterThan(catalog.work.refiled, refiledBefore)
        assertCatalogsAgree(catalog, SearchCatalog(records: records, brief: .aviation), records, "after a name flip")
        // The same id twice: the last one counts, as in a catalog made afresh.
        var twice = records
        var copy = records[5]
        copy.classification?.description = "The second copy says gliders"
        twice.append(copy)
        catalog.update(twice, changed: nil)
        assertCatalogsAgree(catalog, SearchCatalog(records: twice, brief: .aviation), twice, "a duplicated id")
    }

    func testAnOlderUpdateArrivingLateIsIgnoredAndSearchesRunWhileUpdatesLand() async {
        let records = library(1_500)
        let catalog = SearchCatalog(records: records, brief: .aviation)
        var newer = records
        newer[0].classification?.description = "Newest words gliders"
        catalog.update(newer, changed: [newer[0].id], revision: 2)
        catalog.update(records, changed: [records[0].id], revision: 1)
        XCTAssertTrue(catalog.text(newer[0]).contains("gliders"), "the older update didn't undo the newer one")
        // Searches on other threads while updates land: each sees a whole catalog, before or after.
        await withTaskGroup(of: Void.self) { group in
            for n in 0..<8 {
                group.addTask {
                    var q = SearchQuery(); q.text = n % 2 == 0 ? "qantas" : "gliders"
                    for _ in 0..<10 { _ = catalog.run(newer, q, kind: .search, shots: true, order: .best, classifiedOnly: true) }
                }
            }
            group.addTask {
                var current = newer
                for round in 0..<20 {
                    current[round].classification?.description = "Round \(round) gliders"
                    catalog.update(current, changed: [current[round].id], revision: 3 + round)
                }
            }
        }
        var final = newer
        for round in 0..<20 { final[round].classification?.description = "Round \(round) gliders" }
        var q = SearchQuery(); q.text = "gliders"
        XCTAssertEqual(catalog.run(final, q, kind: .search, shots: false, order: .best, classifiedOnly: true).hits.map(\.id),
                       SearchCatalog(records: final, brief: .aviation).legacyRun(final, q, kind: .search, shots: false, order: .best, classifiedOnly: true).hits.map(\.id))
    }

    func testWordsAreRunsOfLettersDigitsAndHyphens() {
        XCTAssertEqual(CatalogState.tokens("qantas a380-800, wing (view) it's"), ["qantas", "a380-800", "wing", "view", "it", "s"])
        XCTAssertEqual(CatalogState.tokens("zürich · café-crème 3"), ["zürich", "café-crème", "3"])
        XCTAssertEqual(CatalogState.tokens(""), [])
    }
}
