import XCTest
import Network
@testable import CutGoodDownloads

/// The SOCKS5 route a Mac shares over Tailscale: it listens only on tailnet addresses, asks for the sign-in, does
/// CONNECT and nothing else, and never reaches this Mac's own network. The tests listen on loopback through the
/// internal test policy; the public initialiser never allows it.
final class RouteServerTests: XCTestCase {
    static let sign = RouteServer.Credentials(username: "cg-tester", password: "right-password-123")

    // MARK: Where it may listen

    func testTailnetRangesAreTailscalesOnly() {
        for inside in ["100.100.64.13", "100.64.0.1", "100.127.255.254", "fd7a:115c:a1e0::f739:400e", "fd7a:115c:a1e0:ab12::1"] {
            XCTAssertTrue(Tailnet.contains(inside), inside)
        }
        for outside in ["0.0.0.0", "::", "127.0.0.1", "::1", "192.168.1.20", "10.0.0.5", "100.63.255.255", "100.128.0.1",
                        "fd7a:115c:a1e1::1", "fe80::1", "8.8.8.8", "warehouse", ""] {
            XCTAssertFalse(Tailnet.contains(outside), outside)
        }
        XCTAssertTrue(Tailnet.addresses().allSatisfy(Tailnet.contains), "Only tailnet addresses are ever offered to listen on")
    }

    func testRefusesToListenAnywhereButTailscale() {
        for address in ["0.0.0.0", "::", "127.0.0.1", "192.168.1.20", "203.0.113.9"] {
            XCTAssertThrowsError(try RouteServer(addresses: [address], credentials: Self.sign), address)
            XCTAssertThrowsError(try RouteServer(addresses: ["100.100.64.13", address], credentials: Self.sign), "one bad address refuses them all: \(address)")
        }
        XCTAssertThrowsError(try RouteServer(addresses: [], credentials: Self.sign), "Tailscale off: nothing to listen on")
        XCTAssertThrowsError(try RouteServer(addresses: ["100.100.64.13"], credentials: .init(username: "", password: "")))
        XCTAssertNoThrow(try RouteServer(addresses: ["100.100.64.13", "fd7a:115c:a1e0::f739:400e"], credentials: Self.sign))
    }

    func testListensOnlyOnTheAddressItWasGiven() async throws {
        let server = try await start()
        defer { server.stop() }
        let other = NWConnection(host: "::1", port: NWEndpoint.Port(rawValue: server.port)!, using: .tcp)
        let reached = await Self.connects(other)
        XCTAssertFalse(reached, "Bound to 127.0.0.1 only, so the same port on ::1 isn't listening")
    }

    // MARK: What it may reach

    func testPrivateAddressesAreNeverReached() {
        for address in ["127.0.0.1", "10.1.2.3", "172.16.0.1", "172.31.9.9", "192.168.0.10", "169.254.1.1", "100.100.64.13", "0.0.0.0",
                        "224.0.0.1", "::1", "::", "fe80::1", "fd7a:115c:a1e0::1", "fc00::1", "::ffff:192.168.1.1", "ff02::1", "not an address"] {
            XCTAssertTrue(Tailnet.isPrivate(address), address)
        }
        for address in ["8.8.8.8", "142.250.70.14", "172.32.0.1", "100.128.0.1", "2606:4700:4700::1111", "::ffff:8.8.8.8"] {
            XCTAssertFalse(Tailnet.isPrivate(address), address)
        }
    }

    func testRefusesToConnectToThisMacsOwnNetwork() async throws {
        let echo = try await EchoServer.start()
        defer { echo.stop() }
        let server = try await start(reachAnything: false)
        defer { server.stop() }
        let client = try await Self.client(server)
        try await signIn(client)
        try await client.send(Self.connect(ipv4: [127, 0, 0, 1], port: echo.port))
        let reply = try await client.read(10)
        XCTAssertEqual(reply[1], 2, "not allowed by the rules")
        XCTAssertEqual(server.snapshot.refusedDestination, 1)
        client.cancel()
    }

    // MARK: The conversation

    func testConnectRelaysBytesBothWays() async throws {
        let echo = try await EchoServer.start()
        defer { echo.stop() }
        let server = try await start()
        defer { server.stop() }

        let client = try await Self.client(server)
        try await signIn(client)
        try await client.send(Self.connect(ipv4: [127, 0, 0, 1], port: echo.port))
        let reply = try await client.read(10)
        XCTAssertEqual(Array(reply.prefix(2)), [5, 0], "CONNECT succeeded")
        try await client.send(Data("hello through the route".utf8))
        let echoed = try await client.read(23)
        XCTAssertEqual(String(decoding: echoed, as: UTF8.self), "hello through the route")
        client.cancel()

        // By name too (socks5h: the route resolves it).
        let named = try await Self.client(server)
        try await signIn(named)
        var request = Data([5, 1, 0, 3, UInt8("localhost".utf8.count)]) + Data("localhost".utf8)
        request += Data([UInt8(echo.port >> 8), UInt8(echo.port & 0xff)])
        try await named.send(request)
        let got1 = try await named.read(10)
        XCTAssertEqual(got1[1], 0)
        try await named.send(Data("by name".utf8))
        let got2 = try await named.read(7)
        XCTAssertEqual(String(decoding: got2, as: UTF8.self), "by name")
        named.cancel()

        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(server.snapshot.accepted, 2)
        XCTAssertEqual(server.snapshot.open, 0, "both closed when the clients went")
    }

    func testWrongPasswordIsRefused() async throws {
        let server = try await start()
        defer { server.stop() }
        for (user, pass) in [("cg-tester", "wrong-password"), ("someone", Self.sign.password), ("cg-tester", "right-password-12")] {
            let client = try await Self.client(server)
            try await client.send(Data([5, 1, 2]))
            let got3 = try await client.read(2)
            XCTAssertEqual(got3, Data([5, 2]))
            try await client.send(Self.signIn(user, pass))
            let got4 = try await client.read(2)
            XCTAssertEqual(got4, Data([1, 1]), "refused: \(user)")
            client.cancel()
        }
        XCTAssertEqual(server.snapshot.refusedSignIn, 3)
    }

    func testNoSignInIsNeverOffered() async throws {
        let server = try await start()
        defer { server.stop() }
        let client = try await Self.client(server)
        try await client.send(Data([5, 1, 0]))
        let got5 = try await client.read(2)
        XCTAssertEqual(got5, Data([5, 0xff]), "no acceptable method without username and password")
        client.cancel()
    }

    func testOnlyConnectIsAllowed() async throws {
        let server = try await start()
        defer { server.stop() }
        for command: UInt8 in [2, 3] {
            let client = try await Self.client(server)
            try await signIn(client)
            try await client.send(Data([5, command, 0, 1, 1, 2, 3, 4, 0, 80]))
            let got6 = try await client.read(10)
            XCTAssertEqual(got6[1], 7, "BIND and UDP ASSOCIATE: command not supported")
            client.cancel()
        }
    }

    func testBusyServerTurnsNewConnectionsAway() async throws {
        let server = try await start(configure: { $0.maxConnections = 1 })
        defer { server.stop() }
        let first = try await Self.client(server)
        try await first.send(Data([5, 1, 2]))
        _ = try await first.read(2)
        let second = try await Self.client(server)
        try? await second.send(Data([5, 1, 2]))
        let closed = (try? await second.read(2)) == nil
        XCTAssertTrue(closed, "the second connection is closed at once")
        XCTAssertEqual(server.snapshot.refusedBusy, 1)
        first.cancel(); second.cancel()
    }

    func testHandshakeTimesOut() async throws {
        let server = try await start(configure: { $0.handshakeTimeout = 0.5 })
        defer { server.stop() }
        let client = try await Self.client(server)
        try await client.send(Data([5]))
        let closed = (try? await client.read(1)) == nil
        XCTAssertTrue(closed, "a client that never finishes the greeting is dropped")
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(server.snapshot.open, 0)
    }

    func testCredentialsNeverPrintAndCompareEvenly() {
        let made = RouteServer.Credentials.random()
        XCTAssertEqual(made.password.count, 32)
        XCTAssertNotEqual(made, RouteServer.Credentials.random())
        XCTAssertFalse("\(made)".contains(made.password))
        XCTAssertTrue(RouteServer.same(Data("abc".utf8), Data("abc".utf8)))
        XCTAssertFalse(RouteServer.same(Data("abc".utf8), Data("abd".utf8)))
        XCTAssertFalse(RouteServer.same(Data("abc".utf8), Data("abcd".utf8)))
        XCTAssertFalse(RouteServer.same(Data(), Data("a".utf8)))
    }

    // MARK: Helpers

    func start(reachAnything: Bool = true, configure: (RouteServer) -> Void = { _ in }) async throws -> RouteServer {
        for _ in 0..<5 {
            let port = UInt16.random(in: 42000...52000)
            var policy = RouteServer.Policy(listen: { $0 == "127.0.0.1" })
            if reachAnything { policy.reach = { _ in true } }
            let server = try RouteServer(addresses: ["127.0.0.1"], port: port, credentials: Self.sign, policy: policy)
            configure(server)
            do { try await server.start(); return server } catch { server.stop() }
        }
        throw RouteFailure.unavailable("No free port for the test server.")
    }

    func signIn(_ client: Client) async throws {
        try await client.send(Data([5, 2, 0, 2]))
        let got7 = try await client.read(2)
        XCTAssertEqual(got7, Data([5, 2]))
        try await client.send(Self.signIn(Self.sign.username, Self.sign.password))
        let got8 = try await client.read(2)
        XCTAssertEqual(got8, Data([1, 0]))
    }

    static func signIn(_ user: String, _ pass: String) -> Data {
        Data([1, UInt8(user.utf8.count)]) + Data(user.utf8) + Data([UInt8(pass.utf8.count)]) + Data(pass.utf8)
    }

    static func connect(ipv4: [UInt8], port: UInt16) -> Data {
        Data([5, 1, 0, 1] + ipv4 + [UInt8(port >> 8), UInt8(port & 0xff)])
    }

    static func client(_ server: RouteServer) async throws -> Client {
        let connection = NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: server.port)!, using: .tcp)
        guard await connects(connection) else { throw RouteFailure.unavailable("Couldn't reach the test server.") }
        return Client(connection)
    }

    static func connects(_ connection: NWConnection) async -> Bool {
        await withCheckedContinuation { continuation in
            let once = Once()
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready: if once.take() { continuation.resume(returning: true) }
                case .failed, .waiting, .cancelled: if once.take() { continuation.resume(returning: false) }; connection.cancel()
                default: break
                }
            }
            connection.start(queue: .global())
            DispatchQueue.global().asyncAfter(deadline: .now() + 3) { if once.take() { connection.cancel(); continuation.resume(returning: false) } }
        }
    }

    /// A test client that reads exact byte counts.
    final class Client: @unchecked Sendable {
        let connection: NWConnection
        private var buffer = Data()
        init(_ connection: NWConnection) { self.connection = connection }
        func send(_ data: Data) async throws {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                connection.send(content: data, completion: .contentProcessed { error in
                    if let error { continuation.resume(throwing: error) } else { continuation.resume() }
                })
            }
        }
        func read(_ count: Int) async throws -> Data {
            while buffer.count < count {
                let chunk: Data? = try await withCheckedThrowingContinuation { continuation in
                    connection.receive(minimumIncompleteLength: 1, maximumLength: 4096) { data, _, complete, error in
                        if let error { continuation.resume(throwing: error) }
                        else if let data, !data.isEmpty { continuation.resume(returning: data) }
                        else if complete { continuation.resume(returning: nil) }
                        else { continuation.resume(returning: Data()) }
                    }
                }
                guard let chunk else { throw RouteFailure.unavailable("closed") }
                buffer.append(chunk)
            }
            let bytes = Data(buffer.prefix(count))
            buffer = Data(buffer.dropFirst(count))
            return bytes
        }
        func cancel() { connection.cancel() }
    }

    /// Sends back whatever it's sent, on loopback.
    final class EchoServer: @unchecked Sendable {
        let listener: NWListener
        let port: UInt16
        private init(_ listener: NWListener, port: UInt16) { self.listener = listener; self.port = port }
        static func start() async throws -> EchoServer {
            let parameters = NWParameters.tcp
            parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
            let listener = try NWListener(using: parameters)
            listener.newConnectionHandler = { connection in
                connection.start(queue: .global())
                func echo() {
                    connection.receive(minimumIncompleteLength: 1, maximumLength: 4096) { data, _, complete, error in
                        if let data, !data.isEmpty { connection.send(content: data, completion: .contentProcessed { _ in echo() }) }
                        else if complete || error != nil { connection.cancel() } else { echo() }
                    }
                }
                echo()
            }
            let port: UInt16 = try await withCheckedThrowingContinuation { continuation in
                let once = Once()
                listener.stateUpdateHandler = { state in
                    if case .ready = state, once.take() { continuation.resume(returning: listener.port?.rawValue ?? 0) }
                    if case .failed(let error) = state, once.take() { continuation.resume(throwing: error) }
                }
                listener.start(queue: .global())
            }
            return EchoServer(listener, port: port)
        }
        func stop() { listener.cancel() }
    }
}
