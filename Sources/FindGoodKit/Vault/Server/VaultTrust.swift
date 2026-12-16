import Foundation
import CryptoKit

/// How a paired Mac knows the base it talks to is its own, and that a receipt came from it (docs/API.md, "Trust").
///
/// The base keeps only the SHA-256 of each token (`VaultTokens.Token.hash`); the device keeps the token. That digest, K,
/// is a key both hold and nobody else does, and the token itself never crosses the network after pairing:
///
/// - **Signed requests.** Every call is signed with K (`VaultRequestSignature`), never sent with the token, so
///   something that sees a request learns nothing it can sign with.
/// - **Hello.** Before a client sends anything to a base it hasn't proved on this network lately, it sends
///   `POST /v1/hello {nonce, keyId}`. The base answers `{baseId, tokenId, proof}`, where `proof` is
///   HMAC-SHA256(K, `findgood-hello-v2 \n nonce \n baseId \n tokenId`). A Mac that merely answers at the typed address
///   (another device holding `studio.local` on hotel Wi-Fi) can't make it, so nothing is sent to it. (A relay that passes
///   the hello on to the real base is proved with it, and then sees requests and answers in plain HTTP; it can't change
///   either, below.)
/// - **Signed answers.** The base signs each answer to a signed request (`VaultAnswerSignature`), and a client takes no
///   answer it didn't sign for that request (`VaultBaseProof.accept`): a relay can't make up or change the change feed,
///   a job, a receipt or a download.
/// - **No redirects.** A redirect is never followed (`VaultHTTP`): that's how an impostor would pass a hello on.
/// - **Pinning.** At pairing the base says its `baseId`; the client keeps it and refuses a base that says another.
/// - **Signed receipts.** Each `ArrivalReceipt` the base sends is signed (HMAC-SHA256 over its canonical JSON) with the
///   uploading token's K; `ClearanceBook` keeps only receipts whose signature checks, so nothing but the base can say
///   footage arrived.
public enum VaultTrust {
    /// The key a token gives: SHA-256 of the token's text (the 32 bytes the base keeps as `hash`).
    public static func key(token: String) -> Data { Data(SHA256.hash(data: Data(token.utf8))) }

    /// The same key from the base's side: a token's stored `hash` (hex).
    static func key(hash hex: String) -> Data? { data(hex: hex) }

    /// Names a key without giving it away: SHA-256 of the key, hex. Sent with a hello so the base knows which token's key
    /// to prove (the token itself is never sent before the base has proved itself).
    public static func keyId(key: Data) -> String { hex(Data(SHA256.hash(data: key))) }

    /// HMAC-SHA256 of `message` under `key`, hex.
    public static func mac(key: Data, _ message: Data) -> String {
        hex(Data(HMAC<SHA256>.authenticationCode(for: message, using: SymmetricKey(data: key))))
    }

    /// The hello's proof: HMAC(K, `findgood-hello-v2 \n nonce \n baseId \n tokenId`). It speaks for the base's id and the
    /// token's id too, so neither can be swapped on the way.
    public static func proof(key: Data, nonce: String, baseId: String, tokenId: String) -> String {
        mac(key: key, Data("findgood-hello-v2\n\(nonce)\n\(baseId)\n\(tokenId)".utf8))
    }

    /// 32 random bytes, hex.
    public static func makeNonce() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        for i in bytes.indices { bytes[i] = UInt8.random(in: 0...255) }   // SystemRandomNumberGenerator: the kernel's CSPRNG
        return hex(Data(bytes))
    }

    /// A nonce is 32 to 128 lowercase hex characters. What K signs never looks like anything else K signs: a hello's
    /// proof starts `findgood-hello-v2`, a request's signature with its method, a receipt is JSON.
    public static func isNonce(_ text: String) -> Bool {
        (32...128).contains(text.count) && text.allSatisfy { "0123456789abcdef".contains($0) }
    }

    /// Compares in time that doesn't depend on where they differ.
    static func same(_ a: String, _ b: String) -> Bool { VaultTokens.same(a, b) }

    static func hex(_ data: Data) -> String { data.map { String(format: "%02x", $0) }.joined() }

    static func data(hex: String) -> Data? {
        let chars = Array(hex.lowercased().utf8)
        guard chars.count.isMultiple(of: 2) else { return nil }
        var out = Data(capacity: chars.count / 2)
        func value(_ c: UInt8) -> UInt8? {
            switch c {
            case 48...57: c - 48
            case 97...102: c - 87
            default: nil
            }
        }
        var i = 0
        while i < chars.count {
            guard let high = value(chars[i]), let low = value(chars[i + 1]) else { return nil }
            out.append(high << 4 | low)
            i += 2
        }
        return out
    }

    // MARK: The typed address

    /// Plain words when `url`'s host is neither on a private network (10/8, 172.16/12, 192.168/16, fc00::/7, a `.local`
    /// or single-word name), link-local (169.254/16, fe80::/10), this Mac, nor Tailscale (100.64/10,
    /// fd7a:115c:a1e0::/48, `*.ts.net`); nil when it is one of those.
    public static func addressWarning(_ url: URL) -> String? {
        guard let host = url.host?.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]")), !host.isEmpty else {
            return "That address has no host name."
        }
        if isNearby(host) { return nil }
        return "\(host) isn't on your own network or your tailnet. FindGood only sends this Mac's key to a base that proves it's yours, "
            + "but footage to and from it would cross the internet unencrypted. Use the base's Tailscale name (….ts.net) away from home."
    }

    static func isNearby(_ host: String) -> Bool {
        if host == "localhost" || host.hasSuffix(".local") || host.hasSuffix(".ts.net") || host.hasSuffix(".ts.net.") { return true }
        var v4 = in_addr(), v6 = in6_addr()
        if inet_pton(AF_INET, host, &v4) == 1 {
            let b = withUnsafeBytes(of: v4.s_addr) { Array($0) }
            return b[0] == 10 || b[0] == 127 || (b[0] == 172 && (16...31).contains(b[1])) || (b[0] == 192 && b[1] == 168)
                || (b[0] == 169 && b[1] == 254) || (b[0] == 100 && (64...127).contains(b[1]))
        }
        if inet_pton(AF_INET6, host, &v6) == 1 {
            let b = withUnsafeBytes(of: v6) { Array($0) }
            if b.prefix(15).allSatisfy({ $0 == 0 }) && b[15] == 1 { return true }                      // ::1
            if b[0] == 0xfe && b[1] & 0xc0 == 0x80 { return true }                                     // fe80::/10
            if b[0] == 0xfd && b[1] == 0x7a && b[2] == 0x11 && b[3] == 0x5c && b[4] == 0xa1 && b[5] == 0xe0 { return true }   // Tailscale
            return b[0] & 0xfe == 0xfc                                                                 // fc00::/7
        }
        // A plain name with no dot is a name on this network.
        return !host.contains(".")
    }
}

// MARK: - Signed receipts

extension ArrivalReceipt {
    /// What a receipt's signature covers, the same on both sides whatever Foundation's `JSONEncoder` does: a fixed set of
    /// fields written out by hand as JSON with no spaces, keys in byte order
    /// (`batchId, files, fromDevice, libraryId, locationId, schema, verifiedAt`; each file's
    /// `bytes, filedPath, sentPath, sha256`), files in order of their sent path then filed path (by UTF-8 bytes), numbers
    /// as plain decimal integers, `verifiedAt` as whole seconds since 1970, and strings escaped only where JSON must be
    /// (`\"`, `\\`, `\b \f \n \r \t`, other controls as `\u00xx`; everything else, `/` and non-ASCII included, as its
    /// UTF-8). No signature. A field a newer base adds isn't covered, so it can't make an older Mac's check fail.
    public func canonicalData() -> Data {
        func string(_ text: String) -> String {
            var out = "\""
            for scalar in text.unicodeScalars {
                switch scalar {
                case "\"": out += "\\\""
                case "\\": out += "\\\\"
                case "\u{08}": out += "\\b"
                case "\u{0C}": out += "\\f"
                case "\n": out += "\\n"
                case "\r": out += "\\r"
                case "\t": out += "\\t"
                case _ where scalar.value < 0x20: out += String(format: "\\u%04x", scalar.value)
                default: out.unicodeScalars.append(scalar)
                }
            }
            return out + "\""
        }
        let sorted = files.sorted { a, b in
            let (sa, sb) = (Array(a.sentPath.utf8), Array(b.sentPath.utf8))
            if sa != sb { return sa.lexicographicallyPrecedes(sb) }
            return Array(a.filedPath.utf8).lexicographicallyPrecedes(Array(b.filedPath.utf8))
        }
        let fileText = sorted.map { file in
            "{\"bytes\":\(file.bytes),\"filedPath\":\(string(file.filedPath)),\"sentPath\":\(string(file.sentPath)),\"sha256\":\(string(file.sha256))}"
        }.joined(separator: ",")
        let seconds = Int64(verifiedAt.timeIntervalSince1970.rounded(.down))
        let text = "{\"batchId\":\(string(batchId)),\"files\":[\(fileText)],\"fromDevice\":\(string(fromDevice)),\"libraryId\":\(string(libraryId)),"
            + "\"locationId\":\(string(locationId)),\"schema\":\(string(schema)),\"verifiedAt\":\(seconds)}"
        return Data(text.utf8)
    }

    /// The receipt signed with `key` (the uploading token's, `VaultTrust.key`), its time to the whole second.
    public func signed(key: Data) -> ArrivalReceipt {
        var receipt = self
        receipt.verifiedAt = Date(timeIntervalSince1970: verifiedAt.timeIntervalSince1970.rounded(.down))
        receipt.signature = nil
        receipt.signature = VaultTrust.mac(key: key, receipt.canonicalData())
        return receipt
    }

    /// Signed with `key`, and nothing in it changed since.
    public func signatureChecks(key: Data) -> Bool {
        guard let signature else { return false }
        return VaultTrust.same(signature, VaultTrust.mac(key: key, canonicalData()))
    }
}

// MARK: - Proving the base

/// `POST /v1/hello`.
public struct VaultHelloRequest: Codable, Equatable, Sendable {
    /// `VaultTrust.makeNonce()`.
    public var nonce: String
    /// `VaultTrust.keyId`: which token's key to prove.
    public var keyId: String
    public init(nonce: String, keyId: String) { self.nonce = nonce; self.keyId = keyId }
}

public struct VaultHelloResult: Codable, Equatable, Sendable {
    /// The base's own id (its location id, `identity.json`), as `VaultPairResult.baseId` said at pairing.
    public var baseId: String
    /// The id of the token whose key was proved: what this device signs its requests with (`id=` in `FindGood-HMAC`).
    public var tokenId: String?
    /// `VaultTrust.proof(key:nonce:baseId:tokenId:)`, hex.
    public var proof: String
    public init(baseId: String, tokenId: String?, proof: String) { self.baseId = baseId; self.tokenId = tokenId; self.proof = proof }
}

/// Proves, before a client sends anything, that the base at `base` holds this token's key (and is the base it was paired
/// with, when `pinnedBaseId` is known), and signs the client's requests with that key. A proof holds for `lifetime`, on
/// the network path it was made on (`VaultNetworkWatch`), and is forgotten after any call that couldn't reach the base
/// or was redirected, so a Mac that moves to another network proves the base again before it sends anything.
public final class VaultBaseProof: @unchecked Sendable {
    public let base: URL
    public let pinnedBaseId: String?
    public let lifetime: TimeInterval
    /// K: SHA-256 of the token. Never sent.
    let key: Data
    private let givenTokenId: String?
    private let network: VaultNetworkWatch
    private let lock = NSLock()
    private var provedAt: Date?
    private var provedOn = 0
    private var learnedTokenId: String?
    private var learnedBaseId: String?

    public init(base: URL, token: String, tokenId: String? = nil, pinnedBaseId: String?, lifetime: TimeInterval = 120,
                network: VaultNetworkWatch = .shared) {
        self.base = base
        self.key = VaultTrust.key(token: token)
        self.givenTokenId = tokenId
        self.pinnedBaseId = pinnedBaseId
        self.lifetime = lifetime
        self.network = network
    }

    /// Asks again next time.
    public func forget() { lock.withLock { provedAt = nil } }

    /// The token's id: as given, else as the base's hello said it.
    public var tokenId: String? { lock.withLock { learnedTokenId ?? givenTokenId } }

    /// The base id the last good hello proved (to pin a pairing from before ids, `VaultLink`).
    public var provedBaseId: String? { lock.withLock { learnedBaseId } }

    /// Whether a proof is held now (it may still have run out, or the network changed).
    var isProved: Bool { lock.withLock { provedAt != nil } }

    /// Proves the base unless it was proved within `lifetime` on this network. Throws `VaultError` code `not_your_base`
    /// (plain words) when it can't or won't prove itself; nothing else was sent to it.
    public func ensure(session: URLSession) async throws {
        let generation = network.generation
        if lock.withLock({ provedAt.map { Date().timeIntervalSince($0) < lifetime && provedOn == generation } ?? false }) { return }
        let host = base.host ?? base.absoluteString
        let nonce = VaultTrust.makeNonce()
        var components = URLComponents(url: base, resolvingAgainstBaseURL: false)!
        components.path = (components.path.hasSuffix("/") ? String(components.path.dropLast()) : components.path) + "/v1/hello"
        var request = URLRequest(url: components.url!)
        request.httpMethod = "POST"
        request.timeoutInterval = 30
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let body = try VaultJSON.encoder.encode(VaultHelloRequest(nonce: nonce, keyId: VaultTrust.keyId(key: key)))
        let data: Data, response: HTTPURLResponse
        do { (data, response) = try await VaultHTTP.send(session, request, body: body) } catch let error as VaultError {
            throw error
        } catch {
            throw VaultError.unavailable("Couldn't reach the base at \(host): \(error.localizedDescription)")
        }
        guard response.statusCode == 200, let answer = try? VaultJSON.decoder.decode(VaultHelloResult.self, from: data) else {
            switch response.statusCode {
            case 404:
                throw Self.notYourBase("The Mac answering at \(host) didn't prove it's your home base (its FindGood may be older than this Mac's: update it). FindGood sent it nothing.")
            // A refusal nothing proves: whatever answered may not be the base at all, so the words never say to pair
            // again (pairing through an impostor would pin it).
            case 401:
                throw Self.unconfirmed
            default:
                throw Self.notYourBase("The Mac answering at \(host) didn't prove it's your home base, so FindGood sent it nothing. Away from home? Use the base's Tailscale address.")
            }
        }
        // An older base says no token id; one this Mac was given stands in (the proof then can't check, and says so).
        let tokenId = answer.tokenId ?? givenTokenId ?? ""
        guard VaultTrust.same(answer.proof.lowercased(), VaultTrust.proof(key: key, nonce: nonce, baseId: answer.baseId, tokenId: tokenId)) else {
            throw Self.notYourBase("The Mac answering at \(host) isn't your home base: it doesn't hold this Mac's key. FindGood sent it nothing. "
                + "Away from home? Use the base's Tailscale address.")
        }
        if let pinned = pinnedBaseId, answer.baseId != pinned {
            throw Self.notYourBase("The base answering at \(host) isn't the one this Mac was paired with. FindGood sent it nothing. If you set up a new base, choose Forget, then pair this Mac with it.")
        }
        lock.withLock {
            provedAt = Date()
            provedOn = generation
            learnedTokenId = tokenId
            learnedBaseId = answer.baseId
        }
    }

    /// Signs `request` (as it stands, every header set) for the proved base: `Authorization: FindGood-HMAC …` and
    /// `X-Content-SHA256`. Call after `ensure`. Returns the signature, whose nonce the base's answer names.
    @discardableResult
    public func sign(_ request: inout URLRequest, bodySHA256: String = VaultRequestSignature.emptyBodySHA256) throws -> VaultRequestSignature {
        guard let tokenId, !tokenId.isEmpty else {
            throw VaultError.unavailable("The home base didn't say which pass this is: update FindGood on the base.")
        }
        return VaultRequestSignature.sign(&request, key: key, tokenId: tokenId, bodySHA256: bodySHA256)
    }

    /// Whether an answer is the base's own to the request `signature` signed: its `X-FindGood-Answer` (`header`) made with
    /// this token's key over that request's nonce, this status, the SHA-256 of the body that arrived and `contentRange`.
    public func answerChecks(status: Int, header: String?, contentRange: String?, bodySHA256: String, for signature: VaultRequestSignature) -> Bool {
        guard let answer = VaultAnswerSignature.parse(header) else { return false }
        return answer.checks(key: key, nonce: signature.nonce, status: status, bodySHA256: bodySHA256, contentRange: contentRange)
    }

    /// Takes an answer only when the base signed it for the request `signature` signed (`answerChecks`). Anything else
    /// (made up or changed on the way, or from something that isn't the base) throws `not_your_base` in FindGood's own
    /// words, never the answer's, and the proof is forgotten, so the base is proved again before anything goes out.
    public func accept(_ response: HTTPURLResponse, body: Data, for signature: VaultRequestSignature) throws {
        guard answerChecks(status: response.statusCode, header: response.value(forHTTPHeaderField: VaultAnswerSignature.header),
                           contentRange: response.value(forHTTPHeaderField: "Content-Range"), bodySHA256: VaultHash.data(body), for: signature) else {
            forget()
            throw Self.unconfirmed
        }
    }

    /// When nothing proves the answer or the refusal came from the base.
    static let unconfirmed = notYourBase("Couldn't confirm this is your home base. Check you're on your home network or Tailscale.")

    static func notYourBase(_ words: String) -> VaultError { VaultError(status: 421, code: "not_your_base", message: words) }
}
