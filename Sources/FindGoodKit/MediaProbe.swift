import Foundation
import AVFoundation
import CoreMedia

/// What AVFoundation can say about a clip: its displayed size, length, rate, codec, and the
/// camera's metadata (recorded time, GPS, make and model) when it wrote any. iPhones write
/// all of it; DJI cameras write a UTC time and their name as the encoder.
public enum MediaProbe {
    public static func probe(_ url: URL) async throws -> ClipRecord.Media {
        let asset = Capture360.asset(url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: false])
        guard let track = try await asset.loadTracks(withMediaType: .video).first else {
            throw FindGoodError.invalid("\(url.lastPathComponent) has no video track.")
        }
        let (duration, creation, metadata) = try await asset.load(.duration, .creationDate, .metadata)
        let (natural, transform, fps, formats) = try await track.load(.naturalSize, .preferredTransform, .nominalFrameRate, .formatDescriptions)
        let shown = natural.applying(transform)
        var media = ClipRecord.Media(durationSeconds: duration.seconds.isFinite ? duration.seconds : 0,
                                     width: Int(abs(shown.width).rounded()), height: Int(abs(shown.height).rounded()))
        guard media.durationSeconds > 0, media.width > 0 else { throw FindGoodError.invalid("\(url.lastPathComponent) has no readable pictures.") }
        media.fps = fps > 0 ? Double(fps) : nil
        media.codec = formats.first.map { fourCC(CMFormatDescriptionGetMediaSubType($0)) }
        media.recorded = try await creation?.load(.dateValue)

        for item in metadata {
            guard let identifier = item.identifier else { continue }
            let text = try? await item.load(.stringValue)
            switch identifier {
            case .quickTimeMetadataLocationISO6709, .commonIdentifierLocation:
                if media.location == nil, let text { media.location = location(iso6709: text) }
            case .quickTimeMetadataMake, .commonIdentifierMake: media.make = media.make ?? text
            case .quickTimeMetadataModel, .commonIdentifierModel: media.model = media.model ?? text
            case .quickTimeMetadataSoftware, .commonIdentifierSoftware: media.software = media.software ?? text
            case .quickTimeMetadataCreationDate: media.recordedLocal = media.recordedLocal ?? text
            default:
                // DJI names itself only as the encoder (`©too`: "DJI OsmoAction4").
                if media.model == nil, identifier.rawValue.hasSuffix("%A9too") || identifier.rawValue.hasSuffix("encoder"), let text,
                   text.hasPrefix("DJI") { media.model = text }
            }
        }
        return media
    }

    /// `+19.0911+072.8553+011.331/`: latitude, longitude, then an optional altitude.
    static func location(iso6709 text: String) -> ClipRecord.Location? {
        let pattern = try! NSRegularExpression(pattern: "^([+-][0-9.]+)([+-][0-9.]+)([+-][0-9.]+)?")
        let ns = text as NSString
        guard let match = pattern.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)),
              let latitude = Double(ns.substring(with: match.range(at: 1))),
              let longitude = Double(ns.substring(with: match.range(at: 2))) else { return nil }
        let altitude = match.range(at: 3).location == NSNotFound ? nil : Double(ns.substring(with: match.range(at: 3)))
        return ClipRecord.Location(latitude: latitude, longitude: longitude, altitude: altitude)
    }

    static func fourCC(_ code: FourCharCode) -> String {
        let bytes = [24, 16, 8, 0].map { UInt8((code >> $0) & 0xff) }
        return String(decoding: bytes, as: UTF8.self).trimmingCharacters(in: .whitespaces)
    }
}
