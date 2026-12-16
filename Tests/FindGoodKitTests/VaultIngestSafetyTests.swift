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
}
