import XCTest
import SwiftUI
import AppKit
@testable import FindGoodKit
@testable import FindGoodApp

/// Ingest › Send home, Settings › Home base and Settings › Backup drawn offscreen from fixtures, light and dark, as PNGs
/// in `FINDGOOD_SNAPSHOT_DIR` (skipped when it isn't set). Nothing is launched, read, sent or clicked.
@MainActor
final class VaultIngestSnapshotTests: XCTestCase {
    private func folder() throws -> URL {
        guard let path = ProcessInfo.processInfo.environment["FINDGOOD_SNAPSHOT_DIR"], !path.isEmpty else {
            throw XCTSkip("Set FINDGOOD_SNAPSHOT_DIR to draw the snapshots.")
        }
        let url = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// Draws `view` at `size` (height nil: as tall as it wants) in light and dark, as `<name>-light.png` and `<name>-dark.png`.
    private func render<V: View>(_ name: String, width: CGFloat, height: CGFloat?, @ViewBuilder _ view: () -> V) throws {
        let out = try folder()
        for dark in [false, true] {
            let scheme: ColorScheme = dark ? .dark : .light
            let root = view()
                .frame(width: width, height: height)
                .fixedSize(horizontal: false, vertical: height == nil)
                .background(Tone.paper)
                .environment(\.colorScheme, scheme)
                .preferredColorScheme(scheme)
                .tint(Tone.blue)
            let host = NSHostingView(rootView: root)
            let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            host.appearance = appearance
            let size = NSSize(width: width, height: height ?? max(80, host.fittingSize.height))
            let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
            window.appearance = appearance
            window.contentView = host
            host.frame = NSRect(origin: .zero, size: size)
            host.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(1.0))
            let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            let url = out.appendingPathComponent("\(name)-\(dark ? "dark" : "light").png")
            try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: url)
            XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
        }
    }

    private let page = NSSize(width: 1440, height: 860)

    private func ingest(_ scenario: VaultIngestFixture.Scenario, backup: VaultBackupFixture.Scenario = .running) -> (VaultIngestModel, VaultBackupModel) {
        (VaultIngestModel(service: VaultIngestFixture(scenario)), VaultBackupModel(service: VaultBackupFixture(backup)))
    }

    // MARK: Ingest

    func testEmptyDropZone() throws {
        let (model, backup) = ingest(.empty)
        try render("ingest-empty", width: page.width, height: page.height) { VaultIngestPage(model: model, backup: backup) }
    }

    func testTripMidUpload() throws {
        let (model, backup) = ingest(.midUpload)
        XCTAssertEqual(model.trip?.safe, 188)
        XCTAssertEqual(model.trip?.count, 220)
        try render("ingest-trip-sending", width: page.width, height: page.height) { VaultIngestPage(model: model, backup: backup) }
    }

    func testTripAllSafe() throws {
        let (model, backup) = ingest(.allSafe, backup: .dailyLimit)
        XCTAssertEqual(model.trip?.safe, model.trip?.count)
        try render("ingest-trip-all-safe", width: page.width, height: page.height) { VaultIngestPage(model: model, backup: backup) }
    }

    func testTransferBars() throws {
        let sending = VaultIngestModel(service: VaultIngestFixture(.midUpload))
        let paused = VaultIngestModel(service: VaultIngestFixture(.paused))
        let waiting = VaultIngestModel(service: VaultIngestFixture(.waitingForConnection))
        let limited = VaultIngestModel(service: VaultIngestFixture(.midUpload))
        limited.service.setSpeedLimit(20)
        let done = VaultIngestModel(service: VaultIngestFixture(.allSafe))
        let noBase = VaultIngestModel(service: VaultIngestFixture(.noBase))
        noBase.wifi = .notTested
        try render("ingest-bars", width: 1200, height: nil) {
            VStack(spacing: 18) {
                ForEach(Array([sending, paused, waiting, limited, done, noBase].enumerated()), id: \.offset) { _, model in
                    VaultTransferBar(model: model)
                }
            }
            .padding(.vertical, 18)
        }
    }

    func testReceipt() throws {
        let (model, backup) = ingest(.midUpload)
        let safe = try XCTUnwrap(model.trip?.cameras.first?.bundles.first)
        XCTAssertEqual(safe.state, .safeToClear)
        model.selection = safe.id
        try render("ingest-receipt", width: page.width, height: page.height) { VaultIngestPage(model: model, backup: backup) }
        // The panel alone, fingerprints open, and one that hasn't arrived.
        let problem = try XCTUnwrap(model.trip?.bundles.first { $0.state.isProblem })
        let starred = try XCTUnwrap(model.trip?.bundles.first { $0.starred && $0.state == .waiting })
        try render("ingest-receipt-panels", width: 1140, height: 620) {
            HStack(alignment: .top, spacing: 0) {
                VaultReceiptPanel(model: model, bundle: safe, filedOn: model.trip?.filedOn, showFingerprints: true).frame(width: 380)
                VaultRule(vertical: true)
                VaultReceiptPanel(model: model, bundle: problem, filedOn: model.trip?.filedOn).frame(width: 380)
                VaultRule(vertical: true)
                VaultReceiptPanel(model: model, bundle: starred, filedOn: model.trip?.filedOn).frame(width: 380)
            }
            .background(Tone.shelf)
        }
    }

    // MARK: Settings

    func testHomeBaseOn() throws {
        let model = VaultBaseModel(service: VaultBaseFixture(.base))
        try render("settings-home-base", width: 560, height: 1100) { VaultBaseSettings(model: model) }
        // Tailscale off on the base: Add a device says to turn it on, and offers no code.
        let noTailscale = VaultBaseModel(service: VaultBaseFixture(.baseNoTailscale))
        try render("settings-home-base-no-tailscale", width: 560, height: 1000) { VaultBaseSettings(model: noTailscale) }
        // Ready to add one: the buttons, with the Tailscale address said.
        let idle = VaultBaseModel(service: VaultBaseFixture(.baseIdle))
        try render("settings-home-base-add-device", width: 560, height: 1000) { VaultBaseSettings(model: idle) }
    }

    func testConnectToHomeBase() throws {
        let signedIn = VaultBaseModel(service: VaultBaseFixture(.connect))
        try render("settings-connect", width: 560, height: 600) { VaultBaseSettings(model: signedIn) }
        let notTailscale = VaultBaseModel(service: VaultBaseFixture(.connectNotTailscale))
        try render("settings-connect-not-tailscale", width: 560, height: 520) { VaultBaseSettings(model: notTailscale) }
        let signedOut = VaultBaseModel(service: VaultBaseFixture(.connectSignedOut))
        try render("settings-connect-code-failed", width: 560, height: 470) { VaultBaseSettings(model: signedOut) }
        let connected = VaultBaseModel(service: VaultBaseFixture(.connected))
        try render("settings-connected", width: 560, height: 360) { VaultBaseSettings(model: connected) }
    }

    func testBackupNotSetUp() throws {
        let model = VaultBackupModel(service: VaultBackupFixture(.notInstalled))
        try render("settings-backup-not-set-up", width: 560, height: 640) { VaultBackupSettings(model: model) }
    }

    func testBackupInProgress() throws {
        let model = VaultBackupModel(service: VaultBackupFixture(.running))
        XCTAssertEqual(model.progress?.eta, "about 3 weeks at this speed")
        try render("settings-backup-running", width: 560, height: 900) { VaultBackupSettings(model: model) }
    }

    func testBackupDailyLimit() throws {
        let model = VaultBackupModel(service: VaultBackupFixture(.dailyLimit))
        XCTAssertEqual(model.progress?.headline, "Google's daily limit reached, carrying on tomorrow")
        try render("settings-backup-daily-limit", width: 560, height: 800) { VaultBackupSettings(model: model) }
    }

    func testBackupCards() throws {
        let cards = [VaultBackupFixture.Scenario.notInstalled, .running, .dailyLimit, .paused].map { VaultBackupModel(service: VaultBackupFixture($0)) }
        try render("ingest-backup-cards", width: 1360, height: nil) {
            HStack(alignment: .top, spacing: 0) {
                ForEach(Array(cards.enumerated()), id: \.offset) { _, model in
                    VaultBackupCard(model: model) {}.padding(20).frame(width: 340, alignment: .topLeading)
                }
            }
            .background(Tone.shelf)
        }
    }
}

/// The words, sums and states behind those pages.
@MainActor
final class VaultIngestLogicTests: XCTestCase {
    func testSizesInWords() {
        XCTAssertEqual(VaultWords.size(820_000_000), "820 MB")
        XCTAssertEqual(VaultWords.size(42_300_000_000), "42.3 GB")
        XCTAssertEqual(VaultWords.size(286_000_000_000), "286 GB")
        XCTAssertEqual(VaultWords.size(4_200_000_000_000), "4.2 TB")
        XCTAssertEqual(VaultWords.size(142_300_000_000, of: 286_000_000_000), "142 of 286 GB")
        XCTAssertEqual(VaultWords.size(4_200_000_000_000, of: 13_000_000_000_000), "4.2 of 13 TB")
        XCTAssertEqual(VaultWords.size(512_000_000_000, of: 750_000_000_000), "512 of 750 GB")
        // Early progress smaller than 0.1 of the total unit keeps its own unit rather than reading "0.0".
        XCTAssertEqual(VaultWords.size(4_200_000_000, of: 8_700_000_000_000), "4.2 GB of 8.7 TB")
        XCTAssertEqual(VaultWords.size(0, of: 8_700_000_000_000), "0.0 of 8.7 TB")
    }

    func testSpeedsAndTimes() {
        XCTAssertEqual(VaultWords.speed(48e6), "48 Mbps")
        XCTAssertEqual(VaultWords.speed(0.3e6), "0.3 Mbps")
        XCTAssertEqual(VaultWords.duration(3 * 3600 + 600), "about 3 h")
        XCTAssertEqual(VaultWords.duration(40 * 60), "about 40 min")
        XCTAssertEqual(VaultWords.duration(19.4 * 86_400), "about 3 weeks")
        // Simon's hotel numbers: 20 Mbps ≈ 90 GB a night, 50 ≈ 225 GB, 100 ≈ 450 GB.
        XCTAssertEqual(VaultWords.perNight(mbps: 20), 90_000_000_000)
        XCTAssertEqual(VaultWords.night(mbps: 50), "about 225 GB a night")
        XCTAssertEqual(VaultWords.night(mbps: 100), "about 450 GB a night")
    }

    func testBackupTakesWeeksAndRespectsTheDailyCap() {
        // 8.8 TB at 42 Mbps any time: 454 GB a day, so about 19 days.
        let days = BackupMath.days(remaining: 8_800_000_000_000, bitsPerSecond: 42e6, hoursPerDay: 24)
        XCTAssertEqual(days, 19.4, accuracy: 0.1)
        // At 1 Gbps Google's 750 GB a day is what limits it.
        XCTAssertEqual(BackupMath.days(remaining: 7_500_000_000_000, bitsPerSecond: 1e9, hoursPerDay: 24), 10, accuracy: 0.001)
    }

    func testScopesInWords() {
        XCTAssertEqual(VaultWords.scopes(["read"]), "Searches")
        XCTAssertEqual(VaultWords.scopes(["preview", "read", "suggest"]), "Searches, watches previews and suggests tags and picks")
        XCTAssertEqual(VaultWords.scopes(["read", "admin"]), "Everything, settings too")
        XCTAssertEqual(VaultWords.scopes([]), "Nothing yet")
    }

    func testTripNameSuggestion() {
        var parts = DateComponents(year: 2026, month: 5, day: 12, hour: 10)
        parts.timeZone = .current
        let may = Calendar(identifier: .gregorian).date(from: parts)
        XCTAssertEqual(VaultWords.tripName(folder: "Maldives mel-mle", firstDay: may), "MAY-26 · MEL-MLE")
        XCTAssertEqual(VaultWords.tripName(folder: "BOM-KUL-ADL cards", firstDay: may), "MAY-26 · BOM-KUL-ADL")
        XCTAssertEqual(VaultWords.tripName(folder: "Untitled", firstDay: may), "MAY-26 · Untitled")
        XCTAssertEqual(VaultWords.tripName(folder: "Untitled", firstDay: nil), "Untitled")
    }

    // MARK: Safe to clear

    private let bundle = CaptureBundle(id: "X4/VID_00_004.insv", kind: .insta360, members: [
        .init(relativePath: "X4/VID_00_004.insv", role: .lens, bytes: 100, sha256: "aa"),
        .init(relativePath: "X4/VID_10_004.insv", role: .lens, bytes: 100, sha256: "bb"),
        .init(relativePath: "X4/LRV_11_004.lrv", role: .preview, bytes: 10, sha256: "cc")
    ])

    private func job(_ path: String, _ state: TransferJob.State, bytes: Int64 = 100, chunks: [Int] = [], sha: String? = nil) -> TransferJob {
        TransferJob(batchId: "bat", bundleId: bundle.id, sourcePath: "/Volumes/Trip SSD/MAY-26/" + path, destinationPath: path,
                    bytes: bytes, sha256: sha, chunkSize: 10, chunksDone: chunks, state: state)
    }

    /// The screen's Safe to clear is the kit's (`ClearanceBook.status`), never its own: a receipt that matches isn't
    /// enough when the card's file changed or went since it was hashed.
    func testSafeToClearOnlyFromTheKitsRule() throws {
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent("findgood-derive-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: temp) }
        let card = temp.appendingPathComponent("card", isDirectory: true)
        var jobs: [TransferJob] = []
        var members: [CaptureBundle.Member] = []
        for (path, byte) in [("X4/VID_00_004.insv", UInt8(1)), ("X4/LRV_11_004.lrv", UInt8(2))] {
            let url = card.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let data = Data(repeating: byte, count: 100)
            try data.write(to: url)
            let sha = ContentHash.sha256(data)
            members.append(.init(relativePath: path, role: path.hasSuffix(".lrv") ? .preview : .lens, bytes: 100, sha256: sha))
            jobs.append(TransferJob(batchId: "bat_one", bundleId: "X4/VID_00_004.insv", sourcePath: url.path, destinationPath: path, bytes: 100,
                                    sha256: sha, chunksDone: [0], state: .arrived, sourceModified: ClearanceBook.onDisk(url.path)?.modified))
        }
        let bundle = CaptureBundle(id: "X4/VID_00_004.insv", kind: .insta360, members: members)
        let book = ClearanceBook(folder: temp.appendingPathComponent("receipts", isDirectory: true))
        func state() -> IngestBundleState {
            IngestBundleState.derive(bundle, jobs: jobs, clearance: book.status(for: bundle, batchId: "bat_one", sourceRoot: card.path, jobs: jobs))
        }
        XCTAssertEqual(state(), .arrived, "sent, no receipt yet")
        let key = VaultTrust.key(token: "fgt_test")
        try book.add(ArrivalReceipt(batchId: "bat_one", libraryId: "lib", locationId: "loc", fromDevice: "dev",
                                    files: members.map { .init(sentPath: $0.relativePath, filedPath: "RawFootage/" + $0.relativePath, bytes: 100, sha256: $0.sha256!) },
                                    verifiedAt: Date()).signed(key: key), key: key)
        XCTAssertEqual(state(), .safeToClear)

        // Changed on the card since it was hashed: a problem, never Safe to clear.
        let lens = card.appendingPathComponent("X4/VID_00_004.insv")
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(120)], ofItemAtPath: lens.path)
        XCTAssertTrue(state().isProblem, "\(state())")
        // Gone from the card: arrived, but it can't be compared.
        try FileManager.default.removeItem(at: lens)
        XCTAssertEqual(state(), .arrived)

        // The kit's other words map straight across.
        XCTAssertEqual(IngestBundleState.derive(bundle, jobs: [], clearance: .mismatch("Changed.")), .problem("Changed."))
        XCTAssertEqual(IngestBundleState.derive(bundle, jobs: [], clearance: .notSent), .waiting)
    }

    func testStatesFromTransferJobs() {
        XCTAssertEqual(IngestBundleState.derive(bundle, jobs: [], clearance: .notSent), .waiting)
        let sending = [job("X4/VID_00_004.insv", .arrived), job("X4/VID_10_004.insv", .sending, chunks: [0, 1, 2, 3]), job("X4/LRV_11_004.lrv", .waiting, bytes: 10)]
        XCTAssertEqual(IngestBundleState.derive(bundle, jobs: sending, clearance: .sending(0)), .sending(140.0 / 210.0))
        let paused = [job("X4/VID_00_004.insv", .paused, chunks: [0, 1])]
        XCTAssertEqual(IngestBundleState.derive(bundle, jobs: paused, clearance: .sending(0)), .paused(0.2))
        let checking = [job("X4/VID_00_004.insv", .arrived), job("X4/VID_10_004.insv", .checking)]
        XCTAssertEqual(IngestBundleState.derive(bundle, jobs: checking, clearance: .sending(0)), .checking)
        XCTAssertEqual(IngestBundleState.derive(bundle, jobs: [job("X4/VID_00_004.insv", .arrived)], clearance: .sending(0)), .arrived)
        var failed = job("X4/VID_10_004.insv", .failed)
        failed.problem = "The trip SSD was unplugged."
        XCTAssertEqual(IngestBundleState.derive(bundle, jobs: [failed], clearance: .sending(0)), .problem("The trip SSD was unplugged."))
    }

    func testChipsAndSummary() {
        XCTAssertEqual(IngestBundleState.sending(0.437).chip, "Sending 43%")
        XCTAssertEqual(IngestBundleState.safeToClear.chip, "Safe to clear")
        let trip = VaultIngestFixture.trip()
        XCTAssertEqual(trip.notYet, "32 to go: 2 sending, 4 arrived, being checked, 1 problem, 25 waiting")
        XCTAssertEqual(VaultIngestFixture.trip(allSafe: true).notYet, nil)
        let (active, safe) = VaultBundleList.split(trip.cameras[0].bundles)
        XCTAssertEqual(safe.count, 38)
        XCTAssertTrue(active.first?.state.isProblem == true, "problems first")
        XCTAssertEqual(active[1].state, .sending(0.61))
        XCTAssertTrue(active[2].starred && active[3].starred, "then the starred")
    }

    func testPauseAndSpaceToggle() {
        let model = VaultIngestModel(service: VaultIngestFixture(.midUpload))
        XCTAssertTrue(model.canPause)
        model.togglePause()
        XCTAssertEqual(model.transfer.phase, .paused)
        XCTAssertEqual(model.trip?.bundles.first { $0.state == .paused(0.61) } != nil, true)
        model.togglePause()
        XCTAssertEqual(model.transfer.phase, .sending)
        let done = VaultIngestModel(service: VaultIngestFixture(.allSafe))
        XCTAssertFalse(done.canPause)
    }
}
