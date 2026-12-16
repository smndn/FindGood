import Foundation
import Darwin

public enum RouteFailure: Error, LocalizedError {
    case blocked(site: String, detail: String)
    case unavailable(String)
    public var errorDescription: String? {
        switch self {
        case .blocked(let site, let detail): "\(site): \(detail)"
        case .unavailable(let message): message
        }
    }
}

/// Kernel locks are released even when a worker crashes. Never remove a live lock file.
final class FileLease: @unchecked Sendable {
    private let lock = NSLock()
    private var descriptor: Int32
    private init(_ descriptor: Int32) { self.descriptor = descriptor }
    static func open(_ url: URL, wait: Bool = false) throws -> FileLease? {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let fd = Darwin.open(url.path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw RouteFailure.unavailable("Can't open the download lock folder.") }
        if flock(fd, LOCK_EX | (wait ? 0 : LOCK_NB)) == 0 { return FileLease(fd) }
        let busy = errno == EWOULDBLOCK
        close(fd)
        if busy { return nil }
        throw RouteFailure.unavailable("Can't lock the download pacing file.")
    }
    static func exclusive(_ url: URL) throws -> FileLease {
        guard let lease = try open(url, wait: true) else { throw RouteFailure.unavailable("Download lock unavailable.") }
        return lease
    }
    func release() {
        lock.lock(); defer { lock.unlock() }
        if descriptor >= 0 { flock(descriptor, LOCK_UN); close(descriptor); descriptor = -1 }
    }
    deinit { release() }
}

/// Two YouTube jobs across apps and CLI processes, with a shared start time for each route.
public final class YouTubePermit: @unchecked Sendable {
    public static var folder: URL {
        URL(fileURLWithPath: ProcessInfo.processInfo.environment["CUTGOOD_DOWNLOAD_LOCKS"]
            ?? SharedDownloadState.folder.path, isDirectory: true)
    }
    private let lease: FileLease
    private init(_ lease: FileLease) { self.lease = lease }
    public func release() { lease.release() }

    public static func acquire(route: Route, folder: URL = folder, spacing: ClosedRange<Double> = 3...8) async throws -> YouTubePermit {
        while true {
            try Task.checkCancellation()
            for slot in 0..<2 {
                if let lease = try FileLease.open(folder.appendingPathComponent("youtube-\(slot).lock")) {
                    do {
                        try await pace(route: route, folder: folder, spacing: spacing)
                        try Task.checkCancellation()
                        return YouTubePermit(lease)
                    } catch { lease.release(); throw error }
                }
            }
            try await Task.sleep(for: .milliseconds(150))
        }
    }

    private static func pace(route: Route, folder: URL, spacing: ClosedRange<Double>) async throws {
        let file = folder.appendingPathComponent("starts.json")
        while true {
            try Task.checkCancellation()
            var delay: Double = 0.15
            if let lock = try FileLease.open(folder.appendingPathComponent("starts.lock")) {
                defer { lock.release() }
                var starts = (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode([String: Double].self, from: $0) } ?? [:]
                let key = route.key("youtube.com"), now = Date().timeIntervalSince1970
                delay = (starts[key] ?? 0) - now
                if delay <= 0 {
                    starts[key] = now + Double.random(in: spacing)
                    try JSONEncoder().encode(starts).write(to: file, options: .atomic)
                    return
                }
            }
            try await Task.sleep(for: .seconds(min(max(delay, 0.05), 1)))
        }
    }
}

public enum YTDLPArguments {
    /// Explicitly clear inherited proxies on direct/USB routes. A missing phone must fail closed.
    public static func make(_ extra: [String], url: String, route: Route, sourceAddress: String? = nil,
                            cookiesFrom: String? = nil, deno: URL? = nil, ffmpeg: URL? = nil,
                            pot: URL? = nil, plugins: URL? = nil) throws -> [String] {
        var args = ["--ignore-config", "--no-playlist", "--no-progress", "--no-warnings", "--socket-timeout", "30", "--retries", "3", "--sleep-requests", "0.75",
                    "--proxy", route.proxy ?? ""]
        if route.usb == true {
            guard let sourceAddress else { throw RouteFailure.unavailable("Simon's iPhone (USB) isn't connected with Personal Hotspot on.") }
            args += ["--source-address", sourceAddress, "--force-ipv4"]
        }
        if let deno { args += ["--js-runtimes", "deno:\(deno.path)"] }
        if let ffmpeg { args += ["--ffmpeg-location", ffmpeg.deletingLastPathComponent().path] }
        if let pot, let plugins { args += ["--plugin-dirs", plugins.path, "--extractor-args", "youtubepot-bgutilcli:cli_path=\(pot.path)"] }
        if let cookiesFrom, !cookiesFrom.isEmpty, HostGate.site(url) == "youtube.com" { args += ["--cookies-from-browser", cookiesFrom] }
        return args + extra + ["--", url]
    }
    public static func blocked(_ text: String) -> Bool {
        let lower = text.lowercased()
        return ["sign in to confirm", "not a bot", "http error 429", "http 429", "too many requests"].contains(where: lower.contains)
    }
}

/// FindGood preferences. Other apps supply their own routes and sign-in to the runner.
public enum DownloadPreferences {
    public static var defaults: UserDefaults { UserDefaults(suiteName: "org.cutgood.findgood") ?? .standard }
    public static var cookiesFrom: String? { defaults.string(forKey: "cookiesFrom") }
    public static func ordered(_ saved: [Route], preferred: String? = nil) -> [Route] {
        var routes = saved
        if !routes.contains(where: \.isDirect) { routes.insert(.home, at: 0) }
        if !routes.contains(where: { $0.proxy != nil }) { routes.append(Route(name: "the warehouse", proxy: "socks5h://warehouse:1080")) }
        if !routes.contains(where: { $0.usb == true }) { routes.append(.iPhone) }
        if let preferred, let index = routes.firstIndex(where: { $0.key("route") == preferred }) {
            routes.insert(routes.remove(at: index), at: 0)
        }
        return routes
    }
    public static var routes: [Route] { ordered(Route.app, preferred: defaults.string(forKey: "defaultDownloadRoute")) }
}
