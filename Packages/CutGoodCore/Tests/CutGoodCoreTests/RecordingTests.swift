import XCTest
import AVFoundation
@testable import CutGoodCore

/// Synthetic buffers only. No input device, permission prompt or audio hardware.
final class RecordingTests: XCTestCase {
    private var directory: URL!
    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("cutgood-recording-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: directory) }

    private func buffer(rate: Double = 48_000, channels: AVAudioChannelCount = 1, frames: Int, _ sample: (Int, Int) -> Float) -> AVAudioPCMBuffer {
        let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: channels)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames))!
        buffer.frameLength = AVAudioFrameCount(frames)
        for channel in 0..<Int(channels) { for i in 0..<frames { buffer.floatChannelData![channel][i] = sample(channel, i) } }
        return buffer
    }
    private func sine(_ amplitude: Float, rate: Double = 48_000, hz: Double = 1_000) -> (Int, Int) -> Float {
        { _, i in amplitude * Float(sin(2 * Double.pi * hz * Double(i) / rate)) }
    }

    // MARK: Meter math

    // MARK: Preflight

    private let mic = RecordingInputDevice(uid: "BuiltInMic", name: "MacBook Pro Microphone", isDefault: true)

    // MARK: Devices

    // MARK: Writer

    func testWriterStopsExactlyAtLimit() throws {
        let url = directory.appendingPathComponent("Recording-limit.wav")
        let writer = try RecordingWriter(url: url, inputFormat: AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1)!, maximumFrames: 10_000)
        // The converter may hold back part of a block, so the limit can land one block late.
        let results = try (0..<4).map { _ in try writer.append(buffer(frames: 6_000, sine(0.2))) }
        XCTAssertEqual(results.first, .writing)
        XCTAssertEqual(results.suffix(2), [.limitReached, .limitReached])
        XCTAssertEqual(writer.framesWritten, 10_000, "truncated exactly at the limit")
        try writer.finish()
        XCTAssertEqual(writer.framesWritten, 10_000)
        XCTAssertEqual(try RecordingFormat.verify(url).frameCount, 10_000)
        XCTAssertThrowsError(try RecordingWriter(url: url, inputFormat: AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1)!), "never overwrites a capture")
        XCTAssertThrowsError(try RecordingWriter(url: directory.appendingPathComponent("x.wav"), inputFormat: AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1)!, maximumFrames: RecordingFormat.maximumFrames + 1))
    }
    func testVerifyRejectsOtherFormats() throws {
        let url = directory.appendingPathComponent("float.wav")
        let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1)!
        do { let file = try AVAudioFile(forWriting: url, settings: format.settings); try file.write(from: buffer(frames: 4_800, sine(0.2))) }
        XCTAssertThrowsError(try RecordingFormat.verify(url))
    }

    // MARK: Filing
}
