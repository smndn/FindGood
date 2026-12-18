import SwiftUI
import FindGoodKit

// Settings › Backup and the backup card on Ingest: the plain Google Drive mirror of the RAID's RawFootage
// (docs/VAULT.md, "Google Drive backup").
// The app's service is `VaultBackupLive` (HomeBase.shared.backup() on the base, the paired base's GET /v1/backup
// elsewhere); `VaultBackupFixture` only with `--vault-fixture` and in snapshots.

/// How far setting the backup up has got.
enum BackupSetup: Equatable {
    /// rclone's version when installed; whether Google Drive is connected to it.
    case notSetUp(rclone: String?, driveConnected: Bool)
    case ready
}

/// When the backup may upload.
enum BackupSchedule: String, CaseIterable, Equatable {
    case daytime, overnight, anyTime

    var words: String {
        switch self {
        case .daytime: "Daytime"
        case .overnight: "Overnight"
        case .anyTime: "Any time"
        }
    }
    /// Plain hours shown under the picker.
    var detail: String {
        switch self {
        case .daytime: "Uploads 8 am–12:30 am, up to 4 files at once. Quiet overnight (12:30 am–8 am) so noisy drives can sleep."
        case .overnight: "Uploads 11 pm–8 am, up to 4 files at once, so the home internet stays free during the day."
        case .anyTime: "Uploads whenever the home base is on, up to 4 files at once. Daytime keeps drives quiet overnight."
        }
    }
    /// Hours a day it can upload.
    var hours: Double {
        switch self {
        case .daytime: 16.5
        case .overnight: 9
        case .anyTime: 24
        }
    }
}

/// The backup as the pages show it: `BackupStatus` plus what it's doing now.
struct BackupProgress: Equatable {
    enum Phase: Equatable {
        case running
        case paused
        /// Outside the schedule: "11 pm".
        case waitingForWindow(String)
        /// Google's 750 GB a day is used up.
        case dailyLimit
        /// Everything on the RAID is on Drive.
        case caughtUp
        /// Not running right now, with the last problem.
        case problem(String)
        /// Configured and inside the window, but no run is going right now.
        case idle
    }
    struct Folder: Equatable, Identifiable {
        var name: String
        var included: Bool
        var bytes: Int64?
        /// Why it's left off, when it is: "Too big and changes all the time".
        var note: String?
        var id: String { name }
    }

    var status: BackupStatus
    var phase: Phase
    var bitsPerSecond: Double?
    var schedule: BackupSchedule
    var folders: [Folder]
    /// "gdrive:FlightFormula/RawFootage".
    var remote: String
    var lastProblemAt: Date?

    /// Verified bytes plus bytes already sent in the active batch while running.
    var liveBackedUpBytes: Int64 {
        guard phase == .running else { return status.bytesBackedUp }
        let live = status.bytesBackedUp + max(Int64(0), status.inFlightBytes ?? 0)
        return status.bytesTotal > 0 ? min(status.bytesTotal, live) : live
    }

    /// Bytes sent today including the active batch while running.
    var liveTodayBytes: Int64 {
        guard phase == .running else { return status.bytesToday }
        return status.bytesToday + max(Int64(0), status.inFlightBytes ?? 0)
    }

    var fraction: Double { status.bytesTotal > 0 ? Double(liveBackedUpBytes) / Double(status.bytesTotal) : 0 }
    var todayFraction: Double { Double(liveTodayBytes) / Double(BackupMath.dailyCap) }

    /// What the active upload is doing right now, shown calmly below the file count while running.
    var activityLine: String? {
        guard phase == .running else { return nil }
        if let raw = status.currentFile, !raw.isEmpty {
            let name = raw.contains("/") ? URL(fileURLWithPath: raw).lastPathComponent : raw
            if let inFlight = status.inFlightBytes, inFlight > 0 {
                return "Uploading \(name) · \(VaultWords.size(inFlight)) in flight"
            }
            return "Uploading \(name)"
        }
        if status.filesTotal == 0 { return "Scanning RAID and Google Drive…" }
        if let inFlight = status.inFlightBytes, inFlight > 0 {
            return "Uploading · \(VaultWords.size(inFlight)) in flight"
        }
        return "Starting next batch…"
    }

    /// "about 3 weeks at this speed".
    var eta: String? {
        guard phase != .caughtUp, let bitsPerSecond, bitsPerSecond > 0 else { return nil }
        let days = BackupMath.days(remaining: status.bytesTotal - liveBackedUpBytes, bitsPerSecond: bitsPerSecond, hoursPerDay: schedule.hours)
        return "\(VaultWords.duration(days * 86_400)) at \(phase == .running ? "this" : "the usual") speed"
    }

    /// One line on what it's doing.
    var headline: String {
        switch phase {
        case .running: "Backing up" + (bitsPerSecond.map { " · \(VaultWords.speed($0))" } ?? "")
        // The speed is the last measured; only said while it's moving.
        case .paused: "Paused"
        case .waitingForWindow(let at): "Waiting for \(at)"
        case .dailyLimit: "Google's daily limit reached, carrying on tomorrow"
        case .caughtUp: "Everything is backed up"
        case .problem(let message): message
        case .idle: "Ready to back up"
        }
    }
}

enum BackupMath {
    /// Google lets an account upload 750 GB a day.
    static let dailyCap: Int64 = 750_000_000_000

    /// Days to upload `remaining` at a speed for so many hours a day, never more than the daily cap a day.
    static func days(remaining: Int64, bitsPerSecond: Double, hoursPerDay: Double, cap: Int64 = dailyCap) -> Double {
        guard remaining > 0, bitsPerSecond > 0, hoursPerDay > 0 else { return 0 }
        let perDay = min(Double(cap), bitsPerSecond / 8 * hoursPerDay * 3600)
        return Double(remaining) / perDay
    }
}

@MainActor protocol VaultBackupService: AnyObject {
    func attach(_ model: VaultBackupModel)
    /// Looks for rclone again (after it's installed).
    func checkAgain()
    /// Runs rclone's Google Drive sign-in in the browser.
    func connectDrive()
    func start()
    func setPaused(_ paused: Bool)
    func setSchedule(_ schedule: BackupSchedule)
    /// The rclone remote and folder on Google Drive: "gdrive:FlightFormula/RawFootage".
    func setRemote(_ remote: String)
}

@MainActor final class VaultBackupModel: ObservableObject {
    @Published var setup: BackupSetup = .notSetUp(rclone: nil, driveConnected: false)
    @Published var progress: BackupProgress?
    /// On a Mac that isn't the base: the base's name, and the backup is shown read only.
    @Published var readOnlyFrom: String?
    /// The folder on Google Drive, as typed.
    @Published var remote = ""
    /// What to do next, or what went wrong, in plain words.
    @Published var note: String?
    let service: VaultBackupService

    init(service: VaultBackupService) {
        self.service = service
        service.attach(self)
    }

    /// The app's: the real backup, or the made-up one with `--vault-fixture`.
    static let shared = VaultBackupModel(service: VaultFixtures.isOn ? VaultBackupFixture(VaultBackupFixture.launchScenario) : VaultBackupLive())
}

/// Made-up backups for snapshots and `--vault-fixture`: 4.2 of 13 TB at 42 Mbps.
@MainActor final class VaultBackupFixture: VaultBackupService {
    enum Scenario { case notInstalled, notConnected, running, dailyLimit, paused, onTheBase }
    /// `--vault-fixture-role travel` reads the Studio's backup; `standalone` hasn't set one up.
    @MainActor static var launchScenario: Scenario {
        switch VaultLibrariesFixture.launchRole {
        case .base: .running
        case .travel: .onTheBase
        case .standalone: .notConnected
        }
    }
    private let scenario: Scenario
    private weak var model: VaultBackupModel?
    init(_ scenario: Scenario) { self.scenario = scenario }

    static func progress(_ phase: BackupProgress.Phase, today: Int64 = 512_000_000_000, problem: String? = nil) -> BackupProgress {
        BackupProgress(
            status: BackupStatus(locationId: "loc_googledrivebackup7k2m4q9xw", filesTotal: 948_112, filesBackedUp: 312_480,
                                 bytesTotal: 13_000_000_000_000, bytesBackedUp: 4_200_000_000_000, bytesToday: today,
                                 paused: phase == .paused, running: phase == .running, lastProblem: problem),
            phase: phase, bitsPerSecond: 42e6, schedule: .anyTime,
            folders: [.init(name: "RawFootage", included: true, bytes: 13_000_000_000_000),
                      .init(name: "Final Cut libraries", included: false, bytes: 6_400_000_000_000, note: "Left off: big, and they change all the time"),
                      .init(name: "Exports", included: false, bytes: 2_100_000_000_000, note: "Left off")],
            remote: "gdrive:FlightFormula/RawFootage",
            lastProblemAt: problem == nil ? nil : Date().addingTimeInterval(-9 * 3600))
    }

    func attach(_ model: VaultBackupModel) {
        self.model = model
        switch scenario {
        case .notInstalled: model.setup = .notSetUp(rclone: nil, driveConnected: false)
        case .notConnected: model.setup = .notSetUp(rclone: "1.72.1", driveConnected: false)
        case .running:
            model.setup = .ready
            model.progress = Self.progress(.running, problem: "Google Drive didn't answer for a few minutes at 3:12 am. It tried again at 3:20 and carried on.")
        case .dailyLimit:
            model.setup = .ready
            model.progress = Self.progress(.dailyLimit, today: 742_000_000_000)
        case .paused:
            model.setup = .ready
            model.progress = Self.progress(.paused)
        case .onTheBase:
            model.readOnlyFrom = "Studio"
            model.setup = .ready
            model.progress = Self.progress(.running)
        }
    }

    func checkAgain() {}
    func connectDrive() { model?.setup = .notSetUp(rclone: "1.72.1", driveConnected: true) }
    func start() { model?.setup = .ready; model?.progress = Self.progress(.running) }
    func setPaused(_ paused: Bool) {
        model?.progress?.phase = paused ? .paused : .running
        model?.progress?.status.paused = paused
    }
    func setSchedule(_ schedule: BackupSchedule) { model?.progress?.schedule = schedule }
    func setRemote(_ remote: String) { model?.remote = remote }
}
