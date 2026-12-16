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
public final class VaultTokens: @unchecked Sendable {
    public struct Token: Codable, Equatable, Sendable {
        public var id: String
        public var name: String
        public var scopes: [VaultScope]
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
        public func allows(_ scope: VaultScope) -> Bool { scopes.contains(.admin) || scopes.contains(scope) }
    }

    struct PairCode: Codable, Equatable {
        var hash: String
        var name: String
        var scopes: [VaultScope]
        var expires: Date
    }

    struct File: Codable, Equatable {
        var schema = "findgood.vault-tokens.v1"
        var tokens: [Token] = []
        var pairCodes: [PairCode] = []
        /// Wrong codes tried since the last good one: past `maxWrongCodes` every waiting code is dropped.
        var wrongCodes = 0
    }

    /// How long a pairing code works.
    public static let codeLifetime: TimeInterval = 10 * 60
    /// Wrong pairing codes before every waiting code stops working (a million codes can't be tried in ten).
    public static let maxWrongCodes = 10

    public let url: URL
    private let lock = NSLock()
    private var cached: (file: File, stamp: Stamp?)?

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

    public init(url: URL) { self.url = url }

    /// `~/Library/Application Support/FindGood/vault-tokens.json`.
    public static var defaultURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("FindGood", isDirectory: true).appendingPathComponent("vault-tokens.json")
    }

    // MARK: Tokens

    /// A new token: the secret is returned once and never kept.
    public func add(name: String, scopes: [VaultScope]) throws -> (secret: String, token: Token) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw VaultError.badRequest("Give the token a name (the Mac or app it's for).") }
        guard !scopes.isEmpty else { throw VaultError.badRequest("Give the token at least one scope.") }
        let secret = Self.makeSecret()
        let token = Token(id: VaultID.make("tok"), name: name, scopes: Array(Set(scopes)).sorted(), hash: Self.hash(secret), created: Date())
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
        guard var token = found else { return nil }
        if (token.lastUsed.map { Date().timeIntervalSince($0) > 60 } ?? true) {
            token.lastUsed = Date()
            try? change { file in
                if let at = file.tokens.firstIndex(where: { $0.id == token.id }) { file.tokens[at].lastUsed = token.lastUsed }
            }
        }
        return token
    }

    /// The token from `Authorization: Bearer …`: 401 without one or with one that doesn't work, 403 without the scope.
    public func authorize(_ header: String?, scope: VaultScope) -> Result<Token, VaultError> {
        guard let header, header.lowercased().hasPrefix("bearer ") else { return .failure(.unauthorized()) }
        let secret = header.dropFirst(7).trimmingCharacters(in: .whitespaces)
        guard let token = check(secret) else { return .failure(.unauthorized("That token doesn't work here: it was revoked, or is for another base.")) }
        guard token.allows(scope) else {
            return .failure(.forbidden("The token “\(token.name)” can't do that: it needs the \(scope.rawValue) scope, and has \(token.scopes.map(\.rawValue).joined(separator: ", ")))."))
        }
        return .success(token)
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
    public func makePairCode(name: String = "Paired device", scopes: [VaultScope], now: Date = Date()) throws -> String {
        guard !scopes.isEmpty else { throw VaultError.badRequest("Give the code at least one scope.") }
        var code = ""
        try change { file in
            file.pairCodes.removeAll { $0.expires <= now }
            let taken = Set(file.pairCodes.map(\.hash))
            repeat { code = String(format: "%06d", Int.random(in: 0...999_999)) } while taken.contains(Self.hash(code))
            file.pairCodes.append(PairCode(hash: Self.hash(code), name: name, scopes: Array(Set(scopes)).sorted(), expires: now.addingTimeInterval(Self.codeLifetime)))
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
    /// FindGood on his own Macs, which asks for it by name, ever gets it; an app like CutGood pairing with the same code
    /// doesn't.
    public static func granted(code: [VaultScope], asking: [VaultScope]?) -> [VaultScope] {
        let allowed = Set(code)
        let wanted = asking.map(Set.init) ?? allowed.subtracting([.mirror])
        return Array(allowed.intersection(wanted)).sorted()
    }

    /// Trades a code for a new token, once. Wrong codes count: after `maxWrongCodes` every waiting code is dropped.
    /// `asking`: the scopes the device wants (`granted`).
    public func pair(code: String, deviceName: String?, asking: [VaultScope]? = nil, now: Date = Date()) throws -> (secret: String, token: Token) {
        let digits = code.filter(\.isNumber)
        var result: Result<(String, Token), VaultError> = .failure(.forbidden("That code doesn't work. Make a new one on the base."))
        try change { file in
            file.pairCodes.removeAll { $0.expires <= now }
            guard digits.count == 6, let at = file.pairCodes.firstIndex(where: { Self.same($0.hash, Self.hash(digits)) }) else {
                file.wrongCodes += 1
                if file.wrongCodes >= Self.maxWrongCodes {
                    file.pairCodes = []
                    file.wrongCodes = 0
                    result = .failure(.tooMany("Too many wrong codes: every waiting code was cancelled. Make a new one on the base."))
                }
                return
            }
            let pairing = file.pairCodes[at]
            let scopes = Self.granted(code: pairing.scopes, asking: asking)
            guard !scopes.isEmpty else {
                result = .failure(.forbidden("That code doesn't let a device do what this one asked for. Make a new one on the base."))
                return
            }
            file.pairCodes.remove(at: at)
            file.wrongCodes = 0
            let secret = Self.makeSecret()
            let name = deviceName?.trimmingCharacters(in: .whitespacesAndNewlines).vaultNonEmpty ?? pairing.name
            let token = Token(id: VaultID.make("tok"), name: name, scopes: scopes, hash: Self.hash(secret), created: now)
            file.tokens.append(token)
            result = .success((secret, token))
        }
        return try result.get()
    }

    // MARK: The file

    private func load() -> File {
        let stamp = Stamp(url.path)
        if let cached, cached.stamp == stamp, stamp != nil { return cached.file }
        let file = (try? Data(contentsOf: url)).flatMap { try? VaultJSON.decoder.decode(File.self, from: $0) } ?? File()
        cached = (file, stamp)
        return file
    }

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
