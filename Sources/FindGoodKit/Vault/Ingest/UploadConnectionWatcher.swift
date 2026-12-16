import Foundation
import Network

/// Tells an `UploadQueue` what the network is like (`NWPathMonitor`): no connection, a good one, or an expensive or
/// constrained one (a phone hotspot, Low Data Mode), which waits unless sending on those is allowed.
public final class UploadConnectionWatcher: @unchecked Sendable {
    private let monitor = NWPathMonitor()

    public init(queue: UploadQueue) {
        monitor.pathUpdateHandler = { path in
            let connection = Self.connection(satisfied: path.status == .satisfied, expensive: path.isExpensive, constrained: path.isConstrained)
            Task { await queue.setConnection(connection) }
        }
        monitor.start(queue: DispatchQueue(label: "findgood.ingest.connection"))
    }

    public static func connection(satisfied: Bool, expensive: Bool, constrained: Bool) -> UploadQueue.Connection {
        guard satisfied else { return .offline }
        return expensive || constrained ? .expensive : .good
    }

    public func stop() { monitor.cancel() }

    deinit { monitor.cancel() }
}
