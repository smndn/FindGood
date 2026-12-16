import Foundation
import Network
import Darwin

public struct USBInterface: Equatable, Sendable {
    public var name: String
    public var address: String
    public init(name: String, address: String) { self.name = name; self.address = address }

    /// Only a named iPhone USB hardware port qualifies; Wi-Fi hotspots aren't USB routes.
    public static func parse(ports: String, addresses: [String: String]) -> USBInterface? {
        for block in ports.components(separatedBy: "Hardware Port:").dropFirst() {
            let lines = block.components(separatedBy: .newlines)
            guard let label = lines.first?.lowercased(), label.contains("iphone"), label.contains("usb"),
                  let device = lines.first(where: { $0.hasPrefix("Device:") })?.dropFirst(7).trimmingCharacters(in: .whitespaces),
                  let address = addresses[device], address.hasPrefix("172.20.10."), address != "172.20.10.1" else { continue }
            return USBInterface(name: device, address: address)
        }
        return nil
    }
    public static func detect() async throws -> USBInterface {
        let result = try await DownloadProcess.run("/usr/sbin/networksetup", ["-listallhardwareports"], timeout: 5)
        guard let found = parse(ports: result.stdout, addresses: addresses()) else {
            throw RouteFailure.unavailable("Simon's iPhone (USB) isn't attached with Personal Hotspot on.")
        }
        return found
    }
    private static func addresses() -> [String: String] {
        var first: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&first) == 0 else { return [:] }
        defer { freeifaddrs(first) }
        var result: [String: String] = [:], entry = first
        while let item = entry {
            defer { entry = item.pointee.ifa_next }
            guard let address = item.pointee.ifa_addr, address.pointee.sa_family == AF_INET,
                  item.pointee.ifa_flags & UInt32(IFF_UP) != 0 else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            if getnameinfo(address, socklen_t(address.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
                result[String(cString: item.pointee.ifa_name)] = String(cString: host)
            }
        }
        return result
    }
}

/// URLSession has no public requiredInterface setting. This session's protocol uses Network.framework
/// for its HTTP transport, binding both the USB interface and local address; it never falls back to Wi-Fi.
final class USBURLProtocol: URLProtocol, @unchecked Sendable {
    static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [USBURLProtocol.self]
        config.timeoutIntervalForRequest = 45
        return URLSession(configuration: config)
    }()
    private var work: Task<Void, Never>?
    override class func canInit(with request: URLRequest) -> Bool { ["https", "http"].contains(request.url?.scheme ?? "") }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        work = Task {
            do {
                var current = request
                for _ in 0..<6 {
                    let interface = try await USBInterface.detect()
                    let (data, response) = try await BoundHTTP.load(current, interface: interface)
                    if [301, 302, 303, 307, 308].contains(response.statusCode),
                       let location = response.value(forHTTPHeaderField: "Location"),
                       let url = URL(string: location, relativeTo: current.url)?.absoluteURL {
                        guard ["http", "https"].contains(url.scheme ?? "") else { throw URLError(.unsupportedURL) }
                        // No credentials are forwarded to another host.
                        current = URLRequest(url: url, timeoutInterval: request.timeoutInterval)
                        continue
                    }
                    try Task.checkCancellation()
                    client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                    client?.urlProtocol(self, didLoad: data)
                    client?.urlProtocolDidFinishLoading(self)
                    return
                }
                throw URLError(.httpTooManyRedirects)
            } catch { if !Task.isCancelled { client?.urlProtocol(self, didFailWithError: error) } }
        }
    }
    override func stopLoading() { work?.cancel() }
}

final class BoundHTTP: @unchecked Sendable {
    let queue = DispatchQueue(label: "cutgood.usb.http")
    var connection: NWConnection?
    var monitor: NWPathMonitor?
    var continuation: CheckedContinuation<(Data, HTTPURLResponse), Error>?
    var bytes = Data()
    var finished = false

    static func load(_ request: URLRequest, interface: USBInterface) async throws -> (Data, HTTPURLResponse) {
        let operation = BoundHTTP()
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                operation.queue.async { operation.start(request, interface: interface, continuation: continuation) }
            }
        } onCancel: { operation.queue.async { operation.finish(.failure(CancellationError())) } }
    }
    func start(_ request: URLRequest, interface: USBInterface, continuation: CheckedContinuation<(Data, HTTPURLResponse), Error>) {
        if finished { continuation.resume(throwing: CancellationError()); return }
        self.continuation = continuation
        guard let url = request.url, let host = url.host, let port = NWEndpoint.Port(rawValue: UInt16(url.port ?? (url.scheme == "https" ? 443 : 80))) else {
            finish(.failure(URLError(.badURL))); return
        }
        let monitor = NWPathMonitor(); self.monitor = monitor
        monitor.pathUpdateHandler = { [self] path in
            guard connection == nil, !finished else { return }
            guard let device = path.availableInterfaces.first(where: { $0.name == interface.name }) else {
                finish(.failure(RouteFailure.unavailable("The iPhone USB interface is no longer available."))); return
            }
            let parameters = url.scheme == "https" ? NWParameters.tls : NWParameters.tcp
            parameters.requiredInterface = device
            parameters.requiredLocalEndpoint = .hostPort(host: NWEndpoint.Host(interface.address), port: .any)
            let connection = NWConnection(host: NWEndpoint.Host(host), port: port, using: parameters)
            self.connection = connection
            connection.stateUpdateHandler = { [self] state in
                switch state {
                case .ready:
                    let parts = URLComponents(url: url, resolvingAgainstBaseURL: true)
                    let path = (parts?.percentEncodedPath.isEmpty == false ? parts?.percentEncodedPath : "/") ?? "/"
                    let query = parts?.percentEncodedQuery.map { "?" + $0 } ?? ""
                    let authority = url.port.map { "\(host):\($0)" } ?? host
                    let method = request.httpMethod ?? "GET"
                    guard method == "GET" else { finish(.failure(URLError(.unsupportedURL))); return }
                    let headers = (request.allHTTPHeaderFields ?? [:]).filter {
                        !["host", "connection", "accept-encoding", "content-length"].contains($0.key.lowercased())
                        && !$0.key.contains("\r") && !$0.key.contains("\n") && !$0.value.contains("\r") && !$0.value.contains("\n")
                    }.map { "\($0.key): \($0.value)\r\n" }.joined()
                    let message = "\(method) \(path)\(query) HTTP/1.1\r\nHost: \(authority)\r\nConnection: close\r\nAccept-Encoding: identity\r\n" + headers + "\r\n"
                    connection.send(content: Data(message.utf8), completion: .contentProcessed { [self] error in
                        if let error { finish(.failure(error)) } else { receive(url) }
                    })
                case .failed(let error): finish(.failure(error))
                default: break
                }
            }
            connection.start(queue: queue)
        }
        monitor.start(queue: queue)
        queue.asyncAfter(deadline: .now() + max(1, min(request.timeoutInterval, 60))) { [self] in finish(.failure(URLError(.timedOut))) }
    }
    func receive(_ url: URL) {
        connection?.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [self] data, _, complete, error in
            guard !finished else { return }
            if let data { bytes.append(data) }
            if bytes.count > 64 * 1024 * 1024 { finish(.failure(URLError(.dataLengthExceedsMaximum))); return }
            if let error { finish(.failure(error)); return }
            if complete {
                do { finish(.success(try Self.parse(bytes, url: url))) }
                catch { finish(.failure(error)) }
            } else { receive(url) }
        }
    }
    func finish(_ result: Result<(Data, HTTPURLResponse), Error>) {
        guard !finished else { return }; finished = true
        connection?.cancel(); monitor?.cancel()
        connection?.stateUpdateHandler = nil; monitor?.pathUpdateHandler = nil
        continuation?.resume(with: result); continuation = nil
        bytes.removeAll()
    }
    static func parse(_ bytes: Data, url: URL) throws -> (Data, HTTPURLResponse) {
        guard let split = bytes.range(of: Data("\r\n\r\n".utf8)) else { throw URLError(.badServerResponse) }
        let lines = String(decoding: bytes[..<split.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
        guard let first = lines.first, let status = first.split(separator: " ").dropFirst().first.flatMap({ Int($0) }) else { throw URLError(.badServerResponse) }
        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            if let colon = line.firstIndex(of: ":") { headers[String(line[..<colon])] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces) }
        }
        guard let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers) else { throw URLError(.badServerResponse) }
        var body = Data(bytes[split.upperBound...])
        if response.value(forHTTPHeaderField: "Transfer-Encoding")?.lowercased().contains("chunked") == true {
            var decoded = Data()
            while true {
                guard let end = body.range(of: Data("\r\n".utf8)),
                      let size = Int(String(decoding: body[..<end.lowerBound], as: UTF8.self).components(separatedBy: ";")[0], radix: 16), size >= 0 else { throw URLError(.badServerResponse) }
                body = Data(body[end.upperBound...])
                if size == 0 { break }
                guard size <= body.count - 2 else { throw URLError(.badServerResponse) }
                decoded.append(body.prefix(size)); body = Data(body.dropFirst(size + 2))
            }
            body = decoded
        } else if let length = response.value(forHTTPHeaderField: "Content-Length").flatMap(Int.init), length != body.count { throw URLError(.badServerResponse) }
        return (body, response)
    }
}
