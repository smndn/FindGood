import Foundation
import CryptoKit

/// What the server needs to know about identity that the core part of the vault is adding: a library's permanent id, its
/// org and former names (`LibraryInfo` gains them), its locations (`.findgood/locations.json`), and a clip's full-file
/// SHA-256 (`ClipRecord.sha256`).
///
/// INTEGRATION: once core lands, read `LibraryInfo.id/org/formerNames`, the core's `LocationRegistry` loader,
/// `ClipRecord.sha256` / `rev` / `locations` and `ContentHash` directly, and drop the fallbacks here (the derived
/// library and location ids, and the hash cache in the base's state folder). Every caller goes through this type, so
/// that is the only place to change.
final class VaultIdentityAdapter: @unchecked Sendable {
    struct Known: Codable, Equatable {
        var sha256: String
        var bytes: Int64
        var modified: Date?
    }

    private let hashesURL: URL
    private let lock = NSLock()
    private var hashes: [String: Known]

    init(stateFolder: URL) {
        hashesURL = stateFolder.appendingPathComponent("hashes.json")
        hashes = (try? Data(contentsOf: hashesURL)).flatMap { try? VaultJSON.decoder.decode([String: Known].self, from: $0) } ?? [:]
    }

    // MARK: Libraries

    /// The raw `library.json`, for the fields this build's `LibraryInfo` doesn't have yet.
    private func rawInfo(_ library: Library) -> [String: Any] {
        (try? Data(contentsOf: library.infoURL)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
    }

    /// `library.json`'s `id` when it has one, else one made from the folder's path (stable on this base, never written).
    func libraryId(_ library: Library) -> String {
        if let id = rawInfo(library)["id"] as? String, VaultID.isValid(id, prefix: "lib") { return id }
        return Self.derived("lib", from: "library:" + library.root.path)
    }

    func org(_ library: Library) -> OrgRef? {
        guard let org = rawInfo(library)["org"] as? [String: Any], let name = org["name"] as? String else { return nil }
        return OrgRef(id: org["id"] as? String, name: name)
    }

    func formerNames(_ library: Library) -> [String]? { rawInfo(library)["formerNames"] as? [String] }

    /// `.findgood/locations.json`, when there is one.
    func locations(_ library: Library) -> [VaultLocation]? {
        let url = library.workspace.appendingPathComponent("locations.json")
        return (try? Data(contentsOf: url)).flatMap { try? VaultJSON.decoder.decode(LocationRegistry.self, from: $0) }?.locations
    }

    /// The location the library's own folder is: the registry's volume whose root is this folder, else a stand-in.
    func hereLocation(_ library: Library) -> VaultLocation {
        if let match = locations(library)?.first(where: { $0.kind == .volume && $0.root.map { URL(fileURLWithPath: $0).standardizedFileURL.path } == library.root.path }) {
            return match
        }
        return VaultLocation(id: Self.derived("loc", from: "location:" + library.root.path), name: library.info()?.name ?? library.root.lastPathComponent,
                             kind: .volume, role: .master, root: library.root.path)
    }

    // MARK: Clips

    /// The clip's full-file SHA-256: the one known for these bytes (same size and date), else worked out from `file`
    /// when `compute` (and remembered), else nil.
    func sha256(clipId: String, file: URL?, compute: Bool) throws -> String? {
        let attributes = file.flatMap { try? FileManager.default.attributesOfItem(atPath: $0.path) }
        let bytes = (attributes?[.size] as? NSNumber)?.int64Value
        let modified = attributes?[.modificationDate] as? Date
        if let known = lock.withLock({ hashes[clipId] }) {
            if file == nil || attributes == nil { return known.sha256 }
            if known.bytes == bytes, known.modified == modified { return known.sha256 }
        }
        guard compute, let file, let bytes else { return nil }
        let (hash, _) = try VaultHash.file(file)
        remember(clipId: clipId, sha256: hash, bytes: bytes, modified: modified)
        return hash
    }

    func remember(clipId: String, sha256: String, bytes: Int64, modified: Date?) {
        lock.withLock {
            hashes[clipId] = Known(sha256: sha256, bytes: bytes, modified: modified)
            try? FileManager.default.createDirectory(at: hashesURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? VaultJSON.encoder.encode(hashes).write(to: hashesURL, options: .atomic)
        }
    }

    /// A permanent-looking id (`<prefix>_` + 26 base32 chars) made from `seed`: the same on every run.
    static func derived(_ prefix: String, from seed: String) -> String {
        prefix + "_" + VaultID.base32(Array(SHA256.hash(data: Data(seed.utf8)).prefix(16)))
    }
}

/// Full-file SHA-256, read 4 MB at a time.
/// INTEGRATION: core's `ContentHash` does the same; use it once merged.
public enum VaultHash {
    public static func file(_ url: URL, range: Range<Int64>? = nil) throws -> (hex: String, bytes: Int64) {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        var total: Int64 = 0
        if let range { try handle.seek(toOffset: UInt64(range.lowerBound)) }
        var left = range.map { $0.upperBound - $0.lowerBound }
        while true {
            let want = left.map { Int(min($0, 4 << 20)) } ?? (4 << 20)
            guard want > 0, let chunk = try handle.read(upToCount: want), !chunk.isEmpty else { break }
            hasher.update(data: chunk)
            total += Int64(chunk.count)
            left = left.map { $0 - Int64(chunk.count) }
        }
        return (HTTPConnection.hex(hasher.finalize()), total)
    }

    public static func data(_ data: Data) -> String { HTTPConnection.hex(SHA256.hash(data: data)) }

    /// A hex SHA-256: 64 of 0-9 a-f.
    public static func isHex(_ text: String) -> Bool {
        text.count == 64 && text.allSatisfy { $0.isHexDigit }
    }
}
