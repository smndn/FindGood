import Foundation

/// How fast each way of getting a clip's bytes has been lately (docs/VAULT.md, "Routes"), per route kind and location:
/// a rolling average of bytes a second, kept in FindGood's Application Support (`route-speeds.json`) so the next run
/// starts from what this Mac has measured. The route planner reads a `Table` of it.
public final class RouteSpeeds: @unchecked Sendable {
    /// One route's speed.
    public struct Measured: Codable, Equatable, Sendable {
        public var bytesPerSecond: Double
        /// How many transfers it is made from.
        public var samples: Int
        public var updated: Date
        public init(bytesPerSecond: Double, samples: Int = 1, updated: Date = Date()) {
            self.bytesPerSecond = bytesPerSecond; self.samples = samples; self.updated = updated
        }
    }

    /// Every route's speed, by `"<kind>:<locationId>"`.
    public struct Table: Codable, Equatable, Sendable {
        public static let currentSchema = "findgood.route-speeds.v1"
        public var schema = Self.currentSchema
        public var speeds: [String: Measured] = [:]
        public init(speeds: [String: Measured] = [:]) { self.speeds = speeds }

        public static func key(_ kind: VaultRoute.Kind, _ locationId: String) -> String { "\(kind.rawValue):\(locationId)" }

        /// The measured speed, nil when never measured.
        public func bytesPerSecond(_ kind: VaultRoute.Kind, locationId: String) -> Double? {
            speeds[Self.key(kind, locationId)]?.bytesPerSecond
        }

        /// Adds one transfer. The first sets the speed; each later one moves it `RouteSpeeds.weight` of the way, so a
        /// route that got slower (hotel Wi-Fi) shows it within a few transfers. Transfers too small to measure a speed
        /// (`RouteSpeeds.smallest` bytes, or no time) are left out: they measure the delay, not the speed.
        public mutating func record(_ kind: VaultRoute.Kind, locationId: String, bytes: Int64, seconds: Double, at: Date = Date()) {
            guard bytes >= RouteSpeeds.smallest, seconds > 0, seconds.isFinite else { return }
            let speed = Double(bytes) / seconds
            let key = Self.key(kind, locationId)
            if var measured = speeds[key] {
                measured.bytesPerSecond += (speed - measured.bytesPerSecond) * RouteSpeeds.weight
                measured.samples += 1
                measured.updated = at
                speeds[key] = measured
            } else {
                speeds[key] = Measured(bytesPerSecond: speed, samples: 1, updated: at)
            }
        }
    }

    /// How far each new transfer moves the average.
    public static let weight = 0.3
    /// Transfers smaller than this don't count (1 MB).
    public static let smallest: Int64 = 1 << 20

    public static var defaultURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("FindGood", isDirectory: true).appendingPathComponent("route-speeds.json")
    }
    public static let shared = RouteSpeeds(url: defaultURL)

    public let url: URL
    private let lock = NSLock()

    public init(url: URL) { self.url = url }

    /// What's measured so far (empty when nothing is, or the file can't be read).
    public var table: Table { lock.withLock { read() } }

    /// One transfer on a route: `bytes` in `seconds`. Read again from the file first, so another FindGood on this Mac
    /// (the app and the command line) doesn't lose its measurements, then saved atomically.
    public func record(_ kind: VaultRoute.Kind, locationId: String, bytes: Int64, seconds: Double, at: Date = Date()) {
        lock.withLock {
            var table = read()
            let before = table
            table.record(kind, locationId: locationId, bytes: bytes, seconds: seconds, at: at)
            guard table != before, let data = try? FileIO.encoder.encode(table) else { return }
            try? FileIO.writeAtomically(data, to: url)
        }
    }

    private func read() -> Table {
        guard let data = try? Data(contentsOf: url), let table = try? FileIO.decoder.decode(Table.self, from: data),
              table.schema == Table.currentSchema else { return Table() }
        return table
    }
}
