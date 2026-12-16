import Foundation
import Network
import Darwin

/// This Mac's Tailscale addresses: the only places a shared download route may listen.
public enum Tailnet {
    /// Tailscale's ranges: 100.64.0.0/10 and fd7a:115c:a1e0::/48.
    public static func contains(_ address: String) -> Bool {
        var v4 = in_addr(), v6 = in6_addr()
        if inet_pton(AF_INET, address, &v4) == 1 {
            let bytes = withUnsafeBytes(of: v4.s_addr) { Array($0) }
            return bytes[0] == 100 && (64...127).contains(bytes[1])
        }
        if inet_pton(AF_INET6, address, &v6) == 1 {
            let bytes = withUnsafeBytes(of: v6) { Array($0) }
            return Array(bytes.prefix(6)) == [0xfd, 0x7a, 0x11, 0x5c, 0xa1, 0xe0]
        }
        return false
    }

    /// The tailnet addresses on this Mac's interfaces right now, IPv4 first; empty when Tailscale is off.
    public static func addresses() -> [String] {
        var found: [String] = []
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return [] }
        defer { freeifaddrs(list) }
        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        while let entry = cursor?.pointee {
            defer { cursor = entry.ifa_next }
            guard let socket = entry.ifa_addr, (entry.ifa_flags & UInt32(IFF_UP)) != 0 else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            let family = Int32(socket.pointee.sa_family)
            guard family == AF_INET || family == AF_INET6,
                  getnameinfo(socket, socklen_t(socket.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 else { continue }
            let address = String(cString: host)
            if contains(address), !found.contains(address) { found.append(address) }
        }
        return found.sorted { !$0.contains(":") && $1.contains(":") }
    }

    /// Addresses a shared route must never reach: this Mac and its neighbours (loopback, private, link-local, the
    /// tailnet, multicast), so a route lends only its way out to the web.
    public static func isPrivate(_ address: String) -> Bool {
        var v4 = in_addr(), v6 = in6_addr()
        if inet_pton(AF_INET, address, &v4) == 1 { return privateV4(withUnsafeBytes(of: v4.s_addr) { Array($0) }) }
        guard inet_pton(AF_INET6, address, &v6) == 1 else { return true }
        let b = withUnsafeBytes(of: v6) { Array($0) }
        if b[0..<10].allSatisfy({ $0 == 0 }) && b[10] == 0xff && b[11] == 0xff { return privateV4(Array(b[12..<16])) }
        if b.allSatisfy({ $0 == 0 }) || (b[0..<15].allSatisfy({ $0 == 0 }) && b[15] == 1) { return true }
        return b[0] & 0xfe == 0xfc || (b[0] == 0xfe && b[1] & 0xc0 == 0x80) || b[0] == 0xff
    }

    private static func privateV4(_ b: [UInt8]) -> Bool {
        b[0] == 0 || b[0] == 10 || b[0] == 127 || (b[0] == 169 && b[1] == 254) || (b[0] == 172 && (16...31).contains(b[1]))
            || (b[0] == 192 && b[1] == 168) || (b[0] == 100 && (64...127).contains(b[1])) || b[0] >= 224
    }
}

/// A SOCKS5 proxy (RFC 1928, with RFC 1929 username and password, CONNECT only) that lets this Mac be a download route
/// for Simon's other Macs over Tailscale. It listens only on tailnet addresses, never everywhere; it reaches only the
/// public web; it holds a bounded number of connections, each with timeouts. It counts connections and errors and never
/// keeps where anyone went.
public final class RouteServer: @unchecked Sendable {
    public struct Credentials: Codable, Equatable, Sendable, CustomStringConvertible {
        public var username: String
        public var password: String
        public init(username: String, password: String) { self.username = username; self.password = password }
        /// A fresh pair: 16 and 32 random letters and digits.
        public static func random() -> Credentials {
            func make(_ count: Int) -> String {
                let letters = Array("abcdefghijkmnopqrstuvwxyzABCDEFGHJKLMNPQRSTUVWXYZ23456789")
                var generator = SystemRandomNumberGenerator()
                return String((0..<count).map { _ in letters[Int(generator.next(upperBound: UInt(letters.count)))] })
            }
            return Credentials(username: "cg-" + make(13), password: make(32))
        }
        public var description: String { "route credentials (hidden)" }
    }

    /// Counts only: never a destination.
    public struct Counts: Codable, Equatable, Sendable {
        public var accepted = 0
        public var open = 0
        public var refusedBusy = 0
        public var refusedSignIn = 0
        public var refusedDestination = 0
        public var failed = 0
        public init() {}
    }

    /// Where it may listen and what it may reach. Only the tests loosen either.
    struct Policy {
        var listen: (String) -> Bool = Tailnet.contains
        var reach: (String) -> Bool = { !Tailnet.isPrivate($0) }
    }

    public static let defaultPort: UInt16 = 1081

    public let addresses: [String]
    public let port: UInt16
    public var maxConnections = 64
    /// Greeting, sign-in and request must arrive within this.
    public var handshakeTimeout: TimeInterval = 10
    public var connectTimeout: TimeInterval = 15
    /// A connection with no bytes either way for this long is closed.
    public var idleTimeout: TimeInterval = 300

    private let policy: Policy
    private let queue = DispatchQueue(label: "org.cutgood.route-server")
    private let lock = NSLock()
    private var credentials: Credentials
    private var listeners: [NWListener] = []
    private var sessions: [ObjectIdentifier: Session] = [:]
    private var counts = Counts()
    private var problems: [String] = []

    public convenience init(addresses: [String], port: UInt16 = RouteServer.defaultPort, credentials: Credentials) throws {
        try self.init(addresses: addresses, port: port, credentials: credentials, policy: Policy())
    }

    init(addresses: [String], port: UInt16, credentials: Credentials, policy: Policy) throws {
        guard !addresses.isEmpty else { throw RouteFailure.unavailable("Tailscale isn't on, so there's no address to share this Mac on.") }
        for address in addresses where !policy.listen(address) {
            throw RouteFailure.unavailable("A shared route listens only on this Mac's Tailscale address, not \(address).")
        }
        guard !credentials.username.isEmpty, !credentials.password.isEmpty else { throw RouteFailure.unavailable("The route needs a username and password.") }
        self.addresses = addresses; self.port = port; self.credentials = credentials; self.policy = policy
    }

    /// Listens on every address; throws when one can't be bound (the port is taken, the address went away).
    public func start() async throws {
        for address in addresses {
            let parameters = NWParameters.tcp
            parameters.allowLocalEndpointReuse = true
            guard let nwPort = NWEndpoint.Port(rawValue: port) else { throw RouteFailure.unavailable("No port \(port).") }
            parameters.requiredLocalEndpoint = .hostPort(host: NWEndpoint.Host(address), port: nwPort)
            let listener = try NWListener(using: parameters)
            listener.newConnectionHandler = { [weak self] connection in self?.accept(connection) }
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                let once = Once()
                listener.stateUpdateHandler = { [weak self] state in
                    switch state {
                    case .ready: if once.take() { continuation.resume() }
                    case .failed(let error), .waiting(let error):
                        if once.take() { continuation.resume(throwing: RouteFailure.unavailable("Couldn't listen on \(address):\(self?.port ?? 0): \(error.localizedDescription)")) }
                        else { self?.note("The listener on \(address) stopped: \(error.localizedDescription)") }
                        listener.cancel()
                    default: break
                    }
                }
                listener.start(queue: queue)
            }
            lock.withLock { listeners.append(listener) }
        }
    }

    public func stop() {
        let (all, open) = lock.withLock { (listeners, Array(sessions.values)) }
        all.forEach { $0.cancel() }
        open.forEach { $0.close() }
        lock.withLock { listeners = []; sessions = [:] }
    }

    /// Whether every listener is still up (Tailscale going down takes them away).
    public var listening: Bool { lock.withLock { !listeners.isEmpty && listeners.allSatisfy { $0.state == .ready } } }

    public var snapshot: Counts { lock.withLock { counts } }

    /// Errors since the last call, without destinations, for the log.
    public func takeProblems() -> [String] { lock.withLock { defer { problems = [] }; return problems } }

    func note(_ problem: String) { lock.withLock { if problems.count < 50 { problems.append(problem) } } }

    func count(_ change: (inout Counts) -> Void) { lock.withLock { change(&counts) } }

    func check(_ username: String, _ password: String) -> Bool {
        let expected = lock.withLock { credentials }
        // Both compared every time, so a right username takes no longer than a wrong one.
        let user = Self.same(Data(username.utf8), Data(expected.username.utf8))
        let pass = Self.same(Data(password.utf8), Data(expected.password.utf8))
        return user && pass
    }

    /// Compares in time that doesn't depend on where they differ.
    static func same(_ a: Data, _ b: Data) -> Bool {
        var difference = UInt8(truncatingIfNeeded: a.count ^ b.count)
        for index in 0..<max(a.count, b.count) {
            difference |= (index < a.count ? a[a.startIndex + index] : 0) ^ (index < b.count ? b[b.startIndex + index] : 0)
        }
        return difference == 0
    }

    func mayReach(_ address: String) -> Bool { policy.reach(address) }

    private func accept(_ connection: NWConnection) {
        let session = Session(server: self, client: connection)
        let admitted: Bool = lock.withLock {
            guard sessions.count < maxConnections else { counts.refusedBusy += 1; return false }
            sessions[ObjectIdentifier(session)] = session
            counts.accepted += 1; counts.open = sessions.count
            return true
        }
        guard admitted else { connection.cancel(); return }
        session.start()
    }

    func finished(_ session: Session) {
        lock.withLock { sessions[ObjectIdentifier(session)] = nil; counts.open = sessions.count }
    }
}

/// One client: the SOCKS handshake, then bytes both ways until either side is done.
final class Session: @unchecked Sendable {
    private weak var server: RouteServer?
    private let client: NWConnection
    private var target: NWConnection?
    private let queue = DispatchQueue(label: "org.cutgood.route-session")
    private var buffer = Data()
    private var closed = false
    private var lastActivity = Date()
    private var halfClosed = 0
    private var idleTimer: DispatchSourceTimer?

    init(server: RouteServer, client: NWConnection) { self.server = server; self.client = client }

    func start() {
        client.stateUpdateHandler = { [weak self] state in
            if case .failed = state { self?.close() } else if case .cancelled = state { self?.close() }
        }
        client.start(queue: queue)
        let timeout = server?.handshakeTimeout ?? 10
        queue.asyncAfter(deadline: .now() + timeout) { [weak self] in
            guard let self, self.target == nil, !self.closed else { return }
            self.server?.count { $0.failed += 1 }
            self.close()
        }
        greeting()
    }

    func close() {
        queue.async { [self] in
            guard !closed else { return }
            closed = true
            idleTimer?.cancel()
            client.cancel(); target?.cancel()
            server?.finished(self)
        }
    }

    /// Reads exactly `count` bytes of the handshake.
    private func need(_ count: Int, then: @escaping (Data) -> Void) {
        if buffer.count >= count {
            let bytes = Data(buffer.prefix(count))
            buffer = Data(buffer.dropFirst(count))
            then(bytes); return
        }
        client.receive(minimumIncompleteLength: 1, maximumLength: 1024) { [weak self] data, _, complete, error in
            guard let self else { return }
            if let data { self.buffer.append(data) }
            if error != nil || (complete && self.buffer.count < count) || self.buffer.count > 4096 { self.close(); return }
            self.need(count, then: then)
        }
    }

    private func reply(_ bytes: [UInt8], thenClose: Bool = false, next: (() -> Void)? = nil) {
        client.send(content: Data(bytes), completion: .contentProcessed { [weak self] error in
            if error != nil || thenClose { self?.queue.asyncAfter(deadline: .now() + 0.05) { self?.close() } } else { next?() }
        })
    }

    private func greeting() {
        need(2) { head in
            guard head[0] == 5, head[1] > 0 else { self.close(); return }
            self.need(Int(head[1])) { methods in
                // Username and password only: a route never lets anyone in without the sign-in.
                guard methods.contains(2) else {
                    self.server?.count { $0.refusedSignIn += 1 }
                    self.reply([5, 0xff], thenClose: true); return
                }
                self.reply([5, 2]) { self.signIn() }
            }
        }
    }

    private func signIn() {
        need(2) { head in
            guard head[0] == 1 else { self.close(); return }
            self.need(Int(head[1]) + 1) { user in
                let username = String(decoding: user.dropLast(), as: UTF8.self)
                self.need(Int(user[user.count - 1])) { pass in
                    guard self.server?.check(username, String(decoding: pass, as: UTF8.self)) == true else {
                        self.server?.count { $0.refusedSignIn += 1 }
                        self.reply([1, 1], thenClose: true); return
                    }
                    self.reply([1, 0]) { self.request() }
                }
            }
        }
    }

    private func request() {
        need(4) { head in
            guard head[0] == 5 else { self.close(); return }
            let finish: (String) -> Void = { host in
                self.need(2) { port in self.connect(command: head[1], host: host, port: UInt16(port[0]) << 8 | UInt16(port[1])) }
            }
            switch head[3] {
            case 1: self.need(4) { finish($0.map(String.init).joined(separator: ".")) }
            case 4: self.need(16) { bytes in
                var address = in6_addr()
                withUnsafeMutableBytes(of: &address) { $0.copyBytes(from: bytes) }
                var text = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
                inet_ntop(AF_INET6, &address, &text, socklen_t(text.count))
                finish(String(cString: text))
            }
            case 3: self.need(1) { length in self.need(Int(length[0])) { finish(String(decoding: $0, as: UTF8.self)) } }
            default: self.reply([5, 8, 0, 1, 0, 0, 0, 0, 0, 0], thenClose: true)
            }
        }
    }

    private func connect(command: UInt8, host: String, port: UInt16) {
        guard command == 1 else { reply([5, 7, 0, 1, 0, 0, 0, 0, 0, 0], thenClose: true); return }
        guard let server, !host.isEmpty, port > 0, let nwPort = NWEndpoint.Port(rawValue: port) else {
            reply([5, 1, 0, 1, 0, 0, 0, 0, 0, 0], thenClose: true); return
        }
        // A literal address is checked before connecting; a name once it's resolved, below.
        if Self.isLiteral(host), !server.mayReach(host) { refuseDestination(); return }
        let target = NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: .tcp)
        self.target = target
        let settled = Once()
        target.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .ready:
                guard settled.take() else { return }
                if case let .hostPort(remote, _)? = target.currentPath?.remoteEndpoint, !server.mayReach(Self.text(remote)) {
                    self.refuseDestination(); return
                }
                self.reply([5, 0, 0, 1, 0, 0, 0, 0, 0, 0]) { self.relay() }
            case .failed(let error), .waiting(let error):
                guard settled.take() else { if case .failed = state { self.close() }; return }
                server.count { $0.failed += 1 }
                server.note("A connection out failed: \(Self.describe(error))")
                self.reply([5, Self.code(error), 0, 1, 0, 0, 0, 0, 0, 0], thenClose: true)
            case .cancelled: self.close()
            default: break
            }
        }
        target.start(queue: queue)
        queue.asyncAfter(deadline: .now() + server.connectTimeout) { [weak self] in
            guard let self, settled.take() else { return }
            server.count { $0.failed += 1 }
            server.note("A connection out timed out.")
            self.reply([5, 4, 0, 1, 0, 0, 0, 0, 0, 0], thenClose: true)
        }
    }

    private func refuseDestination() {
        server?.count { $0.refusedDestination += 1 }
        reply([5, 2, 0, 1, 0, 0, 0, 0, 0, 0], thenClose: true)
    }

    private func relay() {
        guard let target else { close(); return }
        lastActivity = Date()
        if !buffer.isEmpty { let early = buffer; buffer = Data(); target.send(content: early, completion: .contentProcessed { _ in }) }
        pump(from: client, to: target)
        pump(from: target, to: client)
        let timer = DispatchSource.makeTimerSource(queue: queue)
        let idle = server?.idleTimeout ?? 300
        timer.schedule(deadline: .now() + min(30, idle), repeating: min(30, idle))
        timer.setEventHandler { [weak self] in
            guard let self, Date().timeIntervalSince(self.lastActivity) >= idle else { return }
            self.close()
        }
        timer.resume()
        idleTimer = timer
    }

    private func pump(from source: NWConnection, to sink: NWConnection) {
        source.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, complete, error in
            guard let self, !self.closed else { return }
            self.lastActivity = Date()
            let carryOn: () -> Void = {
                if complete || error != nil {
                    sink.send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .idempotent)
                    self.halfClosed += 1
                    if self.halfClosed >= 2 || error != nil { self.close() }
                } else { self.pump(from: source, to: sink) }
            }
            if let data, !data.isEmpty {
                sink.send(content: data, completion: .contentProcessed { sent in if sent != nil { self.close() } else { carryOn() } })
            } else { carryOn() }
        }
    }

    static func isLiteral(_ host: String) -> Bool {
        var v4 = in_addr(), v6 = in6_addr()
        return inet_pton(AF_INET, host, &v4) == 1 || inet_pton(AF_INET6, host, &v6) == 1
    }

    static func text(_ host: NWEndpoint.Host) -> String {
        switch host {
        case .ipv4(let address): return address.debugDescription
        case .ipv6(let address): return address.debugDescription.components(separatedBy: "%").first ?? ""
        case .name(let name, _): return name
        @unknown default: return ""
        }
    }

    /// SOCKS reply codes: 5 refused, 4 unreachable, 1 anything else.
    static func code(_ error: NWError) -> UInt8 {
        if case let .posix(code) = error {
            switch code {
            case .ECONNREFUSED: return 5
            case .EHOSTUNREACH, .ENETUNREACH, .ETIMEDOUT: return 4
            default: return 1
            }
        }
        if case .dns = error { return 4 }
        return 1
    }

    /// The error without any address in it.
    static func describe(_ error: NWError) -> String {
        switch error {
        case .posix(let code): return "\(code)"
        case .dns(let code): return "name lookup \(code)"
        case .tls(let status): return "TLS \(status)"
        default: return "network error"
        }
    }
}

final class Once: @unchecked Sendable {
    private let lock = NSLock()
    private var taken = false
    func take() -> Bool { lock.withLock { if taken { return false }; taken = true; return true } }
}
