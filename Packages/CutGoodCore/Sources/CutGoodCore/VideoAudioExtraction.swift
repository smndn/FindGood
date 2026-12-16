import Foundation
import AVFoundation

/// Client-side lineage, encoded in the supported originalFilename field. The server
/// still identifies a complete WAV by its own hash; it never attests a video hash.
public struct VideoAudioLink: Codable, Equatable, Sendable {
    public let videoSHA256: String
    public let videoDurationUs: Int64
    public let version: Int
    public var filename: String { "cutgood-video-v1-\(videoSHA256)-\(videoDurationUs).wav" }
    public func validate(audio: LocalSource) throws {
        try Contract.require(Contract.hash(videoSHA256) && videoDurationUs > 0 && videoDurationUs <= AudioService.maximumDurationUs, "Invalid video lineage identity.")
        try Contract.require(version == 1 && audio.video == nil && audio.filename == filename && audio.sampleRateHz == 16_000 && audio.channels == 1 && audio.frameCount == Self.frameCount(videoDurationUs) && audio.durationUs >= videoDurationUs && audio.durationUs - videoDurationUs <= 63, "Audio/video timing lineage mismatch.")
    }
    public static func frameCount(_ durationUs: Int64) -> Int64 { (durationUs * 16_000 + 999_999) / 1_000_000 }

}
