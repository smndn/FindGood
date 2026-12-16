import XCTest
@testable import CutGoodDownloads

/// Routes that reach the web from the same public address count as one: the office's Studio and the warehouse share
/// 202.80.150.18, the Mac mini at home has its own. A rest on one rests the others; after one fails, the next tried
/// leaves by a different address; Settings says which share.
final class RouteExitsTests: XCTestCase {
    static let warehouse = Route(name: "the warehouse", proxy: "socks5h://warehouse:1080")
    static let mini: Route = { var route = Route(name: "Mac mini", proxy: "socks5h://u:p@100.100.64.13:1081"); route.shared = "mini01"; return route }()
    static let air: Route = { var route = Route(name: "MacBook Air", proxy: "socks5h://u:p@100.99.3.91:1081"); route.shared = "air001"; return route }()
    static let office = "202.80.150.18", home = "115.186.206.192"
    static let exits = RouteExits(ips: [Route.home.exitKey: office, warehouse.exitKey: office, mini.exitKey: home, air.exitKey: home], checked: Date())

    func scratch() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        return folder
    }

    func testGroupsAndSiblings() {
        let exits = Self.exits
        XCTAssertTrue(exits.sameExit(.home, Self.warehouse))
        XCTAssertFalse(exits.sameExit(.home, Self.mini))
        XCTAssertFalse(exits.sameExit(.home, .iPhone), "a route that hasn't been seen shares with nobody")
        XCTAssertEqual(exits.groups([.home, Self.mini, Self.warehouse, .iPhone, Self.air]).map { $0.map(\.name) },
                       [["this Mac", "the warehouse"], ["Mac mini", "MacBook Air"], ["Simon’s iPhone (USB)"]])
        XCTAssertEqual(exits.siblings(ofKey: Self.warehouse.key("youtube.com")), ["youtube.com"])
        XCTAssertEqual(exits.siblings(ofKey: "youtube.com"), ["youtube.com via the warehouse"])
        XCTAssertEqual(exits.siblings(ofKey: Self.mini.key("vimeo.com")), ["vimeo.com via MacBook Air"])
        XCTAssertEqual(exits.siblings(ofKey: Route.iPhone.key("youtube.com")), [])
        XCTAssertEqual(exits.siblings(ofKey: Self.warehouse.downKey), [], "being out of reach is the route's own")
    }

    func testRecheckedWhenTheNetworkChangesButNotTooOften() {
        let now = Date()
        let exits = RouteExits(ips: [:], checked: now.addingTimeInterval(-30), network: "wifi-office")
        XCTAssertFalse(exits.due(network: "wifi-office", at: now))
        XCTAssertFalse(exits.due(network: "wifi-home", at: now), "a minute apart at most, even when the network changes")
        XCTAssertTrue(exits.due(network: "wifi-home", at: now.addingTimeInterval(60)))
        XCTAssertFalse(exits.due(network: "wifi-office", at: now.addingTimeInterval(3600)))
        XCTAssertTrue(exits.due(network: "wifi-office", at: now.addingTimeInterval(7 * 3600)), "every few hours anyway")
        XCTAssertTrue(RouteExits().due(network: nil), "never checked")
    }

    func testSavedForTheOtherProcesses() throws {
        let file = try scratch().appendingPathComponent("exits.json")
        Self.exits.save(file)
        let read = RouteExits.load(file)
        XCTAssertEqual(read.ips, Self.exits.ips)
        XCTAssertEqual(read.checked.timeIntervalSince1970, Self.exits.checked.timeIntervalSince1970, accuracy: 1)
    }

    func testAYouTubeRestOnOneRestsTheOthersWithThatExit() async throws {
        let folder = try scratch()
        let gate = HostGate(saving: folder.appendingPathComponent("rests.json"), exits: folder.appendingPathComponent("exits.json"))
        await gate.useExits(Self.exits)
        let key = Self.warehouse.key("youtube.com")
        try await gate.enter(key)
        await gate.leave(key, blocked: true)
        let homeRest = await gate.restingUntil("youtube.com"), warehouseRest = await gate.restingUntil(key)
        XCTAssertNotNil(homeRest, "this Mac leaves by the same address, so YouTube rests there too")
        XCTAssertEqual(homeRest, warehouseRest)
        let miniRest = await gate.restingUntil(Self.mini.key("youtube.com"))
        XCTAssertNil(miniRest)
        let picked = await gate.route(for: "youtube.com", among: [.home, Self.warehouse, Self.mini])
        XCTAssertEqual(picked, Self.mini)
        let otherSite = await gate.restingUntil(Self.warehouse.key("vimeo.com"))
        XCTAssertNil(otherSite, "only the site that pushed back")

        // Another process (the command line) reads the shared rest and the exits from disk.
        let other = HostGate(saving: folder.appendingPathComponent("rests.json"), exits: folder.appendingPathComponent("exits.json"))
        let seen = await other.restingUntil("youtube.com")
        XCTAssertNotNil(seen)
        let exit = await other.exit(of: Self.mini)
        XCTAssertEqual(exit, Self.home)
    }

    func testWithoutExitsEachRouteRestsAlone() async throws {
        let gate = HostGate()
        try await gate.enter(Self.warehouse.key("youtube.com"))
        await gate.leave(Self.warehouse.key("youtube.com"), blocked: true)
        let homeRest = await gate.restingUntil("youtube.com")
        XCTAssertNil(homeRest)
    }

    func testAfterAFailureTheSameExitIsSkipped() async throws {
        let gate = HostGate()
        await gate.useExits(Self.exits)
        let tried = TriedCalls(), logs = TriedCalls()
        let fetcher = RoutedDownloads(executable: "fake", routes: [.home, Self.warehouse, Self.mini, Self.air], gate: gate, locks: try scratch(),
                                      log: { line in Task { await logs.add([line]) } }) { _, args, _ in
            await tried.add(args)
            if args.contains(Self.mini.proxy!) { return .init(status: 0, stdout: "/clip.mp4") }
            return .init(status: 1, stderr: "ERROR: Unable to extract video data")
        }
        let output = try await fetcher.perform(URL(string: "https://vimeo.com/123")!, extra: ["-o", "x"])
        XCTAssertEqual(output, "/clip.mp4")
        let proxies = await tried.all.map { $0[$0.firstIndex(of: "--proxy")! + 1] }
        XCTAssertEqual(proxies, ["", Self.mini.proxy!], "this Mac failed, so the warehouse (same address) was skipped and the Mac mini tried")
        try await Task.sleep(for: .milliseconds(50))
        let lines = await logs.all.flatMap { $0 }
        XCTAssertTrue(lines.contains("vimeo.com: skipped the warehouse, the same exit as this Mac."), lines.joined(separator: "\n"))
        XCTAssertFalse(lines.joined().contains("u:p"), "the log never shows a route's sign-in")
    }

    func testSettingsSaysWhichRoutesShareAnExit() {
        let statuses = DownloadRouteReport.annotated([
            .init(route: .home, ip: Self.office, state: "up", youtube: "ready"),
            .init(route: Self.mini, ip: Self.home, state: "up", youtube: "ready"),
            .init(route: Self.warehouse, ip: Self.office, state: "up", youtube: "ready"),
            .init(route: Self.air, ip: Self.home, state: "up", youtube: "ready"),
            .init(route: .iPhone, ip: nil, state: "down", youtube: "ready"),
        ])
        XCTAssertEqual(statuses.map(\.sameExitAs), [nil, nil, "this Mac", "Mac mini", nil])
        XCTAssertEqual(statuses[1].exitNote, "different exit from this Mac")
        XCTAssertEqual(statuses[2].line, "the warehouse: up; same exit as this Mac; public IP 202.80.150.18; YouTube ready")
        let exits = RouteExits(statuses)
        XCTAssertEqual(exits.ips.count, 4)
        XCTAssertTrue(exits.sameExit(Self.mini, Self.air))
    }
}

private actor TriedCalls {
    var all: [[String]] = []
    func add(_ args: [String]) { all.append(args) }
}
