import Foundation

/// Checks a clip's copy at a drive location by reading all of it (`ContentHash`) and says what the record should now
/// hold for that location. Only reads: it never writes, moves or opens media for writing, and it doesn't save the
/// record (the caller does, with `Library.save`, which keeps `locations` out of the sidecar).
///
/// A copy counts (`ClipLocation.verified`) only when its bytes hash to the record's `sha256`. A record with no hash yet
/// takes its hash from the master's copy (the RAID) the first time, once the file there is the right size and has the
/// clip's `fg1-` fingerprint; any other copy is hashed and noted, but can't count until the master's hash is known.
public enum LocationVerifier {
    public struct Outcome: Equatable, Sendable {
        public enum Result: String, Sendable {
            /// The bytes match the record's hash: the copy counts.
            case matched
            /// The master's copy, read for the first time: its hash is now the record's, and it counts.
            case firstHash
            /// Hashed, but the record has no hash to compare with yet (only the master's copy can give one).
            case unconfirmed
            /// The bytes there are not this clip (another hash, another size, or another fingerprint).
            case mismatched
            /// No file there. The record is left as it was.
            case missing
        }
        public var result: Result
        /// This location's entry as it should now be (unchanged for `missing`).
        public var entry: ClipLocation
        /// The record with that entry (and with its `sha256` for `firstHash`).
        public var record: ClipRecord
        /// In plain words, for a log or the app.
        public var words: String
    }

    /// Reads the copy of `record` at `location` (a drive; `root` is where it is mounted now, from
    /// `LocationRegistry.attached`, else its saved root). Throws for a location that isn't a drive, a path that would
    /// lead outside it, a file that can't be read, and `CancellationError` when stopped.
    public static func verify(_ record: ClipRecord, at location: VaultLocation, root: URL? = nil, now: Date = Date(),
                              progress: ((_ done: Int64, _ total: Int64) -> Void)? = nil, stop: (() -> Bool)? = nil) throws -> Outcome {
        let url = try location.url(for: record, root: root)
        var entry = record.location(at: location.id) ?? ClipLocation(at: location.id, role: .original)
        var updated = record
        let name = record.source.filename

        var info = stat()
        guard lstat(url.path, &info) == 0 else {
            return Outcome(result: .missing, entry: entry, record: record, words: "\(name) isn't on \(location.name).")
        }
        let bytes = Int64(info.st_size)
        func mismatch(_ words: String, sha256: String?) -> Outcome {
            entry.sha256 = sha256; entry.bytes = bytes; entry.verified = nil
            updated.setLocation(entry)
            return Outcome(result: .mismatched, entry: entry, record: updated, words: words)
        }
        // A link (or anything but a plain file) is not a copy: counting one could let the file it points at be evicted.
        guard info.st_mode & S_IFMT == S_IFREG else {
            return mismatch("\(name) on \(location.name) is a link or a folder, not a copy.", sha256: nil)
        }
        // A size that differs can't be the same bytes: no need to read them.
        if record.source.byteSize > 0, bytes != record.source.byteSize {
            return mismatch("\(name) on \(location.name) is \(bytes) bytes, not \(record.source.byteSize): it isn't this clip.", sha256: nil)
        }
        let firstFromMaster = record.sha256 == nil && location.role == .master
        if firstFromMaster, record.id.hasPrefix("fg1-"), try Fingerprint.id(of: url, byteSize: bytes) != record.id {
            return mismatch("\(name) on \(location.name) isn't this clip (another fingerprint).", sha256: nil)
        }
        let hashed = try ContentHash.digest(of: url, progress: progress, stop: stop)
        guard hashed.bytes == bytes else {
            throw FindGoodError.invalid("\(name) on \(location.name) changed while it was read. Try again.")
        }
        entry.sha256 = hashed.sha256
        entry.bytes = bytes
        if let known = record.sha256 {
            guard known == hashed.sha256 else { return mismatch("\(name) on \(location.name) doesn't match the original.", sha256: hashed.sha256) }
            entry.verified = now
            updated.setLocation(entry)
            return Outcome(result: .matched, entry: entry, record: updated, words: "\(name) on \(location.name) matches.")
        }
        if firstFromMaster {
            entry.verified = now
            updated.sha256 = hashed.sha256
            updated.setLocation(entry)
            return Outcome(result: .firstHash, entry: entry, record: updated, words: "\(name) on \(location.name) read in full: its hash is now the clip's.")
        }
        entry.verified = nil
        updated.setLocation(entry)
        return Outcome(result: .unconfirmed, entry: entry, record: updated,
                       words: "\(name) on \(location.name) was read, but the original hasn't been, so this copy doesn't count yet.")
    }
}
