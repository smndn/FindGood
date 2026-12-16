import Foundation
import Network

/// One route: a method and a pattern (`/v1/clips/{id}/sheet/{page}`), what a token needs to call it, how big a body it
/// takes, and whether that body is streamed to a scratch file instead of held in memory.
public struct HTTPRoute: @unchecked Sendable {
    public var method: String
    public var pattern: [String]
    /// Nil: no token needed (health's short answer, pairing).
    public var scope: VaultScope?
    /// A token is checked when one is sent, but none is needed (health says more to a token with `read`).
    public var tokenOptional: Bool
    public var bodyLimit: Int64
    public var streamsBody: Bool
    /// The header (lowercased) that says the body's SHA-256 for a signed request: `x-content-sha256`, or a trip chunk's
    /// `x-chunk-sha256` (which the chunk's handler checks against the bytes too).
    public var bodyHashHeader: String
    /// Asked once the head is in and the token checked, before a byte of the body is read: a refusal here (an intake
    /// the library's drive has no room for) is answered without taking the body.
    public var beforeBody: (@Sendable (HTTPRequest) -> VaultError?)?
    public var handler: @Sendable (HTTPRequest) async throws -> HTTPResponse

    public init(_ method: String, _ pattern: String, scope: VaultScope?, tokenOptional: Bool = false, bodyLimit: Int64 = 1 << 20,
                streamsBody: Bool = false, bodyHashHeader: String = "x-content-sha256", beforeBody: (@Sendable (HTTPRequest) -> VaultError?)? = nil,
                handler: @escaping @Sendable (HTTPRequest) async throws -> HTTPResponse) {
        self.method = method
        self.pattern = pattern.split(separator: "/").map(String.init)
        self.scope = scope; self.tokenOptional = tokenOptional; self.bodyLimit = bodyLimit; self.streamsBody = streamsBody
        self.bodyHashHeader = bodyHashHeader.lowercased(); self.beforeBody = beforeBody; self.handler = handler
    }

    /// The `{name}` parts when `path` fits the pattern.
    func match(_ parts: [String]) -> [String: String]? {
        guard parts.count == pattern.count else { return nil }
        var params: [String: String] = [:]
        for (want, have) in zip(pattern, parts) {
            if want.hasPrefix("{"), want.hasSuffix("}") {
                guard !have.isEmpty else { return nil }
                params[String(want.dropFirst().dropLast())] = have
            } else if want != have { return nil }
        }
        return params
    }
}

/// The routes, looked up by method and path.
public struct HTTPRouter: Sendable {
    public private(set) var routes: [HTTPRoute] = []
    public init() {}
    public mutating func add(_ route: HTTPRoute) { routes.append(route) }

    public enum Lookup { case found(HTTPRoute, [String: String]), wrongMethod, missing }

    public func lookup(method: String, path: String) -> Lookup {
        let parts = path.split(separator: "/").map(String.init)
        var other = false
        for route in routes {
            guard let params = route.match(parts) else { continue }
            if route.method == method || (method == "HEAD" && route.method == "GET") { return .found(route, params) }
            other = true
        }
        return other ? .wrongMethod : .missing
    }
}

/// A small HTTP/1.1 server on Network.framework: keep-alive, bodies up to each route's limit (big ones streamed to a
/// scratch file with their SHA-256 worked out on the way), file answers sent a megabyte at a time, `Expect: 100-continue`.
/// A request is checked by `gate` (the token) as soon as its head arrives, so a refused upload is never read; so is a
/// body the spool folder's drive has no room for (`Options.space`), and the route's own `beforeBody`.
public final class HTTPServer: @unchecked Sendable {
    public struct Options: Sendable {
        /// Nil: every interface. `127.0.0.1` keeps it on this Mac.
        public var host: String?
        /// 0: any free port (tests).
        public var port: UInt16
        /// Whether a connection from this address is let in (`HTTPServer.isNearby` for LAN-only).
        public var accepts: @Sendable (String) -> Bool
        public var spoolFolder: URL
        public var maxHead = 64 << 10
        public var maxConnections = 64
        public var idleSeconds: Double = 60
        /// How full the spool folder's drive is: a body that wouldn't fit there with the reserve kept free is refused
        /// (507) before it is read.
        public var space: DiskSpace = .system
        public init(host: String?, port: UInt16, spoolFolder: URL, accepts: @escaping @Sendable (String) -> Bool = { _ in true }) {
            self.host = host; self.port = port; self.spoolFolder = spoolFolder; self.accepts = accepts
        }
    }

    public typealias Gate = @Sendable (inout HTTPRequest, HTTPRoute) -> VaultError?

    let router: HTTPRouter
    let options: Options
    let gate: Gate
    private let queue = DispatchQueue(label: "findgood.vault.http")
    private var listener: NWListener?
    private var connections: [ObjectIdentifier: HTTPConnection] = [:]
    private let lock = NSLock()

    public init(router: HTTPRouter, options: Options, gate: @escaping Gate) {
        self.router = router; self.options = options; self.gate = gate
    }

    /// Starts listening; returns the port (the one chosen, when `port` was 0).
    public func start() async throws -> UInt16 {
        try FileManager.default.createDirectory(at: options.spoolFolder, withIntermediateDirectories: true)
        let parameters = NWParameters.tcp
        parameters.allowLocalEndpointReuse = true
        let port = options.port == 0 ? NWEndpoint.Port.any : (NWEndpoint.Port(rawValue: options.port) ?? .any)
        let listener: NWListener
        if let host = options.host {
            parameters.requiredLocalEndpoint = .hostPort(host: NWEndpoint.Host(host), port: port)
            listener = try NWListener(using: parameters)
        } else {
            listener = try NWListener(using: parameters, on: port)
        }
        self.listener = listener
        listener.newConnectionHandler = { [weak self] connection in self?.accept(connection) }
        return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<UInt16, Error>) in
            let once = Once()
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    if once.first() { continuation.resume(returning: listener.port?.rawValue ?? 0) }
                case .failed(let error):
                    if once.first() { continuation.resume(throwing: VaultError.unavailable("The base couldn't listen on port \(self.options.port): \(error.localizedDescription)")) }
                case .cancelled:
                    if once.first() { continuation.resume(throwing: VaultError.unavailable("The base stopped before it started.")) }
                default: break
                }
            }
            listener.start(queue: queue)
        }
    }

    /// Stops listening and closes every connection.
    public func stop() {
        listener?.cancel()
        listener = nil
        let open = lock.withLock { () -> [HTTPConnection] in
            let all = Array(connections.values)
            connections = [:]
            return all
        }
        for connection in open { connection.close() }
    }

    private func accept(_ connection: NWConnection) {
        let remote = Self.host(of: connection.endpoint)
        let full = lock.withLock { connections.count >= options.maxConnections }
        guard !full, options.accepts(remote ?? "") else { connection.cancel(); return }
        let http = HTTPConnection(connection: connection, server: self, remote: remote)
        lock.withLock { connections[ObjectIdentifier(http)] = http }
        http.start()
    }

    func closed(_ connection: HTTPConnection) {
        _ = lock.withLock { connections.removeValue(forKey: ObjectIdentifier(connection)) }
    }

    static func host(of endpoint: NWEndpoint) -> String? {
        guard case .hostPort(let host, _) = endpoint else { return nil }
        switch host {
        case .ipv4(let address): return address.rawValue.map(String.init).joined(separator: ".")
        case .ipv6(let address):
            // An IPv4 address carried in IPv6 (::ffff:a.b.c.d) reads as itself.
            let bytes = Array(address.rawValue)
            if bytes.count == 16, bytes[0..<10].allSatisfy({ $0 == 0 }), bytes[10] == 0xff, bytes[11] == 0xff {
                return bytes[12...].map(String.init).joined(separator: ".")
            }
            return "\(address)".split(separator: "%").first.map(String.init)
        case .name(let name, _): return name
        @unknown default: return nil
        }
    }

    /// This Mac, the local network or Tailscale, judged by the address's bytes (never its text, where `fc::1` reads like
    /// `fc00::`): IPv4 loopback 127/8, private 10/8, 172.16/12 and 192.168/16, link-local 169.254/16 and Tailscale's
    /// 100.64/10; IPv6 loopback `::1`, link-local fe80::/10 and unique-local fc00::/7 (Tailscale's fd7a:115c:a1e0::/48 is
    /// in it); an IPv4 address carried in IPv6 (`::ffff:a.b.c.d`) as itself. A zone (`%en0`) is ignored. Everything else
    /// (the internet, and anything that isn't an address) is refused.
    public static func isNearby(_ address: String) -> Bool {
        let text = address.split(separator: "%", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? ""
        var v4 = in_addr()
        if inet_pton(AF_INET, text, &v4) == 1 {
            return isNearbyIPv4(withUnsafeBytes(of: v4.s_addr) { Array($0) })
        }
        var v6 = in6_addr()
        guard inet_pton(AF_INET6, text, &v6) == 1 else { return false }
        let b = withUnsafeBytes(of: v6) { Array($0) }
        guard b.count == 16 else { return false }
        if b[0..<10].allSatisfy({ $0 == 0 }), b[10] == 0xff, b[11] == 0xff { return isNearbyIPv4(Array(b[12..<16])) }
        if b[0..<15].allSatisfy({ $0 == 0 }), b[15] == 1 { return true }   // ::1
        if b[0] == 0xfe, b[1] & 0xc0 == 0x80 { return true }                // fe80::/10
        return b[0] & 0xfe == 0xfc                                          // fc00::/7
    }

    /// The four bytes of an IPv4 address, in order.
    static func isNearbyIPv4(_ b: [UInt8]) -> Bool {
        guard b.count == 4 else { return false }
        switch (b[0], b[1]) {
        case (127, _), (10, _), (192, 168), (169, 254): return true
        case (172, 16...31): return true
        case (100, 64...127): return true
        default: return false
        }
    }
}

/// Resumes a continuation once.
final class Once: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false
    func first() -> Bool { lock.withLock { defer { done = true }; return !done } }
}

/// One client's connection: requests one after another (keep-alive), each read, answered, and the next taken.
final class HTTPConnection: @unchecked Sendable {
    private struct Pending {
        var request: HTTPRequest
        var route: HTTPRoute
        var remaining: Int64
        var file: FileHandle?
        var hasher: ContentHash.Running?
        var keepAlive: Bool
    }

    /// `draining`: a refused request's body, read and thrown away (up to `drainLimit`) so the client sees the answer.
    private enum State { case head, body(Pending), draining(Int64), busy, closed }
    static let drainLimit: Int64 = 16 << 20

    private let connection: NWConnection
    private weak var server: HTTPServer?
    private let options: HTTPServer.Options
    private let queue = DispatchQueue(label: "findgood.vault.http.connection")
    private let remote: String?
    private var buffer = Data()
    private var state = State.head
    private var receiving = false
    private var peerDone = false
    private var idle: DispatchWorkItem?

    init(connection: NWConnection, server: HTTPServer, remote: String?) {
        self.connection = connection; self.server = server; self.options = server.options; self.remote = remote
    }

    func start() {
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed, .cancelled: self?.queue.async { self?.closeNow() }
            default: break
            }
        }
        connection.start(queue: queue)
        queue.async { self.armIdle(); self.pump() }
    }

    func close() { queue.async { self.closeNow() } }

    /// The address of this Mac the connection arrived on (its path's local end), read once it's known: a request's head
    /// only arrives once the connection is ready. Nil when the connection doesn't say.
    private var local: String??
    private func localAddress() -> String? {
        if let local { return local }
        guard let endpoint = connection.currentPath?.localEndpoint else { return nil }
        let found = HTTPServer.host(of: endpoint)
        local = .some(found)
        return found
    }

    // MARK: Reading

    private func pump() {
        process()
        switch state {
        case .head, .body, .draining:
            if peerDone {
                closeNow()
            } else if !receiving {
                receiving = true
                connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 18) { [weak self] data, _, isComplete, error in
                    guard let self else { return }
                    self.receiving = false
                    if let data, !data.isEmpty { self.buffer.append(data); self.armIdle() }
                    if isComplete || error != nil { self.peerDone = true }
                    self.pump()
                }
            }
        case .busy, .closed:
            break
        }
    }

    private func take(_ count: Int) -> Data {
        let head = Data(buffer.prefix(count))
        buffer = Data(buffer.dropFirst(count))
        return head
    }

    private func process() {
        while true {
            switch state {
            case .closed, .busy:
                return
            case .draining(let left):
                let count = Int(min(Int64(buffer.count), left))
                if count > 0 { _ = take(count) }
                if left - Int64(count) <= 0 { closeNow(); return }
                state = .draining(left - Int64(count))
                return
            case .head:
                guard let end = buffer.range(of: Data("\r\n\r\n".utf8)) else {
                    if buffer.count > options.maxHead { refuse(HTTPResponse.error(VaultError(status: 431, code: "too_large", message: "The request's headers are too big."))) }
                    return
                }
                let headBytes = end.lowerBound - buffer.startIndex
                let head = take(headBytes + 4)
                guard let text = String(data: head, encoding: .utf8) ?? String(data: head, encoding: .isoLatin1) else {
                    refuse(.error(VaultError.badRequest("The request couldn't be read."))); return
                }
                begin(head: text)
            case .body(var pending):
                let count = Int(min(Int64(buffer.count), pending.remaining))
                if count > 0 {
                    let chunk = take(count)
                    pending.remaining -= Int64(count)
                    if let file = pending.file {
                        do { try file.write(contentsOf: chunk) } catch {
                            state = .body(pending)
                            refuse(.error(VaultError.unavailable("The base couldn't save what was sent: \(error.localizedDescription)"))); return
                        }
                        pending.hasher?.update(chunk)
                    } else {
                        pending.request.body.append(chunk)
                    }
                }
                if pending.remaining > 0 { state = .body(pending); return }
                if let file = pending.file {
                    try? file.close()
                    pending.request.bodySHA256 = pending.hasher?.hex
                }
                dispatch(pending.request, route: pending.route, keepAlive: pending.keepAlive)
            }
        }
    }

    private func begin(head text: String) {
        var lines = text.components(separatedBy: "\r\n").filter { !$0.isEmpty }
        guard !lines.isEmpty else { refuse(.error(VaultError.badRequest("The request was empty."))); return }
        let requestLine = lines.removeFirst().split(separator: " ", omittingEmptySubsequences: true).map(String.init)
        guard requestLine.count == 3, requestLine[2].hasPrefix("HTTP/1.") else { refuse(.error(VaultError.badRequest("That isn't an HTTP/1.1 request."))); return }
        var headers: [String: String] = [:]
        for line in lines {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let name = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            headers[name] = headers[name].map { $0 + ", " + value } ?? value
        }
        let method = requestLine[0].uppercased()
        let connectionHeader = headers["connection"]?.lowercased() ?? ""
        var keepAlive = requestLine[2] == "HTTP/1.1" ? !connectionHeader.contains("close") : connectionHeader.contains("keep-alive")
        let (path, query) = HTTPRequest.split(target: requestLine[1])
        var request = HTTPRequest(method: method, path: path, query: query, headers: headers, remote: remote)
        request.local = localAddress()
        request.target = requestLine[1]

        if headers["transfer-encoding"].map({ !$0.lowercased().contains("identity") }) == true {
            refuse(.error(VaultError(status: 411, code: "length_required", message: "Send the body with a Content-Length."))); return
        }
        let lengthText = headers["content-length"]
        guard let length = lengthText == nil ? 0 : Int64(lengthText!.trimmingCharacters(in: .whitespaces)), length >= 0 else {
            refuse(.error(VaultError.badRequest("Content-Length isn't a number."))); return
        }
        guard let server else { closeNow(); return }
        let route: HTTPRoute
        switch server.router.lookup(method: method, path: path) {
        case .missing:
            answerOrRefuse(.error(VaultError.notFound("There's nothing at \(method) \(path).")), bodyLength: length, keepAlive: keepAlive); return
        case .wrongMethod:
            answerOrRefuse(.error(VaultError(status: 405, code: "method_not_allowed", message: "\(path) doesn't take \(method).")), bodyLength: length, keepAlive: keepAlive); return
        case .found(let found, let params):
            route = found
            request.params = params
        }
        // The gate knows how long the body will be (a signed request without one signs the empty body).
        request.bodyBytes = length
        // From here a request whose signature checked has `answerKey`: every answer to it is signed, refusals too.
        if let refusal = server.gate(&request, route) {
            answerOrRefuse(Self.signed(.error(refusal), for: request), bodyLength: length, keepAlive: keepAlive); return
        }
        guard length <= route.bodyLimit else {
            refuse(Self.signed(.error(VaultError.tooLarge("That's \(length) bytes; \(path) takes at most \(route.bodyLimit).")), for: request), drain: length); return
        }
        // Room for it: a streamed body on the spool folder's drive, then whatever the route needs (its own drive).
        if route.streamsBody, length > 0, let full = options.space.refusal(length, at: options.spoolFolder) {
            refuse(Self.signed(.error(full), for: request), drain: length); return
        }
        if let problem = route.beforeBody?(request) {
            answerOrRefuse(Self.signed(.error(problem), for: request), bodyLength: length, keepAlive: keepAlive); return
        }
        if length > 0, headers["expect"]?.lowercased() == "100-continue" {
            connection.send(content: Data("HTTP/1.1 100 Continue\r\n\r\n".utf8), completion: .contentProcessed { _ in })
        }
        if length == 0 { dispatch(request, route: route, keepAlive: keepAlive); return }
        var pending = Pending(request: request, route: route, remaining: length, file: nil, hasher: nil, keepAlive: keepAlive)
        if route.streamsBody {
            let url = options.spoolFolder.appendingPathComponent("body-\(UUID().uuidString)")
            guard FileManager.default.createFile(atPath: url.path, contents: nil), let file = try? FileHandle(forWritingTo: url) else {
                keepAlive = false
                refuse(.error(VaultError.unavailable("The base has nowhere to put that upload."))); return
            }
            pending.file = file
            pending.hasher = ContentHash.Running()
            pending.request.bodyFile = url
        } else {
            pending.request.body.reserveCapacity(Int(length))
        }
        state = .body(pending)
    }

    /// An answer before the body was read: the connection stays open only when there was no body to skip.
    private func answerOrRefuse(_ response: HTTPResponse, bodyLength: Int64, keepAlive: Bool) {
        if bodyLength > 0 || !keepAlive { refuse(response, drain: bodyLength) } else { state = .busy; send(response, method: "GET", keepAlive: true, spooled: nil) }
    }

    /// Answers and closes, after reading and throwing away up to `drain` bytes of the body still coming (when that's no
    /// more than `drainLimit`), so the client isn't cut off mid-send before it reads the answer.
    private func refuse(_ response: HTTPResponse, drain: Int64 = 0) {
        var spooled: URL?
        var left = drain
        if case .body(let pending) = state { try? pending.file?.close(); spooled = pending.request.bodyFile; left = pending.remaining }
        state = .busy
        send(response, method: "GET", keepAlive: false, spooled: spooled, drain: left <= Self.drainLimit ? left : 0)
    }

    private func dispatch(_ request: HTTPRequest, route: HTTPRoute, keepAlive: Bool) {
        state = .busy
        idle?.cancel()
        let handler = route.handler
        Task {
            var response: HTTPResponse
            if let problem = Self.bodyProblem(request) {
                response = .error(problem)
            } else {
                do { response = try await handler(request) } catch { response = .error(error) }
            }
            response = Self.signed(response, for: request)
            self.queue.async { self.send(response, method: request.method, keepAlive: keepAlive && !self.peerDone, spooled: request.bodyFile) }
        }
    }

    /// `response` signed for `request` when its signature checked (`HTTPRequest.answerKey`); as it is otherwise.
    static func signed(_ response: HTTPResponse, for request: HTTPRequest) -> HTTPResponse {
        request.answerKey?.sign(response) ?? response
    }

    /// A signed request's body that isn't the one its head declared (and its signature covers): 422, and the handler never
    /// sees it. A streamed body's SHA-256 was worked out as it arrived; one in memory is hashed here.
    static func bodyProblem(_ request: HTTPRequest) -> VaultError? {
        guard let wanted = request.expectedBodySHA256?.lowercased() else { return nil }
        let arrived = request.bodyFile != nil ? (request.bodySHA256 ?? "") : VaultHash.data(request.body)
        guard !VaultTokens.same(arrived, wanted) else { return nil }
        return .unprocessable("What arrived isn't what was signed (its SHA-256 doesn't match): send it again.")
    }

    // MARK: Writing

    private func send(_ response: HTTPResponse, method: String, keepAlive: Bool, spooled: URL?, drain: Int64 = 0) {
        var head = "HTTP/1.1 \(response.status) \(HTTPResponse.reason(response.status))\r\n"
        for (name, value) in response.headers where !["content-length", "connection"].contains(name.lowercased()) {
            head += "\(Self.headerSafe(name)): \(Self.headerSafe(value))\r\n"
        }
        head += "Content-Length: \(response.bodyLength)\r\n"
        head += "Connection: \(keepAlive ? "keep-alive" : "close")\r\n\r\n"
        var first = Data(head.utf8)
        let headOnly = method == "HEAD"
        if !headOnly, case .data(let data) = response.body { first.append(data) }
        let onSent = response.onSent
        let finish: @Sendable () -> Void = { [weak self] in
            onSent?()
            self?.queue.async { self?.finished(keepAlive: keepAlive, spooled: spooled, drain: drain) }
        }
        connection.send(content: first, completion: .contentProcessed { [weak self] error in
            guard let self else { return }
            self.queue.async {
                if error != nil { self.cleanUp(spooled); self.closeNow(); return }
                if !headOnly, case .file(let url, let offset, let length) = response.body, length > 0 {
                    guard let handle = try? FileHandle(forReadingFrom: url) else { self.cleanUp(spooled); self.closeNow(); return }
                    do { try handle.seek(toOffset: UInt64(offset)) } catch { try? handle.close(); self.cleanUp(spooled); self.closeNow(); return }
                    self.sendFile(handle, remaining: length, then: finish)
                } else {
                    finish()
                }
            }
        })
    }

    /// A header name or value as it may go on the wire: control characters (CR and LF above all, which would end the
    /// header and start another) are dropped. Tabs stay.
    static func headerSafe(_ text: String) -> String {
        guard text.unicodeScalars.contains(where: { ($0.value < 0x20 && $0 != "\t") || $0.value == 0x7f }) else { return text }
        return String(String.UnicodeScalarView(text.unicodeScalars.filter { !(($0.value < 0x20 && $0 != "\t") || $0.value == 0x7f) }))
    }

    /// The file a megabyte at a time, the next read only once the last was handed to the network.
    private func sendFile(_ handle: FileHandle, remaining: Int64, then finish: @escaping @Sendable () -> Void) {
        guard remaining > 0 else { try? handle.close(); finish(); return }
        let count = Int(min(remaining, 1 << 20))
        guard let chunk = try? handle.read(upToCount: count), !chunk.isEmpty else {
            // The file got shorter while it was sent: the length already promised can't be kept.
            try? handle.close(); closeNow(); return
        }
        connection.send(content: chunk, completion: .contentProcessed { [weak self] error in
            guard let self else { try? handle.close(); return }
            self.queue.async {
                if error != nil { try? handle.close(); self.closeNow(); return }
                self.sendFile(handle, remaining: remaining - Int64(chunk.count), then: finish)
            }
        })
    }

    private func finished(keepAlive: Bool, spooled: URL?, drain: Int64) {
        cleanUp(spooled)
        if drain > 0, !peerDone {
            state = .draining(drain)
            armIdle()
            pump()
            return
        }
        guard keepAlive, !peerDone else { closeNow(); return }
        state = .head
        armIdle()
        pump()
    }

    private func cleanUp(_ spooled: URL?) {
        if let spooled { try? FileManager.default.removeItem(at: spooled) }
    }

    private func armIdle() {
        idle?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            switch self.state {
            case .head, .body, .draining: self.closeNow()
            default: break
            }
        }
        idle = work
        queue.asyncAfter(deadline: .now() + options.idleSeconds, execute: work)
    }

    private func closeNow() {
        if case .closed = state { return }
        if case .body(let pending) = state { try? pending.file?.close(); cleanUp(pending.request.bodyFile) }
        state = .closed
        idle?.cancel()
        connection.cancel()
        server?.closed(self)
    }

}
