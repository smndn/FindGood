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
    /// The key this Mac seals the receipts it keeps with (`ClearanceBook`), made the first time it's asked for (when it
    /// isn't there at all) and kept for good (forgetting the base doesn't change it). Throws, in plain words, when it
    /// can't be read now (the keychain locked, access refused): never a new key in its place, which would void every
    /// receipt kept.
    func receiptsKey() throws -> Data
}

/// A secret store handed to a `ClearanceBook`, which reads its receipts key from any thread (each store keeps that
/// read safe: `VaultKeychain` under a lock, the Keychain itself is thread-safe).
struct UncheckedSecrets: @unchecked Sendable { let store: VaultSecretStore }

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

    private var receiptsQuery: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: Self.service, kSecAttrAccount as String: "receipts"]
    }
    private let receiptsLock = NSLock()
    private var cachedReceiptsKey: Data?

    func receiptsKey() throws -> Data {
        try receiptsLock.withLock {
            if let cachedReceiptsKey { return cachedReceiptsKey }
            var q = receiptsQuery
            q[kSecReturnData as String] = true
            q[kSecMatchLimit as String] = kSecMatchLimitOne
            var item: CFTypeRef?
            let status = SecItemCopyMatching(q as CFDictionary, &item)
            switch Self.receiptsKeyRead(status: status, data: item as? Data) {
            case .found(let data):
                cachedReceiptsKey = data
                return data
            case .failed(let words):
                throw FindGoodError.invalid(words)
            case .missing:
                let made = Data((0..<32).map { _ in UInt8.random(in: 0...255) })
                var add = receiptsQuery
                add[kSecValueData as String] = made
                add[kSecAttrLabel as String] = "FindGood arrival receipts"
                let added = SecItemAdd(add as CFDictionary, nil)
                guard added == errSecSuccess else { throw FindGoodError.invalid(Self.receiptsKeyWords(added)) }
                cachedReceiptsKey = made
                return made
            }
        }
    }

    enum ReceiptsKeyRead: Equatable {
        case found(Data)
        /// Not in the Keychain at all: the first time, so it's made.
        case missing
        case failed(String)
    }

    /// What a Keychain read of the receipts key means: only `errSecItemNotFound` makes a new key; anything else (locked,
    /// access refused, a damaged item) is a problem to show and try again, never a reason to replace the key.
    static func receiptsKeyRead(status: OSStatus, data: Data?) -> ReceiptsKeyRead {
        switch status {
        case errSecSuccess:
            guard let data, data.count == 32 else {
                return .failed("FindGood's key for arrival receipts in the Keychain isn't the one it made, so it can't check which recordings arrived. "
                    + "Nothing shows as Safe to clear until it can.")
            }
            return .found(data)
        case errSecItemNotFound:
            return .missing
        default:
            return .failed(receiptsKeyWords(status))
        }
    }

    static func receiptsKeyWords(_ status: OSStatus) -> String {
        let why = (SecCopyErrorMessageString(status, nil) as String?) ?? "error \(status)"
        return "FindGood can't read its key for arrival receipts in the Keychain right now (\(why)), so nothing shows as Safe to clear. "
            + "It tries again on its own; unlock the login keychain if this stays."
    }
}

/// For tests and snapshots: never touches the Keychain. `receiptsKeyProblem` makes the receipts key unreadable (as a
/// locked keychain would) until it's cleared.
final class VaultMemorySecrets: VaultSecretStore, @unchecked Sendable {
    private var value: String?
    private let receipts = Data((0..<32).map { _ in UInt8.random(in: 0...255) })
    private let lock = NSLock()
    private var problem: String?
    var receiptsKeyProblem: String? {
        get { lock.withLock { problem } }
        set { lock.withLock { problem = newValue } }
    }
    init(_ value: String? = nil) { self.value = value }
    func token() -> String? { value }
    func setToken(_ token: String) throws { value = token }
    func removeToken() { value = nil }
    func receiptsKey() throws -> Data {
        if let problem = receiptsKeyProblem { throw FindGoodError.invalid(problem) }
        return receipts
    }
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

    /// A client for the paired base, when there is one with a token. It proves the base before it sends anything, and
    /// signs every request: the token itself never leaves this Mac.
    func client() -> VaultClient? {
        guard let base, let token = secrets.token() else { return nil }
        return VaultClient(base: base.url, token: token, tokenId: base.tokenId, pinnedBaseId: base.baseId)
    }

    /// The trip uploads' endpoint for the paired base (signed, like `client()`).
    func uploadEndpoint() -> HTTPUploadEndpoint? {
        guard let base, let token = secrets.token() else { return nil }
        return HTTPUploadEndpoint(base: base.url, token: token, tokenId: base.tokenId, pinnedBaseId: base.baseId)
    }

    /// The receipts this Mac keeps (Safe to clear), sealed with this Mac's own key from the Keychain so a file put in the
    /// folder by anything else never counts. Receipts from before the seal were signed with a pass from before signed
    /// requests, so they're never taken in.
    /// A Keychain that can't be read right now is a problem the Ingest page shows (`ClearanceBook.problem`), tried again
    /// as the book is used, never a silent empty book or a new key.
    func clearanceBook(folder: URL = ClearanceBook.defaultFolder) -> ClearanceBook {
        let secrets = UncheckedSecrets(store: secrets)
        return ClearanceBook(folder: folder) { try secrets.store.receiptsKey() }
    }

    /// Plain words when `typed` isn't an address on this network, link-local or the tailnet; nil when it is.
    nonisolated static func addressWarning(_ typed: String) -> String? { baseURL(typed).flatMap(VaultTrust.addressWarning) }

    /// Plain words when `typed` isn't an address a pairing may go to: a Tailscale name (`….ts.net`) or address
    /// (100.64/10, fd7a:115c:a1e0::/48), or this Mac (`VaultPairingRoute.isPairable`). Nil when it is, or nothing is
    /// typed yet. (`VaultClient.pair` checks where it leads too, before sending anything.)
    nonisolated static func pairingAddressProblem(_ typed: String) -> String? {
        guard !typed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        guard let host = baseURL(typed)?.host, VaultPairingRoute.isPairable(host: host) else {
            return "That isn't a Tailscale address. Type the one Add a device shows on the home base (….ts.net or 100.x.x.x)."
        }
        return nil
    }

    /// What FindGood on a Mac asks for when it pairs: everything it uses, the mirror's journal too (an app pairing with the
    /// same code never gets `mirror`, `VaultTokens.granted`).
    nonisolated static let wantedScopes: [VaultScope] = [.read, .preview, .original, .intake, .suggest, .mirror]

    /// Trades a code shown on the base for a token; keeps the address in settings and the token in the Keychain.
    ///
    /// Only over Tailscale (or to this Mac itself): anything else is refused before a byte is sent (`VaultClient.pair`).
    /// The address kept is the Tailscale one typed (its `….ts.net` name, when that's what was typed, never the address it
    /// led to), which works at home and away. A Mac paired before at a home network address keeps that one: its requests
    /// and the answers are signed.
    func pair(address: String, code: String, deviceName: String?, route: VaultPairingRoute = .system) async throws -> PairedBase {
        guard let url = Self.baseURL(address) else {
            throw FindGoodError.invalid("Type the home base's Tailscale address first, like \(VaultPairingRoute.exampleAddress).")
        }
        // A wrong code comes back in FindGood's own plain words ("That code doesn't work. Make a new one on the base.").
        // The code and the new pass never cross the network; an answer that can't prove it knew the code is refused.
        let result = try await VaultClient.pair(base: url, code: code, deviceName: deviceName, scopes: Self.wantedScopes, kind: .device, route: route)
        // Already paired with a base: never switch to another one just because something at the address paired this Mac
        // (at a hotel, that could be anything holding the name). Setting up a new base is Forget, then pair.
        if let pinned = base?.baseId, result.baseId != pinned {
            throw FindGoodError.invalid("That isn't the home base this Mac is paired with (\(base?.name ?? "your base")), so FindGood kept the one it has. "
                + "If you set up a new home base, choose Forget first, then pair again.")
        }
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

    /// Asks the base whether it's there (a short health call). A pairing from before bases said their id is pinned to
    /// the id the first good hello proves.
    @discardableResult
    func check() async -> Bool {
        guard let client = client() else { reachable = nil; return false }
        let up = (try? await client.health()) != nil
        reachable = up
        if up, var paired = base, paired.baseId == nil, let proved = client.provedBaseId {
            paired.baseId = proved
            if let data = try? JSONEncoder().encode(paired) { defaults.set(data, forKey: Self.baseKey) }
            base = paired
        }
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
        let host = host.lowercased()
        if host.hasSuffix(".ts.net") || host.hasSuffix(".ts.net.") { return true }
        return VaultIPAddress(host)?.isTailscale ?? false
    }

    // MARK: This Mac

    /// This Mac's device id (`dev_…`), made once and kept in FindGood's Application Support (`VaultDevice.current()`).
    nonisolated static func device() -> VaultDevice { VaultDevice.current() }
}
