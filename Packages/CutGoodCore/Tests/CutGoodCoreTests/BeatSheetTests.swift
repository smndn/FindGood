import XCTest
@testable import CutGoodCore

final class BeatSheetTests: XCTestCase {
    func testMadeInCutGoodBeatsAreNotHunted() {
        let sheet = BeatSheet(beats: [
            Beat(id: "B001", line: 1, words: "The route ran from Delhi to London.", see: "Route map", want: .map),
            Beat(id: "B002", line: 2, words: "Ninety seconds.", see: "A counter", want: .graphic),
            Beat(id: "B003", line: 3, words: "How a fuel switch works.", see: "Diagram", want: .animation),
            Beat(id: "B004", line: 4, words: "The 787 landed.", see: "Air India 787 landing", want: .video),
            Beat(id: "B005", line: 5, words: "On camera.", see: "Presenter", want: .video, skip: true),
        ], script: "")
        XCTAssertEqual(sheet.huntable.map(\.id), ["B004"])
        XCTAssertTrue(sheet.beats.filter { !$0.want.isFootage }.allSatisfy { CoverageTarget().need($0) == (0, 0, 0) })
    }

    func testReadsSheetsFromBeforeSourcesAndUnknownWants() throws {
        // A FindGood project file from before Good Junk: no `source`; and a want from a newer contract.
        let json = """
        {"beats":[{"id":"B001","line":1,"words":"w","see":"s","match":[],"people":[],"want":"hologram","queries":[],"skip":false}],
         "people":[],"languages":[],"script":"abc","made":0}
        """
        let sheet = try JSONDecoder().decode(BeatSheet.self, from: Data(json.utf8))
        XCTAssertNil(sheet.source)
        XCTAssertEqual(sheet.beats[0].want, .video)
    }

    func testSourceRoundTrips() throws {
        let sheet = BeatSheet(beats: [], script: "x", source: BeatSource(productionId: "prod_1", segmentId: "seg_1", segmentVersion: 3))
        let back = try JSONDecoder().decode(BeatSheet.self, from: JSONEncoder().encode(sheet))
        XCTAssertEqual(back.source, sheet.source)
    }

    func testFootageOnlyByDefault() {
        let part = BeatBreaker.Part(first: 1, last: 1)
        let findGood = BeatBreaker.task(script: "A line.", part: part, instructions: "")
        XCTAssertFalse(findGood.prompt.contains("map when"))
        XCTAssertTrue(findGood.schema.contains(#""want":{"enum":["video","still","either"]}"#))
        let cutGood = BeatBreaker.task(script: "A line.", part: part, instructions: "", wants: Beat.Want.allCases)
        XCTAssertTrue(cutGood.prompt.contains("map: where something is or how it moved"))
        XCTAssertTrue(cutGood.schema.contains(#""want":{"enum":["video","still","either","map","graphic","animation"]}"#))
    }

    func testParsesMadeWantsAndKeepsSource() throws {
        let script = "The route ran from Delhi to London.\nThe plane landed at Heathrow."
        let reply = """
        {"beats":[{"line":1,"words":"The route ran from Delhi to London.","see":"Route map Delhi to London","match":[],"people":[],"want":"map","queries":[],"skip":false},
                  {"line":2,"words":"The plane landed at Heathrow.","see":"Air India landing at Heathrow","match":["Heathrow"],"people":[],"want":"video","queries":["Air India Heathrow landing"],"skip":false}],
         "people":[],"languages":[]}
        """
        let parsed = try BeatBreaker.parse(reply, script: script, part: BeatBreaker.Part(first: 1, last: 2))
        let source = BeatSource(productionId: "prod_1", segmentId: "seg_1", segmentVersion: 2)
        let sheet = BeatBreaker.join([parsed], script: script, model: "test", source: source)
        XCTAssertEqual(sheet.beats.map(\.want), [.map, .video])
        XCTAssertEqual(sheet.source, source)
        XCTAssertEqual(sheet.huntable.map(\.id), ["B002"])
    }

    func testTextHelpers() {
        XCTAssertEqual(BeatText.slug("R.D. Tata"), "r-d-tata")
        XCTAssertEqual(BeatText.unique(["A", "a", "b"]), ["A", "b"])
        XCTAssertEqual(BeatText.strings(["  two   words ", 3, ""]), ["two words"])
    }

    func testContractJSONHasTheContractAndISODates() throws {
        let sheet = BeatSheet(beats: [Beat(id: "B001", line: 1, words: "w", see: "s")], script: "abc", made: Date(timeIntervalSince1970: 1_790_000_000),
                              source: BeatSource(productionId: "prod_1", segmentId: "seg_1", segmentVersion: 2))
        let json = try JSONSerialization.jsonObject(with: sheet.contractJSON()) as? [String: Any]
        XCTAssertEqual(json?["contract"] as? String, "goodjunk.beats.v1")
        XCTAssertEqual(json?["made"] as? String, "2026-09-21T14:13:20Z")
        let back = try BeatSheet.fromContract(sheet.contractJSON())
        XCTAssertEqual(back.made, sheet.made)
        XCTAssertEqual(back.contract, "goodjunk.beats.v1")
        // FindGood's files and the default decoder read it too.
        XCTAssertEqual(try JSONDecoder().decode(BeatSheet.self, from: sheet.contractJSON()).made, sheet.made)
        XCTAssertEqual(try JSONDecoder().decode(BeatSheet.self, from: JSONEncoder().encode(sheet)).made, sheet.made)
    }

    /// v8 (docs/BEATS_V8.md): a beat's readings, role and medium go in the contract, and again in its
    /// `meta`, which Good Junk passes through as it is, so FindGood reads them from any Good Junk.
    func testContractJSONCarriesTheV8FieldsInMetaToo() throws {
        var beat = Beat(id: "B001", line: 1, words: "Qantas flew its A380", see: "A Qantas A380")
        beat.role = .name
        beat.medium = .archive
        beat.mediumReason = "Footage of the very plane"
        beat.readings = [.init(kind: .literal, subject: "Qantas A380", queries: ["Qantas A380"]),
                         .init(kind: .broader, subject: "Qantas", queries: ["Qantas plane", "Qantas jet"]),
                         .init(kind: .idea, subject: "the route on a map", queries: [])]
        let sheet = BeatSheet(beats: [beat, Beat(id: "B002", line: 2, words: "w", see: "s")], script: "abc")
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: sheet.contractJSON()) as? [String: Any])
        let beats = try XCTUnwrap(json["beats"] as? [[String: Any]])
        XCTAssertEqual((beats[0]["readings"] as? [[String: Any]])?.count, 3, "at the top, for a Good Junk that keeps them")
        let meta = try XCTUnwrap(beats[0]["meta"] as? [String: Any])
        XCTAssertEqual((meta["readings"] as? [[String: Any]])?.map { $0["kind"] as? String }, ["literal", "broader", "idea"])
        XCTAssertEqual((meta["readings"] as? [[String: Any]])?[1]["queries"] as? [String], ["Qantas plane", "Qantas jet"])
        XCTAssertEqual(meta["role"] as? String, "name")
        XCTAssertEqual(meta["medium"] as? String, "archive")
        XCTAssertNil(meta["mediumReason"], "the reason stays in CutGood")
        XCTAssertNil(beats[1]["meta"], "an older beat goes as before")
        XCTAssertNil(beats[1]["readings"])
        XCTAssertLessThan(try JSONSerialization.data(withJSONObject: meta).count, 4096, "inside Good Junk's meta limit")
        XCTAssertEqual(try BeatSheet.fromContract(sheet.contractJSON()).beats[0].readings, beat.readings)

        // What Good Junk hands FindGood: its own fields and `meta`, the top-level v8 fields dropped.
        var stripped = beats
        for key in ["readings", "role", "medium", "mediumReason"] { stripped[0][key] = nil }
        var wire = json; wire["beats"] = stripped
        let back = try BeatSheet.fromContract(JSONSerialization.data(withJSONObject: wire))
        XCTAssertEqual(back.beats[0].readings, beat.readings)
        XCTAssertEqual(back.beats[0].role, .name)
        XCTAssertEqual(back.beats[0].medium, .archive)
        XCTAssertNil(back.beats[1].readings)
        // A meta that isn't what CutGood wrote is ignored, never the whole sheet.
        stripped[1]["meta"] = ["readings": "nonsense"]
        wire["beats"] = stripped
        XCTAssertNil(try BeatSheet.fromContract(JSONSerialization.data(withJSONObject: wire)).beats[1].readings)
        // Its own files read the same.
        XCTAssertEqual(try JSONDecoder().decode(BeatSheet.self, from: JSONEncoder().encode(sheet)).beats[0].readings, beat.readings)
    }

    /// A reading of a kind this build doesn't know (a newer contract) reads as context, in the sheet, the
    /// contract and its `meta`: never the whole sheet lost.
    func testAnUnknownReadingKindReadsAsContext() throws {
        let beat = #"{"id":"B001","line":1,"words":"w","see":"s","match":[],"people":[],"want":"video","queries":[],"skip":false,"#
        let readings = #"[{"kind":"literal","subject":"Qantas A380","queries":["Qantas A380"]},{"kind":"era","subject":"1980s Qantas","queries":[]},{"kind":"Broader","subject":"Qantas","queries":["Qantas"]}]"#
        let top = Data(("{\"beats\":[" + beat + #""readings":"# + readings + "}],\"people\":[],\"languages\":[],\"script\":\"x\"}").utf8)
        let sheet = try JSONDecoder().decode(BeatSheet.self, from: top)
        XCTAssertEqual(sheet.beats[0].readings?.map(\.kind), [.literal, .context, .broader])
        XCTAssertEqual(try BeatSheet.fromContract(top).beats[0].readings?.count, 3)
        let inMeta = Data(("{\"contract\":\"goodjunk.beats.v1\",\"beats\":[" + beat + #""meta":{"readings":"# + readings + #","role":"cameo"}}],"people":[],"languages":[],"script":"x"}"#).utf8)
        let carried = try BeatSheet.fromContract(inMeta).beats[0]
        XCTAssertEqual(carried.readings?.map(\.kind), [.literal, .context, .broader], "the meta's readings are kept, not dropped for one kind")
        XCTAssertEqual(carried.role, .name, "an unknown role reads as name, as before")
    }

    /// FindGood's label on an option (`meta.reading`), read leniently.
    func testAResultSaysItsReading() throws {
        let json = #"{"id":"r1","beat_id":"B001","rank":0,"clip_id":"c","library_kind":"overlay","media":"video","fit":"exact","moments":[],"meta":{"tier":1,"reading":"broader"}}"#
        let result = try JSONDecoder().decode(GJHuntResult.self, from: Data(json.utf8))
        XCTAssertEqual(result.reading, .broader)
        XCTAssertEqual(result.meta?.tier, 1)
        let back = try JSONDecoder().decode(GJHuntResult.self, from: JSONEncoder().encode(result))
        XCTAssertEqual(back.reading, .broader, "kept in overlay.json")
        let older = try JSONDecoder().decode(GJHuntResult.self, from: Data(json.replacingOccurrences(of: #","reading":"broader""#, with: "").utf8))
        XCTAssertNil(older.reading)
        XCTAssertNil(try JSONDecoder().decode(GJResultMeta.self, from: Data(#"{"reading":3}"#.utf8)).reading)
    }

    func testWantAgreesWithWhatToSee() {
        let all = Beat.Want.allCases
        func want(_ see: String, _ want: Beat.Want = .video, wants: [Beat.Want] = Beat.Want.allCases) -> Beat.Want {
            BeatBreaker.agreeWantWithSee(Beat(id: "B1", line: 1, words: "w", see: see, want: want), wants: wants).want
        }
        XCTAssertEqual(want("Animation or rendering of a geostationary satellite hanging above Australia"), .animation)
        XCTAssertEqual(want("A map of Australia showing the NBN footprint"), .map)
        XCTAssertEqual(want("Chart of the cost, two billion dollars"), .graphic)
        XCTAssertEqual(want("News footage of Parliament House, Canberra"), .video)
        XCTAssertEqual(want("Footage of an engineer pointing at a map on the wall"), .video, "only how see opens counts")
        XCTAssertEqual(want("Diagram of the arch", .either, wants: Beat.Want.footage), .either, "FindGood's own sheets never change")
        XCTAssertEqual(want("Animation of the satellite", .still), .animation)
        _ = all
        let cutGood = BeatBreaker.prompt(script: "x", part: .init(first: 1, last: 1), instructions: "", wants: all)
        XCTAssertTrue(cutGood.contains("want must agree with see"))
        XCTAssertFalse(cutGood.contains("video for almost everything"))
        let findGood = BeatBreaker.prompt(script: "x", part: .init(first: 1, last: 1), instructions: "")
        XCTAssertTrue(findGood.contains("- want: video for almost everything. still only for moments no camera could have filmed"))
    }

    // MARK: v3: planned on the words

    static let franke = """
    The airline was bought in 1993.
    This company was headed by two guys, Bill Franke and David Bonderman.
    They flew the Boeing 747-400 to Sydney.
    """

    func testAV3ReplyReadsAnchorsSubjectsAndGroups() throws {
        let reply = """
        {"beats":[
          {"line":1,"words":"The airline was bought in 1993.","see":"Archive news report on the 1993 sale","match":[],"people":[],"want":"video","queries":[],"skip":false,
           "subject":{"kind":"event","name":"1993 sale","mustShow":"illustrative"}},
          {"line":2,"words":"This company was headed by two guys, Bill Franke and","see":"Bill Franke, TPG co-founder, press portrait","match":[],"people":[],"want":"either","queries":["Bill Franke TPG"],"skip":false,
           "anchor":"Bill Franke","subject":{"kind":"person","name":"Bill Franke","mustShow":"specific"},"group":"g1"},
          {"line":2,"words":"David Bonderman.","see":"David Bonderman, TPG co-founder, interview","match":[],"people":[],"want":"either","queries":[],"skip":false,
           "anchor":"david   BONDERMAN","subject":{"kind":"person","name":"David Bonderman","personIds":["David Bonderman"],"mustShow":"specific"},"group":"g1"},
          {"line":3,"words":"They flew the Boeing 747-400 to Sydney.","see":"Qantas Boeing 747-400 landing at Sydney","match":["Boeing 747-400"],"people":[],"want":"video","queries":[],"skip":false,
           "anchor":"boeing 747400","subject":{"kind":"aircraft","name":"Boeing 747-400","mustShow":"specific"},"group":"solo"}],
         "people":[{"id":"bill-franke","name":"Bill Franke","aliases":["William Franke"],"role":"TPG co-founder"},
                   {"id":"david-bonderman","name":"David Bonderman","aliases":[],"role":"TPG co-founder"}],
         "languages":[]}
        """
        let script = Self.franke
        let parsed = try BeatBreaker.parse(reply, script: script, part: BeatBreaker.Part(first: 1, last: 3))
        let sheet = BeatBreaker.join([parsed], script: script, model: "test")
        XCTAssertEqual(sheet.beats.map(\.anchor), [nil, "Bill Franke", "david BONDERMAN", "boeing 747400"])
        XCTAssertEqual(sheet.beats.map(\.isSpecific), [false, true, true, true])
        XCTAssertEqual(sheet.beats[2].subject?.kind, .person)
        XCTAssertEqual(sheet.beats[1].subject?.personIds, ["bill-franke"], "a person named only by the subject is found in the people list")
        XCTAssertEqual(sheet.beats[1].people, ["bill-franke"])
        XCTAssertEqual(sheet.beats[2].subject?.personIds, ["david-bonderman"])
        XCTAssertEqual(sheet.beats[2].people, ["david-bonderman"])
        XCTAssertEqual(sheet.beats.map(\.group), [nil, "G001", "G001", nil], "a group of one is no group")
        // The contract carries the new fields, still without CutGood's own moments or any mention times.
        var timed = sheet
        timed.beats[1].moment = BeatMoment(kind: .hit, word: "Franke")
        timed.beats[1].timing = BeatTiming(startUs: 1, endUs: 9, matched: 1)
        timed.beats[1].timing?.mentionStartUs = 5
        let data = try timed.contractJSON()
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let beat = try XCTUnwrap((json["beats"] as? [[String: Any]])?[1])
        XCTAssertEqual(beat["anchor"] as? String, "Bill Franke")
        XCTAssertEqual((beat["subject"] as? [String: Any])?["mustShow"] as? String, "specific")
        XCTAssertEqual(beat["group"] as? String, "G001")
        XCTAssertNil(beat["moment"])
        XCTAssertEqual(Set((beat["timing"] as? [String: Any])?.keys.map { $0 } ?? []), ["startUs", "endUs", "matched"])
        let back = try BeatSheet.fromContract(data)
        XCTAssertEqual(back.beats[1].subject, sheet.beats[1].subject)
        XCTAssertNil(back.beats[1].timing?.mentionStartUs)
    }

    func testAnAnchorNotInTheWordsIsDroppedAndTheBeatIsIllustrative() throws {
        let reply = """
        {"beats":[{"line":2,"words":"This company was headed by two guys, Bill Franke and David Bonderman.","see":"TPG founders","match":[],"people":[],"want":"video","queries":[],"skip":false,
           "anchor":"Richard Branson","subject":{"kind":"person","name":"Richard Branson","mustShow":"specific"},"note":"Not Virgin."},
          {"line":3,"words":"They flew the Boeing 747-400 to Sydney.","see":"A 747","match":[],"people":[],"want":"video","queries":[],"skip":false,
           "subject":{"kind":"aircraft","name":"Boeing 747-400","mustShow":"specific"}},
          {"line":1,"words":"The airline was bought in 1993.","see":"x","match":[],"people":[],"want":"video","queries":[],"skip":false,
           "anchor":"1993","subject":{"kind":"spaceship","name":"1993","mustShow":"maybe"}}],
         "people":[],"languages":[]}
        """
        let beats = try BeatBreaker.parse(reply, script: Self.franke, part: BeatBreaker.Part(first: 1, last: 3)).beats
        XCTAssertNil(beats[0].anchor)
        XCTAssertEqual(beats[0].subject?.mustShow, .illustrative, "no word to land on: something like it will do")
        XCTAssertEqual(beats[0].note, "Not Virgin. The anchor \"Richard Branson\" is not in the words.")
        XCTAssertEqual(beats[1].subject?.mustShow, .illustrative, "specific with no anchor at all")
        XCTAssertEqual(beats[2].anchor, "1993")
        XCTAssertEqual(beats[2].subject?.kind, .generic, "an unknown kind reads as generic")
        XCTAssertEqual(beats[2].subject?.mustShow, .illustrative)
        XCTAssertFalse(beats[2].isSpecific)
        XCTAssertTrue(BeatBreaker.contains("They flew the Boeing 747-400s", "boeing 747-400"))
        XCTAssertFalse(BeatBreaker.contains("Frankenstein", "Franke Bill"))
    }

    func testTheV3PromptPlansOnTheWords() {
        let prompt = BeatBreaker.prompt(script: "x", part: .init(first: 1, last: 1), instructions: "", wants: Beat.Want.allCases)
        XCTAssertTrue(prompt.contains("- Plan on the words."))
        XCTAssertTrue(prompt.contains("anchor: for a mention beat, the exact words of the mention, copied from words"))
        XCTAssertTrue(prompt.contains("one beat each, with the same group"))
        XCTAssertTrue(prompt.contains("skip true and note \"bed\""))
        XCTAssertTrue(prompt.contains("Never \"review\", \"trip report\", \"vlog\" or \"explained\""))
        XCTAssertTrue(prompt.contains("\"official\", \"newsroom\", \"press\" or \"b-roll\""))
        XCTAssertTrue(BeatBreaker.schema(wants: Beat.Want.allCases).contains(#""anchor":{"type":"string"}"#))
        XCTAssertTrue(BeatBreaker.schema(wants: Beat.Want.allCases).contains(#""moment":{"type":"object""#), "the moment still goes in after note")
        XCTAssertTrue(BeatBreaker.schema(wants: Beat.Want.footage).contains(#""mustShow":{"enum":["specific","illustrative"]}"#))
    }

    func testGroupsAreRenamedPerPart() {
        func beat(_ line: Int, _ group: String?) -> Beat { var b = Beat(id: "", line: line, words: "w\(line)", see: "s"); b.group = group; return b }
        let one = BeatBreaker.Reply(beats: [beat(1, "g1"), beat(2, "g1")]), two = BeatBreaker.Reply(beats: [beat(3, "g1"), beat(4, "g1"), beat(5, "g2")])
        let sheet = BeatBreaker.join([one, two], script: "s", model: nil)
        XCTAssertEqual(sheet.beats.map(\.group), ["G001", "G001", "G002", "G002", nil])
    }
}
