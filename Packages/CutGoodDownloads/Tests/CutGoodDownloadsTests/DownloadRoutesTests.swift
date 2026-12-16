import XCTest
@testable import CutGoodDownloads

final class DownloadRoutesTests: XCTestCase {
    func scratch() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        return folder
    }
    func testUSBHTTPTransportDecodesChunkedAndRejectsTruncatedResponses() throws {
        let url = URL(string: "https://api.ipify.org")!
        let wire = Data("HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n4\r\ntest\r\n0\r\n\r\n".utf8)
        let (body, response) = try BoundHTTP.parse(wire, url: url)
        XCTAssertEqual(String(decoding: body, as: UTF8.self), "test")
        XCTAssertEqual(response.statusCode, 200)
        XCTAssertThrowsError(try BoundHTTP.parse(Data("HTTP/1.1 200 OK\r\nContent-Length: 12\r\n\r\nshort".utf8), url: url))
    }
    func testCancellationStopsTheChildPromptly() async throws {
        let started = Date()
        let job = Task { try await DownloadProcess.run("/bin/sleep", ["30"], timeout: 60) }
        try await Task.sleep(for: .milliseconds(150))
        job.cancel()
        do { _ = try await job.value; XCTFail("Cancelled child should throw") } catch {}
        XCTAssertLessThan(Date().timeIntervalSince(started), 4)
    }
    func testAWatchedDownloadCarriesOnWhileItGrowsAndStopsWhenItStalls() async throws {
        let folder = try scratch()
        // Writes a byte every 0.1 s for 1.2 s: longer than the stall, but never stalled.
        let growing = "for i in $(seq 12); do printf x >> \(folder.path)/a.part; sleep 0.1; done; echo done"
        let watch = DownloadProcess.Watch(folder: folder, stall: 0.6, every: 0.05)
        let result = try await DownloadProcess.run("/bin/sh", ["-c", growing], timeout: 30, watch: watch)
        XCTAssertEqual(result.stdout, "done\n")
        // Writes nothing: stopped after the stall, well before its own end, and said so.
        let started = Date()
        do {
            _ = try await DownloadProcess.run("/bin/sleep", ["20"], timeout: 30, watch: watch)
            XCTFail("A stalled download should stop")
        } catch let stalled as DownloadProcess.Stalled {
            XCTAssertEqual(stalled.seconds, 0.6)
            XCTAssertTrue(stalled.localizedDescription.contains("stopped making progress"), stalled.localizedDescription)
        }
        XCTAssertLessThan(Date().timeIntervalSince(started), 6)
    }
    func testAWatchedDownloadHasNoTenMinuteLimitAndAStallTriesTheNextRouteThenSaysSo() async throws {
        // A second route on this Mac's own closed port, so asking whether it answers never leaves the Mac.
        let calls = Calls(), spare = Route(name: "spare", proxy: "socks5h://127.0.0.1:9")
        let folder = try scratch()
        var fetcher = RoutedDownloads(executable: "fake", routes: [.home, spare], gate: HostGate(), locks: try scratch(), log: { _ in }) { _, args, timeout in
            await calls.add(args + ["timeout \(Int(timeout))"]); return .init(status: 0, stdout: "id")
        }
        fetcher.watched = { _, args, timeout, watch in
            await calls.add(args + ["watched \(Int(timeout)) \(watch.folder.lastPathComponent) \(Int(watch.stall))"])
            throw DownloadProcess.Stalled(seconds: watch.stall)
        }
        fetcher.spacing = 0...0
        do {
            _ = try await fetcher.perform(URL(string: "https://vimeo.com/one")!, extra: ["--print", "after_move:filepath"], metadataFirst: true, watching: folder)
            XCTFail("Every route stalled")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("stopped making progress (nothing new came for 5 minutes) through this Mac, spare"), error.localizedDescription)
        }
        let attempts = await calls.all
        XCTAssertEqual(attempts.count, 4)
        XCTAssertEqual(attempts[0].last, "timeout 90")
        XCTAssertEqual(attempts[1].last, "watched 14400 \(folder.lastPathComponent) 300")
    }
    func testLegacyPreferencesAndDefaultPhone() throws {
        let suite = "routes-tests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(["socks5h://warehouse:1080"], forKey: "routes")
        let routes = DownloadPreferences.ordered(Route.saved(defaults))
        XCTAssertEqual(routes.map(\.name), ["this Mac", "warehouse", "Simon’s iPhone (USB)"])
        Route.save(routes, defaults)
        XCTAssertEqual(Route.saved(defaults), routes)
        XCTAssertEqual(DownloadPreferences.ordered(routes, preferred: Route.iPhone.key("route")).first, .iPhone)
        XCTAssertNotEqual(Route.iPhone.key("youtube.com"), Route.home.key("youtube.com"))
    }
    func testUSBDetectionNeedsTheUSBServiceAndClientAddress() {
        let ports = "Hardware Port: Wi-Fi\nDevice: en0\n\nHardware Port: iPhone USB\nDevice: en7\nEthernet Address: xx"
        XCTAssertEqual(USBInterface.parse(ports: ports, addresses: ["en7": "172.20.10.2"]), USBInterface(name: "en7", address: "172.20.10.2"))
        XCTAssertNil(USBInterface.parse(ports: ports, addresses: ["en0": "172.20.10.2"]))
        XCTAssertNil(USBInterface.parse(ports: ports, addresses: ["en7": "192.168.1.2"]))
        XCTAssertNil(USBInterface.parse(ports: ports, addresses: ["en7": "172.20.10.1"]))
    }
    func testArgumentsBindPhoneAndPreserveCookiesWithoutLeakingToOtherSites() throws {
        let args = try YTDLPArguments.make(["--simulate"], url: "https://youtu.be/example", route: .iPhone, sourceAddress: "172.20.10.2", cookiesFrom: "firefox")
        XCTAssertTrue(args.contains("--source-address")); XCTAssertTrue(args.contains("172.20.10.2"))
        XCTAssertTrue(args.contains("--force-ipv4")); XCTAssertTrue(args.contains("--cookies-from-browser"))
        XCTAssertThrowsError(try YTDLPArguments.make([], url: "https://youtu.be/example", route: .iPhone))
        XCTAssertFalse(try YTDLPArguments.make([], url: "https://vimeo.com/1", route: .home, cookiesFrom: "firefox").contains("--cookies-from-browser"))
        XCTAssertNotEqual(HostGate.site("https://notyoutube.com/1"), "youtube.com")
    }
    func testBotAnd429RestOnlyTheFailedRouteAndMetadataComesFirst() async throws {
        for refusal in ["Sign in to confirm you're not a bot", "HTTP Error 429: Too Many Requests"] {
            let calls = Calls(), gate = HostGate(), warehouse = Route(name: "warehouse", proxy: "socks5h://warehouse:1080")
            var fetcher = RoutedDownloads(executable: "fake", routes: [.home, warehouse], gate: gate, locks: try scratch(), log: { _ in }) { _, args, _ in
                await calls.add(args)
                if args.contains("socks5h://warehouse:1080") { return .init(status: 0, stdout: args.contains("--simulate") ? "id" : "/download.mp4") }
                return .init(status: 1, stderr: refusal)
            }
            fetcher.spacing = 0...0
            let result = try await fetcher.perform(URL(string: "https://youtu.be/one")!, extra: ["--print", "after_move:filepath"], metadataFirst: true)
            XCTAssertEqual(result, "/download.mp4")
            let attempts = await calls.all
            XCTAssertEqual(attempts.count, 3)
            XCTAssertTrue(attempts[0].contains("--simulate")); XCTAssertTrue(attempts[1].contains("--simulate"))
            XCTAssertFalse(attempts[2].contains("--simulate"))
            let homeRest = await gate.restingUntil(Route.home.key("youtube.com"))
            let warehouseRest = await gate.restingUntil(warehouse.key("youtube.com"))
            XCTAssertNotNil(homeRest); XCTAssertNil(warehouseRest)
        }
    }
    func testUnpluggedPhoneFallsBackWithoutRunningOnIt() async throws {
        let calls = Calls()
        var fetcher = RoutedDownloads(executable: "fake", routes: [.iPhone, .home], gate: HostGate(), locks: try scratch(), log: { _ in }) { _, args, _ in
            await calls.add(args); return .init(status: 0, stdout: "metadata")
        }
        fetcher.phone = { throw RouteFailure.unavailable("unplugged") }
        _ = try await fetcher.perform(URL(string: "https://vimeo.com/one")!, extra: ["--simulate"])
        let attempts = await calls.all
        XCTAssertEqual(attempts.count, 1); XCTAssertFalse(attempts[0].contains("--source-address"))
    }
    func testFakePhonePassesItsAddressToMetadataAndDownload() async throws {
        let calls = Calls()
        var fetcher = RoutedDownloads(executable: "fake", routes: [.iPhone], gate: HostGate(), locks: try scratch(), log: { _ in }) { _, args, _ in
            await calls.add(args); return .init(status: 0, stdout: "okay")
        }
        fetcher.phone = { USBInterface(name: "en99", address: "172.20.10.3") }
        _ = try await fetcher.perform(URL(string: "https://vimeo.com/one")!, extra: ["--print", "after_move:filepath"], metadataFirst: true)
        let attempts = await calls.all
        XCTAssertEqual(attempts.count, 2)
        XCTAssertTrue(attempts.allSatisfy { $0.contains("172.20.10.3") })
    }
    func testRestsRefreshAcrossLiveGates() async throws {
        let file = try scratch().appendingPathComponent("rests.json")
        let first = HostGate(saving: file), second = HostGate(saving: file)
        try await first.enter("youtube.com")
        await first.leave("youtube.com", blocked: true)
        let next = await second.route(for: "youtube.com", among: [.home])
        XCTAssertNil(next)
    }
    func testTwoSlotsAcrossRoutesAndCancellationReleasesWaitingSlot() async throws {
        let folder = try scratch()
        let first = try await YouTubePermit.acquire(route: .home, folder: folder, spacing: 0...0)
        let second = try await YouTubePermit.acquire(route: .iPhone, folder: folder, spacing: 0...0)
        let third = Task { try await YouTubePermit.acquire(route: .home, folder: folder, spacing: 0...0) }
        try await Task.sleep(for: .milliseconds(250)); third.cancel()
        do { _ = try await third.value; XCTFail("Third job must wait") } catch is CancellationError {}
        first.release(); second.release()
        let next = try await YouTubePermit.acquire(route: .home, folder: folder, spacing: 0...0)
        next.release()
    }
    func testSpacingPersistsBetweenPermitInstances() async throws {
        let folder = try scratch()
        let first = try await YouTubePermit.acquire(route: .home, folder: folder, spacing: 0.3...0.3)
        first.release()
        let start = Date()
        let second = try await YouTubePermit.acquire(route: .home, folder: folder, spacing: 0.3...0.3)
        XCTAssertGreaterThanOrEqual(Date().timeIntervalSince(start), 0.25)
        second.release()
    }
    func testAnotherProcessSeesHeldSlotsAndCrashReleasesItsLock() async throws {
        let folder = try scratch()
        let first = try await YouTubePermit.acquire(route: .home, folder: folder, spacing: 0...0)
        let second = try await YouTubePermit.acquire(route: .home, folder: folder, spacing: 0...0)
        let script = "import fcntl,sys\nf=open(sys.argv[1],'a')\ntry:\n fcntl.flock(f,fcntl.LOCK_EX|fcntl.LOCK_NB)\n sys.exit(9)\nexcept BlockingIOError:\n sys.exit(0)"
        let check = try await DownloadProcess.run("/usr/bin/python3", ["-c", script, folder.appendingPathComponent("youtube-0.lock").path], timeout: 10)
        XCTAssertEqual(check.status, 0)
        first.release(); second.release()
        let crash = try await DownloadProcess.run("/usr/bin/python3", ["-c", "import fcntl,sys,os; f=open(sys.argv[1],'a'); fcntl.flock(f,fcntl.LOCK_EX); os._exit(0)", folder.appendingPathComponent("youtube-0.lock").path], timeout: 10)
        XCTAssertEqual(crash.status, 0)
        let released = try XCTUnwrap(FileLease.open(folder.appendingPathComponent("youtube-0.lock")))
        released.release()
    }
}
private actor Calls {
    var all: [[String]] = []
    func add(_ args: [String]) { all.append(args) }
}
