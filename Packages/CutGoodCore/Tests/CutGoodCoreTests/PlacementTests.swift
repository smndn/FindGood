import XCTest
import AVFoundation
import CoreImage
@testable import CutGoodCore

private extension FourCharCode {
    static func text(_ code: FourCharCode) -> String {
        String([24, 16, 8, 0].map { Character(UnicodeScalar(UInt8((code >> $0) & 0xFF))) })
    }
}

final class PlacementTests: XCTestCase {
    /// "The two halves met in the middle." spoken at 0.5 s per word, from 1 s.
    static func words(_ text: String, from start: Double = 1, each: Double = 0.5, prefix: String = "w") -> [TranscriptWord] {
        text.split(separator: " ").enumerated().map { index, word in
            let s = Int64((start + Double(index) * each) * 1_000_000)
            return TranscriptWord(id: "\(prefix)\(index)", text: String(word), startUs: s, endUs: s + Int64(each * 900_000), sourceIndex: index)
        }
    }
    static func edit(_ ranges: [(Double, Double)]) -> EditDocument {
        EditDocument(ranges: ranges.map { SourceRange(assetId: "vo", sourceSha256: String(repeating: "a", count: 64), sourceDurationUs: 60_000_000,
                                                      startUs: Int64($0.0 * 1_000_000), endUs: Int64($0.1 * 1_000_000)) })
    }

    func testTheEditedTranscriptFollowsTheKeptRanges() {
        let words = Self.words("one two three four five six")   // 1.0, 1.5, 2.0, 2.5, 3.0, 3.5
        let edited = EditedTranscript.words(words, edit: Self.edit([(0.9, 1.9), (2.9, 4.0)]))
        XCTAssertEqual(edited.map(\.text), ["one", "two", "five", "six"])
        XCTAssertEqual(edited[2].startUs, 1_000_000 + 100_000, "five starts 0.1 s into the second kept range, after 1.0 s of the first")
    }

    func testReconcileKeepsSaidBeatsDropsCutOnesAndFindsOffScriptStretches() {
        let sheet = BeatSheet(beats: [
            Beat(id: "B001", line: 1, words: "In March 1932 Sydney opened a steel arch across its harbour.", see: "Opening day"),
            Beat(id: "B002", line: 2, words: "Tens of thousands of people walked across it on the first day.", see: "Crowds"),
            Beat(id: "B003", line: 3, words: "The two halves were built out from each shore at once.", see: "Half arches"),
        ], script: "")
        // Said: B001 nearly as written, B002 cut, an ad-lib, then B003.
        let said = "In March 1932 Sydney opened its steel arch across the harbour and honestly I still cannot believe how big that bridge looks up close The two halves were built out from each shore at once"
        let transcript = EditedTranscript.words(Self.words(said, from: 0), edit: Self.edit([(0, 60)]))
        let result = Reconcile.run(sheet, transcript: transcript)
        XCTAssertNotNil(result.beats[0].timing)
        XCTAssertEqual(result.beats[1].dropped, true)
        XCTAssertNil(result.beats[1].timing)
        XCTAssertEqual(result.beats[2].timing?.startUs, transcript[transcript.firstIndex { $0.text == "The" }!].startUs)
        XCTAssertEqual(result.offScript.count, 1)
        XCTAssertEqual(result.offScript[0].text, "and honestly I still cannot believe how big that bridge looks up close")
        XCTAssertGreaterThan(result.beats[0].timing!.matched, 0.8)
    }

    func result(_ beat: String, _ clip: String, fit: String, rank: Int = 0, kind: String = "overlay", start: Double = 10) -> GJHuntResult {
        GJHuntResult(id: "r-\(clip)", beat_id: beat, rank: rank, clip_id: clip, library_kind: kind, library_name: kind == "overlay" ? "Overlay SSD" : "FindGood",
                     relative_path: "Found/p/\(clip).mp4", title: clip, fit: fit, moments: [GJMoment(start: start, end: start + 6)], duration: 60)
    }

    /// Simon, 2026-10-06: "lean into our own footage first". Replaces overlay-before-B-roll at the same fit.
    func testYourOwnBrollRanksFirstThenTheFoundLibraryThenTheWebCreatorsLast() throws {
        func web(_ clip: String, fit: String, tier: Int? = 1, earlier: Bool = false, rank: Int = 0) -> GJHuntResult {
            GJHuntResult(id: "r-\(clip)", beat_id: "B001", rank: rank, clip_id: clip, library_kind: "overlay", title: clip, fit: fit,
                         meta: GJResultMeta(tier: tier, found_earlier: earlier ? true : nil))
        }
        let ownClose = result("B001", "own-close", fit: "close", kind: "broll")
        let ownExact = result("B001", "own-exact", fit: "exact", kind: "broll")
        let ownLoose = result("B001", "own-loose", fit: "loose", kind: "broll")
        let options = [web("web-exact", fit: "exact"), web("found-exact", fit: "exact", earlier: true), web("found-close", fit: "close", earlier: true),
                       web("creator-exact", fit: "exact", tier: 3), ownClose, ownExact, web("web-close", fit: "close")]
        XCTAssertEqual(Placement.ranked(options).map(\.clip_id),
                       ["own-exact", "own-close", "found-exact", "web-exact", "creator-exact", "found-close", "web-close"],
                       "your own wherever it fits, then fit; the found library before the web; a creator after the others at its fit")
        // A clearly worse own clip gives way: a loose one of your own after anything exact or close.
        XCTAssertEqual(Placement.ranked([ownLoose, web("web-close", fit: "close")]).map(\.clip_id), ["web-close"], "loose dropped beside a counted one")
        XCTAssertEqual(Placement.ranked([ownLoose, web("web-loose", fit: "loose")]).map(\.clip_id), ["own-loose", "web-loose"], "all loose: your own first")
        // Never a creator first while a counted option is there.
        XCTAssertEqual(Placement.ranked([web("creator-exact", fit: "exact", tier: 3), ownClose]).first?.clip_id, "own-close")
        // found_earlier reads leniently and is sent only when true.
        let meta = try JSONDecoder().decode(GJResultMeta.self, from: Data(#"{"tier":1,"found_earlier":true}"#.utf8))
        XCTAssertEqual(meta.found_earlier, true)
        XCTAssertNil(try JSONDecoder().decode(GJResultMeta.self, from: Data(#"{"found_earlier":"yes"}"#.utf8)).found_earlier)
        XCTAssertEqual([ownClose.sourceOrder, web("f", fit: "exact", earlier: true).sourceOrder, web("w", fit: "exact").sourceOrder], [0, 1, 2])
    }

    func testAMadeBeatKeepsItsAnimationUntilOneOfItsFootageOptionsIsPicked() {
        var made = Beat(id: "B001", line: 1, words: "a", see: "Map of the routes", want: .map); made.timing = BeatTiming(startUs: 0, endUs: 4_000_000, matched: 1)
        let results = ["B001": [result("B001", "own1", fit: "close", kind: "broll"), result("B001", "own2", fit: "exact", kind: "broll")]]
        func kind(_ picks: [String: OverlayPick], animated: Set<String> = ["B001"]) -> PlacementSlot.Kind? {
            Placement.plan(beats: [made], results: results, picks: picks, voiceoverUs: 4_000_000, animated: animated) { _, _, _ in ("", nil) }
                .first { $0.beatId == "B001" }?.kind
        }
        XCTAssertEqual(kind([:]), .made(.map), "its footage options don't replace the animation")
        XCTAssertEqual(kind([:], animated: []), .made(.map), "not even before the animation is made")
        guard case .footage(let clip)? = kind(["B001": .clip(id: "own1", sourceStart: nil)]) else { return XCTFail("a picked option plays") }
        XCTAssertEqual(clip.clipId, "own1")
        XCTAssertEqual(kind(["B001": .clip(id: "gone", sourceStart: nil)]), .made(.map), "a pick no longer among its options goes back to the animation")
    }

    func testAFiftyFiftyBeatPlaysItsAnimationOnceMadeAndItsBestFootageBefore() {
        var both = Beat(id: "B001", line: 1, words: "a", see: "The 747 cockpit", want: .animation)
        both.alsoFootage = true
        both.timing = BeatTiming(startUs: 0, endUs: 4_000_000, matched: 1)
        let results = ["B001": [result("B001", "close1", fit: "close"), result("B001", "exact1", fit: "exact")]]
        func kind(_ picks: [String: OverlayPick], animated: Set<String>) -> PlacementSlot.Kind? {
            Placement.plan(beats: [both], results: results, picks: picks, voiceoverUs: 4_000_000, animated: animated) { _, _, _ in ("", nil) }
                .first { $0.beatId == "B001" }?.kind
        }
        guard case .footage(let best)? = kind([:], animated: []) else { return XCTFail("the best footage plays until the animation is made") }
        XCTAssertEqual(best.clipId, "exact1")
        XCTAssertEqual(kind([:], animated: ["B001"]), .made(.animation), "its animation plays once made")
        guard case .footage(let picked)? = kind(["B001": .clip(id: "close1", sourceStart: nil)], animated: ["B001"]) else { return XCTFail("a pick wins") }
        XCTAssertEqual(picked.clipId, "close1")
        // No footage yet and no animation: its made placeholder.
        let none = Placement.plan(beats: [both], results: [:], picks: [:], voiceoverUs: 4_000_000) { _, _, _ in ("", nil) }
        XCTAssertEqual(none.first?.kind, .made(.animation))
    }

    func testLibrariesAndSidecarsAreReadWithoutFindGood() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("cg-lib-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root.appendingPathComponent(".findgood"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Found/p"), withIntermediateDirectories: true)
        try Data(#"{"schema":"findgood.library.v1","kind":"overlay","name":"Overlay SSD"}"#.utf8).write(to: root.appendingPathComponent(".findgood/library.json"))
        let sidecar = #"{"schema":"findgood.clip.v2","id":"fg1-abc","library":{"relativePath":"Found/p/a.mp4"},"media":{"durationSeconds":61.2},"classification":{"description":"Arch closing","tags":["bridge"],"facets":{"airports":["SYD"]},"shots":[{"start":11.5,"end":18.5,"description":"both halves","subjects":["arch"]}]},"origin":{"title":"Joining the two halves"}}"#
        try Data(sidecar.utf8).write(to: root.appendingPathComponent("Found/p/a.mp4.findgood.json"))
        let library = try XCTUnwrap(FindGoodLibrary.at(root))
        XCTAssertEqual(library.kind, "overlay")
        XCTAssertEqual(library.name, "Overlay SSD")
        let clips = library.clips()
        XCTAssertEqual(clips.map(\.id), ["fg1-abc"])
        XCTAssertEqual(clips[0].title, "Joining the two halves")
        XCTAssertTrue(clips[0].text.contains("syd"))
        XCTAssertEqual(clips[0].shots.first?.end, 18.5)
        XCTAssertEqual(FindGoodLibrary.attached(extra: [root], volumes: root.appendingPathComponent("none")).map(\.name), ["Overlay SSD"])
    }

    func testAddedLibraryParentSearchesWithinDepthAndDeduplicatesRoots() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("cg-lib-parent-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let nested = root.appendingPathComponent("Copies/B-roll")
        let tooDeep = root.appendingPathComponent("Older/Archive/Overlay")
        for library in [nested, tooDeep] {
            try FileManager.default.createDirectory(at: library.appendingPathComponent(".findgood"), withIntermediateDirectories: true)
        }
        let found = FindGoodLibrary.attached(extra: [root, nested], volumes: root.appendingPathComponent("none"), depth: 2)
        XCTAssertEqual(found.map(\.root), [nested.standardizedFileURL], "Search parent folders, stop at the depth limit, and list a root only once")
        XCTAssertEqual(FindGoodLibrary.attached(extra: [nested], volumes: root.appendingPathComponent("none"), depth: 0).map(\.root),
                       [nested.standardizedFileURL], "A library added directly is still found without descent")
    }

    /// A drive that was one B-roll library, later split into a B-roll and an Overlay folder, keeps the old
    /// `.findgood` at its top (Finder doesn't move hidden folders). The libraries in its folders are still
    /// found, each with its own clips at their own paths, and the old one keeps only its own (Simon's
    /// MacBook, 2026-10-10: Quick Find searched Overlay but never B-roll).
    func testLibrariesInsideAnOldLibraryAreFoundWithTheirOwnClips() throws {
        let volumes = FileManager.default.temporaryDirectory.appendingPathComponent("cg-lib-split-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: volumes); FindGoodLibrary.forgetCachedClips() }
        let drive = volumes.appendingPathComponent("FindGood")
        func library(_ folder: URL, _ info: String?, clip id: String, at path: String) throws {
            try FileManager.default.createDirectory(at: folder.appendingPathComponent(".findgood/catalog"), withIntermediateDirectories: true)
            if let info { try Data(info.utf8).write(to: folder.appendingPathComponent(".findgood/library.json")) }
            let file = folder.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data().write(to: file)
            try Data(#"{"id":"\#(id)","library":{"relativePath":"\#(path)"},"media":{"durationSeconds":8},"classification":{"description":"plane"}}"#.utf8)
                .write(to: URL(fileURLWithPath: file.path + ".findgood.json"))
        }
        try library(drive, nil, clip: "old", at: "MAY-26/old.mov")
        try library(drive.appendingPathComponent("B-roll"), #"{"kind":"broll","name":"B-roll"}"#, clip: "b", at: "JUN-26/BOM/b.mov")
        try library(drive.appendingPathComponent("Overlay"), #"{"kind":"overlay","name":"Overlay"}"#, clip: "o", at: "Found/qantas/o.mp4")
        // Below a library's own folders is its media: a library there isn't looked for.
        try FileManager.default.createDirectory(at: drive.appendingPathComponent("B-roll/JUN-26/Stray/.findgood"), withIntermediateDirectories: true)

        let found = FindGoodLibrary.attached(volumes: volumes)
        XCTAssertEqual(found.first?.name, "FindGood", "the old library at the top first")
        XCTAssertEqual(Set(found.map(\.name)), ["FindGood", "B-roll", "Overlay"])
        XCTAssertEqual(found.first { $0.name == "Overlay" }?.kind, "overlay")
        for library in found {
            let own = try XCTUnwrap(["FindGood": "old", "B-roll": "b", "Overlay": "o"][library.name])
            XCTAssertEqual(library.readClips().map(\.id), [own], library.name)
            XCTAssertEqual(library.clips().map(\.id), [own], "\(library.name), through the kept index")
            for clip in library.clips() {
                XCTAssertTrue(FileManager.default.fileExists(atPath: library.url(of: clip.relativePath).path), "\(clip.id) at its own library's path")
            }
        }
    }

    /// Of two libraries with one name and kind (an old library at the top of a drive above a newer one,
    /// both called what FindGood called them), a clip plays from the one holding its file.
    func testOfTwoLibrariesWithOneNameAClipPlaysFromTheOneWithItsFile() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("cg-lib-same-name-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let old = FindGoodLibrary(root: root, kind: "broll", name: "FindGood")
        let new = FindGoodLibrary(root: root.appendingPathComponent("B-roll"), kind: "broll", name: "FindGood")
        try FileManager.default.createDirectory(at: new.url(of: "JUN-26"), withIntermediateDirectories: true)
        try Data().write(to: new.url(of: "JUN-26/b.mov"))
        let placed = PlacedClip(clipId: "b", libraryName: "FindGood", libraryKind: "broll", relativePath: "JUN-26/b.mov", title: "b", isStill: false,
                                sourceStart: 0, sourceDuration: 8, fit: nil)
        XCTAssertEqual(OverlayPlayback.resolver(libraries: [old, new])(placed), new.url(of: "JUN-26/b.mov"))
        XCTAssertEqual(OverlayPlayback.resolver(libraries: [old])(placed), old.url(of: "JUN-26/b.mov"), "one of its name: there, even with its drive away")
        var other = placed; other.libraryName = "Elsewhere"
        XCTAssertEqual(OverlayPlayback.resolver(libraries: [old, new])(other), new.url(of: "JUN-26/b.mov"), "no library of its name: one of its kind with the file")
    }

    func testClipCacheRefreshesWhenFindGoodUpdatesItsNestedCatalog() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("cg-lib-cache-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root); FindGoodLibrary.forgetCachedClips() }
        let workspace = root.appendingPathComponent(".findgood"), catalog = workspace.appendingPathComponent("catalog")
        try FileManager.default.createDirectory(at: catalog, withIntermediateDirectories: true)
        let sidecar = root.appendingPathComponent("a.mp4.findgood.json")
        let record = catalog.appendingPathComponent("a.json")
        let first = Data(#"{"id":"a","library":{"relativePath":"a.mp4"},"classification":{"description":"Before"}}"#.utf8)
        try first.write(to: record, options: .atomic)
        try first.write(to: sidecar, options: .atomic)
        let workspaceDate = Date(timeIntervalSince1970: 1_000), firstCatalogDate = Date(timeIntervalSince1970: 2_000)
        try FileManager.default.setAttributes([.modificationDate: workspaceDate], ofItemAtPath: workspace.path)
        try FileManager.default.setAttributes([.modificationDate: firstCatalogDate], ofItemAtPath: catalog.path)
        let library = try XCTUnwrap(FindGoodLibrary.at(root))
        XCTAssertEqual(library.clips().first?.text, "before")

        // FindGood atomically replaces a catalog record and its exported sidecar. Only
        // the nested catalog's directory stamp changes; the workspace itself stays put.
        let updated = Data(#"{"id":"a","library":{"relativePath":"a.mp4"},"classification":{"description":"After"}}"#.utf8)
        try updated.write(to: record, options: .atomic)
        try updated.write(to: sidecar, options: .atomic)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 3_000)], ofItemAtPath: catalog.path)
        XCTAssertEqual(try workspace.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate, workspaceDate)
        XCTAssertEqual(library.clips().first?.text, "after", "Updated FindGood descriptions must replace cached search results")
    }

    /// Found footage, a still, a map placeholder and an offline gap over a voiceover cut in two, at 25 fps.
    static func harbour(made: (PlacementSlot) -> PlacementFCPXML.MadeMedia? = { _ in nil }, exists: (URL) -> Bool = { _ in true }) -> PlacementFCPXML.Document {
        let vo = PlacementFCPXML.Voiceover(url: URL(fileURLWithPath: "/tmp/vo take/Recording.wav"), name: "Cold Open · 3:14 pm",
                                           ranges: Self.edit([(1, 5), (8, 12)]).ranges, sampleRate: 48_000, channels: 1, durationUs: 60_000_000)
        let placed = PlacedClip(clipId: "c1", libraryName: "Overlay SSD", libraryKind: "overlay", relativePath: "Found/p/a & b.mp4", title: "Arch <closing>",
                                isStill: false, sourceStart: 11.5, sourceDuration: 61.2, fit: "exact")
        let still = PlacedClip(clipId: "s1", libraryName: "Overlay SSD", libraryKind: "overlay", relativePath: "Found/p/photo.jpg", title: "Photo",
                               isStill: true, sourceStart: 0, sourceDuration: 0, fit: "close")
        let slots = [
            PlacementSlot(id: "B001", beatId: "B001", startUs: 0, endUs: 3_000_000, kind: .footage(placed), label: "Arch closing"),
            PlacementSlot(id: "B002", beatId: "B002", startUs: 3_000_000, endUs: 4_000_000, kind: .made(.map), label: "Route map"),
            PlacementSlot(id: "B003", beatId: "B003", startUs: 5_000_000, endUs: 7_000_000, kind: .footage(still), label: "Photo"),
            PlacementSlot(id: "gap-1", beatId: nil, startUs: 7_000_000, endUs: 8_000_000,
                          kind: .gap(PlacedClip(clipId: "x", libraryName: "Missing", libraryKind: "broll", relativePath: "gone.mov", title: "Gone", isStill: false, sourceStart: 0, sourceDuration: 10, fit: nil)), label: "gap"),
        ]
        return PlacementFCPXML.render(projectName: "Harbour · Cold Open", eventName: "CutGood", rate: RationalRate(num: 25, den: 1), voiceover: vo, slots: slots,
                                      resolve: { $0.clipId == "x" ? nil : URL(fileURLWithPath: "/Volumes/Overlay SSD/\($0.relativePath!)") },
                                      probe: { url in url.pathExtension == "jpg"
                                          ? .init(width: 1600, height: 1200, rate: nil, durationSeconds: 0, hasAudio: false, isStill: true)
                                          : .init(width: 1920, height: 1080, rate: RationalRate(num: 30000, den: 1001), durationSeconds: 61.2, hasAudio: true, isStill: false) },
                                      made: made, exists: exists)
    }

    func testFinalCutDocumentAnchorsClipsToTheVoiceoverPieceUnderThem() throws {
        let doc = Self.harbour()
        XCTAssertEqual(doc.offline.map(\.clipId), ["x"])
        let xml = doc.xml
        // Two voiceover pieces: 4 s from 1 s, then 4 s from 8 s at 4 s on the timeline (25 fps).
        XCTAssertTrue(xml.contains(#"<asset-clip ref="a1" name="Cold Open · 3:14 pm" offset="0s" start="25/25s" duration="100/25s""#), xml)
        XCTAssertTrue(xml.contains(#"offset="100/25s" start="200/25s" duration="100/25s""#))
        // B001 at 0 s over the first piece: anchored at its start (1 s), trimmed from 11.5 s, lane 1.
        XCTAssertTrue(xml.contains(#"<asset-clip ref="a2" lane="1" offset="25/25s" name="B001 · Arch &lt;closing&gt;" start="287/25s" duration="75/25s" format="r2""#), xml)
        // B003 at 5 s is in the second piece (timeline 4 s = source 8 s): anchored at 9 s.
        XCTAssertTrue(xml.contains(#"<video ref="a3" lane="1" offset="225/25s" name="B003 · Photo" start="0s" duration="50/25s">"#), xml)
        // A still plays as a slow push-in: Final Cut's Ken Burns, from the whole picture to 8% in, keeping its 4:3 shape.
        XCTAssertTrue(xml.contains(#"<pan-rect left="5.33" top="4.00" right="5.33" bottom="4.00"/>"#), xml)
        XCTAssertTrue(xml.contains(#"<title ref="e1" lane="2" offset="100/25s" name="Map: Route map""#))
        XCTAssertTrue(xml.contains("file:///Volumes/Overlay%20SSD/Found/p/a%20&amp;%20b.mp4"))
        XCTAssertTrue(xml.contains(#"<marker start="25/25s" duration="1/25s" value="B001 · exact option 1/1" note="Arch closing"/>"#))
        XCTAssertTrue(xml.contains(#"format="r3""#) && xml.contains("FFVideoFormatRateUndefined"), "a still has its own undefined-rate format")
        // Well-formed XML.
        XCTAssertNoThrow(try XMLDocument(xmlString: xml))
    }

    /// Left to itself the sequence is 30 frames a second, as the cameras shoot.
    func testFinalCutDocumentIsThirtyFramesASecondByDefault() {
        let vo = PlacementFCPXML.Voiceover(url: URL(fileURLWithPath: "/tmp/vo.wav"), name: "Voiceover", ranges: [SourceRange(id: "r", assetId: "a", sourceSha256: String(repeating: "a", count: 64), sourceDurationUs: 2_000_000, startUs: 0, endUs: 2_000_000)],
                                           sampleRate: 48_000, channels: 1, durationUs: 2_000_000)
        let xml = PlacementFCPXML.render(projectName: "P", eventName: "E", voiceover: vo, slots: [], resolve: { _ in nil }, probe: { _ in nil }).xml
        XCTAssertTrue(xml.contains(#"frameDuration="1/30s""#), xml)
        XCTAssertTrue(xml.contains(#"duration="60/30s""#), xml)
    }

    // MARK: Photos (the photo round, 2026-10-09)

    // MARK: Made beats as clips

    /// With no file for a made beat, the export is today's, byte for byte.
    func testWithoutMadeFilesTheExportIsUnchanged() {
        XCTAssertEqual(Self.harbour().xml, Self.harbourGolden + "\n")
        // A resolver that finds nothing, or a file that isn't there, changes nothing either.
        let gone = PlacementFCPXML.MadeMedia(url: URL(fileURLWithPath: "/gone/video.mp4"), width: 1920, height: 1080, rate: RationalRate(num: 30, den: 1),
                                             frames: 30, hasAlpha: true, format: "hevc-alpha")
        let missing = Self.harbour(made: { _ in gone }, exists: { _ in false })
        XCTAssertEqual(missing.xml, Self.harbourGolden + "\n")
        XCTAssertEqual(missing.missingMade.map(\.id), ["B002"])
        XCTAssertEqual(missing.placeholders.map(\.id), ["B002"])
        XCTAssertEqual(missing.made, [])
        XCTAssertEqual(missing.offline.map(\.clipId), ["x"], "offline found clips are listed as before")
    }

    static func voiceover(seconds: Int64) -> PlacementFCPXML.Voiceover {
        PlacementFCPXML.Voiceover(url: URL(fileURLWithPath: "/tmp/vo.wav"), name: "Voiceover",
                                  ranges: [SourceRange(id: "r", assetId: "a", sourceSha256: String(repeating: "a", count: 64), sourceDurationUs: seconds * 1_000_000,
                                                       startUs: 0, endUs: seconds * 1_000_000)],
                                  sampleRate: 48_000, channels: 1, durationUs: seconds * 1_000_000)
    }

    static func made(_ id: String, _ from: Double, _ to: Double, _ want: Beat.Want = .animation, label: String) -> PlacementSlot {
        PlacementSlot(id: id, beatId: id, startUs: Int64(from * 1_000_000), endUs: Int64(to * 1_000_000), kind: .made(want), label: label)
    }

    /// At 30 fps: an 11 s animation on an 11 s beat, a 6 s beat (trimmed), a 14 s beat (short), and a
    /// map whose file has gone (placeholder). One file used twice is one asset.
    func testAMadeBeatWithAFileIsAClipOverTheVoiceover() throws {
        let passengers = PlacementFCPXML.MadeMedia(url: URL(fileURLWithPath: "/Users/me/Animations/anim-1/v2/video.mp4"), width: 1920, height: 1080,
                                                   rate: RationalRate(num: 30, den: 1), frames: 330, hasAlpha: true, format: "hevc-alpha", name: "Passengers v2")
        let seats = PlacementFCPXML.MadeMedia(url: URL(fileURLWithPath: "/Users/me/Animations/anim & 2/v1/video.mov"), width: 1920, height: 1080,
                                              rate: RationalRate(num: 30, den: 1), frames: 330, hasAlpha: true, format: "prores-4444", name: "Seats & fares v1")
        let route = PlacementFCPXML.MadeMedia(url: URL(fileURLWithPath: "/gone/route.mp4"), width: 1920, height: 1080,
                                              rate: RationalRate(num: 30, den: 1), frames: 90, hasAlpha: false, format: "h264")
        let slots = [Self.made("B001", 1, 12, label: "Passengers by year"), Self.made("B002", 12, 18, .graphic, label: "Seats & fares <2026>"),
                     Self.made("B003", 20, 34, label: "Passengers again"), Self.made("B004", 35, 38, .map, label: "Route")]
        let files = ["B001": passengers, "B002": seats, "B003": passengers, "B004": route]
        let doc = PlacementFCPXML.render(projectName: "P", eventName: "E", voiceover: Self.voiceover(seconds: 40), slots: slots,
                                         resolve: { _ in nil }, probe: { _ in nil }, made: { files[$0.id] }, exists: { $0.path != "/gone/route.mp4" })
        let xml = doc.xml
        XCTAssertEqual(doc.made.map(\.id), ["B001", "B002", "B003"])
        XCTAssertEqual(doc.placeholders.map(\.id), ["B004"])
        XCTAssertEqual(doc.missingMade.map(\.id), ["B004"])
        // Assets: picture only, one video source, the sequence's own format (same size and rate), each file once.
        XCTAssertTrue(xml.contains(#"<asset id="a2" name="Passengers v2" start="0s" duration="330/30s" hasVideo="1" format="r1" hasAudio="0" videoSources="1">"#), xml)
        XCTAssertTrue(xml.contains(#"<media-rep kind="original-media" src="file:///Users/me/Animations/anim-1/v2/video.mp4"/>"#))
        XCTAssertTrue(xml.contains(#"<asset id="a3" name="Seats &amp; fares v1" "#))
        XCTAssertTrue(xml.contains("file:///Users/me/Animations/anim%20&amp;%202/v1/video.mov"))
        XCTAssertFalse(xml.contains(#"id="a4""#), "one asset per file")
        XCTAssertEqual(xml.components(separatedBy: "<format ").count - 1, 1)
        // B001: 11 s on an 11 s beat, on lane 2 where the placeholders go, no marker on it.
        XCTAssertTrue(xml.contains(#"<asset-clip ref="a2" lane="2" offset="30/30s" name="B001 · Passengers by year" start="0s" duration="330/30s" format="r1" tcFormat="NDF"/>"#), xml)
        // B002: 11 s on a 6 s beat: trimmed at the end, and a marker says by how much.
        XCTAssertTrue(xml.contains(#"<asset-clip ref="a3" lane="2" offset="360/30s" name="B002 · Seats &amp; fares &lt;2026&gt;" start="0s" duration="180/30s" format="r1" tcFormat="NDF">"#), xml)
        XCTAssertTrue(xml.contains(#"<marker start="179/30s" duration="1/30s" value="B002 · animation trimmed" note="The animation is 5.0 s longer than the beat, so its last 5.0 s are cut off."/>"#), xml)
        // B003: 11 s on a 14 s beat: plays once and ends; nothing stretched or looped.
        XCTAssertTrue(xml.contains(#"<asset-clip ref="a2" lane="2" offset="600/30s" name="B003 · Passengers again" start="0s" duration="330/30s" format="r1" tcFormat="NDF">"#), xml)
        XCTAssertTrue(xml.contains(#"<marker start="329/30s" duration="1/30s" value="B003 · animation short" note="The animation is 3.0 s shorter than the beat: it ends 3.0 s early and nothing holds after it."/>"#), xml)
        // B004: its file has gone, so today's placeholder, and the Basic Title it needs.
        XCTAssertTrue(xml.contains(#"<title ref="e1" lane="2" offset="1050/30s" name="Map: Route""#), xml)
        XCTAssertTrue(xml.contains(#"<effect id="e1" name="Basic Title""#))
        // Each beat is still a marker on the voiceover.
        XCTAssertTrue(xml.contains(#"<marker start="30/30s" duration="1/30s" value="B001 · animation" note="Passengers by year"/>"#))
        XCTAssertNoThrow(try XMLDocument(xmlString: xml))
    }

    /// Only made clips: no Basic Title effect is declared.
    func testNoPlaceholdersNoTitleEffect() {
        let file = PlacementFCPXML.MadeMedia(url: URL(fileURLWithPath: "/a/video.mp4"), width: 1920, height: 1080, rate: RationalRate(num: 30, den: 1),
                                             frames: 60, hasAlpha: false, format: "h264")
        let doc = PlacementFCPXML.render(projectName: "P", eventName: "E", voiceover: Self.voiceover(seconds: 5), slots: [Self.made("B001", 1, 3, label: "L")],
                                         resolve: { _ in nil }, probe: { _ in nil }, made: { _ in file }, exists: { _ in true })
        XCTAssertFalse(doc.xml.contains("<effect"))
        XCTAssertFalse(doc.xml.contains("<title"))
        XCTAssertTrue(doc.xml.contains(#"<asset-clip ref="a2" lane="2" offset="30/30s" name="B001 · L" start="0s" duration="60/30s" format="r1" tcFormat="NDF"/>"#), doc.xml)
    }

    /// A 30 fps animation in a 25 fps sequence, and a 25 fps one in a 30 fps sequence: each file gets
    /// its own format, as a found clip at another rate does, and its length is on the sequence's grid.
    func testAMadeClipAtAnotherRateGetsItsOwnFormat() throws {
        let at30 = PlacementFCPXML.MadeMedia(url: URL(fileURLWithPath: "/a/v30.mp4"), width: 1920, height: 1080, rate: RationalRate(num: 30, den: 1),
                                             frames: 330, hasAlpha: true, format: "hevc-alpha")
        let at25 = PlacementFCPXML.MadeMedia(url: URL(fileURLWithPath: "/a/v25.mov"), width: 3840, height: 2160, rate: RationalRate(num: 25, den: 1),
                                             frames: 250, hasAlpha: true, format: "prores-4444")
        let slots = [Self.made("B001", 1, 12, label: "Eleven seconds"), Self.made("B002", 13, 23, label: "Ten seconds")]
        let files = ["B001": at30, "B002": at25]
        let in25 = PlacementFCPXML.render(projectName: "P", eventName: "E", rate: RationalRate(num: 25, den: 1), voiceover: Self.voiceover(seconds: 30), slots: slots,
                                          resolve: { _ in nil }, probe: { _ in nil }, made: { files[$0.id] }, exists: { _ in true }).xml
        XCTAssertTrue(in25.contains(#"<format id="r1" name="FFVideoFormat1080p25" frameDuration="1/25s" width="1920" height="1080"/>"#), in25)
        XCTAssertTrue(in25.contains(#"<format id="r2" name="FFVideoFormat1080p30" frameDuration="1/30s" width="1920" height="1080"/>"#), in25)
        XCTAssertTrue(in25.contains(#"<format id="r3" name="FFVideoFormat3840x2160p25" frameDuration="1/25s" width="3840" height="2160"/>"#), in25)
        XCTAssertTrue(in25.contains(#"<asset id="a2" name="Eleven seconds" start="0s" duration="275/25s" hasVideo="1" format="r2" hasAudio="0" videoSources="1">"#), in25)
        // 330 frames at 30 is 275 at 25: exactly the beat, so no marker.
        XCTAssertTrue(in25.contains(#"<asset-clip ref="a2" lane="2" offset="25/25s" name="B001 · Eleven seconds" start="0s" duration="275/25s" format="r2" tcFormat="NDF"/>"#), in25)
        XCTAssertTrue(in25.contains(#"<asset-clip ref="a3" lane="2" offset="325/25s" name="B002 · Ten seconds" start="0s" duration="250/25s" format="r3" tcFormat="NDF"/>"#), in25)

        let in30 = PlacementFCPXML.render(projectName: "P", eventName: "E", voiceover: Self.voiceover(seconds: 30), slots: slots,
                                          resolve: { _ in nil }, probe: { _ in nil }, made: { files[$0.id] }, exists: { _ in true }).xml
        // The 30 fps file shares the sequence's format; 250 frames at 25 is 300 at 30.
        XCTAssertTrue(in30.contains(#"<asset-clip ref="a2" lane="2" offset="30/30s" name="B001 · Eleven seconds" start="0s" duration="330/30s" format="r1" tcFormat="NDF"/>"#), in30)
        XCTAssertTrue(in30.contains(#"<asset id="a3" name="Ten seconds" start="0s" duration="300/30s" hasVideo="1" format="r2" hasAudio="0" videoSources="1">"#), in30)
        XCTAssertTrue(in30.contains(#"<asset-clip ref="a3" lane="2" offset="390/30s" name="B002 · Ten seconds" start="0s" duration="300/30s" format="r2" tcFormat="NDF"/>"#), in30)
        XCTAssertNoThrow(try XMLDocument(xmlString: in25))
        XCTAssertNoThrow(try XMLDocument(xmlString: in30))
    }

    /// A made beat that begins in the second piece of a cut voiceover is anchored to that piece, in its
    /// source time, as found clips are; a difference under a second is said in frames.
    func testAMadeClipIsAnchoredToThePieceUnderIt() {
        let file = PlacementFCPXML.MadeMedia(url: URL(fileURLWithPath: "/a/video.mp4"), width: 1920, height: 1080, rate: RationalRate(num: 30, den: 1),
                                             frames: 55, hasAlpha: false, format: "h264")
        let slots = [Self.made("B002", 5, 7, label: "Late")]
        let vo = PlacementFCPXML.Voiceover(url: URL(fileURLWithPath: "/tmp/vo.wav"), name: "VO", ranges: Self.edit([(1, 5), (8, 12)]).ranges,
                                           sampleRate: 48_000, channels: 1, durationUs: 60_000_000)
        let doc = PlacementFCPXML.render(projectName: "P", eventName: "E", voiceover: vo, slots: slots, resolve: { _ in nil }, probe: { _ in nil },
                                         made: { _ in file }, exists: { _ in true })
        // Timeline 5 s is 1 s into the second piece, which starts at source 8 s: anchored at 9 s.
        XCTAssertTrue(doc.xml.contains(#"<asset-clip ref="a2" lane="2" offset="270/30s" name="B002 · Late" start="0s" duration="55/30s" format="r1" tcFormat="NDF">"#), doc.xml)
        XCTAssertTrue(doc.xml.contains(#"note="The animation is 5 frames shorter than the beat: it ends 5 frames early and nothing holds after it.""#), doc.xml)
    }

    // MARK: The file format check (Phase 6 WP8)

    /// Whether AVFoundation, which Final Cut reads media with, sees the alpha in an animation's file.
    /// Set `CUTGOOD_ANIMATION_FILES` to `opaque.mp4,transparent.mp4,transparent.mov,…`: a file whose
    /// name has `h264` or `opaque` in it must have no alpha; any other must have alpha, and a frame of
    /// it decoded must have really transparent pixels. Not an import into Final Cut.
    func testAnimationFilesDecodeWithTheirAlpha() async throws {
        guard let list = ProcessInfo.processInfo.environment["CUTGOOD_ANIMATION_FILES"], !list.isEmpty else {
            throw XCTSkip("Set CUTGOOD_ANIMATION_FILES to the animation files to check, separated by commas.")
        }
        for path in list.split(separator: ",").map(String.init) {
            let url = URL(fileURLWithPath: path), opaque = path.contains("h264") || path.contains("opaque")
            let asset = AVURLAsset(url: url)
            let track = try await asset.loadTracks(withMediaType: .video).first
            guard let track else { XCTFail("\(path): no video track"); continue }
            let descriptions = try await track.load(.formatDescriptions)
            let flagged = descriptions.contains { (CMFormatDescriptionGetExtension($0, extensionKey: kCMFormatDescriptionExtension_ContainsAlphaChannel) as? Bool) == true }
            let depth = descriptions.compactMap { CMFormatDescriptionGetExtension($0, extensionKey: kCMFormatDescriptionExtension_Depth) as? Int }.first
            let characteristic = try await track.load(.mediaCharacteristics).contains(.containsAlphaChannel)
            let codec = descriptions.first.map { FourCharCode.text(CMFormatDescriptionGetMediaSubType($0)) } ?? "?"
            // The last frame, decoded to BGRA with its alpha.
            let reader = try AVAssetReader(asset: asset)
            let duration = try await asset.load(.duration)
            reader.timeRange = CMTimeRange(start: CMTimeSubtract(duration, CMTime(value: 1, timescale: 2)), duration: CMTime(value: 1, timescale: 2))
            let output = AVAssetReaderTrackOutput(track: track, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
            reader.add(output)
            XCTAssertTrue(reader.startReading(), "\(path): \(reader.error?.localizedDescription ?? "")")
            var last: CVPixelBuffer?
            while let sample = output.copyNextSampleBuffer() { if let buffer = CMSampleBufferGetImageBuffer(sample) { last = buffer } }
            guard let frame = last else { XCTFail("\(path): no frame decoded"); continue }
            CVPixelBufferLockBaseAddress(frame, .readOnly)
            let width = CVPixelBufferGetWidth(frame), height = CVPixelBufferGetHeight(frame), row = CVPixelBufferGetBytesPerRow(frame)
            let bytes = CVPixelBufferGetBaseAddress(frame)!.assumingMemoryBound(to: UInt8.self)
            var clear = 0, solid = 0
            for y in 0..<height { for x in 0..<width { switch bytes[y * row + x * 4 + 3] { case 0: clear += 1; case 255: solid += 1; default: break } } }
            CVPixelBufferUnlockBaseAddress(frame, .readOnly)
            let summary = "\(url.lastPathComponent) \(codec): containsAlphaChannel extension \(flagged), depth \(depth.map(String.init) ?? "none"), "
                + "track characteristic \(characteristic), last frame \(width)×\(height) \(clear) clear and \(solid) solid pixels of \(width * height)"
            print("ALPHA CHECK: \(summary)")
            if opaque {
                XCTAssertFalse(characteristic, summary)
                XCTAssertEqual(clear, 0, summary)
            } else {
                XCTAssertTrue(characteristic, summary)
                XCTAssertGreaterThan(clear, width * height / 10, summary)
                XCTAssertGreaterThan(solid, 0, summary)
            }
        }
    }

    /// Writes the files for trying the made clips in Final Cut by hand: one FCPXML per animation file,
    /// each over a voiceover with a picture under it, in `CUTGOOD_WP8_DIR`. That folder must hold
    /// `voiceover.wav` (40 s), `under.mp4` (a 40 s picture to see the transparency against) and
    /// `results/<format>/` from `animate render --result`, each with its `animation.json`.
    func testWriteTheFinalCutTrial() throws {
        guard let path = ProcessInfo.processInfo.environment["CUTGOOD_WP8_DIR"], !path.isEmpty else {
            throw XCTSkip("Set CUTGOOD_WP8_DIR to write the Final Cut trial.")
        }
        let folder = URL(fileURLWithPath: path, isDirectory: true)
        let vo = PlacementFCPXML.Voiceover(url: folder.appendingPathComponent("voiceover.wav"), name: "Voiceover",
                                           ranges: [SourceRange(id: "r", assetId: "vo", sourceSha256: String(repeating: "a", count: 64), sourceDurationUs: 40_000_000,
                                                                startUs: 0, endUs: 40_000_000)],
                                           sampleRate: 48_000, channels: 1, durationUs: 40_000_000)
        // Colour bars under each animation (lane 1), so transparency shows; the animation on lane 2.
        func under(_ id: String, _ from: Double, _ to: Double) -> PlacementSlot {
            PlacementSlot(id: id, beatId: nil, startUs: Int64(from * 1_000_000), endUs: Int64(to * 1_000_000),
                          kind: .gap(PlacedClip(clipId: id, libraryName: nil, libraryKind: "broll", relativePath: "under.mp4", title: "Under \(id)",
                                                isStill: false, sourceStart: from, sourceDuration: 40, fit: nil)), label: "under")
        }
        let slots = [under("u1", 1, 12), Self.made("B001", 1, 12, label: "Exactly as long"),
                     under("u2", 13, 19), Self.made("B002", 13, 19, label: "Longer than the beat"),
                     under("u3", 20, 34), Self.made("B003", 20, 34, label: "Shorter than the beat")]
        for format in ["h264", "hevc-alpha", "prores-4444"] {
            let result = folder.appendingPathComponent("results/\(format)", isDirectory: true)
            let video = try JSONDecoder().decode(AnimationResult.self, from: Data(contentsOf: result.appendingPathComponent("animation.json"))).video!
            let file = PlacementFCPXML.MadeMedia(url: result.appendingPathComponent(video.file), width: video.width, height: video.height,
                                                 rate: RationalRate(num: Int64(video.fps), den: 1), frames: Int64(video.frames), hasAlpha: video.alpha,
                                                 format: video.format.rawValue, name: "Japan passengers (\(format))")
            let doc = PlacementFCPXML.render(projectName: "WP8 \(format)", eventName: "CutGood WP8 \(format)", voiceover: vo, slots: slots,
                                             resolve: { folder.appendingPathComponent($0.relativePath!) },
                                             probe: { _ in .init(width: 1920, height: 1080, rate: RationalRate(num: 30, den: 1), durationSeconds: 40, hasAudio: false, isStill: false) },
                                             made: { _ in file })
            XCTAssertEqual(doc.made.count, 3, format)
            try doc.xml.write(to: folder.appendingPathComponent("wp8-\(format).fcpxml"), atomically: true, encoding: .utf8)
        }
    }

    static let harbourGolden = #"""
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE fcpxml>
        <fcpxml version="1.11">
          <resources>
            <format id="r1" name="FFVideoFormat1080p25" frameDuration="1/25s" width="1920" height="1080"/>
            <format id="r2" name="FFVideoFormat1080p2997" frameDuration="1001/30000s" width="1920" height="1080"/>
            <format id="r3" name="FFVideoFormatRateUndefined" width="1600" height="1200"/>
            <effect id="e1" name="Basic Title" uid=".../Titles.localized/Bumper:Opener.localized/Basic Title.localized/Basic Title.moti"/>
            <asset id="a1" name="Cold Open · 3:14 pm" start="0s" duration="1500/25s" hasVideo="0" hasAudio="1" audioSources="1" audioChannels="1" audioRate="48000">
              <media-rep kind="original-media" src="file:///tmp/vo%20take/Recording.wav"/>
            </asset>
            <asset id="a2" name="Arch &lt;closing&gt;" start="0s" duration="1530/25s" hasVideo="1" hasAudio="1" format="r2" audioSources="1" audioChannels="2" audioRate="48000">
              <media-rep kind="original-media" src="file:///Volumes/Overlay%20SSD/Found/p/a%20&amp;%20b.mp4"/>
            </asset>
            <asset id="a3" name="Photo" start="0s" duration="0s" hasVideo="1" hasAudio="0" format="r3">
              <media-rep kind="original-media" src="file:///Volumes/Overlay%20SSD/Found/p/photo.jpg"/>
            </asset>
          </resources>
          <library>
            <event name="CutGood">
              <project name="Harbour · Cold Open">
                <sequence format="r1" duration="200/25s" tcStart="0s" tcFormat="NDF" audioLayout="stereo" audioRate="48k">
                  <spine>
                    <asset-clip ref="a1" name="Cold Open · 3:14 pm" offset="0s" start="25/25s" duration="100/25s" tcFormat="NDF" audioRole="dialogue">
                      <asset-clip ref="a2" lane="1" offset="25/25s" name="B001 · Arch &lt;closing&gt;" start="287/25s" duration="75/25s" format="r2" tcFormat="NDF" audioRole="effects"/>
                      <title ref="e1" lane="2" offset="100/25s" name="Map: Route map" start="0s" duration="25/25s">
                        <text><text-style ref="tsB002">MAP: Route map</text-style></text>
                        <text-style-def id="tsB002">
                          <text-style font="Helvetica Neue" fontSize="60" fontColor="1 1 1 1" alignment="center"/>
                        </text-style-def>
                      </title>
                      <marker start="25/25s" duration="1/25s" value="B001 · exact option 1/1" note="Arch closing"/>
                      <marker start="100/25s" duration="1/25s" value="B002 · map" note="Route map"/>
                    </asset-clip>
                    <asset-clip ref="a1" name="Cold Open · 3:14 pm" offset="100/25s" start="200/25s" duration="100/25s" tcFormat="NDF" audioRole="dialogue">
                      <video ref="a3" lane="1" offset="225/25s" name="B003 · Photo" start="0s" duration="50/25s">
                        <adjust-crop mode="pan">
                          <pan-rect left="0" top="0" right="0" bottom="0"/>
                          <pan-rect left="5.33" top="4.00" right="5.33" bottom="4.00"/>
                        </adjust-crop>
                      </video>
                      <marker start="225/25s" duration="1/25s" value="B003 · close option 1/1" note="Photo"/>
                    </asset-clip>
                  </spine>
                </sequence>
              </project>
            </event>
          </library>
        </fcpxml>
        """#
}
