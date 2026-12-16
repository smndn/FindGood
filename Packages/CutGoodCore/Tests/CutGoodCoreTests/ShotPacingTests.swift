import XCTest
@testable import CutGoodCore

/// The channel's shot length (`ShotPacing`): found footage changes shot every 3–5 s, to a degree, the
/// same way wherever the overlay is laid out.
final class ShotPacingTests: XCTestCase {
    let rule = ShotLength.standard

    func beat(_ id: String, _ start: Double, _ end: Double, want: Beat.Want = .video) -> Beat {
        var beat = Beat(id: id, line: 1, words: id, see: "see \(id)", want: want)
        beat.timing = BeatTiming(startUs: Int64(start * 1_000_000), endUs: Int64(end * 1_000_000), matched: 1)
        return beat
    }

    func option(_ beat: String, _ clip: String, rank: Int, start: Double = 10, duration: Double? = 60, still: Bool = false) -> GJHuntResult {
        GJHuntResult(id: "r-\(beat)-\(clip)", beat_id: beat, rank: rank, clip_id: clip, library_kind: "broll", library_name: "FindGood",
                     relative_path: "Found/\(clip).mp4", media: still ? "still" : "video", title: clip, fit: "exact",
                     moments: [GJMoment(start: still ? nil : start, end: still ? nil : start + 6)], duration: duration)
    }

    func options(_ beat: String, _ count: Int) -> [GJHuntResult] { (0..<count).map { option(beat, "\(beat.lowercased())-c\($0)", rank: $0) } }

    /// Words starting at these seconds, each 0.3 s long.
    func words(_ starts: [Double]) -> [EditedWord] {
        starts.enumerated().map { i, s in
            EditedWord(text: "w\(i)", startUs: Int64(s * 1_000_000), endUs: Int64((s + 0.3) * 1_000_000), sourceStartUs: Int64(s * 1_000_000))
        }
    }

    func plan(_ beats: [Beat], results: [String: [GJHuntResult]], picks: [String: OverlayPick] = [:], shots: [String: ShotChoice] = [:],
              rule: ShotLength? = .standard, words: [EditedWord] = [], lengthUs: Int64 = 12_000_000) -> [PlacementSlot] {
        Placement.plan(beats: beats, results: results, picks: picks, shots: shots, shotLength: rule, words: words, voiceoverUs: lengthUs) { _, _, _ in ("", nil) }
    }

    func seconds(_ slots: [PlacementSlot]) -> [[Double]] { slots.map { [Double($0.startUs) / 1_000_000, Double($0.endUs) / 1_000_000] } }

    // MARK: The rule

    // MARK: Long footage

    func testATwelveSecondBeatWithFourOptionsBecomesThreeShotsCutOnWords() {
        let spoken = words([0, 0.6, 1.3, 2.0, 2.7, 3.8, 4.5, 5.2, 6.0, 6.7, 7.4, 8.3, 9.0, 9.8, 10.6, 11.3])
        let slots = plan([beat("B001", 0, 12)], results: ["B001": options("B001", 4)], words: spoken)
        XCTAssertEqual(slots.map(\.id), ["B001", "B001-shot2", "B001-shot3"])
        XCTAssertEqual(slots.map { $0.clip?.clipId }, ["b001-c0", "b001-c1", "b001-c2"], "the best, then the next-best in order")
        XCTAssertEqual(seconds(slots), [[0, 3.8], [3.8, 8.3], [8.3, 12]], "cuts on the words nearest 4 s and 8 s")
        XCTAssertEqual(slots.map(\.shot), [1, 2, 3])
        XCTAssertTrue(slots.allSatisfy { $0.shots == 3 && $0.shortOfShots == 0 && $0.beatId == "B001" })
        // With no word near, the cuts are even.
        let even = plan([beat("B001", 0, 12)], results: ["B001": options("B001", 4)], words: words([1, 6, 11]))
        XCTAssertEqual(seconds(even), [[0, 4], [4, 8], [8, 12]])
    }

    func testABeatWithOneOptionUsesOtherPartsOfItsClipOrSaysItIsShort() {
        let one = ["B001": [option("B001", "only", rank: 0, start: 10, duration: 60)]]
        let parts = plan([beat("B001", 0, 12)], results: one)
        XCTAssertEqual(parts.map { $0.clip?.clipId }, ["only", "only", "only"])
        XCTAssertEqual(parts.map { $0.clip?.sourceStart }, [10, 15, 20], "further into the clip, each part apart")
        XCTAssertEqual(parts[0].shortOfShots, 0)

        let still = ["B001": [option("B001", "photo", rank: 0, still: true)]]
        let alone = plan([beat("B001", 0, 12)], results: still)
        XCTAssertEqual(alone.map(\.id), ["B001"])
        XCTAssertEqual(alone[0].shortOfShots, 2, "needs 2 more shots")
        let unknown = plan([beat("B001", 0, 12)], results: ["B001": [option("B001", "x", rank: 0, duration: nil)]])
        XCTAssertEqual(unknown[0].shortOfShots, 2, "a clip of unknown length is not cut up")

        // Two options: different clips are preferred, and the clip is not used twice.
        let two = plan([beat("B001", 0, 12)], results: ["B001": options("B001", 2)])
        XCTAssertEqual(two.map { $0.clip?.clipId }, ["b001-c0", "b001-c1"])
        XCTAssertEqual(seconds(two), [[0, 6], [6, 12]])
        XCTAssertEqual(two.map(\.shortOfShots), [1, 1])
    }

    func testOptionsShownNearbyAreNotUsedAgain() {
        var results = ["B001": options("B001", 4)]
        results["B002"] = [option("B002", "b001-c1", rank: 0), option("B002", "other", rank: 1)]
        let slots = plan([beat("B001", 0, 12), beat("B002", 12, 16)], results: results, lengthUs: 16_000_000)
        XCTAssertEqual(slots.map { $0.clip?.clipId }, ["b001-c0", "b001-c2", "b001-c3", "b001-c1"], "B002's clip is skipped in B001")
    }

    // MARK: Picks

    func testHandPicksAreKeptAndTheOtherShotsArePickable() {
        let results = ["B001": options("B001", 5)]
        let picks: [String: OverlayPick] = ["B001": .clip(id: "b001-c3", sourceStart: 2)]
        let shots = ["B001": ShotChoice(picks: ["3": .clip(id: "b001-c0", sourceStart: nil)])]
        let slots = plan([beat("B001", 0, 12)], results: results, picks: picks, shots: shots)
        XCTAssertEqual(slots.map { $0.clip?.clipId }, ["b001-c3", "b001-c1", "b001-c0"], "his pick first, his third shot, the best left for the second")
        XCTAssertEqual(slots[0].clip?.sourceStart, 2)
        XCTAssertEqual(slots[1].clip?.option, 1)

        // One shot for this beat turns the split off for it alone.
        let single = plan([beat("B001", 0, 12), beat("B002", 12, 24)], results: ["B001": options("B001", 4), "B002": options("B002", 4)],
                          shots: ["B001": ShotChoice(single: true)], lengthUs: 24_000_000)
        XCTAssertEqual(single.map(\.id), ["B001", "B002", "B002-shot2", "B002-shot3"])
        // And the channel's switch turns it off everywhere.
        let off = plan([beat("B001", 0, 12)], results: ["B001": options("B001", 4)], rule: ShotLength(on: false, minSeconds: 3, maxSeconds: 5))
        XCTAssertEqual(off.map(\.id), ["B001"])
        XCTAssertEqual(plan([beat("B001", 0, 12)], results: ["B001": options("B001", 4)], rule: nil).map(\.id), ["B001"])
    }

    // MARK: Exempt

    func testMadeBeatsAreNeverSplit() {
        let slots = plan([beat("B001", 0, 12, want: .animation), beat("B002", 12, 24, want: .map)],
                         results: ["B001": options("B001", 4), "B002": options("B002", 4)], lengthUs: 24_000_000)
        XCTAssertEqual(slots.map(\.id), ["B001", "B002"])
        XCTAssertEqual(slots.map(\.kind), [.made(.animation), .made(.map)])
    }

    // MARK: Short footage

    func testAShortShotIsExtendedIntoAGapOrMergedIntoItsNeighbour() {
        // B002 is 1.5 s with a gap after it: it takes what leaves the gap its 2 s.
        let extended = plan([beat("B001", 0, 4), beat("B002", 4, 5.5), beat("B003", 10, 14, want: .graphic)],
                            results: ["B001": options("B001", 2), "B002": options("B002", 2)], lengthUs: 14_000_000)
        XCTAssertEqual(extended.map(\.id), ["B001", "B002", "gap-1", "B003"])
        XCTAssertEqual(seconds(extended)[1], [4, 7])
        XCTAssertEqual(seconds(extended)[2], [7, 10])

        // Hemmed in by B001 and a graphic: merged into B001, whose shot covers it.
        let beats = [beat("B001", 0, 4), beat("B002", 4, 5.5), beat("B003", 5.5, 10, want: .graphic)]
        let results = ["B001": options("B001", 2), "B002": options("B002", 2)]
        let merged = plan(beats, results: results, lengthUs: 10_000_000)
        XCTAssertEqual(merged.map(\.id), ["B001", "B003"])
        XCTAssertEqual(seconds(merged)[0], [0, 5.5])
        XCTAssertEqual(merged[0].covers, ["B002"])

        // A beat the editor picked by hand keeps its own boundary; so does one set to one shot.
        let picked = plan(beats, results: results, picks: ["B002": .clip(id: "b002-c1", sourceStart: nil)], lengthUs: 10_000_000)
        XCTAssertEqual(picked.map(\.id), ["B001", "B002", "B003"])
        XCTAssertEqual(plan(beats, results: results, picks: ["B001": .clip(id: "b001-c1", sourceStart: nil)], lengthUs: 10_000_000).map(\.id),
                       ["B001", "B002", "B003"])
        XCTAssertEqual(plan(beats, results: results, shots: ["B002": ShotChoice(single: true)], lengthUs: 10_000_000).map(\.id), ["B001", "B002", "B003"])
        XCTAssertEqual(plan(beats, results: results, rule: nil, lengthUs: 10_000_000).map(\.id), ["B001", "B002", "B003"])
    }

    // MARK: One layout everywhere
}
