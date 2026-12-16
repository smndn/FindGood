import XCTest
import AppKit
@testable import FindGoodKit
import CutGoodCore

/// Good Junk as a URL stub for the link lane: every request recorded, each answered by `respond`.
private final class LinkStubGoodJunk: URLProtocol {
    nonisolated(unsafe) static var respond: ((URLRequest) -> (Int, String))?
    nonisolated(unsafe) static var seen: [(path: String, body: Data?)] = []
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        var body = request.httpBody
        if body == nil, let stream = request.httpBodyStream {
            stream.open(); defer { stream.close() }
            var data = Data(); var buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable { let n = stream.read(&buffer, maxLength: 4096); if n <= 0 { break }; data.append(buffer, count: n) }
            body = data
        }
        Self.seen.append((request.url?.path ?? "", body))
        let (status, text) = Self.respond?(request) ?? (200, #"{"ok":true}"#)
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1",
                                                              headerFields: ["content-type": "application/json"])!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(text.utf8)); client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

private final class Collected: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [String] = []
    func add(_ item: String) { lock.lock(); items.append(item); lock.unlock() }
    var all: [String] { lock.lock(); defer { lock.unlock() }; return items }
}

final class OwnMediaTests: XCTestCase {
    var root: URL!
    override func setUp() {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("findgood-own-\(UUID().uuidString)")
        LinkStubGoodJunk.seen = []; LinkStubGoodJunk.respond = nil
    }
    override func tearDown() { try? FileManager.default.removeItem(at: root); LinkStubGoodJunk.respond = nil }

    func overlay() throws -> Library {
        let library = Library(root: root.appendingPathComponent("Overlay"))
        try library.label(.overlay, name: "Overlay")
        return library
    }

    /// A PNG at `path` in the library, written a minute ago (settled), with `words` drawn large on it when given.
    @discardableResult
    func picture(_ path: String, in library: Library, words: String? = nil, shade: CGFloat = 0.3, age: TimeInterval = 60) throws -> URL {
        let url = library.root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let image = NSImage(size: NSSize(width: 800, height: 450), flipped: false) { rect in
            NSColor(white: shade, alpha: 1).setFill(); rect.fill()
            if let words {
                (words as NSString).draw(at: NSPoint(x: 40, y: 190), withAttributes: [.font: NSFont.boldSystemFont(ofSize: 64), .foregroundColor: NSColor.white])
            }
            return true
        }
        let tiff = try XCTUnwrap(image.tiffRepresentation)
        let png = try XCTUnwrap(NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]))
        try png.write(to: url)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-age)], ofItemAtPath: url.path)
        return url
    }

    static let stubAsk: OwnMedia.Ask = { record, sheets, brief in
        ClipRecord.Classification(tier: .likely, kind: .mixed, confidence: 0.9, description: "Described: \(record.source.filename) from \(sheets.count) sheet",
                                  tags: ["stub"], facets: [:], quality: 3, shot: .init(type: "wide", motion: "static", creatorInFrame: false),
                                  reason: "", model: "stub", effort: nil, briefId: brief.id, at: Date())
    }

    // MARK: Shelves

    func testShelfDecodesFromOldAndNewRecordsAndAnUnreadableShelfIsNoShelf() throws {
        let old = #"{"schema":"findgood.clip.v2","id":"fg1-a","source":{"root":"/r","relativePath":"Found/a.mp4","byteSize":1,"modified":"2026-01-01T00:00:00Z"}}"#
        let record = try FileIO.decoder.decode(ClipRecord.self, from: Data(old.utf8))
        XCTAssertNil(record.shelf)
        XCTAssertFalse(record.isMeme)
        var meme = record
        meme.shelf = ClipRecord.Shelf.meme
        meme.screenText = "WHEN THE BUILD PASSES"
        let again = try FileIO.decoder.decode(ClipRecord.self, from: FileIO.encoder.encode(meme))
        XCTAssertEqual(again.shelf, "meme")
        XCTAssertEqual(again.screenText, "WHEN THE BUILD PASSES")
        XCTAssertTrue(again.isMeme)
        XCTAssertFalse(String(decoding: try FileIO.encoder.encode(record), as: UTF8.self).contains("shelf"), "no shelf, no key: older readers see nothing new")
        let odd = old.replacingOccurrences(of: #""id":"fg1-a""#, with: #""id":"fg1-a","shelf":7"#)
        XCTAssertNil(try FileIO.decoder.decode(ClipRecord.self, from: Data(odd.utf8)).shelf)
    }

    func testAShelfComesFromTheFolderAndALinkFromPastedText() {
        XCTAssertEqual(OwnMedia.shelf(ofRelativePath: "Memes/that face.gif"), "meme")
        XCTAssertEqual(OwnMedia.shelf(ofRelativePath: "memes/sub/clip.mp4"), "meme")
        XCTAssertEqual(OwnMedia.shelf(ofRelativePath: "Yours/clip.mov"), "yours")
        XCTAssertNil(OwnMedia.shelf(ofRelativePath: "Found/air-india/clip.mp4"))
        XCTAssertEqual(OwnMedia.folder(for: "meme"), "Memes")
        XCTAssertEqual(OwnMedia.folder(for: "yours"), "Yours")
        XCTAssertEqual(OwnMedia.link(in: "  https://youtu.be/abc?t=90 \n"), "https://youtu.be/abc?t=90")
        XCTAssertNil(OwnMedia.link(in: "a meme about planes"))
        XCTAssertNil(OwnMedia.link(in: "https://a.org/x and more"))
        XCTAssertNil(OwnMedia.link(in: "file:///Users/simon/x.mp4"))
        XCTAssertNil(OwnMedia.link(in: nil))
    }

    // MARK: Take-in

    func testTakeInFindsNewFilesInYoursAndMemesOnlyAndWaitsForOnesStillBeingCopied() throws {
        let library = try overlay()
        try picture("Memes/face.png", in: library, shade: 0.2)
        try picture("Yours/runway/wide.png", in: library, shade: 0.4)
        try picture("Found/project/web.png", in: library, shade: 0.5)
        try Data("notes".utf8).write(to: library.root.appendingPathComponent("Memes/notes.txt"))
        try Data("{}".utf8).write(to: library.root.appendingPathComponent("Memes/face.png.findgood.json"))
        var found = OwnMedia.pending(in: library, records: [])
        XCTAssertEqual(found.pending.map(\.file.source.relativePath), ["Memes/face.png", "Yours/runway/wide.png"])
        XCTAssertEqual(found.pending.map(\.shelf), ["meme", "yours"])
        XCTAssertTrue(found.pending.allSatisfy { $0.why == .new && $0.id?.hasPrefix("fg1-") == true })
        XCTAssertFalse(found.unsettled)
        try picture("Memes/arriving.png", in: library, shade: 0.6, age: 0)
        found = OwnMedia.pending(in: library, records: [])
        XCTAssertTrue(found.unsettled, "a file changed a moment ago may still be being copied")
        XCTAssertFalse(found.pending.contains { $0.file.source.relativePath == "Memes/arriving.png" })
    }

    func testTakeInRecordsDescribesAndShelvesEachFileWhereItIsAndFollowsAMove() async throws {
        let library = try overlay()
        let meme = try picture("Memes/build.png", in: library, words: "BUILD PASSES", shade: 0.1)
        try picture("Yours/apron.png", in: library, shade: 0.5)
        let statuses = Collected()
        let takeIn = TakeIn(ask: Self.stubAsk, transcribe: false) { event in
            if case .status(let words) = event { statuses.add(words ?? "-") }
            if case .failed(let name, let reason) = event { statuses.add("failed \(name): \(reason)") }
        }
        await takeIn.look(library)
        await takeIn.settle()
        XCTAssertFalse(statuses.all.contains { $0.hasPrefix("failed") }, statuses.all.joined(separator: "\n"))
        XCTAssertTrue(statuses.all.contains("Describing 2 of your files…"), statuses.all.joined(separator: "\n"))
        XCTAssertEqual(statuses.all.last, "-")
        let records = library.loadRecords().sorted { $0.source.relativePath < $1.source.relativePath }
        XCTAssertEqual(records.map(\.library?.relativePath), ["Memes/build.png", "Yours/apron.png"])
        XCTAssertEqual(records.map(\.shelf), ["meme", "yours"])
        XCTAssertEqual(records.map(\.media?.codec), ["still", "still"])
        XCTAssertEqual(records.map { $0.classification?.description }, ["Described: build.png from 1 sheet", "Described: apron.png from 1 sheet"])
        XCTAssertTrue(records[0].screenText?.uppercased().contains("BUILD") ?? false, "the words on the picture: \(records[0].screenText ?? "nil")")
        XCTAssertTrue(FileManager.default.fileExists(atPath: meme.path + ".findgood.json"), "the sidecar CutGood reads")
        XCTAssertTrue(FileManager.default.fileExists(atPath: library.sheetURL(records[0].id).path))
        // Looked at again: nothing to do.
        XCTAssertTrue(OwnMedia.pending(in: library, records: library.loadRecords()).pending.isEmpty)

        // Moved from Memes to Yours in Finder: the same record, at its new path, on the other shelf.
        let moved = library.root.appendingPathComponent("Yours/build.png")
        try FileManager.default.moveItem(at: meme, to: moved)
        let found = OwnMedia.pending(in: library, records: library.loadRecords()).pending
        XCTAssertEqual(found.map(\.why), [.moved(from: "Memes/build.png")])
        await takeIn.look(library)
        await takeIn.settle()
        let after = try XCTUnwrap(library.record(records[0].id))
        XCTAssertEqual(after.library?.relativePath, "Yours/build.png")
        XCTAssertEqual(after.shelf, "yours")
        XCTAssertEqual(after.classification?.description, "Described: build.png from 1 sheet", "not described again")
        XCTAssertFalse(FileManager.default.fileExists(atPath: meme.path + ".findgood.json"), "the sidecar left behind goes")
        XCTAssertTrue(FileManager.default.fileExists(atPath: moved.path + ".findgood.json"))
    }

    func testTakeInWithoutAnAIDoesTheFreeWorkAndDescribesOnALaterLook() async throws {
        let library = try overlay()
        try picture("Memes/later.png", in: library)
        let free = TakeIn(ask: nil, transcribe: false)
        await free.look(library)
        await free.settle()
        var record = try XCTUnwrap(library.loadRecords().first)
        XCTAssertNil(record.classification)
        XCTAssertEqual(record.shelf, "meme")
        XCTAssertEqual(OwnMedia.pending(in: library, records: library.loadRecords()).pending.map(\.why), [.undescribed])
        let takeIn = TakeIn(ask: Self.stubAsk, transcribe: false)
        await takeIn.look(library)
        await takeIn.settle()
        record = try XCTUnwrap(library.record(record.id))
        XCTAssertNotNil(record.classification)
    }

    // MARK: Hunts never offer memes

    func found(_ id: String, _ description: String, shelf: String? = nil) -> ClipRecord {
        var record = ClipRecord(id: id, source: .init(root: "/r", relativePath: "Found/p/\(id).mp4", byteSize: 1_000_000, modified: .distantPast))
        record.classification = .init(tier: .definitely, kind: .bRoll, confidence: 1, description: description, tags: [], facets: ["airlines": ["Air India"]],
                                      quality: 4, shot: .init(type: "wide", motion: "static", creatorInFrame: false), reason: "", model: "m", effort: nil,
                                      briefId: "b", at: Date())
        record.library = .init(relativePath: "Found/p/\(id).mp4", copiedAt: Date())
        record.origin = .init(url: "https://example.org/\(id)", fetched: .distantPast)
        record.shelf = shelf
        return record
    }

    func testAHuntNeverOffersAMemeFromTheLibrary() async throws {
        var project = FindProject(name: "Test")
        project.sheet = BeatSheet(beats: [Beat(id: "B001", line: 1, words: "a", see: "An Air India Boeing 777 taking off", match: ["Air India", "Boeing 777"])], script: "")
        let book = ProjectBook(project, store: FindProjects(library: Library(root: root)), events: { _ in })
        let records = [found("meme", "Air India Boeing 777 taking off at Delhi", shelf: "meme"),
                       found("takeoff", "Air India Boeing 777 taking off from Mumbai", shelf: "yours")]
        let ids = await FindRun.fromLibrary(book, only: nil, records: records, brief: .aviation)
        XCTAssertEqual(ids, [Candidate.key("https://example.org/takeoff")], "a clip in Yours is offered; a meme never is")

        // The made-beat fallback from the Overlay library leaves memes out too.
        let library = try overlay()
        for record in records { try library.save(record) }
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [LinkStubGoodJunk.self]
        let worker = GoodJunkWorker(client: GoodJunkClient(configuration: config, token: { "gj" }), libraries: .init(overlay: library),
                                    stateURL: root.appendingPathComponent("state.json"))
        let made = Beat(id: "B001", line: 1, words: "a", see: "Air India Boeing 777 taking off", want: .animation)
        let results = await worker.overlayFallback([made], sheet: BeatSheet(beats: [made], script: ""), have: [], limit: 2)
        XCTAssertEqual(results.map(\.clip_id), ["takeoff"])
    }

    // MARK: The link lane

    static let linkBeats = #"{"contract":"goodjunk.beats.v1","beats":[{"id":"B007","line":7,"words":"and then this happened","see":["That face"],"match":[],"people":[],"want":"either","queries":[],"skip":false,"meta":{"link":{"url":"https://youtu.be/abc123?t=90","start_s":90,"end_s":102,"shelf":"meme"}}}],"people":[],"languages":[]}"#

    func testALinkJobIsReadFromItsBeatAndItsOneResultIsExactlyTheContract() throws {
        let beats = try JSONDecoder().decode(JSONValue.self, from: Data(Self.linkBeats.utf8))
        let job = try XCTUnwrap(LinkJob.read(beats))
        XCTAssertEqual(job, LinkJob(beatId: "B007", url: "https://youtu.be/abc123?t=90", start: 90, end: 102, shelf: "meme", title: "That face"))
        XCTAssertEqual(job.recordShelf, "meme")
        var record = ClipRecord(id: "fg1-abc", source: .init(root: "/o", relativePath: "Memes/That face.mp4", byteSize: 10, modified: .distantPast))
        record.library = .init(relativePath: "Memes/That face.mp4", copiedAt: Date())
        record.media = .init(durationSeconds: 140.5, width: 1920, height: 1080)
        let encoder = JSONEncoder(); encoder.outputFormatting = .sortedKeys
        let sent = String(decoding: try encoder.encode(job.result(record, libraryName: "Overlay")), as: UTF8.self)
        XCTAssertEqual(sent, #"{"beat_id":"B007","clip_id":"fg1-abc","duration":140.5,"fit":"exact","library_kind":"overlay","library_name":"Overlay","media":"video","meta":{"link":true,"shelf":"meme"},"moments":[{"end":102,"note":"Asked for","start":90}],"rank":0,"relative_path":"Memes\/That face.mp4","source_url":"https:\/\/youtu.be\/abc123?t=90","title":"That face"}"#)

        // No time asked: no moment. A picture: a still, with no length.
        let plain = LinkJob(beatId: "B001", url: "https://example.org/meme.jpg", shelf: "overlay")
        var still = record
        still.media = .init(durationSeconds: 0, width: 800, height: 800); still.media?.codec = "still"
        still.origin = .init(url: "https://example.org/meme.jpg"); still.origin?.title = "A meme"
        let result = plain.result(still, libraryName: "Overlay")
        XCTAssertEqual(result.moments, [])
        XCTAssertEqual(result.media, "still")
        XCTAssertNil(result.duration)
        XCTAssertEqual(result.title, "A meme")
        XCTAssertEqual(result.meta, .object(["link": .bool(true), "shelf": .string("overlay")]))
        XCTAssertEqual(plain.recordShelf, "yours")
        XCTAssertNil(LinkJob.read(.object(["beats": .array([.object(["id": .string("B1")])])])))
    }

    func testALinkThatCannotBeFetchedSaysWhyInPlainWords() {
        let now = Date()
        XCTAssertEqual(LinkJob.failure(Fetcher.Failure.resting(site: "youtube.com via Warehouse", until: now.addingTimeInterval(14 * 60 + 5)), now: now),
                       "youtube.com is resting, try again in 15 min")
        XCTAssertEqual(LinkJob.failure(Fetcher.Failure.tooLong(3600), now: now), "Longer than the limit (60 min), so left on the web.")
    }

    func testTheLinkLaneClaimsLinksOnlyFilesTheClipPostsOneResultAndFinishes() async throws {
        let library = try overlay()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try JSONEncoder().encode(["workerId": "w1"]).write(to: root.appendingPathComponent("state.json"))
        let job = #"{"id":"hunt_link","production_id":"prod_1","segment_id":"seg_1","segment_version":1,"kind":"link","beat_count":1,"status":"claimed","worker_name":"Simon's Mac Studio","progress":null,"error":null,"created_at":"","updated_at":"","finished_at":null,"results":0"#
        LinkStubGoodJunk.respond = { request in
            let path = request.url?.path ?? ""
            if path.hasSuffix("/claim") { return (200, #"{"hunt":"# + job + #","beats":"# + Self.linkBeats + "}}") }
            if path.hasSuffix("/done") { return (200, #"{"hunt":"# + job + "}}") }
            return (200, #"{"ok":true}"#)
        }
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [LinkStubGoodJunk.self]
        let worker = GoodJunkWorker(client: GoodJunkClient(configuration: config, token: { "gj" }), libraries: .init(overlay: library),
                                    stateURL: root.appendingPathComponent("state.json"))
        await worker.setSaveLink { job, library in
            // Stands in for the fetch: the file lands in Memes/, its record written as LinkSave writes it.
            let file = try self.picture("Memes/That face.png", in: library)
            var record = ClipRecord(id: "fg1-face", source: .init(root: library.root.path, relativePath: "Memes/That face.png", byteSize: 1, modified: Date()))
            record.library = .init(relativePath: "Memes/That face.png", copiedAt: Date())
            record.media = .init(durationSeconds: 0, width: 800, height: 450); record.media?.codec = "still"
            record.origin = .init(url: job.url)
            record.shelf = job.recordShelf
            try library.save(record)
            XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
            return record
        }
        let notes = Collected()
        let worked = try await worker.claimAndSaveLink { event in
            switch event {
            case .note(let text): notes.add(text)
            case .link(let words): notes.add("link: \(words ?? "-")")
            case .linked(let record): notes.add("linked \(record.id)")
            default: break
            }
        }
        XCTAssertTrue(worked)
        let calls = LinkStubGoodJunk.seen
        XCTAssertEqual(calls.map(\.path), ["/v1/hunts/claim", "/v1/hunts/hunt_link/results", "/v1/hunts/hunt_link/done"])
        let claim = try XCTUnwrap(JSONSerialization.jsonObject(with: try XCTUnwrap(calls[0].body)) as? [String: Any])
        XCTAssertEqual(claim["kinds"] as? [String], ["link"])
        XCTAssertEqual(claim["worker_id"] as? String, "w1")
        let posted = try XCTUnwrap(JSONSerialization.jsonObject(with: try XCTUnwrap(calls[1].body)) as? [String: Any])
        let results = try XCTUnwrap(posted["results"] as? [[String: Any]])
        XCTAssertEqual(results.count, 1)
        XCTAssertEqual(results[0]["clip_id"] as? String, "fg1-face")
        XCTAssertEqual(results[0]["relative_path"] as? String, "Memes/That face.png")
        XCTAssertEqual(results[0]["media"] as? String, "still")
        let done = try XCTUnwrap(JSONSerialization.jsonObject(with: try XCTUnwrap(calls[2].body)) as? [String: Any])
        XCTAssertEqual(done["status"] as? String, "done")
        XCTAssertEqual(notes.all.first, "link: Downloading That face from YouTube")
        XCTAssertTrue(notes.all.contains("linked fg1-face"))
        XCTAssertTrue(notes.all.contains("link: -"))
    }

    func testALinkThatFailsFailsTheJobAndAnOlderGoodJunkHandingBackAHuntIsGivenItBack() async throws {
        let library = try overlay()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try JSONEncoder().encode(["workerId": "w1"]).write(to: root.appendingPathComponent("state.json"))
        var kind = "link"
        func job() -> String { #"{"id":"hunt_1","production_id":"p","segment_id":"s","segment_version":1,"kind":""# + kind + #"","beat_count":1,"status":"claimed","worker_name":null,"progress":null,"error":null,"created_at":"","updated_at":"","finished_at":null,"results":0"# }
        LinkStubGoodJunk.respond = { request in
            let path = request.url?.path ?? ""
            if path.hasSuffix("/claim") { return (200, #"{"hunt":"# + job() + #","beats":"# + Self.linkBeats + "}}") }
            return (200, #"{"hunt":"# + job() + "}}")
        }
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [LinkStubGoodJunk.self]
        let worker = GoodJunkWorker(client: GoodJunkClient(configuration: config, token: { "gj" }), libraries: .init(overlay: library),
                                    stateURL: root.appendingPathComponent("state.json"))
        await worker.setSaveLink { _, _ in throw Fetcher.Failure.resting(site: "youtube.com", until: Date().addingTimeInterval(9 * 60)) }
        let failedWorked = try await worker.claimAndSaveLink { _ in }
        XCTAssertTrue(failedWorked)
        let failed = try XCTUnwrap(JSONSerialization.jsonObject(with: try XCTUnwrap(LinkStubGoodJunk.seen.last?.body)) as? [String: Any])
        XCTAssertEqual(LinkStubGoodJunk.seen.last?.path, "/v1/hunts/hunt_1/done")
        XCTAssertEqual(failed["status"] as? String, "failed")
        XCTAssertEqual(failed["error"] as? String, "youtube.com is resting, try again in 9 min")
        XCTAssertFalse(LinkStubGoodJunk.seen.contains { $0.path.hasSuffix("/results") })

        // A Good Junk that doesn't know `kinds` hands out a hunt: given straight back, and links rest a while.
        LinkStubGoodJunk.seen = []
        kind = "full"
        let handedBack = try await worker.claimAndSaveLink { _ in }
        XCTAssertFalse(handedBack)
        XCTAssertEqual(LinkStubGoodJunk.seen.map(\.path), ["/v1/hunts/claim", "/v1/hunts/hunt_1/release"])
        let resting = try await worker.claimAndSaveLink { _ in }
        XCTAssertFalse(resting)
        XCTAssertEqual(LinkStubGoodJunk.seen.count, 2, "not asked again for a while")
    }

    func testTheHuntLanesClaimSendsNoKindsSoItNeverGetsLinks() async throws {
        LinkStubGoodJunk.respond = { _ in (200, #"{"hunt":null}"#) }
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [LinkStubGoodJunk.self]
        let client = GoodJunkClient(configuration: config, token: { "gj" })
        let none = try await client.claimHunt(workerId: "w1")
        XCTAssertNil(none)
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: try XCTUnwrap(LinkStubGoodJunk.seen.first?.body)) as? [String: Any])
        XCTAssertEqual(Set(body.keys), ["worker_id"])
        _ = try await client.claimHunt(workerId: "w1", kinds: ["full", "top-up"])
        let asked = try XCTUnwrap(JSONSerialization.jsonObject(with: try XCTUnwrap(LinkStubGoodJunk.seen.last?.body)) as? [String: Any])
        XCTAssertEqual(asked["kinds"] as? [String], ["full", "top-up"])
    }
}
