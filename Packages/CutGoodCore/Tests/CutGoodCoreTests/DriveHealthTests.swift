import XCTest
@testable import CutGoodCore

/// A drive that stops answering (an eject that never finished, a failing enclosure) keeps every
/// file call on it waiting in the kernel for good. Here a folder plays the drive, and `stall`
/// holds every call on it until the drive "answers" again.
final class DriveHealthTests: XCTestCase {
    var drive: URL!
    let hung = DriveFlag()

    override func setUpWithError() throws {
        drive = FileManager.default.temporaryDirectory.appendingPathComponent("PNYSSD-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: drive, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        hung.set(false)
        let shared = DriveHealth.shared
        shared.patience = 10; shared.stall = nil; shared.driveOf = DriveHealth.mountPoint(of:)
        try? FileManager.default.removeItem(at: drive)
    }

    /// A health that treats `drive` as an external drive, and stalls on it while `hung` is set.
    func configure(_ health: DriveHealth, patience: TimeInterval = 0.3) {
        let drive = self.drive!, hung = self.hung
        health.patience = patience
        health.driveOf = { $0.standardizedFileURL.path.hasPrefix(drive.standardizedFileURL.path) ? drive : nil }
        health.stall = { stalled in while hung.isSet && stalled == drive { usleep(5_000) } }
    }

    func testMountPointIsReadFromThePathAlone() {
        XCTAssertEqual(DriveHealth.mountPoint(of: URL(fileURLWithPath: "/Volumes/PNYSSD/FlightFormula/CutGood"))?.path, "/Volumes/PNYSSD")
        XCTAssertEqual(DriveHealth.mountPoint(of: URL(fileURLWithPath: "/Volumes/T7 Travel"))?.lastPathComponent, "T7 Travel")
        XCTAssertNil(DriveHealth.mountPoint(of: URL(fileURLWithPath: "/Users/simon/Movies")), "this Mac's disk is trusted")
        XCTAssertNil(DriveHealth.mountPoint(of: URL(fileURLWithPath: "/Volumes")))
    }

    func testPerformThrowsInsteadOfWaiting() throws {
        let health = DriveHealth(); configure(health)
        let file = drive.appendingPathComponent("shoot.json")
        XCTAssertEqual(try health.perform(touching: file) { 3 }, 3)
        XCTAssertEqual(try health.perform(touching: URL(fileURLWithPath: "/tmp")) { 4 }, 4, "this Mac's disk runs inline")

        hung.set(true)
        let started = Date()
        XCTAssertThrowsError(try health.perform(touching: file) { 3 }) { XCTAssertTrue($0 is DriveHealth.NotResponding) }
        XCTAssertLessThan(Date().timeIntervalSince(started), 2)
        let refused = Date()
        XCTAssertThrowsError(try health.perform(touching: file) { 3 })
        XCTAssertLessThan(Date().timeIntervalSince(refused), 0.1, "a known stuck drive is refused at once")
        XCTAssertEqual(DriveHealth.NotResponding(drive: "PNYSSD").localizedDescription, "PNYSSD isn’t responding. Unplug it and plug it back in.")
    }

    func testTheShootStoreNeverKeepsItsCallerWaitingOnAStuckDrive() throws {
        configure(DriveHealth.shared)
        let shadow = FileManager.default.temporaryDirectory.appendingPathComponent("shadow-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: shadow) }
        let store = ShootStore(shadowRoot: shadow)
        let root = drive.appendingPathComponent("Shoot", isDirectory: true)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("A-Cam"), withIntermediateDirectories: true)
        try Data(count: 8).write(to: root.appendingPathComponent("A-Cam/a1.mov"))
        let opened = try store.create(root: root, name: "Scoot", scan: try ShootStore.scan(root: root))
        XCTAssertEqual(try store.load(root).shoot.shootId, opened.shoot.shootId)
        try store.write(["a": 1], .analysis, id: "clip", at: opened.location)

        hung.set(true)
        let started = Date()
        XCTAssertThrowsError(try store.save(opened.shoot, at: opened.location)) { XCTAssertTrue($0 is DriveHealth.NotResponding) }
        XCTAssertLessThan(Date().timeIntervalSince(started), 2)
        let refused = Date()
        XCTAssertThrowsError(try store.readData(.analysis, id: "clip", at: opened.location))
        XCTAssertEqual(store.ids(in: .analysis, at: opened.location), [], "a listing comes back empty, not stuck")
        XCTAssertFalse(KnownShoot.isDirectory(root))
        XCTAssertLessThan(Date().timeIntervalSince(refused), 0.1, "every call after the first is refused at once")

        // Another shoot on this Mac's disk is not held up by the stuck one.
        let local = shadow.appendingPathComponent("Local", isDirectory: true)
        try FileManager.default.createDirectory(at: local.appendingPathComponent("A-Cam"), withIntermediateDirectories: true)
        try Data(count: 8).write(to: local.appendingPathComponent("A-Cam/a1.mov"))
        XCTAssertNoThrow(try store.create(root: local, name: "Local", scan: try ShootStore.scan(root: local)))

        hung.set(false)
        let back = Date()
        while !DriveHealth.shared.isResponding(root), Date().timeIntervalSince(back) < 5 { usleep(10_000) }
        XCTAssertNotNil(try store.readData(.analysis, id: "clip", at: opened.location), "the drive works again once it answers")
    }
}

final class DriveFlag: @unchecked Sendable {
    private let lock = NSLock(); private var on = false
    var isSet: Bool { lock.withLock { on } }
    func set(_ value: Bool) { lock.withLock { on = value } }
}
