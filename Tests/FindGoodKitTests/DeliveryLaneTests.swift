import XCTest
import AVFoundation
import AppKit
@testable import FindGoodKit
import CutGoodCore

/// Good Junk as a URL stub for the delivery lane: every request recorded with its body, each answered by `respond`.
private final class DeliveryStub: URLProtocol {
    nonisolated(unsafe) static var respond: ((URLRequest) -> (Int, String))?
    nonisolated(unsafe) static var seen: [(method: String, path: String, query: String?, type: String?, body: Data?)] = []
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        var body = request.httpBody
        if body == nil, let stream = request.httpBodyStream {
            stream.open(); defer { stream.close() }
            var data = Data(); var buffer = [UInt8](repeating: 0, count: 4096)
            while true { let n = stream.read(&buffer, maxLength: 4096); if n <= 0 { break }; data.append(buffer, count: n) }
            body = data
        }
        Self.seen.append((request.httpMethod ?? "GET", request.url?.path ?? "", request.url?.query, request.value(forHTTPHeaderField: "Content-Type"), body))
        let (status, text) = Self.respond?(request) ?? (200, #"{"ok":true}"#)
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1",
                                                              headerFields: ["content-type": "application/json"])!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(text.utf8)); client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

private final class Notes: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [String] = []
    func add(_ event: GoodJunkWorker.Event) { if case let .note(text) = event { lock.lock(); items.append(text); lock.unlock() } }
    var all: [String] { lock.lock(); defer { lock.unlock() }; return items }
}

final class DeliveryLaneTests: XCTestCase {
    var root: URL!
    override func setUp() {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("findgood-deliver-\(UUID().uuidString)")
        DeliveryStub.seen = []; DeliveryStub.respond = nil
    }
    override func tearDown() { try? FileManager.default.removeItem(at: root); DeliveryStub.respond = nil }

    func overlay() throws -> Library {
        let library = Library(root: root.appendingPathComponent("Overlay SSD"))
        try library.label(.overlay, name: "Overlay SSD")
        return library
    }

    func worker(_ library: Library, broll: Library? = nil) throws -> GoodJunkWorker {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try JSONEncoder().encode(["workerId": "wkr_studio"]).write(to: root.appendingPathComponent("state.json"))
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [DeliveryStub.self]
        return GoodJunkWorker(client: GoodJunkClient(configuration: config, token: { "gj" }), libraries: .init(overlay: library, broll: broll),
                              stateURL: root.appendingPathComponent("state.json"))
    }

    static func claimed(path: String = "Found/2026-10/747 departs.mov", media: String = "video", from: String = "12", to: String = "19.5",
                        kind: String = "overlay", library: String = "Overlay SSD", clip: String = "fg1-747") -> String {
        #"{"delivery":{"id":"dlv_1","hunt_id":"hunt_1","result_id":"hres_1","from_s":"# + from + #","to_s":"# + to + #","status":"sending","worker_name":"Mac Studio","file":null,"error":null,"expires_at":"2026-11-19T00:00:00.000Z","claim":"clm_7f3a","clip":{"clip_id":""# + clip + #"","library_kind":""# + kind + #"","library_name":""# + library + #"","relative_path":""# + path + #"","media":""# + media + #"","title":"Qantas 747 departs Sydney / Kingsford Smith","duration":64.2,"source_url":"https://example.org/747"}}}"#
    }

    /// Answers a claim with `claim`, the rest as Good Junk would.
    func goodJunk(claim: String, upload: (Int, String) = (201, #"{"file":{}}"#),
                  renew: (Int, String) = (200, #"{"lease_until":"2026-11-05T10:10:00.000Z"}"#)) {
        DeliveryStub.respond = { request in
            let path = request.url?.path ?? ""
            if path.hasSuffix("/claim") { return (200, claim) }
            if path.hasSuffix("/file") { return upload }
            if path.hasSuffix("/renew") { return renew }
            if path.hasSuffix("/done") { return (200, #"{"delivery":{"id":"dlv_1","hunt_id":"hunt_1","result_id":"hres_1","status":"done"}}"#) }
            return (200, #"{"ok":true}"#)
        }
    }

    func body(_ suffix: String) throws -> [String: Any] {
        let data = try XCTUnwrap(DeliveryStub.seen.last { $0.path.hasSuffix(suffix) }?.body)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    @discardableResult
    func file(_ path: String, in library: Library, bytes: Data = Data("movie bytes".utf8)) throws -> URL {
        let url = library.root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try bytes.write(to: url)
        return url
    }

    // MARK: The lane

    func testTheLaneSendsTheStretchItWasAskedForAndFinishes() async throws {
        let library = try overlay()
        let source = try file("Found/2026-10/747 departs.mov", in: library)
        goodJunk(claim: Self.claimed())
        let worker = try worker(library)
        let asked = Notes()
        await worker.setMakeDelivery { url, delivery, folder in
            XCTAssertEqual(url.resolvingSymlinksInPath(), source.resolvingSymlinksInPath())
            XCTAssertEqual(delivery.from_s, 12)
            XCTAssertEqual(delivery.to_s, 19.5)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let out = folder.appendingPathComponent(DeliveryExport.fileName(delivery.clip?.title, fallback: "clip", ext: "mp4"))
            try Data("the stretch".utf8).write(to: out)
            return DeliveryExport.Made(file: out, contentType: "video/mp4", duration: 7.5, width: 1920, height: 1080)
        }
        let sent = try await worker.claimAndDeliver(events: { asked.add($0) })
        XCTAssertTrue(sent)
        XCTAssertEqual(DeliveryStub.seen.map(\.path), ["/v1/deliveries/claim", "/v1/deliveries/dlv_1/file", "/v1/deliveries/dlv_1/done"])
        XCTAssertEqual(try body("/claim")["worker_id"] as? String, "wkr_studio")
        let put = try XCTUnwrap(DeliveryStub.seen.first { $0.method == "PUT" })
        XCTAssertEqual(put.type, "video/mp4")
        XCTAssertEqual(put.body, Data("the stretch".utf8))
        let query = URLComponents(string: "x:?\(put.query ?? "")")?.queryItems ?? []
        XCTAssertEqual(query.first { $0.name == "worker_id" }?.value, "wkr_studio")
        XCTAssertEqual(query.first { $0.name == "claim" }?.value, "clm_7f3a", "the claim's token rides with the file")
        XCTAssertEqual(query.first { $0.name == "name" }?.value, "Qantas 747 departs Sydney Kingsford Smith.mp4")
        let done = try body("/done")
        XCTAssertEqual(done["claim"] as? String, "clm_7f3a")
        XCTAssertEqual(done["status"] as? String, "done")
        XCTAssertEqual(done["duration"] as? Double, 7.5)
        XCTAssertEqual(done["width"] as? Int, 1920)
        XCTAssertNil(done["error"] as? String)
        XCTAssertEqual(asked.all, ["Sent Qantas 747 departs Sydney / Kingsford Smith to CutGood (12.0–19.5 s, 7.5 s)."])
        XCTAssertFalse(FileManager.default.fileExists(atPath: FileManager.default.temporaryDirectory
            .appendingPathComponent("FindGood deliveries/dlv_1").path), "the export is cleared away")
        XCTAssertTrue(FileManager.default.fileExists(atPath: source.path), "the library is left as it was")
    }

    func testNothingToSendIsNothingDone() async throws {
        goodJunk(claim: #"{"delivery":null}"#)
        let sent = try await worker(try overlay()).claimAndDeliver(events: { _ in })
        XCTAssertFalse(sent)
        XCTAssertEqual(DeliveryStub.seen.map(\.path), ["/v1/deliveries/claim"])
    }

    func testAClipThatIsntThereFailsWithWhyInPlainWords() async throws {
        let library = try overlay()
        goodJunk(claim: Self.claimed(path: "Found/gone.mov"))
        let notes = Notes()
        let worker = try worker(library)
        await worker.setMakeDelivery { _, _, _ in XCTFail("nothing to export"); throw CancellationError() }
        _ = try await worker.claimAndDeliver(events: { notes.add($0) })
        let done = try body("/done")
        XCTAssertEqual(done["status"] as? String, "failed")
        XCTAssertEqual(done["error"] as? String, "Qantas 747 departs Sydney / Kingsford Smith isn't on Overlay SSD any more.")
        XCTAssertEqual(done["claim"] as? String, "clm_7f3a", "failed with the claim's token too")
        XCTAssertFalse(DeliveryStub.seen.contains { $0.method == "PUT" })

        // Moved since: its record says where it is now.
        var record = ClipRecord(id: "fg1-747", source: .init(root: library.root.path, relativePath: "Found/2026-11/747.mov", byteSize: 1, modified: Date()))
        record.library = .init(relativePath: "Found/2026-11/747.mov", copiedAt: Date())
        try library.save(record)
        let moved = try file("Found/2026-11/747.mov", in: library)
        let found = try GoodJunkWorker.deliverySource(try JSONDecoder().decode(Claimed.self, from: Data(Self.claimed(path: "Found/gone.mov").utf8)).delivery,
                                                       libraries: .init(overlay: library))
        XCTAssertEqual(found.resolvingSymlinksInPath(), moved.resolvingSymlinksInPath())
    }

    func testNoDriveNoBrollAndAPathOutOfTheLibraryAreRefused() throws {
        let library = try overlay()
        try file("secret.mov", in: Library(root: root))
        func source(_ json: String, broll: Library? = nil) -> String {
            do {
                _ = try GoodJunkWorker.deliverySource(try JSONDecoder().decode(Claimed.self, from: Data(json.utf8)).delivery,
                                                      libraries: .init(overlay: library, broll: broll))
                return "found"
            } catch { return (error as? DeliveryExport.Problem)?.message ?? "\(error)" }
        }
        XCTAssertEqual(source(Self.claimed(path: "../secret.mov")), "Qantas 747 departs Sydney / Kingsford Smith isn't on Overlay SSD any more.")
        XCTAssertEqual(source(Self.claimed(kind: "broll", library: "B-roll")), "This Mac has no B-roll library chosen in FindGood.")
        let away = Library(root: root.appendingPathComponent("Unplugged"))
        XCTAssertEqual(source(Self.claimed(kind: "broll", library: "B-roll RAID"), broll: away), "The B-roll RAID drive isn't attached.")
    }

    func testASymlinkOutOfTheLibraryAndAClipIdThatIsAPathAreRefused() throws {
        let library = try overlay()
        let secret = try file("secret.mov", in: Library(root: root))
        try file("Found/real.mov", in: library)
        let found = library.root.appendingPathComponent("Found")
        try FileManager.default.createSymbolicLink(at: found.appendingPathComponent("escape.mov"), withDestinationURL: secret)
        try FileManager.default.createSymbolicLink(at: found.appendingPathComponent("Away"), withDestinationURL: root)
        try FileManager.default.createSymbolicLink(at: found.appendingPathComponent("inside.mov"), withDestinationURL: found.appendingPathComponent("real.mov"))
        try FileManager.default.createDirectory(at: found.appendingPathComponent("folder.mov"), withIntermediateDirectories: true)
        try file("Found/notes.txt", in: library)
        func source(_ json: String) -> String {
            do {
                let url = try GoodJunkWorker.deliverySource(try JSONDecoder().decode(Claimed.self, from: Data(json.utf8)).delivery, libraries: .init(overlay: library))
                return url.lastPathComponent
            } catch { return (error as? DeliveryExport.Problem)?.message ?? "\(error)" }
        }
        let gone = "Qantas 747 departs Sydney / Kingsford Smith isn't on Overlay SSD any more."
        XCTAssertEqual(source(Self.claimed(path: "Found/escape.mov")), gone, "a symlink to a file outside the library")
        XCTAssertEqual(source(Self.claimed(path: "Found/Away/secret.mov")), gone, "a symlinked folder outside the library")
        XCTAssertEqual(source(Self.claimed(path: "Found/folder.mov")), gone, "a folder, not a file")
        XCTAssertEqual(source(Self.claimed(path: "Found/notes.txt")), gone, "not a media file")
        XCTAssertEqual(source(Self.claimed(path: "/Found/real.mov")), gone, "never an absolute path")
        XCTAssertEqual(source(Self.claimed(path: "Found/inside.mov")), "real.mov", "a symlink that stays inside is followed")

        // A clip id with ../ never reaches the catalog: a record planted beside it isn't read.
        var record = ClipRecord(id: "planted", source: .init(root: library.root.path, relativePath: "Found/real.mov", byteSize: 1, modified: Date()))
        record.library = .init(relativePath: "Found/real.mov", copiedAt: Date())
        try FileIO.writeAtomically(try FileIO.encoder.encode(record), to: library.workspace.appendingPathComponent("planted.json"))
        XCTAssertEqual(source(Self.claimed(path: "Found/gone.mov", clip: "../planted")), gone)
        XCTAssertFalse(GoodJunkWorker.isClipId("../planted"))
        XCTAssertFalse(GoodJunkWorker.isClipId("a/b"))
        XCTAssertFalse(GoodJunkWorker.isClipId(".."))
        XCTAssertTrue(GoodJunkWorker.isClipId("fg1-0a1b2c3d4e5f"))
    }

    func testOnlyTheLibraryTheDeliveryNamesIsReadFrom() throws {
        let library = try overlay()
        try file("Found/2026-10/747 departs.mov", in: library)
        let broll = Library(root: root.appendingPathComponent("B-roll RAID"))
        try broll.label(.broll, name: "B-roll RAID")
        try file("Found/2026-10/747 departs.mov", in: broll)
        func source(_ json: String) -> String {
            do {
                _ = try GoodJunkWorker.deliverySource(try JSONDecoder().decode(Claimed.self, from: Data(json.utf8)).delivery,
                                                      libraries: .init(overlay: library, broll: broll))
                return "found"
            } catch { return (error as? DeliveryExport.Problem)?.message ?? "\(error)" }
        }
        XCTAssertEqual(source(Self.claimed()), "found")
        XCTAssertEqual(source(Self.claimed(kind: "broll", library: "B-roll RAID")), "found")
        XCTAssertEqual(source(Self.claimed(library: "Overlay 2")), "That clip is on Overlay 2, not this Mac's Overlay SSD, so it isn't this Mac's to send.")
        XCTAssertEqual(source(Self.claimed(kind: "broll", library: "Studio B-roll")),
                       "That clip is on Studio B-roll, not this Mac's B-roll RAID, so it isn't this Mac's to send.")
        XCTAssertEqual(source(Self.claimed(kind: "music", library: "Music")), "FindGood doesn't send clips from a library of kind “music”.")
        // A B-roll library labelled Overlay isn't read as B-roll.
        let mislabelled = try overlay()
        do {
            _ = try GoodJunkWorker.deliverySource(try JSONDecoder().decode(Claimed.self, from: Data(Self.claimed(kind: "broll", library: "Overlay SSD").utf8)).delivery,
                                                  libraries: .init(overlay: library, broll: mislabelled))
            XCTFail("an Overlay library isn't B-roll")
        } catch let problem as DeliveryExport.Problem {
            XCTAssertEqual(problem.message, "That clip is in a B-roll library, but Overlay SSD is this Mac's Overlay library, so it isn't this Mac's to send.")
        }
    }

    func testTheLeaseIsRenewedWithTheClaimThroughALongExport() async throws {
        let library = try overlay()
        try file("Found/2026-10/747 departs.mov", in: library)
        goodJunk(claim: Self.claimed())
        let worker = try worker(library)
        await worker.setDeliveryRenewEvery(.milliseconds(40))
        await worker.setMakeDelivery { _, _, folder in
            try await Task.sleep(for: .milliseconds(300))
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let out = folder.appendingPathComponent("a.mp4")
            try Data("x".utf8).write(to: out)
            return DeliveryExport.Made(file: out, contentType: "video/mp4")
        }
        _ = try await worker.claimAndDeliver(events: { _ in })
        let renewals = DeliveryStub.seen.filter { $0.path == "/v1/deliveries/dlv_1/renew" }
        XCTAssertGreaterThanOrEqual(renewals.count, 2, "renewed while it exported")
        let renewal = try XCTUnwrap(renewals.first?.body.flatMap { try JSONSerialization.jsonObject(with: $0) as? [String: Any] })
        XCTAssertEqual(renewal["claim"] as? String, "clm_7f3a")
        XCTAssertEqual(renewal["worker_id"] as? String, "wkr_studio")
        XCTAssertEqual(DeliveryStub.seen.last?.path, "/v1/deliveries/dlv_1/done")
        XCTAssertEqual(try body("/done")["status"] as? String, "done")
    }

    func testALeaseLostAtARenewalStopsTheExportWithoutSendingOrFailingIt() async throws {
        let library = try overlay()
        try file("Found/2026-10/747 departs.mov", in: library)
        goodJunk(claim: Self.claimed(), renew: (409, #"{"error":"lease_lost","message":"Another Mac has this delivery now, or its lease ran out."}"#))
        let worker = try worker(library)
        await worker.setDeliveryRenewEvery(.milliseconds(30))
        await worker.setMakeDelivery { _, _, folder in
            try await Task.sleep(for: .seconds(20))
            XCTFail("the export is stopped")
            return DeliveryExport.Made(file: folder.appendingPathComponent("a.mp4"), contentType: "video/mp4")
        }
        let notes = Notes()
        let started = Date()
        _ = try await worker.claimAndDeliver(events: { notes.add($0) })
        XCTAssertLessThan(Date().timeIntervalSince(started), 10, "stopped at the renewal, not after the export")
        XCTAssertFalse(DeliveryStub.seen.contains { $0.method == "PUT" }, "nothing sent")
        XCTAssertFalse(DeliveryStub.seen.contains { $0.path.hasSuffix("/done") }, "someone else's now: not failed from here")
        XCTAssertEqual(notes.all.last, "Stopped sending Qantas 747 departs Sydney / Kingsford Smith: it finished, or another Mac has it now.")
    }

    func testAMacThatLostTheDeliveryStopsWithoutFailingIt() async throws {
        let library = try overlay()
        try file("Found/2026-10/747 departs.mov", in: library)
        goodJunk(claim: Self.claimed(), upload: (409, #"{"error":"lease_lost","message":"Another Mac has this delivery now, or its lease ran out."}"#))
        let worker = try worker(library)
        await worker.setMakeDelivery { _, _, folder in
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let out = folder.appendingPathComponent("a.mp4")
            try Data("x".utf8).write(to: out)
            return DeliveryExport.Made(file: out, contentType: "video/mp4")
        }
        let notes = Notes()
        _ = try await worker.claimAndDeliver(events: { notes.add($0) })
        XCTAssertFalse(DeliveryStub.seen.contains { $0.path.hasSuffix("/done") }, "someone else's now: not failed from here")
        XCTAssertEqual(notes.all.last, "Stopped sending Qantas 747 departs Sydney / Kingsford Smith: it finished, or another Mac has it now.")
    }

    func testAGoodJunkWithoutDeliveriesRestsTheLane() async throws {
        DeliveryStub.respond = { _ in (404, "404 Not Found") }
        let worker = try worker(try overlay())
        let notes = Notes()
        let first = try await worker.claimAndDeliver(events: { notes.add($0) })
        let second = try await worker.claimAndDeliver(events: { notes.add($0) })
        XCTAssertFalse(first); XCTAssertFalse(second)
        XCTAssertEqual(DeliveryStub.seen.count, 1, "it rests: no second ask")
        XCTAssertEqual(notes.all, ["Good Junk can't send files to CutGood yet: the lane waits for its update."])
    }

    // MARK: Making the file

    func testFileNamesAreOnesGoodJunkTakes() {
        XCTAssertEqual(DeliveryExport.fileName("Qantas 747 / “City of Canberra”: Sydney", fallback: "x", ext: "mp4"), "Qantas 747 City of Canberra Sydney.mp4")
        XCTAssertEqual(DeliveryExport.fileName("Zürich Flughafen", fallback: "x", ext: "jpg"), "Zurich Flughafen.jpg")
        XCTAssertEqual(DeliveryExport.fileName("...", fallback: "fg1-abc", ext: "mov"), "fg1-abc.mov")
        XCTAssertEqual(DeliveryExport.fileName(nil, fallback: "", ext: "png"), "clip.png")
        XCTAssertEqual(DeliveryExport.fileName(String(repeating: "a", count: 300), fallback: "x", ext: "mp4").count, 104)
    }

    func testAStillIsSentAsItIsAndAnOddTypeAsAJPEG() async throws {
        let folder = root.appendingPathComponent("out")
        let png = try picture(root.appendingPathComponent("City of Canberra.png"), type: .png)
        let made = try await DeliveryExport.make(from: png, media: "still", from: 3, to: 4, title: "City of Canberra", into: folder)
        XCTAssertEqual(made.contentType, "image/png")
        XCTAssertEqual(made.file.lastPathComponent, "City of Canberra.png")
        XCTAssertEqual(try Data(contentsOf: made.file), try Data(contentsOf: png))
        XCTAssertEqual(made.width, 320); XCTAssertEqual(made.height, 180)
        XCTAssertNil(made.duration)

        let bmp = try picture(root.appendingPathComponent("odd.bmp"), type: .bmp)
        let jpeg = try await DeliveryExport.make(from: bmp, media: "still", from: nil, to: nil, title: nil, into: folder)
        XCTAssertEqual(jpeg.contentType, "image/jpeg")
        XCTAssertEqual(jpeg.file.lastPathComponent, "odd.jpg")
        XCTAssertEqual(try Data(contentsOf: jpeg.file).prefix(2), Data([0xFF, 0xD8]))
    }

    func testAVideosStretchIsExportedAtMost1080p() async throws {
        let movie = root.appendingPathComponent("plane.mov")
        try await Self.movie(at: movie, seconds: 3, width: 640, height: 360)
        let made = try await DeliveryExport.make(from: movie, media: "video", from: 1, to: 2.5, title: "Plane", into: root.appendingPathComponent("out"))
        XCTAssertEqual(made.contentType, "video/mp4")
        XCTAssertEqual(made.file.pathExtension, "mp4")
        XCTAssertEqual(try XCTUnwrap(made.duration), 1.5, accuracy: 0.15)
        XCTAssertEqual(made.width, 640); XCTAssertEqual(made.height, 360)
        let size = try XCTUnwrap((try made.file.resourceValues(forKeys: [.fileSizeKey])).fileSize)
        XCTAssertLessThan(size, DeliveryExport.limit)

        // Over the limit even at 720p: ask for less.
        do {
            _ = try await DeliveryExport.make(from: movie, media: "video", from: nil, to: nil, title: "Plane", into: root.appendingPathComponent("tiny"), limit: 10)
            XCTFail("a 10-byte limit can't be met")
        } catch let problem as DeliveryExport.Problem {
            XCTAssertTrue(problem.message.hasPrefix("That stretch is too long to send"), problem.message)
        }
        do {
            _ = try await DeliveryExport.make(from: movie, media: "video", from: 5, to: 6, title: "Plane", into: root.appendingPathComponent("past"))
            XCTFail("past the end")
        } catch let problem as DeliveryExport.Problem {
            XCTAssertEqual(problem.message, "That stretch (5.0 s–6.0 s) is past the clip's end (3.0 s).")
        }
    }

    // MARK: Helpers

    private struct Claimed: Decodable { let delivery: GJDelivery }

    func picture(_ url: URL, type: NSBitmapImageRep.FileType) throws -> URL {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 320, pixelsHigh: 180, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                   isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSColor.systemBlue.setFill(); NSRect(x: 0, y: 0, width: 320, height: 180).fill()
        NSGraphicsContext.restoreGraphicsState()
        try XCTUnwrap(rep.representation(using: type, properties: [:])).write(to: url)
        return url
    }

    /// A short H.264 movie of a grey frame getting lighter, `seconds` long at 10 fps.
    static func movie(at url: URL, seconds: Int, width: Int, height: Int) async throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height,
        ])
        writer.add(input)
        writer.startWriting()
        writer.startSession(atSourceTime: .zero)
        for frame in 0..<(seconds * 10) {
            while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(5)) }
            var buffer: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, adaptor.pixelBufferPool!, &buffer)
            let pixels = try XCTUnwrap(buffer)
            CVPixelBufferLockBaseAddress(pixels, [])
            memset(CVPixelBufferGetBaseAddress(pixels), Int32(40 + frame * 4), CVPixelBufferGetDataSize(pixels))
            CVPixelBufferUnlockBaseAddress(pixels, [])
            adaptor.append(pixels, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: 10))
        }
        input.markAsFinished()
        await writer.finishWriting()
        XCTAssertEqual(writer.status, .completed, writer.error.map { "\($0)" } ?? "")
    }
}
