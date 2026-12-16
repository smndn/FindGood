import Foundation
import Dispatch

/// Runs synchronous, thread-blocking work (an `AVAssetReader` decode loop, waiting on
/// a child process) on its own GCD threads instead of Swift's cooperative pool.
///
/// The cooperative pool has about one thread per core. Blocking calls made directly
/// in async code hold those threads, so a handful of concurrent decodes can starve
/// every other task, including the AVFoundation `load` continuations those decodes
/// were started from, and the whole process stalls. Work run here blocks a GCD
/// thread instead, and the awaiting task is suspended, not holding a thread.
public enum BlockingWork {
    private static let queue = DispatchQueue(label: "org.cutgood.blocking-work", qos: .userInitiated, attributes: .concurrent)

    /// A cancellation flag the blocking work polls. Set when the awaiting task is
    /// cancelled; `onCancel` also runs then, for work that can be interrupted
    /// (e.g. `AVAssetReader.cancelReading()` or `Process.terminate()`).
    public final class Cancellation: @unchecked Sendable {
        private let lock = NSLock()
        private var cancelled = false
        public init() {}
        public var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return cancelled }
        /// Throws `CancellationError` once cancelled.
        public func check() throws { if isCancelled { throw CancellationError() } }
        func cancel() { lock.lock(); cancelled = true; lock.unlock() }
    }

    /// Runs `work` off the cooperative pool and returns its result. Cancelling the
    /// awaiting task sets the flag passed to `work` and calls `onCancel`; `work` is
    /// expected to notice and throw `CancellationError` promptly.
    public static func run<T: Sendable>(onCancel: @escaping @Sendable () -> Void = {},
                              _ work: @escaping @Sendable (Cancellation) throws -> T) async throws -> T {
        let cancellation = Cancellation()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<T, Error>) in
                queue.async {
                    do { continuation.resume(returning: try work(cancellation)) } catch { continuation.resume(throwing: error) }
                }
            }
        } onCancel: {
            cancellation.cancel()
            onCancel()
        }
    }
}
