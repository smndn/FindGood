import Foundation

/// All Next download entry points, including metadata checks, use this route runner.
public struct RoutedDownloads: Sendable {
    public var routes: [Route]
    public var gate: HostGate
    public var executable: String
    public var cookiesFrom: String?
    public var locks: URL
    public var spacing: ClosedRange<Double> = 3...8
    public var log: @Sendable (String) -> Void
    public var run: @Sendable (String, [String], Double) async throws -> DownloadProcess.Result
    /// A download watched for progress (`perform(watching:)`): the executable, its arguments, the most it may take, and
    /// the watch.
    public var watched: @Sendable (String, [String], Double, DownloadProcess.Watch) async throws -> DownloadProcess.Result = {
        try await DownloadProcess.run($0, $1, timeout: $2, watch: $3)
    }
    /// How long a watched download may go without writing anything before it's stopped.
    public var stall: Double = 5 * 60
    /// The most a watched download may take however it's going: a safety net for a live stream that never ends.
    public var longest: Double = 4 * 60 * 60
    public var phone: @Sendable () async throws -> USBInterface = { try await USBInterface.detect() }

    public init(executable: String, routes: [Route] = DownloadPreferences.routes, gate: HostGate = .shared,
                cookiesFrom: String? = DownloadPreferences.cookiesFrom, locks: URL = YouTubePermit.folder,
                log: @escaping @Sendable (String) -> Void = { DownloadLog.write($0) },
                run: @escaping @Sendable (String, [String], Double) async throws -> DownloadProcess.Result = { try await DownloadProcess.run($0, $1, timeout: $2) }) {
        self.executable = executable; self.routes = routes; self.gate = gate
        self.cookiesFrom = cookiesFrom; self.locks = locks; self.log = log; self.run = run
    }

    /// Runs yt-dlp with `extra` on the first route that will take it. `metadataFirst` checks the link before downloading.
    /// `watching` is the folder a download writes into: given, the download isn't stopped by a clock (10 minutes before)
    /// but only when it stops making progress there (`stall`), so a long file comes down whole.
    public func perform(_ url: URL, extra: [String], metadataFirst: Bool = false, watching: URL? = nil) async throws -> String {
        let site = HostGate.site(url.absoluteString), label = site == "youtube.com" ? "YouTube" : site
        var failed = FailedExits()
        var stalled: [String] = []
        for route in routes {
            try Task.checkCancellation()
            guard await gate.route(for: site, among: [route]) != nil else {
                log("\(label) rested on \(route.name); trying the next route."); continue
            }
            let exit = await gate.exit(of: route)
            if let earlier = failed.matching(exit) {
                log("\(label): skipped \(route.name), the same exit as \(earlier)."); continue
            }
            do {
                let address = route.usb == true ? try await phone().address : nil
                if metadataFirst { _ = try await attempt(url, extra: ["--simulate", "--print", "id"], route: route, address: address, timeout: 90) }
                let watch = watching.map { DownloadProcess.Watch(folder: $0, stall: stall) }
                let result = try await attempt(url, extra: extra, route: route, address: address,
                                               timeout: watch != nil ? longest : metadataFirst ? 600 : 90, watch: watch)
                log("\(label): used \(route.name).")
                return result.stdout
            } catch is CancellationError { throw CancellationError() }
            catch {
                try Task.checkCancellation()
                if error is DownloadProcess.Stalled {
                    stalled.append(route.name)
                    log("\(label): the download stalled through \(route.name); trying the next route.")
                }
                if await gate.restingUntil(route.key(site)) != nil {
                    log("\(label) rested on \(route.name); trying the next route.")
                    failed.add(exit, route)
                } else {
                    log("\(label): \(route.name) couldn't complete the request; trying the next route.")
                    // A route that can't be reached says nothing about its exit; one that was reached and failed does.
                    if !route.isDirect, await !route.reachable() { await gate.down(route) } else { failed.add(exit, route) }
                }
            }
        }
        if !stalled.isEmpty {
            throw RouteFailure.unavailable("The download from \(label) stopped making progress (nothing new came for \(DownloadProcess.span(stall))) through \(stalled.joined(separator: ", ")), so it was stopped. Try again later, or another link.")
        }
        throw RouteFailure.unavailable("\(label) couldn't be fetched through any download route. Check Settings › Downloads; resting routes will be tried after their cooldown.")
    }

    private func attempt(_ url: URL, extra: [String], route: Route, address: String?, timeout: Double,
                         watch: DownloadProcess.Watch? = nil) async throws -> DownloadProcess.Result {
        let site = HostGate.site(url.absoluteString), key = route.key(site)
        try await gate.enter(key)
        let permit: YouTubePermit?
        do { permit = site == "youtube.com" ? try await YouTubePermit.acquire(route: route, folder: locks, spacing: spacing) : nil }
        catch { await gate.leave(key); throw error }
        defer { permit?.release() }
        // Another process may have rested this route while this request waited for a slot.
        if let until = await gate.restingUntil(key) {
            await gate.leave(key)
            throw RouteFailure.blocked(site: key, detail: "resting until \(until)")
        }
        let metadata = extra.contains("--simulate") || extra.contains("--skip-download")
        log("\(site == "youtube.com" ? "YouTube" : site): \(metadata ? "checking metadata" : "downloading") through \(route.name).")
        let result: DownloadProcess.Result
        do {
            let arguments = try YTDLPArguments.make(extra, url: url.absoluteString, route: route, sourceAddress: address,
                                                   cookiesFrom: cookiesFrom, deno: DownloadTools.find("deno"), ffmpeg: DownloadTools.find("ffmpeg"))
            if let watch { result = try await watched(executable, arguments, timeout, watch) }
            else { result = try await run(executable, arguments, timeout) }
        } catch { await gate.leave(key); throw error }
        let blocked = result.status != 0 && YTDLPArguments.blocked(result.stderr)
        await gate.leave(key, blocked: blocked)
        if blocked { throw RouteFailure.blocked(site: key, detail: "The site asked this route to rest.") }
        guard result.status == 0 else { throw RouteFailure.unavailable("The download failed through \(route.name).") }
        return result
    }

    public func picture(_ url: URL, into folder: URL) async throws -> URL {
        let site = HostGate.site(url.absoluteString)
        var failed = FailedExits()
        for route in routes {
            try Task.checkCancellation()
            guard await gate.route(for: site, among: [route]) != nil else { log("\(site) rested on \(route.name)."); continue }
            let exit = await gate.exit(of: route)
            if let earlier = failed.matching(exit) { log("\(site): skipped \(route.name), the same exit as \(earlier)."); continue }
            do {
                try await gate.enter(route.key(site))
                let response: (Data, URLResponse)
                do { response = try await route.session.data(from: url) }
                catch { await gate.leave(route.key(site)); throw error }
                let status = (response.1 as? HTTPURLResponse)?.statusCode ?? 0
                await gate.leave(route.key(site), blocked: status == 429)
                guard (200..<300).contains(status) else { throw RouteFailure.unavailable("The picture request failed.") }
                let target = folder.appendingPathComponent(UUID().uuidString + "-" + url.lastPathComponent)
                try response.0.write(to: target, options: .atomic)
                log("\(site): used \(route.name).")
                return target
            } catch { try Task.checkCancellation(); failed.add(exit, route); log("\(site): picture unavailable through \(route.name); trying the next route.") }
        }
        throw RouteFailure.unavailable("The picture couldn't be fetched through any download route.")
    }
}

/// The public addresses that have already failed in one request, so a route leaving by the same one is skipped.
struct FailedExits {
    private var names: [String: String] = [:]
    mutating func add(_ exit: String?, _ route: Route) { if let exit, names[exit] == nil { names[exit] = route.name } }
    func matching(_ exit: String?) -> String? { exit.flatMap { names[$0] } }
}

public enum DownloadLog {
    /// Only route names and outcomes are logged, never command arguments, cookies or proxy credentials.
    public static func write(_ text: String) {
        let line = Data((text + "\n").utf8)
        FileHandle.standardError.write(line)
        let folder = YouTubePermit.folder
        guard let lock = try? FileLease.exclusive(folder.appendingPathComponent("log.lock")) else { return }
        defer { lock.release() }
        let file = folder.appendingPathComponent("attempts.log")
        if !FileManager.default.fileExists(atPath: file.path) { FileManager.default.createFile(atPath: file.path, contents: nil, attributes: [.posixPermissions: 0o600]) }
        if let handle = try? FileHandle(forWritingTo: file) { defer { try? handle.close() }; _ = try? handle.seekToEnd(); try? handle.write(contentsOf: line) }
    }
}

public struct DownloadRouteStatus: Sendable {
    public var route: Route
    public var ip: String?
    public var state: String
    public var youtube: String
    /// The route this one leaves by the same public address as ("this Mac", an earlier route); nil when it's its own.
    public var sameExitAs: String? { didSet { exitNote = sameExitAs.map { "same exit as \($0)" } } }
    /// "same exit as this Mac", "different exit from this Mac", or nil before the check.
    public var exitNote: String?
    public var line: String { "\(route.name): \(state)\(exitNote.map { "; " + $0 } ?? ""); public IP \(ip ?? "—"); YouTube \(youtube)" }
    public init(route: Route, ip: String?, state: String, youtube: String) { self.route = route; self.ip = ip; self.state = state; self.youtube = youtube }
}

public enum DownloadRouteReport {
    public static func check(routes: [Route] = DownloadPreferences.routes, gate: HostGate = .shared) async -> [DownloadRouteStatus] {
        var results: [DownloadRouteStatus] = []
        for route in routes {
            var ip: String?, state = "down"
            do {
                if route.usb == true {
                    _ = try await USBInterface.detect()
                    guard let url = URL(string: "https://api.ipify.org") else { continue }
                    let (data, response) = try await route.session.data(from: url)
                    if (response as? HTTPURLResponse)?.statusCode == 200 { ip = String(decoding: data, as: UTF8.self) }
                } else {
                    let result = try await DownloadProcess.run("/usr/bin/curl", ["--silent", "--fail", "--max-time", "15", "--proxy", route.proxy ?? "", "https://api.ipify.org"], timeout: 20)
                    if result.status == 0 { ip = result.stdout.trimmingCharacters(in: .whitespacesAndNewlines) }
                }
                if ip?.isEmpty == true { ip = nil }
                if ip != nil { state = "up" }
            } catch { if route.usb == true { state = "not attached / hotspot unavailable" } }
            let until = await gate.restingUntil(route.key("youtube.com"))
            results.append(.init(route: route, ip: ip, state: state, youtube: until.map { "resting until \($0.formatted(date: .omitted, time: .shortened))" } ?? "ready (not probed)"))
        }
        return annotated(results)
    }

    /// Says which routes share an exit: with this Mac, else with an earlier route.
    public static func annotated(_ statuses: [DownloadRouteStatus]) -> [DownloadRouteStatus] {
        var results = statuses
        let homeIP = results.first(where: { $0.route.isDirect })?.ip
        for i in results.indices where !results[i].route.isDirect {
            guard let ip = results[i].ip else { continue }
            if ip == homeIP { results[i].sameExitAs = Route.home.name }
            else if let earlier = results[..<i].first(where: { !$0.route.isDirect && $0.ip == ip }) { results[i].sameExitAs = earlier.route.name }
            else if homeIP != nil { results[i].exitNote = "different exit from this Mac" }
        }
        return results
    }
}
