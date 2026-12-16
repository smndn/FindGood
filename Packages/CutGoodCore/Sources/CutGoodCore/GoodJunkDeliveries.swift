import Foundation

// A hunt's option sent as a file (Good Junk's docs/contracts/goodjunk.deliveries.v1.md): the hunt's own person asks for
// it (CutGood's agent on the iPhone, through CutGoodAgent's own client), and FindGood's delivery lane on their Mac
// claims it, exports the stretch, streams it up and finishes it, with these calls. Every call after the claim sends the
// claim's token (`GJDelivery.claim`): a delivery claimed again (its lease ran out) has a new one, and Good Junk answers the
// old one `409 lease_lost`, so a Mac that lost it stops there.

/// A delivery as Good Junk answers it. `clip` comes with a claim: where the file is in its library.
public struct GJDelivery: Codable, Sendable, Equatable, Identifiable {
    public struct File: Codable, Sendable, Equatable {
        public var name: String
        public var content_type: String
        public var size: Int
        public var duration: Double?
        public var width: Int?
        public var height: Int?
    }

    /// The result's own fields, to find the file under its library's root.
    public struct Clip: Codable, Sendable, Equatable {
        public var clip_id: String
        public var library_kind: String
        public var library_name: String?
        public var relative_path: String?
        /// video | still
        public var media: String
        public var title: String?
        public var duration: Double?
        public var source_url: String?
    }

    public var id: String
    public var hunt_id: String
    public var result_id: String
    /// The stretch wanted, in seconds into the clip; nil ends are the clip's own.
    public var from_s: Double?
    public var to_s: Double?
    /// queued | sending | done | failed | expired
    public var status: String
    public var worker_name: String?
    public var file: File?
    public var error: String?
    public var expires_at: String?
    public var clip: Clip?
    /// The claim's own token, new on every claim: sent back with the file, a renewal and done.
    public var claim: String?
}

extension GoodJunkClient {
    /// The next delivery this Mac may send (its own unfinished one first), leased for 10 minutes; nil when none.
    public func claimDelivery(workerId: String) async throws -> GJDelivery? {
        struct Body: Encodable { let worker_id: String }
        struct R: Decodable { let delivery: GJDelivery? }
        let r: R = try await request("POST", "/v1/deliveries/claim", body: Body(worker_id: workerId))
        return r.delivery
    }

    /// Renews the claimed delivery's 10-minute lease; when it now runs to (Good Junk's `lease_until`). `409 lease_lost`
    /// when it's no longer this claim's.
    @discardableResult
    public func renewDelivery(_ id: String, workerId: String, claim: String?) async throws -> String? {
        struct Body: Encodable { let worker_id: String; let claim: String? }
        struct R: Decodable { let lease_until: String? }
        let r: R = try await request("POST", "/v1/deliveries/\(Self.escape(id))/renew", body: Body(worker_id: workerId, claim: claim))
        return r.lease_until
    }

    /// Streams `file` up as the delivery's file (at most 95 MB), named `name`, from disk rather than memory.
    public func putDeliveryFile(_ id: String, workerId: String, claim: String?, name: String, contentType: String, file: URL) async throws {
        var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false)!
        components.percentEncodedPath = "/v1/deliveries/\(Self.escape(id))/file"
        components.queryItems = [URLQueryItem(name: "worker_id", value: workerId)] + (claim.map { [URLQueryItem(name: "claim", value: $0)] } ?? [])
            + [URLQueryItem(name: "name", value: name)]
        var req = URLRequest(url: components.url!, timeoutInterval: 600)
        req.httpMethod = "PUT"
        req.setValue("Bearer \(try await token())", forHTTPHeaderField: "Authorization")
        req.setValue(contentType, forHTTPHeaderField: "Content-Type")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        if let size = (try? file.resourceValues(forKeys: [.fileSizeKey]))?.fileSize { req.setValue(String(size), forHTTPHeaderField: "Content-Length") }
        let data: Data, response: URLResponse
        do { (data, response) = try await session.upload(for: req, fromFile: file) }
        catch { throw GoodJunkError(status: 0, code: "unreachable", message: "Couldn't reach Good Junk. Check your connection.") }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            let e = try? decoder.decode(ErrorBody.self, from: data)
            throw GoodJunkError(status: status, code: e?.error ?? "http_\(status)", message: e?.message)
        }
    }

    /// Done: sent (with what it is), or failed with why, in plain words.
    public func finishDelivery(_ id: String, workerId: String, claim: String?, failed error: String? = nil, duration: Double? = nil,
                               width: Int? = nil, height: Int? = nil) async throws {
        struct Body: Encodable {
            let worker_id: String; let claim: String?; let status: String; let error: String?; let duration: Double?; let width: Int?; let height: Int?
        }
        struct R: Decodable { let delivery: GJDelivery }
        let _: R = try await request("POST", "/v1/deliveries/\(Self.escape(id))/done",
                                     body: Body(worker_id: workerId, claim: claim, status: error == nil ? "done" : "failed", error: error,
                                                duration: duration, width: width, height: height))
    }
}
