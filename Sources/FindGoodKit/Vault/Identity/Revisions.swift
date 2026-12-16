import Foundation
import Darwin

/// The home base's revision counter for one library (docs/VAULT.md, "Mirror sync"): `.findgood/revision.json`. Every
/// change the base saves to a record gives it the library's next revision (`ClipRecord.rev`), so a mirror asks only for
/// what changed since the last revision it saw (`GET /v1/changes?since=`).
///
/// Only the base counts. The file names the folder it was claimed in (its real path and its drive's UUID), and a save
/// anywhere else (a mirror, a copy of the folder on another drive) never gives a revision: mirrors keep the base's.
public struct LibraryRevision: Codable, Equatable, Sendable {
    public static let currentSchema = "findgood.revision.v1"
    public var schema: String
    /// The last revision given.
    public var rev: Int
    /// The library folder the base counts in (links followed).
    public var root: String
    /// Its drive, so a folder that mounts under another name still counts.
    public var volumeUUID: String?
    public var claimed: Date

    public init(rev: Int, root: String, volumeUUID: String?, claimed: Date = Date()) {
        schema = Self.currentSchema; self.rev = rev; self.root = root; self.volumeUUID = volumeUUID; self.claimed = claimed
    }
}

extension Library {
    /// `.findgood/revision.json`.
    public var revisionURL: URL { workspace.appendingPathComponent("revision.json") }

    /// How a save treats a record's `rev`.
    public enum RevisionRule: Sendable {
        /// On the base's own folder, a record whose catalogue entry changed gets the library's next revision (the
        /// default). Anywhere else the record is written as it is.
        case next
        /// Written with the `rev` it has: a mirror taking the base's records.
        case keep
    }

    /// Makes this folder the one whose saves count revisions: the home base does this for each library it serves when
    /// it starts. The counter starts above every revision the catalogue holds and `floor`, and never goes back. Writes
    /// only `revision.json` (and only when it changed). A `revision.json` that is there but can't be read (cut off by a
    /// power cut, say) is never written over: it throws, in plain words, so the base doesn't start counting from a guess.
    @discardableResult
    public func claimRevisions(floor: Int = 0) throws -> LibraryRevision {
        try FileManager.default.createDirectory(at: catalog, withIntermediateDirectories: true)
        let highest = loadRecords().compactMap(\.rev).max() ?? 0
        return try withCatalogLock {
            let saved = try readRevisionChecked()
            let here = Self.realPath(root)
            var claim = LibraryRevision(rev: max(saved?.rev ?? 0, highest, floor), root: here, volumeUUID: VolumeLookup.system.uuidOfVolume(here),
                                        claimed: saved?.claimed ?? Date())
            if let saved, saved.root == claim.root, saved.volumeUUID == claim.volumeUUID, saved.rev == claim.rev { return saved }
            claim.claimed = Date()
            try writeRevision(claim)
            return claim
        }
    }

    /// Takes the next revision without saving a record (the base's counter; claimed here first if no base has). A save
    /// (`write`) gives one as it writes, which is better: nothing can come between the two.
    public func takeRevision() throws -> Int {
        if revisionCounter() == nil { try claimRevisions() }
        return try withCatalogLock {
            guard var counter = try readRevisionChecked(), isClaimedHere(counter) else {
                throw FindGoodError.invalid("\(root.path) isn't where the home base counts this library's changes.")
            }
            counter.rev += 1
            try writeRevision(counter)
            return counter.rev
        }
    }

    /// The counter, when this folder is where the base counts (nil on a mirror, a copy, before a base claimed it, or when
    /// `revision.json` can't be read: then every save here throws, see `write`).
    public func revisionCounter() -> LibraryRevision? {
        guard let saved = (try? readRevisionChecked()) ?? nil, isClaimedHere(saved) else { return nil }
        return saved
    }

    /// The newest revision this folder knows: the counter on the base, else the newest a record holds (a mirror).
    public func latestRevision() -> Int {
        if let counter = revisionCounter() { return counter.rev }
        return loadRecords().compactMap(\.rev).max() ?? 0
    }

    /// The newest revision whose record is already written. On the base it is the counter read under the catalog's lock
    /// (shared): a save takes its number and writes its record under that lock (exclusive), so one that has taken a number
    /// but not yet written its record is waited for. A reader that asks this *before* reading the records, and never goes
    /// past it, never skips a revision (the change feed). Elsewhere, as `latestRevision`.
    public func committedRevision() -> Int {
        guard revisionCounter() != nil,
              let rev = try? withCatalogLock(shared: true, { revisionCounter()?.rev }) else { return latestRevision() }
        return rev
    }

    /// Tests: runs inside a counting save, after the counter is written and before the record is.
    nonisolated(unsafe) static var counterWritten: ((Library, Int) -> Void)?

    /// Records changed after revision `since`, oldest change first. `since` 0 (or less) gives every record: one from
    /// before the base started counting has no revision and counts as 0.
    public func records(changedSince since: Int) -> [ClipRecord] {
        loadRecords()
            .filter { since <= 0 || ($0.rev ?? 0) > since }
            .sorted { (($0.rev ?? 0), $0.id) < (($1.rev ?? 0), $1.id) }
    }

    /// Writes the record (see `save`) and returns it as written: with the revision it was given, when it got one.
    @discardableResult
    public func write(_ record: ClipRecord, sidecar: Bool = true, revision: RevisionRule = .next) throws -> ClipRecord {
        var record = record
        if revision == .next, FileManager.default.fileExists(atPath: revisionURL.path) {
            try FileManager.default.createDirectory(at: catalog, withIntermediateDirectories: true)
            record = try withCatalogLock { try writeCounting(record) }
        } else {
            record = try writeAsIs(record, to: recordURL(record.id))
        }
        if sidecar { try writeSidecar(record) }
        return record
    }

    /// Reads the record, changes it and writes it back as one step, under the catalog's lock: a change made at the same
    /// moment here or in another process (the app beside the base, the CLI) is read first and kept, never written over.
    /// Saved as `write` saves (the next revision on the base's own folder). Nil when there is no such record.
    @discardableResult
    public func update(_ id: String, sidecar: Bool = true, revision: RevisionRule = .next,
                       _ change: (inout ClipRecord) throws -> Void) throws -> ClipRecord? {
        try update(id, orCreate: nil, sidecar: sidecar, revision: revision, change)
    }

    /// As `update`; when there is no record yet, `fresh` is written as it is (`change` isn't run). Nil only when there is
    /// neither.
    func update(_ id: String, orCreate fresh: ClipRecord?, sidecar: Bool = true, revision: RevisionRule = .next,
                _ change: (inout ClipRecord) throws -> Void) throws -> ClipRecord? {
        try FileManager.default.createDirectory(at: catalog, withIntermediateDirectories: true)
        return try withCatalogLock {
            var record: ClipRecord
            if let current = try self.record(id) {
                record = current
                try change(&record)
            } else if let fresh {
                record = fresh
            } else {
                return nil
            }
            let written = revision == .next && FileManager.default.fileExists(atPath: revisionURL.path)
                ? try writeCounting(record) : try writeAsIs(record, to: recordURL(record.id))
            if sidecar { try writeSidecar(written) }
            return written
        }
    }

    /// With the catalog lock held: on the base's own folder, a record whose catalogue entry changed gets the next
    /// revision; anywhere else it is written as it is. A `revision.json` that is there but can't be read throws: a save
    /// that went on without counting would never reach a mirror.
    private func writeCounting(_ record: ClipRecord) throws -> ClipRecord {
        let url = recordURL(record.id)
        guard var counter = try readRevisionChecked(), isClaimedHere(counter) else { return try writeAsIs(record, to: url) }
        let old = try? Data(contentsOf: url)
        var candidate = record
        candidate.rev = old.flatMap { try? FileIO.decoder.decode(RevisionOnly.self, from: $0) }?.rev
        if let old, try FileIO.encoder.encode(candidate) == old { return candidate }
        // The counter goes down first: a stop between the two skips a number, never gives one twice.
        counter.rev += 1
        try writeRevision(counter)
        Self.counterWritten?(self, counter.rev)
        candidate.rev = counter.rev
        let data = try FileIO.encoder.encode(candidate)
        try FileIO.writeAtomically(data, to: url)
        LibraryStore.shared.saved(candidate, data: data, in: self)
        return candidate
    }

    private func writeSidecar(_ record: ClipRecord) throws {
        guard let copy = record.library else { return }
        try FileIO.writeIfChanged(try FileIO.sidecarEncoder.encode(record), to: root.appendingPathComponent(copy.relativePath + ".findgood.json"))
    }

    private func writeAsIs(_ record: ClipRecord, to url: URL) throws -> ClipRecord {
        let data = try FileIO.encoder.encode(record)
        if try FileIO.writeIfChanged(data, to: url) { LibraryStore.shared.saved(record, data: data, in: self) }
        return record
    }

    private struct RevisionOnly: Decodable { var rev: Int? }

    /// The counter as saved: nil when there is none; throws when `revision.json` is there but can't be read.
    func readRevisionChecked() throws -> LibraryRevision? {
        var info = stat()
        guard lstat(revisionURL.path, &info) == 0 else { return nil }
        guard let data = try? Data(contentsOf: revisionURL), let saved = try? FileIO.decoder.decode(LibraryRevision.self, from: data),
              saved.schema == LibraryRevision.currentSchema else {
            throw FindGoodError.invalid(Self.unreadableCounter(revisionURL))
        }
        return saved
    }

    /// Plain words for a counter that can't be read.
    static func unreadableCounter(_ url: URL) -> String {
        "FindGood can't read \(url.path), the counter that tells mirrors what changed (it may have been cut off when the power "
            + "went). Nothing was saved, so no change is missed. Move that file aside and start the home base again: it counts on "
            + "from the highest revision in the catalogue."
    }

    /// Written to a scratch file, flushed to the disk, then moved into place: a power cut leaves the old counter or the
    /// new one, never half of one.
    private func writeRevision(_ revision: LibraryRevision) throws {
        try FileIO.writeDurably(try FileIO.encoder.encode(revision), to: revisionURL)
    }

    /// The claim is this folder's: the same real path, or the same drive with the folder at the same place on it.
    private func isClaimedHere(_ claim: LibraryRevision) -> Bool {
        let here = Self.realPath(root)
        let uuid = VolumeLookup.system.uuidOfVolume(here)
        if here == claim.root { return claim.volumeUUID == nil || uuid == nil || claim.volumeUUID?.caseInsensitiveCompare(uuid!) == .orderedSame }
        guard let wanted = claim.volumeUUID, let uuid, wanted.caseInsensitiveCompare(uuid) == .orderedSame else { return false }
        return LocationRegistry.onVolume(here) == LocationRegistry.onVolume(claim.root)
    }

    static func realPath(_ url: URL) -> String {
        url.resolvingSymlinksInPath().standardizedFileURL.path
    }

    /// `body` while holding an exclusive `flock` on the catalog folder (no lock file is made): saves that count
    /// revisions, in this process or another, one at a time. `shared`: readers that must not see a save half done (the
    /// change feed's counter) hold it together, and wait for any save.
    ///
    /// Never call it again inside `body` (an `update`'s change, say): a second `flock` from this process on a new
    /// descriptor waits for the first for ever.
    func withCatalogLock<T>(shared: Bool = false, _ body: () throws -> T) throws -> T {
        let fd = Darwin.open(catalog.path, O_RDONLY | O_CLOEXEC)
        guard fd >= 0 else { throw FindGoodError.unreadable(catalog.path) }
        defer { Darwin.close(fd) }
        while flock(fd, shared ? LOCK_SH : LOCK_EX) != 0 {
            guard errno == EINTR else { throw FindGoodError.invalid("FindGood couldn't lock \(catalog.path).") }
        }
        defer { flock(fd, LOCK_UN) }
        return try body()
    }
}
