import Foundation
import Darwin

/// Settings for backing up master folders to a plain Google Drive mirror via rclone.
public struct BackupConfig: Codable, Equatable, Sendable {
    /// Default rolling 24-hour budget: 700 GB (safely below Google Drive's 750 GB daily cap).
    public static let defaultDailyBudgetBytes: Int64 = 700_000_000_000
    /// Default per-batch byte target: 4 GB (after filling all parallel transfer slots).
    public static let defaultBatchMaxBytes: Int64 = 4_000_000_000
    /// Default parallel file transfers for `rclone copy` (4 streams saturate ~50+ Mbps even when Google throttles single streams).
    public static let defaultTransfers: Int = 4

    public var masterRoot: URL
    /// rclone destination, e.g. `gdrive:FlightFormula` (or a local directory path in tests).
    public var remote: String
    /// Folders under `masterRoot` to mirror. Default: `["RawFootage"]`.
    public var folders: [String]
    /// Permanent `VaultLocation.id` for this Google Drive backup location (`loc_…`).
    public var locationId: String?
    /// Rolling 24-hour byte budget. Default: 700 GB.
    public var dailyBudgetBytes: Int64
    /// Allowed upload hours. Default: 23:00–08:00 overnight.
    public var schedule: BackupSchedule
    /// Optional rclone `--bwlimit` value, e.g. `"4M"` or `"4000k"`.
    public var bandwidthLimit: String?
    /// Maximum files passed to each `rclone copy` batch.
    public var batchSize: Int
    /// Maximum bytes grouped into one `rclone copy` batch once all parallel transfer slots are filled.
    public var batchMaxBytes: Int64
    /// Number of simultaneous files `rclone copy` uploads in parallel (`--transfers`).
    public var transfers: Int
    /// Re-send files flagged by the planner as already existing on Drive with different content.
    /// Off by default: different remote files are reported plainly and never overwritten unasked.
    public var allowOverwrite: Bool

    public init(
        masterRoot: URL,
        remote: String,
        folders: [String] = ["RawFootage"],
        locationId: String? = nil,
        dailyBudgetBytes: Int64 = BackupConfig.defaultDailyBudgetBytes,
        schedule: BackupSchedule = .overnight,
        bandwidthLimit: String? = nil,
        batchSize: Int = 10,
        batchMaxBytes: Int64 = BackupConfig.defaultBatchMaxBytes,
        transfers: Int = BackupConfig.defaultTransfers,
        allowOverwrite: Bool = false
    ) {
        self.masterRoot = masterRoot.standardizedFileURL
        self.remote = remote
        self.folders = folders.isEmpty ? [""] : folders
        self.locationId = locationId
        self.dailyBudgetBytes = max(1, dailyBudgetBytes)
        self.schedule = schedule
        self.bandwidthLimit = bandwidthLimit
        self.batchSize = max(1, batchSize)
        self.batchMaxBytes = max(1, batchMaxBytes)
        self.transfers = min(8, max(1, transfers))
        self.allowOverwrite = allowOverwrite
    }
}

/// Verified `ClipLocation` for a FindGood clip (`BackupCatalogue` saves it onto the record).
public struct VerifiedClipBackup: Equatable, Sendable {
    public var clipId: String
    public var relativePath: String
    public var location: ClipLocation

    public init(clipId: String, relativePath: String, location: ClipLocation) {
        self.clipId = clipId
        self.relativePath = relativePath
        self.location = location
    }
}

/// Outcome of one `DriveBackup.run(...)` call.
public struct BackupRunResult: Equatable, Sendable {
    public enum StopReason: String, Codable, Equatable, Sendable {
        case completed
        case dryRun
        case paused
        case outsideSchedule
        case budgetReached
        case uploadLimitReached
        case cancelled
        case completedWithProblems
        case alreadyRunning
    }

    public var stopReason: StopReason
    public var message: String
    public var status: BackupStatus
    public var plan: BackupPlan
    /// Files newly verified during this run (clips and non-clips alike).
    public var verifiedFiles: [String]
    /// Verified `ClipLocation` records for matched FindGood clips (the `catalogue` has already saved them when there is one).
    public var verifiedClipLocations: [VerifiedClipBackup]
    /// Files where the remote SHA-256 did not match the master copy (reported plainly, never deleted).
    public var mismatches: [BackupPlanItem]
    /// Files skipped because they already exist remotely with different content and `allowOverwrite` is false.
    public var skippedOverwrites: [BackupPlanItem]
    /// Files that failed to upload or verify during this run.
    public var failedFiles: [(path: String, problem: String)]
    /// With `.budgetReached`: when the rolling 24-hour budget has room for the next file again.
    public var budgetFreesAt: Date? = nil

    public static func == (lhs: BackupRunResult, rhs: BackupRunResult) -> Bool {
        lhs.stopReason == rhs.stopReason
            && lhs.message == rhs.message
            && lhs.status == rhs.status
            && lhs.plan == rhs.plan
            && lhs.verifiedFiles == rhs.verifiedFiles
            && lhs.verifiedClipLocations == rhs.verifiedClipLocations
            && lhs.mismatches == rhs.mismatches
            && lhs.skippedOverwrites == rhs.skippedOverwrites
            && lhs.failedFiles.count == rhs.failedFiles.count
            && zip(lhs.failedFiles, rhs.failedFiles).allSatisfy { $0.path == $1.path && $0.problem == $1.problem }
            && lhs.budgetFreesAt == rhs.budgetFreesAt
    }
}

/// Live events emitted while `DriveBackup.run(...)` is working.
public enum BackupEvent: Sendable {
    case planned(BackupPlan)
    case batchStarted(files: [String], bytes: Int64)
    case progress(RcloneProgress)
    case verified(relativePath: String, bytes: Int64, clipId: String?)
    case hashMismatch(relativePath: String, message: String)
    case skippedOverwrite(relativePath: String, reason: BackupPlanItem.Reason)
    case failed(relativePath: String, message: String)
    case stopped(BackupRunResult.StopReason, String)
}

/// Manages planning, scheduled budgeted uploads, SHA-256 verification, pause/resume, and status
/// for FindGood's plain Google Drive mirror. Its ledger, plan and status live in the home base's state folder
/// (`BackupLedgerStore.locate`), never on the master.
public final class DriveBackup: @unchecked Sendable {
    public let config: BackupConfig
    public let runner: any RcloneRunning
    public let store: BackupLedgerStore
    /// The Drive location's id (`loc_…`): the config's, else the one kept for this master and remote.
    public let locationId: String
    public let calendar: Calendar
    public let clock: @Sendable () -> Date
    /// The libraries whose catalogues hear what each run verified (`BackupCatalogue`); nil leaves them alone.
    public let catalogue: BackupCatalogue?

    private let lock = NSLock()
    private var cachedStatus: BackupStatus
    private var liveBytesPerSecond: Double?
    private var liveInFlightBytes: Int64?
    private var liveCurrentFile: String?
    private var lastLiveStatusSave: Date?
    private var activeTask: Task<Void, Never>?
    private var pauseRequested = false
    private var runningLocally = false

    /// `stateFolder`: the home base's (`VaultServer.defaultStateFolder`); the ledger goes in its `backup/<location id>/`.
    public init(
        config: BackupConfig,
        runner: any RcloneRunning,
        stateFolder: URL = VaultServer.defaultStateFolder,
        catalogue: BackupCatalogue? = nil,
        calendar: Calendar = .current,
        clock: @Sendable @escaping () -> Date = { Date() }
    ) {
        self.config = config
        self.runner = runner
        self.catalogue = catalogue
        let located = BackupLedgerStore.locate(masterRoot: config.masterRoot, remote: config.remote.isEmpty ? nil : config.remote,
                                               locationId: config.locationId, stateFolder: stateFolder)
        self.store = located.store
        self.locationId = located.locationId
        self.calendar = calendar
        self.clock = clock

        let now = clock()
        let ledger = store.loadLedger()
        let locationId = located.locationId
        let held = store.isRunLockHeld()
        if var persisted = store.loadStatus() {
            persisted.locationId = locationId
            persisted.running = held
            if let ledger {
                persisted.paused = ledger.paused
                persisted.bytesToday = ledger.bytesSent(before: now)
            }
            self.cachedStatus = persisted
        } else {
            self.cachedStatus = BackupStatus(
                locationId: locationId,
                bytesToday: ledger?.bytesSent(before: now) ?? 0,
                paused: ledger?.paused ?? false,
                running: held,
                lastProblem: ledger?.lastProblem,
                updated: now,
                bytesPerSecond: ledger?.measuredBytesPerSecond
            )
        }
        self.pauseRequested = ledger?.paused ?? false
    }

    /// True only while a backup run is genuinely in progress for this Drive location (in this process or another).
    public var isRunning: Bool {
        lock.withLock { runningLocally } || store.isRunLockHeld()
    }

    /// Current backup status (totals, backed up, bytes today, paused, last problem, speed & ETA).
    /// Synchronous so it satisfies both sync and async `BackupReporting` protocol conformances.
    public func status() -> BackupStatus {
        let now = clock()
        let ledger = store.loadLedger()
        let plan = store.loadPlan()
        lock.lock()
        let liveSpeed = liveBytesPerSecond
        let inFlight = liveInFlightBytes
        let currentFile = liveCurrentFile
        let runningNow = runningLocally
        var current = cachedStatus
        lock.unlock()
        let externalRunning = !runningNow && store.isRunLockHeld()
        current.running = runningNow || externalRunning
        if externalRunning, let persisted = store.loadStatus() {
            current.inFlightBytes = persisted.inFlightBytes
            current.currentFile = persisted.currentFile
            if let s = persisted.bytesPerSecond, s > 0 { current.bytesPerSecond = s }
        } else if runningNow {
            current.inFlightBytes = inFlight
            current.currentFile = currentFile
        } else {
            current.inFlightBytes = nil
            current.currentFile = nil
        }

        if let ledger {
            current.locationId = locationId
            current.paused = ledger.paused
            current.bytesToday = ledger.bytesSent(before: now)
            current.lastProblem = ledger.lastProblem
            if let plan {
                let (filesDone, bytesDone) = Self.countBackedUp(plan: plan, ledger: ledger)
                current.filesTotal = plan.totalFiles
                current.bytesTotal = plan.totalBytes
                current.filesBackedUp = filesDone
                current.bytesBackedUp = bytesDone
            }
            let speed = liveSpeed ?? (externalRunning ? current.bytesPerSecond : nil) ?? ledger.measuredBytesPerSecond
            current.bytesPerSecond = speed
            let effectiveBackedUp = min(current.bytesTotal, current.bytesBackedUp + max(Int64(0), current.inFlightBytes ?? 0))
            let remaining = max(Int64(0), current.bytesTotal - effectiveBackedUp)
            if remaining == 0 && current.filesTotal > 0 {
                current.estimatedSecondsRemaining = 0
            } else if let speed, speed > 0 {
                current.estimatedSecondsRemaining = Double(remaining) / speed
            } else {
                current.estimatedSecondsRemaining = nil
            }
        }
        return current
    }

    /// Pauses backup, persists the paused state, and cancels any in-flight rclone transfer cleanly.
    public func pause() throws {
        let now = clock()
        let updated = try store.withLock { () -> BackupStatus in
            var ledger = loadOrCreateLedger(now: now)
            ledger.paused = true
            ledger.updatedAt = now
            try store.saveLedger(ledger)
            return rebuildAndSaveStatus(ledger: ledger, plan: store.loadPlan(), now: now, alreadyLocked: true)
        }

        lock.lock()
        pauseRequested = true
        cachedStatus = updated
        let running = activeTask
        lock.unlock()
        running?.cancel()
    }

    /// Resumes backup after a pause, keeping all progress recorded in the ledger.
    public func resume() throws {
        let now = clock()
        let updated = try store.withLock { () -> BackupStatus in
            var ledger = loadOrCreateLedger(now: now)
            ledger.paused = false
            if ledger.lastProblem == "Paused" {
                ledger.lastProblem = nil
            }
            ledger.updatedAt = now
            try store.saveLedger(ledger)
            return rebuildAndSaveStatus(ledger: ledger, plan: store.loadPlan(), now: now, alreadyLocked: true)
        }

        lock.lock()
        pauseRequested = false
        cachedStatus = updated
        lock.unlock()
    }

    /// Returns verified `ClipLocation` entries for any of `clips` whose bytes are verified in the ledger.
    public func verifiedClipLocations(for clips: [ClipRecord]) -> [VerifiedClipBackup] {
        guard let ledger = store.loadLedger() else { return [] }
        let lookup = Self.buildClipLookup(clips: clips, folders: config.folders)
        var out: [VerifiedClipBackup] = []
        var seenClips = Set<String>()
        for (path, entry) in ledger.entries where entry.isVerified {
            guard let clip = lookup[path], seenClips.insert(clip.id).inserted else { continue }
            let location = entry.clipLocation ?? ClipLocation(
                at: ledger.locationId,
                path: nil,
                role: .original,
                sha256: entry.localSha256,
                bytes: entry.bytes,
                verified: entry.verifiedAt,
                remoteId: entry.remoteId
            )
            out.append(VerifiedClipBackup(clipId: clip.id, relativePath: path, location: location))
        }
        return out.sorted { $0.relativePath < $1.relativePath }
    }

    /// Builds and persists a fresh backup plan comparing master folders against the remote.
    public func plan() async throws -> BackupPlan {
        let planner = BackupPlanner(
            masterRoot: config.masterRoot,
            remote: config.remote,
            folders: config.folders,
            runner: runner,
            store: store,
            clock: clock
        )
        let plan = try await planner.buildPlan(locationId: locationId)
        let now = clock()
        let ledger = loadOrCreateLedger(now: now)
        let updated = rebuildAndSaveStatus(ledger: ledger, plan: plan, now: now)
        lock.withLock { cachedStatus = updated }
        return plan
    }

    /// Runs a backup pass: plans (unless an existing plan is provided), uploads in batches with `rclone copy`,
    /// respects daily budget, schedule, pause/resume, and Google's upload limits, and verifies every file by SHA-256.
    /// Then (not on a dry run) the `catalogue`'s libraries get the Drive location and every verified clip's copy there.
    public func run(
        clips: [ClipRecord] = [],
        existingPlan: BackupPlan? = nil,
        dryRun: Bool = false,
        onEvent: (@Sendable (BackupEvent) -> Void)? = nil
    ) async throws -> BackupRunResult {
        var runLock: BackupLedgerStore.RunLock?
        if !dryRun {
            guard let acquired = try store.tryAcquireRunLock() else {
                let msg = "A backup to this Google Drive folder is already running."
                let st = status()
                let fallbackPlan = existingPlan ?? store.loadPlan() ?? BackupPlan(
                    masterRoot: config.masterRoot.path,
                    remote: config.remote,
                    folders: config.folders,
                    totalFiles: st.filesTotal,
                    totalBytes: st.bytesTotal,
                    alreadyBackedUpFiles: st.filesBackedUp,
                    alreadyBackedUpBytes: st.bytesBackedUp,
                    items: []
                )
                onEvent?(.stopped(.alreadyRunning, msg))
                return BackupRunResult(
                    stopReason: .alreadyRunning,
                    message: msg,
                    status: st,
                    plan: fallbackPlan,
                    verifiedFiles: [],
                    verifiedClipLocations: [],
                    mismatches: [],
                    skippedOverwrites: [],
                    failedFiles: []
                )
            }
            runLock = acquired
            lock.withLock {
                runningLocally = true
                cachedStatus.running = true
            }
        }
        defer {
            if let runLock {
                lock.withLock {
                    runningLocally = false
                    cachedStatus.running = false
                }
                runLock.release()
                if var persisted = store.loadStatus(), persisted.running {
                    persisted.running = false
                    try? store.saveStatus(persisted)
                }
            }
        }

        var result = try await pass(clips: clips, existingPlan: existingPlan, dryRun: dryRun, onEvent: onEvent)
        if !dryRun, let catalogue {
            do {
                try catalogue.record(self)
            } catch {
                result.message += " The catalogue couldn't be updated: \((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)"
            }
        }
        result.status.running = false
        return result
    }

    /// Records a plain-English problem on the ledger and status when a run fails before reaching the upload loop.
    internal func recordProblem(_ message: String) {
        let now = clock()
        let updated: BackupStatus? = try? store.withLock {
            var ledger = loadOrCreateLedger(now: now)
            ledger.lastProblem = message
            ledger.updatedAt = now
            try store.saveLedger(ledger)
            return rebuildAndSaveStatus(ledger: ledger, plan: store.loadPlan(), now: now, alreadyLocked: true)
        }
        if let updated {
            lock.withLock { cachedStatus = updated }
        }
    }

    private func pass(
        clips: [ClipRecord],
        existingPlan: BackupPlan?,
        dryRun: Bool,
        onEvent: (@Sendable (BackupEvent) -> Void)?
    ) async throws -> BackupRunResult {
        let startNow = clock()
        var ledger = loadOrCreateLedger(now: startNow)

        let activePlan: BackupPlan
        if let existingPlan {
            activePlan = existingPlan
        } else {
            activePlan = try await plan()
            ledger = loadOrCreateLedger(now: clock())
        }
        onEvent?(.planned(activePlan))

        let clipLookup = Self.buildClipLookup(clips: clips, folders: config.folders)

        // Separate mismatches and overwrite-protected items from clean missing items.
        var mismatches: [BackupPlanItem] = []
        var skippedOverwrites: [BackupPlanItem] = []
        var queue: [BackupPlanItem] = []

        for item in activePlan.items {
            if item.requiresOverwriteApproval && !config.allowOverwrite {
                skippedOverwrites.append(item)
                if item.reason == .hashMismatch {
                    mismatches.append(item)
                    let msg = "File on Google Drive doesn't match the master copy (different checksum): \(item.relativePath)"
                    onEvent?(.hashMismatch(relativePath: item.relativePath, message: msg))
                } else {
                    onEvent?(.skippedOverwrite(relativePath: item.relativePath, reason: item.reason))
                }
            } else {
                queue.append(item)
            }
        }

        if dryRun {
            let st = rebuildAndSaveStatus(ledger: ledger, plan: activePlan, now: clock())
            let msg = queue.isEmpty
                ? "Dry run: nothing new to upload."
                : "Dry run: \(queue.count) file\(queue.count == 1 ? "" : "s") (\(ByteCountFormatter.string(fromByteCount: queue.reduce(0) { $0 + $1.bytes }, countStyle: .file))) ready to upload."
            onEvent?(.stopped(.dryRun, msg))
            return BackupRunResult(
                stopReason: .dryRun,
                message: msg,
                status: st,
                plan: activePlan,
                verifiedFiles: [],
                verifiedClipLocations: [],
                mismatches: mismatches,
                skippedOverwrites: skippedOverwrites,
                failedFiles: []
            )
        }

        var verifiedFiles: [String] = []
        var verifiedClips: [VerifiedClipBackup] = []
        var failedFiles: [(path: String, problem: String)] = []

        var index = 0
        while index < queue.count {
            let now = clock()
            // Reload paused flag from disk so an external `findgood backup pause` takes effect between batches.
            syncPauseFromDisk(&ledger)
            if isPaused(ledger: ledger) {
                let st = rebuildAndSaveStatus(ledger: ledger, plan: activePlan, now: now)
                onEvent?(.stopped(.paused, "Paused"))
                return BackupRunResult(
                    stopReason: .paused,
                    message: "Paused",
                    status: st,
                    plan: activePlan,
                    verifiedFiles: verifiedFiles,
                    verifiedClipLocations: verifiedClips,
                    mismatches: mismatches,
                    skippedOverwrites: skippedOverwrites,
                    failedFiles: failedFiles
                )
            }

            if Task.isCancelled {
                let st = rebuildAndSaveStatus(ledger: ledger, plan: activePlan, now: now)
                onEvent?(.stopped(.cancelled, "Stopped; completed files are kept."))
                return BackupRunResult(
                    stopReason: .cancelled,
                    message: "Stopped; completed files are kept.",
                    status: st,
                    plan: activePlan,
                    verifiedFiles: verifiedFiles,
                    verifiedClipLocations: verifiedClips,
                    mismatches: mismatches,
                    skippedOverwrites: skippedOverwrites,
                    failedFiles: failedFiles
                )
            }

            // Check Google Drive daily-limit cooldown.
            if let until = ledger.limitCooldownUntil {
                if now < until {
                    let msg = "Google's daily limit reached, carrying on tomorrow"
                    ledger.lastProblem = msg
                    try saveLedgerPreservingPause(&ledger)
                    let st = rebuildAndSaveStatus(ledger: ledger, plan: activePlan, now: now)
                    onEvent?(.stopped(.uploadLimitReached, msg))
                    return BackupRunResult(
                        stopReason: .uploadLimitReached,
                        message: msg,
                        status: st,
                        plan: activePlan,
                        verifiedFiles: verifiedFiles,
                        verifiedClipLocations: verifiedClips,
                        mismatches: mismatches,
                        skippedOverwrites: skippedOverwrites,
                        failedFiles: failedFiles
                    )
                } else {
                    ledger.limitCooldownUntil = nil
                    if ledger.lastProblem == "Google's daily limit reached, carrying on tomorrow" {
                        ledger.lastProblem = nil
                    }
                }
            }

            // Check schedule window.
            if !config.schedule.isAllowed(at: now, calendar: calendar) {
                let msg = "Outside backup hours (runs \(config.schedule.plainDescription))"
                let st = rebuildAndSaveStatus(ledger: ledger, plan: activePlan, now: now)
                onEvent?(.stopped(.outsideSchedule, msg))
                return BackupRunResult(
                    stopReason: .outsideSchedule,
                    message: msg,
                    status: st,
                    plan: activePlan,
                    verifiedFiles: verifiedFiles,
                    verifiedClipLocations: verifiedClips,
                    mismatches: mismatches,
                    skippedOverwrites: skippedOverwrites,
                    failedFiles: failedFiles
                )
            }

            // Check rolling 24-hour byte budget.
            let bytesToday = ledger.bytesSent(before: now)
            let remainingBudget = max(Int64(0), config.dailyBudgetBytes - bytesToday)
            let nextItem = queue[index]

            // Skip items already verified in the ledger (e.g. resuming after a pause).
            if let existing = ledger.entries[nextItem.relativePath], existing.isVerified, existing.bytes == nextItem.bytes,
               !nextItem.requiresOverwriteApproval {
                index += 1
                continue
            }

            // Reject filenames containing line breaks that would split `--files-from-raw` entries.
            if nextItem.relativePath.contains("\n") || nextItem.relativePath.contains("\r") {
                let msg = "File name contains a line break and can't be sent in a batch list: \(nextItem.relativePath)"
                failedFiles.append((nextItem.relativePath, msg))
                ledger.lastProblem = msg
                ledger.entries[nextItem.relativePath] = BackupLedgerEntry(
                    relativePath: nextItem.relativePath,
                    bytes: nextItem.bytes,
                    state: .failed,
                    problem: msg,
                    updatedAt: now
                )
                try saveLedgerPreservingPause(&ledger)
                onEvent?(.failed(relativePath: nextItem.relativePath, message: msg))
                index += 1
                continue
            }

            if nextItem.bytes > remainingBudget {
                if bytesToday == 0 && nextItem.bytes > config.dailyBudgetBytes {
                    let msg = "File is larger than the daily backup budget: \(nextItem.relativePath)"
                    failedFiles.append((nextItem.relativePath, msg))
                    ledger.lastProblem = msg
                    ledger.entries[nextItem.relativePath] = BackupLedgerEntry(
                        relativePath: nextItem.relativePath,
                        bytes: nextItem.bytes,
                        state: .failed,
                        problem: msg,
                        updatedAt: now
                    )
                    try saveLedgerPreservingPause(&ledger)
                    onEvent?(.failed(relativePath: nextItem.relativePath, message: msg))
                    index += 1
                    continue
                }
                let msg = "Daily backup budget reached, carrying on in the next window"
                let st = rebuildAndSaveStatus(ledger: ledger, plan: activePlan, now: now)
                onEvent?(.stopped(.budgetReached, msg))
                return BackupRunResult(
                    stopReason: .budgetReached,
                    message: msg,
                    status: st,
                    plan: activePlan,
                    verifiedFiles: verifiedFiles,
                    verifiedClipLocations: verifiedClips,
                    mismatches: mismatches,
                    skippedOverwrites: skippedOverwrites,
                    failedFiles: failedFiles,
                    budgetFreesAt: ledger.budgetRoom(for: nextItem.bytes, budget: config.dailyBudgetBytes, now: now)
                )
            }

            // Assemble the next batch fitting within batchSize, remainingBudget, and batchMaxBytes.
            // Always fill at least `minFiles` (up to `transfers`) so large clips still upload in parallel.
            var batch: [BackupPlanItem] = []
            var batchBytes: Int64 = 0
            let minFiles = min(config.transfers, config.batchSize)
            while index < queue.count && batch.count < config.batchSize {
                let candidate = queue[index]
                if let existing = ledger.entries[candidate.relativePath], existing.isVerified, existing.bytes == candidate.bytes,
                   !candidate.requiresOverwriteApproval {
                    index += 1
                    continue
                }
                if candidate.relativePath.contains("\n") || candidate.relativePath.contains("\r") {
                    break
                }
                if !batch.isEmpty && batchBytes + candidate.bytes > remainingBudget {
                    break
                }
                if batch.count >= minFiles && batchBytes + candidate.bytes > config.batchMaxBytes {
                    break
                }
                batch.append(candidate)
                batchBytes += candidate.bytes
                index += 1
            }
            guard !batch.isEmpty else { continue }

            onEvent?(.batchStarted(files: batch.map(\.relativePath), bytes: batchBytes))
            let batchStart = clock()
            let progressBox = ProgressBox()
            let copyResult: RcloneRunResult
            do {
                copyResult = try await copyBatch(batch, progressBox: progressBox, onEvent: onEvent)
            } catch is CancellationError {
                let nowCancel = clock()
                clearLiveSpeed()
                let cancelDuration = max(0.001, nowCancel.timeIntervalSince(batchStart))
                if let p = progressBox.latest, p.bytesTransferred > 0 {
                    let duration = p.bytesPerSecond > 0 ? Double(p.bytesTransferred) / p.bytesPerSecond : cancelDuration
                    ledger.recordTransfer(bytes: p.bytesTransferred, durationSeconds: duration, at: nowCancel)
                    try? saveLedgerPreservingPause(&ledger)
                } else {
                    syncPauseFromDisk(&ledger)
                }
                if isPaused(ledger: ledger) {
                    let st = rebuildAndSaveStatus(ledger: ledger, plan: activePlan, now: nowCancel)
                    onEvent?(.stopped(.paused, "Paused"))
                    return BackupRunResult(
                        stopReason: .paused,
                        message: "Paused",
                        status: st,
                        plan: activePlan,
                        verifiedFiles: verifiedFiles,
                        verifiedClipLocations: verifiedClips,
                        mismatches: mismatches,
                        skippedOverwrites: skippedOverwrites,
                        failedFiles: failedFiles
                    )
                }
                if !config.schedule.isAllowed(at: nowCancel, calendar: calendar) {
                    let msg = "Outside backup hours (runs \(config.schedule.plainDescription))"
                    let st = rebuildAndSaveStatus(ledger: ledger, plan: activePlan, now: nowCancel)
                    onEvent?(.stopped(.outsideSchedule, msg))
                    return BackupRunResult(
                        stopReason: .outsideSchedule,
                        message: msg,
                        status: st,
                        plan: activePlan,
                        verifiedFiles: verifiedFiles,
                        verifiedClipLocations: verifiedClips,
                        mismatches: mismatches,
                        skippedOverwrites: skippedOverwrites,
                        failedFiles: failedFiles
                    )
                }
                let st = rebuildAndSaveStatus(ledger: ledger, plan: activePlan, now: nowCancel)
                onEvent?(.stopped(.cancelled, "Stopped; completed files are kept."))
                return BackupRunResult(
                    stopReason: .cancelled,
                    message: "Stopped; completed files are kept.",
                    status: st,
                    plan: activePlan,
                    verifiedFiles: verifiedFiles,
                    verifiedClipLocations: verifiedClips,
                    mismatches: mismatches,
                    skippedOverwrites: skippedOverwrites,
                    failedFiles: failedFiles
                )
            }

            let batchEnd = clock()
            let batchDuration = max(0.001, batchEnd.timeIntervalSince(batchStart))
            clearLiveSpeed()

            let reportedProgress = Self.bestProgress(result: copyResult.lastProgress, streamed: progressBox.latest)
            let reportedBytes = max(Int64(0), reportedProgress?.bytesTransferred ?? 0)

            if copyResult.uploadLimitHit {
                let msg = "Google's daily limit reached, carrying on tomorrow"
                if reportedBytes > 0 {
                    let duration = (reportedProgress?.bytesPerSecond ?? 0) > 0
                        ? Double(reportedBytes) / (reportedProgress!.bytesPerSecond)
                        : batchDuration
                    ledger.recordTransfer(bytes: reportedBytes, durationSeconds: duration, at: batchEnd)
                }
                ledger.limitCooldownUntil = batchEnd.addingTimeInterval(24 * 3600)
                ledger.lastProblem = msg
                try saveLedgerPreservingPause(&ledger)
                let st = rebuildAndSaveStatus(ledger: ledger, plan: activePlan, now: batchEnd)
                onEvent?(.stopped(.uploadLimitReached, msg))
                return BackupRunResult(
                    stopReason: .uploadLimitReached,
                    message: msg,
                    status: st,
                    plan: activePlan,
                    verifiedFiles: verifiedFiles,
                    verifiedClipLocations: verifiedClips,
                    mismatches: mismatches,
                    skippedOverwrites: skippedOverwrites,
                    failedFiles: failedFiles
                )
            }

            let copyFailureMessage: String?
            if copyResult.exitStatus != 0 {
                let detail = RcloneRunner.summarizeError(stderr: copyResult.stderr)
                copyFailureMessage = detail.isEmpty ? "rclone copy failed (exit \(copyResult.exitStatus))." : detail
            } else {
                copyFailureMessage = nil
            }

            // Verify every file in the batch against Drive's own SHA-256 (even on non-zero copy exit,
            // so files that already landed on Drive are verified and kept instead of discarded).
            let totalBatchBytes = max(Int64(1), batchBytes)
            var verifiedBytesInBatch: Int64 = 0
            for item in batch {
                let verifyNow = clock()
                let localURL: URL
                let currentBytes: Int64
                let localSha: String
                do {
                    localURL = try VaultPath.file(item.relativePath, under: config.masterRoot)
                    let current = try Self.statRegularFile(at: localURL)
                    currentBytes = current.bytes
                    let metadataChanged = current.bytes != item.bytes
                        || abs(current.modified.timeIntervalSince1970 - item.modified.timeIntervalSince1970) >= 0.001
                    if metadataChanged {
                        ledger.localHashes.removeValue(forKey: item.relativePath)
                    }
                    localSha = try ledger.cachedOrComputeHash(
                        relativePath: item.relativePath,
                        fileURL: localURL,
                        byteSize: current.bytes,
                        modified: current.modified
                    )
                } catch {
                    let msg = "Couldn't read local file to verify checksum: \(item.relativePath)"
                    failedFiles.append((item.relativePath, msg))
                    ledger.lastProblem = msg
                    ledger.entries[item.relativePath] = BackupLedgerEntry(
                        relativePath: item.relativePath,
                        bytes: item.bytes,
                        state: .failed,
                        problem: msg,
                        updatedAt: verifyNow
                    )
                    onEvent?(.failed(relativePath: item.relativePath, message: msg))
                    continue
                }

                let remoteItem: RcloneListItem?
                do {
                    remoteItem = try await runner.listFile(remote: config.remote, relativePath: item.relativePath)
                } catch BackupError.uploadLimitReached {
                    let msg = "Google's daily limit reached, carrying on tomorrow"
                    let uncounted = max(Int64(0), reportedBytes - verifiedBytesInBatch)
                    if uncounted > 0 {
                        let duration = (reportedProgress?.bytesPerSecond ?? 0) > 0
                            ? Double(uncounted) / (reportedProgress!.bytesPerSecond)
                            : batchDuration
                        ledger.recordTransfer(bytes: uncounted, durationSeconds: duration, at: verifyNow)
                    }
                    ledger.limitCooldownUntil = verifyNow.addingTimeInterval(24 * 3600)
                    ledger.lastProblem = msg
                    try saveLedgerPreservingPause(&ledger)
                    let st = rebuildAndSaveStatus(ledger: ledger, plan: activePlan, now: verifyNow)
                    onEvent?(.stopped(.uploadLimitReached, msg))
                    return BackupRunResult(
                        stopReason: .uploadLimitReached,
                        message: msg,
                        status: st,
                        plan: activePlan,
                        verifiedFiles: verifiedFiles,
                        verifiedClipLocations: verifiedClips,
                        mismatches: mismatches,
                        skippedOverwrites: skippedOverwrites,
                        failedFiles: failedFiles
                    )
                } catch {
                    let msg = copyFailureMessage ?? "Couldn't check \(item.relativePath) on Google Drive after upload: \(error.localizedDescription)"
                    failedFiles.append((item.relativePath, msg))
                    ledger.lastProblem = msg
                    ledger.entries[item.relativePath] = BackupLedgerEntry(
                        relativePath: item.relativePath,
                        bytes: currentBytes,
                        localSha256: localSha,
                        state: .failed,
                        problem: msg,
                        updatedAt: verifyNow
                    )
                    onEvent?(.failed(relativePath: item.relativePath, message: msg))
                    continue
                }

                guard let remoteItem else {
                    let msg = copyFailureMessage ?? "File wasn't found on Google Drive after upload: \(item.relativePath)"
                    failedFiles.append((item.relativePath, msg))
                    ledger.lastProblem = msg
                    ledger.entries[item.relativePath] = BackupLedgerEntry(
                        relativePath: item.relativePath,
                        bytes: currentBytes,
                        localSha256: localSha,
                        state: .failed,
                        problem: msg,
                        updatedAt: verifyNow
                    )
                    onEvent?(.failed(relativePath: item.relativePath, message: msg))
                    continue
                }

                guard let remoteSha = remoteItem.sha256 else {
                    let msg = "Google Drive didn't return a SHA-256 checksum for \(item.relativePath)"
                    failedFiles.append((item.relativePath, msg))
                    ledger.lastProblem = msg
                    ledger.entries[item.relativePath] = BackupLedgerEntry(
                        relativePath: item.relativePath,
                        bytes: currentBytes,
                        localSha256: localSha,
                        remoteSha256: nil,
                        remoteId: remoteItem.id,
                        state: .failed,
                        problem: msg,
                        updatedAt: verifyNow
                    )
                    onEvent?(.failed(relativePath: item.relativePath, message: msg))
                    continue
                }

                if remoteSha.lowercased() != localSha.lowercased() {
                    let msg = "File on Google Drive doesn't match the master copy (different checksum): \(item.relativePath)"
                    var mismatchItem = item
                    mismatchItem.bytes = currentBytes
                    mismatchItem.reason = .hashMismatch
                    mismatchItem.remoteSha256 = remoteSha
                    mismatchItem.remoteBytes = remoteItem.size
                    mismatchItem.remoteId = remoteItem.id
                    mismatchItem.requiresOverwriteApproval = true
                    if !mismatches.contains(where: { $0.relativePath == item.relativePath }) {
                        mismatches.append(mismatchItem)
                    }
                    ledger.lastProblem = msg
                    ledger.entries[item.relativePath] = BackupLedgerEntry(
                        relativePath: item.relativePath,
                        bytes: currentBytes,
                        localSha256: localSha,
                        remoteSha256: remoteSha,
                        remoteId: remoteItem.id,
                        verifiedAt: nil,
                        state: .hashMismatch,
                        clipId: clipLookup[item.relativePath]?.id,
                        clipLocation: nil,
                        problem: msg,
                        updatedAt: verifyNow
                    )
                    onEvent?(.hashMismatch(relativePath: item.relativePath, message: msg))
                    continue
                }

                // Checksums match: verified!
                let clip = clipLookup[item.relativePath]
                let clipLocation: ClipLocation?
                if let clip {
                    let loc = ClipLocation(
                        at: ledger.locationId,
                        path: nil,
                        role: .original,
                        sha256: localSha,
                        bytes: currentBytes,
                        verified: verifyNow,
                        remoteId: remoteItem.id
                    )
                    clipLocation = loc
                    verifiedClips.append(VerifiedClipBackup(clipId: clip.id, relativePath: item.relativePath, location: loc))
                } else {
                    clipLocation = nil
                }

                ledger.entries[item.relativePath] = BackupLedgerEntry(
                    relativePath: item.relativePath,
                    bytes: currentBytes,
                    localSha256: localSha,
                    remoteSha256: remoteSha,
                    remoteId: remoteItem.id,
                    verifiedAt: verifyNow,
                    state: .verified,
                    clipId: clip?.id,
                    clipLocation: clipLocation,
                    problem: nil,
                    updatedAt: verifyNow
                )

                // Record transfer for rolling 24h budget and measured speed.
                let share = Double(currentBytes) / Double(totalBatchBytes)
                let itemDuration: Double
                if let rcloneSpeed = reportedProgress?.bytesPerSecond, rcloneSpeed > 0, currentBytes > 0 {
                    itemDuration = Double(currentBytes) / rcloneSpeed
                } else {
                    itemDuration = max(0.001, batchDuration * share)
                }
                ledger.recordTransfer(bytes: currentBytes, durationSeconds: itemDuration, at: verifyNow)
                verifiedBytesInBatch += currentBytes
                verifiedFiles.append(item.relativePath)
                onEvent?(.verified(relativePath: item.relativePath, bytes: currentBytes, clipId: clip?.id))
            }

            // Account for any additional bytes rclone actually sent (e.g. partial upload before failure or unverified file).
            let uncountedBytes = max(Int64(0), reportedBytes - verifiedBytesInBatch)
            if uncountedBytes > 0 {
                let extraDuration: Double
                if let rcloneSpeed = reportedProgress?.bytesPerSecond, rcloneSpeed > 0 {
                    extraDuration = Double(uncountedBytes) / rcloneSpeed
                } else {
                    extraDuration = batchDuration
                }
                ledger.recordTransfer(bytes: uncountedBytes, durationSeconds: extraDuration, at: clock())
            }

            if mismatches.isEmpty && failedFiles.isEmpty && skippedOverwrites.isEmpty {
                ledger.lastProblem = nil
            }
            try saveLedgerPreservingPause(&ledger)
            _ = rebuildAndSaveStatus(ledger: ledger, plan: activePlan, now: clock())
        }

        let endNow = clock()
        let hasProblems = !mismatches.isEmpty || !failedFiles.isEmpty || !skippedOverwrites.isEmpty
        syncPauseFromDisk(&ledger)
        if !hasProblems {
            ledger.lastProblem = nil
            try saveLedgerPreservingPause(&ledger)
        }
        let finalStatus = rebuildAndSaveStatus(ledger: ledger, plan: activePlan, now: endNow)
        let stopReason: BackupRunResult.StopReason = hasProblems ? .completedWithProblems : .completed
        let message: String
        if hasProblems {
            message = finalStatus.lastProblem ?? "Finished with files that need a look."
        } else {
            message = finalStatus.summaryText
        }
        onEvent?(.stopped(stopReason, message))

        return BackupRunResult(
            stopReason: stopReason,
            message: message,
            status: finalStatus,
            plan: activePlan,
            verifiedFiles: verifiedFiles,
            verifiedClipLocations: verifiedClips,
            mismatches: mismatches,
            skippedOverwrites: skippedOverwrites,
            failedFiles: failedFiles
        )
    }

    // MARK: - rclone copy batch

    /// Builds the exact `rclone copy` arguments for a batch (exposed internally for verification).
    public func copyArguments(filesFromPath: String) -> [String] {
        var args = [
            "copy",
            "--files-from-raw", filesFromPath,
            "--drive-stop-on-upload-limit",
            "--transfers", String(config.transfers),
            "--drive-chunk-size", "256M",
            "--tpslimit", "8",
            "--use-json-log",
            "--stats", "5s",
            "--stats-log-level", "NOTICE",
            "--stats-file-name-length", "0"
        ]
        if !config.allowOverwrite {
            args.append("--ignore-existing")
        }
        if let bwlimit = config.bandwidthLimit?.trimmingCharacters(in: .whitespacesAndNewlines), !bwlimit.isEmpty {
            args.append(contentsOf: ["--bwlimit", bwlimit])
        }
        args.append(contentsOf: ["--", config.masterRoot.path, config.remote])
        return args
    }

    private func copyBatch(
        _ batch: [BackupPlanItem],
        progressBox: ProgressBox,
        onEvent: (@Sendable (BackupEvent) -> Void)?
    ) async throws -> RcloneRunResult {
        for item in batch {
            if item.relativePath.contains("\n") || item.relativePath.contains("\r") {
                throw BackupError.invalidPlan("File name contains a line break and can't be sent in a batch list: \(item.relativePath)")
            }
        }
        let scratchDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("findgood-backup-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratchDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratchDir) }

        let listFile = scratchDir.appendingPathComponent("files.txt")
        let content = batch.map(\.relativePath).joined(separator: "\n") + "\n"
        try Data(content.utf8).write(to: listFile, options: .atomic)

        let args = copyArguments(filesFromPath: listFile.path)
        let resultBox = ResultBox()

        let fallbackFile = batch.first?.relativePath
        setLiveProgress(RcloneProgress(bytesTransferred: 0, totalBytes: batch.reduce(0) { $0 + $1.bytes }, bytesPerSecond: 0, currentFile: fallbackFile), fallbackFile: fallbackFile)

        let task = Task {
            do {
                let res = try await self.runner.run(arguments: args) { progress in
                    progressBox.update(progress)
                    self.setLiveProgress(progress, fallbackFile: fallbackFile)
                    onEvent?(.progress(progress))
                }
                resultBox.set(.success(res))
            } catch {
                resultBox.set(.failure(error))
            }
        }
        setActiveTask(task)
        defer { clearActiveTask() }

        // Stop rclone cleanly right when quiet hours start instead of letting a large batch run past bedtime.
        var scheduleWatchdog: Task<Void, Never>?
        if let windowEnd = config.schedule.nextWindowEnd(after: clock(), calendar: calendar) {
            let delay = max(0, windowEnd.timeIntervalSince(clock()))
            scheduleWatchdog = Task { [weak self] in
                if delay > 0 {
                    try? await Task.sleep(nanoseconds: UInt64(min(delay, 86_400) * 1_000_000_000))
                }
                guard !Task.isCancelled, let self else { return }
                if !self.config.schedule.isAllowed(at: self.clock(), calendar: self.calendar) {
                    task.cancel()
                }
            }
        }
        defer { scheduleWatchdog?.cancel() }

        await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }

        return try resultBox.get()
    }

    private final class ProgressBox: @unchecked Sendable {
        private let lock = NSLock()
        private var progress: RcloneProgress?
        func update(_ next: RcloneProgress) {
            lock.lock()
            if let existing = progress {
                if next.bytesTransferred >= existing.bytesTransferred {
                    progress = next
                }
            } else {
                progress = next
            }
            lock.unlock()
        }
        var latest: RcloneProgress? {
            lock.lock(); defer { lock.unlock() }
            return progress
        }
    }

    private static func bestProgress(result: RcloneProgress?, streamed: RcloneProgress?) -> RcloneProgress? {
        switch (result, streamed) {
        case let (a?, b?):
            return a.bytesTransferred >= b.bytesTransferred ? a : b
        case let (a?, nil):
            return a
        case let (nil, b?):
            return b
        case (nil, nil):
            return nil
        }
    }

    private final class ResultBox: @unchecked Sendable {
        private let lock = NSLock()
        private var result: Result<RcloneRunResult, Error>?
        func set(_ value: Result<RcloneRunResult, Error>) {
            lock.lock(); result = value; lock.unlock()
        }
        func get() throws -> RcloneRunResult {
            lock.lock(); defer { lock.unlock() }
            guard let result else { throw CancellationError() }
            return try result.get()
        }
    }

    // MARK: - Helpers

    private func setActiveTask(_ task: Task<Void, Never>) {
        lock.lock()
        activeTask = task
        let shouldCancel = pauseRequested
        lock.unlock()
        if shouldCancel { task.cancel() }
    }

    private func clearActiveTask() {
        lock.lock()
        activeTask = nil
        lock.unlock()
    }

    private func setLiveProgress(_ progress: RcloneProgress, fallbackFile: String?) {
        let now = clock()
        var snapshotToSave: BackupStatus?
        lock.lock()
        if progress.bytesPerSecond > 0 {
            liveBytesPerSecond = progress.bytesPerSecond
        }
        if progress.bytesTransferred > 0 {
            liveInFlightBytes = progress.bytesTransferred
        }
        if let file = progress.currentFile, !file.isEmpty {
            let base = URL(fileURLWithPath: file).lastPathComponent
            liveCurrentFile = progress.activeTransfers > 1 ? "\(progress.activeTransfers) files · \(base)" : file
        } else if liveCurrentFile == nil {
            liveCurrentFile = fallbackFile
        }
        let shouldPersist = lastLiveStatusSave.map { now.timeIntervalSince($0) >= 10 } ?? true
        if shouldPersist {
            lastLiveStatusSave = now
            var st = cachedStatus
            st.running = runningLocally
            st.inFlightBytes = liveInFlightBytes
            st.currentFile = liveCurrentFile
            if let s = liveBytesPerSecond, s > 0 { st.bytesPerSecond = s }
            let effective = min(st.bytesTotal, st.bytesBackedUp + max(Int64(0), st.inFlightBytes ?? 0))
            let rem = max(Int64(0), st.bytesTotal - effective)
            if let s = st.bytesPerSecond, s > 0 { st.estimatedSecondsRemaining = Double(rem) / s }
            st.updated = now
            cachedStatus = st
            snapshotToSave = st
        }
        lock.unlock()
        if let snapshotToSave {
            try? store.saveStatus(snapshotToSave)
        }
    }

    private func clearLiveSpeed() {
        lock.lock()
        liveBytesPerSecond = nil
        liveInFlightBytes = nil
        liveCurrentFile = nil
        lastLiveStatusSave = nil
        lock.unlock()
    }

    private static func statRegularFile(at url: URL) throws -> (bytes: Int64, modified: Date) {
        var info = stat()
        guard lstat(url.path, &info) == 0 else {
            throw FindGoodError.unreadable(url.path)
        }
        guard (info.st_mode & S_IFMT) == S_IFREG else {
            throw FindGoodError.invalid("File at \(url.path) is not a regular file.")
        }
        let modified = Date(
            timeIntervalSince1970: Double(info.st_mtimespec.tv_sec) + Double(info.st_mtimespec.tv_nsec) / 1_000_000_000.0
        )
        return (Int64(info.st_size), modified)
    }

    private func isPaused(ledger: BackupLedger) -> Bool {
        lock.lock()
        let mem = pauseRequested
        lock.unlock()
        return mem || ledger.paused
    }

    private func syncPauseFromDisk(_ ledger: inout BackupLedger) {
        if let onDisk = store.loadLedger(), onDisk.paused {
            ledger.paused = true
        }
    }

    private func saveLedgerPreservingPause(_ ledger: inout BackupLedger) throws {
        if isPaused(ledger: ledger) {
            ledger.paused = true
        }
        try store.saveLedgerPreservingPause(&ledger)
    }

    private func loadOrCreateLedger(now: Date) -> BackupLedger {
        if var existing = store.loadLedger() {
            existing.locationId = locationId
            if !config.remote.isEmpty { existing.remote = config.remote }
            existing.masterRoot = config.masterRoot.path
            existing.folders = config.folders
            return existing
        }
        var ledger = BackupLedger(
            locationId: locationId,
            remote: config.remote,
            folders: config.folders,
            updatedAt: now
        )
        ledger.masterRoot = config.masterRoot.path
        return ledger
    }

    private func buildStatus(ledger: BackupLedger, plan: BackupPlan?, now: Date) -> BackupStatus {
        let filesTotal: Int
        let bytesTotal: Int64
        let filesBackedUp: Int
        let bytesBackedUp: Int64

        if let plan {
            filesTotal = plan.totalFiles
            bytesTotal = plan.totalBytes
            let counts = Self.countBackedUp(plan: plan, ledger: ledger)
            filesBackedUp = counts.files
            bytesBackedUp = counts.bytes
        } else {
            let verified = ledger.entries.values.filter { $0.isVerified }
            filesTotal = ledger.entries.count
            bytesTotal = ledger.entries.values.reduce(0) { $0 + $1.bytes }
            filesBackedUp = verified.count
            bytesBackedUp = verified.reduce(0) { $0 + $1.bytes }
        }

        lock.lock()
        let speed = liveBytesPerSecond ?? ledger.measuredBytesPerSecond
        let runningNow = runningLocally
        let inFlight = runningNow ? liveInFlightBytes : nil
        let currentFile = runningNow ? liveCurrentFile : nil
        lock.unlock()

        let effectiveBackedUp = min(bytesTotal, bytesBackedUp + max(Int64(0), inFlight ?? 0))
        let bytesRemaining = max(Int64(0), bytesTotal - effectiveBackedUp)
        let eta: Double?
        if bytesRemaining == 0 && filesTotal > 0 {
            eta = 0
        } else if let speed, speed > 0 {
            eta = Double(bytesRemaining) / speed
        } else {
            eta = nil
        }

        return BackupStatus(
            locationId: ledger.locationId,
            filesTotal: filesTotal,
            filesBackedUp: filesBackedUp,
            bytesTotal: bytesTotal,
            bytesBackedUp: bytesBackedUp,
            bytesToday: ledger.bytesSent(before: now),
            paused: ledger.paused,
            running: runningNow,
            lastProblem: ledger.lastProblem,
            updated: now,
            bytesPerSecond: speed,
            estimatedSecondsRemaining: eta,
            inFlightBytes: inFlight,
            currentFile: currentFile
        )
    }

    private func rebuildAndSaveStatus(ledger: BackupLedger, plan: BackupPlan?, now: Date, alreadyLocked: Bool = false) -> BackupStatus {
        if alreadyLocked {
            let status = buildStatus(ledger: ledger, plan: plan, now: now)
            try? store.saveStatus(status)
            lock.lock()
            cachedStatus = status
            lock.unlock()
            return status
        }
        let status: BackupStatus = (try? store.withLock {
            var effective = ledger
            if let onDisk = store.loadLedger(), onDisk.paused {
                effective.paused = true
            }
            let st = buildStatus(ledger: effective, plan: plan, now: now)
            try? store.saveStatus(st)
            return st
        }) ?? buildStatus(ledger: ledger, plan: plan, now: now)
        lock.lock()
        cachedStatus = status
        lock.unlock()
        return status
    }

    private static func countBackedUp(plan: BackupPlan, ledger: BackupLedger) -> (files: Int, bytes: Int64) {
        // Items already verified when the plan was made, plus any planned items verified since.
        var files = plan.alreadyBackedUpFiles
        var bytes = plan.alreadyBackedUpBytes
        for item in plan.items {
            if let entry = ledger.entries[item.relativePath], entry.isVerified, entry.bytes == item.bytes {
                files += 1
                bytes += item.bytes
            }
        }
        return (min(files, plan.totalFiles), min(bytes, plan.totalBytes))
    }

    /// Maps master-relative paths to `ClipRecord`s so verified uploads produce `ClipLocation` entries.
    private static func buildClipLookup(clips: [ClipRecord], folders: [String]) -> [String: ClipRecord] {
        var map: [String: ClipRecord] = [:]
        let normalizedFolders = folders.map { RclonePath.normalize($0) }.filter { !$0.isEmpty && $0 != "." }
        for clip in clips {
            let rel = RclonePath.normalize(clip.source.relativePath)
            map[rel] = clip
            for folder in normalizedFolders {
                if !rel.hasPrefix(folder + "/") {
                    map[folder + "/" + rel] = clip
                }
            }
        }
        return map
    }
}

// MARK: - Plain-English status formatting

public extension BackupStatus {
    /// Short human-readable summary, e.g. "Backed up 4.2 of 13 TB" or "Paused".
    var summaryText: String {
        if paused {
            if bytesTotal > 0 {
                return "Paused · Backed up \(Self.formatBytes(bytesBackedUp)) of \(Self.formatBytes(bytesTotal))"
            }
            return "Paused"
        }
        if filesTotal == 0 {
            return "No backup planned yet"
        }
        if filesBackedUp >= filesTotal && bytesBackedUp >= bytesTotal {
            return "Backed up \(Self.formatBytes(bytesBackedUp)) (\(filesBackedUp) files)"
        }
        return "Backed up \(Self.formatBytes(bytesBackedUp)) of \(Self.formatBytes(bytesTotal))"
    }

    /// Plain-English ETA from the measured speed, e.g. "About 3 hours left".
    var etaText: String? {
        guard let seconds = estimatedSecondsRemaining else { return nil }
        if seconds <= 0 { return "Done" }
        if seconds < 90 { return "About 1 minute left" }
        let minutes = Int((seconds / 60).rounded())
        if minutes < 60 { return "About \(minutes) minute\(minutes == 1 ? "" : "s") left" }
        let hours = Int((seconds / 3600).rounded())
        if hours < 48 { return "About \(hours) hour\(hours == 1 ? "" : "s") left" }
        let days = Int((seconds / 86_400).rounded())
        return "About \(days) day\(days == 1 ? "" : "s") left"
    }

    private static func formatBytes(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}
