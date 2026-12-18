import SwiftUI
import AppKit
import FindGoodKit

/// Settings › Backup, for real. On the home base: `HomeBase.shared.backup()` (`DriveBackup`): its status, pause and
/// resume, and the not-set-up steps when rclone or the Drive folder is missing. On any other Mac: the paired base's
/// `GET /v1/backup`, shown read only. FindGood never runs `rclone config` itself; Connect Google Drive opens Terminal
/// with the command on the clipboard.
@MainActor final class VaultBackupLive: VaultBackupService {
    /// Where older builds kept the schedule (the app's own defaults); moved into `HomeBaseSettings` once.
    static let scheduleKey = "vault.backup.schedule"

    private weak var model: VaultBackupModel?
    private let link: VaultLink
    private var rcloneVersion: String?
    private var looked = false
    private var polling: Task<Void, Never>?

    private let defaults: UserDefaults
    private let settingsURL: URL
    private let homeBase: HomeBase

    init(link: VaultLink = .shared, defaults: UserDefaults = .standard, settingsURL: URL = HomeBaseSettings.defaultURL, homeBase: HomeBase = .shared) {
        self.link = link; self.defaults = defaults; self.settingsURL = settingsURL; self.homeBase = homeBase
    }

    /// The schedule, as the base's settings keep it (`HomeBaseSettings.backupSchedule`, which `HomeBase.start` gives
    /// the `DriveBackup`).
    var schedule: BackupSchedule { Self.schedule(HomeBaseSettings.load(from: settingsURL).backupSchedule) }

    /// The page's three choices from the kit's: daytime (quiet overnight), overnight, or any time.
    static func schedule(_ kit: FindGoodKit.BackupSchedule) -> BackupSchedule {
        switch kit {
        case .anyTime: .anyTime
        case .daytime: .daytime
        case .window, .range: .overnight
        }
    }

    static func kitSchedule(_ schedule: BackupSchedule) -> FindGoodKit.BackupSchedule {
        switch schedule {
        case .daytime: .daytime
        case .overnight: .overnight
        case .anyTime: .anyTime
        }
    }

    /// A choice an older build kept in the app's defaults goes into the base's settings, once.
    private func moveOldSchedule() {
        guard let old = defaults.string(forKey: Self.scheduleKey) else { return }
        defaults.removeObject(forKey: Self.scheduleKey)
        guard let choice = BackupSchedule(rawValue: old), FileManager.default.fileExists(atPath: settingsURL.path) else { return }
        var settings = HomeBaseSettings.load(from: settingsURL)
        settings.backupSchedule = Self.kitSchedule(choice)
        try? settings.save(to: settingsURL)
    }

    func attach(_ model: VaultBackupModel) {
        self.model = model
        moveOldSchedule()
        model.setup = .notSetUp(rclone: nil, driveConnected: false)
        model.remote = HomeBaseSettings.load(from: settingsURL).driveRemote ?? ""
        refresh()
        polling?.cancel()
        polling = Task { [weak self] in
            while !Task.isCancelled {
                let fast = self?.model?.progress?.phase == .running
                try? await Task.sleep(for: .seconds(fast ? 4 : 20))
                guard let self else { return }
                self.refresh()
            }
        }
    }

    func refresh() {
        Task {
            let settings = HomeBaseSettings.load(from: settingsURL)
            if settings.isOn {
                model?.readOnlyFrom = nil
                if let backup = await homeBase.backup() {
                    let status = await Task.detached { backup.status() }.value
                    model?.setup = .ready
                    model?.progress = Self.progress(status, schedule: schedule, kitSchedule: backup.config.schedule,
                                                    remote: backup.config.remote, folders: backup.config.folders)
                } else {
                    await notSetUp(driveConnected: settings.driveRemote?.isEmpty == false)
                }
            } else if let base = link.base, let client = link.client() {
                model?.readOnlyFrom = base.name
                do {
                    let list = try await client.backup()
                    if let status = list.first {
                        model?.setup = .ready
                        model?.progress = Self.progress(status, schedule: schedule, kitSchedule: nil, remote: "On \(base.name)'s Google Drive", folders: ["RawFootage"])
                    } else {
                        model?.setup = .notSetUp(rclone: nil, driveConnected: false)
                        model?.note = "\(base.name) isn't backing up to Google Drive yet. Set it up there, in Settings › Backup."
                    }
                } catch {
                    model?.note = "Couldn't ask \(base.name) about its backup: \(error.localizedDescription)"
                }
            } else {
                model?.readOnlyFrom = nil
                await notSetUp(driveConnected: false)
            }
        }
    }

    private func notSetUp(driveConnected: Bool) async {
        if !looked || rcloneVersion == nil {
            looked = true
            rcloneVersion = await Self.findRclone()
        }
        model?.progress = nil
        model?.setup = .notSetUp(rclone: rcloneVersion, driveConnected: driveConnected)
    }

    /// rclone's version ("1.72.1") when it's installed; nil when it can't be found. Off the main thread: finding it
    /// can ask the login shell.
    static func findRclone() async -> String? {
        await Task.detached(priority: .utility) { () -> String? in
            guard let url = RcloneRunner.locate() else { return nil }
            let result = try? await RcloneRunner(executableURL: url).run(arguments: ["version"], onProgress: nil)
            let first = result?.stdout.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
            let version = first.split(separator: " ").last.map { String($0).trimmingCharacters(in: CharacterSet(charactersIn: "v")) }
            return version?.isEmpty == false ? version : "installed"
        }.value
    }

    /// The pages' backup from the kit's status. Shows `.running` ("Backing up") only while a run is really going.
    static func progress(_ status: BackupStatus, schedule: BackupSchedule, kitSchedule: FindGoodKit.BackupSchedule?, remote: String,
                         folders: [String], now: Date = Date()) -> BackupProgress {
        let window = kitSchedule ?? Self.kitSchedule(schedule)
        let phase: BackupProgress.Phase
        if status.paused { phase = .paused }
        else if status.running { phase = .running }
        else if status.lastProblem?.lowercased().contains("daily limit") == true || status.bytesToday >= BackupConfig.defaultDailyBudgetBytes { phase = .dailyLimit }
        else if let problem = status.lastProblem, !problem.isEmpty { phase = .problem(problem) }
        else if status.filesTotal > 0, status.bytesBackedUp >= status.bytesTotal { phase = .caughtUp }
        else if !window.isAllowed(at: now) { phase = .waitingForWindow(clock(window.nextWindowStart(after: now))) }
        else { phase = .idle }
        var shown = folders.filter { !$0.isEmpty }.map { BackupProgress.Folder(name: $0, included: true, bytes: nil) }
        shown.append(.init(name: "Final Cut libraries", included: false, bytes: nil, note: "Left off: big, and they change all the time"))
        return BackupProgress(status: status, phase: phase, bitsPerSecond: status.bytesPerSecond.map { $0 * 8 }, schedule: schedule,
                              folders: shown, remote: remote, lastProblemAt: status.lastProblem == nil ? nil : status.updated)
    }

    /// "11 pm" or "12:30 am".
    static func clock(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_AU")
        let minute = Calendar.current.component(.minute, from: date)
        f.dateFormat = minute == 0 ? "h a" : "h:mm a"
        return f.string(from: date).lowercased()
    }

    // MARK: What the page asks

    func checkAgain() {
        looked = false
        rcloneVersion = nil
        refresh()
    }

    func connectDrive() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString("rclone config", forType: .string)
        NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app"))
        model?.note = "In Terminal, paste rclone config (it's copied) and make a Google Drive remote named gdrive. Then type its folder below, like gdrive:FlightFormula/RawFootage."
    }

    func setRemote(_ remote: String) {
        var settings = HomeBaseSettings.load(from: settingsURL)
        let trimmed = remote.trimmingCharacters(in: .whitespacesAndNewlines)
        settings.driveRemote = trimmed.isEmpty ? nil : trimmed
        do { try settings.save(to: settingsURL) } catch { model?.note = "Couldn't save it: \(error.localizedDescription)"; return }
        model?.remote = trimmed
        // A running base backs up to the new folder at once (or stops backing up when it's cleared).
        Task {
            if settings.isOn, await homeBase.status().running, await homeBase.backup()?.config.remote != settings.driveRemote {
                do { _ = try await homeBase.start(settings) }
                catch { model?.note = "The home base didn't start again with the new Drive folder: \(error.localizedDescription)" }
            }
            refresh()
        }
    }

    func start() {
        let settings = HomeBaseSettings.load(from: settingsURL)
        guard settings.isOn else {
            model?.note = "The backup runs on the home base. Turn on This Mac is the home base in Settings › Home base, there."
            return
        }
        guard settings.masterRoot?.isEmpty == false else {
            model?.note = "Choose the RAID's RawFootage folder first, in Settings › Home base."
            return
        }
        guard settings.driveRemote?.isEmpty == false else {
            model?.note = "Type the folder on Google Drive first, like gdrive:FlightFormula/RawFootage."
            return
        }
        Task {
            let currentBackup = await homeBase.backup()
            let isRunning = await homeBase.status().running
            let needsRestart = !isRunning
                || currentBackup?.config.remote != settings.driveRemote
                || currentBackup?.config.schedule != settings.backupSchedule
            if needsRestart {
                await homeBase.stop()
                do { _ = try await homeBase.start(settings) }
                catch { model?.note = "The home base didn't start: \(error.localizedDescription)"; refresh(); return }
            }
            if let backup = await homeBase.backup(), backup.status().paused {
                try? await Task.detached { try backup.resume() }.value
            }
            await homeBase.nudgeBackup()
            if !settings.backupSchedule.isAllowed(at: Date()) {
                model?.note = "Backup is ready. Uploads start at \(Self.clock(settings.backupSchedule.nextWindowStart(after: Date()))), or switch When to Any time."
            }
            refresh()
        }
    }

    func setPaused(_ paused: Bool) {
        guard model?.readOnlyFrom == nil else { return }
        Task {
            guard let backup = await homeBase.backup() else { return }
            do {
                try await Task.detached { if paused { try backup.pause() } else { try backup.resume() } }.value
                if !paused { await homeBase.nudgeBackup() }
            } catch {
                model?.note = "Couldn't \(paused ? "pause" : "resume") it: \(error.localizedDescription)"
            }
            refresh()
        }
    }

    /// Saves the schedule in the base's settings. On a running base the backup takes it at once: `HomeBase` makes the
    /// `DriveBackup` with its schedule, so the base restarts (uploads in flight carry on where they stopped).
    func setSchedule(_ schedule: BackupSchedule) {
        guard model?.readOnlyFrom == nil else { return }
        var settings = HomeBaseSettings.load(from: settingsURL)
        settings.backupSchedule = Self.kitSchedule(schedule)
        do { try settings.save(to: settingsURL) } catch { model?.note = "Couldn't save it: \(error.localizedDescription)"; return }
        model?.progress?.schedule = schedule
        Task {
            if settings.isOn, await homeBase.status().running, await homeBase.backup()?.config.schedule != settings.backupSchedule {
                do { _ = try await homeBase.start(settings) }
                catch { model?.note = "The home base didn't start again with the new hours: \(error.localizedDescription)" }
            }
            refresh()
        }
    }
}
