import Foundation
import Darwin

/// Keeps the home base's state folder from growing without bound (export results and upload spools).
/// Cleans up oldest items first and never touches active/in-flight export jobs or anything outside `stateFolder`.
public enum HomeBaseHousekeeping {
    /// Finished export results older than this are removed (24 hours).
    public static let defaultExportMaxAge: TimeInterval = 24 * 3600
    /// Abandoned upload spools older than this are removed (7 days).
    public static let defaultSpoolMaxAge: TimeInterval = 7 * 24 * 3600
    /// Marker file written inside `jobs/<id>/` once a finished export result has been downloaded completely.
    public static let downloadedMarker = ".downloaded"

    public struct Report: Equatable, Sendable {
        public var removedExports: [String] = []
        public var removedSpools: [String] = []
        public var bytesFreed: Int64 = 0

        public init(removedExports: [String] = [], removedSpools: [String] = [], bytesFreed: Int64 = 0) {
            self.removedExports = removedExports
            self.removedSpools = removedSpools
            self.bytesFreed = bytesFreed
        }
    }

    /// Cleans expired or already-downloaded export results (`jobs/`) and abandoned upload spools (`incoming-bodies/`,
    /// `uploads/`) under `stateFolder`, removing oldest items first.
    @discardableResult
    public static func clean(
        stateFolder: URL,
        now: Date = Date(),
        exportMaxAge: TimeInterval = defaultExportMaxAge,
        spoolMaxAge: TimeInterval = defaultSpoolMaxAge
    ) -> Report {
        var report = Report()
        let fm = FileManager.default

        // 1. Export results: remove once downloaded, or once older than exportMaxAge (24 h), oldest first.
        let jobsDir = stateFolder.appendingPathComponent("jobs", isDirectory: true)
        if let jobFolders = try? fm.contentsOfDirectory(at: jobsDir, includingPropertiesForKeys: [.contentModificationDateKey, .isDirectoryKey]) {
            var candidates: [(url: URL, ageDate: Date)] = []
            for dir in jobFolders where !dir.lastPathComponent.hasPrefix(".") {
                let jobURL = dir.appendingPathComponent("job.json")
                let job = (try? Data(contentsOf: jobURL)).flatMap { try? VaultJSON.decoder.decode(VaultJob.self, from: $0) }
                if let job, job.state == .queued || job.state == .running { continue }
                let downloaded = fm.fileExists(atPath: dir.appendingPathComponent(downloadedMarker).path)
                let timestamp = job?.finished ?? job?.created ?? newestModificationDate(of: dir) ?? .distantPast
                if downloaded || now.timeIntervalSince(timestamp) >= exportMaxAge {
                    candidates.append((dir, timestamp))
                }
            }
            candidates.sort { a, b in
                if a.ageDate != b.ageDate { return a.ageDate < b.ageDate }
                return a.url.lastPathComponent < b.url.lastPathComponent
            }
            for item in candidates {
                let bytes = folderSize(item.url)
                if (try? fm.removeItem(at: item.url)) != nil {
                    report.removedExports.append(item.url.lastPathComponent)
                    report.bytesFreed += bytes
                }
            }
        }

        // 2. Abandoned upload spools: remove anything older than spoolMaxAge (7 days), oldest first.
        var spoolCandidates: [(url: URL, ageDate: Date)] = []
        for sub in ["incoming-bodies", "uploads"] {
            let dir = stateFolder.appendingPathComponent(sub, isDirectory: true)
            guard let items = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey]) else { continue }
            for item in items where !item.lastPathComponent.hasPrefix(".") {
                let timestamp = newestModificationDate(of: item) ?? .distantPast
                if now.timeIntervalSince(timestamp) >= spoolMaxAge {
                    spoolCandidates.append((item, timestamp))
                }
            }
        }
        spoolCandidates.sort { a, b in
            if a.ageDate != b.ageDate { return a.ageDate < b.ageDate }
            return a.url.lastPathComponent < b.url.lastPathComponent
        }
        for item in spoolCandidates {
            let bytes = folderSize(item.url)
            if (try? fm.removeItem(at: item.url)) != nil {
                report.removedSpools.append(item.url.lastPathComponent)
                report.bytesFreed += bytes
            }
        }

        return report
    }

    /// Total bytes of regular files inside `url` (or `url` itself if it is a regular file). Never follows symlinks.
    public static func folderSize(_ url: URL) -> Int64 {
        var info = stat()
        guard lstat(url.path, &info) == 0 else { return 0 }
        let mode = info.st_mode & S_IFMT
        if mode == S_IFLNK { return 0 }
        if mode == S_IFREG { return Int64(info.st_size) }
        guard mode == S_IFDIR else { return 0 }

        var total: Int64 = 0
        guard let enumerator = FileManager.default.enumerator(
            at: url,
            includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey],
            options: [.skipsPackageDescendants]
        ) else { return 0 }

        while let item = enumerator.nextObject() as? URL {
            guard let values = try? item.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]) else { continue }
            if values.isSymbolicLink == true {
                enumerator.skipDescendants()
                continue
            }
            if values.isRegularFile == true {
                total += Int64(values.fileSize ?? 0)
            }
        }
        return total
    }

    private static func newestModificationDate(of url: URL) -> Date? {
        var info = stat()
        guard lstat(url.path, &info) == 0 else { return nil }
        let mode = info.st_mode & S_IFMT
        if mode == S_IFLNK { return nil }
        var newest = Date(timeIntervalSince1970: Double(info.st_mtimespec.tv_sec) + Double(info.st_mtimespec.tv_nsec) / 1_000_000_000.0)
        guard mode == S_IFDIR else { return newest }
        if let enumerator = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.contentModificationDateKey, .isSymbolicLinkKey]) {
            while let item = enumerator.nextObject() as? URL {
                guard let values = try? item.resourceValues(forKeys: [.contentModificationDateKey, .isSymbolicLinkKey]) else { continue }
                if values.isSymbolicLink == true { enumerator.skipDescendants(); continue }
                if let m = values.contentModificationDate, m > newest { newest = m }
            }
        }
        return newest
    }
}
