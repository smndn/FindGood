import XCTest
@testable import FindGoodKit
import CutGoodCore

final class FindGoodKitTests: XCTestCase {
    func testSheetLayoutFollowsLengthAndShape() {
        let landscape = SheetLayout(durationSeconds: 45, width: 3840, height: 2160)
        XCTAssertEqual([landscape.frames, landscape.columns, landscape.rows], [16, 4, 4])
        let long = SheetLayout(durationSeconds: 1200, width: 3840, height: 2160)
        XCTAssertEqual(long.frames, 30)
        XCTAssertEqual(long.columns * long.rows, 30)
        let vertical = SheetLayout(durationSeconds: 5.5, width: 2160, height: 3840)
        XCTAssertEqual(vertical.frames, 9)
        XCTAssertGreaterThan(vertical.cellHeight, vertical.cellWidth)
        XCTAssertGreaterThan(vertical.columns, vertical.rows)
        XCTAssertEqual(SheetLayout(durationSeconds: 1.5, width: 1920, height: 1080).frames, 4)
    }

    func testSampleTimesAreMidSpan() {
        let layout = SheetLayout(durationSeconds: 3, width: 1920, height: 1080)
        XCTAssertEqual(layout.times(durationSeconds: 4), [0.5, 1.5, 2.5, 3.5])
    }

    func testTimecode() {
        XCTAssertEqual(ContactSheetMaker.timecode(7.5), "0:07.5")
        XCTAssertEqual(ContactSheetMaker.timecode(252), "4:12")
        XCTAssertEqual(ContactSheetMaker.timecode(3723), "1:02:03")
    }

    func testISO6709() {
        let place = MediaProbe.location(iso6709: "+19.0911+072.8553+011.331/")
        XCTAssertEqual(place?.latitude, 19.0911)
        XCTAssertEqual(place?.longitude, 72.8553)
        XCTAssertEqual(place?.altitude, 11.331)
        XCTAssertEqual(MediaProbe.location(iso6709: "-37.6690+144.8410/")?.altitude, nil)
        XCTAssertNil(MediaProbe.location(iso6709: "nowhere"))
    }

    func testSceneAwareTimesPutAFrameAfterEveryChange() {
        let layout = SheetLayout(durationSeconds: 120, width: 1920, height: 1080)
        let times = layout.times(durationSeconds: 120, changes: [10, 50, 51, 90])
        XCTAssertEqual(times.count, layout.frames)
        XCTAssertEqual(times, times.sorted())
        for change in [10.0, 50, 90] { XCTAssertTrue(times.contains { $0 > change && $0 < change + 1 }, "no frame after \(change)") }
        XCTAssertEqual(layout.times(durationSeconds: 120, changes: []), layout.times(durationSeconds: 120))
    }

    func testReplyParsingKeepsOnlyKnownValuesAndSnapsShots() throws {
        let text = """
        ```json
        {"tier":"definitely","kind":"timelapse-source","confidence":1.4,"description":"Qantas jet in fog.","tags":["Fog","fog","Qantas"],
         "quality":7,"hero":true,"light":"Golden-Hour","weather":"sleet","people":"none","mood":"calm","issues":["reflections","smudge"],
         "creator_in_frame":false,
         "facets":{"airlines":["Qantas"],"registrations":[" VH-UZI "],"cabin_class":["Business","lie-flat"],"airports":["mel","Melbourne"]},
         "shots":[{"start_s":50,"end_s":131,"description":"Tail","subjects":["tail"],"size":"close","motion":"static","role":"detail","quality":4,"hero":false},
                  {"start_s":-2,"end_s":49,"description":"Wide","subjects":["apron"],"size":"wide","motion":"pan","role":"establishing","quality":5,"hero":true},
                  {"start_s":70,"end_s":70.2,"description":"blip","subjects":[],"size":"wide","motion":"static","role":"cutaway","quality":1,"hero":false}],
         "reason":"steady"}
        ```
        """
        let reply = try Classifier.parse(text, brief: .aviation, duration: 120, changes: [52], frames: 20)
        XCTAssertEqual(reply.tier, .definitely)
        XCTAssertEqual(reply.confidence, 1)
        XCTAssertEqual(reply.quality, 5)
        XCTAssertEqual(reply.tags, ["fog", "qantas"])
        XCTAssertEqual(reply.light, "golden-hour")
        XCTAssertNil(reply.weather)
        XCTAssertEqual(reply.issues, ["reflections"])
        XCTAssertEqual(reply.facets["airlines"], ["Qantas"])
        XCTAssertEqual(reply.facets["registrations"], ["VH-UZI"])
        XCTAssertEqual(reply.facets["cabin_class"], ["business"])
        XCTAssertEqual(reply.facets["airports"], ["MEL"])
        XCTAssertEqual(reply.facets["seat_product"], [])
        // Sorted, clamped to the clip, edges snapped onto the change at 52 s (within half of 6 s spacing), the blip dropped.
        XCTAssertEqual(reply.shots.map(\.start), [0, 52])
        XCTAssertEqual(reply.shots.map(\.end), [52, 120])
        XCTAssertEqual(reply.shots.first?.hero, true)
    }

    func testReplyWithoutTierIsRetried() {
        XCTAssertThrowsError(try Classifier.parse(#"{"kind":"b-roll"}"#, brief: .aviation, duration: 10, changes: [], frames: 9))
    }

    func testSchemaCarriesBriefFacetsAndTheirValues() throws {
        let schema = Classifier.schema(brief: .aviation)
        XCTAssertNoThrow(try JSONSerialization.jsonObject(with: Data(schema.utf8)))
        XCTAssertTrue(schema.contains("\"registrations\""))
        XCTAssertTrue(schema.contains("\"premium-economy\""))
    }

    func testVersionOneRecordsStillRead() throws {
        let json = """
        {"schema":"findgood.clip.v1","id":"fg1-a","source":{"root":"/r","relativePath":"MAY-26/X/a.MOV","byteSize":1,"modified":"2026-01-01T00:00:00Z"},
         "facts":{"version":1,"camera":"x","speech":{"share":1,"noiseShare":0}},
         "classification":{"tier":"likely","kind":"b-roll","confidence":0.8,"description":"d","tags":[],"entities":{"airlines":["IndiGo"]},
          "shot":{"type":"wide","motion":"pan","creatorInFrame":false},"quality":4,"bestMoments":[{"start":1,"end":3,"note":"n"}],
          "reason":"r","model":"m","briefId":"b","at":"2026-01-01T00:00:00Z"}}
        """
        let record = try FileIO.decoder.decode(ClipRecord.self, from: Data(json.utf8))
        XCTAssertNil(record.facts, "an old shape of the free facts is dropped, not fatal")
        XCTAssertEqual(record.classification?.facets["airlines"], ["IndiGo"])
        XCTAssertEqual(ClipSearch.shots(record).map(\.start), [1])
    }

    func testPlacesFromRouteGpsAndAI() {
        XCTAssertEqual(PlaceBook.routeAirports(["JUL-26", "DPS-CGK-BWN-MEL", "ACTION4"]), ["DPS", "CGK", "BWN", "MEL"])
        XCTAssertEqual(PlaceBook.place(airport: "MLE", source: .ai)?.region, "South Asia")
        XCTAssertEqual(PlaceBook.place(airport: "KUL", source: .ai)?.countryName, "Malaysia")
        let chennai = PlaceBook.place(latitude: 12.99, longitude: 80.17)
        XCTAssertEqual(chennai?.airport, "MAA")
        let city = PlaceBook.place(latitude: 13.08, longitude: 80.27)
        XCTAssertNil(city?.airport)
        XCTAssertEqual(city?.city, "Chennai")
        XCTAssertEqual(PlaceBook.place(location: "Bandar Seri Begawan, BN")?.region, "Southeast Asia")
        XCTAssertEqual(PlaceBook.place(location: "Bandar Seri Begawan, BN")?.city, "Bandar Seri Begawan")
        XCTAssertNil(PlaceBook.place(location: "Somewhere, XX"))
        XCTAssertNil(PlaceBook.place(location: "Mumbai"))
    }

    func testSunAndMonths() {
        // Melbourne, local noon in January: high sun. Local midnight: night.
        let noon = ISO8601DateFormatter().date(from: "2026-01-15T02:00:00Z")!
        XCTAssertGreaterThan(SunPosition.elevation(at: noon, latitude: -37.8, longitude: 144.9), 60)
        let midnight = ISO8601DateFormatter().date(from: "2026-01-15T14:00:00Z")!
        XCTAssertEqual(SunPosition.light(SunPosition.elevation(at: midnight, latitude: -37.8, longitude: 144.9)), "night")
        XCTAssertEqual(LocalAnalysis.folderMonth(["JUL-26", "MEL-DPS"]), "2026-07")
        XCTAssertEqual(LocalAnalysis.folderMonth(["2025-11"]), "2025-11")
        var media = ClipRecord.Media(durationSeconds: 1, width: 1, height: 1)
        media.model = "DJI OsmoAction4"
        XCTAssertEqual(LocalAnalysis.camera(media: media, folders: ["ACTION4"]), "DJI Osmo Action 4")
        XCTAssertEqual(LocalAnalysis.runs([true, true, false, true, true, true, false, false, false, true], window: 1, bridge: 1.5, minimum: 1.5), [[0, 6]])
    }

    func testSearchFacetsCountWhatPickingWouldLeave() {
        func clip(_ id: String, _ tier: Tier, _ description: String, airline: String, cabin: String, quality: Int = 3) -> ClipRecord {
            var record = ClipRecord(id: id, source: .init(root: "/raid", relativePath: "JUL-26/MEL-DPS/iPhone17P/\(id).MOV", byteSize: 1, modified: .distantPast))
            record.classification = .init(tier: tier, kind: .bRoll, confidence: 1, description: description, tags: [],
                                          facets: ["airlines": [airline], "cabin_class": [cabin]], quality: quality,
                                          shot: .init(type: "wide", motion: "static", creatorInFrame: false),
                                          shots: [.init(start: 0, end: 5, description: "\(airline) seat", subjects: ["seat"], size: "wide", motion: "static",
                                                        role: "detail", quality: quality, hero: false),
                                                  .init(start: 5, end: 9, description: "window view", subjects: ["wing"], size: "wide", motion: "static",
                                                        role: "atmosphere", quality: quality, hero: false)],
                                          reason: "", model: "m", effort: nil, briefId: "b", at: .distantPast)
            return record
        }
        let records = [clip("a", .likely, "Qantas A380 seat.", airline: "Qantas", cabin: "business"),
                       clip("b", .definitely, "Qantas 787 first.", airline: "Qantas", cabin: "first", quality: 5),
                       clip("c", .definitely, "Virgin 737.", airline: "Virgin Australia", cabin: "economy")]
        let facets = SearchFacet.all(brief: .aviation)
        let airline = facets.first { $0.id == "airlines" }!
        var query = SearchQuery()
        query.chosen["cabin_class"] = ["business", "first"]
        XCTAssertEqual(ClipSearch.counts(records, query, facet: airline, facets: facets).map(\.value), ["Qantas"])
        XCTAssertEqual(ClipSearch.search(records, query, facets: facets, shots: false).map(\.record.id), ["b", "a"])
        query.text = "wing"
        let shots = ClipSearch.search(records, query, facets: facets, shots: true)
        XCTAssertEqual(shots.first?.shot?.description, "window view", "the shot that names the word ranks first")
        query = SearchQuery()
        query.minimumQuality = 4
        XCTAssertEqual(ClipSearch.search(records, query, facets: facets, shots: false).map(\.record.id), ["b"])
        XCTAssertEqual(PlaceBook.routeAirports(records[0].source.folders), ["MEL", "DPS"])
    }

    func testUsageLimitMovesTheRunToTheFallbackOnce() async throws {
        func client(_ cli: VisionCLI) -> AIClient {
            AIClient(installation: CodexInstallation(cli: cli, executable: URL(fileURLWithPath: "/bin/echo"), environment: [:], version: "1", supportsOutputFile: false),
                     options: CodexOptions())
        }
        let claude = client(.claudeCode), codex = client(.codex)
        let pool = AIPool(primary: claude, fallback: codex)
        let first = await pool.exhausted(claude)
        XCTAssertEqual(first?.client.installation.cli, .codex)
        XCTAssertEqual(first?.switched, true)
        // A second clip that was still on Claude joins the run on Codex without a second switch.
        let second = await pool.exhausted(claude)
        XCTAssertEqual(second?.client.installation.cli, .codex)
        XCTAssertEqual(second?.switched, false)
        // Both spent: nowhere left, the run pauses.
        let none = await pool.exhausted(codex)
        XCTAssertNil(none)
        let alone = await AIPool(primary: claude, fallback: nil).exhausted(claude)
        XCTAssertNil(alone)
    }

    func testTokensAreReadFromCodexLog() {
        XCTAssertEqual(AIClient.codexTokens("...\ntokens used\n26,667\n"), 26667)
        XCTAssertNil(AIClient.codexTokens("nothing here"))
    }

    func testPreScreenSkipsOnlyClearTalking() {
        func clip(voice: Double, seconds: Double) -> ClipRecord {
            var record = ClipRecord(id: "x", source: .init(root: "/r", relativePath: "A/B/c.MOV", byteSize: 1, modified: .distantPast))
            record.media = .init(durationSeconds: seconds, width: 1920, height: 1080)
            record.facts = LocalAnalysis.basics(record, media: record.media!)
            record.facts?.speech = .init(share: voice, longestRunSeconds: 10, ranges: [], sounds: [])
            return record
        }
        XCTAssertNotNil(PreScreen.reason(clip(voice: 0.7, seconds: 90)))
        XCTAssertNil(PreScreen.reason(clip(voice: 0.7, seconds: 40)), "a short talking clip can still hold a usable moment")
        XCTAssertNil(PreScreen.reason(clip(voice: 0.5, seconds: 90)))
        XCTAssertNotNil(PreScreen.reason(clip(voice: 0.25, seconds: 600)))
        XCTAssertNil(PreScreen.reason(clip(voice: 0.1, seconds: 1800)), "a long quiet window clip is a timelapse source")
    }

    func testSpokenSearchFindsTheMomentAndSpansSegments() {
        var record = ClipRecord(id: "t", source: .init(root: "/r", relativePath: "MAY-26/MAA-BOM/x.MOV", byteSize: 1, modified: .distantPast))
        record.transcript = ClipTranscript(version: 1, engine: "test", locale: "en_AU", segments: [
            .init(start: 0, end: 4, text: "Okay, the bus was a bit of a pick up."),
            .init(start: 30, end: 33, text: "The seat's nice."),
            .init(start: 33, end: 38, text: "Really nice, but the service")], at: .distantPast)
        let facets = SearchFacet.all(brief: .aviation)
        var query = SearchQuery()
        query.text = "seat"
        XCTAssertEqual(ClipSearch.spoken([record], query, facets: facets).map(\.quote?.start), [30])
        query.text = "nice service"
        XCTAssertEqual(ClipSearch.spoken([record], query, facets: facets).map(\.quote?.start), [30, 33])
        query.text = "lounge"
        XCTAssertTrue(ClipSearch.spoken([record], query, facets: facets).isEmpty)
    }

    func testLongWindowSeatClipsAreDemotedButAirportTimelapsesAreNot() {
        func verdict(_ kind: Kind, _ settings: [String]) -> ClipRecord.Classification {
            .init(tier: .definitely, kind: kind, confidence: 1, description: "", tags: [], facets: ["setting": settings], quality: 4,
                  shot: .init(type: "wide", motion: "static", creatorInFrame: false), reason: "steady", model: "m", effort: nil, briefId: "b", at: .distantPast)
        }
        let window = HouseRules.apply(verdict(.windowView, ["window-view"]), duration: 1760)
        XCTAssertEqual(window.tier, .unlikely)
        XCTAssertTrue(window.reason.hasPrefix(HouseRules.longWindowNote))
        XCTAssertEqual(HouseRules.apply(window, duration: 1760), window, "applying twice changes nothing")
        XCTAssertEqual(HouseRules.apply(verdict(.windowView, ["window-view"]), duration: 45).tier, .definitely, "short takeoff snippets stay")
        XCTAssertEqual(HouseRules.apply(verdict(.timelapseSource, ["apron", "terminal"]), duration: 900).tier, .definitely, "airport timelapses stay")
    }

    func testTiersOrderBestFirst() {
        XCTAssertEqual(Tier.allCases.sorted(), [.definitely, .likely, .unsure, .unlikely, .reject])
    }

    func testCopierCopiesKeptClipsWholeWithSidecars() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("findgood-copy-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: base) }
        let source = base.appendingPathComponent("raid"), library = Library(root: base.appendingPathComponent("library"))
        try library.prepare()
        let relative = "JUL-26/MEL-DPS/ACTION4/DJI_0001.MP4"
        let original = source.appendingPathComponent(relative)
        try FileManager.default.createDirectory(at: original.deletingLastPathComponent(), withIntermediateDirectories: true)
        let bytes = Data((0..<300_000).map { UInt8($0 % 251) })
        try bytes.write(to: original)
        let modified = try original.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate!
        try Data([1, 2, 3]).write(to: library.sheetURL("fg1-x"))

        var kept = ClipRecord(id: "fg1-x", source: .init(root: source.path, relativePath: relative, byteSize: Int64(bytes.count), modified: modified))
        kept.review = .init(decision: .keep)
        var dropped = kept
        dropped.id = "fg1-y"
        dropped.review = .init(decision: .reject)
        let copier = Copier(library: library)
        XCTAssertEqual(copier.pending([kept, dropped]).map(\.id), ["fg1-x"])

        var copied: [ClipRecord] = []
        let collect = { (event: Copier.Event) in if case .copied(let record, _, _) = event { copied.append(record) } }
        try copier.copy([kept], events: collect)
        XCTAssertEqual(copied.first?.library?.relativePath, relative)
        XCTAssertEqual(try Data(contentsOf: library.root.appendingPathComponent(relative)), bytes)
        let sidecar = try FileIO.decoder.decode(ClipRecord.self, from: Data(contentsOf: library.root.appendingPathComponent(relative + ".findgood.json")))
        XCTAssertEqual(sidecar.id, "fg1-x")
        XCTAssertNotNil(sidecar.library)
        XCTAssertTrue(FileManager.default.fileExists(atPath: library.root.appendingPathComponent(relative + ".sheet.jpg").path))
        XCTAssertEqual(try Data(contentsOf: original), bytes)
        XCTAssertEqual(try original.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate, modified)

        // Running again finds the copy in place and does not copy it twice.
        copied = []
        try copier.copy([kept], events: collect)
        XCTAssertEqual(copied.count, 1)
        XCTAssertTrue(copier.pending(library.records()).isEmpty)
    }

    func testLibraryRoundTripAndSearch() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("findgood-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let library = Library(root: root)
        try library.prepare()

        let clip = root.appendingPathComponent("clip.bin")
        try Data(repeating: 7, count: 5_000_000).write(to: clip)
        let id = try Fingerprint.id(of: clip, byteSize: 5_000_000)
        XCTAssertEqual(id, try Fingerprint.id(of: clip, byteSize: 5_000_000))
        XCTAssertTrue(id.hasPrefix("fg1-"))

        var record = ClipRecord(id: id, source: .init(root: "/raid", relativePath: "MAY-26/BOM-KUL-ADL/iPhone17P/IMG_1.MOV",
                                                      byteSize: 5_000_000, modified: Date(timeIntervalSince1970: 0)))
        XCTAssertEqual(record.source.folders, ["MAY-26", "BOM-KUL-ADL", "iPhone17P"])
        record.classification = .init(tier: .likely, kind: .bRoll, confidence: 0.8, description: "Sichuan Airlines A320 at night.",
                                      tags: ["apron", "night"], facets: ["registrations": ["B-325F"]], quality: 3,
                                      shot: .init(type: "wide", motion: "pan", creatorInFrame: false),
                                      reason: "", model: "gpt-6-sol", effort: "medium", briefId: Brief.aviation.id,
                                      at: Date(timeIntervalSince1970: 100))
        try library.save(record)
        XCTAssertEqual(try library.record(id), record)

        let index = SearchIndex(library: library)
        try index.rebuild(from: library.records())
        XCTAssertEqual(try index.search("B-325F").map(\.id), [id])
        XCTAssertEqual(try index.search("sichuan night").map(\.id), [id])
        XCTAssertEqual(try index.search("BOM-KUL").count, 1)
        XCTAssertTrue(try index.search("qantas").isEmpty)
    }

    func testTypedWordsSuggestTheFiltersTheyName() {
        func clip(_ id: String, airline: String, aircraft: String, gps: Bool = false) -> ClipRecord {
            var record = ClipRecord(id: id, source: .init(root: "/raid", relativePath: "JUL-26/SIN-LHR/iPhone17P/\(id).MOV", byteSize: 1, modified: .distantPast))
            record.classification = .init(tier: .likely, kind: .bRoll, confidence: 1, description: "\(airline) \(aircraft)", tags: [],
                                          facets: ["airlines": [airline], "aircraft": [aircraft]], quality: 3,
                                          shot: .init(type: "wide", motion: "static", creatorInFrame: false),
                                          reason: "", model: "m", effort: nil, briefId: "b", at: .distantPast)
            return record
        }
        let records = [clip("a", airline: "Singapore Airlines", aircraft: "Airbus A380-800"),
                       clip("b", airline: "Singapore Airlines", aircraft: "Boeing 787-10"),
                       clip("c", airline: "Qantas", aircraft: "Airbus A380-800"),
                       clip("d", airline: "Air New Zealand", aircraft: "Boeing 777-300ER")]
        let vocabulary = QueryVocabulary(records: records, facets: SearchFacet.all(brief: .aviation))

        let hints = vocabulary.hints("Singapore A380")
        XCTAssertTrue(hints.contains { $0.facet == "airlines" && $0.value == "Singapore Airlines" && $0.words == ["singapore"] })
        XCTAssertTrue(hints.contains { $0.facet == "aircraft" && $0.value == "Airbus A380-800" && $0.words == ["a380"] })
        XCTAssertTrue(vocabulary.hints("SQ 787").contains { $0.value == "Singapore Airlines" }, "airline codes")
        XCTAssertTrue(vocabulary.hints("b787").contains { $0.value == "Boeing 787-10" })
        XCTAssertTrue(vocabulary.hints("new zealand 777").contains { $0.value == "Air New Zealand" && $0.words == ["new", "zealand"] })
        XCTAssertFalse(vocabulary.hints("a380", chosen: ["aircraft": ["Airbus A380-800"]]).contains { $0.facet == "aircraft" }, "chosen values drop out")
        XCTAssertTrue(vocabulary.hints("sunset apron").isEmpty)

        let a380 = hints.first { $0.facet == "aircraft" }!
        XCTAssertEqual(QueryVocabulary.removing(a380, from: "Singapore A380 sunset"), "singapore sunset")
    }

    func testLibrariesLabelThemselvesAndNeverMix() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("findgood-label-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let library = Library(root: root)
        XCTAssertNil(library.info(), "an empty folder is not a library, and reading it creates nothing")
        XCTAssertFalse(FileManager.default.fileExists(atPath: library.workspace.path))
        XCTAssertEqual(library.savedBrief(), .aviation)
        XCTAssertFalse(FileManager.default.fileExists(atPath: library.workspace.path), "reading the brief writes nothing")

        try library.label(.overlay, name: "Overlay SSD")
        XCTAssertEqual(library.info()?.kind, .overlay)
        XCTAssertEqual(library.info()?.name, "Overlay SSD")
        XCTAssertThrowsError(try library.label(.broll))

        let old = Library(root: root.appendingPathComponent("old"))
        try old.prepare()
        XCTAssertEqual(old.info()?.kind, .broll, "a library from before library.json holds your own footage")

        let projects = FindProjects(library: library)
        let first = try projects.create(name: "Singapore A380: the farewell", script: "Beat 1: the last flight")
        XCTAssertEqual(first.id, "singapore-a380-the-farewell")
        let second = try projects.create(name: "Singapore A380: the farewell")
        XCTAssertEqual(second.id, "singapore-a380-the-farewell-2")
        XCTAssertEqual(Set(projects.all().map(\.id)), [first.id, second.id])
        try projects.delete(second.id)
        XCTAssertEqual(projects.all().map(\.script), ["Beat 1: the last flight"])
    }

    func testFoundFootageKeepsItsOrigin() throws {
        var record = ClipRecord(id: "fg1-x", source: .init(root: "/overlay", relativePath: "found/sq-a380/farewell.mp4", byteSize: 1, modified: .distantPast))
        var origin = ClipRecord.Origin(url: "https://example.com/watch?v=1", fetched: Date(timeIntervalSince1970: 1_000))
        origin.publisher = "Singapore Airlines"
        origin.sourceKind = "official channel"
        record.origin = origin
        record.usage = [.init(project: "sq-a380", at: Date(timeIntervalSince1970: 2_000))]
        record.rating = 4
        let data = try JSONEncoder().encode(record)
        XCTAssertEqual(try JSONDecoder().decode(ClipRecord.self, from: data), record)
    }

    func testOpeningAnUnchangedLibraryWritesNothing() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("findgood-open-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let library = Library(root: root)
        try library.prepare()
        let record = ClipRecord(id: "fg1-a", source: .init(root: "/raid", relativePath: "A/B/c.MOV", byteSize: 1, modified: .distantPast))
        try library.save(record)
        func modified(_ url: URL) -> Date? { (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date }
        // The record index: written once, then left alone by every later opening of the unchanged library (a new
        // process each time, as far as the library is concerned).
        XCTAssertEqual(library.loadRecords(refreshingSnapshot: true).count, 1)
        RecordIndex.shared.flush()
        let index = RecordIndex.shared.url(library)
        let built = try XCTUnwrap(modified(index))
        XCTAssertFalse(FileManager.default.fileExists(atPath: library.snapshotURL.path), "the index replaces the snapshot")
        for _ in 0..<2 {
            Thread.sleep(forTimeInterval: 1.1)
            LibraryStore.shared.forget(library)
            XCTAssertEqual(library.loadRecords(refreshingSnapshot: true).count, 1)
            RecordIndex.shared.flush()
            XCTAssertEqual(LibraryStore.shared.stats(library).fromIndex, 1, "started from the index")
            XCTAssertEqual(modified(index), built, "nothing changed, so opening again writes nothing")
            XCTAssertFalse(FileManager.default.fileExists(atPath: library.snapshotURL.path))
        }

        // Without an index (it can't be kept), the older snapshot: written once, then left alone.
        RecordIndex.shared.enabled = false
        defer { RecordIndex.shared.enabled = true }
        LibraryStore.shared.forget(library)
        // Past the loader's two seconds of slack (the snapshot's time is stored to the second).
        Thread.sleep(forTimeInterval: 3.2)
        XCTAssertEqual(library.loadRecords(refreshingSnapshot: true).count, 1)
        let written = try FileManager.default.attributesOfItem(atPath: library.snapshotURL.path)[.modificationDate] as? Date
        Thread.sleep(forTimeInterval: 3.2)
        LibraryStore.shared.forget(library)
        XCTAssertEqual(library.loadRecords(refreshingSnapshot: true).count, 1)
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: library.snapshotURL.path)[.modificationDate] as? Date, written,
                       "nothing changed, so opening again leaves the snapshot alone")

        try Data("{\"kind\": \"something-newer\"}".utf8).write(to: library.infoURL)
        XCTAssertNil(library.info(), "an unreadable label isn't guessed at")
        XCTAssertThrowsError(try library.label(.broll), "or overwritten")
    }

    func testAnUnreadableChangedRecordDoesNotPublishAFreshSnapshot() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("findgood-snapshot-unreadable-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let library = Library(root: root)
        try library.prepare()
        let record = ClipRecord(id: "fg1-unreadable", source: .init(root: "/raid", relativePath: "clip.MOV", byteSize: 1, modified: .distantPast))
        try library.save(record)
        library.writeSnapshot([record])
        let snapshot = try Data(contentsOf: library.snapshotURL)
        try Data("broken JSON".utf8).write(to: library.recordURL(record.id))
        XCTAssertEqual(library.loadRecords(refreshingSnapshot: true).map(\.id), [record.id], "last readable snapshot is still available")
        XCTAssertEqual(try Data(contentsOf: library.snapshotURL), snapshot, "failed reads cannot certify the stale cached record as current")
        RecordIndex.shared.flush()
        LibraryStore.shared.forget(library)
        XCTAssertEqual(library.loadRecords(refreshingSnapshot: true).map(\.id), [record.id], "a new process starting from the index still has it")
        // Without an index, the snapshot is never rewritten from a failed read either.
        RecordIndex.shared.enabled = false
        defer { RecordIndex.shared.enabled = true }
        LibraryStore.shared.forget(library)
        XCTAssertEqual(library.loadRecords(refreshingSnapshot: true).map(\.id), [record.id])
        XCTAssertEqual(try Data(contentsOf: library.snapshotURL), snapshot)
    }

    func testSnapshotDoesNotHideARecordUpdatedDuringLoading() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("findgood-snapshot-race-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let library = Library(root: root)
        try library.prepare()
        var record = ClipRecord(id: "fg1-race", source: .init(root: "/raid", relativePath: "clip.MOV", byteSize: 1, modified: .distantPast))
        try library.save(record)
        library.writeSnapshot([record])
        try FileManager.default.setAttributes([.modificationDate: Date.distantPast], ofItemAtPath: library.recordURL(record.id).path)
        // Force a snapshot refresh, then update a record after the loader read it but
        // before that slow load finishes. The snapshot must not hide this newer record.
        // A newly added second record ensures this load writes a new snapshot.
        let second = ClipRecord(id: "fg1-second", source: .init(root: "/raid", relativePath: "second.MOV", byteSize: 1, modified: .distantPast))
        try library.save(second)
        _ = library.loadRecords(refreshingSnapshot: true) { _ in
            record.source.byteSize = 2
            try! library.save(record)
            Thread.sleep(forTimeInterval: 3.2) // past the loader's timestamp slack
        }
        XCTAssertEqual(library.loadRecords().first(where: { $0.id == record.id })?.source.byteSize, 2)
    }

    /// A library the size of the real one (19,000 clips): one keystroke used to redo the search and
    /// every filter's counts from scratch; the catalog answers the same, faster.
    func testCatalogMatchesTheOldSearchAndIsFaster() {
        let airlines = ["Qantas", "Singapore Airlines", "Emirates", "Qatar Airways", "Jetstar", "Cathay Pacific", "ANA", "Virgin Australia"]
        // Family names, which the catalog shows unchanged (variants are merged; see testNameVariantsShareOneFilter).
        let aircraft = ["Airbus A380", "Boeing 787", "Boeing 737", "Airbus A350", "Airbus A320"]
        let airports = ["SYD", "MEL", "SIN", "DXB", "DOH", "HND", "LHR", "KUL"]
        var records: [ClipRecord] = []
        for n in 0..<19_000 {
            var record = ClipRecord(id: "fg1-\(n)", source: .init(root: "/raid", relativePath: "T\(n % 27)/R\(n % 90)/iPhone17P/\(n).MOV",
                                                                byteSize: Int64(n * 1_000), modified: .distantPast))
            let airline = airlines[n % airlines.count], plane = aircraft[n % aircraft.count]
            record.classification = .init(tier: Tier.allCases[n % 5], kind: .bRoll, confidence: 1,
                                          description: "\(airline) \(plane) on the apron at golden hour, clip \(n)", tags: ["apron", "tail"],
                                          facets: ["airlines": [airline], "aircraft": [plane], "airports": [airports[n % airports.count]],
                                                   "cabin_class": n % 3 == 0 ? ["business"] : [], "setting": ["apron"]], quality: 1 + n % 5,
                                          shot: .init(type: "wide", motion: "static", creatorInFrame: false),
                                          shots: [.init(start: 0, end: 4, description: "\(airline) tail", subjects: ["tail"], size: "wide", motion: "static",
                                                        role: "establishing", quality: 3, hero: n % 50 == 0),
                                                  .init(start: 4, end: 9, description: "\(plane) taxiing", subjects: ["aircraft"], size: "wide", motion: "pan",
                                                        role: "cutaway", quality: 4, hero: false)],
                                          reason: "", model: "m", effort: nil, briefId: "b", at: .distantPast)
            records.append(record)
        }
        var query = SearchQuery()
        query.text = "qantas a380"
        query.chosen["cabin_class"] = ["business"]
        let facets = SearchFacet.all(brief: .aviation)

        var started = Date()
        let oldHits = ClipSearch.search(records, query, facets: facets, shots: true)
        var oldCounts: [String: [String]] = [:]
        for facet in facets { oldCounts[facet.id] = ClipSearch.counts(records, query, facet: facet, facets: facets).map { "\($0.value)=\($0.count)" } }
        let old = Date().timeIntervalSince(started)

        started = Date()
        let catalog = SearchCatalog(records: records, brief: .aviation)
        // The app makes the word and filter index with the catalog, off the main thread.
        catalog.prepareSearch()
        let prepare = Date().timeIntervalSince(started)
        started = Date()
        let result = catalog.run(records, query, kind: .search, shots: true, order: .best, classifiedOnly: true)
        let new = Date().timeIntervalSince(started)
        print(String(format: "19,000 clips, one keystroke: old %.0f ms; catalog %.0f ms (prepared once in %.0f ms)", old * 1000, new * 1000, prepare * 1000))

        XCTAssertEqual(result.hits.map(\.id), oldHits.map(\.id))
        for facet in facets {
            XCTAssertEqual(result.counts[facet.id]?.map { "\($0.value)=\($0.count)" } ?? [], oldCounts[facet.id] ?? [], facet.id)
        }
        XCTAssertLessThan(new, old / 3)
    }

    func testNameVariantsShareOneFilter() {
        let aircraft = SearchCatalog.mergedNames(["Airbus A380-800": 40, "Airbus A380": 30, "Boeing 787-9": 5, "Boeing 787-10": 2,
                                                  "Boeing 777-300ER": 3, "Airbus A320 family": 9, "Airbus A321XLR": 1], facet: "aircraft")
        XCTAssertEqual(aircraft["Airbus A380-800"], "Airbus A380")
        XCTAssertEqual(aircraft["Airbus A380"], "Airbus A380")
        XCTAssertEqual(aircraft["Boeing 787-10"], "Boeing 787")
        XCTAssertEqual(aircraft["Boeing 777-300ER"], "Boeing 777")
        XCTAssertEqual(aircraft["Airbus A320 family"], "Airbus A320")
        XCTAssertEqual(aircraft["Airbus A321XLR"], "Airbus A321XLR", "a different type stays apart")

        let airlines = SearchCatalog.mergedNames(["Qantas": 700, "Qantas Airways": 20, "Qantas Freight": 4, "Singapore Airlines": 60,
                                                  "Air New Zealand": 9, "Virgin Australia": 8], facet: "airlines")
        XCTAssertEqual(airlines["Qantas Airways"], "Qantas")
        XCTAssertEqual(airlines["Qantas Freight"], "Qantas Freight", "a different operation stays apart")
        XCTAssertEqual(airlines["Singapore Airlines"], "Singapore Airlines")
        XCTAssertEqual(airlines["Air New Zealand"], "Air New Zealand")
    }
}
