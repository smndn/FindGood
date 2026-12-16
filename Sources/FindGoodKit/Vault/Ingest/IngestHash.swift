import Foundation
import CryptoKit

/// SHA-256 for ingest: whole files read in pieces (never the whole file in memory), and single chunks. A thin wrapper
/// over the vault's one hash, `ContentHash`. Hex is lowercase.
public enum IngestHash {
    public static func hex<D: Digest>(_ digest: D) -> String { ContentHash.hex(digest) }

    public static func sha256(_ data: Data) -> String { ContentHash.sha256(data) }

    /// The whole file's SHA-256. `progress` gets the bytes read so far after each piece. Stops with
    /// `CancellationError` when the task is cancelled (Pause is instant even while a big file is being hashed).
    public static func file(_ url: URL, progress: (@Sendable (Int64) async -> Void)? = nil) async throws -> String {
        let reader = try ContentHash.FileReader(url)
        while true {
            try Task.checkCancellation()
            guard try reader.next() else { break }
            await progress?(reader.done)
        }
        return reader.finish()
    }

    /// The whole file read back from the disk, not the cache (`F_NOCACHE`), with the SHA-256 of the whole and of
    /// every `chunkSize` piece, so a bad piece can be named and sent again.
    static func readBack(_ url: URL, chunkSize: Int) throws -> (whole: String, chunks: [String]) {
        let read = try ContentHash.digest(of: url, pieceSize: chunkSize)
        return (read.sha256, read.pieces)
    }
}
