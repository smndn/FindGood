import Foundation

/// Shared manners, independent of either app's preferences or installation.
public enum SharedDownloadState {
    public static var folder: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/CutGood/downloads", isDirectory: true)
    }

    /// Import legacy rests once under the same lock used by writers. Never shorten a rest.
    public static func restsFile(support: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")) -> URL {
        let folder = support.appendingPathComponent("CutGood/downloads", isDirectory: true)
        let file = folder.appendingPathComponent("rests.json")
        let marker = folder.appendingPathComponent("rests-migrated")
        guard let lock = try? FileLease.exclusive(file.appendingPathExtension("lock")) else { return file }
        defer { lock.release() }
        guard !FileManager.default.fileExists(atPath: marker.path) else { return file }
        do {
            let decoder = JSONDecoder(), encoder = JSONEncoder()
            // HostGate persists ISO 8601 dates.
            decoder.dateDecodingStrategy = .iso8601; encoder.dateEncodingStrategy = .iso8601
            var merged = (try? Data(contentsOf: file)).flatMap { try? decoder.decode([String: HostGate.Saved].self, from: $0) } ?? [:]
            let old = support.appendingPathComponent("org.cutgood.findgood/rests.json")
            let legacy = (try? Data(contentsOf: old)).flatMap { try? decoder.decode([String: HostGate.Saved].self, from: $0) } ?? [:]
            for (key, value) in legacy where value.until > (merged[key]?.until ?? .distantPast) { merged[key] = value }
            try encoder.encode(merged).write(to: file, options: .atomic)
            try Data().write(to: marker, options: .atomic)
        } catch { /* A later launch retries migration if the disk was unavailable. */ }
        return file
    }
}

/// Discovery only: installing tools always remains the user's choice.
public enum DownloadTools {
    public static func candidates(_ tool: String, home: URL = FileManager.default.homeDirectoryForCurrentUser) -> [URL] {
        [URL(fileURLWithPath: "/opt/homebrew/bin/" + tool), URL(fileURLWithPath: "/usr/local/bin/" + tool),
         home.appendingPathComponent("Library/Application Support/CutGood Next/bin/" + tool),
         // Compatibility fallback; a fresh Next installation does not need FindGood.
         home.appendingPathComponent("Library/Application Support/org.cutgood.findgood/bin/" + tool)]
    }
    public static func find(_ tool: String, candidates: [URL]? = nil) -> URL? {
        (candidates ?? self.candidates(tool)).first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }
}
