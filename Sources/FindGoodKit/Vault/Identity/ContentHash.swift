import Foundation
import CryptoKit
import Darwin

/// The full-file SHA-256 that proves a copy is the clip (docs/VAULT.md, safety rule 2). A clip's `fg1-` id only
/// samples its bytes; this reads every one.
///
/// The vault's one SHA-256: ingest (`IngestHash`), the Drive backup (`BackupHash`), mirrors (`MirrorHash`) and the home
/// base (`VaultHash`, request bodies, tokens) all hash through here.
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
        try digest(of: try FileReader(url), progress: progress, stop: stop)
    }

    /// The same, from a reader already open (a file its caller opened and checked: `FileReader(descriptor:url:)`).
    public static func digest(of reader: FileReader, progress: ((_ done: Int64, _ total: Int64) -> Void)? = nil,
                              stop: (() -> Bool)? = nil) throws -> (sha256: String, bytes: Int64) {
        while try reader.next() {
            if Task.isCancelled || stop?() == true { throw CancellationError() }
            progress?(reader.done, reader.total)
        }
        return (reader.finish(), reader.done)
    }

    /// The whole file's SHA-256 and each `pieceSize` piece's, in one read from the disk: an upload's chunks are checked
    /// against what the sender said each one was.
    public static func digest(of url: URL, pieceSize: Int, stop: (() -> Bool)? = nil) throws -> (sha256: String, bytes: Int64, pieces: [String]) {
        let reader = try FileReader(url, pieceSize: pieceSize)
        while try reader.next() {
            if Task.isCancelled || stop?() == true { throw CancellationError() }
        }
        let whole = reader.finish()
        return (whole, reader.done, reader.pieces)
    }

    /// Bytes in memory (a chunk, a token).
    public static func sha256(_ data: Data) -> String { hex(SHA256.hash(data: data)) }

    /// Lowercase hex.
    public static func hex<D: Sequence>(_ digest: D) -> String where D.Element == UInt8 {
        digest.map { String(format: "%02x", $0) }.joined()
    }

    /// A SHA-256 of bytes as they go by (a request body as it arrives, a copy as it is written).
    public struct Running: Sendable {
        private var hasher = SHA256()
        public init() {}
        public mutating func update(_ data: Data) { hasher.update(data: data) }
        public mutating func update(_ bytes: UnsafeRawBufferPointer) { hasher.update(bufferPointer: bytes) }
        /// The hash so far, lowercase hex (the running hash itself isn't changed).
        public var hex: String { ContentHash.hex(hasher.finalize()) }
    }

    /// Reads one file start to end, past the file cache, a block at a time, hashing as it goes. For callers that must do
    /// something between blocks (check for Pause, report progress, `await`).
    public final class FileReader {
        public let url: URL
        /// The file's size when it was opened.
        public let total: Int64
        public private(set) var done: Int64 = 0
        /// With a piece size: each piece's hash so far (the last one only after `finish`).
        public private(set) var pieces: [String] = []
        private let fd: Int32
        private let pieceSize: Int?
        private var hasher = SHA256()
        private var piece = SHA256()
        private var inPiece = 0
        private var finished: String?
        private let buffer: UnsafeMutableRawPointer

        /// Opens the file for reading only. Throws for one that can't be opened or isn't a plain file.
        public convenience init(_ url: URL, pieceSize: Int? = nil) throws {
            let fd = Darwin.open(url.path, O_RDONLY | O_CLOEXEC)
            guard fd >= 0 else { throw FindGoodError.unreadable(url.path) }
            try self.init(descriptor: fd, url: url, pieceSize: pieceSize)
        }

        /// Reads a file its caller already opened (and checked: `LocationVerifier` reads the very file it looked at).
        /// Takes `fd` over: it is closed when the reader goes, or now when it isn't a plain file (thrown).
        public init(descriptor fd: Int32, url: URL, pieceSize: Int? = nil) throws {
            self.url = url
            self.pieceSize = pieceSize.map { max(1, $0) }
            var info = stat()
            guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG else {
                Darwin.close(fd)
                throw FindGoodError.invalid("\(url.path) isn't a file FindGood can read.")
            }
            _ = fcntl(fd, F_NOCACHE, 1)
            self.fd = fd
            total = Int64(info.st_size)
            buffer = UnsafeMutableRawPointer.allocate(byteCount: ContentHash.readSize, alignment: Int(getpagesize()))
        }

        deinit {
            Darwin.close(fd)
            buffer.deallocate()
        }

        /// Reads the next block. False at the end of the file.
        public func next() throws -> Bool {
            var want = ContentHash.readSize
            if let pieceSize { want = min(want, pieceSize - inPiece) }
            while true {
                let count = Darwin.read(fd, buffer, want)
                if count < 0 {
                    if errno == EINTR { continue }
                    throw FindGoodError.invalid("Reading \(url.path) failed: \(String(cString: strerror(errno))).")
                }
                if count == 0 { return false }
                let bytes = UnsafeRawBufferPointer(start: buffer, count: count)
                hasher.update(bufferPointer: bytes)
                done += Int64(count)
                if let pieceSize {
                    piece.update(bufferPointer: bytes)
                    inPiece += count
                    if inPiece == pieceSize {
                        pieces.append(ContentHash.hex(piece.finalize()))
                        piece = SHA256()
                        inPiece = 0
                    }
                }
                return true
            }
        }

        /// The whole file's hash, once every block is read.
        public func finish() -> String {
            if let finished { return finished }
            if pieceSize != nil, inPiece > 0 || pieces.isEmpty { pieces.append(ContentHash.hex(piece.finalize())) }
            let hash = ContentHash.hex(hasher.finalize())
            finished = hash
            return hash
        }
    }

    private final class Flag: @unchecked Sendable {
        private let lock = NSLock()
        private var value = false
        var isSet: Bool { lock.withLock { value } }
        func set() { lock.withLock { value = true } }
    }
}
