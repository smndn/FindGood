import Foundation
import Darwin

// Video projects on this Mac (VIDEO_PROJECT_DESIGN.md §7):
//
//   <app support>/CutGood/Videos/<Name>.cutgoodvideo/
//     video.json          cutgood.video.v1, the manifest (scripts are inline)
//     recordings/         voiceover take packages and dragged-in audio (Phase 2)
//     animations/         finished animations (Phase 6)
//     overlay/            per voiceover segment: beats, hunts, options and picks (Phase 3)
//     cache/              rebuildable; never required
//     Reels/              the video's reels, each a video package of its own (`ReelStore`)
//
// `Videos` sits beside the take library (`CutGood/Projects`) and `CuttingRoom`, so
// `CUTGOOD_LIBRARY_DIR` isolates it the same way. Videos are listed by scanning that folder:
// manifests are small, and a scan cannot disagree with what is on disk the way an index can.
// Nothing here resolves a shoot root or reads footage: a video opens with every drive unplugged.

/// The folders inside a video package, created with it so the layout is legible.
public enum VideoPackageFolder: String, CaseIterable, Sendable {
    case recordings, animations, overlay, cache
}

/// A video as read, with the package it came from.
public struct OpenedVideo: Equatable, Sendable {
    public var video: VideoProject
    public var package: URL
    public init(video: VideoProject, package: URL) { self.video = video; self.package = package }
}

public enum VideoProjectStoreError: LocalizedError, Equatable {
    /// The manifest on disk is newer than the one being saved.
    case staleRevision(onDisk: Int, loaded: Int)
    /// The folder holds no `video.json`: never a video, or it was deleted.
    case noVideo
    /// The package holds a different video than the one being saved.
    case differentVideo
    /// A video with this id is already in the library.
    case alreadyExists(String)
    public var errorDescription: String? {
        switch self {
        case .staleRevision: "This video was changed in another window or on another Mac. Reopen it to see the latest."
        case .noVideo: "This folder holds no CutGood video."
        case .differentVideo: "This folder holds a different video."
        case let .alreadyExists(name): "This video is already in the library as “\(name)”."
        }
    }
}

/// One package whose manifest decoded and validated.
public struct VideoEntry: Equatable, Sendable, Identifiable {
    public var package: URL
    public var video: VideoProject
    public var id: String { video.id }
    public init(package: URL, video: VideoProject) { self.package = package; self.video = video }
}

public struct VideoScanIssue: Equatable, Sendable {
    public var package: URL
    public var message: String
}

public struct VideoScan: Equatable, Sendable {
    public var entries: [VideoEntry] = []
    public var issues: [VideoScanIssue] = []
    /// More packages exist than the scan limit; the rest are not listed.
    public var truncated = false
    public func entry(id: String) -> VideoEntry? { entries.first { $0.id == id } }
}

/// Copies of a store share one gate, so two saves cannot both commit the same revision.
private final class VideoProjectStoreGate: @unchecked Sendable {
    let lock = NSRecursiveLock()
}

public struct VideoProjectStore: Sendable {
    private let gate = VideoProjectStoreGate()
    public static let packageExtension = "cutgoodvideo"
    public static let manifestName = "video.json"
    public static let folderName = "Videos"
    public static let manifestByteLimit = 32 * 1024 * 1024
    public static let defaultScanLimit = 500

    /// The `Videos` folder. Created on the first `create`, never by reading.
    public var root: URL
    public init(root: URL) { self.root = root }

    /// `Videos` beside the take library folder (`LibraryLocation.root`), as `CuttingRoom` is.
    public static func root(besideTakeLibrary library: URL) -> URL {
        library.deletingLastPathComponent().appendingPathComponent(folderName, isDirectory: true)
    }

    /// `<name>.cutgoodvideo`, with anything a file name cannot hold replaced. The package keeps
    /// this name if the video is renamed; videos are found by scanning, not by name.
    public static func packageName(for name: String) -> String {
        var base = name.trimmingCharacters(in: .whitespacesAndNewlines)
            .map { "/:\\\0".contains($0) || $0.isNewline ? "-" : String($0) }.joined()
        while base.hasPrefix(".") { base.removeFirst() }
        base = String(base.prefix(120)).trimmingCharacters(in: .whitespaces)
        return (base.isEmpty ? "Video" : base) + "." + packageExtension
    }

    // MARK: Create, open, save

    /// A new, empty video.
    public func create(name: String, format: VideoFormat = .youTube) throws -> OpenedVideo {
        try create(VideoProject(name: name, format: format))
    }

    /// Write a new package for `video` (one made by `VideoProject.fromShoot`, say). The folder is
    /// named after the video, numbered when the name is taken; an existing package is never reused.
    public func create(_ video: VideoProject) throws -> OpenedVideo {
        gate.lock.lock(); defer { gate.lock.unlock() }
        try video.validate()
        if let existing = list().entry(id: video.id) { throw VideoProjectStoreError.alreadyExists(existing.video.name) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let name = Self.packageName(for: video.name)
        let stem = String(name.dropLast(Self.packageExtension.count + 1))
        var package = root.appendingPathComponent(name, isDirectory: true), number = 1
        while FileManager.default.fileExists(atPath: package.path) {
            number += 1
            package = root.appendingPathComponent("\(stem) \(number).\(Self.packageExtension)", isDirectory: true)
        }
        try FileManager.default.createDirectory(at: package, withIntermediateDirectories: false)
        for folder in VideoPackageFolder.allCases {
            try FileManager.default.createDirectory(at: package.appendingPathComponent(folder.rawValue, isDirectory: true), withIntermediateDirectories: true)
        }
        var next = video
        next.revision = 1; next.modifiedAt = Date(); next.modifiedBy = ShootStore.hostName
        try writeManifest(next, in: package)
        return OpenedVideo(video: next, package: package)
    }

    // MARK: List

    /// Bounded scan of `Videos`: at most `limit` packages (symlinks and hidden entries skipped),
    /// one size-capped manifest each. A missing folder is an empty list. A second package with the
    /// same video id (a Finder copy) is reported as an issue, not listed twice.
    public func list(limit: Int = defaultScanLimit) -> VideoScan {
        gate.lock.lock(); defer { gate.lock.unlock() }
        let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey]
        guard let children = try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles]) else { return VideoScan() }
        let packages = children.filter { url in
            guard url.pathExtension.lowercased() == Self.packageExtension, let values = try? url.resourceValues(forKeys: Set(keys)) else { return false }
            return values.isDirectory == true && values.isSymbolicLink != true
        }.sorted { $0.lastPathComponent < $1.lastPathComponent }
        var scan = VideoScan(truncated: packages.count > max(0, limit))
        var seen: [String: URL] = [:]
        for directory in packages.prefix(max(0, limit)) {
            // Keep the caller's spelling of the root (`/var`, not `/private/var`).
            let package = root.appendingPathComponent(directory.lastPathComponent, isDirectory: true)
            do {
                guard let video = try Self.readManifest(in: package) else { throw VideoProjectStoreError.noVideo }
                if let first = seen[video.id] {
                    scan.issues.append(VideoScanIssue(package: package, message: "A copy of the video in “\(first.lastPathComponent)”. Remove one of them."))
                    continue
                }
                seen[video.id] = package
                scan.entries.append(VideoEntry(package: package, video: video))
            } catch { scan.issues.append(VideoScanIssue(package: package, message: error.localizedDescription)) }
        }
        scan.entries.sort { a, b in
            let order = a.video.name.localizedCaseInsensitiveCompare(b.video.name)
            return order == .orderedSame ? a.package.path < b.package.path : order == .orderedAscending
        }
        return scan
    }

    // MARK: Remove

    // MARK: Reading and writing

    /// Decode and validate `video.json` in a package; nil when there is none. Size-capped like
    /// `ShootStore.readManifest`.
    public static func readManifest(in package: URL) throws -> VideoProject? {
        let manifest = package.appendingPathComponent(manifestName)
        guard FileManager.default.fileExists(atPath: manifest.path) else { return nil }
        let values = try manifest.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey])
        try Contract.require(values.isRegularFile == true && values.isSymbolicLink != true, "The video manifest is missing.")
        let size = values.fileSize ?? 0
        try Contract.require(size > 0 && size <= manifestByteLimit, "The video manifest is missing or exceeds 32 MiB.")
        return try JSONDecoder().decode(VideoProject.self, from: Data(contentsOf: manifest))
    }

    /// Pretty, sorted and with plain slashes, so `video.json` diffs and reads well.
    public static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]; return encoder
    }

    private func writeManifest(_ video: VideoProject, in package: URL) throws {
        let data = try Self.encoder().encode(video)
        try Contract.require(data.count <= Self.manifestByteLimit, "The video manifest would exceed 32 MiB.")
        let url = package.appendingPathComponent(Self.manifestName)
        // `ShootStore`'s write: atomic replace, flush the file, then fsync the directory entry.
        try data.write(to: url, options: .atomic)
        let file = try FileHandle(forWritingTo: url)
        defer { try? file.close() }
        try file.synchronize()
        let descriptor = Darwin.open(package.path, O_RDONLY)
        guard descriptor >= 0 else { throw POSIXError(.EIO) }
        defer { Darwin.close(descriptor) }
        guard Darwin.fsync(descriptor) == 0 else { throw POSIXError(.EIO) }
    }
}
