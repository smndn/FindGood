import Foundation
import AVFoundation

/// Recorded takes are 48 kHz mono PCM16 WAV, bounded by the same four-hour and 512 MiB
/// limits `AudioService.inspect` enforces on import, so every kept recording imports.
public enum RecordingFormat {
    public static let sampleRate: Double = 48_000
    public static let channels: AVAudioChannelCount = 1
    public static let bitDepth = 16
    public static let bytesPerFrame: Int64 = 2
    /// Canonical RIFF/WAVE header plus headroom for any chunk AVAudioFile adds.
    public static let headerAllowance: Int64 = 4_096
    public static let maximumDurationFrames: Int64 = AudioService.frame(us: AudioService.maximumDurationUs, sampleRate: 48_000)
    public static let maximumSizeFrames: Int64 = (AudioService.maximumBytes - headerAllowance) / bytesPerFrame
    /// Whichever limit arrives first: 512 MiB (about 93 minutes) before four hours at this format.
    public static let maximumFrames: Int64 = min(maximumDurationFrames, maximumSizeFrames)
    public static var fileSettings: [String: Any] {
        [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: sampleRate, AVNumberOfChannelsKey: channels,
         AVLinearPCMBitDepthKey: bitDepth, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false]
    }
}

// MARK: - Input devices

/// A capture device as the recorder sees it. The CoreAudio `AudioDeviceID` is resolved from
/// `uid` on the Mac side at use time, since IDs are not stable across reconnection.
public struct RecordingInputDevice: Identifiable, Hashable, Sendable {
    public var uid: String
    public var name: String
    public var isDefault: Bool
    public var id: String { uid }
    public init(uid: String, name: String, isDefault: Bool = false) { self.uid = uid; self.name = name; self.isDefault = isDefault }
}

// MARK: - Level meter

// MARK: - Preflight

public struct RecordingPreflight: Equatable, Sendable {
    public enum Verdict: Equatable, Sendable {
        case permissionGranted, permissionUndetermined, permissionDenied, permissionRestricted
        case deviceReady(String), noDevice
        case sampleRateOK(Double), sampleRateLow(Double), sampleRateUnsupported(Double)
        case listening
        case noiseFloorOK(Float), noiseFloorNoisy(Float), inputSilent
        case peakOK(Float), peakQuiet(Float), peakHot(Float)
        case clippingNone, clipping(Int)
    }
    public static let minimumSampleRate: Double = 8_000
    public static let maximumSampleRate: Double = 768_000

    public var verdicts: [Verdict]
}

// MARK: - WAV writer

/// Converts whatever the input delivers (any rate, any channel count, float) to 48 kHz mono
/// and writes PCM16 WAV. The input format may change mid-file after a device switch; the
/// same file continues. Not thread-safe: callers serialize access.
public final class RecordingWriter {
    public enum Append: Equatable { case writing, limitReached }
    public let url: URL
    public let maximumFrames: Int64
    public private(set) var framesWritten: Int64 = 0
    public private(set) var inputFormat: AVAudioFormat
    private var file: AVAudioFile?
    private var converter: AVAudioConverter
    private let outputFormat: AVAudioFormat

    public init(url: URL, inputFormat: AVAudioFormat, maximumFrames: Int64 = RecordingFormat.maximumFrames) throws {
        try Contract.require(!FileManager.default.fileExists(atPath: url.path), "A recording already exists at this location.")
        try Contract.require(maximumFrames > 0 && maximumFrames <= RecordingFormat.maximumFrames, "Invalid recording limit.")
        let file = try AVAudioFile(forWriting: url, settings: RecordingFormat.fileSettings, commonFormat: .pcmFormatFloat32, interleaved: false)
        self.url = url; self.file = file; self.maximumFrames = maximumFrames; self.inputFormat = inputFormat
        outputFormat = file.processingFormat
        converter = try Self.converter(from: inputFormat, to: outputFormat)
    }
    private static func converter(from input: AVAudioFormat, to output: AVAudioFormat) throws -> AVAudioConverter {
        try Contract.require(input.sampleRate >= RecordingPreflight.minimumSampleRate && input.sampleRate <= RecordingPreflight.maximumSampleRate && input.channelCount > 0, "The audio input format is not supported.")
        guard let converter = AVAudioConverter(from: input, to: output) else { throw CoreError.invalid("The audio input format cannot be converted to 48 kHz mono.") }
        converter.downmix = input.channelCount > 1
        return converter
    }
    public var isLimitReached: Bool { framesWritten >= maximumFrames }

    @discardableResult public func append(_ buffer: AVAudioPCMBuffer) throws -> Append {
        guard file != nil, !isLimitReached else { return .limitReached }
        guard buffer.frameLength > 0 else { return .writing }
        try Contract.require(buffer.format == inputFormat, "The input format changed without a reconfigure.")
        var supplied = false
        return try drain { _, status in
            if supplied { status.pointee = .noDataNow; return nil }
            supplied = true; status.pointee = .haveData; return buffer
        }
    }
    /// Flush and close. The header is finalized when the file object is released.
    public func finish() throws {
        guard file != nil else { return }
        defer { file = nil }
        if !isLimitReached { try flush() }
    }
    private func flush() throws {
        _ = try drain { _, status in status.pointee = .endOfStream; return nil }
    }
    private func drain(_ input: @escaping AVAudioConverterInputBlock) throws -> Append {
        let ratio = outputFormat.sampleRate / converter.inputFormat.sampleRate
        let capacity = AVAudioFrameCount(min(Double(1 << 20), 8_192 + 16_384 * ratio))
        guard let output = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: capacity) else { throw CoreError.invalid("Cannot allocate recording buffer.") }
        while true {
            output.frameLength = 0
            var error: NSError?
            let status = converter.convert(to: output, error: &error, withInputFrom: input)
            if status == .error { throw error ?? CoreError.invalid("Audio conversion failed.") }
            if output.frameLength > 0 {
                let remaining = maximumFrames - framesWritten
                if Int64(output.frameLength) > remaining { output.frameLength = AVAudioFrameCount(remaining) }
                try file?.write(from: output); framesWritten += Int64(output.frameLength)
                if isLimitReached { return .limitReached }
            }
            if status != AVAudioConverterOutputStatus.haveData { return .writing }
        }
    }
}

// MARK: - Filing a kept recording

public extension RecordingFormat {
    /// A capture is keepable only as the format this recorder writes, within import limits.
    static func verify(_ url: URL) throws -> LocalSource {
        let source = try AudioService.inspect(url)
        let settings = try AVAudioFile(forReading: url).fileFormat.settings
        try Contract.require(source.sampleRateHz == Int64(sampleRate) && source.channels == channels
            && (settings[AVLinearPCMBitDepthKey] as? Int) == bitDepth && (settings[AVLinearPCMIsFloatKey] as? Bool) != true
            && source.frameCount <= maximumFrames, "This recording is not a complete 48 kHz mono PCM16 WAV.")
        return source
    }
}
