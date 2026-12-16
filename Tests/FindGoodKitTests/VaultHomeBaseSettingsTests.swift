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
