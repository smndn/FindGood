import XCTest
@testable import CutGoodCore

/// Overlay on the words (docs/OVERLAY_ON_THE_WORDS.md): a v3 beat that names its subject is pinned to the
/// spoken word of its mention, and placed there: on the name, never merged, split or padded, never a
/// loose stand-in.
final class OverlayOnTheWordsTests: XCTestCase {
    let s: Int64 = 1_000_000

    /// Spoken words, each 0.4 s, back to back from 0.
    func said(_ text: String, every: Double = 0.4) -> [EditedWord] {
        text.split(separator: " ").enumerated().map { i, word in
            let start = Int64(Double(i) * every * 1_000_000)
            return EditedWord(text: String(word), startUs: start, endUs: start + Int64(every * 900_000), sourceStartUs: start)
        }
    }

    func specific(_ id: String, words: String, anchor: String, group: String? = nil, kind: BeatSubject.Kind = .person) -> Beat {
        var beat = Beat(id: id, line: 1, words: words, see: "see \(id)", want: .either)
        beat.anchor = anchor
        beat.subject = BeatSubject(kind: kind, name: anchor, mustShow: .specific)
        beat.group = group
        return beat
    }

    /// A beat on `start`…`end` seconds; specific ones say their mention at `mention`.
    func timed(_ beat: Beat, _ start: Double, _ end: Double, mention: Double? = nil) -> Beat {
        var timed = beat
        timed.timing = BeatTiming(startUs: Int64(start * 1e6), endUs: Int64(end * 1e6), matched: 1)
        timed.timing?.mentionStartUs = mention.map { Int64($0 * 1e6) }
        timed.timing?.mentionEndUs = mention.map { Int64(($0 + 0.4) * 1e6) }
        return timed
    }

    func illustrative(_ id: String, _ start: Double, _ end: Double) -> Beat { timed(Beat(id: id, line: 1, words: id, see: "see \(id)"), start, end) }
    func person(_ id: String, _ start: Double, _ end: Double, mention: Double, group: String? = nil) -> Beat {
        timed(specific(id, words: "named \(id)", anchor: "named", group: group), start, end, mention: mention)
    }

    func option(_ beat: String, _ clip: String, fit: String = "exact", rank: Int = 0) -> GJHuntResult {
        GJHuntResult(id: "r-\(clip)", beat_id: beat, rank: rank, clip_id: clip, library_kind: "broll", library_name: "FindGood",
                     relative_path: "Found/\(clip).mp4", media: "video", title: clip, fit: fit, moments: [GJMoment(start: 10, end: 16)], duration: 60)
    }
    func options(_ beats: [Beat], count: Int = 3) -> [String: [GJHuntResult]] {
        Dictionary(uniqueKeysWithValues: beats.map { beat in (beat.id, (0..<count).map { option(beat.id, "\(beat.id)-c\($0)", rank: $0) }) })
    }

    func plan(_ beats: [Beat], results: [String: [GJHuntResult]]? = nil, rule: ShotLength? = .standard, words: [EditedWord] = [], lengthUs: Int64 = 20_000_000,
              gaps: ((Int64, Int64, String) -> (label: String, clip: PlacedClip?))? = nil) -> [PlacementSlot] {
        Placement.plan(beats: beats, results: results ?? options(beats), picks: [:], shotLength: rule, words: words, voiceoverUs: lengthUs,
                       gapFill: gaps ?? { _, _, _ in ("", nil) })
    }
    func seconds(_ slot: PlacementSlot?) -> [Double] { slot.map { [Double($0.startUs) / 1e6, Double($0.endUs) / 1e6] } ?? [] }
    func beatSlots(_ slots: [PlacementSlot]) -> [PlacementSlot] { slots.filter { $0.beatId != nil } }

    // MARK: Pinned to the spoken word

    func testTheMentionIsPinnedToItsSpokenWordEvenWhenTheNameIsMisheard() {
        let words = said("this company was headed by two guys bill frankie and david bonderman")
        let sheet = BeatSheet(beats: [specific("B001", words: "This company was headed by two guys, Bill Franke and", anchor: "Bill Franke", group: "G001"),
                                      specific("B002", words: "David Bonderman.", anchor: "David Bonderman", group: "G001")], script: "x")
        let run = Reconcile.run(sheet, transcript: words)
        XCTAssertEqual(run.beats[0].timing?.mentionStartUs, words[7].startUs, "on \"bill\", not on the beat's first word")
        XCTAssertEqual(run.beats[0].timing?.mentionEndUs, words[8].endUs, "\"Franke\" heard as \"frankie\" still lands")
        XCTAssertEqual(run.beats[0].timing?.startUs, words[0].startUs)
        XCTAssertEqual(run.beats[1].timing?.mentionStartUs, words[10].startUs)

        // The whole name misheard: placed between the words either side of it.
        let misheard = said("this company was headed by two guys phil frankie and david bonderman")
        let again = Reconcile.run(sheet, transcript: misheard)
        XCTAssertEqual(again.beats[0].timing?.mentionStartUs, misheard[7].startUs)
        XCTAssertEqual(again.beats[0].timing?.mentionEndUs, misheard[8].endUs)

        // Not said by spelling either: the beat's start (placement's fallback).
        var plain = sheet.beats[0]
        plain.timing = BeatTiming(startUs: 0, endUs: 4 * s, matched: 1)
        XCTAssertEqual(Placement.mentionUs(plain, words: misheard), 0)
        let spelled = said("this company was headed by two guys bill franke and david bonderman")
        XCTAssertEqual(Placement.mentionUs(plain, words: spelled), spelled[7].startUs, "found by its spelling when the timing does not say")
        XCTAssertNil(Placement.mentionUs(timed(Beat(id: "x", line: 1, words: "w", see: "s"), 0, 1), words: words), "only specific beats land on a word")
    }

    // MARK: Off script

    // MARK: Placement on the word

    func testASpecificBeatStartsJustBeforeItsMention() {
        let slots = plan([illustrative("B001", 0, 3), person("B002", 3, 6, mention: 4)])
        XCTAssertEqual(seconds(slots.first { $0.beatId == "B002" }), [3.85, 6], "150 ms before the name, not on \"two guys\"")
        XCTAssertEqual(seconds(slots.first { $0.beatId == "B001" }), [0, 3.85], "the words before the name go to the shot before")
        XCTAssertTrue(slots.first { $0.beatId == "B002" }?.specific == true)
        // Never long before its clause; the shot before gives way to the lead.
        XCTAssertEqual(seconds(beatSlots(plan([person("B002", 3, 6, mention: 3.05)])).first), [2.9, 6])
        let lead = beatSlots(plan([illustrative("B001", 0, 4.25), person("B002", 4.25, 7, mention: 4.25)]))
        XCTAssertEqual(lead.map(seconds), [[0, 4.1], [4.1, 7]])
        // No word to land on in the timing: found by spelling in the cut's words.
        let words = said("two guys named bill franke ran it")
        let found = timed(specific("B003", words: "two guys named Bill Franke ran it", anchor: "Bill Franke"), 0, 2.8)
        XCTAssertEqual(seconds(beatSlots(plan([found], words: words)).first), [1.05, 2.8])
    }

    func testAShortSpecificBeatIsNeitherMergedNorSplitNorExtendedOver() {
        // B002 is 1.4 s, bounded by the next name: under the 3 s min, but its own.
        let beats = [illustrative("B001", 0, 3), person("B002", 3, 4.4, mention: 3.15), person("B003", 4.5, 5.5, mention: 4.55), illustrative("B004", 5.5, 14)]
        let slots = beatSlots(plan(beats))
        let named = slots.filter { $0.beatId == "B002" }
        XCTAssertEqual(named.count, 1)
        XCTAssertEqual(seconds(named.first), [3, 4.4])
        XCTAssertEqual(named.first?.covers, [])
        XCTAssertEqual(slots.flatMap(\.covers), [], "nothing merged into or out of a name")
        XCTAssertTrue(slots.filter { $0.beatId == "B003" }.count == 1, "never split with other options")
        XCTAssertGreaterThan(slots.filter { $0.beatId == "B004" }.count, 1, "the illustrative stretch is still paced")
        // A long specific beat is one shot, held up to the max, then handed back.
        let long = beatSlots(plan([person("B001", 0, 9, mention: 0.5), illustrative("B002", 9, 14)]))
        XCTAssertEqual(long.filter { $0.beatId == "B001" }.count, 1)
        XCTAssertEqual(seconds(long.first), [0.35, 5.35])
        let handed = beatSlots(plan([person("B001", 0, 6, mention: 0.5), illustrative("B002", 6, 14)]))
        XCTAssertEqual(seconds(handed.first { $0.beatId == "B002" }).first, 5.35, "a short hole after the max goes to the next shot")
        var gapAsked = false
        _ = plan([person("B001", 0, 9, mention: 0.5), illustrative("B002", 9, 14)], gaps: { start, end, _ in
            if start == 5_350_000 && end == 9_000_000 { gapAsked = true }
            return ("", nil)
        })
        XCTAssertTrue(gapAsked, "a long one becomes a gap for the bed or the free search")
        // At least 1.5 s, into what follows.
        XCTAssertEqual(seconds(beatSlots(plan([person("B001", 1, 1.6, mention: 1.1), illustrative("B002", 1.6, 8)])).first), [0.95, 2.45])
    }

    func testNamesSaidTogetherCutOnTheSecondNameOrHoldTheFirstForASecond() {
        // Over 1.2 s apart: the cut lands on the second name.
        let apart = beatSlots(plan([person("B001", 2.5, 4, mention: 3, group: "G001"), person("B002", 4.6, 5.8, mention: 5, group: "G001")]))
        XCTAssertEqual(apart.map(seconds), [[2.85, 4.85], [4.85, 6.35]])
        // Closer: the first is still up a full second (a two-up of both is a follow-up).
        let close = beatSlots(plan([person("B001", 2.5, 3.6, mention: 3, group: "G001"), person("B002", 3.6, 4.6, mention: 3.8, group: "G001")]))
        XCTAssertEqual(close.map(seconds), [[2.85, 3.85], [3.85, 5.35]])
    }

    func testASpecificBeatTakesNoLooseStandIn() {
        let beats = [person("B001", 0, 4, mention: 1), illustrative("B002", 4, 8)]
        let loose = ["B001": [option("B001", "generic-man", fit: "loose")], "B002": [option("B002", "generic-plane", fit: "loose")]]
        let slots = beatSlots(plan(beats, results: loose))
        XCTAssertEqual(slots[0].kind, .missing, "the bed shows, never someone else's face")
        XCTAssertTrue(slots[0].noExactMatch)
        XCTAssertEqual(slots[1].clip?.clipId, "generic-plane", "illustrative beats still take loose options when nothing better came")
        XCTAssertEqual(Placement.ranked(loose["B001"]!, specific: true), [])
        // Picked by hand, it stays.
        let picked = Placement.plan(beats: beats, results: loose, picks: ["B001": .clip(id: "generic-man", sourceStart: nil)], voiceoverUs: 8 * s) { _, _, _ in ("", nil) }
        XCTAssertEqual(picked.first?.clip?.clipId, "generic-man")
        let close = Placement.plan(beats: beats, results: ["B001": [option("B001", "franke", fit: "close")]], picks: [:], voiceoverUs: 8 * s) { _, _, _ in ("", nil) }
        XCTAssertEqual(close.first?.clip?.clipId, "franke")
        XCTAssertFalse(close.first!.noExactMatch)
    }

    func testNothingIsUpForUnderASecond() {
        // Shot length off, so nothing else evens it out: the 0.6 s beat goes to the shot before.
        let slots = beatSlots(plan([illustrative("B001", 0, 3), illustrative("B002", 3, 3.6), illustrative("B003", 3.6, 7)], rule: nil))
        XCTAssertEqual(slots.map(\.beatId), ["B001", "B003"])
        XCTAssertEqual(seconds(slots[0]), [0, 3.6])
        XCTAssertEqual(slots[0].covers, ["B002"])
        // Never into a name: then the one after takes it.
        let named = beatSlots(plan([person("B001", 0, 3, mention: 0.2), illustrative("B002", 3, 3.5), illustrative("B003", 3.5, 7)], rule: nil))
        XCTAssertEqual(named.map(\.beatId), ["B001", "B003"])
        XCTAssertEqual(seconds(named[1]), [3, 7])
        // The editor's pick stays as he set it.
        let picked = Placement.plan(beats: [illustrative("B001", 0, 3), illustrative("B002", 3, 3.6), illustrative("B003", 3.6, 7)],
                                    results: options([illustrative("B001", 0, 3), illustrative("B002", 3, 3.6), illustrative("B003", 3.6, 7)]),
                                    picks: ["B002": .clip(id: "B002-c1", sourceStart: nil)], voiceoverUs: 7 * s) { _, _, _ in ("", nil) }
        XCTAssertEqual(beatSlots(picked).map(\.beatId), ["B001", "B002", "B003"])
        // Across a whole paced plan, no found shot is under a second.
        let paced = beatSlots(plan([illustrative("B001", 0, 1.2), person("B002", 1.2, 2, mention: 1.3, group: "G1"), person("B003", 2, 3, mention: 2.1, group: "G1"),
                                    illustrative("B004", 3, 3.4), illustrative("B005", 3.4, 12)]))
        XCTAssertTrue(paced.filter { $0.clip != nil }.allSatisfy { $0.durationUs >= Placement.floorUs }, "\(paced.map(seconds))")
    }

    func testALaterMentionOfAPersonOffersTheFaceFoundForAnEarlierOne() {
        func franke(_ id: String, _ start: Double) -> Beat {
            var beat = person(id, start, start + 3, mention: start + 0.5)
            beat.subject?.personIds = ["bill-franke"]
            return beat
        }
        let beats = [franke("B001", 0), illustrative("B002", 3, 8), franke("B003", 8)]
        let results = ["B001": [option("B001", "franke-press", fit: "exact")], "B002": [option("B002", "plane")],
                       "B003": [option("B003", "some-suit", fit: "loose")]]
        let slots = beatSlots(plan(beats, results: results))
        XCTAssertEqual(slots.first { $0.beatId == "B003" }?.clip?.clipId, "franke-press")
        XCTAssertEqual(Placement.sharingPeople(beats: beats, results: results)["B001"]?.count, 1, "a beat with its own face keeps its own")
    }

    func testACreatorsClipIsNeverTheBestWhileACountedOneIsThere() {
        func from(_ clip: String, fit: String, tier: Int?, rank: Int) -> GJHuntResult {
            GJHuntResult(id: "r-\(clip)", beat_id: "B001", rank: rank, clip_id: clip, library_kind: "broll", title: clip, fit: fit,
                         meta: tier.map { GJResultMeta(publisher: "P", tier: $0) })
        }
        // At the same fit: not a creator's first, then FindGood's rank; who posted it doesn't rank it (2026-10-17: only
        // personal vlogs and spotters' clips are out, any other channel's real footage is as good).
        let same = [from("creator", fit: "exact", tier: 3, rank: 0), from("institution", fit: "exact", tier: 2, rank: 1),
                    from("untiered", fit: "exact", tier: nil, rank: 2), from("bbc", fit: "exact", tier: 1, rank: 3)]
        XCTAssertEqual(Placement.ranked(same).map(\.clip_id), ["institution", "untiered", "bbc", "creator"])
        // Fit still comes first, except that the best is never a creator's while a counted one is there.
        let mixed = [from("creator", fit: "exact", tier: 3, rank: 0), from("bbc", fit: "close", tier: 1, rank: 1), from("other", fit: "loose", tier: 1, rank: 2)]
        XCTAssertEqual(Placement.ranked(mixed).map(\.clip_id), ["bbc", "creator"])
        // Nothing counted: the creator's clip is the best there is, before a loose one.
        let alone = [from("loose", fit: "loose", tier: 1, rank: 0), from("creator", fit: "close", tier: 3, rank: 1)]
        XCTAssertEqual(Placement.ranked(alone).first?.clip_id, "creator")
        // The placement plays the same best.
        let beats = [person("B001", 0, 4, mention: 1)]
        let slots = beatSlots(plan(beats, results: ["B001": mixed]))
        XCTAssertEqual(slots.first?.clip?.clipId, "bbc")
        XCTAssertEqual(slots.first?.clip?.option, 0)
    }

    func testAMentionWithOnlyACreatorsFaceBorrowsACountedOne() {
        func franke(_ id: String, _ start: Double) -> Beat {
            var beat = person(id, start, start + 3, mention: start + 0.5)
            beat.subject?.personIds = ["bill-franke"]
            return beat
        }
        let beats = [franke("B001", 0), franke("B002", 4)]
        let creator = GJHuntResult(id: "r-vlog", beat_id: "B002", clip_id: "vlog", fit: "exact", meta: GJResultMeta(tier: 3))
        let shared = Placement.sharingPeople(beats: beats, results: ["B001": [option("B001", "franke-press")], "B002": [creator]])
        XCTAssertEqual(Placement.ranked(shared["B002"]!).map(\.clip_id), ["franke-press", "vlog"])
    }

    // MARK: Beats from an older prompt
}
