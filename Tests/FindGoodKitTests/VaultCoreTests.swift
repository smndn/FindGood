import XCTest
import CryptoKit
@testable import FindGoodKit

/// The vault's identity and locations core (docs/VAULT.md): library ids and old names, the locations registry, the
/// clip record's new fields and the sidecar rule, full-file hashing, verifying copies, routes, and `vault-init`.
/// Every library, drive and file here is a temp folder; no real drive is looked at.
final class VaultCoreTests: XCTestCase {
    var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("findgood-vault-core-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDown() {
        LibraryStore.shared.forget()
        RecordIndex.shared.flush()
        try? FileManager.default.removeItem(at: root)
    }

    // MARK: Helpers

    let past = Date(timeIntervalSince1970: 1_700_000_000)

    @discardableResult
    func write(_ data: Data, _ url: URL) throws -> URL {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url)
        return url
    }

    /// Bytes that differ from file to file.
    func bytes(_ count: Int, seed: UInt8) -> Data { Data((0..<count).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ Int(seed)) }) }

    func setModified(_ url: URL, _ date: Date) throws { try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path) }
    /// From the file system each time (a URL keeps the resource values it read, so a date seen once would stick).
    func modified(_ url: URL) -> Date? { (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date }

    /// Every file and folder under `folder` (hidden ones too), with size, date and a hash of the bytes.
    func tree(_ folder: URL) -> [String: String] {
        var out: [String: String] = [:]
        let walker = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey])
        while let url = walker?.nextObject() as? URL {
            let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey])
            let path = String(url.standardizedFileURL.path.dropFirst(folder.standardizedFileURL.path.count))
            if values?.isDirectory == true { out[path] = "folder \(values?.contentModificationDate?.timeIntervalSince1970 ?? 0)"; continue }
            let hash = (try? Data(contentsOf: url)).map { ContentHash.hex(SHA256.hash(data: $0)) } ?? "?"
            out[path] = "\(values?.fileSize ?? -1) \(values?.contentModificationDate?.timeIntervalSince1970 ?? 0) \(hash)"
        }
        return out
    }

    func record(_ id: String, path: String, sourceRoot: String, size: Int64, copied: Bool = true, duration: Double? = nil) -> ClipRecord {
        var record = ClipRecord(id: id, source: .init(root: sourceRoot, relativePath: path, byteSize: size, modified: past))
        if copied { record.library = .init(relativePath: path, copiedAt: past) }
        if let duration { record.media = .init(durationSeconds: duration, width: 1920, height: 1080) }
        return record
    }

    func json(_ url: URL) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
    }

    // MARK: Library identity

    func testAnOldLibraryJSONStillReads() throws {
        let library = Library(root: root.appendingPathComponent("Old"))
        try write(Data(#"{"schema":"findgood.library.v1","kind":"broll","name":"B-Roll","created":"2026-05-01T00:00:00Z"}"#.utf8), library.infoURL)
        let info = try XCTUnwrap(library.info())
        XCTAssertEqual(info.kind, .broll)
        XCTAssertEqual(info.name, "B-Roll")
        XCTAssertNil(info.id)
        XCTAssertNil(info.org)
        XCTAssertNil(info.formerNames)

        // CutGood's Music label: only schema, kind and name.
        let music = Library(root: root.appendingPathComponent("Music"))
        try write(Data(#"{"schema":"findgood.library.v1","kind":"music","name":"Music"}"#.utf8), music.infoURL)
        XCTAssertEqual(music.info()?.kind, .music)
        XCTAssertNil(music.info()?.id)

        // A vault label reads back whole.
        let vault = Library(root: root.appendingPathComponent("Vault"))
        let id = VaultID.make("lib")
        try write(Data(#"{"schema":"findgood.library.v1","kind":"broll","name":"Flight Formula B-roll","id":"\#(id)","org":{"name":"Flight Formula"},"formerNames":["B-Roll"]}"#.utf8), vault.infoURL)
        let read = try XCTUnwrap(vault.info())
        XCTAssertEqual(read.id, id)
        XCTAssertEqual(read.org, OrgRef(name: "Flight Formula"))
        XCTAssertEqual(read.formerNames, ["B-Roll"])
        XCTAssertTrue(read.isNamed("B-Roll"))
        XCTAssertTrue(read.isNamed("Flight Formula B-roll"))
        XCTAssertFalse(read.isNamed("Overlay"))

        // An id in a shape this FindGood can't read makes the file unreadable: left alone, never given a second id.
        let odd = Library(root: root.appendingPathComponent("Odd"))
        try write(Data(#"{"schema":"findgood.library.v1","kind":"broll","name":"B","id":42}"#.utf8), odd.infoURL)
        let before = try Data(contentsOf: odd.infoURL)
        XCTAssertNil(odd.info())
        XCTAssertThrowsError(try odd.ensureIdentity())
        XCTAssertThrowsError(try odd.rename(to: "C"))
        XCTAssertEqual(try Data(contentsOf: odd.infoURL), before)
    }

    func testReadingNeverWrites() throws {
        // A library from before library.json: a catalog only.
        let legacy = Library(root: root.appendingPathComponent("Legacy"))
        try legacy.prepare()
        try legacy.save(record("fg1-aaaa", path: "MAY-26/a.mov", sourceRoot: "/raid", size: 10, copied: false))
        let legacyTree = tree(legacy.root)
        XCTAssertEqual(legacy.info()?.kind, .broll)
        XCTAssertNil(legacy.info()?.id, "reading never makes an id")
        XCTAssertEqual(try legacy.locations(), LocationRegistry())
        XCTAssertFalse(FileManager.default.fileExists(atPath: legacy.infoURL.path))
        XCTAssertEqual(tree(legacy.root), legacyTree)

        // A labelled library from before the vault.
        let old = Library(root: root.appendingPathComponent("Old"))
        try old.prepare()
        try write(Data(#"{"schema":"findgood.library.v1","kind":"broll","name":"B-Roll","created":"2026-05-01T00:00:00Z"}"#.utf8), old.infoURL)
        try setModified(old.infoURL, past)
        let oldTree = tree(old.root)
        for _ in 0..<3 { XCTAssertNil(old.info()?.id) }
        _ = try old.locations()
        XCTAssertEqual(tree(old.root), oldTree)
    }

    func testEnsureIdentityWritesOnceAndKeepsTheId() throws {
        let library = Library(root: root.appendingPathComponent("Lib"))
        try library.prepare()
        try write(Data(#"{"schema":"findgood.library.v1","kind":"broll","name":"B-Roll","created":"2026-05-01T00:00:00Z"}"#.utf8), library.infoURL)
        let info = try library.ensureIdentity()
        let id = try XCTUnwrap(info.id)
        XCTAssertTrue(VaultID.isValid(id, prefix: "lib"), id)
        XCTAssertEqual(library.info()?.id, id, "written")
        XCTAssertEqual(library.info()?.name, "B-Roll")
        XCTAssertEqual(library.info()?.created, ISO8601DateFormatter().date(from: "2026-05-01T00:00:00Z"), "the rest kept")

        // Once: a second call doesn't write.
        try setModified(library.infoURL, past)
        XCTAssertEqual(try library.ensureIdentity().id, id)
        XCTAssertEqual(modified(library.infoURL), past)
        XCTAssertFalse(FileManager.default.fileExists(atPath: library.infoURL.path + ".lock"), "no lock file left")

        // label keeps it, and gives one to a new library.
        XCTAssertEqual(try library.label(.broll).id, id)
        XCTAssertEqual(modified(library.infoURL), past, "an unchanged label isn't rewritten")
        let fresh = Library(root: root.appendingPathComponent("Fresh"))
        let labelled = try fresh.label(.overlay, name: "Overlay")
        XCTAssertTrue(VaultID.isValid(try XCTUnwrap(labelled.id), prefix: "lib"))
        XCTAssertNotEqual(labelled.id, id)

        // A folder from before library.json is labelled B-roll as it reads.
        let legacy = Library(root: root.appendingPathComponent("Legacy"))
        try legacy.prepare()
        let given = try legacy.ensureIdentity()
        XCTAssertEqual(given.kind, .broll)
        XCTAssertEqual(given.name, "Legacy")
        XCTAssertEqual(legacy.info()?.id, given.id)

        // Not a library: refused, nothing made.
        let empty = root.appendingPathComponent("Empty")
        try FileManager.default.createDirectory(at: empty, withIntermediateDirectories: true)
        XCTAssertThrowsError(try Library(root: empty).ensureIdentity())
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: empty.path), [])
    }

    func testTwoAtOnceMakeOneId() throws {
        let library = Library(root: root.appendingPathComponent("Race"))
        try library.label(.broll)
        // Strip the id label() gave, as a pre-vault file.
        try write(Data(#"{"schema":"findgood.library.v1","kind":"broll","name":"Race"}"#.utf8), library.infoURL)
        var ids = [String?](repeating: nil, count: 8)
        let lock = NSLock()
        DispatchQueue.concurrentPerform(iterations: 8) { n in
            let id = try? library.ensureIdentity().id
            lock.withLock { ids[n] = id }
        }
        XCTAssertEqual(Set(ids.compactMap { $0 }).count, 1, "\(ids)")
        XCTAssertEqual(library.info()?.id, ids[0])
    }

    func testRenameKeepsFormerNames() throws {
        let library = Library(root: root.appendingPathComponent("B-Roll SSD"))
        let id = try XCTUnwrap(try library.label(.broll, name: "B-Roll").id)
        var info = try library.rename(to: "Flight Formula B-roll")
        XCTAssertEqual(info.name, "Flight Formula B-roll")
        XCTAssertEqual(info.formerNames, ["B-Roll"])
        XCTAssertEqual(info.id, id)
        XCTAssertTrue(library.info()!.isNamed("B-Roll"), "CutGood's broll:B-Roll still resolves")
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent("B-Roll SSD").path), "the folder isn't renamed")

        info = try library.rename(to: "FF B-roll")
        XCTAssertEqual(info.formerNames, ["B-Roll", "Flight Formula B-roll"])
        info = try library.rename(to: "B-Roll")
        XCTAssertEqual(info.name, "B-Roll")
        XCTAssertEqual(info.formerNames, ["Flight Formula B-roll", "FF B-roll"], "a name taken back leaves the list; the one left joins it")
        XCTAssertEqual(library.info(), info)

        // The same name, or a blank one: nothing written.
        try setModified(library.infoURL, past)
        XCTAssertEqual(try library.rename(to: "B-Roll"), info)
        XCTAssertEqual(modified(library.infoURL), past)
        XCTAssertThrowsError(try library.rename(to: "  "))

        // label with a new name keeps the old one too.
        XCTAssertEqual(try library.label(.broll, name: "Simon B-roll").formerNames, ["Flight Formula B-roll", "FF B-roll", "B-Roll"])
        XCTAssertEqual(library.info()?.id, id)

        // An organisation.
        XCTAssertEqual(try library.setOrg(OrgRef(id: "org_1", name: "Flight Formula")).org, OrgRef(id: "org_1", name: "Flight Formula"))
        XCTAssertEqual(library.info()?.org?.name, "Flight Formula")
    }

    // MARK: Clip records

    func testSidecarLeavesOutLocationsAndRev() throws {
        let library = Library(root: root.appendingPathComponent("Lib"))
        try library.label(.broll)
        try write(Data("clip".utf8), library.root.appendingPathComponent("MAY-26/a.mov"))
        var clip = record("fg1-aaaa", path: "MAY-26/a.mov", sourceRoot: "/raid", size: 4)
        clip.sha256 = String(repeating: "ab", count: 32)
        clip.rev = 7
        clip.locations = [ClipLocation(at: "loc_raid", sha256: clip.sha256, bytes: 4, verified: past)]
        try library.save(clip)

        let catalog = try json(library.recordURL(clip.id))
        let sidecarURL = library.root.appendingPathComponent("MAY-26/a.mov.findgood.json")
        let sidecar = try json(sidecarURL)
        XCTAssertEqual(catalog["sha256"] as? String, clip.sha256)
        XCTAssertEqual(catalog["rev"] as? Int, 7)
        XCTAssertEqual((catalog["locations"] as? [Any])?.count, 1)
        XCTAssertEqual(sidecar["sha256"] as? String, clip.sha256, "the sidecar keeps the hash")
        XCTAssertNil(sidecar["locations"], "the sidecar never holds locations")
        XCTAssertNil(sidecar["rev"], "or rev")
        XCTAssertEqual(try FileIO.decoder.decode(ClipRecord.self, from: Data(contentsOf: library.recordURL(clip.id))), clip)

        // A verify pass or a sync changes only locations and rev: the sidecar CutGood watches isn't touched.
        try setModified(sidecarURL, past)
        let sidecarBytes = try Data(contentsOf: sidecarURL)
        clip.locations?.append(ClipLocation(at: "loc_ssd", sha256: clip.sha256, bytes: 4, verified: Date()))
        clip.rev = 8
        try library.save(clip)
        XCTAssertEqual(modified(sidecarURL), past)
        XCTAssertEqual(try Data(contentsOf: sidecarURL), sidecarBytes)
        XCTAssertEqual(try json(library.recordURL(clip.id))["rev"] as? Int, 8)
        try library.save(clip, sidecar: false)
        XCTAssertEqual(modified(sidecarURL), past)

        // The hash is written to the sidecar when it first becomes known.
        clip.sha256 = String(repeating: "cd", count: 32)
        try library.save(clip)
        XCTAssertEqual(try json(sidecarURL)["sha256"] as? String, clip.sha256)

        // A record without the vault fields is written exactly as before: catalog and sidecar the same bytes.
        let plain = record("fg1-bbbb", path: "MAY-26/b.mov", sourceRoot: "/raid", size: 4)
        try write(Data("clip".utf8), library.root.appendingPathComponent("MAY-26/b.mov"))
        try library.save(plain)
        XCTAssertEqual(try Data(contentsOf: library.recordURL(plain.id)), try Data(contentsOf: library.root.appendingPathComponent("MAY-26/b.mov.findgood.json")))

        // Read tolerantly: vault fields in a shape this build can't read are dropped, not the record.
        var raw = try json(library.recordURL(clip.id))
        raw["locations"] = "somewhere"
        raw["rev"] = "seven"
        raw["sha256"] = ["no"]
        let read = try FileIO.decoder.decode(ClipRecord.self, from: JSONSerialization.data(withJSONObject: raw))
        XCTAssertEqual(read.id, clip.id)
        XCTAssertNil(read.locations)
        XCTAssertNil(read.rev)
        XCTAssertNil(read.sha256)
    }

    func testRecordIndexAndSnapshotKeepTheVaultFields() throws {
        let library = Library(root: root.appendingPathComponent("Lib"))
        try library.label(.broll)
        var clip = record("fg1-cccc", path: "MAY-26/c.mov", sourceRoot: "/raid", size: 4, copied: false)
        clip.sha256 = String(repeating: "0f", count: 32)
        clip.rev = 3
        clip.locations = [ClipLocation(at: "loc_raid", sha256: clip.sha256, bytes: 4, verified: past),
                          ClipLocation(at: "loc_drive", path: "Other/c.mov", sha256: clip.sha256, bytes: 4, remoteId: "1AbC")]

        // A row of the record index.
        let light = try RecordIndex.parts(clip).light
        let fromRow = try FileIO.decoder.decode(ClipRecord.self, from: light)
        XCTAssertEqual(fromRow.sha256, clip.sha256)
        XCTAssertEqual(fromRow.rev, 3)
        XCTAssertEqual(fromRow.locations, clip.locations)

        // The snapshot.
        library.writeSnapshot([clip])
        let snapshot = try XCTUnwrap(LibraryStore.readSnapshot(library))
        XCTAssertEqual(snapshot.records[clip.id]?.locations, clip.locations)
        XCTAssertEqual(snapshot.records[clip.id]?.rev, 3)

        // A new process opening the library from its index.
        try library.save(clip)
        _ = library.loadRecords()
        RecordIndex.shared.flush()
        LibraryStore.shared.forget(library)
        let reopened = try XCTUnwrap(library.loadRecords().first { $0.id == clip.id })
        XCTAssertEqual(LibraryStore.shared.stats(library).fromIndex, 1, "read from the index")
        XCTAssertEqual(reopened.sha256, clip.sha256)
        XCTAssertEqual(reopened.rev, 3)
        XCTAssertEqual(reopened.locations, clip.locations)
        XCTAssertTrue(RecordIndex.shared.url(library).lastPathComponent.contains("-v3"), "a cache of its own, never one an older FindGood made")
    }

    // MARK: Hashing and verifying

    func testContentHashOfAKnownFile() throws {
        XCTAssertEqual(try ContentHash.sha256(of: write(Data("abc".utf8), root.appendingPathComponent("abc.txt"))),
                       "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        XCTAssertEqual(try ContentHash.sha256(of: write(Data(), root.appendingPathComponent("empty"))),
                       "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")

        // Across reads: two whole 8 MB reads and a bit.
        let big = bytes(2 * ContentHash.readSize + 5, seed: 7)
        let url = try write(big, root.appendingPathComponent("big.bin"))
        var seen: [(Int64, Int64)] = []
        let digest = try ContentHash.digest(of: url, progress: { seen.append(($0, $1)) })
        XCTAssertEqual(digest.sha256, ContentHash.hex(SHA256.hash(data: big)))
        XCTAssertEqual(digest.bytes, Int64(big.count))
        XCTAssertEqual(seen.map(\.0), [Int64(ContentHash.readSize), Int64(2 * ContentHash.readSize), Int64(big.count)])
        XCTAssertTrue(seen.allSatisfy { $0.1 == Int64(big.count) })

        // Stopped part way.
        var reads = 0
        XCTAssertThrowsError(try ContentHash.sha256(of: url, progress: { _, _ in reads += 1 }, stop: { reads >= 1 })) {
            XCTAssertTrue($0 is CancellationError)
        }
        XCTAssertEqual(reads, 1)

        // Not there, or a folder.
        XCTAssertThrowsError(try ContentHash.sha256(of: root.appendingPathComponent("nothing")))
        XCTAssertThrowsError(try ContentHash.sha256(of: root))
    }

    func testContentHashInTheBackgroundAndCancelled() async throws {
        let big = bytes(3 * ContentHash.readSize, seed: 3)
        let url = try write(big, root.appendingPathComponent("big.bin"))
        let hash = try await ContentHash.sha256(of: url)
        XCTAssertEqual(hash, ContentHash.hex(SHA256.hash(data: big)))

        let task = Task { try await ContentHash.sha256(of: url, progress: { _, _ in Thread.sleep(forTimeInterval: 0.05) }) }
        try await Task.sleep(nanoseconds: 20_000_000)
        task.cancel()
        do { _ = try await task.value; XCTFail("cancelled") } catch { XCTAssertTrue(error is CancellationError, "\(error)") }
    }

    func testVerifierCountsOnlyMatchingBytes() throws {
        let raidRoot = root.appendingPathComponent("LocalRAID/RawFootage", isDirectory: true)
        let ssdRoot = root.appendingPathComponent("TravelSSD/B-roll", isDirectory: true)
        let raid = VaultLocation(name: "LocalRAID", kind: .volume, role: .master, root: raidRoot.path, addOnly: true)
        let ssd = VaultLocation(name: "Travel SSD", kind: .volume, role: .mirror, root: ssdRoot.path)
        let path = "MAY-26/BOM-KUL/X4/clip.mov"
        let original = bytes(3 << 20 + 11, seed: 1)
        let master = try write(original, raidRoot.appendingPathComponent(path))
        try setModified(master, past)
        let id = try Fingerprint.id(of: master, byteSize: Int64(original.count))
        let clip = record(id, path: path, sourceRoot: raidRoot.path, size: Int64(original.count))
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let sha = ContentHash.hex(SHA256.hash(data: original))

        // A mirror copy before the original's hash is known: hashed, noted, doesn't count.
        let copy = try write(original, ssdRoot.appendingPathComponent(path))
        let early = try LocationVerifier.verify(clip, at: ssd, now: now)
        XCTAssertEqual(early.result, .unconfirmed)
        XCTAssertNil(early.entry.verified)
        XCTAssertEqual(early.entry.sha256, sha)
        XCTAssertNil(early.record.sha256)

        // The master's copy, first time: its hash becomes the record's.
        let first = try LocationVerifier.verify(early.record, at: raid, now: now)
        XCTAssertEqual(first.result, .firstHash)
        XCTAssertEqual(first.record.sha256, sha)
        XCTAssertEqual(first.entry.verified, now)
        XCTAssertEqual(first.entry.bytes, Int64(original.count))
        XCTAssertEqual(first.record.verifiedCopies.map(\.at), [raid.id])

        // Now the mirror copy counts.
        let matched = try LocationVerifier.verify(first.record, at: ssd, now: now)
        XCTAssertEqual(matched.result, .matched)
        XCTAssertEqual(matched.entry.verified, now)
        XCTAssertEqual(Set(matched.record.verifiedCopies.map(\.at)), [raid.id, ssd.id])

        // Same size, other bytes: doesn't count, and an earlier verification goes.
        var changed = original
        changed[changed.count - 1] ^= 0xff
        try write(changed, copy)
        let wrong = try LocationVerifier.verify(matched.record, at: ssd, now: now)
        XCTAssertEqual(wrong.result, .mismatched)
        XCTAssertNil(wrong.entry.verified)
        XCTAssertEqual(wrong.entry.sha256, ContentHash.hex(SHA256.hash(data: changed)))
        XCTAssertEqual(wrong.record.verifiedCopies.map(\.at), [raid.id])

        // Another size: not even read.
        try write(original.prefix(100), copy)
        let short = try LocationVerifier.verify(matched.record, at: ssd, now: now)
        XCTAssertEqual(short.result, .mismatched)
        XCTAssertNil(short.entry.sha256)

        // A link to the original is not a copy.
        try FileManager.default.removeItem(at: copy)
        try FileManager.default.createSymbolicLink(at: copy, withDestinationURL: master)
        let link = try LocationVerifier.verify(matched.record, at: ssd, now: now)
        XCTAssertEqual(link.result, .mismatched)
        XCTAssertNil(link.entry.verified)

        // Gone: said so, the record left as it was.
        try FileManager.default.removeItem(at: copy)
        let gone = try LocationVerifier.verify(matched.record, at: ssd, now: now)
        XCTAssertEqual(gone.result, .missing)
        XCTAssertEqual(gone.record, matched.record)

        // A master file that isn't this clip (another fingerprint) never gives the record its hash.
        let impostor = record("fg1-000000000000000000000000", path: path, sourceRoot: raidRoot.path, size: Int64(original.count))
        let refused = try LocationVerifier.verify(impostor, at: raid, now: now)
        XCTAssertEqual(refused.result, .mismatched)
        XCTAssertNil(refused.record.sha256)

        // Never writes media.
        XCTAssertEqual(modified(master), past)
        XCTAssertEqual(try Data(contentsOf: master), original)

        // Not a drive: refused.
        let drive = VaultLocation(name: "Google Drive", kind: .googleDrive, role: .backup, root: "gdrive:FF/RawFootage")
        XCTAssertThrowsError(try LocationVerifier.verify(clip, at: drive))
    }

    // MARK: Locations

    func testLocationsRegistryAndWhatIsAttached() throws {
        let library = Library(root: root.appendingPathComponent("Lib"))
        try library.label(.broll)
        let mounted = root.appendingPathComponent("Volumes", isDirectory: true)
        let raid = VaultLocation(name: "LocalRAID", kind: .volume, role: .master, root: "/Volumes/LocalRAID/FlightFormula/RawFootage",
                                 volumeUUID: "AAAA-1111", addOnly: true)
        let ssd = VaultLocation(name: "Travel SSD", kind: .volume, role: .mirror, root: mounted.appendingPathComponent("Travel SSD/B-roll").path,
                                volumeUUID: "BBBB-2222")
        let loose = VaultLocation(name: "Loose folder", kind: .volume, role: .mirror, root: mounted.appendingPathComponent("Loose").path)
        let off = VaultLocation(name: "Old drive", kind: .volume, role: .backup, root: mounted.appendingPathComponent("Old").path, volumeUUID: "CCCC-3333")
        let gdrive = VaultLocation(name: "Google Drive", kind: .googleDrive, role: .backup, root: "gdrive:FlightFormula/RawFootage")
        let base = VaultLocation(name: "Studio", kind: .base, role: .master, addresses: ["http://studio.local:7788"])

        var registry = LocationRegistry()
        for location in [raid, ssd, loose, off, gdrive, base] { registry.upsert(location) }
        var renamed = loose
        renamed.name = "Loose"
        registry.upsert(renamed)
        XCTAssertEqual(registry.locations.count, 6)
        XCTAssertEqual(registry.location(loose.id)?.name, "Loose")
        XCTAssertEqual(registry.master?.id, raid.id)
        XCTAssertTrue(try library.saveLocations(registry))
        XCTAssertFalse(try library.saveLocations(registry), "unchanged: not written again")
        XCTAssertEqual(try library.locations(), registry)
        XCTAssertEqual(try json(library.locationsURL)["schema"] as? String, "findgood.locations.v1")

        // The RAID came up as "LocalRAID 1"; the SSD is where it was; the loose folder exists; the old drive is off.
        let raidNow = mounted.appendingPathComponent("LocalRAID 1", isDirectory: true)
        for folder in [raidNow.appendingPathComponent("FlightFormula/RawFootage"), mounted.appendingPathComponent("Travel SSD/B-roll"),
                       mounted.appendingPathComponent("Loose"), mounted.appendingPathComponent("Old")] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        let travel = mounted.appendingPathComponent("Travel SSD").path
        let volumes = VolumeLookup(
            mountPoint: { ["AAAA-1111": raidNow][$0] },
            uuidOfVolume: { path in
                if path.hasPrefix(travel) { return "BBBB-2222" }
                if path.hasPrefix(mounted.appendingPathComponent("Old").path) { return "DDDD-4444" } // another drive at that path
                return nil
            },
            // Only this test's folders: never a real drive.
            exists: { [root] path in path.hasPrefix(root!.path) && FileManager.default.fileExists(atPath: path) })
        let attached = Dictionary(uniqueKeysWithValues: registry.attached(volumes: volumes).map { ($0.location.id, $0.root.path) })
        XCTAssertEqual(attached[raid.id], raidNow.appendingPathComponent("FlightFormula/RawFootage").standardizedFileURL.path, "found by its UUID")
        XCTAssertEqual(attached[ssd.id], ssd.root)
        XCTAssertEqual(attached[loose.id], loose.root, "no UUID: its folder is there")
        XCTAssertNil(attached[off.id], "another drive sits at its path")
        XCTAssertNil(attached[gdrive.id])
        XCTAssertNil(attached[base.id])
        XCTAssertEqual(LocationRegistry.onVolume("/Volumes/LocalRAID/FlightFormula/RawFootage"), "FlightFormula/RawFootage")
        XCTAssertEqual(LocationRegistry.onVolume("/Users/simon/Movies"), "Users/simon/Movies")

        // One from a newer FindGood, or not a registry: refused, left alone.
        try write(Data(#"{"schema":"findgood.locations.v9","locations":[]}"#.utf8), library.locationsURL)
        XCTAssertThrowsError(try library.locations())
        try write(Data("nope".utf8), library.locationsURL)
        XCTAssertThrowsError(try library.locations())
    }

    func testPathsThatLeaveTheLocationAreRefused() throws {
        let ssd = VaultLocation(name: "Travel SSD", kind: .volume, role: .mirror, root: "/Volumes/Travel SSD/B-roll")
        var clip = record("fg1-dddd", path: "MAY-26/a.mov", sourceRoot: "/raid", size: 1)
        XCTAssertEqual(try ssd.url(for: clip).path, "/Volumes/Travel SSD/B-roll/MAY-26/a.mov")
        XCTAssertEqual(try ssd.url(for: clip, root: URL(fileURLWithPath: "/Volumes/Travel SSD 1/B-roll")).path, "/Volumes/Travel SSD 1/B-roll/MAY-26/a.mov")
        clip.setLocation(ClipLocation(at: ssd.id, path: "Renamed/a.mov"))
        XCTAssertEqual(try ssd.url(for: clip).path, "/Volumes/Travel SSD/B-roll/Renamed/a.mov", "the location's own path wins")

        for bad in ["../a.mov", "MAY-26/../../etc/passwd", "/etc/passwd", "~/a.mov", "", "a/..", "a\0b"] {
            clip.setLocation(ClipLocation(at: ssd.id, path: bad))
            XCTAssertThrowsError(try ssd.url(for: clip), bad)
            XCTAssertFalse(VaultPath.isSafe(bad), bad)
        }
        var escaping = record("fg1-eeee", path: "../../outside.mov", sourceRoot: "/raid", size: 1)
        XCTAssertThrowsError(try ssd.url(for: escaping))
        escaping.source.relativePath = "/abs/outside.mov"
        XCTAssertThrowsError(try ssd.url(for: escaping))
        XCTAssertTrue(VaultPath.isSafe("MAY-26/..a.mov"))
        XCTAssertTrue(VaultPath.isSafe("a/./b.mov"))

        XCTAssertThrowsError(try VaultLocation(name: "Google Drive", kind: .googleDrive, role: .backup, root: "gdrive:FF").url(for: clip))
        XCTAssertThrowsError(try VaultLocation(name: "No folder", kind: .volume, role: .mirror).url(for: record("fg1-ffff", path: "a", sourceRoot: "/", size: 1)))
    }

    // MARK: Routes

    let raid = VaultLocation(id: "loc_raid", name: "LocalRAID", kind: .volume, role: .master, root: "/Volumes/LocalRAID/FF", addOnly: true)
    let ssd = VaultLocation(id: "loc_ssd", name: "Travel SSD", kind: .volume, role: .mirror, root: "/Volumes/Travel SSD/B-roll")
    let gdrive = VaultLocation(id: "loc_gdrive", name: "Google Drive", kind: .googleDrive, role: .backup, root: "gdrive:FF/RawFootage")
    let base = VaultLocation(id: "loc_base", name: "Studio", kind: .base, role: .master, addresses: ["http://studio.local:7788", "http://studio.tailnet:7788"])

    func routed(_ at: [String], sha: String? = "aa", mismatched: Set<String> = []) -> ClipRecord {
        var clip = record("fg1-route", path: "MAY-26/BOM/X4/clip.mov", sourceRoot: "/Volumes/LocalRAID/FF", size: 1_000_000_000, duration: 100)
        clip.sha256 = sha
        for id in at { clip.setLocation(ClipLocation(at: id, sha256: mismatched.contains(id) ? "bb" : sha, verified: mismatched.contains(id) ? nil : past)) }
        return clip
    }

    func attachedHere(_ locations: VaultLocation...) -> [AttachedLocation] {
        locations.map { AttachedLocation(location: $0, root: URL(fileURLWithPath: $0.root!, isDirectory: true)) }
    }

    func testRoutesFastestFirst() throws {
        let all = [raid, ssd, gdrive, base]
        let clip = routed([raid.id, ssd.id, gdrive.id])

        // Never measured: local, then base, then drive.
        var choice = RoutePlanner.routes(for: clip, locations: all, attached: attachedHere(ssd), baseReachable: true, driveAvailable: true)
        XCTAssertEqual(choice.routes.map(\.kind), [.local, .base, .drive])
        XCTAssertNil(choice.unavailable)
        XCTAssertEqual(choice.clipId, clip.id)
        XCTAssertEqual(choice.routes[0].address, "/Volumes/Travel SSD/B-roll/MAY-26/BOM/X4/clip.mov")
        XCTAssertEqual(choice.routes[1].address, "http://studio.local:7788", "LAN first")
        XCTAssertEqual(choice.routes[2].address, "gdrive:FF/RawFootage/MAY-26/BOM/X4/clip.mov")
        XCTAssertTrue(choice.routes.allSatisfy { $0.estimatedSeconds == nil })
        XCTAssertEqual(choice.routes.map(\.bytes), [1_000_000_000, 1_000_000_000, 1_000_000_000])

        // A section: the base and a local file move only its share; Drive sends the whole file.
        choice = RoutePlanner.routes(for: clip, section: 10...20, locations: all, attached: attachedHere(ssd), baseReachable: true, driveAvailable: true)
        XCTAssertEqual(choice.routes.map(\.bytes), [100_000_000, 100_000_000, 1_000_000_000])
        XCTAssertEqual(choice.routes.map(\.canSendSection), [true, true, false])
        XCTAssertEqual(RoutePlanner.sectionBytes(clip, 90...500), 100_000_000, "clamped to the clip")
        XCTAssertEqual(RoutePlanner.sectionBytes(clip, nil), 1_000_000_000)

        // Measured: a slow drive locally, a fast Google Drive, a slow base (away, over hotel Wi-Fi).
        var speeds = RouteSpeeds.Table()
        speeds.record(.local, locationId: ssd.id, bytes: 20_000_000, seconds: 1)     // 20 MB/s: 50 s
        speeds.record(.base, locationId: base.id, bytes: 2_000_000, seconds: 1)      // 2 MB/s: 500 s
        speeds.record(.drive, locationId: gdrive.id, bytes: 100_000_000, seconds: 1) // 100 MB/s: 10 s
        choice = RoutePlanner.routes(for: clip, locations: all, attached: attachedHere(ssd), baseReachable: true, driveAvailable: true, speeds: speeds)
        XCTAssertEqual(choice.routes.map(\.kind), [.drive, .local, .base])
        XCTAssertEqual(choice.routes.map { $0.estimatedSeconds ?? -1 }, [10, 50, 500])
        // Back home the base is fast again (200 MB/s seen pulls its average to about 61 MB/s): for a tenth of the clip it
        // beats the slow local drive, and the whole file from Drive.
        speeds.record(.base, locationId: base.id, bytes: 50_000_000, seconds: 0.25)
        choice = RoutePlanner.routes(for: clip, section: 0...10, locations: all, attached: attachedHere(ssd), baseReachable: true, driveAvailable: true, speeds: speeds)
        XCTAssertEqual(choice.routes.map(\.kind), [.base, .local, .drive])
        XCTAssertEqual(choice.routes.map(\.bytes), [100_000_000, 100_000_000, 1_000_000_000])

        // Both drives attached and unmeasured: the mirror before the master (the RAID stays quiet).
        choice = RoutePlanner.routes(for: clip, locations: all, attached: attachedHere(raid, ssd), baseReachable: false, driveAvailable: false)
        XCTAssertEqual(choice.routes.map(\.locationId), [ssd.id, raid.id])

        // A copy hashed to another clip is never a route; nor is the base without the master's copy, or Drive without one.
        choice = RoutePlanner.routes(for: routed([raid.id, ssd.id], mismatched: [ssd.id]), locations: all, attached: attachedHere(ssd),
                                     baseReachable: true, driveAvailable: true)
        XCTAssertEqual(choice.routes.map(\.kind), [.base])
        choice = RoutePlanner.routes(for: routed([ssd.id]), locations: all, attached: [], baseReachable: true, driveAvailable: true)
        XCTAssertEqual(choice.routes, [])

        // A copy at a location this library doesn't know is passed over; so is a path that leaves its folder.
        var odd = routed(["loc_unknown", ssd.id])
        odd.setLocation(ClipLocation(at: ssd.id, path: "../../etc/passwd", sha256: "aa", verified: past))
        choice = RoutePlanner.routes(for: odd, locations: all, attached: attachedHere(ssd), baseReachable: false, driveAvailable: false)
        XCTAssertEqual(choice.routes, [])
        XCTAssertNotNil(choice.unavailable)
    }

    func testNoRouteSaysWhyInPlainWords() throws {
        let all = [raid, ssd, gdrive]
        func why(_ clip: ClipRecord, locations: [VaultLocation] = [], attached: [AttachedLocation] = [], base: Bool = false, drive: Bool = true) -> String? {
            RoutePlanner.routes(for: clip, locations: locations.isEmpty ? all : locations, attached: attached, baseReachable: base, driveAvailable: drive).unavailable
        }
        XCTAssertEqual(why(routed([raid.id])), "On LocalRAID, which isn't attached, and not on Google Drive yet.")
        XCTAssertEqual(why(routed([raid.id, ssd.id])), "On LocalRAID and Travel SSD, which aren't attached, and not on Google Drive yet.")
        XCTAssertEqual(why(routed([raid.id, gdrive.id]), drive: false), "On LocalRAID, which isn't attached, and Google Drive can't be reached.")
        XCTAssertEqual(why(routed([gdrive.id]), drive: false), "Only on Google Drive, which can't be reached.")
        XCTAssertEqual(why(routed([raid.id]), locations: [raid]), "On LocalRAID, which isn't attached.", "no Drive set up: not mentioned")
        XCTAssertEqual(why(routed([])), "FindGood doesn't know where this clip's file is yet.")
        XCTAssertEqual(why(routed([raid.id]), locations: [raid, ssd, gdrive, base]),
                       "On LocalRAID, which isn't attached, and not on Google Drive yet. The home base can't be reached.")
        XCTAssertEqual(why(routed([ssd.id], mismatched: [ssd.id]), attached: attachedHere(ssd)), "The copy on Travel SSD doesn't match the original.")
    }

    func testRouteSpeedsKeepARollingAverage() throws {
        let url = root.appendingPathComponent("App Support/FindGood/route-speeds.json")
        let speeds = RouteSpeeds(url: url)
        XCTAssertEqual(speeds.table, RouteSpeeds.Table())
        speeds.record(.base, locationId: "loc_base", bytes: 100_000_000, seconds: 1)
        XCTAssertEqual(speeds.table.bytesPerSecond(.base, locationId: "loc_base"), 100_000_000)
        speeds.record(.base, locationId: "loc_base", bytes: 200_000_000, seconds: 1)
        XCTAssertEqual(try XCTUnwrap(speeds.table.bytesPerSecond(.base, locationId: "loc_base")), 130_000_000, accuracy: 1)
        speeds.record(.base, locationId: "loc_base", bytes: 1000, seconds: 0.001)   // too small to measure a speed
        speeds.record(.base, locationId: "loc_base", bytes: 100_000_000, seconds: 0) // no time
        XCTAssertEqual(speeds.table.speeds["base:loc_base"]?.samples, 2)
        XCTAssertNil(speeds.table.bytesPerSecond(.drive, locationId: "loc_base"), "each route kind apart")

        // Kept for the next run, and shared with another FindGood on this Mac.
        let again = RouteSpeeds(url: url)
        XCTAssertEqual(try XCTUnwrap(again.table.bytesPerSecond(.base, locationId: "loc_base")), 130_000_000, accuracy: 1)
        again.record(.drive, locationId: "loc_gdrive", bytes: 10_000_000, seconds: 1)
        XCTAssertEqual(speeds.table.bytesPerSecond(.drive, locationId: "loc_gdrive"), 10_000_000)
        speeds.record(.local, locationId: "loc_ssd", bytes: 10_000_000, seconds: 0.01)
        XCTAssertNotNil(again.table.bytesPerSecond(.drive, locationId: "loc_gdrive"), "one's measurements don't wipe the other's")
        XCTAssertNotNil(again.table.bytesPerSecond(.local, locationId: "loc_ssd"))
    }

    // MARK: vault-init

    /// A library from before the vault (no id), with a master folder: `a` copied and on the master, `b` copied but its
    /// file gone from the library, `c` not copied, `d` from a subfolder of the master, `e` from another folder.
    func preVault() throws -> (library: Library, master: URL) {
        let master = root.appendingPathComponent("LocalRAID/FlightFormula/RawFootage", isDirectory: true)
        let library = Library(root: root.appendingPathComponent("SSD/B-Roll", isDirectory: true))
        try library.prepare()
        try write(Data(#"{"schema":"findgood.library.v1","kind":"broll","name":"B-Roll","created":"2026-05-01T00:00:00Z"}"#.utf8), library.infoURL)
        let clips: [(String, String, String, Bool, Bool)] = [  // id, path, source root, copied, file in library
            ("fg1-a", "MAY-26/BOM-KUL/X4/a.mov", master.path, true, true),
            ("fg1-b", "MAY-26/BOM-KUL/X4/b.mov", master.path, true, false),
            ("fg1-c", "MAY-26/BOM-KUL/X4/c.mov", master.path, false, false),
            ("fg1-d", "X4/d.mov", master.appendingPathComponent("JUN-26/SYD-MEL").path, true, true),
            ("fg1-e", "e.mov", root.appendingPathComponent("Elsewhere").path, true, true),
        ]
        for (id, path, source, copied, inLibrary) in clips {
            let data = Data("bytes of \(id)".utf8)
            let onMaster = URL(fileURLWithPath: source).appendingPathComponent(path)
            if id != "fg1-c" { try write(data, onMaster) }  // c isn't on the master any more
            if inLibrary {
                try write(data, library.root.appendingPathComponent(path))
            }
            let clip = record(id, path: path, sourceRoot: source, size: Int64(data.count), copied: copied)
            try library.save(clip)
        }
        try library.root.appendingPathComponent("MAY-26/BOM-KUL/X4/b.mov").path.withCString { _ = unlink($0) }
        for url in FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)!.compactMap({ $0 as? URL }) { try? setModified(url, past) }
        return (library, master)
    }

    func testVaultInitDryRunWritesNothing() throws {
        let (library, master) = try preVault()
        let before = tree(root)
        let options = VaultInit.Options(org: "Flight Formula", name: "Flight Formula B-roll", master: master.path, masterUUID: "AAAA-1111")
        let plan = try VaultInit.plan(library, options: options, volumes: VolumeLookup(mountPoint: { _ in nil }, uuidOfVolume: { _ in nil }))
        XCTAssertEqual(tree(root), before, "a dry run writes nothing, anywhere")
        XCTAssertFalse(FileManager.default.fileExists(atPath: library.workspace.appendingPathComponent("cache").path), "not even the record cache")

        XCTAssertTrue(plan.makesId)
        XCTAssertEqual(plan.newName, "Flight Formula B-roll")
        XCTAssertEqual(plan.newOrg, OrgRef(name: "Flight Formula"))
        XCTAssertEqual(plan.recordsRead, 5)
        XCTAssertEqual(plan.copies, 3, "a, d and e are in the library folder")
        XCTAssertEqual(plan.copiesMissing, 1, "b's file is gone")
        XCTAssertEqual(plan.masterEntries, 3, "a, b and d are on the master")
        XCTAssertEqual(plan.masterMissing, 1, "c isn't")
        XCTAssertEqual(plan.notFromMaster, 1, "e came from elsewhere")
        XCTAssertEqual(plan.master?.role, .master)
        XCTAssertEqual(plan.master?.addOnly, true)
        XCTAssertEqual(plan.master?.volumeUUID, "AAAA-1111")
        XCTAssertEqual(plan.mirror.role, .mirror)
        XCTAssertEqual(plan.additions["fg1-d"]?.first { $0.at == plan.master?.id }?.path, "JUN-26/SYD-MEL/X4/d.mov")
        XCTAssertTrue(plan.lines.joined(separator: "\n").contains("Flight Formula B-roll"))

        // The command line says the same and writes nothing (when it's built beside the tests).
        let binary = Bundle(for: Self.self).bundleURL.deletingLastPathComponent().appendingPathComponent("findgood")
        if FileManager.default.isExecutableFile(atPath: binary.path) {
            let process = Process()
            process.executableURL = binary
            process.arguments = ["vault-init", "--library", library.root.path, "--master", master.path, "--name", "Flight Formula B-roll"]
            let output = Pipe()
            process.standardOutput = output
            process.standardError = Pipe()
            try process.run()
            let said = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            process.waitUntilExit()
            XCTAssertEqual(process.terminationStatus, 0, said)
            XCTAssertTrue(said.contains("Dry run: nothing was written."), said)
            XCTAssertEqual(tree(root), before, "the command line's dry run writes nothing either")
        }
    }

    func testVaultInitFillsIdentityLocationsAndRecordsOnce() throws {
        let (library, master) = try preVault()
        let sidecar = library.root.appendingPathComponent("MAY-26/BOM-KUL/X4/a.mov.findgood.json")
        let sidecarBefore = try Data(contentsOf: sidecar)
        let masterBefore = tree(master)
        let volumes = VolumeLookup(mountPoint: { _ in nil }, uuidOfVolume: { _ in nil })
        let options = VaultInit.Options(org: "Flight Formula", name: "Flight Formula B-roll", master: master.path)
        let plan = try VaultInit.plan(library, options: options, volumes: volumes)
        let done = try VaultInit.apply(plan, to: library)
        XCTAssertTrue(done.infoWritten)
        XCTAssertTrue(done.locationsWritten)
        XCTAssertEqual(done.recordsWritten, 4, "a, b, d (master and/or copy) and e (copy)")

        let info = try XCTUnwrap(library.info())
        XCTAssertTrue(VaultID.isValid(try XCTUnwrap(info.id), prefix: "lib"))
        XCTAssertEqual(info.name, "Flight Formula B-roll")
        XCTAssertEqual(info.formerNames, ["B-Roll"])
        XCTAssertEqual(info.org?.name, "Flight Formula")
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent("SSD/B-Roll").path), "the folder keeps its name")

        let registry = try library.locations()
        XCTAssertEqual(registry.locations.map(\.role), [.mirror, .master])
        let mirrorId = try XCTUnwrap(registry.locations.first { $0.role == .mirror }?.id)
        let masterId = try XCTUnwrap(registry.master?.id)
        XCTAssertEqual(registry.master?.addOnly, true)

        func entries(_ id: String) throws -> [String: ClipLocation] {
            let record = try XCTUnwrap(try library.record(id))
            return Dictionary(uniqueKeysWithValues: (record.locations ?? []).map { ($0.at, $0) })
        }
        let a = try entries("fg1-a")
        XCTAssertEqual(Set(a.keys), [mirrorId, masterId])
        XCTAssertNil(a[mirrorId]?.path, "same relative path as the source")
        XCTAssertNil(a[mirrorId]?.verified, "not verified until hashed")
        XCTAssertNil(a[masterId]?.verified)
        XCTAssertEqual(a[mirrorId]?.bytes, Int64("bytes of fg1-a".utf8.count))
        XCTAssertEqual(Set(try entries("fg1-b").keys), [masterId])
        XCTAssertNil(try library.record("fg1-c")?.locations)
        XCTAssertEqual(try entries("fg1-d")[masterId]?.path, "JUN-26/SYD-MEL/X4/d.mov")
        XCTAssertEqual(Set(try entries("fg1-e").keys), [mirrorId])

        // Never a sidecar beside media, never the master.
        XCTAssertEqual(try Data(contentsOf: sidecar), sidecarBefore)
        XCTAssertEqual(modified(sidecar), past)
        XCTAssertEqual(tree(master), masterBefore)

        // Again: nothing new.
        let infoBefore = try Data(contentsOf: library.infoURL)
        let again = try VaultInit.plan(library, options: options, volumes: volumes)
        XCTAssertFalse(again.makesId)
        XCTAssertNil(again.newName)
        XCTAssertNil(again.newOrg)
        XCTAssertFalse(again.mirrorIsNew)
        XCTAssertFalse(again.masterIsNew)
        XCTAssertTrue(again.additions.isEmpty)
        XCTAssertEqual(again.alreadyThere, 6)
        let second = try VaultInit.apply(again, to: library)
        XCTAssertEqual(second, VaultInit.Done(infoWritten: false, locationsWritten: false, recordsWritten: 0, recordsSkipped: 0))
        XCTAssertEqual(try Data(contentsOf: library.infoURL), infoBefore)
        XCTAssertEqual(try library.locations().locations.map(\.id), [mirrorId, masterId])

        // A second, different master is refused.
        let other = VaultInit.Options(master: root.appendingPathComponent("Other").path)
        XCTAssertThrowsError(try VaultInit.plan(library, options: other, volumes: volumes))
        // Not a library.
        XCTAssertThrowsError(try VaultInit.plan(Library(root: root.appendingPathComponent("Nothing")), options: options, volumes: volumes))
    }

    func testVaultInitWithTheMasterOff() throws {
        let (library, _) = try preVault()
        let away = "/Volumes/LocalRAID-not-here/RawFootage"
        // Records whose source is a master that isn't attached are given it unchecked.
        try library.save(record("fg1-z", path: "MAY-26/z.mov", sourceRoot: away, size: 9, copied: false))
        let plan = try VaultInit.plan(library, options: VaultInit.Options(master: away, masterUUID: "AAAA-1111"),
                                      volumes: VolumeLookup(mountPoint: { _ in nil }, uuidOfVolume: { _ in nil }, exists: { _ in false }))
        XCTAssertFalse(plan.masterAttached)
        XCTAssertEqual(plan.master?.name, "LocalRAID-not-here")
        XCTAssertEqual(plan.masterEntries, 1)
        XCTAssertEqual(plan.additions["fg1-z"]?.first?.bytes, 9)
        XCTAssertTrue(plan.lines.contains { $0.contains("not attached") })
    }
}
