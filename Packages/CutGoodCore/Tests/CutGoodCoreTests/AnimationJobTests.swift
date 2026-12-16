import XCTest
import Foundation
@testable import CutGoodCore

/// The animation job and result read the same fixtures as the worker's own tests
/// (`apps/animate/tests/job.test.ts`), so the two halves of the contract cannot drift apart.
final class AnimationJobTests: XCTestCase {
    private var root: URL {
        var root = URL(fileURLWithPath: #filePath)
        for _ in 0..<3 { root.deleteLastPathComponent() }   // the CutGoodCore package
        return root
    }
    private var fixtures: URL { root.appendingPathComponent("Tests/Fixtures/animate/fixtures") }
    private func data(_ name: String) throws -> Data { try Data(contentsOf: fixtures.appendingPathComponent(name)) }
    private func job(_ name: String) throws -> AnimationJob { try AnimationJob.decode(data(name)) }
    private func result(_ name: String) throws -> AnimationResult { try AnimationResult.decode(data(name)) }
    private func object(_ name: String) throws -> [String: Any] { try JSONSerialization.jsonObject(with: data(name)) as! [String: Any] }
    private func json(_ object: [String: Any]) throws -> Data { try JSONSerialization.data(withJSONObject: object) }
    private func assertRejected(_ body: @autoclosure () throws -> Any, _ message: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertThrowsError(try body(), file: file, line: line) { error in
            XCTAssertTrue(error.localizedDescription.contains(message), "“\(error.localizedDescription)” should mention “\(message)”", file: file, line: line)
        }
    }

    func testTheLibraryDefaultsToAnimateAndTravelsInTheJob() throws {
        XCTAssertEqual(try job("japan-passengers.job.json").engine.library, .animate, "a job without a library is made by Animate")
        var raw = try object("japan-passengers.job.json")
        raw["engine"] = ["library": "dream-machine", "cli": "codex"]
        let dream = try AnimationJob.decode(json(raw))
        XCTAssertEqual(dream.engine, AnimationJob.Engine(library: .dreamMachine, cli: .codex))
        let written = try JSONSerialization.jsonObject(with: JSONEncoder().encode(dream.engine)) as! [String: Any]
        XCTAssertEqual(written["library"] as? String, "dream-machine", "the worker reads the library from the job")
        raw["engine"] = ["library": "fal-video", "cli": "claude"]
        XCTAssertEqual(try AnimationJob.decode(json(raw)).engine.library, .animate, "a library this version doesn't know reads as Animate")
        XCTAssertTrue(AnimationJob.sourceExtensions.contains("html"), "a Dream Machine scene's index.html travels to the next round")
    }

    func testMadeByNamesTheLibraryWhenThereIsOne() throws {
        var raw = try object("japan-passengers.result.json")
        var madeBy = raw["madeBy"] as! [String: Any]
        XCTAssertNil(try AnimationResult.decode(json(raw)).madeBy.library, "older results name no library")
        madeBy["library"] = "dream-machine"
        raw["madeBy"] = madeBy
        XCTAssertEqual(try AnimationResult.decode(json(raw)).madeBy.library, .dreamMachine)
    }

    func testANotesRoundCarriesTheLastRoundsSourceInline() throws {
        let job = try job("japan-passengers-notes.job.json")
        XCTAssertEqual(job.round, 2)
        XCTAssertEqual(job.notes, "No title. Fewer numbers: only the ones that matter. Avenir Next.")
        XCTAssertEqual(job.previous?.files.keys.sorted(), ["src/ChartA2.tsx", "src/kit.ts"])
        XCTAssertTrue(job.previous?.files["src/ChartA2.tsx"]?.contains("export const ChartA2") == true)
        XCTAssertEqual(job.conversation.map(\.from), [.agent, .simon])
    }

    func testAMinimalJobGetsTheDefaults() throws {
        var minimal = try object("japan-passengers.job.json")
        for key in ["data", "timing", "assets", "attachments", "conversation", "notes", "previous", "engine", "limits", "output"] { minimal[key] = nil }
        minimal["canvas"] = ["width": 1920, "height": 1080, "targetFrames": 100]
        let job = try AnimationJob.decode(json(minimal))
        XCTAssertEqual(job.canvas.fps, 30)
        XCTAssertEqual(job.canvas.background, .kit)
        XCTAssertEqual(job.timing, .free)
        XCTAssertEqual(job.limits.maxMinutes, 20)
        XCTAssertEqual(job.engine.cli, .claude)
        XCTAssertEqual(job.output, .auto)
    }

    func testJobsAndResultsSurviveARoundTrip() throws {
        for name in ["japan-passengers.job.json", "777-seats.job.json", "japan-passengers-notes.job.json"] {
            let job = try job(name)
            XCTAssertEqual(try AnimationJob.decode(job.encoded()), job, name)
        }
        for name in ["japan-passengers.result.json", "japan-passengers-timelimit.result.json", "failed.result.json"] {
            let result = try result(name)
            XCTAssertEqual(try AnimationResult.decode(JSONEncoder().encode(result)), result, name)
        }
    }

    func testInvalidJobsAreRefusedWithAClearMessage() throws {
        let cases: [(String, String)] = [
            ("bad-path.job.json", "must not contain “..”"),
            ("oversized-previous.job.json", "the limit is 524288 (512 KB)"),
            ("unknown-format.job.json", "Unsupported animation job format “cutgood.animation-job.v2”: it was written by a newer CutGood."),
            ("canvas-too-large.job.json", "Canvas width 7680 must be 16 to 3840."),
            ("transparent-h264.job.json", "H.264 has no alpha channel"),
            ("cue-after-end.job.json", "Cue “payoff” at frame 300 is after the last frame (299)."),
            ("limit-too-long.job.json", "A job may run for 1 to 30 minutes."),
            ("absolute-previous.job.json", "Path “/Users/simon/.ssh/id_rsa.ts” must be relative, not absolute."),
            ("derived-without-master.job.json", "A derived beat needs its master’s scene to start from."),
        ]
        for (name, message) in cases { assertRejected(try job("invalid/\(name)"), message) }
        assertRejected(try AnimationJob.decode(json(["format": "cutgood.video.v1"])), "Not an animation job")
    }

    func testResultsSayWhichRoundIsDeliveredAndHowTheJobEnded() throws {
        let finished = try result("japan-passengers.result.json")
        XCTAssertEqual(finished.ended, .finished)
        XCTAssertEqual(finished.deliveredRound, 3)
        XCTAssertEqual(finished.video?.frames, 330)
        let timeLimit = try result("japan-passengers-timelimit.result.json")
        XCTAssertEqual(timeLimit.ended, .timeLimit)
        XCTAssertEqual(timeLimit.deliveredRound, 2)
        XCTAssertEqual(timeLimit.lastGoodRound?.n, 2)
        XCTAssertEqual(timeLimit.rounds.map(\.good), [true, true, false])
        let failed = try result("failed.result.json")
        XCTAssertNil(failed.deliveredRound)
        XCTAssertNil(failed.video)
        XCTAssertTrue(failed.error?.contains("node:fs") == true)
    }

    func testInvalidResultsAreRefused() throws {
        assertRejected(try result("invalid/video-alpha.result.json"), "H.264 cannot carry alpha.")
        assertRejected(try result("invalid/not-last-good.result.json"), "The delivered round must be the last good round (2).")
        var noVideo = try object("japan-passengers.result.json"); noVideo["video"] = NSNull()
        assertRejected(try AnimationResult.decode(json(noVideo)), "A delivered video needs its video.")
        var future = try object("japan-passengers.result.json"); future["format"] = "cutgood.animation.v9"
        assertRejected(try AnimationResult.decode(json(future)), "written by a newer CutGood")
    }

    func testTheStandInKitIsAValidBrand() throws {
        let kit = try JSONDecoder().decode(AnimationBrand.self, from: Data(contentsOf: root.appendingPathComponent("Tests/Fixtures/animate/kits/flight-formula.json")))
        XCTAssertEqual(kit.font("value"), AnimationBrand.Font(role: "value", family: "Avenir Next Condensed", weight: 700, source: .system, minSize: 48))
        XCTAssertEqual(kit.color("emphasis"), "#a78bfa")
        XCTAssertEqual(kit.sourceLine, AnimationBrand.SourceLine(show: true, align: "center"))
        XCTAssertTrue(kit.rules.contains("Show, don't tell: the voiceover is already saying it. No titles, kicker lines, captions, notes or sentences, and most beats need no text at all. Text only where the picture can't be read without it: a number the voiceover says, or a label of one to three words."))
    }

    // MARK: Reels: the short style and the series

    private func standInKit() throws -> AnimationBrand {
        try JSONDecoder().decode(AnimationBrand.self, from: Data(contentsOf: root.appendingPathComponent("Tests/Fixtures/animate/kits/flight-formula.json")))
    }

    func testAPresetBecomesTheSameTextAsTheWorkersOwn() throws {
        let preset = AnimationBrand.ShortStyle.Preset(id: "ink", name: "Ink", look: "Ink.", cards: "Small. ", motion: "Fast.")
        XCTAssertEqual(preset.text, "Look: Ink.\n\nCards: Small.\n\nMotion: Fast.")
        // The fixture's style is the ballpoint preset resolved by job.ts's styleFromPreset.
        let ballpoint = try XCTUnwrap(try standInKit().shortStyle?.preset("ballpoint"))
        XCTAssertEqual(try job("reel-master.job.json").style, AnimationJob.Style(preset: ballpoint))
    }

    func testADerivedBeatCarriesItsMastersSceneAndPictures() throws {
        let derived = try job("reel-derived.job.json")
        let master = try XCTUnwrap(derived.series?.master)
        XCTAssertEqual(derived.series?.role, .derived)
        XCTAssertEqual(master.files.keys.sorted(), ["BRIEF.md", "index.html"])
        XCTAssertEqual(master.pictures.map(\.path), ["assets/plane.png"])
        XCTAssertEqual(master.inputs.count, 2, "the pictures and the poster travel in inputs/")
        XCTAssertEqual(derived.style, try job("reel-master.job.json").style, "every beat of a reel carries the same style")
    }

    func testASeriesThatDoesNotAddUpIsRefused() throws {
        var derived = try job("reel-derived.job.json")
        derived.series?.role = .master
        assertRejected(try derived.validate(), "The master beat is not derived from another.")
        derived = try job("reel-derived.job.json")
        derived.series?.beat = .init(n: 3, of: 2)
        assertRejected(try derived.validate(), "Beat 3 of 2 is past the last beat.")
        derived = try job("reel-derived.job.json")
        derived.series?.master?.files = ["../index.html": "x"]
        assertRejected(try derived.validate(), "must not contain “..”")
        derived = try job("reel-derived.job.json")
        derived.style?.safeArea = .init(top: 0.5, bottom: 0.5, left: 0, right: 0)
        assertRejected(try derived.validate(), "The safe area leaves nothing of the frame.")
        var kit = try standInKit()
        kit.shortStyle?.defaultPreset = "crayon"
        assertRejected(try kit.validate(), "The default short style “crayon” is not among the presets.")
    }

    func testPathsAndFingerprintsMatchTheWorker() {
        XCTAssertNil(AnimationJob.unsafePathReason("inputs/a.png", under: "inputs"))
        XCTAssertNil(AnimationJob.unsafePathReason("src/Animation.tsx"))
        XCTAssertEqual(AnimationJob.unsafePathReason("../x"), "must not contain “..”")
        XCTAssertEqual(AnimationJob.unsafePathReason("/etc/passwd"), "must be relative, not absolute")
        XCTAssertEqual(AnimationJob.unsafePathReason("C:/x"), "must be relative, not absolute")
        XCTAssertEqual(AnimationJob.unsafePathReason("a\\b"), "must not contain a backslash or control characters")
        XCTAssertEqual(AnimationJob.unsafePathReason("a//b"), "must not contain empty or “.” segments")
        XCTAssertEqual(AnimationJob.unsafePathReason("elsewhere/a.png", under: "inputs"), "must be inside inputs/")
        // job.test.ts checks the same value.
        XCTAssertEqual(AnimationJob.beatFingerprint(words: "Words.", see: "A chart."), "23cbc4828b5ef2305b60b9e39cd78fabee795895e2959ef52d9b549341acea76")
    }
}
