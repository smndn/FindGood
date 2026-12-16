import Foundation
import Darwin

/// Checks a clip's copy at a drive location by reading all of it (`ContentHash`) and says what the record should now
/// hold for that location. Only reads: it never writes, moves or opens media for writing, and it doesn't save the
/// record (the caller does, with `Library.save`, which keeps `locations` out of the sidecar).
///
/// A copy counts (`ClipLocation.verified`) only when its bytes hash to the record's `sha256`. A record with no hash yet
/// takes its hash from the master's copy (the RAID) the first time, once the file there is the right size and has the
/// clip's `fg1-` fingerprint; any other copy is hashed and noted, but can't count until the master's hash is known.
///
/// A copy is a file of its own, inside its location: one reached through a link that leads out of the location's folder
/// isn't there, and one that is another location's file (a hard link, a folder linked into the RAID, the same drive
/// mounted twice: the same device and inode) is not a second copy.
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
            /// The file there is another location's own file, reached another way (a link, a hard link, the same folder
            /// mounted twice): not a second copy, so it doesn't count.
            case sameFile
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
    /// `LocationRegistry.attached`, else its saved root). `alongside`: the library's other attached drive locations
    /// (`LocationRegistry.attached`), so one file reached two ways is counted once. A copy that is the master's file, or
    /// another location's counted copy, is `sameFile`; the master's copy always counts, and other locations' entries that
    /// turn out to be its file lose their `verified`. Without `alongside`, the clip's own original (`source`) is still
    /// compared once another copy counts. A copy reached through a link that leads out of the location (at its end or
    /// on the way) is `mismatched`, so an earlier verification goes. Throws for a location that isn't a drive, a path whose
    /// words lead outside it (`..`, absolute), a file that can't be read, and `CancellationError` when stopped.
    public static func verify(_ record: ClipRecord, at location: VaultLocation, root: URL? = nil, now: Date = Date(),
                              progress: ((_ done: Int64, _ total: Int64) -> Void)? = nil, stop: (() -> Bool)? = nil,
                              alongside: [AttachedLocation] = []) throws -> Outcome {
        // A path whose words lead out throws; one that a link leads out of is checked below, once opened, and is no copy.
        let url = try location.urlByWords(for: record, root: root)
        let base = try location.folder(root).standardizedFileURL
        var entry = record.location(at: location.id) ?? ClipLocation(at: location.id, role: .original)
        var updated = record
        let name = record.source.filename

        func mismatch(_ words: String, sha256: String?, bytes: Int64?, result: Outcome.Result = .mismatched) -> Outcome {
            entry.sha256 = sha256; entry.bytes = bytes; entry.verified = nil
            updated.setLocation(entry)
            return Outcome(result: result, entry: entry, record: updated, words: words)
        }

        // Opened without following a link at its end (and without waiting on a pipe), then checked as opened: what is
        // read is the file that was checked.
        let fd = Darwin.open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else {
            switch errno {
            case ENOENT, ENOTDIR:
                return Outcome(result: .missing, entry: entry, record: record, words: "\(name) isn't on \(location.name).")
            case ELOOP:
                // A link is not a copy: counting one could let the file it points at be evicted.
                var info = stat()
                return mismatch("\(name) on \(location.name) is a link, not a copy.", sha256: nil,
                                bytes: lstat(url.path, &info) == 0 ? Int64(info.st_size) : nil)
            default:
                throw FindGoodError.unreadable(url.path)
            }
        }
        var owned = true
        defer { if owned { Darwin.close(fd) } }
        var info = stat()
        guard fstat(fd, &info) == 0 else { throw FindGoodError.unreadable(url.path) }
        let bytes = Int64(info.st_size)
        // Anything but a plain file (a folder, a pipe, a device) is not a copy.
        guard info.st_mode & S_IFMT == S_IFREG else {
            return mismatch("\(name) on \(location.name) is a link or a folder, not a copy.", sha256: nil, bytes: bytes)
        }
        // Where it really is: inside the location's own folder, and the very file opened.
        guard let realRoot = VaultPath.realPath(base.path), let real = VaultPath.realPath(url.path),
              VaultPath.contains(realRoot, real), sameFile(info, real) else {
            return mismatch("\(name) on \(location.name) is reached through a link that leads outside it, so it isn't a copy there.",
                            sha256: nil, bytes: bytes)
        }

        // One file reached two ways is one copy.
        let others = alongside.filter { $0.location.id != location.id && $0.location.kind == .volume }.compactMap { other -> (id: String, name: String, master: Bool, counted: Bool)? in
            guard let file = try? other.location.url(for: record, root: other.root), sameFile(info, file.path) else { return nil }
            return (other.location.id, other.location.name, other.location.role == .master, record.location(at: other.location.id)?.isVerifiedOriginal == true)
        }
        if location.role != .master {
            if let twin = others.first(where: { $0.master || $0.counted }) {
                return mismatch("\(name) on \(location.name) is the same file as the one on \(twin.name), not a copy of its own.",
                                sha256: nil, bytes: bytes, result: .sameFile)
            }
            // The clip's own original (where it was found, on the RAID), once a copy elsewhere counts.
            let counted = (record.locations ?? []).contains { $0.at != location.id && $0.isVerifiedOriginal }
            if counted, let original = try? VaultPath.file(record.source.relativePath, under: URL(fileURLWithPath: record.source.root, isDirectory: true)),
               sameFile(info, original.path) {
                return mismatch("\(name) on \(location.name) is the original's own file, not a copy of it.", sha256: nil, bytes: bytes, result: .sameFile)
            }
        }

        // A size that differs can't be the same bytes: no need to read them.
        if record.source.byteSize > 0, bytes != record.source.byteSize {
            return mismatch("\(name) on \(location.name) is \(bytes) bytes, not \(record.source.byteSize): it isn't this clip.", sha256: nil, bytes: bytes)
        }
        let firstFromMaster = record.sha256 == nil && location.role == .master
        if firstFromMaster, record.id.hasPrefix("fg1-"), try Fingerprint.id(of: URL(fileURLWithPath: real), byteSize: bytes) != record.id {
            return mismatch("\(name) on \(location.name) isn't this clip (another fingerprint).", sha256: nil, bytes: bytes)
        }
        let reader = try ContentHash.FileReader(descriptor: fd, url: url)
        owned = false
        let hashed = try ContentHash.digest(of: reader, progress: progress, stop: stop)
        guard hashed.bytes == bytes else {
            throw FindGoodError.invalid("\(name) on \(location.name) changed while it was read. Try again.")
        }
        // The master's file is the copy that counts: another location's entry that is this same file isn't a copy.
        if location.role == .master {
            for twin in others {
                guard var theirs = updated.location(at: twin.id), theirs.verified != nil else { continue }
                theirs.verified = nil
                updated.setLocation(theirs)
            }
        }
        entry.sha256 = hashed.sha256
        entry.bytes = bytes
        if let known = record.sha256 {
            guard known == hashed.sha256 else {
                return mismatch("\(name) on \(location.name) doesn't match the original.", sha256: hashed.sha256, bytes: bytes)
            }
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

    /// Whether `path` (links followed) is the file `opened` describes: the same device and inode.
    static func sameFile(_ opened: stat, _ path: String) -> Bool {
        var other = stat()
        guard stat(path, &other) == 0 else { return false }
        return other.st_dev == opened.st_dev && other.st_ino == opened.st_ino
    }
}
