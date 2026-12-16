import XCTest
@testable import CutGoodCore

final class OverlayTests: XCTestCase {
    var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("overlay-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: root) }

    static let at = Date(timeIntervalSince1970: 1_790_000_000)

    func result(_ beat: String, _ clip: String, fit: String = "exact", rank: Int = 0, kind: String = "overlay", start: Double = 10) -> GJHuntResult {
        GJHuntResult(id: "r-\(clip)", beat_id: beat, rank: rank, clip_id: clip, library_kind: kind, library_name: kind == "overlay" ? "Overlay SSD" : "FindGood",
                     relative_path: "Found/p/\(clip).mp4", title: clip, fit: fit, moments: [GJMoment(start: start, end: start + 6)], duration: 60, thumb_key: "thumbs/\(clip).jpg")
    }

    // MARK: overlay.json

    func goldenState() -> OverlayState {
        let sheet = BeatSheet(beats: [
            Beat(id: "B001", line: 1, words: "Air India flew its first Boeing 747 in 1971.", see: "Air India 747 on the ramp, 1971", match: ["Boeing 747", "Air India"],
                 people: ["jrd-tata"], want: .video, queries: ["Air India 747 1971"]),
            Beat(id: "B002", line: 2, words: "The route map doubled.", see: "Animation of the route map", want: .animation),
        ], people: [Person(id: "jrd-tata", name: "JRD Tata", aliases: ["JRD"], role: "Chairman")], languages: ["Hindi"], script: "abc123def456",
           made: Self.at, model: "claude-code", source: BeatSource(productionId: "prod-1", segmentId: "gj-seg-1", segmentVersion: 3))
        return OverlayState(segmentId: "seg-1", sheet: sheet, scriptSha256: String(repeating: "d", count: 64),
                            target: .init(productionId: "prod-1", segmentId: "gj-seg-1", segmentVersion: 3),
                            hunts: [.init(id: "hunt-1", kind: .full, beatIds: ["B001"], at: Self.at)],
                            results: ["B001": [result("B001", "fg1-abc")]],
                            reconcile: .init(editHash: "0123456789abcdef", at: Self.at, covered: 0.9, offScriptCount: 1),
                            picks: ["B001": .clip(id: "fg1-abc", sourceStart: 12.5), "B002": .nothing],
                            gapPicks: ["B002~end": .init(clipId: "fg1-def", libraryKind: "broll", relativePath: "Found/q/def.mov", sourceStart: 4)],
                            phase: .chosen)
    }

    static let golden = """
    {
      "gapPicks" : {
        "B002~end" : {
          "clipId" : "fg1-def",
          "libraryKind" : "broll",
          "relativePath" : "Found/q/def.mov",
          "sourceStart" : 4
        }
      },
      "hunts" : [
        {
          "at" : "2026-09-21T14:13:20Z",
          "beatIds" : [
            "B001"
          ],
          "id" : "hunt-1",
          "kind" : "full"
        }
      ],
      "phase" : "chosen",
      "picks" : {
        "B001" : {
          "clipId" : "fg1-abc",
          "sourceStart" : 12.5
        },
        "B002" : {
          "nothing" : true
        }
      },
      "reconcile" : {
        "at" : "2026-09-21T14:13:20Z",
        "covered" : 0.9,
        "editHash" : "0123456789abcdef",
        "offScriptCount" : 1
      },
      "results" : {
        "B001" : [
          {
            "beat_id" : "B001",
            "clip_id" : "fg1-abc",
            "duration" : 60,
            "fit" : "exact",
            "id" : "r-fg1-abc",
            "library_kind" : "overlay",
            "library_name" : "Overlay SSD",
            "media" : "video",
            "moments" : [
              {
                "end" : 16,
                "start" : 10
              }
            ],
            "rank" : 0,
            "relative_path" : "Found/p/fg1-abc.mp4",
            "thumb_key" : "thumbs/fg1-abc.jpg",
            "title" : "fg1-abc"
          }
        ]
      },
      "schemaVersion" : "cutgood.overlay.v1",
      "scriptSha256" : "dddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddd",
      "segmentId" : "seg-1",
      "sheet" : {
        "beats" : [
          {
            "id" : "B001",
            "line" : 1,
            "match" : [
              "Boeing 747",
              "Air India"
            ],
            "people" : [
              "jrd-tata"
            ],
            "queries" : [
              "Air India 747 1971"
            ],
            "see" : "Air India 747 on the ramp, 1971",
            "skip" : false,
            "want" : "video",
            "words" : "Air India flew its first Boeing 747 in 1971."
          },
          {
            "id" : "B002",
            "line" : 2,
            "match" : [

            ],
            "people" : [

            ],
            "queries" : [

            ],
            "see" : "Animation of the route map",
            "skip" : false,
            "want" : "animation",
            "words" : "The route map doubled."
          }
        ],
        "languages" : [
          "Hindi"
        ],
        "made" : "2026-09-21T14:13:20Z",
        "model" : "claude-code",
        "people" : [
          {
            "aliases" : [
              "JRD"
            ],
            "id" : "jrd-tata",
            "name" : "JRD Tata",
            "role" : "Chairman"
          }
        ],
        "script" : "abc123def456",
        "source" : {
          "productionId" : "prod-1",
          "segmentId" : "gj-seg-1",
          "segmentVersion" : 3
        }
      },
      "target" : {
        "productionId" : "prod-1",
        "segmentId" : "gj-seg-1",
        "segmentVersion" : 3
      }
    }
    """

    func testOverlayJSONToleratesUnknownFieldsAndRefusesANewerVersion() throws {
        var object = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(Self.golden.utf8)) as? [String: Any])
        object["futureField"] = ["anything": 1]
        var picks = object["picks"] as! [String: Any]
        picks["B001"] = ["clipId": "fg1-abc", "sourceStart": 12.5, "slipReason": "later"]
        object["picks"] = picks
        var sheet = object["sheet"] as! [String: Any]
        var beats = sheet["beats"] as! [[String: Any]]
        beats[0]["mood"] = "calm"
        beats[1]["want"] = "hologram"
        sheet["beats"] = beats; object["sheet"] = sheet
        object["phase"] = "somethingNew"
        let read = try VoiceoverStore.decoder().decode(OverlayState.self, from: JSONSerialization.data(withJSONObject: object))
        XCTAssertEqual(read.picks["B001"], .clip(id: "fg1-abc", sourceStart: 12.5))
        XCTAssertEqual(read.sheet?.beats[1].want, .video, "an unknown want reads as video")
        XCTAssertEqual(read.phase, .beats, "an unknown phase starts the work over")

        object["schemaVersion"] = "cutgood.overlay.v2"
        XCTAssertThrowsError(try VoiceoverStore.decoder().decode(OverlayState.self, from: JSONSerialization.data(withJSONObject: object))) {
            XCTAssertEqual($0.localizedDescription, "This overlay was written by a newer CutGood.")
        }

        var bad = goldenState(); bad.gapPicks["x~y"] = .init(clipId: "c", libraryKind: "broll", relativePath: "../escape.mov", sourceStart: 0)
        XCTAssertThrowsError(try OverlayStore.write(bad, in: root.appendingPathComponent("V.cutgoodvideo")))
        var twice = goldenState(); twice.sheet!.beats[1].id = "B001"
        XCTAssertThrowsError(try twice.validate())
        var other = goldenState(); other.picks["B003"] = .clip(id: "", sourceStart: nil)
        XCTAssertThrowsError(try other.validate())
        XCTAssertThrowsError(try VoiceoverStore.decoder().decode(OverlayPick.self, from: Data(#"{"sourceStart": 3}"#.utf8)))
    }

    // MARK: Carrying beats over

    static let script = [
        "Airlines carried more passengers every year.",
        "Cheap fares changed who could fly.",
        "Then the jets got bigger.",
        "And the world got smaller.",
        "Nobody saw what came next.",
    ]

    // MARK: BeatBreaker.run

    /// Two parts: 60 lines of 12 words, a blank line, then 5 more.
    static func longScript() -> String {
        let first = (1...60).map { "Sentence \($0) of the first part tells how the airline grew its fleet." }
        let second = (1...5).map { "Later line \($0) describes the new jets arriving at the busy airport today." }
        return (first + [""] + second).joined(separator: "\n")
    }

    func testParseReadsTheJSONHoweverItComes() throws {
        let script = "One line about the jets."
        let part = BeatBreaker.Part(first: 1, last: 1)
        let beat = #"{"line":1,"words":"One line about the jets.","see":"Jets"}"#
        for reply in ["```\n{\"beats\":[\(beat)]}\n```", "```JSON\n{\"beats\":[\(beat)]}```", "[\(beat)]",
                      "Note {not json}. {\"people\": []} then {\"beats\":[\(beat)], /* ok */}",
                      "{\"beats\":[\(beat)],\"people\":[],\"languages\":[]}"] {
            XCTAssertEqual(try BeatBreaker.parse(reply, script: script, part: part).beats.first?.see, "Jets", reply)
        }
        XCTAssertThrowsError(try BeatBreaker.parse("```json\n{\"beats\": [\(beat), {\"line\": 2, \"words\": \"cut o", script: script, part: part)) {
            XCTAssertEqual($0 as? CodexVisionError, .invalidReply("the reply was cut off before its JSON closed"))
        }
        XCTAssertThrowsError(try BeatBreaker.parse("{\"beats\": []}", script: script, part: part)) {
            XCTAssertEqual($0 as? CodexVisionError, .invalidReply("there are no beats"))
        }
    }

    // MARK: Picks by clip

    // MARK: B-roll search and the library cache

    func testLibraryClipsAreKeptUntilTheCatalogChanges() throws {
        let library = root.appendingPathComponent("Library", isDirectory: true)
        let catalog = library.appendingPathComponent(".findgood", isDirectory: true)
        try FileManager.default.createDirectory(at: catalog, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: library.appendingPathComponent("Found"), withIntermediateDirectories: true)
        try Data(#"{"kind":"broll","name":"B-roll"}"#.utf8).write(to: catalog.appendingPathComponent("library.json"))
        func sidecar(_ id: String) throws {
            let json = #"{"id":"\#(id)","library":{"relativePath":"Found/\#(id).mov"},"media":{"durationSeconds":12},"classification":{"description":"jets"}}"#
            try Data(json.utf8).write(to: library.appendingPathComponent("Found/\(id).mov.findgood.json"))
        }
        func touch(_ seconds: TimeInterval) throws {
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: seconds)], ofItemAtPath: catalog.path)
        }
        try sidecar("a"); try touch(-100)
        let found = try XCTUnwrap(FindGoodLibrary.at(library))
        XCTAssertEqual(found.clips().map(\.id), ["a"])
        try sidecar("b")
        XCTAssertEqual(found.clips().map(\.id), ["a"], "kept while the catalog is unchanged")
        XCTAssertEqual(Set(found.readClips().map(\.id)), ["a", "b"])
        try touch(-50)
        XCTAssertEqual(Set(found.clips().map(\.id)), ["a", "b"], "read again once the catalog changes")
        try sidecar("c")
        FindGoodLibrary.forgetCachedClips()
        XCTAssertEqual(found.clips().count, 3)
    }

    // MARK: Reconcile on a voiceover master

    func fixtureDirectory() throws -> URL {
        let path = ProcessInfo.processInfo.environment["CUTGOOD_VOICEOVER_FIXTURE_DIR"] ?? "/tmp/xcode-dd/findgood-spm/voiceover-fixtures"
        let url = URL(fileURLWithPath: path)
        guard FileManager.default.fileExists(atPath: url.appendingPathComponent("fixtures.json").path) else {
            throw XCTSkip("Generate fixtures with python3 Packages/CutGoodCore/scripts/make-voiceover-fixture.py /tmp/xcode-dd/findgood-spm/voiceover-fixtures")
        }
        return url
    }

    /// part-1 reads lines 1 and 2 with a false start ("Cheap fares", r1-w6…w7); part-2 reads line 3
    /// twice (the first, r2-w0…w4, is cut) and line 4. Each beat must land on its words in the cut.
    func testReconcileOnATwoRecordingMasterLandsEachBeatOnItsWords() throws {
        let fixtures = try fixtureDirectory()
        let video = root.appendingPathComponent("V.cutgoodvideo", isDirectory: true)
        let segment = VoiceoverStore.folder(segmentId: "seg-1", in: video)
        var takes: [VoiceoverTake] = []
        for (n, name) in ["part-1", "part-2"].enumerated() {
            let recording = try VoiceoverImport.recording(from: fixtures.appendingPathComponent("\(name).wav"), into: segment, id: "rec-\(n + 1)")
            var take = try VoiceoverTake(recording: recording, videoPackage: video)
            take.transcript = try JSONDecoder().decode(Transcript.self, from: Data(contentsOf: fixtures.appendingPathComponent("\(name).transcript.json")))
            takes.append(take)
        }
        var master = try VoiceoverStitch.buildMaster(from: takes, at: VoiceoverStore.masterPackage(segmentId: "seg-1", in: video))
        let words = try XCTUnwrap(master.project.transcript).words
        func word(_ id: String) throws -> TranscriptWord { try XCTUnwrap(words.first { $0.id == id }, id) }
        // Cut the false start and the first reading of line 3, in the master's time.
        let removed = try [(word("r1-w6").startUs!, word("r1-w8").startUs!), (word("r2-w0").startUs!, word("r2-w5").startUs!)]
        for (start, end) in removed {
            master.project.edit = try master.project.edit.removing(assetId: master.project.source.id, interval: TimeIntervalUs(startUs: start, endUs: end))
        }
        XCTAssertEqual(master.project.edit.ranges.count, 3)
        func cutTime(_ masterUs: Int64) -> Int64 { masterUs - removed.filter { $0.1 <= masterUs }.reduce(0) { $0 + $1.1 - $1.0 } }

        let fixtureScript = try JSONSerialization.jsonObject(with: Data(contentsOf: fixtures.appendingPathComponent("fixtures.json"))) as! [String: Any]
        let lines = fixtureScript["script"] as! [String]
        let sheet = BeatSheet(beats: (lines + ["But the fares went up again."]).enumerated().map { index, words in
            Beat(id: String(format: "B%03d", index + 1), line: index + 1, words: words, see: "see \(index + 1)")
        }, script: BeatSheet.fingerprint(lines.joined(separator: "\n")))
        let edited = EditedTranscript.words(words, edit: master.project.edit)
        let result = Reconcile.run(sheet, transcript: edited)

        let spans = [("r1-w0", "r1-w5"), ("r1-w8", "r1-w13"), ("r2-w5", "r2-w9"), ("r2-w10", "r2-w14")]
        for (index, (first, last)) in spans.enumerated() {
            let timing = try XCTUnwrap(result.beats[index].timing, "beat \(index + 1) is kept")
            let start = try word(first).startUs!, end = try word(last).endUs!
            XCTAssertEqual(timing.startUs, cutTime(start), "beat \(index + 1) starts on \(first)")
            XCTAssertEqual(timing.endUs, cutTime(end), "beat \(index + 1) ends on \(last)")
            XCTAssertEqual(timing.matched, 1)
            let heard = edited.filter { $0.startUs >= timing.startUs && $0.endUs <= timing.endUs }.map(\.text).joined(separator: " ")
            XCTAssertEqual(Reconcile.tokens(heard), Reconcile.tokens(lines[index]))
        }
        XCTAssertEqual(result.beats[4].dropped, true, "a line not said is dropped")
        XCTAssertEqual(result.offScript, [])
        XCTAssertEqual(result.covered, 1)
        XCTAssertEqual(result.beats[2].timing!.startUs, cutTime(takes[0].source.durationUs + 3_555_688), "fixtures.json's times, through the join")
    }
}


/// An option FindGood took back after sending it (`meta.withdrawn`) leaves its beat's options and the
/// editor's pick, so the beat plays its next option, or the bed when none is left, and the overlay
/// says why. A Getty Images preview was the first.
final class OverlayWithdrawnTests: XCTestCase {
    static let reason = "Thrown out: a stock library's watermark is in the picture"

    func testTheWithdrawnMetaIsRead() throws {
        let json = #"{"id":"r","beat_id":"B001","rank":0,"clip_id":"c","library_kind":"overlay","media":"video","fit":"exact","moments":[],"meta":{"publisher":"Getty Images","withdrawn":"Thrown out: a stock library's watermark is in the picture"}}"#
        let withdrawn = try JSONDecoder().decode(GJHuntResult.self, from: Data(json.utf8))
        XCTAssertEqual(withdrawn.withdrawn, Self.reason)
        XCTAssertEqual(withdrawn.meta?.publisher, "Getty Images")
        // Blank or the wrong type reads as standing.
        let blank = try JSONDecoder().decode(GJHuntResult.self, from: Data(json.replacingOccurrences(of: #""Thrown out: a stock library's watermark is in the picture""#, with: #""  ""#).utf8))
        XCTAssertNil(blank.withdrawn)
        let number = try JSONDecoder().decode(GJHuntResult.self, from: Data(json.replacingOccurrences(of: #""Thrown out: a stock library's watermark is in the picture""#, with: "1").utf8))
        XCTAssertNil(number.withdrawn)
        XCTAssertEqual(number.meta?.publisher, "Getty Images")
    }
}
