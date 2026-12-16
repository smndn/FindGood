import Foundation

/// Reads and resolves a library's journal conflicts (`.findgood/needs-a-look.json`) and pending delete requests
/// (`.findgood/mirror/pending-deletes.json`) for the Libraries › Needs a look screen.
///
/// Safety: reading never writes. Resolving a delete request with `delete: true` only ever moves a non-master copy
/// to the Trash and refuses any file on a master (or add-only) location.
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

    /// Resolves a pending delete request from `.findgood/mirror/pending-deletes.json`.
    /// - `delete == false` (Keep): dismisses the request without touching any file.
    /// - `delete == true` (Delete…): refuses if the library or target file is on a master / add-only location;
    ///   otherwise moves the local copy (and its sidecar) to the Trash and removes the request.
    public static func resolveDelete(id: String, delete: Bool, in library: Library) throws {
        let url = pendingDeletesURL(in: library)
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        var list = try FileIO.decoder.decode(PendingDeleteList.self, from: Data(contentsOf: url))
        guard let index = list.requests.firstIndex(where: { $0.id == id }) else { return }
        let request = list.requests[index]

        if delete {
            let registry = (try? library.locations()) ?? LocationRegistry()
            if let master = masterLocation(matching: library.root.path, in: registry) {
                throw FindGoodError.invalid("Nothing is ever deleted from a master location (\(master.name)). The clip was left alone.")
            }
            if let here = registry.location(of: library), here.role == .master || here.addOnly {
                throw FindGoodError.invalid("Nothing is ever deleted from a master location (\(here.name)). The clip was left alone.")
            }

            if var record = try? library.record(request.clipId), let copy = record.library {
                let file = try VaultPath.file(copy.relativePath, under: library.root)
                // Also ensure the file itself does not resolve inside any registered master location.
                for loc in registry.locations where loc.role == .master || loc.addOnly {
                    if let root = loc.root, VaultInit.samePath(root, file.path) || VaultInit.isInside(file.path, of: root) {
                        throw FindGoodError.invalid("Nothing is ever deleted from a master location (\(loc.name)). The clip was left alone.")
                    }
                }
                let sidecar = URL(fileURLWithPath: file.path + ".findgood.json")
                if FileManager.default.fileExists(atPath: file.path) {
                    try FileManager.default.trashItem(at: file, resultingItemURL: nil)
                }
                if FileManager.default.fileExists(atPath: sidecar.path) {
                    try FileManager.default.trashItem(at: sidecar, resultingItemURL: nil)
                }
                if let here = registry.location(of: library) {
                    record.locations?.removeAll { $0.at == here.id }
                }
                record.library = nil
                try library.save(record, sidecar: false)
            }
        }

        list.requests.remove(at: index)
        try FileIO.writeAtomically(try FileIO.encoder.encode(list), to: url)
    }

    private static func masterLocation(matching path: String, in registry: LocationRegistry) -> VaultLocation? {
        registry.locations.first { ($0.role == .master || $0.addOnly) && VaultInit.samePath($0.root, path) }
    }
}
