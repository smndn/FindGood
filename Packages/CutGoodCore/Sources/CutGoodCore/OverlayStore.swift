import Foundation
import CryptoKit
import Darwin

/// Where a voiceover segment's overlay lives in a video package, and reading and writing it
/// (`overlay.json`, `OverlayState`). The layout is in Overlay.swift.
public enum OverlayStore {
    public static let stateName = "overlay.json"
    /// `overlay/<segmentId>/sounds/`: the moments' sound effects, as the library sent them (`OverlayMoments`).
    public static let soundsName = "sounds"
    public static let stateByteLimit = 32 * 1024 * 1024

    // MARK: Paths

    /// `overlay/<segmentId>`, relative to the video package.
    public static func relativeFolder(segmentId: String) -> String { "\(VideoPackageFolder.overlay.rawValue)/\(segmentId)" }
    public static func folder(segmentId: String, in videoPackage: URL) -> URL {
        videoPackage.appendingPathComponent(relativeFolder(segmentId: segmentId), isDirectory: true)
    }
    public static func stateURL(segmentId: String, in videoPackage: URL) -> URL {
        folder(segmentId: segmentId, in: videoPackage).appendingPathComponent(stateName)
    }

    // MARK: Reading and writing

    /// Decode and validate `overlay.json`; nil when there is none.
    public static func read(segmentId: String, in videoPackage: URL) throws -> OverlayState? {
        let url = stateURL(segmentId: segmentId, in: videoPackage)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let values = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey])
        try Contract.require(values.isRegularFile == true && values.isSymbolicLink != true, "The overlay record is missing.")
        let size = values.fileSize ?? 0
        try Contract.require(size > 0 && size <= stateByteLimit, "The overlay record is missing or exceeds 32 MiB.")
        let state = try VoiceoverStore.decoder().decode(OverlayState.self, from: Data(contentsOf: url))
        try Contract.require(state.segmentId == segmentId, "This overlay record belongs to another segment.")
        return state
    }

    /// Write `overlay.json` atomically, sorted keys, fsynced, creating the segment's folder.
    public static func write(_ state: OverlayState, in videoPackage: URL) throws {
        try state.validate()
        let data = try encoder().encode(state)
        try Contract.require(data.count <= stateByteLimit, "The overlay record would exceed 32 MiB.")
        let folder = folder(segmentId: state.segmentId, in: videoPackage)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent(stateName)
        // `VoiceoverStore.write`'s write: atomic replace, flush the file, then fsync the directory entry.
        try data.write(to: url, options: .atomic)
        let file = try FileHandle(forWritingTo: url)
        defer { try? file.close() }
        try file.synchronize()
        let descriptor = Darwin.open(folder.path, O_RDONLY)
        guard descriptor >= 0 else { throw POSIXError(.EIO) }
        defer { Darwin.close(descriptor) }
        guard Darwin.fsync(descriptor) == 0 else { throw POSIXError(.EIO) }
    }

    /// Pretty, sorted, plain slashes and ISO dates, as `voiceover.json`.
    public static func encoder() -> JSONEncoder { VoiceoverStore.encoder() }
}
