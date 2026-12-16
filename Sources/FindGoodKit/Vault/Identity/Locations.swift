import Foundation

// Where a library's files sit (docs/VAULT.md, "Identity"): `.findgood/locations.json` (`LocationRegistry`), which of
// those locations this Mac can reach now, and the file a record has at a location.

extension Library {
    /// `.findgood/locations.json`: the places this library's files sit (`LocationRegistry`).
    public var locationsURL: URL { workspace.appendingPathComponent("locations.json") }

    /// The saved locations; an empty registry when there's no file yet. Only reads. A file this FindGood can't read
    /// throws, so it is never mistaken for none and written over.
    public func locations() throws -> LocationRegistry {
        guard FileManager.default.fileExists(atPath: locationsURL.path) else { return LocationRegistry() }
        return try LocationRegistry.load(locationsURL)
    }

    /// Writes the registry (atomically, and only when it changed). True when it wrote.
    @discardableResult
    public func saveLocations(_ registry: LocationRegistry) throws -> Bool {
        try registry.save(to: locationsURL)
    }
}

extension LocationRegistry {
    /// Reads a registry. Throws for a file that isn't one, or one from a newer FindGood (another `schema`).
    public static func load(_ url: URL) throws -> LocationRegistry {
        let data = try Data(contentsOf: url)
        guard let registry = try? FileIO.decoder.decode(LocationRegistry.self, from: data) else {
            throw FindGoodError.invalid("\(url.path) can't be read by this version of FindGood, so it was left alone.")
        }
        guard registry.schema == Self.currentSchema else {
            throw FindGoodError.invalid("\(url.path) is \(registry.schema), which this version of FindGood doesn't know. It was left alone.")
        }
        return registry
    }

    /// Atomically, and only when the bytes changed. True when it wrote.
    @discardableResult
    public func save(to url: URL) throws -> Bool {
        try FileIO.writeIfChanged(try FileIO.encoder.encode(self), to: url)
    }

    public func location(_ id: String) -> VaultLocation? { locations.first { $0.id == id } }

    /// The master location (the RAID), when there is one: the master drive, never the home base that serves it.
    public var master: VaultLocation? { locations.first { $0.role == .master && $0.kind == .volume } }

    /// The home base, when the library has one (`kind` `base`, its LAN and Tailscale addresses).
    public var base: VaultLocation? { locations.first { $0.kind == .base } }

    /// The Google Drive mirror, when there is one.
    public var drive: VaultLocation? { locations.first { $0.kind == .googleDrive } }

    /// The drive location whose folder is `library`'s own (a mirror, or the base's library folder), when registered.
    public func location(of library: Library) -> VaultLocation? {
        let wanted = Set(VaultInit.pathForms(library.root.path))
        return locations.first { $0.kind == .volume && $0.root.map { !Set(VaultInit.pathForms($0)).isDisjoint(with: wanted) } == true }
    }

    /// Adds the location, or replaces the one with the same id.
    public mutating func upsert(_ location: VaultLocation) {
        if let at = locations.firstIndex(where: { $0.id == location.id }) { locations[at] = location } else { locations.append(location) }
    }

    /// The drive locations this Mac can read now, each with where its root is now. A location with a volume UUID is
    /// found by it: at its saved path when the drive there is that volume, else wherever that volume is mounted (a drive
    /// that came up as "LocalRAID 1"). One without a UUID is attached when its root folder exists. Google Drive and the
    /// home base are never "attached": the route planner asks about them separately.
    public func attached(volumes: VolumeLookup = .system) -> [AttachedLocation] {
        locations.compactMap { location in
            guard location.kind == .volume, let saved = location.root, !saved.isEmpty else { return nil }
            let path = URL(fileURLWithPath: saved, isDirectory: true).standardizedFileURL.path
            if volumes.exists(path) {
                guard let uuid = location.volumeUUID else { return AttachedLocation(location: location, root: URL(fileURLWithPath: path, isDirectory: true)) }
                // A drive that can't say its UUID can't contradict it.
                let there = volumes.uuidOfVolume(path)
                if there == nil || there?.caseInsensitiveCompare(uuid) == .orderedSame {
                    return AttachedLocation(location: location, root: URL(fileURLWithPath: path, isDirectory: true))
                }
            }
            guard let uuid = location.volumeUUID, let mount = volumes.mountPoint(uuid) else { return nil }
            let moved = Self.onVolume(path).isEmpty ? mount : mount.appendingPathComponent(Self.onVolume(path), isDirectory: true)
            return volumes.exists(moved.path) ? AttachedLocation(location: location, root: moved.standardizedFileURL) : nil
        }
    }

    /// A root's path inside its volume: below `/Volumes/<name>/`, or from `/` for the start-up disk.
    static func onVolume(_ path: String) -> String {
        let parts = path.split(separator: "/").map(String.init)
        if parts.first == "Volumes" { return parts.dropFirst(2).joined(separator: "/") }
        return parts.joined(separator: "/")
    }
}

/// A drive location this Mac can read now.
public struct AttachedLocation: Equatable, Sendable {
    public var location: VaultLocation
    /// Where its root is on this Mac now (the drive may have mounted under another name).
    public var root: URL
    public init(location: VaultLocation, root: URL) { self.location = location; self.root = root }
}

/// How FindGood asks the Mac about drives: which volume a path is on and where a volume is mounted. Tests pass their
/// own, so they never look at real drives.
public struct VolumeLookup: Sendable {
    public var mountPoint: @Sendable (_ uuid: String) -> URL?
    public var uuidOfVolume: @Sendable (_ path: String) -> String?
    public var exists: @Sendable (_ path: String) -> Bool

    public init(mountPoint: @escaping @Sendable (String) -> URL?, uuidOfVolume: @escaping @Sendable (String) -> String?,
                exists: @escaping @Sendable (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }) {
        self.mountPoint = mountPoint; self.uuidOfVolume = uuidOfVolume; self.exists = exists
    }

    /// This Mac's mounted volumes (their names and UUIDs only; no file on them is read).
    public static let system = VolumeLookup(
        mountPoint: { uuid in
            let keys: [URLResourceKey] = [.volumeUUIDStringKey]
            let volumes = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: keys, options: [.skipHiddenVolumes]) ?? []
            return volumes.first { (try? $0.resourceValues(forKeys: Set(keys)).volumeUUIDString)?.caseInsensitiveCompare(uuid) == .orderedSame }
        },
        uuidOfVolume: { path in
            try? URL(fileURLWithPath: path).resourceValues(forKeys: [.volumeUUIDStringKey]).volumeUUIDString
        })

    /// The name of the volume a path is on ("LocalRAID"), when the Mac can say.
    public static func volumeName(_ path: String) -> String? {
        try? URL(fileURLWithPath: path).resourceValues(forKeys: [.volumeNameKey]).volumeName
    }
}

/// Relative paths inside a location: never out of it.
public enum VaultPath {
    /// A path from a location's root that stays under it: not empty, not absolute, no `..` (or `~`) part, no NUL.
    public static func isSafe(_ path: String) -> Bool {
        guard !path.isEmpty, !path.hasPrefix("/"), !path.hasPrefix("~"), !path.contains("\0") else { return false }
        return !path.split(separator: "/", omittingEmptySubsequences: false).contains { $0 == ".." }
    }

    /// `relative` under `root`, or a thrown refusal when it would leave it.
    public static func file(_ relative: String, under root: URL) throws -> URL {
        guard isSafe(relative) else {
            throw FindGoodError.invalid("FindGood won't follow the path \"\(relative)\": it leads outside the location's folder.")
        }
        let base = root.standardizedFileURL
        let url = base.appendingPathComponent(relative).standardizedFileURL
        let prefix = base.path.hasSuffix("/") ? base.path : base.path + "/"
        guard url.path.hasPrefix(prefix) else {
            throw FindGoodError.invalid("FindGood won't follow the path \"\(relative)\": it leads outside the location's folder.")
        }
        return url
    }
}

extension VaultLocation {
    /// The file `record` has at this drive location: its root (or `root`, where the drive is mounted now) plus the
    /// record's `ClipLocation.path` here, else its `source.relativePath`. Throws for a location that isn't a drive, one
    /// with no folder, and a path that would lead outside it (`..`, absolute).
    public func url(for record: ClipRecord, root mounted: URL? = nil) throws -> URL {
        guard kind == .volume else { throw FindGoodError.invalid("\(name) isn't a drive, so its files have no path on this Mac.") }
        guard let base = mounted ?? root.map({ URL(fileURLWithPath: $0, isDirectory: true) }) else {
            throw FindGoodError.invalid("\(name) has no folder saved.")
        }
        return try VaultPath.file(relativePath(for: record), under: base)
    }

    /// The record's path from this location's root.
    public func relativePath(for record: ClipRecord) -> String {
        record.location(at: id)?.path ?? record.source.relativePath
    }
}

extension ClipRecord {
    /// The entry for a location (the original's, unless asked for another role).
    public func location(at locationId: String, role: ClipLocation.Role = .original) -> ClipLocation? {
        locations?.first { $0.at == locationId && $0.role == role }
    }

    /// Adds the entry, or replaces the one for the same location and role.
    public mutating func setLocation(_ entry: ClipLocation) {
        var list = locations ?? []
        if let at = list.firstIndex(where: { $0.at == entry.at && $0.role == entry.role }) { list[at] = entry } else { list.append(entry) }
        locations = list
    }

    /// Copies of the original whose bytes were read and match the record's `sha256`: the only copies that count.
    public var verifiedCopies: [ClipLocation] {
        guard let sha256 else { return [] }
        return (locations ?? []).filter { $0.isVerifiedOriginal && $0.sha256 == sha256 }
    }

    /// True when the entry's bytes were hashed and are not this clip's.
    public func isKnownMismatch(_ entry: ClipLocation) -> Bool {
        guard let mine = sha256, let theirs = entry.sha256 else { return false }
        return mine != theirs
    }
}
