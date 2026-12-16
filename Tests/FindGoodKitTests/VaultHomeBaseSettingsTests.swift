import XCTest
@testable import FindGoodKit

/// The home base's saved settings and what `HomeBase.start` makes of them. Temporary folders, 127.0.0.1, a fake rclone.
final class VaultHomeBaseSettingsTests: XCTestCase {
    var scratch: URL!
    var base: HomeBase?

    override func setUpWithError() throws {
        scratch = FileManager.default.temporaryDirectory.appendingPathComponent("vault-base-settings-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        await base?.stop()
        if let scratch { try? FileManager.default.removeItem(at: scratch) }
    }

    func testOldSettingsWithoutTheBackupScheduleOrFoldersStillRead() throws {
        let url = scratch.appendingPathComponent("settings.json")
        try Data(#"{"isOn":true,"port":7790,"listen":"local","libraryFolders":["/x"],"driveRemote":"gdrive:FF"}"#.utf8).write(to: url)
        let old = HomeBaseSettings.load(from: url)
        XCTAssertTrue(old.isOn)
        XCTAssertEqual(old.port, 7790)
        XCTAssertEqual(old.driveRemote, "gdrive:FF")
        XCTAssertEqual(old.backupSchedule, .overnight)
        XCTAssertEqual(old.backupFolders, ["RawFootage"])

        var changed = old
        changed.backupSchedule = .anyTime
        changed.backupFolders = ["RawFootage", "Stills"]
        try changed.save(to: url)
        XCTAssertEqual(HomeBaseSettings.load(from: url), changed)
    }

    func testBackupFoldersUnderTheMaster() throws {
        let master = scratch.appendingPathComponent("RAID/RawFootage", isDirectory: true)
        try FileManager.default.createDirectory(at: master.appendingPathComponent("MAY-26"), withIntermediateDirectories: true)
        // The master is the RawFootage folder: "RawFootage" means all of it.
        XCTAssertEqual(HomeBase.backupFolders(["RawFootage"], masterRoot: master), [""])
        XCTAssertEqual(HomeBase.backupFolders([], masterRoot: master), [""])
        XCTAssertEqual(HomeBase.backupFolders(["MAY-26/"], masterRoot: master), ["MAY-26"])
        XCTAssertEqual(HomeBase.backupFolders(["MAY-26", "RawFootage"], masterRoot: master), [""])
        // A master that holds a RawFootage folder of its own backs up just that.
        let raid = scratch.appendingPathComponent("RAID", isDirectory: true)
        XCTAssertEqual(HomeBase.backupFolders(["RawFootage"], masterRoot: raid), ["RawFootage"])
    }

    func testTheBaseBacksUpOnTheSettingsSchedule() async throws {
        let library = Library(root: scratch.appendingPathComponent("Library", isDirectory: true))
        try library.label(.broll, name: "B-roll")
        let master = scratch.appendingPathComponent("RAID/RawFootage", isDirectory: true)
        let drive = scratch.appendingPathComponent("Drive/RawFootage", isDirectory: true)
        for folder in [master, drive] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        let remote = drive
        let base = HomeBase(stateFolder: scratch.appendingPathComponent("HomeBase", isDirectory: true),
                            tokens: VaultTokens(url: scratch.appendingPathComponent("tokens.json")), name: "Test base",
                            routeSpeeds: RouteSpeeds(url: scratch.appendingPathComponent("speeds.json")), rclone: { LocalRclone(remoteRoot: remote) })
        self.base = base
        var settings = HomeBaseSettings(isOn: true, port: 0, listen: "local", libraryFolders: [library.root.path], masterRoot: master.path,
                                        driveRemote: drive.path)
        try await base.start(settings)
        let firstBackup = await base.backup()
        var backup = try XCTUnwrap(firstBackup)
        XCTAssertEqual(backup.config.schedule, .overnight)
        XCTAssertEqual(backup.config.folders, [""])

        settings.backupSchedule = .anyTime
        let status = try await base.start(settings)
        XCTAssertTrue(status.running)
        XCTAssertNil(status.problem)
        let laterBackup = await base.backup()
        backup = try XCTUnwrap(laterBackup)
        XCTAssertEqual(backup.config.schedule, .anyTime)
    }

    func testHomeBaseRunsDriveBackupInBackground() async throws {
        let library = Library(root: scratch.appendingPathComponent("Library", isDirectory: true))
        try library.label(.broll, name: "B-roll")
        let master = scratch.appendingPathComponent("RAID/RawFootage", isDirectory: true)
        let drive = scratch.appendingPathComponent("Drive/RawFootage", isDirectory: true)
        let clip = master.appendingPathComponent("MAY-26/SYD-MEL/clip.mov")
        try FileManager.default.createDirectory(at: clip.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: drive, withIntermediateDirectories: true)
        try Data(repeating: 42, count: 2048).write(to: clip)

        let remote = drive
        let base = HomeBase(stateFolder: scratch.appendingPathComponent("HomeBase", isDirectory: true),
                            tokens: VaultTokens(url: scratch.appendingPathComponent("tokens.json")), name: "Test base",
                            routeSpeeds: RouteSpeeds(url: scratch.appendingPathComponent("speeds.json")),
                            rclone: { LocalRclone(remoteRoot: remote) })
        self.base = base
        let settings = HomeBaseSettings(isOn: true, port: 0, listen: "local", libraryFolders: [library.root.path], masterRoot: master.path,
                                        driveRemote: drive.path, backupSchedule: .anyTime)
        try await base.start(settings)

        let backedUpFile = drive.appendingPathComponent("MAY-26/SYD-MEL/clip.mov")
        let deadline = Date().addingTimeInterval(3)
        while !FileManager.default.fileExists(atPath: backedUpFile.path) && Date() < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: backedUpFile.path), "HomeBase must actually run DriveBackup in the background")
    }

    func testHomeBaseBackupHonoursSchedulePauseAndStopsCleanly() async throws {
        let library = Library(root: scratch.appendingPathComponent("Library", isDirectory: true))
        try library.label(.broll, name: "B-roll")
        let master = scratch.appendingPathComponent("RAID/RawFootage", isDirectory: true)
        let drive = scratch.appendingPathComponent("Drive/RawFootage", isDirectory: true)
        let clip = master.appendingPathComponent("MAY-26/SYD-MEL/overnight.mov")
        try FileManager.default.createDirectory(at: clip.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: drive, withIntermediateDirectories: true)
        try Data(repeating: 9, count: 1024).write(to: clip)

        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(secondsFromGMT: 0)!
        let daytime = utc.date(from: DateComponents(year: 2026, month: 5, day: 12, hour: 14, minute: 0))!
        let nighttime = utc.date(from: DateComponents(year: 2026, month: 5, day: 13, hour: 1, minute: 0))!
        final class ClockBox: @unchecked Sendable {
            private let lock = NSLock()
            private var value: Date
            init(_ d: Date) { value = d }
            var now: Date { get { lock.withLock { value } } set { lock.withLock { value = newValue } } }
        }
        let clock = ClockBox(daytime)

        let remote = drive
        let base = HomeBase(stateFolder: scratch.appendingPathComponent("HomeBase", isDirectory: true),
                            tokens: VaultTokens(url: scratch.appendingPathComponent("tokens.json")), name: "Test base",
                            routeSpeeds: RouteSpeeds(url: scratch.appendingPathComponent("speeds.json")),
                            rclone: { LocalRclone(remoteRoot: remote) },
                            calendar: utc, clock: { clock.now }, backupPollInterval: 0.05, backupRecheckInterval: 0.05)
        self.base = base
        let settings = HomeBaseSettings(isOn: true, port: 0, listen: "local", libraryFolders: [library.root.path], masterRoot: master.path,
                                        driveRemote: drive.path, backupSchedule: .overnight)
        try await base.start(settings)
        let maybeBackup = await base.backup()
        let backup = try XCTUnwrap(maybeBackup)

        // Outside overnight window (14:00): must NOT upload.
        try await Task.sleep(for: .milliseconds(250))
        let backedUpFile = drive.appendingPathComponent("MAY-26/SYD-MEL/overnight.mov")
        XCTAssertFalse(FileManager.default.fileExists(atPath: backedUpFile.path), "Must not upload outside overnight schedule")

        // Pause before entering overnight window (01:00): must honour pause and still NOT upload.
        try backup.pause()
        clock.now = nighttime
        await base.nudgeBackup()
        try await Task.sleep(for: .milliseconds(250))
        XCTAssertFalse(FileManager.default.fileExists(atPath: backedUpFile.path), "Must honour pause even inside schedule window")

        // Resume: uploads right away.
        try backup.resume()
        await base.nudgeBackup()
        let deadline = Date().addingTimeInterval(3)
        while !FileManager.default.fileExists(atPath: backedUpFile.path) && Date() < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: backedUpFile.path), "Must upload once resumed inside window")

        // stop() stops the scheduler cleanly and leaves no run lock held.
        await base.stop()
        XCTAssertFalse(backup.isRunning)
        XCTAssertFalse(backup.store.isRunLockHeld())
    }

    func testHomeBaseCleansOldExportResultsOnStart() async throws {
        let library = Library(root: scratch.appendingPathComponent("Library", isDirectory: true))
        try library.label(.broll, name: "B-roll")
        let state = scratch.appendingPathComponent("HomeBase", isDirectory: true)

        let now = Date()
        let oldDate = now.addingTimeInterval(-26 * 3600)
        let freshDate = now.addingTimeInterval(-1 * 3600)

        let oldJobDir = state.appendingPathComponent("jobs/job_oldexportaaaaaaaaaaaaaaaaa", isDirectory: true)
        let freshJobDir = state.appendingPathComponent("jobs/job_freshexportaaaaaaaaaaaaaaa", isDirectory: true)
        try FileManager.default.createDirectory(at: oldJobDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: freshJobDir, withIntermediateDirectories: true)

        let oldJob = VaultJob(id: "job_oldexportaaaaaaaaaaaaaaaaa", kind: "export", clipId: "fg1-a", state: .done, created: oldDate, finished: oldDate,
                              result: VaultJob.Result(fileName: "old.mov", bytes: 4096, sha256: String(repeating: "a", count: 64), contentType: "video/quicktime", durationSec: 2, url: "/v1/jobs/job_oldexportaaaaaaaaaaaaaaaaa/result"))
        let freshJob = VaultJob(id: "job_freshexportaaaaaaaaaaaaaaa", kind: "export", clipId: "fg1-b", state: .done, created: freshDate, finished: freshDate,
                                result: VaultJob.Result(fileName: "fresh.mov", bytes: 4096, sha256: String(repeating: "b", count: 64), contentType: "video/quicktime", durationSec: 2, url: "/v1/jobs/job_freshexportaaaaaaaaaaaaaaa/result"))
        try VaultJSON.encoder.encode(oldJob).write(to: oldJobDir.appendingPathComponent("job.json"))
        try Data(repeating: 1, count: 4096).write(to: oldJobDir.appendingPathComponent("old.mov"))
        try FileManager.default.setAttributes([.modificationDate: oldDate], ofItemAtPath: oldJobDir.path)

        try VaultJSON.encoder.encode(freshJob).write(to: freshJobDir.appendingPathComponent("job.json"))
        try Data(repeating: 2, count: 4096).write(to: freshJobDir.appendingPathComponent("fresh.mov"))

        let base = HomeBase(stateFolder: state, tokens: VaultTokens(url: scratch.appendingPathComponent("tokens.json")), name: "Test base",
                            routeSpeeds: RouteSpeeds(url: scratch.appendingPathComponent("speeds.json")))
        self.base = base
        let settings = HomeBaseSettings(isOn: true, port: 0, listen: "local", libraryFolders: [library.root.path])
        try await base.start(settings)

        XCTAssertFalse(FileManager.default.fileExists(atPath: oldJobDir.path), "Export results older than 24 h must be cleaned up")
        XCTAssertTrue(FileManager.default.fileExists(atPath: freshJobDir.appendingPathComponent("fresh.mov").path), "Fresh export results under 24 h must stay")
    }

    func testHousekeepingRemovesExportsAndSpoolsOldestFirstAndKeepsActive() throws {
        let state = scratch.appendingPathComponent("HousekeepingState", isDirectory: true)
        let now = Date()

        var ids: [String: String] = [:]
        func makeJob(_ name: String, state jobState: VaultJob.State, ageSeconds: TimeInterval, bytes: Int = 1024) throws -> URL {
            let id = VaultID.make("job")
            ids[id] = name
            let dir = state.appendingPathComponent("jobs/\(id)", isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let at = now.addingTimeInterval(-ageSeconds)
            let job = VaultJob(id: id, kind: "export", clipId: "fg1-x", state: jobState, created: at, finished: jobState == .running ? nil : at)
            try VaultJSON.encoder.encode(job).write(to: dir.appendingPathComponent("job.json"))
            try Data(repeating: 5, count: bytes).write(to: dir.appendingPathComponent("clip.mov"))
            return dir
        }

        let oldest = try makeJob("oldest", state: .done, ageSeconds: 72 * 3600)
        let older = try makeJob("older", state: .done, ageSeconds: 30 * 3600)
        let fresh = try makeJob("fresh", state: .done, ageSeconds: 3600)
        let active = try makeJob("active", state: .running, ageSeconds: 48 * 3600)

        let bodiesDir = state.appendingPathComponent("incoming-bodies", isDirectory: true)
        try FileManager.default.createDirectory(at: bodiesDir, withIntermediateDirectories: true)
        let oldestSpool = bodiesDir.appendingPathComponent("body-\(UUID().uuidString)")
        let olderSpool = bodiesDir.appendingPathComponent("intake-\(UUID().uuidString)")
        let recentSpool = bodiesDir.appendingPathComponent("body-\(UUID().uuidString)")
        try Data(repeating: 1, count: 2048).write(to: oldestSpool)
        try Data(repeating: 2, count: 2048).write(to: olderSpool)
        try Data(repeating: 3, count: 2048).write(to: recentSpool)
        try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-12 * 86_400)], ofItemAtPath: oldestSpool.path)
        try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-8 * 86_400)], ofItemAtPath: olderSpool.path)
        try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-2 * 86_400)], ofItemAtPath: recentSpool.path)

        let beforeBytes = HomeBaseHousekeeping.folderSize(state)
        XCTAssertGreaterThan(beforeBytes, 0)

        let report = HomeBaseHousekeeping.clean(stateFolder: state, now: now)
        XCTAssertEqual(report.removedExports.map { ids[$0] }, ["oldest", "older"], "Expired exports removed oldest first")
        XCTAssertEqual(report.removedSpools, [oldestSpool.lastPathComponent, olderSpool.lastPathComponent], "Abandoned spools > 7 days removed oldest first")
        XCTAssertGreaterThan(report.bytesFreed, 0)

        XCTAssertFalse(FileManager.default.fileExists(atPath: oldest.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: older.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: fresh.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: active.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: oldestSpool.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: olderSpool.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: recentSpool.path))
    }

    func testHomeBaseSettingsCustomStateFolder() async throws {
        let library = Library(root: scratch.appendingPathComponent("Library", isDirectory: true))
        try library.label(.broll, name: "B-roll")
        let customState = scratch.appendingPathComponent("ExternalSSD/HomeBaseState", isDirectory: true)
        let settingsURL = scratch.appendingPathComponent("settings.json")

        let defaultSettings = HomeBaseSettings()
        XCTAssertNil(defaultSettings.stateFolder)
        XCTAssertEqual(defaultSettings.resolvedStateFolder, VaultServer.defaultStateFolder)

        var settings = HomeBaseSettings(isOn: true, port: 0, listen: "local", libraryFolders: [library.root.path], stateFolder: customState.path)
        try settings.save(to: settingsURL)
        let reloaded = HomeBaseSettings.load(from: settingsURL)
        XCTAssertEqual(reloaded.stateFolder, customState.path)
        XCTAssertEqual(reloaded.resolvedStateFolder, customState.standardizedFileURL)

        let base = HomeBase(stateFolder: scratch.appendingPathComponent("DefaultState", isDirectory: true),
                            tokens: VaultTokens(url: scratch.appendingPathComponent("tokens.json")), name: "Test base",
                            routeSpeeds: RouteSpeeds(url: scratch.appendingPathComponent("speeds.json")))
        self.base = base
        try await base.start(reloaded)
        let active = await base.currentStateFolder()
        XCTAssertEqual(active, customState.standardizedFileURL)
        // The base's identity stays in the fixed folder (round 3, F2): choosing a folder never makes it a new base.
        XCTAssertTrue(FileManager.default.fileExists(atPath: scratch.appendingPathComponent("DefaultState/identity.json").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: customState.appendingPathComponent("identity.json").path))
    }

    func testVaultInitRefusesInvalidMasterFolders() throws {
        let library = Library(root: scratch.appendingPathComponent("TravelSSD/B-Roll", isDirectory: true))
        try library.label(.broll, name: "B-roll")

        // Equal to the library folder: refused.
        XCTAssertThrowsError(try VaultInit.plan(library, options: .init(master: library.root.path)))

        // Inside the library folder: refused.
        let inside = library.root.appendingPathComponent("RawFootage", isDirectory: true)
        try FileManager.default.createDirectory(at: inside, withIntermediateDirectories: true)
        XCTAssertThrowsError(try VaultInit.plan(library, options: .init(master: inside.path)),
                             "Master inside library folder must be refused")

        // Another folder that holds a .findgood of its own: refused.
        let otherLib = Library(root: scratch.appendingPathComponent("OtherDrive/B-Roll", isDirectory: true))
        try otherLib.label(.broll, name: "Other B-roll")
        XCTAssertThrowsError(try VaultInit.plan(library, options: .init(master: otherLib.root.path)),
                             "Master holding a .findgood of its own must be refused")

        // A real archive folder (no .findgood, outside library): allowed.
        let archive = scratch.appendingPathComponent("LocalRAID/RawFootage", isDirectory: true)
        try FileManager.default.createDirectory(at: archive, withIntermediateDirectories: true)
        let plan = try VaultInit.plan(library, options: .init(master: archive.path))
        XCTAssertEqual(plan.master?.root, archive.standardizedFileURL.path)
        XCTAssertEqual(plan.master?.addOnly, true)
        XCTAssertEqual(plan.mirror.role, .mirror)
    }

    func testNeedsALookResolvesConflictsAndNeverDeletesOnMaster() throws {
        // 1. A mirror library (separate master) where Delete moves only the mirror copy to the Trash.
        let mirror = Library(root: scratch.appendingPathComponent("TravelSSD/B-Roll", isDirectory: true))
        let info = try mirror.label(.broll, name: "B-roll")
        let libId = try XCTUnwrap(info.id)
        let masterDir = scratch.appendingPathComponent("LocalRAID/RawFootage", isDirectory: true)
        try FileManager.default.createDirectory(at: masterDir, withIntermediateDirectories: true)
        let mirrorLoc = VaultLocation(name: "Travel SSD", kind: .volume, role: .mirror, root: mirror.root.path)
        let masterLoc = VaultLocation(name: "LocalRAID", kind: .volume, role: .master, root: masterDir.path, addOnly: true)
        try mirror.saveLocations(LocationRegistry(locations: [mirrorLoc, masterLoc]))

        let rel = "MAY-26/SYD-MEL/IMG_001.MOV"
        let media = mirror.root.appendingPathComponent(rel)
        let sidecar = URL(fileURLWithPath: media.path + ".findgood.json")
        try FileManager.default.createDirectory(at: media.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("mirror-clip".utf8).write(to: media)
        try Data("{}".utf8).write(to: sidecar)

        var record = ClipRecord(id: "fg1-needsalook00000000000001",
                                source: .init(root: masterDir.path, relativePath: rel, byteSize: 11, modified: Date()))
        record.library = .init(relativePath: rel, copiedAt: Date())
        record.review = .init(decision: .keep)
        record.rating = 3
        // Filed into the master too (rule 3: another verified copy), so the mirror's copy may go.
        let hash = String(repeating: "c", count: 64)
        record.sha256 = hash
        record.locations = [ClipLocation(at: mirrorLoc.id, role: .original, sha256: hash, bytes: 11, verified: Date()),
                            ClipLocation(at: masterLoc.id, role: .original, sha256: hash, bytes: 11, verified: Date())]
        try mirror.save(record, sidecar: false)

        let stamp = VaultStamp(ms: 1_778_000_000_000, counter: 1, device: "dev_laptop")
        let conflicts = NeedsALookList(items: [
            NeedsALookItem(id: "nal_review", libraryId: libId, clipId: record.id, field: .review,
                           masterValue: "keep", mirrorValue: "reject", fromDevice: "dev_laptop",
                           entrySeq: 1, entryStamp: stamp, entryBaseRev: 0, masterRev: 1,
                           reason: "Kept on base, rejected on laptop."),
            NeedsALookItem(id: "nal_rating", libraryId: libId, clipId: record.id, field: .rating,
                           masterValue: "3", mirrorValue: "5", fromDevice: "dev_laptop",
                           entrySeq: 2, entryStamp: stamp, entryBaseRev: 0, masterRev: 1,
                           reason: "Rated 3 on base, 5 on laptop.")
        ])
        try FileIO.writeAtomically(try FileIO.encoder.encode(conflicts), to: VaultNeedsALook.needsALookURL(in: mirror))

        let deletes = PendingDeleteList(requests: [
            DeleteRequest(id: "del_keep", libraryId: libId, clipId: record.id, fromDevice: "dev_laptop", entrySeq: 3, stamp: stamp, reason: "Duplicate"),
            DeleteRequest(id: "del_trash", libraryId: libId, clipId: record.id, fromDevice: "dev_laptop", entrySeq: 4, stamp: stamp, reason: "Out of focus")
        ])
        try FileIO.writeAtomically(try FileIO.encoder.encode(deletes), to: VaultNeedsALook.pendingDeletesURL(in: mirror))

        XCTAssertEqual(VaultNeedsALook.count(in: mirror), 4)
        XCTAssertFalse(VaultNeedsALook.isMasterLocation(mirror))

        // Keep base for review conflict.
        try VaultNeedsALook.resolveConflict(id: "nal_review", takeMirror: false, in: mirror)
        XCTAssertEqual(try mirror.record(record.id)?.review?.decision, .keep)
        XCTAssertEqual(try VaultNeedsALook.loadConflicts(in: mirror).map(\.id), ["nal_rating"])

        // Take mirror for rating conflict.
        try VaultNeedsALook.resolveConflict(id: "nal_rating", takeMirror: true, in: mirror)
        XCTAssertEqual(try mirror.record(record.id)?.rating, 5)
        XCTAssertTrue(try VaultNeedsALook.loadConflicts(in: mirror).isEmpty)

        // Keep on first delete request: file stays untouched.
        try VaultNeedsALook.resolveDelete(id: "del_keep", delete: false, in: mirror)
        XCTAssertTrue(FileManager.default.fileExists(atPath: media.path))
        XCTAssertEqual(try VaultNeedsALook.loadDeleteRequests(in: mirror).map(\.id), ["del_trash"])

        // Delete on second request (non-master mirror): moves copy and sidecar to Trash.
        try VaultNeedsALook.resolveDelete(id: "del_trash", delete: true, in: mirror)
        XCTAssertFalse(FileManager.default.fileExists(atPath: media.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: sidecar.path))
        XCTAssertTrue(try VaultNeedsALook.loadDeleteRequests(in: mirror).isEmpty)
        XCTAssertEqual(VaultNeedsALook.count(in: mirror), 0)
        XCTAssertEqual(try mirror.record(record.id)?.locations?.map(\.at), [masterLoc.id], "the mirror's copy is off the record")
        XCTAssertEqual(try mirror.record(record.id)?.rating, 5, "the record was changed in place, not saved over")

        // 2. On a master location: delete MUST be refused and the file must stay untouched.
        let masterLib = Library(root: scratch.appendingPathComponent("MasterOverlay", isDirectory: true))
        let masterInfo = try masterLib.label(.overlay, name: "Overlay")
        try masterLib.saveLocations(LocationRegistry(locations: [
            VaultLocation(name: "Master SSD", kind: .volume, role: .master, root: masterLib.root.path, addOnly: false)
        ]))
        let masterMedia = masterLib.root.appendingPathComponent("Found/clip.mov")
        try FileManager.default.createDirectory(at: masterMedia.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("master-bytes".utf8).write(to: masterMedia)
        var masterRec = ClipRecord(id: "fg1-masterclip00000000000001",
                                   source: .init(root: masterLib.root.path, relativePath: "Found/clip.mov", byteSize: 12, modified: Date()))
        masterRec.library = .init(relativePath: "Found/clip.mov", copiedAt: Date())
        try masterLib.save(masterRec, sidecar: false)
        let masterDeletes = PendingDeleteList(requests: [
            DeleteRequest(id: "del_master", libraryId: masterInfo.id ?? "", clipId: masterRec.id, fromDevice: "dev_laptop", entrySeq: 1, stamp: stamp, reason: "Try delete")
        ])
        try FileIO.writeAtomically(try FileIO.encoder.encode(masterDeletes), to: VaultNeedsALook.pendingDeletesURL(in: masterLib))

        XCTAssertTrue(VaultNeedsALook.isMasterLocation(masterLib))
        XCTAssertThrowsError(try VaultNeedsALook.resolveDelete(id: "del_master", delete: true, in: masterLib)) { err in
            XCTAssertTrue(err.localizedDescription.lowercased().contains("master"), "Expected plain master protection message: \(err.localizedDescription)")
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: masterMedia.path), "Master file must never be deleted")
        // Keep still dismisses the request cleanly.
        try VaultNeedsALook.resolveDelete(id: "del_master", delete: false, in: masterLib)
        XCTAssertTrue(try VaultNeedsALook.loadDeleteRequests(in: masterLib).isEmpty)
    }

    func testPruneNeverTrashesOnlyVerifiedCopy() throws {
        let overlay = Library(root: scratch.appendingPathComponent("Overlay", isDirectory: true))
        try overlay.label(.overlay, name: "Overlay")
        let here = VaultLocation(name: "Overlay SSD", kind: .volume, role: .master, root: overlay.root.path, addOnly: false)
        let drive = VaultLocation(name: "Google Drive", kind: .googleDrive, role: .backup, root: "gdrive:Overlay")
        try overlay.saveLocations(LocationRegistry(locations: [here, drive]))

        let relOnly = "Found/intake/only.mov"
        let onlyFile = overlay.root.appendingPathComponent(relOnly)
        try FileManager.default.createDirectory(at: onlyFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("only-copy-bytes".utf8).write(to: onlyFile)
        let onlyHash = try ContentHash.sha256(of: onlyFile)
        var onlyRec = ClipRecord(id: "fg1-pruneonly000000000000001",
                                 source: .init(root: overlay.root.path, relativePath: relOnly, byteSize: 15, modified: Date()))
        onlyRec.library = .init(relativePath: relOnly, copiedAt: Date())
        onlyRec.origin = .init(url: "https://example.com/1", fetched: Date().addingTimeInterval(-365 * 86_400))
        onlyRec.review = .init(decision: .reject)
        onlyRec.sha256 = onlyHash
        onlyRec.locations = [ClipLocation(at: here.id, role: .original, sha256: onlyHash, bytes: 15, verified: Date())]
        try overlay.save(onlyRec)

        // A second clip that IS verified on Google Drive as well: safe to prune.
        let relBackedUp = "Found/intake/backedup.mov"
        let backedUpFile = overlay.root.appendingPathComponent(relBackedUp)
        try Data("backed-up-bytes".utf8).write(to: backedUpFile)
        let backedUpHash = try ContentHash.sha256(of: backedUpFile)
        var backedUpRec = ClipRecord(id: "fg1-pruneback000000000000002",
                                     source: .init(root: overlay.root.path, relativePath: relBackedUp, byteSize: 15, modified: Date()))
        backedUpRec.library = .init(relativePath: relBackedUp, copiedAt: Date())
        backedUpRec.origin = .init(url: "https://example.com/2", fetched: Date().addingTimeInterval(-365 * 86_400))
        backedUpRec.review = .init(decision: .reject)
        backedUpRec.sha256 = backedUpHash
        backedUpRec.locations = [
            ClipLocation(at: here.id, role: .original, sha256: backedUpHash, bytes: 15, verified: Date()),
            ClipLocation(at: drive.id, role: .original, sha256: backedUpHash, bytes: 15, verified: Date())
        ]
        try overlay.save(backedUpRec)

        let plan = Pruning.plan(overlay.loadRecords(), in: overlay)
        XCTAssertEqual(plan.skipped.map(\.record.id), [onlyRec.id])
        XCTAssertTrue(plan.skipped.first?.reason.lowercased().contains("only verified copy") == true,
                      "Expected plain reason explaining why it was skipped, got: \(plan.skipped.first?.reason ?? "")")
        XCTAssertEqual(plan.allowed.map(\.record.id), [backedUpRec.id])

        // Attempting to trash the only verified copy must fail and leave the file intact.
        XCTAssertThrowsError(try Pruning.trash(onlyRec, in: overlay))
        XCTAssertTrue(FileManager.default.fileExists(atPath: onlyFile.path), "Only verified copy must never be trashed by prune")

        // The clip with a verified copy on Drive can be moved to the Trash cleanly.
        let freed = try Pruning.trash(backedUpRec, in: overlay)
        XCTAssertEqual(freed, 15)
        XCTAssertFalse(FileManager.default.fileExists(atPath: backedUpFile.path))

        // A pre-vault library (no locations.json, no record.locations) still allows pruning as before.
        let preVault = Library(root: scratch.appendingPathComponent("PreVaultOverlay", isDirectory: true))
        try preVault.label(.overlay, name: "Pre-vault Overlay")
        let relOld = "Found/old.mov"
        let oldFile = preVault.root.appendingPathComponent(relOld)
        try FileManager.default.createDirectory(at: oldFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("old-bytes".utf8).write(to: oldFile)
        var oldRec = ClipRecord(id: "fg1-pruneold0000000000000003",
                                source: .init(root: preVault.root.path, relativePath: relOld, byteSize: 9, modified: Date()))
        oldRec.library = .init(relativePath: relOld, copiedAt: Date())
        oldRec.origin = .init(url: "https://example.com/3", fetched: Date().addingTimeInterval(-365 * 86_400))
        oldRec.review = .init(decision: .reject)
        try preVault.save(oldRec)
        let prePlan = Pruning.plan(preVault.loadRecords(), in: preVault)
        XCTAssertEqual(prePlan.allowed.map(\.record.id), [oldRec.id])
        XCTAssertTrue(prePlan.skipped.isEmpty)
        XCTAssertEqual(try Pruning.trash(oldRec, in: preVault), 9)
    }
}

/// Pairing codes cancelled on the base, and a saved upload queue read without making one.
final class VaultPairCodeAndQueueTests: XCTestCase {
    var scratch: URL!

    override func setUpWithError() throws {
        scratch = FileManager.default.temporaryDirectory.appendingPathComponent("vault-codes-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let scratch { try? FileManager.default.removeItem(at: scratch) }
    }

    func testACancelledCodeNoLongerPairs() throws {
        let tokens = VaultTokens(url: scratch.appendingPathComponent("tokens.json"))
        let kept = try tokens.makePairCode(scopes: [.read])
        let cancelled = try tokens.makePairCode(scopes: [.read])
        XCTAssertTrue(try tokens.cancelPairCode(cancelled))
        XCTAssertFalse(try tokens.cancelPairCode(cancelled), "already gone")
        XCTAssertThrowsError(try tokens.pair(code: cancelled, deviceName: "Air")) { error in
            XCTAssertEqual((error as? VaultError)?.status, 403)
        }
        // Another process (the CLI) sees it gone too: the file says so.
        XCTAssertThrowsError(try VaultTokens(url: tokens.url).pair(code: cancelled, deviceName: "Air"))
        XCTAssertEqual(try tokens.pair(code: kept, deviceName: "Air").token.name, "Air")

        _ = try tokens.makePairCode(scopes: [.read])
        _ = try tokens.makePairCode(scopes: [.read])
        XCTAssertEqual(try tokens.cancelPairCodes(), 2)
        XCTAssertEqual(try tokens.cancelPairCodes(), 0)
    }

    func testUnfinishedWorkIsReadFromTheSavedQueue() async throws {
        let state = scratch.appendingPathComponent("queue.json")
        XCTAssertFalse(UploadQueue.hasUnfinishedWork(at: state), "no queue saved")
        let trip = scratch.appendingPathComponent("Trip/MAY-26/BOM-KUL", isDirectory: true)
        let file = trip.appendingPathComponent("iPhone/IMG_1.MOV")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 7, count: 50_000).write(to: file)
        let master = scratch.appendingPathComponent("RAID/RawFootage", isDirectory: true)
        try FileManager.default.createDirectory(at: master, withIntermediateDirectories: true)

        // Queued while the base can't be reached: unfinished.
        let away = UploadQueue(stateURL: state, endpoint: HTTPUploadEndpoint(base: URL(string: "http://127.0.0.1:9")!, token: "fgt_x"), deviceId: "dev_a",
                               options: UploadQueue.Options(retryDelay: 30, retryDelayCap: 30))
        try await away.add(try IngestPlanner.plan(folder: trip, trip: TripName(month: "MAY-26", route: "BOM-KUL")))
        await away.shutdown()
        XCTAssertTrue(UploadQueue.hasUnfinishedWork(at: state))

        // Sent and receipted: finished.
        let receiver = IngestReceiver(masterRoot: master, libraryId: "lib_test", locationId: "loc_test")
        let home = UploadQueue(stateURL: state, endpoint: LocalUploadEndpoint(receiver: receiver), deviceId: "dev_a",
                               options: UploadQueue.Options(retryDelay: 0.01, retryDelayCap: 0.05))
        await home.start()
        await home.waitUntilIdle()
        await home.shutdown()
        XCTAssertFalse(UploadQueue.hasUnfinishedWork(at: state))
    }
}
