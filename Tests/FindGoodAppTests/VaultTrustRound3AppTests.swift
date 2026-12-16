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
        let first = try await link.pair(address: "127.0.0.1:\(studioPort)", code: try studioTokens.makePairCode(scopes: [.read, .intake]), deviceName: "Laptop")
        XCTAssertEqual(first.baseId, "loc_studiobasezzzzzzzzzzzzzz")
        let token = link.secrets.token()

        do {
            _ = try await link.pair(address: "127.0.0.1:\(otherPort)", code: try otherTokens.makePairCode(scopes: [.read, .intake]), deviceName: "Laptop")
            XCTFail("this Mac switched to another base by pairing")
        } catch {
            let words = error.localizedDescription
            XCTAssertTrue(words.contains("isn't the home base this Mac is paired with"), words)
        }
        XCTAssertEqual(link.base?.baseId, "loc_studiobasezzzzzzzzzzzzzz", "the pinned base changed")
        XCTAssertEqual(link.secrets.token(), token, "the pass changed")

        // The same base again (a new code, say after its pass was taken back) is fine.
        let again = try await link.pair(address: "127.0.0.1:\(studioPort)", code: try studioTokens.makePairCode(scopes: [.read, .intake]), deviceName: "Laptop")
        XCTAssertEqual(again.baseId, "loc_studiobasezzzzzzzzzzzzzz")

        // After Forget, another base can be paired on purpose.
        link.forget()
        let other = try await link.pair(address: "127.0.0.1:\(otherPort)", code: try otherTokens.makePairCode(scopes: [.read, .intake]), deviceName: "Laptop")
        XCTAssertEqual(other.baseId, "loc_impostorbasezzzzzzzzzzz")
    }
}
