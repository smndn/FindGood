import XCTest
@testable import FindGoodKit
import CutGoodCore

/// The shot index around the AI (docs/SHOT_LANGUAGE.md): replies read and checked against the shot language, names
/// spelled the shared way, options snapped to shots, and descriptions kept when shots are found again.
final class ShotIndexTests: XCTestCase {
    func testNextStandaloneSidecarIsReadable() throws {
        guard let path = ProcessInfo.processInfo.environment["NEXT_STANDALONE_SIDECAR"] else {
            throw XCTSkip("Set NEXT_STANDALONE_SIDECAR to verify a Next-indexed copy")
        }
        let record = try FileIO.decoder.decode(ClipRecord.self, from: Data(contentsOf: URL(fileURLWithPath: path)))
        XCTAssertFalse(ShotIndexer.needsFinding(record))
        XCTAssertFalse(ShotDescriber.needsAI(record))
        XCTAssertEqual(record.shotIndex?.described?.model, "claude-sonnet-5-5")
        XCTAssertFalse(ClipSearch.shots(record).isEmpty)
    }

    func shot(_ id: String, _ start: Double, _ end: Double, use: String? = "broll", flags: [String] = [], crop: FrameRect? = nil,
              about: ShotIndex.About? = ShotIndex.About(description: "a plane")) -> ShotIndex.Shot {
        var framing = ShotIndex.Framing()
        if let crop { framing.any = ShotIndex.Crop(rect: crop, aspect: 2.2, keeps: crop.area) }
        return ShotIndex.Shot(id: id, start: start, end: end, flags: flags, hash: "0", framing: framing, use: use, about: about)
    }

    func index(_ shots: [ShotIndex.Shot], described: Bool = true) -> ShotIndex {
        ShotIndex(version: ShotFinder.version, method: "ffmpeg", cuts: [], picture: .init(aspect: 16 / 9, active: .whole, bugs: [], captioned: 0),
                  shots: shots, described: described ? .init(model: "sonnet", promptVersion: ShotDescriber.promptVersion) : nil)
    }

    func testAReplyIsReadAgainstTheShotLanguage() {
        let reply = ShotDescriber.parse([
            "n": 1, "use": "broll", "description": "Air India A350 in the new livery over clouds",
            "subjects": [["type": "airline", "name": "Air India", "sure": "seen", "evidence": "AIR INDIA on the fuselage", "variant": "2023 livery"],
                         ["type": "spaceship", "name": "Airbus A350", "sure": "certain", "evidence": ""]],
            "view": "aircraft-air", "action": "in-flight", "size": "huge", "motion": "tracking", "role": "establishing", "render": "cgi",
            "era_from": NSNull(), "era_to": NSNull(), "problems": ["captions", "lens flare"], "quality": 9, "mood": "", "search": ["a", "b", "c", "d", "e", "f", "g"],
        ])
        XCTAssertEqual(reply.use, "broll")
        XCTAssertEqual(reply.about.size, "wide", "an unknown size falls back")
        XCTAssertEqual(reply.about.subjects[1].type, "object", "an unknown type falls back")
        XCTAssertEqual(reply.about.subjects[1].sure, "guess")
        XCTAssertNil(reply.about.subjects[1].evidence, "empty evidence is none")
        XCTAssertEqual(reply.about.subjects[0].variant, "2023 livery")
        XCTAssertNil(reply.about.era)
        XCTAssertEqual(reply.about.problems, ["captions"], "only the list's problems")
        XCTAssertEqual(reply.about.quality, 5)
        XCTAssertNil(reply.about.mood)
        XCTAssertEqual(reply.about.search.count, 6)
        let archive = ShotDescriber.parse(["n": 1, "description": "x", "era_from": 1939, "era_to": NSNull(), "era_evidence": "Pan Am Clipper"])
        XCTAssertEqual(archive.about.era, ShotIndex.Era(from: 1939, to: 1939, evidence: "Pan Am Clipper"))
    }

    func testNamesAreSpelledTheSharedWayAndNewOnesKept() {
        var names = ShotNames.standard()
        var added: [ShotName] = []
        let about = ShotIndex.About(description: "", subjects: [
            .init(type: "aircraft", name: "787 Dreamliner", sure: "seen"),
            .init(type: "airline", name: "AIX", sure: "seen"),
            .init(type: "airline", name: "Zed Air", sure: "likely"),
            .init(type: "object", name: "meal tray", sure: "seen"),
        ])
        let tidied = ShotDescriber.normalised(about, names: &names, added: &added)
        XCTAssertEqual(tidied.subjects.map(\.name), ["Boeing 787", "Air India Express", "Zed Air", "meal tray"])
        XCTAssertEqual(tidied.subjects[2].new, true)
        XCTAssertNil(tidied.subjects[0].new)
        XCTAssertEqual(added.map(\.name), ["Zed Air"])
        XCTAssertTrue(names.canonical("airline", "zed air").known, "a new name joins the list for the rest of the run")
    }

    func testTriageRepliesNeedMostShots() throws {
        let task = ShotDescriber.triageTask(record: ClipRecord(id: "c", source: .init(root: "/", relativePath: "a.mp4", byteSize: 1, modified: Date())),
                                            count: 4, sheet: URL(fileURLWithPath: "/tmp/x.jpg"))
        let uses = try task.parse(#"{"shots":[{"n":1,"use":"broll"},{"n":2,"use":"talking"},{"n":3,"use":"advert"}]}"#)
        XCTAssertEqual(uses[1], "broll")
        XCTAssertEqual(uses[3], "unusable", "an unknown use is unusable")
        XCTAssertThrowsError(try task.parse(#"{"shots":[{"n":1,"use":"broll"}]}"#), "a quarter answered is retried")
    }

    func testAnOptionSnapsToTheShotItOverlapsMost() {
        var record = ClipRecord(id: "fg1-x", source: .init(root: "/", relativePath: "a.mp4", byteSize: 1, modified: Date()))
        record.shotIndex = index([shot("s1", 0, 6.4), shot("s2", 6.4, 12.0, crop: FrameRect(x: 0, y: 0, w: 1, h: 0.78)),
                                  shot("s3", 12.0, 12.6, flags: ["short"]), shot("s4", 12.6, 20)])
        // The checker said 5–11: mostly s2.
        let snapped = record.asShot(start: 5, end: 11, note: "a plane")
        XCTAssertEqual(snapped.moment.start, 6.4)
        XCTAssertEqual(snapped.moment.end, 12.0)
        XCTAssertEqual(snapped.meta["shot"], .string("s2"))
        XCTAssertEqual(snapped.meta["crop"], .string("0.000 0.000 1.000 0.780"))
        // Nothing to crop on s4.
        let plain = record.asShot(start: 13, end: 19, note: nil)
        XCTAssertEqual(plain.meta["shot"], .string("s4"))
        XCTAssertNil(plain.meta["crop"])
        // Without an index, the moment stands.
        let bare = ClipRecord(id: "fg1-y", source: record.source)
        XCTAssertEqual(bare.asShot(start: 5, end: 11, note: "n").moment, GJMoment(start: 5, end: 11, note: "n"))
        XCTAssertTrue(bare.asShot(start: 5, end: 11, note: "n").meta.isEmpty)
    }

    func testSeveralMomentsOfOneClipTravelAsShots() {
        var record = ClipRecord(id: "fg1-x", source: .init(root: "/", relativePath: "a.mp4", byteSize: 1, modified: Date()))
        record.shotIndex = index([shot("s1", 0, 6.4), shot("s2", 6.4, 12, crop: FrameRect(x: 0, y: 0, w: 1, h: 0.78)), shot("s4", 12.6, 20)])
        let wanted = [ClipRecord.Wanted(start: 7, end: 11, note: "best", fit: "exact"),
                      ClipRecord.Wanted(start: 8, end: 9, note: "same shot again", fit: "close"),
                      ClipRecord.Wanted(start: 13, end: 18, note: "another", fit: "close"),
                      ClipRecord.Wanted(start: 1, end: 5, note: "third", fit: "loose")]
        let two = record.asShots(wanted, limit: 2, thumbs: [nil, "t/s4.jpg"])
        XCTAssertEqual(two.moments.map(\.start), [6.4, 12.6], "the same shot never twice; at most the limit")
        XCTAssertEqual(two.shots, ["s2", "s4"])
        XCTAssertEqual(two.meta["shot"], .string("s2"))
        XCTAssertEqual(two.meta["crop"], .string("0.000 0.000 1.000 0.780"))
        XCTAssertEqual(two.meta["shots"], .array([.object(["fit": .string("exact"), "shot": .string("s2"), "crop": .string("0.000 0.000 1.000 0.780")]),
                                                 .object(["fit": .string("close"), "shot": .string("s4"), "thumb": .string("t/s4.jpg")])]))
        let one = record.asShots(Array(wanted.prefix(2)))
        XCTAssertEqual(one.moments.count, 1)
        XCTAssertNil(one.meta["shots"], "one shot: no list")
        // An unindexed clip keeps its first moment only.
        let bare = ClipRecord(id: "fg1-y", source: record.source).asShots(wanted)
        XCTAssertEqual(bare.moments, [GJMoment(start: 7, end: 11, note: "best")])
        // Own picks: two of one clip only when they are different shots.
        XCTAssertFalse(OwnPicks.sameShot(record, 7, 13))
        XCTAssertTrue(OwnPicks.sameShot(record, 7, 8))
    }

    func testLogosArePaintedOnACopyAndItsCropsOnlyAvoidWhatPaintCantRemove() throws {
        // A 1920×1080 frame with a mark in the top right.
        let filter = ShotCleaner.filter([FrameRect(x: 0.9, y: 0.05, w: 0.06, h: 0.08)], width: 1920, height: 1080)
        XCTAssertEqual(filter, "delogo=x=1728:y=54:w=116:h=87")
        // A mark at the very edge stays a pixel inside, as delogo needs.
        XCTAssertEqual(ShotCleaner.filter([FrameRect(x: 0.95, y: 0, w: 0.05, h: 0.1)], width: 100, height: 100), "delogo=x=95:y=1:w=4:h=10")
        // The Mint "m" as its still pixels found it (0.047 × 0.069 at 0.914, 0.069); the logo runs 0.904–0.978 × 0.042–0.174.
        let box = ShotCleaner.paintBox(FrameRect(x: 0.914, y: 0.069, w: 0.047, h: 0.069))
        XCTAssertLessThanOrEqual(box.x, 0.904); XCTAssertGreaterThanOrEqual(box.maxX, 0.978)
        XCTAssertLessThanOrEqual(box.y, 0.042); XCTAssertGreaterThanOrEqual(box.maxY, 0.174)
        let file = URL(fileURLWithPath: "/lib/Found/p/launch.mp4")
        XCTAssertEqual(ShotCleaner.cleanedURL(for: file).lastPathComponent, "launch.clean.mp4")
        XCTAssertTrue(ShotCleaner.isCleanedCopy(ShotCleaner.cleanedURL(for: file)))
        XCTAssertFalse(ShotCleaner.isCleanedCopy(file))

        var framing = ShotIndex.Framing()
        framing.any = ShotIndex.Crop(rect: FrameRect(x: 0, y: 0.1, w: 0.86, h: 0.9), aspect: 1.7, keeps: 0.77)
        framing.clean = ShotIndex.Crop(rect: .whole, aspect: 1.78, keeps: 1)
        XCTAssertEqual(framing.offered(cleaned: false), FrameRect(x: 0, y: 0.1, w: 0.86, h: 0.9))
        XCTAssertNil(framing.offered(cleaned: true), "painted out: nothing left to crop")
        let shot = ShotIndex.Shot(id: "s1", start: 0, end: 5, hash: "0", framing: framing, use: "broll")
        XCTAssertNotNil(ClipRecord.shotMeta(shot)["crop"])
        XCTAssertNil(ClipRecord.shotMeta(shot, cleaned: true)["crop"])

        // Due once marks are found; not again for the same marks while the copy is there.
        var record = ClipRecord(id: "fg1-c", source: .init(root: "/", relativePath: "a.mp4", byteSize: 1, modified: Date()))
        var idx = index([shot])
        XCTAssertFalse(ShotCleaner.due(record.with(idx), file: file), "no marks: nothing to paint")
        idx.picture.marks = [FrameRect(x: 0.9, y: 0.05, w: 0.06, h: 0.08)]
        record = record.with(idx)
        XCTAssertTrue(ShotCleaner.due(record, file: file))
        // Finding shots again keeps the copy.
        idx.cleaned = ShotIndex.Cleaned(relativePath: "Found/p/launch.clean.mp4", marks: idx.picture.marks!)
        XCTAssertEqual(ShotIndexer.carryOver(from: idx, to: index([shot])).cleaned, idx.cleaned)
    }

    func testAnAskFindsTheShotsThatAnswerIt() {
        let names = ShotNames.standard()
        func about(_ subjects: [ShotIndex.Subject], view: String = "aircraft-air", action: String = "in-flight", render: String = "live-action",
                   era: ShotIndex.Era? = nil, problems: [String] = []) -> ShotIndex.About {
            ShotIndex.About(description: "x", subjects: subjects, view: view, action: action, render: render, era: era, problems: problems, quality: 4)
        }
        let newLivery = shot("s1", 0, 5, about: about([.init(type: "airline", name: "Air India", sure: "seen", variant: "2023 livery: red, aubergine and gold"),
                                                         .init(type: "aircraft", name: "Airbus A350-900", sure: "likely")]))
        let oldLivery = shot("s2", 5, 10, about: about([.init(type: "airline", name: "Air India", sure: "seen", variant: "Maharaja red and white with the sunburst")]))
        let unread = shot("s3", 10, 15, about: about([.init(type: "airline", name: "Air India", sure: "seen")], view: "aircraft-ground", action: "parked"))
        let guessed = shot("s4", 15, 20, about: about([.init(type: "airline", name: "Air India", sure: "guess")]))
        let cgi = shot("s5", 20, 25, about: about([.init(type: "airline", name: "Air India", sure: "seen")], render: "cgi"))
        let clipper = shot("s6", 25, 30, about: about([.init(type: "aircraft", name: "Boeing 314 Clipper", sure: "seen")], view: "aircraft-water",
                                                      action: "takeoff", era: .init(from: 1939, to: 1941)))

        let ask = ShotAsk(subjects: [.init(type: "airline", name: "Air India", variant: "2023 livery")], views: ["aircraft-air"], actions: ["in-flight"], avoid: ["cgi"])
        XCTAssertNotNil(ShotMatch.score(newLivery, ask: ask, names: names))
        XCTAssertNil(ShotMatch.score(oldLivery, ask: ask, names: names), "the other livery")
        XCTAssertNotNil(ShotMatch.score(unread, ask: ask, names: names), "no livery read: still a candidate")
        XCTAssertGreaterThan(ShotMatch.score(newLivery, ask: ask, names: names)!, ShotMatch.score(unread, ask: ask, names: names)!)
        XCTAssertNil(ShotMatch.score(guessed, ask: ask, names: names), "a guess never meets a must")
        XCTAssertNil(ShotMatch.score(cgi, ask: ask, names: names), "avoided")
        // A family answers: "Airbus A350" takes the A350-900.
        XCTAssertNotNil(ShotMatch.score(newLivery, ask: ShotAsk(subjects: [.init(type: "aircraft", name: "Airbus A350")]), names: names))
        // A link answers: "Pan Am" takes the Boeing 314, and the years must agree.
        let panAm = ShotAsk(subjects: [.init(type: "airline", name: "Pan Am")], views: ["aircraft-water"], era: .init(from: 1935, to: 1945))
        XCTAssertNotNil(ShotMatch.score(clipper, ask: panAm, names: names))
        XCTAssertNil(ShotMatch.score(newLivery, ask: ShotAsk(subjects: [.init(type: "airline", name: "Air India")], era: .init(from: 1950, to: 1970)), names: names),
                     "recent unless read otherwise: not for asked-for history")

        var record = ClipRecord(id: "fg1-ai", source: .init(root: "/", relativePath: "a.mp4", byteSize: 1, modified: Date()))
        record.library = ClipRecord.LibraryCopy(relativePath: "a.mp4", copiedAt: Date())
        record.shotIndex = index([oldLivery, unread, newLivery, cgi])
        let hits = ShotMatch.hits(ask, records: [record], names: names, limit: 5)
        XCTAssertEqual(hits.first?.shot?.start, 0, "the clip's best shot for the ask")
    }

    func testSearchReadsDescribedBrollShotsOnly() {
        var record = ClipRecord(id: "fg1-x", source: .init(root: "/", relativePath: "a.mp4", byteSize: 1, modified: Date()))
        let boeing = ShotIndex.About(description: "Boeing 314 flying boat takes off", subjects: [.init(type: "aircraft", name: "Boeing 314 Clipper", sure: "seen")])
        record.shotIndex = index([shot("s1", 0, 6, about: boeing), shot("s2", 6, 9, use: "talking", about: nil), shot("s3", 9, 9.5, flags: ["short"])])
        let spans = ClipSearch.shots(record)
        XCTAssertEqual(spans.map(\.start), [0])
        XCTAssertTrue(spans[0].subjects.contains("Pan Am"), "the shared names widen a shot's words")
        XCTAssertTrue(ClipSearch.text(record).contains("pan am"))
        // Not described yet: the classifier's shots stand (none here).
        record.shotIndex = index([shot("s1", 0, 6, about: boeing)], described: false)
        XCTAssertTrue(ClipSearch.shots(record).isEmpty)
    }

    func testFindingShotsAgainKeepsTheirDescriptions() {
        let about = ShotIndex.About(description: "kept")
        let old = index([shot("s1", 0, 6, about: about), shot("s2", 6, 12, about: about)])
        let fresh = index([shot("s1", 0.05, 6.1, use: nil, about: nil), shot("s2", 7, 12, use: nil, about: nil)], described: false)
        let merged = ShotIndexer.carryOver(from: old, to: fresh)
        XCTAssertEqual(merged.shots[0].about, about)
        XCTAssertEqual(merged.shots[0].use, "broll")
        XCTAssertNil(merged.shots[1].about, "a shot whose edge moved is described again")
        XCTAssertNotNil(merged.described)
        XCTAssertTrue(ShotDescriber.needsAI(ClipRecord(id: "x", source: .init(root: "/", relativePath: "a", byteSize: 1, modified: Date())).with(merged)))
    }

    func testOnlyVideosAreIndexed() {
        var record = ClipRecord(id: "x", source: .init(root: "/", relativePath: "a.jpg", byteSize: 1, modified: Date()))
        XCTAssertFalse(ShotIndexer.covers(record), "no media yet")
        var media = ClipRecord.Media(durationSeconds: 0, width: 100, height: 100)
        media.codec = "still"
        record.media = media
        XCTAssertFalse(ShotIndexer.covers(record))
        record.media = ClipRecord.Media(durationSeconds: 30, width: 1920, height: 1080)
        XCTAssertTrue(ShotIndexer.needsFinding(record))
        record.shelf = ClipRecord.Shelf.meme
        XCTAssertFalse(ShotIndexer.covers(record), "memes are found by hand")
    }
}

private extension ClipRecord {
    func with(_ index: ShotIndex) -> ClipRecord { var r = self; r.shotIndex = index; return r }
}
