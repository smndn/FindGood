import Foundation
import CryptoKit

/// Pairing without the code or the new pass ever crossing the network (docs/API.md, "Pairing"). Both sides start from
/// C = SHA-256 of the six digits (the base keeps exactly that as the code's `hash`):
///
/// 1. The device sends `{nonce, codeProof, deviceName, scopes, kind}` with `codeProof` = HMAC-SHA256(C, the request
///    line: `findgood-pair-v2 request \n nonce \n kind \n scopes \n deviceName`). Not the code.
/// 2. The base finds the waiting code whose C makes that proof (wrong ones slow that address down, never cancel a code:
///    `VaultTokens.PairingThrottle`), makes the token of the kind the code was made for, and
///    answers with its own `nonce`, the token **sealed** with AES-GCM under a key from HKDF-SHA256(C, salt: both nonces),
///    and a `proof` (HMAC with a second key from the same HKDF) over the transcript: both nonces, the base's id, the
///    token's id, kind, scopes and name, the base's name. The transcript is also the seal's authenticated data.
/// 3. The device checks the proof and opens the seal. Anything that doesn't know C can't make either, so a relay that
///    hands out its own pass and base id is refused ("Couldn't confirm this is your home base…").
///
/// The weak point is the code itself: six digits are a million guesses, so whoever records an exchange can try them all
/// in about two seconds and read the pass, and something sitting in the path while Simon pairs can answer as the base.
/// So a pairing goes only over Tailscale (encrypted and authenticated by WireGuard: nothing in the path sees it) or on
/// the base itself, and both ends check (`VaultPairingChannel` on the base, `VaultPairingRoute` on the Mac). A Mac
/// already paired refuses a base with another id (`VaultLink.pair`).
public enum VaultPairing {
    static let label = "findgood-pair-v2"

    /// C: SHA-256 of the code's digits.
    public static func codeKey(_ code: String) -> Data { Data(SHA256.hash(data: Data(code.filter(\.isNumber).utf8))) }

    /// What `codeProof` covers.
    public static func requestMessage(nonce: String, kind: VaultTokens.Kind, scopes: [VaultScope]?, deviceName: String?) -> Data {
        Data("\(label) request\n\(nonce)\n\(kind.rawValue)\n\(scopesText(scopes))\n\(deviceName ?? "")".utf8)
    }

    /// HMAC-SHA256(C, the request line), hex.
    public static func codeProof(codeKey: Data, nonce: String, kind: VaultTokens.Kind, scopes: [VaultScope]?, deviceName: String?) -> String {
        VaultTrust.mac(key: codeKey, requestMessage(nonce: nonce, kind: kind, scopes: scopes, deviceName: deviceName))
    }

    /// What the base's proof and seal cover.
    public static func transcript(deviceNonce: String, baseNonce: String, baseId: String, tokenId: String, kind: VaultTokens.Kind,
                                  scopes: [VaultScope], name: String, base: String) -> Data {
        Data("\(label)\n\(deviceNonce)\n\(baseNonce)\n\(baseId)\n\(tokenId)\n\(kind.rawValue)\n\(scopesText(scopes))\n\(name)\n\(base)".utf8)
    }

    /// The keys both sides derive: one seals the token, one proves the transcript.
    static func keys(codeKey: Data, deviceNonce: String, baseNonce: String) -> (seal: SymmetricKey, proof: SymmetricKey) {
        let salt = Data((deviceNonce + baseNonce).utf8)
        let material = SymmetricKey(data: codeKey)
        func derive(_ purpose: String) -> SymmetricKey {
            HKDF<SHA256>.deriveKey(inputKeyMaterial: material, salt: salt, info: Data("\(label) \(purpose)".utf8), outputByteCount: 32)
        }
        return (derive("seal"), derive("proof"))
    }

    /// The base's side: the token sealed (AES-GCM, combined nonce+ciphertext+tag, base64) and the transcript's proof (hex).
    static func seal(token: String, codeKey: Data, deviceNonce: String, baseNonce: String, transcript: Data) throws -> (sealed: String, proof: String) {
        let keys = keys(codeKey: codeKey, deviceNonce: deviceNonce, baseNonce: baseNonce)
        guard let combined = try AES.GCM.seal(Data(token.utf8), using: keys.seal, authenticating: transcript).combined else {
            throw VaultError.internal("The base couldn't seal the new pass.")
        }
        let proof = Data(HMAC<SHA256>.authenticationCode(for: transcript, using: keys.proof))
        return (combined.base64EncodedString(), VaultTrust.hex(proof))
    }

    /// The device's side: the token, when the proof checks and the seal opens; nil otherwise.
    static func open(sealed: String, proof: String, codeKey: Data, deviceNonce: String, baseNonce: String, transcript: Data) -> String? {
        let keys = keys(codeKey: codeKey, deviceNonce: deviceNonce, baseNonce: baseNonce)
        guard let proofBytes = VaultTrust.data(hex: proof.lowercased()), proofBytes.count == 32,
              HMAC<SHA256>.isValidAuthenticationCode(proofBytes, authenticating: transcript, using: keys.proof),
              let combined = Data(base64Encoded: sealed), let box = try? AES.GCM.SealedBox(combined: combined),
              let opened = try? AES.GCM.open(box, using: keys.seal, authenticating: transcript),
              let token = String(data: opened, encoding: .utf8), token.hasPrefix("fgt_") else { return nil }
        return token
    }

    static func scopesText(_ scopes: [VaultScope]?) -> String {
        scopes.map { Array(Set($0)).sorted().map(\.rawValue).joined(separator: ",") } ?? "*"
    }

    /// When a pairing's answer can't be proved.
    static let unproved = VaultError(status: 421, code: "not_your_base",
                                     message: "Couldn't confirm this is your home base. Check you're on your home network or Tailscale.")

    /// A pairing refused, in FindGood's own words. Nothing is shared with the base yet, so nothing proves who refused:
    /// the words are chosen by the answer's status and code, never taken from it (a relay's text never reaches the page
    /// as the base's). `asked`: the kind this device said it is.
    static func refusal(status: Int, code: String?, asked: VaultTokens.Kind?) -> VaultError {
        switch (status, code) {
        case (403, "wrong_kind"):
            return VaultTokens.wrongKind(code: asked == .app ? .device : .app)
        case (403, "pair_over_tailscale"):
            return VaultPairingChannel.refusal
        case (403, _):
            return .forbidden("That code doesn't work. Make a new one on the base.")
        case (429, _):
            return .tooMany("Too many wrong codes were tried from here. Wait a minute, check the code on the base, and try again.")
        case (400, _):
            return .badRequest("The home base didn't understand this Mac's pairing: update FindGood on both, then try again.")
        default:
            return VaultError(status: status, code: "pair_refused", message: "The home base didn't pair this Mac (HTTP \(status)). Make a new code on the base and try again.")
        }
    }
}

/// `POST /v1/pair`: the device's half (`VaultPairing`). The code itself is never sent.
public struct VaultPairRequest: Codable, Equatable, Sendable {
    /// `VaultTrust.makeNonce()`.
    public var nonce: String
    /// `VaultPairing.codeProof`.
    public var codeProof: String
    public var deviceName: String?
    /// The scopes the device wants (`VaultTokens.granted`): nil takes what the code allows, but never `mirror`, which
    /// only a device that asks for it by name gets.
    public var scopes: [VaultScope]?
    /// What the device says it is: `device` (FindGood on a Mac: every request signed) or `app` (may also send its token
    /// as Bearer). The base never takes the kind from here: the token is the kind the code was made for, and a request
    /// that says another is refused (`wrong_kind`). Nil: whatever the code was made for. (`codeProof` covers it as
    /// `device` when nil.)
    public var kind: VaultTokens.Kind?
    public init(nonce: String, codeProof: String, deviceName: String? = nil, scopes: [VaultScope]? = nil, kind: VaultTokens.Kind? = nil) {
        self.nonce = nonce; self.codeProof = codeProof; self.deviceName = deviceName; self.scopes = scopes; self.kind = kind
    }
}

/// The base's half of a pairing: the new token sealed, never in the clear.
public struct VaultPairAnswer: Codable, Equatable, Sendable {
    public var tokenId: String
    public var name: String
    public var scopes: [VaultScope]
    public var kind: VaultTokens.Kind
    /// The base's name ("Studio").
    public var base: String
    public var baseId: String
    /// The base's nonce.
    public var nonce: String
    /// `VaultPairing.seal`: base64 of AES-GCM's combined nonce, ciphertext and tag.
    public var sealedToken: String
    /// HMAC over the transcript, hex.
    public var proof: String
}

/// What a pairing gave this device (`VaultClient.pair`): the token, opened.
public struct VaultPairResult: Codable, Equatable, Sendable {
    public var token: String
    public var tokenId: String
    public var name: String
    public var scopes: [VaultScope]
    public var base: String
    /// The base's own id (`POST /v1/hello` says it again): the client keeps it and trusts no other base with its token.
    public var baseId: String?
    public var kind: VaultTokens.Kind?
}
