import Foundation
import Darwin

// A library's identity (docs/VAULT.md, "Identity"): its permanent id, its organisation and the names it had before, in
// `.findgood/library.json` (`LibraryInfo`). Reading never writes: `Library.info()` of a file from before the vault has
// no id, and only these calls (and `label`) write one.

extension Library {
    /// Gives the library its permanent id the first time, writing `library.json` once (atomically). A library that
    /// already has one is not written at all. A folder from before `library.json` existed (a catalog, no label) is
    /// labelled B-roll, as `info()` reads it. Throws for a folder that isn't a library, and for a `library.json` this
    /// FindGood can't read (left alone, never replaced).
    @discardableResult
    public func ensureIdentity() throws -> LibraryInfo {
        try updateInfo { _ in }
    }

    /// Renames the library. The old name is kept in `formerNames`, so CutGood's `broll:<old name>` still finds it. The
    /// folder on disk keeps its name.
    @discardableResult
    public func rename(to name: String) throws -> LibraryInfo {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw FindGoodError.invalid("A library needs a name.") }
        return try updateInfo { $0.rename(to: name) }
    }

    /// Who the library belongs to (nil: no one in particular).
    @discardableResult
    public func setOrg(_ org: OrgRef?) throws -> LibraryInfo {
        try updateInfo { $0.org = org }
    }

    /// Reads `library.json`, changes it, gives it an id if it has none, and writes it only when it changed. Under an
    /// exclusive lock on the `.findgood` folder, so two processes doing this at once never make two ids.
    func updateInfo(_ change: (inout LibraryInfo) -> Void) throws -> LibraryInfo {
        let manager = FileManager.default
        guard manager.fileExists(atPath: infoURL.path) || manager.fileExists(atPath: catalog.path) else {
            throw FindGoodError.invalid("\(root.path) is not a FindGood library. Is the drive connected?")
        }
        return try withWorkspaceLock {
            var info: LibraryInfo
            var labelled = true
            if manager.fileExists(atPath: infoURL.path) {
                let data = try Data(contentsOf: infoURL)
                guard let read = try? FileIO.decoder.decode(LibraryInfo.self, from: data) else {
                    throw FindGoodError.invalid("\(infoURL.path) can't be read by this version of FindGood, so it was left alone.")
                }
                info = read
            } else {
                // A library from before library.json: your own footage, as `info()` reads it.
                info = LibraryInfo(kind: .broll, name: root.lastPathComponent)
                labelled = false
            }
            var changed = info
            change(&changed)
            if changed.id == nil { changed.id = VaultID.make("lib") }
            guard changed != info || !labelled else { return info }
            try FileIO.writeIfChanged(try FileIO.encoder.encode(changed), to: infoURL)
            return changed
        }
    }

    /// `body` while holding an exclusive `flock` on the `.findgood` folder itself (no lock file is made). Another
    /// process doing the same waits.
    func withWorkspaceLock<T>(_ body: () throws -> T) throws -> T {
        let fd = Darwin.open(workspace.path, O_RDONLY | O_CLOEXEC)
        guard fd >= 0 else { throw FindGoodError.unreadable(workspace.path) }
        defer { Darwin.close(fd) }
        while flock(fd, LOCK_EX) != 0 {
            guard errno == EINTR else { throw FindGoodError.invalid("FindGood couldn't lock \(workspace.path).") }
        }
        defer { flock(fd, LOCK_UN) }
        return try body()
    }
}
