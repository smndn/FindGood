import Foundation
import Darwin

/// What a token may do on the base. `admin` may do everything.
public enum VaultScope: String, Codable, CaseIterable, Comparable, Sendable {
    /// Search, clips, sheets, transcripts, routes, libraries, jobs, changes.
    case read
    /// Browse copies (`/preview`).
    case preview
    /// Original files and exports of them.
    case original
    /// File new footage in (intake, trip uploads).
    case intake
    /// Suggest tags, review and rating, and record a use. Never decides anything.
    case suggest
    /// Sync a mirror drive's journal (`POST /v1/journal`): Simon's own ratings, reviews and tags made on another Mac, and
    /// that Mac's own drive's copies. Only FindGood on Simon's Macs: a pairing gives it only when the device asks for it.
    case mirror
    /// Tokens, pairing codes, backup and everything else.
    case admin

    public static func < (a: VaultScope, b: VaultScope) -> Bool { allCases.firstIndex(of: a)! < allCases.firstIndex(of: b)! }

    /// `read,preview` → scopes; nil when a word isn't one.
    public static func parse(_ text: String) -> [VaultScope]? {
        let words = text.split(whereSeparator: { $0 == "," || $0 == " " }).map { $0.lowercased() }
        let scopes = words.compactMap(VaultScope.init(rawValue:))
        return scopes.count == words.count && !scopes.isEmpty ? Array(Set(scopes)).sorted() : nil
    }
}

/// The base's tokens, kept as JSON in FindGood's Application Support (`vault-tokens.json`): each with a name and scopes,
/// stored only as the SHA-256 of the token, so the file never holds one that works. Pairing codes live there too
/// (hashed, 10 minutes, single use), so `findgood pair-code` and a running `findgood serve` share them.
///
/// **How a token may be presented** (docs/API.md, "Signed requests"): every token may sign its requests
/// (`FindGood-HMAC`, `VaultRequestSignature`), so it never travels. Only a token made for an outside app (CutGood,
/// PilotGood, an agent), `kind: app`, may also be sent as it is (`Authorization: Bearer`). A FindGood device's token
/// (`kind: device`, what pairing makes, and every token from before kinds existed) is **never** taken as Bearer: if it
/// ever crossed a network as it is, whoever saw it could sign receipts with it.
public final class VaultTokens: @unchecked Sendable {
    /// Who a token is for, which decides how it may be presented.
    public enum Kind: String, Codable, CaseIterable, Sendable {
        /// FindGood on one of Simon's Macs: signs every request; never accepted as Bearer.
        case device
        /// An outside app or agent: may sign, and may also send the token itself as Bearer (until it signs).
        case app
    }

    public struct Token: Codable, Equatable, Sendable {
        public var id: String
        public var name: String
        public var scopes: [VaultScope]
        /// Nil: made before kinds existed, and taken as `device` (must sign).
        public var kind: Kind?
        /// SHA-256 (hex) of the token itself.
        public var hash: String
        public var created: Date
        public var lastUsed: Date?
        /// The mirror drive (`VaultLocation.id`) this token's device keeps: set the first time it syncs a journal naming
        /// one, then the only drive its journals may rename, evict or add on, until an admin rebinds it (docs/VAULT.md).
        public var locationId: String?
        /// The Mac (`VaultDevice.id`, `dev_…`) this token speaks for: set by the first journal it sends, then the only device
        /// id its journals may name, until an admin rebinds it.
        public var deviceId: String?
        /// Made before FindGood stopped sending a Mac's pass across the network (round 3's signed requests; such a token
        /// has no `kind`), so it may have been seen on the way: it can do nothing but be replaced. Every signed call with
        /// it is refused (`legacyRefusal`) but the hello, which proves the base, and the base signs no receipt with it,
        /// until the Mac is paired again. Set when the tokens file is read.
        public var legacy: Bool?
        public var isLegacy: Bool { legacy == true }
        public func allows(_ scope: VaultScope) -> Bool { scopes.contains(.admin) || scopes.contains(scope) }
        /// `kind`, with a token from before kinds counted as a device's.
        public var effectiveKind: Kind { kind ?? .device }
        /// Only an app's token may be sent as Bearer.
        public var mayUseBearer: Bool { effectiveKind == .app }
    }

    /// The parts of a request a signature covers, as the base received them.
    public struct SignedRequest: Sendable {
        public var method: String
        /// The path and query as they came on the request line.
        public var target: String
        /// The body's SHA-256 (hex) as the request declared it (`X-Content-SHA256`, a chunk's `X-Chunk-SHA256`), or
        /// SHA-256 of nothing for a request without a body; nil when a body came without one.
        public var bodySHA256: String?
        /// The request's headers as they arrived (names lowercased): the ones a signature covers are taken from these
        /// (`VaultRequestSignature.signedHeaders`), so one added or changed on the way never checks.
        public var headers: [String: String]
        public var now: Date
        public init(method: String, target: String, bodySHA256: String?, headers: [String: String] = [:], now: Date = Date()) {
            self.method = method; self.target = target; self.bodySHA256 = bodySHA256; self.headers = headers; self.now = now
        }
    }

    struct PairCode: Codable, Equatable {
        var hash: String
        var name: String
        var scopes: [VaultScope]
        var expires: Date
        /// Who the code is for, said when it was made: only a code made for a Mac (`device`) makes a device's token and
        /// can give `mirror`. Nil (a code from before codes said) counts as an app's.
        var kind: Kind?
        var effectiveKind: Kind { kind ?? .app }
    }

    struct File: Codable, Equatable {
        var schema = "findgood.vault-tokens.v1"
        var tokens: [Token] = []
        var pairCodes: [PairCode] = []
    }

    /// How long a pairing code works.
    public static let codeLifetime: TimeInterval = 10 * 60

    /// Wrong pairing codes over the network slow down, never cancel anything: a stranger on the LAN posting junk codes
    /// can't kill the code Simon just made (only the base itself cancels codes: Settings, or `findgood` with the tokens
    /// file). Each address gets `freeTries` wrong codes, then waits longer after each (5 s, 10 s, 20 s … up to five
    /// minutes), right codes too; and past `perMinute` wrong codes in a minute from everywhere, every address waits out
    /// the minute. So a code's ten minutes allow a few hundred guesses at most, of a million.
    final class PairingThrottle: @unchecked Sendable {
        static let freeTries = 5
        static let perMinute = 30
        static let longestWait: TimeInterval = 5 * 60
        private struct Source { var wrong = 0; var until = Date.distantPast }
        private let lock = NSLock()
        private var sources: [String: Source] = [:]
        private var minute = Date.distantPast
        private var wrongThisMinute = 0

        /// 429 in plain words when `source` must wait now.
        func refusal(_ source: String, now: Date) -> VaultError? {
            lock.withLock {
                if now.timeIntervalSince(minute) >= 60 { minute = now; wrongThisMinute = 0 }
                let wait = max(sources[source].map { $0.until.timeIntervalSince(now) } ?? 0,
                               wrongThisMinute >= Self.perMinute ? 60 - now.timeIntervalSince(minute) : 0)
                guard wait > 0 else { return nil }
                return .tooMany("Too many wrong codes were tried. Wait \(Int(wait.rounded(.up))) seconds, then try again with the code shown on the base.")
            }
        }

        func wrong(_ source: String, now: Date) {
            lock.withLock {
                if now.timeIntervalSince(minute) >= 60 { minute = now; wrongThisMinute = 0 }
                wrongThisMinute += 1
                var entry = sources[source] ?? Source()
                entry.wrong += 1
                if entry.wrong >= Self.freeTries {
                    entry.until = now.addingTimeInterval(min(Self.longestWait, 5 * pow(2, Double(entry.wrong - Self.freeTries))))
                }
                sources[source] = entry
                // Forget addresses that have waited out their time and tried nothing since (bounded however many try).
                if sources.count > 4096 { sources = sources.filter { $0.value.until > now } }
            }
        }

        func right(_ source: String) { _ = lock.withLock { sources.removeValue(forKey: source) } }
    }

    let throttle = PairingThrottle()

    public let url: URL
    private let lock = NSLock()
    private var cached: (file: File, stamp: Stamp?)?
    /// Nonces of signed requests taken lately, kept beside the tokens file (`vault-tokens.json.nonces`), so a request
    /// sent again is refused after a restart too, and by another server sharing these tokens.
    let nonces: VaultNonceBook

    /// What the tokens file is on disk now: a new one (written by this process or another) always has a new inode.
    private struct Stamp: Equatable {
        var inode: UInt64
        var size: Int64
        var modified: timespec
        static func == (a: Stamp, b: Stamp) -> Bool {
            a.inode == b.inode && a.size == b.size && a.modified.tv_sec == b.modified.tv_sec && a.modified.tv_nsec == b.modified.tv_nsec
        }
        init?(_ path: String) {
            var info = stat()
            guard stat(path, &info) == 0 else { return nil }
            inode = UInt64(info.st_ino); size = Int64(info.st_size); modified = info.st_mtimespec
        }
    }

    public init(url: URL) {
        self.url = url
        nonces = VaultNonceBook(url: URL(fileURLWithPath: url.path + ".nonces"))
    }

    /// `~/Library/Application Support/FindGood/vault-tokens.json`.
    public static var defaultURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("FindGood", isDirectory: true).appendingPathComponent("vault-tokens.json")
    }

    // MARK: Tokens

    /// A new token: the secret is returned once and never kept. `kind`: `app` (the default, for `findgood tokens add`:
    /// CutGood, PilotGood, an agent) may be sent as Bearer; `device` must sign every request.
    public func add(name: String, scopes: [VaultScope], kind: Kind = .app) throws -> (secret: String, token: Token) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw VaultError.badRequest("Give the token a name (the Mac or app it's for).") }
        guard !scopes.isEmpty else { throw VaultError.badRequest("Give the token at least one scope.") }
        let secret = Self.makeSecret()
        let token = Token(id: VaultID.make("tok"), name: name, scopes: Array(Set(scopes)).sorted(), kind: kind, hash: Self.hash(secret), created: Date())
        try change { $0.tokens.append(token) }
        return (secret, token)
    }

    public func list() -> [Token] { lock.withLock { load() }.tokens }

    /// Revokes by id or name. Returns how many went.
    @discardableResult
    public func revoke(_ idOrName: String) throws -> Int {
        var removed = 0
        try change { file in
            let before = file.tokens.count
            file.tokens.removeAll { $0.id == idOrName || $0.name == idOrName }
            removed = before - file.tokens.count
        }
        return removed
    }

    /// The token this secret is, or nil. Notes when it was last used (at most once a minute, so reads stay reads).
    public func check(_ secret: String) -> Token? {
        let hash = Self.hash(secret)
        let found: Token? = lock.withLock {
            load().tokens.first { Self.same($0.hash, hash) }
        }
        return found.map(noteUsed)
    }

    /// The token with this id, or nil.
    public func token(id: String) -> Token? { list().first { $0.id == id } }

    /// Notes when `token` was last used (at most once a minute, so reads stay reads).
    private func noteUsed(_ token: Token) -> Token {
        var token = token
        if (token.lastUsed.map { Date().timeIntervalSince($0) > 60 } ?? true) {
            token.lastUsed = Date()
            try? change { file in
                if let at = file.tokens.firstIndex(where: { $0.id == token.id }) { file.tokens[at].lastUsed = token.lastUsed }
            }
        }
        return token
    }

    /// The token a request's `Authorization` speaks for, by the rule above: a signature (`FindGood-HMAC`, checked against
    /// `request`) for any token, or `Bearer <token>` for an app's token only. 401 without one, or with one that doesn't
    /// work, is off the clock, was seen before, or is a device's token sent as it is; 403 without the scope.
    public func authorize(_ header: String?, scope: VaultScope, request: SignedRequest? = nil) -> Result<Token, VaultError> {
        authenticate(header, scope: scope, request: request).result
    }

    /// As `authorize`, and `answerKey` too: set whenever the request's signature checked (even when it is refused after
    /// that: off the clock, seen before, without the scope), so the base signs its answer (`VaultAnswerKey`). Nil for
    /// Bearer, and for a signature that doesn't check: nothing proves who sent those.
    public func authenticate(_ header: String?, scope: VaultScope, request: SignedRequest? = nil) -> (result: Result<Token, VaultError>, answerKey: VaultAnswerKey?) {
        guard let header else { return (.failure(.unauthorized()), nil) }
        let token: Token
        var answerKey: VaultAnswerKey?
        if header.lowercased().hasPrefix("bearer ") {
            let secret = header.dropFirst(7).trimmingCharacters(in: .whitespaces)
            // Looked up without noting a use: a pass refused here wasn't used, and `tokens list` mustn't say it was.
            let hash = Self.hash(secret)
            guard let found = lock.withLock({ load().tokens.first { Self.same($0.hash, hash) } }) else {
                return (.failure(.unauthorized("That token doesn't work here: it was revoked, or is for another base.")), nil)
            }
            guard found.mayUseBearer else {
                return (.failure(.unauthorized("“\(found.name)” is FindGood on a Mac, which signs every request and never sends its pass as it is, "
                    + "so a Bearer token for it is refused. If it was sent like this, remove it on the base and pair that Mac again.")), nil)
            }
            token = noteUsed(found)
        } else if let signature = VaultRequestSignature.parse(header) {
            guard let request else { return (.failure(.unauthorized("This base can't check a signed request here.")), nil) }
            let (result, key) = verify(signature, request)
            answerKey = key.map { VaultAnswerKey(key: $0, nonce: signature.nonce) }
            switch result {
            case .success(let found):
                // A pass from before signing may have been seen on the way: it can do nothing but be replaced (its Mac
                // proves the base with a hello, then pairs again). Signed, so the Mac shows these words; not noted as used.
                guard !found.isLegacy else { return (.failure(Self.legacyRefusal), answerKey) }
                token = noteUsed(found)
            case .failure(let error): return (.failure(error), answerKey)
            }
        } else if VaultRequestSignature.isSigned(header) {
            return (.failure(.unauthorized("That request's signature couldn't be read: it needs id, ts, nonce and sig.")), nil)
        } else {
            return (.failure(.unauthorized()), nil)
        }
        guard token.allows(scope) else {
            return (.failure(.forbidden("The token “\(token.name)” can't do that: it needs the \(scope.rawValue) scope, and has \(token.scopes.map(\.rawValue).joined(separator: ", ")).")),
                    answerKey)
        }
        return (.success(token), answerKey)
    }

    /// A signed request: its token by id, its signature made with that token's key over exactly this request, its time
    /// within `VaultRequestSignature.window` of this Mac's clock, and its nonce not seen in the last
    /// `VaultRequestSignature.nonceMemory`. The nonce is remembered only once all of that checks. The key comes back
    /// whenever the signature checked (the base signs its answer with it, a refusal too).
    private func verify(_ signature: VaultRequestSignature, _ request: SignedRequest) -> (Result<Token, VaultError>, Data?) {
        guard let found = token(id: signature.tokenId), let key = VaultTrust.key(hash: found.hash) else {
            return (.failure(.unauthorized("That pass doesn't work here: it was revoked, or is for another base.")), nil)
        }
        guard let body = request.bodySHA256?.lowercased(), VaultHash.isHex(body) else {
            return (.failure(.badRequest("Say the body's SHA-256 in \(VaultRequestSignature.bodyHeader) (64 hex characters): the signature covers it.")), nil)
        }
        guard signature.checks(key: key, method: request.method, target: request.target, bodySHA256: body, headers: request.headers) else {
            return (.failure(.unauthorized("That request's signature doesn't check: it was changed on the way, or signed with another pass.")), nil)
        }
        guard abs(request.now.timeIntervalSince1970 - Double(signature.ts)) <= VaultRequestSignature.window else {
            return (.failure(VaultError(status: 401, code: "clock_skew",
                                        message: "This Mac's clock and the home base's are more than 5 minutes apart, so the base refused the request. "
                                            + "Turn on Set time automatically on both (System Settings › General › Date & Time).")), key)
        }
        let outcome: VaultNonceBook.Outcome
        do { outcome = try nonces.take(tokenId: found.id, nonce: signature.nonce, ts: signature.ts, now: request.now) } catch {
            return (.failure(VaultError.from(error)), key)
        }
        switch outcome {
        case .fresh:
            return (.success(found), key)
        case .seen:
            return (.failure(VaultError(status: 401, code: "replayed",
                                        message: "That request was already taken once (a copy of it was sent again), so the base refused it.")), key)
        case .tooOld:
            return (.failure(VaultError(status: 401, code: "replayed",
                                        message: "That request is older than the home base can check right now (it took a great many lately), so it refused it. Send it again.")), key)
        }
    }

    // MARK: A device's own drive

    /// What `claimLocation` decided.
    public enum LocationClaim: Equatable, Sendable {
        /// The token's drive is this one (just bound, or bound before).
        case bound(String)
        /// Not this token's to speak for; plain words.
        case refused(String)
    }

    /// The first time a token's device syncs naming its mirror drive, the token is bound to it; after that only that
    /// drive is its own. A drive another token holds is never taken (an admin can `rebind`).
    public func claimLocation(_ locationId: String, for tokenId: String) throws -> LocationClaim {
        // Already bound to it: nothing to write.
        if let token = list().first(where: { $0.id == tokenId }), token.locationId == locationId { return .bound(locationId) }
        var claim = LocationClaim.refused("That token was revoked.")
        try change { file in
            guard let at = file.tokens.firstIndex(where: { $0.id == tokenId }) else { return }
            let token = file.tokens[at]
            if let held = token.locationId {
                claim = held == locationId ? .bound(held)
                    : .refused("“\(token.name)” is tied to its own drive (\(held)), so it can't change \(locationId). Rebind it on the base if the drive changed.")
                return
            }
            if let other = file.tokens.first(where: { $0.id != tokenId && $0.locationId == locationId }) {
                claim = .refused("The drive \(locationId) belongs to “\(other.name)”, so “\(token.name)” can't change it.")
                return
            }
            file.tokens[at].locationId = locationId
            claim = .bound(locationId)
        }
        return claim
    }

    /// The first journal a token sends binds it to that batch's device id; after that it speaks for that Mac only. A device
    /// id another token holds is never taken (an admin can `rebindDevice`, say after this Mac was paired again).
    public func claimDevice(_ deviceId: String, for tokenId: String) throws -> LocationClaim {
        if let token = list().first(where: { $0.id == tokenId }), token.deviceId == deviceId { return .bound(deviceId) }
        var claim = LocationClaim.refused("That token was revoked.")
        try change { file in
            guard let at = file.tokens.firstIndex(where: { $0.id == tokenId }) else { return }
            let token = file.tokens[at]
            if let held = token.deviceId {
                claim = held == deviceId ? .bound(held)
                    : .refused("“\(token.name)” speaks for the Mac \(held) only, so it can't send the journal of \(deviceId). Pair that Mac on its own on the base.")
                return
            }
            if let other = file.tokens.first(where: { $0.id != tokenId && $0.deviceId == deviceId }) {
                claim = .refused("The Mac \(deviceId) is paired as “\(other.name)”, so “\(token.name)” can't send its journal. If this Mac was paired again, remove “\(other.name)” on the base.")
                return
            }
            file.tokens[at].deviceId = deviceId
            claim = .bound(deviceId)
        }
        return claim
    }

    /// An admin's choice: ties the token (by id or name) to `deviceId`, or frees it (nil) to take the next device id it
    /// sends a journal for. Another token holding that device id lets it go. Returns how many tokens were rebound.
    @discardableResult
    public func rebindDevice(_ idOrName: String, to deviceId: String?) throws -> Int {
        if let deviceId, !IngestReceiver.isSafeId(deviceId) { throw VaultError.badRequest("\(deviceId) isn't a device id (dev_…).") }
        var changed = 0
        try change { file in
            let targets = Set(file.tokens.filter { $0.id == idOrName || $0.name == idOrName }.map(\.id))
            guard !targets.isEmpty else { return }
            for i in file.tokens.indices {
                if targets.contains(file.tokens[i].id) {
                    file.tokens[i].deviceId = deviceId
                    changed += 1
                } else if let deviceId, file.tokens[i].deviceId == deviceId {
                    file.tokens[i].deviceId = nil
                }
            }
        }
        return changed
    }

    /// An admin's choice: ties the token (by id or name) to `locationId`, or frees it (nil) to take the next drive it
    /// syncs with. Another token holding that drive lets it go. Returns how many tokens were rebound.
    @discardableResult
    public func rebind(_ idOrName: String, to locationId: String?) throws -> Int {
        if let locationId, !VaultID.isValid(locationId, prefix: "loc") { throw VaultError.badRequest("\(locationId) isn't a drive id (loc_…).") }
        var changed = 0
        try change { file in
            let targets = Set(file.tokens.filter { $0.id == idOrName || $0.name == idOrName }.map(\.id))
            guard !targets.isEmpty else { return }
            for i in file.tokens.indices {
                if targets.contains(file.tokens[i].id) {
                    file.tokens[i].locationId = locationId
                    changed += 1
                } else if let locationId, file.tokens[i].locationId == locationId {
                    file.tokens[i].locationId = nil
                }
            }
        }
        return changed
    }

    // MARK: Pairing

    /// A 6-digit code, shown on the base, that a device trades once (within 10 minutes) for a token with these scopes.
    /// `kind` says who it's for, and decides the token's kind: `device` (another Mac with FindGood: it signs every
    /// request and may get `mirror`) or `app` (CutGood, PilotGood, an agent: never `mirror`). The base decides it here,
    /// never from what the device says when it pairs.
    public func makePairCode(name: String = "Paired device", scopes: [VaultScope], kind: Kind = .app, now: Date = Date()) throws -> String {
        guard !scopes.isEmpty else { throw VaultError.badRequest("Give the code at least one scope.") }
        let scopes = kind == .app ? Array(Set(scopes).subtracting([.mirror])).sorted() : Array(Set(scopes)).sorted()
        guard !scopes.isEmpty else { throw VaultError.badRequest("A code for an app can't give mirror alone: mirror is for FindGood on Simon's Macs.") }
        var code = ""
        try change { file in
            file.pairCodes.removeAll { $0.expires <= now }
            let taken = Set(file.pairCodes.map(\.hash))
            repeat { code = String(format: "%06d", Int.random(in: 0...999_999)) } while taken.contains(Self.hash(code))
            file.pairCodes.append(PairCode(hash: Self.hash(code), name: name, scopes: scopes, expires: now.addingTimeInterval(Self.codeLifetime), kind: kind))
        }
        return code
    }

    /// Stops a waiting code from working (Settings › Home base hides it). Returns whether it was waiting.
    @discardableResult
    public func cancelPairCode(_ code: String, now: Date = Date()) throws -> Bool {
        let hash = Self.hash(code.filter(\.isNumber))
        var removed = false
        try change { file in
            removed = file.pairCodes.contains { $0.expires > now && Self.same($0.hash, hash) }
            file.pairCodes.removeAll { $0.expires <= now || Self.same($0.hash, hash) }
        }
        return removed
    }

    /// Stops every waiting code from working. Returns how many were waiting.
    @discardableResult
    public func cancelPairCodes(now: Date = Date()) throws -> Int {
        var removed = 0
        try change { file in
            removed = file.pairCodes.filter { $0.expires > now }.count
            file.pairCodes = []
        }
        return removed
    }

    /// What a pairing grants: the scopes asked for (`asking`) that the code allows, or, when the device asks for nothing in
    /// particular, everything the code allows but `mirror`. A mirror's scope decides Simon's ratings and reviews, so only
    /// FindGood on his own Macs, which asks for it by name with a code made for a Mac, ever gets it. `kind` is the code's
    /// (`makePairCode`): an app's token (`kind: app`) never gets `mirror`.
    public static func granted(code: [VaultScope], asking: [VaultScope]?, kind: Kind) -> [VaultScope] {
        let allowed = kind == .app ? Set(code).subtracting([.mirror]) : Set(code)
        let wanted = asking.map(Set.init) ?? allowed.subtracting([.mirror])
        return Array(allowed.intersection(wanted)).sorted()
    }

    /// Plain words when a device says it is something other than what its code was made for (the code still works for
    /// the right one, and this doesn't count as a wrong code).
    static func wrongKind(code: Kind) -> VaultError {
        VaultError(status: 403, code: "wrong_kind", message: code == .app
            ? "That code was made for an app. To pair FindGood on a Mac, choose Add a Device › This is another Mac with FindGood on the base, and type that code."
            : "That code was made for another Mac with FindGood. For an app, choose Add a Device › This is an app on the base, and use that code.")
    }

    /// Trades a code for a new token, once, on the base itself (over the network a device proves the code instead:
    /// `pair(codeProof:…)`). `asking`: the scopes the device wants (`granted`). The token's kind is the code's; `kind`,
    /// when given, is what the device says it is, and must match.
    public func pair(code: String, deviceName: String?, asking: [VaultScope]? = nil, kind: Kind? = nil, now: Date = Date()) throws -> (secret: String, token: Token) {
        let digits = code.filter(\.isNumber)
        let wanted = Self.hash(digits)
        let made = try pair(deviceName: deviceName, asking: asking, says: kind, source: nil, now: now) { hash in digits.count == 6 && Self.same(hash, wanted) }
        return (made.secret, made.token)
    }

    /// Trades a code the device proved it knows (`VaultPairing.codeProof` over `nonce` and what it asked for) for a new
    /// token, once. Returns the code's key too (C, SHA-256 of its digits), which seals the token in the answer. `kind` is
    /// what the device said it is (nil: it didn't say); the token's kind is the code's, and a device that says otherwise
    /// is refused (`wrong_kind`). `source`: the address it came from; wrong codes from there slow it down
    /// (`PairingThrottle`, 429), and never cancel a waiting code.
    public func pair(codeProof: String, nonce: String, deviceName: String?, asking: [VaultScope]?, kind: Kind?, source: String? = nil,
                     now: Date = Date()) throws -> (secret: String, token: Token, codeKey: Data) {
        let message = VaultPairing.requestMessage(nonce: nonce, kind: kind ?? .device, scopes: asking, deviceName: deviceName)
        let proof = codeProof.lowercased()
        return try pair(deviceName: deviceName, asking: asking, says: kind, source: source ?? "unknown", now: now) { hash in
            guard let key = VaultTrust.key(hash: hash) else { return false }
            return Self.same(VaultTrust.mac(key: key, message), proof)
        }
    }

    /// The waiting code `matches` picks (by its hash: SHA-256 of the digits, hex), traded for a token of the code's kind
    /// once. `says`: the kind the device said it is, when it said. `source`: where a network pairing came from (nil: on
    /// the base itself, not slowed).
    private func pair(deviceName: String?, asking: [VaultScope]?, says: Kind?, source: String?, now: Date,
                      matches: (String) -> Bool) throws -> (secret: String, token: Token, codeKey: Data) {
        if let source, let wait = throttle.refusal(source, now: now) { throw wait }
        var result: Result<(String, Token, Data), VaultError> = .failure(.forbidden("That code doesn't work. Make a new one on the base."))
        try change { file in
            file.pairCodes.removeAll { $0.expires <= now }
            guard let at = file.pairCodes.firstIndex(where: { matches($0.hash) }), let codeKey = VaultTrust.key(hash: file.pairCodes[at].hash) else {
                if let source { throttle.wrong(source, now: now) }
                return
            }
            if let source { throttle.right(source) }
            let pairing = file.pairCodes[at]
            let kind = pairing.effectiveKind
            if let says, says != kind {
                // The right code for the wrong thing: kept for the one it was made for.
                result = .failure(Self.wrongKind(code: kind))
                return
            }
            let scopes = Self.granted(code: pairing.scopes, asking: asking, kind: kind)
            guard !scopes.isEmpty else {
                result = .failure(.forbidden("That code doesn't let a device do what this one asked for. Make a new one on the base."))
                return
            }
            file.pairCodes.remove(at: at)
            let secret = Self.makeSecret()
            let name = deviceName?.trimmingCharacters(in: .whitespacesAndNewlines).vaultNonEmpty ?? pairing.name
            let token = Token(id: VaultID.make("tok"), name: name, scopes: scopes, kind: kind, hash: Self.hash(secret), created: now)
            file.tokens.append(token)
            result = .success((secret, token, codeKey))
        }
        return try result.get()
    }

    // MARK: The file

    private func load() -> File {
        let stamp = Stamp(url.path)
        if let cached, cached.stamp == stamp, stamp != nil { return cached.file }
        var file = (try? Data(contentsOf: url)).flatMap { try? VaultJSON.decoder.decode(File.self, from: $0) } ?? File()
        // A token with no kind was made before signed requests, when a Mac's pass crossed the network as it was: it's
        // marked legacy (kept so on the next write).
        for i in file.tokens.indices where file.tokens[i].kind == nil && file.tokens[i].legacy == nil { file.tokens[i].legacy = true }
        cached = (file, stamp)
        return file
    }

    /// Words for a Mac whose pass is legacy (`Token.isLegacy`), shown as they are on the Mac (the refusal is signed).
    public static let legacyWords = "Pair this Mac again: its pass is from before FindGood stopped sending it."
    /// Every signed call with a legacy pass, whatever its scope (only `hello` and `pair`, which take no pass, still work).
    public static let legacyRefusal = VaultError(status: 403, code: "legacy_pass", message: legacyWords)

    /// Reads the file fresh, changes it and writes it back, holding an exclusive `flock` on `vault-tokens.json.lock`
    /// beside it: the app's base, `findgood serve` and `findgood tokens` / `pair-code` change it one at a time, so a
    /// revoke, a new token or a new code is never written over by another process's older copy.
    private func change(_ body: (inout File) throws -> Void) throws {
        try lock.withLock {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try withFileLock {
                cached = nil
                if FileManager.default.fileExists(atPath: url.path), (try? Data(contentsOf: url)).flatMap({ try? VaultJSON.decoder.decode(File.self, from: $0) }) == nil {
                    throw VaultError.internal("\(url.path) can't be read, so it was left alone.")
                }
                var file = load()
                try body(&file)
                let encoder = VaultJSON.encoder
                encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                try Self.writePrivately(try encoder.encode(file), to: url)
                cached = nil
            }
        }
    }

    /// Writes `data` to a scratch file beside `url` that is this user's alone (0600) from the moment it exists, flushed,
    /// then renamed over `url`: the tokens file is never, even for an instant, readable by another user (it holds the
    /// pairing codes' hashes, which are quick to reverse).
    static func writePrivately(_ data: Data, to url: URL) throws {
        let scratch = url.deletingLastPathComponent().appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString).tmp")
        let fd = Darwin.open(scratch.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw VaultError.internal("FindGood couldn't write \(url.lastPathComponent): \(String(cString: strerror(errno))).") }
        var renamed = false
        defer { if !renamed { unlink(scratch.path) } }
        do {
            defer { Darwin.close(fd) }
            // The mode asked for is narrowed by the umask, never widened; say it outright all the same.
            guard fchmod(fd, 0o600) == 0 else { throw VaultError.internal("FindGood couldn't keep \(url.lastPathComponent) private.") }
            try data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
                var done = 0
                while done < bytes.count {
                    let wrote = Darwin.write(fd, bytes.baseAddress! + done, bytes.count - done)
                    if wrote < 0 {
                        if errno == EINTR { continue }
                        throw VaultError.internal("FindGood couldn't write \(url.lastPathComponent): \(String(cString: strerror(errno))).")
                    }
                    done += wrote
                }
            }
            guard fsync(fd) == 0 else { throw VaultError.internal("FindGood couldn't save \(url.lastPathComponent).") }
        }
        guard rename(scratch.path, url.path) == 0 else {
            throw VaultError.internal("FindGood couldn't save \(url.lastPathComponent): \(String(cString: strerror(errno))).")
        }
        renamed = true
    }

    /// `body` while holding an exclusive `flock` on `<tokens file>.lock` (made private to this user). Another process
    /// doing the same waits.
    private func withFileLock<T>(_ body: () throws -> T) throws -> T {
        let path = url.path + ".lock"
        let fd = Darwin.open(path, O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw VaultError.internal("FindGood couldn't lock \(url.lastPathComponent): \(String(cString: strerror(errno))).") }
        defer { Darwin.close(fd) }
        while flock(fd, LOCK_EX) != 0 {
            guard errno == EINTR else { throw VaultError.internal("FindGood couldn't lock \(url.lastPathComponent).") }
        }
        defer { flock(fd, LOCK_UN) }
        return try body()
    }

    static func makeSecret() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        for i in bytes.indices { bytes[i] = UInt8.random(in: 0...255) }   // SystemRandomNumberGenerator: the kernel's CSPRNG
        return "fgt_" + VaultID.base32(bytes)
    }

    static func hash(_ secret: String) -> String { ContentHash.sha256(Data(secret.utf8)) }

    /// Compares two hashes in time that doesn't depend on where they differ.
    static func same(_ a: String, _ b: String) -> Bool {
        let (x, y) = (Array(a.utf8), Array(b.utf8))
        guard x.count == y.count else { return false }
        return zip(x, y).reduce(UInt8(0)) { $0 | ($1.0 ^ $1.1) } == 0
    }
}
