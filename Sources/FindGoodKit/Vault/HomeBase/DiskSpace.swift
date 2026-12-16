import Foundation
import Darwin

/// How much room a drive has, and the room the home base always leaves free on it (docs/VAULT.md, "Free space"). The
/// base asks before it takes anything big: a request body it would spool, a trip file it would stage on the master, an
/// intake it would file into the Overlay library. A drive it can't ask about is never refused (writing to it says so).
///
/// `read` is how the drive is asked (tests pass their own, to pretend a drive is nearly full).
public struct DiskSpace: Sendable {
    /// One drive, as `read` sees it.
    public struct Volume: Equatable, Sendable {
        /// "LocalRAID".
        public var name: String
        /// Bytes that can be written now.
        public var available: Int64
        /// The drive's size.
        public var total: Int64
        public init(name: String, available: Int64, total: Int64) { self.name = name; self.available = available; self.total = total }
    }

    /// Too little room: on which drive, how much more is needed, and the room kept free there.
    public struct Shortfall: Equatable, Sendable {
        public var volume: Volume
        public var more: Int64
        public var reserve: Int64

        /// "The home base is out of space on LocalRAID: it needs 64 MB more and keeps 10 GB free."
        public var words: String {
            "The home base is out of space on \(volume.name): it needs \(DiskSpace.size(more)) more and keeps \(DiskSpace.size(reserve)) free."
        }
    }

    public var read: @Sendable (URL) -> Volume?
    /// The most kept free on a drive (default 10 GB).
    public var reserveCap: Int64
    /// A smaller drive keeps this share of its size free instead (default 2%).
    public var reserveFraction: Double

    public static let defaultReserve: Int64 = 10_000_000_000

    public init(reserveCap: Int64 = DiskSpace.defaultReserve, reserveFraction: Double = 0.02, read: @escaping @Sendable (URL) -> Volume?) {
        self.read = read; self.reserveCap = max(0, reserveCap); self.reserveFraction = max(0, reserveFraction)
    }

    /// This Mac's drives.
    public static let system = DiskSpace(read: { DiskSpace.readSystem($0) })

    /// The room kept free on `volume`: `reserveCap`, or `reserveFraction` of the drive when that's smaller.
    public func reserve(for volume: Volume) -> Int64 {
        let share = Double(max(0, volume.total)) * reserveFraction
        return min(reserveCap, share >= Double(Int64.max) ? Int64.max : Int64(share))
    }

    /// Nil when `bytes` fit on the drive `url` is on with the reserve still free (or the drive can't be asked).
    public func shortfall(_ bytes: Int64, at url: URL) -> Shortfall? {
        guard bytes > 0, let volume = read(url) else { return nil }
        let reserve = reserve(for: volume)
        let (need, overflow) = bytes.addingReportingOverflow(reserve)
        if overflow { return Shortfall(volume: volume, more: bytes, reserve: reserve) }
        guard need > volume.available else { return nil }
        return Shortfall(volume: volume, more: need - max(0, volume.available), reserve: reserve)
    }

    /// The base's 507 answer when `bytes` don't fit at `url`; nil when they do.
    public func refusal(_ bytes: Int64, at url: URL) -> VaultError? {
        shortfall(bytes, at: url).map { VaultError.insufficientStorage($0.words) }
    }

    /// "64 MB", "10 GB" (decimal, as Finder counts).
    public static func size(_ bytes: Int64) -> String { ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file) }

    /// The drive `url` is on (the nearest folder above it that exists, for a place not made yet): free space from
    /// `volumeAvailableCapacityForImportantUsage` (which counts what macOS can purge), else `statfs`; whichever says
    /// more, since some drives answer 0 to the first.
    public static func readSystem(_ url: URL) -> Volume? {
        var at = url.standardizedFileURL
        while !FileManager.default.fileExists(atPath: at.path) {
            let up = at.deletingLastPathComponent()
            guard up.path != at.path else { return nil }
            at = up
        }
        var info = statfs()
        let fs = statfs(at.path, &info) == 0 ? info : nil
        let values = try? at.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeTotalCapacityKey, .volumeNameKey])
        let important = values?.volumeAvailableCapacityForImportantUsage ?? 0
        let blocks = fs.map { Int64($0.f_bsize) } ?? 0
        let statAvailable = fs.map { Int64($0.f_bavail) * blocks } ?? 0
        let statTotal = fs.map { Int64($0.f_blocks) * blocks } ?? 0
        guard values != nil || fs != nil else { return nil }
        let mount = fs.map { info -> String in
            var path = info.f_mntonname
            return withUnsafePointer(to: &path) { $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXPATHLEN)) { String(cString: $0) } }
        }
        let name = values?.volumeName ?? mount.map { $0 == "/" ? "this Mac's drive" : ($0 as NSString).lastPathComponent } ?? "the drive"
        return Volume(name: name, available: max(important, statAvailable), total: Int64(values?.volumeTotalCapacity ?? 0) > 0
                      ? Int64(values!.volumeTotalCapacity!) : statTotal)
    }
}
