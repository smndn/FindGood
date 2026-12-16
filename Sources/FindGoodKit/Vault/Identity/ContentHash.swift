import Foundation
import CryptoKit
import Darwin

/// The full-file SHA-256 that proves a copy is the clip (docs/VAULT.md, safety rule 2). A clip's `fg1-` id only
/// samples its bytes; this reads every one.
public enum ContentHash {
    /// Bytes read at a time.
    public static let readSize = 8 << 20

    /// The file's SHA-256, lowercase hex. Reads it start to end, 8 MB at a time, past the Mac's file cache (`F_NOCACHE`),
    /// so hashing a drive full of footage doesn't push everything else out of memory. Blocks the calling thread for as
    /// long as the read takes (minutes for a long clip on a spinning drive): call it off the main thread, or use the
    /// `async` one. `progress` hears bytes done and the file's size after every read. Throws `CancellationError` when the
    /// task it runs in is cancelled or `stop` says so.
    public static func sha256(of url: URL, progress: ((_ done: Int64, _ total: Int64) -> Void)? = nil,
                              stop: (() -> Bool)? = nil) throws -> String {
        try digest(of: url, progress: progress, stop: stop).sha256
    }

    /// The same on a thread of its own: cancelling the task stops the read.
    public static func sha256(of url: URL, progress: (@Sendable (_ done: Int64, _ total: Int64) -> Void)? = nil) async throws -> String {
        let stopped = Flag()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<String, Error>) in
                DispatchQueue.global(qos: .utility).async {
                    continuation.resume(with: Result { try digest(of: url, progress: progress, stop: { stopped.isSet }).sha256 })
                }
            }
        } onCancel: { stopped.set() }
    }

    /// The hash and how many bytes were read.
    public static func digest(of url: URL, progress: ((_ done: Int64, _ total: Int64) -> Void)? = nil,
                              stop: (() -> Bool)? = nil) throws -> (sha256: String, bytes: Int64) {
        let fd = Darwin.open(url.path, O_RDONLY | O_CLOEXEC)
        guard fd >= 0 else { throw FindGoodError.unreadable(url.path) }
        defer { Darwin.close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG else {
            throw FindGoodError.invalid("\(url.path) isn't a file FindGood can read.")
        }
        _ = fcntl(fd, F_NOCACHE, 1)
        let total = Int64(info.st_size)
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: readSize, alignment: Int(getpagesize()))
        defer { buffer.deallocate() }
        var hasher = SHA256()
        var done: Int64 = 0
        while true {
            if Task.isCancelled || stop?() == true { throw CancellationError() }
            let count = Darwin.read(fd, buffer, readSize)
            if count < 0 {
                if errno == EINTR { continue }
                throw FindGoodError.invalid("Reading \(url.path) failed: \(String(cString: strerror(errno))).")
            }
            if count == 0 { break }
            hasher.update(bufferPointer: UnsafeRawBufferPointer(start: buffer, count: count))
            done += Int64(count)
            progress?(done, total)
        }
        return (hex(hasher.finalize()), done)
    }

    static func hex<D: Sequence>(_ digest: D) -> String where D.Element == UInt8 {
        digest.map { String(format: "%02x", $0) }.joined()
    }

    private final class Flag: @unchecked Sendable {
        private let lock = NSLock()
        private var value = false
        var isSet: Bool { lock.withLock { value } }
        func set() { lock.withLock { value = true } }
    }
}
