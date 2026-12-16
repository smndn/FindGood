import Foundation
import Darwin

/// The base's own check of clips' bytes, for `resolve` with a hash the record doesn't have yet (docs/API.md): a reader's
/// call never reads an original on the request path, and never writes the catalogue. It asks here, and is told to ask
/// again; the base reads the file in the background and writes what it learns itself (`VaultService.checkBytes`).
///
/// One file at a time, on a queue of its own (never one of Swift's shared threads), with a pause between files, and at
/// most `maxWaiting` clips waiting: a burst of resolves can't take the base's threads or its disk.
final class VaultVerifier: @unchecked Sendable {
    /// What a background check found for the file it read, kept while the file stays as it was (size and date).
    struct Known: Equatable {
        var sha256: String
        var path: String
        var bytes: Int64
        var modified: timespec
        static func == (a: Known, b: Known) -> Bool {
            a.sha256 == b.sha256 && a.path == b.path && a.bytes == b.bytes && a.modified.tv_sec == b.modified.tv_sec && a.modified.tv_nsec == b.modified.tv_nsec
        }
    }

    let maxWaiting: Int
    let pause: TimeInterval
    /// Reads and notes one clip (set by the service once it exists). Returns the hash of the file it read, and the file.
    var work: (@Sendable (String) -> (sha256: String, file: URL)?)?
    private let queue = DispatchQueue(label: "org.cutgood.findgood.vault-verify", qos: .utility)
    private let lock = NSLock()
    private var waiting: Set<String> = []
    private var known: [String: Known] = [:]

    init(maxWaiting: Int = 64, pause: TimeInterval = 0.5) {
        self.maxWaiting = maxWaiting
        self.pause = pause
    }

    /// Asks for clip `id` to be checked. False when too many are waiting already (ask again later).
    @discardableResult
    func ask(_ id: String) -> Bool {
        enum Asked { case already, queued, full }
        let asked: Asked = lock.withLock {
            if waiting.contains(id) { return .already }
            guard waiting.count < maxWaiting else { return .full }
            waiting.insert(id)
            return .queued
        }
        switch asked {
        case .already: return true
        case .full: return false
        case .queued: break
        }
        queue.async { [self] in
            defer {
                lock.withLock { _ = waiting.remove(id) }
                if pause > 0 { Thread.sleep(forTimeInterval: pause) }
            }
            guard let found = work?(id), let stamp = Self.stamp(found.file) else { return }
            lock.withLock { known[id] = Known(sha256: found.sha256, path: found.file.path, bytes: stamp.bytes, modified: stamp.modified) }
        }
        return true
    }

    /// The hash a background check found for `file`, when it is still the size and date it had then.
    func known(_ id: String, file: URL) -> String? {
        guard let found = lock.withLock({ known[id] }), found.path == file.path, let now = Self.stamp(file),
              now.bytes == found.bytes, now.modified.tv_sec == found.modified.tv_sec, now.modified.tv_nsec == found.modified.tv_nsec else { return nil }
        return found.sha256
    }

    /// Waits for every check asked for so far (tests).
    func waitUntilIdle() {
        while true {
            queue.sync {}
            if lock.withLock({ waiting.isEmpty }) { return }
        }
    }

    static func stamp(_ file: URL) -> (bytes: Int64, modified: timespec)? {
        var info = stat()
        guard stat(file.path, &info) == 0 else { return nil }
        return (Int64(info.st_size), info.st_mtimespec)
    }
}
