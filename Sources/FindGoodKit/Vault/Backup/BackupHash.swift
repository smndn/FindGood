import Foundation
import CryptoKit
import CutGoodCore

/// Streaming full-file SHA-256 helper for Google Drive backup verification.
/// Reads in 1 MB chunks so multi-gigabyte 360 and cinema clips never spike memory.
public enum BackupHash {
    public static let chunkSize = 1 << 20

    /// Full-file lowercase hex SHA-256, read synchronously in streaming chunks.
    public static func sha256(of url: URL, shouldCancel: () -> Bool = { false }) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            if shouldCancel() { throw CancellationError() }
            let done: Bool = try autoreleasepool {
                guard let chunk = try handle.read(upToCount: chunkSize), !chunk.isEmpty else {
                    return true
                }
                hasher.update(data: chunk)
                return false
            }
            if done { break }
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Full-file lowercase hex SHA-256 off the Swift cooperative thread pool.
    public static func sha256Async(of url: URL) async throws -> String {
        try await BlockingWork.run { cancellation in
            try sha256(of: url, shouldCancel: { cancellation.isCancelled })
        }
    }
}
