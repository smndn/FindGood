import Foundation
import CutGoodCore

/// ffmpeg, when installed, for reading a clip's audio. It reads the file straight through, which
/// on a spinning RAID ran at about 380 MB/s against about 60 MB/s for Apple's reader hopping
/// between audio chunks: the difference between a free pass over the archive taking hours or days.
enum FFmpeg {
    static let executable: URL? = ["/opt/homebrew/bin/ffmpeg", "/usr/local/bin/ffmpeg", "/usr/bin/ffmpeg"]
        .first { FileManager.default.isExecutableFile(atPath: $0) }.map { URL(fileURLWithPath: $0) }

    /// The clip's audio, mixed to 16 kHz mono float, into `sink` a second at a time.
    static func decodeAudio(_ ffmpeg: URL, url: URL, sink: LocalAnalysis.AudioSink) async throws {
        let process = Process()
        process.executableURL = ffmpeg
        process.arguments = ["-nostdin", "-v", "error", "-i", url.path, "-vn", "-ac", "1", "-ar", "16000", "-f", "f32le", "-"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        // Exit is signalled from Process's own queue. waitUntilExit() waits on the calling thread's
        // run loop, which BlockingWork's threads do not run, and hung the whole RAID pass for hours.
        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }
        try process.run()
        let box = Running(process)
        try await BlockingWork.run(onCancel: { box.stop() }) { cancellation in
            let handle = pipe.fileHandleForReading
            var pending = Data()
            while true {
                try cancellation.check()
                guard let chunk = try handle.read(upToCount: 64_000), !chunk.isEmpty else { break }
                pending.append(chunk)
                let whole = pending.count - pending.count % 4
                if whole > 0 {
                    try sink.take(pending.prefix(whole))
                    pending.removeFirst(whole)
                }
            }
            // Its output is finished, so it should be gone in moments; a stuck one is stopped.
            if exited.wait(timeout: .now() + 30) == .timedOut {
                process.terminate()
                _ = exited.wait(timeout: .now() + 5)
            }
        }
        if process.isRunning || process.terminationStatus != 0 {
            throw FindGoodError.invalid("ffmpeg could not read the audio of \(url.lastPathComponent).")
        }
    }

    private final class Running: @unchecked Sendable {
        let process: Process
        init(_ process: Process) { self.process = process }
        func stop() { if process.isRunning { process.terminate() } }
    }
}
