import XCTest
import AVFoundation
import ImageIO
import UniformTypeIdentifiers
@testable import FindGoodKit

/// The home base's service on a synthetic library in a temporary folder, over real HTTP on 127.0.0.1 (an ephemeral port,
/// stopped after each test). Never the real drives.
final class VaultServerTests: XCTestCase {
    var folder: URL!
    var broll: Library!
    var overlay: Library!
    var tokens: VaultTokens!
    var server: VaultServer!
    var base: URL!
    var clipId: String!
    var clipFile: URL!
    var admin: String!
    let session = URLSession(configuration: .ephemeral)

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("vault-server-\(UUID().uuidString)", isDirectory: true)
        broll = Library(root: folder.appendingPathComponent("BRoll", isDirectory: true))
        overlay = Library(root: folder.appendingPathComponent("Overlay", isDirectory: true))
        try broll.label(.broll, name: "Flight Formula B-roll")
        try overlay.label(.overlay, name: "Overlay")

        // A kept clip, classified, with a sheet.
        clipFile = broll.root.appendingPathComponent("MAY-26/BOM-KUL/X4/VID_0001.mov")
        try await DeliveryLaneTests.movie(at: clipFile, seconds: 3, width: 320, height: 180)
        clipId = try record(for: clipFile, description: "Qantas A380 taking off at dusk", shots: [
            shot(0, 1.5, "Qantas A380 rolling down the runway"), shot(1.5, 3, "Wing over the city lights"),
        ])
        try jpeg(width: 2400, height: 1200).write(to: broll.sheetURL(clipId))

        tokens = VaultTokens(url: folder.appendingPathComponent("tokens.json"))
        admin = try tokens.add(name: "Test admin", scopes: [.admin]).secret
        var configuration = VaultServer.Configuration(libraries: [broll, overlay], name: "Test base", version: "test", port: 0, listen: .local,
                                                      stateFolder: folder.appendingPathComponent("state", isDirectory: true), tokens: tokens)
        configuration.chunkLimit = 1 << 20
        server = VaultServer(configuration: configuration)
        let port = try await server.start()
        base = URL(string: "http://127.0.0.1:\(port)")!
    }

    override func tearDown() async throws {
        server?.stop()
        if let folder { try? FileManager.default.removeItem(at: folder) }
    }

    // MARK: Fixtures

    func shot(_ start: Double, _ end: Double, _ description: String) -> ClipRecord.ShotSpan {
        ClipRecord.ShotSpan(start: start, end: end, description: description, subjects: [], size: "wide", motion: "static", role: "cutaway", quality: 4, hero: false)
    }

    @discardableResult
    func record(for file: URL, in library: Library? = nil, relativePath: String? = nil, description: String, shots: [ClipRecord.ShotSpan] = [],
                review: ClipRecord.Review.Decision? = .keep) throws -> String {
        let library = library ?? broll!
        let bytes = (try FileManager.default.attributesOfItem(atPath: file.path)[.size] as! NSNumber).int64Value
        let id = try Fingerprint.id(of: file, byteSize: bytes)
        let relative = relativePath ?? String(file.standardizedFileURL.path.dropFirst(library.root.path.count + 1))
        var record = ClipRecord(id: id, source: .init(root: library.root.path, relativePath: relative, byteSize: bytes, modified: Date()))
        record.media = ClipRecord.Media(durationSeconds: 3, width: 320, height: 180)
        record.classification = ClipRecord.Classification(tier: .definitely, kind: .bRoll, confidence: 0.9, description: description, tags: ["dusk"],
                                                          facets: ["airlines": ["Qantas"]], quality: 4, shot: .init(type: "wide", motion: "static", creatorInFrame: false),
                                                          shots: shots, reason: "", model: "test", effort: nil, briefId: "test", at: Date())
        record.library = ClipRecord.LibraryCopy(relativePath: relative, copiedAt: Date())
        if let review { record.review = .init(decision: review) }
        try library.save(record)
        return id
    }

    func jpeg(width: Int, height: Int) throws -> Data {
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.setFillColor(CGColor(red: 0.2, green: 0.4, blue: 0.8, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let out = NSMutableData()
        let destination = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, context.makeImage()!, nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return out as Data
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

    func errorCode(_ data: Data) -> String? { try? VaultJSON.decoder.decode(VaultErrorBody.self, from: data).error }

    var client: VaultClient { VaultClient(base: base, token: admin, session: session) }

    // MARK: Auth

    func testAuthAndScopes() async throws {
        // No token: 401 as JSON.
        var (status, data, response) = try await call("GET", "/v1/libraries")
        XCTAssertEqual(status, 401)
        XCTAssertEqual(errorCode(data), "unauthorized")
        XCTAssertNotNil(response.value(forHTTPHeaderField: "WWW-Authenticate"))
        // A wrong token: 401.
        (status, data, _) = try await call("GET", "/v1/libraries", token: "fgt_nottherightone")
        XCTAssertEqual(status, 401)

        let reader = try tokens.add(name: "Reader", scopes: [.read]).secret
        (status, data, _) = try await call("GET", "/v1/libraries", token: reader)
        XCTAssertEqual(status, 200)
        let libraries = try VaultJSON.decoder.decode([VaultLibrarySummary].self, from: data)
        XCTAssertEqual(Set(libraries.map(\.kind)), ["broll", "overlay"])
        XCTAssertEqual(libraries.first { $0.kind == "broll" }?.clips, 1)

        // Read can't fetch originals, preview, write a suggestion or take intake: 403 with words.
        (status, data, _) = try await call("GET", "/v1/clips/\(clipId!)/original", token: reader)
        XCTAssertEqual(status, 403)
        XCTAssertEqual(errorCode(data), "forbidden")
        XCTAssertTrue(try VaultJSON.decoder.decode(VaultErrorBody.self, from: data).message.contains("original"))
        (status, _, _) = try await call("GET", "/v1/clips/\(clipId!)/preview", token: reader)
        XCTAssertEqual(status, 403)
        (status, _, _) = try await call("POST", "/v1/clips/\(clipId!)/suggest", token: reader, body: Data(#"{"rating":3}"#.utf8))
        XCTAssertEqual(status, 403)
        // A refused upload is answered before its body is read.
        (status, _, _) = try await call("POST", "/v1/intake", token: reader, body: Data(repeating: 1, count: 200_000))
        XCTAssertEqual(status, 403)

        // Health answers without a token, but says little.
        (status, data, _) = try await call("GET", "/v1/health")
        XCTAssertEqual(status, 200)
        var health = try VaultJSON.decoder.decode(VaultHealth.self, from: data)
        XCTAssertEqual(health.name, "Test base")
        XCTAssertNil(health.libraries)
        (status, data, _) = try await call("GET", "/v1/health", token: reader)
        health = try VaultJSON.decoder.decode(VaultHealth.self, from: data)
        XCTAssertEqual(health.libraries?.count, 2)
        XCTAssertEqual(health.scopes, [.read])

        // Revoked: 401 at once.
        XCTAssertEqual(try tokens.revoke("Reader"), 1)
        (status, _, _) = try await call("GET", "/v1/libraries", token: reader)
        XCTAssertEqual(status, 401)

        // Only hashes are kept.
        let stored = try String(contentsOf: tokens.url, encoding: .utf8)
        XCTAssertFalse(stored.contains(admin))
        XCTAssertTrue(stored.contains(VaultTokens.hash(admin)))
    }

    func testPairingCodeIsSingleUse() async throws {
        let code = try tokens.makePairCode(name: "iPad", scopes: [.read, .preview], kind: .device)
        XCTAssertEqual(code.count, 6)
        XCTAssertTrue(code.allSatisfy(\.isNumber))
        let paired = try await VaultClient.pair(base: base, code: code, deviceName: "Simon's iPad", session: session)
        XCTAssertEqual(paired.scopes, [.read, .preview])
        XCTAssertEqual(paired.name, "Simon's iPad")
        XCTAssertEqual(paired.kind, .device)
        // A device's pass signs its calls (it's never sent as Bearer).
        let device = VaultClient(base: base, token: paired.token, pinnedBaseId: paired.baseId, session: session)
        _ = try await device.libraries()
        do {
            _ = try await device.download(clip: clipId!, to: folder.appendingPathComponent("not-allowed.mov"))
            XCTFail("a pass without original got the original")
        } catch let error as VaultError { XCTAssertEqual(error.status, 403) }

        // Used once: never again.
        do {
            _ = try await VaultClient.pair(base: base, code: code, deviceName: nil, session: session)
            XCTFail("a code worked twice")
        } catch let error as VaultError { XCTAssertEqual(error.status, 403) }

        // Ten minutes, then gone.
        let old = try tokens.makePairCode(scopes: [.read], now: Date().addingTimeInterval(-11 * 60))
        XCTAssertThrowsError(try tokens.pair(code: old, deviceName: nil))

        // Too many wrong codes cancel every waiting one.
        let waiting = try tokens.makePairCode(scopes: [.read])
        var statuses: [Int] = []
        for _ in 0..<VaultTokens.maxWrongCodes {
            do { _ = try tokens.pair(code: waiting == "000000" ? "000001" : "000000", deviceName: nil) } catch { statuses.append((error as? VaultError)?.status ?? 0) }
        }
        // Wrong tries above count too, so the tenth came within this loop.
        XCTAssertEqual(statuses.filter { $0 == 429 }.count, 1, "\(statuses)")
        XCTAssertEqual(Set(statuses), [403, 429])
        XCTAssertThrowsError(try tokens.pair(code: waiting, deviceName: nil))
    }

    // MARK: Files

    func testRanges() async throws {
        let whole = try Data(contentsOf: clipFile)
        let size = whole.count
        XCTAssertGreaterThan(size, 2000)
        let path = "/v1/clips/\(clipId!)/original"

        var (status, data, response) = try await call("GET", path, token: admin)
        XCTAssertEqual(status, 200)
        XCTAssertEqual(data, whole)
        XCTAssertEqual(response.value(forHTTPHeaderField: "Accept-Ranges"), "bytes")

        let end = size - 1
        let cases: [(String, Data, String)] = [
            ("bytes=0-99", whole.subdata(in: 0..<100), "bytes 0-99/\(size)"),
            ("bytes=1000-1999", whole.subdata(in: 1000..<2000), "bytes 1000-1999/\(size)"),
            ("bytes=\(size - 50)-", whole.subdata(in: (size - 50)..<size), "bytes \(size - 50)-\(end)/\(size)"),
            ("bytes=-100", whole.subdata(in: (size - 100)..<size), "bytes \(size - 100)-\(end)/\(size)"),
            ("bytes=\(size - 10)-\(size + 500)", whole.subdata(in: (size - 10)..<size), "bytes \(size - 10)-\(end)/\(size)"),
        ]
        for (header, expected, contentRange) in cases {
            (status, data, response) = try await call("GET", path, token: admin, headers: ["Range": header])
            XCTAssertEqual(status, 206, header)
            XCTAssertEqual(data, expected, header)
            XCTAssertEqual(response.value(forHTTPHeaderField: "Content-Range"), contentRange, header)
        }
        (status, data, response) = try await call("GET", path, token: admin, headers: ["Range": "bytes=\(size)-"])
        XCTAssertEqual(status, 416)
        XCTAssertEqual(response.value(forHTTPHeaderField: "Content-Range"), "bytes */\(size)")
        XCTAssertEqual(errorCode(data), "range_not_satisfiable")

        XCTAssertEqual(ByteRange.parse("bytes=-0", size: 10), .unsatisfiable)
        XCTAssertEqual(ByteRange.parse("bytes=0-1,4-5", size: 10), .whole)
        XCTAssertEqual(ByteRange.parse("bytes=5-2", size: 10), .whole)
        XCTAssertEqual(ByteRange.parse("items=0-1", size: 10), .whole)
        XCTAssertEqual(ByteRange.parse("bytes=-20", size: 10), .part(start: 0, end: 9))

        // HEAD: the headers, no body.
        (status, data, response) = try await call("HEAD", path, token: admin)
        XCTAssertEqual(status, 200)
        XCTAssertEqual(response.value(forHTTPHeaderField: "Content-Length"), String(size))
        XCTAssertTrue(data.isEmpty)

        // The sheet too.
        (status, data, response) = try await call("GET", "/v1/clips/\(clipId!)/sheet/1.jpg", token: admin)
        XCTAssertEqual(status, 200)
        XCTAssertEqual(response.value(forHTTPHeaderField: "Content-Type"), "image/jpeg")
        (status, _, _) = try await call("GET", "/v1/clips/\(clipId!)/sheet/2.jpg", token: admin)
        XCTAssertEqual(status, 404)
    }

    func testDownloadResumesAndMeasuresSpeed() async throws {
        let whole = try Data(contentsOf: clipFile)
        let target = folder.appendingPathComponent("downloads/clip.mov")
        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try whole.prefix(1234).write(to: target)
        let reports = Reports()
        let done = try await client.download(clip: clipId, to: target, expectedSHA256: VaultHash.data(whole)) { reports.add($0) }
        XCTAssertEqual(try Data(contentsOf: target), whole)
        XCTAssertEqual(done.transferred, Int64(whole.count - 1234))
        XCTAssertGreaterThan(done.bytesPerSecond, 0)
        XCTAssertEqual(reports.last?.bytesDone, Int64(whole.count))

        // Already whole: nothing more is moved.
        let again = try await client.download(clip: clipId, to: target, expectedSHA256: VaultHash.data(whole))
        XCTAssertEqual(again.transferred, 0)

        // A section.
        let part = folder.appendingPathComponent("downloads/part.bin")
        _ = try await client.download(clip: clipId, to: part, range: 100..<600)
        XCTAssertEqual(try Data(contentsOf: part), whole[100..<600])

        // A wrong hash throws.
        do {
            _ = try await client.download(clip: clipId, to: folder.appendingPathComponent("downloads/bad.mov"), expectedSHA256: String(repeating: "0", count: 64))
            XCTFail("A wrong hash should throw")
        } catch { XCTAssertEqual((error as? VaultError)?.status, 409) }
    }

    func testPathEscapeIsRefused() async throws {
        // A record whose path climbs out of the library.
        let outside = folder.appendingPathComponent("outside/secret.mov")
        try await DeliveryLaneTests.movie(at: outside, seconds: 1, width: 64, height: 64)
        let climbing = try record(for: outside, relativePath: "../outside/secret.mov", description: "Climbs out")
        var (status, data, _) = try await call("GET", "/v1/clips/\(climbing)/original", token: admin)
        XCTAssertEqual(status, 403)
        XCTAssertEqual(errorCode(data), "forbidden")

        // A symlink inside the library pointing out of it.
        let other = folder.appendingPathComponent("outside/other.mov")
        try await DeliveryLaneTests.movie(at: other, seconds: 2, width: 64, height: 64)
        let link = broll.root.appendingPathComponent("link.mov")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: other)
        let linked = try record(for: other, relativePath: "link.mov", description: "Links out")
        (status, data, _) = try await call("GET", "/v1/clips/\(linked)/original", token: admin)
        XCTAssertEqual(status, 403)
        (status, _, _) = try await call("GET", "/v1/clips/\(linked)/preview", token: admin)
        XCTAssertEqual(status, 403)

        // A clip id that is a path isn't one.
        (status, _, _) = try await call("GET", "/v1/clips/..%2F..%2Fetc/original", token: admin)
        XCTAssertTrue([400, 404].contains(status))
    }

    // MARK: Search and clips

    func testSearchReturnsShotHits() async throws {
        let result = try await client.search(VaultSearchRequest(text: "qantas runway"))
        XCTAssertEqual(result.hits.first?.clipId, clipId)
        let hit = try XCTUnwrap(result.hits.first)
        XCTAssertEqual(hit.shotId, "c1")
        XCTAssertEqual(hit.startSec, 0)
        XCTAssertEqual(hit.endSec, 1.5)
        XCTAssertTrue(hit.why.contains("runway"), hit.why)
        XCTAssertEqual(hit.sheetUrl, "/v1/clips/\(clipId!)/sheet/1.jpg")

        // Filters and paging.
        let filtered = try await client.search(VaultSearchRequest(text: "", filters: ["airlines": ["Qantas"]], limit: 1))
        XCTAssertEqual(filtered.hits.count, 1)
        XCTAssertEqual(filtered.total, 2)
        XCTAssertEqual(filtered.nextCursor, "1")
        let next = try await client.search(VaultSearchRequest(text: "", filters: ["airlines": ["Qantas"]], limit: 1, cursor: "1"))
        XCTAssertEqual(next.hits.first?.shotId, "c2")
        XCTAssertNil(next.nextCursor)
        let none = try await client.search(VaultSearchRequest(text: "", filters: ["airlines": ["Emirates"]]))
        XCTAssertTrue(none.hits.isEmpty)

        let facets = try await client.facets(library: "broll")
        XCTAssertEqual(facets.facets.first { $0.id == "airlines" }?.values.first?.value, "Qantas")

        let clip = try await client.clip(clipId)
        XCTAssertEqual(clip.shots.map(\.id), ["c1", "c2"])
        XCTAssertEqual(clip.review, "keep")
        XCTAssertTrue(clip.locations.first?.online ?? false)
    }

    func testResolveRefusesMismatchedSHA256() async throws {
        let right = VaultHash.data(try Data(contentsOf: clipFile))
        // Not checked yet: the base never reads it on the request, it asks its own background check and says so.
        do {
            _ = try await client.resolve(VaultResolveRequest(clipId: clipId, sha256: String(repeating: "a", count: 64)))
            XCTFail("A hash the base doesn't know yet can't be compared")
        } catch let error as VaultError {
            XCTAssertEqual(error.status, 409)
            XCTAssertEqual(error.code, "not_checked_yet")
        }
        server.service.verifier.waitUntilIdle()
        do {
            _ = try await client.resolve(VaultResolveRequest(clipId: clipId, sha256: String(repeating: "a", count: 64)))
            XCTFail("A different sha256 should be refused")
        } catch let error as VaultError {
            XCTAssertEqual(error.status, 409)
            XCTAssertTrue(error.message.contains("different file"), error.message)
        }
        let choice = try await client.resolve(VaultResolveRequest(clipId: clipId, sha256: right, startSec: 0, endSec: 1.5))
        XCTAssertEqual(choice.routes.map(\.kind), [.local, .base])
        XCTAssertEqual(choice.routes.first?.address, try XCTUnwrap(GoodJunkWorker.realPath(clipFile)))
        // Both read just the section asked for (the file here, too).
        XCTAssertTrue(choice.routes.allSatisfy(\.canSendSection))
        let whole = try XCTUnwrap(try broll.record(clipId)).source.byteSize
        XCTAssertTrue(choice.routes.allSatisfy { $0.bytes < whole })
        // The hash is now known: the clip says it.
        let clip = try await client.clip(clipId)
        XCTAssertEqual(clip.sha256, right)
    }

    // MARK: Writes

    func testIntakeDedupes() async throws {
        let found = folder.appendingPathComponent("elsewhere/Qantas - Farewell 747.mov")
        try await DeliveryLaneTests.movie(at: found, seconds: 2, width: 160, height: 90)
        let provenance = VaultIntakeProvenance(fileName: "Qantas - Farewell 747.mov", url: "https://example.com/747", publisher: "Qantas", title: "Farewell 747",
                                               project: "PilotGood")
        let first = try await client.intake(file: found, provenance: provenance)
        XCTAssertFalse(first.existed)
        XCTAssertEqual(first.path, "Found/intake/Qantas - Farewell 747.mov")
        XCTAssertEqual(first.sha256, VaultHash.data(try Data(contentsOf: found)))
        let record = try XCTUnwrap(try overlay.record(first.clipId))
        XCTAssertEqual(record.origin?.publisher, "Qantas")
        XCTAssertEqual(record.library?.relativePath, first.path)
        XCTAssertTrue(FileManager.default.fileExists(atPath: overlay.root.appendingPathComponent(first.path + ".findgood.json").path))

        // The same bytes again, under another name: the clip already there, nothing written.
        var again = provenance
        again.fileName = "Something else.mov"
        let second = try await client.intake(file: found, provenance: again)
        XCTAssertTrue(second.existed)
        XCTAssertEqual(second.clipId, first.clipId)

        // And as multipart.
        let boundary = "fgboundary\(UUID().uuidString)"
        var body = Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"provenance\"\r\nContent-Type: application/json\r\n\r\n".utf8)
        body += try VaultJSON.encoder.encode(provenance)
        body += Data("\r\n--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"x.mov\"\r\nContent-Type: video/quicktime\r\n\r\n".utf8)
        body += try Data(contentsOf: found)
        body += Data("\r\n--\(boundary)--\r\n".utf8)
        let (status, data, _) = try await call("POST", "/v1/intake", token: admin, headers: ["Content-Type": "multipart/form-data; boundary=\(boundary)"], body: body)
        XCTAssertEqual(status, 201, String(data: data, encoding: .utf8) ?? "")
        let third = try VaultJSON.decoder.decode(VaultIntakeResult.self, from: data)
        XCTAssertTrue(third.existed)
        XCTAssertEqual(third.clipId, first.clipId)

        let files = try FileManager.default.contentsOfDirectory(atPath: overlay.root.appendingPathComponent("Found/intake").path).filter { !$0.hasSuffix(".json") }
        XCTAssertEqual(files, ["Qantas - Farewell 747.mov"])

        // Different bytes with a taken name get " 2", never over the first.
        let other = folder.appendingPathComponent("elsewhere/other.mov")
        try await DeliveryLaneTests.movie(at: other, seconds: 1, width: 160, height: 90)
        let fourth = try await client.intake(file: other, provenance: provenance)
        XCTAssertEqual(fourth.path, "Found/intake/Qantas - Farewell 747 2.mov")

        // Not into B-roll, and not something that isn't media.
        do { _ = try await client.intake(file: other, provenance: VaultIntakeProvenance(fileName: "x.mov", library: "broll")); XCTFail() } catch {
            XCTAssertEqual((error as? VaultError)?.status, 403)
        }
        do { _ = try await client.intake(file: other, provenance: VaultIntakeProvenance(fileName: "x.sh")); XCTFail() } catch {
            XCTAssertEqual((error as? VaultError)?.status, 422)
        }
    }

    func testSuggestNeverChangesReview() async throws {
        let before = try Data(contentsOf: broll.recordURL(clipId))
        let sidecar = try Data(contentsOf: clipFile.appendingPathExtension("findgood.json"))
        let result = try await client.suggest(clipId, VaultSuggestion(addTags: ["sunset"], review: "reject", rating: 1, note: "Looks soft"))
        XCTAssertTrue(result.queued)
        XCTAssertEqual(try Data(contentsOf: broll.recordURL(clipId)), before)
        XCTAssertEqual(try Data(contentsOf: clipFile.appendingPathExtension("findgood.json")), sidecar)
        XCTAssertEqual(try broll.record(clipId)?.review?.decision, .keep)
        let lines = try String(contentsOf: broll.workspace.appendingPathComponent("suggestions.jsonl"), encoding: .utf8).split(separator: "\n")
        XCTAssertEqual(lines.count, 1)
        let entry = try VaultJSON.decoder.decode(VaultSuggestionEntry.self, from: Data(lines[0].utf8))
        XCTAssertEqual(entry.suggestion.review, "reject")
        XCTAssertEqual(entry.from, "Test admin")
        // Nonsense is refused.
        do { _ = try await client.suggest(clipId, VaultSuggestion(review: "delete")); XCTFail() } catch { XCTAssertEqual((error as? VaultError)?.status, 400) }
        do { _ = try await client.suggest(clipId, VaultSuggestion(rating: 9)); XCTFail() } catch { XCTAssertEqual((error as? VaultError)?.status, 400) }
    }

    func testUsageAndChanges() async throws {
        let start = try await client.changes(since: 0)
        XCTAssertTrue(start.changes.contains { $0.clipId == clipId && $0.what == "added" })
        let used = try await client.recordUse(clipId, VaultUsageRequest(project: "Qantas A380 farewell", how: "exported"))
        XCTAssertEqual(used.uses, 1)
        XCTAssertEqual(try broll.record(clipId)?.usage?.first?.project, "Qantas A380 farewell")
        let after = try await client.changes(since: start.rev)
        XCTAssertEqual(after.changes.map(\.clipId), [clipId])
        XCTAssertEqual(after.changes.map(\.what), ["changed"])
        XCTAssertEqual(after.changes.first?.rev, used.rev)
        // The revision is the record's own, given by the base as it saved, and the library's counter has it.
        XCTAssertEqual(try broll.record(clipId)?.rev, used.rev)
        XCTAssertEqual(broll.revisionCounter()?.rev, used.rev)
        // Following one library, with whole records.
        let detailed = try await client.changes(since: start.rev, library: "broll", detail: true)
        XCTAssertEqual(detailed.changes.first?.record?.usage?.count, 1)
        // Nothing new: nothing listed, even after a scan.
        let quiet = try await client.changes(since: after.rev)
        XCTAssertTrue(quiet.changes.isEmpty)
        let clip = try await client.clip(clipId)
        XCTAssertEqual(clip.rev, used.rev)
    }

    func testExportJobAndResult() async throws {
        let job = try await client.export(clipId, VaultExportRequest(start: 0.5, end: 1.5, codec: .passthrough))
        XCTAssertTrue([.queued, .running].contains(job.state))
        var current = job
        for _ in 0..<200 where current.state == .queued || current.state == .running {
            try await Task.sleep(for: .milliseconds(100))
            current = try await client.job(job.id)
        }
        XCTAssertEqual(current.state, .done, current.problem ?? "")
        let result = try XCTUnwrap(current.result)
        let target = folder.appendingPathComponent("downloads/export.mov")
        let download = try await client.downloadJobResult(job.id, to: target, expectedSHA256: result.sha256)
        XCTAssertEqual(download.bytes, result.bytes)
        let duration = try await AVURLAsset(url: target).load(.duration).seconds
        XCTAssertEqual(duration, 1.0, accuracy: 0.25)
    }

    // MARK: Parts other streams provide

    func testMissingPartsSayNotYetAndChunksAreChecked() async throws {
        var (status, data, _) = try await call("POST", "/v1/uploads", token: admin, body: Data("{}".utf8))
        XCTAssertEqual(status, 501)
        XCTAssertEqual(try VaultJSON.decoder.decode(VaultErrorBody.self, from: data).message, "This base can't do that yet.")
        (status, _, _) = try await call("GET", "/v1/backup", token: admin)
        XCTAssertEqual(status, 501)
        (status, _, _) = try await call("POST", "/v1/journal", token: admin, body: Data("{}".utf8))
        XCTAssertEqual(status, 501)

        // With a receiver: a damaged chunk never reaches it; a whole one does.
        server.stop()
        let receiver = FakeUploads()
        var configuration = server.configuration
        configuration.uploads = receiver
        server = VaultServer(configuration: configuration)
        base = URL(string: "http://127.0.0.1:\(try await server.start())")!
        let chunk = Data(repeating: 7, count: 300_000)
        (status, data, _) = try await call("PUT", "/v1/uploads/xfr_1/chunks/0", token: admin, headers: ["X-Chunk-SHA256": String(repeating: "0", count: 64)], body: chunk)
        XCTAssertEqual(status, 422)
        XCTAssertTrue(receiver.chunks.isEmpty)
        (status, data, _) = try await call("PUT", "/v1/uploads/xfr_1/chunks/0", token: admin, headers: ["X-Chunk-SHA256": VaultHash.data(chunk)], body: chunk)
        XCTAssertEqual(status, 200, String(data: data, encoding: .utf8) ?? "")
        XCTAssertEqual(receiver.chunks, [chunk])
        // Over the chunk limit: refused before it's read.
        (status, _, _) = try await call("PUT", "/v1/uploads/xfr_1/chunks/1", token: admin, headers: ["X-Chunk-SHA256": VaultHash.data(chunk)],
                                        body: Data(repeating: 1, count: (1 << 20) + 1))
        XCTAssertEqual(status, 413)
    }

    // MARK: MCP

    func testMCPOverPipes() async throws {
        let mcp = VaultMCP(calls: server.service, localFiles: true, version: "test")
        let input = Pipe(), output = Pipe()
        let serving = Task { await mcp.serve(input: input.fileHandleForReading, output: output.fileHandleForWriting) }
        let messages: [[String: Any]] = [
            ["jsonrpc": "2.0", "id": 1, "method": "initialize", "params": ["protocolVersion": "2025-06-18", "capabilities": [:], "clientInfo": ["name": "test", "version": "1"]]],
            ["jsonrpc": "2.0", "method": "notifications/initialized"],
            ["jsonrpc": "2.0", "id": 2, "method": "tools/list"],
            ["jsonrpc": "2.0", "id": 3, "method": "tools/call", "params": ["name": "findgood_search", "arguments": ["query": "qantas"]]],
            ["jsonrpc": "2.0", "id": 4, "method": "tools/call", "params": ["name": "findgood_sheet", "arguments": ["clip_id": clipId!]]],
            ["jsonrpc": "2.0", "id": 5, "method": "nonsense"],
        ]
        for message in messages {
            input.fileHandleForWriting.write(try JSONSerialization.data(withJSONObject: message) + Data("\n".utf8))
        }
        try input.fileHandleForWriting.close()
        await serving.value
        try output.fileHandleForWriting.close()
        let lines = output.fileHandleForReading.readDataToEndOfFile().split(separator: UInt8(ascii: "\n"))
        let answers = try lines.map { try XCTUnwrap(JSONSerialization.jsonObject(with: Data($0)) as? [String: Any]) }
        XCTAssertEqual(answers.compactMap { $0["id"] as? Int }, [1, 2, 3, 4, 5], "the notification gets no answer")

        let initialize = try XCTUnwrap(answers[0]["result"] as? [String: Any])
        XCTAssertEqual(initialize["protocolVersion"] as? String, "2025-06-18")
        XCTAssertEqual((initialize["serverInfo"] as? [String: Any])?["name"] as? String, "findgood")

        let tools = try XCTUnwrap((answers[1]["result"] as? [String: Any])?["tools"] as? [[String: Any]]).compactMap { $0["name"] as? String }
        XCTAssertEqual(Set(tools), ["findgood_search", "findgood_clip", "findgood_sheet", "findgood_transcript", "findgood_resolve", "findgood_export",
                                    "findgood_intake", "findgood_record_use", "findgood_suggest", "findgood_job", "findgood_libraries"])

        let search = try XCTUnwrap(answers[2]["result"] as? [String: Any])
        XCTAssertEqual(search["isError"] as? Bool, false)
        let text = try XCTUnwrap(((search["content"] as? [[String: Any]])?.first)?["text"] as? String)
        XCTAssertTrue(text.contains(clipId), text)
        XCTAssertTrue(text.contains("c1 0.0–1.5s"), text)

        // The sheet comes back as a picture no more than 1568 px on its long edge.
        let sheet = try XCTUnwrap((answers[3]["result"] as? [String: Any])?["content"] as? [[String: Any]])
        XCTAssertEqual(sheet.first?["type"] as? String, "image")
        let image = try XCTUnwrap(Data(base64Encoded: try XCTUnwrap(sheet.first?["data"] as? String)))
        let source = try XCTUnwrap(CGImageSourceCreateWithData(image as CFData, nil))
        let properties = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        XCTAssertEqual(properties[kCGImagePropertyPixelWidth] as? Int, 1568)

        XCTAssertEqual((answers[4]["error"] as? [String: Any])?["code"] as? Int, -32601)
    }

    func testMCPOverHTTPKeepsToTheTokensScopes() async throws {
        let reader = try tokens.add(name: "Agent", scopes: [.read]).secret
        func post(_ message: [String: Any]) async throws -> [String: Any] {
            let (status, data, _) = try await call("POST", "/mcp", token: reader, headers: ["Content-Type": "application/json"],
                                                  body: try JSONSerialization.data(withJSONObject: message))
            XCTAssertEqual(status, 200)
            return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        }
        let clip = try await post(["jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": ["name": "findgood_clip", "arguments": ["clip_id": clipId!]]])
        XCTAssertEqual((clip["result"] as? [String: Any])?["isError"] as? Bool, false)
        let suggest = try await post(["jsonrpc": "2.0", "id": 2, "method": "tools/call", "params": ["name": "findgood_suggest", "arguments": ["clip_id": clipId!, "rating": 2]]])
        XCTAssertEqual((suggest["result"] as? [String: Any])?["isError"] as? Bool, true)
        XCTAssertFalse(FileManager.default.fileExists(atPath: broll.workspace.appendingPathComponent("suggestions.jsonl").path))
        // Over HTTP the base never reads a file by path, even for an admin.
        let (_, data, _) = try await call("POST", "/mcp", token: admin, body: try JSONSerialization.data(withJSONObject: [
            "jsonrpc": "2.0", "id": 3, "method": "tools/call", "params": ["name": "findgood_intake", "arguments": ["path": clipFile.path]]]))
        let intake = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual((intake["result"] as? [String: Any])?["isError"] as? Bool, true)
        // No token at all: 401.
        let (status, _, _) = try await call("POST", "/mcp", body: Data("{}".utf8))
        XCTAssertEqual(status, 401)
    }

    func testListenFilters() {
        for nearby in ["127.0.0.1", "10.0.0.4", "192.168.1.20", "172.20.1.1", "100.101.102.103", "169.254.3.3", "::1", "fd7a:115c:a1e0::1", "fe80::1"] {
            XCTAssertTrue(HTTPServer.isNearby(nearby), nearby)
        }
        for far in ["8.8.8.8", "172.32.0.1", "100.128.0.1", "2001:4860::1", ""] {
            XCTAssertFalse(HTTPServer.isNearby(far), far)
        }
    }
}

private final class Reports: @unchecked Sendable {
    private let lock = NSLock()
    private var all: [VaultTransferProgress] = []
    func add(_ report: VaultTransferProgress) { lock.withLock { all.append(report) } }
    var last: VaultTransferProgress? { lock.withLock { all.last } }
}

private final class FakeUploads: UploadReceiving, @unchecked Sendable {
    private let lock = NSLock()
    private var received: [Data] = []
    var chunks: [Data] { lock.withLock { received } }
    func receiveChunk(upload: String, index: Int, file: URL, sha256: String, from token: VaultTokens.Token) async throws -> UploadStatus {
        let data = try Data(contentsOf: file)
        lock.withLock { received.append(data) }
        return UploadStatus(uploadId: upload, batchId: "bat_1", state: .receiving, chunkCount: 2, chunksReceived: [index], missingChunks: [])
    }
}
