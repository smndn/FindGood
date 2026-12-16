import XCTest
import Foundation
import Darwin
@testable import FindGoodKit

/// Drives that pretend to be nearly full (`DiskSpace` with a made-up reader): each folder registered is a drive of
/// 1 TB (so 10 GB is kept free) with the free space set here. Nothing real is asked.
final class FakeDrives: @unchecked Sendable {
    private let lock = NSLock()
    private var drives: [(path: String, name: String, free: Int64, total: Int64)] = []
    private(set) var asked = 0

    static let terabyte: Int64 = 1_000_000_000_000
    static let reserve: Int64 = 10_000_000_000

    private static func key(_ url: URL) -> String { url.standardizedFileURL.resolvingSymlinksInPath().path }

    func add(_ url: URL, name: String, free: Int64, total: Int64 = FakeDrives.terabyte) {
        lock.withLock {
            drives.removeAll { $0.path == Self.key(url) }
            drives.append((Self.key(url), name, free, total))
        }
    }

    func setFree(_ url: URL, _ free: Int64) {
        lock.withLock {
            guard let i = drives.firstIndex(where: { $0.path == Self.key(url) }) else { return }
            drives[i].free = free
        }
    }

    var space: DiskSpace {
        DiskSpace(read: { [self] url in
            let path = Self.key(url)
            return lock.withLock {
                asked += 1
                let match = drives.filter { path == $0.path || path.hasPrefix($0.path + "/") }.max { $0.path.count < $1.path.count }
                return match.map { DiskSpace.Volume(name: $0.name, available: $0.free, total: $0.total) }
            }
        })
    }
}

/// The home base checks free space before it takes anything big (docs/VAULT.md, "Free space"): a body it would spool,
/// a trip file on the master, an intake into the Overlay library. Temporary folders only; servers on 127.0.0.1.
final class VaultSpaceTests: XCTestCase {
    var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("vault-space-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        LibraryStore.shared.forget()
        if let folder { try? FileManager.default.removeItem(at: folder) }
    }

    // MARK: - The reader and the reserve

    func testReserveIsTenGBOrTwoPercentOfASmallDrive() {
        let space = DiskSpace(read: { _ in nil })
        XCTAssertEqual(space.reserve(for: .init(name: "RAID", available: 0, total: 48 * FakeDrives.terabyte)), 10_000_000_000)
        XCTAssertEqual(space.reserve(for: .init(name: "SSD", available: 0, total: 100_000_000_000)), 2_000_000_000)
        // A drive that can't be asked is never refused.
        XCTAssertNil(space.refusal(1 << 40, at: folder))
    }

    func testTheWordsSayWhichDriveHowMuchMoreAndWhatIsKeptFree() throws {
        let drives = FakeDrives()
        drives.add(folder, name: "LocalRAID", free: FakeDrives.reserve)
        let refusal = try XCTUnwrap(drives.space.refusal(64_000_000, at: folder.appendingPathComponent("RawFootage/MAY-26")))
        XCTAssertEqual(refusal.status, 507)
        XCTAssertEqual(refusal.code, "insufficient_storage")
        XCTAssertEqual(refusal.message, "The home base is out of space on LocalRAID: it needs 64 MB more and keeps 10 GB free.")
        // Exactly enough is enough.
        drives.setFree(folder, FakeDrives.reserve + 64_000_000)
        XCTAssertNil(drives.space.refusal(64_000_000, at: folder))
    }

    func testThisMacsDriveCanBeAskedEvenForAFolderNotMadeYet() throws {
        let here = try XCTUnwrap(DiskSpace.readSystem(folder))
        XCTAssertGreaterThan(here.total, 0)
        XCTAssertGreaterThan(here.available, 0)
        XCTAssertFalse(here.name.isEmpty)
        let later = try XCTUnwrap(DiskSpace.readSystem(folder.appendingPathComponent("not/made/yet")))
        XCTAssertEqual(later.name, here.name)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appendingPathComponent("not").path), "asking makes nothing")
    }

    // MARK: - A body the spool folder has no room for

    /// The request's head only, over a plain socket; the answer's text. The body is never sent.
    func headOnly(port: UInt16, _ head: String) async throws -> String {
        try await Task.detached {
            let fd = socket(AF_INET, SOCK_STREAM, 0)
            guard fd >= 0 else { throw POSIXError(.EIO) }
            defer { close(fd) }
            var timeout = timeval(tv_sec: 10, tv_usec: 0)
            setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
            var address = sockaddr_in()
            address.sin_family = sa_family_t(AF_INET)
            address.sin_port = port.bigEndian
            address.sin_addr.s_addr = inet_addr("127.0.0.1")
            let connected = withUnsafePointer(to: &address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
            }
            guard connected == 0 else { throw POSIXError(.ECONNREFUSED) }
            let bytes = Array(head.utf8)
            guard send(fd, bytes, bytes.count, 0) == bytes.count else { throw POSIXError(.EIO) }
            var answer = Data()
            var buffer = [UInt8](repeating: 0, count: 4096)
            while true {
                let n = recv(fd, &buffer, buffer.count, 0)
                if n <= 0 { break }
                answer.append(contentsOf: buffer[0..<n])
                if let text = String(data: answer, encoding: .utf8), let end = text.range(of: "\r\n\r\n"),
                   let line = text.split(separator: "\r\n").first(where: { $0.lowercased().hasPrefix("content-length:") }),
                   let length = Int(line.split(separator: ":")[1].trimmingCharacters(in: .whitespaces)),
                   text[end.upperBound...].utf8.count >= length { break }
            }
            return String(data: answer, encoding: .utf8) ?? ""
        }.value
    }

    struct Base {
        var server: VaultServer
        var port: UInt16
        var admin: String
        var overlay: Library
        var stateFolder: URL
        var spool: URL { stateFolder.appendingPathComponent("incoming-bodies", isDirectory: true) }
    }

    func startBase(_ drives: FakeDrives, uploads: (any UploadReceiving)? = nil) async throws -> Base {
        let broll = Library(root: folder.appendingPathComponent("BRoll", isDirectory: true))
        let overlay = Library(root: folder.appendingPathComponent("Overlay", isDirectory: true))
        try broll.label(.broll, name: "B-roll")
        try overlay.label(.overlay, name: "Overlay")
        let tokens = VaultTokens(url: folder.appendingPathComponent("tokens.json"))
        let admin = try tokens.add(name: "Test admin", scopes: [.admin]).secret
        let state = folder.appendingPathComponent("state", isDirectory: true)
        var configuration = VaultServer.Configuration(libraries: [broll, overlay], name: "Test base", version: "test", port: 0, listen: .local,
                                                      stateFolder: state, tokens: tokens, uploads: uploads)
        configuration.space = drives.space
        let server = VaultServer(configuration: configuration)
        let port = try await server.start()
        addTeardownBlock { server.stop() }
        return Base(server: server, port: port, admin: admin, overlay: overlay, stateFolder: state)
    }

    func spooled(_ base: Base) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: base.spool.path)) ?? []).filter { $0.hasPrefix("body-") || $0.hasPrefix("intake-") }
    }

    func testAChunkTheSpoolDriveHasNoRoomForIsRefusedBeforeItIsRead() async throws {
        let drives = FakeDrives()
        drives.add(folder.appendingPathComponent("state"), name: "SimonBotStudioSSD", free: FakeDrives.reserve + 1_000_000)
        let base = try await startBase(drives)
        let sha = String(repeating: "a", count: 64)
        let answer = try await headOnly(port: base.port, """
            PUT /v1/uploads/xfr_one/chunks/0 HTTP/1.1\r
            Host: 127.0.0.1\r
            Authorization: Bearer \(base.admin)\r
            X-Chunk-SHA256: \(sha)\r
            Content-Length: 64000000\r
            \r

            """)
        XCTAssertTrue(answer.hasPrefix("HTTP/1.1 507 Insufficient Storage"), answer)
        XCTAssertTrue(answer.contains("insufficient_storage"), answer)
        XCTAssertTrue(answer.contains("The home base is out of space on SimonBotStudioSSD: it needs 63 MB more and keeps 10 GB free."), answer)
        XCTAssertEqual(spooled(base), [], "nothing of the body was spooled")
    }

    func testABodyWithPlentyOfRoomIsTakenAsBefore() async throws {
        let drives = FakeDrives()
        drives.add(folder, name: "Plenty", free: 900_000_000_000)
        let base = try await startBase(drives)
        let file = Data((0..<200_000).map { UInt8(truncatingIfNeeded: $0 &* 13 &+ 3) })
        var request = URLRequest(url: URL(string: "http://127.0.0.1:\(base.port)/v1/intake")!)
        request.httpMethod = "POST"
        request.setValue("Bearer \(base.admin)", forHTTPHeaderField: "Authorization")
        request.setValue(#"{"fileName":"Qantas.mov"}"#, forHTTPHeaderField: "X-FindGood-Provenance")
        let (data, response) = try await URLSession(configuration: .ephemeral).upload(for: request, from: file)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 201, String(data: data, encoding: .utf8) ?? "")
        XCTAssertTrue(FileManager.default.fileExists(atPath: base.overlay.root.appendingPathComponent("Found/intake/Qantas.mov").path))
        XCTAssertGreaterThan(drives.asked, 0, "the drives were asked")
    }

    // MARK: - Intake

    func testAnIntakeTheOverlayDriveHasNoRoomForIsRefusedBeforeItIsRead() async throws {
        let drives = FakeDrives()
        drives.add(folder, name: "Plenty", free: 900_000_000_000)
        drives.add(folder.appendingPathComponent("Overlay"), name: "OverlayDrive", free: FakeDrives.reserve + 1_000_000)
        let base = try await startBase(drives)
        let answer = try await headOnly(port: base.port, """
            POST /v1/intake HTTP/1.1\r
            Host: 127.0.0.1\r
            Authorization: Bearer \(base.admin)\r
            X-FindGood-Provenance: {"fileName":"Big.mov"}\r
            Content-Length: 5000000\r
            \r

            """)
        XCTAssertTrue(answer.hasPrefix("HTTP/1.1 507"), answer)
        XCTAssertTrue(answer.contains("out of space on OverlayDrive: it needs 4 MB more and keeps 10 GB free."), answer)
        XCTAssertEqual(spooled(base), [])
        XCTAssertFalse(FileManager.default.fileExists(atPath: base.overlay.root.appendingPathComponent("Found").path))
    }

    func testAnIntakeInProcessIsRefusedTooAndWritesNothing() async throws {
        let drives = FakeDrives()
        drives.add(folder, name: "Plenty", free: 900_000_000_000)
        drives.add(folder.appendingPathComponent("Overlay"), name: "OverlayDrive", free: FakeDrives.reserve + 100_000)
        let base = try await startBase(drives)
        let file = folder.appendingPathComponent("elsewhere/Clip.mov")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data((0..<200_000).map { UInt8(truncatingIfNeeded: $0 &* 7 &+ 1) }).write(to: file)
        do {
            _ = try await base.server.service.intake(file: file, provenance: VaultIntakeProvenance(fileName: "Clip.mov"))
            XCTFail("an intake with no room was filed")
        } catch let error as VaultError {
            XCTAssertEqual(error.status, 507)
            XCTAssertTrue(error.message.contains("OverlayDrive"), error.message)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: base.overlay.root.appendingPathComponent("Found").path))
        XCTAssertTrue(base.overlay.loadRecords().isEmpty)

        // Room made: the same intake goes in.
        drives.setFree(folder.appendingPathComponent("Overlay"), 900_000_000_000)
        let result = try await base.server.service.intake(file: file, provenance: VaultIntakeProvenance(fileName: "Clip.mov"))
        XCTAssertEqual(result.path, "Found/intake/Clip.mov")
    }

    // MARK: - Trip uploads on the master

    var master: URL { folder.appendingPathComponent("RAID/RawFootage", isDirectory: true) }

    func receiver(_ drives: FakeDrives) throws -> IngestReceiver {
        try FileManager.default.createDirectory(at: master, withIntermediateDirectories: true)
        return IngestReceiver(masterRoot: master, libraryId: "lib_test", locationId: "loc_raid", smallestChunk: 4 << 10, space: drives.space)
    }

    func data(_ count: Int, seed: UInt8) -> Data { Data((0..<count).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ Int(seed)) }) }

    func create(_ id: String, _ payload: Data, chunk: Int = 64 << 10) -> UploadCreateRequest {
        UploadCreateRequest(uploadId: id, batchId: "bat_space", tripFolder: "MAY-26/BOM-KUL-ADL", batchFiles: 1, fromDevice: "dev_test",
                            sentPath: "X4/\(id).insv", destinationPath: "MAY-26/BOM-KUL-ADL/X4/\(id).insv", bytes: Int64(payload.count),
                            chunkSize: chunk, sha256: IngestHash.sha256(payload))
    }

    func testAnUploadTheMasterHasNoRoomForIsRefusedBeforeAnyPiece() async throws {
        let drives = FakeDrives()
        drives.add(folder.appendingPathComponent("RAID"), name: "LocalRAID", free: FakeDrives.reserve + 100_000)
        let base = try receiver(drives)
        let payload = data(200_000, seed: 1)
        do {
            _ = try await base.create(create("xfr_big", payload))
            XCTFail("an upload with no room was begun")
        } catch UploadError.noSpace(let why) {
            XCTAssertTrue(why.hasPrefix("The home base is out of space on LocalRAID: it needs 100 KB more and keeps 10 GB free."), why)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: master.appendingPathComponent(".incoming").path), "nothing was staged")
        // Over HTTP it is a 507 in plain words.
        let error = IngestReceiver.vaultError(UploadError.noSpace("full")) as? VaultError
        XCTAssertEqual(error?.status, 507)
        XCTAssertEqual(error?.code, "insufficient_storage")

        // Plenty of room: the same file goes in whole.
        drives.setFree(folder.appendingPathComponent("RAID"), 900_000_000_000)
        let status = try await base.create(create("xfr_big", payload))
        XCTAssertEqual(status.state, .receiving)
    }

    func testRoomThatGoesMidUploadStopsTheNextPiece() async throws {
        let drives = FakeDrives()
        drives.add(folder.appendingPathComponent("RAID"), name: "LocalRAID", free: 900_000_000_000)
        let base = try receiver(drives)
        let payload = data(3 * (64 << 10), seed: 2)
        let chunk = 64 << 10
        _ = try await base.create(create("xfr_mid", payload))
        let first = payload.prefix(chunk)
        _ = try await base.putChunk(uploadId: "xfr_mid", index: 0, data: Data(first), sha256: IngestHash.sha256(Data(first)))
        // Someone else fills the RAID while the trip is on its way.
        drives.setFree(folder.appendingPathComponent("RAID"), FakeDrives.reserve + 1000)
        let second = Data(payload[chunk..<(2 * chunk)])
        do {
            _ = try await base.putChunk(uploadId: "xfr_mid", index: 1, data: second, sha256: IngestHash.sha256(second))
            XCTFail("a piece with no room was taken")
        } catch UploadError.noSpace(let why) {
            XCTAssertTrue(why.contains("LocalRAID"), why)
        }
        // The same over a spooled piece.
        let spooled = folder.appendingPathComponent("piece")
        try second.write(to: spooled)
        do {
            _ = try await base.putChunk(uploadId: "xfr_mid", index: 1, file: spooled, sha256: IngestHash.sha256(second))
            XCTFail("a spooled piece with no room was taken")
        } catch UploadError.noSpace {}
        let status = try await base.status(uploadId: "xfr_mid")
        XCTAssertEqual(status.chunksReceived, [0])
        XCTAssertEqual(status.missingChunks, [1, 2])
    }

    func testUploadCreateOverHTTPAnswers507() async throws {
        let drives = FakeDrives()
        drives.add(folder, name: "Plenty", free: 900_000_000_000)
        drives.add(folder.appendingPathComponent("RAID"), name: "LocalRAID", free: FakeDrives.reserve + 100_000)
        let ingest = try receiver(drives)
        let base = try await startBase(drives, uploads: ingest)
        var request = URLRequest(url: URL(string: "http://127.0.0.1:\(base.port)/v1/uploads")!)
        request.httpMethod = "POST"
        request.setValue("Bearer \(base.admin)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let body = try IngestWire.encoder.encode(create("xfr_http", data(200_000, seed: 3)))
        let (answer, response) = try await URLSession(configuration: .ephemeral).upload(for: request, from: body)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 507)
        let text = String(data: answer, encoding: .utf8) ?? ""
        XCTAssertTrue(text.contains("insufficient_storage") && text.contains("out of space on LocalRAID"), text)
    }

    // MARK: - The sender pauses the trip

    /// Counts the calls that begin a file, around the in-process endpoint.
    final class Counting: UploadEndpoint, @unchecked Sendable {
        let inner: LocalUploadEndpoint
        private let lock = NSLock()
        private var count = 0
        var creates: Int { lock.withLock { count } }
        var receiptKey: Data? { inner.receiptKey }
        init(_ inner: LocalUploadEndpoint) { self.inner = inner }
        func create(_ request: UploadCreateRequest) async throws -> UploadStatus {
            lock.withLock { count += 1 }
            return try await inner.create(request)
        }
        func putChunk(uploadId: String, index: Int, data: Data, sha256: String) async throws -> UploadStatus {
            try await inner.putChunk(uploadId: uploadId, index: index, data: data, sha256: sha256)
        }
        func finish(uploadId: String, _ request: UploadFinishRequest) async throws -> UploadStatus { try await inner.finish(uploadId: uploadId, request) }
        func status(uploadId: String) async throws -> UploadStatus { try await inner.status(uploadId: uploadId) }
    }

    func eventually(_ what: String, _ check: () async -> Bool) async throws {
        let deadline = Date().addingTimeInterval(10)
        while Date() < deadline {
            if await check() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Timed out waiting for \(what)")
        throw CancellationError()
    }

    func testAFullBasePausesTheTripWithItsWordsAndDoesntRetry() async throws {
        let drives = FakeDrives()
        drives.add(folder.appendingPathComponent("RAID"), name: "LocalRAID", free: FakeDrives.reserve + 50_000)
        let trip = folder.appendingPathComponent("TripSSD/MAY-26/BOM-KUL-ADL")
        try FileManager.default.createDirectory(at: trip.appendingPathComponent("X4"), withIntermediateDirectories: true)
        try data(200_000, seed: 4).write(to: trip.appendingPathComponent("X4/VID_1.insv"))
        try data(90_000, seed: 5).write(to: trip.appendingPathComponent("X4/VID_2.insv"))
        let endpoint = Counting(LocalUploadEndpoint(receiver: try receiver(drives)))
        let queue = UploadQueue(stateURL: folder.appendingPathComponent("app/queue.json"), endpoint: endpoint, deviceId: "dev_test",
                                options: .init(chunksInFlight: 2, retryDelay: 0.01, retryDelayCap: 0.05, chunkRetries: 4))
        let plan = try IngestPlanner.plan(folder: trip, trip: TripName(month: "MAY-26", route: "BOM-KUL-ADL"), chunkSize: 64 << 10)
        try await queue.add(plan)
        try await eventually("the trip to wait for room") {
            if case .baseFull = await queue.snapshot.activity { return true }
            return false
        }
        await queue.waitUntilIdle()
        let held = await queue.snapshot
        guard case .baseFull(let why) = held.activity else { return XCTFail("\(held.activity)") }
        XCTAssertTrue(why.hasPrefix("The home base is out of space on LocalRAID"), why)
        XCTAssertTrue(held.words.hasPrefix("The home base is full."), held.words)
        XCTAssertTrue(held.words.contains("LocalRAID") && held.words.contains("Resume"), held.words)
        XCTAssertFalse(held.paused, "only this trip waits; the queue isn't paused")
        XCTAssertEqual(held.batches.first?.full, why)
        XCTAssertTrue(held.batches.first?.words.contains("the home base is full") == true, held.batches.first?.words ?? "")
        XCTAssertTrue(held.jobs.allSatisfy { $0.state == .paused }, "\(held.jobs.map(\.state))")
        XCTAssertTrue(held.jobs.allSatisfy { $0.problem?.contains("LocalRAID") == true })
        XCTAssertFalse(held.jobs.contains { $0.state == .failed }, "nothing failed")
        // It doesn't keep asking.
        let asked = endpoint.creates
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(endpoint.creates, asked)
        XCTAssertEqual(asked, 1)

        // Held across a relaunch too.
        let again = UploadQueue(stateURL: folder.appendingPathComponent("app/queue.json"), endpoint: endpoint, deviceId: "dev_test")
        if case .baseFull = await again.snapshot.activity {} else { XCTFail("a relaunch forgot the base was full") }

        // Room made, Resume: it all goes.
        drives.setFree(folder.appendingPathComponent("RAID"), 900_000_000_000)
        await queue.resume()
        try await eventually("the trip to arrive") { await queue.snapshot.filesArrived == 2 }
        await queue.waitUntilIdle()
        let done = await queue.snapshot
        XCTAssertNil(done.batches.first?.full)
        XCTAssertEqual(done.activity, .done)
        XCTAssertTrue(done.jobs.allSatisfy { $0.problem == nil })
    }

    func testPlentyOfRoomSendsATripAsBefore() async throws {
        let drives = FakeDrives()
        drives.add(folder.appendingPathComponent("RAID"), name: "LocalRAID", free: 900_000_000_000)
        let trip = folder.appendingPathComponent("TripSSD/MAY-26/BOM-KUL-ADL")
        try FileManager.default.createDirectory(at: trip.appendingPathComponent("X4"), withIntermediateDirectories: true)
        try data(200_000, seed: 6).write(to: trip.appendingPathComponent("X4/VID_1.insv"))
        let queue = UploadQueue(stateURL: folder.appendingPathComponent("app/queue.json"), endpoint: LocalUploadEndpoint(receiver: try receiver(drives)),
                                deviceId: "dev_test", options: .init(chunksInFlight: 2, retryDelay: 0.01, retryDelayCap: 0.05, chunkRetries: 4))
        try await queue.add(try IngestPlanner.plan(folder: trip, trip: TripName(month: "MAY-26", route: "BOM-KUL-ADL"), chunkSize: 64 << 10))
        try await eventually("the trip to arrive") { await queue.snapshot.filesArrived == 1 }
        await queue.waitUntilIdle()
        let activity = await queue.snapshot.activity
        XCTAssertEqual(activity, .done)
        XCTAssertGreaterThan(drives.asked, 1, "asked at the start and at each piece")
    }
}
