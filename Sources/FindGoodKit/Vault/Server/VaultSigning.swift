import Foundation
import CryptoKit
import Network

// MARK: - Signed requests

/// How FindGood's own clients authorize a call without the pass ever leaving the Mac (docs/API.md, "Signed requests").
///
/// The base keeps K = SHA-256(token) for every token, and the Mac can work K out from its token. Instead of sending the
/// token, each request carries
///
///     Authorization: FindGood-HMAC id=<token id>, ts=<unix seconds>, nonce=<random hex>, sig=<hex>
///
/// where `sig` = HMAC-SHA256(K, METHOD \n path+query \n ts \n nonce \n SHA-256 of the body \n the signed headers), the
/// body's SHA-256 (hex) also going in `X-Content-SHA256` (a trip chunk's is its `X-Chunk-SHA256`), so the base checks
/// the signature as soon as the head arrives and the body against it once it's read. The signed headers are every header
/// the base acts on (`signedHeaders`): `Content-Type`, `Range` and every `X-FindGood-*`, so a request carrying an
/// `X-FindGood-*` header its sender didn't sign never checks. The base refuses a `ts` more than five minutes off its
/// clock and a nonce it has seen in the last ten minutes. Something that sees the request (a relay, hotel Wi-Fi) learns
/// neither the token nor K, so it can't sign a request or a receipt of its own, and can't change or replay this one.
public struct VaultRequestSignature: Equatable, Sendable {
    public static let scheme = "FindGood-HMAC"
    /// How far a request's `ts` may be from the base's clock.
    public static let window: TimeInterval = 5 * 60
    /// How long the base remembers a nonce (longer than a request can stay inside `window` either side).
    public static let nonceMemory: TimeInterval = 10 * 60
    /// The header naming a body's SHA-256 (hex).
    public static let bodyHeader = "X-Content-SHA256"
    /// SHA-256 of no bytes: a request without a body signs this.
    public static let emptyBodySHA256 = VaultHash.data(Data())

    public var tokenId: String
    public var ts: Int64
    public var nonce: String
    public var sig: String

    public init(tokenId: String, ts: Int64, nonce: String, sig: String) {
        self.tokenId = tokenId; self.ts = ts; self.nonce = nonce; self.sig = sig
    }

    /// What `sig` covers: `METHOD \n path+query \n ts \n nonce \n body SHA-256 \n signedHeaders(headers)`, UTF-8.
    public static func message(method: String, target: String, ts: Int64, nonce: String, bodySHA256: String, headers: [String: String]) -> Data {
        Data("\(method.uppercased())\n\(target)\n\(ts)\n\(nonce)\n\(bodySHA256.lowercased())\n\(signedHeaders(headers))".utf8)
    }

    /// The headers a request's signature covers, in one fixed form: a `content-type:<value>` line and a `range:<value>`
    /// line (the value empty when the header isn't there), then one `x-findgood-…:<value>` line for every `X-FindGood-*`
    /// header there is, sorted by name. Names are lowercased; values have the spaces and tabs around them taken off (as
    /// the base reads them); a name given twice has its values joined with `", "` (as the base joins them). The lines
    /// are joined with `\n`.
    public static func signedHeaders(_ headers: [String: String]) -> String {
        var named: [String: String] = [:]
        for (name, value) in headers {
            let lower = name.lowercased()
            guard lower == "content-type" || lower == "range" || lower.hasPrefix("x-findgood-") else { continue }
            let trimmed = value.trimmingCharacters(in: CharacterSet(charactersIn: " \t"))
            named[lower] = named[lower].map { $0 + ", " + trimmed } ?? trimmed
        }
        let findgood = named.keys.filter { $0.hasPrefix("x-findgood-") }.sorted()
        return (["content-type", "range"] + findgood).map { "\($0):\(named[$0] ?? "")" }.joined(separator: "\n")
    }

    /// A fresh signature for a request with these headers (`signedHeaders`).
    public static func make(key: Data, tokenId: String, method: String, target: String, bodySHA256: String, headers: [String: String],
                            now: Date = Date(), nonce: String = VaultTrust.makeNonce()) -> VaultRequestSignature {
        let ts = Int64(now.timeIntervalSince1970.rounded(.down))
        return VaultRequestSignature(tokenId: tokenId, ts: ts, nonce: nonce,
                                     sig: VaultTrust.mac(key: key, message(method: method, target: target, ts: ts, nonce: nonce, bodySHA256: bodySHA256,
                                                                           headers: headers)))
    }

    /// Whether it was made with `key` for exactly this request, these headers included.
    public func checks(key: Data, method: String, target: String, bodySHA256: String, headers: [String: String]) -> Bool {
        VaultTrust.same(sig.lowercased(), VaultTrust.mac(key: key, Self.message(method: method, target: target, ts: ts, nonce: nonce, bodySHA256: bodySHA256,
                                                                               headers: headers)))
    }

    /// The `Authorization` header's value.
    public var header: String { "\(Self.scheme) id=\(tokenId), ts=\(ts), nonce=\(nonce), sig=\(sig)" }

    /// Whether an `Authorization` value is a signature (rather than `Bearer`).
    public static func isSigned(_ header: String?) -> Bool {
        header?.lowercased().hasPrefix(scheme.lowercased() + " ") == true
    }

    /// Reads `FindGood-HMAC id=…, ts=…, nonce=…, sig=…` (any order); nil when it isn't one or a part is missing or malformed.
    public static func parse(_ header: String) -> VaultRequestSignature? {
        guard isSigned(header) else { return nil }
        var fields: [String: String] = [:]
        for part in header.dropFirst(scheme.count + 1).split(separator: ",") {
            let kv = part.trimmingCharacters(in: .whitespaces).split(separator: "=", maxSplits: 1)
            guard kv.count == 2 else { return nil }
            fields[kv[0].lowercased()] = String(kv[1]).trimmingCharacters(in: CharacterSet(charactersIn: "\" "))
        }
        guard let id = fields["id"], VaultID.isValid(id, prefix: "tok"), let tsText = fields["ts"], let ts = Int64(tsText),
              let nonce = fields["nonce"], VaultTrust.isNonce(nonce), let sig = fields["sig"], VaultHash.isHex(sig) else { return nil }
        return VaultRequestSignature(tokenId: id, ts: ts, nonce: nonce, sig: sig.lowercased())
    }

    /// The request target as it goes on the wire: the percent-encoded path (`/` when empty) and `?query` when there is one.
    public static func target(of url: URL) -> String {
        let components = URLComponents(url: url, resolvingAgainstBaseURL: true)
        let path = components?.percentEncodedPath.vaultNonEmpty ?? "/"
        guard let query = components?.percentEncodedQuery else { return path }
        return path + "?" + query
    }

    /// Signs `request` (its method, URL and headers as they stand: set every header first) with `key`, and says the
    /// body's SHA-256 in `X-Content-SHA256`. A request that may carry a body and says no `Content-Type` is given
    /// `application/octet-stream` first, so what goes on the wire is what was signed (URLSession would add one of its
    /// own). Returns the signature (its nonce names the answer, `VaultAnswerSignature`).
    @discardableResult
    public static func sign(_ request: inout URLRequest, key: Data, tokenId: String, bodySHA256: String, now: Date = Date()) -> VaultRequestSignature {
        let method = (request.httpMethod ?? "GET").uppercased()
        if !["GET", "HEAD"].contains(method), request.value(forHTTPHeaderField: "Content-Type") == nil {
            request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        }
        let signature = make(key: key, tokenId: tokenId, method: method, target: target(of: request.url!), bodySHA256: bodySHA256,
                             headers: request.allHTTPHeaderFields ?? [:], now: now)
        request.setValue(signature.header, forHTTPHeaderField: "Authorization")
        request.setValue(bodySHA256.lowercased(), forHTTPHeaderField: bodyHeader)
        return signature
    }
}

// MARK: - Signed answers

/// How the base signs its answer to a signed request, so FindGood's clients take nothing a relay made up or changed
/// (docs/API.md, "Signed answers"):
///
///     X-FindGood-Answer: ts=<unix seconds>, sig=<hex>
///
/// where `sig` = HMAC-SHA256(K, `findgood-answer-v1 \n request nonce \n ts \n status \n SHA-256 of the body \n
/// content-range:<value>`), K the key of the token that signed the request and the nonce that request's own. The body is
/// the bytes this answer sends (a file part's own bytes for a Range answer), and `Content-Range` is covered because a
/// client places a part by it. Only an answer to a request whose signature checked is signed (refusals after that too:
/// off the clock, seen before, without the scope); anything else (an answer to an unsigned request, a refusal before
/// the signature was checked) carries none, and FindGood's clients don't take it.
public struct VaultAnswerSignature: Equatable, Sendable {
    public static let header = "X-FindGood-Answer"
    static let label = "findgood-answer-v1"

    public var ts: Int64
    public var sig: String

    public init(ts: Int64, sig: String) { self.ts = ts; self.sig = sig }

    /// What `sig` covers.
    public static func message(nonce: String, ts: Int64, status: Int, bodySHA256: String, contentRange: String?) -> Data {
        let range = (contentRange ?? "").trimmingCharacters(in: CharacterSet(charactersIn: " \t"))
        return Data("\(label)\n\(nonce)\n\(ts)\n\(status)\n\(bodySHA256.lowercased())\ncontent-range:\(range)".utf8)
    }

    public static func make(key: Data, nonce: String, status: Int, bodySHA256: String, contentRange: String?, now: Date = Date()) -> VaultAnswerSignature {
        let ts = Int64(now.timeIntervalSince1970.rounded(.down))
        return VaultAnswerSignature(ts: ts, sig: VaultTrust.mac(key: key, message(nonce: nonce, ts: ts, status: status, bodySHA256: bodySHA256,
                                                                                  contentRange: contentRange)))
    }

    /// Whether it was made with `key` for exactly this answer to the request with `nonce`.
    public func checks(key: Data, nonce: String, status: Int, bodySHA256: String, contentRange: String?) -> Bool {
        VaultTrust.same(sig.lowercased(), VaultTrust.mac(key: key, Self.message(nonce: nonce, ts: ts, status: status, bodySHA256: bodySHA256,
                                                                               contentRange: contentRange)))
    }

    /// The header's value.
    public var value: String { "ts=\(ts), sig=\(sig)" }

    /// Reads `ts=…, sig=…` (any order); nil when it isn't one.
    public static func parse(_ value: String?) -> VaultAnswerSignature? {
        guard let value else { return nil }
        var fields: [String: String] = [:]
        for part in value.split(separator: ",") {
            let kv = part.trimmingCharacters(in: .whitespaces).split(separator: "=", maxSplits: 1)
            guard kv.count == 2 else { return nil }
            fields[kv[0].lowercased()] = String(kv[1]).trimmingCharacters(in: CharacterSet(charactersIn: "\" "))
        }
        guard let tsText = fields["ts"], let ts = Int64(tsText), let sig = fields["sig"], sig.count == 64, VaultHash.isHex(sig) else { return nil }
        return VaultAnswerSignature(ts: ts, sig: sig.lowercased())
    }
}

/// What the base needs to sign its answer to a request whose signature checked: that token's key and the request's nonce.
public struct VaultAnswerKey: Sendable {
    public var key: Data
    public var nonce: String
    public init(key: Data, nonce: String) { self.key = key; self.nonce = nonce }

    /// `response` with its `X-FindGood-Answer` header, signed over its status, its body's SHA-256 (`.file` bodies need
    /// `HTTPResponse.bodySHA256`, the SHA-256 of exactly the bytes they send; without it the answer goes unsigned) and
    /// its `Content-Range`. A HEAD answer is signed over the body a GET would send.
    func sign(_ response: HTTPResponse) -> HTTPResponse {
        let hash: String?
        switch response.body {
        case .none: hash = VaultRequestSignature.emptyBodySHA256
        case .data(let data): hash = VaultHash.data(data)
        case .file: hash = response.bodySHA256
        }
        guard let hash else { return response }
        var signed = response
        signed.headers.removeAll { $0.0.lowercased() == VaultAnswerSignature.header.lowercased() }
        let answer = VaultAnswerSignature.make(key: key, nonce: nonce, status: response.status, bodySHA256: hash,
                                               contentRange: response.header("Content-Range").map(HTTPConnection.headerSafe))
        signed.headers.append((VaultAnswerSignature.header, answer.value))
        return signed
    }
}

// MARK: - No redirects

/// Every URLSession call FindGood makes to a base goes through here: a redirect is never followed (the task's delegate
/// answers nil), and an answer that is a redirect, or came from another address than asked, is an error in plain words.
/// A redirect is how something at the typed address would pass a hello on to the real base and keep the rest for itself.
public enum VaultHTTP {
    /// Refuses every redirect, for any session (it's the task's own delegate).
    final class NoRedirects: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    static let noRedirects = NoRedirects()

    /// Sends `request` (with `body`, or a file's bytes streamed from disk) without following redirects. Throws what
    /// URLSession throws; a redirect comes back as a `redirect` VaultError.
    static func send(_ session: URLSession, _ request: URLRequest, body: Data? = nil, file: URL? = nil) async throws -> (Data, HTTPURLResponse) {
        let result: (Data, URLResponse)
        if let file {
            result = try await session.upload(for: request, fromFile: file, delegate: noRedirects)
        } else if let body {
            result = try await session.upload(for: request, from: body, delegate: noRedirects)
        } else {
            result = try await session.data(for: request, delegate: noRedirects)
        }
        guard let http = result.1 as? HTTPURLResponse else { throw VaultError.unavailable("The base didn't answer in HTTP.") }
        if let problem = redirectProblem(http, asked: request.url) { throw problem }
        return (result.0, http)
    }

    /// Plain words when an answer is a redirect, or came from another address than `asked`; nil when it's fine.
    static func redirectProblem(_ response: HTTPURLResponse, asked: URL?) -> VaultError? {
        let host = asked?.host ?? response.url?.host ?? "that address"
        let moved = (300..<400).contains(response.statusCode)
        let elsewhere = asked.map { Self.sameAddress($0, response.url) == false } ?? false
        guard moved || elsewhere else { return nil }
        return redirected(host: host, status: response.statusCode)
    }

    static func redirected(host: String, status: Int) -> VaultError {
        VaultError(status: 421, code: "not_your_base",
                   message: "The Mac answering at \(host) tried to send FindGood somewhere else (HTTP \(status)). FindGood doesn't follow that, so "
                       + "nothing more was sent. Check you're on your home network or Tailscale.")
    }

    /// The same scheme, host and port (a nil answer URL is taken as the one asked).
    static func sameAddress(_ a: URL, _ b: URL?) -> Bool {
        guard let b else { return true }
        return a.scheme?.lowercased() == b.scheme?.lowercased() && a.host?.lowercased() == b.host?.lowercased() && a.port == b.port
    }
}

// MARK: - The network this Mac is on

/// Counts changes of this Mac's network path (`NWPathMonitor`): Wi-Fi joined or left, Ethernet, a VPN up or down. A
/// proof that a base is this Mac's own (`VaultBaseProof`) holds only on the path it was made on.
public final class VaultNetworkWatch: @unchecked Sendable {
    public static let shared = VaultNetworkWatch()

    private let lock = NSLock()
    private var count = 0
    private var monitor: NWPathMonitor?
    private var sawFirst = false

    /// Goes up whenever the path changes. Starts watching the first time it's asked.
    public var generation: Int {
        start()
        return lock.withLock { count }
    }

    private func start() {
        let monitor: NWPathMonitor? = lock.withLock {
            guard self.monitor == nil else { return nil }
            let made = NWPathMonitor()
            self.monitor = made
            return made
        }
        guard let monitor else { return }
        monitor.pathUpdateHandler = { [weak self] _ in self?.changed() }
        monitor.start(queue: DispatchQueue(label: "findgood.vault.network-watch"))
    }

    private func changed() {
        lock.withLock {
            // The first answer is the path as it is now, not a change.
            if !sawFirst { sawFirst = true; return }
            count += 1
        }
    }

    /// As if the path changed (tests).
    func noteChange() { lock.withLock { count += 1 } }
}
