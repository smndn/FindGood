import Foundation

/// Reads and resolves a library's journal conflicts (`.findgood/needs-a-look.json`) and pending delete requests
/// (`.findgood/mirror/pending-deletes.json`) for the Libraries › Needs a look screen.
///
/// Safety: reading never writes. Resolving a delete request with `delete: true` only ever moves a non-master copy
/// to the Trash, refuses any file on a master (or add-only) location, and refuses a copy with no other verified copy
/// on a master or backup (rule 3).
public enum VaultNeedsALook {
    public static func needsALookURL(in library: Library) -> URL {
        library.workspace.appendingPathComponent("needs-a-look.json")
    }

    public static func pendingDeletesURL(in library: Library) -> URL {
        library.workspace.appendingPathComponent("mirror", isDirectory: true).appendingPathComponent("pending-deletes.json")
    }

    /// Reads conflicts from `.findgood/needs-a-look.json`. Never writes.
    public static func loadConflicts(in library: Library) throws -> [NeedsALookItem] {
        let url = needsALookURL(in: library)
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        let data = try Data(contentsOf: url)
        return try FileIO.decoder.decode(NeedsALookList.self, from: data).items
    }

    /// Reads pending delete requests from `.findgood/mirror/pending-deletes.json`. Never writes.
    public static func loadDeleteRequests(in library: Library) throws -> [DeleteRequest] {
        let url = pendingDeletesURL(in: library)
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        let data = try Data(contentsOf: url)
        return try FileIO.decoder.decode(PendingDeleteList.self, from: data).requests
    }

    /// Total waiting conflicts + delete requests. Pure read; returns 0 if neither file exists.
    public static func count(in library: Library) -> Int {
        let conflicts = (try? loadConflicts(in: library).count) ?? 0
        let deletes = (try? loadDeleteRequests(in: library).count) ?? 0
        return conflicts + deletes
    }

    /// True when `library.root` is registered as a master (or add-only) location in its own registry.
    public static func isMasterLocation(_ library: Library) -> Bool {
        let registry = (try? library.locations()) ?? LocationRegistry()
        if let here = registry.location(of: library), here.role == .master || here.addOnly {
            return true
        }
        return registry.locations.contains { ($0.role == .master || $0.addOnly) && VaultInit.samePath($0.root, library.root.path) }
    }

    /// Resolves a conflict from `.findgood/needs-a-look.json`: `takeMirror = false` keeps the base's value;
    /// `takeMirror = true` applies the mirror's value to the clip record.
    public static func resolveConflict(
        id: String,
        takeMirror: Bool,
        in library: Library,
        at stamp: VaultStamp = VaultStamp(ms: Int64(Date().timeIntervalSince1970 * 1000), counter: 0, device: "base")
    ) throws {
        let applier = JournalApplier(library: library)
        try applier.resolveNeedsALook(id: id, keepMirror: takeMirror, at: stamp)
    }

    /// Resolves a pending delete request from `.findgood/mirror/pending-deletes.json`, under the journal applier's lock.
    /// - `delete == false` (Keep): dismisses the request without touching any file.
    /// - `delete == true` (Delete…): refuses if the library or target file is on a master / add-only location, and
    ///   (rule 3) unless another verified copy with the same SHA-256 is at a master or backup location, checked on the
    ///   record as it is right before the Trash (a mirror's copy doesn't count: the mirror asking may already have let
    ///   its own go). Otherwise moves the local copy (and its sidecar) to the Trash, takes this location off the record
    ///   (under the catalogue lock) and removes the request. Refused: the request stays and the file is left alone.
    public static func resolveDelete(id: String, delete: Bool, in library: Library) throws {
        guard FileManager.default.fileExists(atPath: pendingDeletesURL(in: library).path) else { return }
        try JournalApplier(library: library).resolvePendingDelete(id: id) { request in
            guard delete else { return }
            let registry = (try? library.locations()) ?? LocationRegistry()
            if let master = masterLocation(matching: library.root.path, in: registry) {
                throw FindGoodError.invalid("Nothing is ever deleted from a master location (\(master.name)). The clip was left alone.")
            }
            let here = registry.location(of: library)
            if let here, here.role == .master || here.addOnly {
                throw FindGoodError.invalid("Nothing is ever deleted from a master location (\(here.name)). The clip was left alone.")
            }
            _ = try library.update(request.clipId, sidecar: false) { record in
                guard let copy = record.library else { return }
                let file = try VaultPath.file(copy.relativePath, under: library.root)
                // Also ensure the file itself does not resolve inside any registered master location.
                for loc in registry.locations where loc.role == .master || loc.addOnly {
                    if let root = loc.root, VaultInit.samePath(root, file.path) || VaultInit.isInside(file.path, of: root) {
                        throw FindGoodError.invalid("Nothing is ever deleted from a master location (\(loc.name)). The clip was left alone.")
                    }
                }
                guard safeCopy(of: record, apartFrom: here, in: registry, library: library) != nil else {
                    throw FindGoodError.invalid("This is the only verified copy of \((copy.relativePath as NSString).lastPathComponent): it isn't on the master or the Drive backup yet. The clip was left alone.")
                }
                let sidecar = URL(fileURLWithPath: file.path + ".findgood.json")
                if FileManager.default.fileExists(atPath: file.path) {
                    try FileManager.default.trashItem(at: file, resultingItemURL: nil)
                }
                if FileManager.default.fileExists(atPath: sidecar.path) {
                    try FileManager.default.trashItem(at: sidecar, resultingItemURL: nil)
                }
                if let here { record.locations?.removeAll { $0.at == here.id } }
                record.library = nil
            }
        }
    }

    /// A verified copy (same SHA-256 as the record) at a master or backup location other than this library's own
    /// folder, or nil when there is none (rule 3).
    static func safeCopy(of record: ClipRecord, apartFrom here: VaultLocation?, in registry: LocationRegistry, library: Library) -> ClipLocation? {
        let safe = Set(registry.locations.filter { ($0.role == .master || $0.role == .backup) && $0.id != here?.id
            && !VaultInit.samePath($0.root, library.root.path) }.map(\.id))
        return record.verifiedCopies.first { safe.contains($0.at) }
    }

    private static func masterLocation(matching path: String, in registry: LocationRegistry) -> VaultLocation? {
        registry.locations.first { ($0.role == .master || $0.addOnly) && VaultInit.samePath($0.root, path) }
    }
}
