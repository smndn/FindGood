import Foundation

// The platform-neutral half of `VideoProbe` (CUTTING_ROOM_PLAN.md §3.2-3.3): the
// ffprobe fallback for embedded timecode, the VFR decision and codec naming. Kept
// free of AVFoundation so it is tested with canned ffprobe output on any platform.

public enum ProbeSupport {
    /// `minFrameDuration` further than this from `1/nominalFrameRate` marks a clip
    /// as variable frame rate (iPhone auto frame rate is the known case).
    public static let variableFrameRateTolerance = 0.05

    /// Whether a track's shortest frame disagrees with its nominal rate by more than
    /// 5 percent. Unknown or zero inputs are not evidence of VFR.
    public static func isVariableFrameRate(nominalFPS: Double, minFrameDurationSeconds: Double) -> Bool {
        guard nominalFPS.isFinite, nominalFPS > 0, minFrameDurationSeconds.isFinite, minFrameDurationSeconds > 0 else { return false }
        return abs(minFrameDurationSeconds * nominalFPS - 1) > variableFrameRateTolerance
    }

    /// The rotation/reflection rule of `VideoMetadata.validate`: `[a, b, c, d, tx, ty]`
    /// with unit, perpendicular, whole-number axes (0°, 90°, 180°, 270°, mirrors).
    public static func isOrthogonal(_ transform: [Double]) -> Bool {
        guard transform.count == 6, transform.allSatisfy(\.isFinite) else { return false }
        let a = transform[0], b = transform[1], c = transform[2], d = transform[3]
        return abs(a * a + b * b - 1) < 0.001 && abs(c * c + d * d - 1) < 0.001 && abs(a * c + b * d) < 0.001 && [a, b, c, d].allSatisfy { abs($0.rounded() - $0) < 0.001 }
    }

    /// A timecode-track counter at `quanta` frames per second as frames at the clip's
    /// own rate: 50p picture often carries 25 fps timecode, 59.94 carries 29.97.
    public static func timecodeFrames(counter: Int64, quanta: Int64, rate: RationalRate) -> Int64 {
        let nominal = Int64(rate.fps.rounded(.toNearestOrEven))
        guard quanta > 0, nominal > 0, quanta != nominal else { return counter }
        return counter * nominal / quanta
    }

    /// A `FourCharCode` as text (`apcn`, `hvc1`, `avc1`); trailing spaces trimmed.
    /// Nil when any byte is not printable ASCII.
    public static func fourCC(_ code: UInt32) -> String? {
        let bytes = [24, 16, 8, 0].map { UInt8((code >> UInt32($0)) & 0xFF) }
        guard bytes.allSatisfy({ (0x20...0x7E).contains($0) }) else { return nil }
        var text = String(decoding: bytes, as: UTF8.self)
        while text.hasSuffix(" ") { text.removeLast() }
        return text.isEmpty ? nil : text
    }

    // MARK: ffprobe

    /// Beside the Homebrew FFmpeg that `LocalVideoExport` already requires.
    public static let ffprobeCandidates = ["/opt/homebrew/bin/ffprobe", "/usr/local/bin/ffprobe"]

    public static func locateFFprobe(candidates: [String] = ffprobeCandidates,
                                     isExecutable: (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) }) -> URL? {
        candidates.first(where: isExecutable).map { URL(fileURLWithPath: $0) }
    }

    public static var ffprobeExecutable: URL? { locateFFprobe() }

    /// The ffprobe arguments: quiet JSON of every stream and of the container. The
    /// format section is included because some containers keep timecode there only.
    public static func ffprobeArguments(for file: URL) -> [String] {
        ["-v", "quiet", "-print_format", "json", "-show_streams", "-show_format", "-protocol_whitelist", "file", "-i", file.path]
    }

    public struct FFprobeStream: Equatable, Sendable {
        public var index: Int
        public var codecType: String?
        public var codecName: String?
        public var codecTag: String?
        public var width: Int?
        public var height: Int?
        public var rFrameRate: String?
        public var avgFrameRate: String?
        public var sampleRateHz: Int?
        public var channels: Int?
        public var rotation: Double?
        public var timecode: String?
        /// The stream's `creation_time` tag, when the container has none of its own.
        public var creationTime: String? = nil
    }

    public struct FFprobeReport: Equatable, Sendable {
        public var streams: [FFprobeStream]
        public var formatName: String?
        public var durationSeconds: Double?
        public var formatTimecode: String?
        /// The container's `creation_time` tag (UTC by the spec; see `CaptureTime`).
        public var formatCreationTime: String? = nil
        /// `com.apple.quicktime.creationdate`: local time with the camera's zone.
        public var formatQuickTimeCreationDate: String? = nil

        /// The first stream timecode tag, else the container's (FirstCutPro read
        /// streams only; the format fallback catches containers that keep it there).
        public var timecode: String? { timecodeWithSource?.value }
        /// Where the timecode came from: `stream <index>` or `format`.
        public var timecodeWithSource: (value: String, source: String)? {
            if let stream = streams.first(where: { $0.timecode != nil }), let value = stream.timecode { return (value, "stream \(stream.index)") }
            return formatTimecode.map { ($0, "format") }
        }
    }

    /// Parses `ffprobe -print_format json` output. Numbers may arrive as strings
    /// (`sample_rate`, `duration`) or numbers; both are read.
    public static func parseFFprobe(_ data: Data) throws -> FFprobeReport {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw CoreError.invalid("ffprobe returned no JSON object.") }
        func string(_ value: Any?) -> String? {
            switch value {
            case let text as String: return text.isEmpty ? nil : text
            case let number as NSNumber: return number.stringValue
            default: return nil
            }
        }
        func int(_ value: Any?) -> Int? { string(value).flatMap { Int($0) ?? Double($0).map { Int($0) } } }
        func double(_ value: Any?) -> Double? { string(value).flatMap(Double.init) }
        func tag(_ tags: Any?, _ key: String) -> String? {
            guard let tags = tags as? [String: Any] else { return nil }
            // Tag keys are lower case from ffprobe, but some muxers write `TIMECODE`.
            let value = tags.first { $0.key.lowercased() == key }?.value
            return string(value)?.trimmingCharacters(in: .whitespaces)
        }
        func timecode(_ tags: Any?) -> String? { tag(tags, "timecode") }
        let streams = (root["streams"] as? [[String: Any]] ?? []).enumerated().map { offset, s -> FFprobeStream in
            let side = (s["side_data_list"] as? [[String: Any]])?.compactMap { double($0["rotation"]) }.first
            let rotate = (s["tags"] as? [String: Any]).flatMap { double($0["rotate"]) }
            return FFprobeStream(index: int(s["index"]) ?? offset, codecType: string(s["codec_type"]), codecName: string(s["codec_name"]),
                                 codecTag: string(s["codec_tag_string"]), width: int(s["width"]), height: int(s["height"]),
                                 rFrameRate: string(s["r_frame_rate"]), avgFrameRate: string(s["avg_frame_rate"]),
                                 sampleRateHz: int(s["sample_rate"]), channels: int(s["channels"]), rotation: side ?? rotate,
                                 timecode: timecode(s["tags"]), creationTime: tag(s["tags"], "creation_time"))
        }
        let format = root["format"] as? [String: Any]
        return FFprobeReport(streams: streams, formatName: string(format?["format_name"]), durationSeconds: double(format?["duration"]),
                             formatTimecode: timecode(format?["tags"]), formatCreationTime: tag(format?["tags"], "creation_time"),
                             formatQuickTimeCreationDate: tag(format?["tags"], "com.apple.quicktime.creationdate"))
    }

    #if os(macOS) || os(Linux)
    /// Runs ffprobe on one file with the same restrictions as `LocalVideoExport.run`:
    /// a fixed executable, file protocol only, no stdin, no shell. Output goes to a
    /// scratch file rather than a pipe so a large report can never block the child.
    /// A report is a header read, done in a second or two even on a slow drive; a probe still
    /// running after `timeout` (a damaged file, a drive that stopped answering) is stopped and
    /// fails, so it can't hold up the shoot's pipeline for good.
    public static let ffprobeTimeout: Duration = .seconds(90)

    public static func runFFprobe(_ file: URL, executable: URL, timeout: Duration = ffprobeTimeout) async throws -> Data {
        try Contract.require(file.isFileURL, "ffprobe reads local files only.")
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("cutgood-ffprobe-\(UUID().uuidString).json")
        _ = FileManager.default.createFile(atPath: scratch.path, contents: nil)
        defer { try? FileManager.default.removeItem(at: scratch) }
        let handle = try FileHandle(forWritingTo: scratch)
        defer { try? handle.close() }
        let process = Process(); process.executableURL = executable
        process.arguments = ffprobeArguments(for: file)
        process.standardInput = FileHandle.nullDevice; process.standardOutput = handle; process.standardError = FileHandle.nullDevice
        // Exit is heard from Process's own queue. `waitUntilExit` on another thread than the one
        // that launched it could miss an exit and wait for good (seen 2026-10-18 under XCTest).
        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }
        try Task.checkCancellation(); try process.run()
        // The wait blocks its thread, so it waits on BlockingWork's threads rather
        // than holding one of the cooperative pool's while probes run four at a time.
        let child = ChildProcess(process)
        let watchdog = Task.detached {
            try await Task.sleep(for: timeout)
            child.timedOut = true
            child.terminate()
        }
        defer { watchdog.cancel() }
        _ = try? await BlockingWork.run(onCancel: { child.terminate() }) { _ in exited.wait() }
        try Task.checkCancellation()
        if child.timedOut { throw CoreError.invalid("ffprobe did not finish reading \(file.lastPathComponent).") }
        guard process.terminationStatus == 0 else { throw CoreError.invalid("ffprobe could not read \(file.lastPathComponent).") }
        return try Data(contentsOf: scratch)
    }

    /// A launched child process handed to the thread that waits for it.
    private final class ChildProcess: @unchecked Sendable {
        let process: Process
        private let lock = NSLock()
        private var stoppedByTimeout = false
        init(_ process: Process) { self.process = process }
        func terminate() { if process.isRunning { process.terminate() } }
        /// Stopped by the time limit, not by finishing.
        var timedOut: Bool {
            get { lock.lock(); defer { lock.unlock() }; return stoppedByTimeout }
            set { lock.lock(); stoppedByTimeout = newValue; lock.unlock() }
        }
    }

    public static func ffprobe(_ file: URL, executable: URL) async throws -> FFprobeReport {
        try parseFFprobe(try await runFFprobe(file, executable: executable))
    }
    #endif
}
