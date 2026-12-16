import Foundation
import Darwin

/// Counted ownership of a library across this app's lanes and other processes. The kernel
/// releases ownership on process exit, including crashes; metadata only describes its owner.
public enum RunLock {
    public struct Holder: Codable, Sendable {
        public var pid: Int32
        public var what: String
        public var since: Date
        /// Older clients only used the metadata file. Preserve their live locks during migration.
        public var lockVersion: Int? = nil
    }

    static func url(_ library: Library) -> URL { library.workspace.appendingPathComponent("run.lock") }
    // Never unlink this file: replacing its inode would let another process lock a different file.
    static func ownershipURL(_ library: Library) -> URL { library.workspace.appendingPathComponent("run.ownership.lock") }
    private static func key(_ library: Library) -> String { ownershipURL(library).resolvingSymlinksInPath().path }
    private static func metadata(_ library: Library) -> Holder? {
        (try? Data(contentsOf: url(library))).flatMap { try? FileIO.decoder.decode(Holder.self, from: $0) }
    }
    private static func alive(_ pid: Int32) -> Bool { pid > 0 && (kill(pid, 0) == 0 || errno == EPERM) }

    public static func holder(_ library: Library) -> Holder? {
        guard let holder = metadata(library), alive(holder.pid) else { return nil }
        if holder.lockVersion != nil {
            let fd = Darwin.open(ownershipURL(library).path, O_RDWR | O_CLOEXEC)
            guard fd >= 0 else { return nil }
            defer { Darwin.close(fd) }
            if flock(fd, LOCK_EX | LOCK_NB) == 0 {
                flock(fd, LOCK_UN)
                return nil // stale metadata, even if the operating system reused its pid
            }
        }
        return holder
    }

    public static func heldElsewhere(_ library: Library) -> Holder? {
        holder(library).flatMap { $0.pid == getpid() ? nil : $0 }
    }
    public static func holds(_ library: Library) -> Int { state.count(key(library)) }

    public static func take(_ library: Library, what: String) throws {
        // Ownership needs only the workspace. Creating a catalog here would make an empty
        // unlabelled folder look like a legacy B-roll library before label(.overlay).
        try FileManager.default.createDirectory(at: library.workspace, withIntermediateDirectories: true)
        try state.take(library, what: what)
    }
    public static func release(_ library: Library) { state.release(library) }

    private static func occupied(_ library: Library) -> Error {
        if let other = holder(library) {
            return FindGoodError.invalid("Another run is already working on this library (\(other.what), since \(other.since.formatted(date: .omitted, time: .shortened))). Wait for it to finish.")
        }
        return FindGoodError.invalid("Another run is already working on this library. Wait for it to finish.")
    }

    private static let state = Ownership()
    private final class Ownership: @unchecked Sendable {
        struct Entry { var fd: Int32; var count: Int }
        private let lock = NSLock()
        private var entries: [String: Entry] = [:]
        func count(_ path: String) -> Int { lock.lock(); defer { lock.unlock() }; return entries[path]?.count ?? 0 }
        func take(_ library: Library, what: String) throws {
            lock.lock(); defer { lock.unlock() }
            let path = key(library)
            if var entry = entries[path] { entry.count += 1; entries[path] = entry; return }
            let fd = Darwin.open(ownershipURL(library).path, O_RDWR | O_CREAT | O_CLOEXEC, mode_t(0o600))
            guard fd >= 0 else { throw FindGoodError.invalid("Could not open the library run lock: \(String(cString: strerror(errno))).") }
            var acquired = false
            defer { if !acquired { flock(fd, LOCK_UN); Darwin.close(fd) } }
            guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { throw occupied(library) }
            // An older FindGood process has no kernel lock, but its live metadata still counts.
            if let old = metadata(library), old.lockVersion == nil, old.pid != getpid(), alive(old.pid) { throw occupied(library) }
            var owner = Holder(pid: getpid(), what: what, since: Date())
            owner.lockVersion = 1
            try FileIO.writeAtomically(try FileIO.encoder.encode(owner), to: url(library))
            entries[path] = Entry(fd: fd, count: 1)
            acquired = true
        }
        func release(_ library: Library) {
            lock.lock(); defer { lock.unlock() }
            let path = key(library)
            guard var entry = entries[path] else { return }
            entry.count -= 1
            if entry.count > 0 { entries[path] = entry; return }
            // Remove metadata before relinquishing ownership, so a new owner's metadata survives.
            if metadata(library)?.pid == getpid() { try? FileManager.default.removeItem(at: url(library)) }
            entries[path] = nil
            flock(entry.fd, LOCK_UN)
            Darwin.close(entry.fd)
        }
    }
}
