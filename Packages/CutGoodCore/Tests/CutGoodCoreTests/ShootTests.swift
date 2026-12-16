import XCTest
import CryptoKit
@testable import CutGoodCore

final class ShootTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("cutgood-shoot-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: root) }

    private func file(_ path: String, bytes: Int = 4) throws {
        let url = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 1, count: bytes).write(to: url)
    }

    func testHiddenEntriesOwnPackagesAndSymlinksAreSkipped() throws {
        try file("A-Cam/a.mov")
        try file("A-Cam/.hidden.mov")
        try file(".Spotlight-V100/x.mov")
        try file("Shoot.cuttingroom/cache/x.mov")
        try file("take.cutgood/source.mov")
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("Linked"), withDestinationURL: root.appendingPathComponent("A-Cam"))
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("A-Cam/link.mov"), withDestinationURL: root.appendingPathComponent("A-Cam/a.mov"))
        let scan = try ShootScanner.scan(root)
        XCTAssertEqual(scan.cameras.map(\.name), ["A-Cam"])
        XCTAssertEqual(scan.cameras[0].clips.map(\.filename), ["a.mov"])
    }

    func testScanningDoesNotWriteToTheShoot() throws {
        try file("A-Cam/a.mov")
        let before = try FileManager.default.subpathsOfDirectory(atPath: root.path).sorted()
        _ = try ShootScanner.scan(root)
        XCTAssertEqual(try FileManager.default.subpathsOfDirectory(atPath: root.path).sorted(), before)
    }

    func testMissingRootThrows() {
        XCTAssertThrowsError(try ShootScanner.scan(root.appendingPathComponent("gone")))
    }

    // MARK: WP-03 scan acceptance

    func testScanGroupsVideoByCameraAndSkipsHiddenFilesAndTheSidecar() throws {
        try file("A-Cam/a1.mov"); try file("A-Cam/a2.MP4")
        try file("B-Cam/sub/b1.mp4"); try file("B-Cam/sub/deeper/b2.m4v")
        try file(".hidden.mov"); try file("A-Cam/.DS_Store"); try file("B-Cam/sub/.b0.mov")
        try file("Monday.cuttingroom/shoot.json"); try file("Monday.cuttingroom/cache/proxy.mov")
        let scan = try ShootScanner.scan(root)
        XCTAssertEqual(scan.cameras.map(\.name), ["A-Cam", "B-Cam"])
        XCTAssertEqual(scan.cameras.flatMap(\.clips).map(\.relativePath), ["A-Cam/a1.mov", "A-Cam/a2.MP4", "B-Cam/sub/b1.mp4", "B-Cam/sub/deeper/b2.m4v"])
        XCTAssertEqual(scan.otherFileCount, 0, "hidden files and the sidecar are not counted as footage or as other files")
    }

    // MARK: Fingerprint (§2.3)

    private func bytes(_ count: Int) -> Data { Data((0..<count).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ 7) }) }
    private func poke(_ url: URL, at offset: UInt64) throws {
        let handle = try FileHandle(forUpdating: url)
        defer { try? handle.close() }
        try handle.seek(toOffset: offset)
        let old = try handle.read(upToCount: 1)![0]
        try handle.seek(toOffset: offset)
        handle.write(Data([old ^ 0xFF]))
    }

    func testFingerprintIsSizePrefixedSha256OfTheWholeSmallFile() throws {
        let url = root.appendingPathComponent("small.mov")
        let data = bytes(1000)
        try data.write(to: url)
        var prefix = Data(count: 8)
        prefix.withUnsafeMutableBytes { $0.storeBytes(of: UInt64(1000).bigEndian, as: UInt64.self) }
        let expected = SHA256.hash(data: prefix + data).map { String(format: "%02x", $0) }.joined()
        XCTAssertEqual(try ReferencedSource.fingerprint(of: url, byteSize: 1000), expected)
        XCTAssertEqual(try ReferencedSource.fingerprint(of: url), expected)
        XCTAssertTrue(Contract.hash(expected), "satisfies SourceRange.sourceSha256")
    }

    func testFingerprintIsStableAndSeesChangesInTheHeadAndTailWindows() throws {
        let window = ReferencedSource.fingerprintWindow
        let size = 5 * window
        let url = root.appendingPathComponent("large.mov")
        try bytes(size).write(to: url)
        let first = try ReferencedSource.fingerprint(of: url, byteSize: Int64(size))
        XCTAssertEqual(try ReferencedSource.fingerprint(of: url, byteSize: Int64(size)), first, "stable across reads")
        try poke(url, at: UInt64(window - 1))
        let head = try ReferencedSource.fingerprint(of: url, byteSize: Int64(size))
        XCTAssertNotEqual(head, first, "last byte of the head window")
        try poke(url, at: UInt64(size - window))
        XCTAssertNotEqual(try ReferencedSource.fingerprint(of: url, byteSize: Int64(size)), head, "first byte of the tail window")
    }

    /// The documented limit: only the first and last MiB are read, so a change confined to the
    /// middle of a larger file is not seen. Size and relative path still guard identity.
    func testFingerprintDoesNotSeeAChangeConfinedToTheMiddle_documentedLimit() throws {
        let window = ReferencedSource.fingerprintWindow
        let size = 5 * window
        let url = root.appendingPathComponent("large.mov")
        try bytes(size).write(to: url)
        let before = try ReferencedSource.fingerprint(of: url, byteSize: Int64(size))
        try poke(url, at: UInt64(size / 2))
        XCTAssertEqual(try ReferencedSource.fingerprint(of: url, byteSize: Int64(size)), before)
    }

    func testFingerprintRefusesAFileOfADifferentSize() throws {
        let url = root.appendingPathComponent("clip.mov")
        try bytes(64).write(to: url)
        XCTAssertThrowsError(try ReferencedSource.fingerprint(of: url, byteSize: 65))
        XCTAssertThrowsError(try ReferencedSource.fingerprint(of: root.appendingPathComponent("gone.mov"), byteSize: 64))
    }

    // MARK: Index compatibility

    func testLinkedProjectRoundTripsAndOlderShootsLoadUnlinked() throws {
        var shoot = Shoot(name: "S", root: ShootRoot(rootPathHint: "/Volumes/SSD/S"), thresholdsVersion: ShootStore.defaultThresholdsVersion)
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(shoot)) as? [String: Any])
        object["project"] = nil
        let older = try JSONDecoder().decode(Shoot.self, from: JSONSerialization.data(withJSONObject: object))
        XCTAssertNil(older.project, "a shoot saved before links opens unlinked")
        XCTAssertNoThrow(try older.validate())

        shoot.project = ShootProjectLink(organizationId: "org", projectId: "p1", name: "Qantas")
        let linked = try JSONDecoder().decode(Shoot.self, from: JSONEncoder().encode(shoot))
        XCTAssertEqual(linked.project, shoot.project)
        XCTAssertNoThrow(try linked.validate())
        shoot.project?.projectId = ""
        XCTAssertThrowsError(try shoot.validate())
    }
}
