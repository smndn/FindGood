import Foundation
import FindGoodKit
import CutGoodCore

let usage = """
findgood: distil a footage archive into a portable B-roll library.

  findgood index  --source <folder> --library <folder> [--limit N] [--only <text>] [--paths <file>] [--jobs N]
                  [--codex] [--model claude-opus-5-5] [--effort medium] [--sheets standard|wide|paged] [--reclassify] [--local-only]
      Classify every video under the source (read-only). Safe to stop and run again.
      --paths: a file of relative paths, one per line, to run on just those clips.
      --local-only: only the free work (camera, place, sun, speech, picture changes, sheets); no AI.
      AI: Claude Opus 5.5 at medium through Claude Code by default; --codex for Codex (gpt-6.1-sol).
  findgood compare --library <folder> --source <folder> --paths <file> --models claude-opus-5-5:medium,gpt-6.1-sol:medium
      Runs the same clips through each model:effort and prints them side by side, with tokens,
      cost and time. Works on copies under .findgood/experiments; the library is untouched.
  findgood report --library <folder> [--tier <tier>]
      Tiers, clip counts and sizes, biggest first within each tier.
  findgood search --library <folder> <words…>
  findgood brief  --library <folder>
      Print where the project brief lives (edit it before a run).
  findgood label  --library <folder> --kind broll|overlay|music [--name "Overlay SSD"]
      Mark a folder as your B-roll library, the Overlay library (footage found online) or the Music library
      (the music CutGood makes). They never mix.
  findgood vault-init --library <folder> [--org "Flight Formula"] [--name "Flight Formula B-roll"]
                      [--master <root>] [--master-uuid <uuid>] [--yes]
      Bring a library into the vault: its permanent id, its organisation and name (the old name still works),
      the library folder as a mirror location, --master (the RAID's footage folder) as the add-only master, and
      on each clip the locations that hold it (not verified until read in full). Without --yes it only says
      what it would do and writes nothing.
  findgood music  --library <music> [--take-in] [--used | --unused] [words…]
      The tracks in the Music library, newest first, or those whose description, mood, instruments, vibe,
      prompt, good-for or videos hold every word. --take-in first takes in what CutGood filed in Made/ since.

Find (in the Overlay library):
  findgood project --library <overlay> --name "ANA 777" --script <file.md>
      Start a Find project from a script (or replace the script of the project with that name).
  findgood beats   --library <overlay> --project <id>
      Break the project's script into beats (what the viewer should see, line by line).
  findgood hunt    --library <overlay> --project <id> [--beats B001,B002] [--rounds 2] [--cookies-from safari]
                   [--finder codex:gpt-6.1-sol:medium] [--checker claude:claude-opus-5-5:medium] [--clip-check claude:claude-sonnet-5-5]
      Find footage for the beats still short of options: search, fetch whole videos, check them. Safe to stop and run again.
      The AIs are FindGood's choices in its Settings (and their backups); a flag changes one for this run:
      --finder searches the web; --checker breaks scripts and picks your own B-roll; --clip-check checks each found clip.
  findgood coverage --library <overlay> --project <id>
      Each beat with its options.
  findgood fetch   --library <overlay> <url> [--proxy <url>]
      Fetch one video or picture into ./fetch-test under the library, to try the downloader.
  findgood routes  --library <overlay> [--proxy Warehouse=socks5h://warehouse:1080 …]
      Where each way out reaches the web from: this Mac, and each proxy (a second Mac, an iPhone, an ISP proxy).
  hunt, fetch, routes and worker take --proxy (repeatable, in order; Name=address or just the address):
      other routes, used when a site makes this Mac rest. Without --proxy they use the app's Download routes.
      A site resting on every route is never waited for: its searches are skipped and its clips parked.
  hunt and worker take --deadline <hours> (3 by default): a hunt then finishes with what it has.
  findgood worker  --library <overlay> [--broll <library>] [--once] [--name "Home Mac"] [--rounds 2] [--hold <hours>]
      Take hunts from CutGood through Good Junk: heartbeat, claim, hunt (own B-roll, the Overlay library,
      then the web), post options with thumbnails. Needs a Good Junk token: the app's sign-in, or
      GOODJUNK_TOKEN_COMMAND (a shell command that prints a fresh token) for running headless.
      A hunt with parked clips stays open for them (--hold, 8 hours by default; --once reports it at once)
      while the next goes ahead; they're fetched and sent to it when a route wakes.
  findgood prune   --library <overlay> [--months 6] [--productions 5] [--apply]
      Found clips that could go: rejected, or not used or found for a recent production. Kept and
      4–5 star clips always stay. Lists them; --apply moves them to the Trash.

The home base: findgood serve, findgood mcp, findgood tokens, findgood pair-code (findgood tokens help, docs/API.md).

Google Drive backup (plain mirror via rclone, upload-only):
  findgood backup plan   --master <root> --remote <remote:path> [--folders RawFootage] [--rclone <path>]
      Walk the chosen folders, compare against Drive's SHA-256 listing, and save the plan.
  findgood backup run    --master <root> --remote <remote:path> [--folders RawFootage] [--dry-run]
                         [--library <folder>] [--bwlimit 4M] [--budget-gb 700] [--hours 23-8 | --any-time]
                         [--allow-overwrite] [--rclone <path>]
      Copy missing files in batches, verify each SHA-256, respect the 24 h budget and schedule. With --library, its
      catalogue gets the Drive location and each verified clip's copy there (catalogue only, sidecars untouched).
      The ledger, plan and status live in the home base's state folder (--state, else the one Settings › Home base chose; never on the master).
  findgood backup status --master <root> [--remote <remote:path>] [--state <folder>]
      Show how far the backup has got, bytes sent in the last 24 h, speed, ETA, and any problem.
  findgood backup pause  --master <root>
  findgood backup resume --master <root>
"""

var arguments = Array(CommandLine.arguments.dropFirst())
guard let command = arguments.first else { print(usage); exit(1) }
arguments.removeFirst()
// The home base's commands take their own arguments (several --library).
if VaultCommands.names.contains(command) { exit(await VaultCommands.run(command, arguments)) }

func option(_ name: String) -> String? {
    guard let at = arguments.firstIndex(of: name), at + 1 < arguments.count else { return nil }
    let value = arguments[at + 1]
    arguments.removeSubrange(at...at + 1)
    return value
}
func flag(_ name: String) -> Bool {
    guard let at = arguments.firstIndex(of: name) else { return false }
    arguments.remove(at: at)
    return true
}
func folder(_ path: String?) -> URL {
    guard let path else { print(usage); exit(1) }
    return URL(fileURLWithPath: (path as NSString).expandingTildeInPath, isDirectory: true)
}
@Sendable func size(_ bytes: Int64) -> String { ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file) }
@Sendable func pad(_ text: String, _ width: Int) -> String { text.count >= width ? text : text + String(repeating: " ", count: width - text.count) }

/// The Ctrl-C and kill handlers, held for the life of the process.
nonisolated(unsafe) var stops: [DispatchSourceSignal] = []

/// What went wrong, in one line on stderr, and exit 1: a thrown error at the top level would otherwise trap (SIGTRAP,
/// with a crash report) instead of saying why.
func fail(_ error: Error) -> Never {
    let ns = error as NSError
    let words = (error as? LocalizedError)?.errorDescription
        ?? (ns.userInfo[NSLocalizedDescriptionKey] != nil || ns.domain == NSCocoaErrorDomain ? ns.localizedDescription : String(describing: error))
    FileHandle.standardError.write(Data("findgood \(command): \(words.replacingOccurrences(of: "\n", with: " "))\n".utf8))
    exit(1)
}

if command == "backup" {
    guard let subcommand = arguments.first else { print(usage); exit(1) }
    arguments.removeFirst()
    let master = folder(option("--master"))
    let remoteArg = option("--remote")
    let foldersArg = option("--folders")
    let folders = foldersArg.map { $0.split(separator: ",").map { String($0).trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty } } ?? ["RawFootage"]
    let dryRun = flag("--dry-run")
    let allowOverwrite = flag("--allow-overwrite")
    let anyTime = flag("--any-time")
    let hoursArg = option("--hours")
    let bwlimit = option("--bwlimit")
    let budgetGB = option("--budget-gb").flatMap(Double.init)
    let rclonePath = option("--rclone")
    let libraryPath = option("--library")
    // The app's "Base state folder" when --state isn't given, so pause, the run lock and the ledger are the app's.
    let state = HomeBaseSettings.workingStateFolder(explicit: option("--state"))
    // With --library: its catalogue hears what was verified, and its Drive location (same remote) names the backup.
    let backupLibrary = libraryPath.map { Library(root: folder($0)) }
    let locationId = option("--location-id")
        ?? backupLibrary.flatMap { library in (try? library.locations())?.locations.first { $0.kind == .googleDrive && $0.root == remoteArg }?.id }
    let catalogue = backupLibrary.map { BackupCatalogue(libraries: [$0]) }

    do {
        // The ledger lives in the home base's state folder (never on the master).
        let store = BackupLedgerStore.locate(masterRoot: master, remote: remoteArg, locationId: locationId, stateFolder: state).store
        let savedLedger = store.loadLedger()
        let schedule: BackupSchedule
        if anyTime {
            schedule = .anyTime
        } else if let hoursArg {
            schedule = try BackupSchedule.parse(hoursArg)
        } else {
            schedule = .overnight
        }
        let budgetBytes = budgetGB.map { Int64(max(0.001, $0) * 1_000_000_000) } ?? BackupConfig.defaultDailyBudgetBytes
        let resolvedRemote = remoteArg ?? savedLedger?.remote ?? ""

        switch subcommand {
        case "status":
            let config = BackupConfig(masterRoot: master, remote: resolvedRemote, folders: folders, locationId: locationId,
                                      dailyBudgetBytes: budgetBytes, schedule: schedule, bandwidthLimit: bwlimit, allowOverwrite: allowOverwrite)
            let runner = (try? RcloneRunner.detect(configuredPath: rclonePath)) ?? RcloneRunner(executableURL: URL(fileURLWithPath: "/usr/bin/false"))
            let backup = DriveBackup(config: config, runner: runner, stateFolder: state, catalogue: catalogue)
            let st = backup.status()
            print(st.summaryText)
            print("Files: \(st.filesBackedUp) of \(st.filesTotal) · Sent in last 24 h: \(size(st.bytesToday)) of \(size(budgetBytes))")
            if let speed = st.bytesPerSecond, speed > 0 {
                let speedStr = "\(size(Int64(speed)))/s"
                let etaStr = st.etaText.map { " · \($0)" } ?? ""
                print("Speed: \(speedStr)\(etaStr)")
            }
            if let problem = st.lastProblem, !problem.isEmpty {
                print("Problem: \(problem)")
            }
            exit(0)

        case "pause":
            let config = BackupConfig(masterRoot: master, remote: resolvedRemote, folders: folders, locationId: locationId)
            let backup = DriveBackup(config: config, runner: RcloneRunner(executableURL: URL(fileURLWithPath: "/usr/bin/false")), stateFolder: state)
            try backup.pause()
            print("Paused.")
            exit(0)

        case "resume":
            let config = BackupConfig(masterRoot: master, remote: resolvedRemote, folders: folders, locationId: locationId)
            let backup = DriveBackup(config: config, runner: RcloneRunner(executableURL: URL(fileURLWithPath: "/usr/bin/false")), stateFolder: state)
            try backup.resume()
            print("Resumed. Run `findgood backup run` to carry on.")
            exit(0)

        case "plan":
            guard !resolvedRemote.isEmpty else {
                throw BackupError.invalidPlan("Pass --remote <remote:path> (for example, --remote gdrive:FlightFormula).")
            }
            let runner = try RcloneRunner.detect(configuredPath: rclonePath)
            let config = BackupConfig(masterRoot: master, remote: resolvedRemote, folders: folders, locationId: locationId,
                                      dailyBudgetBytes: budgetBytes, schedule: schedule, bandwidthLimit: bwlimit, allowOverwrite: allowOverwrite)
            let backup = DriveBackup(config: config, runner: runner, stateFolder: state, catalogue: catalogue)
            let plan = try await backup.plan()
            print("Planned \(plan.totalFiles) files (\(size(plan.totalBytes))).")
            print("Already backed up: \(plan.alreadyBackedUpFiles) files (\(size(plan.alreadyBackedUpBytes))).")
            let missing = plan.items.filter { $0.reason == .missing }
            let changed = plan.items.filter { $0.reason == .sizeChanged }
            let mismatches = plan.mismatches
            print("To upload: \(missing.count) missing, \(changed.count) changed size, \(mismatches.count) hash mismatches (\(size(plan.bytesToUpload))).")
            for item in plan.items.prefix(15) {
                let tag = item.reason == .missing ? "new" : item.reason == .sizeChanged ? "size" : "HASH MISMATCH"
                print("  [\(pad(tag, 13))] \(pad(size(item.bytes), 9)) \(item.relativePath)")
            }
            if plan.items.count > 15 {
                print("  … and \(plan.items.count - 15) more.")
            }
            exit(0)

        case "run":
            guard !resolvedRemote.isEmpty else {
                throw BackupError.invalidPlan("Pass --remote <remote:path> (for example, --remote gdrive:FlightFormula).")
            }
            let runner = try RcloneRunner.detect(configuredPath: rclonePath)
            let config = BackupConfig(masterRoot: master, remote: resolvedRemote, folders: folders, locationId: locationId,
                                      dailyBudgetBytes: budgetBytes, schedule: schedule, bandwidthLimit: bwlimit, allowOverwrite: allowOverwrite)
            let backup = DriveBackup(config: config, runner: runner, stateFolder: state, catalogue: catalogue)
            let clips: [ClipRecord] = backupLibrary?.loadRecords() ?? []
            setvbuf(stdout, nil, _IOLBF, 0)
            let runTask = Task {
                try await backup.run(clips: clips, dryRun: dryRun) { event in
                    switch event {
                    case .planned(let plan):
                        print("Plan: \(plan.items.count) files (\(size(plan.bytesToUpload))) remaining of \(plan.totalFiles) total.")
                    case .batchStarted(let files, let bytes):
                        print("Uploading \(files.count) file\(files.count == 1 ? "" : "s") (\(size(bytes)))…")
                    case .progress(let p):
                        if p.bytesPerSecond > 0 {
                            let file = p.currentFile.map { " · \($0)" } ?? ""
                            print("  \(size(p.bytesTransferred)) / \(size(p.totalBytes)) at \(size(Int64(p.bytesPerSecond)))/s\(file)")
                        }
                    case .verified(let path, let bytes, let clipId):
                        let suffix = clipId.map { " [\($0)]" } ?? ""
                        print("  verified \(pad(size(bytes), 9)) \(path)\(suffix)")
                    case .hashMismatch(_, let message):
                        print("  WARNING: \(message)")
                    case .skippedOverwrite(let path, let reason):
                        print("  skipped (\(reason.rawValue), needs --allow-overwrite): \(path)")
                    case .failed(_, let message):
                        print("  FAILED: \(message)")
                    case .stopped(_, let message):
                        print(message)
                    }
                }
            }
            stops = [SIGINT, SIGTERM].map { number -> DispatchSourceSignal in
                signal(number, SIG_IGN)
                let source = DispatchSource.makeSignalSource(signal: number)
                source.setEventHandler {
                    print("Stopping backup; verified files are kept.")
                    runTask.cancel()
                    DispatchQueue.global().asyncAfter(deadline: .now() + 10) { print("Stopped."); exit(130) }
                }
                source.resume()
                return source
            }
            let result = try await runTask.value
            if !result.verifiedClipLocations.isEmpty {
                print("Verified \(result.verifiedClipLocations.count) FindGood clip location\(result.verifiedClipLocations.count == 1 ? "" : "s").")
            }
            exit(result.stopReason == .cancelled ? 130 : result.stopReason == .alreadyRunning ? 1 : 0)

        default:
            print(usage)
            exit(1)
        }
    } catch is CancellationError {
        exit(130)
    } catch {
        fail(error)
    }
}

let library = Library(root: folder(option("--library")))
// Ingesting is for the B-roll library only; found footage never mixes with your own.
if ["index", "accept", "copy", "retier", "compare"].contains(command), let kind = library.info()?.kind, kind != .broll {
    print("\(library.root.path) is the \(kind.title) library. Ingest into the B-roll library instead.")
    exit(1)
}
if ["project", "beats", "hunt", "coverage", "fetch", "routes", "worker", "prune"].contains(command), library.info()?.kind != .overlay {
    print("\(library.root.path) is not the Overlay library. Label it first: findgood label --library <folder> --kind overlay")
    exit(1)
}
// Reading commands never create a library: a missing drive says so instead.
if ["report", "search", "music"].contains(command), library.info() == nil {
    print("\(library.root.path) is not a FindGood library. Is the drive connected?")
    exit(1)
}
// Music is never footage, and footage never music.
if ["report", "search", "brief"].contains(command), library.info()?.kind == .music {
    print("\(library.root.path) is the Music library: it holds music, not footage. Try findgood music --library <folder> instead.")
    exit(1)
}
if command == "music", library.info()?.kind != .music {
    print("\(library.root.path) is not the Music library. CutGood makes one beside the Overlay library, or: findgood label --library <folder> --kind music")
    exit(1)
}

/// What this run's AI requests added up to.
final class Tally: @unchecked Sendable {
    private let lock = NSLock()
    private var clips = 0, tokens = 0, cost = 0.0
    func add(_ c: ClipRecord.Classification) {
        lock.lock(); defer { lock.unlock() }
        clips += 1; tokens += c.tokens ?? 0; cost += c.costUSD ?? 0
    }
    var summary: String {
        lock.lock(); defer { lock.unlock() }
        guard clips > 0 else { return "" }
        return " \(clips) clips classified, \(tokens) tokens (\(tokens / clips) a clip)" + (cost > 0 ? String(format: ", $%.2f API-equivalent.", cost) : ".")
    }
}
/// Every `--proxy` given, as routes in order; without any, the app's Download routes.
func proxies() -> [Route] {
    var routes: [Route] = []
    while let value = option("--proxy") {
        guard let route = Route(argument: value) else {
            print("Not a proxy address: \(value) (Name=socks5h://host:port, or http://user:pass@host:port)"); exit(1)
        }
        routes.append(route)
    }
    return routes.isEmpty ? Route.app : routes
}
/// `--deadline <hours>`, in seconds.
func deadline() -> TimeInterval? { option("--deadline").flatMap(Double.init).map { max(0.05, $0) * 3600 } }

do {
switch command {
case "index":
    let source = folder(option("--source"))
    var options = Pipeline.Options()
    if let jobs = option("--jobs").flatMap(Int.init) { options.jobs = max(1, jobs) }
    _ = flag("--claude")  // Claude Opus 5.5 at medium is the default.
    if flag("--codex") {
        options.cli = .codex
        options.codex = CodexOptions(model: FindGoodModels.Job.finder.defaultChoice.model, reasoningEffort: .medium)
        options.fallback = (.claudeCode, CodexOptions(model: "claude-opus-5-5", reasoningEffort: .medium))
    }
    if flag("--no-fallback") { options.fallback = nil }
    if let model = option("--model") {
        // The model names the service: Claude models through Claude Code, the rest through Codex.
        options.codex.model = model
        options.cli = model.hasPrefix("claude") ? .claudeCode : .codex
    }
    if let effort = option("--effort").flatMap(CodexOptions.ReasoningEffort.init(rawValue:)) { options.codex.reasoningEffort = effort }
    options.reclassify = flag("--reclassify")
    options.localOnly = flag("--local-only")
    if flag("--no-prescreen") { options.preScreen = false }
    if flag("--no-transcripts") { options.transcribe = false }
    if let plan = option("--sheets").flatMap(SheetPlan.init(rawValue:)) { options.sheetPlan = plan }
    let limit = option("--limit").flatMap(Int.init)
    let only = option("--only")
    let paths = try option("--paths").map { Set(try String(contentsOfFile: $0, encoding: .utf8).split(whereSeparator: \.isNewline).map(String.init)) }
    let started = Date()
    let brief = try library.brief()
    print("Brief: \(brief.name) (\(library.briefURL.path))")
    print("Model: \(options.cli.displayName) \(options.codex.model ?? "default") \(options.codex.reasoningEffort?.rawValue ?? "")")
    // Line by line, so a log file shows progress as it happens.
    setvbuf(stdout, nil, _IOLBF, 0)
    let tally = Tally()
    let localOnly = options.localOnly, chosen = options
    let run = Task {
        let filter = { (file: SourceFile) in
            (only == nil || file.source.relativePath.contains(only!)) && (paths == nil || paths!.contains(file.source.relativePath))
        }
        try await Pipeline(library: library, options: chosen).run(source: source, filter: filter, limit: limit) { event in
        switch event {
        case .scanned(let files, let bytes):
            print("Found \(files) clips, \(size(bytes)).")
        case .finished(let record, let fresh, let index, let total):
            if let why = record.skipped, record.classification == nil {
                print("[\(index)/\(total)] skipped    \(pad(size(record.source.byteSize), 9)) \(record.source.relativePath) · \(why)")
                return
            }
            guard let c = record.classification, c.promptVersion == Classifier.promptVersion || !localOnly else {
                let place = record.places.first.map { " · \($0.region), \($0.countryName)" } ?? ""
                print("[\(index)/\(total)] local only \(pad(size(record.source.byteSize), 9)) \(record.source.relativePath) · \(record.facts?.camera ?? "")\(place)")
                return
            }
            let line = "[\(index)/\(total)] \(pad(c.tier.rawValue, 10)) \(pad(c.kind.rawValue, 17)) \(pad(size(record.source.byteSize), 9)) \(record.source.relativePath)"
            let tokens = c.tokens.map { " [\($0) tokens]" } ?? ""
            // Only answers from this run count; a free-only pass can touch clips classified before.
            if fresh, c.at >= started { tally.add(c) }
            print(fresh ? line + tokens + "\n      " + c.description : line + "  (already done)")
        case .failed(let file, let reason, let index, let total):
            print("[\(index)/\(total)] FAILED \(file.source.relativePath): \(reason)")
        case .paused(let detail):
            print("Paused: the AI hit its usage limit (\(detail)). Run the same command later to carry on.")
        case .switched(let to, let reason):
            print("Usage limit reached (\(reason)). Carrying on with \(to).")
        case .step: break
        }
        }
    }
    // Ctrl-C or kill stops the run and the Codex requests it started, rather than leaving
    // them running (and billing) on their own.
    stops = [SIGINT, SIGTERM].map { number -> DispatchSourceSignal in
        signal(number, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: number)
        source.setEventHandler {
            print("Stopping; clips already classified are kept.")
            run.cancel()
            // Something that ignores cancellation must not keep the process alive: records are
            // written atomically, so leaving after a grace period loses only the clips in flight.
            DispatchQueue.global().asyncAfter(deadline: .now() + 20) { print("Stopped."); exit(130) }
        }
        source.resume()
        return source
    }
    do { try await run.value } catch is CancellationError { exit(130) }
    let everything = library.loadRecords(refreshingSnapshot: true)
    try SearchIndex(library: library).rebuild(from: everything)
    print(String(format: "Done in %.0f min. Index rebuilt.", Date().timeIntervalSince(started) / 60) + tally.summary)

case "report":
    let only = option("--tier").flatMap(Tier.init(rawValue:))
    let records = library.loadRecords()
    let classified = records.filter { $0.classification != nil }
    let total = classified.reduce(Int64(0)) { $0 + $1.source.byteSize }
    print("\(classified.count) clips classified, \(size(total)). \(records.filter { $0.problem != nil }.count) with problems.")
    let counted = classified.compactMap { $0.classification?.tokens }
    if !counted.isEmpty {
        let sum = counted.reduce(0, +)
        print("Tokens: \(sum) over \(counted.count) clips measured, \(sum / counted.count) a clip on average.")
    }
    print("")
    var running: Int64 = 0
    for tier in Tier.allCases {
        let clips = classified.filter { $0.classification!.tier == tier }.sorted { $0.source.byteSize > $1.source.byteSize }
        let bytes = clips.reduce(Int64(0)) { $0 + $1.source.byteSize }
        running += bytes
        print("\(pad(tier.title, 18)) \(pad("\(clips.count) clips", 11)) \(pad(size(bytes), 9))  (keeping this tier and above: \(size(running)))")
        guard only == nil || only == tier else { continue }
        if only == tier {
            for clip in clips {
                let c = clip.classification!
                print("   \(pad(size(clip.source.byteSize), 9)) \(pad(ContactSheetMaker.timecode(clip.media?.durationSeconds ?? 0), 8)) \(clip.source.relativePath)")
                print("             \(c.description)")
            }
        }
    }
    for record in records where record.problem != nil { print("PROBLEM \(record.source.relativePath): \(record.problem!)") }

case "search":
    let hits = try SearchIndex(library: library).search(arguments.joined(separator: " "))
    for hit in hits {
        print("\(pad(hit.isClassified ? hit.tier.rawValue : "360", 10)) \(pad(size(hit.byteSize), 9)) \(hit.relativePath)\n           \(hit.description)")
    }
    if hits.isEmpty { print("Nothing found.") }

case "compare":
    let source = folder(option("--source"))
    guard let list = option("--paths"), let models = option("--models") else { print(usage); exit(1) }
    let paths = Set(try String(contentsOfFile: list, encoding: .utf8).split(whereSeparator: \.isNewline).map(String.init))
    let variants = models.split(separator: ",").compactMap { ModelComparison.Variant(String($0)) }
    guard !variants.isEmpty else { print("No usable --models; write them as model:effort, comma separated."); exit(1) }
    let plan = option("--sheets").flatMap(SheetPlan.init(rawValue:)) ?? .paged
    setvbuf(stdout, nil, _IOLBF, 0)
    let results = try await ModelComparison.run(library: library, source: source, paths: paths, variants: variants, sheetPlan: plan) { print($0) }
    print(ModelComparison.report(results))

case "prompt":
    // Debugging: the exact request a clip's classification sends, schema included.
    guard let path = option("--path"), let record = library.loadRecords().first(where: { $0.source.relativePath == path }) else {
        print("findgood prompt --library <folder> --path <relative path of an indexed clip>"); exit(1)
    }
    print(try Classifier.task(record: record, sheets: library.sheetURLs(record), brief: try library.brief()).fullPrompt)
    for url in library.sheetURLs(record) { print("\nSHEET: \(url.path)") }

case "accept":
    try RunLock.take(library, what: "accepting reviews")
    defer { RunLock.release(library) }
    // Hands-off review: marks undecided clips in the kept tiers as keep. Clips already decided
    // by hand are left alone; nothing is ever marked reject here, so it stays reversible.
    let prefix = option("--only") ?? ""
    let tiers = Set((option("--keep") ?? "definitely,likely").split(separator: ",").compactMap { Tier(rawValue: String($0)) })
    var accepted = 0
    for var record in library.loadRecords() where record.source.relativePath.hasPrefix(prefix) && record.review == nil {
        guard let c = record.classification, c.promptVersion == Classifier.promptVersion, tiers.contains(c.tier) else { continue }
        let read = record
        record.review = ClipRecord.Review(decision: .keep)
        // Only the keep is laid over the record as it is now (a use or a copy saved since the list was read stays).
        try library.save(record, changedFrom: read)
        accepted += 1
    }
    print("\(accepted) clips accepted as keep.")

case "copy":
    // Copies every kept clip not yet in the library: whole files, with sidecars and sheets.
    let prefix = option("--only") ?? ""
    try RunLock.take(library, what: "copying")
    defer { RunLock.release(library) }
    let copier = Copier(library: library)
    let pending = copier.pending(library.loadRecords()).filter { $0.source.relativePath.hasPrefix(prefix) }
    let total = pending.reduce(Int64(0)) { $0 + $1.source.byteSize }
    print("Copying \(pending.count) clips, \(size(total)).")
    setvbuf(stdout, nil, _IOLBF, 0)
    let copyStarted = Date()
    try copier.copy(pending) { event in
        switch event {
        case .copied(let record, let index, let count): print("[\(index)/\(count)] copied \(size(record.source.byteSize)) \(record.source.relativePath)")
        case .skipped(let record, let reason, let index, let count): print("[\(index)/\(count)] SKIPPED \(record.source.relativePath): \(reason)")
        case .started: break
        }
    }
    _ = library.loadRecords(refreshingSnapshot: true)
    print(String(format: "Copied in %.0f min.", Date().timeIntervalSince(copyStarted) / 60))

case "retier":
    try RunLock.take(library, what: "applying house rules")
    defer { RunLock.release(library) }
    // Applies the house rules to verdicts already in the library. No AI requests.
    var changed = 0
    for var record in library.loadRecords() {
        guard let c = record.classification, let duration = record.media?.durationSeconds else { continue }
        let ruled = HouseRules.apply(c, duration: duration)
        guard ruled != c else { continue }
        print("\(pad(c.tier.rawValue, 10)) → \(pad(ruled.tier.rawValue, 9)) \(pad(size(record.source.byteSize), 9)) \(record.source.relativePath)")
        let read = record
        record.classification = ruled
        try library.save(record, changedFrom: read)
        changed += 1
    }
    _ = library.loadRecords(refreshingSnapshot: true)
    print("\(changed) clips re-tiered.")

case "snapshot":
    // Rewrites the one-file snapshot the app loads from.
    let started = Date()
    let everything = library.loadRecords(refreshingSnapshot: true)
    print(String(format: "%d records written to the snapshot in %.0f s.", everything.count, Date().timeIntervalSince(started)))

case "label":
    try RunLock.take(library, what: "labelling")
    defer { RunLock.release(library) }
    guard let kind = option("--kind").flatMap(LibraryInfo.Kind.init(rawValue:)) else { print(usage); exit(1) }
    let info = try library.label(kind, name: option("--name"))
    print("\(library.root.path) is the \(info.kind.title) library \"\(info.name)\".")

case "vault-init":
    let options = VaultInit.Options(org: option("--org"), name: option("--name"), master: option("--master"), masterUUID: option("--master-uuid"))
    let apply = flag("--yes")
    // A dry run writes nothing, not even the run lock.
    if apply { try RunLock.take(library, what: "setting up the vault") }
    defer { if apply { RunLock.release(library) } }
    let plan = try VaultInit.plan(library, options: options)
    plan.lines.forEach { print($0) }
    guard apply else {
        print("Dry run: nothing was written. Run again with --yes to do it.")
        break
    }
    let done = try VaultInit.apply(plan, to: library)
    print("Done: " + [done.infoWritten ? "library.json written" : "library.json unchanged",
                      done.locationsWritten ? "locations.json written" : "locations.json unchanged",
                      "\(done.recordsWritten) records given locations"].joined(separator: ", ")
          + (done.recordsSkipped > 0 ? ", \(done.recordsSkipped) couldn't be read and were left alone." : "."))

case "brief":
    try RunLock.take(library, what: "preparing the brief")
    defer { RunLock.release(library) }
    _ = try library.brief()
    print(library.briefURL.path)

case "project":
    try RunLock.take(library, what: "saving a project")
    defer { RunLock.release(library) }
    guard let name = option("--name"), let path = option("--script") else { print(usage); exit(1) }
    let script = try String(contentsOf: URL(fileURLWithPath: (path as NSString).expandingTildeInPath), encoding: .utf8)
    let store = FindProjects(library: library)
    var project = try store.all().first { $0.name == name } ?? store.create(name: name)
    project.script = script
    try store.save(project)
    print("Project \(project.id): \(script.split(whereSeparator: \.isWhitespace).count) words of script.")

case "beats", "hunt":
    guard let id = option("--project") else { print(usage); exit(1) }
    var options = FindRun.Options()
    // The app's choices: the finder, checker and clip check with their backups, and its limits on checks
    // and YouTube downloads and searches at once. A flag below changes one for this run.
    let saved = FindGoodSettings(defaults: UserDefaults(suiteName: FindGoodModels.domain) ?? .standard)
    saved.applyChoices(to: &options)
    saved.applyLimits(to: &options)
    if let rounds = option("--rounds").flatMap(Int.init) { options.rounds = rounds }
    options.fetch.cookiesFrom = option("--cookies-from")
    options.fetch.routes = proxies()
    if let deadline = deadline() { options.deadline = deadline }
    // A flag's model keeps the saved backup while that is on the other subscription, else the usual one.
    func backup(_ job: FindGoodModels.Job, for choice: AIChoice) -> AIChoice? {
        guard saved.useFallback else { return nil }
        let chosen = saved.backup(job)
        return chosen.cli != choice.cli ? chosen : choice.fallback
    }
    if let finder = option("--finder").flatMap(AIChoice.init(argument:)) { options.hunter = finder; options.hunterFallback = backup(.finder, for: finder) }
    if let checker = option("--checker").flatMap(AIChoice.init(argument:)) { options.reader = checker; options.readerFallback = backup(.checker, for: checker) }
    if let check = option("--clip-check").flatMap(AIChoice.init(argument:)) { options.clipChecker = check; options.clipCheckerFallback = backup(.clipCheck, for: check) }
    let only = option("--beats").map { Set($0.uppercased().split(separator: ",").map(String.init)) }
    setvbuf(stdout, nil, _IOLBF, 0)
    let started = Date()
    let findRun = FindRun(library: library, options: options)
    let events: @Sendable (FindRun.Event) -> Void = { event in
        switch event {
        case .note(let text): print(text)
        case .project: break
        case .resting(let site, let until): print("\(site) asked FindGood to slow down; resting it until \(until.formatted(date: .omitted, time: .shortened)).")
        case .parked(let site, let until):
            print("\(site) is resting on every route until \(until.formatted(date: .omitted, time: .shortened)); its clip waits for later.")
        case .paused(let detail): print("Paused: both AIs hit their usage limits (\(detail)). Run the same command later to carry on.")
        case .live: break
        }
    }
    let run = Task {
        if command == "beats" {
            let project = try await findRun.breakIntoBeats(id, events: events)
            for beat in project.sheet?.beats ?? [] {
                print("\(beat.id) L\(beat.line) \(beat.skip ? "skip " : beat.want.rawValue.padding(toLength: 5, withPad: " ", startingAt: 0)) \(beat.see)")
                print("      \"\(beat.words)\"" + (beat.match.isEmpty ? "" : "\n      match: \(beat.match.joined(separator: "; "))"))
            }
            if let people = project.sheet?.people, !people.isEmpty { print("People: " + people.map(\.name).joined(separator: ", ")) }
        } else {
            try await findRun.hunt(id, beats: only, events: events)
        }
    }
    stops = [SIGINT, SIGTERM].map { number -> DispatchSourceSignal in
        signal(number, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: number)
        source.setEventHandler {
            print("Stopping; everything fetched so far is kept.")
            run.cancel()
            DispatchQueue.global().asyncAfter(deadline: .now() + 20) { print("Stopped."); exit(130) }
        }
        source.resume()
        return source
    }
    do { try await run.value } catch is CancellationError { exit(130) }
    if command == "hunt" {
        _ = library.loadRecords(refreshingSnapshot: true)
        print(String(format: "Done in %.1f min.", Date().timeIntervalSince(started) / 60))
    }

case "routes":
    let routes = [Route.home] + proxies()
    let resting = await HostGate.shared.resting
    for route in routes {
        let address = route.proxy.map { " (\($0))" } ?? ""
        if let exit = await route.exit() {
            print("\(route.name)\(address): \(exit.address) · \(exit.network) · \(exit.place)")
        } else {
            print("\(route.name)\(address): couldn't reach the web through it")
        }
        for (key, until) in resting.sorted(by: { $0.key < $1.key }) where route.owns(key) {
            print("    " + (key == route.downKey ? "away" : HostGate.site(ofKey: key)) + " until \(until.formatted(date: .omitted, time: .shortened))")
        }
    }

case "coverage":
    guard let id = option("--project"), let project = FindProjects(library: library).all().first(where: { $0.id == id }), let sheet = project.sheet else {
        print("No such project, or it has no beats yet."); exit(1)
    }
    for beat in sheet.beats {
        let coverage = project.coverage(beat)
        let mark = beat.skip ? "  skip" : coverage.met ? "  done" : "  \(coverage.videos + coverage.stills)/\(coverage.needVideos + coverage.needStills + coverage.needAny)"
        print("\(beat.id)\(mark)  \(beat.see)")
        for option in project.options(for: beat.id) {
            let at = option.match.start.map { " @ \(ContactSheetMaker.timecode($0))–\(ContactSheetMaker.timecode(option.match.end ?? $0))" } ?? ""
            print("        \(option.match.fit.rawValue.padding(toLength: 6, withPad: " ", startingAt: 0)) \(option.candidate.publisher ?? "?") · \(option.candidate.title ?? option.candidate.url)\(at)")
            if !option.match.note.isEmpty { print("               \(option.match.note)") }
        }
    }
    let counts = Dictionary(grouping: project.candidates, by: \.status).mapValues(\.count)
    print("Candidates: " + counts.sorted { $0.key.rawValue < $1.key.rawValue }.map { "\($0.value) \($0.key.rawValue)" }.joined(separator: ", "))
    for failed in project.candidates where failed.status == .failed || failed.status == .skipped {
        print("  \(failed.status.rawValue): \(failed.url) · \(failed.problem ?? "")")
    }

case "worker":
    guard let command = ProcessInfo.processInfo.environment["GOODJUNK_TOKEN_COMMAND"], !command.isEmpty else {
        print("Set GOODJUNK_TOKEN_COMMAND to a command that prints a Good Junk token (the app signs in for you)."); exit(1)
    }
    let client = GoodJunkClient {
        let process = Process(), pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        process.arguments = ["-c", command]
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0, let token = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines), !token.isEmpty else {
            throw FindGoodError.invalid("GOODJUNK_TOKEN_COMMAND didn't print a token.")
        }
        return token
    }
    var options = FindRun.Options()
    // The app's choices: the finder, checker and clip check with their backups, and its limits on checks
    // and YouTube downloads and searches at once. A flag below changes one for this run.
    let saved = FindGoodSettings(defaults: UserDefaults(suiteName: FindGoodModels.domain) ?? .standard)
    saved.applyChoices(to: &options)
    saved.applyLimits(to: &options)
    if let rounds = option("--rounds").flatMap(Int.init) { options.rounds = rounds }
    options.fetch.routes = proxies()
    if let deadline = deadline() { options.deadline = deadline }
    let broll = option("--broll").map { Library(root: URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath, isDirectory: true)) }
    let once = flag("--once")
    let hold = option("--hold").flatMap(Double.init).map { max(0, $0) * 3600 }
    let worker = GoodJunkWorker(client: client, libraries: .init(overlay: library, broll: broll), name: option("--name") ?? Host.current().localizedName ?? "FindGood",
                                version: "cli", options: options)
    // One hunt and out: nothing is left running to finish a held hunt, so it's reported at once.
    if once { await worker.setHoldFor(0) } else if let hold { await worker.setHoldFor(hold) }
    setvbuf(stdout, nil, _IOLBF, 0)
    let events: @Sendable (GoodJunkWorker.Event) -> Void = { event in
        switch event {
        case .note(let text): print(text)
        case .claimed(let hunt, let name): print("Claimed \(hunt.id): \(name), \(hunt.beat_count) beats.")
        case .progress(_, let done, let total): print("\(done)/\(total) beats have their options.")
        case .finished(let hunt, let results, let failed, let note):
            print("Finished \(hunt.id): \(results) options" + (failed.map { ", failed: \($0)" } ?? ".") + (note.map { " " + $0 } ?? ""))
        case .waiting(let hunt, _, let clips, _): print("Holding \(hunt.id) open: \(clips) clip\(clips == 1 ? "" : "s") wait for a route.")
        case .resting(let site, let until): print("\(site) asked FindGood to slow down; resting it until \(until.formatted(date: .omitted, time: .shortened)).")
        case .stopped(let hunt, _, let reason): print("Stopped \(hunt.id): \(reason).")
        case .link(let words): if let words { print(words + "…") }
        case .linked(let record): print("Saved \(record.library?.relativePath ?? record.id); the app describes it when it next looks.")
        case .project, .own, .live: break
        }
    }
    let id = try await worker.heartbeat()
    print("This Mac is Good Junk worker \(id).")
    if once {
        if try await !worker.claimAndHunt(events: events) { print("No hunts waiting.") }
    } else {
        await worker.run(events: events)
    }

case "prune":
    var policy = Pruning.Policy()
    if let months = option("--months").flatMap(Int.init) { policy.months = months }
    if let productions = option("--productions").flatMap(Int.init) { policy.productions = productions }
    let apply = flag("--apply")
    if apply { try RunLock.take(library, what: "pruning") }
    defer { if apply { RunLock.release(library) } }
    let plan = Pruning.plan(library.loadRecords(), in: library, policy: policy)
    var freed: Int64 = 0
    var trashed = 0
    for candidate in plan.allowed {
        if apply {
            do {
                freed += try Pruning.trash(candidate.record, in: library)
                trashed += 1
                print("Trashed: \(candidate.record.library?.relativePath ?? candidate.record.id) · \(candidate.reason) · \(size(candidate.record.source.byteSize))")
            } catch {
                print("Skipped: \(candidate.record.library?.relativePath ?? candidate.record.id) · \(error.localizedDescription)")
            }
        } else {
            freed += candidate.record.source.byteSize
            print("Could go: \(candidate.record.library?.relativePath ?? candidate.record.id) · \(candidate.reason) · \(size(candidate.record.source.byteSize))")
        }
    }
    for item in plan.skipped {
        print("Skipped: \(item.record.library?.relativePath ?? item.record.id) · \(item.reason)")
    }
    let skipNote = plan.skipped.isEmpty ? "" : " \(plan.skipped.count) skipped (protected by vault rules)."
    if plan.allowed.isEmpty {
        print("Nothing to prune.\(skipNote)")
    } else if apply {
        print("\(trashed) clip\(trashed == 1 ? "" : "s"), \(size(freed)) moved to the Trash.\(skipNote)")
    } else {
        print("\(plan.allowed.count) clip\(plan.allowed.count == 1 ? "" : "s"), \(size(freed)). Run again with --apply to move them to the Trash.\(skipNote)")
    }

case "music":
    let used = flag("--used"), unused = flag("--unused")
    if flag("--take-in") {
        let takeIn = MusicTakeIn { event in
            if case .failed(let name, let reason) = event { print("Couldn't take in \(name): \(reason)") }
        }
        await takeIn.look(library)
        await takeIn.settle()
    }
    let tracks = MusicTracks.present(library.loadRecords(), in: library)
    let query = MusicQuery(text: arguments.joined(separator: " "), use: used ? .used : unused ? .unused : .any)
    let found = MusicSearch.filter(tracks, query)
    for record in found {
        let music = record.music
        let heard = music?.heard?.description ?? music?.vibe.map { "(not heard) \($0)" } ?? "(no note)"
        let facts = [music?.tempo.map { "\(Int($0.rounded())) BPM" }, record.media.map { ContactSheetMaker.timecode($0.durationSeconds) }, music?.maker]
            .compactMap { $0 }.joined(separator: " · ")
        let videos = MusicSearch.videos(record)
        print("\(record.library?.relativePath ?? record.id)\n    \(heard)\n    \(facts)" + (videos.isEmpty ? "" : " · used in \(videos.joined(separator: ", "))"))
    }
    print("\(found.count) of \(tracks.count) tracks.")

case "fetch":
    try RunLock.take(library, what: "fetching a test clip")
    defer { RunLock.release(library) }
    let routes = proxies(), cookies = option("--cookies-from")
    guard let url = arguments.first else { print(usage); exit(1) }
    setvbuf(stdout, nil, _IOLBF, 0)
    let tools = try await FetchTools.shared.paths { print($0) }
    var options = Fetcher.Options()
    options.cookiesFrom = cookies
    options.routes = routes
    let fetcher = Fetcher(tools: tools, gate: .shared, options: options)
    let started = Date()
    let fetched = try await fetcher.fetch(Candidate(url: url, media: Fetcher.looksLikeImage(url) ? .still : .video, beats: []),
                                          into: library.root.appendingPathComponent("fetch-test", isDirectory: true))
    print(String(format: "%@ in %.0f s: %@", fetched.media.rawValue, Date().timeIntervalSince(started), fetched.file.path))
    print("\(fetched.info.channel ?? fetched.info.uploader ?? "?") · \(fetched.info.title ?? "") · \(fetched.info.published ?? "")")

default:
    print(usage)
    exit(1)
}
// What this run read is kept for the next one (the record index is written in the background).
RecordIndex.shared.flush()
} catch is CancellationError {
    exit(130)
} catch {
    fail(error)
}
