import XCTest
@testable import CutGoodCore

final class ProbeSupportTests: XCTestCase {
    private func report(_ json: String) throws -> ProbeSupport.FFprobeReport { try ProbeSupport.parseFFprobe(Data(json.utf8)) }

    func testDropFrameTimecodeKeepsItsSemicolonForTheParser() throws {
        let r = try report(#"{"streams":[{"index":0,"codec_type":"video","tags":{"timecode":" 00:01:00;02 "}}],"format":{}}"#)
        XCTAssertEqual(r.timecode, "00:01:00;02", "Trimmed, semicolon kept: it is the drop-frame flag")
    }

    func testVariableFrameRateDecision() {
        XCTAssertFalse(ProbeSupport.isVariableFrameRate(nominalFPS: 30, minFrameDurationSeconds: 1.0 / 30))
        XCTAssertFalse(ProbeSupport.isVariableFrameRate(nominalFPS: 29.97, minFrameDurationSeconds: 1001.0 / 30000))
        XCTAssertFalse(ProbeSupport.isVariableFrameRate(nominalFPS: 30, minFrameDurationSeconds: 1.04 / 30), "4 % is inside the tolerance")
        XCTAssertTrue(ProbeSupport.isVariableFrameRate(nominalFPS: 30, minFrameDurationSeconds: 1.06 / 30))
        // iPhone auto frame rate: nominal 27.4 average, shortest frame at 60 fps.
        XCTAssertTrue(ProbeSupport.isVariableFrameRate(nominalFPS: 27.4, minFrameDurationSeconds: 1.0 / 60))
        XCTAssertFalse(ProbeSupport.isVariableFrameRate(nominalFPS: 0, minFrameDurationSeconds: 1.0 / 60))
        XCTAssertFalse(ProbeSupport.isVariableFrameRate(nominalFPS: 30, minFrameDurationSeconds: .nan))
    }

    func testOrthogonalTransformsOnly() {
        XCTAssertTrue(ProbeSupport.isOrthogonal([1, 0, 0, 1, 0, 0]))
        XCTAssertTrue(ProbeSupport.isOrthogonal([0, 1, -1, 0, 180, 0]), "90° rotation")
        XCTAssertTrue(ProbeSupport.isOrthogonal([-1, 0, 0, 1, 320, 0]), "Mirror")
        XCTAssertFalse(ProbeSupport.isOrthogonal([0.7071, 0.7071, -0.7071, 0.7071, 0, 0]), "45° is not supported")
        XCTAssertFalse(ProbeSupport.isOrthogonal([2, 0, 0, 2, 0, 0]), "Scale is not supported")
        XCTAssertFalse(ProbeSupport.isOrthogonal([1, 0, 0, 1, 0]))
        XCTAssertFalse(ProbeSupport.isOrthogonal([1, 0, 0, 1, .nan, 0]))
    }

    func testTimecodeCounterIsRescaledToTheClipRate() {
        let ntsc = RationalRate(num: 30_000, den: 1_001)
        XCTAssertEqual(ProbeSupport.timecodeFrames(counter: 1_800, quanta: 30, rate: ntsc), 1_800)
        XCTAssertEqual(ProbeSupport.timecodeFrames(counter: 1_800, quanta: 30, rate: RationalRate(num: 60_000, den: 1_001)), 3_600)
        XCTAssertEqual(ProbeSupport.timecodeFrames(counter: 90_000, quanta: 25, rate: RationalRate(num: 50, den: 1)), 180_000)
        XCTAssertEqual(ProbeSupport.timecodeFrames(counter: 7, quanta: 0, rate: ntsc), 7, "Unknown quanta: trust the counter")
    }

    func testFFprobeIsFoundBesideHomebrewFFmpegOnly() {
        XCTAssertEqual(ProbeSupport.locateFFprobe(isExecutable: { $0 == "/usr/local/bin/ffprobe" })?.path, "/usr/local/bin/ffprobe")
        XCTAssertEqual(ProbeSupport.locateFFprobe(isExecutable: { _ in true })?.path, "/opt/homebrew/bin/ffprobe")
        XCTAssertNil(ProbeSupport.locateFFprobe(isExecutable: { $0 == "/usr/bin/ffprobe" }))
        let args = ProbeSupport.ffprobeArguments(for: URL(fileURLWithPath: "/Volumes/SSD/A-Cam/-odd name.mov"))
        XCTAssertEqual(Array(args.prefix(7)), ["-v", "quiet", "-print_format", "json", "-show_streams", "-show_format", "-protocol_whitelist"])
        XCTAssertEqual(Array(args.suffix(2)), ["-i", "/Volumes/SSD/A-Cam/-odd name.mov"], "The path is always an -i value, never a bare option")
    }

    // MARK: Scene change maths

    func testHistogramHonoursRowPaddingAndRejectsShortBuffers() {
        let width = 2, height = 2, stride = 12
        var bytes = [UInt8](repeating: 0, count: stride * height)
        for y in 0..<height { for x in 0..<width { bytes.replaceSubrange((y * stride + x * 4)..<(y * stride + x * 4 + 4), with: [255, 0, 0, 255]) } }
        // Padding bytes hold a different colour that must not be counted.
        for y in 0..<height { bytes.replaceSubrange((y * stride + 8)..<(y * stride + 12), with: [0, 255, 0, 255]) }
        let h = bytes.withUnsafeBytes { SceneChangeMath.histogram(rgba: $0, width: width, height: height, bytesPerRow: stride) }
        XCTAssertEqual(h.bins[15], 1); XCTAssertEqual(h.bins[16], 1)
        let short = [UInt8](repeating: 0, count: 4).withUnsafeBytes { SceneChangeMath.histogram(rgba: $0, width: 2, height: 2, bytesPerRow: 8) }
        XCTAssertEqual(short.bins.reduce(0, +), 0)
    }

    #if os(macOS)
    /// An ffprobe that never answers (a damaged file, a drive that stopped) is stopped at its time
    /// limit and fails, instead of holding a probe, and so the shoot's pipeline, for good.
    func testAnFFprobeThatNeverFinishesIsStoppedAtItsTimeLimit() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("cutgood-ffprobe-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let stuck = folder.appendingPathComponent("ffprobe")
        try "#!/bin/sh\nexec sleep 30\n".write(to: stuck, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: stuck.path)
        let file = folder.appendingPathComponent("clip.mov")
        try Data([0]).write(to: file)
        let started = Date()
        do {
            _ = try await ProbeSupport.runFFprobe(file, executable: stuck, timeout: .milliseconds(300))
            XCTFail("a probe that never finished was accepted")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("did not finish"), error.localizedDescription)
        }
        XCTAssertLessThan(Date().timeIntervalSince(started), 10, "stopped at the limit, not after the child's 30 seconds")
    }
    #endif
}
