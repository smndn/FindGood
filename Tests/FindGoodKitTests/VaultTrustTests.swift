import XCTest
import Foundation
@testable import FindGoodKit

/// Review round 2, N8: a paired Mac sends its token only to a base that proves it holds the token's key (and is the base
/// it paired with), and only receipts the base signed count toward Safe to clear. Temporary folders; servers on
/// 127.0.0.1 ephemeral ports, stopped after each test.
final class VaultTrustTests: XCTestCase {
    var root: URL!
    var tokens: VaultTokens!
    var server: VaultServer!
    var base: URL!
    let session = URLSession(configuration: .ephemeral)

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("vault-trust-\(UUID().uuidString)", isDirectory: true)
        let library = Library(root: root.appendingPathComponent("BRoll", isDirectory: true))
        try library.label(.broll, name: "B-roll")
        tokens = VaultTokens(url: root.appendingPathComponent("tokens.json"))
        var configuration = VaultServer.Configuration(libraries: [library], name: "Studio", version: "test", port: 0, listen: .local,
                                                      stateFolder: root.appendingPathComponent("state", isDirectory: true), tokens: tokens)
        configuration.baseLocationId = "loc_studiobasezzzzzzzzzzzzzz"
        server = VaultServer(configuration: configuration)
        base = URL(string: "http://127.0.0.1:\(try await server.start())")!
    }

    override func tearDown() async throws {
        server?.stop()
        LibraryStore.shared.forget()
        if let root { try? FileManager.default.removeItem(at: root) }
    }

    // MARK: Pairing names the base, and the client keeps to it

    func testPairingSaysTheBaseIdAndAClientProvesTheBaseBeforeSendingItsToken() async throws {
        let code = try tokens.makePairCode(scopes: [.read, .preview], kind: .device)
        let paired = try await VaultClient.pair(base: base, code: code, deviceName: "Laptop", session: session)
        XCTAssertEqual(paired.baseId, "loc_studiobasezzzzzzzzzzzzzz")

        let client = VaultClient(base: base, token: paired.token, pinnedBaseId: paired.baseId, session: session)
        let libraries = try await client.libraries()
        XCTAssertFalse(libraries.isEmpty)

        // The base's hello by hand: the proof is HMAC-SHA256(key: SHA-256(token), "findgood-hello-v2\n" nonce, base id,
        // token id), and it names the token to sign with.
        let key = VaultTrust.key(token: paired.token)
        let nonce = VaultTrust.makeNonce()
        var request = URLRequest(url: base.appendingPathComponent("v1/hello"))
        request.httpMethod = "POST"
        let (data, response) = try await session.upload(for: request, from: try VaultJSON.encoder.encode(VaultHelloRequest(nonce: nonce, keyId: VaultTrust.keyId(key: key))))
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        let hello = try VaultJSON.decoder.decode(VaultHelloResult.self, from: data)
        XCTAssertEqual(hello.baseId, paired.baseId)
        XCTAssertEqual(hello.tokenId, paired.tokenId)
        XCTAssertEqual(hello.proof, VaultTrust.proof(key: key, nonce: nonce, baseId: try XCTUnwrap(paired.baseId), tokenId: paired.tokenId))
        XCTAssertNotEqual(hello.proof, VaultTrust.proof(key: key, nonce: nonce, baseId: "loc_someotherbasezzzzzzzzzzz", tokenId: paired.tokenId),
                          "the proof doesn't speak for the base id")

        // Pinned to another base: refused in plain words, before anything else is sent.
        let other = VaultClient(base: base, token: paired.token, pinnedBaseId: "loc_someotherbasezzzzzzzzzzz", session: session)
        do {
            _ = try await other.libraries()
            XCTFail("a base that isn't the paired one was trusted")
        } catch let error as VaultError {
            XCTAssertEqual(error.code, "not_your_base")
            XCTAssertTrue(error.message.contains("paired"), error.message)
        }
        // A token this base never made: it can't prove it holds the key, so the client doesn't send the token.
        let stranger = VaultClient(base: base, token: "fgt_" + String(repeating: "q", count: 52), session: session)
        do {
            _ = try await stranger.libraries()
            XCTFail("an unproved base was sent a token")
        } catch let error as VaultError { XCTAssertEqual(error.code, "not_your_base") }
    }

    /// Something else answering at the address (hotel Wi-Fi, another Mac holding the name): it says hello and whatever it
    /// likes, but can't make the proof, so it never sees the token or a byte of footage.
    final class Impostor: URLProtocol {
        nonisolated(unsafe) static var sawAuthorization = false
        nonisolated(unsafe) static var paths: [String] = []
        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func startLoading() {
            Self.paths.append(request.url?.path ?? "")
            if request.value(forHTTPHeaderField: "Authorization") != nil { Self.sawAuthorization = true }
            let body = request.url?.path == "/v1/hello"
                ? Data(#"{"baseId":"loc_studiobasezzzzzzzzzzzzzz","proof":"\#(String(repeating: "0", count: 64))"}"#.utf8)
                : Data(#"{"appliedThrough":99,"needsALook":[],"rev":1}"#.utf8)
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"])!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: body)
            client?.urlProtocolDidFinishLoading(self)
        }
        override func stopLoading() {}
    }

    func testAnImpostorAtTheAddressNeverSeesTheTokenOrAFile() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [Impostor.self]
        let hotel = URLSession(configuration: configuration)
        Impostor.sawAuthorization = false
        Impostor.paths = []
        let token = try tokens.add(name: "Laptop", scopes: [.read, .intake, .mirror]).secret
        let client = VaultClient(base: URL(string: "http://simons-mac-studio.local:7788")!, token: token, pinnedBaseId: "loc_studiobasezzzzzzzzzzzzzz", session: hotel)
        do {
            _ = try await client.sendJournal(VaultJournalBatch(deviceId: "dev_laptop", entries: [], journalId: VaultID.make("jnl")))
            XCTFail("an impostor's answer was taken")
        } catch let error as VaultError {
            XCTAssertEqual(error.code, "not_your_base")
            XCTAssertTrue(error.message.contains("isn't your home base"), error.message)
        }
        let uploads = HTTPUploadEndpoint(base: URL(string: "http://simons-mac-studio.local:7788")!, token: token, pinnedBaseId: "loc_studiobasezzzzzzzzzzzzzz", session: hotel)
        do {
            _ = try await uploads.status(uploadId: "upl_x")
            XCTFail("an impostor's answer was taken")
        } catch {
            XCTAssertTrue((error as? UploadError)?.errorDescription?.contains("isn't your home base") == true, "\(error)")
        }
        XCTAssertFalse(Impostor.sawAuthorization, "the token was sent to something that never proved it's the base")
        XCTAssertEqual(Set(Impostor.paths), ["/v1/hello"])
    }

    // MARK: Signed receipts

    func receipt() -> ArrivalReceipt {
        ArrivalReceipt(batchId: "bat_one", libraryId: "lib_x", locationId: "loc_raid", fromDevice: "dev_laptop",
                       files: [.init(sentPath: "iPhone/IMG_1.MOV", filedPath: "MAY-26/X/iPhone/IMG_1.MOV", bytes: 10, sha256: String(repeating: "a", count: 64)),
                               .init(sentPath: "DJI/DJI_1.MP4", filedPath: "MAY-26/X/DJI/DJI_1.MP4", bytes: 20, sha256: String(repeating: "b", count: 64))],
                       verifiedAt: Date(timeIntervalSince1970: 1_790_000_000.75))
    }

    func testAReceiptCountsOnlyWhenTheBaseSignedItWithThisMacsKey() throws {
        let key = VaultTrust.key(token: "fgt_laptop"), other = VaultTrust.key(token: "fgt_someoneelse")
        let signed = receipt().signed(key: key)
        XCTAssertTrue(signed.signatureChecks(key: key))
        XCTAssertFalse(signed.signatureChecks(key: other))
        XCTAssertFalse(receipt().signatureChecks(key: key), "an unsigned receipt checked")
        // Through the wire and back (whole seconds, files in any order): still checks.
        let wire = try IngestWire.decoder.decode(ArrivalReceipt.self, from: try VaultJSON.encoder.encode(signed))
        XCTAssertTrue(wire.signatureChecks(key: key))
        var reordered = wire
        reordered.files.reverse()
        XCTAssertTrue(reordered.signatureChecks(key: key))
        // An impostor echoing the client's own hashes back: any change, and it doesn't check.
        var forged = signed
        forged.files[0].sha256 = String(repeating: "c", count: 64)
        XCTAssertFalse(forged.signatureChecks(key: key))

        let book = ClearanceBook(folder: root.appendingPathComponent("receipts", isDirectory: true))
        XCTAssertThrowsError(try book.add(receipt(), key: key), "an unsigned receipt was kept")
        XCTAssertThrowsError(try book.add(receipt().signed(key: other), key: key), "another key's receipt was kept")
        XCTAssertNil(book.receipt(batchId: "bat_one"))
        try book.add(signed, key: key)
        XCTAssertEqual(book.receipt(batchId: "bat_one"), signed)
        XCTAssertEqual(ClearanceBook(folder: book.folder).receipt(batchId: "bat_one"), signed, "kept across launches")
        // One left on disk unsigned (by an older build, or by hand) isn't read back as proof.
        try IngestWire.encoder.encode(ArrivalReceipt(batchId: "bat_two", libraryId: "l", locationId: "l", fromDevice: "d", files: [], verifiedAt: Date()))
            .write(to: book.folder.appendingPathComponent("bat_two.json"))
        XCTAssertNil(ClearanceBook(folder: book.folder).receipt(batchId: "bat_two"))
    }

    func testTheBaseSignsAReceiptWithTheUploadingTokensKey() async throws {
        let master = root.appendingPathComponent("RAID/RawFootage", isDirectory: true)
        try FileManager.default.createDirectory(at: master, withIntermediateDirectories: true)
        server.stop()
        var configuration = server.configuration
        configuration.uploads = IngestReceiver(masterRoot: master, libraryId: "lib_x", locationId: "loc_raidzzzzzzzzzzzzzzzzzzzzzz", smallestChunk: 1)
        server = VaultServer(configuration: configuration)
        base = URL(string: "http://127.0.0.1:\(try await server.start())")!
        let token = try tokens.add(name: "Laptop", scopes: [.intake]).secret
        let endpoint = HTTPUploadEndpoint(base: base, token: token, session: session)
        let bytes = Data("a trip file".utf8)
        let sha = VaultHash.data(bytes)
        let request = UploadCreateRequest(uploadId: "upl_one", batchId: "bat_one", tripFolder: "MAY-26/X", batchFiles: 1, fromDevice: "dev_laptop",
                                          sentPath: "iPhone/IMG_1.MOV", destinationPath: "MAY-26/X/iPhone/IMG_1.MOV", bytes: Int64(bytes.count),
                                          chunkSize: 1 << 20, sha256: sha, restart: false)
        _ = try await endpoint.create(request)
        _ = try await endpoint.putChunk(uploadId: "upl_one", index: 0, data: bytes, sha256: sha)
        let done = try await endpoint.finish(uploadId: "upl_one", UploadFinishRequest(sha256: sha, batchFiles: 1))
        let receipt = try XCTUnwrap(done.receipt)
        XCTAssertNotNil(receipt.signature)
        XCTAssertTrue(receipt.signatureChecks(key: try XCTUnwrap(endpoint.receiptKey)))
        XCTAssertFalse(receipt.signatureChecks(key: VaultTrust.key(token: "fgt_someoneelse")))
    }

    // MARK: The typed address

    func testAnAddressOffYourNetworkGetsAWarning() {
        for nearby in ["http://studio.local:7788", "http://192.168.1.20:7788", "http://10.0.0.5", "http://172.20.1.1", "http://169.254.3.4",
                       "http://100.101.102.103:7788", "http://studio.tail1234.ts.net:7788", "http://[fd7a:115c:a1e0::1]:7788", "http://[fe80::1]:7788",
                       "http://[fd12:3456::1]", "http://studio:7788", "http://127.0.0.1:7788"] {
            XCTAssertNil(VaultTrust.addressWarning(URL(string: nearby)!), nearby)
        }
        for far in ["http://203.0.113.9:7788", "http://studio.example.com:7788", "http://100.200.1.1", "http://[2001:db8::1]:7788", "http://8.8.8.8"] {
            let words = VaultTrust.addressWarning(URL(string: far)!)
            XCTAssertNotNil(words, far)
            XCTAssertTrue(words?.contains("Tailscale") == true, far)
        }
    }
}
