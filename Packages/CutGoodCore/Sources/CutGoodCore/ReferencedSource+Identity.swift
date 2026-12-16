import Foundation
import CryptoKit

// Identity of a camera file referenced in place (CUTTING_ROOM_PLAN.md §2.3, §3.4).
// Whole-file hashing is what `VideoService.verify` does and it is wrong for a card
// of 4K, so a clip is known by its size plus a head-and-tail fingerprint: 2 MiB read
// per clip, whatever its length.

extension ReferencedSource {
    /// Bytes hashed from each end of the file.
    public static let fingerprintWindow = 1 << 20

    /// The app is not sandboxed (no entitlements, `CODE_SIGNING_ALLOWED=NO`), so bookmarks
    /// are plain. Sandboxing later flips this flag and adds the entitlements; nothing else.
    public static let requiresSecurityScope = false

    /// `sha256(byteSize as 8-byte big-endian ‖ first 1 MiB ‖ last 1 MiB)`, 64 lowercase hex.
    /// Files of 2 MiB or less are hashed whole, once, after the size prefix (the two windows
    /// would overlap). The limit, by design: a change confined to the middle of a larger file
    /// is not seen. Cameras never rewrite the middle of a clip in place, and a re-encode or a
    /// different take changes the size, the header or the tail. `byteSize` must be the file's
    /// size now; a file that is a different size was changed and is refused.
    public static func fingerprint(of url: URL, byteSize: Int64) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let actual = try handle.seekToEnd()
        try Contract.require(byteSize > 0 && actual == UInt64(byteSize), "The file is a different size than recorded; it has been changed.")
        var hash = SHA256()
        var prefix = UInt64(byteSize).bigEndian
        withUnsafeBytes(of: &prefix) { hash.update(bufferPointer: $0) }
        let window = UInt64(fingerprintWindow)
        func read(at offset: UInt64, count: Int) throws {
            try handle.seek(toOffset: offset)
            let data = try handle.read(upToCount: count) ?? Data()
            try Contract.require(data.count == count, "The file could not be read in full.")
            hash.update(data: data)
        }
        if actual <= 2 * window { try read(at: 0, count: Int(actual)) }
        else { try read(at: 0, count: Int(window)); try read(at: actual - window, count: Int(window)) }
        return hash.finalize().hex
    }

    /// The fingerprint of a file at its current size.
    public static func fingerprint(of url: URL) throws -> String {
        let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        return try fingerprint(of: url, byteSize: Int64(size))
    }

    /// A bookmark for a shoot root. Only the root gets one (§3.4): clips resolve by
    /// relative path under it, so 2,000 per-clip blobs would buy nothing.
    public static func makeBookmark(url: URL) throws -> Data {
        #if os(macOS)
        let options: URL.BookmarkCreationOptions = requiresSecurityScope ? [.withSecurityScope] : []
        #else
        let options: URL.BookmarkCreationOptions = []
        #endif
        return try url.bookmarkData(options: options, includingResourceValuesForKeys: [.volumeUUIDStringKey, .fileSizeKey], relativeTo: nil)
    }

    /// Resolve a bookmark without UI or mounting. `stale` means it still found the item but
    /// should be recreated (the folder moved); nil when the item is gone or its drive absent.
    public static func resolveBookmark(_ data: Data) -> (url: URL, stale: Bool)? {
        var stale = false
        #if os(macOS)
        let options: URL.BookmarkResolutionOptions = requiresSecurityScope ? [.withoutUI, .withoutMounting, .withSecurityScope] : [.withoutUI, .withoutMounting]
        #else
        let options: URL.BookmarkResolutionOptions = [.withoutUI, .withoutMounting]
        #endif
        guard let url = try? URL(resolvingBookmarkData: data, options: options, relativeTo: nil, bookmarkDataIsStale: &stale) else { return nil }
        return (url, stale)
    }

    /// The volume holding `url`: its UUID (stable across mounts and renames) and display name.
    /// Both are nil where the file system does not report them (network shares, Linux).
    public static func volumeIdentity(of url: URL) -> (uuid: String?, name: String?) {
        let values = try? url.resourceValues(forKeys: [.volumeUUIDStringKey, .volumeNameKey])
        return (values?.volumeUUIDString, values?.volumeName)
    }
}
