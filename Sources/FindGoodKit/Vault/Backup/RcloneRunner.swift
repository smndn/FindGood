import Foundation
import Darwin
import CutGoodCore

/// Plain-English problems the Google Drive backup can hit.
public enum BackupError: LocalizedError, Equatable, Sendable {
    case rcloneNotFound
    case forbiddenCommand(String)
    case masterNotFound(String)
    case folderNotFound(String)
    case rcloneFailed(command: String, status: Int32, detail: String)
    case uploadLimitReached(String)
    case invalidSchedule(String)
    case invalidPlan(String)

    public var errorDescription: String? {
        switch self {
        case .rcloneNotFound:
            return "rclone isn't installed or couldn't be found. Install it with `brew install rclone` or set its path."
        case .forbiddenCommand(let verb):
            return "Backup refuses to run `rclone \(verb)`: FindGood only ever copies and lists files."
        case .masterNotFound(let path):
            return "Master folder isn't available at \(path). Is the drive connected?"
        case .folderNotFound(let folder):
            return "Folder \"\(folder)\" wasn't found under the master root."
        case .rcloneFailed(let command, let status, let detail):
            let trimmed = detail.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty
                ? "rclone \(command) failed (exit \(status))."
                : "rclone \(command) failed (exit \(status)): \(trimmed)"
        case .uploadLimitReached:
            return "Google's daily limit reached, carrying on tomorrow"
        case .invalidSchedule(let text):
            return "Couldn't read backup hours \"\(text)\" (expected HH-HH, like 23-8)."
        case .invalidPlan(let detail):
            return detail
        }
    }
}

/// Joins an rclone remote (`gdrive:FlightFormula`, `gdrive:`, or `/local/dir`) with a relative path.
public enum RclonePath {
    public static func join(remote: String, relativePath: String) -> String {
        let trimmedRel = relativePath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !trimmedRel.isEmpty else { return remote }
        if remote.hasSuffix(":") {
            return remote + trimmedRel
        }
        let trimmedRemote = remote.hasSuffix("/") ? String(remote.dropLast()) : remote
        return trimmedRemote + "/" + trimmedRel
    }

    /// Splits a relative path into normalized `/`-separated components without leading or trailing slashes.
    public static func normalize(_ relativePath: String) -> String {
        relativePath
            .replacingOccurrences(of: "\\", with: "/")
            .split(separator: "/")
            .map(String.init)
            .joined(separator: "/")
    }
}

/// One entry returned by `rclone lsjson`.
public struct RcloneListItem: Codable, Equatable, Sendable {
    public var path: String
    public var name: String
    public var size: Int64
    public var modTime: String?
    public var isDir: Bool
    public var id: String?
    public var hashes: [String: String]?

    private enum CodingKeys: String, CodingKey {
        case path = "Path"
        case name = "Name"
        case size = "Size"
        case modTime = "ModTime"
        case isDir = "IsDir"
        case id = "ID"
        case hashes = "Hashes"
    }

    public init(path: String, name: String, size: Int64, modTime: String? = nil,
                isDir: Bool = false, id: String? = nil, hashes: [String: String]? = nil) {
        self.path = path
        self.name = name
        self.size = size
        self.modTime = modTime
        self.isDir = isDir
        self.id = id
        self.hashes = hashes
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        path = try c.decodeIfPresent(String.self, forKey: .path) ?? ""
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        size = try c.decodeIfPresent(Int64.self, forKey: .size) ?? 0
        modTime = try c.decodeIfPresent(String.self, forKey: .modTime)
        isDir = try c.decodeIfPresent(Bool.self, forKey: .isDir) ?? false
        id = try c.decodeIfPresent(String.self, forKey: .id)
        hashes = try c.decodeIfPresent([String: String].self, forKey: .hashes)
    }

    /// Lowercase SHA-256 hex digest reported by rclone (Google Drive reports its own SHA-256).
    public var sha256: String? {
        guard let hashes else { return nil }
        for (key, value) in hashes where key.lowercased() == "sha256" || key.lowercased() == "sha-256" {
            let clean = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if !clean.isEmpty { return clean }
        }
        return nil
    }
}

/// Live transfer stats decoded from rclone's `--use-json-log --stats 5s` lines.
public struct RcloneProgress: Equatable, Sendable {
    public var bytesTransferred: Int64
    public var totalBytes: Int64
    public var bytesPerSecond: Double
    public var etaSeconds: Double?
    public var transfersDone: Int
    public var totalTransfers: Int
    public var currentFile: String?
    /// Number of files actively uploading in parallel right now.
    public var activeTransfers: Int

    public init(bytesTransferred: Int64 = 0, totalBytes: Int64 = 0, bytesPerSecond: Double = 0,
                etaSeconds: Double? = nil, transfersDone: Int = 0, totalTransfers: Int = 0,
                currentFile: String? = nil, activeTransfers: Int = 0) {
        self.bytesTransferred = bytesTransferred
        self.totalBytes = totalBytes
        self.bytesPerSecond = bytesPerSecond
        self.etaSeconds = etaSeconds
        self.transfersDone = transfersDone
        self.totalTransfers = totalTransfers
        self.currentFile = currentFile
        self.activeTransfers = activeTransfers
    }
}

/// What one rclone invocation produced.
public struct RcloneRunResult: Equatable, Sendable {
    public var exitStatus: Int32
    public var stdout: String
    public var stderr: String
    public var lastProgress: RcloneProgress?
    public var uploadLimitHit: Bool
    public var rateLimitDetail: String?

    public init(exitStatus: Int32, stdout: String = "", stderr: String = "",
                lastProgress: RcloneProgress? = nil, uploadLimitHit: Bool = false,
                rateLimitDetail: String? = nil) {
        self.exitStatus = exitStatus
        self.stdout = stdout
        self.stderr = stderr
        self.lastProgress = lastProgress
        self.uploadLimitHit = uploadLimitHit
        self.rateLimitDetail = rateLimitDetail
    }
}

/// Protocol behind `RcloneRunner` so unit tests can fake rclone or inspect every command.
public protocol RcloneRunning: Sendable {
    func run(arguments: [String], onProgress: (@Sendable (RcloneProgress) -> Void)?) async throws -> RcloneRunResult
}

public extension RcloneRunning {
    /// Subcommands FindGood's rclone runner is ever permitted to invoke (strict allowlist).
    static var allowedVerbs: Set<String> {
        ["copy", "copyto", "lsjson", "version", "about", "listremotes"]
    }

    /// Requires the first argument to be an allowlisted read/copy verb (no leading flags before the verb).
    static func validateSafeCommand(_ arguments: [String]) throws {
        guard let first = arguments.first, !first.isEmpty else {
            throw BackupError.forbiddenCommand("")
        }
        guard !first.hasPrefix("-"), allowedVerbs.contains(first) else {
            throw BackupError.forbiddenCommand(first)
        }
    }

    /// Lists every file recursively under `remote` with SHA-256 hashes.
    /// Returns an empty list if the remote folder doesn't exist yet (first backup).
    func listRemote(remote: String) async throws -> [RcloneListItem] {
        let args = ["lsjson", "-R", "--hash", "--hash-type", "sha256", "--files-only", "--", remote]
        try Self.validateSafeCommand(args)
        let result = try await run(arguments: args, onProgress: nil)
        if result.uploadLimitHit {
            throw BackupError.uploadLimitReached(result.rateLimitDetail ?? result.stderr)
        }
        if result.exitStatus != 0 {
            if RcloneRunner.isNotFoundError(status: result.exitStatus, stderr: result.stderr) {
                return []
            }
            throw BackupError.rcloneFailed(command: "lsjson", status: result.exitStatus,
                                           detail: RcloneRunner.summarizeError(stderr: result.stderr))
        }
        return try RcloneRunner.parseListJSON(result.stdout)
    }

    /// Lists one specific file on `remote` to verify its SHA-256 and read its Drive file ID.
    func listFile(remote: String, relativePath: String) async throws -> RcloneListItem? {
        let target = RclonePath.join(remote: remote, relativePath: relativePath)
        let args = ["lsjson", "--hash", "--hash-type", "sha256", "--files-only", "--", target]
        try Self.validateSafeCommand(args)
        let result = try await run(arguments: args, onProgress: nil)
        if result.uploadLimitHit {
            throw BackupError.uploadLimitReached(result.rateLimitDetail ?? result.stderr)
        }
        if result.exitStatus != 0 {
            if RcloneRunner.isNotFoundError(status: result.exitStatus, stderr: result.stderr) {
                return nil
            }
            throw BackupError.rcloneFailed(command: "lsjson", status: result.exitStatus,
                                           detail: RcloneRunner.summarizeError(stderr: result.stderr))
        }
        let items = try RcloneRunner.parseListJSON(result.stdout)
        return items.first { !$0.isDir }
    }
}

/// Finds and runs `rclone` with JSON output, streaming progress, and clean process-group cancellation.
public final class RcloneRunner: RcloneRunning, @unchecked Sendable {
    /// UserDefaults key for a custom rclone binary path.
    public static let pathSettingKey = "backup.rclonePath"
    /// Common Homebrew and system install paths checked before asking the login shell.
    public static let standardLocations = [
        "/opt/homebrew/bin/rclone",
        "/usr/local/bin/rclone",
        "/usr/bin/rclone"
    ]

    public let executableURL: URL
    public let environment: [String: String]

    public init(executableURL: URL, environment: [String: String] = ProcessInfo.processInfo.environment) {
        self.executableURL = executableURL
        self.environment = environment
    }

    /// Locates `rclone`: explicit path setting first, then UserDefaults setting, standard install locations,
    /// then PATH via the user's login shell, then the current process PATH.
    public static func locate(
        configuredPath: String? = nil,
        defaults: UserDefaults = .standard,
        isExecutable: (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) },
        loginShellLookup: (() -> String?)? = nil,
        processPath: String? = ProcessInfo.processInfo.environment["PATH"]
    ) -> URL? {
        var candidates: [String] = []
        if let configuredPath {
            let trimmed = configuredPath.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                candidates.append((trimmed as NSString).expandingTildeInPath)
            }
        }
        if let saved = defaults.string(forKey: pathSettingKey) {
            let trimmed = saved.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                candidates.append((trimmed as NSString).expandingTildeInPath)
            }
        }
        candidates.append(contentsOf: standardLocations)
        for path in candidates where isExecutable(path) {
            return URL(fileURLWithPath: path)
        }
        let lookup = loginShellLookup ?? { defaultLoginShellLookup() }
        if let fromShell = lookup()?.trimmingCharacters(in: .whitespacesAndNewlines),
           !fromShell.isEmpty, isExecutable(fromShell) {
            return URL(fileURLWithPath: fromShell)
        }
        if let processPath {
            for dir in processPath.split(separator: ":").map(String.init) where !dir.isEmpty {
                let candidate = (dir as NSString).appendingPathComponent("rclone")
                if isExecutable(candidate) {
                    return URL(fileURLWithPath: candidate)
                }
            }
        }
        return nil
    }

    /// Convenience factory using `locate`.
    public static func detect(configuredPath: String? = nil, defaults: UserDefaults = .standard) throws -> RcloneRunner {
        guard let url = locate(configuredPath: configuredPath, defaults: defaults) else {
            throw BackupError.rcloneNotFound
        }
        return RcloneRunner(executableURL: url)
    }

    /// Asks the user's login shell for `command -v rclone` (matching how Finder-launched apps resolve PATH).
    public static func defaultLoginShellLookup(shell: String = ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh") -> String? {
        guard FileManager.default.isExecutableFile(atPath: shell) else { return nil }
        let marker = "__FINDGOOD_RCLONE__"
        let script = "printf '%s%s\\n' '\(marker)' \"$(command -v rclone 2>/dev/null)\""
        let process = Process()
        process.executableURL = URL(fileURLWithPath: shell)
        process.arguments = ["-lc", script]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        let done = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in done.signal() }
        do {
            try process.run()
        } catch {
            return nil
        }
        if done.wait(timeout: .now() + 5) == .timedOut {
            process.terminate()
            _ = done.wait(timeout: .now() + 1)
            return nil
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        let text = String(decoding: data, as: UTF8.self)
        for line in text.split(whereSeparator: \.isNewline) {
            let s = String(line)
            if s.hasPrefix(marker) {
                let found = String(s.dropFirst(marker.count)).trimmingCharacters(in: .whitespacesAndNewlines)
                return found.isEmpty ? nil : found
            }
        }
        return nil
    }

    /// Runs `rclone` in its own process group, streaming JSON progress lines from stderr.
    /// Cancelling the Swift task sends SIGTERM to the entire process group, escalating to SIGKILL after 3 s.
    public func run(arguments: [String], onProgress: (@Sendable (RcloneProgress) -> Void)?) async throws -> RcloneRunResult {
        try Self.validateSafeCommand(arguments)
        let executablePath = executableURL.path
        var env = environment
        let basePath = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"
        env["PATH"] = env["PATH"].map { basePath + ":" + $0 } ?? basePath
        let group = ProcessGroupHandle()
        return try await BlockingWork.run(onCancel: { group.terminate() }) { cancellation in
            try cancellation.check()
            return try Self.spawnAndCollect(
                executablePath: executablePath,
                arguments: arguments,
                environment: env,
                group: group,
                cancellation: cancellation,
                onProgress: onProgress
            )
        }
    }

    // MARK: - Process group execution

    private final class ProcessGroupHandle: @unchecked Sendable {
        private let lock = NSLock()
        private var pid: pid_t?
        private var cancelled = false

        func setPID(_ pid: pid_t) {
            lock.lock()
            self.pid = pid
            let shouldStop = cancelled
            lock.unlock()
            if shouldStop { _ = Darwin.kill(-pid, SIGTERM) }
        }

        func clear() {
            lock.lock()
            pid = nil
            lock.unlock()
        }

        func terminate() {
            lock.lock()
            cancelled = true
            let running = pid
            lock.unlock()
            if let running { _ = Darwin.kill(-running, SIGTERM) }
        }

        func forceKill() {
            lock.lock()
            let running = pid
            lock.unlock()
            if let running { _ = Darwin.kill(-running, SIGKILL) }
        }
    }

    private static func spawnAndCollect(
        executablePath: String,
        arguments: [String],
        environment: [String: String],
        group: ProcessGroupHandle,
        cancellation: BlockingWork.Cancellation,
        onProgress: (@Sendable (RcloneProgress) -> Void)?
    ) throws -> RcloneRunResult {
        var outPipe: [Int32] = [0, 0]
        var errPipe: [Int32] = [0, 0]
        guard pipe(&outPipe) == 0 else {
            throw FindGoodError.invalid("Could not open stdout pipe for rclone.")
        }
        guard pipe(&errPipe) == 0 else {
            close(outPipe[0]); close(outPipe[1])
            throw FindGoodError.invalid("Could not open stderr pipe for rclone.")
        }

        var fileActions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&fileActions)
        defer { posix_spawn_file_actions_destroy(&fileActions) }
        posix_spawn_file_actions_addopen(&fileActions, STDIN_FILENO, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_adddup2(&fileActions, outPipe[1], STDOUT_FILENO)
        posix_spawn_file_actions_adddup2(&fileActions, errPipe[1], STDERR_FILENO)
        posix_spawn_file_actions_addclose(&fileActions, outPipe[0])
        posix_spawn_file_actions_addclose(&fileActions, outPipe[1])
        posix_spawn_file_actions_addclose(&fileActions, errPipe[0])
        posix_spawn_file_actions_addclose(&fileActions, errPipe[1])

        var attr: posix_spawnattr_t?
        posix_spawnattr_init(&attr)
        defer { posix_spawnattr_destroy(&attr) }
        // Place rclone into its own process group (pgid == child pid) so cancel terminates the group.
        posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_SETPGROUP))
        posix_spawnattr_setpgroup(&attr, 0)

        let argvStrings = [executablePath] + arguments
        var argv: [UnsafeMutablePointer<CChar>?] = argvStrings.map { strdup($0) }
        argv.append(nil)
        defer { for ptr in argv { free(ptr) } }

        let envStrings = environment.map { "\($0.key)=\($0.value)" }
        var envp: [UnsafeMutablePointer<CChar>?] = envStrings.map { strdup($0) }
        envp.append(nil)
        defer { for ptr in envp { free(ptr) } }

        var pid: pid_t = 0
        let spawnStatus = posix_spawn(&pid, executablePath, &fileActions, &attr, argv, envp)
        // Parent closes write ends immediately so EOF is observed when child exits.
        close(outPipe[1])
        close(errPipe[1])
        guard spawnStatus == 0 else {
            close(outPipe[0])
            close(errPipe[0])
            throw BackupError.rcloneFailed(command: arguments.first ?? "", status: spawnStatus,
                                           detail: String(cString: strerror(spawnStatus)))
        }
        group.setPID(pid)
        defer { group.clear() }

        let outHandle = FileHandle(fileDescriptor: outPipe[0], closeOnDealloc: true)
        let errHandle = FileHandle(fileDescriptor: errPipe[0], closeOnDealloc: true)

        let collector = StreamCollector(onProgress: onProgress)
        let ioGroup = DispatchGroup()

        ioGroup.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            defer { ioGroup.leave() }
            while let chunk = try? outHandle.read(upToCount: 65_536), !chunk.isEmpty {
                collector.appendStdout(chunk)
            }
        }

        ioGroup.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            defer { ioGroup.leave() }
            while let chunk = try? errHandle.read(upToCount: 16_384), !chunk.isEmpty {
                collector.appendStderr(chunk)
            }
            collector.flushStderr()
        }

        var rawStatus: Int32 = 0
        var cancelledAt: Date?
        while true {
            let waited = waitpid(pid, &rawStatus, WNOHANG)
            if waited == pid { break }
            if waited < 0 {
                if errno == EINTR { continue }
                break
            }
            if cancellation.isCancelled {
                if let started = cancelledAt {
                    if Date().timeIntervalSince(started) >= 3.0 {
                        group.forceKill()
                        _ = waitpid(pid, &rawStatus, 0)
                        break
                    }
                } else {
                    cancelledAt = Date()
                    group.terminate()
                }
            }
            usleep(50_000) // 50 ms
        }

        ioGroup.wait()
        if cancellation.isCancelled { throw CancellationError() }

        let exitCode = decodeExitStatus(rawStatus)
        let snapshot = collector.finish()
        let (limitHit, limitDetail) = detectUploadOrRateLimit(status: exitCode, stderr: snapshot.stderr)
        return RcloneRunResult(
            exitStatus: exitCode,
            stdout: snapshot.stdout,
            stderr: snapshot.stderr,
            lastProgress: snapshot.lastProgress,
            uploadLimitHit: limitHit,
            rateLimitDetail: limitDetail
        )
    }

    private static func decodeExitStatus(_ rawStatus: Int32) -> Int32 {
        // WIFEXITED: (status & 0x7f) == 0 -> WEXITSTATUS: (status >> 8) & 0xff
        if (rawStatus & 0x7f) == 0 {
            return (rawStatus >> 8) & 0xff
        }
        // Terminated by signal: return 128 + signal
        return 128 + (rawStatus & 0x7f)
    }

    private final class StreamCollector: @unchecked Sendable {
        private let lock = NSLock()
        private var stdoutData = Data()
        private var stderrData = Data()
        private var pendingLine = Data()
        private var lastProgress: RcloneProgress?
        private let onProgress: (@Sendable (RcloneProgress) -> Void)?

        init(onProgress: (@Sendable (RcloneProgress) -> Void)?) {
            self.onProgress = onProgress
        }

        func appendStdout(_ chunk: Data) {
            lock.lock()
            stdoutData.append(chunk)
            lock.unlock()
        }

        func appendStderr(_ chunk: Data) {
            var linesToParse: [String] = []
            lock.lock()
            stderrData.append(chunk)
            pendingLine.append(chunk)
            while let nl = pendingLine.firstIndex(of: 0x0A) {
                let lineData = pendingLine.subdata(in: pendingLine.startIndex..<nl)
                pendingLine.removeSubrange(pendingLine.startIndex...nl)
                if !lineData.isEmpty {
                    linesToParse.append(String(decoding: lineData, as: UTF8.self))
                }
            }
            lock.unlock()
            for line in linesToParse {
                if let progress = RcloneRunner.parseProgressLine(line) {
                    lock.lock()
                    lastProgress = progress
                    lock.unlock()
                    onProgress?(progress)
                }
            }
        }

        func flushStderr() {
            var remainder: String?
            lock.lock()
            if !pendingLine.isEmpty {
                remainder = String(decoding: pendingLine, as: UTF8.self)
                pendingLine.removeAll()
            }
            lock.unlock()
            if let remainder, let progress = RcloneRunner.parseProgressLine(remainder) {
                lock.lock()
                lastProgress = progress
                lock.unlock()
                onProgress?(progress)
            }
        }

        func finish() -> (stdout: String, stderr: String, lastProgress: RcloneProgress?) {
            lock.lock()
            defer { lock.unlock() }
            return (
                String(decoding: stdoutData, as: UTF8.self),
                String(decoding: stderrData, as: UTF8.self),
                lastProgress
            )
        }
    }

    // MARK: - Parsing helpers

    /// Decodes `rclone lsjson` output (array, single object, or empty output).
    public static func parseListJSON(_ text: String) throws -> [RcloneListItem] {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        let data = Data(trimmed.utf8)
        let decoder = JSONDecoder()
        if trimmed.hasPrefix("[") {
            return try decoder.decode([RcloneListItem].self, from: data)
        }
        let single = try decoder.decode(RcloneListItem.self, from: data)
        return [single]
    }

    private struct RawLogLine: Decodable {
        var level: String?
        var msg: String?
        var stats: RawStats?
    }

    private struct RawStats: Decodable {
        var bytes: Int64?
        var totalBytes: Int64?
        var speed: Double?
        var eta: Double?
        var transfers: Int?
        var totalTransfers: Int?
        var transferring: [RawTransferring]?
    }

    private struct RawTransferring: Decodable {
        var name: String?
    }

    /// Parses one JSON log line emitted by `rclone --use-json-log --stats 5s`.
    public static func parseProgressLine(_ line: String) -> RcloneProgress? {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("{"), let data = trimmed.data(using: .utf8),
              let parsed = try? JSONDecoder().decode(RawLogLine.self, from: data),
              let stats = parsed.stats else { return nil }
        return RcloneProgress(
            bytesTransferred: stats.bytes ?? 0,
            totalBytes: stats.totalBytes ?? 0,
            bytesPerSecond: stats.speed ?? 0,
            etaSeconds: stats.eta,
            transfersDone: stats.transfers ?? 0,
            totalTransfers: stats.totalTransfers ?? 0,
            currentFile: stats.transferring?.first?.name,
            activeTransfers: stats.transferring?.count ?? 0
        )
    }

    /// Detects Google Drive daily upload limit or rate-limit errors in rclone stderr (plain or JSON logs).
    public static func detectUploadOrRateLimit(status: Int32, stderr: String) -> (hit: Bool, detail: String?) {
        guard status != 0 || !stderr.isEmpty else { return (false, nil) }
        let needles = [
            "userratelimitexceeded",
            "ratelimitexceeded",
            "uploadlimitexceeded",
            "dailylimitexceeded",
            "quotaexceeded",
            "user rate limit exceeded",
            "stopped due to upload limit",
            "max transfer limit reached",
            "error 429",
            "too many requests"
        ]
        // Prefer matching inside JSON error log messages when present.
        for rawLine in stderr.split(whereSeparator: \.isNewline) {
            let line = String(rawLine).trimmingCharacters(in: .whitespacesAndNewlines)
            let message: String
            if line.hasPrefix("{"), let data = line.data(using: .utf8),
               let parsed = try? JSONDecoder().decode(RawLogLine.self, from: data),
               let msg = parsed.msg {
                message = msg
            } else {
                message = line
            }
            let lower = message.lowercased()
            if needles.contains(where: { lower.contains($0) })
                || (lower.contains("error 403") && (lower.contains("limit") || lower.contains("quota"))) {
                return (true, message)
            }
        }
        return (false, nil)
    }

    /// Whether `rclone lsjson` failed simply because the target folder or file doesn't exist yet.
    public static func isNotFoundError(status: Int32, stderr: String) -> Bool {
        if status == 3 || status == 4 { return true }
        let lower = stderr.lowercased()
        return lower.contains("directory not found")
            || lower.contains("object not found")
            || lower.contains("file not found")
            || lower.contains("not found")
    }

    /// Extracts the most useful human-readable error line from rclone stderr (JSON or plain text).
    public static func summarizeError(stderr: String) -> String {
        var lastErrorMsg: String?
        for rawLine in stderr.split(whereSeparator: \.isNewline) {
            let line = String(rawLine).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }
            if line.hasPrefix("{"), let data = line.data(using: .utf8),
               let parsed = try? JSONDecoder().decode(RawLogLine.self, from: data),
               let msg = parsed.msg {
                if parsed.level?.lowercased() == "error" || parsed.level?.lowercased() == "critical" {
                    lastErrorMsg = msg
                } else if lastErrorMsg == nil {
                    lastErrorMsg = msg
                }
            } else {
                lastErrorMsg = line
            }
        }
        return lastErrorMsg ?? ""
    }
}
