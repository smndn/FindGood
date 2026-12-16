import SwiftUI
import AppKit
import FindGoodKit

/// Settings › Backup, for real. On the home base: `HomeBase.shared.backup()` (`DriveBackup`): its status, pause and
/// resume, and the not-set-up steps when rclone or the Drive folder is missing. On any other Mac: the paired base's
/// `GET /v1/backup`, shown read only. FindGood never runs `rclone config` itself; Connect Google Drive opens Terminal
/// with the command on the clipboard.
@MainActor final class VaultBackupLive: VaultBackupService {
    static let scheduleKey = "vault.backup.schedule"

    private weak var model: VaultBackupModel?
    private let link: VaultLink
    private var rcloneVersion: String?
    private var looked = false
    private var polling: Task<Void, Never>?

    init(link: VaultLink = .shared) { self.link = link }

    /// The app's schedule choice. The base's `DriveBackup` takes its schedule when it's made (HomeBase), so a change
    /// here is shown at once and used from the base's next start.
    var schedule: BackupSchedule {
        get { BackupSchedule(rawValue: UserDefaults.standard.string(forKey: Self.scheduleKey) ?? "") ?? .overnight }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: Self.scheduleKey) }
    }

    func attach(_ model: VaultBackupModel) {
        self.model = model
        model.setup = .notSetUp(rclone: nil, driveConnected: false)
        model.remote = HomeBaseSettings.load().driveRemote ?? ""
        refresh()
        polling?.cancel()
        polling = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(20))
                guard let self else { return }
                self.refresh()
            }
        }
    }

    func refresh() {
        Task {
            let settings = HomeBaseSettings.load()
            if settings.isOn {
                model?.readOnlyFrom = nil
                if let backup = await HomeBase.shared.backup() {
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

    /// The pages' backup from the kit's status.
    static func progress(_ status: BackupStatus, schedule: BackupSchedule, kitSchedule: FindGoodKit.BackupSchedule?, remote: String,
                         folders: [String], now: Date = Date()) -> BackupProgress {
        let window = kitSchedule ?? (schedule == .overnight ? .overnight : .anyTime)
        let phase: BackupProgress.Phase
        if status.paused { phase = .paused }
        else if status.filesTotal > 0, status.bytesBackedUp >= status.bytesTotal { phase = .caughtUp }
        else if status.lastProblem?.lowercased().contains("daily limit") == true || status.bytesToday >= BackupConfig.defaultDailyBudgetBytes { phase = .dailyLimit }
        else if !window.isAllowed(at: now) { phase = .waitingForWindow(clock(window.nextWindowStart(after: now))) }
        else { phase = .running }
        var shown = folders.filter { !$0.isEmpty }.map { BackupProgress.Folder(name: $0, included: true, bytes: nil) }
        shown.append(.init(name: "Final Cut libraries", included: false, bytes: nil, note: "Left off: big, and they change all the time"))
        return BackupProgress(status: status, phase: phase, bitsPerSecond: status.bytesPerSecond.map { $0 * 8 }, schedule: schedule,
                              folders: shown, remote: remote, lastProblemAt: status.lastProblem == nil ? nil : status.updated)
    }

    /// "11 pm".
    static func clock(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_AU")
        f.dateFormat = "h a"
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
        var settings = HomeBaseSettings.load()
        let trimmed = remote.trimmingCharacters(in: .whitespacesAndNewlines)
        settings.driveRemote = trimmed.isEmpty ? nil : trimmed
        do { try settings.save() } catch { model?.note = "Couldn't save it: \(error.localizedDescription)"; return }
        model?.remote = trimmed
        refresh()
    }

    func start() {
        let settings = HomeBaseSettings.load()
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
            await HomeBase.shared.stop()
            do { _ = try await HomeBase.shared.start(settings) }
            catch { model?.note = "The home base didn't start: \(error.localizedDescription)" }
            refresh()
        }
    }

    func setPaused(_ paused: Bool) {
        guard model?.readOnlyFrom == nil else { return }
        Task {
            guard let backup = await HomeBase.shared.backup() else { return }
            do {
                try await Task.detached { if paused { try backup.pause() } else { try backup.resume() } }.value
            } catch {
                model?.note = "Couldn't \(paused ? "pause" : "resume") it: \(error.localizedDescription)"
            }
            refresh()
        }
    }

    func setSchedule(_ schedule: BackupSchedule) {
        self.schedule = schedule
        model?.progress?.schedule = schedule
        refresh()
    }
}
