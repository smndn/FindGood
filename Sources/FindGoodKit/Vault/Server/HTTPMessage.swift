import Foundation

// The home base's HTTP, in plain parts: a request as it arrived, a response to send, and the small pieces both need
// (JSON with ISO-8601 dates, byte ranges). The listener itself is `HTTPServer`.

/// One request, its head parsed and its body read: held in memory when small, written to a scratch file when the route
/// takes big bodies (chunk uploads, intake), never both.
public struct HTTPRequest: @unchecked Sendable {
    public var method: String
    /// The path, percent-decoded, without the query: `/v1/clips/fg1-…`.
    public var path: String
    public var query: [String: String]
    /// Header names lowercased.
    public var headers: [String: String]
    public var body: Data
    /// The body as a scratch file, for a route that streams its body to disk. Removed once the response is sent.
    public var bodyFile: URL?
    /// The SHA-256 (hex) of a streamed body, worked out as it arrived.
    public var bodySHA256: String?
    public var bodyBytes: Int64
    /// `{name}` parts of the route's pattern.
    public var params: [String: String] = [:]
    /// The token the request came with, once checked.
    public var token: VaultTokens.Token?
    /// Where it came from (`192.168.1.20`), when known.
    public var remote: String?
    /// The address of this Mac it arrived on (`192.168.1.5`, `100.101.102.103`, `127.0.0.1`), as the connection says,
    /// when known: with `remote`, how a pairing came (`VaultPairingChannel`). Never from a header.
    public var local: String?
    /// The path and query exactly as they came on the request line (what a signature covers).
    public var target: String = ""
    /// Set when the request was signed: the SHA-256 (hex) its head declared for the body, which the body must match
    /// (checked once it's read, before the handler runs).
    public var expectedBodySHA256: String?
    /// Set once the request's signature checked (even if it was refused after that): the base signs every answer to it
    /// with this (`VaultAnswerKey`).
    public var answerKey: VaultAnswerKey?

    public init(method: String, path: String, query: [String: String] = [:], headers: [String: String] = [:], body: Data = Data(),
                bodyFile: URL? = nil, bodySHA256: String? = nil, bodyBytes: Int64 = 0, remote: String? = nil) {
        self.method = method; self.path = path; self.query = query; self.headers = headers; self.body = body
        self.bodyFile = bodyFile; self.bodySHA256 = bodySHA256; self.bodyBytes = bodyBytes; self.remote = remote
    }

    public func header(_ name: String) -> String? { headers[name.lowercased()] }

    /// The body decoded as JSON; an empty body decodes as `{}`.
    public func json<T: Decodable>(_ type: T.Type) throws -> T {
        var data = body
        if data.isEmpty, let bodyFile { data = (try? Data(contentsOf: bodyFile)) ?? Data() }
        if data.isEmpty { data = Data("{}".utf8) }
        do { return try VaultJSON.decoder.decode(T.self, from: data) } catch {
            throw VaultError.badRequest("The request's JSON couldn't be read: \(VaultJSON.describe(error))")
        }
    }

    /// Splits `/a/b?c=d&e` into its path and query, both percent-decoded.
    static func split(target: String) -> (path: String, query: [String: String]) {
        let parts = target.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
        let path = String(parts.first ?? "").removingPercentEncoding ?? String(parts.first ?? "")
        var query: [String: String] = [:]
        if parts.count > 1 {
            for pair in parts[1].split(separator: "&") {
                let kv = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                let decode = { (s: Substring) in String(s).replacingOccurrences(of: "+", with: " ").removingPercentEncoding ?? String(s) }
                guard let key = kv.first.map(decode), !key.isEmpty else { continue }
                query[key] = kv.count > 1 ? decode(kv[1]) : ""
            }
        }
        return (path, query)
    }
}

/// What goes back: a status, headers, and a body from memory or from a stretch of a file (read a megabyte at a time as
/// it is sent, never whole).
public struct HTTPResponse: Sendable {
    public enum Body: Sendable {
        case none
        case data(Data)
        /// `length` bytes of the file from `offset`.
        case file(URL, offset: Int64, length: Int64)
    }

    public var status: Int
    public var headers: [(String, String)]
    public var body: Body
    /// Called once the whole response body has been handed to the network cleanly (never on error or early close).
    public var onSent: (@Sendable () -> Void)?
    /// The SHA-256 (hex) of exactly the bytes a `.file` body sends (a part's own, for a Range answer), when known: what
    /// the base signs the answer over (`VaultAnswerKey`).
    public var bodySHA256: String?

    public init(status: Int, headers: [(String, String)] = [], body: Body = .none, onSent: (@Sendable () -> Void)? = nil) {
        self.status = status; self.headers = headers; self.body = body; self.onSent = onSent
    }

    public var bodyLength: Int64 {
        switch body {
        case .none: 0
        case .data(let data): Int64(data.count)
        case .file(_, _, let length): length
        }
    }

    public func header(_ name: String) -> String? { headers.first { $0.0.lowercased() == name.lowercased() }?.1 }

    public static func json<T: Encodable>(_ value: T, status: Int = 200) -> HTTPResponse {
        do {
            return HTTPResponse(status: status, headers: [("Content-Type", "application/json; charset=utf-8")], body: .data(try VaultJSON.encoder.encode(value)))
        } catch {
            return .error(VaultError.internal("The answer couldn't be written as JSON."))
        }
    }

    /// `{error, message}` with the error's status.
    public static func error(_ error: Error) -> HTTPResponse {
        let vault = VaultError.from(error)
        var response = json(VaultErrorBody(error: vault.code, message: vault.message), status: vault.status)
        if vault.status == 401 {
            response.headers.append(("WWW-Authenticate", "\(VaultRequestSignature.scheme) realm=\"FindGood\""))
            response.headers.append(("WWW-Authenticate", "Bearer realm=\"FindGood\""))
        }
        return response
    }

    public static func data(_ data: Data, type: String, status: Int = 200) -> HTTPResponse {
        HTTPResponse(status: status, headers: [("Content-Type", type)], body: .data(data))
    }

    /// A file, or the stretch of it `Range` asks for: 206 with `Content-Range`, 416 when the range is outside the file,
    /// the whole file (200) when there is no range or one this server doesn't do (several ranges at once).
    public static func file(_ url: URL, type: String, range header: String?, extraHeaders: [(String, String)] = []) -> HTTPResponse {
        guard let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value else {
            return .error(VaultError.notFound("That file isn't there any more."))
        }
        var headers = [("Content-Type", type), ("Accept-Ranges", "bytes")] + extraHeaders
        switch ByteRange.parse(header, size: size) {
        case .whole:
            return HTTPResponse(status: 200, headers: headers, body: .file(url, offset: 0, length: size))
        case .unsatisfiable:
            headers.append(("Content-Range", "bytes */\(size)"))
            var response = json(VaultErrorBody(error: "range_not_satisfiable", message: "That range is outside the file (\(size) bytes)."), status: 416)
            response.headers += headers.filter { $0.0 == "Content-Range" || $0.0 == "Accept-Ranges" }
            return response
        case .part(let start, let end):
            headers.append(("Content-Range", "bytes \(start)-\(end)/\(size)"))
            return HTTPResponse(status: 206, headers: headers, body: .file(url, offset: start, length: end - start + 1))
        }
    }

    static func reason(_ status: Int) -> String {
        switch status {
        case 100: "Continue"
        case 200: "OK"
        case 201: "Created"
        case 202: "Accepted"
        case 204: "No Content"
        case 206: "Partial Content"
        case 400: "Bad Request"
        case 401: "Unauthorized"
        case 403: "Forbidden"
        case 404: "Not Found"
        case 405: "Method Not Allowed"
        case 409: "Conflict"
        case 411: "Length Required"
        case 413: "Content Too Large"
        case 416: "Range Not Satisfiable"
        case 422: "Unprocessable Content"
        case 429: "Too Many Requests"
        case 431: "Request Header Fields Too Large"
        case 501: "Not Implemented"
        case 503: "Service Unavailable"
        case 507: "Insufficient Storage"
        default: status < 400 ? "OK" : status < 500 ? "Bad Request" : "Internal Server Error"
        }
    }
}

/// One `Range: bytes=…` header against a file of `size` bytes.
public enum ByteRange: Equatable, Sendable {
    case whole
    /// Inclusive at both ends, as `Content-Range` says it.
    case part(start: Int64, end: Int64)
    case unsatisfiable

    public static func parse(_ header: String?, size: Int64) -> ByteRange {
        guard let header = header?.trimmingCharacters(in: .whitespaces), !header.isEmpty else { return .whole }
        guard header.lowercased().hasPrefix("bytes=") else { return .whole }
        let spec = header.dropFirst(6).trimmingCharacters(in: .whitespaces)
        // Several ranges at once: the whole file is a fair answer (RFC 9110 lets a server ignore Range).
        if spec.contains(",") { return .whole }
        let ends = spec.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
        guard ends.count == 2 else { return .whole }
        if ends[0].isEmpty {
            // The last n bytes.
            guard let n = Int64(ends[1]), n >= 0 else { return .whole }
            guard n > 0, size > 0 else { return .unsatisfiable }
            return .part(start: max(0, size - n), end: size - 1)
        }
        guard let start = Int64(ends[0]), start >= 0 else { return .whole }
        guard start < size else { return .unsatisfiable }
        if ends[1].isEmpty { return .part(start: start, end: size - 1) }
        guard let end = Int64(ends[1]), end >= start else { return .whole }
        return .part(start: start, end: min(end, size - 1))
    }
}

/// The body of every error answer.
public struct VaultErrorBody: Codable, Equatable, Sendable {
    public var error: String
    public var message: String
    public init(error: String, message: String) { self.error = error; self.message = message }
}

/// Why the base said no, in a short code for programs and plain words for people.
public struct VaultError: Error, LocalizedError, Equatable, Sendable {
    public var status: Int
    public var code: String
    public var message: String
    public init(status: Int, code: String, message: String) { self.status = status; self.code = code; self.message = message }
    public var errorDescription: String? { message }

    public static func badRequest(_ message: String) -> VaultError { VaultError(status: 400, code: "bad_request", message: message) }
    public static func unauthorized(_ message: String = "This needs a token: a signed request (Authorization: FindGood-HMAC …), or Bearer <token> for an app's token.") -> VaultError {
        VaultError(status: 401, code: "unauthorized", message: message)
    }
    public static func forbidden(_ message: String) -> VaultError { VaultError(status: 403, code: "forbidden", message: message) }
    public static func notFound(_ message: String) -> VaultError { VaultError(status: 404, code: "not_found", message: message) }
    public static func conflict(_ message: String) -> VaultError { VaultError(status: 409, code: "conflict", message: message) }
    public static func tooLarge(_ message: String) -> VaultError { VaultError(status: 413, code: "too_large", message: message) }
    public static func unprocessable(_ message: String) -> VaultError { VaultError(status: 422, code: "unprocessable", message: message) }
    public static func tooMany(_ message: String) -> VaultError { VaultError(status: 429, code: "too_many", message: message) }
    public static func notYet(_ message: String = "This base can't do that yet.") -> VaultError {
        VaultError(status: 501, code: "not_available", message: message)
    }
    public static func unavailable(_ message: String) -> VaultError { VaultError(status: 503, code: "unavailable", message: message) }
    /// A drive on the base is too full to take it (`DiskSpace`).
    public static func insufficientStorage(_ message: String) -> VaultError { VaultError(status: 507, code: "insufficient_storage", message: message) }
    public static func `internal`(_ message: String) -> VaultError { VaultError(status: 500, code: "internal", message: message) }

    /// Any error as one the base can answer with.
    public static func from(_ error: Error) -> VaultError {
        if let vault = error as? VaultError { return vault }
        if let problem = error as? DeliveryExport.Problem { return .unprocessable(problem.message) }
        if let fg = error as? FindGoodError { return .unprocessable(fg.errorDescription ?? "That didn't work.") }
        let ns = error as NSError
        return .internal((error as? LocalizedError)?.errorDescription ?? ns.localizedDescription)
    }
}

/// The vault's JSON: ISO-8601 dates, keys in order, slashes left alone.
public enum VaultJSON {
    public static var encoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }

    public static var decoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let c = try decoder.singleValueContainer()
            let text = try c.decode(String.self)
            if let date = iso(text) { return date }
            throw DecodingError.dataCorruptedError(in: c, debugDescription: "Not an ISO-8601 date: \(text)")
        }
        return decoder
    }

    /// With or without fractional seconds.
    static func iso(_ text: String) -> Date? {
        let plain = ISO8601DateFormatter()
        if let date = plain.date(from: text) { return date }
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return fractional.date(from: text)
    }

    static func describe(_ error: Error) -> String {
        switch error {
        case DecodingError.keyNotFound(let key, _): "“\(key.stringValue)” is missing."
        case DecodingError.typeMismatch(_, let context), DecodingError.valueNotFound(_, let context), DecodingError.dataCorrupted(let context):
            (context.codingPath.map(\.stringValue).joined(separator: ".").vaultNonEmpty.map { "“\($0)”: " } ?? "") + context.debugDescription
        default: error.localizedDescription
        }
    }
}

extension String {
    var vaultNonEmpty: String? { isEmpty ? nil : self }
}
