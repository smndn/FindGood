import Foundation
import AVFoundation
import CryptoKit
import ImageIO
import UniformTypeIdentifiers

// Simon's own pictures on a segment's overlay timeline (docs/OWN_MEDIA.md): a file dropped from Finder
// is copied where the next video can find it too, its place said by a chip (Overlay · Meme · Just this
// video), and the clip it makes belongs to a beat like every other. This file is the pure part: what a
// file is (`probe`), the chip's guess, where it is kept (`store`, `move`), the clip's source and its option,
// and which beat a clip added by hand joins or makes (`OverlayOwnBeats`).

public enum OverlayOwnMedia {
    /// Where a file of Simon's own is kept: the chip on its clip.
    public enum Shelf: String, CaseIterable, Codable, Sendable {
        /// The attached Overlay library's `Yours/`: found by later videos too.
        case overlay
        /// The attached Overlay library's `Memes/`.
        case meme
        /// The video package's `media/`: this video only, FindGood never sees it.
        case project

        /// Its folder: in the Overlay library for the first two, in the video package for `project`.
        public var folder: String {
            switch self {
            case .overlay: OverlayOwnMedia.yoursFolder
            case .meme: OverlayOwnMedia.memesFolder
            case .project: OverlayOwnMedia.projectFolder
            }
        }
        /// `ClipRecord.shelf` / `OverlayEdit.Found.shelf` for it; nil for a file kept with the video.
        public var recordShelf: String? {
            switch self {
            case .overlay: "yours"
            case .meme: "meme"
            case .project: nil
            }
        }
    }

    public static let yoursFolder = "Yours"
    public static let memesFolder = "Memes"
    /// In the video package.
    public static let projectFolder = "media"
    /// `OverlayEdit.Found.libraryKind` of a file kept with the video.
    public static let projectKind = "project"
    /// A video shorter than this with sound is guessed a meme.
    public static let memeSeconds: Double = 60

    // MARK: What a file is

    /// What `probe` read of a file.
    public struct Probe: Equatable, Sendable {
        public var isVideo: Bool
        public var isGIF: Bool
        /// A video's length; nil for a picture.
        public var seconds: Double?
        public var hasSound: Bool
        /// A picture that names the camera it was taken with (EXIF make or model).
        public var cameraPhoto: Bool
        public var width: Int?
        public var height: Int?
        public init(isVideo: Bool, isGIF: Bool = false, seconds: Double? = nil, hasSound: Bool = false, cameraPhoto: Bool = false,
                    width: Int? = nil, height: Int? = nil) {
            self.isVideo = isVideo; self.isGIF = isGIF; self.seconds = seconds; self.hasSound = hasSound; self.cameraPhoto = cameraPhoto
            self.width = width; self.height = height
        }
        /// Held for its clip's whole length (a picture, a GIF: AVFoundation can't play one).
        public var isStill: Bool { !isVideo }
    }

    /// What a file is: a video (its length, whether it has sound, its size) or a picture (a GIF, a camera
    /// photo, its size). Nil when it is neither or can't be read.
    public static func probe(_ url: URL) async -> Probe? {
        guard let type = UTType(filenameExtension: url.pathExtension.lowercased()) else { return nil }
        if type.conforms(to: .image) {
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else { return nil }
            let tiff = props[kCGImagePropertyTIFFDictionary] as? [CFString: Any]
            let make = (tiff?[kCGImagePropertyTIFFMake] as? String)?.trimmingCharacters(in: .whitespaces) ?? ""
            let model = (tiff?[kCGImagePropertyTIFFModel] as? String)?.trimmingCharacters(in: .whitespaces) ?? ""
            return Probe(isVideo: false, isGIF: type.conforms(to: .gif), cameraPhoto: !make.isEmpty || !model.isEmpty,
                         width: props[kCGImagePropertyPixelWidth] as? Int, height: props[kCGImagePropertyPixelHeight] as? Int)
        }
        guard type.conforms(to: .movie) || type.conforms(to: .audiovisualContent) else { return nil }
        let asset = AVURLAsset(url: url)
        guard let video = try? await asset.loadTracks(withMediaType: .video).first else { return nil }
        let duration = (try? await asset.load(.duration))?.seconds
        let audio = (try? await asset.loadTracks(withMediaType: .audio)) ?? []
        let size = try? await video.load(.naturalSize)
        let transform = (try? await video.load(.preferredTransform)) ?? .identity
        let upright = size.map { CGRect(origin: .zero, size: $0).applying(transform) }
        return Probe(isVideo: true, seconds: duration.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }, hasSound: !audio.isEmpty,
                     width: upright.map { Int(abs($0.width).rounded()) }, height: upright.map { Int(abs($0.height).rounded()) })
    }

    // MARK: The chip's guess

    /// The rules (docs/OWN_MEDIA.md): a meme for a video under 60 s with sound, or a GIF; just this video
    /// for a camera photo; else the Overlay library.
    public static func guess(_ probe: Probe) -> Shelf {
        if probe.isGIF { return .meme }
        if probe.isVideo, probe.hasSound, let seconds = probe.seconds, seconds < memeSeconds { return .meme }
        if !probe.isVideo, probe.cameraPhoto { return .project }
        return .overlay
    }

    // MARK: Where it is kept

    /// A short fingerprint of a file's bytes: its size and its first and last megabyte. Enough to know a file
    /// dropped twice (it is kept once), quick for a big video.
    public static func fingerprint(_ url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let size = try handle.seekToEnd()
        try handle.seek(toOffset: 0)
        var hash = SHA256()
        hash.update(data: Data(String(size).utf8))
        let chunk = 1 << 20
        hash.update(data: try handle.read(upToCount: chunk) ?? Data())
        if size > UInt64(2 * chunk) {
            try handle.seek(toOffset: size - UInt64(chunk))
            hash.update(data: try handle.read(upToCount: chunk) ?? Data())
        }
        return hash.finalize().prefix(8).map { String(format: "%02x", $0) }.joined()
    }
}

extension OverlayEdit.Found {
    /// One of Simon's memes: on the Overlay library's `Memes/` shelf.
    public var isMeme: Bool { shelf == "meme" || relativePath?.hasPrefix(OverlayOwnMedia.memesFolder + "/") == true }
    /// A file kept with the video only (`OverlayOwnMedia.Shelf.project`).
    public var isProject: Bool { libraryKind == OverlayOwnMedia.projectKind }
}

extension OverlayEdit.Clip {
    /// Whether its own sound plays: as set (`sound`), else on for a meme's and a file kept with the video's
    /// video, off for the rest (found footage usually carries music or narration). A picture or a made clip never.
    public var playsSound: Bool {
        guard let found = foundSource, !found.isStill, found.hasSound != false else { return false }
        return sound ?? defaultSound
    }
    /// `playsSound` when nothing is set.
    public var defaultSound: Bool {
        guard let found = foundSource, !found.isStill else { return false }
        return found.isMeme || found.isProject
    }
}

// MARK: - A clip added by hand is a beat
