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
}
