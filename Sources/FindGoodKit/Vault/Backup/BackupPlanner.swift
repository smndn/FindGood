import Foundation
import Darwin

/// One file that needs attention in a Google Drive backup plan.
public struct BackupPlanItem: Codable, Equatable, Sendable {
    public enum Reason: String, Codable, Sendable {
        /// Not present on Google Drive yet.
        case missing
        /// Present on Google Drive with a different byte size.
        case sizeChanged
        /// Present on Google Drive with the same size, but a different SHA-256.
        case hashMismatch
    }

    /// Relative to the master root (`RawFootage/MAY-26/BOM-KUL/IMG_7513.MOV`).
    public var relativePath: String
    public var bytes: Int64
    public var modified: Date
    public var reason: Reason
    public var remoteBytes: Int64?
    public var remoteSha256: String?
    public var remoteId: String?
    /// Sortable trip month key when under a dated trip folder (e.g. `"2026-05"`), else nil.
    public var tripMonth: String?
    /// Folder prefix of the trip (e.g. `"RawFootage/MAY-26/BOM-KUL"`), when under a dated trip folder.
    public var tripFolder: String?
    /// True when a file already exists at this path on Drive with different content; never re-sent unless allowed.
    public var requiresOverwriteApproval: Bool

    public init(
        relativePath: String,
        bytes: Int64,
        modified: Date,
        reason: Reason,
        remoteBytes: Int64? = nil,
        remoteSha256: String? = nil,
        remoteId: String? = nil,
        tripMonth: String? = nil,
        tripFolder: String? = nil,
        requiresOverwriteApproval: Bool = false
    ) {
        self.relativePath = relativePath
        self.bytes = bytes
        self.modified = modified
        self.reason = reason
        self.remoteBytes = remoteBytes
        self.remoteSha256 = remoteSha256
        self.remoteId = remoteId
        self.tripMonth = tripMonth
        self.tripFolder = tripFolder
        self.requiresOverwriteApproval = requiresOverwriteApproval
    }
}

/// Persisted backup plan comparing master folders with the Google Drive remote.
public struct BackupPlan: Codable, Equatable, Sendable {
    public static let currentSchema = "findgood.backup.plan.v1"

    public var schema: String
    public var createdAt: Date
    public var masterRoot: String
    public var remote: String
    public var folders: [String]
    public var totalFiles: Int
    public var totalBytes: Int64
    public var alreadyBackedUpFiles: Int
    public var alreadyBackedUpBytes: Int64
    /// Files to upload or inspect, ordered newest trips first, then the rest oldest-first.
    public var items: [BackupPlanItem]

    public init(
        createdAt: Date = Date(),
        masterRoot: String,
        remote: String,
        folders: [String],
        totalFiles: Int,
        totalBytes: Int64,
        alreadyBackedUpFiles: Int,
        alreadyBackedUpBytes: Int64,
        items: [BackupPlanItem]
    ) {
        self.schema = Self.currentSchema
        self.createdAt = createdAt
        self.masterRoot = masterRoot
        self.remote = remote
        self.folders = folders
        self.totalFiles = totalFiles
        self.totalBytes = totalBytes
        self.alreadyBackedUpFiles = alreadyBackedUpFiles
        self.alreadyBackedUpBytes = alreadyBackedUpBytes
        self.items = items
    }

    public var bytesToUpload: Int64 { items.reduce(0) { $0 + $1.bytes } }
    public var mismatches: [BackupPlanItem] { items.filter { $0.reason == .hashMismatch } }
}

/// Walks the chosen master folders, compares with the remote rclone listing, orders newest trips first
/// (then the rest oldest-first), and persists the plan in its `BackupLedgerStore` (the base's state folder, never the
/// master).
public struct BackupPlanner: Sendable {
    public struct LocalFile: Equatable, Sendable {
        public var url: URL
        public var relativePath: String
        public var bytes: Int64
        public var modified: Date
        public var tripMonth: String?
        public var tripFolder: String?
    }

    public let masterRoot: URL
    public let remote: String
    public let folders: [String]
    public let runner: any RcloneRunning
    public let store: BackupLedgerStore
    public let clock: @Sendable () -> Date

    public init(
        masterRoot: URL,
        remote: String,
        folders: [String] = ["RawFootage"],
        runner: any RcloneRunning,
        store: BackupLedgerStore,
        clock: @Sendable @escaping () -> Date = { Date() }
    ) {
        self.masterRoot = masterRoot.standardizedFileURL
        self.remote = remote
        self.folders = folders.isEmpty ? [""] : folders
        self.runner = runner
        self.store = store
        self.clock = clock
    }

    /// Walks local folders, fetches remote SHA-256 listings, compares them, and persists the plan and ledger.
    public func buildPlan(locationId: String? = nil) async throws -> BackupPlan {
        let now = clock()
        let folderEntries = try validatedFolderEntries()
        let cleanFolders = folderEntries.map(\.relative)
        let localFiles = try scanLocalFiles(validatedFolders: folderEntries)
        var remoteByPath: [String: RcloneListItem] = [:]

        for folder in cleanFolders {
            let target = folder.isEmpty ? remote : RclonePath.join(remote: remote, relativePath: folder)
            let remoteItems = try await runner.listRemote(remote: target)
            for item in remoteItems where !item.isDir {
                let itemPath = RclonePath.normalize(item.path)
                let fullRelative = folder.isEmpty ? itemPath : RclonePath.normalize(folder + "/" + itemPath)
                remoteByPath[fullRelative] = item
            }
        }

        var ledger = store.loadLedger() ?? BackupLedger(
            locationId: locationId ?? store.locationId ?? VaultID.make("loc"),
            remote: remote,
            folders: cleanFolders,
            updatedAt: now
        )
        if let locationId, !locationId.isEmpty { ledger.locationId = locationId }
        ledger.remote = remote
        ledger.masterRoot = masterRoot.path
        ledger.folders = cleanFolders

        var totalBytes: Int64 = 0
        var backedUpFiles = 0
        var backedUpBytes: Int64 = 0
        var pending: [BackupPlanItem] = []

        for file in localFiles {
            totalBytes += file.bytes
            guard let remoteItem = remoteByPath[file.relativePath] else {
                pending.append(BackupPlanItem(
                    relativePath: file.relativePath,
                    bytes: file.bytes,
                    modified: file.modified,
                    reason: .missing,
                    tripMonth: file.tripMonth,
                    tripFolder: file.tripFolder,
                    requiresOverwriteApproval: false
                ))
                continue
            }

            if remoteItem.size != file.bytes {
                pending.append(BackupPlanItem(
                    relativePath: file.relativePath,
                    bytes: file.bytes,
                    modified: file.modified,
                    reason: .sizeChanged,
                    remoteBytes: remoteItem.size,
                    remoteSha256: remoteItem.sha256,
                    remoteId: remoteItem.id,
                    tripMonth: file.tripMonth,
                    tripFolder: file.tripFolder,
                    requiresOverwriteApproval: true
                ))
                continue
            }

            // Same path and byte size: verify SHA-256 before counting as backed up.
            if let remoteSha = remoteItem.sha256 {
                let localSha = try ledger.cachedOrComputeHash(
                    relativePath: file.relativePath,
                    fileURL: file.url,
                    byteSize: file.bytes,
                    modified: file.modified
                )
                if localSha.lowercased() == remoteSha.lowercased() {
                    backedUpFiles += 1
                    backedUpBytes += file.bytes
                    var entry = ledger.entries[file.relativePath] ?? BackupLedgerEntry(
                        relativePath: file.relativePath,
                        bytes: file.bytes,
                        updatedAt: now
                    )
                    entry.bytes = file.bytes
                    entry.localSha256 = localSha
                    entry.remoteSha256 = remoteSha
                    entry.remoteId = remoteItem.id ?? entry.remoteId
                    entry.verifiedAt = entry.verifiedAt ?? now
                    entry.state = .verified
                    entry.problem = nil
                    entry.updatedAt = now
                    ledger.entries[file.relativePath] = entry
                } else {
                    let message = "File on Google Drive doesn't match the master copy (different checksum): \(file.relativePath)"
                    ledger.entries[file.relativePath] = BackupLedgerEntry(
                        relativePath: file.relativePath,
                        bytes: file.bytes,
                        localSha256: localSha,
                        remoteSha256: remoteSha,
                        remoteId: remoteItem.id,
                        verifiedAt: nil,
                        state: .hashMismatch,
                        clipId: ledger.entries[file.relativePath]?.clipId,
                        clipLocation: nil,
                        problem: message,
                        updatedAt: now
                    )
                    pending.append(BackupPlanItem(
                        relativePath: file.relativePath,
                        bytes: file.bytes,
                        modified: file.modified,
                        reason: .hashMismatch,
                        remoteBytes: remoteItem.size,
                        remoteSha256: remoteSha,
                        remoteId: remoteItem.id,
                        tripMonth: file.tripMonth,
                        tripFolder: file.tripFolder,
                        requiresOverwriteApproval: true
                    ))
                }
            } else if let existing = ledger.entries[file.relativePath],
                      existing.isVerified,
                      existing.bytes == file.bytes,
                      let remoteId = remoteItem.id, !remoteId.isEmpty,
                      existing.remoteId == remoteId,
                      let verifiedSha = existing.localSha256,
                      (try? ledger.cachedOrComputeHash(
                          relativePath: file.relativePath,
                          fileURL: file.url,
                          byteSize: file.bytes,
                          modified: file.modified
                      ))?.lowercased() == verifiedSha.lowercased() {
                // Previously verified by SHA-256 for this exact remote object and matching current local file.
                backedUpFiles += 1
                backedUpBytes += file.bytes
            } else {
                // Remote did not report a SHA-256 and we have no verified record: never assume it matches.
                pending.append(BackupPlanItem(
                    relativePath: file.relativePath,
                    bytes: file.bytes,
                    modified: file.modified,
                    reason: .missing,
                    remoteBytes: remoteItem.size,
                    remoteSha256: nil,
                    remoteId: remoteItem.id,
                    tripMonth: file.tripMonth,
                    tripFolder: file.tripFolder,
                    requiresOverwriteApproval: false
                ))
            }
        }

        let ordered = Self.orderItems(pending)
        let planTime = Date(timeIntervalSince1970: floor(now.timeIntervalSince1970))
        let plan = BackupPlan(
            createdAt: planTime,
            masterRoot: masterRoot.path,
            remote: remote,
            folders: cleanFolders,
            totalFiles: localFiles.count,
            totalBytes: totalBytes,
            alreadyBackedUpFiles: backedUpFiles,
            alreadyBackedUpBytes: backedUpBytes,
            items: ordered
        )

        if let firstMismatch = ordered.first(where: { $0.reason == .hashMismatch }) {
            ledger.lastProblem = "File on Google Drive doesn't match the master copy (different checksum): \(firstMismatch.relativePath)"
        }
        ledger.updatedAt = now
        try store.saveLedgerPreservingPause(&ledger)
        try store.savePlan(plan)

        let bytesRemaining = max(Int64(0), totalBytes - backedUpBytes)
        let eta: Double?
        if bytesRemaining == 0 {
            eta = 0
        } else if let speed = ledger.measuredBytesPerSecond, speed > 0 {
            eta = Double(bytesRemaining) / speed
        } else {
            eta = nil
        }
        let status = BackupStatus(
            locationId: ledger.locationId,
            filesTotal: localFiles.count,
            filesBackedUp: backedUpFiles,
            bytesTotal: totalBytes,
            bytesBackedUp: backedUpBytes,
            bytesToday: ledger.bytesSent(before: now),
            paused: ledger.paused,
            lastProblem: ledger.lastProblem,
            updated: now,
            bytesPerSecond: ledger.measuredBytesPerSecond,
            estimatedSecondsRemaining: eta
        )
        try store.saveStatus(status)
        return plan
    }

    // MARK: - Local scanning & exclusions

    /// Walks the chosen folders under `masterRoot`, skipping excluded folders and hidden files.
    public func scanLocalFiles() throws -> [LocalFile] {
        try scanLocalFiles(validatedFolders: try validatedFolderEntries())
    }

    private func scanLocalFiles(validatedFolders: [(relative: String, url: URL)]) throws -> [LocalFile] {
        let keys: [URLResourceKey] = [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey]
        var seenPaths = Set<String>()
        var files: [LocalFile] = []

        for (folder, walkRoot) in validatedFolders {
            guard let walker = FileManager.default.enumerator(
                at: walkRoot,
                includingPropertiesForKeys: keys,
                options: []
            ) else {
                throw FindGoodError.unreadable(walkRoot.path)
            }

            for case let url as URL in walker {
                let name = url.lastPathComponent
                if Self.shouldExclude(component: name) {
                    walker.skipDescendants()
                    continue
                }
                guard let values = try? url.resourceValues(forKeys: Set(keys)) else { continue }
                if values.isSymbolicLink == true {
                    walker.skipDescendants()
                    continue
                }
                if values.isDirectory == true { continue }
                guard values.isRegularFile == true else { continue }

                let relative = Self.relativePath(of: url, under: masterRoot)
                guard !relative.isEmpty else { continue }
                let components = relative.split(separator: "/").map(String.init)
                if components.contains(where: { Self.shouldExclude(component: $0) }) { continue }
                guard seenPaths.insert(relative).inserted else { continue }

                let (tripMonth, tripFolder) = Self.extractTrip(relativePath: relative, rootFolder: folder)
                files.append(LocalFile(
                    url: url,
                    relativePath: relative,
                    bytes: Int64(values.fileSize ?? 0),
                    modified: values.contentModificationDate ?? .distantPast,
                    tripMonth: tripMonth,
                    tripFolder: tripFolder
                ))
            }
        }
        return files
    }

    /// Excludes Final Cut libraries (`*.fcpbundle`, `FCPX-Files`), hidden files/folders, `.incoming`, and `.findgood*`.
    public static func shouldExclude(component: String) -> Bool {
        if component.isEmpty { return true }
        if component == ".incoming" || component.hasPrefix(".findgood") || component.hasPrefix(".") {
            return true
        }
        let lower = component.lowercased()
        if lower == "fcpx-files" || lower.hasSuffix(".fcpbundle") {
            return true
        }
        return false
    }

    // MARK: - Ordering: newest trips first, then the rest oldest-first

    /// Orders plan items with newest dated trips first, and non-trip files ("the rest") oldest-first.
    public static func orderItems(_ items: [BackupPlanItem]) -> [BackupPlanItem] {
        // Compute each trip folder's newest modification date so two trips in the same month order newest-first.
        var newestInTrip: [String: Date] = [:]
        for item in items {
            guard let tripFolder = item.tripFolder else { continue }
            if let existing = newestInTrip[tripFolder] {
                if item.modified > existing { newestInTrip[tripFolder] = item.modified }
            } else {
                newestInTrip[tripFolder] = item.modified
            }
        }

        return items.sorted { a, b in
            switch (a.tripMonth, b.tripMonth) {
            case let (am?, bm?):
                if am != bm { return am > bm } // Newest trip month first
                let af = a.tripFolder ?? ""
                let bf = b.tripFolder ?? ""
                if af != bf {
                    let ad = newestInTrip[af] ?? a.modified
                    let bd = newestInTrip[bf] ?? b.modified
                    if ad != bd { return ad > bd } // Newer trip within same month first
                    return af < bf
                }
                return a.relativePath < b.relativePath
            case (.some, .none):
                return true // Dated trips come before the rest
            case (.none, .some):
                return false
            case (.none, .none):
                // The rest: oldest first
                if a.modified != b.modified { return a.modified < b.modified }
                return a.relativePath < b.relativePath
            }
        }
    }

    /// Finds a trip month folder (`MAY-26`, `DEC-25`, `2026-05`) and trip folder prefix in `relativePath`.
    static func extractTrip(relativePath: String, rootFolder: String) -> (month: String?, tripFolder: String?) {
        let components = relativePath.split(separator: "/").map(String.init)
        guard components.count >= 2 else { return (nil, nil) }
        let foldersOnly = Array(components.dropLast())
        for (idx, folder) in foldersOnly.enumerated() {
            if let month = parseFolderMonth(folder) {
                // Include one subfolder below the month folder (the route, e.g. MAY-26/BOM-KUL) when present.
                let endIdx = min(idx + 1, foldersOnly.count - 1)
                let prefix = foldersOnly[0...endIdx].joined(separator: "/")
                return (month, prefix)
            }
        }
        return (nil, nil)
    }

    /// Parses a folder name like `MAY-26`, `DEC_25`, or `2026-05` into sortable `YYYY-MM`.
    static func parseFolderMonth(_ folder: String) -> String? {
        let months = ["JAN", "FEB", "MAR", "APR", "MAY", "JUN", "JUL", "AUG", "SEP", "OCT", "NOV", "DEC"]
        let parts = folder.uppercased().split(whereSeparator: { $0 == "-" || $0 == "_" || $0 == " " }).map(String.init)
        guard parts.count == 2 else { return nil }
        if parts[0].count >= 3, let monthIdx = months.firstIndex(of: String(parts[0].prefix(3))),
           let year = Int(parts[1]), (0...99).contains(year) || (1990...2100).contains(year) {
            let fullYear = year < 100 ? 2000 + year : year
            return String(format: "%04d-%02d", fullYear, monthIdx + 1)
        }
        if let year = Int(parts[0]), (1990...2100).contains(year),
           let month = Int(parts[1]), (1...12).contains(month) {
            return String(format: "%04d-%02d", year, month)
        }
        return nil
    }

    private func validatedFolderEntries() throws -> [(relative: String, url: URL)] {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: masterRoot.path, isDirectory: &isDir), isDir.boolValue else {
            throw BackupError.masterNotFound(masterRoot.path)
        }
        guard let realMaster = Self.realPath(of: masterRoot) else {
            throw BackupError.masterNotFound(masterRoot.path)
        }
        let realMasterPrefix = realMaster.hasSuffix("/") ? realMaster : realMaster + "/"

        var result: [(relative: String, url: URL)] = []
        for raw in folders {
            if raw.isEmpty || raw == "." {
                result.append(("", masterRoot))
                continue
            }
            if raw.hasPrefix("/") || raw.hasPrefix("\\") || raw.hasPrefix("~") || raw.contains("\0") {
                throw BackupError.invalidPlan("Backup refuses folder \"\(raw)\": folders must be relative paths inside the master root.")
            }
            let slashNormalized = raw.replacingOccurrences(of: "\\", with: "/")
            guard VaultPath.isSafe(slashNormalized) else {
                throw BackupError.invalidPlan("Backup refuses folder \"\(raw)\": folders must stay inside the master root.")
            }
            let cleaned = RclonePath.normalize(slashNormalized)
            let parts = cleaned.split(separator: "/").map(String.init)
            guard !cleaned.isEmpty, !parts.contains(".."), !parts.contains(".") else {
                throw BackupError.invalidPlan("Backup refuses folder \"\(raw)\": folders must stay inside the master root.")
            }
            let walkRoot: URL
            do {
                walkRoot = try VaultPath.file(cleaned, under: masterRoot)
            } catch {
                throw BackupError.invalidPlan("Backup refuses folder \"\(raw)\": folders must stay inside the master root.")
            }

            // Walk every component below masterRoot with lstat so neither the folder nor any parent inside masterRoot can be a symlink.
            var cursor = masterRoot
            for part in parts {
                cursor = cursor.appendingPathComponent(part, isDirectory: true)
                var info = stat()
                guard lstat(cursor.path, &info) == 0 else {
                    throw BackupError.folderNotFound(raw)
                }
                let mode = info.st_mode & S_IFMT
                if mode == S_IFLNK {
                    throw BackupError.invalidPlan("Backup refuses symlinked folder \"\(raw)\".")
                }
                guard mode == S_IFDIR else {
                    throw BackupError.folderNotFound(raw)
                }
            }

            guard let realWalk = Self.realPath(of: walkRoot) else {
                throw BackupError.folderNotFound(raw)
            }
            guard realWalk.hasPrefix(realMasterPrefix) else {
                throw BackupError.invalidPlan("Backup refuses folder \"\(raw)\": it leads outside the master root.")
            }
            result.append((cleaned, walkRoot))
        }
        return result
    }

    private static func realPath(of url: URL) -> String? {
        guard let resolved = Darwin.realpath(url.path, nil) else { return nil }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    static func relativePath(of url: URL, under root: URL) -> String {
        let rootPath = root.standardizedFileURL.path
        let prefix = rootPath.hasSuffix("/") ? rootPath : rootPath + "/"
        let filePath = url.standardizedFileURL.path
        guard filePath.hasPrefix(prefix) else { return "" }
        let suffix = String(filePath.dropFirst(prefix.count))
        return RclonePath.normalize(suffix)
    }
}
