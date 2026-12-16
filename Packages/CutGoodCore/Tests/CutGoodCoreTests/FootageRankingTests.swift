import XCTest
@testable import CutGoodCore

final class FootageRankingTests: XCTestCase {
    func clip(_ id: String, title: String = "", description: String = "", tags: String = "", spoken: String = "",
              shots: [LibraryClip.Shot] = []) -> LibraryClip {
        var clip = LibraryClip(id: id, libraryName: "Fixtures", libraryKind: "broll", relativePath: "\(id).mov",
                               durationSeconds: 20, title: title, text: description + " " + tags, shots: shots)
        clip.searchContent = .init(description: description, tags: tags, spoken: spoken)
        return clip
    }
    func testASCIIAndUnicodeNormalizationAndLongPrefixesAgree() {
        let index = FootageSearch.Index([clip("a", title: "Scooter zebraglider ABC-123 café airplanes"),
                                         clip("b", title: "scotland unrelated"), clip("c", title: "SCOUT!"),
                                         clip("d", title: "Café 東京 airplanes")])
        XCTAssertEqual(FootageSearch.ranked(.init(query: "zebragli", partial: true), in: [index]).map(\.clip.id), ["a"])
        XCTAssertEqual(Set(FootageSearch.ranked(.init(query: "sco", partial: true), in: [index]).map(\.clip.id)), ["a", "b", "c"])
        XCTAssertEqual(Set(FootageSearch.ranked(.init(must: ["cafe", "airplanes"]), in: [index]).map(\.clip.id)), ["a", "d"])
        XCTAssertEqual(FootageSearch.ranked(.init(must: ["ABC 123"]), in: [index]).first?.clip.id, "a")
        XCTAssertEqual(FootageSearch.ranked(.init(must: ["東京"]), in: [index]).first?.clip.id, "d")
    }

    /// The byte walk for ASCII text gives exactly the character walk's words, and anything else still takes the character walk.
    func testLetterRunsMatchTheCharacterSplit() {
        let texts = ["", "   ", "Qantas A380 landing at SYD, 2019.", "take-off\r\nnext_line\tTAB", "a", "9", "--x--", "Ends with word",
                     "café 東京 a\u{301}b", "emoji 👩‍✈️ pilot", "Ⅻ roman ½ half", "x\u{0}y", "ünïcödé MIXED ascii 42"]
        for text in texts {
            XCTAssertEqual(letterRuns(text), text.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init), text)
        }
    }

    func testRequiredPartsAreANDWithinAndAcrossParts() {
        let clips = [clip("both", title: "Singapore Airlines", tags: "economy seats"),
                     clip("wrong-airline", title: "Qantas economy seats"), clip("wrong-class", title: "Singapore Airlines business class")]
        let hits = FootageSearch.ranked(.init(must: ["Singapore Airlines", "economy class seat"]), in: [.init(clips)])
        XCTAssertEqual(hits.map(\.clip.id), ["both"])
        XCTAssertEqual(Set(hits[0].matches.map(\.field)), ["title", "tags"])
        XCTAssertTrue(FootageSearch.ranked(.init(must: ["Singapore Airlines", "zeppelin"]), in: [.init(clips)]).isEmpty)
    }
    func testAirlineCodesAreAliasesButRelatedOperatorsAreNot() {
        let clips = [clip("sia", title: "SIA economy seats"), clip("sq", title: "SQ economy seats"),
                     clip("global", title: "Global Airlines A380"), clip("scoot", title: "Scoot economy seats")]
        XCTAssertEqual(Set(FootageSearch.ranked(.init(must: ["Singapore Airlines", "economy class"]), in: [.init(clips)]).map(\.clip.id)), ["sia", "sq"])
        XCTAssertEqual(FootageSearch.ranked(.init(must: ["SIA"]), in: [.init([clip("full", title: "Singapore Airlines")])]).first?.clip.id, "full")
    }
    func testQuotesRequireAdjacentWordsInOneFieldEvenInTypedText() {
        let clips = [clip("phrase", title: "Singapore Airlines premium economy seat"),
                     clip("scattered", title: "Singapore economy", tags: "Airlines premium seat"),
                     clip("gap", title: "Singapore budget Airlines premium economy")]
        XCTAssertEqual(FootageSearch.ranked(.init(query: "\"Singapore Airlines\" economy"), in: [.init(clips)]).map(\.clip.id), ["phrase"])
        XCTAssertEqual(FootageSearch.ranked(.init(must: ["\"premium economy\""]), in: [.init(clips)]).count, 2)
        XCTAssertTrue(FootageSearch.ranked(.init(must: ["\"economy premium\""]), in: [.init(clips)]).isEmpty)
    }
    func testTypingRanksInsidePartsWithoutDroppingOtherMatches() {
        let clips = [clip("seat", title: "Singapore Airlines seat"), clip("tail", title: "Singapore Airlines tail"), clip("wrong", title: "Qantas seat")]
        let hits = FootageSearch.ranked(.init(query: "sea", must: ["Singapore Airlines"], partial: true), in: [.init(clips)])
        XCTAssertEqual(hits.map(\.clip.id), ["seat", "tail"])
        XCTAssertTrue(FootageSearch.ranked(.init(must: ["Singapor"]), in: [.init([clip("word", title: "Singapore")])]).count == 1)
        XCTAssertTrue(FootageSearch.ranked(.init(must: ["Singa"]), in: [.init(clips)]).isEmpty)
    }
    func testNameInPictureBeatsSpeechAndCommonAircraft() {
        let clips = [clip("visual", title: "Singapore Airlines A380"),
                     clip("spoken", title: "Global Airlines A380", spoken: "Singapore Airlines"),
                     clip("shot", title: "Airport footage", shots: [.init(start: 4, end: 9, description: "SIA A380 landing", text: "SIA A380 landing")])]
            + (0..<100).map { clip("other\($0)", title: "A380 economy seat") }
        let hits = FootageSearch.ranked(.init(query: "Singapore Airlines A380"), in: [.init(clips)])
        XCTAssertEqual(hits.first?.clip.id, "visual")
        XCTAssertEqual(hits[1].clip.id, "shot")
        XCTAssertEqual(hits[1].shot?.start, 4)
        XCTAssertEqual(hits[2].clip.id, "spoken")
    }
    func testRareWordOutweighsCommonWordsAcrossLibraries() {
        let common = (0..<100).map { clip("c\($0)", title: "economy seats cabin meal") }
        let rare = clip("rare", title: "RwandAir")
        let hits = FootageSearch.ranked(.init(query: "RwandAir economy seats cabin meal"), in: [.init(common), .init([rare])])
        XCTAssertEqual(hits.first?.clip.id, "rare")
    }
    func testLearnedNamesAndPeopleRemainUnits() {
        let aliases = [ShotName(type: "person", name: "Alex Example", aliases: ["A Example"])]
        let clips = [clip("person", title: "A Example interview"), clip("scattered", title: "Alex meets an example")]
        XCTAssertEqual(FootageSearch.ranked(.init(must: ["Alex Example"]), in: [.init(clips, aliases: aliases)]).map(\.clip.id), ["person"])
    }
    func testNewPersonNamesInTitlesAreRankedAsUnitsRegardlessOfQueryCase() {
        let clips = [clip("name", title: "Interview with Alex Example"),
                     clip("split", title: "Alex gives an Example"), clip("speech", spoken: "Alex Example")]
        let hits = FootageSearch.ranked(.init(query: "alex example"), in: [.init(clips)])
        XCTAssertEqual(hits.first?.clip.id, "name")
        XCTAssertTrue(hits.first?.matches.contains { $0.matchedText == "Alex Example" } == true)
    }

    func testLegacyExpandedShotNamesDoNotSatisfyMust() {
        let shot = LibraryClip.Shot(start: 0, end: 5, description: "Global Airlines A380 taxis", text: "global airlines a380 singapore airlines qantas", id: "shot1")
        var clip = clip("global", title: "Global Airlines A380", shots: [shot])
        clip.searchContent = nil
        clip.text = "global airlines a380 " + shot.text
        XCTAssertTrue(FootageSearch.ranked(.init(must: ["Singapore Airlines"]), in: [.init([clip])]).isEmpty)
    }
    func testSidecarKeepsSpeechSeparateAndCacheRoundTripsWithoutVersionBump() throws {
        let library = FindGoodLibrary(root: URL(fileURLWithPath: "/fixture"), kind: "overlay", name: "Fixture")
        let data = Data(#"{"id":"spoken","library":{"relativePath":"interview.mov"},"classification":{"description":"An interview","tags":["CEO"]},"transcript":{"segments":[{"start":0,"end":4,"text":"Singapore Airlines economy class"}]}}"#.utf8)
        let parsed = try XCTUnwrap(LibraryClip(sidecar: data, library: library))
        let roundTrip = try JSONDecoder().decode(LibraryClip.self, from: JSONEncoder().encode(parsed))
        let hits = FootageSearch.ranked(.init(must: ["Singapore Airlines", "economy class"]), in: [.init([roundTrip])])
        XCTAssertEqual(hits.first?.matches.first?.field, "spoken words")
        XCTAssertEqual(LibraryIndexes.Saved.version, 4)
    }

    /// A walk that finds nothing new keeps the library's index and its prepared ranking; a changed sidecar makes a new one.
    func testAnUnchangedWalkKeepsThePreparedIndex() throws {
        let (root, library) = try FootageSearchTests.bigLibrary(20)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root); try? FileManager.default.removeItem(at: folder) }
        _ = LibraryIndexes(folder: folder).fresh(library)
        let relaunched = LibraryIndexes(folder: folder)
        let saved = try XCTUnwrap(relaunched.atHand(library))
        saved.prepareRanking()
        relaunched.touched(library)
        let walked = relaunched.fresh(library).index
        XCTAssertEqual(relaunched.counts(library).walks, 1)
        XCTAssertTrue(walked.ranking === saved.ranking, "the same index, ranking already prepared")
        let before = FootageSearch.ranked(.init(query: "Qantas"), in: [saved]).map(\.clip.id)
        try FootageSearchTests.sidecar(3, in: root, words: "a Qantas jet at the gate")
        relaunched.touched(library)
        let changed = relaunched.fresh(library).index
        XCTAssertFalse(changed.ranking === saved.ranking, "a changed sidecar makes a new index")
        XCTAssertEqual(FootageSearch.ranked(.init(query: "Qantas"), in: [changed]).map(\.clip.id).sorted(), (before + ["clip_3"]).sorted())
    }

    func testRejectedClipsAndFilterAreAppliedBeforeLimit() {
        var rejected = clip("reject", title: "Singapore Airlines")
        rejected.rejected = true
        let clips = [rejected, clip("ordinary", title: "Singapore Airlines"), clip("wanted", tags: "Singapore Airlines")]
        let hits = FootageSearch.ranked(.init(query: "Singapore Airlines"), in: [.init(clips)], limit: 1, including: { $0.id == "wanted" })
        XCTAssertEqual(hits.first?.clip.id, "wanted")
        XCTAssertTrue(FootageSearch.ranked(.init(query: "Singapore Airlines"), in: [.init(clips)], limit: 0).isEmpty)
    }

    func testFoldedLetterRunsMatchesFoldingAndLetterRuns() {
        let locale = Locale(identifier: "en_US_POSIX")
        let allASCII = String((0..<128).compactMap { UnicodeScalar($0).map(Character.init) })
        let samples = ["", "   ", allASCII, "Qantas A380-800 landing at SYD, 2019!", "take-off\r\nNEXT_LINE\tTab9",
                       "Café 東京 a\u{301}b", "emoji 👩‍✈️ Pilot", "Ünïcödé MIXED ascii 42"]
        for sample in samples {
            let expected = letterRuns(sample.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: locale))
            XCTAssertEqual(foldedLetterRuns(sample), expected, sample)
        }
    }

    /// Opt-in release probe (`CUTGOOD_R2_PROBE=1`): measures first Quick Find search time, index footprint,
    /// and contention when a `.utility` warmup races a `.userInitiated` search on real library caches.
    func testProbeQuickFindFirstSearchAndInversion() throws {
        guard ProcessInfo.processInfo.environment["CUTGOOD_R2_PROBE"] == "1" else {
            throw XCTSkip("CUTGOOD_R2_PROBE=1 runs the Quick Find release probe.")
        }
        func footprintMiB() -> Double {
            var info = task_vm_info_data_t()
            var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
            let kr = withUnsafeMutablePointer(to: &info) {
                $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                    task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
                }
            }
            return kr == KERN_SUCCESS ? Double(info.phys_footprint) / (1024 * 1024) : 0
        }
        struct Saved: Decodable {
            struct Sidecar: Decodable { var clip: LibraryClip? }
            var sidecars: [String: Sidecar]
        }
        let perfRoot = URL(fileURLWithPath: "/Volumes/MacMINI-Ext/cutgood-next-tools/overnight/data/perf")
        let brollData = try Data(contentsOf: perfRoot.appendingPathComponent("search-B-Roll.json"))
        let overlayData = try Data(contentsOf: perfRoot.appendingPathComponent("search-Overlay.json"))
        let brollClips = try JSONDecoder().decode(Saved.self, from: brollData).sidecars.values.compactMap(\.clip)
        let overlayClips = try JSONDecoder().decode(Saved.self, from: overlayData).sidecars.values.compactMap(\.clip)
        var load = [Double](repeating: 0, count: 3)
        getloadavg(&load, 3)

        var firstSearchMs: [Double] = []
        var keptIndex: FootageSearch.Index?
        var footprintDeltaMiB = 0.0
        for run in 0..<3 {
            let broll = FootageSearch.Index(brollClips, aliases: [])
            let overlay = FootageSearch.Index(overlayClips, aliases: [])
            let beforeMem = footprintMiB()
            let t0 = CFAbsoluteTimeGetCurrent()
            let hits = FootageSearch.ranked(.init(query: "Singapore Airlines A380", partial: true), in: [broll, overlay], limit: 120)
            let dt = (CFAbsoluteTimeGetCurrent() - t0) * 1000
            let afterMem = footprintMiB()
            XCTAssertFalse(hits.isEmpty)
            firstSearchMs.append(dt)
            if run == 2 { keptIndex = broll; footprintDeltaMiB = afterMem - beforeMem }
        }
        firstSearchMs.sort()

        let preparedOverlay = FootageSearch.Index(overlayClips, aliases: [])
        preparedOverlay.prepareRanking()
        let warmT0 = CFAbsoluteTimeGetCurrent()
        let warmHits = FootageSearch.ranked(.init(query: "Singapore Airlines A380", partial: true),
                                            in: [try XCTUnwrap(keptIndex), preparedOverlay], limit: 120)
        let warmMs = (CFAbsoluteTimeGetCurrent() - warmT0) * 1000
        XCTAssertFalse(warmHits.isEmpty)

        // Race a `.utility` background warmup against a `.userInitiated` first search 15 ms later.
        let raced = FootageSearch.Index(brollClips, aliases: [])
        let bgStarted = DispatchSemaphore(value: 0)
        let bgDone = DispatchSemaphore(value: 0)
        DispatchQueue.global(qos: .utility).async {
            bgStarted.signal()
            raced.prepareRanking()
            bgDone.signal()
        }
        bgStarted.wait()
        usleep(15_000)
        let fgDone = DispatchSemaphore(value: 0)
        var fgWaitMs = 0.0
        DispatchQueue.global(qos: .userInitiated).async {
            let t0 = CFAbsoluteTimeGetCurrent()
            let hits = FootageSearch.ranked(.init(query: "Qantas", partial: true), in: [raced], limit: 40)
            fgWaitMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000
            XCTAssertFalse(hits.isEmpty)
            fgDone.signal()
        }
        fgDone.wait()
        bgDone.wait()

        print(String(format: "R2_PROBE_QF clips=%d+%d load=%.2f first_ms=[%.1f,%.1f,%.1f] median_ms=%.1f warm_ms=%.1f race_fg_ms=%.1f index_delta_mib=%.1f",
                     brollClips.count, overlayClips.count, load[0],
                     firstSearchMs[0], firstSearchMs[1], firstSearchMs[2], firstSearchMs[1],
                     warmMs, fgWaitMs, footprintDeltaMiB))
    }
}
