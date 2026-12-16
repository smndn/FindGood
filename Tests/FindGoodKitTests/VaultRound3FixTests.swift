import XCTest
import Foundation
import Darwin
@testable import FindGoodKit

/// Review round 3's findings (FINDINGS-round3.md), fixed: F2–F6, F8–F10, F12, F13 and the TripCheck cost. Several
/// are the reviewer's repros turned round (they passed while the bug was there). Temporary folders, 127.0.0.1, a
/// local folder standing in for Google Drive; nothing real is touched.
final class VaultRound3FixTests: XCTestCase {
    var root: URL!
    var bases: [HomeBase] = []
    var servers: [VaultServer] = []

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("vault-r3fix-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        for base in bases { await base.stop() }
        for server in servers { server.stop() }
        LibraryStore.shared.forget()
        if let root { try? FileManager.default.removeItem(at: root) }
    }

    final class ClockBox: @unchecked Sendable {
        private let lock = NSLock()
        private var value: Date
        init(_ date: Date) { value = date }
        var now: Date { get { lock.withLock { value } } set { lock.withLock { value = newValue } } }
    }

    // MARK: F2. A chosen state folder keeps the base's identity, and the CLI works in the app's folder

    func testF2_ChoosingAStateFolderKeepsTheBaseIdAndPairedMacsKeepWorking() async throws {
        let library = Library(root: root.appendingPathComponent("Library", isDirectory: true))
        try library.label(.broll, name: "B-roll")
        let tokens = VaultTokens(url: root.appendingPathComponent("tokens.json"))
        let fixed = root.appendingPathComponent("DefaultState", isDirectory: true)
        let base = HomeBase(stateFolder: fixed, tokens: tokens, name: "Studio", routeSpeeds: RouteSpeeds(url: root.appendingPathComponent("speeds.json")))
        bases.append(base)
        var settings = HomeBaseSettings(isOn: true, port: 0, listen: "local", libraryFolders: [library.root.path])
        let first = try await base.start(settings)
        let id1 = await base.service()?.configuration.baseLocationId
        let code = try tokens.makePairCode(scopes: [.read, .intake], kind: .device)
        let paired = try await VaultClient.pair(base: URL(string: "http://127.0.0.1:\(first.port ?? 0)")!, code: code, deviceName: "Laptop")
        XCTAssertEqual(paired.baseId, id1)

        // An external SSD folder is chosen, then Default again: the same base each time.
        let chosen = root.appendingPathComponent("SSD/FindGoodBase", isDirectory: true)
        for folder in [chosen.path, nil] {
            settings.stateFolder = folder
            let again = try await base.start(settings)
            let id = await base.service()?.configuration.baseLocationId
            XCTAssertEqual(id, id1, "the base became a new base with state folder \(folder ?? "default")")
            let client = VaultClient(base: URL(string: "http://127.0.0.1:\(again.port ?? 0)")!, token: paired.token, pinnedBaseId: paired.baseId)
            _ = try await client.libraries()
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: chosen.appendingPathComponent("identity.json").path), "the id lives in the fixed folder only")
    }

    func testF2_AnIdMadeInAChosenFolderBeforeThisFixIsAdopted() async throws {
        let library = Library(root: root.appendingPathComponent("Library", isDirectory: true))
        try library.label(.broll, name: "B-roll")
        let chosen = root.appendingPathComponent("SSD/FindGoodBase", isDirectory: true)
        try FileManager.default.createDirectory(at: chosen, withIntermediateDirectories: true)
        let earlier = VaultID.make("loc")
        try Data(#"{"baseLocationId":"\#(earlier)"}"#.utf8).write(to: chosen.appendingPathComponent("identity.json"))
        let fixed = root.appendingPathComponent("DefaultState", isDirectory: true)
        let base = HomeBase(stateFolder: fixed, tokens: VaultTokens(url: root.appendingPathComponent("tokens.json")), name: "Studio",
                            routeSpeeds: RouteSpeeds(url: root.appendingPathComponent("speeds.json")))
        bases.append(base)
        try await base.start(HomeBaseSettings(isOn: true, port: 0, listen: "local", libraryFolders: [library.root.path], stateFolder: chosen.path))
        let started = await base.service()?.configuration.baseLocationId
        XCTAssertEqual(started, earlier)
        // Kept in the fixed folder from now on, so the default folder is the same base too.
        try await base.start(HomeBaseSettings(isOn: true, port: 0, listen: "local", libraryFolders: [library.root.path]))
        let restarted = await base.service()?.configuration.baseLocationId
        XCTAssertEqual(restarted, earlier)
    }

    func testF2_TheCommandLineWorksInTheStateFolderTheAppChose() async throws {
        let settingsURL = root.appendingPathComponent("settings.json")
        let chosen = root.appendingPathComponent("SSD/FindGoodBase", isDirectory: true)
        // Nothing saved: the default folder.
        XCTAssertEqual(HomeBaseSettings.workingStateFolder(explicit: nil, settingsURL: settingsURL), VaultServer.defaultStateFolder)
        try HomeBaseSettings(isOn: true, stateFolder: chosen.path).save(to: settingsURL)
        XCTAssertEqual(HomeBaseSettings.workingStateFolder(explicit: nil, settingsURL: settingsURL), chosen.standardizedFileURL)
        XCTAssertEqual(HomeBaseSettings.workingStateFolder(explicit: "  ", settingsURL: settingsURL), chosen.standardizedFileURL)
        let other = root.appendingPathComponent("Other", isDirectory: true)
        XCTAssertEqual(HomeBaseSettings.workingStateFolder(explicit: other.path, settingsURL: settingsURL), other.standardizedFileURL)

        // `findgood backup pause` (a DriveBackup in the folder the CLI works out) stops the app's loop's backup,
        // and the two share one run lock.
        let master = root.appendingPathComponent("RAID/RawFootage", isDirectory: true)
        try FileManager.default.createDirectory(at: master, withIntermediateDirectories: true)
        let config = BackupConfig(masterRoot: master, remote: "gdrive:Test", folders: [""])
        let falseRclone = RcloneRunner(executableURL: URL(fileURLWithPath: "/usr/bin/false"))
        let app = DriveBackup(config: config, runner: falseRclone, stateFolder: HomeBaseSettings.load(from: settingsURL).resolvedStateFolder)
        try app.resume()   // the app's ledger, as a base that has backed up has one
        let cli = DriveBackup(config: config, runner: falseRclone, stateFolder: HomeBaseSettings.workingStateFolder(explicit: nil, settingsURL: settingsURL))
        try cli.pause()
        XCTAssertTrue(app.status().paused, "the CLI's pause reached the app's backup")
        let held = try XCTUnwrap(try app.store.tryAcquireRunLock())
        XCTAssertNil(try cli.store.tryAcquireRunLock(patience: 0), "the CLI took a second run lock")
        held.release()
    }

    // MARK: F3. Housekeeping deletes only what FindGood made

    func testF3_HousekeepingLeavesWhatFindGoodNeverMade() throws {
        let fm = FileManager.default
        let state = root.appendingPathComponent("FolderSimonPicked", isDirectory: true)
        let old = Date().addingTimeInterval(-10 * 24 * 3600)
        func own(_ url: URL) throws {
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("Simon's own".utf8).write(to: url)
            try fm.setAttributes([.modificationDate: old], ofItemAtPath: url.path)
        }
        // The reviewer's repro: a folder under uploads/ and one under jobs/ with no job.json.
        let edit = state.appendingPathComponent("uploads/Bali edit/final.mov")
        let notes = state.appendingPathComponent("jobs/invoices-2026/notes.txt")
        // Look-alikes: a job_ folder that isn't a FindGood id, a spool name that isn't the server's, a body- with no uuid.
        let lookalike = state.appendingPathComponent("jobs/job_mine/job.json")
        let spoolish = state.appendingPathComponent("incoming-bodies/body-final.mov")
        let mine = state.appendingPathComponent("incoming-bodies/Simon notes.txt")
        for file in [edit, notes, lookalike, spoolish, mine] { try own(file) }
        // A real FindGood job id whose job.json names another job.
        let otherId = VaultID.make("job"), folderId = VaultID.make("job")
        let job = VaultJob(id: otherId, kind: "export", clipId: nil, state: .done, created: old, finished: old)
        let wrongName = state.appendingPathComponent("jobs/\(folderId)", isDirectory: true)
        try fm.createDirectory(at: wrongName, withIntermediateDirectories: true)
        try VaultJSON.encoder.encode(job).write(to: wrongName.appendingPathComponent("job.json"))
        // Symlinks are never followed: a job folder and a spool that point at Simon's things.
        let outside = root.appendingPathComponent("Elsewhere", isDirectory: true)
        let linkedId = VaultID.make("job")
        try fm.createDirectory(at: outside, withIntermediateDirectories: true)
        try VaultJSON.encoder.encode(VaultJob(id: linkedId, kind: "export", clipId: nil, state: .done, created: old, finished: old))
            .write(to: outside.appendingPathComponent("job.json"))
        try Data("keep".utf8).write(to: outside.appendingPathComponent("film.mov"))
        try fm.createSymbolicLink(at: state.appendingPathComponent("jobs/\(linkedId)"), withDestinationURL: outside)
        let target = outside.appendingPathComponent("film.mov")
        let linkedSpool = state.appendingPathComponent("incoming-bodies/body-\(UUID().uuidString)")
        try fm.createSymbolicLink(at: linkedSpool, withDestinationURL: target)

        let report = HomeBaseHousekeeping.clean(stateFolder: state)
        XCTAssertEqual(report.removedExports, [])
        XCTAssertEqual(report.removedSpools, [])
        for file in [edit, notes, lookalike, spoolish, mine, wrongName.appendingPathComponent("job.json"), target, outside.appendingPathComponent("job.json")] {
            XCTAssertTrue(fm.fileExists(atPath: file.path), "\(file.path) was deleted")
        }
        // The server clearing its spools at start: its own files only.
        let body = state.appendingPathComponent("incoming-bodies/body-\(UUID().uuidString)")
        let intake = state.appendingPathComponent("incoming-bodies/intake-\(UUID().uuidString)")
        for file in [body, intake] { try Data("x".utf8).write(to: file) }
        HomeBaseHousekeeping.clearSpools(in: state.appendingPathComponent("incoming-bodies"))
        XCTAssertFalse(fm.fileExists(atPath: body.path))
        XCTAssertFalse(fm.fileExists(atPath: intake.path))
        XCTAssertTrue(fm.fileExists(atPath: mine.path))
        XCTAssertTrue(fm.fileExists(atPath: spoolish.path))
        XCTAssertTrue(fm.fileExists(atPath: target.path), "a spool symlink's target was deleted")
    }

    // MARK: F4. Reading part of an export never deletes it; it expires after a day

    func testF4_ARangeReadNeverDeletesTheExportAndAnExpiredOneSaysSo() async throws {
        let library = Library(root: root.appendingPathComponent("BRoll", isDirectory: true))
        try library.label(.broll, name: "B-roll")
        let tokens = VaultTokens(url: root.appendingPathComponent("tokens.json"))
        let state = root.appendingPathComponent("state", isDirectory: true)
        let server = VaultServer(configuration: VaultServer.Configuration(libraries: [library], name: "Studio", version: "test", port: 0, listen: .local,
                                                                          stateFolder: state, tokens: tokens))
        let base = URL(string: "http://127.0.0.1:\(try await server.start())")!
        servers.append(server)
        let (secret, _) = try tokens.add(name: "CutGood", scopes: [.read, .original])
        let job = server.service.jobs.start(kind: "export", clipId: nil, request: nil) { folder in
            let file = folder.appendingPathComponent("clip 0.00-1.00 passthrough.mov")
            try Data(repeating: 7, count: 100_000).write(to: file)
            return (file, "video/quicktime", 1)
        }
        for _ in 0..<500 where server.service.jobs.job(job.id)?.state != .done { try await Task.sleep(for: .milliseconds(10)) }
        let session = URLSession(configuration: .ephemeral)
        func get(_ range: String?) async throws -> (Int, Data) {
            var request = URLRequest(url: base.appendingPathComponent("v1/jobs/\(job.id)/result"))
            request.setValue("Bearer \(secret)", forHTTPHeaderField: "Authorization")
            if let range { request.setValue(range, forHTTPHeaderField: "Range") }
            let (data, response) = try await session.data(for: request)
            return ((response as? HTTPURLResponse)?.statusCode ?? 0, data)
        }
        let tail = try await get("bytes=99990-")
        XCTAssertEqual(tail.0, 206)
        try await Task.sleep(for: .milliseconds(300))
        let whole = try await get(nil)
        XCTAssertEqual(whole.0, 200, "the result was deleted after a 10-byte read of its end")
        XCTAssertEqual(whole.1.count, 100_000)
        let twice = try await get(nil)
        XCTAssertEqual(twice.0, 200, "a second fetch of the whole result")

        // A day later it has expired: 410 in plain words, not "isn't finished yet".
        HomeBaseHousekeeping.clean(stateFolder: state, now: Date().addingTimeInterval(25 * 3600))
        let gone = try await get(nil)
        XCTAssertEqual(gone.0, 410)
        XCTAssertTrue(String(decoding: gone.1, as: UTF8.self).contains("expired"), String(decoding: gone.1, as: UTF8.self))
    }

    // MARK: F5. The prune guard

    func testF5_ATrackedClipIsNeverPrunedWithoutAVerifiedCopyElsewhere() throws {
        let library = Library(root: root.appendingPathComponent("Overlay", isDirectory: true))
        try library.label(.overlay, name: "Overlay")
        var here = VaultLocation(name: "Overlay", kind: .volume, role: .master, root: library.root.path)
        here.addOnly = false   // as VaultLibrariesLive.setUp makes it for Overlay and Music
        let mirror = VaultLocation(name: "Travel SSD", kind: .volume, role: .mirror, root: "/Volumes/TravelSSD/Overlay")
        try library.saveLocations(LocationRegistry(locations: [here, mirror]))
        let hash = String(repeating: "b", count: 64)
        func clip(_ id: String, _ locations: [ClipLocation]?) -> ClipRecord {
            var record = ClipRecord(id: id, source: .init(root: library.root.path, relativePath: "Found/\(id).mp4", byteSize: 10, modified: Date()))
            record.sha256 = hash
            record.locations = locations
            return record
        }
        func copy(_ at: String, verified: Bool = true) -> ClipLocation {
            ClipLocation(at: at, role: .original, sha256: hash, bytes: 10, verified: verified ? Date() : nil)
        }
        // Only verified copy here, on an Overlay master that isn't add-only: kept.
        XCTAssertNotNil(Pruning.vaultSkipReason(for: clip("fg1-r3onlyhere", [copy(here.id)]), in: library))
        // Tracked, but no verified copy anywhere: kept.
        XCTAssertNotNil(Pruning.vaultSkipReason(for: clip("fg1-r3unverified", [copy(here.id, verified: false), copy(mirror.id, verified: false)]), in: library))
        // Tracked, its only other verified copy at a location this library doesn't know: kept.
        XCTAssertNotNil(Pruning.vaultSkipReason(for: clip("fg1-r3unknown", [copy("loc_somewhereunknownzzzzzzzzz")]), in: library))
        // A verified copy at another known location: may go (Simon is fine with Overlay clips being fetched again).
        XCTAssertNil(Pruning.vaultSkipReason(for: clip("fg1-r3mirror", [copy(here.id), copy(mirror.id)]), in: library))
        // Not tracked by the vault at all: pruned as before.
        XCTAssertNil(Pruning.vaultSkipReason(for: clip("fg1-r3untracked", nil), in: library))

        // A library not in its own registry: tracked with no verified copy is kept.
        let loose = Library(root: root.appendingPathComponent("Loose", isDirectory: true))
        try loose.label(.overlay, name: "Loose")
        try loose.saveLocations(LocationRegistry(locations: [mirror]))
        XCTAssertNotNil(Pruning.vaultSkipReason(for: clip("fg1-r3loose", [copy(mirror.id, verified: false)]), in: loose))
        XCTAssertNil(Pruning.vaultSkipReason(for: clip("fg1-r3loose2", [copy(mirror.id)]), in: loose))
        // An add-only master (RawFootage) never gives anything up.
        var raw = here
        raw.addOnly = true
        try library.saveLocations(LocationRegistry(locations: [raw, mirror]))
        XCTAssertNotNil(Pruning.vaultSkipReason(for: clip("fg1-r3raw", [copy(raw.id), copy(mirror.id)]), in: library))
    }

    // MARK: F6. A spent budget: the backup loop waits without listing Drive or walking the master

    final class CountingRclone: RcloneRunning, @unchecked Sendable {
        let inner: LocalRclone
        private let lock = NSLock()
        private var lists = 0
        init(remoteRoot: URL) { inner = LocalRclone(remoteRoot: remoteRoot) }
        var listings: Int { lock.withLock { lists } }
        func run(arguments: [String], onProgress: (@Sendable (RcloneProgress) -> Void)?) async throws -> RcloneRunResult {
            if arguments.first == "lsjson" { lock.withLock { lists += 1 } }
            return try await inner.run(arguments: arguments, onProgress: onProgress)
        }
    }

    func testF6_ASpentBudgetSleepsUntilItHasRoomWithoutListing() async throws {
        let library = Library(root: root.appendingPathComponent("Library", isDirectory: true))
        try library.label(.broll, name: "B-roll")
        let master = root.appendingPathComponent("RAID/RawFootage", isDirectory: true)
        let drive = root.appendingPathComponent("Drive/RawFootage", isDirectory: true)
        let a = master.appendingPathComponent("MAY-26/a.mov"), b = master.appendingPathComponent("MAY-26/b.mov")
        try FileManager.default.createDirectory(at: a.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: drive, withIntermediateDirectories: true)
        try Data(repeating: 1, count: 1024).write(to: a)
        try Data(repeating: 2, count: 1024).write(to: b)
        let clock = ClockBox(Date(timeIntervalSince1970: 1_790_000_000))
        let rclone = CountingRclone(remoteRoot: drive)
        let base = HomeBase(stateFolder: root.appendingPathComponent("HomeBase", isDirectory: true),
                            tokens: VaultTokens(url: root.appendingPathComponent("tokens.json")), name: "Test base",
                            routeSpeeds: RouteSpeeds(url: root.appendingPathComponent("speeds.json")), backupSchedule: .anyTime,
                            dailyBudgetBytes: 1500, rclone: { rclone }, clock: { clock.now }, backupPollInterval: 0.05, backupRecheckInterval: 0.05)
        bases.append(base)
        try await base.start(HomeBaseSettings(isOn: true, port: 0, listen: "local", libraryFolders: [library.root.path], masterRoot: master.path,
                                              driveRemote: drive.path))
        func onDrive() -> Int { [a, b].filter { FileManager.default.fileExists(atPath: drive.appendingPathComponent("MAY-26/\($0.lastPathComponent)").path) }.count }
        let deadline = Date().addingTimeInterval(5)
        while onDrive() < 1 && Date() < deadline { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(onDrive(), 1, "one file fits the budget")
        try await Task.sleep(for: .milliseconds(300))
        let settled = rclone.listings
        // An arrival's nudge doesn't wake it either.
        await base.nudgeBackup(byHand: false)
        try await Task.sleep(for: .milliseconds(600))
        XCTAssertEqual(rclone.listings, settled, "Drive was listed again while the budget was spent")
        XCTAssertEqual(onDrive(), 1)

        // A day on, the budget has room: it carries on by itself.
        clock.now = clock.now.addingTimeInterval(25 * 3600)
        let later = Date().addingTimeInterval(5)
        while onDrive() < 2 && Date() < later { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(onDrive(), 2, "the second file went once the budget had room")
    }

    func testF6_TheBudgetHasRoomWhenEnoughOfTheDaysUploadsAgeOut() {
        let now = Date(timeIntervalSince1970: 1_790_000_000)
        var ledger = BackupLedger()
        ledger.transfers = [BackupTransferSample(at: now.addingTimeInterval(-20 * 3600), bytes: 600, durationSeconds: 1),
                            BackupTransferSample(at: now.addingTimeInterval(-2 * 3600), bytes: 600, durationSeconds: 1)]
        XCTAssertNil(ledger.budgetRoom(for: 300, budget: 1500, now: now), "room now")
        XCTAssertEqual(ledger.budgetRoom(for: 500, budget: 1500, now: now), now.addingTimeInterval(4 * 3600))
        XCTAssertEqual(ledger.budgetRoom(for: 1000, budget: 1500, now: now), now.addingTimeInterval(22 * 3600))
        XCTAssertNil(ledger.budgetRoom(for: 2000, budget: 1500, now: now), "never fits")
    }

    // MARK: F8. Needs a Look's Delete checks rule 3 right before the Trash, under the applier's lock

    func testF8_DeleteRefusesTheOnlyVerifiedCopyAndKeepsTheRequest() throws {
        let library = Library(root: root.appendingPathComponent("StudioSSD/B-Roll", isDirectory: true))
        let info = try library.label(.broll, name: "B-roll")
        let libraryId = try XCTUnwrap(info.id)
        let here = VaultLocation(name: "Studio SSD", kind: .volume, role: .mirror, root: library.root.path)
        let travel = VaultLocation(name: "Travel SSD", kind: .volume, role: .mirror, root: "/Volumes/TravelSSD/B-Roll")
        let raid = VaultLocation(name: "LocalRAID", kind: .volume, role: .master, root: root.appendingPathComponent("RAID").path, addOnly: true)
        try library.saveLocations(LocationRegistry(locations: [here, travel, raid]))
        let rel = "MAY-26/IMG_0001.MOV"
        let media = library.root.appendingPathComponent(rel)
        try FileManager.default.createDirectory(at: media.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("only-copy".utf8).write(to: media)
        let hash = String(repeating: "d", count: 64)
        var record = ClipRecord(id: "fg1-r3needsalook0000000000001", source: .init(root: library.root.path, relativePath: rel, byteSize: 9, modified: Date()))
        record.library = .init(relativePath: rel, copiedAt: Date())
        record.sha256 = hash
        // Verified here and on the travel SSD that asked to delete it (which may already have let its copy go).
        record.locations = [ClipLocation(at: here.id, role: .original, sha256: hash, bytes: 9, verified: Date()),
                            ClipLocation(at: travel.id, role: .original, sha256: hash, bytes: 9, verified: Date())]
        try library.save(record, sidecar: false)
        let stamp = VaultStamp(ms: 1_778_000_000_000, counter: 1, device: "dev_laptop")
        try FileIO.writeAtomically(try FileIO.encoder.encode(PendingDeleteList(requests: [
            DeleteRequest(id: "del_only", libraryId: libraryId, clipId: record.id, fromDevice: "dev_laptop", entrySeq: 1, stamp: stamp, reason: "Blurry")
        ])), to: VaultNeedsALook.pendingDeletesURL(in: library))

        XCTAssertThrowsError(try VaultNeedsALook.resolveDelete(id: "del_only", delete: true, in: library)) { error in
            XCTAssertTrue(error.localizedDescription.contains("only verified copy"), error.localizedDescription)
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: media.path), "the only verified copy went to the Trash")
        XCTAssertEqual(try VaultNeedsALook.loadDeleteRequests(in: library).map(\.id), ["del_only"], "a refused request stays")
        XCTAssertEqual(try library.record(record.id)?.locations?.count, 2)

        // A request the applier adds meanwhile is kept when another is resolved (one list, one lock).
        let applier = JournalApplier(library: library)
        _ = try applier.apply(entries: [JournalEntry(seq: 7, stamp: stamp, libraryId: libraryId, clipId: record.id, baseRev: nil, op: .requestDelete(reason: "Again"))],
                              from: "dev_laptop", journal: VaultID.make("jnl"))
        XCTAssertEqual(try VaultNeedsALook.loadDeleteRequests(in: library).count, 2)

        // Once it is on the master, verified, the copy here may go.
        _ = try library.update(record.id, sidecar: false) { $0.setLocation(ClipLocation(at: raid.id, role: .original, sha256: hash, bytes: 9, verified: Date())) }
        try VaultNeedsALook.resolveDelete(id: "del_only", delete: true, in: library)
        XCTAssertFalse(FileManager.default.fileExists(atPath: media.path))
        XCTAssertEqual(try VaultNeedsALook.loadDeleteRequests(in: library).count, 1, "the applier's request survived")
        XCTAssertEqual(Set(try library.record(record.id)?.locations?.map(\.at) ?? []), [travel.id, raid.id])
    }

    // MARK: F9. A 360 recording's members are found through the receipt, not by their original names

    func testF9_ARenamedLensIsFoundThroughItsReceipt() throws {
        let library = Library(root: root.appendingPathComponent("BRoll", isDirectory: true))
        try library.label(.broll, name: "B-roll")
        let master = root.appendingPathComponent("RAID/RawFootage", isDirectory: true)
        let folder = "MAY-26/BOM-KUL/X4"
        let lens0 = CaptureBundle.Member(relativePath: "X4/VID_20260512_101500_00_004.insv", role: .primary, bytes: 300)
        let lens1 = CaptureBundle.Member(relativePath: "X4/VID_20260512_101500_10_004.insv", role: .lens, bytes: 280)
        let capture = Capture360(bundle: CaptureBundle(id: lens0.relativePath, kind: .insta360, members: [lens0, lens1]))
        let source = ClipRecord.Source(root: master.path, relativePath: "\(folder)/VID_20260512_101500_00_004 2.insv", byteSize: 300, modified: Date())
        var record = ClipRecord(id: "fg1-r3threesixty00000000001", source: source)
        record.facts = capture.factsWithoutPreview(source: source)
        try library.save(record, sidecar: false)
        // Both lenses were filed as "… 2" (the plain names were another recording's, filed earlier).
        let mine0 = String(repeating: "1", count: 64), mine1 = String(repeating: "2", count: 64)
        let receipt = ArrivalReceipt(batchId: "bat_x", libraryId: "lib_x", locationId: "loc_raid", fromDevice: "dev_m", files: [
            .init(sentPath: lens0.relativePath, filedPath: "\(folder)/VID_20260512_101500_00_004 2.insv", bytes: 300, sha256: mine0),
            .init(sentPath: lens1.relativePath, filedPath: "\(folder)/VID_20260512_101500_10_004 2.insv", bytes: 280, sha256: mine1)
        ], verifiedAt: Date())
        try ArrivalFiling.markArrived(record, file: receipt.files[0], verified: receipt.verifiedAt, masterRoot: master, locationId: "loc_raid",
                                      library: library, applier: nil, receipt: receipt)
        let members = try XCTUnwrap(try library.record(record.id)?.capture360?.bundle.members)
        XCTAssertEqual(members.map(\.sha256), [mine0, mine1], "the other lens got no hash (or another recording's)")

        // The Drive check: a member with a hash is found by it; one without must be its size.
        let other = BackupLedgerEntry(relativePath: "\(folder)/VID_20260512_101500_10_004.insv", bytes: 999,
                                      localSha256: String(repeating: "9", count: 64), remoteSha256: String(repeating: "9", count: 64), state: .verified)
        let renamed = BackupLedgerEntry(relativePath: "\(folder)/VID_20260512_101500_10_004 2.insv", bytes: 280,
                                        localSha256: mine1, remoteSha256: mine1, state: .verified)
        var hashed = lens1
        hashed.sha256 = mine1
        XCTAssertFalse(BackupCatalogue.memberOnDrive(hashed, folder: folder, verified: [other.relativePath: other]), "another recording's file counted")
        XCTAssertTrue(BackupCatalogue.memberOnDrive(hashed, folder: folder, verified: [other.relativePath: other, renamed.relativePath: renamed]))
        XCTAssertFalse(BackupCatalogue.memberOnDrive(lens1, folder: folder, verified: [other.relativePath: other]), "a file of another size counted by its name")
    }

    // MARK: F10. RecordMerge corners

    func testF10_AnIndexPassKeepsMemberHashesAndAnEvictedCopyStaysAway() throws {
        let source = ClipRecord.Source(root: "/RAID", relativePath: "X4/VID_00_004.insv", byteSize: 300, modified: Date(timeIntervalSince1970: 1_790_000_000))
        let lens0 = CaptureBundle.Member(relativePath: "X4/VID_00_004.insv", role: .primary, bytes: 300)
        let lens1 = CaptureBundle.Member(relativePath: "X4/VID_10_004.insv", role: .lens, bytes: 280)
        let capture = Capture360(bundle: CaptureBundle(id: lens0.relativePath, kind: .insta360, members: [lens0, lens1]))
        var read = ClipRecord(id: "fg1-r3merge0000000000000001", source: source)
        read.facts = capture.factsWithoutPreview(source: source)
        let mirror = ClipLocation(at: "loc_mirrorzzzzzzzzzzzzzzzzzz", role: .original, sha256: nil, bytes: 300)
        let raid = ClipLocation(at: "loc_raidzzzzzzzzzzzzzzzzzzzz", role: .original, sha256: String(repeating: "a", count: 64), bytes: 300, verified: Date())
        read.locations = [mirror, raid]

        // Meanwhile: an arrival wrote the member hashes; a journal's evict took the mirror copy away.
        var now = read
        now.facts?.capture360?.bundle.members[0].sha256 = String(repeating: "1", count: 64)
        now.facts?.capture360?.bundle.members[1].sha256 = String(repeating: "2", count: 64)
        now.locations = [raid]
        // This writer: an index pass that refreshed facts (camera) and a verify pass that touched the mirror copy.
        var mine = read
        mine.facts?.camera = "Insta360 X4"
        var checked = mirror
        checked.sha256 = String(repeating: "a", count: 64)
        checked.verified = Date()
        mine.locations = [checked, raid]

        let merged = try RecordMerge.merge(original: read, mine: mine, current: now)
        XCTAssertEqual(merged.facts?.camera, "Insta360 X4")
        XCTAssertEqual(merged.capture360?.bundle.members.map(\.sha256), [String(repeating: "1", count: 64), String(repeating: "2", count: 64)],
                       "the index pass wiped the member hashes")
        XCTAssertEqual(merged.locations?.map(\.at), [raid.at], "the evicted copy came back")

        // A writer that changed the bundle itself still keeps a hash written meanwhile for a member it didn't touch.
        var rebundled = read
        rebundled.facts?.capture360?.bundle.members.append(.init(relativePath: "X4/LRV_00_004.lrv", role: .preview, bytes: 20))
        let kept = try RecordMerge.merge(original: read, mine: rebundled, current: now)
        XCTAssertEqual(kept.capture360?.bundle.members.map(\.sha256), [String(repeating: "1", count: 64), String(repeating: "2", count: 64), nil])
    }

    // MARK: F12. Seqs from before journal ids are never reason to skip a journal's own later entries

    func testF12_AJournalThatCarriesOnDoesntSkipItsLaterEntriesUnderTheOldNumbers() throws {
        let library = Library(root: root.appendingPathComponent("Base", isDirectory: true))
        let libraryId = try XCTUnwrap(try library.label(.broll, name: "Base").id)
        let rel = "MAY-26/IMG_0007.MOV"
        let file = library.root.appendingPathComponent(rel)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("seven".utf8).write(to: file)
        let record = ClipRecord(id: try Fingerprint.id(of: file, byteSize: 5), source: .init(root: library.root.path, relativePath: rel, byteSize: 5, modified: Date()))
        try library.save(record, sidecar: false)
        // Before ids: the Mac's two drives counted 1… alike, and the base saw 1–4 between them.
        try FileManager.default.createDirectory(at: library.workspace.appendingPathComponent("mirror"), withIntermediateDirectories: true)
        try Data(#"{"schema":"findgood.applier-state.v1","appliedSeqs":{"dev_m":[1,2,3,4]},"acknowledgedSeq":{"dev_m":4},"clips":{}}"#.utf8)
            .write(to: library.workspace.appendingPathComponent("mirror/applier-state.json"))
        let applier = JournalApplier(library: library)
        let journal = VaultID.make("jnl")
        var ms: Int64 = 10_000
        func entry(_ seq: Int, _ op: JournalEntry.Op) -> JournalEntry {
            ms += 1_000
            return JournalEntry(seq: seq, stamp: VaultStamp(ms: ms, counter: 0, device: "dev_m"), libraryId: libraryId, clipId: record.id, baseRev: nil, op: op)
        }
        // This drive had sent only 1 and 2; its first batch since resends 2 and a delete request under 1.
        let first = try applier.apply(entries: [entry(1, .requestDelete(reason: "dup")), entry(2, .setRating(2))], from: "dev_m", journal: journal, continuesDevice: true)
        XCTAssertEqual(first.applied, [2], "applied again: the old numbers may have been the other drive's")
        XCTAssertEqual(first.skippedDuplicates, [1])
        XCTAssertTrue(try applier.loadPendingDeletes().isEmpty, "a delete request under an old number came back")
        // Its later entries 3 and 4 (numbers the other drive used before): taken.
        let later = try applier.apply(entries: [entry(3, .setRating(3)), entry(4, .setRating(4))], from: "dev_m", journal: journal, continuesDevice: true)
        XCTAssertEqual(later.applied, [3, 4], "the journal's own later entries were skipped for ever")
        XCTAssertEqual(try library.record(record.id)?.rating, 4)
        // Sent again, they are duplicates now.
        let again = try applier.apply(entries: [entry(4, .setRating(1))], from: "dev_m", journal: journal, continuesDevice: true)
        XCTAssertEqual(again.skippedDuplicates, [4])
    }

    // MARK: F13. The status probe never makes a run say "already running"

    func testF13_ARunWaitsOutAStatusProbe() throws {
        let store = BackupLedgerStore(directory: root.appendingPathComponent("backup", isDirectory: true))
        let first = try XCTUnwrap(try store.tryAcquireRunLock())
        first.release()
        // Something holds the lock for a moment, as `isRunLockHeld` does while the page refreshes.
        let fd = Darwin.open(store.runLockURL.path, O_RDONLY | O_CLOEXEC)
        XCTAssertGreaterThanOrEqual(fd, 0)
        XCTAssertEqual(flock(fd, LOCK_SH | LOCK_NB), 0)
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.05) { _ = flock(fd, LOCK_UN); Darwin.close(fd) }
        let run = try store.tryAcquireRunLock()
        XCTAssertNotNil(run, "a run started during a status probe said another backup was running")
        // A probe while a run holds it says so, and doesn't disturb it.
        XCTAssertTrue(store.isRunLockHeld())
        run?.release()
        XCTAssertFalse(store.isRunLockHeld())
    }

    // MARK: Performance note: TripCheck looks only at each recording's own jobs

    func testTripCheckOn220RecordingsWithOldTripsInTheQueue() async throws {
        let trip = root.appendingPathComponent("TripSSD/MAY-26/BOM-KUL-ADL", isDirectory: true)
        let master = root.appendingPathComponent("RAID/RawFootage", isDirectory: true)
        try FileManager.default.createDirectory(at: master, withIntermediateDirectories: true)
        for i in 0..<220 {
            let file = trip.appendingPathComponent(String(format: "DCIM/100MEDIA/DJI_%04d.MP4", i))
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(repeating: UInt8(i % 251), count: 4096 + i).write(to: file)
        }
        let receiver = IngestReceiver(masterRoot: master, libraryId: "lib_test", locationId: "loc_raid", smallestChunk: 4 << 10)
        let book = ClearanceBook(folder: root.appendingPathComponent("app/receipts"))
        let queue = UploadQueue(stateURL: root.appendingPathComponent("app/queue.json"), endpoint: LocalUploadEndpoint(receiver: receiver),
                                deviceId: "dev_test", options: UploadQueue.Options(chunksInFlight: 2, retryDelay: 0.01, retryDelayCap: 0.05, chunkRetries: 4),
                                clearance: book)
        let plan = try IngestPlanner.plan(folder: trip, trip: TripName(month: "MAY-26", route: "BOM-KUL-ADL"), chunkSize: 64 << 10)
        try await queue.add(plan)
        await queue.waitUntilIdle()
        var snapshot = await queue.snapshot
        await queue.shutdown()
        // Old trips still in the queue: 20,000 jobs of other batches.
        let old = snapshot.jobs[0]
        snapshot.jobs += (0..<20_000).map { i in
            var job = old
            job.id = "xfr_old\(i)"
            job.batchId = "bat_old\(i / 200)"
            return job
        }
        let scan = try TripScan.take(trip)
        let t0 = Date()
        let check = TripCheck.check(scan, queue: snapshot, book: book)
        let took = Date().timeIntervalSince(t0)
        XCTAssertEqual(check.rows.count, 220)
        XCTAssertTrue(check.allSafe)
        print(String(format: "R3-P check with 20k old jobs: %.1f ms", took * 1000))
        XCTAssertLessThan(took, 0.5, "TripCheck walked every job for every recording")
    }
}
