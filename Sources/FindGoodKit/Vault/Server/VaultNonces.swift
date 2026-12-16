import Foundation
import Darwin

/// The nonces of the signed requests the base took lately, kept on disk beside the tokens file
/// (`vault-tokens.json.nonces`), so a request captured on the way is refused when it's sent again after the base
/// restarts, and by the other server that shares the tokens (the app's base and `findgood serve`).
///
/// One line per request taken, `<ts> <token id> <nonce>`, appended under an exclusive `flock` on
/// `vault-tokens.json.nonces.lock`; each server reads only what was added since it last looked. Bounded two ways: a
/// request signed more than `VaultRequestSignature.nonceMemory` ago is forgotten (it's refused as off the clock anyway),
/// and past `limit` the oldest are forgotten and a line `floor <ts>` says so: a request signed at or before that time
/// can't be checked any more, so it's refused too. The file is written afresh (only what's still remembered) once it
/// holds much more than that. Lines are appended without a flush to disk each time: a power cut can lose the last few,
/// a quit or a crash of FindGood can't.
final class VaultNonceBook: @unchecked Sendable {
    enum Outcome: Equatable {
        /// Not seen: taken, and noted.
        case fresh
        /// Taken before.
        case seen
        /// Signed at or before the newest request forgotten to keep the book within its limit: can't be checked.
        case tooOld
    }

    let url: URL
    let limit: Int
    private let lock = NSLock()
    /// `"<token id> <nonce>"` → the `ts` it was signed with.
    private var seen: [String: Int64] = [:]
    private var floor = Int64.min
    /// The file as last read: which one (a file written afresh has a new inode) and how far.
    private var readInode: UInt64 = 0
    private var readOffset: UInt64 = 0
    private var linesInFile = 0

    init(url: URL, limit: Int = 50_000) {
        self.url = url
        self.limit = max(1, limit)
    }

    /// Notes a signed request's nonce unless it was taken before (by this server or another sharing the file).
    func take(tokenId: String, nonce: String, ts: Int64, now: Date = Date()) throws -> Outcome {
        try lock.withLock {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let lockFD = Darwin.open(url.path + ".lock", O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
            guard lockFD >= 0 else { throw Self.problem("couldn't open its lock") }
            defer { Darwin.close(lockFD) }
            while flock(lockFD, LOCK_EX) != 0 {
                guard errno == EINTR else { throw Self.problem("couldn't lock it") }
            }
            defer { flock(lockFD, LOCK_UN) }

            let fd = Darwin.open(url.path, O_RDWR | O_CREAT | O_APPEND | O_NOFOLLOW | O_CLOEXEC, 0o600)
            guard fd >= 0 else { throw Self.problem(String(cString: strerror(errno))) }
            defer { Darwin.close(fd) }
            var info = stat()
            guard fstat(fd, &info) == 0 else { throw Self.problem("couldn't read it") }
            let inode = UInt64(info.st_ino), size = UInt64(info.st_size)
            if inode != readInode || size < readOffset {
                // Written afresh (by this server or the other), or new: read it all again.
                seen = [:]; floor = .min; readOffset = 0; linesInFile = 0; readInode = inode
            }
            if size > readOffset { try readLines(fd: fd, from: readOffset, to: size) }

            let cutoff = Int64(now.timeIntervalSince1970.rounded(.down)) - Int64(VaultRequestSignature.nonceMemory)
            seen = seen.filter { $0.value >= cutoff }
            let key = "\(tokenId) \(nonce)"
            if ts <= floor { return .tooOld }
            if seen[key] != nil { return .seen }

            let line = Data("\(ts) \(tokenId) \(nonce)\n".utf8)
            try line.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
                var done = 0
                while done < bytes.count {
                    let wrote = Darwin.write(fd, bytes.baseAddress! + done, bytes.count - done)
                    if wrote < 0 {
                        if errno == EINTR { continue }
                        throw Self.problem(String(cString: strerror(errno)))
                    }
                    done += wrote
                }
            }
            readOffset = size + UInt64(line.count)
            linesInFile += 1
            seen[key] = ts

            var forgot = false
            if seen.count > limit {
                // Forget the oldest down to nine tenths of the limit; anything signed at or before them can't be
                // checked from now on.
                let keep = max(1, limit * 9 / 10)
                let sorted = seen.sorted { $0.value < $1.value }
                for (old, at) in sorted.prefix(sorted.count - keep) {
                    seen.removeValue(forKey: old)
                    floor = max(floor, at)
                }
                forgot = true
            }
            if forgot || linesInFile > 2 * max(seen.count, 512) { try rewrite() }
            return .fresh
        }
    }

    /// Reads whole lines between two offsets into `seen` and `floor`.
    private func readLines(fd: Int32, from start: UInt64, to end: UInt64) throws {
        var data = Data(count: Int(end - start))
        let count = data.withUnsafeMutableBytes { buffer in pread(fd, buffer.baseAddress, Int(end - start), off_t(start)) }
        guard count >= 0 else { throw Self.problem("couldn't read it") }
        data = data.prefix(count)
        // Only whole lines (every line is written whole, under the lock).
        guard let last = data.lastIndex(of: UInt8(ascii: "\n")) else { return }
        let whole = data[data.startIndex...last]
        for line in whole.split(separator: UInt8(ascii: "\n")) {
            let parts = line.split(separator: UInt8(ascii: " "), maxSplits: 2).map { String(decoding: $0, as: UTF8.self) }
            linesInFile += 1
            if parts.count == 2, parts[0] == "floor", let at = Int64(parts[1]) {
                floor = max(floor, at)
            } else if parts.count == 3, let at = Int64(parts[0]) {
                let key = "\(parts[1]) \(parts[2])"
                seen[key] = max(seen[key] ?? .min, at)
            }
        }
        readOffset = start + UInt64(whole.count)
    }

    /// Writes the file afresh with only what's remembered (and the floor), private to this user, renamed over the old.
    private func rewrite() throws {
        var text = floor == .min ? "" : "floor \(floor)\n"
        for (key, at) in seen.sorted(by: { $0.value < $1.value }) { text += "\(at) \(key)\n" }
        try VaultTokens.writePrivately(Data(text.utf8), to: url)
        var info = stat()
        guard stat(url.path, &info) == 0 else { throw Self.problem("couldn't read it back") }
        readInode = UInt64(info.st_ino)
        readOffset = UInt64(info.st_size)
        linesInFile = seen.count + (floor == .min ? 0 : 1)
    }

    /// How many requests are remembered now, and how many lines the file holds (tests).
    var counts: (remembered: Int, lines: Int) { lock.withLock { (seen.count, linesInFile) } }

    static func problem(_ why: String) -> VaultError {
        .unavailable("The home base couldn't keep track of the requests it takes (\(why)), so it refused this one. Try again.")
    }
}
