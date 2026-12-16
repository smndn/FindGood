import XCTest
import Foundation
@testable import FindGoodKit

/// The review's mirror findings (round 1): each test shows the problem, and stays to keep it fixed. Temporary folders
/// only; the Trash is never touched (every filler here records what it would trash instead).
final class VaultMirrorSafetyTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("findgood-vault-mirror-safety-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        LibraryStore.shared.forget()
        if let root {
            // A test that made a folder read-only gives it back first.
            if let walker = FileManager.default.enumerator(atPath: root.path) {
                for case let path as String in walker {
                    try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: root.appendingPathComponent(path).path)
                }
            }
            try? FileManager.default.removeItem(at: root)
        }
    }

    // MARK: - Helpers

    private func makeLibrary(_ name: String) throws -> Library {
        let library = Library(root: root.appendingPathComponent(name, isDirectory: true))
        try library.label(.broll, name: name)
        return library
    }

    private func clip(_ id: String, path: String = "MAY-26/BOM-KUL/iPhone/IMG_0001.MOV", tags: [String] = [], review: ClipRecord.Review.Decision? = nil,
                      rating: Int? = nil, rev: Int = 1, sha256: String? = nil, locations: [ClipLocation] = [], onlyCopy: Bool = false) -> VaultClipRecord {
        let date = Date(timeIntervalSince1970: 1_790_000_000)
        var record = ClipRecord(id: id, source: .init(root: "/master", relativePath: path, byteSize: 1000, modified: date))
        record.classification = ClipRecord.Classification(
            tier: .definitely, kind: .bRoll, confidence: 0.9, description: "Test clip \(id)", tags: tags, facets: [:], quality: 4,
            shot: .init(type: "wide", motion: "static", creatorInFrame: false), reason: "test", model: "test-model", effort: nil,
            briefId: "brief-1", at: date)
        if let review { record.review = ClipRecord.Review(decision: review, at: date) }
        record.rating = rating
        return VaultClipRecord(record: record, rev: rev, sha256: sha256, locations: locations, onlyCopy: onlyCopy)
    }

    @discardableResult
    private func write(_ text: String, to url: URL) throws -> String {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
        return try ContentHash.sha256(of: url)
    }

    private func entry(_ seq: Int, _ clipId: String, baseRev: Int?, device: String = "dev_m", ms: Int64? = nil, _ op: JournalEntry.Op) -> JournalEntry {
        JournalEntry(seq: seq, stamp: VaultStamp(ms: ms ?? Int64(1_000 + seq), counter: 0, device: device), libraryId: "lib_1", clipId: clipId,
                     baseRev: baseRev, op: op)
    }

    private func names(in folder: URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).sorted()
    }

    private func registerMasterAndDrive(in library: Library) throws {
        try library.saveLocations(LocationRegistry(locations: [
            VaultLocation(id: "loc_raidzzzzzzzzzzzzzzzzzzzzzz", name: "LocalRAID", kind: .volume, role: .master, root: "/Volumes/LocalRAID/RawFootage", addOnly: true),
            VaultLocation(id: "loc_drivezzzzzzzzzzzzzzzzzzzzz", name: "Google Drive", kind: .googleDrive, role: .backup, root: "gdrive:RawFootage"),
            VaultLocation(id: "loc_studiozzzzzzzzzzzzzzzzzzzz", name: "Studio", kind: .base, role: .master),
        ]))
    }

    // MARK: - C2. Paths a journal or a record supplies never lead outside the mirror

    func testC2JournalPathsAndClipIdsCanNotLeaveTheirFolders() throws {
        let base = try makeLibrary("base-c2")
        let store = FileMirrorRecordStore(library: base)
        let hash = String(repeating: "a", count: 64)
        try store.put(clip("fg1-ren", sha256: hash, locations: [
            ClipLocation(at: "loc_masterzzzzzzzzzzzzzzzzzzzz", role: .original, sha256: hash, bytes: 1000, verified: Date()),
            ClipLocation(at: "loc_mirrorzzzzzzzzzzzzzzzzzzzz", role: .original, sha256: hash, bytes: 1000, verified: Date()),
        ]))
        let applier = JournalApplier(library: base, store: store, masterLocationIds: ["loc_masterzzzzzzzzzzzzzzzzzzzz"], deviceLocations: ["dev_m": "loc_mirrorzzzzzzzzzzzzzzzzzzzz"])
        let road = ClipLocation(at: "loc_mirrorzzzzzzzzzzzzzzzzzzzz", path: "JUN-26/SYD/IMG_1.MOV", role: .original, sha256: hash, bytes: 10, verified: Date())

        let result = try applier.apply(entries: [
            entry(1, "fg1-ren", baseRev: 1, .renameLocal(from: "MAY-26/BOM-KUL/iPhone/IMG_0001.MOV", to: "../../LocalRAID/RawFootage/clip.mov")),
            entry(2, "fg1-ren", baseRev: 1, .renameLocal(from: "MAY-26/BOM-KUL/iPhone/IMG_0001.MOV", to: ".findgood/catalog/fg1-ren.json")),
            entry(3, "fg1-ren", baseRev: 1, .renameLocal(from: "MAY-26/BOM-KUL/iPhone/IMG_0001.MOV", to: "MAY-26/./x/../IMG.MOV")),
            entry(4, "../../escape", baseRev: nil, .addClip(road)),
            entry(5, "fg1-new", baseRev: nil, .addClip(ClipLocation(at: "loc_mirrorzzzzzzzzzzzzzzzzzzzz", path: ".findgood/catalog/x.json", role: .original))),
        ], from: "dev_m", mirrorLocationId: "loc_mirrorzzzzzzzzzzzzzzzzzzzz")

        XCTAssertEqual(result.refused.map(\.seq), [1, 2, 3, 4, 5])
        XCTAssertTrue(result.applied.isEmpty)
        XCTAssertNil(try store.get(clipId: "fg1-ren")?.record.location(at: "loc_mirrorzzzzzzzzzzzzzzzzzzzz")?.path, "the mirror's path must not change")
        XCTAssertFalse(FileManager.default.fileExists(atPath: base.root.appendingPathComponent("escape.json").path),
                       "a clip id must never name a file outside the catalogue")
        XCTAssertNil(try store.get(clipId: "fg1-new"))
    }

    func testC2EvictNeverTrashesThroughASymlinkedFolderOrOutsideTheMirror() async throws {
        let raid = root.appendingPathComponent("RAID", isDirectory: true)
        let master = raid.appendingPathComponent("MAY-26/clip.mov")
        let hash = try write("the only real copy, on the RAID", to: master)
        let mirror = try makeLibrary("mirror-c2-evict")
        // A folder on the mirror that is really a link to the RAID's folder.
        try FileManager.default.createSymbolicLink(at: mirror.root.appendingPathComponent("MAY-26"), withDestinationURL: raid.appendingPathComponent("MAY-26"))
        let locations = [ClipLocation(at: "loc_raidzzzzzzzzzzzzzzzzzzzzzz", role: .original, sha256: hash, bytes: 31, verified: Date()),
                         ClipLocation(at: "loc_mirrorzzzzzzzzzzzzzzzzzzzz", role: .original, sha256: hash, bytes: 31, verified: Date())]
        let linked = clip("fg1-linked", path: "MAY-26/clip.mov", sha256: hash, locations: locations)
        // A record (from before the fix) whose mirror path leads out of the mirror.
        var outside = clip("fg1-outside", path: "MAY-26/other.mov", sha256: hash, locations: locations)
        outside.locations[1].path = "../RAID/MAY-26/clip.mov"

        let trashed = Collected()
        let filler = MirrorFiller(mirrorLibrary: mirror, mirrorLocationId: "loc_mirrorzzzzzzzzzzzzzzzzzzzz", trashFile: { trashed.add($0); return $0 })
        try filler.stateStore.save(MirrorState(libraryId: "lib_1", locationId: "loc_mirrorzzzzzzzzzzzzzzzzzzzz", deviceId: "dev_m", heldClips: [
            "fg1-linked": HeldClip(clipId: "fg1-linked", relativePath: "MAY-26/clip.mov", sha256: hash, bytes: 31),
        ]))

        let result = try await filler.execute(plan: MirrorPlan(toEvict: [outside, linked]), sources: [:], libraryId: "lib_1", deviceId: "dev_m")
        XCTAssertEqual(Set(result.evictionRefused.map(\.clipId)), ["fg1-outside", "fg1-linked"])
        XCTAssertTrue(result.evicted.isEmpty)
        XCTAssertTrue(trashed.urls.isEmpty, "nothing may be trashed through a link or outside the mirror: \(trashed.urls)")
        XCTAssertTrue(FileManager.default.fileExists(atPath: master.path))
    }

    func testC2CopyNeverWritesThroughASymlinkedFolder() async throws {
        let source = try makeLibrary("source-c2-copy")
        let hash = try write("footage", to: source.root.appendingPathComponent("MAY-26/clip.mov"))
        let mirror = try makeLibrary("mirror-c2-copy")
        let elsewhere = root.appendingPathComponent("Elsewhere", isDirectory: true)
        try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: mirror.root.appendingPathComponent("MAY-26"), withDestinationURL: elsewhere)
        let wanted = clip("fg1-copy", path: "MAY-26/clip.mov", sha256: hash, locations: [
            ClipLocation(at: "loc_raidzzzzzzzzzzzzzzzzzzzzzz", role: .original, sha256: hash, bytes: 7, verified: Date()),
        ])

        let filler = MirrorFiller(mirrorLibrary: mirror, mirrorLocationId: "loc_mirrorzzzzzzzzzzzzzzzzzzzz")
        let result = try await filler.execute(plan: MirrorPlan(toAdd: [wanted]), sources: ["loc_raidzzzzzzzzzzzzzzzzzzzzzz": source.root])
        XCTAssertEqual(result.failed.map(\.clipId), ["fg1-copy"])
        XCTAssertEqual(names(in: elsewhere), [], "nothing may be written through a linked folder")
        XCTAssertNil(try filler.stateStore.load().heldClips["fg1-copy"])
    }

    func testC2SyncNeverWritesASidecarOutsideTheMirror() throws {
        let mirror = try makeLibrary("mirror-c2-sync")
        let elsewhere = root.appendingPathComponent("Elsewhere", isDirectory: true)
        let hash = try write("bytes outside the mirror", to: elsewhere.appendingPathComponent("clip.mov"))
        try FileManager.default.createSymbolicLink(at: mirror.root.appendingPathComponent("LINK"), withDestinationURL: elsewhere)

        var escaping = clip("fg1-escape", path: "MAY-26/a.mov", rev: 2, sha256: hash, locations: [
            ClipLocation(at: "loc_masterzzzzzzzzzzzzzzzzzzzz", role: .original, sha256: hash, bytes: 24, verified: Date()),
        ])
        escaping.locations.append(ClipLocation(at: "loc_mirrorzzzzzzzzzzzzzzzzzzzz", path: "../Elsewhere/clip.mov", role: .original, sha256: hash, bytes: 24, verified: Date()))
        let linked = clip("fg1-linked", path: "LINK/clip.mov", rev: 3, sha256: hash, locations: [
            ClipLocation(at: "loc_masterzzzzzzzzzzzzzzzzzzzz", role: .original, sha256: hash, bytes: 24, verified: Date()),
            ClipLocation(at: "loc_mirrorzzzzzzzzzzzzzzzzzzzz", role: .original, sha256: hash, bytes: 24, verified: Date()),
        ])

        let sync = MirrorSync(mirrorLibrary: mirror, libraryId: "lib_1", locationId: "loc_mirrorzzzzzzzzzzzzzzzzzzzz", deviceId: "dev_m")
        let pull = try sync.applyBaseChanges([escaping, linked], latestRev: 3)
        XCTAssertEqual(pull.sidecarsWritten, 0)
        XCTAssertEqual(names(in: elsewhere), ["clip.mov"], "no sidecar may be written outside the mirror")
    }

    // MARK: - C3. A mirror's addClip never makes or claims a copy that counts, and never ends "only copy"

    func testC3AddClipCanNotForgeAMasterCopyOrClearOnlyCopy() throws {
        let base = try makeLibrary("base-c3")
        try registerMasterAndDrive(in: base)
        let store = FileMirrorRecordStore(library: base)
        let hash = String(repeating: "c", count: 64)
        try store.put(clip("fg1-road", sha256: hash, locations: [
            ClipLocation(at: "loc_travelzzzzzzzzzzzzzzzzzzzz", path: "JUN-26/IMG.MOV", role: .original, sha256: hash, bytes: 10, verified: Date()),
        ]))
        XCTAssertTrue(try XCTUnwrap(try store.get(clipId: "fg1-road")).onlyCopy)
        let applier = JournalApplier(library: base, store: store, deviceLocations: ["dev_other": "loc_otherzzzzzzzzzzzzzzzzzzzzz"])

        let forged = { (at: String) in ClipLocation(at: at, path: "JUN-26/IMG.MOV", role: .original, sha256: hash, bytes: 10, verified: Date()) }
        let result = try applier.apply(entries: [
            entry(1, "fg1-road", baseRev: 1, .addClip(forged("loc_raidzzzzzzzzzzzzzzzzzzzzzz"))),     // the master
            entry(2, "fg1-road", baseRev: 1, .addClip(forged("loc_drivezzzzzzzzzzzzzzzzzzzzz"))),    // the Drive backup
            entry(3, "fg1-road", baseRev: 1, .addClip(forged("loc_studiozzzzzzzzzzzzzzzzzzzz"))),   // the base itself
            entry(4, "fg1-road", baseRev: 1, .addClip(forged("loc_otherzzzzzzzzzzzzzzzzzzzzz"))),    // another mirror's
            entry(5, "fg1-new", baseRev: nil, .addClip(forged("loc_raidzzzzzzzzzzzzzzzzzzzzzz"))),     // a new clip "already on the master"
        ], from: "dev_m", mirrorLocationId: "loc_travelzzzzzzzzzzzzzzzzzzzz")
        XCTAssertEqual(result.refused.map(\.seq), [1, 2, 3, 4, 5])
        let road = try XCTUnwrap(try store.get(clipId: "fg1-road"))
        XCTAssertTrue(road.onlyCopy)
        XCTAssertEqual(road.locations.map(\.at), ["loc_travelzzzzzzzzzzzzzzzzzzzz"])
        XCTAssertNil(try store.get(clipId: "fg1-new"))

        // A mirror that claims a master location as its own is not taken at its word either.
        let claimed = try applier.apply(entries: [entry(6, "fg1-claim", baseRev: nil, .addClip(forged("loc_raidzzzzzzzzzzzzzzzzzzzzzz")))], from: "dev_m", mirrorLocationId: "loc_raidzzzzzzzzzzzzzzzzzzzzzz")
        XCTAssertEqual(claimed.refused.map(\.seq), [6])
        // Nor can a mirror that doesn't say which drive it is add anything.
        let unknown = try applier.apply(entries: [entry(7, "fg1-anon", baseRev: nil, .addClip(forged("loc_xzzzzzzzzzzzzzzzzzzzzzzzzz")))], from: "dev_anon")
        XCTAssertEqual(unknown.refused.map(\.seq), [7])

        // Its own new clip is taken: the only copy until an arrival receipt.
        let own = try applier.apply(entries: [entry(8, "fg1-mine", baseRev: nil, .addClip(forged("loc_travelzzzzzzzzzzzzzzzzzzzz")))], from: "dev_m", mirrorLocationId: "loc_travelzzzzzzzzzzzzzzzzzzzz")
        XCTAssertEqual(own.applied, [8])
        XCTAssertTrue(try XCTUnwrap(try store.get(clipId: "fg1-mine")).onlyCopy)
    }

    func testC3AddClipNeverClearsOnlyCopyOnAnExistingClip() throws {
        let hash = String(repeating: "d", count: 64)
        // Another mirror's verified copy is not a copy that counts: only the base's arrival or verify can end "only copy".
        let memory = InMemoryMirrorRecordStore(records: [clip("fg1-road", sha256: hash, locations: [
            ClipLocation(at: "loc_otherzzzzzzzzzzzzzzzzzzzzz", role: .original, sha256: hash, bytes: 10, verified: Date()),
        ], onlyCopy: true)])
        let applier = JournalApplier(store: memory, workspace: root.appendingPathComponent("ws", isDirectory: true))
        let result = try applier.apply(entries: [
            entry(1, "fg1-road", baseRev: 1, .addClip(ClipLocation(at: "loc_travelzzzzzzzzzzzzzzzzzzzz", role: .original, sha256: hash, bytes: 10, verified: Date()))),
        ], from: "dev_m", mirrorLocationId: "loc_travelzzzzzzzzzzzzzzzzzzzz")
        XCTAssertEqual(result.applied, [1])
        XCTAssertTrue(try XCTUnwrap(try memory.get(clipId: "fg1-road")).onlyCopy)
    }

    // MARK: - H1. Evict reads the file on the mirror; it never takes the record's hash for it

    func testH1EvictHashesTheFileOnTheMirror() throws {
        let mirror = try makeLibrary("mirror-h1")
        let masterHash = String(repeating: "e", count: 64)
        let local = mirror.root.appendingPathComponent("MAY-26/IMG.MOV")
        try write("bytes only this mirror has", to: local)
        let record = clip("fg1-h1", path: "MAY-26/IMG.MOV", sha256: masterHash, locations: [
            ClipLocation(at: "loc_masterzzzzzzzzzzzzzzzzzzzz", role: .original, sha256: masterHash, bytes: 26, verified: Date()),
            ClipLocation(at: "loc_mirrorzzzzzzzzzzzzzzzzzzzz", role: .original, sha256: nil, bytes: 26, verified: nil),
        ])
        let trashed = Collected()
        let filler = MirrorFiller(mirrorLibrary: mirror, mirrorLocationId: "loc_mirrorzzzzzzzzzzzzzzzzzzzz", trashFile: { trashed.add($0); return $0 })

        guard case .refused = try filler.evict(clip: record) else { return XCTFail("a file that isn't the master's bytes must stay") }
        XCTAssertTrue(trashed.urls.isEmpty)

        // A file copied and checked once, changed since: read again, it no longer matches, so it stays.
        let copied = mirror.root.appendingPathComponent("MAY-26/COPIED.MOV")
        let copiedHash = try write("verified bytes", to: copied)
        try filler.stateStore.save(MirrorState(libraryId: "lib_1", locationId: "loc_mirrorzzzzzzzzzzzzzzzzzzzz", deviceId: "dev_m", heldClips: [
            "fg1-copied": HeldClip(clipId: "fg1-copied", relativePath: "MAY-26/COPIED.MOV", sha256: copiedHash, bytes: 14),
        ]))
        try write("edited since", to: copied)
        let changed = clip("fg1-copied", path: "MAY-26/COPIED.MOV", sha256: copiedHash, locations: [
            ClipLocation(at: "loc_masterzzzzzzzzzzzzzzzzzzzz", role: .original, sha256: copiedHash, bytes: 14, verified: Date()),
            ClipLocation(at: "loc_mirrorzzzzzzzzzzzzzzzzzzzz", role: .original, sha256: copiedHash, bytes: 14, verified: Date()),
        ])
        guard case .refused = try filler.evict(clip: changed) else { return XCTFail("a changed file must stay") }
        XCTAssertTrue(trashed.urls.isEmpty)

        // The right bytes, verified on the master: evicted (to the Trash).
        try write("verified bytes", to: copied)
        guard case .evicted = try filler.evict(clip: changed) else { return XCTFail("the master's own bytes may go") }
        XCTAssertEqual(trashed.urls.map(\.lastPathComponent), ["COPIED.MOV"])
    }

    // MARK: - H2. Sidecars a mirror writes carry no locations or rev

    func testH2MirrorSidecarsLeaveOutLocationsAndRev() async throws {
        let hash = String(repeating: "f", count: 64)
        let record = clip("fg1-h2", path: "MAY-26/IMG.MOV", rev: 7, sha256: hash, locations: [
            ClipLocation(at: "loc_masterzzzzzzzzzzzzzzzzzzzz", role: .original, sha256: hash, bytes: 5, verified: Date()),
        ]).record
        let encoded = try MirrorSidecar.encode(record: record, sha256: hash)
        let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        XCTAssertNil(object["locations"])
        XCTAssertNil(object["rev"])
        XCTAssertEqual(object["sha256"] as? String, hash)
        XCTAssertEqual(String(decoding: encoded, as: UTF8.self).components(separatedBy: "\"sha256\"").count, 2, "sha256 once")

        // Through the filler and the sync, too.
        let source = try makeLibrary("source-h2")
        let fileHash = try write("h2 bytes", to: source.root.appendingPathComponent("MAY-26/IMG.MOV"))
        let mirror = try makeLibrary("mirror-h2")
        let wanted = clip("fg1-h2", path: "MAY-26/IMG.MOV", rev: 7, sha256: fileHash, locations: [
            ClipLocation(at: "loc_masterzzzzzzzzzzzzzzzzzzzz", role: .original, sha256: fileHash, bytes: 8, verified: Date()),
        ])
        _ = try await MirrorFiller(mirrorLibrary: mirror, mirrorLocationId: "loc_mirrorzzzzzzzzzzzzzzzzzzzz").copyClip(wanted, from: source.root)
        let sidecar = mirror.root.appendingPathComponent("MAY-26/IMG.MOV.findgood.json")
        var text = try String(contentsOf: sidecar, encoding: .utf8)
        XCTAssertFalse(text.contains("\"locations\""))
        XCTAssertFalse(text.contains("\"rev\""))
        var updated = wanted
        updated.rev = 8
        updated.record.classification?.tags = ["after sync"]
        updated.locations.append(ClipLocation(at: "loc_mirrorzzzzzzzzzzzzzzzzzzzz", role: .original, sha256: fileHash, bytes: 8, verified: Date()))
        let sync = MirrorSync(mirrorLibrary: mirror, libraryId: "lib_1", locationId: "loc_mirrorzzzzzzzzzzzzzzzzzzzz", deviceId: "dev_m")
        XCTAssertEqual(try sync.applyBaseChanges([updated]).sidecarsWritten, 1)
        text = try String(contentsOf: sidecar, encoding: .utf8)
        XCTAssertTrue(text.contains("after sync"))
        XCTAssertFalse(text.contains("\"locations\""))
        XCTAssertFalse(text.contains("\"rev\""))
    }

    // MARK: - H8. One mirror's edits to one field never conflict with each other

    func testH8OneMirrorsSuccessiveEditsNeverConflictWithThemselves() throws {
        let base = try makeLibrary("base-h8")
        let store = FileMirrorRecordStore(library: base)
        try store.put(clip("fg1-rate", rev: 1))
        try store.put(clip("fg1-undo", rev: 1))
        try store.put(clip("fg1-mind", rev: 1))
        let applier = JournalApplier(library: base, store: store)

        // Rated 3, then 5, offline (both against revision 1), synced in two goes.
        let first = try applier.apply(entries: [entry(1, "fg1-rate", baseRev: 1, .setRating(3))], from: "dev_m")
        let second = try applier.apply(entries: [entry(2, "fg1-rate", baseRev: 1, .setRating(5))], from: "dev_m")
        XCTAssertEqual(first.applied + second.applied, [1, 2])
        XCTAssertEqual(try store.get(clipId: "fg1-rate")?.record.rating, 5)

        // Keep, then undone; keep, then changed to reject: the mirror's own mind, not a disagreement.
        let review = try applier.apply(entries: [
            entry(3, "fg1-undo", baseRev: 1, .setReview(decision: "keep")),
            entry(4, "fg1-undo", baseRev: 1, .setReview(decision: nil)),
            entry(5, "fg1-mind", baseRev: 1, .setReview(decision: "keep")),
            entry(6, "fg1-mind", baseRev: 1, .setReview(decision: "reject")),
        ], from: "dev_m")
        XCTAssertEqual(review.applied, [3, 4, 5, 6])
        XCTAssertTrue(review.needsALook.isEmpty)
        XCTAssertNil(try store.get(clipId: "fg1-undo")?.record.review)
        XCTAssertEqual(try store.get(clipId: "fg1-mind")?.record.review?.decision, .reject)
        XCTAssertTrue(try applier.loadNeedsALook().isEmpty)

        // Another mirror that never saw those edits still goes to Needs a look.
        let other = try applier.apply(entries: [
            entry(1, "fg1-rate", baseRev: 1, device: "dev_o", ms: 9_000, .setRating(2)),
            entry(2, "fg1-mind", baseRev: 1, device: "dev_o", ms: 9_001, .setReview(decision: "keep")),
        ], from: "dev_o")
        XCTAssertEqual(other.needsALook.map(\.entrySeq), [1, 2])
        XCTAssertEqual(try store.get(clipId: "fg1-rate")?.record.rating, 5)
        // And the base's own change after the mirror's last sync does too.
        try applier.recordMasterRating(clipId: "fg1-rate", rating: 4, stamp: VaultStamp(ms: 9_500, counter: 0, device: "base"))
        let late = try applier.apply(entries: [entry(7, "fg1-rate", baseRev: 1, ms: 9_600, .setRating(1))], from: "dev_m")
        XCTAssertEqual(late.needsALook.map(\.entrySeq), [7])
        XCTAssertEqual(try store.get(clipId: "fg1-rate")?.record.rating, 4)
    }

    // MARK: - H9. A removal only removes what the mirror saw

    func testH9RemovingTagsKeepsOnesAddedOnTheBaseAfterTheMirrorLastSaw() throws {
        let base = try makeLibrary("base-h9")
        let store = FileMirrorRecordStore(library: base)
        try store.put(clip("fg1-tags", tags: ["old"], rev: 1))
        let applier = JournalApplier(library: base, store: store)

        _ = try applier.apply(entries: [entry(1, "fg1-tags", baseRev: 1, .addTags(["wing"]))], from: "dev_m")
        // On the base, outside the journal (the app, a classifier run): "sunset" is added after the mirror's revision 1.
        var onBase = try XCTUnwrap(try base.record("fg1-tags"))
        onBase.classification?.tags.append("sunset")
        try base.save(onBase)

        let removal = try applier.apply(entries: [entry(2, "fg1-tags", baseRev: 1, .removeTags(["sunset", "old", "wing"]))], from: "dev_m")
        XCTAssertEqual(try store.get(clipId: "fg1-tags")?.effectiveTags, ["sunset"], "old (seen) and wing (its own) go; sunset (unseen) stays")
        XCTAssertEqual(removal.refused.map(\.seq), [2], "the kept tag is reported")
        XCTAssertTrue(removal.refused.first?.reason.contains("sunset") == true)

        // Once the mirror has seen it, it may remove it.
        let seen = try XCTUnwrap(try store.get(clipId: "fg1-tags")).rev
        let again = try applier.apply(entries: [entry(3, "fg1-tags", baseRev: seen, .removeTags(["sunset"]))], from: "dev_m")
        XCTAssertEqual(again.applied, [3])
        XCTAssertEqual(try store.get(clipId: "fg1-tags")?.effectiveTags, [])

        // A clip the merge never saw, changed after the mirror's revision: FindGood can't tell what the mirror saw, so it keeps the tag.
        try store.put(clip("fg1-unknown", tags: ["dusk"], rev: 5))
        let unknown = try applier.apply(entries: [entry(4, "fg1-unknown", baseRev: 2, .removeTags(["dusk"]))], from: "dev_m")
        XCTAssertEqual(try store.get(clipId: "fg1-unknown")?.effectiveTags, ["dusk"])
        XCTAssertEqual(unknown.refused.map(\.seq), [4])
    }

    // MARK: - H11. The app and the CLI share a journal and the mirror's state without losing anything

    func testH11TwoWritersOnOneJournalNeverReuseASeq() throws {
        let mirror = try makeLibrary("mirror-h11-journal")
        let app = MirrorJournal(library: mirror, deviceId: "dev_m")
        let cli = MirrorJournal(library: mirror, deviceId: "dev_m")
        let a = try app.append(libraryId: "lib_1", clipId: "fg1-a", baseRev: 1, op: .setRating(1))
        let b = try cli.append(libraryId: "lib_1", clipId: "fg1-b", baseRev: 1, op: .setRating(2))
        let c = try app.append(libraryId: "lib_1", clipId: "fg1-c", baseRev: 1, op: .setRating(3))
        XCTAssertEqual([a.seq, b.seq, c.seq], [1, 2, 3])
        XCTAssertLessThan(b.stamp, c.stamp)

        // Many at once from both: every seq once, nothing torn.
        DispatchQueue.concurrentPerform(iterations: 40) { index in
            _ = try? (index.isMultiple(of: 2) ? app : cli).append(libraryId: "lib_1", clipId: "fg1-\(index)", baseRev: 1, op: .setRating(4))
        }
        let read = try app.read()
        XCTAssertEqual(read.entries.map(\.seq), Array(1...43))
        XCTAssertTrue(read.tornLines.isEmpty)
        // The cursor, from either, only goes forward.
        try cli.acknowledge(seq: 10)
        try app.acknowledge(seq: 5)
        XCTAssertEqual(try cli.cursor().acknowledgedSeq, 10)
    }

    func testH11MirrorStateWritesDoNotDropEachOther() throws {
        let mirror = try makeLibrary("mirror-h11-state")
        // A filler adds a held clip while a sync is pulling: the sync must not write its older state over it.
        let filler = MirrorStateStore(library: mirror)
        let store = HookedStore(FileMirrorRecordStore(library: mirror)) {
            try filler.update { $0.heldClips["fg1-copied"] = HeldClip(clipId: "fg1-copied", relativePath: "MAY-26/NEW.MOV", sha256: "ab", bytes: 2) }
        }
        let sync = MirrorSync(mirrorLibrary: mirror, libraryId: "lib_1", locationId: "loc_mirrorzzzzzzzzzzzzzzzzzzzz", deviceId: "dev_m", mirrorStore: store)
        _ = try sync.applyBaseChanges([clip("fg1-pulled", rev: 3)], latestRev: 3)
        let state = try sync.stateStore.load()
        XCTAssertEqual(state.lastBaseRev, 3)
        XCTAssertNotNil(state.heldClips["fg1-copied"], "the filler's held clip must survive the sync")

        // Two stores on the same file, many updates at once: none lost.
        let other = MirrorStateStore(library: mirror)
        DispatchQueue.concurrentPerform(iterations: 40) { index in
            _ = try? (index.isMultiple(of: 2) ? filler : other).update {
                $0.heldClips["fg1-\(index)"] = HeldClip(clipId: "fg1-\(index)", relativePath: "C/\(index).MOV", sha256: "ab", bytes: 1)
            }
        }
        XCTAssertEqual(try filler.load().heldClips.count, 41)
    }

    // MARK: - H12. The mirror's store is the catalogue's own records

    func testH12StoreReadsAndWritesTheRecordsOwnVaultFields() throws {
        let library = try makeLibrary("lib-h12")
        let hash = String(repeating: "1", count: 64)
        // As LocationVerifier or the backup catalogue writes it: straight onto the record.
        var record = clip("fg1-h12", rev: 4).record
        record.sha256 = hash
        record.setLocation(ClipLocation(at: "loc_raidzzzzzzzzzzzzzzzzzzzzzz", role: .original, sha256: hash, bytes: 1000, verified: Date()))
        _ = try library.write(record, sidecar: false, revision: .keep)

        let store = FileMirrorRecordStore(library: library)
        let seen = try XCTUnwrap(try store.get(clipId: "fg1-h12"))
        XCTAssertEqual(seen.rev, 4)
        XCTAssertEqual(seen.sha256, hash)
        XCTAssertEqual(seen.locations.map(\.at), ["loc_raidzzzzzzzzzzzzzzzzzzzzzz"])
        XCTAssertNotNil(seen.locations.first?.verified)

        // And what the store writes is on the record.
        var changed = seen
        changed.locations.append(ClipLocation(at: "loc_mirrorzzzzzzzzzzzzzzzzzzzz", role: .original, sha256: hash, bytes: 1000, verified: Date()))
        changed.rev = 9
        try store.put(changed)
        let back = try XCTUnwrap(try library.record("fg1-h12"))
        XCTAssertEqual(back.rev, 9)
        XCTAssertEqual(back.locations?.map(\.at), ["loc_raidzzzzzzzzzzzzzzzzzzzzzz", "loc_mirrorzzzzzzzzzzzzzzzzzzzz"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: library.workspace.appendingPathComponent("mirror/records-meta.json").path))

        // The merge sees a verified copy the verifier recorded: the mirror may evict its copy.
        let applier = JournalApplier(library: library, store: store, masterLocationIds: ["loc_raidzzzzzzzzzzzzzzzzzzzzzz"], deviceLocations: ["dev_m": "loc_mirrorzzzzzzzzzzzzzzzzzzzz"])
        let result = try applier.apply(entries: [entry(1, "fg1-h12", baseRev: 9, .evictLocal(locationId: "loc_mirrorzzzzzzzzzzzzzzzzzzzz"))], from: "dev_m")
        XCTAssertEqual(result.applied, [1])
        XCTAssertEqual(try library.record("fg1-h12")?.locations?.map(\.at), ["loc_raidzzzzzzzzzzzzzzzzzzzzzz"])
    }

    // MARK: - M6. Each copy its own .partial; another run's is never touched

    func testM6EveryCopyHasItsOwnPartial() async throws {
        let source = try makeLibrary("source-m6")
        let hash = try write("m6 bytes", to: source.root.appendingPathComponent("MAY-26/CLIP.MOV"))
        let mirror = try makeLibrary("mirror-m6")
        // Another run, copying the same clip right now, has the old fixed name.
        let folder = mirror.root.appendingPathComponent("MAY-26", isDirectory: true)
        try write("another run's bytes", to: folder.appendingPathComponent(".CLIP.MOV.partial"))

        let seen = Collected()
        let filler = MirrorFiller(mirrorLibrary: mirror, mirrorLocationId: "loc_mirrorzzzzzzzzzzzzzzzzzzzz")
        filler.beforeVerifyPartial = { seen.add($0) }
        let wanted = clip("fg1-m6", path: "MAY-26/CLIP.MOV", sha256: hash, locations: [
            ClipLocation(at: "loc_raidzzzzzzzzzzzzzzzzzzzzzz", role: .original, sha256: hash, bytes: 8, verified: Date()),
        ])
        _ = try await filler.copyClip(wanted, from: source.root)
        XCTAssertEqual(try String(contentsOf: folder.appendingPathComponent(".CLIP.MOV.partial"), encoding: .utf8), "another run's bytes")
        let partial = try XCTUnwrap(seen.urls.first)
        XCTAssertTrue(partial.lastPathComponent.hasPrefix(".CLIP.MOV."))
        XCTAssertTrue(partial.lastPathComponent.hasSuffix(".partial"))
        XCTAssertNotEqual(partial.lastPathComponent, ".CLIP.MOV.partial")

        // A second copy (the first one gone) takes another name.
        try FileManager.default.removeItem(at: folder.appendingPathComponent("CLIP.MOV"))
        _ = try await filler.copyClip(wanted, from: source.root)
        XCTAssertEqual(seen.urls.count, 2)
        XCTAssertNotEqual(seen.urls[0].lastPathComponent, seen.urls[1].lastPathComponent)
        XCTAssertEqual(names(in: folder), [".CLIP.MOV.partial", "CLIP.MOV", "CLIP.MOV.findgood.json"])
    }

    // MARK: - M7. Applied only once its effects are saved; a mirror evicts only its own copy

    func testM7NeedsALookIsSavedBeforeTheEntryCountsAsApplied() throws {
        let base = try makeLibrary("base-m7")
        let store = FileMirrorRecordStore(library: base)
        try store.put(clip("fg1-kvr", review: .keep, rev: 1))
        let applier = JournalApplier(library: base, store: store)
        try FileManager.default.createDirectory(at: base.workspace.appendingPathComponent("mirror", isDirectory: true), withIntermediateDirectories: true)
        let reject = [entry(1, "fg1-kvr", baseRev: 1, .setReview(decision: "reject"))]

        // `.findgood` read-only: needs-a-look.json can't be written (the applier's own state, in `mirror/`, could).
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: base.workspace.path)
        XCTAssertThrowsError(try applier.apply(entries: reject, from: "dev_m"))
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: base.workspace.path)

        let retried = try applier.apply(entries: reject, from: "dev_m")
        XCTAssertEqual(retried.skippedDuplicates, [], "an entry whose Needs a look was never saved hasn't been applied")
        XCTAssertEqual(try applier.loadNeedsALook().map(\.entrySeq), [1])
    }

    func testM7DeleteRequestsAreSavedBeforeTheEntryCountsAsApplied() throws {
        let base = try makeLibrary("base-m7-delete")
        let store = FileMirrorRecordStore(library: base)
        try store.put(clip("fg1-del", rev: 1))
        let applier = JournalApplier(library: base, store: store)
        let request = [entry(1, "fg1-del", baseRev: 1, .requestDelete(reason: "blurry"))]

        // The write of pending-deletes.json fails (a full drive, a crash): nothing counts as applied.
        applier.beforeSave = { url in
            if url == applier.pendingDeletesURL { throw FindGoodError.invalid("disk full") }
        }
        XCTAssertThrowsError(try applier.apply(entries: request, from: "dev_m"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: applier.stateURL.path), "the applied seq must not be saved first")
        applier.beforeSave = nil

        let retried = try applier.apply(entries: request, from: "dev_m")
        XCTAssertEqual(retried.applied, [1])
        XCTAssertEqual(try applier.loadPendingDeletes().map(\.clipId), ["fg1-del"])
        XCTAssertNotNil(try store.get(clipId: "fg1-del"), "a delete request never deletes")
    }

    func testM7AMirrorEvictsOnlyItsOwnCopy() throws {
        let base = try makeLibrary("base-m7-evict")
        try registerMasterAndDrive(in: base)
        let store = FileMirrorRecordStore(library: base)
        let hash = String(repeating: "7", count: 64)
        try store.put(clip("fg1-m7", sha256: hash, locations: [
            ClipLocation(at: "loc_raidzzzzzzzzzzzzzzzzzzzzzz", role: .original, sha256: hash, bytes: 10, verified: Date()),
            ClipLocation(at: "loc_drivezzzzzzzzzzzzzzzzzzzzz", role: .original, sha256: hash, bytes: 10, verified: Date()),
            ClipLocation(at: "loc_azzzzzzzzzzzzzzzzzzzzzzzzz", role: .original, sha256: hash, bytes: 10, verified: Date()),
            ClipLocation(at: "loc_bzzzzzzzzzzzzzzzzzzzzzzzzz", role: .original, sha256: hash, bytes: 10, verified: Date()),
        ]))
        let applier = JournalApplier(library: base, store: store, deviceLocations: ["dev_a": "loc_azzzzzzzzzzzzzzzzzzzzzzzzz", "dev_b": "loc_bzzzzzzzzzzzzzzzzzzzzzzzzz"])
        let result = try applier.apply(entries: [
            entry(1, "fg1-m7", baseRev: 1, device: "dev_a", .evictLocal(locationId: "loc_bzzzzzzzzzzzzzzzzzzzzzzzzz")),
            entry(2, "fg1-m7", baseRev: 1, device: "dev_a", .evictLocal(locationId: "loc_drivezzzzzzzzzzzzzzzzzzzzz")),
            entry(3, "fg1-m7", baseRev: 1, device: "dev_a", .evictLocal(locationId: "loc_azzzzzzzzzzzzzzzzzzzzzzzzz")),
        ], from: "dev_a", mirrorLocationId: "loc_bzzzzzzzzzzzzzzzzzzzzzzzzz")
        XCTAssertEqual(result.refused.map(\.seq), [1, 2])
        XCTAssertEqual(result.applied, [3])
        XCTAssertEqual(try store.get(clipId: "fg1-m7")?.locations.map(\.at), ["loc_raidzzzzzzzzzzzzzzzzzzzzzz", "loc_drivezzzzzzzzzzzzzzzzzzzzz", "loc_bzzzzzzzzzzzzzzzzzzzzzzzzz"])
    }
}

private final class Collected: @unchecked Sendable {
    private let lock = NSLock()
    private var all: [URL] = []
    func add(_ url: URL) { lock.withLock { all.append(url) } }
    var urls: [URL] { lock.withLock { all } }
}

/// A store that runs `onPut` before each record a sync puts (to stand in for another writer meanwhile).
private final class HookedStore: MirrorRecordStore, @unchecked Sendable {
    let inner: MirrorRecordStore
    let onPut: () throws -> Void
    init(_ inner: MirrorRecordStore, onPut: @escaping () throws -> Void) { self.inner = inner; self.onPut = onPut }
    func get(clipId: String) throws -> VaultClipRecord? { try inner.get(clipId: clipId) }
    func put(_ record: VaultClipRecord) throws { try onPut(); try inner.put(record) }
    func commit(_ record: VaultClipRecord) throws -> VaultClipRecord { try inner.commit(record) }
    func all() throws -> [VaultClipRecord] { try inner.all() }
    func changes(since rev: Int) throws -> [VaultClipRecord] { try inner.changes(since: rev) }
    func nextRev() throws -> Int { try inner.nextRev() }
    func latestRev() throws -> Int { try inner.latestRev() }
}
