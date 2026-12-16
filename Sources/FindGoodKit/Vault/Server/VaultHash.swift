import Foundation

/// The home base's SHA-256 helpers: the vault's one hash, `ContentHash`.
public enum VaultHash {
    /// The whole file's SHA-256 and its size.
    public static func file(_ url: URL) throws -> (hex: String, bytes: Int64) {
        let read = try ContentHash.digest(of: url)
        return (read.sha256, read.bytes)
    }

    public static func data(_ data: Data) -> String { ContentHash.sha256(data) }

    /// A hex SHA-256: 64 of 0-9 a-f.
    public static func isHex(_ text: String) -> Bool {
        text.count == 64 && text.allSatisfy { $0.isHexDigit }
    }

    /// The SHA-256 of `length` bytes of `url` from `offset`, read 4 MB at a time.
    static func stretch(_ url: URL, offset: Int64, length: Int64) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        try handle.seek(toOffset: UInt64(offset))
        var hasher = ContentHash.Running()
        var left = length
        while left > 0 {
            guard let chunk = try handle.read(upToCount: Int(min(left, 4 << 20))), !chunk.isEmpty else {
                throw VaultError.notFound("\(url.lastPathComponent) got shorter while it was read.")
            }
            hasher.update(chunk)
            left -= Int64(chunk.count)
        }
        return hasher.hex
    }
}

/// The SHA-256 of the files and parts of files the base sends, for signing its answers (`VaultAnswerKey`): read off the
/// request threads, and kept (the last 256) while the file is as it was (same inode, size and date), so a sheet or a
/// part asked for again isn't read again.
final class VaultFileHashes: @unchecked Sendable {
    private let lock = NSLock()
    private var known: [String: String] = [:]
    private var order: [String] = []
    static let keep = 256

    func sha256(_ url: URL, offset: Int64, length: Int64) async throws -> String {
        var info = stat()
        guard stat(url.path, &info) == 0 else { throw VaultError.notFound("That file isn't there any more.") }
        let key = "\(url.path)\u{0}\(offset)\u{0}\(length)\u{0}\(info.st_ino)\u{0}\(info.st_size)\u{0}\(info.st_mtimespec.tv_sec).\(info.st_mtimespec.tv_nsec)"
        if let hit = lock.withLock({ known[key] }) { return hit }
        let hash = try await Task.detached(priority: .userInitiated) { try VaultHash.stretch(url, offset: offset, length: length) }.value
        lock.withLock {
            if known[key] == nil { order.append(key) }
            known[key] = hash
            while order.count > Self.keep { known.removeValue(forKey: order.removeFirst()) }
        }
        return hash
    }
}
