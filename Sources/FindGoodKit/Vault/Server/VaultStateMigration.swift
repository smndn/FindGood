import Foundation

/// Picks up a home base state folder from before the vault's core fields (December 2026 builds of the service): its own
/// change feed (`changes.jsonl`, `changes-state.json`) and its cache of clip hashes (`hashes.json`). Records now carry
/// their own revision, hash and copies, so those files go: each is renamed `….old`, never deleted.
enum VaultStateMigration {
    struct OldChangeState: Decodable { var rev: Int }
    struct OldHash: Decodable { var sha256: String; var bytes: Int64; var modified: Date? }

    /// Returns the old feed's last revision (0 without one): a library's counter starts above it, so a mirror that
    /// followed the old feed misses nothing.
    static func run(stateFolder: URL, libraries: [Library]) -> Int {
        let manager = FileManager.default
        var floor = 0
        let stateURL = stateFolder.appendingPathComponent("changes-state.json")
        if let data = try? Data(contentsOf: stateURL), let old = try? VaultJSON.decoder.decode(OldChangeState.self, from: data) {
            floor = old.rev
        }
        let logURL = stateFolder.appendingPathComponent("changes.jsonl")
        if let text = try? String(contentsOf: logURL, encoding: .utf8) {
            for line in text.split(separator: "\n") {
                if let change = try? VaultJSON.decoder.decode(VaultChange.self, from: Data(line.utf8)) { floor = max(floor, change.rev) }
            }
        }

        // Known hashes become notes on the copy in the library folder (never `verified`: only a verify pass proves a
        // copy), for files still the size and date they were hashed at.
        let hashesURL = stateFolder.appendingPathComponent("hashes.json")
        if let data = try? Data(contentsOf: hashesURL), let known = try? VaultJSON.decoder.decode([String: OldHash].self, from: data) {
            for library in libraries where manager.fileExists(atPath: library.root.path) {
                guard let here = (try? library.locations())?.location(of: library) else { continue }
                for (id, hash) in known {
                    guard var record = (try? library.record(id)) ?? nil, record.sha256 == nil, record.location(at: here.id)?.sha256 == nil,
                          let copy = record.library, let file = try? VaultPath.file(copy.relativePath, under: library.root),
                          let attributes = try? manager.attributesOfItem(atPath: file.path),
                          (attributes[.size] as? NSNumber)?.int64Value == hash.bytes,
                          hash.modified == nil || (attributes[.modificationDate] as? Date) == hash.modified else { continue }
                    let read = record
                    var entry = record.location(at: here.id) ?? ClipLocation(at: here.id, path: copy.relativePath == record.source.relativePath ? nil : copy.relativePath)
                    entry.sha256 = hash.sha256
                    entry.bytes = hash.bytes
                    record.setLocation(entry)
                    _ = try? library.save(record, changedFrom: read, sidecar: false)
                }
            }
        }
        for url in [stateURL, logURL, hashesURL] where manager.fileExists(atPath: url.path) {
            let old = url.appendingPathExtension("old")
            if manager.fileExists(atPath: old.path) { continue }
            try? manager.moveItem(at: url, to: old)
        }
        return floor
    }
}
