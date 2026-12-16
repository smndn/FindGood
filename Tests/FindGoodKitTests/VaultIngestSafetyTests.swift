import XCTest
import Foundation
@testable import FindGoodKit

/// Trip uploads made safe (review round 1: C1, C5, H3, H4, H6, M5). Temporary folders stand in for the trip SSD, the
/// RAID master and a folder outside it; the base runs on 127.0.0.1 on an ephemeral port and is stopped after each test.
/// Never the real drives.
final class VaultIngestSafetyTests: XCTestCase {
    private var scratch: URL!
    private var master: URL!
    private var outside: URL!
    private var tripSSD: URL!
    private var tokens: VaultTokens!
    private var server: VaultServer?
    private let session = URLSession(configuration: .ephemeral)

    static let chunk = 1 << 20
    static let fast = UploadQueue.Options(chunksInFlight: 2, retryDelay: 0.01, retryDelayCap: 0.05, chunkRetries: 4)
    static let trip = TripName(month: "MAY-26", route: "BOM-KUL-ADL")

    override func setUp() async throws {
        scratch = FileManager.default.temporaryDirectory.appendingPathComponent("vault-ingest-safety-\(UUID().uuidString)", isDirectory: true)
        master = scratch.appendingPathComponent("RAID/RawFootage", isDirectory: true)
        outside = scratch.appendingPathComponent("Elsewhere", isDirectory: true)
        tripSSD = scratch.appendingPathComponent("TripSSD", isDirectory: true)
        for folder in [master!, outside!, tripSSD!] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        tokens = VaultTokens(url: scratch.appendingPathComponent("tokens.json"))
    }

    override func tearDown() async throws {
        server?.stop()
        server = nil
        if let scratch { try? FileManager.default.removeItem(at: scratch) }
    }

    // MARK: - Helpers

    @discardableResult
    private func write(_ url: URL, count: Int, seed: UInt8) throws -> Data {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        var data = Data(count: count)
        data.withUnsafeMutableBytes { raw in
            var x = UInt32(seed) &* 2654435761 | 1
            for i in 0..<count { x ^= x << 13; x ^= x >> 17; x ^= x << 5; raw[i] = UInt8(truncatingIfNeeded: x) }
        }
        try data.write(to: url)
        return data
    }

    private func receiver() -> IngestReceiver {
        IngestReceiver(masterRoot: master, libraryId: "lib_test", locationId: "loc_raid")
    }

    private func request(_ id: String, batch: String = "bat_one", trip: String = "MAY-26/BOM-KUL-ADL", dest: String, data: Data,
                         chunkSize: Int = chunk, restart: Bool = false) -> UploadCreateRequest {
        UploadCreateRequest(uploadId: id, batchId: batch, tripFolder: trip, batchFiles: 1, fromDevice: "dev_test",
                            sentPath: (dest as NSString).lastPathComponent, destinationPath: dest, bytes: Int64(data.count),
                            chunkSize: chunkSize, sha256: IngestHash.sha256(data), restart: restart)
    }

    private func putAll(_ endpoint: any UploadEndpoint, _ id: String, _ data: Data, chunkSize: Int = chunk) async throws {
        var index = 0, offset = 0
        repeat {
            let piece = data.subdata(in: offset..<min(data.count, offset + chunkSize))
            _ = try await endpoint.putChunk(uploadId: id, index: index, data: piece, sha256: IngestHash.sha256(piece))
            index += 1; offset += chunkSize
        } while offset < data.count
    }

    /// A base with just the trip upload part, over HTTP.
    private func serve(_ receiver: IngestReceiver) async throws -> URL {
        let configuration = VaultServer.Configuration(libraries: [], name: "Test base", version: "test", port: 0, listen: .local,
                                                      stateFolder: scratch.appendingPathComponent("HomeBase", isDirectory: true),
                                                      tokens: tokens, uploads: receiver)
        let server = VaultServer(configuration: configuration)
        let port = try await server.start()
        self.server = server
        return URL(string: "http://127.0.0.1:\(port)")!
    }

    /// Every file and folder under `root` (hidden ones too), relative.
    private func everything(under root: URL) -> [String] {
        let base = root.resolvingSymlinksInPath().path
        guard let walker = FileManager.default.enumerator(atPath: base) else { return [] }
        return walker.compactMap { $0 as? String }.sorted()
    }

    private func queue(_ endpoint: any UploadEndpoint, book: ClearanceBook) -> UploadQueue {
        UploadQueue(stateURL: scratch.appendingPathComponent("app/queue.json"), endpoint: endpoint, deviceId: "dev_test",
                    options: Self.fast, clearance: book)
    }

    // MARK: - C1: Safe to clear is never borrowed from another card

    func testSafeToClearIsNeverBorrowedFromAnotherCardsBatch() async throws {
        // Two cards that reuse a name, different footage.
        let card1 = tripSSD.appendingPathComponent("Card1", isDirectory: true)
        let card2 = tripSSD.appendingPathComponent("Card2", isDirectory: true)
        try write(card1.appendingPathComponent("DCIM/IMG_0001.MOV"), count: 200_000, seed: 1)
        try write(card2.appendingPathComponent("DCIM/IMG_0001.MOV"), count: 200_000, seed: 2)
        let book = ClearanceBook(folder: scratch.appendingPathComponent("app/receipts"))
        let sender = queue(LocalUploadEndpoint(receiver: receiver()), book: book)

        // Card 1 goes home and gets its receipt.
        let plan1 = try IngestPlanner.plan(folder: card1, trip: Self.trip, chunkSize: Self.chunk)
        try await sender.add(plan1)
        await sender.waitUntilIdle()
        // Card 2 is dropped while card 1 is still plugged in, and nothing of it has gone yet.
        await sender.pause()
        let plan2 = try IngestPlanner.plan(folder: card2, trip: Self.trip, chunkSize: Self.chunk)
        try await sender.add(plan2)
        let snapshot = await sender.snapshot
        await sender.shutdown()
        XCTAssertEqual(plan1.bundles.map(\.id), plan2.bundles.map(\.id), "same names on both cards")

        XCTAssertEqual(book.status(for: plan1.bundles[0], batchId: plan1.batchId, sourceRoot: plan1.sourceRoot, jobs: snapshot.jobs), .safeToClear)
        let card2Status = book.status(for: plan2.bundles[0], batchId: plan2.batchId, sourceRoot: plan2.sourceRoot, jobs: snapshot.jobs)
        XCTAssertNotEqual(card2Status, .safeToClear, "card 2 hasn't sent a byte")
        guard case .sending(let fraction) = card2Status else { return XCTFail("card 2 should be waiting to send, not \(card2Status)") }
        XCTAssertEqual(fraction, 0)
        XCTAssertEqual(book.filesToReveal(for: plan2.bundles[0], batchId: plan2.batchId, sourceRoot: plan2.sourceRoot, jobs: snapshot.jobs).map(\.path),
                       plan2.jobs.map(\.sourcePath))
    }

    func testSafeToClearNeedsTheTripFileUnchangedSinceItWasSent() async throws {
        let card = tripSSD.appendingPathComponent("Card1", isDirectory: true)
        let movie = card.appendingPathComponent("DCIM/IMG_0001.MOV")
        try write(movie, count: 200_000, seed: 1)
        let book = ClearanceBook(folder: scratch.appendingPathComponent("app/receipts"))
        let sender = queue(LocalUploadEndpoint(receiver: receiver()), book: book)
        let plan = try IngestPlanner.plan(folder: card, trip: Self.trip, chunkSize: Self.chunk)
        try await sender.add(plan)
        await sender.waitUntilIdle()
        let snapshot = await sender.snapshot
        await sender.shutdown()
        func status() -> ClearanceStatus {
            book.status(for: plan.bundles[0], batchId: plan.batchId, sourceRoot: plan.sourceRoot, jobs: snapshot.jobs)
        }
        XCTAssertEqual(status(), .safeToClear)

        // Something writes over the file on the card after it arrived: same size, different bytes, a new date.
        try write(movie, count: 200_000, seed: 9)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(120)], ofItemAtPath: movie.path)
        guard case .mismatch = status() else { return XCTFail("a changed file on the card isn't Safe to clear: \(status())") }
    }

    // MARK: - C5: an upload answers only the device that began it

    func testAnUploadAnswersOnlyTheDeviceThatBeganIt() async throws {
        let base = try await serve(receiver())
        let mine = HTTPUploadEndpoint(base: base, token: try tokens.add(name: "Travel Mac", scopes: [.intake]).secret, session: session)
        let theirs = HTTPUploadEndpoint(base: base, token: try tokens.add(name: "Other Mac", scopes: [.intake]).secret, session: session)
        let admin = HTTPUploadEndpoint(base: base, token: try tokens.add(name: "Admin", scopes: [.admin]).secret, session: session)
        let data = Data(repeating: 5, count: 300_000)
        let dest = "MAY-26/BOM-KUL-ADL/X4/A.MOV"
        _ = try await mine.create(request("xfr_mine", dest: dest, data: data))

        // Another token can't read it, add to it, finish it or start it over: as far as it can tell, there's no such upload.
        for other in [theirs, admin] {
            do { _ = try await other.status(uploadId: "xfr_mine"); XCTFail("status answered another token") } catch UploadError.notFound {}
            do {
                _ = try await other.putChunk(uploadId: "xfr_mine", index: 0, data: data, sha256: IngestHash.sha256(data))
                XCTFail("a chunk from another token was taken")
            } catch UploadError.notFound {}
            do {
                _ = try await other.finish(uploadId: "xfr_mine", .init(sha256: IngestHash.sha256(data)))
                XCTFail("another token finished it")
            } catch UploadError.notFound {}
            do {
                _ = try await other.create(request("xfr_mine", dest: dest, data: Data(repeating: 6, count: 300_000), restart: true))
                XCTFail("another token started it over")
            } catch is UploadError {}
            // Nor slip a file of its own into the batch (and so into its receipt).
            do {
                _ = try await other.create(request("xfr_theirs", dest: "MAY-26/BOM-KUL-ADL/X4/B.MOV", data: data))
                XCTFail("another token added a file to the batch")
            } catch is UploadError {}
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: master.appendingPathComponent(".incoming/bat_one/xfr_mine.set-aside-1.part").path))

        // The one that began it carries on, and the receipt lists only its file.
        try await putAll(mine, "xfr_mine", data)
        let done = try await mine.finish(uploadId: "xfr_mine", .init(sha256: IngestHash.sha256(data)))
        XCTAssertEqual(done.state, .filed)
        XCTAssertEqual(done.receipt?.files.map(\.filedPath), [dest])
        XCTAssertEqual(try Data(contentsOf: master.appendingPathComponent(dest)), data)
    }

    // MARK: - H3: sizes and pieces that don't add up

    func testSizesAndPiecesThatDontAddUpAreRefused() async throws {
        // A RAID with room for the 200 GB file below (free space is VaultSpaceTests' business).
        let roomy = DiskSpace(read: { _ in DiskSpace.Volume(name: "RAID", available: 1 << 50, total: 1 << 51) })
        let base = IngestReceiver(masterRoot: master, libraryId: "lib_test", locationId: "loc_raid", space: roomy)
        func refused(_ bytes: Int64, _ chunkSize: Int, _ why: String) async {
            var request = request("xfr_size", dest: "MAY-26/BOM-KUL-ADL/X4/A.MOV", data: Data(), chunkSize: chunkSize)
            request.bytes = bytes
            do { _ = try await base.create(request); XCTFail("\(why) was taken") } catch UploadError.refused {} catch { XCTFail("\(why): \(error)") }
        }
        await refused(100_000, 1, "1-byte pieces")
        await refused(10 << 20, 64 << 10, "64 KB pieces")
        await refused(10 << 20, (256 << 20) + 1, "pieces over 256 MB")
        await refused(10 << 20, 0, "0-byte pieces")
        await refused(10 << 20, -1, "negative pieces")
        await refused(-1, Self.chunk, "a negative size")
        XCTAssertTrue(everything(under: master).isEmpty, "nothing made for a refused upload")

        // Sizes that do add up are taken, without a piece list the size of the file.
        var big = request("xfr_big", dest: "MAY-26/BOM-KUL-ADL/X4/BIG.MOV", data: Data(), chunkSize: 64 << 20)
        big.bytes = 200 << 30
        let status = try await base.create(big)
        XCTAssertEqual(status.chunkCount, 3200)
        let empty = try await base.create(request("xfr_empty", dest: "MAY-26/BOM-KUL-ADL/X4/EMPTY.SRT", data: Data()))
        XCTAssertEqual(empty.chunkCount, 1)

        // A piece past the end, or before the start, is refused.
        for index in [1, -1] {
            do {
                _ = try await base.putChunk(uploadId: "xfr_empty", index: index, data: Data(), sha256: IngestHash.sha256(Data()))
                XCTFail("piece \(index) was taken")
            } catch UploadError.refused {}
        }
    }

    func testHugeSizesAreRefusedNotACrash() async throws {
        let base = receiver()
        for (bytes, chunkSize) in [(Int64.max, 64 << 20), (Int64(1) << 50, 1 << 20), (Int64.max - 1, 256 << 20)] {
            var request = request("xfr_huge", dest: "MAY-26/BOM-KUL-ADL/X4/A.MOV", data: Data(), chunkSize: chunkSize)
            request.bytes = bytes
            do { _ = try await base.create(request); XCTFail("\(bytes) bytes was taken") } catch UploadError.refused {}
        }
    }

    // MARK: - H4: a real round trip over HTTP, an empty file included

    func testATripWithAnEmptyFileGoesHomeOverHTTP() async throws {
        let card = tripSSD.appendingPathComponent("MAY-26/BOM-KUL-ADL", isDirectory: true)
        let movie = try write(card.appendingPathComponent("DJI/DJI_0001.MP4"), count: 2_500_000, seed: 4)   // three pieces
        try write(card.appendingPathComponent("DJI/DJI_0001.SRT"), count: 0, seed: 5)                          // none
        let base = try await serve(receiver())
        let endpoint = HTTPUploadEndpoint(base: base, token: try tokens.add(name: "Travel Mac", scopes: [.intake]).secret, session: session)
        let book = ClearanceBook(folder: scratch.appendingPathComponent("app/receipts"))
        let sender = queue(endpoint, book: book)
        let plan = try IngestPlanner.plan(folder: card, trip: Self.trip, chunkSize: Self.chunk)
        XCTAssertEqual(plan.jobs.map(\.chunkCount).sorted(), [1, 3])
        try await sender.add(plan)
        await sender.waitUntilIdle()
        let snapshot = await sender.snapshot
        await sender.shutdown()

        XCTAssertEqual(snapshot.jobs.map(\.state), [.arrived, .arrived], snapshot.jobs.compactMap(\.problem).joined(separator: "; "))
        let receipt = try XCTUnwrap(book.receipt(batchId: plan.batchId))
        XCTAssertEqual(receipt.files.map(\.sentPath), ["DJI/DJI_0001.MP4", "DJI/DJI_0001.SRT"])
        XCTAssertEqual(receipt.files.last?.sha256, IngestHash.sha256(Data()))
        XCTAssertEqual(receipt.files.last?.bytes, 0)
        XCTAssertEqual(try Data(contentsOf: master.appendingPathComponent("MAY-26/BOM-KUL-ADL/DJI/DJI_0001.MP4")), movie)
        XCTAssertEqual(try Data(contentsOf: master.appendingPathComponent("MAY-26/BOM-KUL-ADL/DJI/DJI_0001.SRT")), Data())
        XCTAssertEqual(book.status(for: plan.bundles[0], batchId: plan.batchId, sourceRoot: plan.sourceRoot, jobs: snapshot.jobs), .safeToClear)

        // The base's refusals come back as plain words.
        do {
            _ = try await endpoint.create(request("xfr_bad", dest: "../outside.mov", data: movie))
            XCTFail("a path outside the master was taken")
        } catch UploadError.refused(let why) {
            XCTAssertTrue(why.contains("isn't a place in the master folder"), why)
        }
        do {
            _ = try await endpoint.status(uploadId: "xfr_nobody")
            XCTFail("an unknown upload was answered")
        } catch UploadError.notFound(let why) {
            XCTAssertEqual(why, "The base doesn't know that upload.")
        }
    }

    // MARK: - H6: nothing is made, or written, outside the master

    func testAFolderThatLeadsOutsideTheMasterIsRefusedAndNothingIsMadeThere() async throws {
        // MAY-26 on the master is a link to a folder somewhere else.
        try FileManager.default.createSymbolicLink(at: master.appendingPathComponent("MAY-26"), withDestinationURL: outside)
        let base = receiver()
        let data = Data(repeating: 3, count: 5_000)
        let endpoint = LocalUploadEndpoint(receiver: base)
        do {
            _ = try await base.create(request("xfr_link", dest: "MAY-26/BOM-KUL-ADL/X4/A.MOV", data: data))
            try await putAll(endpoint, "xfr_link", data)
            let status = try await base.finish(uploadId: "xfr_link", .init(sha256: IngestHash.sha256(data)))
            XCTAssertNotEqual(status.state, .filed)
        } catch UploadError.refused(let why) {
            XCTAssertTrue(why.contains("outside the master"), why)
        }
        XCTAssertEqual(everything(under: outside), [], "nothing made or written through the link")
    }

    func testAReceiptFolderThatLeadsOutsideTheMasterIsRefused() async throws {
        // The file's own place is fine; the trip folder (where the receipt goes) leads out through a link.
        try FileManager.default.createSymbolicLink(at: master.appendingPathComponent("JUN-26"), withDestinationURL: outside)
        let base = receiver()
        let data = Data(repeating: 4, count: 5_000)
        do {
            _ = try await base.create(request("xfr_receipt", trip: "JUN-26/TRIP", dest: "MAY-26/BOM-KUL-ADL/X4/A.MOV", data: data))
            try await putAll(LocalUploadEndpoint(receiver: base), "xfr_receipt", data)
            _ = try await base.finish(uploadId: "xfr_receipt", .init(sha256: IngestHash.sha256(data)))
            XCTFail("the upload should have been refused")
        } catch UploadError.refused(let why) {
            XCTAssertTrue(why.contains("outside the master"), why)
        }
        XCTAssertEqual(everything(under: outside), [], "no receipt written through the link")
    }

    func testStagingThatLeadsOutsideTheMasterIsRefused() async throws {
        try FileManager.default.createSymbolicLink(at: master.appendingPathComponent(".incoming"), withDestinationURL: outside)
        let base = receiver()
        let data = Data(repeating: 4, count: 5_000)
        do {
            _ = try await base.create(request("xfr_staging", dest: "MAY-26/BOM-KUL-ADL/X4/A.MOV", data: data))
            XCTFail("staging through a link was used")
        } catch UploadError.refused(let why) {
            XCTAssertTrue(why.contains("outside the master"), why)
        }
        XCTAssertEqual(everything(under: outside), [], "nothing staged through the link")
    }

    // MARK: - M5: a move cut off by a stop is proved by its bytes

    /// Files `data`, then makes the staging look as if the base stopped just after the move, before it noted it.
    private func fileThenForgetTheMove(_ data: Data, dest: String) async throws {
        let base = receiver()
        _ = try await base.create(request("xfr_move", dest: dest, data: data))
        try await putAll(LocalUploadEndpoint(receiver: base), "xfr_move", data)
        let filed = try await base.finish(uploadId: "xfr_move", .init(sha256: IngestHash.sha256(data)))
        XCTAssertEqual(filed.state, .filed)

        let staging = master.appendingPathComponent(".incoming/bat_one", isDirectory: true)
        let stateURL = staging.appendingPathComponent("xfr_move.json")
        var upload = try IngestWire.decoder.decode(IngestReceiver.UploadState.self, from: Data(contentsOf: stateURL))
        upload.state = .receiving
        upload.filedPath = nil
        upload.filingTo = dest
        try IngestWire.encoder.encode(upload).write(to: stateURL)
        let batchURL = staging.appendingPathComponent("batch.json")
        var batch = try IngestWire.decoder.decode(IngestReceiver.BatchState.self, from: Data(contentsOf: batchURL))
        batch.files = [:]
        batch.receipt = nil
        try IngestWire.encoder.encode(batch).write(to: batchURL)
        try FileManager.default.removeItem(at: master.appendingPathComponent("MAY-26/BOM-KUL-ADL/.findgood-arrivals"))
    }

    func testAMoveCutOffByAStopIsNotFiledOnSizeAlone() async throws {
        let data = try write(scratch.appendingPathComponent("A.MOV"), count: 300_000, seed: 6)
        let dest = "MAY-26/BOM-KUL-ADL/X4/A.MOV"
        try await fileThenForgetTheMove(data, dest: dest)
        // The file at that place now holds other bytes of the same size.
        try Data(repeating: 0, count: data.count).write(to: master.appendingPathComponent(dest))

        let restarted = receiver()
        let status = try await restarted.status(uploadId: "xfr_move")
        XCTAssertNotEqual(status.state, .filed, "a file is never counted as arrived by its size")
        XCTAssertNil(status.receipt)
        let finished = try? await restarted.finish(uploadId: "xfr_move", .init(sha256: IngestHash.sha256(data)))
        XCTAssertNotEqual(finished?.state, .filed)
        XCTAssertNil(finished?.receipt)
        XCTAssertFalse(FileManager.default.fileExists(atPath: master.appendingPathComponent("MAY-26/BOM-KUL-ADL/.findgood-arrivals").path))
        XCTAssertEqual(try Data(contentsOf: master.appendingPathComponent(dest)), Data(repeating: 0, count: data.count), "and it's left as it is")
    }

    func testAMoveCutOffByAStopIsFiledOnceItsBytesAreReadBack() async throws {
        let data = try write(scratch.appendingPathComponent("A.MOV"), count: 300_000, seed: 7)
        let dest = "MAY-26/BOM-KUL-ADL/X4/A.MOV"
        try await fileThenForgetTheMove(data, dest: dest)

        let restarted = receiver()
        let finished = try await restarted.finish(uploadId: "xfr_move", .init(sha256: IngestHash.sha256(data)))
        XCTAssertEqual(finished.state, .filed)
        XCTAssertEqual(finished.filedPath, dest)
        XCTAssertEqual(finished.receipt?.files.map(\.sha256), [IngestHash.sha256(data)])
        XCTAssertTrue(FileManager.default.fileExists(atPath: master.appendingPathComponent("MAY-26/BOM-KUL-ADL/.findgood-arrivals/bat_one/arrival.json").path))
    }
}

