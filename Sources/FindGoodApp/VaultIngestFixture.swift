import Foundation
import FindGoodKit

/// A made-up trip for the Ingest page's snapshots and `--vault-fixture`: MAY-26 · MEL-MLE off a trip SSD, 220
/// recordings and 286 GB from an Insta360 X4, a DJI Mini 4 Pro and an iPhone. Nothing is read or sent.
@MainActor final class VaultIngestFixture: VaultIngestService {
    enum Scenario { case empty, midUpload, allSafe, paused, waitingForConnection, noBase }

    static let base = GatherFixture.thisMac
    static let folder = URL(fileURLWithPath: "/Volumes/Trip SSD/MAY-26 MEL-MLE")
    /// When the receipts were checked: 13 May 2026, 2:14 am in Melbourne.
    static let checkedAt = Date(timeIntervalSince1970: 1_778_602_440)

    private let scenario: Scenario
    private weak var model: VaultIngestModel?

    init(_ scenario: Scenario) { self.scenario = scenario }

    func attach(_ model: VaultIngestModel) {
        self.model = model
        guard scenario != .empty else {
            model.transfer = IngestTransfer(phase: .idle, base: Self.base, route: "over Tailscale")
            return
        }
        let trip = Self.trip(allSafe: scenario == .allSafe, sendingPaused: scenario == .paused)
        model.trip = trip
        let sent = trip.bundles.reduce(Int64(0)) { sum, b in
            switch b.state {
            case .safeToClear, .arrived, .checking: sum + b.bytes
            case .sending(let f), .paused(let f): sum + Int64(Double(b.bytes) * f)
            default: sum
            }
        }
        var transfer = IngestTransfer(bytesSent: sent, bytesTotal: trip.bytes, base: Self.base, route: "over Tailscale")
        switch scenario {
        case .allSafe: transfer.phase = .done
        case .paused: transfer.phase = .paused
        case .waitingForConnection: transfer.phase = .waitingForConnection("The Wi-Fi dropped to 0.3 Mbps at 1:12 am.")
        case .noBase: transfer.phase = .noBase; transfer.base = nil; transfer.route = nil; transfer.bytesSent = 0
        default: transfer.phase = .sending; transfer.bitsPerSecond = 48e6
        }
        model.transfer = transfer
        model.wifi = .measured(mbps: 48, at: Date().addingTimeInterval(-20 * 60))
    }

    // MARK: The trip

    static func trip(allSafe: Bool = false, sendingPaused: Bool = false) -> IngestTrip {
        var random = Seeded(7)
        func day(_ d: Int, _ h: Int, _ m: Int, _ s: Int) -> Date {
            var parts = DateComponents(year: 2026, month: 5, day: d, hour: h, minute: m, second: s)
            parts.timeZone = TimeZone(identifier: "Australia/Melbourne")
            return Calendar(identifier: .gregorian).date(from: parts) ?? Date()
        }

        // Insta360 X4: two lens files and a preview a recording.
        var x4: [IngestBundle] = []
        for n in 1...60 {
            let at = day(12 + n / 10, 6 + (n * 7) % 14, (n * 13) % 60, (n * 29) % 60)
            let stamp = stampString(at, "yyyyMMdd_HHmmss")
            let number = String(format: "%03d", n)
            let lens = Int64(1_250_000_000 + random.next(300_000_000))
            let members: [CaptureBundle.Member] = [
                .init(relativePath: "X4/VID_\(stamp)_00_\(number).insv", role: .lens, bytes: lens, sha256: hex(&random)),
                .init(relativePath: "X4/VID_\(stamp)_10_\(number).insv", role: .lens, bytes: lens + Int64(random.next(4_000_000)), sha256: hex(&random)),
                .init(relativePath: "X4/LRV_\(stamp)_11_\(number).lrv", role: .preview, bytes: Int64(110_000_000 + random.next(30_000_000)), sha256: hex(&random))
            ]
            let state: IngestBundleState = allSafe || n <= 38 ? .safeToClear
                : n == 39 ? (sendingPaused ? .paused(0.61) : .sending(0.61))
                : n == 47 ? .problem("VID_\(stamp)_10_\(number).insv couldn't be read from the trip SSD. Copy it off the card again, then try again.")
                : .waiting
            x4.append(IngestBundle(bundle: CaptureBundle(id: members[0].relativePath, kind: .insta360, members: members), state: state,
                                   starred: !allSafe && (39...41).contains(n), takenAt: at, seconds: Double(40 + random.next(400))))
        }

        // DJI Mini 4 Pro: a clip, its low-res preview and its flight log.
        var dji: [IngestBundle] = []
        for n in 1...70 {
            let at = day(12 + n / 12, 7 + (n * 5) % 11, (n * 17) % 60, (n * 11) % 60)
            let stamp = stampString(at, "yyyyMMddHHmmss")
            let number = String(format: "%04d", n)
            let members: [CaptureBundle.Member] = [
                .init(relativePath: "DJI Mini 4 Pro/DJI_\(stamp)_\(number)_D.MP4", role: .primary, bytes: Int64(950_000_000 + random.next(220_000_000)), sha256: hex(&random)),
                .init(relativePath: "DJI Mini 4 Pro/DJI_\(stamp)_\(number)_D.LRF", role: .preview, bytes: Int64(55_000_000 + random.next(10_000_000)), sha256: hex(&random)),
                .init(relativePath: "DJI Mini 4 Pro/DJI_\(stamp)_\(number)_D.SRT", role: .telemetry, bytes: Int64(90_000 + random.next(40_000)), sha256: hex(&random))
            ]
            let state: IngestBundleState = allSafe || n <= 60 ? .safeToClear : n <= 64 ? .arrived : n == 65 ? .checking : .waiting
            dji.append(IngestBundle(bundle: CaptureBundle(id: members[0].relativePath, kind: .dji, members: members), state: state,
                                    takenAt: at, seconds: Double(20 + random.next(240))))
        }

        // iPhone: a video, and its edits when there are some.
        var iphone: [IngestBundle] = []
        for n in 1...90 {
            let at = day(12 + n / 14, 8 + (n * 3) % 13, (n * 7) % 60, (n * 19) % 60)
            let name = "IMG_\(4800 + n)"
            var members: [CaptureBundle.Member] = [
                .init(relativePath: "iPhone/\(name).MOV", role: .primary, bytes: Int64(240_000_000 + random.next(160_000_000)), sha256: hex(&random))
            ]
            if n % 4 == 0 { members.append(.init(relativePath: "iPhone/\(name).AAE", role: .sidecar, bytes: Int64(1_200 + random.next(800)), sha256: hex(&random))) }
            iphone.append(IngestBundle(bundle: CaptureBundle(id: members[0].relativePath, kind: .iphone, members: members), state: .safeToClear,
                                       takenAt: at, seconds: Double(8 + random.next(90))))
        }

        var cameras = [IngestCamera(id: "x4", name: "Insta360 X4", kind: .insta360, bundles: x4),
                       IngestCamera(id: "dji", name: "DJI Mini 4 Pro", kind: .dji, bundles: dji),
                       IngestCamera(id: "iphone", name: "iPhone 17 Pro", kind: .iphone, bundles: iphone)]
        // Receipts for everything safe to clear, filed under RawFootage/MAY-26/MEL-MLE/<camera>/.
        for c in cameras.indices {
            for b in cameras[c].bundles.indices where cameras[c].bundles[b].state == .safeToClear {
                cameras[c].bundles[b].receipt = receipt(cameras[c].bundles[b].bundle, camera: cameras[c].name)
            }
        }
        return IngestTrip(name: "MAY-26 · MEL-MLE", suggestedName: "MAY-26 · MEL-MLE", folder: folder, cameras: cameras,
                          filedOn: "LocalRAID on \(base)", clearable: allSafe)
    }

    static func receipt(_ bundle: CaptureBundle, camera: String) -> ArrivalReceipt {
        let folder = camera == "Insta360 X4" ? "X4" : camera == "DJI Mini 4 Pro" ? "MINI4PRO" : "IPHONE"
        return ArrivalReceipt(batchId: "bat_mayvqk2d7r5jx3nhtw4c6pfa2e", libraryId: "lib_flightformulabroll2m7k3q",
                              locationId: "loc_localraidmasterq7w2x9k4tz", fromDevice: "dev_macbookpro4jk2m7q9xw3t",
                              files: bundle.members.map {
                                  .init(sentPath: $0.relativePath,
                                        filedPath: "RawFootage/MAY-26/MEL-MLE/\(folder)/" + ($0.relativePath as NSString).lastPathComponent,
                                        bytes: $0.bytes, sha256: $0.sha256 ?? "")
                              },
                              verifiedAt: checkedAt)
    }

    // MARK: Actions

    func open(folder: URL) {
        guard let model else { return }
        model.trip = Self.trip()
        model.transfer.phase = .sending
        model.transfer.bitsPerSecond = 48e6
    }

    func setPaused(_ paused: Bool) {
        guard let model else { return }
        model.transfer.phase = paused ? .paused : .sending
        model.transfer.bitsPerSecond = paused ? nil : 48e6
        for bundle in model.trip?.bundles ?? [] {
            switch bundle.state {
            case .sending(let f) where paused: model.update(bundle.id) { $0.state = .paused(f) }
            case .paused(let f) where !paused: model.update(bundle.id) { $0.state = .sending(f) }
            default: break
            }
        }
    }

    func setStarred(_ starred: Bool, bundle: String) { model?.update(bundle) { $0.starred = starred } }
    func setSpeedLimit(_ mbps: Int?) { model?.transfer.speedLimit = mbps }
    func rename(_ name: String) { model?.trip?.name = name }
    func retry(bundle: String) { model?.update(bundle) { $0.state = .waiting } }
    func refresh() {}
    func recheck() async -> Bool { model?.trip?.clearable ?? false }

    func testWifi() {
        model?.wifi = .testing
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(2))
            self?.model?.wifi = .measured(mbps: 52, at: Date())
        }
    }

    // MARK: Made-up numbers

    private static func stampString(_ date: Date, _ format: String) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "Australia/Melbourne")
        f.dateFormat = format
        return f.string(from: date)
    }

    private static func hex(_ random: inout Seeded) -> String {
        (0..<8).map { _ in String(format: "%08x", UInt32(truncatingIfNeeded: random.next(Int(UInt32.max)))) }.joined()
    }

    /// The same numbers every run.
    struct Seeded {
        private var state: UInt64
        init(_ seed: UInt64) { state = seed &* 0x9E3779B97F4A7C15 }
        mutating func next(_ below: Int) -> Int {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return Int((state >> 33) % UInt64(max(1, below)))
        }
    }
}
