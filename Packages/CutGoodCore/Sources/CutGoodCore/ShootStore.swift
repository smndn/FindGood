import Foundation
import Darwin

// The shoot sidecar on the drive (CUTTING_ROOM_PLAN.md §2.1, §2.4):
//
//   <shoot root>/<Shoot Name>.cuttingroom/
//     shoot.json                      cutgood.shoot.v1, the manifest
//     transcripts/<clipId>.transcript.json
//     transcription/<clipId>.json     write-ahead attempt state
//     analysis/<clipId>.json          speech presence and classification signals
//     cuts/<cutId>.json               cutgood.cut.v1
//     exports/                        what was handed off
//     cache/                          rebuildable; never required
//
// Nothing is written to the drive before `create`. When the drive or the package is
// read-only, the same layout is kept in the app's shadow directory instead, and
// `migrateShadow` moves it back once the drive can be written. Camera files are never
// written, moved or deleted, and nothing here reads media except `fingerprint`.

/// The per-shoot folders beside `shoot.json` that hold one JSON file per id.
public enum ShootFolder: String, CaseIterable, Sendable {
    case transcripts, transcription, analysis, cuts, exports, cache
    /// Transcripts keep the take library's `.transcript.json` suffix so they read as what they are.
    var fileSuffix: String { self == .transcripts ? ".transcript.json" : ".json" }
}

/// Where one shoot lives: its root folder and the sidecar package inside it. The
/// package may not exist yet when the shoot has only ever been kept in the shadow.
public struct ShootLocation: Equatable, Sendable {
    public var root: URL
    public var sidecar: URL
    public var shootId: UUID
    public init(root: URL, sidecar: URL, shootId: UUID) { self.root = root; self.sidecar = sidecar; self.shootId = shootId }
}

/// A shoot as read, with where it came from.
public struct OpenedShoot: Equatable, Sendable {
    public var shoot: Shoot
    public var location: ShootLocation
    /// Set when the shadow holds an older revision than the drive: another Mac changed the
    /// shoot while this one kept changes of its own. The UI asks which to keep; it never merges.
    public var divergentShadowRevision: Int?
    public init(shoot: Shoot, location: ShootLocation, divergentShadowRevision: Int? = nil) {
        self.shoot = shoot; self.location = location; self.divergentShadowRevision = divergentShadowRevision
    }
}

public enum ShootStoreError: LocalizedError, Equatable {
    /// The manifest on disk is newer than the one being saved.
    case staleRevision(onDisk: Int, loaded: Int)
    /// The drive's copy moved on while this Mac kept its own changes in the shadow.
    case divergedShadow(sidecarRevision: Int, shadowRevision: Int)
    /// The folder has no `.cuttingroom` package (and no shadow copy).
    case noShoot
    case alreadyExists(String)
    case multipleSidecars([String])
    public var errorDescription: String? {
        switch self {
        case .staleRevision: "This shoot was changed on another Mac or by another window. Reopen it to see the latest."
        case .divergedShadow: "This shoot was changed on the drive while this Mac kept changes of its own. Choose which copy to keep."
        case .noShoot: "This folder has no CutGood footage index yet."
        case let .alreadyExists(name): "This folder already holds a shoot (\(name)). Open it instead."
        case let .multipleSidecars(names): "This folder holds more than one shoot: \(names.joined(separator: ", ")). Keep one and try again."
        }
    }
}

/// How a clip's file stands right now (§2.3).
public enum ClipMediaStatus: Equatable, Sendable {
    /// Found and, when probed, its size and fingerprint match.
    case available(URL)
    /// The drive is absent or the file is not at its path.
    case offline
    /// A file is there but it is not the clip that was catalogued. Playback and handoff refuse it.
    case changed(String)
    /// Found at the scanned size but never probed, so there is no fingerprint to check yet.
    case unprobed
    public var url: URL? { if case let .available(url) = self { return url }; return nil }
    public var isUsable: Bool { url != nil }
}

/// How a shoot root was found.
public struct ResolvedShootRoot: Equatable, Sendable {
    public enum Method: String, Sendable { case bookmark, path, volume }
    public var url: URL
    public var method: Method
    /// The bookmark no longer points straight at the folder; record a new one.
    public var needsNewBookmark: Bool
}

/// A mounted volume, as far as relocation needs one.
public struct MountedVolume: Equatable, Sendable {
    public var uuid: String
    public var url: URL
    public init(uuid: String, url: URL) { self.uuid = uuid; self.url = url }
}

/// Copies of a store share one gate: a background manifest save may migrate the
/// shadow directory, so sidecar writes/read-modify operations must not interleave.
private final class ShootStoreGate: @unchecked Sendable {
    let lock = NSRecursiveLock()
    /// Set on the thread doing the gate's work, so calls nested in it do not take the gate again.
    var key: String { "CutGoodShootGate-\(ObjectIdentifier(self).hashValue)" }
}

public struct ShootStore: Sendable {
    private let gate = ShootStoreGate()
    public static let packageExtension = "cuttingroom"
    public static let manifestName = "shoot.json"
    public static let manifestByteLimit = 32 * 1024 * 1024
    /// Per-id files hold transcripts of up to 200,000 words.
    public static let fileByteLimit = 64 * 1024 * 1024
    public static let defaultThresholdsVersion = "cutgood.shoot.thresholds.v1"

    /// `<app support>/CutGood/CuttingRoom/shadow`; each shoot gets `<shadowRoot>/<shootId>/`.
    /// Nil disables the shadow, so a read-only drive is an error.
    public var shadowRoot: URL?
    /// Tests: fail every write under a sidecar as a read-only volume would, even as root.
    var simulateReadOnlySidecar = false

    public init(shadowRoot: URL?) { self.shadowRoot = shadowRoot }

    /// Every operation runs through the gate, and on a drive through `DriveHealth`: a drive that
    /// stops answering throws `DriveHealth.NotResponding` after its patience, instead of keeping
    /// the caller (often the main thread) and the gate waiting for good.
    private func guarded<T>(_ url: URL, _ body: @escaping () throws -> T) throws -> T {
        let key = gate.key
        if Thread.current.threadDictionary[key] != nil { return try body() }
        gate.lock.lock(); defer { gate.lock.unlock() }
        return try DriveHealth.shared.perform(touching: url) {
            Thread.current.threadDictionary[key] = true
            defer { Thread.current.threadDictionary[key] = nil }
            return try body()
        }
    }

    public func shadowDirectory(for shootId: UUID) -> URL? {
        shadowRoot?.appendingPathComponent(shootId.uuidString.lowercased(), isDirectory: true)
    }
    public func hasShadow(for shootId: UUID) -> Bool {
        shadowDirectory(for: shootId).map { KnownShoot.isDirectory($0) } ?? false
    }

    // MARK: Scan and create

    /// Directory listings only; see `ShootScanner.scan`.
    public static func scan(root: URL, limit: Int = ShootScanner.clipLimit) throws -> ShootScan { try ShootScanner.scan(root, limit: limit) }

    /// The shoot's package inside `root`, if there is one. Two packages are refused rather than guessed between.
    public static func locateSidecar(in root: URL) throws -> URL? {
        let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey]
        let packages = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles]).filter { url in
            guard url.pathExtension.lowercased() == packageExtension, let values = try? url.resourceValues(forKeys: Set(keys)) else { return false }
            return values.isDirectory == true && values.isSymbolicLink != true
        }.sorted { $0.lastPathComponent < $1.lastPathComponent }
        guard packages.count <= 1 else { throw ShootStoreError.multipleSidecars(packages.map(\.lastPathComponent)) }
        // Directory enumeration may canonicalize /var to /private/var. Preserve
        // the caller's root spelling after checking the discovered entry itself.
        return packages.first.map { root.appendingPathComponent($0.lastPathComponent, isDirectory: true) }
    }

    /// `<name>.cuttingroom`, with anything a file name cannot hold replaced. The package keeps
    /// this name if the shoot is renamed later; it is found by extension, not by name.
    public static func packageName(for name: String) -> String {
        var base = name.trimmingCharacters(in: .whitespacesAndNewlines)
            .map { "/:\\\0".contains($0) || $0.isNewline ? "-" : String($0) }.joined()
        while base.hasPrefix(".") { base.removeFirst() }
        base = String(base.prefix(120)).trimmingCharacters(in: .whitespaces)
        return (base.isEmpty ? "Shoot" : base) + "." + packageExtension
    }

    /// Where the root folder is now, recorded for finding it again: a bookmark, its volume and its path.
    public static func rootRecord(for root: URL) -> ShootRoot {
        let volume = ReferencedSource.volumeIdentity(of: root)
        return ShootRoot(volumeUUID: volume.uuid, volumeName: volume.name,
                         rootBookmark: try? ReferencedSource.makeBookmark(url: root), rootPathHint: root.standardizedFileURL.path)
    }

    /// The shoot a scan describes, not yet written: cameras in scan order and a new stable id per clip.
    public static func makeShoot(root: URL, name: String, scan: ShootScan, thresholdsVersion: String = defaultThresholdsVersion) -> Shoot {
        var cameras: [CameraGroup] = [], clips: [ShootClip] = []
        for (order, camera) in scan.cameras.prefix(Shoot.clipLimit).enumerated() {
            let group = CameraGroup(id: UUID().uuidString, name: camera.name, relativePath: camera.relativePath, sortOrder: order)
            cameras.append(group)
            clips += camera.clips.map(clip(for: group))
        }
        return Shoot(name: name, root: rootRecord(for: root), cameras: cameras, clips: Array(clips.prefix(Shoot.clipLimit)), thresholdsVersion: thresholdsVersion)
    }

    static func clip(for camera: CameraGroup) -> (ShootScannedClip) -> ShootClip {
        { ShootClip(id: UUID().uuidString, cameraId: camera.id, relativePath: $0.relativePath, filename: $0.filename, byteSize: $0.byteSize, modifiedAt: $0.modified) }
    }

    /// Create the sidecar for a scanned folder. Called only when the user clicks Create shoot:
    /// scanning and the ingest sheet write nothing. Falls back to the shadow on a read-only drive.
    public func create(root: URL, name: String, scan: ShootScan, thresholdsVersion: String = ShootStore.defaultThresholdsVersion,
                       project: ShootProjectLink? = nil) throws -> OpenedShoot {
        try guarded(root) {
            try Contract.require(KnownShoot.isDirectory(root), "Choose a folder, not a file.")
            if let existing = try Self.locateSidecar(in: root) { throw ShootStoreError.alreadyExists(existing.lastPathComponent) }
            var shoot = Self.makeShoot(root: root, name: name, scan: scan, thresholdsVersion: thresholdsVersion)
            shoot.project = project
            try shoot.validate()
            let location = ShootLocation(root: root, sidecar: root.appendingPathComponent(Self.packageName(for: name), isDirectory: true), shootId: shoot.shootId)
            return OpenedShoot(shoot: try save(shoot, at: location, expectedRevision: 0), location: location)
        }
    }

    // MARK: Load and save

    /// Open a shoot from its root folder or from the `.cuttingroom` package itself. The sidecar
    /// and this Mac's shadow are both read and the higher revision wins (the sidecar on a tie).
    /// `shootId` (from the app index) finds a shoot that has only ever been kept in the shadow.
    public func load(_ url: URL, shootId: UUID? = nil) throws -> OpenedShoot {
        try guarded(url) {
            let isPackage = url.pathExtension.lowercased() == Self.packageExtension
            let root = isPackage ? url.deletingLastPathComponent() : url
            let sidecar = isPackage ? url : try Self.locateSidecar(in: root)
            let fromSidecar = try sidecar.flatMap { try Self.readManifest(in: $0) }
            guard let id = fromSidecar?.shootId ?? shootId else { throw ShootStoreError.noShoot }
            let fromShadow = try shadowDirectory(for: id).flatMap { try Self.readManifest(in: $0) }
            guard fromSidecar != nil || fromShadow != nil else { throw ShootStoreError.noShoot }
            let name = fromSidecar?.name ?? fromShadow?.name ?? ""
            let location = ShootLocation(root: root, sidecar: sidecar ?? root.appendingPathComponent(Self.packageName(for: name), isDirectory: true), shootId: id)
            if var shadowed = fromShadow, shadowed.revision > (fromSidecar?.revision ?? -1) {
                shadowed.storage = .shadowed
                return OpenedShoot(shoot: shadowed, location: location)
            }
            var shoot = fromSidecar!
            shoot.storage = hasShadow(for: id) ? .shadowed : .sidecar
            let divergent = fromShadow.flatMap { $0.revision < shoot.revision ? $0.revision : nil }
            return OpenedShoot(shoot: shoot, location: location, divergentShadowRevision: divergent)
        }
    }

    /// Save the manifest atomically, sorted keys, fsynced. `expectedRevision` is the revision
    /// that was loaded (default: `shoot.revision`); a newer one on disk means another Mac or
    /// window saved since, and the save is refused. Returns the shoot as written, with its
    /// revision bumped and `storage` saying where it went: the sidecar, or the shadow when the
    /// drive refused the write.
    public func save(_ shoot: Shoot, at location: ShootLocation, expectedRevision: Int? = nil) throws -> Shoot {
        try guarded(location.root) {
            let expected = expectedRevision ?? shoot.revision
            var next = shoot
            next.revision = expected + 1; next.modifiedAt = Date(); next.modifiedBy = Self.hostName
            try Contract.require(next.shootId == location.shootId, "This shoot does not belong at that location.")
            try next.validate()
            let onDisk = try revisionOnDisk(location)
            guard onDisk <= expected else { throw ShootStoreError.staleRevision(onDisk: onDisk, loaded: expected) }
            // A shadow holds the latest per-clip files too: move it all back before writing the
            // drive, or keep writing the shadow while the drive stays read-only.
            if try migrateShadow(location) != .stillReadOnly {
                do {
                    next.storage = .sidecar
                    try writeManifest(next, in: location.sidecar, sidecar: true)
                    return next
                } catch where Self.isPermissionFailure(error) && shadowRoot != nil {}
            }
            guard let shadow = shadowDirectory(for: location.shootId) else { throw CoreError.invalid("The shoot’s drive is read-only.") }
            next.storage = .shadowed
            try writeManifest(next, in: shadow, sidecar: false)
            return next
        }
    }

    public enum MigrationResult: Equatable, Sendable { case nothingToMigrate, migrated, stillReadOnly }

    /// Copy this Mac's shadow into the sidecar and clear it. The manifest is written last, so an
    /// interrupted migration leaves the shadow intact and newer. Refuses when the drive's copy
    /// moved on meanwhile (`divergedShadow`); the user chooses, nothing is merged.
    @discardableResult
    public func migrateShadow(_ location: ShootLocation) throws -> MigrationResult {
        try guarded(location.root) {
            guard let shadow = shadowDirectory(for: location.shootId), KnownShoot.isDirectory(shadow) else { return .nothingToMigrate }
            let shadowShoot = try Self.readManifest(in: shadow)
            if let shadowShoot, let driveShoot = try Self.readManifest(in: location.sidecar), driveShoot.revision > shadowShoot.revision {
                throw ShootStoreError.divergedShadow(sidecarRevision: driveShoot.revision, shadowRevision: shadowShoot.revision)
            }
            do {
                try prepare(location.sidecar)
                let files = (FileManager.default.enumerator(at: shadow, includingPropertiesForKeys: [.isRegularFileKey])?.allObjects as? [URL] ?? [])
                for file in files where (try? file.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true {
                    guard let relative = ShootScanner.relativePath(of: file, under: shadow), relative != Self.manifestName else { continue }
                    try write(Data(contentsOf: file), to: location.sidecar.appendingPathComponent(relative), sidecar: true)
                }
                if var shadowShoot {
                    shadowShoot.storage = .sidecar
                    try writeManifest(shadowShoot, in: location.sidecar, sidecar: true)
                }
            } catch where Self.isPermissionFailure(error) { return .stillReadOnly }
            try FileManager.default.removeItem(at: shadow)
            return .migrated
        }
    }

    /// The highest revision written for this shoot, on the drive or in the shadow; 0 when none.
    public func revisionOnDisk(_ location: ShootLocation) throws -> Int {
        try guarded(location.root) {
            let drive = try Self.readManifest(in: location.sidecar)?.revision ?? 0
            let shadow = try shadowDirectory(for: location.shootId).flatMap { try Self.readManifest(in: $0) }?.revision ?? 0
            return max(drive, shadow)
        }
    }

    /// Decode and validate `shoot.json` in a package; nil when there is none. Size-capped like
    /// `TakeLibrary.readManifest`, and never touches media.
    public static func readManifest(in package: URL) throws -> Shoot? {
        let manifest = package.appendingPathComponent(manifestName)
        guard FileManager.default.fileExists(atPath: manifest.path) else { return nil }
        let values = try manifest.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey])
        try Contract.require(values.isRegularFile == true && values.isSymbolicLink != true, "The shoot manifest is missing.")
        let size = values.fileSize ?? 0
        try Contract.require(size > 0 && size <= manifestByteLimit, "The shoot manifest is missing or exceeds 32 MiB.")
        let shoot = try JSONDecoder().decode(Shoot.self, from: Data(contentsOf: manifest))
        try Contract.require(shoot.schemaVersion == Shoot.schemaVersion, "This shoot was written by a newer CutGood.")
        try shoot.validate()
        return shoot
    }

    static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]; return encoder
    }

    private func writeManifest(_ shoot: Shoot, in package: URL, sidecar: Bool) throws {
        let data = try Self.encoder().encode(shoot)
        try Contract.require(data.count <= Self.manifestByteLimit, "The shoot manifest would exceed 32 MiB.")
        try prepare(package, sidecar: sidecar)
        try write(data, to: package.appendingPathComponent(Self.manifestName), sidecar: sidecar)
    }

    /// Create the package and its folders; exports and cache included so the layout is legible.
    private func prepare(_ package: URL, sidecar: Bool = true) throws {
        if sidecar && simulateReadOnlySidecar { throw CocoaError(.fileWriteVolumeReadOnly) }
        // The shoot root must already exist. A queued save after an unplug or
        // folder move must never recreate the missing root with a partial package.
        try prepareDirectory(package, sidecar: sidecar)
        for folder in ShootFolder.allCases {
            try prepareDirectory(package.appendingPathComponent(folder.rawValue, isDirectory: true), sidecar: sidecar)
        }
    }

    private func prepareDirectory(_ directory: URL, sidecar: Bool) throws {
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: !sidecar)
        } catch {
            // Non-recursive mkdir reports EEXIST for an existing directory. Treat
            // only that usable directory as prepared; a missing parent still fails.
            var isDirectory = ObjCBool(false)
            guard FileManager.default.fileExists(atPath: directory.path, isDirectory: &isDirectory), isDirectory.boolValue else { throw error }
        }
    }

    /// `ProjectStore.save`'s write: atomic replace, flush the file, then fsync the directory entry.
    private func write(_ data: Data, to url: URL, sidecar: Bool) throws {
        if sidecar && simulateReadOnlySidecar { throw CocoaError(.fileWriteVolumeReadOnly) }
        let directory = url.deletingLastPathComponent()
        try prepareDirectory(directory, sidecar: sidecar)
        try data.write(to: url, options: .atomic)
        let file = try FileHandle(forWritingTo: url)
        defer { try? file.close() }
        try file.synchronize()
        let descriptor = Darwin.open(directory.path, O_RDONLY)
        guard descriptor >= 0 else { throw POSIXError(.EIO) }
        defer { Darwin.close(descriptor) }
        guard Darwin.fsync(descriptor) == 0 else { throw POSIXError(.EIO) }
    }

    /// EACCES, EPERM and EROFS, however Foundation wrapped them.
    static func isPermissionFailure(_ error: Error) -> Bool {
        let error = error as NSError
        if error.domain == NSPOSIXErrorDomain, [Int(EACCES), Int(EPERM), Int(EROFS)].contains(error.code) { return true }
        if error.domain == NSCocoaErrorDomain, [CocoaError.fileWriteNoPermission.rawValue, CocoaError.fileWriteVolumeReadOnly.rawValue,
                                                 CocoaError.fileReadNoPermission.rawValue].contains(error.code) { return true }
        return (error.userInfo[NSUnderlyingErrorKey] as? Error).map(isPermissionFailure) ?? false
    }

    /// This Mac's name for `modifiedBy`; `gethostname` never waits on DNS the way `ProcessInfo.hostName` can.
    public static let hostName: String = {
        var buffer = [CChar](repeating: 0, count: 256)
        guard gethostname(&buffer, buffer.count) == 0 else { return "Mac" }
        let name = String(cString: buffer)
        return name.isEmpty ? "Mac" : name
    }()

    // MARK: Per-id files

    /// `<folder>/<id><suffix>`. Ids are `Contract.identifier`s (letters, digits, `_ . : -`, no
    /// slash, never starting with a dot), so a hostile id cannot leave the folder.
    static func relativePath(_ folder: ShootFolder, id: String) throws -> String {
        try Contract.require(Contract.identifier(id) && !id.contains(".."), "Invalid shoot file id.")
        return folder.rawValue + "/" + id + folder.fileSuffix
    }

    /// Write one per-id file (a transcript, attempt state, analysis or cut). While a shadow
    /// exists it takes every write, so it stays the newest copy until migrated; otherwise the
    /// sidecar, falling back to the shadow on a read-only drive. Returns where it went: on
    /// `.shadowed` the caller should save the manifest too, so the shoot is marked shadowed.
    @discardableResult
    public func writeData(_ data: Data, _ folder: ShootFolder, id: String, at location: ShootLocation) throws -> Shoot.Storage {
        try guarded(location.root) {
            let relative = try Self.relativePath(folder, id: id)
            try Contract.require(data.count <= Self.fileByteLimit, "The shoot file would exceed 64 MiB.")
            let shadow = shadowDirectory(for: location.shootId)
            if let shadow, KnownShoot.isDirectory(shadow) {
                try write(data, to: shadow.appendingPathComponent(relative), sidecar: false); return .shadowed
            }
            do { try write(data, to: location.sidecar.appendingPathComponent(relative), sidecar: true); return .sidecar }
            catch where Self.isPermissionFailure(error) && shadow != nil {
                try write(data, to: shadow!.appendingPathComponent(relative), sidecar: false); return .shadowed
            }
        }
    }

    @discardableResult
    public func write<T: Encodable>(_ value: T, _ folder: ShootFolder, id: String, at location: ShootLocation) throws -> Shoot.Storage {
        try writeData(try Self.encoder().encode(value), folder, id: id, at: location)
    }

    /// The shadow's copy when there is one (it is always the newer), else the sidecar's; nil when neither exists.
    public func readData(_ folder: ShootFolder, id: String, at location: ShootLocation) throws -> Data? {
        try guarded(location.root) {
            let relative = try Self.relativePath(folder, id: id)
            let candidates = [shadowDirectory(for: location.shootId), location.sidecar].compactMap { $0?.appendingPathComponent(relative) }
            guard let url = candidates.first(where: { FileManager.default.fileExists(atPath: $0.path) }) else { return nil }
            let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            try Contract.require(size <= Self.fileByteLimit, "The shoot file exceeds 64 MiB.")
            return try Data(contentsOf: url)
        }
    }

    public func read<T: Decodable>(_ type: T.Type, _ folder: ShootFolder, id: String, at location: ShootLocation) throws -> T? {
        try readData(folder, id: id, at: location).map { try JSONDecoder().decode(T.self, from: $0) }
    }

    /// Ids with a file in `folder`, in the sidecar or the shadow, sorted.
    public func ids(in folder: ShootFolder, at location: ShootLocation) -> [String] {
        (try? guarded(location.root) {
            var ids = Set<String>()
            for base in [shadowDirectory(for: location.shootId), location.sidecar].compactMap({ $0 }) {
                let names = (try? FileManager.default.contentsOfDirectory(atPath: base.appendingPathComponent(folder.rawValue).path)) ?? []
                for name in names where name.hasSuffix(folder.fileSuffix) {
                    let id = String(name.dropLast(folder.fileSuffix.count))
                    if (try? Self.relativePath(folder, id: id)) != nil { ids.insert(id) }
                }
            }
            return ids.sorted()
        }) ?? []
    }

    // MARK: Rescan

    // MARK: Relocation

    /// Every mounted volume that reports a UUID. Empty off macOS.
    public static func mountedVolumes() -> [MountedVolume] {
        #if os(macOS)
        // A drive that is not responding is skipped: asking it for its UUID would wait for good.
        let urls = (FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: nil, options: [.skipHiddenVolumes]) ?? [])
            .filter { DriveHealth.shared.isResponding($0) }
        return urls.compactMap { url in
            (try? url.resourceValues(forKeys: [.volumeUUIDStringKey]))?.volumeUUIDString.map { MountedVolume(uuid: $0, url: url) }
        }
        #else
        return []
        #endif
    }

    /// Find the shoot root (§2.3): its bookmark; else the path it was last seen at, unless that
    /// path is now on a different volume; else a mounted volume with the recorded UUID, joined
    /// with the old path below its mount point (the drive remounted as "SSD 1").
    /// Nil means offline. `volumes` defaults to the mounted volumes.
    public static func resolveRoot(_ root: ShootRoot, volumes: [MountedVolume]? = nil) -> ResolvedShootRoot? {
        if let bookmark = root.rootBookmark, let resolved = ReferencedSource.resolveBookmark(bookmark), KnownShoot.isDirectory(resolved.url) {
            let moved = resolved.url.resolvingSymlinksInPath().path != URL(fileURLWithPath: root.rootPathHint).resolvingSymlinksInPath().path
            return ResolvedShootRoot(url: resolved.url, method: .bookmark, needsNewBookmark: resolved.stale || moved)
        }
        let hint = URL(fileURLWithPath: root.rootPathHint, isDirectory: true)
        if KnownShoot.isDirectory(hint) {
            let uuid = ReferencedSource.volumeIdentity(of: hint).uuid
            if root.volumeUUID == nil || uuid == nil || uuid == root.volumeUUID {
                return ResolvedShootRoot(url: hint, method: .path, needsNewBookmark: root.rootBookmark != nil)
            }
        }
        guard let uuid = root.volumeUUID else { return nil }
        let parts = hint.standardizedFileURL.pathComponents.filter { $0 != "/" }
        for volume in (volumes ?? mountedVolumes()) where volume.uuid == uuid {
            // At most the old mount point's two components (`Volumes/SSD`) are dropped, so a
            // same-named folder elsewhere on the drive is never mistaken for the shoot.
            for drop in 0..<min(parts.count, 3) {
                let candidate = parts.dropFirst(drop).reduce(volume.url) { $0.appendingPathComponent($1, isDirectory: true) }
                if KnownShoot.isDirectory(candidate) { return ResolvedShootRoot(url: candidate, method: .volume, needsNewBookmark: true) }
            }
        }
        return nil
    }

    /// A clip's file under `root`. Paths are relative and validated; a symlink that points out
    /// of the root is not followed.
    public static func mediaURL(of clip: ShootClip, root: URL) -> URL? {
        guard DriveHealth.shared.isResponding(root) else { return nil }
        guard !clip.relativePath.split(separator: "/").contains(".."), !clip.relativePath.hasPrefix("/") else { return nil }
        let url = root.appendingPathComponent(clip.relativePath)
        let base = root.resolvingSymlinksInPath().standardizedFileURL.path + "/"
        return url.resolvingSymlinksInPath().standardizedFileURL.path.hasPrefix(base) ? url : nil
    }

    /// How a clip stands against the file on disk now. A missing root or file is offline; a size
    /// mismatch is `changed`; an unprobed clip at its scanned size is `unprobed`; a probed one is
    /// available only when its fingerprint matches (2 MiB read, so run it off the main actor).
    /// Nothing is ever re-identified by filename. Without `verifyFingerprint` a size match is
    /// taken on trust, for listing rows quickly.
    public static func mediaStatus(of clip: ShootClip, root: URL?, verifyFingerprint: Bool = true) -> ClipMediaStatus {
        guard let root, DriveHealth.shared.isResponding(root), let url = mediaURL(of: clip, root: root),
              let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]), values.isRegularFile == true else { return .offline }
        let size = Int64(values.fileSize ?? 0)
        let expected = clip.source?.byteSize ?? clip.byteSize
        guard size == expected else {
            return .changed("\(clip.filename) is a different size than when it was catalogued. It is not the same file; CutGood will not use it in its place.")
        }
        guard let source = clip.source else { return .unprobed }
        guard verifyFingerprint else { return .available(url) }
        guard let fingerprint = try? ReferencedSource.fingerprint(of: url, byteSize: size) else {
            return .changed("\(clip.filename) could not be read to confirm it is the same file.")
        }
        return fingerprint == source.fingerprint ? .available(url)
            : .changed("\(clip.filename) has changed since it was catalogued. It is not the same file; CutGood will not use it in its place.")
    }
}
