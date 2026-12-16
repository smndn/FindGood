import XCTest

/// The `findgood` command line, built beside the tests: an error says one line on stderr and exits 1, instead of
/// trapping with a crash report (26 of them on 2026-11-05).
final class CLIErrorTests: XCTestCase {
    func testAThrownErrorIsOneLineOnStderrAndExitOne() throws {
        let binary = Bundle(for: Self.self).bundleURL.deletingLastPathComponent().appendingPathComponent("findgood")
        guard FileManager.default.isExecutableFile(atPath: binary.path) else { throw XCTSkip("findgood isn't built beside the tests") }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("findgood-cli-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let process = Process()
        process.executableURL = binary
        process.arguments = ["index", "--library", folder.path, "--source", folder.path, "--paths", folder.appendingPathComponent("no such list.txt").path]
        let errors = Pipe()
        process.standardError = errors
        process.standardOutput = Pipe()
        try process.run()
        process.waitUntilExit()
        let said = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        XCTAssertEqual(process.terminationReason, .exit, "it exits, it doesn't trap")
        XCTAssertEqual(process.terminationStatus, 1)
        XCTAssertTrue(said.hasPrefix("findgood index: "), said)
        XCTAssertEqual(said.split(separator: "\n").count, 1, said)
    }
}
