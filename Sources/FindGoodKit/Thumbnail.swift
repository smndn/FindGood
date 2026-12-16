import Foundation
import AVFoundation
import ImageIO
import UniformTypeIdentifiers

/// Small JPEGs of a clip's moment, for CutGood to show a hunt's options before the drive is
/// attached. Made with AVFoundation (a frame of a video) or ImageIO (a still); at most 320 px wide.
public enum Thumbnail {
    public static let maxPixels = 320

    public static func jpeg(of url: URL, at seconds: Double?, still: Bool) async throws -> Data {
        let image: CGImage
        if still {
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let thumb = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                      kCGImageSourceCreateThumbnailFromImageAlways: true,
                      kCGImageSourceThumbnailMaxPixelSize: maxPixels,
                      kCGImageSourceCreateThumbnailWithTransform: true,
                  ] as CFDictionary) else { throw FindGoodError.invalid("Couldn't read \(url.lastPathComponent) for a thumbnail.") }
            image = thumb
        } else {
            let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: maxPixels, height: maxPixels)
            generator.requestedTimeToleranceBefore = CMTime(seconds: 0.5, preferredTimescale: 600)
            generator.requestedTimeToleranceAfter = CMTime(seconds: 0.5, preferredTimescale: 600)
            image = try await generator.image(at: CMTime(seconds: max(0, seconds ?? 0), preferredTimescale: 600)).image
        }
        return try encode(image)
    }

    static func encode(_ image: CGImage, quality: Double = 0.7) throws -> Data {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw FindGoodError.invalid("Couldn't make a JPEG.")
        }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw FindGoodError.invalid("Couldn't make a JPEG.") }
        return data as Data
    }
}
