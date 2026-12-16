import Foundation
import CutGoodCore

/// Full-file SHA-256 for Google Drive backup verification: the vault's one hash, `ContentHash`, which reads past the
/// file cache a block at a time, so multi-gigabyte 360 and cinema clips never spike memory.
public enum BackupHash {
    /// Full-file lowercase hex SHA-256, read synchronously.
    public static func sha256(of url: URL, shouldCancel: () -> Bool = { false }) throws -> String {
        try withoutActuallyEscaping(shouldCancel) { stop in
            try ContentHash.sha256(of: url, stop: stop)
        }
    }

    /// Full-file lowercase hex SHA-256 off the Swift cooperative thread pool.
    public static func sha256Async(of url: URL) async throws -> String {
        try await BlockingWork.run { cancellation in
            try sha256(of: url, shouldCancel: { cancellation.isCancelled })
        }
    }
}
