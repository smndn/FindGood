import Foundation
import Darwin

/// Keeps the home base's state folder from growing without bound (export results and upload spools). It only ever
/// deletes what FindGood made, recognised by its own marks: `jobs/job_…` folders whose `job.json` names that job and
/// says it is done or failed, and `incoming-bodies/body-<uuid>` / `intake-<uuid>` files. Everything else (a folder the
/// state folder happened to hold, a symlink, a job still running) is left alone, and symlinks are never followed.
public enum HomeBaseHousekeeping {
    /// Finished export results older than this are removed (24 hours). Never sooner: a client may read a result in
    /// parts (Range requests), resume, or fetch it twice.
    public static let defaultExportMaxAge: TimeInterval = 24 * 3600
    /// Abandoned upload spools older than this are removed (7 days).
    public static let defaultSpoolMaxAge: TimeInterval = 7 * 24 * 3600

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

    /// Cleans finished export results older than `exportMaxAge` (`jobs/`) and abandoned upload spools older than
    /// `spoolMaxAge` (`incoming-bodies/`) under `stateFolder`, oldest first. Only FindGood's own items (see above).
    @discardableResult
    public static func clean(
        stateFolder: URL,
        now: Date = Date(),
        exportMaxAge: TimeInterval = defaultExportMaxAge,
        spoolMaxAge: TimeInterval = defaultSpoolMaxAge
    ) -> Report {
        var report = Report()
        let fm = FileManager.default

        // 1. Export results older than exportMaxAge (24 h), oldest first.
        let jobsDir = stateFolder.appendingPathComponent("jobs", isDirectory: true)
        if isRealFolder(jobsDir), let jobFolders = try? fm.contentsOfDirectory(at: jobsDir, includingPropertiesForKeys: nil) {
            var candidates: [(url: URL, ageDate: Date)] = []
            for dir in jobFolders {
                guard let job = ownJob(dir), job.state == .done || job.state == .failed else { continue }
                let timestamp = job.finished ?? job.created
                if now.timeIntervalSince(timestamp) >= exportMaxAge { candidates.append((dir, timestamp)) }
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

        // 2. Abandoned upload spools older than spoolMaxAge (7 days), oldest first.
        var spoolCandidates: [(url: URL, ageDate: Date)] = []
        for item in ownSpools(in: stateFolder.appendingPathComponent("incoming-bodies", isDirectory: true)) {
            let timestamp = item.modified
            if now.timeIntervalSince(timestamp) >= spoolMaxAge { spoolCandidates.append((item.url, timestamp)) }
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

    /// Removes every spool file FindGood's server made in `folder` (left by a run that stopped mid-upload), whatever
    /// its age, and nothing else. The server calls it as it starts.
    public static func clearSpools(in folder: URL) {
        for item in ownSpools(in: folder) { try? FileManager.default.removeItem(at: item.url) }
    }

    /// `body-<uuid>` (a request body) or `intake-<uuid>` (a file taken out of a multipart body): the server's names.
    static func isOwnSpoolName(_ name: String) -> Bool {
        for prefix in ["body-", "intake-"] where name.hasPrefix(prefix) {
            return UUID(uuidString: String(name.dropFirst(prefix.count))) != nil
        }
        return false
    }

    /// The spool files in `folder` (a real folder, not a symlink) with FindGood's names that are plain files.
    private static func ownSpools(in folder: URL) -> [(url: URL, modified: Date)] {
        guard isRealFolder(folder), let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path) else { return [] }
        var out: [(URL, Date)] = []
        for name in names where isOwnSpoolName(name) {
            let url = folder.appendingPathComponent(name)
            var info = stat()
            guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { continue }
            out.append((url, Date(timeIntervalSince1970: Double(info.st_mtimespec.tv_sec) + Double(info.st_mtimespec.tv_nsec) / 1e9)))
        }
        return out
    }

    /// The job `dir` holds when it is one of FindGood's: a real folder named `job_…` whose `job.json` (a plain file)
    /// decodes and names this very job.
    static func ownJob(_ dir: URL) -> VaultJob? {
        let name = dir.lastPathComponent
        guard VaultID.isValid(name, prefix: "job"), isRealFolder(dir) else { return nil }
        let marker = dir.appendingPathComponent("job.json")
        var info = stat()
        guard lstat(marker.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              let job = (try? Data(contentsOf: marker)).flatMap({ try? VaultJSON.decoder.decode(VaultJob.self, from: $0) }),
              job.id == name else { return nil }
        return job
    }

    /// A directory itself (lstat), not a symlink to one.
    private static func isRealFolder(_ url: URL) -> Bool {
        var info = stat()
        return lstat(url.path, &info) == 0 && info.st_mode & S_IFMT == S_IFDIR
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
}
