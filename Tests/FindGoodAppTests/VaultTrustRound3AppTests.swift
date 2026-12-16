import XCTest
@testable import FindGoodKit
@testable import FindGoodApp

/// Review round 3, F7: a Mac already paired with a base never switches to another base just because something at the
/// address paired it. Two real bases on 127.0.0.1 over temporary folders, stopped after each test; never the Keychain.
@MainActor
final class VaultTrustRound3AppTests: XCTestCase {
    private var temp: URL!
    private var suites: [String] = []
    private var servers: [VaultServer] = []

    override func setUp() async throws {
        temp = FileManager.default.temporaryDirectory.appendingPathComponent("findgood-trust3-app-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        for server in servers { server.stop() }
        servers = []
        for suite in suites { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        suites = []
        LibraryStore.shared.forget()
        try? FileManager.default.removeItem(at: temp)
    }

    private func link() -> VaultLink {
        let name = "findgood.trust3-tests.\(UUID().uuidString)"
        suites.append(name)
        return VaultLink(defaults: UserDefaults(suiteName: name)!, secrets: VaultMemorySecrets())
    }

    private func base(_ name: String, id: String) async throws -> (VaultTokens, UInt16) {
        let folder = temp.appendingPathComponent(name, isDirectory: true)
        let library = Library(root: folder.appendingPathComponent("BRoll", isDirectory: true))
        try library.label(.broll, name: "B-roll")
        let tokens = VaultTokens(url: folder.appendingPathComponent("tokens.json"))
        var configuration = VaultServer.Configuration(libraries: [library], name: name, version: "test", port: 0, listen: .local,
                                                      stateFolder: folder.appendingPathComponent("state", isDirectory: true), tokens: tokens)
        configuration.baseLocationId = id
        let server = VaultServer(configuration: configuration)
        let port = try await server.start()
        servers.append(server)
        return (tokens, port)
    }

    func testPairingAgainWithADifferentBaseIsRefused() async throws {
        let (studioTokens, studioPort) = try await base("Studio", id: "loc_studiobasezzzzzzzzzzzzzz")
        let (otherTokens, otherPort) = try await base("Studio", id: "loc_impostorbasezzzzzzzzzzz")
        let link = link()
        let first = try await link.pair(address: "127.0.0.1:\(studioPort)", code: try studioTokens.makePairCode(scopes: [.read, .intake], kind: .device), deviceName: "Laptop")
        XCTAssertEqual(first.baseId, "loc_studiobasezzzzzzzzzzzzzz")
        let token = link.secrets.token()

        do {
            _ = try await link.pair(address: "127.0.0.1:\(otherPort)", code: try otherTokens.makePairCode(scopes: [.read, .intake], kind: .device), deviceName: "Laptop")
            XCTFail("this Mac switched to another base by pairing")
        } catch {
            let words = error.localizedDescription
            XCTAssertTrue(words.contains("isn't the home base this Mac is paired with"), words)
        }
        XCTAssertEqual(link.base?.baseId, "loc_studiobasezzzzzzzzzzzzzz", "the pinned base changed")
        XCTAssertEqual(link.secrets.token(), token, "the pass changed")

        // The same base again (a new code, say after its pass was taken back) is fine.
        let again = try await link.pair(address: "127.0.0.1:\(studioPort)", code: try studioTokens.makePairCode(scopes: [.read, .intake], kind: .device), deviceName: "Laptop")
        XCTAssertEqual(again.baseId, "loc_studiobasezzzzzzzzzzzzzz")

        // After Forget, another base can be paired on purpose.
        link.forget()
        let other = try await link.pair(address: "127.0.0.1:\(otherPort)", code: try otherTokens.makePairCode(scopes: [.read, .intake], kind: .device), deviceName: "Laptop")
        XCTAssertEqual(other.baseId, "loc_impostorbasezzzzzzzzzzz")
    }

    /// A pairing from before bases said their id is pinned to the id the first good hello proves (F14).
    func testAPairingWithoutABaseIdIsPinnedByTheFirstGoodHello() async throws {
        let (tokens, port) = try await base("Studio", id: "loc_studiobasezzzzzzzzzzzzzz")
        let name = "findgood.trust3-tests.\(UUID().uuidString)"
        suites.append(name)
        let defaults = UserDefaults(suiteName: name)!
        let secrets = VaultMemorySecrets()
        let first = VaultLink(defaults: defaults, secrets: secrets)
        var paired = try await first.pair(address: "127.0.0.1:\(port)", code: try tokens.makePairCode(scopes: [.read], kind: .device), deviceName: "Laptop")
        paired.baseId = nil
        defaults.set(try JSONEncoder().encode(paired), forKey: VaultLink.baseKey)

        let older = VaultLink(defaults: defaults, secrets: secrets)
        XCTAssertNil(older.base?.baseId)
        let up = await older.check()
        XCTAssertTrue(up)
        XCTAssertEqual(older.base?.baseId, "loc_studiobasezzzzzzzzzzzzzz")
        XCTAssertEqual(VaultLink(defaults: defaults, secrets: secrets).base?.baseId, "loc_studiobasezzzzzzzzzzzzzz", "kept")
    }

    /// The app's receipts are sealed with this Mac's own key: another key (another Mac, or anything without the
    /// Keychain item) reads none of them back.
    func testTheAppsReceiptBookUsesThisMacsOwnKey() throws {
        let folder = temp.appendingPathComponent("receipts", isDirectory: true)
        let link = link()
        let pass = VaultTrust.key(token: "fgt_laptop")
        let receipt = ArrivalReceipt(batchId: "bat_one", libraryId: "lib_x", locationId: "loc_x", fromDevice: "dev_laptop",
                                     files: [.init(sentPath: "a.mov", filedPath: "MAY-26/a.mov", bytes: 1, sha256: String(repeating: "a", count: 64))],
                                     verifiedAt: Date())
        try link.clearanceBook(folder: folder).add(receipt.signed(key: pass), key: pass)
        XCTAssertNotNil(link.clearanceBook(folder: folder).receipt(batchId: "bat_one"))
        XCTAssertNil(self.link().clearanceBook(folder: folder).receipt(batchId: "bat_one"))
    }
}
