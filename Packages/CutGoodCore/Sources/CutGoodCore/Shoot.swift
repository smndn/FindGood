import Foundation

// The Cutting Room's first slice: a shoot is a folder of footage on a drive,
// arranged one top-level folder per camera. Scanning reads directory listings
// only: no media is opened, hashed, copied or written, and nothing is created
// on the drive. What the app remembers about a shoot lives in its own index.

/// One video file found under a shoot root, by its path relative to that root.
public struct ShootScannedClip: Equatable, Sendable, Identifiable, Codable {
    public var id: String { relativePath }
    public var relativePath: String
    public var filename: String
    public var byteSize: Int64
    public var modified: Date?
    public init(relativePath: String, filename: String, byteSize: Int64, modified: Date?) {
        self.relativePath = relativePath; self.filename = filename; self.byteSize = byteSize; self.modified = modified
    }
}

/// One camera: a top-level folder of the shoot, or the files at the root itself.
public struct ShootCamera: Equatable, Sendable, Identifiable, Codable {
    public static let ungroupedName = "Ungrouped"
    public var id: String { relativePath.isEmpty ? "·ungrouped" : relativePath }
    public var name: String
    /// Empty for the files sitting at the shoot root.
    public var relativePath: String
    public var clips: [ShootScannedClip]
    public init(name: String, relativePath: String, clips: [ShootScannedClip]) {
        self.name = name; self.relativePath = relativePath; self.clips = clips
    }
}

public struct ShootScan: Equatable, Sendable {
    public var cameras: [ShootCamera] = []
    /// Files that are not video (sidecars, stills, MXF/BRAW), counted so nothing looks lost.
    public var otherFileCount = 0
    /// A sample of their paths, for the "Not video" list.
    public var otherFiles: [String] = []
    /// More clips existed than the scan limit allowed.
    public var truncated = false
    public init() {}
}

public enum ShootScanner {
    public static let clipLimit = 2_000
    public static let otherFileSampleLimit = 200
    /// The same set the take library imports (`TakeLibrary.videoExtensions`).
    public static var videoExtensions: Set<String> { TakeLibrary.videoExtensions }
    /// Packages CutGood writes itself, and Final Cut's libraries and exports; never footage. A
    /// library dropped in the shoot folder held the shoot's own clips again, and every animation
    /// sent to it, as one more "camera".
    static let ownPackageExtensions: Set<String> = ["cuttingroom", TakeLibrary.packageExtension, "fcpbundle", "fcpxmld"]

    /// Walk `root` without following symlinks or entering hidden entries and packages.
    /// Top-level folders become cameras in name order; each is walked recursively,
    /// because cameras nest their clips (`DCIM/100GOPRO`, `PRIVATE/M4ROOT/CLIP`).
    /// Files at the root itself form an "Ungrouped" camera, listed last.
    public static func scan(_ root: URL, limit: Int = clipLimit) throws -> ShootScan {
        let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey, .isRegularFileKey, .fileSizeKey, .contentModificationDateKey]
        let root = root.standardizedFileURL
        let children = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles])
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        var scan = ShootScan()
        var remaining = max(0, limit)
        var loose: [ShootScannedClip] = []

        func consider(_ url: URL, values: URLResourceValues, relativePath: String, into clips: inout [ShootScannedClip]) {
            guard values.isRegularFile == true, values.isSymbolicLink != true else { return }
            guard videoExtensions.contains(url.pathExtension.lowercased()) else {
                scan.otherFileCount += 1
                if scan.otherFiles.count < otherFileSampleLimit { scan.otherFiles.append(relativePath) }
                return
            }
            guard remaining > 0 else { scan.truncated = true; return }
            remaining -= 1
            clips.append(ShootScannedClip(relativePath: relativePath, filename: url.lastPathComponent,
                                          byteSize: Int64(values.fileSize ?? 0), modified: values.contentModificationDate))
        }

        for child in children {
            guard let values = try? child.resourceValues(forKeys: Set(keys)), values.isSymbolicLink != true else { continue }
            if values.isDirectory == true {
                guard !ownPackageExtensions.contains(child.pathExtension.lowercased()), child.lastPathComponent != CutGoodMedia.folderName else { continue }
                var clips: [ShootScannedClip] = []
                let walker = FileManager.default.enumerator(at: child, includingPropertiesForKeys: keys,
                                                            options: [.skipsHiddenFiles, .skipsPackageDescendants])
                while let url = walker?.nextObject() as? URL {
                    guard let values = try? url.resourceValues(forKeys: Set(keys)) else { continue }
                    if values.isSymbolicLink == true || (values.isDirectory == true && ownPackageExtensions.contains(url.pathExtension.lowercased())) {
                        if values.isDirectory == true { walker?.skipDescendants() }
                        continue
                    }
                    let relative = relativePath(of: url, under: child).map { child.lastPathComponent + "/" + $0 } ?? url.lastPathComponent
                    consider(url, values: values, relativePath: relative, into: &clips)
                }
                clips.sort { $0.relativePath.localizedStandardCompare($1.relativePath) == .orderedAscending }
                if !clips.isEmpty { scan.cameras.append(ShootCamera(name: child.lastPathComponent, relativePath: child.lastPathComponent, clips: clips)) }
            } else {
                consider(child, values: values, relativePath: child.lastPathComponent, into: &loose)
            }
        }
        if !loose.isEmpty { scan.cameras.append(ShootCamera(name: ShootCamera.ungroupedName, relativePath: "", clips: loose)) }
        return scan
    }

    /// `url`'s path below `base`, or nil when it is not inside it.
    static func relativePath(of url: URL, under base: URL) -> String? {
        let parts = url.standardizedFileURL.pathComponents, prefix = base.standardizedFileURL.pathComponents
        guard parts.count > prefix.count, Array(parts.prefix(prefix.count)) == prefix else { return nil }
        return parts.dropFirst(prefix.count).joined(separator: "/")
    }
}

// MARK: - Known shoots

/// A shoot the Mac remembers. `snapshot` is a copy of the last `shoot.json` read or
/// written, so the shoot library can show cards and the detail can list clips with the
/// drive unplugged (§2.4). A shoot that was only scanned, never created, has no snapshot.
public struct KnownShoot: Codable, Equatable, Sendable, Identifiable {
    /// The shoot's `shootId` once it has a sidecar.
    public var id: UUID
    public var name: String
    public var rootPath: String
    public var rootBookmark: Data?
    public var volumeName: String?
    public var volumeUUID: String?
    public var addedAt: Date
    public var lastOpened: Date
    public var cameraNames: [String]
    public var clipCount: Int
    public var byteCount: Int64
    /// The index stores dates to the second, so compare a snapshot by `revision`, never with `==`.
    public var snapshot: Shoot?
    /// `.shadowed` while the drive is read-only and this Mac keeps the changes.
    public var storage: Shoot.Storage

    /// Indexes written before snapshots existed decode with none.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id); name = try c.decode(String.self, forKey: .name)
        rootPath = try c.decode(String.self, forKey: .rootPath); rootBookmark = try c.decodeIfPresent(Data.self, forKey: .rootBookmark)
        volumeName = try c.decodeIfPresent(String.self, forKey: .volumeName); volumeUUID = try c.decodeIfPresent(String.self, forKey: .volumeUUID)
        addedAt = try c.decode(Date.self, forKey: .addedAt); lastOpened = try c.decode(Date.self, forKey: .lastOpened)
        cameraNames = try c.decodeIfPresent([String].self, forKey: .cameraNames) ?? []
        clipCount = try c.decodeIfPresent(Int.self, forKey: .clipCount) ?? 0
        byteCount = try c.decodeIfPresent(Int64.self, forKey: .byteCount) ?? 0
        snapshot = try c.decodeIfPresent(Shoot.self, forKey: .snapshot)
        storage = try c.decodeIfPresent(Shoot.Storage.self, forKey: .storage) ?? .sidecar
    }

    /// False at once on a drive that is not responding, as for one that is away.
    public static func isDirectory(_ url: URL) -> Bool {
        guard DriveHealth.shared.isResponding(url) else { return false }
        var directory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &directory) && directory.boolValue
    }
}
