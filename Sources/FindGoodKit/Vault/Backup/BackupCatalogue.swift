import Foundation

/// What a Drive backup proved, put into the libraries' catalogues (docs/VAULT.md, "Google Drive backup"): the Drive
/// mirror is registered in each library's `locations.json` (`googleDrive`, role `backup`, its rclone remote as the
/// root), and every clip whose file on the master is verified on Drive (Drive's SHA-256 matched the master's) gets a
/// `ClipLocation` there. Catalogue only: the sidecars beside media are left alone.
///
/// A clip is found by where its file is on the master: its master copy in the record, else its source file. A 360
/// recording counts only when every one of its files is verified on Drive.
public struct BackupCatalogue: Sendable {
    public var libraries: [Library]
    /// The name the Drive location is shown by.
    public var driveName: String

    public init(libraries: [Library], driveName: String = "Google Drive") {
        self.libraries = libraries; self.driveName = driveName
    }

    /// The Drive location as it goes in `locations.json`.
    public func driveLocation(for backup: DriveBackup) -> VaultLocation {
        VaultLocation(id: backup.locationId, name: driveName, kind: .googleDrive, role: .backup, root: backup.config.remote)
    }

    /// Registers the Drive location in every library (keeping a name Simon gave it).
    public func register(_ backup: DriveBackup) throws {
        for library in libraries where library.info() != nil {
            var registry = try library.locations()
            var location = driveLocation(for: backup)
            if let existing = registry.location(location.id) { location.name = existing.name }
            registry.upsert(location)
            try library.saveLocations(registry)
        }
    }

    /// Registers the Drive location and records every verified copy. Returns how many records changed.
    @discardableResult
    public func record(_ backup: DriveBackup) throws -> Int {
        guard let ledger = backup.store.loadLedger() else { return 0 }
        try register(backup)
        let verified = ledger.entries.filter { $0.value.isVerified }
        guard !verified.isEmpty else { return 0 }
        let backupRoot = backup.config.masterRoot.standardizedFileURL
        var changed = 0
        for library in libraries where FileManager.default.fileExists(atPath: library.root.path) && library.info() != nil {
            let registry = (try? library.locations()) ?? LocationRegistry()
            let master = registry.master
            for found in library.loadRecords() {
                guard let path = Self.pathOnMaster(found, master: master, under: backupRoot), let entry = verified[path],
                      let hash = entry.localSha256, entry.remoteSha256?.lowercased() == hash.lowercased() else { continue }
                // A 360 recording counts only when all of it is on Drive.
                if let bundle = found.capture360?.bundle {
                    let folder = (path as NSString).deletingLastPathComponent
                    let whole = bundle.members.allSatisfy { member in
                        let name = (member.relativePath as NSString).lastPathComponent
                        let memberPath = folder.isEmpty ? name : folder + "/" + name
                        guard let there = verified[memberPath] else { return false }
                        return member.sha256 == nil || member.sha256 == there.localSha256
                    }
                    guard whole else { continue }
                }
                guard var record = (try? library.record(found.id)) ?? nil else { continue }
                let before = record
                // The master's bytes were read in full for the backup: the first time, with the clip's fingerprint
                // checked, that hash is the clip's.
                if record.sha256 == nil {
                    let file = backupRoot.appendingPathComponent(path)
                    if record.source.byteSize <= 0 || record.source.byteSize == entry.bytes,
                       (try? Fingerprint.id(of: file, byteSize: entry.bytes)) == record.id {
                        record.sha256 = hash
                        if let master, var copy = record.location(at: master.id) ?? Self.masterEntry(record, master: master, path: path, under: backupRoot) {
                            copy.sha256 = hash
                            copy.bytes = entry.bytes
                            copy.verified = entry.verifiedAt
                            record.setLocation(copy)
                        }
                    }
                }
                guard record.sha256 == nil || record.sha256 == hash else { continue }
                var drive = record.location(at: backup.locationId) ?? ClipLocation(at: backup.locationId, role: .original)
                drive.path = path == record.source.relativePath ? nil : path
                drive.sha256 = hash
                drive.bytes = entry.bytes
                drive.verified = entry.verifiedAt
                drive.remoteId = entry.remoteId ?? drive.remoteId
                record.setLocation(drive)
                guard record != before else { continue }
                // Only the Drive copy (and a first hash) is laid over the record as it is now.
                try library.save(record, changedFrom: before, sidecar: false)
                changed += 1
            }
        }
        return changed
    }

    /// The clip's file on the master as a path under the backup's master folder: its master copy when the record has
    /// one, else its source file; nil when it isn't under that folder.
    static func pathOnMaster(_ record: ClipRecord, master: VaultLocation?, under backupRoot: URL) -> String? {
        var absolute: URL?
        if let master, record.location(at: master.id) != nil, let root = master.root {
            absolute = try? master.url(for: record, root: URL(fileURLWithPath: root, isDirectory: true))
        }
        if absolute == nil, record.source.root.hasPrefix("/") {
            absolute = try? VaultPath.file(record.source.relativePath, under: URL(fileURLWithPath: record.source.root, isDirectory: true))
        }
        guard let path = absolute?.standardizedFileURL.path else { return nil }
        let prefix = backupRoot.path.hasSuffix("/") ? backupRoot.path : backupRoot.path + "/"
        guard path.hasPrefix(prefix) else { return nil }
        return String(path.dropFirst(prefix.count))
    }

    /// A master copy entry for a clip whose source is on the master but which has none yet.
    static func masterEntry(_ record: ClipRecord, master: VaultLocation, path: String, under backupRoot: URL) -> ClipLocation? {
        guard let root = master.root else { return nil }
        let masterRoot = URL(fileURLWithPath: root, isDirectory: true).standardizedFileURL
        let absolute = backupRoot.appendingPathComponent(path).standardizedFileURL.path
        let prefix = masterRoot.path.hasSuffix("/") ? masterRoot.path : masterRoot.path + "/"
        guard absolute.hasPrefix(prefix) else { return nil }
        let onMaster = String(absolute.dropFirst(prefix.count))
        return ClipLocation(at: master.id, path: onMaster == record.source.relativePath ? nil : onMaster, role: .original)
    }
}

// MARK: - The home base's `GET /v1/backup`

extension DriveBackup: BackupReporting {
    public func backupStatus() async throws -> [BackupStatus] { [status()] }
}
