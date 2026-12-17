import SwiftUI
import AppKit
import FindGoodKit

// The Ingest page's "Send home": a trip folder dropped in, sent to the home base, and each recording marked Safe to
// clear once the base's arrival receipt matches it (docs/VAULT.md, "Ingest and arrival receipts").
//
// The page shows `VaultIngestModel`. What fills it is a `VaultIngestService`: the app's is `VaultIngestLive` (the
// upload queue, to the paired base or this Mac's own); `VaultIngestFixture` only with `--vault-fixture` and in snapshots.

/// Where one recording (a capture bundle) has got to.
enum IngestBundleState: Equatable, Sendable {
    case waiting
    /// On the trip drive but in no batch: new since the folder was last dropped. Dropping it again sends it.
    case unsent
    /// Sent so far, 0–1.
    case sending(Double)
    case paused(Double)
    /// The base is reading it back.
    case checking
    /// Filed on the base; its receipt hasn't matched yet.
    case arrived
    /// The receipt matched every file's fingerprint.
    case safeToClear
    /// In plain words, what went wrong and what to do.
    case problem(String)

    var fraction: Double? {
        switch self {
        case .sending(let f), .paused(let f): f
        default: nil
        }
    }

    /// On the chip.
    var chip: String {
        switch self {
        case .waiting: "Waiting"
        case .unsent: "Not sent"
        case .sending(let f): "Sending \(Int((f * 100).rounded(.down)))%"
        case .paused(let f): f > 0 ? "Paused \(Int((f * 100).rounded(.down)))%" : "Paused"
        case .checking: "Checking"
        case .arrived: "Arrived"
        case .safeToClear: "Safe to clear"
        case .problem: "Problem"
        }
    }

    /// For VoiceOver.
    var spoken: String {
        switch self {
        case .sending(let f): "Sending, \(Int((f * 100).rounded(.down))) percent"
        case .paused(let f): "Paused at \(Int((f * 100).rounded(.down))) percent"
        case .problem(let why): "Problem: \(why)"
        case .unsent: "Not sent yet"
        default: chip
        }
    }

    var isProblem: Bool { if case .problem = self { true } else { false } }
    var isMoving: Bool { if case .sending = self { true } else { self == .checking } }

    /// Works a bundle's state out from its transfer jobs and the kit's word on it (`ClearanceBook.status`), the one
    /// "Safe to clear" rule: every member in its own batch's receipt with the SHA-256 worked out here, and still on the
    /// card at the size and date it had when that was worked out (docs/VAULT.md, rule 2). The screen never says Safe to
    /// clear on its own; it only adds waiting, sending, paused and checking from the jobs.
    static func derive(_ bundle: CaptureBundle, jobs: [TransferJob], clearance: ClearanceStatus) -> IngestBundleState {
        derive(jobs: jobs.filter { $0.bundleId == bundle.id }, clearance: clearance)
    }

    /// A recording found on the dropped folder now, from the kit's `TripCheck`: its word, and the jobs of its files in
    /// whichever batches have them. A file in no batch makes it Not sent (unless something is wrong with it).
    static func derive(_ row: TripCheck.Row) -> IngestBundleState {
        if !row.unsent.isEmpty, row.status == .notSent { return .unsent }
        return derive(jobs: row.jobs, clearance: row.status)
    }

    private static func derive(jobs mine: [TransferJob], clearance: ClearanceStatus) -> IngestBundleState {
        switch clearance {
        case .safeToClear: return .safeToClear
        case .mismatch(let why): return .problem(why)
        // Every file arrived, but the card's copies can't be compared now (gone, or changed date unknown).
        case .arrived: return .arrived
        case .notSent, .sending: break
        }
        if let failed = mine.first(where: { $0.state == .failed }) {
            return .problem(failed.problem ?? "It couldn't be sent. Try again.")
        }
        if mine.isEmpty { return .waiting }
        if mine.allSatisfy({ $0.state == .arrived }) { return .arrived }
        let total = mine.reduce(Int64(0)) { $0 + $1.bytes }
        let sent = mine.reduce(Int64(0)) { sum, job in
            switch job.state {
            case .arrived, .checking: sum + job.bytes
            default: sum + min(job.bytes, Int64(job.chunksDone.count) * Int64(job.chunkSize))
            }
        }
        let fraction = total > 0 ? Double(sent) / Double(total) : 0
        if mine.contains(where: { $0.state == .sending }) { return .sending(fraction) }
        if mine.contains(where: { $0.state == .checking }) && !mine.contains(where: { $0.state == .waiting || $0.state == .paused }) { return .checking }
        if mine.contains(where: { $0.state == .paused }) { return .paused(fraction) }
        return fraction > 0 ? .sending(fraction) : .waiting
    }
}

/// One recording on the trip: its files, where it has got to, and the receipt when it came back.
struct IngestBundle: Identifiable, Equatable {
    var bundle: CaptureBundle
    var state: IngestBundleState
    /// Sent before the rest.
    var starred = false
    var takenAt: Date?
    var seconds: Double?
    var receipt: ArrivalReceipt?
    /// Its problem is mended by sending it again as a new batch (begun before this Mac was paired again, or changed on
    /// the trip drive since it was sent): the button says Send Again.
    var sendsAgain = false

    var id: String { bundle.id }
    var kind: CaptureBundle.Kind { bundle.kind }
    var bytes: Int64 { bundle.bytes }
    /// The primary file's name without its extension: "VID_20260512_101233_00_004".
    var title: String {
        let primary = bundle.members.first { $0.role == .primary || $0.role == .lens } ?? bundle.members.first
        return ((primary?.relativePath ?? bundle.id) as NSString).lastPathComponent
    }

    /// What's in it, in a few words: "2 lenses + preview", "clip, preview and flight log".
    var contents: String {
        let roles = bundle.members.map(\.role)
        let lenses = roles.filter { $0 == .lens }.count
        var parts: [String] = []
        if lenses > 0 { parts.append(lenses == 1 ? "1 lens" : "\(lenses) lenses") }
        if roles.contains(.primary) { parts.append(kind == .iphone ? "video" : "clip") }
        if roles.contains(.photo) { parts.append("photo") }
        if roles.contains(.preview) { parts.append("preview") }
        if roles.contains(.telemetry) { parts.append("flight log") }
        if roles.contains(.sidecar) { parts.append(kind == .iphone ? "edits" : "notes") }
        guard parts.count > 1 else { return parts.first ?? "1 file" }
        return parts.dropLast().joined(separator: ", ") + " + " + parts.last!
    }
}

/// One camera's recordings on the trip.
struct IngestCamera: Identifiable, Equatable {
    var id: String
    /// "Insta360 X4", "DJI Mini 4 Pro", "iPhone 17 Pro".
    var name: String
    var kind: CaptureBundle.Kind
    var bundles: [IngestBundle]

    var bytes: Int64 { bundles.reduce(0) { $0 + $1.bytes } }
    var safe: Int { bundles.filter { $0.state == .safeToClear }.count }
}

/// A dropped trip folder.
struct IngestTrip: Equatable {
    /// What the page says once the folder is clear. It speaks for the folder FindGood looked at, never for the cards:
    /// a file never copied from a card to the trip drive is something FindGood never saw.
    static let allSafeWords = "Every recording FindGood found on this folder is safe to clear."
    /// "MAY-26 · MEL-MLE": editable; the base files into `RawFootage/MAY-26/MEL-MLE/<camera>/`.
    var name: String
    /// What FindGood suggested from the dates and folder names.
    var suggestedName: String
    /// On the trip SSD.
    var folder: URL
    var cameras: [IngestCamera]
    /// Where it is filed, for the receipt: "LocalRAID on Simon's Mac Studio".
    var filedOn: String?
    /// The kit says every recording on the folder now is Safe to clear (`TripCheck.allSafe`): only then does the page
    /// say the folder is safe to clear, or offer to show the folder in Finder.
    var clearable = false
    /// Why the folder isn't clear when no recording says so: something in it that isn't sent, a drive that can't be read.
    var note: String?

    var bundles: [IngestBundle] { cameras.flatMap(\.bundles) }
    /// Recordings on the drive that no batch has yet.
    var unsent: Int { bundles.filter { $0.state == .unsent }.count }
    var bytes: Int64 { cameras.reduce(0) { $0 + $1.bytes } }
    var safe: Int { cameras.reduce(0) { $0 + $1.safe } }
    var count: Int { cameras.reduce(0) { $0 + $1.bundles.count } }
    var starred: Int { bundles.filter { $0.starred && $0.state != .safeToClear }.count }

    /// "32 to go: 2 sending, 1 problem, 29 waiting".
    var notYet: String? {
        let left = bundles.filter { $0.state != .safeToClear }
        guard !left.isEmpty else { return nil }
        var parts: [(Int, String)] = []
        let sending = left.filter(\.state.isMoving).count
        let arrived = left.filter { $0.state == .arrived }.count
        let problems = left.filter(\.state.isProblem).count
        let unsent = left.filter { $0.state == .unsent }.count
        let waiting = left.count - sending - arrived - problems - unsent
        if sending > 0 { parts.append((sending, "sending")) }
        if arrived > 0 { parts.append((arrived, "arrived, being checked")) }
        if problems > 0 { parts.append((problems, problems == 1 ? "problem" : "problems")) }
        if unsent > 0 { parts.append((unsent, "not sent")) }
        if waiting > 0 { parts.append((waiting, "waiting")) }
        return "\(left.count) to go: " + parts.map { "\($0.0) \($0.1)" }.joined(separator: ", ")
    }

    func bundle(_ id: String) -> IngestBundle? { bundles.first { $0.id == id } }
}

/// The trip on its way: how much, how fast, and whether it's moving.
struct IngestTransfer: Equatable {
    enum Phase: Equatable {
        /// No trip.
        case idle
        case sending
        case paused
        /// The connection is too poor to send; tries again on its own. Plain words on what happened, when known.
        case waitingForConnection(String?)
        /// Every recording safe to clear.
        case done
        /// Nothing is moving, but not every recording on the folder is safe to clear: plain words on why.
        case attention(String)
        /// The home base's drive is full: the trip is paused until Resume (the base's words, naming the drive).
        case baseFull(String)
        /// This Mac isn't paired with a home base.
        case noBase
    }
    var phase: Phase = .idle
    var bytesSent: Int64 = 0
    var bytesTotal: Int64 = 0
    /// Measured over the last minute or so; nil when not moving.
    var bitsPerSecond: Double?
    /// Megabits a second, or nil for no limit.
    var speedLimit: Int?
    /// "Simon's Mac Studio".
    var base: String?
    /// "over Tailscale", "on this network".
    var route: String?

    var fraction: Double { bytesTotal > 0 ? Double(bytesSent) / Double(bytesTotal) : 0 }
    var secondsLeft: Double? {
        guard let bitsPerSecond, bitsPerSecond > 0, bytesTotal > bytesSent else { return nil }
        return Double(bytesTotal - bytesSent) * 8 / bitsPerSecond
    }
}

/// "Test this Wi-Fi": how fast the base can be reached from here.
enum WifiCheck: Equatable {
    case notTested
    case testing
    case measured(mbps: Double, at: Date)
    case failed(String)
}

/// What fills the Ingest page. Implementations push state into the model (`trip`, `transfer`) as it changes.
@MainActor protocol VaultIngestService: AnyObject {
    func attach(_ model: VaultIngestModel)
    /// A trip folder dropped or chosen. Only reads it.
    func open(folder: URL)
    func setPaused(_ paused: Bool)
    func setStarred(_ starred: Bool, bundle: String)
    /// Megabits a second, nil for no limit.
    func setSpeedLimit(_ mbps: Int?)
    func rename(_ name: String)
    func retry(bundle: String)
    /// Sends a little to the base and reports `model.wifi`.
    func testWifi()
    /// Asks the kit again about the folder shown (it only looks: sizes and dates, never a whole file), and updates the
    /// page. When the page appears, the app becomes active, and every little while the page is open.
    func refresh()
    /// As `refresh`, waited for: whether the folder shown is clear now (`IngestTrip.clearable`). Before Reveal in Finder.
    func recheck() async -> Bool
}

@MainActor final class VaultIngestModel: ObservableObject {
    @Published var trip: IngestTrip?
    @Published var transfer = IngestTransfer()
    @Published var wifi: WifiCheck = .notTested
    /// The bundle whose receipt is shown.
    @Published var selection: String?
    /// Cameras whose safe-to-clear recordings are listed, not folded into a line.
    @Published var openSafe: Set<String> = []
    @Published var dropTargeted = false
    let service: VaultIngestService

    init(service: VaultIngestService) {
        self.service = service
        service.attach(self)
    }

    /// The app's: trips sent to the home base, or the made-up trip with `--vault-fixture`.
    static let shared = VaultIngestModel(service: VaultFixtures.isOn ? VaultIngestFixture(.midUpload) : VaultIngestLive.app())

    /// Paused by hand, or held because the base is full: either way the button says Resume.
    var paused: Bool {
        if case .baseFull = transfer.phase { return true }
        return transfer.phase == .paused
    }
    var canPause: Bool {
        switch transfer.phase {
        case .sending, .paused, .waitingForConnection, .baseFull: true
        default: false
        }
    }

    func togglePause() { if canPause { service.setPaused(!paused) } }
    func open(_ folder: URL) { selection = nil; openSafe = []; service.open(folder: folder) }
    func toggleStar(_ bundle: IngestBundle) { service.setStarred(!bundle.starred, bundle: bundle.id) }

    func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.message = "Choose a trip folder to send to the home base. It is only read."
        panel.prompt = "Send Home"
        if panel.runModal() == .OK, let url = panel.url { open(url) }
    }

    /// How often the open page asks the kit again (it only looks at sizes and dates).
    static let recheckEvery: Duration = .seconds(20)

    func refresh() { service.refresh() }

    /// Drop the folder again: sends what's new on it.
    func sendNew() { if let trip { service.open(folder: trip.folder) } }

    /// Shows the trip folder in Finder, for clearing, only if the kit says (asked again right now) that every recording
    /// on it is Safe to clear. Returns whether it was shown.
    @discardableResult
    func reveal(show: ([URL]) -> Void = { NSWorkspace.shared.activateFileViewerSelecting($0) }) async -> Bool {
        guard await service.recheck(), let trip, trip.clearable else { return false }
        show([trip.folder])
        return true
    }
}

// MARK: - Words and sums

/// The vault pages' numbers in words.
enum VaultWords {
    /// Decimal, like Finder: "820 MB", "42.3 GB", "286 GB", "4.2 TB", "13 TB".
    static func size(_ bytes: Int64) -> String {
        let (value, unit) = scaled(bytes)
        return "\(number(value, unit: unit)) \(unit)"
    }

    /// Both in the larger one's unit ("142 of 286 GB", "4.2 of 13 TB"), unless `done` is positive and smaller than
    /// 0.1 of the larger unit — then keep its own unit ("4.2 GB of 8.7 TB") so early progress doesn't read "0.0".
    static func size(_ done: Int64, of total: Int64) -> String {
        let (whole, unit) = scaled(total)
        let divisor = whole > 0 ? Double(total) / whole : 1
        let part = Double(done) / divisor
        if done > 0, (part * 10).rounded() < 1 {
            return "\(size(done)) of \(number(whole, unit: unit)) \(unit)"
        }
        return "\(number(part, unit: unit)) of \(number(whole, unit: unit)) \(unit)"
    }

    private static func scaled(_ bytes: Int64) -> (Double, String) {
        let b = Double(bytes)
        if b >= 1e12 { return (b / 1e12, "TB") }
        if b >= 1e9 { return (b / 1e9, "GB") }
        if b >= 1e6 { return (b / 1e6, "MB") }
        return (b / 1e3, "KB")
    }

    /// Whole numbers from 100 up, and for MB and KB; below 10 always one decimal (so a column lines up: "3.0 GB"
    /// beside "3.2 GB"); between, one decimal unless it's ".0" ("13 TB").
    private static func number(_ value: Double, unit: String) -> String {
        if value >= 100 || unit == "MB" || unit == "KB" { return "\(Int(value.rounded()))" }
        let rounded = (value * 10).rounded() / 10
        return rounded >= 10 && rounded == rounded.rounded() ? "\(Int(rounded))" : String(format: "%.1f", rounded)
    }

    /// "48 Mbps", "0.4 Mbps".
    static func speed(_ bitsPerSecond: Double) -> String {
        let mbps = bitsPerSecond / 1e6
        return mbps < 10 ? String(format: "%.1f Mbps", mbps) : "\(Int(mbps.rounded())) Mbps"
    }

    /// "about 40 min", "about 3 h", "about 2 days", "about 3 weeks", "about 2 months".
    static func duration(_ seconds: Double) -> String {
        let minutes = seconds / 60, hours = minutes / 60, days = hours / 24
        if minutes < 1.5 { return "under a minute" }
        if minutes < 55 { return "about \(Int(max(5, (minutes / 5).rounded() * 5))) min" }
        if hours < 30 { return "about \(Int(hours.rounded())) h" }
        if days < 10 { return "about \(Int(days.rounded())) days" }
        if days < 60 { return "about \(Int((days / 7).rounded())) weeks" }
        return "about \(Int((days / 30).rounded())) months"
    }

    /// What a night (10 hours) carries at a speed: 20 Mbps ≈ 90 GB, 50 ≈ 225 GB, 100 ≈ 450 GB.
    static func perNight(mbps: Double, hours: Double = 10) -> Int64 { Int64(mbps * 1e6 / 8 * hours * 3600) }

    /// "about 215 GB a night".
    static func night(mbps: Double) -> String {
        let gb = Double(perNight(mbps: mbps)) / 1e9
        let rounded = gb >= 100 ? (gb / 5).rounded() * 5 : gb >= 10 ? gb.rounded() : (gb * 10).rounded() / 10
        let shown = rounded >= 1000 ? String(format: "%.1f TB", rounded / 1000) : rounded >= 10 ? "\(Int(rounded)) GB" : String(format: "%.1f GB", rounded)
        return "about \(shown) a night"
    }

    /// "just now", "4 min ago", "2 h ago", "yesterday", "3 days ago", else "12 May".
    static func ago(_ date: Date, now: Date = Date()) -> String {
        let seconds = now.timeIntervalSince(date)
        if seconds < 90 { return "just now" }
        if seconds < 3600 { return "\(Int(seconds / 60)) min ago" }
        if seconds < 86_400 { return "\(Int(seconds / 3600)) h ago" }
        if seconds < 2 * 86_400 { return "yesterday" }
        if seconds < 7 * 86_400 { return "\(Int(seconds / 86_400)) days ago" }
        return date.formatted(.dateTime.day().month(.abbreviated))
    }

    /// "Searches, watches previews and sends footage in", from a token's scopes (docs/VAULT.md, the home base service).
    static func scopes(_ scopes: [String]) -> String {
        let set = Set(scopes)
        if set.contains("admin") { return "Everything, settings too" }
        let ordered: [(String, String)] = [("read", "searches"), ("preview", "watches previews"), ("original", "takes originals"),
                                           ("intake", "sends footage in"), ("suggest", "suggests tags and picks"),
                                           ("mirror", "syncs its mirror drive")]
        let parts = ordered.filter { set.contains($0.0) }.map(\.1)
        guard let first = parts.first else { return "Nothing yet" }
        let joined = parts.count == 1 ? first : parts.dropLast().joined(separator: ", ") + " and " + parts.last!
        return joined.prefix(1).uppercased() + joined.dropFirst()
    }

    /// "MAY-26 · MEL-MLE": the month the footage starts, and a route when the folder's name has one (three-letter
    /// airport codes joined by dashes), else the folder's name.
    static func tripName(folder: String, firstDay: Date?) -> String {
        let month: String? = firstDay.map {
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.dateFormat = "MMM-yy"
            return f.string(from: $0).uppercased()
        }
        let upper = folder.uppercased()
        let route = upper.range(of: "[A-Z]{3}(-[A-Z]{3})+", options: .regularExpression).map { String(upper[$0]) }
        let rest = route ?? folder.trimmingCharacters(in: .whitespaces)
        guard let month else { return rest }
        return rest.isEmpty || rest.uppercased() == month ? month : "\(month) · \(rest)"
    }
}

extension VaultIngestModel {
    /// Changes one bundle wherever it is on the trip.
    func update(_ id: String, _ change: (inout IngestBundle) -> Void) {
        guard var trip else { return }
        for c in trip.cameras.indices {
            if let b = trip.cameras[c].bundles.firstIndex(where: { $0.id == id }) { change(&trip.cameras[c].bundles[b]) }
        }
        self.trip = trip
    }
}
