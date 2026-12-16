import XCTest
import Foundation
@testable import CutGoodCore

final class ShootStoreTests: XCTestCase {
    private var base: URL!
    private var root: URL!
    private var store: ShootStore!

    override func setUpWithError() throws {
        base = FileManager.default.temporaryDirectory.appendingPathComponent("cutgood-shootstore-\(UUID().uuidString)", isDirectory: true)
        root = base.appendingPathComponent("Monday Shoot", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        store = ShootStore(shadowRoot: base.appendingPathComponent("AppSupport/CutGood/CuttingRoom/shadow", isDirectory: true))
    }
    override func tearDownWithError() throws {
        _ = try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: root.path)
        try? FileManager.default.removeItem(at: base)
    }

    private func file(_ path: String, bytes: Int = 4, fill: UInt8 = 1) throws {
        let url = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: fill, count: bytes).write(to: url)
    }
    private func footage() throws {
        try file("A-Cam/a1.mov", bytes: 10); try file("A-Cam/a2.mov", bytes: 12); try file("B-Cam/sub/b1.mp4", bytes: 8)
    }
    private func created() throws -> OpenedShoot {
        try footage()
        return try store.create(root: root, name: "Monday Shoot", scan: try ShootStore.scan(root: root))
    }
    private func source(for clip: ShootClip, fingerprint: String) -> ReferencedSource {
        ReferencedSource(id: clip.id, relativePath: clip.relativePath, byteSize: clip.byteSize, fingerprint: fingerprint, durationUs: 1_000_000,
                         frameRate: RationalRate(num: 30, den: 1), isVariableFrameRate: false, width: 320, height: 180)
    }

    func testPackageNamesCannotEscapeTheRoot() {
        XCTAssertEqual(ShootStore.packageName(for: "a/b:c"), "a-b-c.cuttingroom")
        XCTAssertEqual(ShootStore.packageName(for: "..hidden"), "hidden.cuttingroom")
        XCTAssertEqual(ShootStore.packageName(for: "   "), "Shoot.cuttingroom")
    }

    func testConcurrentStoreCopiesCannotBothCommitTheSameRevision() async throws {
        let opened = try created()
        let shared = store!
        let successes = try await withThrowingTaskGroup(of: Bool.self) { group in
            for _ in 0..<2 {
                group.addTask {
                    do { _ = try shared.save(opened.shoot, at: opened.location); return true }
                    catch let error as ShootStoreError {
                        if case .staleRevision = error { return false }
                        throw error
                    }
                }
            }
            var count = 0
            for try await succeeded in group { if succeeded { count += 1 } }
            return count
        }
        XCTAssertEqual(successes, 1)
        XCTAssertEqual(try store.load(root).shoot.revision, opened.shoot.revision + 1)
    }

    func testSaveLoadRoundTripsWithSortedKeysAndBumpsRevision() throws {
        let opened = try created()
        let loadedFromRoot = try store.load(root)
        XCTAssertEqual(loadedFromRoot.shoot, opened.shoot)
        XCTAssertEqual(loadedFromRoot.location, opened.location)
        XCTAssertEqual(try store.load(opened.location.sidecar).shoot, opened.shoot, "opens from the package too")

        var shoot = opened.shoot
        shoot.name = "Monday, renamed"
        shoot.clips[0].transcription = ShootTranscriptionState(phase: .queued)
        let saved = try store.save(shoot, at: opened.location)
        XCTAssertEqual(saved.revision, 2)
        let data = try Data(contentsOf: opened.location.sidecar.appendingPathComponent("shoot.json"))
        XCTAssertEqual(data, try ShootStore.encoder().encode(saved), "sorted keys, byte for byte")
        let text = String(decoding: data, as: UTF8.self)
        XCTAssertLessThan(text.range(of: "\"cameras\"")!.lowerBound, text.range(of: "\"clips\"")!.lowerBound)
        XCTAssertEqual(try store.load(root).shoot, saved)
        XCTAssertEqual(opened.location.sidecar.lastPathComponent, "Monday Shoot.cuttingroom", "renaming keeps the package")
    }

    func testStaleRevisionIsRefused() throws {
        let opened = try created()
        let otherWindow = opened.shoot
        _ = try store.save(opened.shoot, at: opened.location) // revision 2 on disk
        XCTAssertThrowsError(try store.save(otherWindow, at: opened.location, expectedRevision: 1)) { error in
            XCTAssertEqual(error as? ShootStoreError, .staleRevision(onDisk: 2, loaded: 1))
            XCTAssertEqual(error.localizedDescription, "This shoot was changed on another Mac or by another window. Reopen it to see the latest.")
        }
        XCTAssertEqual(try store.load(root).shoot.revision, 2)
    }

    func testInvalidManifestIsNeverWritten() throws {
        let opened = try created()
        var shoot = opened.shoot
        shoot.clips[1].id = shoot.clips[0].id
        XCTAssertThrowsError(try store.save(shoot, at: opened.location))
        XCTAssertEqual(try store.load(root).shoot, opened.shoot)
    }

    func testOversizedManifestIsRefusedWithoutReadingIt() throws {
        let opened = try created()
        let manifest = opened.location.sidecar.appendingPathComponent("shoot.json")
        let handle = try FileHandle(forWritingTo: manifest)
        try handle.truncate(atOffset: UInt64(ShootStore.manifestByteLimit + 1)); try handle.close()
        XCTAssertThrowsError(try store.load(root)) { XCTAssertEqual($0.localizedDescription, "The shoot manifest is missing or exceeds 32 MiB.") }
    }

    func testFolderWithoutShootSaysSo() throws {
        try footage()
        XCTAssertThrowsError(try store.load(root)) { XCTAssertEqual($0 as? ShootStoreError, .noShoot) }
    }

    func testReadOnlyDriveFallsBackToTheShadowAndMigratesBack() throws {
        let opened = try created()
        var readOnly = store!; readOnly.simulateReadOnlySidecar = true
        var shoot = opened.shoot
        shoot.clips[0].transcription = ShootTranscriptionState(phase: .submitted)
        XCTAssertEqual(try readOnly.write(["words": 3], .transcription, id: shoot.clips[0].id, at: opened.location), .shadowed)
        let saved = try readOnly.save(shoot, at: opened.location)
        XCTAssertEqual(saved.storage, .shadowed)
        let shadow = try XCTUnwrap(store.shadowDirectory(for: shoot.shootId))
        XCTAssertTrue(FileManager.default.fileExists(atPath: shadow.appendingPathComponent("shoot.json").path))
        XCTAssertEqual(try ShootStore.readManifest(in: opened.location.sidecar)?.revision, 1, "the drive was not written")

        let reopened = try readOnly.load(root)
        XCTAssertEqual(reopened.shoot.revision, 2, "reads prefer the newer revision")
        XCTAssertEqual(reopened.shoot.storage, .shadowed)
        XCTAssertEqual(try readOnly.read([String: Int].self, .transcription, id: shoot.clips[0].id, at: opened.location), ["words": 3])
        XCTAssertEqual(try readOnly.migrateShadow(opened.location), .stillReadOnly)
        XCTAssertTrue(readOnly.hasShadow(for: shoot.shootId))

        // The drive is writable again.
        XCTAssertEqual(try store.migrateShadow(opened.location), .migrated)
        XCTAssertFalse(store.hasShadow(for: shoot.shootId))
        let back = try store.load(root)
        XCTAssertEqual(back.shoot.revision, 2)
        XCTAssertEqual(back.shoot.storage, .sidecar)
        XCTAssertEqual(back.shoot.clips[0].transcription.phase, .submitted)
        XCTAssertTrue(FileManager.default.fileExists(atPath: opened.location.sidecar.appendingPathComponent("transcription/\(shoot.clips[0].id).json").path))
        XCTAssertEqual(try store.migrateShadow(opened.location), .nothingToMigrate)
    }

    func testSaveMigratesAPendingShadowFirst() throws {
        let opened = try created()
        var readOnly = store!; readOnly.simulateReadOnlySidecar = true
        let shadowed = try readOnly.save(opened.shoot, at: opened.location)
        let next = try store.save(shadowed, at: opened.location)
        XCTAssertEqual(next.revision, 3)
        XCTAssertEqual(next.storage, .sidecar)
        XCTAssertFalse(store.hasShadow(for: next.shootId))
    }

    func testShootCreatedOnAReadOnlyDriveLivesInTheShadowUntilWritable() throws {
        try footage()
        var readOnly = store!; readOnly.simulateReadOnlySidecar = true
        let opened = try readOnly.create(root: root, name: "Locked", scan: try ShootStore.scan(root: root))
        XCTAssertEqual(opened.shoot.storage, .shadowed)
        XCTAssertFalse(FileManager.default.fileExists(atPath: opened.location.sidecar.path))
        XCTAssertThrowsError(try readOnly.load(root)) { XCTAssertEqual($0 as? ShootStoreError, .noShoot, "without the id from the index") }
        XCTAssertEqual(try readOnly.load(root, shootId: opened.shoot.shootId).shoot.revision, 1)
        XCTAssertEqual(try store.migrateShadow(opened.location), .migrated)
        XCTAssertEqual(try store.load(root).shoot.name, "Locked")
    }

    func testReadOnlyDirectoryFallsBackToTheShadow() throws {
        #if os(Linux) || os(macOS)
        if getuid() == 0 { throw XCTSkip("root ignores file permissions; testReadOnlyDriveFallsBackToTheShadowAndMigratesBack covers the fallback") }
        #endif
        try footage()
        let scan = try ShootStore.scan(root: root)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: root.path)
        let opened = try store.create(root: root, name: "Monday Shoot", scan: scan)
        XCTAssertEqual(opened.shoot.storage, .shadowed)
        XCTAssertTrue(store.hasShadow(for: opened.shoot.shootId))
        XCTAssertEqual(try store.migrateShadow(opened.location), .stillReadOnly)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: root.path)
        XCTAssertEqual(try store.migrateShadow(opened.location), .migrated)
        XCTAssertEqual(try store.load(root).shoot.storage, .sidecar)
    }

    func testWithoutAShadowAReadOnlyDriveIsAnError() throws {
        try footage()
        var noShadow = ShootStore(shadowRoot: nil); noShadow.simulateReadOnlySidecar = true
        XCTAssertThrowsError(try noShadow.create(root: root, name: "S", scan: try ShootStore.scan(root: root)))
    }

    func testMediaStatus() throws {
        try file("A-Cam/a1.mov", bytes: 3 << 20, fill: 7)
        let opened = try store.create(root: root, name: "S", scan: try ShootStore.scan(root: root))
        var clip = opened.shoot.clips[0]
        XCTAssertEqual(ShootStore.mediaStatus(of: clip, root: nil), .offline)
        XCTAssertEqual(ShootStore.mediaStatus(of: clip, root: root), .unprobed)
        let url = root.appendingPathComponent(clip.relativePath)
        clip.source = source(for: clip, fingerprint: try ReferencedSource.fingerprint(of: url, byteSize: clip.byteSize))
        XCTAssertEqual(ShootStore.mediaStatus(of: clip, root: root).url?.lastPathComponent, "a1.mov")

        // Same size, different first byte: not the same file.
        let handle = try FileHandle(forWritingTo: url)
        try handle.seek(toOffset: 0); handle.write(Data([9])); try handle.close()
        guard case .changed = ShootStore.mediaStatus(of: clip, root: root) else { return XCTFail("fingerprint mismatch is changed") }
        XCTAssertEqual(ShootStore.mediaStatus(of: clip, root: root, verifyFingerprint: false).isUsable, true, "size-only check for fast listing")

        // A different size.
        try Data(repeating: 7, count: 100).write(to: url)
        guard case let .changed(reason) = ShootStore.mediaStatus(of: clip, root: root) else { return XCTFail("size mismatch is changed") }
        XCTAssertTrue(reason.contains("different size"))

        try FileManager.default.removeItem(at: url)
        XCTAssertEqual(ShootStore.mediaStatus(of: clip, root: root), .offline)
        clip.relativePath = "../outside.mov"
        XCTAssertEqual(ShootStore.mediaStatus(of: clip, root: root), .offline)
    }

    func testMediaStatusDoesNotFollowASymlinkOutOfTheRoot() throws {
        try file("A-Cam/a1.mov")
        let opened = try store.create(root: root, name: "S", scan: try ShootStore.scan(root: root))
        let outside = base.appendingPathComponent("outside.mov")
        try Data(repeating: 1, count: 4).write(to: outside)
        try FileManager.default.removeItem(at: root.appendingPathComponent("A-Cam/a1.mov"))
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("A-Cam/a1.mov"), withDestinationURL: outside)
        XCTAssertEqual(ShootStore.mediaStatus(of: opened.shoot.clips[0], root: root), .offline)
    }

    func testRootResolvesByVolumeUUIDWhenTheDriveRemountsElsewhere() throws {
        let remount = base.appendingPathComponent("Volumes/SSD 1", isDirectory: true)
        let moved = remount.appendingPathComponent("Shoots/Monday", isDirectory: true)
        try FileManager.default.createDirectory(at: moved, withIntermediateDirectories: true)
        let record = ShootRoot(volumeUUID: "UUID-1", volumeName: "SSD", rootBookmark: nil, rootPathHint: "/Volumes/SSD-gone-\(UUID().uuidString)/Shoots/Monday")
        let found = ShootStore.resolveRoot(record, volumes: [MountedVolume(uuid: "UUID-2", url: base), MountedVolume(uuid: "UUID-1", url: remount)])
        XCTAssertEqual(found?.url.standardizedFileURL.path, moved.standardizedFileURL.path)
        XCTAssertEqual(found?.method, .volume)
        XCTAssertEqual(found?.needsNewBookmark, true)
        XCTAssertNil(ShootStore.resolveRoot(record, volumes: [MountedVolume(uuid: "UUID-2", url: remount)]), "another drive is never taken for it")
        XCTAssertNil(ShootStore.resolveRoot(record, volumes: []), "offline")

        let byPath = ShootStore.resolveRoot(ShootRoot(rootPathHint: moved.path), volumes: [])
        XCTAssertEqual(byPath?.method, .path)
    }
}
