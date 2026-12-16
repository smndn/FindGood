import XCTest
import Foundation
@testable import FindGoodKit
@testable import FindGoodApp

/// Review round 2, the Ingest page's own door to Safe to clear (N1, N2, N3), built from the reviewer's repros: the page
/// says Safe to clear, "the cards can be cleared" and offers Reveal only by the kit's rule over every recording on the
/// dropped folder now. Temporary folders only; the base is an `IngestReceiver` in this process.
@MainActor
final class VaultIngestRound2AppTests: XCTestCase {
    private var temp: URL!

    override func setUp() async throws {
        temp = FileManager.default.temporaryDirectory.appendingPathComponent("findgood-ingest-r2-app-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
    }

    override func tearDown() async throws { try? FileManager.default.removeItem(at: temp) }

    private func wait(_ seconds: Double = 30, what: String = "condition", until done: () -> Bool) async throws {
        let end = Date().addingTimeInterval(seconds)
        while !done() {
            guard Date() < end else { XCTFail("Timed out waiting for \(what)"); throw CancellationError() }
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    private func write(_ url: URL, _ size: Int, seed: Int) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data((0..<size).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ seed) }).write(to: url)
    }

    /// The reviewer's trip: an Insta360 recording (lens + preview) and an iPhone video with its edits.
    private func trip() throws -> URL {
        let root = temp.appendingPathComponent("Trip SSD/MAY-26/BOM-KUL-ADL", isDirectory: true)
        let files = ["X4/VID_20260512_101233_00_004.insv": 300_000, "X4/LRV_20260512_101233_01_004.lrv": 40_000,
                     "iPhone/IMG_7513.MOV": 250_000, "iPhone/IMG_7513.AAE": 900]
        for (path, size) in files { try write(root.appendingPathComponent(path), size, seed: path.count) }
        return root
    }

    private struct Sent {
        var model: VaultIngestModel
        var folder: URL
        var master: URL
        var gate: HeldBatches
    }

    /// The trip dropped and sent until every recording is Safe to clear.
    private func sent() async throws -> Sent {
        let folder = try trip()
        let master = temp.appendingPathComponent("RAID/RawFootage", isDirectory: true)
        try FileManager.default.createDirectory(at: master, withIntermediateDirectories: true)
        let receiver = IngestReceiver(masterRoot: master, libraryId: "lib_test", locationId: "loc_test")
        let gate = HeldBatches(inner: LocalUploadEndpoint(receiver: receiver))
        let service = VaultIngestLive(
            destination: { .init(endpoint: gate, name: "Studio", route: "on this network", client: nil) },
            stateURL: temp.appendingPathComponent("queue/queue.json"),
            clearance: ClearanceBook(folder: temp.appendingPathComponent("receipts", isDirectory: true)),
            deviceId: { "dev_test" }, watchConnection: false)
        let model = VaultIngestModel(service: service)
        model.open(folder)
        try await wait(what: "the trip to be safe") { (model.trip?.count ?? 0) == 2 && model.trip?.safe == 2 }
        XCTAssertEqual(model.transfer.phase, .done)
        return Sent(model: model, folder: folder, master: master, gate: gate)
    }

    private func filed(_ master: URL) -> [String] {
        let base = master.resolvingSymlinksInPath().path
        return (FileManager.default.enumerator(atPath: base)?.compactMap { $0 as? String } ?? [])
            .filter { !$0.split(separator: "/").contains { $0.hasPrefix(".") } }
            .filter { var d: ObjCBool = false; return FileManager.default.fileExists(atPath: base + "/" + $0, isDirectory: &d) && !d.boolValue }
            .sorted()
    }

    // MARK: - N1

    /// A sent file replaced on the trip SSD (another card's IMG_7513.MOV copied over it): never Safe to clear, and the
    /// page doesn't say the cards can be cleared.
    func testASentFileReplacedOnTheTripDriveIsNotSafeToClear() async throws {
        let s = try await sent()
        try Data(repeating: 7, count: 199_999).write(to: s.folder.appendingPathComponent("iPhone/IMG_7513.MOV"))
        s.model.open(s.folder)
        try await wait(what: "the replaced file to be flagged") {
            s.model.trip?.bundles.first { $0.id.contains("IMG_7513") }?.state.isProblem == true
        }
        XCTAssertEqual(s.model.trip?.safe, 1)
        XCTAssertNotEqual(s.model.transfer.phase, .done)
        XCTAssertEqual(s.model.trip?.notYet?.isEmpty, false, "no \"the cards can be cleared\"")
    }

    // MARK: - N2

    /// Day 2's card copied into the same trip folder, the folder dropped again: the new recording is listed and sent
    /// as a new batch, and the page says the cards can be cleared only once it too is Safe to clear. Nothing of day 1
    /// is sent or filed twice.
    func testTheSameFolderDroppedAgainSendsWhatsNewBeforeItSaysClear() async throws {
        let s = try await sent()
        try write(s.folder.appendingPathComponent("iPhone/IMG_7600.MOV"), 180_000, seed: 77)
        s.gate.hold()
        s.model.open(s.folder)
        try await wait(what: "the new recording to be listed") { s.model.trip?.count == 3 }
        try await Task.sleep(for: .milliseconds(600))
        XCTAssertEqual(s.model.trip?.safe, 2)
        XCTAssertNotEqual(s.model.transfer.phase, .done, "not every recording on the folder is home")
        XCTAssertNotNil(s.model.trip?.notYet)

        s.gate.release()
        try await wait(what: "the new recording to be safe") { s.model.trip?.count == 3 && s.model.trip?.safe == 3 }
        try await wait(what: "the trip to be done") { s.model.transfer.phase == .done }
        XCTAssertEqual(filed(s.master), ["MAY-26/BOM-KUL-ADL/X4/LRV_20260512_101233_01_004.lrv",
                                         "MAY-26/BOM-KUL-ADL/X4/VID_20260512_101233_00_004.insv",
                                         "MAY-26/BOM-KUL-ADL/iPhone/IMG_7513.AAE",
                                         "MAY-26/BOM-KUL-ADL/iPhone/IMG_7513.MOV",
                                         "MAY-26/BOM-KUL-ADL/iPhone/IMG_7600.MOV"])
    }

    // MARK: - N3

    /// Two cards with the same names (DJI numbering restarts after a format): card 1 is home, card 2 can't reach the
    /// base. Card 1's trip lists only card 1's recording; card 2's is never shown Safe to clear.
    func testAnotherCardsSameNamedRecordingIsNotInThisTrip() async throws {
        let ssd = temp.appendingPathComponent("Trip SSD/MAY-26/BOM-KUL-ADL", isDirectory: true)
        let card1 = ssd.appendingPathComponent("Card1", isDirectory: true), card2 = ssd.appendingPathComponent("Card2", isDirectory: true)
        for (card, byte) in [(card1, UInt8(1)), (card2, UInt8(2))] {
            let url = card.appendingPathComponent("DCIM/100MEDIA/DJI_0001.MP4")
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(repeating: byte, count: 200_000).write(to: url)
        }
        let master = temp.appendingPathComponent("RAID/RawFootage", isDirectory: true)
        try FileManager.default.createDirectory(at: master, withIntermediateDirectories: true)
        let receiver = IngestReceiver(masterRoot: master, libraryId: "lib_test", locationId: "loc_test")
        let gate = HeldBatches(inner: LocalUploadEndpoint(receiver: receiver))
        let service = VaultIngestLive(
            destination: { .init(endpoint: gate, name: "Studio", route: "on this network", client: nil) },
            stateURL: temp.appendingPathComponent("queue/queue.json"),
            clearance: ClearanceBook(folder: temp.appendingPathComponent("receipts", isDirectory: true)),
            deviceId: { "dev_test" }, watchConnection: false)
        let model = VaultIngestModel(service: service)
        model.open(card1)
        try await wait(what: "card 1 to be safe") { model.trip?.count == 1 && model.trip?.safe == 1 }
        gate.hold()
        model.open(card2)
        try await wait(what: "card 2 to be listed") { model.trip?.folder.standardizedFileURL == card2.standardizedFileURL && model.trip?.count == 1 }
        try await Task.sleep(for: .seconds(1))
        XCTAssertEqual(model.trip?.safe, 0, "card 2 hasn't been sent")
        XCTAssertNotEqual(model.transfer.phase, .done)

        model.open(card1)
        try await wait(what: "card 1 shown again") { model.trip?.folder.standardizedFileURL == card1.standardizedFileURL }
        try await Task.sleep(for: .seconds(1))
        let rows = model.trip?.bundles ?? []
        XCTAssertEqual(rows.count, 1, "only card 1's recording: \(rows.map { "\($0.id) \($0.state)" })")
        XCTAssertEqual(rows.first?.state, .safeToClear)
        XCTAssertEqual(model.transfer.phase, .done)
        XCTAssertFalse(FileManager.default.fileExists(atPath: master.appendingPathComponent("MAY-26/BOM-KUL-ADL/Card2/DCIM/100MEDIA/DJI_0001.MP4").path))
    }

    /// A file rewritten in place after it was sent (same size, a new date) is flagged, not quietly sent again and not
    /// Safe to clear.
    func testAFileChangedSinceItWasHashedIsFlagged() async throws {
        let s = try await sent()
        let video = s.folder.appendingPathComponent("iPhone/IMG_7513.MOV")
        try Data(repeating: 3, count: 250_000).write(to: video)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(90)], ofItemAtPath: video.path)
        s.model.open(s.folder)
        try await wait(what: "the change to be flagged") {
            s.model.trip?.bundles.first { $0.id.contains("IMG_7513") }?.state.isProblem == true
        }
        XCTAssertNotEqual(s.model.transfer.phase, .done)
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertFalse(filed(s.master).contains { $0.contains("IMG_7513 2") }, "not sent again by itself")
    }
}

/// Lets batches through until `hold()`; then only the batches already begun get through until `release()`.
final class HeldBatches: UploadEndpoint, @unchecked Sendable {
    let inner: LocalUploadEndpoint
    private let lock = NSLock()
    private var begun: Set<String> = []
    private var held = false

    init(inner: LocalUploadEndpoint) { self.inner = inner }

    func hold() { lock.withLock { held = true } }
    func release() { lock.withLock { held = false } }

    func create(_ request: UploadCreateRequest) async throws -> UploadStatus {
        try lock.withLock {
            if held && !begun.contains(request.batchId) { throw UploadError.transient("Can't reach the home base (held for the test).") }
            begun.insert(request.batchId)
        }
        return try await inner.create(request)
    }
    func putChunk(uploadId: String, index: Int, data: Data, sha256: String) async throws -> UploadStatus {
        try await inner.putChunk(uploadId: uploadId, index: index, data: data, sha256: sha256)
    }
    func finish(uploadId: String, _ request: UploadFinishRequest) async throws -> UploadStatus { try await inner.finish(uploadId: uploadId, request) }
    func status(uploadId: String) async throws -> UploadStatus { try await inner.status(uploadId: uploadId) }
}
