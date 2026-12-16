import XCTest
import Foundation
import Darwin
import SQLite3
@testable import FindGoodKit

final class AtomicStoreTests: XCTestCase {
    private func scratch() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("findgood-atomic-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }
    private func waitFor(_ url: URL, timeout: TimeInterval = 10) throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !FileManager.default.fileExists(atPath: url.path), Date() < deadline { Thread.sleep(forTimeInterval: 0.01) }
        guard FileManager.default.fileExists(atPath: url.path) else { throw FindGoodError.invalid("Child process timed out: \(url.lastPathComponent)") }
    }
    private func child(root: URL, name: String) throws -> Process {
        let process = Process()
        // SwiftPM's macOS test bundle is a loadable image, so launch it through xctest.
        process.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
        process.arguments = ["xctest", "-XCTest", "FindGoodKitTests.AtomicStoreTests/testRunLockChildProcess", Bundle(for: AtomicStoreTests.self).bundleURL.path]
        var environment = ProcessInfo.processInfo.environment
        environment["FINDGOOD_LOCK_CHILD_ROOT"] = root.path
        environment["FINDGOOD_LOCK_CHILD_NAME"] = name
        process.environment = environment
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        return process
    }

    /// The same test executable acts as a genuine independent RunLock client. No separate build
    /// or production-only test hook is needed. Normal suite execution does nothing here.
    func testRunLockChildProcess() throws {
        let env = ProcessInfo.processInfo.environment
        guard let path = env["FINDGOOD_LOCK_CHILD_ROOT"], let name = env["FINDGOOD_LOCK_CHILD_NAME"] else { return }
        let root = URL(fileURLWithPath: path)
        try Data().write(to: root.appendingPathComponent("\(name).ready"))
        try waitFor(root.appendingPathComponent("start"))
        let library = Library(root: root.appendingPathComponent("library"))
        do { try RunLock.take(library, what: name) }
        catch {
            try Data("denied".utf8).write(to: root.appendingPathComponent("\(name).result"))
            return
        }
        defer { RunLock.release(library) }
        try Data("acquired".utf8).write(to: root.appendingPathComponent("\(name).result"))
        try waitFor(root.appendingPathComponent("release"), timeout: 20)
    }

    func testSimultaneousProcessesHaveOneOwnerAndCrashReleasesIt() throws {
        let root = try scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let first = try child(root: root, name: "first")
        let second = try child(root: root, name: "second")
        defer { for process in [first, second] where process.isRunning { kill(process.processIdentifier, SIGKILL) } }
        try waitFor(root.appendingPathComponent("first.ready"))
        try waitFor(root.appendingPathComponent("second.ready"))
        try Data().write(to: root.appendingPathComponent("start"))
        try waitFor(root.appendingPathComponent("first.result"))
        try waitFor(root.appendingPathComponent("second.result"))
        let outcomes = try ["first", "second"].map { try String(contentsOf: root.appendingPathComponent("\($0).result"), encoding: .utf8) }
        XCTAssertEqual(outcomes.sorted(), ["acquired", "denied"])
        let winner = outcomes[0] == "acquired" ? first : second
        let library = Library(root: root.appendingPathComponent("library"))
        XCTAssertEqual(RunLock.heldElsewhere(library)?.pid, winner.processIdentifier)
        XCTAssertThrowsError(try RunLock.take(library, what: "parent"))
        kill(winner.processIdentifier, SIGKILL)
        winner.waitUntilExit()
        XCTAssertNil(RunLock.holder(library))
        try RunLock.take(library, what: "after crash")
        XCTAssertEqual(RunLock.holds(library), 1)
        RunLock.release(library)
        XCTAssertNil(RunLock.holder(library))
    }

    func testConcurrentSameProcessHoldsAndMetadataFailureDoNotLeakOwnership() throws {
        let root = try scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let library = Library(root: root)
        try library.prepare()
        try FileManager.default.createDirectory(at: RunLock.url(library), withIntermediateDirectories: true)
        XCTAssertThrowsError(try RunLock.take(library, what: "cannot write metadata"))
        XCTAssertEqual(RunLock.holds(library), 0)
        try FileManager.default.removeItem(at: RunLock.url(library))
        let errors = Errors()
        DispatchQueue.concurrentPerform(iterations: 32) { _ in
            do {
                try RunLock.take(library, what: "parallel lane")
                Thread.sleep(forTimeInterval: 0.001)
                RunLock.release(library)
            } catch { errors.add(error) }
        }
        XCTAssertTrue(errors.values.isEmpty, "\(errors.values)")
        XCTAssertEqual(RunLock.holds(library), 0)
        XCTAssertNil(RunLock.holder(library))
    }

    func testTakingOwnershipDoesNotMislabelAnEmptyOverlayLibrary() throws {
        let root = try scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let library = Library(root: root)
        try RunLock.take(library, what: "labelling")
        defer { RunLock.release(library) }
        XCTAssertNil(library.info(), "an ownership file is not a legacy B-roll catalog")
        XCTAssertEqual(try library.label(.overlay).kind, .overlay)
    }

    func testCLIRecordAndMetadataWritesRefuseAnExternalOwnerButReadsContinue() throws {
        let root = try scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let binary = Bundle(for: AtomicStoreTests.self).bundleURL.deletingLastPathComponent().appendingPathComponent("findgood")
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: binary.path))
        func run(_ arguments: [String]) throws -> (Int32, String) {
            let process = Process(), pipe = Pipe()
            process.executableURL = binary
            process.arguments = arguments
            process.standardOutput = FileHandle.nullDevice
            process.standardError = pipe
            try process.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            return (process.terminationStatus, String(decoding: data, as: UTF8.self))
        }
        for kind in [LibraryInfo.Kind.broll, .overlay] {
            let library = Library(root: root.appendingPathComponent(kind.rawValue))
            try library.label(kind)
            try RunLock.take(library, what: "other app")
            defer { RunLock.release(library) }
            let commands: [[String]] = kind == .broll
                ? [["accept"], ["retier"], ["label", "--kind", "broll"], ["brief"]]
                : [["prune", "--apply"], ["project", "--name", "Test", "--script", "/missing"], ["fetch", "https://example.org/test.mp4"]]
            for command in commands {
                let (status, error) = try run(command + ["--library", library.root.path])
                XCTAssertNotEqual(status, 0, "\(command) must refuse another process's ownership")
                XCTAssertTrue(error.contains("Another run"), "\(command): \(error)")
            }
            let read = kind == .broll ? ["report"] : ["prune"]
            XCTAssertEqual(try run(read + ["--library", library.root.path]).0, 0, "read-only commands keep working")
        }
    }

    private final class Errors: @unchecked Sendable {
        private let lock = NSLock()
        private var errors: [String] = []
        var values: [String] { lock.lock(); defer { lock.unlock() }; return errors }
        func add(_ error: Error) { lock.lock(); defer { lock.unlock() }; errors.append(error.localizedDescription) }
    }

    private func record(_ id: String) -> ClipRecord {
        var record = ClipRecord(id: id, source: .init(root: "/raid", relativePath: "\(id).MOV", byteSize: 1, modified: .distantPast))
        record.classification = .init(tier: .definitely, kind: .bRoll, confidence: 1, description: "aircraft", tags: [], facets: [:], quality: 4,
                                      shot: .init(type: "wide", motion: "static", creatorInFrame: false), reason: "", model: "test", effort: nil,
                                      briefId: "test", at: Date())
        return record
    }

    func testAFailedIndexRebuildPreservesThePreviousCompleteIndex() throws {
        let root = try scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let index = SearchIndex(library: Library(root: root))
        try index.rebuild(from: [record("old")])
        XCTAssertThrowsError(try index.rebuild(from: [record("duplicate"), record("duplicate")]))
        XCTAssertEqual(try index.search("aircraft").map(\.id), ["old"])
        try index.rebuild(from: [record("new")])
        XCTAssertEqual(try index.search("aircraft").map(\.id), ["new"])
        XCTAssertEqual(try index.search("aircraft", limit: 0), [])
        XCTAssertEqual(try index.search("aircraft", limit: Int.max).map(\.id), ["new"])
    }

    func testAReaderRetainsItsSnapshotAcrossAConcurrentRebuild() throws {
        let root = try scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let index = SearchIndex(library: Library(root: root))
        try index.rebuild(from: [record("old")])
        var handle: OpaquePointer?
        XCTAssertEqual(sqlite3_open(index.url.path, &handle), SQLITE_OK)
        let db = try XCTUnwrap(handle)
        defer { sqlite3_close(db) }
        XCTAssertEqual(sqlite3_exec(db, "BEGIN;", nil, nil, nil), SQLITE_OK)
        func id() throws -> String {
            var statement: OpaquePointer?
            XCTAssertEqual(sqlite3_prepare_v2(db, "SELECT id FROM clips", -1, &statement, nil), SQLITE_OK)
            defer { sqlite3_finalize(statement) }
            XCTAssertEqual(sqlite3_step(statement), SQLITE_ROW)
            return String(cString: try XCTUnwrap(sqlite3_column_text(statement, 0)))
        }
        XCTAssertEqual(try id(), "old")
        let started = DispatchSemaphore(value: 0), finished = DispatchSemaphore(value: 0)
        let errors = Errors()
        DispatchQueue.global().async {
            started.signal()
            do { try index.rebuild(from: [self.record("new")]) } catch { errors.add(error) }
            finished.signal()
        }
        XCTAssertEqual(started.wait(timeout: .now() + 5), .success)
        try waitFor(URL(fileURLWithPath: index.url.path + "-journal"))
        // The writer cannot commit through the open read transaction, but that reader keeps
        // answering from its old snapshot rather than seeing a missing or partial index.
        XCTAssertEqual(finished.wait(timeout: .now() + 0.1), .timedOut)
        XCTAssertEqual(try id(), "old")
        XCTAssertEqual(sqlite3_exec(db, "COMMIT;", nil, nil, nil), SQLITE_OK)
        XCTAssertEqual(finished.wait(timeout: .now() + 5), .success)
        XCTAssertTrue(errors.values.isEmpty, "\(errors.values)")
        XCTAssertEqual(try index.search("aircraft").map(\.id), ["new"])
    }
}
