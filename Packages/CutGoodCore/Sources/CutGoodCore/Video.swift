import Foundation
import AVFoundation

/// Container identity remains the complete encoded video. Audio measurements are
/// descriptive only and never authorize a WAV processing copy.
public struct VideoMetadata: Codable, Equatable, Sendable {
    public var width: Int
    public var height: Int
    public var nominalFrameRate: Double
    public var transform: [Double]
    public var audioStartUs: Int64?
    public var audioDurationUs: Int64?
    public func validate() throws {
        try Contract.require(width > 0 && height > 0 && width <= 4096 && height <= 4096 && nominalFrameRate.isFinite && nominalFrameRate > 0 && nominalFrameRate <= 60.1, "Video alpha supports SDR video up to 4096 pixels per side and 60 fps.")
        try Contract.require(transform.count == 6 && transform.allSatisfy(\.isFinite), "Invalid video orientation.")
        let a = transform[0], b = transform[1], c = transform[2], d = transform[3]
        try Contract.require(abs(a * a + b * b - 1) < 0.001 && abs(c * c + d * d - 1) < 0.001 && abs(a * c + b * d) < 0.001 && [a,b,c,d].allSatisfy { abs($0.rounded() - $0) < 0.001 }, "Only orthogonal video rotation/reflection is supported.")
        try Contract.require((audioStartUs == nil && audioDurationUs == nil) || (audioStartUs.map { $0 >= 0 } == true && audioDurationUs.map { $0 > 0 } == true), "Invalid video audio timing.")
    }
}

public enum MediaService {
    public static func inspect(_ url: URL) throws -> LocalSource {
        if ["mov", "mp4", "m4v"].contains(url.pathExtension.lowercased()) { return try VideoService.inspect(url) }
        return try AudioService.inspect(url)
    }
    public static func verify(_ source: LocalSource, at url: URL) throws {
        if source.video != nil { try VideoService.verify(source, at: url) }
        else { try AudioService.verify(source, at: url) }
    }
}

public enum VideoService {
    public static let transcriptionUnsupported = "A video cannot be submitted as a WAV original. Use Transcribe to create and retain a separate immutable audio identity; the full video stays local."
    static func us(_ time: CMTime) -> Int64 { CMTimeConvertScale(time, timescale: 1_000_000, method: .roundHalfAwayFromZero).value }

    private static func audioContentRange(_ track: AVAssetTrack) throws -> CMTimeRange {
        let content = track.segments.filter { !$0.isEmpty }
        try Contract.require(content.count == 1, "Video alpha supports one continuous audio region, including a leading or trailing silent gap.")
        let mapping = content[0].timeMapping
        try Contract.require(abs(us(mapping.source.duration) - us(mapping.target.duration)) <= 1, "Time-scaled audio tracks are unsupported.")
        return mapping.target
    }
    // Synchronous inspection is intentionally called on background tasks by the
    // controller, retaining the existing synchronous portable-project contract.
    public static func inspect(_ url: URL, id: String = UUID().uuidString, relativePath: String? = nil) throws -> LocalSource {
        try Contract.require(url.isFileURL && ["mov", "mp4", "m4v"].contains(url.pathExtension.lowercased()), "Choose a local MOV, MP4 or M4V video.")
        let size = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
        try Contract.require(size.isRegularFile == true && (size.fileSize ?? 0) > 0 && Int64(size.fileSize ?? 0) <= AudioService.maximumBytes, "Video must be a regular local file, up to 512 MiB.")
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true, AVURLAssetReferenceRestrictionsKey: AVAssetReferenceRestrictions.forbidAll.rawValue])
        try Contract.require(!asset.hasProtectedContent && asset.isReadable && asset.isPlayable && asset.isExportable, "This video cannot be decoded and exported locally.")
        let videos = asset.tracks(withMediaType: .video), audios = asset.tracks(withMediaType: .audio)
        try Contract.require(videos.count == 1 && audios.count <= 1, "Video alpha supports one video track and at most one mono/stereo audio track.")
        let v = videos[0]
        try Contract.require(asset.duration.isNumeric && asset.duration.seconds > 0 && asset.duration.seconds <= 14_400, "Video must be nonempty and no longer than four hours.")
        let duration = us(asset.duration)
        try Contract.require(v.timeRange.start == .zero && abs(us(v.timeRange.duration) - duration) <= 1_000, "Video must cover the complete container timeline starting at zero.")
        for description in v.formatDescriptions {
            let extensions = (CMFormatDescriptionGetExtensions(description as! CMFormatDescription) as NSDictionary?) ?? NSDictionary()
            let transfer = extensions[kCMFormatDescriptionExtension_TransferFunction] as? String ?? ""
            try Contract.require(!transfer.contains("2084") && !transfer.contains("HLG") && !transfer.contains("2100"), "HDR video is unsupported in this SDR alpha; the original has not been converted.")
        }
        let t = v.preferredTransform
        var metadata = VideoMetadata(width: Int(v.naturalSize.width), height: Int(v.naturalSize.height), nominalFrameRate: Double(v.nominalFrameRate), transform: [t.a,t.b,t.c,t.d,t.tx,t.ty].map(Double.init))
        var rate: Int64 = 0, channels: UInt32 = 0
        if let a = audios.first {
            guard let description = a.formatDescriptions.first,
                  let format = CMAudioFormatDescriptionGetStreamBasicDescription(description as! CMAudioFormatDescription) else { throw CoreError.invalid("Cannot inspect video audio format.") }
            try Contract.require(format.pointee.mSampleRate.isFinite && format.pointee.mSampleRate > 0 && format.pointee.mSampleRate <= 192_000 && format.pointee.mSampleRate.rounded() == format.pointee.mSampleRate && (1...2).contains(format.pointee.mChannelsPerFrame), "Video audio must be mono/stereo with an integer sample rate up to 192 kHz.")
            rate = Int64(format.pointee.mSampleRate); channels = format.pointee.mChannelsPerFrame
            let content = try audioContentRange(a)
            metadata.audioStartUs = us(content.start); metadata.audioDurationUs = us(content.duration)
            try Contract.require(content.start >= .zero && CMTimeRangeGetEnd(content) <= asset.duration, "Audio extends outside the video timeline.")
        }
        try metadata.validate()
        return LocalSource(id: id, filename: url.lastPathComponent, relativePath: relativePath ?? "Media/\(id).\(url.pathExtension.lowercased())", sha256: try AudioService.hashFile(url), byteSize: Int64(size.fileSize!), durationUs: duration, sampleRateHz: rate, channels: channels, frameCount: 0, video: metadata)
    }
    public static func verify(_ source: LocalSource, at url: URL) throws {
        let actual = try inspect(url, id: source.id, relativePath: source.relativePath)
        try Contract.require(actual.sha256 == source.sha256 && actual.byteSize == source.byteSize && actual.durationUs == source.durationUs && actual.sampleRateHz == source.sampleRateHz && actual.channels == source.channels && actual.video == source.video && source.frameCount == 0, "Video is missing or changed. Restore the unchanged original; filename alone is not identity.")
    }
}
