import Foundation
import Darwin

/// Whether each external drive is answering.
///
/// A drive can stop answering without going away: an eject that never finished, a failing cable or
/// enclosure. Every file call on it then waits inside the kernel for good, and it cannot be
/// cancelled. So work that touches a drive runs on a thread of its own and gets `patience` to
/// finish. Past that, the drive counts as not responding: the caller carries on as if the drive
/// were away, and nothing new is started on it, so stuck threads never pile up. When the stuck call
/// returns, the drive counts as answering again. `changed` is posted both times.
///
/// Only drives under `/Volumes` are watched. This Mac's own disk is trusted and runs inline.
public final class DriveHealth: @unchecked Sendable {
    public static let shared = DriveHealth()
    /// Posted on the main queue when a drive stops or starts answering.
    public static let changed = Notification.Name("CutGoodDriveHealthChanged")

    /// A drive that keeps a file call waiting this long is not responding. Long enough for a
    /// sleeping hard drive to spin up and take a save.
    public var patience: TimeInterval {
        get { lock.withLock { _patience } }
        set { lock.withLock { _patience = newValue } }
    }
    /// Tests: the drive a path is on. Nil for this Mac's own disk.
    public var driveOf: @Sendable (URL) -> URL? {
        get { lock.withLock { _driveOf } }
        set { lock.withLock { _driveOf = newValue } }
    }
    /// Tests: runs on the work's own thread first, given the drive. Blocking in it is a drive
    /// that stopped answering.
    public var stall: (@Sendable (URL) -> Void)? {
        get { lock.withLock { _stall } }
        set { lock.withLock { _stall = newValue } }
    }

    private let lock = NSLock()
    private var _patience: TimeInterval
    private var _driveOf: @Sendable (URL) -> URL? = { DriveHealth.mountPoint(of: $0) }
    private var _stall: (@Sendable (URL) -> Void)?
    /// Work under way, by ticket, with its drive and what it touches.
    private var running: [UUID: Work] = [:]
    private struct Work { var drive: URL; var path: URL; var started: Date }
    /// Work that ran past `patience` and has not returned, by drive. A drive with any is stuck.
    private var late: [URL: Set<UUID>] = [:]
    /// Mount points with a check under way, so a stuck one is not checked again.
    private var checking: Set<URL> = []

    public init(patience: TimeInterval = 10) { _patience = patience }

    /// The error for work refused or abandoned on a drive that is not responding.
    public struct NotResponding: LocalizedError, Equatable, Sendable {
        public var drive: String
        public init(drive: String) { self.drive = drive }
        public var errorDescription: String? { "\(drive) isn’t responding. Unplug it and plug it back in." }
    }

    // MARK: Asking

    /// `/Volumes/<name>` for a path on an external drive, nil for this Mac's disk. Reads only the
    /// path, never the disk.
    public static func mountPoint(of url: URL) -> URL? {
        let parts = url.standardizedFileURL.pathComponents
        guard parts.count >= 3, parts[0] == "/", parts[1] == "Volumes" else { return nil }
        return URL(fileURLWithPath: "/Volumes/" + parts[2], isDirectory: true)
    }

    public func drive(of url: URL) -> URL? { driveOf(url) }

    /// The drive's name when the path is on a drive that is not responding.
    public func notResponding(_ url: URL) -> String? {
        guard let drive = drive(of: url) else { return nil }
        return lock.withLock { late[drive]?.isEmpty == false } ? drive.lastPathComponent : nil
    }

    public func isResponding(_ url: URL) -> Bool { notResponding(url) == nil }

    /// Throws `NotResponding` for a path on a drive that is not responding. Never touches the disk.
    public func refuse(_ url: URL) throws {
        if let name = notResponding(url) { throw NotResponding(drive: name) }
    }

    /// Whether the file is there, false at once for a drive that is not responding. The file
    /// call itself still runs on the caller's thread: use `run` where a first hang must not block.
    public func exists(_ url: URL) -> Bool { isResponding(url) && FileManager.default.fileExists(atPath: url.path) }

    // MARK: Running

    /// True on a thread this runs work on. Nested work there runs inline.
    public static var isWorkThread: Bool { Thread.current.threadDictionary[workKey] != nil }
    private static let workKey = "CutGoodDriveWork"

    /// `run` for a caller that must have an answer now: it waits at most `patience`, then throws
    /// `NotResponding`. On this Mac's disk, and inside other work, `work` runs inline.
    public func perform<T>(touching url: URL, _ work: @escaping () throws -> T) throws -> T {
        guard !Self.isWorkThread, let drive = drive(of: url) else { return try work() }
        try refuse(drive)
        let box = ResultBox<T>(), done = DispatchSemaphore(value: 0)
        let ticket = begin(drive, url)
        spawn(drive) {
            box.result = Result { try work() }
            self.end(ticket)
            done.signal()
        }
        guard done.wait(timeout: .now() + patience) == .success, let result = box.result else {
            markLate(ticket)
            throw NotResponding(drive: drive.lastPathComponent)
        }
        return try result.get()
    }

    // MARK: Book-keeping

    private func spawn(_ drive: URL?, _ body: @escaping () -> Void) {
        let stall = self.stall
        let thread = Thread {
            Thread.current.threadDictionary[Self.workKey] = true
            if let drive { stall?(drive) }
            body()
        }
        thread.name = "CutGood drive work"
        thread.stackSize = 4 << 20
        thread.qualityOfService = .userInitiated
        thread.start()
    }

    private func begin(_ drive: URL?, _ path: URL) -> UUID {
        let ticket = UUID()
        if let drive { lock.withLock { running[ticket] = Work(drive: drive, path: path, started: Date()) } }
        return ticket
    }

    private func end(_ ticket: UUID) {
        let recovered: Bool = lock.withLock {
            guard let drive = running.removeValue(forKey: ticket)?.drive, late[drive]?.remove(ticket) != nil else { return false }
            if late[drive]?.isEmpty == true { late[drive] = nil; return true }
            return false
        }
        if recovered { announce() }
    }

    private func markLate(_ ticket: UUID) {
        let first: Bool = lock.withLock {
            guard let drive = running[ticket]?.drive else { return false }
            let wasStuck = late[drive]?.isEmpty == false
            late[drive, default: []].insert(ticket)
            return !wasStuck
        }
        if first { announce() }
    }

    private func announce() {
        DispatchQueue.main.async { NotificationCenter.default.post(name: Self.changed, object: self) }
    }
}

private final class ResultBox<T>: @unchecked Sendable {
    var result: Result<T, Error>?
}
