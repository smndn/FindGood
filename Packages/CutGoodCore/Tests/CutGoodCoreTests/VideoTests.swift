import XCTest
import AVFoundation
import ImageIO
@testable import CutGoodCore

final class VideoTests: XCTestCase {
    var output: URL!
    var fixtures: URL {
        if let path = ProcessInfo.processInfo.environment["CUTGOOD_VIDEO_FIXTURE_DIR"] { return URL(fileURLWithPath: path) }
        // In the shared build folder, never in the repo.
        return URL(fileURLWithPath: "/tmp/xcode-dd/findgood-spm/mac-video-fixtures")
    }
    override func setUpWithError() throws {
        guard FileManager.default.fileExists(atPath: fixtures.appendingPathComponent("landscape.mp4").path) else {
            throw XCTSkip("Generate fixtures with python3 Packages/CutGoodCore/scripts/make-video-fixture.py \(fixtures.path) (needs ffmpeg), or set CUTGOOD_VIDEO_FIXTURE_DIR")
        }
        output = FileManager.default.temporaryDirectory.appendingPathComponent("cutgood-video-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { if let output { try FileManager.default.removeItem(at: output) } }
    func fixture(_ name: String = "landscape.mp4") -> URL { fixtures.appendingPathComponent(name) }
    func frame(_ url: URL, _ seconds: Double) throws -> CGImage {
        // Independent CPU decode oracle. AVFoundation video decode is a separate
        // parent desktop gate; this checks actual pixels, never file existence alone.
        let png = output.appendingPathComponent("frame-\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: png) }
        let process = Process(); process.executableURL = try XCTUnwrap(LocalVideoExport.executable)
        process.arguments = ["-nostdin", "-hide_banner", "-loglevel", "error", "-ss", String(format: "%.6f", locale: Locale(identifier: "en_US_POSIX"), seconds), "-i", url.path, "-frames:v", "1", "-update", "1", png.path]
        try process.run(); process.waitUntilExit(); XCTAssertEqual(process.terminationStatus, 0)
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(png as CFURL, nil))
        return try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
    }
    func pixels(_ image: CGImage) throws -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
        let okay = bytes.withUnsafeMutableBytes { raw -> Bool in
            guard let c = CGContext(data: raw.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            c.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height)); return true
        }
        XCTAssertTrue(okay); return bytes
    }
    func decodedAudio(_ url: URL) throws -> (Double, [[Float]]) {
        let wav = output.appendingPathComponent("audio-\(UUID().uuidString).wav")
        defer { try? FileManager.default.removeItem(at: wav) }
        let process = Process(); process.executableURL = try XCTUnwrap(LocalVideoExport.executable)
        process.arguments = ["-nostdin", "-hide_banner", "-loglevel", "error", "-i", url.path, "-map", "0:a:0", "-c:a", "pcm_f32le", wav.path]
        try process.run(); process.waitUntilExit(); XCTAssertEqual(process.terminationStatus, 0)
        // AVAudioFile reads every decoded PCM sample, independently of the edit mapping.
        let file = try AVAudioFile(forReading: wav)
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 16_384))
        var samples = [[Float]](repeating: [], count: Int(file.processingFormat.channelCount))
        while file.framePosition < file.length {
            try file.read(into: buffer); XCTAssertGreaterThan(buffer.frameLength, 0)
            guard buffer.frameLength > 0 else { break }
            for ch in samples.indices { samples[ch].append(contentsOf: UnsafeBufferPointer(start: buffer.floatChannelData![ch], count: Int(buffer.frameLength))) }
        }
        return (file.processingFormat.sampleRate, samples)
    }
    func saveFrame(_ url: URL, at seconds: Double, to png: URL) throws {
        let process = Process(); process.executableURL = try XCTUnwrap(LocalVideoExport.executable)
        process.arguments = ["-nostdin", "-hide_banner", "-loglevel", "error", "-ss", String(seconds), "-i", url.path, "-frames:v", "1", "-update", "1", png.path]
        try process.run(); process.waitUntilExit(); XCTAssertEqual(process.terminationStatus, 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: png.path))
    }
    func frequency(_ samples: [Float], rate: Double, at seconds: Double) -> Double {
        let start = Int(seconds * rate), count = Int(rate * 0.05)
        guard start >= 0 && start + count < samples.count else { XCTFail("Missing decoded audio window"); return 0 }
        let values = samples[start..<(start + count)]
        let crossings = zip(values, values.dropFirst()).filter { $0 < 0 && $1 >= 0 }.count
        return Double(crossings) / 0.05
    }
    func testSourceVideoAndAudioDecode() throws {
        let image = try frame(fixture(), 0.4)
        XCTAssertEqual(image.width, 320); XCTAssertEqual(image.height, 180)
        let (rate, samples) = try decodedAudio(fixture())
        XCTAssertEqual(frequency(samples[0], rate: rate, at: 0.4), 440, accuracy: 25)
    }
}
