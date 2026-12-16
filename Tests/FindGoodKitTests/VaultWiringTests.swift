import XCTest
@testable import FindGoodKit

/// The joins between the vault's parts: revisions only where the base counts, the older side stores carried into core's
/// fields, 360 recordings moved as whole bundles, backup state kept off the master. Temporary folders only.
final class VaultWiringTests: XCTestCase {
    var scratch: URL!

    override func setUpWithError() throws {
        scratch = FileManager.default.temporaryDirectory.appendingPathComponent("vault-wiring-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let scratch { try? FileManager.default.removeItem(at: scratch) }
    }

    func library(_ name: String) throws -> Library {
        let library = Library(root: scratch.appendingPathComponent(name, isDirectory: true))
        try library.label(.broll, name: name)
        return library
    }

    func record(_ id: String, path: String = "MAY-26/BOM-KUL/IMG_1.MOV", root: String = "/master") -> ClipRecord {
        ClipRecord(id: id, source: .init(root: root, relativePath: path, byteSize: 10, modified: Date(timeIntervalSince1970: 1_790_000_000)))
    }

    @discardableResult
    func write(_ url: URL, _ text: String) throws -> URL {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
        return url
    }

    // MARK: Revisions

    func testRevisionsAreCountedOnlyInTheFolderTheBaseClaimed() throws {
        let base = try library("Base")
        try base.save(record("fg1-a"))
        XCTAssertNil(try base.record("fg1-a")?.rev, "nothing counts before a base claims the library")
        try base.claimRevisions()

        var clip = try XCTUnwrap(try base.record("fg1-a"))
        clip.rating = 4
        let first = try base.write(clip)
        XCTAssertEqual(first.rev, 1)
        // Saving the same again (even holding an older rev) changes nothing and gives no revision.
        clip.rev = nil
        XCTAssertEqual(try base.write(clip).rev, 1)
        XCTAssertEqual(base.revisionCounter()?.rev, 1)
        clip.rating = 5
        XCTAssertEqual(try base.write(clip).rev, 2)
        XCTAssertEqual(base.latestRevision(), 2)

        // A copy of the folder on another drive (a mirror made by copying) never counts: revisions stay the base's.
        let copy = scratch.appendingPathComponent("Copy", isDirectory: true)
        try FileManager.default.copyItem(at: base.root, to: copy)
        let mirror = Library(root: copy)
        XCTAssertNil(mirror.revisionCounter())
        var there = try XCTUnwrap(try mirror.record("fg1-a"))
        there.rating = 1
        XCTAssertEqual(try mirror.write(there).rev, 2)
        XCTAssertEqual(base.revisionCounter()?.rev, 2)
        // The base's own counter carries on above a floor (an older change feed).
        try base.claimRevisions(floor: 40)
        clip = try XCTUnwrap(try base.record("fg1-a"))
        clip.rating = 3
        XCTAssertEqual(try base.write(clip).rev, 41)
        // The feed from 0 lists every record; from a revision, only what changed after it.
        XCTAssertEqual(base.records(changedSince: 0).map(\.id), ["fg1-a"])
        XCTAssertTrue(base.records(changedSince: 41).isEmpty)
    }

    func testSidecarsNeverCarryRevisionsOrLocations() throws {
        let base = try library("Base")
        try base.claimRevisions()
        var clip = record("fg1-s", root: base.root.path)
        clip.library = .init(relativePath: "MAY-26/IMG_1.MOV", copiedAt: Date(timeIntervalSince1970: 1_790_000_000))
        clip.sha256 = String(repeating: "a", count: 64)
        clip.setLocation(ClipLocation(at: "loc_x", role: .original, sha256: clip.sha256, bytes: 10, verified: Date()))
        let saved = try base.write(clip)
        XCTAssertEqual(saved.rev, 1)
        let sidecar = try String(contentsOf: base.root.appendingPathComponent("MAY-26/IMG_1.MOV.findgood.json"), encoding: .utf8)
        XCTAssertTrue(sidecar.contains(String(repeating: "a", count: 64)))
        XCTAssertFalse(sidecar.contains("\"rev\""))
        XCTAssertFalse(sidecar.contains("\"locations\""))
    }

    // MARK: Older side stores

    func testTheMirrorsOldSideStoreMovesIntoTheRecords() throws {
        let base = try library("Base")
        try base.save(record("fg1-m"))
        try base.save(record("fg1-n", path: "MAY-26/IMG_2.MOV"))
        let hash = String(repeating: "c", count: 64)
        let meta = """
        {"schema": "findgood.mirror-meta.v1", "lastRev": 12, "records": {
          "fg1-m": {"rev": 7, "sha256": "\(hash)", "locations": [{"at": "loc_raid", "role": "original", "sha256": "\(hash)", "bytes": 10,
                     "verified": "2026-12-01T10:00:00Z"}], "onlyCopy": false, "extraTags": ["wing"]},
          "fg1-n": {"rev": 12, "locations": [], "onlyCopy": true, "extraTags": []}}}
        """
        let store = FileMirrorRecordStore(library: base)
        try write(store.metaURL, meta)

        let moved = try XCTUnwrap(try store.get(clipId: "fg1-m"))
        XCTAssertEqual(moved.rev, 7)
        XCTAssertEqual(moved.sha256, hash)
        XCTAssertEqual(moved.locations.map(\.at), ["loc_raid"])
        XCTAssertEqual(moved.extraTags, ["wing"], "tags for an unclassified clip wait for its classification")
        // On the record itself now, in the catalogue only.
        XCTAssertEqual(try base.record("fg1-m")?.rev, 7)
        XCTAssertEqual(try base.record("fg1-n")?.rev, 12)
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.metaURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: store.metaURL.appendingPathExtension("old").path))
        // A base write from here gives the library's next revision.
        var clip = moved
        clip.record.rating = 2
        XCTAssertEqual(try store.commit(clip).rev, 13)
    }

    func testAnOldHomeBaseStateFolderIsPickedUp() throws {
        let base = try library("Base")
        let state = scratch.appendingPathComponent("state", isDirectory: true)
        try write(state.appendingPathComponent("changes-state.json"), #"{"rev": 40, "seen": {}}"#)
        try write(state.appendingPathComponent("changes.jsonl"), #"{"rev": 38, "at": "2026-12-10T10:00:00Z", "libraryId": "lib_x", "clipId": "fg1-a", "what": "added"}"# + "\n")
        try write(state.appendingPathComponent("hashes.json"), "{}")
        let floor = VaultStateMigration.run(stateFolder: state, libraries: [base])
        XCTAssertEqual(floor, 40)
        for name in ["changes-state.json", "changes.jsonl", "hashes.json"] {
            XCTAssertFalse(FileManager.default.fileExists(atPath: state.appendingPathComponent(name).path), name)
            XCTAssertTrue(FileManager.default.fileExists(atPath: state.appendingPathComponent(name + ".old").path), name)
        }
        try base.claimRevisions(floor: floor)
        try base.save(record("fg1-z"))
        XCTAssertEqual(try base.record("fg1-z")?.rev, 41, "a mirror that followed the old feed misses nothing")
    }

    func testABackupLedgerLeftOnTheMasterIsCarriedOverAndNeverWritten() throws {
        let master = scratch.appendingPathComponent("RAID/RawFootage", isDirectory: true)
        try FileManager.default.createDirectory(at: master, withIntermediateDirectories: true)
        var old = BackupLedger(locationId: VaultID.make("loc"), remote: "gdrive:FlightFormula/RawFootage", folders: [""])
        old.entries["MAY-26/IMG_1.MOV"] = BackupLedgerEntry(relativePath: "MAY-26/IMG_1.MOV", bytes: 10, localSha256: "x", remoteSha256: "x",
                                                            verifiedAt: Date(), state: .verified, updatedAt: Date())
        let oldStore = BackupLedgerStore(directory: BackupLedgerStore.oldDirectory(masterRoot: master))
        try oldStore.saveLedger(old)
        let before = try Data(contentsOf: oldStore.ledgerURL)

        let state = scratch.appendingPathComponent("state", isDirectory: true)
        let located = BackupLedgerStore.locate(masterRoot: master, remote: "gdrive:FlightFormula/RawFootage", locationId: nil, stateFolder: state)
        XCTAssertEqual(located.locationId, old.locationId)
        XCTAssertEqual(located.store.backupDirectory.path, state.appendingPathComponent("backup/\(old.locationId)").standardizedFileURL.path)
        XCTAssertEqual(located.store.loadLedger()?.entries.keys.sorted(), ["MAY-26/IMG_1.MOV"])
        XCTAssertEqual(located.store.loadLedger()?.masterRoot, master.standardizedFileURL.path)
        XCTAssertEqual(try Data(contentsOf: oldStore.ledgerURL), before, "the master's copy is left exactly as it was")
        // Found again by master and remote alone.
        XCTAssertEqual(BackupLedgerStore.locate(masterRoot: master, remote: nil, locationId: nil, stateFolder: state).locationId, old.locationId)
    }

    // MARK: 360 recordings move whole

    func test360RecordingIsFilledAndEvictedAsItsWholeBundle() async throws {
        let source = scratch.appendingPathComponent("RAID", isDirectory: true)
        let mirror = try library("Mirror")
        let folder = "MAY-26/BOM-KUL/X4"
        let names = ["VID_20260512_101500_00_001.insv", "VID_20260512_101500_10_001.insv", "LRV_20260512_101500_01_001.lrv"]
        var members: [CaptureBundle.Member] = []
        for (index, name) in names.enumerated() {
            let url = try write(source.appendingPathComponent("\(folder)/\(name)"), String(repeating: "\(index)", count: 2_000 + index))
            members.append(.init(relativePath: "\(folder)/\(name)", role: index == 0 ? .primary : index == 1 ? .lens : .preview,
                                 bytes: Int64(2_000 + index), sha256: try ContentHash.digest(of: url).sha256))
        }
        var clip = record("fg1-360", path: "\(folder)/\(names[0])", root: source.path)
        var facts = Facts(version: Facts.currentVersion, camera: "X4", month: nil, day: nil, orientation: .unknown, slowMotion: false,
                          routeAirports: [], gpsPlace: nil, sun: nil, speech: nil, visual: nil)
        facts.capture360 = Capture360(bundle: CaptureBundle(id: members[0].relativePath, kind: .insta360, members: members))
        clip.facts = facts
        let hash = members[0].sha256!
        clip.sha256 = hash
        clip.setLocation(ClipLocation(at: "loc_raid", role: .original, sha256: hash, bytes: 2_000, verified: Date()))
        let vault = VaultClipRecord(record: clip)

        // A missing member: nothing of the recording appears on the mirror.
        try FileManager.default.moveItem(at: source.appendingPathComponent("\(folder)/\(names[2])"), to: scratch.appendingPathComponent("aside.lrv"))
        let trash = Trashed()
        let filler = MirrorFiller(mirrorLibrary: mirror, mirrorLocationId: "loc_mirror", trashFile: { trash.add($0); return $0 })
        do {
            _ = try await filler.copyClip(vault, from: source)
            XCTFail("A 360 recording missing a file must not be copied in part")
        } catch {}
        XCTAssertFalse(names.contains { FileManager.default.fileExists(atPath: mirror.root.appendingPathComponent("\(folder)/\($0)").path) })

        // Whole: every file copied, checked, then the sidecar.
        try FileManager.default.moveItem(at: scratch.appendingPathComponent("aside.lrv"), to: source.appendingPathComponent("\(folder)/\(names[2])"))
        let outcome = try await filler.copyClip(vault, from: source)
        XCTAssertEqual(outcome, .copied(sha256: hash, bytes: 6_003))
        for (index, name) in names.enumerated() {
            XCTAssertEqual(try ContentHash.digest(of: mirror.root.appendingPathComponent("\(folder)/\(name)")).sha256, members[index].sha256, name)
        }
        XCTAssertEqual(try filler.stateStore.load().heldClips["fg1-360"]?.bytes, 6_003)
        XCTAssertTrue(FileManager.default.fileExists(atPath: mirror.root.appendingPathComponent("\(folder)/\(names[0]).findgood.json").path))
        // Again: already there, nothing copied.
        let again = try await filler.copyClip(vault, from: source)
        XCTAssertEqual(again, .alreadyPresent(sha256: hash))

        // Evicted whole (the RAID's verified copy makes it safe): every file goes to the Trash, never removed.
        let evicted = try filler.evict(clip: vault)
        guard case .evicted = evicted else { return XCTFail("\(evicted)") }
        XCTAssertEqual(Set(trash.urls.map(\.lastPathComponent)), Set(names + ["\(names[0]).findgood.json"]))
    }
}

private final class Trashed: @unchecked Sendable {
    private let lock = NSLock()
    private var all: [URL] = []
    func add(_ url: URL) { lock.withLock { all.append(url) } }
    var urls: [URL] { lock.withLock { all } }
}
