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
    public func files(beside primary: URL) -> [URL] {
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

    public func playbackURL(beside primary: URL) -> URL? {
        guard let analysisPath else { return nil }
        if analysisPath == bundle.id { return primary }
        return files(beside: primary).first { $0.lastPathComponent == (analysisPath as NSString).lastPathComponent }
    }
}

extension ClipRecord {
    public var is360: Bool { source.relativePath.suffix(5).lowercased() == ".insv" }
    public var capture360: Capture360? { facts?.capture360 }
}
