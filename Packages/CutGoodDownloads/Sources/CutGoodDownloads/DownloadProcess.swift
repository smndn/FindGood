import Foundation
import Darwin

/// A bounded, cancellable child with both pipes drained together. Arguments and stderr stay private.
public enum DownloadProcess {
    public struct Result: Sendable {
        public var status: Int32
        public var stdout: String
        public var stderr: String
        public init(status: Int32, stdout: String = "", stderr: String = "") { self.status = status; self.stdout = stdout; self.stderr = stderr }
    }

    /// A long download judged by its progress rather than a clock: it's stopped only when `folder` (where it writes)
    /// hasn't grown for `stall` seconds. Looked at every `every` seconds.
    public struct Watch: Sendable {
        public var folder: URL
        public var stall: Double
        public var every: Double
        public init(folder: URL, stall: Double, every: Double = 10) { self.folder = folder; self.stall = stall; self.every = every }
    }

    /// The download wrote nothing new for `seconds`, so it was stopped.
    public struct Stalled: Error, LocalizedError {
        public var seconds: Double
        public var errorDescription: String? { "The download stopped making progress (nothing new came for \(DownloadProcess.span(seconds))), so it was stopped." }
    }

    /// `timeout` is the most it may take; with `watch`, it's also stopped when it stops making progress.
    public static func run(_ executable: String, _ arguments: [String], timeout: Double = 600, watch: Watch? = nil) async throws -> Result {
        let child = Child()
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global().async {
                    do { continuation.resume(returning: try child.run(executable, arguments, timeout: timeout, watch: watch)) }
                    catch { continuation.resume(throwing: error) }
                }
            }
        } onCancel: { child.stop() }
    }

    /// "5 minutes", "40 seconds".
    static func span(_ seconds: Double) -> String {
        seconds >= 120 ? "\(Int((seconds / 60).rounded())) minutes" : "\(Int(seconds.rounded())) seconds"
    }

    /// The bytes of every file under `folder` (yt-dlp's .part files and fragments as they grow).
    static func bytes(in folder: URL) -> Int64 {
        guard let walk = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.fileSizeKey]) else { return 0 }
        var total: Int64 = 0
        for case let file as URL in walk { total += Int64((try? file.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0) }
        return total
    }

    private final class Child: @unchecked Sendable {
        let process = Process(), lock = NSLock()
        var stopped = false
        var stalled = false
        func stop() {
            lock.lock(); stopped = true; let running = process.isRunning; lock.unlock()
            if running {
                process.terminate()
                DispatchQueue.global().asyncAfter(deadline: .now() + 2) { [self] in
                    if process.isRunning { kill(process.processIdentifier, SIGKILL) }
                }
            }
        }
        func run(_ executable: String, _ arguments: [String], timeout: Double, watch: Watch?) throws -> Result {
            process.executableURL = URL(fileURLWithPath: executable); process.arguments = arguments
            var env = ProcessInfo.processInfo.environment
            env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:" + (env["PATH"] ?? "")
            process.environment = env
            let output = Pipe(), errors = Pipe()
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = output; process.standardError = errors
            lock.lock()
            if stopped { lock.unlock(); throw CancellationError() }
            do { try process.run() } catch { lock.unlock(); throw error }
            lock.unlock()
            let timer = DispatchWorkItem { [self] in stop() }
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: timer)
            let watcher = watch.map(progressWatcher)
            let group = DispatchGroup(), data = Buffer()
            group.enter(); DispatchQueue.global().async { data.out = output.fileHandleForReading.readDataToEndOfFile(); group.leave() }
            group.enter(); DispatchQueue.global().async { data.err = errors.fileHandleForReading.readDataToEndOfFile(); group.leave() }
            group.wait()
            // Not waitUntilExit(): on a dispatch thread it can miss the exit and wait for ever.
            while process.isRunning { usleep(5_000) }
            timer.cancel()
            watcher?.cancel()
            lock.lock(); let cancelled = stopped, stalledOut = stalled; lock.unlock()
            if stalledOut, let watch { throw Stalled(seconds: watch.stall) }
            if cancelled { throw RouteFailure.unavailable("The download was cancelled or reached its time limit.") }
            return Result(status: process.terminationStatus, stdout: String(decoding: data.out, as: UTF8.self), stderr: String(decoding: data.err, as: UTF8.self))
        }

        /// Looks at the folder now and then; stops the child once it hasn't grown for the watch's `stall`.
        private func progressWatcher(_ watch: Watch) -> DispatchSourceTimer {
            let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.global())
            var size = DownloadProcess.bytes(in: watch.folder), grew = Date()
            timer.schedule(deadline: .now() + watch.every, repeating: watch.every)
            timer.setEventHandler { [self] in
                let now = DownloadProcess.bytes(in: watch.folder)
                if now != size { size = now; grew = Date(); return }
                guard Date().timeIntervalSince(grew) >= watch.stall else { return }
                lock.lock(); stalled = true; lock.unlock()
                timer.cancel()
                stop()
            }
            timer.resume()
            return timer
        }
    }
    private final class Buffer: @unchecked Sendable { var out = Data(), err = Data() }
}
