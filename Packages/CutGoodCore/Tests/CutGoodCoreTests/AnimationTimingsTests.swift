import XCTest
import Foundation
@testable import CutGoodCore

/// Timings as data: the same arithmetic as the kit's `scene-timings.ts` (`apps/graphics/tests/kit-scenes.test.ts`),
/// and the fixtures the worker's tests read.
final class AnimationTimingsTests: XCTestCase {
    private var fixtures: URL {
        var root = URL(fileURLWithPath: #filePath)
        for _ in 0..<3 { root.deleteLastPathComponent() }   // the CutGoodCore package
        return root.appendingPathComponent("Tests/Fixtures/animate/fixtures")
    }
    private func data(_ name: String) throws -> Data { try Data(contentsOf: fixtures.appendingPathComponent(name)) }

    private let timings = AnimationTimings(
        scenes: [.init(id: "bars", label: "bars grow", start: 0, length: 91), .init(id: "payoff", label: "the ratio lands", start: 90, length: 60)],
        sounds: [.init(id: "pop-1990", scene: "bars", at: 45, kind: .pop, what: "the 1990 bar lands", search: "soft pop"),
                 .init(id: "whoosh", scene: "payoff", at: 0, kind: .whoosh, search: "short whoosh", level: -9)])

    func testAStretchedSceneCarriesItsSoundsWithIt() {
        let retime = AnimationRetime(scenes: ["bars": .init(start: 30, length: 181)])
        let bars = timings.played(retime)[0]
        XCTAssertEqual(bars.motion, 181)
        XCTAssertEqual(timings.playedSounds(retime).first { $0.id == "pop-1990" }?.frame, 120)
    }

    func testARetimeIsCheckedAgainstTheTimingsAndTheLength() throws {
        XCTAssertThrowsError(try AnimationRetime(scenes: ["bars": .init(start: 100, length: 60)]).checked(against: timings, totalFrames: 150))
        XCTAssertThrowsError(try AnimationRetime(scenes: ["bars": .init(start: 0, length: 40, motion: 41)]).checked(against: timings, totalFrames: 150))
        XCTAssertEqual(try AnimationRetime(scenes: ["gone": .init(start: 0, length: 10)]).checked(against: timings, totalFrames: 150), AnimationRetime())
    }

    func testTimingsAreValidatedLikeTheWorkerDoes() throws {
        let orphan = #"{"format":"cutgood.animation-timings.v1","scenes":[{"id":"bars","label":"x","start":0,"length":10}],"sounds":[{"id":"p","scene":"map","at":0,"kind":"pop","search":"pop"}]}"#
        XCTAssertThrowsError(try JSONDecoder().decode(AnimationTimings.self, from: Data(orphan.utf8))) { error in
            XCTAssertTrue(error.localizedDescription.contains("which is not in scenes"), error.localizedDescription)
        }
        let late = #"{"format":"cutgood.animation-timings.v1","scenes":[{"id":"bars","label":"x","start":0,"length":10}],"sounds":[{"id":"p","scene":"bars","at":10,"kind":"pop","search":"pop"}]}"#
        XCTAssertThrowsError(try JSONDecoder().decode(AnimationTimings.self, from: Data(late.utf8)))
    }

    func testAResultCarriesTimingsSoundsAndThePreview() throws {
        let result = try AnimationResult.decode(data("japan-passengers-retimed.result.json"))
        XCTAssertTrue(result.retimed)
        XCTAssertEqual(result.timings?.scenes.map(\.id), ["bars", "payoff"])
        XCTAssertEqual(result.timings?.sounds.first?.pick?.file, "sounds/sfx-pop-1.wav")
        XCTAssertEqual(result.timings?.sounds.first?.choices.map(\.id), ["sfx-pop-1", "sfx-pop-2", "sfx-pop-3"])
        XCTAssertEqual(result.retime?.scenes["payoff"], .init(start: 150, length: 180, motion: 90))
        XCTAssertEqual(result.preview?.file, "preview/index.html")
        XCTAssertNotNil(result.soundsError)
        // It survives a round trip, and an older result has none of it.
        let again = try AnimationResult.decode(JSONEncoder().encode(result))
        XCTAssertEqual(again, result)
        let old = try AnimationResult.decode(data("japan-passengers.result.json"))
        XCTAssertFalse(old.retimed)
        XCTAssertNil(old.timings)
        XCTAssertNil(old.preview)
    }

    func testARetimeJobNeedsThePreviousSource() throws {
        let job = try AnimationJob.decode(data("japan-passengers-retime.job.json"))
        XCTAssertEqual(job.retime?.scenes["move"], .init(start: 0, length: 121, motion: 90))
        XCTAssertEqual(try AnimationJob.decode(job.encoded()), job)
        XCTAssertThrowsError(try AnimationJob.decode(data("invalid/retime-without-previous.job.json"))) { error in
            XCTAssertTrue(error.localizedDescription.contains("needs previous"), error.localizedDescription)
        }
    }
}
