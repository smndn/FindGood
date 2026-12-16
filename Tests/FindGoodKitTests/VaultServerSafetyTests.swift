import XCTest
import CryptoKit
import Darwin
@testable import FindGoodKit

/// Safety review, round 1 (server, path containment, cross-process locks): each test reproduces one finding on temp
/// folders only, never a real drive. Two `VaultTokens`, `VaultService` or `Library` values on the same files stand in for
/// two processes (the app and the CLI): each has its own in-process lock, so only a lock on the file keeps them apart.
final class VaultCoreSafetyTests: XCTestCase {
    var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("findgood-vault-safety-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDown() {
        LibraryStore.shared.forget()
        RecordIndex.shared.flush()
        try? FileManager.default.removeItem(at: root)
    }

    @discardableResult
    func write(_ data: Data, _ url: URL) throws -> URL {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url)
        return url
    }

    func bytes(_ count: Int, seed: UInt8) -> Data { Data((0..<count).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ Int(seed)) }) }

    func link(_ at: URL, to destination: URL) throws {
        try FileManager.default.createDirectory(at: at.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: at, withDestinationURL: destination)
    }

    /// A clip on the RAID (the master), with its record pointing there.
    func masterClip(_ path: String = "MAY-26/BOM-KUL/X4/clip.mov") throws -> (raidRoot: URL, raid: VaultLocation, record: ClipRecord, data: Data) {
        let raidRoot = root.appendingPathComponent("LocalRAID/RawFootage", isDirectory: true)
        let raid = VaultLocation(name: "LocalRAID", kind: .volume, role: .master, root: raidRoot.path, addOnly: true)
        let data = bytes(1 << 20 + 7, seed: 3)
        let file = try write(data, raidRoot.appendingPathComponent(path))
        let id = try Fingerprint.id(of: file, byteSize: Int64(data.count))
        var record = ClipRecord(id: id, source: .init(root: raidRoot.path, relativePath: path, byteSize: Int64(data.count), modified: Date()))
        record.library = .init(relativePath: path, copiedAt: Date())
        return (raidRoot, raid, record, data)
    }

    // MARK: C4: a symlinked folder on the way

    func testALinkedFolderOnTheWayIsNotInsideTheLocation() throws {
        let mirrorRoot = root.appendingPathComponent("TravelSSD/B-roll", isDirectory: true)
        let elsewhere = root.appendingPathComponent("Elsewhere", isDirectory: true)
        try write(Data("x".utf8), elsewhere.appendingPathComponent("BOM/a.mov"))
        try FileManager.default.createDirectory(at: mirrorRoot, withIntermediateDirectories: true)
        try link(mirrorRoot.appendingPathComponent("MAY-26"), to: elsewhere)

        // Through the link to outside: refused, at any depth.
        XCTAssertThrowsError(try VaultPath.file("MAY-26/BOM/a.mov", under: mirrorRoot))
        XCTAssertThrowsError(try VaultPath.file("MAY-26/BOM/new.mov", under: mirrorRoot), "a file not there yet, under a link out")
        XCTAssertThrowsError(try VaultPath.file("MAY-26", under: mirrorRoot))
        try FileManager.default.createDirectory(at: mirrorRoot.appendingPathComponent("JUN-26"), withIntermediateDirectories: true)
        try link(mirrorRoot.appendingPathComponent("JUN-26/deep"), to: elsewhere.appendingPathComponent("BOM"))
        XCTAssertThrowsError(try VaultPath.file("JUN-26/deep/a.mov", under: mirrorRoot))
        // A link that leads nowhere could be made to lead anywhere: refused.
        try link(mirrorRoot.appendingPathComponent("Dangling"), to: root.appendingPathComponent("Nothing/here"))
        XCTAssertThrowsError(try VaultPath.file("Dangling/a.mov", under: mirrorRoot))

        // Inside it stays fine: real folders, files not there yet, and a link that stays inside the location.
        XCTAssertEqual(try VaultPath.file("JUN-26/b.mov", under: mirrorRoot).path, mirrorRoot.appendingPathComponent("JUN-26/b.mov").path)
        XCTAssertEqual(try VaultPath.file("NEW/folder/c.mov", under: mirrorRoot).path, mirrorRoot.appendingPathComponent("NEW/folder/c.mov").path)
        try link(mirrorRoot.appendingPathComponent("Alias"), to: mirrorRoot.appendingPathComponent("JUN-26"))
        XCTAssertNoThrow(try VaultPath.file("Alias/b.mov", under: mirrorRoot))
        // A root that is itself a link (a drive mounted through an alias) is the location: its own folders are inside.
        let aliasRoot = root.appendingPathComponent("AliasRoot")
        try link(aliasRoot, to: mirrorRoot)
        XCTAssertNoThrow(try VaultPath.file("JUN-26/b.mov", under: aliasRoot))
        XCTAssertThrowsError(try VaultPath.file("MAY-26/BOM/a.mov", under: aliasRoot))
    }

    func testAMirrorFolderLinkedIntoTheRAIDIsNotASecondCopy() throws {
        let (raidRoot, raid, record, _) = try masterClip()
        let first = try LocationVerifier.verify(record, at: raid)
        XCTAssertEqual(first.result, .firstHash)

        // The mirror's month folder is a link to the RAID's: the "copy" there is the master's own file.
        let mirrorRoot = root.appendingPathComponent("TravelSSD/B-roll", isDirectory: true)
        try FileManager.default.createDirectory(at: mirrorRoot, withIntermediateDirectories: true)
        try link(mirrorRoot.appendingPathComponent("MAY-26"), to: raidRoot.appendingPathComponent("MAY-26"))
        let ssd = VaultLocation(name: "Travel SSD", kind: .volume, role: .mirror, root: mirrorRoot.path)
        let outcome = try? LocationVerifier.verify(first.record, at: ssd)
        XCTAssertNotEqual(outcome?.result, .matched)
        XCTAssertEqual((outcome?.record ?? first.record).verifiedCopies.map(\.at), [raid.id], "one file is one copy")
    }

    func testOneFileReachedTwoWaysIsOneCopy() throws {
        let (raidRoot, raid, record, data) = try masterClip()
        let first = try LocationVerifier.verify(record, at: raid)
        let path = record.source.relativePath

        // A hard link: no symlink anywhere, but the same file (device and inode).
        let mirrorRoot = root.appendingPathComponent("TravelSSD/B-roll", isDirectory: true)
        let copy = mirrorRoot.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: copy.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.linkItem(at: raidRoot.appendingPathComponent(path), to: copy)
        let ssd = VaultLocation(name: "Travel SSD", kind: .volume, role: .mirror, root: mirrorRoot.path)
        let linked = try LocationVerifier.verify(first.record, at: ssd)
        XCTAssertEqual(linked.result, .sameFile)
        XCTAssertNil(linked.entry.verified)
        XCTAssertEqual(linked.record.verifiedCopies.map(\.at), [raid.id])

        // The whole mirror root is a link to the RAID's: still the same file.
        let aliasRoot = root.appendingPathComponent("AliasSSD")
        try link(aliasRoot, to: raidRoot)
        let alias = VaultLocation(name: "Alias SSD", kind: .volume, role: .mirror, root: aliasRoot.path)
        XCTAssertEqual(try LocationVerifier.verify(first.record, at: alias).result, .sameFile)

        // Two mirrors that are one file: the second doesn't count once the first does.
        try FileManager.default.removeItem(at: copy)
        try write(data, copy)
        let matched = try LocationVerifier.verify(first.record, at: ssd)
        XCTAssertEqual(matched.result, .matched)
        let secondRoot = root.appendingPathComponent("Studio/B-roll", isDirectory: true)
        try FileManager.default.createDirectory(at: secondRoot.appendingPathComponent(path).deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.linkItem(at: copy, to: secondRoot.appendingPathComponent(path))
        let studio = VaultLocation(name: "Studio SSD", kind: .volume, role: .mirror, root: secondRoot.path)
        let attached = [AttachedLocation(location: raid, root: raidRoot), AttachedLocation(location: ssd, root: mirrorRoot)]
        let second = try LocationVerifier.verify(matched.record, at: studio, alongside: attached)
        XCTAssertEqual(second.result, .sameFile)
        XCTAssertEqual(Set(second.record.verifiedCopies.map(\.at)), [raid.id, ssd.id])
        // A real second copy still counts.
        try FileManager.default.removeItem(at: secondRoot.appendingPathComponent(path))
        try write(data, secondRoot.appendingPathComponent(path))
        let real = try LocationVerifier.verify(matched.record, at: studio, alongside: attached)
        XCTAssertEqual(real.result, .matched)
        XCTAssertEqual(Set(real.record.verifiedCopies.map(\.at)), [raid.id, ssd.id, studio.id])
    }

    // MARK: H11: two processes at once

    func testTwoProcessesLabellingMakeOneId() throws {
        let library = Library(root: root.appendingPathComponent("Race"))
        try library.prepare()
        // A library from before library.json had an id.
        try write(Data(#"{"schema":"findgood.library.v1","kind":"broll","name":"Race"}"#.utf8), library.infoURL)
        var ids = [String?](repeating: nil, count: 12)
        let lock = NSLock()
        DispatchQueue.concurrentPerform(iterations: 12) { n in
            let id = try? Library(root: library.root).label(.broll).id
            lock.withLock { ids[n] = id }
        }
        XCTAssertEqual(ids.compactMap { $0 }.count, 12)
        XCTAssertEqual(Set(ids.compactMap { $0 }).count, 1, "\(ids)")
        XCTAssertEqual(library.info()?.id, ids[0])
    }

    func testTwoProcessesWritingTokensLoseNothing() throws {
        let url = root.appendingPathComponent("Support/vault-tokens.json")
        let app = VaultTokens(url: url), cli = VaultTokens(url: url)
        DispatchQueue.concurrentPerform(iterations: 40) { n in
            _ = try? (n % 2 == 0 ? app : cli).add(name: "Device \(n)", scopes: [.read])
        }
        XCTAssertEqual(Set(VaultTokens(url: url).list().map(\.name)).count, 40)
        // A revoke from one isn't undone by the other noting a use.
        let (secret, _) = try app.add(name: "Revoked", scopes: [.read])
        XCTAssertNotNil(cli.check(secret))
        XCTAssertEqual(try app.revoke("Revoked"), 1)
        XCTAssertNil(cli.check(secret))
        XCTAssertFalse(VaultTokens(url: url).list().contains { $0.name == "Revoked" })
    }

    func testTokensFileIsNeverReadableByOthers() throws {
        let url = root.appendingPathComponent("Support/vault-tokens.json")
        let tokens = VaultTokens(url: url)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let seen = ModesSeen()
        let done = ManagedFlag()
        let watcher = Thread {
            while !done.isSet {
                var info = stat()
                if stat(url.path, &info) == 0 { seen.add(info.st_mode & 0o777) }
                // Any scratch file beside it, too.
                for name in (try? FileManager.default.contentsOfDirectory(atPath: url.deletingLastPathComponent().path)) ?? [] {
                    if stat(url.deletingLastPathComponent().appendingPathComponent(name).path, &info) == 0, info.st_mode & S_IFMT == S_IFREG {
                        seen.add(info.st_mode & 0o777)
                    }
                }
            }
        }
        watcher.start()
        // The file made new each time (the first token on a Mac), and changed in place.
        for n in 0..<200 {
            try? FileManager.default.removeItem(at: url)
            _ = try tokens.add(name: "Device \(n)", scopes: [.read])
            _ = try tokens.makePairCode(name: "Code \(n)", scopes: [.read])
        }
        done.set()
        while !watcher.isFinished { Thread.sleep(forTimeInterval: 0.01) }
        XCTAssertFalse(seen.all.isEmpty)
        XCTAssertEqual(seen.all, [0o600], "modes seen: \(seen.all.map { String($0, radix: 8) })")
    }

    func testTwoProcessesCountRevisionsWithoutRepeats() throws {
        let library = Library(root: root.appendingPathComponent("Base"))
        try library.label(.broll)
        try library.claimRevisions()
        let start = library.revisionCounter()?.rev ?? 0
        var revs = [Int?](repeating: nil, count: 30)
        let lock = NSLock()
        DispatchQueue.concurrentPerform(iterations: 30) { n in
            let record = ClipRecord(id: "fg1-rev\(n)", source: .init(root: "/raid", relativePath: "c\(n).mov", byteSize: 1, modified: Date()))
            let rev = try? Library(root: library.root).write(record, sidecar: false).rev
            lock.withLock { revs[n] = rev }
        }
        XCTAssertEqual(Set(revs.compactMap { $0 }).count, 30, "\(revs)")
        XCTAssertEqual(library.revisionCounter()?.rev, start + 30)
    }

    // MARK: M2: who may connect in `lan` mode

    func testListenFilterReadsTheAddressBytes() {
        let nearby = ["127.0.0.1", "127.5.6.7", "10.0.0.4", "192.168.1.20", "172.16.0.1", "172.31.255.255", "169.254.3.3", "100.64.0.1", "100.127.255.254",
                      "::1", "fe80::1", "fe80::1%en0", "febf:ffff::1", "fc00::1", "fd12:3456::1", "fd7a:115c:a1e0::1", "fd7a:115c:a1e0:ab12::99",
                      "::ffff:192.168.1.20"]
        for address in nearby { XCTAssertTrue(HTTPServer.isNearby(address), address) }
        let far = ["8.8.8.8", "172.32.0.1", "172.15.0.1", "100.128.0.1", "100.63.255.255", "11.0.0.1", "0.0.0.0", "255.255.255.255",
                   // Not private: leading zeros dropped from the first group made these look like fc…/fd…/fe8… as text.
                   "fc::1", "fd0::1", "fe8::1", "fd::1", "fe9:1::1", "fec0::1", "ff02::1", "2001:4860::1", "::", "::ffff:8.8.8.8",
                   // Not addresses at all.
                   "", "localhost", "10.0.0", "10.0.0.256", "10.999.0.1", "10.0.0.1.5", "1o.0.0.1", "fe80::zz", "fd7a::1::2"]
        for address in far { XCTAssertFalse(HTTPServer.isNearby(address), address) }
    }
}

/// The server's own safety, over real HTTP on 127.0.0.1 (an ephemeral port, stopped after each test).
final class VaultServerSafetyTests: XCTestCase {
    var folder: URL!
    var broll: Library!
    var overlay: Library!
    var tokens: VaultTokens!
    var server: VaultServer!
    var base: URL!
    var admin: String!
    let session = URLSession(configuration: .ephemeral)

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("vault-server-safety-\(UUID().uuidString)", isDirectory: true)
        broll = Library(root: folder.appendingPathComponent("BRoll", isDirectory: true))
        overlay = Library(root: folder.appendingPathComponent("Overlay", isDirectory: true))
        try broll.label(.broll, name: "B-roll")
        try overlay.label(.overlay, name: "Overlay")
        tokens = VaultTokens(url: folder.appendingPathComponent("tokens.json"))
        admin = try tokens.add(name: "Test admin", scopes: [.admin]).secret
        server = VaultServer(configuration: configuration())
        base = URL(string: "http://127.0.0.1:\(try await server.start())")!
    }

    override func tearDown() async throws {
        server?.stop()
        VaultService.intakeWillFile = nil
        LibraryStore.shared.forget()
        if let folder { try? FileManager.default.removeItem(at: folder) }
    }

    func configuration() -> VaultServer.Configuration {
        VaultServer.Configuration(libraries: [broll, overlay], name: "Test base", version: "test", port: 0, listen: .local,
                                  stateFolder: folder.appendingPathComponent("state", isDirectory: true), tokens: tokens)
    }

    /// A kept clip of made-up bytes (a .mov by name), with a record and a sheet.
    @discardableResult
    func clip(_ relative: String, in library: Library? = nil, seed: UInt8 = 1, description: String = "Qantas A380 at dusk") throws -> String {
        let library = library ?? broll!
        let file = library.root.appendingPathComponent(relative)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let data = Data((0..<300_000).map { UInt8(truncatingIfNeeded: $0 &* 7 &+ Int(seed)) })
        try data.write(to: file)
        let id = try Fingerprint.id(of: file, byteSize: Int64(data.count))
        var record = ClipRecord(id: id, source: .init(root: library.root.path, relativePath: relative, byteSize: Int64(data.count), modified: Date()))
        record.media = ClipRecord.Media(durationSeconds: 3, width: 320, height: 180)
        record.classification = ClipRecord.Classification(tier: .definitely, kind: .bRoll, confidence: 0.9, description: description, tags: ["dusk"],
                                                          facets: ["airlines": ["Qantas"]], quality: 4, shot: .init(type: "wide", motion: "static", creatorInFrame: false),
                                                          shots: [], reason: "", model: "test", effort: nil, briefId: "test", at: Date())
        record.library = ClipRecord.LibraryCopy(relativePath: relative, copiedAt: Date())
        record.review = .init(decision: .keep)
        try library.save(record)
        try Data("sheet".utf8).write(to: library.sheetURL(id))
        return id
    }

    func call(_ method: String, _ path: String, token: String? = nil, headers: [String: String] = [:], body: Data? = nil) async throws -> (Int, Data, HTTPURLResponse) {
        var request = URLRequest(url: URL(string: path, relativeTo: base)!)
        request.httpMethod = method
        if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        let (data, response) = if let body { try await session.upload(for: request, from: body) } else { try await session.data(for: request) }
        let http = response as! HTTPURLResponse
        return (http.statusCode, data, http)
    }

    // MARK: H3: numbers from a client never trap

    func testSearchCursorsThatArentOnesAreRefused() async throws {
        try clip("MAY-26/a.mov", seed: 1)
        try clip("MAY-26/b.mov", seed: 2)
        for cursor in ["-1", "-9223372036854775808", "abc", "1.5", "99999999999999999999999", " 1 2"] {
            let (status, data, _) = try await call("POST", "/v1/search", token: admin, body: try VaultJSON.encoder.encode(VaultSearchRequest(text: "", cursor: cursor)))
            XCTAssertEqual(status, 400, "\(cursor): \(String(data: data, encoding: .utf8) ?? "")")
        }
        // Past the end: an empty page, not a crash.
        for cursor in ["2", "9223372036854775807"] {
            let result = try await server.service.search(VaultSearchRequest(text: "", cursor: cursor))
            XCTAssertTrue(result.hits.isEmpty, cursor)
            XCTAssertNil(result.nextCursor, cursor)
        }
        let first = try await server.service.search(VaultSearchRequest(text: "", limit: 1))
        XCTAssertEqual(first.nextCursor, "1")
        // Limits out of range are brought in, both ways.
        let wide = try await server.service.search(VaultSearchRequest(text: "", limit: Int.max))
        XCTAssertEqual(wide.hits.count, 2)
        let narrow = try await server.service.search(VaultSearchRequest(text: "", limit: Int.min))
        XCTAssertEqual(narrow.hits.count, 1)
        // Other numbers in paths and queries.
        let id = try clip("MAY-26/c.mov", seed: 3)
        for page in ["0.jpg", "-1.jpg", "99999999999999999999.jpg", "9223372036854775807.jpg", "nan.jpg"] {
            let (status, _, _) = try await call("GET", "/v1/clips/\(id)/sheet/\(page)", token: admin)
            XCTAssertTrue([400, 404].contains(status), "\(page): \(status)")
        }
        for query in ["since=-9223372036854775808&limit=-9223372036854775808", "since=9223372036854775807&limit=9223372036854775807", "since=abc&limit=1e999"] {
            let (status, _, _) = try await call("GET", "/v1/changes?\(query)", token: admin)
            XCTAssertEqual(status, 200, query)
        }
    }

    func testMCPNumbersThatArentNumbersAreRefused() async throws {
        let id = try clip("MAY-26/a.mov")
        let mcp = VaultMCP(calls: server.service, localFiles: false, version: "test")
        let fuzz: [Any] = ["Infinity", "-Infinity", "NaN", "nan", 1e30, -1e30, Double.greatestFiniteMagnitude, "1e400", "9223372036854775808", 9.3e18, "12abc", 2.5]
        for value in fuzz {
            for (tool, key) in [("findgood_search", "limit"), ("findgood_search", "min_quality"), ("findgood_sheet", "page"), ("findgood_suggest", "rating"),
                                ("findgood_transcript", "start"), ("findgood_resolve", "end"), ("findgood_export", "handles")] {
                var arguments: [String: Any] = ["clip_id": id, "query": "qantas", key: value]
                if tool == "findgood_resolve" { arguments["start"] = 0 }
                let result = await mcp.call(tool, arguments)
                // Answered (as an error, or ignored where a number can't hurt), never a trap.
                XCTAssertNotNil(result["content"], "\(tool) \(key)=\(value)")
                if ["limit", "page", "rating", "min_quality"].contains(key), !(value is Double && (value as! Double) == 2.5) {
                    XCTAssertEqual(result["isError"] as? Bool, true, "\(tool) \(key)=\(value)")
                }
            }
        }
        // Real numbers still work, as numbers or as text.
        for limit in [3, "3", 3.0] as [Any] {
            let result = await mcp.call("findgood_search", ["query": "qantas", "limit": limit])
            XCTAssertEqual(result["isError"] as? Bool, false, "\(limit)")
        }
    }

    // MARK: M3: a file's name can't add a header

    func testAFileNameCantAddHeaders() async throws {
        let id = try clip("MAY-26/evil\r\nX-Evil: 1\r\n\r\n<html>.mov")
        let (status, _, response) = try await call("GET", "/v1/clips/\(id)/original", token: admin)
        XCTAssertEqual(status, 200)
        XCTAssertNil(response.value(forHTTPHeaderField: "X-Evil"))
        let disposition = try XCTUnwrap(response.value(forHTTPHeaderField: "Content-Disposition"))
        XCTAssertFalse(disposition.contains("\r") || disposition.contains("\n"), disposition)
        XCTAssertTrue(disposition.contains("filename*=UTF-8''evil%0D%0AX-Evil%3A%201%0D%0A%0D%0A%3Chtml%3E.mov"), disposition)

        XCTAssertEqual(VaultServer.contentDisposition("Qantas – “747”.mov"),
                       "inline; filename=\"Qantas _ _747_.mov\"; filename*=UTF-8''Qantas%20%E2%80%93%20%E2%80%9C747%E2%80%9D.mov")
        XCTAssertEqual(VaultServer.contentDisposition("a\"b\\c;d%e.mov"), "inline; filename=\"a_b_c;d%e.mov\"; filename*=UTF-8''a%22b%5Cc%3Bd%25e.mov")
    }

    // MARK: M8: sheets only from the sheets folder

    func testASheetLinkedOutOfTheSheetsFolderIsNotSent() async throws {
        let id = try clip("MAY-26/a.mov")
        let secret = folder.appendingPathComponent("secret.txt")
        try Data("not for the network".utf8).write(to: secret)
        try FileManager.default.removeItem(at: broll.sheetURL(id))
        try FileManager.default.createSymbolicLink(at: broll.sheetURL(id), withDestinationURL: secret)
        let (status, data, _) = try await call("GET", "/v1/clips/\(id)/sheet/1.jpg", token: admin)
        XCTAssertNotEqual(status, 200)
        XCTAssertFalse(String(data: data, encoding: .utf8)?.contains("not for the network") ?? false)
        do { _ = try await server.service.sheet(id, page: 1); XCTFail("sent") } catch { XCTAssertEqual((error as? VaultError)?.status, 403) }

        // The sheets folder itself linked elsewhere: refused too.
        let other = try clip("MAY-26/b.mov", seed: 2)
        let away = folder.appendingPathComponent("away", isDirectory: true)
        try FileManager.default.createDirectory(at: away, withIntermediateDirectories: true)
        try Data("away".utf8).write(to: away.appendingPathComponent("\(other).jpg"))
        try FileManager.default.removeItem(at: broll.sheets)
        try FileManager.default.createSymbolicLink(at: broll.sheets, withDestinationURL: away)
        let (moved, _, _) = try await call("GET", "/v1/clips/\(other)/sheet/1.jpg", token: admin)
        XCTAssertNotEqual(moved, 200)
    }

    func testARealSheetIsStillSent() async throws {
        let id = try clip("MAY-26/a.mov")
        let (status, data, _) = try await call("GET", "/v1/clips/\(id)/sheet/1.jpg", token: admin)
        XCTAssertEqual(status, 200)
        XCTAssertEqual(data, Data("sheet".utf8))
    }

    // MARK: H7: intake stages, checks and files without overwriting

    func found(_ name: String, seed: UInt8) throws -> URL {
        let url = folder.appendingPathComponent("elsewhere/\(UUID().uuidString)/\(name)")
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data((0..<200_000).map { UInt8(truncatingIfNeeded: $0 &* 13 &+ Int(seed)) }).write(to: url)
        return url
    }

    func testIntakeNeverWritesThroughALinkedFolder() async throws {
        let outside = folder.appendingPathComponent("outside", isDirectory: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: overlay.root.appendingPathComponent("Found"), withDestinationURL: outside)
        let file = try found("Clip.mov", seed: 1)
        do { _ = try await server.service.intake(file: file, provenance: VaultIntakeProvenance(fileName: "Clip.mov")); XCTFail("filed through a link") } catch {}
        XCTAssertEqual(try FileManager.default.subpathsOfDirectory(atPath: outside.path), [])

        try FileManager.default.removeItem(at: overlay.root.appendingPathComponent("Found"))
        try FileManager.default.createDirectory(at: overlay.root.appendingPathComponent("Found"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: overlay.root.appendingPathComponent("Found/intake"), withDestinationURL: outside)
        do { _ = try await server.service.intake(file: file, provenance: VaultIntakeProvenance(fileName: "Clip.mov")); XCTFail("filed through a link") } catch {}
        XCTAssertEqual(try FileManager.default.subpathsOfDirectory(atPath: outside.path), [])
        XCTAssertTrue(overlay.loadRecords().isEmpty)
    }

    func testIntakeStagesHiddenThenFilesUnderAFreeName() async throws {
        let file = try found("Qantas - Farewell.mov", seed: 4)
        let hash = VaultHash.data(try Data(contentsOf: file))
        let intake = overlay.root.appendingPathComponent("Found/intake", isDirectory: true)
        let staged = StagedSeen()
        VaultService.intakeWillFile = { partial, wanted in
            staged.add(partial.lastPathComponent)
            // Nothing visible yet: only the hidden part.
            let visible = ((try? FileManager.default.contentsOfDirectory(atPath: intake.path)) ?? []).filter { !$0.hasPrefix(".") }
            staged.visible(visible)
            // Another process takes the name in the meantime: it must never be written over.
            try? Data("someone else's".utf8).write(to: wanted)
        }
        let result = try await server.service.intake(file: file, provenance: VaultIntakeProvenance(fileName: "Qantas - Farewell.mov"))
        VaultService.intakeWillFile = nil
        XCTAssertEqual(staged.names.count, 1)
        XCTAssertTrue(staged.names[0].hasPrefix(".") && staged.names[0].hasSuffix(".partial"), staged.names[0])
        XCTAssertEqual(staged.seenVisible, [[]])
        XCTAssertEqual(result.path, "Found/intake/Qantas - Farewell 2.mov")
        XCTAssertEqual(try Data(contentsOf: intake.appendingPathComponent("Qantas - Farewell.mov")), Data("someone else's".utf8))
        XCTAssertEqual(VaultHash.data(try Data(contentsOf: overlay.root.appendingPathComponent(result.path))), hash)
        // No part left behind; the record carries the hash and a verified copy here.
        XCTAssertFalse(try FileManager.default.contentsOfDirectory(atPath: intake.path).contains { $0.hasSuffix(".partial") })
        let record = try XCTUnwrap(try overlay.record(result.clipId))
        XCTAssertEqual(record.sha256, hash)
        XCTAssertEqual(result.sha256, hash)
    }

    func testIntakeSetsTheRecordsHash() async throws {
        let file = try found("Clip.mov", seed: 5)
        let result = try await server.service.intake(file: file, provenance: VaultIntakeProvenance(fileName: "Clip.mov"))
        let record = try XCTUnwrap(try overlay.record(result.clipId))
        XCTAssertEqual(record.sha256, VaultHash.data(try Data(contentsOf: file)))
        XCTAssertFalse(try FileManager.default.contentsOfDirectory(atPath: overlay.root.appendingPathComponent("Found/intake").path).contains { $0.hasPrefix(".") })
    }

    // MARK: H11: uses from two processes

    func testUsesFromTwoProcessesAreAllKept() async throws {
        let id = try clip("MAY-26/a.mov")
        let other = VaultService(configuration: configuration())
        let services = [server.service, other]
        try await withThrowingTaskGroup(of: Void.self) { group in
            for n in 0..<24 {
                group.addTask { _ = try await services[n % 2].recordUse(id, VaultUsageRequest(project: "Video \(n)")) }
            }
            try await group.waitForAll()
        }
        let record = try XCTUnwrap(try broll.record(id))
        XCTAssertEqual(record.usage?.count, 24)
        XCTAssertEqual(Set(record.usage?.map(\.project) ?? []).count, 24)
    }

    func testSuggestionsFromTwoProcessesAreAllKept() async throws {
        let id = try clip("MAY-26/a.mov")
        let other = VaultService(configuration: configuration())
        let services = [server.service, other]
        try await withThrowingTaskGroup(of: Void.self) { group in
            for n in 0..<40 {
                group.addTask { _ = try services[n % 2].suggest(id, VaultSuggestion(note: String(repeating: "n\(n) ", count: 400)), from: "agent") }
            }
            try await group.waitForAll()
        }
        let lines = try String(contentsOf: broll.workspace.appendingPathComponent("suggestions.jsonl"), encoding: .utf8).split(separator: "\n")
        XCTAssertEqual(lines.count, 40)
        for line in lines { XCTAssertNoThrow(try VaultJSON.decoder.decode(VaultSuggestionEntry.self, from: Data(line.utf8))) }
    }
}

private final class ModesSeen: @unchecked Sendable {
    private let lock = NSLock()
    private var modes: Set<mode_t> = []
    func add(_ mode: mode_t) { _ = lock.withLock { modes.insert(mode) } }
    var all: Set<mode_t> { lock.withLock { modes } }
}

private final class ManagedFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var isSet: Bool { lock.withLock { value } }
    func set() { lock.withLock { value = true } }
}

private final class StagedSeen: @unchecked Sendable {
    private let lock = NSLock()
    private var all: [String] = []
    private var lists: [[String]] = []
    func add(_ name: String) { lock.withLock { all.append(name) } }
    func visible(_ names: [String]) { lock.withLock { lists.append(names) } }
    var names: [String] { lock.withLock { all } }
    var seenVisible: [[String]] { lock.withLock { lists } }
}
