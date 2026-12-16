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

    func create(_ request: UploadCreateRequest) async throws -> UploadStatus {
        try lock.withLock {
            guard let limit = uploadsAllowed, !begun.contains(request.uploadId) else { begun.insert(request.uploadId); return }
            guard begun.count < limit else { throw UploadError.transient("The hotel Wi-Fi dropped.") }
            begun.insert(request.uploadId)
        }
        return try await receiver.create(request, owner: owner)
    }

    func putChunk(uploadId: String, index: Int, data: Data, sha256: String) async throws -> UploadStatus {
        try await receiver.putChunk(uploadId: uploadId, index: index, data: data, sha256: sha256, owner: owner)
    }

    func finish(uploadId: String, _ request: UploadFinishRequest) async throws -> UploadStatus {
        try await receiver.finish(uploadId: uploadId, request, owner: owner)
    }

    func status(uploadId: String) async throws -> UploadStatus { try await receiver.status(uploadId: uploadId, owner: owner) }
}
