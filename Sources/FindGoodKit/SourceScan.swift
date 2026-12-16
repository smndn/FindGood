import Foundation
import CryptoKit

/// One video file found under a source folder.
public struct SourceFile: Equatable, Sendable {
    public var url: URL
    public var source: ClipRecord.Source
    public var capture360: Capture360? = nil
}

/// Walks a source folder (the RAID, or a drive laid out like it) for video. Nothing under
/// it is ever written: FindGood opens source files read-only.
public enum SourceScan {
    /// Standalone videos, also used for Overlay imports. Only a source scan takes in raw 360 recordings.
    public static let videoExtensions: Set<String> = ["mov", "mp4", "m4v"]

    /// `within`: only these folders under the root (relative paths), walked one by one; paths still start from the
    /// root. Folders that would leave the root are skipped.
    public static func scan(root: URL, within: [String]? = nil) throws -> [SourceFile] {
        let root = root.standardizedFileURL
        let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]
        var starts = [root]
        if let within {
            starts = Set(within).sorted().compactMap { folder in
                folder.isEmpty ? root : (try? VaultPath.file(folder, under: root)).flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil }
            }
            // A folder inside another is walked once, as part of the outer one.
            starts = starts.filter { start in !starts.contains { $0 != start && start.path.hasPrefix($0.path.hasSuffix("/") ? $0.path : $0.path + "/") } }
        }
        var walkers: [FileManager.DirectoryEnumerator] = []
        for start in starts {
            guard let walker = FileManager.default.enumerator(at: start, includingPropertiesForKeys: keys,
                                                              options: [.skipsHiddenFiles, .skipsPackageDescendants]) else {
                throw FindGoodError.unreadable(start.path)
            }
            walkers.append(walker)
        }
        var files: [SourceFile] = []
        var cameraFiles: [CaptureBundle.Member] = []
        var modified: [String: Date] = [:]
        for walker in walkers { for case let url as URL in walker {
            let ext = url.pathExtension.lowercased()
            guard videoExtensions.contains(ext) || ["insv", "lrv", "insp", "xml"].contains(ext), !url.lastPathComponent.hasPrefix("._"), !ShotCleaner.isCleanedCopy(url),
                  let values = try? url.resourceValues(forKeys: Set(keys)), values.isRegularFile == true else { continue }
            let relative = url.standardizedFileURL.path.dropFirst(root.path.count).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            if !videoExtensions.contains(ext) {
                cameraFiles.append(.init(relativePath: relative, role: .primary, bytes: Int64(values.fileSize ?? 0)))
                modified[relative] = values.contentModificationDate
                continue
            }
            files.append(SourceFile(url: url, source: .init(root: root.path, relativePath: relative, byteSize: Int64(values.fileSize ?? 0),
                                                              modified: values.contentModificationDate ?? .distantPast)))
        } }
        for bundle in CaptureBundler.group(cameraFiles) {
            guard let primary = bundle.members.first, primary.role == .primary,
                  primary.relativePath.lowercased().hasSuffix(".insv") else { continue }
            let source = ClipRecord.Source(root: root.path, relativePath: primary.relativePath, byteSize: primary.bytes,
                                           modified: modified[primary.relativePath] ?? .distantPast)
            var capture = Capture360(bundle: bundle)
            capture.previewModified = capture.previewPaths.compactMap { modified[$0] }.max().map { Date(timeIntervalSince1970: floor($0.timeIntervalSince1970)) }
            files.append(SourceFile(url: root.appendingPathComponent(primary.relativePath), source: source, capture360: capture))
        }
        return files.sorted { $0.source.relativePath < $1.source.relativePath }
    }
}

/// A clip's identity from its bytes, not its path: the size plus a megabyte from the start,
/// middle and end, hashed. Cheap on a spinning RAID (3 MB a clip, not gigabytes), and the
/// same wherever the file is copied or renamed.
public enum Fingerprint {
    static let chunk = 1 << 20

    public static func id(of url: URL, byteSize: Int64) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        hasher.update(data: Data("\(byteSize)".utf8))
        let offsets = byteSize <= Int64(chunk * 3) ? [Int64(0)] : [0, byteSize / 2, byteSize - Int64(chunk)]
        for offset in offsets {
            try handle.seek(toOffset: UInt64(offset))
            hasher.update(data: try handle.read(upToCount: byteSize <= Int64(chunk * 3) ? Int(byteSize) : chunk) ?? Data())
        }
        return "fg1-" + hasher.finalize().prefix(12).map { String(format: "%02x", $0) }.joined()
    }
}

public enum FindGoodError: LocalizedError, Equatable {
    case unreadable(String)
    case invalid(String)

    public var errorDescription: String? {
        switch self {
        case .unreadable(let path): "FindGood could not read \(path)."
        case .invalid(let reason): reason
        }
    }
}
