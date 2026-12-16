import Foundation
import Security
import FindGoodKit

// This Mac's link to the home base (docs/VAULT.md, "Accounts"): the paired base's address in the app's settings, its
// token in the Keychain, and this Mac's device id. Every vault page that talks to the base goes through here.

/// The home base this Mac is paired with.
struct PairedBase: Codable, Equatable {
    var url: URL
    /// "Studio", as the base calls itself.
    var name: String
    var tokenId: String?
    /// The base's own id, said at pairing: the token goes only to a base that proves it is this one (`VaultTrust`).
    var baseId: String?
}

/// Where the base's token is kept. The app's is the Keychain; tests keep it in memory.
protocol VaultSecretStore: AnyObject {
    func token() -> String?
    func setToken(_ token: String) throws
    func removeToken()
}

/// A generic password in the login Keychain, service "org.cutgood.findgood.base".
final class VaultKeychain: VaultSecretStore {
    static let service = "org.cutgood.findgood.base"
    private let account = "token"
    private var cached: String??

    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: Self.service, kSecAttrAccount as String: account]
    }

    func token() -> String? {
        if let cached { return cached }
        var q = query
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let found = SecItemCopyMatching(q as CFDictionary, &item) == errSecSuccess
        let value = found ? (item as? Data).flatMap { String(data: $0, encoding: .utf8) } : nil
        cached = .some(value)
        return value
    }

    func setToken(_ token: String) throws {
        SecItemDelete(query as CFDictionary)
        var q = query
        q[kSecValueData as String] = Data(token.utf8)
        q[kSecAttrLabel as String] = "FindGood home base"
        let status = SecItemAdd(q as CFDictionary, nil)
        guard status == errSecSuccess else {
            throw FindGoodError.invalid("FindGood couldn't keep the home base's key in the Keychain (\(status)).")
        }
        cached = .some(token)
    }

    func removeToken() {
        SecItemDelete(query as CFDictionary)
        cached = .some(nil)
    }
}

/// For tests and snapshots: never touches the Keychain.
final class VaultMemorySecrets: VaultSecretStore {
    private var value: String?
    init(_ value: String? = nil) { self.value = value }
    func token() -> String? { value }
    func setToken(_ token: String) throws { value = token }
    func removeToken() { value = nil }
}

@MainActor final class VaultLink: ObservableObject {
    static let baseKey = "vault.base"

    static let shared = VaultLink(defaults: .standard, secrets: VaultKeychain())

    @Published private(set) var base: PairedBase?
    /// Whether the paired base answered lately; nil before anyone asked.
    @Published private(set) var reachable: Bool?
    private let defaults: UserDefaults
    let secrets: VaultSecretStore

    init(defaults: UserDefaults, secrets: VaultSecretStore) {
        self.defaults = defaults; self.secrets = secrets
        base = defaults.data(forKey: Self.baseKey).flatMap { try? JSONDecoder().decode(PairedBase.self, from: $0) }
    }

    /// Plain words when the address paired with isn't on this network, link-local or the tailnet (`VaultTrust.addressWarning`).
    @Published private(set) var addressWarning: String?

    /// A client for the paired base, when there is one with a token. It proves the base before it sends the token.
    func client() -> VaultClient? {
        guard let base, let token = secrets.token() else { return nil }
        return VaultClient(base: base.url, token: token, pinnedBaseId: base.baseId)
    }

    /// Plain words when `typed` isn't an address on this network, link-local or the tailnet; nil when it is.
    nonisolated static func addressWarning(_ typed: String) -> String? { baseURL(typed).flatMap(VaultTrust.addressWarning) }

    /// What FindGood on a Mac asks for when it pairs: everything it uses, the mirror's journal too (an app pairing with the
    /// same code never gets `mirror`, `VaultTokens.granted`).
    nonisolated static let wantedScopes: [VaultScope] = [.read, .preview, .original, .intake, .suggest, .mirror]

    /// Trades a code shown on the base for a token; keeps the address in settings and the token in the Keychain.
    func pair(address: String, code: String, deviceName: String?) async throws -> PairedBase {
        guard let url = Self.baseURL(address) else {
            throw FindGoodError.invalid("Type the home base's address first, like studio.local.")
        }
        // A wrong code comes back in the base's own plain words ("That code doesn't work. Make a new one on the base.").
        let result = try await VaultClient.pair(base: url, code: code, deviceName: deviceName, scopes: Self.wantedScopes)
        try secrets.setToken(result.token)
        let paired = PairedBase(url: url, name: result.base.isEmpty ? (url.host ?? "Home base") : result.base, tokenId: result.tokenId, baseId: result.baseId)
        defaults.set(try JSONEncoder().encode(paired), forKey: Self.baseKey)
        base = paired
        reachable = true
        addressWarning = VaultTrust.addressWarning(url)
        return paired
    }

    /// Forgets the base on this Mac (the base keeps its own list; remove the device there too).
    func forget() {
        secrets.removeToken()
        defaults.removeObject(forKey: Self.baseKey)
        base = nil
        reachable = nil
        addressWarning = nil
    }

    /// Asks the base whether it's there (a short health call).
    @discardableResult
    func check() async -> Bool {
        guard let client = client() else { reachable = nil; return false }
        let up = (try? await client.health()) != nil
        reachable = up
        return up
    }

    /// "studio.local" → http://studio.local:7788; a full address is kept as typed.
    nonisolated static func baseURL(_ typed: String) -> URL? {
        var text = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if !text.contains("://") { text = "http://" + text }
        guard var components = URLComponents(string: text), let host = components.host, !host.isEmpty else { return nil }
        if components.port == nil { components.port = 7788 }
        components.path = ""
        return components.url
    }

    /// "over Tailscale" or "on this network", from the address.
    nonisolated static func route(_ url: URL) -> String {
        let host = url.host?.lowercased() ?? ""
        return isTailscale(host) ? "over Tailscale" : "on this network"
    }

    nonisolated static func isTailscale(_ host: String) -> Bool {
        if host.hasSuffix(".ts.net") || host.hasPrefix("fd7a:") { return true }
        let parts = host.split(separator: ".").compactMap { Int($0) }
        return parts.count == 4 && parts[0] == 100 && (64...127).contains(parts[1])
    }

    // MARK: This Mac

    /// This Mac's device id (`dev_…`), made once and kept in FindGood's Application Support (`VaultDevice.current()`).
    nonisolated static func device() -> VaultDevice { VaultDevice.current() }
}
