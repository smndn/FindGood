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
