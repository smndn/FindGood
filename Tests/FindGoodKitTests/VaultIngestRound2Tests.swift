import XCTest
import Foundation
@testable import FindGoodKit

/// Review round 2 (trip upload and Safe to clear): a trip stranded by pairing again (N10), a 360 recording filed together
/// (N11), and the base checking a file it already has instead of taking it twice. Temporary folders stand in for the trip
/// SSD and the RAID master; the receiver runs in this process. Never the real drives.
final class VaultIngestRound2Tests: XCTestCase {
    private var scratch: URL!
    private var trip: URL!
    private var master: URL!

    static let chunk = 64 << 10
    static let fast = UploadQueue.Options(chunksInFlight: 2, retryDelay: 0.01, retryDelayCap: 0.05, chunkRetries: 4)
    static let tripName = TripName(month: "MAY-26", route: "BOM-KUL-ADL")

    override func setUpWithError() throws {
        scratch = FileManager.default.temporaryDirectory.appendingPathComponent("findgood-ingest-r2-\(UUID().uuidString)")
        trip = scratch.appendingPathComponent("TripSSD/MAY-26/BOM-KUL-ADL")
        master = scratch.appendingPathComponent("RAID/RawFootage")
        try FileManager.default.createDirectory(at: trip, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: master, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let scratch { try? FileManager.default.removeItem(at: scratch) }
    }

    // MARK: - Helpers

    @discardableResult
    private func file(_ url: URL, bytes: Int, seed: UInt8) throws -> Data {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        var data = Data(count: bytes)
        data.withUnsafeMutableBytes { raw in
            var x = UInt32(seed) &* 2654435761 | 1
            for i in 0..<bytes { x ^= x << 13; x ^= x >> 17; x ^= x << 5; raw[i] = UInt8(truncatingIfNeeded: x) }
        }
        try data.write(to: url)
        return data
    }

    @discardableResult
    private func tripFile(_ relative: String, bytes: Int, seed: UInt8) throws -> Data {
        try file(trip.appendingPathComponent(relative), bytes: bytes, seed: seed)
    }

    private func receiver() -> IngestReceiver {
        IngestReceiver(masterRoot: master, libraryId: "lib_test", locationId: "loc_raid", smallestChunk: 4 << 10)
    }

    private func queue(_ endpoint: any UploadEndpoint, book: ClearanceBook? = nil) -> UploadQueue {
        UploadQueue(stateURL: scratch.appendingPathComponent("app/queue.json"), endpoint: endpoint, deviceId: "dev_test",
                    options: Self.fast, clearance: book)
    }

    private func book() -> ClearanceBook { ClearanceBook(folder: scratch.appendingPathComponent("app/receipts")) }

    private func eventually(_ timeout: TimeInterval = 15, what: String = "condition", _ check: () async -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if await check() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Timed out waiting for \(what)")
        throw CancellationError()
    }

    /// Every regular file under the master (hidden folders apart), relative.
    private func filedOnMaster() -> [String] {
        let base = master.resolvingSymlinksInPath().path
        guard let walker = FileManager.default.enumerator(atPath: base) else { return [] }
        var out: [String] = []
        for case let path as String in walker {
            if path.split(separator: "/").contains(where: { $0.hasPrefix(".") }) { continue }
            var isFolder: ObjCBool = false
            if FileManager.default.fileExists(atPath: base + "/" + path, isDirectory: &isFolder), !isFolder.boolValue { out.append(path) }
        }
        return out.sorted()
    }

    // MARK: - N10: a trip begun before pairing again carries on as a new batch

    /// Halfway through a trip the laptop is paired with the base again (a new token). The base won't let the new token
    /// carry on the old batch; the queue says so in plain words, and trying again sends the trip as a new batch. The file
    /// that already arrived under the old batch is checked on the base and counted, not sent and filed a second time.
    func testATripBegunBeforePairingAgainIsSentAgainWithoutFilingTwice() async throws {
        try tripFile("iPhone/IMG_0001.MOV", bytes: 300_000, seed: 1)
        try tripFile("iPhone/IMG_0002.MOV", bytes: 250_000, seed: 2)
        try tripFile("iPhone/IMG_0003.MOV", bytes: 200_000, seed: 3)
        let base = receiver(), receipts = book()
        let plan = try IngestPlanner.plan(folder: trip, trip: Self.tripName, chunkSize: Self.chunk)

        // The old pass sends one file, then the Wi-Fi goes.
        let before = queue(OwnedUploadEndpoint(base, owner: "tok_old", uploadsAllowed: 1), book: receipts)
        try await before.add(plan)
        try await eventually(what: "the first file to arrive") { await before.snapshot.jobs.filter { $0.state == .arrived }.count == 1 }
        await before.shutdown()

        // Paired again: a new token. The old batch can't be carried on.
        let after = queue(OwnedUploadEndpoint(base, owner: "tok_new"), book: receipts)
        await after.start()
        try await eventually(what: "the old batch to stop") {
            let jobs = await after.snapshot.jobs
            return jobs.filter { $0.state == .failed }.count == 2
        }
        let stuck = await after.snapshot
        let why = try XCTUnwrap(stuck.jobs.first { $0.state == .failed }?.problem)
        XCTAssertTrue(why.contains("paired"), why)

        // Try again: the whole trip goes as a new batch.
        let failed = try XCTUnwrap(stuck.jobs.first { $0.state == .failed })
        await after.retry(jobId: failed.id)
        try await eventually(what: "the trip to arrive again") {
            let snapshot = await after.snapshot
            return snapshot.batches.count == 1 && snapshot.batches[0].hasReceipt && snapshot.jobs.allSatisfy { $0.state == .arrived }
        }
        let done = await after.snapshot
        await after.shutdown()
        XCTAssertNotEqual(done.batches[0].id, plan.batchId, "sent as a new batch")
        XCTAssertEqual(filedOnMaster(), ["MAY-26/BOM-KUL-ADL/iPhone/IMG_0001.MOV", "MAY-26/BOM-KUL-ADL/iPhone/IMG_0002.MOV",
                                         "MAY-26/BOM-KUL-ADL/iPhone/IMG_0003.MOV"], "nothing filed twice")
        let receipt = try XCTUnwrap(receipts.receipt(batchId: done.batches[0].id))
        XCTAssertEqual(receipt.files.map(\.sentPath).sorted(), ["iPhone/IMG_0001.MOV", "iPhone/IMG_0002.MOV", "iPhone/IMG_0003.MOV"])
        for bundle in plan.bundles {
            XCTAssertEqual(receipts.status(for: bundle, batchId: done.batches[0].id, sourceRoot: plan.sourceRoot, jobs: done.jobs), .safeToClear,
                           bundle.id)
        }
    }

    // MARK: - N11: a 360 recording is filed together

    /// One lens file's name is already taken on the RAID: every file of the recording gets the same " 2", so the pair
    /// stays a pair, and the receipt says exactly where each went. What was there is untouched.
    func testA360RecordingWithATakenNameIsFiledTogether() async throws {
        try tripFile("X4/VID_20260512_101233_00_004.insv", bytes: 300_000, seed: 1)
        try tripFile("X4/VID_20260512_101233_10_004.insv", bytes: 310_000, seed: 2)
        try tripFile("X4/LRV_20260512_101233_11_004.lrv", bytes: 40_000, seed: 3)
        let taken = master.appendingPathComponent("MAY-26/BOM-KUL-ADL/X4/VID_20260512_101233_10_004.insv")
        let old = try file(taken, bytes: 123_456, seed: 9)
        let receipts = book()
        let sender = queue(LocalUploadEndpoint(receiver: receiver()), book: receipts)
        let plan = try IngestPlanner.plan(folder: trip, trip: Self.tripName, chunkSize: Self.chunk)
        XCTAssertEqual(plan.bundles.count, 1)
        try await sender.add(plan)
        await sender.waitUntilIdle()
        await sender.shutdown()

        XCTAssertEqual(filedOnMaster(), ["MAY-26/BOM-KUL-ADL/X4/LRV_20260512_101233_11_004 2.lrv",
                                         "MAY-26/BOM-KUL-ADL/X4/VID_20260512_101233_00_004 2.insv",
                                         "MAY-26/BOM-KUL-ADL/X4/VID_20260512_101233_10_004 2.insv",
                                         "MAY-26/BOM-KUL-ADL/X4/VID_20260512_101233_10_004.insv"])
        XCTAssertEqual(try Data(contentsOf: taken), old, "what was there is untouched")
        let receipt = try XCTUnwrap(receipts.receipt(batchId: plan.batchId))
        XCTAssertEqual(receipt.files.map(\.filedPath).sorted(), ["MAY-26/BOM-KUL-ADL/X4/LRV_20260512_101233_11_004 2.lrv",
                                                                   "MAY-26/BOM-KUL-ADL/X4/VID_20260512_101233_00_004 2.insv",
                                                                   "MAY-26/BOM-KUL-ADL/X4/VID_20260512_101233_10_004 2.insv"])
    }

    /// The files of a recording filed with " 2" still group as one recording (FindGood's own bundler, on the RAID).
    func testA360RecordingWithASharedNumberStillGroups() throws {
        for name in ["VID_20260512_101233_00_004", "VID_20260512_101233_10_004", "VID_20260512_101233_00_004 2", "VID_20260512_101233_10_004 2"] {
            try tripFile("X4/\(name).insv", bytes: 1_000, seed: 1)
        }
        try tripFile("X4/LRV_20260512_101233_11_004.lrv", bytes: 500, seed: 2)
        try tripFile("X4/LRV_20260512_101233_11_004 2.lrv", bytes: 500, seed: 2)
        let bundles = try CaptureBundler.bundles(in: trip)
        XCTAssertEqual(bundles.count, 2, "\(bundles.map(\.id))")
        XCTAssertEqual(bundles.map(\.kind), [.insta360, .insta360])
        XCTAssertEqual(bundles.map { $0.members.count }, [3, 3])
        let numbered = try XCTUnwrap(bundles.first { $0.id.contains(" 2") })
        XCTAssertTrue(numbered.members.allSatisfy { $0.relativePath.contains(" 2.") }, "\(numbered.members.map(\.relativePath))")
    }

    // MARK: - N2: the folder dropped again (the kit's side)

    /// A 360 recording's second lens file was copied to the trip SSD after the rest had gone home. Dropped again, the
    /// recording goes again whole as a new batch; the files the base already has are checked there and not filed twice,
    /// so the recording stays under its own names, and the trip is clear once the new receipt matches.
    func testALensAddedLaterSendsTheRecordingWholeWithoutFilingTwice() async throws {
        try tripFile("X4/VID_20260512_101233_00_004.insv", bytes: 300_000, seed: 1)
        try tripFile("X4/LRV_20260512_101233_11_004.lrv", bytes: 40_000, seed: 3)
        let receipts = book()
        let sender = queue(LocalUploadEndpoint(receiver: receiver()), book: receipts)
        let first = try IngestPlanner.plan(folder: trip, trip: Self.tripName, chunkSize: Self.chunk)
        try await sender.add(first)
        await sender.waitUntilIdle()
        var check = TripCheck.check(try TripScan.take(trip), queue: await sender.snapshot, book: receipts)
        XCTAssertTrue(check.allSafe)

        try tripFile("X4/VID_20260512_101233_10_004.insv", bytes: 310_000, seed: 2)
        check = TripCheck.check(try TripScan.take(trip), queue: await sender.snapshot, book: receipts)
        XCTAssertFalse(check.allSafe, "a lens no batch has")
        XCTAssertEqual(check.rows.count, 1)
        XCTAssertEqual(check.rows[0].unsent, ["X4/VID_20260512_101233_10_004.insv"])
        XCTAssertEqual(check.rows[0].status, .notSent)
        XCTAssertEqual(check.toSend.map { $0.members.count }, [3])

        let second = try IngestPlanner.plan(folder: trip, trip: Self.tripName, bundles: check.toSend, chunkSize: Self.chunk)
        try await sender.add(second)
        await sender.waitUntilIdle()
        let snapshot = await sender.snapshot
        await sender.shutdown()
        XCTAssertEqual(filedOnMaster(), ["MAY-26/BOM-KUL-ADL/X4/LRV_20260512_101233_11_004.lrv",
                                         "MAY-26/BOM-KUL-ADL/X4/VID_20260512_101233_00_004.insv",
                                         "MAY-26/BOM-KUL-ADL/X4/VID_20260512_101233_10_004.insv"])
        XCTAssertEqual(receipts.receipt(batchId: second.batchId)?.files.count, 3)
        check = TripCheck.check(try TripScan.take(trip), queue: snapshot, book: receipts)
        XCTAssertTrue(check.allSafe, "\(check.rows.map(\.status))")
        XCTAssertEqual(check.rows[0].batchIds, [second.batchId])
    }

    /// Something in the folder FindGood doesn't send (a hidden file that isn't the Mac's own) keeps the trip from being
    /// called clear, even with every recording Safe to clear. The Mac's own `.DS_Store` doesn't. A trip judged from the
    /// queue's plans alone (the drive not read) is never clear.
    func testWhatIsntSentKeepsTheFolderFromBeingClear() async throws {
        try tripFile("iPhone/IMG_0001.MOV", bytes: 200_000, seed: 1)
        let receipts = book()
        let sender = queue(LocalUploadEndpoint(receiver: receiver()), book: receipts)
        let plan = try IngestPlanner.plan(folder: trip, trip: Self.tripName, chunkSize: Self.chunk)
        try await sender.add(plan)
        await sender.waitUntilIdle()
        let snapshot = await sender.snapshot
        await sender.shutdown()
        try Data("x".utf8).write(to: trip.appendingPathComponent(".DS_Store"))
        XCTAssertTrue(TripCheck.check(try TripScan.take(trip), queue: snapshot, book: receipts).allSafe)

        try tripFile("iPhone/.IMG_0002.MOV", bytes: 1_000, seed: 2)
        let check = TripCheck.check(try TripScan.take(trip), queue: snapshot, book: receipts)
        XCTAssertEqual(check.notSent, ["iPhone/.IMG_0002.MOV"])
        XCTAssertEqual(check.rows.map(\.status), [.safeToClear])
        XCTAssertFalse(check.allSafe)

        let planned = TripCheck.check(TripScan.planned(root: trip.path, queue: snapshot), queue: snapshot, book: receipts)
        XCTAssertEqual(planned.rows.map(\.status), [.safeToClear])
        XCTAssertFalse(planned.allSafe, "the drive wasn't looked at")
    }

    // MARK: - The base's check of a file it already has

    /// The place an earlier batch is said to have filed a file holds other bytes: the file is taken as usual and filed
    /// beside it. A place outside the file's own folder is never read.
    func testACopyOnTheBaseThatDoesntMatchIsNotCounted() async throws {
        let data = try file(scratch.appendingPathComponent("payload"), bytes: 200_000, seed: 4)
        let dest = "MAY-26/BOM-KUL-ADL/iPhone/IMG_0001.MOV"
        let other = try file(master.appendingPathComponent(dest), bytes: 200_000, seed: 5)
        let base = receiver()
        let wrong = UploadCreateRequest(uploadId: "xfr_one", batchId: "bat_two", tripFolder: "MAY-26/BOM-KUL-ADL", batchFiles: 2, fromDevice: "dev_test",
                                        sentPath: "iPhone/IMG_0001.MOV", destinationPath: dest, bytes: Int64(data.count), chunkSize: Self.chunk,
                                        sha256: IngestHash.sha256(data), alreadyFiledAt: dest)
        var status = try await base.create(wrong)
        XCTAssertEqual(status.state, .checking)
        try await eventually(what: "the check to end") { (try? await base.status(uploadId: "xfr_one").state) == .receiving }
        var offset = 0, index = 0
        while offset < data.count {
            let piece = data.subdata(in: offset..<min(data.count, offset + Self.chunk))
            _ = try await base.putChunk(uploadId: "xfr_one", index: index, data: piece, sha256: IngestHash.sha256(piece))
            offset += Self.chunk; index += 1
        }
        status = try await base.finish(uploadId: "xfr_one", .init(sha256: IngestHash.sha256(data)))
        XCTAssertEqual(status.state, .filed)
        XCTAssertEqual(status.filedPath, "MAY-26/BOM-KUL-ADL/iPhone/IMG_0001 2.MOV")
        XCTAssertEqual(try Data(contentsOf: master.appendingPathComponent(dest)), other, "what was there is untouched")

        let outside = UploadCreateRequest(uploadId: "xfr_two", batchId: "bat_two", tripFolder: "MAY-26/BOM-KUL-ADL", batchFiles: 2, fromDevice: "dev_test",
                                          sentPath: "iPhone/IMG_0002.MOV", destinationPath: "MAY-26/BOM-KUL-ADL/iPhone/IMG_0002.MOV",
                                          bytes: Int64(data.count), chunkSize: Self.chunk, sha256: IngestHash.sha256(data),
                                          alreadyFiledAt: "MAY-26/BOM-KUL-ADL/iPhone/IMG_0001 2.MOV")
        let ignored = try await base.create(outside)
        XCTAssertEqual(ignored.state, .receiving, "another file's place is never taken as this one's")
        XCTAssertNil(IngestReceiver.suffixNumber("MAY-26/X/IMG_0001.MOV", of: dest))
        XCTAssertEqual(IngestReceiver.suffixNumber("MAY-26/BOM-KUL-ADL/iPhone/IMG_0001 12.MOV", of: dest), 12)
        XCTAssertNil(IngestReceiver.suffixNumber("MAY-26/BOM-KUL-ADL/iPhone/IMG_0001 02.MOV", of: dest))
    }

    // MARK: - N10 over HTTP

    /// Over the real routes, a batch begun with one token answers another with `not_yours`, which the sender reads as
    /// "send it again", not as a refusal of the file.
    func testAnotherTokensBatchAnswersNotYoursOverHTTP() async throws {
        let tokens = VaultTokens(url: scratch.appendingPathComponent("tokens.json"))
        let base = receiver()
        let configuration = VaultServer.Configuration(libraries: [], name: "Test base", version: "test", port: 0, listen: .local,
                                                      stateFolder: scratch.appendingPathComponent("HomeBase", isDirectory: true),
                                                      tokens: tokens, uploads: base)
        let server = VaultServer(configuration: configuration)
        let port = try await server.start()
        defer { server.stop() }
        let url = URL(string: "http://127.0.0.1:\(port)")!
        let session = URLSession(configuration: .ephemeral)
        let old = HTTPUploadEndpoint(base: url, token: try tokens.add(name: "Laptop", scopes: [.intake]).secret, session: session)
        let new = HTTPUploadEndpoint(base: url, token: try tokens.add(name: "Laptop (paired again)", scopes: [.intake]).secret, session: session)
        let data = Data(repeating: 5, count: 1 << 20)
        func request(_ id: String, _ name: String) -> UploadCreateRequest {
            UploadCreateRequest(uploadId: id, batchId: "bat_trip", tripFolder: "MAY-26/BOM-KUL-ADL", batchFiles: 2, fromDevice: "dev_test",
                                sentPath: name, destinationPath: "MAY-26/BOM-KUL-ADL/" + name, bytes: Int64(data.count), chunkSize: 1 << 20,
                                sha256: IngestHash.sha256(data))
        }
        _ = try await old.create(request("xfr_a", "A.MOV"))
        do {
            _ = try await new.create(request("xfr_b", "B.MOV"))
            XCTFail("another token added to the batch")
        } catch UploadError.notYours(let why) {
            XCTAssertTrue(why.contains("paired again"), why)
        }
        do {
            _ = try await new.create(request("xfr_a", "A.MOV"))
            XCTFail("another token carried the upload on")
        } catch UploadError.notYours {}

        // A pass taken back: the trip waits (nothing is failed), it isn't refused file by file. Nothing proves the refusal
        // came from the base (round 3, F7), so the words never say to pair again: they point at the network.
        let revoked = try tokens.add(name: "Old laptop", scopes: [.intake])
        _ = try tokens.revoke(revoked.token.id)
        let gone = HTTPUploadEndpoint(base: url, token: revoked.secret, session: session)
        do {
            _ = try await gone.create(request("xfr_c", "C.MOV"))
            XCTFail("a revoked pass was let in")
        } catch UploadError.transient(let why) {
            XCTAssertEqual(why, "Couldn't confirm this is your home base. Check you're on your home network or Tailscale.")
        }
    }
}

/// One token's side of the receiver, as the base's routes give it (`owner` is the token's id). `uploadsAllowed`: only
/// that many different uploads may begin; any other can't reach the base.
final class OwnedUploadEndpoint: UploadEndpoint, @unchecked Sendable {
    let receiver: IngestReceiver
    let owner: String
    private let lock = NSLock()
    private let uploadsAllowed: Int?
    private var begun: Set<String> = []

    init(_ receiver: IngestReceiver, owner: String, uploadsAllowed: Int? = nil) {
        self.receiver = receiver; self.owner = owner; self.uploadsAllowed = uploadsAllowed
    }

    /// As the base's routes do (`VaultServer.signed`): receipts signed with the token's key. The owner stands in for
    /// the token's text.
    var receiptKey: Data? { VaultTrust.key(token: owner) }

    private func signed(_ status: UploadStatus) -> UploadStatus {
        guard let receipt = status.receipt, let key = receiptKey else { return status }
        var status = status
        status.receipt = receipt.signed(key: key)
        return status
    }

    func create(_ request: UploadCreateRequest) async throws -> UploadStatus {
        try lock.withLock {
            guard let limit = uploadsAllowed, !begun.contains(request.uploadId) else { begun.insert(request.uploadId); return }
            guard begun.count < limit else { throw UploadError.transient("The hotel Wi-Fi dropped.") }
            begun.insert(request.uploadId)
        }
        return signed(try await receiver.create(request, owner: owner))
    }

    func putChunk(uploadId: String, index: Int, data: Data, sha256: String) async throws -> UploadStatus {
        signed(try await receiver.putChunk(uploadId: uploadId, index: index, data: data, sha256: sha256, owner: owner))
    }

    func finish(uploadId: String, _ request: UploadFinishRequest) async throws -> UploadStatus {
        signed(try await receiver.finish(uploadId: uploadId, request, owner: owner))
    }

    func status(uploadId: String) async throws -> UploadStatus { signed(try await receiver.status(uploadId: uploadId, owner: owner)) }
}
