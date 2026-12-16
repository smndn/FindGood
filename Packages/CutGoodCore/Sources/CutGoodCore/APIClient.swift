import Foundation
import CryptoKit
#if canImport(os)
import os
#endif

public struct APIUser: Codable, Sendable { public let id: String; public let email: String; public let globalAdmin: Bool }
public struct AccountResponse: Decodable, Sendable {
    public let user: APIUser
    public let organizations: [APIOrganization]
}
public struct APIOrganization: Decodable, Sendable, Identifiable {
    public let id: String; public let name: String; public let slug: String
    /// The Good Junk organization this one mirrors (absent from older APIs and unlinked organizations).
    public let goodjunk_org_id: String?
}
public struct APIProject: Decodable, Sendable, Identifiable, Equatable {
    public let id: String; public let organization_id: String; public let collection_id: String
    public let name: String; public let media_mode: String
    /// ISO-8601 when the project itself is archived; nil while active. Only the
    /// `archived=true` list returns archived projects.
    public let archived_at: String?
    public var isArchived: Bool { archived_at != nil }
}
/// One collection inside an organization. The default list is active collections only;
/// `archived=true` lists archived ones.
public struct APICollection: Decodable, Sendable, Identifiable, Equatable {
    public let id: String; public let organization_id: String; public let name: String
    public let archived_at: String?
    public var isArchived: Bool { archived_at != nil }
}
/// Body of `POST /api/organizations/:orgId/projects`. Field names are the server's.
public struct CreateProjectRequest: Encodable, Equatable, Sendable {
    public let collectionId: String
    public let name: String
    public let mediaMode: String
    public init(collectionId: String, name: String, mediaMode: String) {
        self.collectionId = collectionId; self.name = name; self.mediaMode = mediaMode
    }
}
/// Body of `PATCH /api/projects/:id`: rename, same-organization move to an active
/// collection, archive or unarchive. Nil fields are omitted; at least one is required.
public struct ProjectPatch: Encodable, Equatable, Sendable {
    public var name: String?
    public var collectionId: String?
    public var archived: Bool?
    public init(name: String? = nil, collectionId: String? = nil, archived: Bool? = nil) {
        self.name = name; self.collectionId = collectionId; self.archived = archived
    }
}
public struct APIMember: Decodable, Sendable {
    public let user_id: String; public let role: String
}
private struct ProjectsResponse: Decodable { let projects: [APIProject] }
private struct ProjectResponse: Decodable { let project: APIProject }
private struct CollectionsResponse: Decodable { let collections: [APICollection] }
private struct CollectionResponse: Decodable { let collection: APICollection }
private struct CreateCollectionRequest: Encodable { let name: String }
private struct MembersResponse: Decodable { let members: [APIMember] }

/// Client-side gates for collection/project management. The server re-checks the role
/// inside every write; these decide which controls show and reject bad input early.
public enum ProjectManagement {
    public static let writableRoles: Set<String> = ["owner", "admin", "editor"]
    public static let collectionNameLimit = 120
    public static let projectNameLimit = 160
    /// Create, rename, move, archive and unarchive need `editor` or above.
    public static func canManage(role: String?) -> Bool { writableRoles.contains(role ?? "") }
    public static func validated(_ patch: ProjectPatch) throws -> ProjectPatch {
        var clean = patch
        if let name = patch.name { clean.name = try cleanName(name, limit: projectNameLimit, noun: "project") }
        if let collectionId = patch.collectionId {
            try Contract.require(Contract.identifier(collectionId), "Choose a collection to move the project to.")
        }
        try Contract.require(clean.name != nil || clean.collectionId != nil || clean.archived != nil, "Nothing to change.")
        return clean
    }
    static func cleanName(_ name: String, limit: Int, noun: String) throws -> String {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        try Contract.require(!clean.isEmpty && clean.count <= limit, "Enter a \(noun) name of up to \(limit) characters.")
        return clean
    }
}
public struct RemoteSource: Codable, Equatable, Sendable {
    public let id: String
    public let originalFilename: String
    public let contentType: String
    public let sourceSha256: String
    public let durationUs: Int64?
    public let byteSize: Int64?
    public let sampleRateHz: Int64?
    public let channels: Int?
    public let identityBasis: String?
    public let mediaMode: String
    public let assetRole: String
    public let availability: String
    public let deviceVerification: String
    public let cloudAudioPath: String?
}
public struct EditRevision: Decodable, Sendable {
    public let formatVersion: String; public let editId: String; public let revision: Int64
    public let document: EditDocument; public let documentSha256: String
    public let createdAt: String; public let createdByUserId: String; public let idempotentReplay: Bool?
    enum CodingKeys: String, CodingKey { case formatVersion, editId, revision, document, documentSha256, createdAt, createdByUserId, idempotentReplay }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        formatVersion = try c.decode(String.self, forKey: .formatVersion)
        editId = try c.decode(String.self, forKey: .editId); revision = try c.decode(Int64.self, forKey: .revision)
        document = try c.decode(EditDocument.self, forKey: .document)
        documentSha256 = try c.decode(String.self, forKey: .documentSha256)
        createdAt = try c.decode(String.self, forKey: .createdAt); createdByUserId = try c.decode(String.self, forKey: .createdByUserId)
        idempotentReplay = try c.decodeIfPresent(Bool.self, forKey: .idempotentReplay)
        // Hash the actual wire representation, retaining optional nulls and settings:{}.
        // Strict edit v1 permits only ASCII identifiers, hashes and safe integer numbers.
        let raw = try c.decode(JSONValue.self, forKey: .document)
        let object = try JSONSerialization.jsonObject(with: JSONEncoder().encode(raw))
        let canonical = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])
        try Contract.require(formatVersion == "cutgood.metadata.v1" && Contract.identifier(editId) && revision > 0 && revision <= Contract.maxSafeInteger && Contract.identifier(createdByUserId) && !createdAt.isEmpty, "Invalid immutable revision receipt.")
        try Contract.require(Contract.hash(documentSha256) && SHA256.hash(data: canonical).hex == documentSha256, "Immutable revision document hash mismatch.")
    }
}
public struct APIError: LocalizedError, Equatable {
    public let status: Int
    public let code: String
    /// A 401 on an upload whose token expired while the body was still being sent. The API
    /// sees the token only once the whole body has reached it, so a slow upload can outlast
    /// a short-lived token. Not a sign-out: the session is fine and nothing was stored.
    public static let uploadOutlastedToken = "UPLOAD_OUTLASTED_TOKEN"
    /// The server's own words (`error.message`), when it sent any.
    public var message: String?
    /// The request path, for naming the step that failed.
    public var path: String?
    public init(status: Int, code: String, message: String? = nil, path: String? = nil) {
        self.status = status; self.code = code; self.message = message; self.path = path
    }
    public var errorDescription: String? {
        if ["STORAGE_CAP_EXCEEDED", "TRANSCRIPTION_CAP_EXCEEDED", "CONCURRENCY_CAP_EXCEEDED"].contains(code) {
            return "Organization allowance reached (\(code)). Review storage, transcription or concurrent usage before resuming this saved request."
        }
        if code == Self.uploadOutlastedToken {
            return "Uploading this audio took longer than a sign-in token lasts, so the server refused it once it arrived. Nothing was stored and you are still signed in. Retry on a faster connection."
        }
        switch status {
        case 401: return "Your session has expired. Sign in again."
        case 403: return "This account does not have permission."
        case 409: return "Server conflict (\(code))\(detail). The saved request is retained."
        case 410: return "The processing copy expired (\(code)). The saved attempt and original are preserved."
        case 429: return "Account quota or concurrency limit reached (\(code)). Review usage before resuming this attempt."
        default: return "API request failed (\(status), \(code))\(detail)."
        }
    }
    /// " at the upload check: <server message>", or less when either is unknown.
    private var detail: String {
        var text = step.map { " at \($0)" } ?? ""
        var said = message?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if said.isEmpty || said == Self.genericServerMessage, let known = Self.knownMessages[code] { said = known }
        if !said.isEmpty { text += ": " + (said.hasSuffix(".") ? String(said.dropLast()) : said) }
        return text
    }
    /// What the API says for an error it does not explain, which names nothing about the problem.
    static let genericServerMessage = "Operation could not complete. Check the error code and reload before retrying."
    /// Plain words for codes an API answered only with `genericServerMessage` (before 2026-10-15
    /// it did for every upload-check mismatch), so the clip says what the server found.
    static let knownMessages = [
        "MEDIA_DURATION_MISMATCH": "the server measured a different length for the uploaded audio than CutGood declared. Nothing was transcribed or charged",
        "MEDIA_SIZE_MISMATCH": "the server received a different number of bytes than CutGood declared. Nothing was transcribed or charged",
        "MEDIA_SHA256_MISMATCH": "the uploaded audio’s SHA-256 differs from the one CutGood declared. Nothing was transcribed or charged",
    ]
    /// The step of a transcription or upload a path names, in words.
    var step: String? {
        guard let path else { return nil }
        let parts = path.split(separator: "/").map(String.init)
        guard let last = parts.last else { return nil }
        let before = parts.count > 1 ? parts[parts.count - 2] : ""
        switch last {
        case "local-sources": return "source registration"
        case "processing-copies": return "the processing copy"
        case "bytes": return "the upload"
        case "finalize": return "the upload check"
        case "jobs": return parts.count > 2 && parts[parts.count - 3] == "assets" ? "job submission" : nil
        default:
            if before == "jobs" { return "the job status" }
            if before == "transcripts" { return "the transcript" }
            return nil
        }
    }
}
/// Permission for one upload PUT that does not depend on a sign-in token lasting the whole
/// upload. Creating an upload or a processing copy answers one (`uploadTicket: {ticket, expiresAt}`,
/// or null); the PUT of that asset's bytes sends it as `X-CutGood-Upload-Ticket` beside the bearer
/// token, so a slow upload still lands after its token has run out. The server falls back to the
/// bearer token when the ticket is missing or refused.
///
/// A credential, so it lives in memory only, with the run that asked for it: deliberately not
/// `Encodable` (it cannot be saved with an attempt) and redacted when printed or logged. An attempt
/// resumed after a relaunch has none and uploads with its bearer token, as before tickets.
public struct UploadTicket: Decodable, Equatable, Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    public static let header = "X-CutGood-Upload-Ticket"
    public let ticket: String
    public let expiresAt: String
    public init(ticket: String, expiresAt: String) { self.ticket = ticket; self.expiresAt = expiresAt }
    /// Safe to put in a header: token characters only, bounded.
    var isUsable: Bool { !ticket.isEmpty && ticket.utf8.count <= 512 && ticket.range(of: "^[A-Za-z0-9_.~-]+$", options: .regularExpression) != nil }
    public var description: String { "UploadTicket(redacted, expiresAt: \(expiresAt))" }
    public var debugDescription: String { description }
    /// The optional top-level `uploadTicket` of a response: nil when absent (a server from before
    /// tickets), null (none could be issued) or malformed. Never fails the response that carries it.
    static func optional(in decoder: Decoder) -> UploadTicket? {
        guard let container = try? decoder.container(keyedBy: TicketKey.self),
              let ticket = (try? container.decodeIfPresent(UploadTicket.self, forKey: .uploadTicket)) ?? nil else { return nil }
        return ticket.isUsable ? ticket : nil
    }
    private enum TicketKey: String, CodingKey { case uploadTicket }
}
private struct ErrorEnvelope: Decodable { struct Detail: Decodable { var code: String; var message: String? }; var error: Detail }
private struct TranscriptResponse: Decodable { var transcript: Transcript }

/// Fixed production origin, ephemeral cookies, no redirects or assertion-header spoofing.
/// Native Clerk sessions use `.oauthBearer` with a Clerk OAuth access JWT.
/// The credential provider is asked for a token right before every request, and a request the
/// API answers 401 is sent once more with a forced fresh token (see `authorized`).
public final class APIClient: @unchecked Sendable {
    public static let baseURL = URL(string: "https://api.cutgood.org")!
    private let session: URLSession
    public enum Authentication: Sendable { case legacyAccessCookie, oauthBearer }
    private let authentication: Authentication
    /// `true` asks the provider to skip any cached token and fetch a new one.
    private let token: @Sendable (_ forceRefresh: Bool) async throws -> String
    private let delegate: NoRedirect
    /// A provider that cannot force a refresh; its 401s are still retried once with whatever it returns.
    public convenience init(token: @escaping @Sendable () async throws -> String, authentication: Authentication = .legacyAccessCookie, configuration: URLSessionConfiguration = .ephemeral) {
        self.init(tokenProvider: { _ in try await token() }, authentication: authentication, configuration: configuration)
    }
    public init(tokenProvider: @escaping @Sendable (_ forceRefresh: Bool) async throws -> String, authentication: Authentication = .legacyAccessCookie, configuration: URLSessionConfiguration = .ephemeral) {
        self.authentication = authentication
        self.token = tokenProvider
        configuration.httpCookieStorage = nil; configuration.httpShouldSetCookies = false
        configuration.urlCache = nil; configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 30
        delegate = NoRedirect(); session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
    }
    deinit { session.invalidateAndCancel() }
    public func me() async throws -> AccountResponse { try await request(path: ["api", "me"]) }
    /// Active projects by default. `archived: true` lists the projects the default list
    /// hides: archived projects and projects whose collection is archived.
    public func projects(organizationId: String, collectionId: String? = nil, archived: Bool = false) async throws -> [APIProject] {
        try checkID(organizationId); if let collectionId { try checkID(collectionId) }
        var query: [URLQueryItem] = []
        if let collectionId { query.append(URLQueryItem(name: "collectionId", value: collectionId)) }
        if archived { query.append(URLQueryItem(name: "archived", value: "true")) }
        let response: ProjectsResponse = try await request(path: ["api", "organizations", organizationId, "projects"], query: query)
        try Contract.require(response.projects.allSatisfy { Contract.identifier($0.id) && $0.organization_id == organizationId && ["local", "cloud"].contains($0.media_mode)
            && (collectionId == nil || $0.collection_id == collectionId) && (archived || !$0.isArchived) }, "Project response identity mismatch.")
        return response.projects
    }
    /// Active collections by default; `archived: true` lists archived collections only.
    public func collections(organizationId: String, archived: Bool = false) async throws -> [APICollection] {
        try checkID(organizationId)
        let query = archived ? [URLQueryItem(name: "archived", value: "true")] : []
        let response: CollectionsResponse = try await request(path: ["api", "organizations", organizationId, "collections"], query: query)
        try Contract.require(response.collections.allSatisfy { Contract.identifier($0.id) && $0.organization_id == organizationId && !$0.name.isEmpty && $0.isArchived == archived }, "Collection response identity mismatch.")
        return response.collections
    }
    /// Create a collection (`editor` role or above).
    public func createCollection(organizationId: String, name: String) async throws -> APICollection {
        try checkID(organizationId)
        let clean = try ProjectManagement.cleanName(name, limit: ProjectManagement.collectionNameLimit, noun: "collection")
        let response: CollectionResponse = try await request(path: ["api", "organizations", organizationId, "collections"], body: JSONEncoder().encode(CreateCollectionRequest(name: clean)))
        try Contract.require(Contract.identifier(response.collection.id) && response.collection.organization_id == organizationId && response.collection.name == clean && !response.collection.isArchived, "Collection creation receipt mismatch.")
        return response.collection
    }
    /// Create a project in an explicit collection (`editor` role or above). The receipt
    /// must echo the requested organization, collection, name and media mode.
    public func createProject(organizationId: String, _ body: CreateProjectRequest) async throws -> APIProject {
        try checkID(organizationId); try checkID(body.collectionId)
        let name = try ProjectManagement.cleanName(body.name, limit: ProjectManagement.projectNameLimit, noun: "project")
        try Contract.require(["local", "cloud"].contains(body.mediaMode), "Choose local or cloud audio for the project.")
        let request = CreateProjectRequest(collectionId: body.collectionId, name: name, mediaMode: body.mediaMode)
        let response: ProjectResponse = try await self.request(path: ["api", "organizations", organizationId, "projects"], body: JSONEncoder().encode(request))
        let project = response.project
        try Contract.require(Contract.identifier(project.id) && project.organization_id == organizationId && project.collection_id == body.collectionId
                             && project.name == name && project.media_mode == body.mediaMode && !project.isArchived, "Project creation receipt mismatch.")
        return project
    }
    /// Rename, move or archive/unarchive a project (`editor` role or above). The receipt
    /// must keep the project's identity and reflect every patched field.
    public func updateProject(projectId: String, _ patch: ProjectPatch) async throws -> APIProject {
        try checkID(projectId)
        let body = try ProjectManagement.validated(patch)
        let response: ProjectResponse = try await request(path: ["api", "projects", projectId], method: "PATCH", body: JSONEncoder().encode(body))
        let project = response.project
        try Contract.require(project.id == projectId && Contract.identifier(project.organization_id) && ["local", "cloud"].contains(project.media_mode)
                             && (body.name == nil || project.name == body.name) && (body.collectionId == nil || project.collection_id == body.collectionId)
                             && (body.archived == nil || project.isArchived == body.archived), "Project update receipt mismatch.")
        return project
    }
    public func members(organizationId: String) async throws -> [APIMember] {
        try checkID(organizationId)
        let response: MembersResponse = try await request(path: ["api", "organizations", organizationId, "members"])
        return response.members
    }
    public func transcript(projectId: String, transcriptId: String) async throws -> Transcript {
        try checkID(projectId); try checkID(transcriptId)
        let response: TranscriptResponse = try await request(path: ["api", "projects", projectId, "transcripts", transcriptId])
        try Contract.require(response.transcript.projectId == projectId && response.transcript.transcriptId == transcriptId, "Transcript response identity mismatch.")
        return response.transcript
    }
    private func checkID(_ id: String) throws { try Contract.require(Contract.identifier(id), "Invalid API resource identifier.") }
    /// `uploadTicket` goes only with an `uploadFile`, and only on the first try: a 401 means the
    /// server refused it too, so the retry is the plain bearer request it always was.
    func request<T: Decodable>(path: [String], query: [URLQueryItem] = [], method: String = "POST", body: Data? = nil, uploadFile: URL? = nil, uploadTicket: UploadTicket? = nil) async throws -> T {
        var components = URLComponents(url: Self.baseURL, resolvingAgainstBaseURL: false)!
        components.path = "/" + path.joined(separator: "/"); if !query.isEmpty { components.queryItems = query }
        let url = components.url!
        if let body { try Contract.require(body.count <= 1_048_576, "API mutation exceeds 1 MiB.") }
        var uploadSize = 0
        if let uploadFile {
            uploadSize = try uploadFile.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            try Contract.require(uploadSize > 0 && uploadSize <= 100 * 1024 * 1024, "Processing WAV must be at most 100 MiB.")
        }
        var ticket = uploadFile == nil ? nil : uploadTicket.flatMap { $0.isUsable ? $0 : nil }
        return try await authorized(path: components.path, upload: uploadFile != nil, ticket: ticket != nil) { access in
            // Built afresh for each try: a resent upload needs a new body stream.
            var request = URLRequest(url: url)
            self.apply(access, to: &request)
            if let sent = ticket { request.setValue(sent.ticket, forHTTPHeaderField: UploadTicket.header); ticket = nil }
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            if let body {
                request.httpMethod = method; request.httpBody = body
                request.setValue("1", forHTTPHeaderField: "X-CutGood-CSRF")
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            }
            if let uploadFile {
                request.httpMethod = "PUT"
                request.setValue("1", forHTTPHeaderField: "X-CutGood-CSRF")
                request.setValue("audio/wav", forHTTPHeaderField: "Content-Type")
                request.setValue(String(uploadSize), forHTTPHeaderField: "Content-Length")
                request.httpBodyStream = InputStream(url: uploadFile)
            }
            try Task.checkCancellation()
            // Stream a bounded JSON response; large/unexpected payloads cannot exhaust memory.
            let (bytes, response) = try await self.session.bytes(for: request)
            guard let http = response as? HTTPURLResponse else { throw APIError(status: 0, code: "invalid_response") }
            guard (200..<300).contains(http.statusCode) else {
                var data = Data()
                for try await byte in bytes { if data.count >= 16_384 { break }; data.append(byte) }
                let detail = try? JSONDecoder().decode(ErrorEnvelope.self, from: data).error
                throw APIError(status: http.statusCode, code: detail?.code ?? "request_failed", message: detail?.message, path: url.path)
            }
            try Contract.require(http.mimeType == "application/json", "Expected API JSON. Complete native sign-in before continuing.")
            var data = Data()
            for try await byte in bytes { try Contract.require(data.count < 32 * 1024 * 1024, "API response exceeds 32 MiB."); data.append(byte) }
            return try JSONDecoder().decode(T.self, from: data)
        }
    }

    /// A token from the provider, checked for shape. `forceRefresh` skips any cached token.
    private func accessToken(forceRefresh: Bool) async throws -> String {
        let access = try await token(forceRefresh)
        try Contract.require(!access.isEmpty && access.utf8.count <= 16_384 && access.range(of: "^[A-Za-z0-9_.-]+$", options: .regularExpression) != nil, "A valid native session is required.")
        return access
    }

    private func apply(_ access: String, to request: inout URLRequest) {
        switch authentication {
        case .legacyAccessCookie: request.setValue("CF_Authorization=\(access)", forHTTPHeaderField: "Cookie")
        case .oauthBearer: request.setValue("Bearer \(access)", forHTTPHeaderField: "Authorization")
        }
    }

    /// One authenticated exchange: `send` gets a token fetched right before it runs. A 401 is
    /// sent once more with a forced fresh token. The API rejects a credential in middleware,
    /// before any handler runs, so the refused try changed nothing on the server and the same
    /// request (same idempotency keys, same single PUT) cannot be applied twice.
    ///
    /// Uploads differ. api.cutgood.org answers an upload only once the whole body has arrived
    /// (a 401 comes back after the last byte, not the first), so the token must still be valid
    /// when the upload ends, minutes after it was fetched on a slow connection. An upload
    /// therefore always starts with a newly minted token, never a cached one that may have
    /// seconds left. And it is not resent blindly: a token that expired while the body was
    /// still sending would expire again on a second try that takes as long. It is resent only
    /// when the fresh token clearly outlives the time the first try took; otherwise it fails
    /// as `APIError.uploadOutlastedToken`, which is not a sign-in problem.
    ///
    /// An upload with a ticket (`ticket`) still starts with a fresh token and keeps all of the
    /// above: the ticket only lets the server accept it after that token has run out. A 401 means
    /// the server refused the ticket as well, and the bearer handling here applies unchanged.
    func authorized<R>(path: String, upload: Bool = false, ticket: Bool = false, _ send: (String) async throws -> R) async throws -> R {
        let first = try await accessToken(forceRefresh: upload)
        let started = Date()
        if upload { APIAuthLog.uploadStarted(path: path, tokenLife: JWTClaims.expiry(of: first).map { $0.timeIntervalSince(started) }, ticket: ticket) }
        do {
            let result = try await send(first)
            if upload { APIAuthLog.uploadFinished(path: path, elapsed: Date().timeIntervalSince(started)) }
            return result
        } catch let refused as APIError where refused.status == 401 {
            let elapsed = Date().timeIntervalSince(started)
            let expiredInFlight = JWTClaims.expiry(of: first).map { $0 <= Date() } ?? false
            APIAuthLog.unauthorized(path: path, code: refused.code, upload: upload, elapsed: elapsed, expiredInFlight: expiredInFlight, ticket: ticket)
            let fresh: String
            do {
                fresh = try await accessToken(forceRefresh: true)
                APIAuthLog.forcedRefresh(succeeded: true)
            } catch {
                // No fresh token: report the 401, so the app asks Clerk whether the session is alive.
                APIAuthLog.forcedRefresh(succeeded: false)
                throw refused
            }
            if upload && expiredInFlight {
                let lifetime = JWTClaims.expiry(of: fresh).map { $0.timeIntervalSinceNow } ?? 0
                guard elapsed * 1.25 + 2 < lifetime else {
                    APIAuthLog.uploadOutlastedToken(elapsed: elapsed, lifetime: lifetime)
                    throw APIError(status: 401, code: APIError.uploadOutlastedToken, path: path)
                }
            }
            do {
                return try await send(fresh)
            } catch let again as APIError where again.status == 401 {
                APIAuthLog.unauthorizedAfterRefresh(path: path, code: again.code)
                throw again
            }
        }
    }
}
private final class NoRedirect: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
}

// MARK: - Motion graphics

// MARK: - Token diagnostics

/// Reads a JWT's `exp` without verifying it: only to tell whether a token the API refused had
/// already expired on this Mac's clock. Never trusted for anything else.
enum JWTClaims {
    static func expiry(of jwt: String) -> Date? {
        let parts = jwt.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3 else { return nil }
        var base64 = parts[1].replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        base64 += String(repeating: "=", count: (4 - base64.count % 4) % 4)
        guard let data = Data(base64Encoded: base64),
              let claims = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let exp = (claims["exp"] as? NSNumber)?.doubleValue, exp.isFinite else { return nil }
        return Date(timeIntervalSince1970: exp)
    }
}

/// The API client's side of the `NativeClerk` log (the app's sign-in category), for
/// `log show --predicate 'category == "NativeClerk"'`. Paths, codes and timings only; never a token.
enum APIAuthLog {
    #if canImport(os)
    private static let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "org.cutgood", category: "NativeClerk")
    #endif
    static func unauthorized(path: String, code: String, upload: Bool, elapsed: TimeInterval, expiredInFlight: Bool, ticket: Bool = false) {
        #if canImport(os)
        logger.notice("stage=api_401 path=\(path, privacy: .public) code=\(code, privacy: .public) upload=\(upload, privacy: .public) upload_ticket_sent=\(ticket, privacy: .public) elapsed_s=\(Int(elapsed), privacy: .public) token_expired_in_flight=\(expiredInFlight, privacy: .public)")
        #endif
    }
    /// `ticket` says only whether an upload ticket was sent; the ticket itself is never logged.
    static func uploadStarted(path: String, tokenLife: TimeInterval?, ticket: Bool = false) {
        #if canImport(os)
        logger.notice("stage=upload_started path=\(path, privacy: .public) token_life_s=\(tokenLife.map { String(Int($0)) } ?? "unknown", privacy: .public) upload_ticket=\(ticket, privacy: .public)")
        #endif
    }
    static func uploadFinished(path: String, elapsed: TimeInterval) {
        #if canImport(os)
        logger.notice("stage=upload_finished path=\(path, privacy: .public) elapsed_s=\(Int(elapsed), privacy: .public)")
        #endif
    }
    static func forcedRefresh(succeeded: Bool) {
        #if canImport(os)
        logger.notice("stage=api_401_forced_refresh ok=\(succeeded, privacy: .public)")
        #endif
    }
    static func unauthorizedAfterRefresh(path: String, code: String) {
        #if canImport(os)
        logger.error("stage=api_401_after_refresh path=\(path, privacy: .public) code=\(code, privacy: .public)")
        #endif
    }
    static func uploadOutlastedToken(elapsed: TimeInterval, lifetime: TimeInterval) {
        #if canImport(os)
        logger.error("stage=upload_outlasted_token elapsed_s=\(Int(elapsed), privacy: .public) fresh_token_life_s=\(Int(lifetime), privacy: .public)")
        #endif
    }
}
