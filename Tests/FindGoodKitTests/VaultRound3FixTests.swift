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
        let code = try tokens.makePairCode(scopes: [.read, .intake])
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
}
