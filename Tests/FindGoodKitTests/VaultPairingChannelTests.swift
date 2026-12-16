import XCTest
import Foundation
@testable import FindGoodKit

/// Pairing only over Tailscale or on the base itself (review round 4, C1: the 6-digit code falls to an offline search in
/// about two seconds by anyone who sees a pairing's proof). The address checks are pure and tested on their own; the base
/// and the Mac are then tested end to end, a LAN or Tailscale peer stood in through `VaultPairingChannel.seen` (every
/// server listens on 127.0.0.1, port 0, and is stopped in tearDown). A legacy pass (M2) can do nothing but be replaced.
final class VaultPairingChannelTests: XCTestCase {
    var root: URL!
    var vaults: [VaultServer] = []
    let session = URLSession(configuration: .ephemeral)
    static let baseId = "loc_studiobasezzzzzzzzzzzzzz"
    static let macScopes: [VaultScope] = [.read, .preview, .original, .intake, .suggest, .mirror]
    /// The base's own Tailscale addresses, as its interfaces would say.
    static let studio = ["100.101.102.103", "fd7a:115c:a1e0::abcd"]
    static let lanPeer = ("192.168.1.20", "192.168.1.5")
    static let tailnetPeer = ("100.64.1.2", "100.101.102.103")

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("vault-pair-channel-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        Recorder.requests = []
    }

    override func tearDown() async throws {
        for v in vaults { v.stop() }
        vaults = []
        LibraryStore.shared.forget()
        if let root { try? FileManager.default.removeItem(at: root) }
    }

    // MARK: Helpers

    final class Box<T>: @unchecked Sendable {
        let lock = NSLock()
        private var value: T
        init(_ value: T) { self.value = value }
        var get: T { lock.withLock { value } }
        func set(_ v: T) { lock.withLock { value = v } }
    }

    /// A base on 127.0.0.1 whose connections look like `seen` (nil: as they are, loopback).
    func makeBase(tokens: VaultTokens? = nil, seen: Box<(String, String)>? = nil) async throws -> (URL, VaultTokens) {
        let tokens = tokens ?? VaultTokens(url: root.appendingPathComponent("tokens.json"))
        let broll = Library(root: root.appendingPathComponent("BRoll", isDirectory: true))
        try broll.label(.broll, name: "B-roll")
        var configuration = VaultServer.Configuration(libraries: [broll], name: "Studio", version: "test", port: 0, listen: .local,
                                                      stateFolder: root.appendingPathComponent("state", isDirectory: true), tokens: tokens)
        configuration.baseLocationId = Self.baseId
        if let seen {
            configuration.pairingChannel = VaultPairingChannel(ownTailscale: { Self.studio }, seen: { _, _ in
                let (remote, local) = seen.get
                return (remote, local)
            })
        }
        let server = VaultServer(configuration: configuration)
        let url = URL(string: "http://127.0.0.1:\(try await server.start())")!
        vaults.append(server)
        return (url, tokens)
    }

    func macCode(_ tokens: VaultTokens) throws -> String { try tokens.makePairCode(scopes: Self.macScopes, kind: .device) }

    func pair(_ base: URL, code: String) async throws -> VaultPairResult {
        try await VaultClient.pair(base: base, code: code, deviceName: "Laptop", scopes: Self.macScopes, kind: .device, session: session)
    }

    /// Notes every request a session would send, and answers none of them.
    final class Recorder: URLProtocol {
        nonisolated(unsafe) static var requests: [URLRequest] = []
        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func startLoading() {
            Self.requests.append(request)
            client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost))
        }
        override func stopLoading() {}
    }

    func recordingSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [Recorder.self]
        return URLSession(configuration: configuration)
    }

    // MARK: Addresses, by their bytes

    func testAddressesAreReadByTheirBytes() {
        XCTAssertEqual(VaultIPAddress("100.64.0.0")?.isTailscale, true)
        XCTAssertEqual(VaultIPAddress("100.127.255.255")?.isTailscale, true)
        XCTAssertEqual(VaultIPAddress("100.63.255.255")?.isTailscale, false)
        XCTAssertEqual(VaultIPAddress("100.128.0.0")?.isTailscale, false)
        XCTAssertEqual(VaultIPAddress("fd7a:115c:a1e0::1")?.isTailscale, true)
        XCTAssertEqual(VaultIPAddress("FD7A:115C:A1E0:ffff::1")?.isTailscale, true)
        XCTAssertEqual(VaultIPAddress("fd7a:115c:a1e1::1")?.isTailscale, false, "outside the /48")
        XCTAssertEqual(VaultIPAddress("fd7a:115c::1")?.isTailscale, false)
        // IPv4 carried in IPv6 is the IPv4 address itself, in either spelling.
        XCTAssertEqual(VaultIPAddress("::ffff:100.64.1.2"), VaultIPAddress("100.64.1.2"))
        XCTAssertEqual(VaultIPAddress("::ffff:7f00:1")?.isLoopback, true)
        XCTAssertEqual(VaultIPAddress("::ffff:100.64.1.2")?.description, "100.64.1.2")
        // NAT64's well-known prefix wrapping a Tailscale address is not Tailscale.
        XCTAssertEqual(VaultIPAddress("64:ff9b::6440:102")?.isTailscale, false)
        XCTAssertEqual(VaultIPAddress("::100.64.1.2")?.isTailscale, false, "IPv4-compatible (deprecated) isn't mapped")
        XCTAssertEqual(VaultIPAddress("[::1]")?.isLoopback, true)
        XCTAssertEqual(VaultIPAddress("127.8.9.10")?.isLoopback, true)
        XCTAssertEqual(VaultIPAddress("fe80::1%utun4"), VaultIPAddress("fe80::1"))
        XCTAssertNil(VaultIPAddress("localhost"))
        XCTAssertNil(VaultIPAddress("100.64.1.2.evil.example"))
        XCTAssertNil(VaultIPAddress(""))
    }

    // MARK: The base: which way a connection came

    func testTheBaseJudgesAConnectionByWhereItCameFromAndArrived() {
        func kind(_ remote: String?, _ local: String?, own: [String] = VaultPairingChannelTests.studio) -> VaultPairingChannel.Kind {
            VaultPairingChannel.kind(remote: remote, local: local, ownTailscale: own)
        }
        // On this Mac.
        XCTAssertEqual(kind("127.0.0.1", "127.0.0.1"), .loopback)
        XCTAssertEqual(kind("127.0.0.5", "127.0.0.1"), .loopback)
        XCTAssertEqual(kind("::1", "::1"), .loopback)
        XCTAssertEqual(kind("::ffff:127.0.0.1", "::ffff:127.0.0.1"), .loopback)
        // Over Tailscale: a tailnet peer arriving on one of this Mac's own Tailscale addresses.
        XCTAssertEqual(kind("100.64.1.2", "100.101.102.103"), .tailscale)
        XCTAssertEqual(kind("::ffff:100.64.1.2", "::ffff:100.101.102.103"), .tailscale, "IPv4-mapped is judged as the IPv4 address")
        XCTAssertEqual(kind("fd7a:115c:a1e0::5", "fd7a:115c:a1e0::abcd"), .tailscale)
        XCTAssertEqual(kind("fd7a:115c:a1e0::5%utun4", "fd7a:115c:a1e0::abcd%utun4"), .tailscale)
        // Everything else.
        XCTAssertEqual(kind("100.64.1.2", "192.168.1.5"), .other, "a 100.x peer arriving on the LAN interface")
        XCTAssertEqual(kind("::ffff:100.64.1.2", "::ffff:192.168.1.5"), .other, "the same, IPv4-mapped")
        XCTAssertEqual(kind("100.64.1.2", "100.90.0.1"), .other, "arrived on a 100.x address that isn't this Mac's Tailscale one (a carrier's)")
        XCTAssertEqual(kind("192.168.1.20", "100.101.102.103"), .other, "a LAN peer to the Tailscale address")
        XCTAssertEqual(kind("192.168.1.20", "192.168.1.5"), .other)
        XCTAssertEqual(kind("8.8.8.8", "192.168.1.5"), .other)
        XCTAssertEqual(kind("127.0.0.1", "192.168.1.5"), .other)
        XCTAssertEqual(kind("192.168.1.20", "127.0.0.1"), .other)
        XCTAssertEqual(kind("64:ff9b::6440:102", "100.101.102.103"), .other, "NAT64 of a Tailscale address")
        XCTAssertEqual(kind("fd7a:115c:a1e1::5", "fd7a:115c:a1e0::abcd"), .other)
        XCTAssertEqual(kind(nil, "127.0.0.1"), .other)
        XCTAssertEqual(kind("127.0.0.1", nil), .other)
        XCTAssertEqual(kind("localhost", "localhost"), .other, "names are never judged")
        XCTAssertEqual(kind("100.64.1.2", "100.101.102.103", own: []), .other, "Tailscale isn't running here")
    }

    /// What the base reads as its own Tailscale addresses is only ever in Tailscale's ranges (whatever this Mac has).
    func testThisMacsOwnTailscaleAddressesAreInTailscalesRanges() {
        for address in VaultPairingChannel.ownTailscaleAddresses() {
            XCTAssertEqual(VaultIPAddress(address)?.isTailscale, true, address)
        }
    }

    // MARK: The base: pairing refused from anywhere but Tailscale and this Mac

    /// Fails on 43e62f9 (where a pairing from anywhere the listener lets in is taken): a pairing from the LAN is refused
    /// in FindGood's words, without using the code up or counting as a wrong code, and no pass is made.
    func testPairingFromTheLANIsRefused() async throws {
        let seen = Box(Self.lanPeer)
        let (base, tokens) = try await makeBase(seen: seen)
        let code = try macCode(tokens)
        do {
            _ = try await pair(base, code: code)
            XCTFail("a pairing from the LAN was taken")
        } catch let error as VaultError {
            XCTAssertEqual(error.code, "pair_over_tailscale")
            XCTAssertEqual(error.message, "Pair over Tailscale: open FindGood on this Mac with Tailscale on and use the Studio's Tailscale address.")
        }
        XCTAssertTrue(tokens.list().isEmpty, "no pass was made")
        // Wrong codes from the LAN are turned away before they're tried, so they never slow the right one down.
        for _ in 0..<8 { _ = try? await pair(base, code: code == "000000" ? "000001" : "000000") }
        // The same code still works once the Mac comes over Tailscale.
        seen.set(Self.tailnetPeer)
        let mac = try await pair(base, code: code)
        XCTAssertEqual(mac.baseId, Self.baseId)
        XCTAssertEqual(tokens.list().map(\.id), [mac.tokenId])
    }

    /// A 100.x peer that arrived on the LAN interface (posing as a tailnet address there) is refused.
    func testATailscaleLookingPeerOnTheLANInterfaceIsRefused() async throws {
        let (base, tokens) = try await makeBase(seen: Box(("100.64.1.2", "192.168.1.5")))
        do {
            _ = try await pair(base, code: try macCode(tokens))
            XCTFail("a 100.x peer on the LAN interface paired")
        } catch let error as VaultError {
            XCTAssertEqual(error.code, "pair_over_tailscale")
        }
        XCTAssertTrue(tokens.list().isEmpty)
    }

    /// A LAN peer that says it's 100.x in every header a proxy might use is still the LAN peer it is: headers are never read.
    func testALANPeerClaimingTailscaleInAHeaderIsRefused() async throws {
        let (base, tokens) = try await makeBase(seen: Box(Self.lanPeer))
        let code = try macCode(tokens)
        let nonce = VaultTrust.makeNonce()
        let ask = VaultPairRequest(nonce: nonce, codeProof: VaultPairing.codeProof(codeKey: VaultPairing.codeKey(code), nonce: nonce, kind: .device,
                                                                                   scopes: Self.macScopes, deviceName: "Laptop"),
                                   deviceName: "Laptop", scopes: Self.macScopes, kind: .device)
        var request = URLRequest(url: base.appendingPathComponent("v1/pair"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("100.64.1.2", forHTTPHeaderField: "X-Forwarded-For")
        request.setValue("100.64.1.2", forHTTPHeaderField: "X-Real-IP")
        request.setValue("for=100.64.1.2", forHTTPHeaderField: "Forwarded")
        request.setValue("100.64.1.2", forHTTPHeaderField: "Tailscale-User-Login")
        let (data, response) = try await session.upload(for: request, from: try VaultJSON.encoder.encode(ask))
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 403)
        XCTAssertEqual(try VaultJSON.decoder.decode(VaultErrorBody.self, from: data).error, "pair_over_tailscale")
        XCTAssertTrue(tokens.list().isEmpty)
        XCTAssertNoThrow(try tokens.pair(code: code, deviceName: "Laptop"), "the code wasn't used up")
    }

    /// Over Tailscale, and on this Mac (the listener's own addresses, loopback here), a pairing goes ahead.
    func testPairingOverTailscaleOrOnThisMacGoesAhead() async throws {
        let (tailnet, tailnetTokens) = try await makeBase(seen: Box(Self.tailnetPeer))
        let viaTailscale = try await pair(tailnet, code: try macCode(tailnetTokens))
        XCTAssertEqual(viaTailscale.baseId, Self.baseId)

        root = root.appendingPathComponent("second", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let (local, localTokens) = try await makeBase()   // the real channel: this connection is 127.0.0.1 to 127.0.0.1
        let onThisMac = try await pair(local, code: try macCode(localTokens))
        let client = VaultClient(base: local, token: onThisMac.token, tokenId: onThisMac.tokenId, pinnedBaseId: onThisMac.baseId, session: session)
        _ = try await client.libraries()
    }

    // MARK: The Mac: refuses anything but Tailscale or itself before sending a byte

    func testTheMacRefusesALANOrPublicAddressBeforeSendingAnything() async throws {
        let recording = recordingSession()
        let addresses = ["http://192.168.1.20:7788", "http://10.0.0.5:7788", "http://172.16.4.4:7788", "http://studio.local:7788", "http://studio:7788",
                         "http://8.8.8.8:7788", "http://[fe80::1]:7788", "http://[fc00::1]:7788", "http://100.128.0.1:7788", "http://[fd7a:115c:a1e1::1]:7788",
                         "http://simons-mac-studio.tail2b4c.ts.net.evil.example:7788", "http://ts.net.evil.example:7788"]
        for text in addresses {
            do {
                _ = try await VaultClient.pair(base: URL(string: text)!, code: "123456", deviceName: "Laptop", scopes: Self.macScopes, kind: .device, session: recording)
                XCTFail("paired with \(text)")
            } catch let error as VaultError {
                XCTAssertEqual(error.code, "pair_over_tailscale", text)
                XCTAssertTrue(error.message.contains("Tailscale"), error.message)
            }
        }
        XCTAssertTrue(Recorder.requests.isEmpty, "sent \(Recorder.requests.compactMap(\.url))")
    }

    /// A Tailscale address only counts when it leads through Tailscale: a `*.ts.net` name the network's DNS points at the
    /// LAN, Tailscale off on this Mac, or a route that would leave through Wi-Fi, are all refused before anything is sent.
    func testATailscaleAddressMustLeadThroughTailscale() async throws {
        let name = URL(string: "http://simons-mac-studio.tail2b4c.ts.net:7788")!
        let own = ["100.80.1.1", "fd7a:115c:a1e0::77"]
        func route(resolve: [String], source: String?, own: [String] = own) -> VaultPairingRoute {
            VaultPairingRoute(resolve: { _ in resolve }, source: { _ in source }, ownTailscale: { own })
        }
        func refused(_ url: URL, _ route: VaultPairingRoute, _ why: String) {
            XCTAssertThrowsError(try route.target(url), why) { XCTAssertEqual(($0 as? VaultError)?.code, "pair_over_tailscale", why) }
        }
        refused(name, route(resolve: ["192.168.1.20"], source: "192.168.1.5"), "DNS pointed the name at the LAN")
        refused(name, route(resolve: [], source: nil), "the name didn't resolve")
        refused(name, route(resolve: ["100.101.102.103"], source: "100.80.1.1", own: []), "Tailscale is off on this Mac")
        refused(name, route(resolve: ["100.101.102.103"], source: "192.168.1.5"), "the route leaves through Wi-Fi")
        refused(URL(string: "http://100.101.102.103:7788")!, route(resolve: [], source: "192.168.1.5"), "a literal routed through Wi-Fi")

        // Through Tailscale: the pairing goes to the Tailscale address the name leads to (a later DNS answer can't move it).
        let good = route(resolve: ["192.168.1.20", "100.101.102.103"], source: "100.80.1.1")
        XCTAssertEqual(try good.target(name).absoluteString, "http://100.101.102.103:7788")
        XCTAssertEqual(try good.target(URL(string: "http://SIMONS-MAC-STUDIO.tail2b4c.ts.net.:7788")!).absoluteString, "http://100.101.102.103:7788")
        XCTAssertEqual(try route(resolve: [], source: "fd7a:115c:a1e0::77").target(URL(string: "http://[fd7a:115c:a1e0::5]:7788")!).absoluteString,
                       "http://[fd7a:115c:a1e0::5]:7788")
        XCTAssertEqual(try route(resolve: ["fd7a:115c:a1e0::5"], source: "fd7a:115c:a1e0::77").target(name).absoluteString,
                       "http://[fd7a:115c:a1e0::5]:7788")
        // This Mac itself needs no Tailscale.
        let none = route(resolve: [], source: nil, own: [])
        for text in ["http://localhost:7788", "http://127.0.0.1:7788", "http://[::1]:7788", "http://127.0.0.2:7788"] {
            XCTAssertEqual(try none.target(URL(string: text)!).absoluteString, text)
        }
        // By text alone (the app's field): what may be typed.
        XCTAssertTrue(VaultPairingRoute.isPairable(host: "simons-mac-studio.tail2b4c.ts.net"))
        XCTAssertTrue(VaultPairingRoute.isPairable(host: "100.101.102.103"))
        XCTAssertTrue(VaultPairingRoute.isPairable(host: "[fd7a:115c:a1e0::5]"))
        XCTAssertTrue(VaultPairingRoute.isPairable(host: "localhost"))
        XCTAssertFalse(VaultPairingRoute.isPairable(host: "studio.local"))
        XCTAssertFalse(VaultPairingRoute.isPairable(host: "192.168.1.20"))
        XCTAssertFalse(VaultPairingRoute.isPairable(host: "ts.net.evil.example"))
    }

    /// The real route check on this Mac: toward itself it sends from loopback; toward a LAN address never from a
    /// Tailscale address (so a LAN address can't pass for one).
    func testTheRouteCheckReadsTheKernelsChoice() {
        XCTAssertEqual(VaultPairingRoute.sourceAddress(toward: "127.0.0.1"), "127.0.0.1")
        if let lan = VaultPairingRoute.sourceAddress(toward: "192.168.1.1") {
            XCTAssertNotEqual(VaultIPAddress(lan)?.isTailscale, true, lan)
        }
    }

    // MARK: M2. A legacy pass does nothing but get replaced

    /// A pass from before signing (no kind in the tokens file): the hello still proves the base, and pairing again works,
    /// but every other call, health and reads included, whatever the scope, is refused with the words the Mac shows (the
    /// refusal is signed), and the refused calls don't count as uses.
    func testALegacyPassIsRefusedEverywhereButHelloAndPair() async throws {
        let tokensURL = root.appendingPathComponent("tokens.json")
        let old = try VaultTokens(url: tokensURL).add(name: "Old Laptop", scopes: Self.macScopes, kind: .device)
        let narrow = try VaultTokens(url: tokensURL).add(name: "Old iPad", scopes: [.read], kind: .device)
        var file = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: tokensURL)) as? [String: Any])
        var list = try XCTUnwrap(file["tokens"] as? [[String: Any]])
        for i in list.indices { list[i].removeValue(forKey: "kind") }
        file["tokens"] = list
        try JSONSerialization.data(withJSONObject: file).write(to: tokensURL)
        let (base, tokens) = try await makeBase(tokens: VaultTokens(url: tokensURL))
        XCTAssertEqual(tokens.list().map(\.isLegacy), [true, true])

        let legacy = VaultClient(base: base, token: old.secret, tokenId: old.token.id, pinnedBaseId: Self.baseId, session: session)
        try await legacy.proveBase()   // the hello
        XCTAssertEqual(legacy.provedBaseId, Self.baseId)

        func refused(_ what: String, _ call: () async throws -> Void) async {
            do { try await call(); XCTFail("\(what) went through with a legacy pass") } catch let error as VaultError {
                XCTAssertEqual(error.code, "legacy_pass", what)
                XCTAssertEqual(error.message, "Pair this Mac again: its pass is from before FindGood stopped sending it.", what)
            } catch { XCTFail("\(what): \(error)") }
        }
        await refused("health") { _ = try await legacy.health() }
        await refused("libraries") { _ = try await legacy.libraries() }
        await refused("search") { _ = try await legacy.search(VaultSearchRequest(text: "wing")) }
        await refused("changes") { _ = try await legacy.changes(since: 0) }
        await refused("journal") { _ = try await legacy.sendJournal(VaultJournalBatch(deviceId: "dev_x", entries: [])) }
        let narrowClient = VaultClient(base: base, token: narrow.secret, tokenId: narrow.token.id, pinnedBaseId: Self.baseId, session: session)
        await refused("an export without the scope") { _ = try await narrowClient.export("fg1-0123456789abcdef01234567", VaultExportRequest(start: 0, end: 1)) }
        XCTAssertEqual(tokens.list().map(\.lastUsed), [nil, nil], "refused calls aren't uses")

        // Pairing again (on this Mac) gives a pass that works.
        let mac = try await pair(base, code: try macCode(tokens))
        XCTAssertEqual(tokens.token(id: mac.tokenId)?.isLegacy, false)
        let again = VaultClient(base: base, token: mac.token, tokenId: mac.tokenId, pinnedBaseId: mac.baseId, session: session)
        _ = try await again.libraries()
    }
}
