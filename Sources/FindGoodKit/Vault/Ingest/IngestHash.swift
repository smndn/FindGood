import Foundation
import CryptoKit
import Darwin

/// SHA-256 for ingest: whole files read in pieces (never the whole file in memory), and single chunks.
///
/// Stand-in until Core's `ContentHash.sha256(of:)` lands; the integrator can point `file(_:)` at it. Hex is lowercase.
public enum IngestHash {
    /// Read size for whole-file hashing.
    static let block = 8 << 20

    public static func hex<D: Digest>(_ digest: D) -> String { digest.map { String(format: "%02x", $0) }.joined() }

    public static func sha256(_ data: Data) -> String { hex(SHA256.hash(data: data)) }

    /// The whole file's SHA-256. `progress` gets the bytes read so far after each piece. Stops with
    /// `CancellationError` when the task is cancelled (Pause is instant even while a big file is being hashed).
    public static func file(_ url: URL, progress: (@Sendable (Int64) async -> Void)? = nil) async throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        var done: Int64 = 0
        while true {
            try Task.checkCancellation()
            guard let piece = try handle.read(upToCount: block), !piece.isEmpty else { break }
            hasher.update(data: piece)
            done += Int64(piece.count)
            await progress?(done)
        }
        return hex(hasher.finalize())
    }

    /// The whole file read back from the disk, not the cache (`F_NOCACHE`), with the SHA-256 of the whole and of
    /// every `chunkSize` piece, so a bad piece can be named and sent again.
    static func readBack(_ url: URL, chunkSize: Int) throws -> (whole: String, chunks: [String]) {
        let fd = open(url.path, O_RDONLY)
        guard fd >= 0 else { throw FindGoodError.unreadable(url.path) }
        defer { close(fd) }
        _ = fcntl(fd, F_NOCACHE, 1)
        var whole = SHA256()
        var chunks: [String] = []
        var buffer = [UInt8](repeating: 0, count: min(chunkSize, block))
        var piece = SHA256(), inPiece = 0
        while true {
            let want = min(buffer.count, chunkSize - inPiece)
            let got = buffer.withUnsafeMutableBytes { read(fd, $0.baseAddress, want) }
            guard got >= 0 else { throw FindGoodError.unreadable(url.path) }
            if got == 0 { break }
            buffer.withUnsafeBytes { raw in
                let bytes = UnsafeRawBufferPointer(rebasing: raw[0..<got])
                whole.update(bufferPointer: bytes); piece.update(bufferPointer: bytes)
            }
            inPiece += got
            if inPiece == chunkSize { chunks.append(hex(piece.finalize())); piece = SHA256(); inPiece = 0 }
        }
        if inPiece > 0 || chunks.isEmpty { chunks.append(hex(piece.finalize())) }
        return (hex(whole.finalize()), chunks)
    }
}
