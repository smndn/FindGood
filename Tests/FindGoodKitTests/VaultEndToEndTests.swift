import XCTest
@testable import FindGoodKit

/// The vault's parts working as one: a `HomeBase` started on 127.0.0.1 (an ephemeral port) over temporary folders
/// standing in for the library, the RAID master, a trip SSD, a mirror SSD and Google Drive (a local folder behind a
/// fake rclone). Never the real drives, never real Drive, nothing left running.
final class VaultEndToEndTests: XCTestCase {
    var scratch: URL!
    var library: Library!
    var master: URL!
    var trip: URL!
    var state: URL!
    var drive: URL!
    var tokens: VaultTokens!
    var speeds: RouteSpeeds!
    var base: HomeBase!
    let session = URLSession(configuration: .ephemeral)

    override func setUp() async throws {
        scratch = FileManager.default.temporaryDirectory.appendingPathComponent("vault-e2e-\(UUID().uuidString)", isDirectory: true)
        library = Library(root: scratch.appendingPathComponent("Library", isDirectory: true))
        try library.label(.broll, name: "Flight Formula B-roll")
        master = scratch.appendingPathComponent("RAID/RawFootage", isDirectory: true)
        trip = scratch.appendingPathComponent("TripSSD/MAY-26/BOM-KUL-ADL", isDirectory: true)
        state = scratch.appendingPathComponent("HomeBase", isDirectory: true)
        drive = scratch.appendingPathComponent("Drive/RawFootage", isDirectory: true)
        for folder in [master!, trip!, drive!] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        tokens = VaultTokens(url: scratch.appendingPathComponent("tokens.json"))
        speeds = RouteSpeeds(url: scratch.appendingPathComponent("route-speeds.json"))
        let remote = drive!
        base = HomeBase(stateFolder: state, tokens: tokens, name: "Test base", routeSpeeds: speeds, backupSchedule: .anyTime,
                        rclone: { LocalRclone(remoteRoot: remote) })
    }

    override func tearDown() async throws {
        await base?.stop()
        if let scratch { try? FileManager.default.removeItem(at: scratch) }
    }

    // MARK: Helpers

    func settings(master: Bool = true, drive: Bool = false) -> HomeBaseSettings {
        HomeBaseSettings(isOn: true, port: 0, listen: "local", libraryFolders: [library.root.path], masterRoot: master ? self.master.path : nil,
                         driveRemote: drive ? self.drive.path : nil)
    }

    func start(_ settings: HomeBaseSettings) async throws -> URL {
        let status = try await base.start(settings)
        XCTAssertTrue(status.running)
        let address = try XCTUnwrap(status.addresses.first)
        XCTAssertTrue(address.hasPrefix("http://127.0.0.1:"), address)
        return try XCTUnwrap(URL(string: address))
    }

    @discardableResult
    func bytes(_ url: URL, count: Int, seed: UInt8) throws -> URL {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        var data = Data(count: count)
        data.withUnsafeMutableBytes { raw in
            var x = UInt32(seed) &* 2654435761 | 1
            for i in 0..<count { x ^= x << 13; x ^= x >> 17; x ^= x << 5; raw[i] = UInt8(truncatingIfNeeded: x) }
        }
        try data.write(to: url)
        return url
    }

    func sha(_ url: URL) throws -> String { try ContentHash.sha256(of: url) }

    var libraryId: String { library.info()!.id! }

    /// Uploads the trip folder through HTTP, the way the app does, and waits for it.
    func send(to address: URL, token: String, chunk: Int = IngestReceiver.minChunkSize) async throws -> (UploadQueue.Snapshot, ClearanceBook, IngestPlan) {
        let plan = try IngestPlanner.plan(folder: trip, trip: TripName(month: "MAY-26", route: "BOM-KUL-ADL"), chunkSize: chunk)
        let book = ClearanceBook(folder: scratch.appendingPathComponent("app/receipts"))
        let queue = UploadQueue(stateURL: scratch.appendingPathComponent("app/queue.json"),
                                endpoint: HTTPUploadEndpoint(base: address, token: token, session: session), deviceId: "dev_travelmac",
                                options: UploadQueue.Options(chunksInFlight: 2, retryDelay: 0.01, retryDelayCap: 0.05, chunkRetries: 4), clearance: book)
        try await queue.add(plan)
        await queue.waitUntilIdle()
        let snapshot = await queue.snapshot
        await queue.shutdown()
        return (snapshot, book, plan)
    }

    /// A clip record in the library, kept, with its library copy at `relativePath` (the file must be there).
    @discardableResult
    func keptRecord(_ file: URL, relativePath: String, source: URL? = nil, sourcePath: String? = nil) throws -> ClipRecord {
        let size = (try FileManager.default.attributesOfItem(atPath: file.path)[.size] as! NSNumber).int64Value
        var record = ClipRecord(id: try Fingerprint.id(of: file, byteSize: size),
                                source: .init(root: (source ?? library.root).path, relativePath: sourcePath ?? relativePath, byteSize: size, modified: Date()))
        record.media = ClipRecord.Media(durationSeconds: 10, width: 3840, height: 2160)
        record.classification = ClipRecord.Classification(tier: .definitely, kind: .bRoll, confidence: 0.9, description: "Wing over the city at dusk",
                                                          tags: ["dusk"], facets: [:], quality: 4, shot: .init(type: "wide", motion: "static", creatorInFrame: false),
                                                          reason: "", model: "test", effort: nil, briefId: "test", at: Date())
        record.library = ClipRecord.LibraryCopy(relativePath: relativePath, copiedAt: Date())
        try library.save(record)
        return record
    }

    // MARK: (a) Trip upload → filed, receipt, Safe to clear, to-index

    func testTripUploadIsFiledReceiptedSafeToClearAndQueuedForIndexing() async throws {
        // A 360 recording (two lenses and a preview) and a DJI trio, as cards land on a trip SSD.
        let lens0 = try bytes(trip.appendingPathComponent("X4/VID_20260512_101500_00_001.insv"), count: 300_000, seed: 1)
        try bytes(trip.appendingPathComponent("X4/VID_20260512_101500_10_001.insv"), count: 280_000, seed: 2)
        try bytes(trip.appendingPathComponent("X4/LRV_20260512_101500_01_001.lrv"), count: 90_000, seed: 3)
        let dji = try bytes(trip.appendingPathComponent("DJI/DJI_0001.MP4"), count: 200_000, seed: 4)
        try bytes(trip.appendingPathComponent("DJI/DJI_0001.LRF"), count: 40_000, seed: 5)
        try bytes(trip.appendingPathComponent("DJI/DJI_0001.SRT"), count: 2_000, seed: 6)
        let address = try await start(settings())
        let token = try tokens.add(name: "Travel Mac", scopes: [.intake, .read]).secret

        let (snapshot, book, plan) = try await send(to: address, token: token)
        XCTAssertEqual(plan.bundles.map(\.kind).sorted { $0.rawValue < $1.rawValue }, [.dji, .insta360])
        XCTAssertEqual(snapshot.words, "6 of 6 arrived")
        XCTAssertTrue(snapshot.jobs.allSatisfy { $0.state == .arrived })

        // Filed under the master, the trip's shape kept, every byte the same.
        let filed = master.appendingPathComponent("MAY-26/BOM-KUL-ADL")
        XCTAssertEqual(try sha(filed.appendingPathComponent("X4/VID_20260512_101500_00_001.insv")), try sha(lens0))
        XCTAssertEqual(try sha(filed.appendingPathComponent("DJI/DJI_0001.MP4")), try sha(dji))
        // The receipt came back to the app, and each bundle is Safe to clear.
        let receipt = try XCTUnwrap(book.receipt(batchId: plan.batchId))
        XCTAssertEqual(receipt.libraryId, libraryId)
        XCTAssertEqual(receipt.files.count, 6)
        for bundle in plan.bundles {
            XCTAssertEqual(book.status(for: bundle, batchId: plan.batchId, sourceRoot: plan.sourceRoot, jobs: snapshot.jobs), .safeToClear, bundle.id)
        }

        // The master is registered (add-only) and the base never wrote its own state on it.
        let registry = try library.locations()
        XCTAssertEqual(receipt.locationId, registry.master?.id)
        XCTAssertEqual(registry.master?.addOnly, true)
        XCTAssertFalse(FileManager.default.fileExists(atPath: master.appendingPathComponent(".findgood").path))

        // The videos wait for the free pass, with what their receipt proved.
        let waiting = ArrivalIndexList(stateFolder: state).items(libraryId: libraryId)
        XCTAssertEqual(Set(waiting.map(\.path)), ["MAY-26/BOM-KUL-ADL/X4/VID_20260512_101500_00_001.insv",
                                                  "MAY-26/BOM-KUL-ADL/X4/VID_20260512_101500_10_001.insv",
                                                  "MAY-26/BOM-KUL-ADL/DJI/DJI_0001.MP4"])
        XCTAssertEqual(waiting.first { $0.path.hasSuffix("DJI_0001.MP4") }?.sha256, try sha(dji))
        XCTAssertTrue(waiting.allSatisfy { $0.root == master.standardizedFileURL.path && $0.locationId == receipt.locationId })
    }

    func testArrivalGivesAClipAddedOnTheRoadItsMasterCopy() async throws {
        let movie = try bytes(trip.appendingPathComponent("iPhone/IMG_0042.MOV"), count: 250_000, seed: 9)
        try bytes(trip.appendingPathComponent("iPhone/IMG_0042.AAE"), count: 600, seed: 10)
        let address = try await start(settings())
        let token = try tokens.add(name: "Travel Mac", scopes: [.intake, .read, .mirror]).secret
        let client = VaultClient(base: address, token: token, session: session)

        // The mirror met the clip first and told the base (only copy, on the mirror).
        let id = try Fingerprint.id(of: movie, byteSize: 250_000)
        let road = ClipLocation(at: "loc_travelssdzzzzzzzzzzzzzzzzz", path: "MAY-26/BOM-KUL-ADL/iPhone/IMG_0042.MOV", role: .original, sha256: try sha(movie),
                                bytes: 250_000, verified: Date())
        let applied = try await client.sendJournal(VaultJournalBatch(deviceId: "dev_travelmac", entries: [
            JournalEntry(seq: 1, stamp: VaultStamp(ms: 1_000, counter: 0, device: "dev_travelmac"), libraryId: libraryId, clipId: id, baseRev: nil, op: .addClip(road)),
        ], locationId: "loc_travelssdzzzzzzzzzzzzzzzzz", journalId: VaultID.make("jnl")))
        XCTAssertEqual(applied.appliedThrough, 1)
        XCTAssertTrue(try XCTUnwrap(try FileMirrorRecordStore(library: library).get(clipId: id)).onlyCopy)

        _ = try await send(to: address, token: token)

        let store = FileMirrorRecordStore(library: library)
        let arrived = try XCTUnwrap(try store.get(clipId: id))
        XCTAssertFalse(arrived.onlyCopy)
        let masterId = try XCTUnwrap(try library.locations().master?.id)
        XCTAssertNotNil(arrived.record.location(at: masterId)?.verified)
        XCTAssertEqual(arrived.sha256, try sha(movie))
        XCTAssertEqual(arrived.record.source.root, master.standardizedFileURL.path)
        XCTAssertEqual(arrived.record.source.relativePath, "MAY-26/BOM-KUL-ADL/iPhone/IMG_0042.MOV")
        // It already has a record, so it isn't waiting for the free pass.
        XCTAssertTrue(ArrivalIndexList(stateFolder: state).items().isEmpty)
    }

    func testFreePassOverArrivalsGivesNewClipsTheirVerifiedMasterCopy() async throws {
        let movie = trip.appendingPathComponent("iPhone/IMG_0100.MOV")
        try await DeliveryLaneTests.movie(at: movie, seconds: 2, width: 320, height: 180)
        let address = try await start(settings())
        let token = try tokens.add(name: "Travel Mac", scopes: [.intake]).secret
        _ = try await send(to: address, token: token)
        await base.stop()

        let list = ArrivalIndexList(stateFolder: state)
        XCTAssertEqual(list.items(libraryId: libraryId).map(\.path), ["MAY-26/BOM-KUL-ADL/iPhone/IMG_0100.MOV"])
        var options = Pipeline.Options()
        options.transcribe = false
        let done = try await ArrivalIndexing.run(library: library, list: list, options: options)
        XCTAssertEqual(done.files, 1)
        XCTAssertEqual(done.located, 1)
        let record = try XCTUnwrap(library.loadRecords().first { $0.source.relativePath == "MAY-26/BOM-KUL-ADL/iPhone/IMG_0100.MOV" })
        XCTAssertEqual(record.source.root, master.standardizedFileURL.path)
        XCTAssertEqual(record.sha256, try sha(movie))
        let masterId = try XCTUnwrap(try library.locations().master?.id)
        XCTAssertNotNil(record.location(at: masterId)?.verified)
        XCTAssertTrue(list.items().isEmpty)
    }

    // MARK: (b) A mirror edits offline, syncs over HTTP, the base applies, the feed and the sidecar follow

    func testMirrorSyncsOfflineEditsThroughTheBase() async throws {
        let relative = "MAY-26/BOM-KUL-ADL/X4/WING.MOV"
        let file = try bytes(library.root.appendingPathComponent(relative), count: 120_000, seed: 21)
        let clip = try keptRecord(file, relativePath: relative)
        let address = try await start(settings())
        let token = try tokens.add(name: "Travel Mac", scopes: [.read, .intake, .mirror]).secret
        let client = VaultClient(base: address, token: token, session: session)

        // The travel SSD: the same library (same id) holding this one clip.
        let mirror = Library(root: scratch.appendingPathComponent("TravelSSD/Library", isDirectory: true))
        try mirror.prepare()
        try FileManager.default.copyItem(at: library.infoURL, to: mirror.infoURL)
        let held = mirror.root.appendingPathComponent(relative)
        try FileManager.default.createDirectory(at: held.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: file, to: held)
        let sync = MirrorSync(mirrorLibrary: mirror, libraryId: libraryId, locationId: "loc_travelssdzzzzzzzzzzzzzzzzz", deviceId: "dev_travelmac")
        try sync.stateStore.save(MirrorState(libraryId: libraryId, locationId: "loc_travelssdzzzzzzzzzzzzzzzzz", deviceId: "dev_travelmac",
                                             heldClips: [clip.id: HeldClip(clipId: clip.id, relativePath: relative, sha256: try sha(file), bytes: 120_000)]))
        let transport = RemoteTransport(client: client, libraryId: libraryId, locationId: "loc_travelssdzzzzzzzzzzzzzzzzz")

        // First sync: the whole catalogue comes over, with the base's registry.
        let first = try await sync.sync(using: transport)
        XCTAssertEqual(first.pullResult.catalogUpdated, 1)
        let pulled = try XCTUnwrap(try sync.mirrorStore.get(clipId: clip.id))
        XCTAssertEqual(try mirror.locations().master?.root, master.standardizedFileURL.path)

        // Offline on the road: tags and a keep.
        try sync.journal.append(libraryId: libraryId, clipId: clip.id, baseRev: pulled.rev, op: .addTags(["sunset", "wing"]))
        try sync.journal.append(libraryId: libraryId, clipId: clip.id, baseRev: pulled.rev, op: .setReview(decision: "keep"))
        let before = try await client.changes(since: 0, library: libraryId).rev

        let second = try await sync.sync(using: transport)
        XCTAssertEqual(second.pushedCount, 2)
        XCTAssertEqual(second.applyResult?.acknowledgedSeq, 2)
        XCTAssertEqual(try sync.journal.cursor().acknowledgedSeq, 2)

        // The base applied them and gave the record new revisions.
        let onBase = try XCTUnwrap(try library.record(clip.id))
        XCTAssertEqual(onBase.review?.decision, .keep)
        XCTAssertEqual(Set(onBase.classification?.tags ?? []), ["dusk", "sunset", "wing"])
        let rev = try XCTUnwrap(onBase.rev)
        XCTAssertGreaterThan(rev, before)
        XCTAssertEqual(library.revisionCounter()?.rev, rev)
        // The feed says so.
        let feed = try await client.changes(since: before, library: libraryId)
        XCTAssertEqual(feed.changes.map(\.clipId), [clip.id])
        XCTAssertEqual(feed.changes.last?.rev, rev)
        XCTAssertEqual(feed.rev, rev)

        // The mirror took the base's record at its revision, and its sidecar beside the held file followed.
        XCTAssertEqual(try sync.stateStore.load().lastBaseRev, rev)
        XCTAssertEqual(try sync.mirrorStore.get(clipId: clip.id)?.rev, rev)
        let sidecar = try String(contentsOf: held.appendingPathExtension("findgood.json"), encoding: .utf8)
        XCTAssertTrue(sidecar.contains("sunset"))
        XCTAssertTrue(sidecar.contains("\"keep\""))
        XCTAssertFalse(sidecar.contains("\"rev\""))
        XCTAssertFalse(sidecar.contains("\"locations\""))
        // A mirror never counts revisions of its own.
        XCTAssertNil(mirror.revisionCounter())
        XCTAssertFalse(FileManager.default.fileExists(atPath: mirror.revisionURL.path))
    }

    // MARK: (b2) Two paired devices: each acts only on its own mirror drive

    /// A batch from `device`, seqs from `seq`, `stamp`ed after the base's time so nothing is older than what it has.
    func batch(_ device: String, _ ops: [JournalEntry.Op], clip: String, from seq: Int, location: String?) -> VaultJournalBatch {
        VaultJournalBatch(deviceId: device, entries: ops.enumerated().map { i, op in
            JournalEntry(seq: seq + i, stamp: VaultStamp(ms: 1_000 + Int64(seq + i), counter: 0, device: device), libraryId: libraryId,
                         clipId: clip, baseRev: nil, op: op)
        }, locationId: location, journalId: journals[device, default: VaultID.make("jnl")])
    }

    /// Each test device's one mirror journal.
    lazy var journals: [String: String] = ["dev_laptopa": VaultID.make("jnl"), "dev_laptopb": VaultID.make("jnl")]

    func testAPairedDeviceActsOnlyOnTheMirrorDriveItFirstSyncedWith() async throws {
        let relative = "MAY-26/BOM-KUL-ADL/X4/WING.MOV"
        let file = try bytes(library.root.appendingPathComponent(relative), count: 120_000, seed: 31)
        let clip = try keptRecord(file, relativePath: relative)
        let address = try await start(settings())
        let masterId = try XCTUnwrap(try library.locations().master?.id)
        let hash = try sha(file)
        // A verified original at the master, so an eviction from a mirror would otherwise be allowed.
        var record = try XCTUnwrap(try library.record(clip.id))
        record.sha256 = hash
        record.locations = [ClipLocation(at: masterId, path: relative, role: .original, sha256: hash, bytes: 120_000, verified: Date())]
        try library.save(record)
        func onBase() throws -> ClipRecord { try XCTUnwrap(try library.record(clip.id)) }
        func copy(_ at: String, _ path: String = relative) -> ClipLocation {
            ClipLocation(at: at, path: path, role: .original, sha256: hash, bytes: 120_000, verified: Date())
        }

        let a = try tokens.add(name: "Laptop A", scopes: [.read, .intake, .mirror])
        let b = try tokens.add(name: "Laptop B", scopes: [.read, .intake, .mirror])
        let laptopA = VaultClient(base: address, token: a.secret, session: session)
        let laptopB = VaultClient(base: address, token: b.secret, session: session)

        // A syncs first with its own SSD: that drive becomes A's.
        let added = try await laptopA.sendJournal(batch("dev_laptopa", [.addClip(copy("loc_ssdazzzzzzzzzzzzzzzzzzzzzz"))], clip: clip.id, from: 1, location: "loc_ssdazzzzzzzzzzzzzzzzzzzzzz"))
        XCTAssertEqual(added.applied, [1], "\(added.refused)")
        XCTAssertEqual(try onBase().location(at: "loc_ssdazzzzzzzzzzzzzzzzzzzzzz")?.path, relative)
        XCTAssertEqual(tokens.list().first { $0.id == a.token.id }?.locationId, "loc_ssdazzzzzzzzzzzzzzzzzzzzzz")

        // B names A's drive: no rename, eviction or new copy there.
        let renamed = "MAY-26/BOM-KUL-ADL/X4/WING-B.MOV"
        let taken = try await laptopB.sendJournal(batch("dev_laptopb", [
            .renameLocal(from: relative, to: renamed), .evictLocal(locationId: "loc_ssdazzzzzzzzzzzzzzzzzzzzzz"), .addClip(copy("loc_ssdazzzzzzzzzzzzzzzzzzzzzz", renamed)),
        ], clip: clip.id, from: 1, location: "loc_ssdazzzzzzzzzzzzzzzzzzzzzz"))
        XCTAssertEqual(taken.applied ?? [], [])
        XCTAssertEqual(taken.refused?.map(\.seq), [1, 2, 3])
        XCTAssertEqual(try onBase().location(at: "loc_ssdazzzzzzzzzzzzzzzzzzzzzz")?.path, relative)
        XCTAssertNil(tokens.list().first { $0.id == b.token.id }?.locationId, "A's drive isn't B's to take")

        // B syncs with its own SSD and gets it; a later batch naming A's drive (or none) still can't touch A's copy.
        let own = try await laptopB.sendJournal(batch("dev_laptopb", [.addClip(copy("loc_ssdbzzzzzzzzzzzzzzzzzzzzzz"))], clip: clip.id, from: 4, location: "loc_ssdbzzzzzzzzzzzzzzzzzzzzzz"))
        XCTAssertEqual(own.applied, [4], "\(own.refused)")
        XCTAssertEqual(tokens.list().first { $0.id == b.token.id }?.locationId, "loc_ssdbzzzzzzzzzzzzzzzzzzzzzz")
        let later = try await laptopB.sendJournal(batch("dev_laptopb", [.evictLocal(locationId: "loc_ssdazzzzzzzzzzzzzzzzzzzzzz"), .renameLocal(from: relative, to: renamed)],
                                                        clip: clip.id, from: 5, location: "loc_ssdazzzzzzzzzzzzzzzzzzzzzz"))
        XCTAssertEqual(later.applied ?? [], [])
        XCTAssertEqual(later.refused?.map(\.seq), [5, 6])
        XCTAssertTrue((later.refused ?? []).allSatisfy { $0.reason.contains("Laptop B") || $0.reason.contains("tied") }, "\(later.refused)")
        let unnamed = try await laptopB.sendJournal(batch("dev_laptopb", [.evictLocal(locationId: "loc_ssdazzzzzzzzzzzzzzzzzzzzzz")], clip: clip.id, from: 7, location: nil))
        XCTAssertEqual(unnamed.refused?.map(\.seq), [7])
        // Pretending to be A's device doesn't help either: B speaks for its own Mac only, so the whole batch is refused.
        do {
            _ = try await laptopB.sendJournal(batch("dev_laptopa", [.evictLocal(locationId: "loc_ssdazzzzzzzzzzzzzzzzzzzzzz")], clip: clip.id, from: 100,
                                                    location: "loc_ssdazzzzzzzzzzzzzzzzzzzzzz"))
            XCTFail("B's token sent A's journal")
        } catch {
            XCTAssertEqual((error as? VaultError)?.status, 403, "\(error)")
        }
        XCTAssertNotNil(try onBase().location(at: "loc_ssdazzzzzzzzzzzzzzzzzzzzzz"))
        XCTAssertEqual(try onBase().location(at: "loc_ssdbzzzzzzzzzzzzzzzzzzzzzz")?.path, relative)

        // A still acts on its own drive.
        let mine = try await laptopA.sendJournal(batch("dev_laptopa", [.renameLocal(from: relative, to: renamed)], clip: clip.id, from: 2, location: "loc_ssdazzzzzzzzzzzzzzzzzzzzzz"))
        XCTAssertEqual(mine.applied, [2], "\(mine.refused)")
        XCTAssertEqual(try onBase().location(at: "loc_ssdazzzzzzzzzzzzzzzzzzzzzz")?.path, renamed)

        // An admin moves B to another drive: then B's batches speak for that one.
        XCTAssertEqual(try tokens.rebind("Laptop B", to: "loc_ssdczzzzzzzzzzzzzzzzzzzzzz"), 1)
        let moved = try await laptopB.sendJournal(batch("dev_laptopb", [.addClip(copy("loc_ssdczzzzzzzzzzzzzzzzzzzzzz"))], clip: clip.id, from: 8, location: "loc_ssdczzzzzzzzzzzzzzzzzzzzzz"))
        XCTAssertEqual(moved.applied, [8], "\(moved.refused)")
    }

    // MARK: (c) Drive backup through a fake rclone: verified copies reach the records, nothing written on the master

    func testDriveBackupVerifiesFilesAndRecordsDriveCopies() async throws {
        let relative = "MAY-26/BOM-KUL-ADL/X4/IMG_0001.MOV"
        let file = try bytes(master.appendingPathComponent(relative), count: 180_000, seed: 31)
        // A clip indexed from the master, and a 360 recording whose preview is on the master too.
        let clip = try keptRecord(file, relativePath: relative, source: master)
        let lens = try bytes(master.appendingPathComponent("MAY-26/BOM-KUL-ADL/X4/VID_20260512_101500_00_001.insv"), count: 150_000, seed: 32)
        let preview = try bytes(master.appendingPathComponent("MAY-26/BOM-KUL-ADL/X4/LRV_20260512_101500_01_001.lrv"), count: 50_000, seed: 33)
        var rec360 = try keptRecord(lens, relativePath: "MAY-26/BOM-KUL-ADL/X4/VID_20260512_101500_00_001.insv", source: master)
        var facts = Facts(version: Facts.currentVersion, camera: "X4", month: nil, day: nil, orientation: .unknown, slowMotion: false,
                          routeAirports: [], gpsPlace: nil, sun: nil, speech: nil, visual: nil)
        facts.capture360 = Capture360(bundle: CaptureBundle(id: "MAY-26/BOM-KUL-ADL/X4/VID_20260512_101500_00_001.insv", kind: .insta360, members: [
            .init(relativePath: "MAY-26/BOM-KUL-ADL/X4/VID_20260512_101500_00_001.insv", role: .primary, bytes: 150_000),
            .init(relativePath: "MAY-26/BOM-KUL-ADL/X4/LRV_20260512_101500_01_001.lrv", role: .preview, bytes: 50_000),
        ]))
        rec360.facts = facts
        try library.save(rec360)

        let address = try await start(settings(drive: true))
        let made = await base.backup()
        let backup = try XCTUnwrap(made)
        // HomeBase runs DriveBackup automatically on its schedule (.anyTime here); wait for that pass to finish.
        let deadline = Date().addingTimeInterval(10)
        while (backup.status().filesBackedUp < 3 || backup.isRunning) && Date() < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        let verifiedPaths = Set((backup.store.loadLedger()?.entries.values.filter(\.isVerified).map(\.relativePath)) ?? [])
        XCTAssertEqual(verifiedPaths, [relative, "MAY-26/BOM-KUL-ADL/X4/VID_20260512_101500_00_001.insv",
                                       "MAY-26/BOM-KUL-ADL/X4/LRV_20260512_101500_01_001.lrv"])
        XCTAssertEqual(try sha(drive.appendingPathComponent(relative)), try sha(file))

        // The Drive mirror is a location of the library, and each clip has a verified copy there.
        let registry = try library.locations()
        let driveLocation = try XCTUnwrap(registry.drive)
        XCTAssertEqual(driveLocation.id, backup.locationId)
        XCTAssertEqual(driveLocation.role, .backup)
        let backedUp = try XCTUnwrap(try library.record(clip.id))
        let copy = try XCTUnwrap(backedUp.location(at: driveLocation.id))
        XCTAssertNotNil(copy.verified)
        XCTAssertEqual(copy.sha256, try sha(file))
        XCTAssertEqual(backedUp.sha256, try sha(file))
        XCTAssertEqual(backedUp.verifiedCopies.map(\.at).contains(driveLocation.id), true)
        // The 360 recording counts only because both of its files are on Drive.
        XCTAssertNotNil(try library.record(rec360.id)?.location(at: driveLocation.id)?.verified)
        _ = preview

        // Its state is the base's: nothing under the master's .findgood, the ledger in HomeBase/backup/<location>/.
        XCTAssertFalse(FileManager.default.fileExists(atPath: master.appendingPathComponent(".findgood").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: state.appendingPathComponent("backup/\(driveLocation.id)/ledger.json").path))
        // And the base says how it's going.
        let admin = try tokens.add(name: "Admin", scopes: [.admin]).secret
        let statuses = try await VaultClient(base: address, token: admin, session: session).backup()
        XCTAssertEqual(statuses.first?.locationId, driveLocation.id)
        XCTAssertEqual(statuses.first?.filesBackedUp, 3)
    }

    func testBackupOfAWholeBundleOnlyCountsWhenEveryFileIsOnDrive() async throws {
        let lens = try bytes(master.appendingPathComponent("JUN-26/SYD/X4/VID_20260601_080000_00_002.insv"), count: 90_000, seed: 41)
        var record = try keptRecord(lens, relativePath: "JUN-26/SYD/X4/VID_20260601_080000_00_002.insv", source: master)
        var facts = Facts(version: Facts.currentVersion, camera: "X4", month: nil, day: nil, orientation: .unknown, slowMotion: false,
                          routeAirports: [], gpsPlace: nil, sun: nil, speech: nil, visual: nil)
        // The preview is named but missing from the master: the bundle isn't whole there, so not on Drive either.
        facts.capture360 = Capture360(bundle: CaptureBundle(id: record.source.relativePath, kind: .insta360, members: [
            .init(relativePath: record.source.relativePath, role: .primary, bytes: 90_000),
            .init(relativePath: "JUN-26/SYD/X4/LRV_20260601_080000_01_002.lrv", role: .preview, bytes: 10_000),
        ]))
        record.facts = facts
        try library.save(record)
        _ = try await start(settings(drive: true))
        let made = await base.backup()
        let backup = try XCTUnwrap(made)
        let deadline = Date().addingTimeInterval(10)
        while (backup.status().filesBackedUp < 1 || backup.isRunning) && Date() < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        let driveId = try XCTUnwrap(try library.locations().drive?.id)
        XCTAssertNil(try library.record(record.id)?.location(at: driveId))
    }

    // MARK: (d) Resolve: local and base routes by measured speed; a wrong sha256 is refused

    func testResolveOrdersRoutesBySpeedAndRefusesAWrongHash() async throws {
        let relative = "MAY-26/BOM-KUL-ADL/X4/RUNWAY.MOV"
        let onMaster = try bytes(master.appendingPathComponent(relative), count: 2_000_000, seed: 51)
        let copy = library.root.appendingPathComponent(relative)
        try FileManager.default.createDirectory(at: copy.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: onMaster, to: copy)
        var record = try keptRecord(onMaster, relativePath: relative, source: master)
        // The library is in the vault: its folder a mirror location, the RAID its master, both copies verified.
        let plan = try VaultInit.plan(library, options: .init(master: master.path))
        _ = try VaultInit.apply(plan, to: library)
        let registry = try library.locations()
        let here = try XCTUnwrap(registry.location(of: library)), raid = try XCTUnwrap(registry.master)
        record = try XCTUnwrap(try library.record(record.id))
        let hash = try sha(onMaster)
        record.sha256 = hash
        for location in [here, raid] {
            record.setLocation(ClipLocation(at: location.id, role: .original, sha256: hash, bytes: 2_000_000, verified: Date()))
        }
        try library.save(record, sidecar: false)

        let address = try await start(settings())
        let reader = try tokens.add(name: "CutGood", scopes: [.read]).secret
        let client = VaultClient(base: address, token: reader, session: session)
        let service = await base.service()
        let baseId = try XCTUnwrap(service?.configuration.baseLocationId)
        // Lately the RAID has been slow (1 MB/s), the library drive faster (20 MB/s), and the base fastest (100 MB/s).
        speeds.record(.local, locationId: raid.id, bytes: 10 << 20, seconds: 10)
        speeds.record(.local, locationId: here.id, bytes: 20 << 20, seconds: 1)
        speeds.record(.base, locationId: baseId, bytes: 100 << 20, seconds: 1)

        let choice = try await client.resolve(VaultResolveRequest(clipId: record.id, sha256: hash))
        XCTAssertEqual(choice.routes.map(\.kind), [.base, .local, .local])
        XCTAssertEqual(choice.routes.map(\.locationId), [baseId, here.id, raid.id])
        XCTAssertEqual(choice.routes.first?.address, "\(address.absoluteString)/v1/clips/\(record.id)/original")
        XCTAssertTrue(choice.routes.allSatisfy { $0.estimatedSeconds != nil })

        do {
            _ = try await client.resolve(VaultResolveRequest(clipId: record.id, sha256: String(repeating: "b", count: 64)))
            XCTFail("A different sha256 must be refused")
        } catch let error as VaultError {
            XCTAssertEqual(error.status, 409)
        }
    }
}

/// rclone against a local folder standing in for Google Drive: `lsjson` with real SHA-256s and `copy --files-from`.
/// Refuses any verb that deletes.
final class LocalRclone: RcloneRunning, @unchecked Sendable {
    let remoteRoot: URL
    init(remoteRoot: URL) { self.remoteRoot = remoteRoot.standardizedFileURL }

    func run(arguments: [String], onProgress: (@Sendable (RcloneProgress) -> Void)?) async throws -> RcloneRunResult {
        try Self.validateSafeCommand(arguments)
        switch arguments.first {
        case "lsjson":
            let target = URL(fileURLWithPath: arguments.last ?? "").standardizedFileURL
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: target.path, isDirectory: &isDirectory) else { return RcloneRunResult(exitStatus: 3, stderr: "directory not found") }
            var items: [RcloneListItem] = []
            func item(_ url: URL, path: String) throws -> RcloneListItem {
                let size = Int64((try url.resourceValues(forKeys: [.fileSizeKey])).fileSize ?? 0)
                return RcloneListItem(path: path, name: url.lastPathComponent, size: size, isDir: false, id: "drive-\(path.hashValue)",
                                      hashes: ["sha256": try ContentHash.sha256(of: url)])
            }
            if isDirectory.boolValue {
                let walker = FileManager.default.enumerator(at: target, includingPropertiesForKeys: [.isRegularFileKey])
                while let url = walker?.nextObject() as? URL {
                    guard (try url.resourceValues(forKeys: [.isRegularFileKey])).isRegularFile == true else { continue }
                    items.append(try item(url, path: RclonePath.normalize(String(url.standardizedFileURL.path.dropFirst(target.path.count)))))
                }
            } else {
                items.append(try item(target, path: target.lastPathComponent))
            }
            return RcloneRunResult(exitStatus: 0, stdout: String(decoding: try JSONEncoder().encode(items), as: UTF8.self))
        case "copy":
            let source: URL
            let destination: URL
            if let dash = arguments.firstIndex(of: "--"), dash + 2 < arguments.count {
                source = URL(fileURLWithPath: arguments[dash + 1], isDirectory: true)
                destination = URL(fileURLWithPath: arguments[dash + 2], isDirectory: true)
            } else {
                source = URL(fileURLWithPath: arguments[1], isDirectory: true)
                destination = URL(fileURLWithPath: arguments[2], isDirectory: true)
            }
            guard let at = arguments.firstIndex(of: "--files-from-raw"), at + 1 < arguments.count else {
                return RcloneRunResult(exitStatus: 1, stderr: "missing --files-from-raw")
            }
            let list = try String(contentsOfFile: arguments[at + 1], encoding: .utf8).split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
            var total: Int64 = 0
            for path in list where !path.isEmpty {
                let to = destination.appendingPathComponent(path)
                try FileManager.default.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
                let data = try Data(contentsOf: source.appendingPathComponent(path))
                try data.write(to: to, options: .atomic)
                total += Int64(data.count)
            }
            onProgress?(RcloneProgress(bytesTransferred: total, totalBytes: total, bytesPerSecond: 5_000_000, currentFile: nil))
            return RcloneRunResult(exitStatus: 0)
        default:
            return RcloneRunResult(exitStatus: 1, stderr: "not in this test")
        }
    }
}
