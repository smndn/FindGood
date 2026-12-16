import XCTest
@testable import FindGoodKit

/// This Mac's device id: made once, kept, the same for every process. Temporary folders only.
final class VaultDeviceTests: XCTestCase {
    var scratch: URL!

    override func setUpWithError() throws {
        scratch = FileManager.default.temporaryDirectory.appendingPathComponent("vault-device-\(UUID().uuidString)", isDirectory: true)
        VaultDevice.forgetCached()
    }

    override func tearDownWithError() throws {
        VaultDevice.forgetCached()
        if let scratch { try? FileManager.default.removeItem(at: scratch) }
    }

    func testTheDeviceIsMadeOnceAndKept() throws {
        let url = scratch.appendingPathComponent("FindGood/device.json")
        let first = VaultDevice.current(at: url, name: "Travel Mac", isHomeBase: false)
        XCTAssertTrue(VaultID.isValid(first.id, prefix: "dev"), first.id)
        XCTAssertEqual(first.name, "Travel Mac")
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))

        // A later launch (nothing remembered) reads the same id, and keeps the name it was made with.
        VaultDevice.forgetCached()
        let again = VaultDevice.current(at: url, name: "Renamed Mac", isHomeBase: true)
        XCTAssertEqual(again.id, first.id)
        XCTAssertEqual(again.name, "Travel Mac")
        XCTAssertTrue(again.isHomeBase, "whether it's the base is as the settings say now")
        XCTAssertEqual(try VaultDevice.loadOrMake(at: url, name: "x").id, first.id)
    }

    func testManyMakersAtOnceAgreeOnOneId() throws {
        let url = scratch.appendingPathComponent("FindGood/device.json")
        let lock = NSLock()
        var ids = Set<String>()
        // Each call opens and flocks the folder on its own descriptor, as two processes would.
        DispatchQueue.concurrentPerform(iterations: 16) { _ in
            let id = (try? VaultDevice.loadOrMake(at: url, name: "Studio"))?.id ?? "failed"
            lock.withLock { _ = ids.insert(id) }
        }
        XCTAssertEqual(ids.count, 1, "\(ids)")
        XCTAssertTrue(VaultID.isValid(try XCTUnwrap(ids.first), prefix: "dev"))
    }

    func testAnUnreadableFileIsKeptAsideNotOverwritten() throws {
        let url = scratch.appendingPathComponent("FindGood/device.json")
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("not json".utf8).write(to: url)
        let device = try VaultDevice.loadOrMake(at: url, name: "Studio")
        XCTAssertTrue(VaultID.isValid(device.id, prefix: "dev"))
        XCTAssertEqual(try String(contentsOf: url.appendingPathExtension("unreadable"), encoding: .utf8), "not json")
    }

    func testAnOlderAppFileIsRead() throws {
        // What the app wrote before the kit kept it (plain JSONEncoder).
        let url = scratch.appendingPathComponent("FindGood/device.json")
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let old = VaultDevice(name: "Air", isHomeBase: false)
        try JSONEncoder().encode(old).write(to: url)
        XCTAssertEqual(VaultDevice.current(at: url, name: "Other", isHomeBase: false).id, old.id)
    }

    func testTheMirrorJournalIsNamedByThisDevice() throws {
        // Never the real Application Support: this Mac's device is given.
        let here = VaultDevice(name: "Travel Mac")
        VaultDevice.remember(here)
        let library = Library(root: scratch.appendingPathComponent("Mirror", isDirectory: true))
        let journal = MirrorJournal(library: library)
        XCTAssertEqual(journal.deviceId, here.id)
        XCTAssertEqual(journal.journalURL.lastPathComponent, "\(here.id).jsonl")
    }
}
