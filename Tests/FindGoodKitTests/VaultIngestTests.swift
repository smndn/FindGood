import XCTest
import Foundation
@testable import FindGoodKit

/// Trip ingest: planning, sending, the base's checks and filing, receipts and Safe to clear. Every test uses temporary
/// folders standing in for the trip SSD and the RAID master, and the in-process endpoint (no network).
final class VaultIngestTests: XCTestCase {
    private var scratch: URL!
    private var trip: URL!
    private var master: URL!

    override func setUpWithError() throws {
        scratch = FileManager.default.temporaryDirectory.appendingPathComponent("findgood-ingest-\(UUID().uuidString)")
        trip = scratch.appendingPathComponent("TripSSD/MAY-26/BOM-KUL-ADL")
        master = scratch.appendingPathComponent("RAID/RawFootage")
        try FileManager.default.createDirectory(at: trip, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: master, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let scratch { try? FileManager.default.removeItem(at: scratch) }
    }

    // MARK: - Helpers

    static let chunk = 64 << 10
    static let fast = UploadQueue.Options(chunksInFlight: 2, retryDelay: 0.01, retryDelayCap: 0.05, chunkRetries: 4)

    @discardableResult
    private func file(_ relative: String, bytes: Int, seed: UInt8 = 7) throws -> URL {
        let url = trip.appendingPathComponent(relative)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        var data = Data(count: bytes)
        data.withUnsafeMutableBytes { raw in
            var x = UInt32(seed) &* 2654435761 | 1
            for i in 0..<bytes { x ^= x << 13; x ^= x >> 17; x ^= x << 5; raw[i] = UInt8(truncatingIfNeeded: x) }
        }
        try data.write(to: url)
        return url
    }

    /// Every file under `root`, hidden ones too: relative path → SHA-256.
    private func tree(_ root: URL) throws -> [String: String] {
        var out: [String: String] = [:]
        let base = root.resolvingSymlinksInPath().path
        guard let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey]) else { return out }
        for case let url as URL in walker where (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true {
            let path = String(url.resolvingSymlinksInPath().path.dropFirst(base.count + 1))
            out[path] = IngestHash.sha256(try Data(contentsOf: url))
        }
        return out
    }

    private func sha(_ url: URL) throws -> String { IngestHash.sha256(try Data(contentsOf: url)) }

    private func receiver(events: IngestEventLog? = nil) -> IngestReceiver {
        // Small pieces keep these tests quick; the base's own floor (1 MB) is tested in VaultIngestSafetyTests.
        IngestReceiver(masterRoot: master, libraryId: "lib_test", locationId: "loc_raid", smallestChunk: 4 << 10, onFiled: { events?.append($0) })
    }

    private func queue(_ endpoint: any UploadEndpoint, options: UploadQueue.Options = fast, book: ClearanceBook? = nil) -> UploadQueue {
        UploadQueue(stateURL: scratch.appendingPathComponent("app/queue.json"), endpoint: endpoint, deviceId: "dev_test",
                    options: options, clearance: book)
    }

    private func plan(starred: Set<String> = [], chunkSize: Int = chunk) throws -> IngestPlan {
        try IngestPlanner.plan(folder: trip, trip: TripName(month: "MAY-26", route: "BOM-KUL-ADL"), starred: starred, chunkSize: chunkSize)
    }

    private func eventually(_ timeout: TimeInterval = 10, _ what: String = "condition", _ check: () async -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if await check() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Timed out waiting for \(what)")
        throw CancellationError()
    }

    private func request(_ id: String, dest: String, data: Data, chunkSize: Int = chunk, batchFiles: Int = 1, sha: String? = nil) -> UploadCreateRequest {
        UploadCreateRequest(uploadId: id, batchId: "bat_one", tripFolder: "MAY-26/BOM-KUL-ADL", batchFiles: batchFiles,
                            fromDevice: "dev_test", sentPath: (dest as NSString).lastPathComponent, destinationPath: dest,
                            bytes: Int64(data.count), chunkSize: chunkSize, sha256: sha ?? IngestHash.sha256(data))
    }

    private func putAll(_ receiver: IngestReceiver, _ id: String, _ data: Data, chunkSize: Int = chunk) async throws {
        var index = 0, offset = 0
        repeat {
            let piece = data.subdata(in: offset..<min(data.count, offset + chunkSize))
            _ = try await receiver.putChunk(uploadId: id, index: index, data: piece, sha256: IngestHash.sha256(piece))
            index += 1; offset += chunkSize
        } while offset < data.count
    }

    // MARK: - Planning

    func testTripSuggestedFromFolderNames() throws {
        try file("X4/VID_1.insv", bytes: 10)
        let bundles = try CaptureBundler.bundles(in: trip)
        XCTAssertEqual(IngestPlanner.suggestTrip(folder: trip, bundles: bundles), TripName(month: "MAY-26", route: "BOM-KUL-ADL"))
        // Dropped one level up: the route comes from the first folder inside.
        let monthFolder = trip.deletingLastPathComponent()
        XCTAssertEqual(IngestPlanner.suggestTrip(folder: monthFolder, bundles: try CaptureBundler.bundles(in: monthFolder)),
                       TripName(month: "MAY-26", route: "BOM-KUL-ADL"))
        XCTAssertEqual(IngestPlanner.monthToken("2026-05"), "MAY-26")
        XCTAssertEqual(IngestPlanner.monthToken("may_2026"), "MAY-26")
        XCTAssertNil(IngestPlanner.monthToken("X4"))
        XCTAssertNil(IngestPlanner.routeToken("JUL-26"))
        XCTAssertNil(IngestPlanner.routeToken("OSMO3"))
        // No month folder: the month most files were recorded in.
        var may = DateComponents(); may.year = 2026; may.month = 3; may.day = 9
        let date = Calendar(identifier: .gregorian).date(from: may)!
        let other = scratch.appendingPathComponent("Untitled")
        XCTAssertEqual(IngestPlanner.suggestTrip(folder: other, bundles: [], recordedDates: [date, date]).month, "MAR-26")
        XCTAssertFalse(TripName(month: "May 26", route: "BOM").isValid)
        XCTAssertFalse(TripName(month: "MAY-26", route: "../x").isValid)
    }

    func testPlannedPathsKeepTheTripShape() {
        let trip = TripName(month: "MAY-26", route: "BOM-KUL-ADL")
        XCTAssertEqual(IngestPlanner.destination(for: "X4/VID_1.insv", trip: trip), "MAY-26/BOM-KUL-ADL/X4/VID_1.insv")
        XCTAssertEqual(IngestPlanner.destination(for: "MAY-26/BOM-KUL-ADL/X4/VID_1.insv", trip: trip), "MAY-26/BOM-KUL-ADL/X4/VID_1.insv")
        XCTAssertEqual(IngestPlanner.destination(for: "BOM-KUL-ADL/iPhone17P/IMG_1.MOV", trip: trip), "MAY-26/BOM-KUL-ADL/iPhone17P/IMG_1.MOV")
        XCTAssertEqual(IngestPlanner.destination(for: "X4/DCIM/Camera01/VID_1.insv", trip: trip), "MAY-26/BOM-KUL-ADL/X4/DCIM/Camera01/VID_1.insv")
        XCTAssertEqual(IngestPlanner.destination(for: "Card A/VID_1.insv", trip: trip, cameraFolders: ["Card A": "X4"]), "MAY-26/BOM-KUL-ADL/X4/VID_1.insv")
        XCTAssertEqual(IngestPlanner.destination(for: "DJI_0001.MP4", trip: trip), "MAY-26/BOM-KUL-ADL/DJI/DJI_0001.MP4")
        XCTAssertEqual(IngestPlanner.destination(for: "notes.txt", trip: trip), "MAY-26/BOM-KUL-ADL/Other/notes.txt")
        XCTAssertEqual(IngestPlanner.destination(for: "notes.txt", trip: trip, cameraFolders: ["": "Docs"]), "MAY-26/BOM-KUL-ADL/Docs/notes.txt")
        let bundles = [CaptureBundle(id: "a", kind: .single, members: [.init(relativePath: "X4/a.insv", role: .primary, bytes: 1)]),
                       CaptureBundle(id: "b", kind: .single, members: [.init(relativePath: "b.txt", role: .primary, bytes: 1)])]
        XCTAssertEqual(IngestPlanner.cameraFolders(in: bundles, trip: trip), ["X4", ""])
    }

    func testOrderStarredThenSmallThenTheRest() throws {
        let big: Int64 = 4 << 30
        let bundles = [
            CaptureBundle(id: "X4/VID_1.insv", kind: .insta360, members: [
                .init(relativePath: "X4/VID_1.insv", role: .primary, bytes: big),
                .init(relativePath: "X4/LRV_1.lrv", role: .preview, bytes: 300 << 20)]),
            CaptureBundle(id: "X4/VID_2.insv", kind: .insta360, members: [
                .init(relativePath: "X4/VID_2.insv", role: .primary, bytes: big),
                .init(relativePath: "X4/LRV_2.lrv", role: .preview, bytes: 300 << 20)]),
            CaptureBundle(id: "iPhone/IMG_1.MOV", kind: .iphone, members: [
                .init(relativePath: "iPhone/IMG_1.MOV", role: .primary, bytes: big),
                .init(relativePath: "iPhone/IMG_1.AAE", role: .sidecar, bytes: 900)])
        ]
        let plan = try IngestPlanner.plan(folder: trip, trip: TripName(month: "MAY-26", route: "BOM-KUL-ADL"), bundles: bundles,
                                          starred: ["X4/VID_2.insv"], batchId: "bat_order")
        let order = plan.jobs.map { URL(fileURLWithPath: $0.sourcePath).lastPathComponent }
        XCTAssertEqual(order, ["LRV_2.lrv", "VID_2.insv", "LRV_1.lrv", "IMG_1.AAE", "VID_1.insv", "IMG_1.MOV"])
        XCTAssertEqual(plan.jobs.first?.destinationPath, "MAY-26/BOM-KUL-ADL/X4/LRV_2.lrv")
        XCTAssertTrue(plan.jobs.allSatisfy { $0.batchId == "bat_order" && $0.chunkSize == 64 << 20 })
        XCTAssertEqual(plan.jobs[1].bundleId, "X4/VID_2.insv")
        XCTAssertEqual(plan.jobs[1].chunkCount, 64)
    }

    func testHashingAheadWithProgress() async throws {
        let url = try file("X4/VID_1.insv", bytes: 300_000)
        var plan = try plan()
        let seen = IngestCounter()
        try await IngestPlanner.hash(&plan) { done, total in seen.add(done == total ? 1 : 0) }
        XCTAssertEqual(plan.jobs[0].sha256, try sha(url))
        XCTAssertGreaterThan(seen.value, 0)
    }

    // MARK: - End to end

    func testSendFilesReceiptAndSafeToClear() async throws {
        let insv = try file("X4/VID_1.insv", bytes: 200_000, seed: 1)
        let lrv = try file("X4/LRV_1.lrv", bytes: 70_000, seed: 2)
        let mov = try file("iPhone/IMG_1.MOV", bytes: Self.chunk * 2, seed: 3)  // exactly two chunks
        try file("iPhone/IMG_1.AAE", bytes: 0)                                   // empty files go too
        let bundles = [
            CaptureBundle(id: "X4/VID_1.insv", kind: .insta360, members: [.init(relativePath: "X4/VID_1.insv", role: .primary, bytes: 200_000),
                                                                           .init(relativePath: "X4/LRV_1.lrv", role: .preview, bytes: 70_000)]),
            CaptureBundle(id: "iPhone/IMG_1.MOV", kind: .iphone, members: [.init(relativePath: "iPhone/IMG_1.MOV", role: .primary, bytes: Int64(Self.chunk * 2)),
                                                                            .init(relativePath: "iPhone/IMG_1.AAE", role: .sidecar, bytes: 0)])
        ]
        let plan = try IngestPlanner.plan(folder: trip, trip: TripName(month: "MAY-26", route: "BOM-KUL-ADL"), bundles: bundles, chunkSize: Self.chunk)
        let sourceBefore = try tree(trip)
        let events = IngestEventLog()
        let book = ClearanceBook(folder: scratch.appendingPathComponent("app/receipts"))
        XCTAssertEqual(book.status(for: bundles[0], batchId: plan.batchId, sourceRoot: plan.sourceRoot, jobs: []), .notSent)

        let sender = queue(LocalUploadEndpoint(receiver: receiver(events: events)), book: book)
        try await sender.add(plan)
        await sender.waitUntilIdle()
        let snapshot = await sender.snapshot

        XCTAssertEqual(snapshot.words, "4 of 4 arrived")
        XCTAssertEqual(snapshot.activity, .done)
        XCTAssertEqual(snapshot.batches.first?.words, "4 of 4 arrived · receipt in")
        XCTAssertTrue(snapshot.jobs.allSatisfy { $0.state == .arrived })
        let base = master.appendingPathComponent("MAY-26/BOM-KUL-ADL")
        XCTAssertEqual(try sha(base.appendingPathComponent("X4/VID_1.insv")), try sha(insv))
        XCTAssertEqual(try sha(base.appendingPathComponent("X4/LRV_1.lrv")), try sha(lrv))
        XCTAssertEqual(try sha(base.appendingPathComponent("iPhone/IMG_1.MOV")), try sha(mov))
        XCTAssertEqual(try Data(contentsOf: base.appendingPathComponent("iPhone/IMG_1.AAE")).count, 0)

        // The receipt, as JSON and in plain words, beside the trip.
        let arrivals = base.appendingPathComponent(".findgood-arrivals/\(plan.batchId)")
        let receipt = try IngestWire.decoder.decode(ArrivalReceipt.self, from: Data(contentsOf: arrivals.appendingPathComponent("arrival.json")))
        XCTAssertEqual(receipt.schema, "findgood.arrival.v1")
        XCTAssertEqual(receipt.batchId, plan.batchId)
        XCTAssertEqual(receipt.libraryId, "lib_test")
        XCTAssertEqual(receipt.locationId, "loc_raid")
        XCTAssertEqual(receipt.fromDevice, "dev_test")
        XCTAssertEqual(receipt.files.map(\.sentPath), ["X4/LRV_1.lrv", "X4/VID_1.insv", "iPhone/IMG_1.AAE", "iPhone/IMG_1.MOV"])
        XCTAssertEqual(receipt.files.first { $0.sentPath == "X4/VID_1.insv" }?.sha256, try sha(insv))
        XCTAssertEqual(receipt.files.first { $0.sentPath == "X4/VID_1.insv" }?.filedPath, "MAY-26/BOM-KUL-ADL/X4/VID_1.insv")
        XCTAssertEqual(receipt.files.first { $0.sentPath == "iPhone/IMG_1.MOV" }?.bytes, Int64(Self.chunk * 2))
        let words = try String(contentsOf: arrivals.appendingPathComponent("ARRIVAL.txt"), encoding: .utf8)
        XCTAssertTrue(words.contains("4 files"))
        XCTAssertTrue(words.contains("X4/VID_1.insv"))
        XCTAssertTrue(words.contains("filed at MAY-26/BOM-KUL-ADL/X4/VID_1.insv"))
        XCTAssertTrue(words.contains(try sha(mov)))

        // Safe to clear, from the book the queue filled.
        XCTAssertEqual(book.status(for: bundles[0], batchId: plan.batchId, sourceRoot: plan.sourceRoot, jobs: snapshot.jobs), .safeToClear)
        XCTAssertEqual(book.status(for: bundles[1], batchId: plan.batchId, sourceRoot: plan.sourceRoot, jobs: snapshot.jobs), .safeToClear)
        // Kept across launches: the receipt the base wrote, signed (`ArrivalReceipt.signed`).
        let kept = ClearanceBook(folder: book.folder).receipts
        XCTAssertTrue(kept.allSatisfy { $0.signature != nil })
        XCTAssertEqual(kept.map { var unsigned = $0; unsigned.signature = nil; return unsigned }, [receipt])
        XCTAssertEqual(book.filesToReveal(for: bundles[0], batchId: plan.batchId, sourceRoot: plan.sourceRoot, jobs: snapshot.jobs).count, 2)

        // The base is told which videos to index.
        XCTAssertEqual(events.all.count, 1)
        XCTAssertEqual(events.all.first?.videos.sorted(), ["MAY-26/BOM-KUL-ADL/X4/VID_1.insv", "MAY-26/BOM-KUL-ADL/iPhone/IMG_1.MOV"])

        // Nothing touched on the trip drive; nothing left half-done in staging.
        XCTAssertEqual(try tree(trip), sourceBefore)
        XCTAssertFalse(try tree(master).keys.contains { $0.hasSuffix(".part") })
    }

    func testResumeAfterCrashSendsOnlyMissingChunks() async throws {
        let url = try file("X4/VID_1.insv", bytes: Self.chunk * 20 - 123)
        let plan = try plan()
        let first = FaultyUploadEndpoint(LocalUploadEndpoint(receiver: receiver()))
        first.stallAfter = 7
        let sender = queue(first)
        try await sender.add(plan)
        try await eventually(10, "7 chunks") { first.puts.count >= 7 }
        try await Task.sleep(for: .milliseconds(50))
        await sender.shutdown()   // the app goes away mid-file
        let sentBefore = Set(first.puts)
        XCTAssertEqual(sentBefore.count, 7)

        // A new app and a restarted base, from what each saved.
        let second = FaultyUploadEndpoint(LocalUploadEndpoint(receiver: receiver()))
        let relaunched = queue(second)
        let saved = await relaunched.snapshot.jobs[0]
        XCTAssertEqual(Set(saved.chunksDone), sentBefore)
        XCTAssertEqual(saved.sha256, try sha(url))   // worked out once, kept
        await relaunched.start()
        await relaunched.waitUntilIdle()

        XCTAssertTrue(Set(second.puts).isDisjoint(with: sentBefore), "chunks the base had were sent again")
        XCTAssertEqual(Set(second.puts).union(sentBefore), Set(0..<20))
        XCTAssertEqual(second.puts.count, 13)
        XCTAssertEqual(try sha(master.appendingPathComponent("MAY-26/BOM-KUL-ADL/X4/VID_1.insv")), try sha(url))
        let snapshot = await relaunched.snapshot
        XCTAssertEqual(snapshot.jobs[0].state, .arrived)
        XCTAssertTrue(snapshot.batches[0].hasReceipt)
    }

    func testDamagedChunkIsRejectedAndSentAgain() async throws {
        let url = try file("X4/VID_1.insv", bytes: Self.chunk * 6)
        let endpoint = FaultyUploadEndpoint(LocalUploadEndpoint(receiver: receiver()))
        endpoint.damageOnce = [3]
        let sender = queue(endpoint)
        try await sender.add(try plan())
        await sender.waitUntilIdle()
        XCTAssertEqual(endpoint.rejected, [3])
        XCTAssertEqual(endpoint.attempts.filter { $0 == 3 }.count, 2)
        XCTAssertEqual(try sha(master.appendingPathComponent("MAY-26/BOM-KUL-ADL/X4/VID_1.insv")), try sha(url))
    }

    func testReceiverRejectsADamagedChunk() async throws {
        let base = receiver()
        let data = Data(repeating: 9, count: Self.chunk + 10)
        _ = try await base.create(request("xfr_a", dest: "MAY-26/BOM-KUL-ADL/X4/a.insv", data: data))
        let piece = data.prefix(Self.chunk)
        var damaged = Data(piece); damaged[100] ^= 0xff
        do {
            _ = try await base.putChunk(uploadId: "xfr_a", index: 0, data: damaged, sha256: IngestHash.sha256(piece))
            XCTFail("a damaged chunk was taken")
        } catch let error as UploadError {
            guard case .chunkRejected = error else { return XCTFail("\(error)") }
            XCTAssertEqual(error.httpStatus, 422)
        }
        let status = try await base.status(uploadId: "xfr_a")
        XCTAssertEqual(status.missingChunks, [0, 1])
    }

    func testCopyThatDoesNotReadBackRightIsSentAgain() async throws {
        let base = receiver()
        let data = Data((0..<(Self.chunk * 3)).map { UInt8(truncatingIfNeeded: $0 &* 7) })
        _ = try await base.create(request("xfr_a", dest: "MAY-26/BOM-KUL-ADL/X4/a.insv", data: data))
        try await putAll(base, "xfr_a", data)
        // The disk spoils piece 1 after it was taken.
        let part = master.appendingPathComponent(".incoming/bat_one/xfr_a.part")
        let handle = try FileHandle(forWritingTo: part)
        try handle.seek(toOffset: UInt64(Self.chunk + 5)); try handle.write(contentsOf: Data([0, 1, 2])); try handle.close()

        let status = try await base.finish(uploadId: "xfr_a", .init(sha256: IngestHash.sha256(data)))
        XCTAssertEqual(status.state, .receiving)
        XCTAssertEqual(status.missingChunks, [1])
        XCTAssertNotNil(status.problem)
        XCTAssertFalse(FileManager.default.fileExists(atPath: master.appendingPathComponent("MAY-26/BOM-KUL-ADL/X4/a.insv").path))
        let piece = data.subdata(in: Self.chunk..<(Self.chunk * 2))
        _ = try await base.putChunk(uploadId: "xfr_a", index: 1, data: piece, sha256: IngestHash.sha256(piece))
        let filed = try await base.finish(uploadId: "xfr_a", .init(sha256: IngestHash.sha256(data)))
        XCTAssertEqual(filed.state, .filed)
        XCTAssertEqual(try Data(contentsOf: master.appendingPathComponent("MAY-26/BOM-KUL-ADL/X4/a.insv")), data)
    }

    func testFinalMismatchIsNotFiledAndStagingStays() async throws {
        let base = receiver()
        let data = Data(repeating: 4, count: 1000)
        let dest = "MAY-26/BOM-KUL-ADL/X4/a.insv"
        _ = try await base.create(request("xfr_a", dest: dest, data: data))
        try await putAll(base, "xfr_a", data)
        let status = try await base.finish(uploadId: "xfr_a", .init(sha256: String(repeating: "0", count: 64)))
        XCTAssertEqual(status.state, .mismatch)
        XCTAssertTrue(status.problem?.contains("wasn't filed") == true, status.problem ?? "")
        XCTAssertFalse(FileManager.default.fileExists(atPath: master.appendingPathComponent(dest).path))
        XCTAssertEqual(try Data(contentsOf: master.appendingPathComponent(".incoming/bat_one/xfr_a.part")), data)
        XCTAssertFalse(FileManager.default.fileExists(atPath: master.appendingPathComponent("MAY-26/BOM-KUL-ADL/.findgood-arrivals").path))
        // Started over: the old copy is put aside, not deleted.
        var again = request("xfr_a", dest: dest, data: data); again.restart = true
        let fresh = try await base.create(again)
        XCTAssertEqual(fresh.missingChunks, [0])
        XCTAssertEqual(try Data(contentsOf: master.appendingPathComponent(".incoming/bat_one/xfr_a.set-aside-1.part")), data)
    }

    func testMismatchThroughTheQueueIsAFailureNotSafeToClear() async throws {
        let url = try file("X4/VID_1.insv", bytes: 5000)
        let endpoint = FaultyUploadEndpoint(LocalUploadEndpoint(receiver: receiver()))
        endpoint.lieOnFinish = true
        let book = ClearanceBook(folder: scratch.appendingPathComponent("app/receipts"))
        let sender = queue(endpoint, book: book)
        let plan = try plan()
        try await sender.add(plan)
        await sender.waitUntilIdle()
        let snapshot = await sender.snapshot
        XCTAssertEqual(snapshot.jobs[0].state, .failed)
        XCTAssertNotNil(snapshot.jobs[0].problem)
        XCTAssertEqual(snapshot.words, "0 of 1 arrived · 1 needs a look")
        guard case .mismatch = book.status(for: plan.bundles[0], batchId: plan.batchId, sourceRoot: plan.sourceRoot, jobs: snapshot.jobs) else {
            return XCTFail("should be a mismatch")
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: master.appendingPathComponent("MAY-26/BOM-KUL-ADL/X4/VID_1.insv").path))

        // Try again: worked out afresh, started over on the base, filed.
        endpoint.lieOnFinish = false
        await sender.retry(jobId: snapshot.jobs[0].id)
        await sender.waitUntilIdle()
        let after = await sender.snapshot
        XCTAssertEqual(after.jobs[0].state, .arrived)
        XCTAssertEqual(try sha(master.appendingPathComponent("MAY-26/BOM-KUL-ADL/X4/VID_1.insv")), try sha(url))
        XCTAssertEqual(book.status(for: plan.bundles[0], batchId: plan.batchId, sourceRoot: plan.sourceRoot, jobs: after.jobs), .safeToClear)
        XCTAssertTrue(FileManager.default.fileExists(atPath: master.appendingPathComponent(".incoming/\(plan.batchId)/\(plan.jobs[0].id).set-aside-1.part").path))
    }

    func testTakenNameGetsTwoAndNothingIsOverwritten() async throws {
        let url = try file("X4/VID_1.insv", bytes: 3000, seed: 1)
        let existing = master.appendingPathComponent("MAY-26/BOM-KUL-ADL/X4/VID_1.insv")
        try FileManager.default.createDirectory(at: existing.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("already here".utf8).write(to: existing)
        try Data("also here".utf8).write(to: existing.deletingLastPathComponent().appendingPathComponent("VID_1 2.insv"))
        let masterBefore = try tree(master)

        let sender = queue(LocalUploadEndpoint(receiver: receiver()))
        let plan = try plan()
        try await sender.add(plan)
        await sender.waitUntilIdle()

        let after = try tree(master)
        for (path, hash) in masterBefore { XCTAssertEqual(after[path], hash, "\(path) changed or went") }
        XCTAssertEqual(after["MAY-26/BOM-KUL-ADL/X4/VID_1 3.insv"], try sha(url))
        let receipt = await sender.snapshot.batches.first?.hasReceipt
        XCTAssertEqual(receipt, true)
        let saved = try IngestWire.decoder.decode(ArrivalReceipt.self, from: Data(contentsOf: master.appendingPathComponent(
            "MAY-26/BOM-KUL-ADL/.findgood-arrivals/\(plan.batchId)/arrival.json")))
        XCTAssertEqual(saved.files.first?.filedPath, "MAY-26/BOM-KUL-ADL/X4/VID_1 3.insv")
        XCTAssertEqual(IngestReceiver.numbered("a/IMG_1.MOV", 2), "a/IMG_1 2.MOV")
        XCTAssertEqual(IngestReceiver.numbered("README", 2), "README 2")
    }

    func testReceiverRefusesPathsOutsideTheMaster() async throws {
        let base = receiver()
        let data = Data(repeating: 1, count: 10)
        for bad in ["../escape.mov", "/etc/x.mov", ".incoming/x.mov", "MAY-26/.findgood/x", "MAY-26//x.mov", ""] {
            do {
                _ = try await base.create(request("xfr_bad", dest: bad, data: data))
                XCTFail("\(bad) was taken")
            } catch let error as UploadError {
                guard case .refused = error else { return XCTFail("\(error)") }
            }
        }
        var badId = request("../x", dest: "MAY-26/a.mov", data: data); badId.uploadId = "../x"
        do { _ = try await base.create(badId); XCTFail("a bad id was taken") } catch {}
        XCTAssertEqual(try tree(master), [:])
    }

    // MARK: - Safe to clear

    func testSafeToClearOnlyAfterTheReceipt() async throws {
        let base = receiver()
        let a = try file("X4/VID_1.insv", bytes: 4000, seed: 1)
        let b = try file("X4/LRV_1.lrv", bytes: 2000, seed: 2)
        let bundle = CaptureBundle(id: "X4/VID_1.insv", kind: .insta360, members: [
            .init(relativePath: "X4/VID_1.insv", role: .primary, bytes: 4000), .init(relativePath: "X4/LRV_1.lrv", role: .preview, bytes: 2000)])
        let book = ClearanceBook(folder: scratch.appendingPathComponent("app/receipts"))
        func job(_ id: String, _ url: URL, _ rel: String, state: TransferJob.State) throws -> TransferJob {
            TransferJob(id: id, batchId: "bat_one", bundleId: bundle.id, sourcePath: url.path, destinationPath: "MAY-26/BOM-KUL-ADL/" + rel,
                        bytes: Int64(try Data(contentsOf: url).count), sha256: try sha(url), chunkSize: Self.chunk, state: state,
                        sourceModified: ClearanceBook.onDisk(url.path)?.modified)
        }
        func status(_ jobs: [TransferJob], from root: URL? = nil) -> ClearanceStatus {
            book.status(for: bundle, batchId: "bat_one", sourceRoot: (root ?? trip).path, jobs: jobs)
        }
        var jobs = [try job("xfr_a", a, "X4/VID_1.insv", state: .arrived), try job("xfr_b", b, "X4/LRV_1.lrv", state: .waiting)]

        // One of two filed: no receipt yet, so not safe.
        var req = request("xfr_a", dest: jobs[0].destinationPath, data: try Data(contentsOf: a), batchFiles: 2); req.sentPath = "X4/VID_1.insv"
        _ = try await base.create(req)
        try await putAll(base, "xfr_a", try Data(contentsOf: a))
        let one = try await base.finish(uploadId: "xfr_a", .init(sha256: try sha(a)))
        XCTAssertEqual(one.state, .filed)
        XCTAssertNil(one.receipt)
        XCTAssertNotEqual(status(jobs), .safeToClear)
        guard case .sending = status(jobs) else { return XCTFail("should still be sending") }

        var req2 = request("xfr_b", dest: jobs[1].destinationPath, data: try Data(contentsOf: b), batchFiles: 2); req2.sentPath = "X4/LRV_1.lrv"
        _ = try await base.create(req2)
        try await putAll(base, "xfr_b", try Data(contentsOf: b))
        let two = try await base.finish(uploadId: "xfr_b", .init(sha256: try sha(b)))
        let key = VaultTrust.key(token: "fgt_test")
        let receipt = try XCTUnwrap(two.receipt).signed(key: key)
        jobs[1].state = .arrived
        XCTAssertNotEqual(status(jobs), .safeToClear)   // the app hasn't got the receipt
        try book.add(receipt, key: key)
        XCTAssertEqual(status(jobs), .safeToClear)
        XCTAssertEqual(status(jobs).words, "Safe to clear")
        // Another batch's jobs for the same names never speak for these.
        XCTAssertEqual(book.status(for: bundle, batchId: "bat_other", sourceRoot: trip.path, jobs: jobs), .notSent)
        // A hash with no date to check the file against proves nothing about the file now on the drive.
        var undated = jobs
        undated[0].sourceModified = nil
        XCTAssertEqual(status(undated), .arrived(receipt))

        // A receipt whose SHA-256 differs from the trip drive's is a mismatch, never safe.
        var wrong = receipt
        wrong.files[0].sha256 = String(repeating: "a", count: 64)
        try book.add(wrong.signed(key: key), key: key)
        guard case .mismatch = status(jobs) else { return XCTFail("should be a mismatch") }
        try book.add(receipt, key: key)

        // The trip drive's files not here: arrived, but nothing to call safe to clear.
        var gone = jobs
        gone[0].sourcePath = scratch.appendingPathComponent("unplugged/X4/VID_1.insv").path
        gone[1].sourcePath = scratch.appendingPathComponent("unplugged/X4/LRV_1.lrv").path
        XCTAssertEqual(status(gone, from: scratch.appendingPathComponent("unplugged")), .arrived(receipt))
        // The book never deleted anything.
        XCTAssertTrue(FileManager.default.fileExists(atPath: a.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: b.path))
    }

    // MARK: - Pause, speed, connection

    func testPauseIsInstantAndResumeKeepsProgress() async throws {
        let url = try file("X4/VID_1.insv", bytes: Self.chunk * 16)
        let endpoint = FaultyUploadEndpoint(LocalUploadEndpoint(receiver: receiver()))
        let sender = queue(endpoint, options: UploadQueue.Options(chunksInFlight: 2, maxBytesPerSecond: Int64(Self.chunk * 8),
                                                                  retryDelay: 0.01, retryDelayCap: 0.05))
        try await sender.add(try plan())
        try await eventually(10, "3 chunks") { endpoint.puts.count >= 3 }
        let speed = await sender.snapshot.bytesPerSecond
        XCTAssertNotNil(speed)
        await sender.pause()
        let paused = await sender.snapshot
        XCTAssertEqual(paused.words, "Paused")
        XCTAssertTrue(paused.paused)
        XCTAssertEqual(paused.jobs[0].state, .paused)
        let atPause = endpoint.puts.count
        try await Task.sleep(for: .milliseconds(600))
        XCTAssertLessThanOrEqual(endpoint.puts.count, atPause + 1, "kept sending while paused")
        let held = endpoint.puts.count

        // Paused survives a relaunch.
        let relaunched = queue(endpoint, options: UploadQueue.Options(chunksInFlight: 2, retryDelay: 0.01, retryDelayCap: 0.05))
        await relaunched.start()
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(endpoint.puts.count, held)
        let seen1 = await relaunched.snapshot.words
        XCTAssertEqual(seen1, "Paused")

        await relaunched.resume()
        await relaunched.waitUntilIdle()
        let seen2 = await relaunched.snapshot.jobs[0].state
        XCTAssertEqual(seen2, .arrived)
        XCTAssertEqual(endpoint.puts.count, 16, "a chunk was sent twice")
        XCTAssertEqual(Set(endpoint.puts).count, 16)
        XCTAssertEqual(try sha(master.appendingPathComponent("MAY-26/BOM-KUL-ADL/X4/VID_1.insv")), try sha(url))
    }

    func testSpeedLimitIsRoughlyKept() async throws {
        try file("X4/VID_1.insv", bytes: Self.chunk * 16)   // 1 MB
        let sender = queue(LocalUploadEndpoint(receiver: receiver()),
                           options: UploadQueue.Options(chunksInFlight: 2, maxBytesPerSecond: 512 << 10, retryDelay: 0.01, retryDelayCap: 0.05))
        try await sender.add(try plan())
        let start = Date()
        await sender.waitUntilIdle()
        let elapsed = Date().timeIntervalSince(start)
        XCTAssertGreaterThan(elapsed, 1.6, "1 MB at 512 KB/s took \(elapsed) s")
        XCTAssertLessThan(elapsed, 8)
        let seen3 = await sender.snapshot.jobs[0].state
        XCTAssertEqual(seen3, .arrived)
    }

    func testExpensiveConnectionWaitsForABetterOne() async throws {
        try file("X4/VID_1.insv", bytes: 2000)
        let endpoint = FaultyUploadEndpoint(LocalUploadEndpoint(receiver: receiver()))
        let sender = queue(endpoint)
        await sender.setConnection(.expensive)
        try await sender.add(try plan())
        await sender.waitUntilIdle()
        let seen4 = await sender.snapshot.words
        XCTAssertEqual(seen4, "Waiting for a better connection")
        XCTAssertEqual(endpoint.creates, 0)
        await sender.setConnection(.offline)
        let seen5 = await sender.snapshot.words
        XCTAssertEqual(seen5, "Waiting for a connection")
        await sender.setConnection(.good)
        await sender.waitUntilIdle()
        let seen6 = await sender.snapshot.words
        XCTAssertEqual(seen6, "1 of 1 arrived")

        XCTAssertEqual(UploadConnectionWatcher.connection(satisfied: true, expensive: true, constrained: false), .expensive)
        XCTAssertEqual(UploadConnectionWatcher.connection(satisfied: true, expensive: false, constrained: true), .expensive)
        XCTAssertEqual(UploadConnectionWatcher.connection(satisfied: true, expensive: false, constrained: false), .good)
        XCTAssertEqual(UploadConnectionWatcher.connection(satisfied: false, expensive: false, constrained: false), .offline)
    }

    func testDroppedConnectionIsRetried() async throws {
        let url = try file("X4/VID_1.insv", bytes: Self.chunk * 4)
        let endpoint = FaultyUploadEndpoint(LocalUploadEndpoint(receiver: receiver()))
        endpoint.failNextCalls = 5
        let sender = queue(endpoint)
        try await sender.add(try plan())
        await sender.waitUntilIdle()
        let seen7 = await sender.snapshot.jobs[0].state
        XCTAssertEqual(seen7, .arrived)
        XCTAssertEqual(try sha(master.appendingPathComponent("MAY-26/BOM-KUL-ADL/X4/VID_1.insv")), try sha(url))
    }

    func testLeftOutFileLetsTheReceiptCome() async throws {
        try file("X4/VID_1.insv", bytes: 3000, seed: 1)
        try file("X4/VID_2.insv", bytes: 3000, seed: 2)
        let endpoint = FaultyUploadEndpoint(LocalUploadEndpoint(receiver: receiver()))
        let sender = queue(endpoint)
        await sender.pause()
        let plan = try plan()
        try await sender.add(plan)
        await sender.leaveOut(jobId: plan.jobs[1].id)
        await sender.resume()
        await sender.waitUntilIdle()
        let snapshot = await sender.snapshot
        XCTAssertEqual(snapshot.jobs.count, 1)
        XCTAssertTrue(snapshot.batches[0].hasReceipt)
        XCTAssertTrue(FileManager.default.fileExists(atPath: trip.appendingPathComponent("X4/VID_2.insv").path))
    }
}

// MARK: - Test doubles

final class IngestEventLog: @unchecked Sendable {
    private let lock = NSLock()
    private var events: [IngestReceiver.Filed] = []
    func append(_ event: IngestReceiver.Filed) { lock.withLock { events.append(event) } }
    var all: [IngestReceiver.Filed] { lock.withLock { events } }
}

final class IngestCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var n = 0
    func add(_ k: Int) { lock.withLock { n += k } }
    var value: Int { lock.withLock { n } }
}

/// Passes calls on to a real endpoint, with trouble added: damaged chunks, a stall partway (the app going away),
/// dropped connections, a sender whose SHA-256 is wrong.
final class FaultyUploadEndpoint: UploadEndpoint, @unchecked Sendable {
    let inner: any UploadEndpoint
    private let lock = NSLock()
    private var _puts: [Int] = [], _attempts: [Int] = [], _rejected: [Int] = [], _creates = 0
    private var damaged: Set<Int> = []
    var damageOnce: Set<Int> = []
    var stallAfter: Int?
    var failNextCalls = 0
    var lieOnFinish = false

    init(_ inner: any UploadEndpoint) { self.inner = inner }

    /// The receipts are the inner endpoint's, signed with its key.
    var receiptKey: Data? { inner.receiptKey }

    var puts: [Int] { lock.withLock { _puts } }
    var attempts: [Int] { lock.withLock { _attempts } }
    var rejected: [Int] { lock.withLock { _rejected } }
    var creates: Int { lock.withLock { _creates } }

    private func maybeDrop() throws {
        try lock.withLock {
            if failNextCalls > 0 { failNextCalls -= 1; throw UploadError.transient("Can't reach the home base.") }
        }
    }

    func create(_ request: UploadCreateRequest) async throws -> UploadStatus {
        try maybeDrop()
        lock.withLock { _creates += 1 }
        return try await inner.create(request)
    }

    func putChunk(uploadId: String, index: Int, data: Data, sha256: String) async throws -> UploadStatus {
        try maybeDrop()
        let (stall, damage): (Bool, Bool) = lock.withLock {
            _attempts.append(index)
            let stall = stallAfter.map { _attempts.count > $0 } ?? false
            let damage = damageOnce.contains(index) && !damaged.contains(index)
            if damage { damaged.insert(index) }
            return (stall, damage)
        }
        if stall { try await Task.sleep(for: .seconds(3600)) }
        var data = data
        if damage, !data.isEmpty { data[data.startIndex] ^= 0xff }
        do {
            let status = try await inner.putChunk(uploadId: uploadId, index: index, data: data, sha256: sha256)
            lock.withLock { _puts.append(index) }
            return status
        } catch UploadError.chunkRejected(let why) {
            lock.withLock { _rejected.append(index) }
            throw UploadError.chunkRejected(why)
        }
    }

    func finish(uploadId: String, _ request: UploadFinishRequest) async throws -> UploadStatus {
        try maybeDrop()
        var request = request
        if lieOnFinish { request.sha256 = String(repeating: "f", count: 64) }
        return try await inner.finish(uploadId: uploadId, request)
    }

    func status(uploadId: String) async throws -> UploadStatus {
        try maybeDrop()
        return try await inner.status(uploadId: uploadId)
    }
}
