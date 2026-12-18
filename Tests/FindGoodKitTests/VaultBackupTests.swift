import XCTest
@testable import FindGoodKit

final class VaultBackupTests: XCTestCase {
    private var tempRoot: URL!
    private var masterRoot: URL!
    private var remoteRoot: URL!
    /// The home base's state folder for these tests: the ledger lives here, never on the master.
    private var stateFolder: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("findgood-vault-backup-tests-\(UUID().uuidString)", isDirectory: true)
        masterRoot = tempRoot.appendingPathComponent("master", isDirectory: true)
        remoteRoot = tempRoot.appendingPathComponent("remote", isDirectory: true)
        stateFolder = tempRoot.appendingPathComponent("state", isDirectory: true)
        try FileManager.default.createDirectory(at: masterRoot, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: remoteRoot, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempRoot {
            try? FileManager.default.removeItem(at: tempRoot)
        }
        try super.tearDownWithError()
    }

    // MARK: - Helpers

    /// The store a backup of the test master to the test remote uses.
    private var ledgerStore: BackupLedgerStore {
        BackupLedgerStore.locate(masterRoot: masterRoot, remote: remoteRoot.path, locationId: nil, stateFolder: stateFolder).store
    }

    @discardableResult
    private func writeFile(under root: URL, relativePath: String, content: String, modified: Date? = nil) throws -> URL {
        let url = root.appendingPathComponent(relativePath)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(content.utf8).write(to: url, options: .atomic)
        if let modified {
            try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: url.path)
        }
        return url
    }

    private func makeDate(year: Int, month: Int, day: Int, hour: Int = 12, minute: Int = 0) -> Date {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        return cal.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
    }

    private var utcCalendar: Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        return cal
    }

    private func assertNoForbiddenVerbs(_ runner: FakeRcloneRunner, file: StaticString = #filePath, line: UInt = #line) {
        let forbidden: Set<String> = ["sync", "move", "moveto", "delete", "deletefile", "purge", "rmdir", "rmdirs"]
        for args in runner.recordedCalls {
            let verb = args.first(where: { !$0.hasPrefix("-") })?.lowercased() ?? ""
            XCTAssertFalse(forbidden.contains(verb), "Forbidden rclone verb called: \(args)", file: file, line: line)
        }
    }

    // MARK: - 1. Plan: missing, changed, mismatch, ordering, persistence

    func testPlanFindsMissingChangedAndOrdersNewestTripsFirstThenRestOldestFirst() async throws {
        let jan2022 = makeDate(year: 2022, month: 1, day: 10)
        let nov2025 = makeDate(year: 2025, month: 11, day: 20)
        let mar2026 = makeDate(year: 2026, month: 3, day: 15)
        let may2026 = makeDate(year: 2026, month: 5, day: 12)

        // Already backed up identically
        try writeFile(under: masterRoot, relativePath: "RawFootage/APR-26/SYD-MEL/done.mov", content: "identical-bytes", modified: mar2026)
        try writeFile(under: remoteRoot, relativePath: "RawFootage/APR-26/SYD-MEL/done.mov", content: "identical-bytes", modified: mar2026)

        // Missing trips (newest trip should come before older trip)
        try writeFile(under: masterRoot, relativePath: "RawFootage/MAR-26/SYD-SIN/older_trip.mov", content: "march-clip", modified: mar2026)
        try writeFile(under: masterRoot, relativePath: "RawFootage/MAY-26/BOM-KUL/newest_trip.mov", content: "may-clip", modified: may2026)

        // Non-trip ("the rest") should come after trips, oldest first
        try writeFile(under: masterRoot, relativePath: "RawFootage/Archive/newer_misc.mov", content: "newer-misc", modified: nov2025)
        try writeFile(under: masterRoot, relativePath: "RawFootage/Archive/older_misc.mov", content: "older-misc", modified: jan2022)

        // Different size on remote
        try writeFile(under: masterRoot, relativePath: "RawFootage/FEB-26/DXB-LHR/resized.mov", content: "1234567890", modified: mar2026)
        try writeFile(under: remoteRoot, relativePath: "RawFootage/FEB-26/DXB-LHR/resized.mov", content: "12345", modified: mar2026)

        // Same size, different SHA-256 on remote
        try writeFile(under: masterRoot, relativePath: "RawFootage/JAN-26/HND-SYD/corrupt.mov", content: "AAAA", modified: mar2026)
        try writeFile(under: remoteRoot, relativePath: "RawFootage/JAN-26/HND-SYD/corrupt.mov", content: "BBBB", modified: mar2026)

        let runner = FakeRcloneRunner(remoteRoot: remoteRoot)
        let planner = BackupPlanner(masterRoot: masterRoot, remote: remoteRoot.path, folders: ["RawFootage"], runner: runner, store: ledgerStore)
        let plan = try await planner.buildPlan(locationId: "loc_testdrive123456789012345")

        XCTAssertEqual(plan.totalFiles, 7)
        XCTAssertEqual(plan.alreadyBackedUpFiles, 1)
        XCTAssertEqual(plan.items.count, 6)

        // Verify order: MAY-26 -> MAR-26 -> FEB-26 -> JAN-26 -> Archive/older_misc -> Archive/newer_misc
        XCTAssertEqual(plan.items.map(\.relativePath), [
            "RawFootage/MAY-26/BOM-KUL/newest_trip.mov",
            "RawFootage/MAR-26/SYD-SIN/older_trip.mov",
            "RawFootage/FEB-26/DXB-LHR/resized.mov",
            "RawFootage/JAN-26/HND-SYD/corrupt.mov",
            "RawFootage/Archive/older_misc.mov",
            "RawFootage/Archive/newer_misc.mov"
        ])

        let resized = try XCTUnwrap(plan.items.first { $0.relativePath.hasSuffix("resized.mov") })
        XCTAssertEqual(resized.reason, .sizeChanged)
        XCTAssertTrue(resized.requiresOverwriteApproval)

        let corrupt = try XCTUnwrap(plan.items.first { $0.relativePath.hasSuffix("corrupt.mov") })
        XCTAssertEqual(corrupt.reason, .hashMismatch)
        XCTAssertTrue(corrupt.requiresOverwriteApproval)

        // Plan persisted in the base's state folder, and nothing written on the master.
        let loaded = ledgerStore.loadPlan()
        XCTAssertFalse(FileManager.default.fileExists(atPath: masterRoot.appendingPathComponent(".findgood").path))
        XCTAssertEqual(loaded, plan)
        assertNoForbiddenVerbs(runner)
    }

    // MARK: - 2. Exclusions

    func testPlannerExcludesFinalCutHiddenIncomingAndFindGoodFolders() async throws {
        try writeFile(under: masterRoot, relativePath: "RawFootage/MAY-26/keep.mov", content: "keep-me")
        try writeFile(under: masterRoot, relativePath: "RawFootage/MAY-26/keep.lrv", content: "preview-ok")
        try writeFile(under: masterRoot, relativePath: "RawFootage/Project.fcpbundle/CurrentVersion.flexolibrary", content: "fcp")
        try writeFile(under: masterRoot, relativePath: "RawFootage/FCPX-Files/render.mov", content: "render")
        try writeFile(under: masterRoot, relativePath: "RawFootage/.DS_Store", content: "ds")
        try writeFile(under: masterRoot, relativePath: "RawFootage/MAY-26/._keep.mov", content: "appledouble")
        try writeFile(under: masterRoot, relativePath: "RawFootage/.incoming/batch1/part.mov", content: "incoming")
        try writeFile(under: masterRoot, relativePath: "RawFootage/.findgood/catalog/clip.json", content: "{}")
        try writeFile(under: masterRoot, relativePath: "RawFootage/.findgood-cache/index.sqlite", content: "db")
        try writeFile(under: masterRoot, relativePath: "UnselectedFolder/outside.mov", content: "ignored")

        let runner = FakeRcloneRunner(remoteRoot: remoteRoot)
        let planner = BackupPlanner(masterRoot: masterRoot, remote: remoteRoot.path, folders: ["RawFootage"], runner: runner, store: ledgerStore)
        let plan = try await planner.buildPlan()

        XCTAssertEqual(Set(plan.items.map(\.relativePath)), [
            "RawFootage/MAY-26/keep.mov",
            "RawFootage/MAY-26/keep.lrv"
        ])
    }

    // MARK: - 3. Forbidden verbs & copy flags

    func testForbiddenVerbsAreRejectedAndNeverCalled() async throws {
        for verb in ["sync", "move", "moveto", "delete", "deletefile", "purge", "rmdir", "rmdirs"] {
            XCTAssertThrowsError(try RcloneRunner.validateSafeCommand([verb, "/src", "gdrive:dst"])) { error in
                XCTAssertEqual(error as? BackupError, .forbiddenCommand(verb))
            }
        }
        XCTAssertNoThrow(try RcloneRunner.validateSafeCommand(["copy", "/src", "gdrive:dst"]))
        XCTAssertNoThrow(try RcloneRunner.validateSafeCommand(["lsjson", "-R", "gdrive:dst"]))

        try writeFile(under: masterRoot, relativePath: "RawFootage/MAY-26/a.mov", content: "hello-world")
        let runner = FakeRcloneRunner(remoteRoot: remoteRoot)
        let config = BackupConfig(
            masterRoot: masterRoot,
            remote: remoteRoot.path,
            folders: ["RawFootage"],
            schedule: .anyTime,
            bandwidthLimit: "4M"
        )
        let backup = DriveBackup(config: config, runner: runner, stateFolder: stateFolder)
        let result = try await backup.run()
        XCTAssertEqual(result.stopReason, .completed)
        assertNoForbiddenVerbs(runner)

        let copyCall = try XCTUnwrap(runner.recordedCalls.first { $0.first == "copy" })
        XCTAssertTrue(copyCall.contains("--drive-stop-on-upload-limit"))
        XCTAssertTrue(copyCall.contains("--transfers"))
        XCTAssertTrue(copyCall.contains("4"))
        XCTAssertTrue(copyCall.contains("--drive-chunk-size"))
        XCTAssertTrue(copyCall.contains("256M"))
        XCTAssertTrue(copyCall.contains("--tpslimit"))
        XCTAssertTrue(copyCall.contains("8"))
        XCTAssertTrue(copyCall.contains("--use-json-log"))
        XCTAssertTrue(copyCall.contains("--stats"))
        XCTAssertTrue(copyCall.contains("5s"))
        XCTAssertTrue(copyCall.contains("--bwlimit"))
        XCTAssertTrue(copyCall.contains("4M"))
    }

    // MARK: - 4. Daily byte budget stops and carries on in next window

    func testDailyBudgetStopsRunAndCarriesOnInNext24HourWindow() async throws {
        let payload = String(repeating: "x", count: 100)
        try writeFile(under: masterRoot, relativePath: "RawFootage/MAY-26/clip1.mov", content: payload)
        try writeFile(under: masterRoot, relativePath: "RawFootage/APR-26/clip2.mov", content: payload)
        try writeFile(under: masterRoot, relativePath: "RawFootage/MAR-26/clip3.mov", content: payload)

        let clock = MutableClock(makeDate(year: 2026, month: 6, day: 1, hour: 1))
        let runner = FakeRcloneRunner(remoteRoot: remoteRoot)
        let config = BackupConfig(
            masterRoot: masterRoot,
            remote: remoteRoot.path,
            folders: ["RawFootage"],
            dailyBudgetBytes: 150, // Fits 1 file (100 B), not 2 (200 B)
            schedule: .anyTime,
            batchSize: 10
        )
        let backup = DriveBackup(config: config, runner: runner, stateFolder: stateFolder, calendar: utcCalendar, clock: { clock.now })

        // Window 1: sends clip1, stops on budget
        let run1 = try await backup.run()
        XCTAssertEqual(run1.stopReason, .budgetReached)
        XCTAssertEqual(run1.verifiedFiles, ["RawFootage/MAY-26/clip1.mov"])
        XCTAssertEqual(backup.status().bytesToday, 100)
        XCTAssertEqual(backup.status().filesBackedUp, 1)

        // 1 hour later: still over remaining budget -> sends nothing
        clock.advance(by: 3600)
        let run1b = try await backup.run()
        XCTAssertEqual(run1b.stopReason, .budgetReached)
        XCTAssertTrue(run1b.verifiedFiles.isEmpty)

        // Next 24h window: sends clip2, stops on budget
        clock.advance(by: 24 * 3600)
        let run2 = try await backup.run()
        XCTAssertEqual(run2.stopReason, .budgetReached)
        XCTAssertEqual(run2.verifiedFiles, ["RawFootage/APR-26/clip2.mov"])
        XCTAssertEqual(backup.status().filesBackedUp, 2)

        // Third 24h window: sends clip3 and completes
        clock.advance(by: 24 * 3600 + 1)
        let run3 = try await backup.run()
        XCTAssertEqual(run3.stopReason, .completed)
        XCTAssertEqual(run3.verifiedFiles, ["RawFootage/MAR-26/clip3.mov"])
        XCTAssertEqual(backup.status().filesBackedUp, 3)
        XCTAssertEqual(backup.status().filesTotal, 3)
        assertNoForbiddenVerbs(runner)
    }

    // MARK: - 5. Schedule window

    func testScheduleWindowEnforcesOvernightHoursAndAnyTime() async throws {
        let overnight = BackupSchedule.overnight // 23:00–08:00
        XCTAssertTrue(overnight.isAllowed(at: makeDate(year: 2026, month: 6, day: 1, hour: 23, minute: 0), calendar: utcCalendar))
        XCTAssertTrue(overnight.isAllowed(at: makeDate(year: 2026, month: 6, day: 2, hour: 3, minute: 30), calendar: utcCalendar))
        XCTAssertTrue(overnight.isAllowed(at: makeDate(year: 2026, month: 6, day: 2, hour: 7, minute: 59), calendar: utcCalendar))
        XCTAssertFalse(overnight.isAllowed(at: makeDate(year: 2026, month: 6, day: 2, hour: 8, minute: 0), calendar: utcCalendar))
        XCTAssertFalse(overnight.isAllowed(at: makeDate(year: 2026, month: 6, day: 2, hour: 14, minute: 0), calendar: utcCalendar))
        XCTAssertFalse(overnight.isAllowed(at: makeDate(year: 2026, month: 6, day: 2, hour: 22, minute: 59), calendar: utcCalendar))

        XCTAssertEqual(try BackupSchedule.parse("23-8"), .window(startHour: 23, endHour: 8))
        XCTAssertEqual(try BackupSchedule.parse("8:00-0:30"), .daytime)
        XCTAssertEqual(try BackupSchedule.parse("daytime"), .daytime)
        XCTAssertEqual(try BackupSchedule.parse("any-time"), .anyTime)
        XCTAssertThrowsError(try BackupSchedule.parse("not-hours"))

        // Daytime (08:00–00:30): allowed all day + early after midnight, quiet 00:30–08:00.
        let daytime = BackupSchedule.daytime
        XCTAssertTrue(daytime.isAllowed(at: makeDate(year: 2026, month: 6, day: 1, hour: 8, minute: 0), calendar: utcCalendar))
        XCTAssertTrue(daytime.isAllowed(at: makeDate(year: 2026, month: 6, day: 2, hour: 0, minute: 29), calendar: utcCalendar))
        XCTAssertFalse(daytime.isAllowed(at: makeDate(year: 2026, month: 6, day: 2, hour: 0, minute: 30), calendar: utcCalendar))
        XCTAssertFalse(daytime.isAllowed(at: makeDate(year: 2026, month: 6, day: 2, hour: 7, minute: 59), calendar: utcCalendar))
        XCTAssertEqual(daytime.nextWindowEnd(after: makeDate(year: 2026, month: 6, day: 1, hour: 23, minute: 45), calendar: utcCalendar),
                       makeDate(year: 2026, month: 6, day: 2, hour: 0, minute: 30))
        XCTAssertEqual(daytime.nextWindowStart(after: makeDate(year: 2026, month: 6, day: 2, hour: 0, minute: 30), calendar: utcCalendar),
                       makeDate(year: 2026, month: 6, day: 2, hour: 8, minute: 0))

        try writeFile(under: masterRoot, relativePath: "RawFootage/MAY-26/night.mov", content: "night-upload")
        let clock = MutableClock(makeDate(year: 2026, month: 6, day: 2, hour: 14, minute: 0))
        let runner = FakeRcloneRunner(remoteRoot: remoteRoot)
        let config = BackupConfig(masterRoot: masterRoot, remote: remoteRoot.path, folders: ["RawFootage"], schedule: .overnight)
        let backup = DriveBackup(config: config, runner: runner, stateFolder: stateFolder, calendar: utcCalendar, clock: { clock.now })

        // Daytime -> blocked, zero copy commands
        let dayRun = try await backup.run()
        XCTAssertEqual(dayRun.stopReason, .outsideSchedule)
        XCTAssertEqual(runner.recordedCalls.filter { $0.first == "copy" }.count, 0)

        // Advance to 23:30 -> allowed, completes
        clock.now = makeDate(year: 2026, month: 6, day: 2, hour: 23, minute: 30)
        let nightRun = try await backup.run()
        XCTAssertEqual(nightRun.stopReason, .completed)
        XCTAssertEqual(nightRun.verifiedFiles, ["RawFootage/MAY-26/night.mov"])
    }

    // MARK: - 6. Only matching hashes are marked verified & ClipLocation emitted for FindGood clips

    func testOnlyMatchingHashesMarkedVerifiedAndClipLocationsReturned() async throws {
        let clipContent = "main-aviation-clip-bytes"
        let sidecarContent = "lrv-preview-bytes"
        let noHashContent = "missing-hash-file"

        try writeFile(under: masterRoot, relativePath: "RawFootage/MAY-26/BOM-KUL/IMG_0001.MOV", content: clipContent)
        try writeFile(under: masterRoot, relativePath: "RawFootage/MAY-26/BOM-KUL/IMG_0001.LRV", content: sidecarContent)
        try writeFile(under: masterRoot, relativePath: "RawFootage/MAY-26/BOM-KUL/NOHASH.MOV", content: noHashContent)

        let clip = ClipRecord(
            id: "fg1-clip0001",
            source: ClipRecord.Source(
                root: masterRoot.appendingPathComponent("RawFootage").path,
                relativePath: "MAY-26/BOM-KUL/IMG_0001.MOV",
                byteSize: Int64(clipContent.utf8.count),
                modified: Date()
            )
        )

        let runner = FakeRcloneRunner(remoteRoot: remoteRoot)
        runner.omitHashForPaths.insert("RawFootage/MAY-26/BOM-KUL/NOHASH.MOV")

        let locationId = VaultID.make("loc")
        let config = BackupConfig(
            masterRoot: masterRoot,
            remote: remoteRoot.path,
            folders: ["RawFootage"],
            locationId: locationId,
            schedule: .anyTime
        )
        let backup = DriveBackup(config: config, runner: runner, stateFolder: stateFolder)
        let result = try await backup.run(clips: [clip])

        XCTAssertEqual(result.stopReason, .completedWithProblems)
        XCTAssertEqual(Set(result.verifiedFiles), [
            "RawFootage/MAY-26/BOM-KUL/IMG_0001.MOV",
            "RawFootage/MAY-26/BOM-KUL/IMG_0001.LRV"
        ])
        // Only the matched FindGood clip produces a ClipLocation
        XCTAssertEqual(result.verifiedClipLocations.count, 1)
        let verifiedClip = try XCTUnwrap(result.verifiedClipLocations.first)
        XCTAssertEqual(verifiedClip.clipId, "fg1-clip0001")
        XCTAssertEqual(verifiedClip.location.at, locationId)
        XCTAssertEqual(verifiedClip.location.role, .original)
        XCTAssertNil(verifiedClip.location.path)
        XCTAssertTrue(verifiedClip.location.isVerifiedOriginal)
        XCTAssertEqual(verifiedClip.location.bytes, Int64(clipContent.utf8.count))
        XCTAssertNotNil(verifiedClip.location.remoteId)

        let expectedHash = try BackupHash.sha256(of: masterRoot.appendingPathComponent("RawFootage/MAY-26/BOM-KUL/IMG_0001.MOV"))
        XCTAssertEqual(verifiedClip.location.sha256, expectedHash)

        // Ledger has verified entry for the LRV sidecar, and failed (unverified) for NOHASH.MOV
        let ledger = try XCTUnwrap(backup.store.loadLedger())
        XCTAssertEqual(ledger.entries["RawFootage/MAY-26/BOM-KUL/IMG_0001.LRV"]?.isVerified, true)
        XCTAssertEqual(ledger.entries["RawFootage/MAY-26/BOM-KUL/NOHASH.MOV"]?.isVerified, false)
        XCTAssertEqual(ledger.entries["RawFootage/MAY-26/BOM-KUL/NOHASH.MOV"]?.state, .failed)
        XCTAssertEqual(backup.status().filesBackedUp, 2)
        assertNoForbiddenVerbs(runner)
    }

    // MARK: - 7. Different remote hash reported, never deleted; re-sent only when allowed

    func testDifferentRemoteHashIsReportedNotDeletedAndOnlyResentWhenAllowed() async throws {
        try writeFile(under: masterRoot, relativePath: "RawFootage/MAY-26/conflict.mov", content: "MASTER01")
        let remoteFile = try writeFile(under: remoteRoot, relativePath: "RawFootage/MAY-26/conflict.mov", content: "REMOTE99")

        let runner = FakeRcloneRunner(remoteRoot: remoteRoot)
        let safeConfig = BackupConfig(
            masterRoot: masterRoot,
            remote: remoteRoot.path,
            folders: ["RawFootage"],
            schedule: .anyTime,
            allowOverwrite: false
        )
        let backup = DriveBackup(config: safeConfig, runner: runner, stateFolder: stateFolder)
        let first = try await backup.run()

        XCTAssertEqual(first.stopReason, .completedWithProblems)
        XCTAssertEqual(first.mismatches.map(\.relativePath), ["RawFootage/MAY-26/conflict.mov"])
        XCTAssertEqual(first.skippedOverwrites.map(\.relativePath), ["RawFootage/MAY-26/conflict.mov"])
        XCTAssertTrue(first.verifiedFiles.isEmpty)
        XCTAssertEqual(backup.status().filesBackedUp, 0)
        XCTAssertTrue(backup.status().lastProblem?.contains("doesn't match") == true)
        // Remote file was never deleted or overwritten
        XCTAssertTrue(FileManager.default.fileExists(atPath: remoteFile.path))
        XCTAssertEqual(try String(contentsOf: remoteFile, encoding: .utf8), "REMOTE99")
        XCTAssertEqual(runner.recordedCalls.filter { $0.first == "copy" }.count, 0)
        assertNoForbiddenVerbs(runner)

        // Now user explicitly allows re-sending planner-flagged files
        var overwriteConfig = safeConfig
        overwriteConfig.allowOverwrite = true
        let overwriteBackup = DriveBackup(config: overwriteConfig, runner: runner, stateFolder: stateFolder)
        let second = try await overwriteBackup.run()

        XCTAssertEqual(second.stopReason, .completed)
        XCTAssertEqual(second.verifiedFiles, ["RawFootage/MAY-26/conflict.mov"])
        XCTAssertEqual(try String(contentsOf: remoteFile, encoding: .utf8), "MASTER01")
        XCTAssertEqual(overwriteBackup.status().filesBackedUp, 1)
        assertNoForbiddenVerbs(runner)
    }

    // MARK: - 8. Upload limit stops until cooldown resets

    func testUploadLimitErrorStopsWithPlainMessageUntilReset() async throws {
        try writeFile(under: masterRoot, relativePath: "RawFootage/MAY-26/big.mov", content: "big-file-content")
        let clock = MutableClock(makeDate(year: 2026, month: 6, day: 1, hour: 2))
        let runner = FakeRcloneRunner(remoteRoot: remoteRoot)
        runner.simulateUploadLimitOnNextCopy = true

        let config = BackupConfig(masterRoot: masterRoot, remote: remoteRoot.path, folders: ["RawFootage"], schedule: .anyTime)
        let backup = DriveBackup(config: config, runner: runner, stateFolder: stateFolder, calendar: utcCalendar, clock: { clock.now })

        let hit = try await backup.run()
        XCTAssertEqual(hit.stopReason, .uploadLimitReached)
        XCTAssertEqual(hit.message, "Google's daily limit reached, carrying on tomorrow")
        XCTAssertEqual(backup.status().lastProblem, "Google's daily limit reached, carrying on tomorrow")
        let callsAfterHit = runner.recordedCalls.filter { $0.first == "copy" }.count
        XCTAssertEqual(callsAfterHit, 1)

        // Retry 2 hours later: stays stopped in cooldown without calling copy again
        clock.advance(by: 2 * 3600)
        let stillCooling = try await backup.run()
        XCTAssertEqual(stillCooling.stopReason, .uploadLimitReached)
        XCTAssertEqual(runner.recordedCalls.filter { $0.first == "copy" }.count, 1)

        // Next day: cooldown expired, carries on and succeeds
        clock.advance(by: 24 * 3600)
        let resumed = try await backup.run()
        XCTAssertEqual(resumed.stopReason, .completed)
        XCTAssertEqual(resumed.verifiedFiles, ["RawFootage/MAY-26/big.mov"])
        XCTAssertNil(backup.status().lastProblem)
    }

    // MARK: - 9. Pause / Resume keeps progress & status persists

    func testPauseResumeKeepsProgressAndStatusPersists() async throws {
        try writeFile(under: masterRoot, relativePath: "RawFootage/MAY-26/first.mov", content: "first-clip-bytes")
        try writeFile(under: masterRoot, relativePath: "RawFootage/APR-26/second.mov", content: "second-clip-bytes")

        let clock = MutableClock(makeDate(year: 2026, month: 6, day: 1, hour: 1))
        let runner = FakeRcloneRunner(remoteRoot: remoteRoot)
        runner.simulatedSpeedBytesPerSecond = 8.0 // 8 B/s -> measurable speed & ETA

        let config = BackupConfig(
            masterRoot: masterRoot,
            remote: remoteRoot.path,
            folders: ["RawFootage"],
            schedule: .anyTime,
            batchSize: 1
        )
        let backup = DriveBackup(config: config, runner: runner, stateFolder: stateFolder, calendar: utcCalendar, clock: { clock.now })

        // Pause right after the first file verifies
        let firstRun = try await backup.run { event in
            if case .verified(let path, _, _) = event, path.hasSuffix("first.mov") {
                try? backup.pause()
            }
        }
        XCTAssertEqual(firstRun.stopReason, .paused)
        XCTAssertEqual(firstRun.verifiedFiles, ["RawFootage/MAY-26/first.mov"])
        XCTAssertTrue(backup.status().paused)
        XCTAssertEqual(backup.status().filesBackedUp, 1)
        XCTAssertEqual(backup.status().filesTotal, 2)

        // Fresh DriveBackup instance reads persisted paused status, progress, speed, and ETA
        let reloaded = DriveBackup(config: config, runner: runner, stateFolder: stateFolder, calendar: utcCalendar, clock: { clock.now })
        let persistedStatus = reloaded.status()
        XCTAssertTrue(persistedStatus.paused)
        XCTAssertEqual(persistedStatus.filesBackedUp, 1)
        XCTAssertEqual(persistedStatus.filesTotal, 2)
        XCTAssertEqual(persistedStatus.bytesBackedUp, Int64("first-clip-bytes".utf8.count))
        XCTAssertNotNil(persistedStatus.bytesPerSecond)
        XCTAssertGreaterThan(persistedStatus.estimatedSecondsRemaining ?? 0, 0)
        XCTAssertTrue(persistedStatus.summaryText.hasPrefix("Paused"))

        // Running while paused does nothing
        let copyCallsBefore = runner.recordedCalls.filter { $0.first == "copy" }.count
        let whilePaused = try await reloaded.run()
        XCTAssertEqual(whilePaused.stopReason, .paused)
        XCTAssertEqual(runner.recordedCalls.filter { $0.first == "copy" }.count, copyCallsBefore)

        // Resume carries on with only the remaining file
        try reloaded.resume()
        XCTAssertFalse(reloaded.status().paused)
        let resumedRun = try await reloaded.run()
        XCTAssertEqual(resumedRun.stopReason, .completed)
        XCTAssertEqual(resumedRun.verifiedFiles, ["RawFootage/APR-26/second.mov"])
        XCTAssertEqual(reloaded.status().filesBackedUp, 2)
        XCTAssertEqual(reloaded.status().estimatedSecondsRemaining, 0)
        XCTAssertEqual(reloaded.status().etaText, "Done")
        assertNoForbiddenVerbs(runner)
    }

    // MARK: - 10. Runner helpers: locate, JSON progress, path join, process-group cancel

    func testRcloneRunnerLocateProgressParsingAndPathJoin() {
        XCTAssertEqual(RclonePath.join(remote: "gdrive:", relativePath: "RawFootage/a.mov"), "gdrive:RawFootage/a.mov")
        XCTAssertEqual(RclonePath.join(remote: "gdrive:FlightFormula", relativePath: "/RawFootage/a.mov"), "gdrive:FlightFormula/RawFootage/a.mov")
        XCTAssertEqual(RclonePath.join(remote: "gdrive:FlightFormula/", relativePath: "RawFootage/a.mov"), "gdrive:FlightFormula/RawFootage/a.mov")
        XCTAssertEqual(RclonePath.join(remote: "/tmp/remote", relativePath: "RawFootage/a.mov"), "/tmp/remote/RawFootage/a.mov")

        // Configured path takes priority over shell PATH
        let configured = RcloneRunner.locate(
            configuredPath: "/custom/rclone",
            isExecutable: { $0 == "/custom/rclone" || $0 == "/opt/homebrew/bin/rclone" },
            loginShellLookup: { "/shell/rclone" }
        )
        XCTAssertEqual(configured?.path, "/custom/rclone")

        // Falls back to login shell when standard paths are absent
        let fromShell = RcloneRunner.locate(
            configuredPath: nil,
            isExecutable: { $0 == "/nix/store/rclone" },
            loginShellLookup: { "/nix/store/rclone" },
            processPath: ""
        )
        XCTAssertEqual(fromShell?.path, "/nix/store/rclone")

        // Parses --use-json-log --stats 5s lines
        let statsLine = #"{"level":"info","msg":"Transferred: ...","stats":{"bytes":5242880,"totalBytes":10485760,"speed":1048576.0,"eta":5,"transfers":1,"totalTransfers":2,"transferring":[{"name":"RawFootage/MAY-26/a.mov"}]}}"#
        let progress = RcloneRunner.parseProgressLine(statsLine)
        XCTAssertEqual(progress?.bytesTransferred, 5_242_880)
        XCTAssertEqual(progress?.totalBytes, 10_485_760)
        XCTAssertEqual(progress?.bytesPerSecond, 1_048_576.0)
        XCTAssertEqual(progress?.etaSeconds, 5)
        XCTAssertEqual(progress?.transfersDone, 1)
        XCTAssertEqual(progress?.totalTransfers, 2)
        XCTAssertEqual(progress?.currentFile, "RawFootage/MAY-26/a.mov")
    }

    func testRcloneRunnerCancelsProcessGroupCleanly() async throws {
        // Use a tiny executable script to verify posix_spawn process-group termination on Swift task cancellation
        // while still passing an allowlisted rclone verb.
        let fakeScript = tempRoot.appendingPathComponent("fake-rclone.sh")
        try Data("#!/bin/sh\nsleep 30\n".utf8).write(to: fakeScript)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeScript.path)

        let runner = RcloneRunner(executableURL: fakeScript)
        let started = Date()
        let task = Task {
            try await runner.run(arguments: ["version"], onProgress: nil)
        }
        try await Task.sleep(nanoseconds: 150_000_000)
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("Expected CancellationError")
        } catch is CancellationError {
            XCTAssertLessThan(Date().timeIntervalSince(started), 5.0)
        }
    }

    // MARK: - 11. Local hash cache, dry run, and status formatting

    func testLocalHashCacheAndDryRunAndStatusFormatting() async throws {
        let t1 = makeDate(year: 2026, month: 5, day: 10)
        let t2 = makeDate(year: 2026, month: 5, day: 11)
        let file = try writeFile(under: masterRoot, relativePath: "RawFootage/MAY-26/cache.mov", content: "v1-data", modified: t1)

        var ledger = BackupLedger()
        let h1 = try ledger.cachedOrComputeHash(relativePath: "RawFootage/MAY-26/cache.mov", fileURL: file, byteSize: 7, modified: t1)
        XCTAssertEqual(h1.count, 64)
        // Re-overwrite with same size/different bytes but keep same mtime? Wait: if mtime & size match, cache hits without re-reading.
        // Changing mtime invalidates cache and computes new hash.
        try writeFile(under: masterRoot, relativePath: "RawFootage/MAY-26/cache.mov", content: "v2-data", modified: t2)
        let h2 = try ledger.cachedOrComputeHash(relativePath: "RawFootage/MAY-26/cache.mov", fileURL: file, byteSize: 7, modified: t2)
        XCTAssertNotEqual(h1, h2)
        XCTAssertEqual(h2, try BackupHash.sha256(of: file))

        // Dry run plans without invoking copy
        let runner = FakeRcloneRunner(remoteRoot: remoteRoot)
        let config = BackupConfig(masterRoot: masterRoot, remote: remoteRoot.path, folders: ["RawFootage"], schedule: .anyTime)
        let backup = DriveBackup(config: config, runner: runner, stateFolder: stateFolder)
        let dry = try await backup.run(dryRun: true)
        XCTAssertEqual(dry.stopReason, .dryRun)
        XCTAssertEqual(runner.recordedCalls.filter { $0.first == "copy" }.count, 0)
        XCTAssertTrue(dry.message.contains("Dry run"))

        // Plain-English status formatting
        let status = BackupStatus(
            locationId: "loc_demo",
            filesTotal: 100,
            filesBackedUp: 40,
            bytesTotal: 13_000_000_000_000,
            bytesBackedUp: 4_200_000_000_000,
            bytesToday: 500_000_000_000,
            paused: false,
            lastProblem: nil,
            bytesPerSecond: 5_000_000,
            estimatedSecondsRemaining: 3 * 3600
        )
        XCTAssertTrue(status.summaryText.hasPrefix("Backed up "))
        XCTAssertEqual(status.etaText, "About 3 hours left")
    }

    // MARK: - H5: --files-from-raw, `--` before positional args, strict verb allowlist

    func testH5RcloneUsesFilesFromRawDoubleDashAndStrictVerbAllowlist() async throws {
        // 1. Strict verb allowlist: reject leading flags (including value-taking flag bypasses), unlisted verbs, empty args.
        for bad in [
            [],
            ["--config", "/tmp/c", "purge", "gdrive:dst"],
            ["--config", "copy", "purge", "gdrive:dst"],
            ["-v", "copy", "/src", "gdrive:dst"],
            ["--", "copy", "/src", "gdrive:dst"],
            ["bisync", "/src", "gdrive:dst"],
            ["config"],
            ["backend", "copyid", "gdrive:"],
            ["mount", "gdrive:", "/tmp/m"],
            ["check", "/src", "gdrive:dst"]
        ] {
            XCTAssertThrowsError(try RcloneRunner.validateSafeCommand(bad), "Expected refusal for \(bad)") { error in
                guard case BackupError.forbiddenCommand = error else {
                    XCTFail("Expected BackupError.forbiddenCommand for \(bad), got \(error)")
                    return
                }
            }
        }
        // All 6 allowlisted verbs must be accepted when first argument.
        for allowed in ["copy", "copyto", "lsjson", "version", "about", "listremotes"] {
            XCTAssertNoThrow(try RcloneRunner.validateSafeCommand([allowed]), "Expected \(allowed) to be allowed")
        }

        // 2. Filenames starting with #, ;, leading/trailing spaces, and leading - (at column 0, as in HomeBase's folders: [""])
        // must upload and verify verbatim.
        let trickyNames = [
            "#hash-clip.mov",
            ";semi-clip.mov",
            " leading-space.mov",
            "trailing-space .mov",
            "-dash-clip.mov"
        ]
        for (i, path) in trickyNames.enumerated() {
            try writeFile(under: masterRoot, relativePath: path, content: "tricky-bytes-\(i)")
        }

        let runner = FakeRcloneRunner(remoteRoot: remoteRoot)
        let config = BackupConfig(
            masterRoot: masterRoot,
            remote: remoteRoot.path,
            folders: [""],
            schedule: .anyTime
        )
        let backup = DriveBackup(config: config, runner: runner, stateFolder: stateFolder)
        let result = try await backup.run()

        XCTAssertEqual(result.stopReason, .completed, result.message)
        XCTAssertEqual(Set(result.verifiedFiles), Set(trickyNames))

        // 3. Copy call must use --files-from-raw (not --files-from) and `--` before positional src & dst.
        let copyCall = try XCTUnwrap(runner.recordedCalls.first { $0.first == "copy" })
        XCTAssertTrue(copyCall.contains("--files-from-raw"), "Expected --files-from-raw in \(copyCall)")
        XCTAssertFalse(copyCall.contains("--files-from"), "Must not use --files-from in \(copyCall)")
        let copyDashIdx = try XCTUnwrap(copyCall.firstIndex(of: "--"), "Expected `--` before positional args in \(copyCall)")
        XCTAssertEqual(Array(copyCall[(copyDashIdx + 1)...]), [masterRoot.path, remoteRoot.path])

        // 4. lsjson calls (both listRemote and listFile) must put `--` immediately before the positional target.
        let lsjsonCalls = runner.recordedCalls.filter { $0.first == "lsjson" }
        XCTAssertFalse(lsjsonCalls.isEmpty)
        for call in lsjsonCalls {
            let dashIdx = try XCTUnwrap(call.firstIndex(of: "--"), "Expected `--` before target in \(call)")
            XCTAssertEqual(call.count - dashIdx, 2, "Expected exactly one positional target after `--` in \(call)")
        }
    }

    func testH5NewlineFilenameIsRejectedCleanlyInsteadOfSplittingFileList() async throws {
        try writeFile(under: masterRoot, relativePath: "RawFootage/MAY-26/good.mov", content: "good-bytes")
        try writeFile(under: masterRoot, relativePath: "RawFootage/MAY-26/bad\nname.mov", content: "newline-bytes")

        let runner = FakeRcloneRunner(remoteRoot: remoteRoot)
        let config = BackupConfig(
            masterRoot: masterRoot,
            remote: remoteRoot.path,
            folders: ["RawFootage"],
            schedule: .anyTime
        )
        let backup = DriveBackup(config: config, runner: runner, stateFolder: stateFolder)
        let result = try await backup.run()

        XCTAssertEqual(result.stopReason, .completedWithProblems)
        XCTAssertEqual(result.verifiedFiles, ["RawFootage/MAY-26/good.mov"])
        XCTAssertEqual(result.failedFiles.map(\.path), ["RawFootage/MAY-26/bad\nname.mov"])
    }

    // MARK: - H10: external pause mid-batch is preserved and honoured

    func testH10ExternalPauseMidBatchIsNotClobberedAndStopsNextBatch() async throws {
        try writeFile(under: masterRoot, relativePath: "RawFootage/MAY-26/first.mov", content: "batch-one-bytes")
        try writeFile(under: masterRoot, relativePath: "RawFootage/APR-26/second.mov", content: "batch-two-bytes")

        let config = BackupConfig(
            masterRoot: masterRoot,
            remote: remoteRoot.path,
            folders: ["RawFootage"],
            schedule: .anyTime,
            batchSize: 1
        )
        let runner = FakeRcloneRunner(remoteRoot: remoteRoot)
        let stateDir = self.stateFolder!
        let externalPauseOnce = OneShotFlag()
        runner.onCopyStarted = {
            if externalPauseOnce.fire() {
                // Simulate another process running `findgood backup pause` while batch 1 is uploading.
                let externalBackup = DriveBackup(
                    config: config,
                    runner: FakeRcloneRunner(remoteRoot: self.remoteRoot),
                    stateFolder: stateDir
                )
                try? externalBackup.pause()
            }
        }

        let backup = DriveBackup(config: config, runner: runner, stateFolder: stateFolder)
        let result = try await backup.run()

        XCTAssertEqual(result.stopReason, .paused, "Expected run() to honour external pause after batch 1, got \(result.stopReason)")
        XCTAssertEqual(result.verifiedFiles, ["RawFootage/MAY-26/first.mov"])
        XCTAssertEqual(runner.recordedCalls.filter { $0.first == "copy" }.count, 1, "Batch 2 must not start after external pause")
        XCTAssertEqual(backup.store.loadLedger()?.paused, true, "ledger.json must keep paused == true")
        XCTAssertEqual(backup.store.loadStatus()?.paused, true, "status.json must keep paused == true")
        XCTAssertTrue(backup.status().paused)
    }

    func testH10ExternalPauseOnFinalBatchIsNotClobbered() async throws {
        try writeFile(under: masterRoot, relativePath: "RawFootage/MAY-26/only.mov", content: "only-batch-bytes")

        let config = BackupConfig(
            masterRoot: masterRoot,
            remote: remoteRoot.path,
            folders: ["RawFootage"],
            schedule: .anyTime,
            batchSize: 1
        )
        let runner = FakeRcloneRunner(remoteRoot: remoteRoot)
        let stateDir = self.stateFolder!
        let externalPauseOnce = OneShotFlag()
        runner.onCopyStarted = {
            if externalPauseOnce.fire() {
                let externalBackup = DriveBackup(
                    config: config,
                    runner: FakeRcloneRunner(remoteRoot: self.remoteRoot),
                    stateFolder: stateDir
                )
                try? externalBackup.pause()
            }
        }

        let backup = DriveBackup(config: config, runner: runner, stateFolder: stateFolder)
        let result = try await backup.run()

        XCTAssertEqual(result.verifiedFiles, ["RawFootage/MAY-26/only.mov"])
        XCTAssertEqual(backup.store.loadLedger()?.paused, true, "Final batch must not clobber external paused == true in ledger.json")
        XCTAssertEqual(backup.store.loadStatus()?.paused, true, "Final batch must not clobber external paused == true in status.json")
        XCTAssertTrue(backup.status().paused)
    }

    // MARK: - M1: --ignore-existing when overwrite disallowed, fresh stat during verify, strict no-hash planning

    func testM1PassesIgnoreExistingWhenOverwriteDisallowedAndProtectsLateRemoteFile() async throws {
        let rel = "RawFootage/MAY-26/late-collision.mov"
        try writeFile(under: masterRoot, relativePath: rel, content: "MASTER-BYTES")

        let safeConfig = BackupConfig(
            masterRoot: masterRoot,
            remote: remoteRoot.path,
            folders: ["RawFootage"],
            schedule: .anyTime,
            allowOverwrite: false
        )
        var overwriteConfig = safeConfig
        overwriteConfig.allowOverwrite = true

        let runner = FakeRcloneRunner(remoteRoot: remoteRoot)
        let safeBackup = DriveBackup(config: safeConfig, runner: runner, stateFolder: stateFolder)
        let overwriteBackup = DriveBackup(config: overwriteConfig, runner: runner, stateFolder: stateFolder)

        let safeArgs = safeBackup.copyArguments(filesFromPath: "/tmp/f")
        XCTAssertTrue(safeArgs.contains("--ignore-existing"))
        XCTAssertTrue(safeArgs.contains("--stats-log-level"))
        XCTAssertTrue(safeArgs.contains("NOTICE"))
        XCTAssertTrue(safeArgs.contains("--stats-file-name-length"))
        XCTAssertFalse(overwriteBackup.copyArguments(filesFromPath: "/tmp/f").contains("--ignore-existing"))

        // Plan while remote is empty -> queued as missing.
        let plan = try await safeBackup.plan()
        XCTAssertEqual(plan.items.map(\.relativePath), [rel])

        // After planning, a different file appears at the same path on Drive.
        let lateRemote = try writeFile(under: remoteRoot, relativePath: rel, content: "REMOTE-OTHER")

        let result = try await safeBackup.run(existingPlan: plan)
        XCTAssertEqual(try String(contentsOf: lateRemote, encoding: .utf8), "REMOTE-OTHER", "Must not overwrite file that appeared on Drive after planning")
        XCTAssertTrue(result.verifiedFiles.isEmpty)
        XCTAssertEqual(result.mismatches.map(\.relativePath), [rel])
    }

    func testM1VerificationReStatsLocalFileAndReHashesWhenChangedAfterPlan() async throws {
        let rel = "RawFootage/MAY-26/mutated.mov"
        let t1 = makeDate(year: 2026, month: 5, day: 10)
        let t2 = makeDate(year: 2026, month: 5, day: 11)
        let localURL = try writeFile(under: masterRoot, relativePath: rel, content: "VERSION1", modified: t1)

        let config = BackupConfig(
            masterRoot: masterRoot,
            remote: remoteRoot.path,
            folders: ["RawFootage"],
            schedule: .anyTime
        )
        let runner = FakeRcloneRunner(remoteRoot: remoteRoot)
        let backup = DriveBackup(config: config, runner: runner, stateFolder: stateFolder)

        // Plan at t1 and warm the local hash cache with plan-time (size: 8, mtime: t1).
        let plan = try await backup.plan()
        var ledger = try XCTUnwrap(backup.store.loadLedger())
        _ = try ledger.cachedOrComputeHash(relativePath: rel, fileURL: localURL, byteSize: 8, modified: t1)
        try backup.store.saveLedger(ledger)

        // Mutate local file RIGHT AFTER copy finishes (so remote has VERSION1, local now has VERSION2 at t2).
        runner.onCopyFinished = {
            try? Data("VERSION2".utf8).write(to: localURL, options: .atomic)
            try? FileManager.default.setAttributes([.modificationDate: t2], ofItemAtPath: localURL.path)
        }

        let result = try await backup.run(existingPlan: plan)
        XCTAssertTrue(result.verifiedFiles.isEmpty, "Must not falsely verify using stale plan-time cached hash")
        XCTAssertEqual(result.mismatches.map(\.relativePath), [rel])
    }

    func testM1PlannerWithoutRemoteHashRequiresMatchingRemoteIdAndCurrentLocalHash() async throws {
        let rel = "RawFootage/MAY-26/nohash-check.mov"
        let t1 = makeDate(year: 2026, month: 5, day: 10)
        let t2 = makeDate(year: 2026, month: 5, day: 11)
        try writeFile(under: masterRoot, relativePath: rel, content: "ORIGINAL", modified: t1)

        let runner = FakeRcloneRunner(remoteRoot: remoteRoot)
        let config = BackupConfig(
            masterRoot: masterRoot,
            remote: remoteRoot.path,
            folders: ["RawFootage"],
            schedule: .anyTime
        )
        let backup = DriveBackup(config: config, runner: runner, stateFolder: stateFolder)
        let initial = try await backup.run()
        XCTAssertEqual(initial.stopReason, .completed)

        // Now remote omits SHA-256 and returns a different remote object ID.
        runner.omitHashForPaths.insert(rel)
        runner.overrideRemoteIds[rel] = "drive-replaced-object"
        let planChangedRemote = try await backup.plan()
        XCTAssertEqual(planChangedRemote.alreadyBackedUpFiles, 0, "Different remoteId with nil remote SHA-256 must not count as backed up")
        XCTAssertEqual(planChangedRemote.items.map(\.relativePath), [rel])

        // Restore original remote ID, but modify the local file (same size, newer mtime & different bytes).
        runner.overrideRemoteIds.removeAll()
        try writeFile(under: masterRoot, relativePath: rel, content: "MODIFIED", modified: t2)
        let planChangedLocal = try await backup.plan()
        XCTAssertEqual(planChangedLocal.alreadyBackedUpFiles, 0, "Modified local file with nil remote SHA-256 must not count as backed up")
        XCTAssertEqual(planChangedLocal.items.map(\.relativePath), [rel])
    }

    // MARK: - M4: trailing `/` prefix check and strict `--folders` validation

    func testM4RefusesParentTraversalAbsolutePathsAndSymlinkedFolders() async throws {
        // Create a sibling directory whose name shares `masterRoot`'s path prefix ("master" vs "master2").
        let siblingDir = tempRoot.appendingPathComponent("master2", isDirectory: true)
        try writeFile(under: siblingDir, relativePath: "secret.mov", content: "outside-master")
        try writeFile(under: masterRoot, relativePath: "RawFootage/MAY-26/ok.mov", content: "inside-master")

        // Create symlinked folders: one pointing outside master, one nested, one pointing inside master.
        let linkedOutside = masterRoot.appendingPathComponent("LinkedOutside", isDirectory: true)
        try FileManager.default.createSymbolicLink(at: linkedOutside, withDestinationURL: siblingDir)

        let linkedNested = masterRoot.appendingPathComponent("RawFootage/LinkedSub", isDirectory: true)
        try FileManager.default.createSymbolicLink(at: linkedNested, withDestinationURL: siblingDir)

        let linkedInside = masterRoot.appendingPathComponent("LinkedInside", isDirectory: true)
        try FileManager.default.createSymbolicLink(at: linkedInside, withDestinationURL: masterRoot.appendingPathComponent("RawFootage", isDirectory: true))

        let runner = FakeRcloneRunner(remoteRoot: remoteRoot)

        for badFolder in [
            "../master2",
            "RawFootage/../../master2",
            "..",
            siblingDir.path,
            "/",
            "~/Desktop",
            "LinkedOutside",
            "RawFootage/LinkedSub",
            "LinkedInside"
        ] {
            let planner = BackupPlanner(
                masterRoot: masterRoot,
                remote: remoteRoot.path,
                folders: [badFolder],
                runner: runner,
                store: ledgerStore
            )
            XCTAssertThrowsError(try planner.scanLocalFiles(), "Expected refusal for folder \"\(badFolder)\"")
        }

        // Direct check on relativePath: sibling path sharing prefix ("master" vs "master2") must not match.
        XCTAssertEqual(BackupPlanner.relativePath(of: siblingDir.appendingPathComponent("secret.mov"), under: masterRoot), "")
        XCTAssertEqual(BackupPlanner.relativePath(of: masterRoot.appendingPathComponent("RawFootage/MAY-26/ok.mov"), under: masterRoot), "RawFootage/MAY-26/ok.mov")

        // Valid relative folder and root `[""]` still work cleanly (even under macOS `/var` -> `/private/var`).
        let validPlanner = BackupPlanner(
            masterRoot: masterRoot,
            remote: remoteRoot.path,
            folders: ["RawFootage"],
            runner: runner,
            store: ledgerStore
        )
        let scanned = try validPlanner.scanLocalFiles()
        XCTAssertEqual(scanned.map(\.relativePath), ["RawFootage/MAY-26/ok.mov"])
    }

    // MARK: - M9: cancelled or partially-failed batches count transferred bytes toward 24h budget

    func testM9PartiallyFailedBatchVerifiesLandedFilesAndCountsTransferredBytesTowardBudget() async throws {
        let payload = String(repeating: "a", count: 100)
        try writeFile(under: masterRoot, relativePath: "RawFootage/MAY-26/clip1.mov", content: payload)
        try writeFile(under: masterRoot, relativePath: "RawFootage/APR-26/clip2.mov", content: payload)
        try writeFile(under: masterRoot, relativePath: "RawFootage/MAR-26/clip3.mov", content: payload)

        let clock = MutableClock(makeDate(year: 2026, month: 6, day: 1, hour: 1))
        let runner = FakeRcloneRunner(remoteRoot: remoteRoot)
        // Copy first 2 files, send 60 partial bytes of file 3, then fail with exitStatus 1.
        runner.partialCopyFailure = (copyCount: 2, reportedBytes: 260, exitStatus: 1, stderr: "transient network drop on clip3.mov")

        let config = BackupConfig(
            masterRoot: masterRoot,
            remote: remoteRoot.path,
            folders: ["RawFootage"],
            dailyBudgetBytes: 300, // 260 sent -> only 40 left, so clip3 (100 B) cannot run in the same 24h window.
            schedule: .anyTime,
            batchSize: 10
        )
        let backup = DriveBackup(config: config, runner: runner, stateFolder: stateFolder, calendar: utcCalendar, clock: { clock.now })
        let run1 = try await backup.run()

        XCTAssertEqual(run1.stopReason, .completedWithProblems)
        XCTAssertEqual(Set(run1.verifiedFiles), [
            "RawFootage/MAY-26/clip1.mov",
            "RawFootage/APR-26/clip2.mov"
        ])
        XCTAssertEqual(run1.failedFiles.map(\.path), ["RawFootage/MAR-26/clip3.mov"])
        XCTAssertEqual(backup.status().bytesToday, 260, "Must count all 260 bytes reported by rclone (200 verified + 60 partial)")

        // Immediate retry must see 260 bytes already used and stop on budget instead of sending clip3 (100 B).
        let run2 = try await backup.run()
        XCTAssertEqual(run2.stopReason, .budgetReached)
        XCTAssertTrue(run2.verifiedFiles.isEmpty)
    }

    func testM9CancelledBatchCountsStreamedProgressBytesTowardDailyBudget() async throws {
        let payload = String(repeating: "b", count: 100)
        try writeFile(under: masterRoot, relativePath: "RawFootage/MAY-26/clip1.mov", content: payload)
        try writeFile(under: masterRoot, relativePath: "RawFootage/APR-26/clip2.mov", content: payload)

        let clock = MutableClock(makeDate(year: 2026, month: 6, day: 1, hour: 1))
        let runner = FakeRcloneRunner(remoteRoot: remoteRoot)
        // Emit 140 transferred bytes on progress, then cancel mid-batch.
        runner.cancelCopyAfterReportingBytes = 140

        let config = BackupConfig(
            masterRoot: masterRoot,
            remote: remoteRoot.path,
            folders: ["RawFootage"],
            dailyBudgetBytes: 200, // 140 sent -> only 60 left, so retrying a 100 B clip must hit budgetReached.
            schedule: .anyTime,
            batchSize: 10
        )
        let backup = DriveBackup(config: config, runner: runner, stateFolder: stateFolder, calendar: utcCalendar, clock: { clock.now })
        let cancelled = try await backup.run()

        XCTAssertEqual(cancelled.stopReason, .cancelled)
        XCTAssertEqual(backup.status().bytesToday, 140, "Must count 140 bytes reported before cancellation")
        XCTAssertEqual(backup.store.loadLedger()?.bytesSent(before: clock.now), 140)

        // Retrying in the same 24h window must honour the 140 bytes already consumed.
        runner.cancelCopyAfterReportingBytes = nil
        let retry = try await backup.run()
        XCTAssertEqual(retry.stopReason, .budgetReached)
        XCTAssertTrue(retry.verifiedFiles.isEmpty)
    }

    // MARK: - N14: Single backup run at a time per Drive location

    func testSecondConcurrentBackupRunIsRefused() async throws {
        try writeFile(under: masterRoot, relativePath: "RawFootage/MAY-26/SYD-MEL/clip.mov", content: String(repeating: "A", count: 2048))

        let firstEnteredCopy = DispatchSemaphore(value: 0)
        let allowFirstToFinish = DispatchSemaphore(value: 0)
        let firstRunner = FakeRcloneRunner(remoteRoot: remoteRoot)
        firstRunner.onCopyStarted = {
            firstEnteredCopy.signal()
            _ = allowFirstToFinish.wait(timeout: .now() + 10)
        }

        let locationId = "loc_singlebackuprun1234567890"
        let config = BackupConfig(masterRoot: masterRoot, remote: remoteRoot.path, folders: ["RawFootage"], locationId: locationId, schedule: .anyTime)
        let first = DriveBackup(config: config, runner: firstRunner, stateFolder: stateFolder)

        let firstTask = Task { try await first.run() }
        XCTAssertEqual(firstEnteredCopy.wait(timeout: .now() + 5), .success, "First run should reach copy")
        XCTAssertTrue(first.isRunning)
        XCTAssertTrue(first.status().running)

        // A second DriveBackup for the same Drive location (e.g. CLI while app is running) must be refused plainly.
        let secondRunner = FakeRcloneRunner(remoteRoot: remoteRoot)
        let second = DriveBackup(config: config, runner: secondRunner, stateFolder: stateFolder)
        XCTAssertTrue(second.isRunning)
        XCTAssertTrue(second.status().running)
        let secondResult = try await second.run()

        // A different Drive location is independent and is NOT blocked by the first location's lock.
        let otherRemote = tempRoot.appendingPathComponent("remote-other", isDirectory: true)
        try FileManager.default.createDirectory(at: otherRemote, withIntermediateDirectories: true)
        let otherConfig = BackupConfig(masterRoot: masterRoot, remote: otherRemote.path, folders: ["RawFootage"], locationId: "loc_otherbackuprun1234567890", schedule: .anyTime)
        let otherBackup = DriveBackup(config: otherConfig, runner: FakeRcloneRunner(remoteRoot: otherRemote), stateFolder: stateFolder)
        let otherResult = try await otherBackup.run()
        XCTAssertEqual(otherResult.stopReason, .completed)

        allowFirstToFinish.signal()
        let firstResult = try await firstTask.value

        XCTAssertEqual(firstResult.stopReason, .completed)
        XCTAssertFalse(first.isRunning)
        XCTAssertFalse(first.status().running)
        XCTAssertEqual(secondResult.stopReason, .alreadyRunning)
        XCTAssertTrue(secondRunner.recordedCalls.filter { $0.first == "copy" }.isEmpty, "Second run must never invoke rclone copy while first is running")
        XCTAssertTrue(secondResult.verifiedFiles.isEmpty)
        XCTAssertTrue(secondResult.message.lowercased().contains("already"), "Expected plain 'already running' message, got: \(secondResult.message)")

        // Once the first run finishes, another run acquires the lock cleanly.
        let thirdResult = try await second.run()
        XCTAssertEqual(thirdResult.stopReason, .completed)
    }

    func testCrossProcessBackupLockRefusesSecondRun() async throws {
        try writeFile(under: masterRoot, relativePath: "RawFootage/MAY-26/SYD-MEL/clip.mov", content: String(repeating: "B", count: 1024))
        let locationId = "loc_crossproclock123456789012"
        let config = BackupConfig(masterRoot: masterRoot, remote: remoteRoot.path, folders: ["RawFootage"], locationId: locationId, schedule: .anyTime)
        let runner = FakeRcloneRunner(remoteRoot: remoteRoot)
        let backup = DriveBackup(config: config, runner: runner, stateFolder: stateFolder)

        try FileManager.default.createDirectory(at: backup.store.backupDirectory, withIntermediateDirectories: true)
        let lockPath = backup.store.runLockURL.path

        // Hold an exclusive flock in a separate child process (simulating CLI vs app).
        let holder = Process()
        holder.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        holder.arguments = ["-c", """
        import fcntl, os, sys
        fd = os.open(sys.argv[1], os.O_RDWR | os.O_CREAT, 0o600)
        fcntl.flock(fd, fcntl.LOCK_EX)
        sys.stdout.write("LOCKED\\n")
        sys.stdout.flush()
        sys.stdin.read()
        """, lockPath]
        let outPipe = Pipe()
        let inPipe = Pipe()
        holder.standardOutput = outPipe
        holder.standardInput = inPipe
        try holder.run()
        defer {
            try? inPipe.fileHandleForWriting.close()
            holder.terminate()
            holder.waitUntilExit()
        }

        // Wait for child to print LOCKED.
        let locked = outPipe.fileHandleForReading.availableData
        XCTAssertTrue(String(data: locked, encoding: .utf8)?.contains("LOCKED") == true)

        XCTAssertTrue(backup.isRunning)
        XCTAssertTrue(backup.status().running)
        let blocked = try await backup.run()
        XCTAssertEqual(blocked.stopReason, .alreadyRunning)
        XCTAssertTrue(blocked.message.lowercased().contains("already"))
        XCTAssertTrue(runner.recordedCalls.isEmpty, "Must not even call rclone when another process holds the run lock")

        // Release the child process's lock and verify backup runs cleanly now.
        try inPipe.fileHandleForWriting.close()
        holder.waitUntilExit()

        XCTAssertFalse(backup.isRunning)
        let after = try await backup.run()
        XCTAssertEqual(after.stopReason, .completed)
        XCTAssertEqual(after.verifiedFiles, ["RawFootage/MAY-26/SYD-MEL/clip.mov"])
    }
}

// MARK: - Test doubles

private final class OneShotFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var fired = false
    func fire() -> Bool {
        lock.lock(); defer { lock.unlock() }
        if fired { return false }
        fired = true
        return true
    }
}

private final class MutableClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current: Date
    init(_ initial: Date) { self.current = initial }
    var now: Date {
        get { lock.lock(); defer { lock.unlock() }; return current }
        set { lock.lock(); current = newValue; lock.unlock() }
    }
    func advance(by seconds: TimeInterval) {
        lock.lock(); current = current.addingTimeInterval(seconds); lock.unlock()
    }
}

/// Local-folder rclone fake: implements `lsjson` (with real SHA-256) and `copy` (`--files-from`),
/// records every invocation so tests can assert forbidden verbs are never used, and supports fault injection.
private final class FakeRcloneRunner: RcloneRunning, @unchecked Sendable {
    let remoteRoot: URL
    private let lock = NSLock()
    private var calls: [[String]] = []
    var omitHashForPaths: Set<String> = []
    var overrideRemoteIds: [String: String] = [:]
    var simulateUploadLimitOnNextCopy = false
    var partialCopyFailure: (copyCount: Int, reportedBytes: Int64, exitStatus: Int32, stderr: String)?
    var cancelCopyAfterReportingBytes: Int64?
    var simulatedSpeedBytesPerSecond: Double = 5_000_000
    var onCopyStarted: (@Sendable () -> Void)?
    var onCopyFinished: (@Sendable () -> Void)?

    init(remoteRoot: URL) {
        self.remoteRoot = remoteRoot.standardizedFileURL
    }

    var recordedCalls: [[String]] {
        lock.lock(); defer { lock.unlock() }
        return calls
    }

    func run(arguments: [String], onProgress: (@Sendable (RcloneProgress) -> Void)?) async throws -> RcloneRunResult {
        try Self.validateSafeCommand(arguments)
        let (shouldHitLimit, partialFail, cancelBytes, omitted, remoteIds, speed, copyStartHook, copyFinishHook) = lock.withLock {
            () -> (Bool, (copyCount: Int, reportedBytes: Int64, exitStatus: Int32, stderr: String)?, Int64?, Set<String>, [String: String], Double, (@Sendable () -> Void)?, (@Sendable () -> Void)?) in
            calls.append(arguments)
            let isCopy = arguments.first == "copy"
            let hit = simulateUploadLimitOnNextCopy && isCopy
            if hit { simulateUploadLimitOnNextCopy = false }
            let pf = isCopy ? partialCopyFailure : nil
            if pf != nil { partialCopyFailure = nil }
            let cb = isCopy ? cancelCopyAfterReportingBytes : nil
            return (hit, pf, cb, omitHashForPaths, overrideRemoteIds, simulatedSpeedBytesPerSecond, onCopyStarted, onCopyFinished)
        }

        guard let verb = arguments.first else {
            return RcloneRunResult(exitStatus: 1, stderr: "missing verb")
        }

        switch verb {
        case "lsjson":
            return try handleListJSON(arguments: arguments, omitHashForPaths: omitted, overrideRemoteIds: remoteIds)
        case "copy":
            copyStartHook?()
            if let cancelBytes {
                onProgress?(RcloneProgress(
                    bytesTransferred: cancelBytes,
                    totalBytes: cancelBytes * 2,
                    bytesPerSecond: speed,
                    etaSeconds: 1,
                    transfersDone: 1,
                    totalTransfers: 2
                ))
                throw CancellationError()
            }
            if shouldHitLimit {
                let errLine = #"{"level":"error","msg":"Failed to copy: googleapi: Error 403: User rate limit exceeded., userRateLimitExceeded"}"#
                return RcloneRunResult(
                    exitStatus: 7,
                    stderr: errLine,
                    uploadLimitHit: true,
                    rateLimitDetail: "User rate limit exceeded"
                )
            }
            let res = try handleCopy(arguments: arguments, speed: speed, partialFailure: partialFail, onProgress: onProgress)
            copyFinishHook?()
            return res
        default:
            return RcloneRunResult(exitStatus: 1, stderr: "unsupported test verb: \(verb)")
        }
    }

    private func handleListJSON(arguments: [String], omitHashForPaths: Set<String>, overrideRemoteIds: [String: String]) throws -> RcloneRunResult {
        let recursive = arguments.contains("-R")
        let targetPath = arguments.last ?? ""
        let targetURL = URL(fileURLWithPath: targetPath).standardizedFileURL
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: targetURL.path, isDirectory: &isDir) else {
            return RcloneRunResult(exitStatus: 3, stderr: "directory not found")
        }

        var items: [RcloneListItem] = []
        if isDir.boolValue {
            if recursive {
                let walker = FileManager.default.enumerator(at: targetURL, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey])
                while let url = walker?.nextObject() as? URL {
                    let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
                    guard values.isRegularFile == true else { continue }
                    let relToTarget = RclonePath.normalize(String(url.standardizedFileURL.path.dropFirst(targetURL.path.count)))
                    let relToRemote = RclonePath.normalize(String(url.standardizedFileURL.path.dropFirst(remoteRoot.path.count)))
                    let sha = omitHashForPaths.contains(relToRemote) ? nil : try BackupHash.sha256(of: url)
                    items.append(RcloneListItem(
                        path: relToTarget,
                        name: url.lastPathComponent,
                        size: Int64(values.fileSize ?? 0),
                        isDir: false,
                        id: overrideRemoteIds[relToRemote] ?? "drive-\(relToRemote.hashValue)",
                        hashes: sha.map { ["sha256": $0] }
                    ))
                }
            }
        } else {
            let values = try targetURL.resourceValues(forKeys: [.fileSizeKey])
            let relToRemote = RclonePath.normalize(String(targetURL.standardizedFileURL.path.dropFirst(remoteRoot.path.count)))
            let sha = omitHashForPaths.contains(relToRemote) ? nil : try BackupHash.sha256(of: targetURL)
            items.append(RcloneListItem(
                path: targetURL.lastPathComponent,
                name: targetURL.lastPathComponent,
                size: Int64(values.fileSize ?? 0),
                isDir: false,
                id: overrideRemoteIds[relToRemote] ?? "drive-\(relToRemote.hashValue)",
                hashes: sha.map { ["sha256": $0] }
            ))
        }

        let data = try JSONEncoder().encode(items)
        return RcloneRunResult(exitStatus: 0, stdout: String(decoding: data, as: UTF8.self))
    }

    private func handleCopy(
        arguments: [String],
        speed: Double,
        partialFailure: (copyCount: Int, reportedBytes: Int64, exitStatus: Int32, stderr: String)? = nil,
        onProgress: (@Sendable (RcloneProgress) -> Void)?
    ) throws -> RcloneRunResult {
        let srcRoot: URL
        let dstRoot: URL
        if let dashIdx = arguments.firstIndex(of: "--"), dashIdx + 2 < arguments.count {
            srcRoot = URL(fileURLWithPath: arguments[dashIdx + 1], isDirectory: true)
            dstRoot = URL(fileURLWithPath: arguments[dashIdx + 2], isDirectory: true)
        } else if arguments.count >= 3 {
            srcRoot = URL(fileURLWithPath: arguments[1], isDirectory: true)
            dstRoot = URL(fileURLWithPath: arguments[2], isDirectory: true)
        } else {
            return RcloneRunResult(exitStatus: 1, stderr: "missing copy src/dst")
        }

        let relPaths: [String]
        if let rawIdx = arguments.firstIndex(of: "--files-from-raw"), rawIdx + 1 < arguments.count {
            let listText = try String(contentsOfFile: arguments[rawIdx + 1], encoding: .utf8)
            relPaths = listText.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
        } else if let ffIdx = arguments.firstIndex(of: "--files-from"), ffIdx + 1 < arguments.count {
            // Simulate real rclone `--files-from`: strips leading/trailing spaces and drops `#`/`;` comment lines.
            let listText = try String(contentsOfFile: arguments[ffIdx + 1], encoding: .utf8)
            relPaths = listText
                .split(whereSeparator: \.isNewline)
                .map { String($0).trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty && !$0.hasPrefix("#") && !$0.hasPrefix(";") }
        } else {
            return RcloneRunResult(exitStatus: 1, stderr: "missing --files-from-raw")
        }

        let ignoreExisting = arguments.contains("--ignore-existing")
        let filesToCopy = partialFailure.map { Array(relPaths.prefix($0.copyCount)) } ?? relPaths
        var totalBytes: Int64 = 0
        for rel in filesToCopy {
            let src = srcRoot.appendingPathComponent(rel)
            let dst = dstRoot.appendingPathComponent(rel)
            if ignoreExisting && FileManager.default.fileExists(atPath: dst.path) {
                continue
            }
            try FileManager.default.createDirectory(at: dst.deletingLastPathComponent(), withIntermediateDirectories: true)
            let data = try Data(contentsOf: src)
            try data.write(to: dst, options: .atomic)
            totalBytes += Int64(data.count)
        }
        if let partialFailure {
            let progress = RcloneProgress(
                bytesTransferred: partialFailure.reportedBytes,
                totalBytes: partialFailure.reportedBytes,
                bytesPerSecond: speed,
                etaSeconds: nil,
                transfersDone: filesToCopy.count,
                totalTransfers: relPaths.count,
                currentFile: relPaths.dropFirst(filesToCopy.count).first
            )
            onProgress?(progress)
            return RcloneRunResult(
                exitStatus: partialFailure.exitStatus,
                stderr: partialFailure.stderr,
                lastProgress: progress
            )
        }
        let progress = RcloneProgress(
            bytesTransferred: totalBytes,
            totalBytes: totalBytes,
            bytesPerSecond: speed,
            etaSeconds: 0,
            transfersDone: relPaths.count,
            totalTransfers: relPaths.count,
            currentFile: relPaths.last
        )
        onProgress?(progress)
        return RcloneRunResult(exitStatus: 0, lastProgress: progress)
    }
}
