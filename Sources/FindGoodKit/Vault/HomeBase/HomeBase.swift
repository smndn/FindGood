import Foundation
import Darwin

/// Settings › Home base, as saved: whether this Mac is the home base, how it is reached, which libraries it serves,
/// the RawFootage folder trips are filed into, and the Google Drive mirror it backs up to. Kept in
/// `Application Support/FindGood/HomeBase/settings.json`.
public struct HomeBaseSettings: Codable, Equatable, Sendable {
    public var isOn: Bool
    /// Default 7788.
    public var port: UInt16
    /// `local` (this Mac only), `lan` (the local network and Tailscale; the default) or `all`.
    public var listen: String
    public var libraryFolders: [String]
    /// The RawFootage folder trips are filed into (the master's root).
    public var masterRoot: String?
    /// The rclone remote and folder the master is mirrored to, e.g. `gdrive:FlightFormula/RawFootage`.
    public var driveRemote: String?
    /// When the Drive backup may upload (Settings › Backup). Default overnight, 23:00–08:00.
    public var backupSchedule: BackupSchedule
    /// The folders backed up, under the master (default `["RawFootage"]`). A folder named like the master itself (the
    /// master *is* the RawFootage folder) means the whole master; see `HomeBase.backupFolders`.
    public var backupFolders: [String]
    /// Where the home base keeps export jobs, upload scratch, and backup state. Nil uses the default
    /// (`Application Support/FindGood/HomeBase`); set to an external SSD folder to save space on the Mac's drive.
    public var stateFolder: String?
    /// The most room the base keeps free on each drive it writes to (the state folder's, the master's, the Overlay
    /// library's), in bytes. Nil: 10 GB (`DiskSpace.defaultReserve`). A drive smaller than 500 GB keeps 2% of its size.
    /// No control on the page; changed in `settings.json`.
    public var keepFreeBytes: Int64?

    public init(isOn: Bool = false, port: UInt16 = 7788, listen: String = "lan", libraryFolders: [String] = [], masterRoot: String? = nil,
                driveRemote: String? = nil, backupSchedule: BackupSchedule = .overnight, backupFolders: [String] = ["RawFootage"],
                stateFolder: String? = nil, keepFreeBytes: Int64? = nil) {
        self.isOn = isOn; self.port = port; self.listen = listen; self.libraryFolders = libraryFolders
        self.masterRoot = masterRoot; self.driveRemote = driveRemote
        self.backupSchedule = backupSchedule; self.backupFolders = backupFolders
        self.stateFolder = stateFolder
        self.keepFreeBytes = keepFreeBytes
    }

    /// The resolved state folder: `stateFolder` when set, else `Application Support/FindGood/HomeBase`.
    public var resolvedStateFolder: URL {
        if let custom = stateFolder?.trimmingCharacters(in: .whitespacesAndNewlines), !custom.isEmpty {
            return URL(fileURLWithPath: (custom as NSString).expandingTildeInPath, isDirectory: true).standardizedFileURL
        }
        return VaultServer.defaultStateFolder
    }

    /// `Application Support/FindGood/HomeBase/settings.json`.
    public static var defaultURL: URL { VaultServer.defaultStateFolder.appendingPathComponent("settings.json") }

    /// The saved settings, or the defaults (off) when there are none or they can't be read.
    public static func load() -> HomeBaseSettings { load(from: defaultURL) }

    public static func load(from url: URL) -> HomeBaseSettings {
        (try? Data(contentsOf: url)).flatMap { try? VaultJSON.decoder.decode(HomeBaseSettings.self, from: $0) } ?? HomeBaseSettings()
    }

    public func save() throws { try save(to: Self.defaultURL) }

    /// The state folder a command line tool works in: `explicit` (`--state`) when given, else the one the saved
    /// settings at `settingsURL` choose (the app's "Base state folder"), so `findgood backup …`, `serve` and
    /// `vault-index-arrivals` share the app's pause flag, run lock, ledger and arrivals.
    public static func workingStateFolder(explicit: String?, settingsURL: URL = defaultURL) -> URL {
        if let explicit = explicit?.trimmingCharacters(in: .whitespacesAndNewlines), !explicit.isEmpty {
            return URL(fileURLWithPath: (explicit as NSString).expandingTildeInPath, isDirectory: true).standardizedFileURL
        }
        return load(from: settingsURL).resolvedStateFolder
    }

    public func save(to url: URL) throws {
        try FileIO.writeAtomically(try FileIO.encoder.encode(self), to: url)
    }

    private enum CodingKeys: String, CodingKey { case isOn, port, listen, libraryFolders, masterRoot, driveRemote, backupSchedule, backupFolders, stateFolder, keepFreeBytes }

    /// A file missing a field (from an older or newer FindGood) takes the default for it.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        isOn = try c.decodeIfPresent(Bool.self, forKey: .isOn) ?? false
        port = try c.decodeIfPresent(UInt16.self, forKey: .port) ?? 7788
        listen = try c.decodeIfPresent(String.self, forKey: .listen) ?? "lan"
        libraryFolders = try c.decodeIfPresent([String].self, forKey: .libraryFolders) ?? []
        masterRoot = try c.decodeIfPresent(String.self, forKey: .masterRoot)
        driveRemote = try c.decodeIfPresent(String.self, forKey: .driveRemote)
        // Settings from before the backup's schedule and folders were kept here.
        backupSchedule = (try? c.decodeIfPresent(BackupSchedule.self, forKey: .backupSchedule)) ?? .overnight
        backupFolders = (try? c.decodeIfPresent([String].self, forKey: .backupFolders)) ?? ["RawFootage"]
        stateFolder = try c.decodeIfPresent(String.self, forKey: .stateFolder)
        keepFreeBytes = (try? c.decodeIfPresent(Int64.self, forKey: .keepFreeBytes)).flatMap { $0 }.map { max(0, $0) }
    }
}

/// How the home base is doing, for Settings › Home base and `findgood serve`.
public struct HomeBaseStatus: Equatable, Sendable {
    public var running: Bool
    public var port: UInt16?
    /// Where other Macs reach it: `http://192.168.1.20:7788`, `http://studio.tail1234.ts.net:7788`.
    public var addresses: [String]
    /// What's wrong, in plain words (it may still be running: "rclone isn't installed, so Drive backup can't run.").
    public var problem: String?

    public init(running: Bool, port: UInt16? = nil, addresses: [String] = [], problem: String? = nil) {
        self.running = running; self.port = port; self.addresses = addresses; self.problem = problem
    }
}

/// The home base (docs/VAULT.md, "The home base service"): one switch that runs `VaultServer` with every part wired
/// in for the libraries chosen. Trip uploads are filed into the master (`IngestReceiver`, receipts, arrivals onto the
/// catalogue and the to-index list), mirrors' journals are applied (`JournalApplier` per library), the Drive mirror's
/// state is served and each run's verified copies reach the catalogue (`DriveBackup`). The app's home base mode and
/// `findgood serve` both run through here, so they behave the same.
public actor HomeBase {
    public static let shared = HomeBase()

    public nonisolated let tokens: VaultTokens
    /// The fixed folder: the base's identity, and the default for jobs, upload scratch, the backup ledger and the
    /// to-index list (which move to `HomeBaseSettings.stateFolder` when one is chosen).
    public nonisolated let stateFolder: URL
    /// The name other devices see ("Studio").
    public nonisolated let name: String
    private let makeRclone: @Sendable () throws -> any RcloneRunning
    private let routeSpeeds: RouteSpeeds
    /// Overrides the settings' schedule when given (tests).
    private let backupSchedule: BackupSchedule?
    /// Overrides the rolling 24-hour upload budget when given (tests).
    private let dailyBudgetBytes: Int64?
    private let calendar: Calendar
    private let clock: @Sendable () -> Date
    private let backupPollInterval: TimeInterval
    private let backupRecheckInterval: TimeInterval
    /// How full the base's drives are (tests pretend); the settings' `keepFreeBytes` sets the reserve.
    private let space: DiskSpace

    private var server: VaultServer?
    private var ingest: IngestReceiver?
    private var drive: DriveBackup?
    private var rcloneAvailable = false
    private var backupLoop: Task<Void, Never>?
    private var backupSleep: Task<Void, Never>?
    /// With the day's budget spent: when it has room again. Until then the loop neither lists Drive nor walks the
    /// master; an arrival doesn't wake it, only Simon (Start the Backup, Resume) or a restart does.
    private var budgetWaitUntil: Date?
    private var housekeepingLoop: Task<Void, Never>?
    private var activeStateFolder: URL
    private var current = HomeBaseStatus(running: false)

    /// `rclone` makes the Drive backup's runner (tests pass a fake; by default rclone is looked for where it's
    /// usually installed). `routeSpeeds` orders routes (by default this Mac's measurements). `backupSchedule`, when
    /// given, is when Drive uploads may run whatever the settings say; nil (the default) takes the settings'.
    public init(stateFolder: URL = VaultServer.defaultStateFolder, tokens: VaultTokens = VaultTokens(url: VaultTokens.defaultURL),
                name: String = Host.current().localizedName ?? "FindGood base", routeSpeeds: RouteSpeeds = .shared,
                backupSchedule: BackupSchedule? = nil, dailyBudgetBytes: Int64? = nil, rclone: (@Sendable () throws -> any RcloneRunning)? = nil,
                calendar: Calendar = .current, clock: (@Sendable () -> Date)? = nil,
                backupPollInterval: TimeInterval = 60, backupRecheckInterval: TimeInterval = 900, space: DiskSpace = .system) {
        self.stateFolder = stateFolder
        self.activeStateFolder = stateFolder
        self.tokens = tokens
        self.name = name
        self.routeSpeeds = routeSpeeds
        self.backupSchedule = backupSchedule
        self.dailyBudgetBytes = dailyBudgetBytes
        self.makeRclone = rclone ?? { try RcloneRunner.detect() }
        self.calendar = calendar
        self.clock = clock ?? { Date() }
        self.backupPollInterval = max(0.02, backupPollInterval)
        self.backupRecheckInterval = max(0.02, backupRecheckInterval)
        self.space = space
    }

    /// Starts serving (stopping first if it was running). Settings that are off just stop it. Throws, in plain words,
    /// when it can't start at all: no library, a folder that isn't one, a master that doesn't fit, a port taken.
    @discardableResult
    public func start(_ settings: HomeBaseSettings) async throws -> HomeBaseStatus {
        await stop()
        guard settings.isOn else { return current }
        guard let listen = VaultServer.Configuration.Listen(rawValue: settings.listen) else {
            throw VaultError.badRequest("Listen is local, lan or all, not “\(settings.listen)”.")
        }
        var problems: [String] = []
        let libraries = try settings.libraryFolders.map { path -> Library in
            let library = Library(root: URL(fileURLWithPath: (path as NSString).expandingTildeInPath, isDirectory: true))
            guard library.info() != nil else { throw VaultError.notFound("\(library.root.path) is not a FindGood library. Is the drive connected?") }
            // The base gives each library its permanent id (written once), so uploads and mirrors can name it.
            try library.ensureIdentity()
            return library
        }
        guard !libraries.isEmpty else { throw VaultError.badRequest("Choose at least one library for the home base to serve.") }
        let effectiveStateFolder: URL
        if let custom = settings.stateFolder?.trimmingCharacters(in: .whitespacesAndNewlines), !custom.isEmpty {
            let folder = URL(fileURLWithPath: (custom as NSString).expandingTildeInPath, isDirectory: true).standardizedFileURL
            // Refuse a path under an unmounted /Volumes/<Drive> rather than creating a stray folder in /Volumes.
            let comps = folder.pathComponents
            if comps.count >= 3, comps[0] == "/", comps[1] == "Volumes" {
                let mount = "/Volumes/\(comps[2])"
                guard FileManager.default.fileExists(atPath: mount) else {
                    throw VaultError.unavailable("The base state folder \(folder.path) isn't there. Is the drive connected?")
                }
            }
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            effectiveStateFolder = folder
        } else {
            effectiveStateFolder = stateFolder
        }
        activeStateFolder = effectiveStateFolder
        // Clean expired export results (> 24 h) and abandoned spools (> 7 days) before starting: FindGood's own only.
        _ = HomeBaseHousekeeping.clean(stateFolder: effectiveStateFolder, now: clock())

        let footage = libraries.filter { $0.info()?.kind.isFootage == true }
        let baseLocationId = try baseLocationIdentity(working: effectiveStateFolder)

        var configuration = VaultServer.Configuration(libraries: libraries, name: name, port: settings.port, listen: listen,
                                                      stateFolder: effectiveStateFolder, tokens: tokens)
        configuration.routeSpeeds = routeSpeeds
        configuration.baseLocationId = baseLocationId
        var space = self.space
        if let keep = settings.keepFreeBytes { space.reserveCap = keep }
        configuration.space = space

        // Mirrors' journals: one applier per library; each paired device keeps to its own mirror drive (its token's).
        var appliers: [String: JournalApplier] = [:]
        for library in libraries {
            guard let id = library.info()?.id else { continue }
            appliers[id] = JournalApplier(library: library)
        }
        configuration.journal = VaultJournals(appliers: appliers, tokens: tokens)

        // Trip uploads, filed into the master for the B-roll library.
        var ingestLibrary: Library?
        var master: VaultLocation?
        if let root = settings.masterRoot?.trimmingCharacters(in: .whitespacesAndNewlines), !root.isEmpty {
            let masterRoot = URL(fileURLWithPath: (root as NSString).expandingTildeInPath, isDirectory: true).standardizedFileURL
            guard FileManager.default.fileExists(atPath: masterRoot.path) else {
                throw VaultError.unavailable("The footage folder \(masterRoot.path) isn't there. Is the drive connected?")
            }
            let library = footage.first { $0.info()?.kind == .broll } ?? footage.first
            if let library, let libraryId = library.info()?.id {
                let location = try Self.registerMaster(masterRoot, in: library)
                let toIndex = ArrivalIndexList(stateFolder: effectiveStateFolder)
                let filing = ArrivalFiling(library: library, libraryId: libraryId, masterRoot: masterRoot, masterLocationId: location.id,
                                           applier: appliers[libraryId], toIndex: toIndex)
                let receiver = IngestReceiver(masterRoot: masterRoot, libraryId: libraryId, locationId: location.id, space: space) { [weak self] filed in
                    filing.handle(filed)
                    Task { await self?.nudgeBackup(byHand: false) }
                }
                configuration.uploads = receiver
                ingest = receiver
                ingestLibrary = library
                master = location
            } else {
                problems.append("There's no footage library to file trips into, so uploads are off.")
            }
        }

        // The Google Drive mirror of the master.
        var hasRclone = false
        if let remote = settings.driveRemote?.trimmingCharacters(in: .whitespacesAndNewlines), !remote.isEmpty {
            if let master, let root = master.root {
                let known = footage.lazy.compactMap { (try? $0.locations())?.locations.first { $0.kind == .googleDrive && $0.root == remote } }.first
                let masterURL = URL(fileURLWithPath: root, isDirectory: true)
                let config = BackupConfig(masterRoot: masterURL, remote: remote, folders: Self.backupFolders(settings.backupFolders, masterRoot: masterURL),
                                          locationId: known?.id, dailyBudgetBytes: dailyBudgetBytes ?? BackupConfig.defaultDailyBudgetBytes,
                                          schedule: backupSchedule ?? settings.backupSchedule)
                let runner: any RcloneRunning
                do {
                    runner = try makeRclone()
                    hasRclone = true
                } catch {
                    problems.append("rclone isn't installed, so the Drive backup can't run (brew install rclone).")
                    runner = RcloneRunner(executableURL: URL(fileURLWithPath: "/usr/bin/false"))
                }
                let catalogue = BackupCatalogue(libraries: ingestLibrary.map { [$0] } ?? footage)
                let backup = DriveBackup(config: config, runner: runner, stateFolder: effectiveStateFolder, catalogue: catalogue,
                                         calendar: calendar, clock: clock)
                try catalogue.register(backup)
                configuration.backup = backup
                drive = backup
                rcloneAvailable = hasRclone
            } else {
                problems.append("Choose the footage folder too: the Drive mirror is a copy of it.")
            }
        }

        let server = VaultServer(configuration: configuration)
        let port: UInt16
        do { port = try await server.start() } catch {
            ingest = nil
            drive = nil
            rcloneAvailable = false
            // A library it can't count in says so in its own words, not as a port problem.
            if let error = error as? VaultError, error.code == "cant_start" { throw error }
            throw VaultError.unavailable("The home base couldn't start on port \(settings.port): \((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)")
        }
        self.server = server
        let addresses = Self.addresses(port: port, listen: listen)
        // Mirrors learn how to reach the base from the library's registry (synced with each change feed).
        if listen != .local {
            let reachable = addresses.filter { !$0.contains("127.0.0.1") }
            for library in libraries where !reachable.isEmpty {
                var registry = (try? library.locations()) ?? LocationRegistry()
                var base = registry.base ?? VaultLocation(id: baseLocationId, name: name, kind: .base, role: .master)
                base.name = name
                base.addresses = reachable
                registry.upsert(base)
                try? library.saveLocations(registry)
            }
        }
        if let backup = drive, rcloneAvailable {
            startBackupLoop(backup)
        }
        startHousekeepingLoop(in: effectiveStateFolder)
        current = HomeBaseStatus(running: true, port: port, addresses: addresses, problem: problems.isEmpty ? nil : problems.joined(separator: " "))
        return current
    }

    /// Stops serving and cancels any running Drive backup cleanly. Uploads in flight pick up where they stopped next time.
    public func stop() async {
        housekeepingLoop?.cancel()
        housekeepingLoop = nil
        backupSleep?.cancel()
        backupSleep = nil
        let loop = backupLoop
        backupLoop = nil
        loop?.cancel()
        await loop?.value
        server?.stop()
        server = nil
        ingest = nil
        drive = nil
        rcloneAvailable = false
        budgetWaitUntil = nil
        current = HomeBaseStatus(running: false)
    }

    /// The state folder currently in use (custom `HomeBaseSettings.stateFolder` when set, else `stateFolder`).
    public func currentStateFolder() -> URL { activeStateFolder }

    private func startHousekeepingLoop(in folder: URL) {
        housekeepingLoop?.cancel()
        let clock = self.clock
        housekeepingLoop = Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(3600))
                guard !Task.isCancelled else { break }
                _ = HomeBaseHousekeeping.clean(stateFolder: folder, now: clock())
            }
        }
    }

    /// Wakes the background Drive backup scheduler immediately (e.g. after Resume, Start the Backup, or new arrivals).
    /// `byHand` (Simon's own press) also ends a wait for the day's budget; an arrival's nudge (`false`) doesn't, so a
    /// trip coming in while the budget is spent never makes it list Drive and walk the master again for nothing.
    public func nudgeBackup(byHand: Bool = true) {
        if byHand { budgetWaitUntil = nil } else if budgetWaitUntil != nil { return }
        backupSleep?.cancel()
        backupSleep = nil
    }

    /// Runs one Drive backup pass immediately, honouring the configured schedule, pause flag, and cross-process run lock.
    /// Returns `nil` if Drive backup is not set up or rclone is unavailable.
    @discardableResult
    public func runBackupNow() async throws -> BackupRunResult? {
        guard let backup = drive, rcloneAvailable else { return nil }
        return try await backup.run()
    }

    private func startBackupLoop(_ backup: DriveBackup) {
        backupLoop?.cancel()
        backupLoop = Task { [weak self] in
            guard let self else { return }
            await self.runBackupLoop(backup)
        }
    }

    private func runBackupLoop(_ backup: DriveBackup) async {
        while !Task.isCancelled {
            let now = clock()
            let status = backup.status()
            if status.paused {
                await sleepBackup(seconds: backupPollInterval)
                continue
            }
            if let cooldown = backup.store.loadLedger()?.limitCooldownUntil, now < cooldown {
                let wait = min(backupPollInterval, max(0.05, cooldown.timeIntervalSince(now)))
                await sleepBackup(seconds: wait)
                continue
            }
            // The day's budget is spent: wait (in short sleeps, without listing or walking) until it has room again.
            if let until = budgetWaitUntil {
                if now < until {
                    await sleepBackup(seconds: min(backupPollInterval, max(0.05, until.timeIntervalSince(now))))
                    continue
                }
                budgetWaitUntil = nil
            }
            if !backup.config.schedule.isAllowed(at: now, calendar: calendar) {
                let next = backup.config.schedule.nextWindowStart(after: now, calendar: calendar)
                let wait = min(backupPollInterval, max(0.05, next.timeIntervalSince(now)))
                await sleepBackup(seconds: wait)
                continue
            }
            do {
                let result = try await backup.run()
                if Task.isCancelled || result.stopReason == .cancelled { break }
                switch result.stopReason {
                case .completed, .completedWithProblems:
                    await sleepBackup(seconds: backupRecheckInterval)
                case .budgetReached:
                    budgetWaitUntil = result.budgetFreesAt ?? clock().addingTimeInterval(backupRecheckInterval)
                case .paused, .outsideSchedule, .uploadLimitReached, .alreadyRunning, .dryRun:
                    await sleepBackup(seconds: backupPollInterval)
                case .cancelled:
                    break
                }
            } catch is CancellationError {
                break
            } catch {
                if Task.isCancelled { break }
                let msg = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                backup.recordProblem(msg)
                await sleepBackup(seconds: backupPollInterval)
            }
        }
    }

    private func sleepBackup(seconds: TimeInterval) async {
        guard !Task.isCancelled else { return }
        let duration = max(0.02, seconds)
        let sleeper = Task<Void, Never> {
            _ = try? await Task.sleep(for: .seconds(duration))
        }
        backupSleep = sleeper
        await withTaskCancellationHandler {
            await sleeper.value
        } onCancel: {
            sleeper.cancel()
        }
        if backupSleep == sleeper { backupSleep = nil }
    }

    public func status() -> HomeBaseStatus { current }

    /// The Drive backup, when the base has one (Settings › Backup drives it: plan, run, pause, status).
    public func backup() -> DriveBackup? { drive }

    /// The trip upload receiver, when the base files trips into a master.
    public func receiver() -> IngestReceiver? { ingest }

    /// The running service, for in-process calls (tests, the app's own reads).
    public func service() -> VaultService? { server?.service }

    // MARK: - Pieces

    /// The settings' backup folders as folders under the master. The master is the RawFootage folder itself, so a
    /// folder that isn't inside it but is named like it ("RawFootage") is the whole master (`""`). No folders: the whole
    /// master.
    static func backupFolders(_ folders: [String], masterRoot: URL) -> [String] {
        var out: [String] = []
        for raw in folders {
            let folder = raw.trimmingCharacters(in: CharacterSet(charactersIn: "/ ").union(.whitespacesAndNewlines))
            var isFolder: ObjCBool = false
            let inside = !folder.isEmpty && FileManager.default.fileExists(atPath: masterRoot.appendingPathComponent(folder).path, isDirectory: &isFolder) && isFolder.boolValue
            let mapped = folder.isEmpty || (!inside && folder.caseInsensitiveCompare(masterRoot.lastPathComponent) == .orderedSame) ? "" : folder
            if !out.contains(mapped) { out.append(mapped) }
        }
        return out.isEmpty || out.contains("") ? [""] : out
    }

    /// The base's own location id. It lives in the fixed folder (`stateFolder`, beside `settings.json`), never in the
    /// chosen "Base state folder", so choosing, changing or clearing that folder (or a drive mounting late) never makes
    /// the base a new base: paired Macs pin this id. An id made in a chosen folder by an earlier FindGood is adopted.
    private func baseLocationIdentity(working: URL) throws -> String {
        struct Identity: Codable { var baseLocationId: String }
        func read(_ folder: URL) -> String? {
            guard let data = try? Data(contentsOf: folder.appendingPathComponent("identity.json")),
                  let saved = try? VaultJSON.decoder.decode(Identity.self, from: data),
                  VaultID.isValid(saved.baseLocationId, prefix: "loc") else { return nil }
            return saved.baseLocationId
        }
        if let id = read(stateFolder) { return id }
        let id = (working.standardizedFileURL != stateFolder.standardizedFileURL ? read(working) : nil) ?? VaultID.make("loc")
        try FileManager.default.createDirectory(at: stateFolder, withIntermediateDirectories: true)
        try FileIO.writeAtomically(try FileIO.encoder.encode(Identity(baseLocationId: id)), to: stateFolder.appendingPathComponent("identity.json"))
        return id
    }

    /// The library's master location for `root`: the registered one when its folder is this, else a new add-only
    /// master. A library whose master is another folder is refused (it never gets a second one).
    static func registerMaster(_ root: URL, in library: Library) throws -> VaultLocation {
        try VaultInit.validateMaster(root.path, for: library)
        var registry = try library.locations()
        if let existing = registry.master {
            guard VaultInit.samePath(existing.root, root.path) else {
                throw VaultError.conflict("\(library.info()?.name ?? library.root.lastPathComponent)'s master is \(existing.name) at \(existing.root ?? "?"), not \(root.path). Choose that folder, or change it with findgood vault-init.")
            }
            return existing
        }
        let master = VaultLocation(name: VolumeLookup.volumeName(root.path) ?? VaultInit.volumeNameFromPath(root.path), kind: .volume, role: .master,
                                   root: root.path, volumeUUID: VolumeLookup.system.uuidOfVolume(root.path), addOnly: true)
        registry.upsert(master)
        try library.saveLocations(registry)
        return master
    }

    /// Where other Macs reach the base: 127.0.0.1 for `local`; else every local network address (10/8, 172.16/12,
    /// 192.168/16) and this Mac's own Tailscale addresses (on its Tailscale interface: the ones a pairing may arrive
    /// on, `VaultPairingChannel`), with Tailscale's MagicDNS name when `tailscale` can say it.
    static func addresses(port: UInt16, listen: VaultServer.Configuration.Listen) -> [String] {
        guard listen != .local else { return ["http://127.0.0.1:\(port)"] }
        let tailnet = VaultPairingChannel.ownTailscaleAddresses().filter { VaultIPAddress($0)?.isIPv4 == true }
        var lan: [String] = []
        for address in interfaceAddresses() where !tailnet.contains(address) && !isTailscale(address) {
            if isPrivate(address) || listen == .all { lan.append(address) }
        }
        var out = lan.sorted().map { "http://\($0):\(port)" }
        if !tailnet.isEmpty, let dns = tailscaleName() { out.append("http://\(dns):\(port)") }
        out += tailnet.sorted().map { "http://\($0):\(port)" }
        return out
    }

    /// The address another Mac pairs with this base at (Settings › Home base › Add a device): its Tailscale name
    /// (`….ts.net`) when the base's addresses have it, else one of this Mac's own Tailscale addresses. Nil when Tailscale
    /// isn't running on this Mac (`ownTailscale` empty): then no other Mac can pair, since pairing goes only over
    /// Tailscale or on the base itself. `addresses`: the running base's (`HomeBaseStatus.addresses`), whole or hosts.
    public static func pairingHost(ownTailscale: [String] = VaultPairingChannel.ownTailscaleAddresses(), addresses: [String]) -> String? {
        let own = ownTailscale.compactMap(VaultIPAddress.init).filter(\.isTailscale)
        guard !own.isEmpty else { return nil }
        let hosts = addresses.compactMap { text in
            (text.contains("://") ? URL(string: text)?.host : text)?.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        }
        if let name = hosts.first(where: { $0.hasSuffix(".ts.net") }) { return name }
        if let literal = hosts.first(where: { VaultIPAddress($0).map(own.contains) ?? false }) { return literal }
        return (own.first(where: \.isIPv4) ?? own[0]).description
    }

    /// This Mac's IPv4 addresses on interfaces that are up (not loopback).
    static func interfaceAddresses() -> [String] {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return [] }
        defer { freeifaddrs(list) }
        var out: [String] = []
        for pointer in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let entry = pointer.pointee
            guard let address = entry.ifa_addr, address.pointee.sa_family == UInt8(AF_INET),
                  entry.ifa_flags & UInt32(IFF_UP) != 0, entry.ifa_flags & UInt32(IFF_LOOPBACK) == 0 else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(address, socklen_t(address.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 else { continue }
            let text = String(cString: host)
            if !out.contains(text) { out.append(text) }
        }
        return out
    }

    static func octets(_ address: String) -> [Int]? {
        let parts = address.split(separator: ".").compactMap { Int($0) }
        return parts.count == 4 && parts.allSatisfy({ (0...255).contains($0) }) ? parts : nil
    }

    /// 100.64.0.0/10 (Tailscale's range, and carriers' shared address space: only this Mac's own Tailscale interface's
    /// addresses are listed as Tailscale, `VaultPairingChannel.ownTailscaleAddresses`).
    static func isTailscale(_ address: String) -> Bool {
        guard let o = octets(address) else { return false }
        return o[0] == 100 && (64...127).contains(o[1])
    }

    /// 10/8, 172.16/12, 192.168/16.
    static func isPrivate(_ address: String) -> Bool {
        guard let o = octets(address) else { return false }
        return o[0] == 10 || (o[0] == 172 && (16...31).contains(o[1])) || (o[0] == 192 && o[1] == 168)
    }

    /// The MagicDNS name from `tailscale status --json` (`Self.DNSName`), when the command is installed and answers
    /// within two seconds; else nil, quietly.
    static func tailscaleName() -> String? {
        let candidates = ["/Applications/Tailscale.app/Contents/MacOS/Tailscale", "/opt/homebrew/bin/tailscale", "/usr/local/bin/tailscale"]
        guard let tool = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else { return nil }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = ["status", "--json"]
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return nil }
        final class Box: @unchecked Sendable { var data = Data() }
        let box = Box()
        let finished = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in finished.signal() }
        let read = DispatchSemaphore(value: 0)
        DispatchQueue.global(qos: .utility).async {
            box.data = output.fileHandleForReading.readDataToEndOfFile()
            read.signal()
        }
        guard finished.wait(timeout: .now() + 2) == .success else {
            process.terminate()
            return nil
        }
        guard read.wait(timeout: .now() + 1) == .success, process.terminationStatus == 0,
              let json = try? JSONSerialization.jsonObject(with: box.data) as? [String: Any],
              let me = json["Self"] as? [String: Any], var dns = me["DNSName"] as? String, !dns.isEmpty else { return nil }
        if dns.hasSuffix(".") { dns.removeLast() }
        return dns
    }
}
