import AVFoundation
import Foundation

/// The original is always the clip's identity. Its pictures and sound can come from
/// another member of the same recording. Paths are relative to the source root.
public struct Capture360: Codable, Equatable, Sendable {
    public var bundle: CaptureBundle
    /// Which member actually decoded, or nil while waiting for a readable preview.
    public var analysisPath: String?
    /// A replacement LRV can have the same name and size as a broken one.
    var previewModified: Date?

    var previewPaths: [String] {
        bundle.members.filter { $0.role == .preview }.map(\.relativePath)
    }

    /// Folder facts can be searched even when there are no pictures to measure.
    func factsWithoutPreview(source: ClipRecord.Source) -> Facts {
        Facts(version: Facts.currentVersion, camera: source.folders.last ?? "Insta360",
              month: LocalAnalysis.folderMonth(source.folders), day: nil, orientation: .unknown, slowMotion: false,
              routeAirports: PlaceBook.routeAirports(source.folders), gpsPlace: nil, sun: nil, speech: nil, visual: nil,
              capture360: self)
    }

    /// AVFoundation doesn't always recognise the camera's extensions. Both files are MP4
    /// containers, so give it the format directly without renaming or copying the original.
    public static func asset(_ url: URL, options: [String: Any] = [:]) -> AVURLAsset {
        var options = options
        if ["lrv", "insv"].contains(url.pathExtension.lowercased()) {
            options[AVURLAssetOverrideMIMETypeKey] = "video/mp4"
        }
        return AVURLAsset(url: url, options: options)
    }

    /// A missing or undecodable video track can be retried with the next member.
    /// Sheet write failures and cancellation must still reach the caller.
    struct NoPictures: Error {}

    /// Resolve only siblings of the file the app actually located. A mirror may hold
    /// just the primary and a record may still name the original drive.
    func files(beside primary: URL) -> [URL] {
        let folder = primary.deletingLastPathComponent()
        var urls = [primary]
        for member in bundle.members where member.relativePath != bundle.id {
            let name = (member.relativePath as NSString).lastPathComponent
            guard !name.isEmpty, name != ".", name != ".." else { continue }
            let url = folder.appendingPathComponent(name)
            if FileManager.default.fileExists(atPath: url.path) { urls.append(url) }
        }
        return urls
    }
}

extension ClipRecord {
    public var is360: Bool { source.relativePath.suffix(5).lowercased() == ".insv" }
    public var capture360: Capture360? { facts?.capture360 }

    /// Prefer a complete local copy. If only the primary was copied, the source may
    /// have the rest. Check on demand, off the main thread, to avoid waking drives.
    public func filesToReveal(at primary: URL) -> [URL] {
        guard let capture360 else { return [primary] }
        let here = capture360.files(beside: primary)
        guard here.count < capture360.bundle.members.count else { return here }
        let original = URL(fileURLWithPath: source.root).appendingPathComponent(source.relativePath)
        guard original.standardizedFileURL != primary.standardizedFileURL,
              FileManager.default.fileExists(atPath: original.path) else { return here }
        let there = capture360.files(beside: original)
        return there.count > here.count ? there : here
    }

    public func playbackURL(at primary: URL) -> URL? {
        guard let capture360 else { return primary }
        guard let path = capture360.analysisPath else { return nil }
        if path == capture360.bundle.id { return primary }
        let name = (path as NSString).lastPathComponent
        return filesToReveal(at: primary).first { $0.lastPathComponent == name }
    }
}
