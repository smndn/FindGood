import Foundation

/// Groups the files under a folder into capture bundles (docs/VAULT.md, "Ingest and arrival receipts"): files that
/// belong together and arrive, are verified and are cleared as one.
///
/// Placeholder: every file is its own `single` bundle. The bundles stream (vault-bundles) replaces the body with the
/// real grouping (Insta360 lens pairs + LRV, DJI + LRF/SRT, iPhone + AAE, sidecars). The signature stays.
public enum CaptureBundler {
    /// Every file under `root` (hidden files and `._` files left out), grouped, sorted by the primary member's path.
    /// Relative paths use `/` and start below `root`. Only reads.
    public static func bundles(in root: URL) throws -> [CaptureBundle] {
        let root = root.standardizedFileURL
        let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey]
        guard let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys,
                                                          options: [.skipsHiddenFiles, .skipsPackageDescendants]) else {
            throw FindGoodError.unreadable(root.path)
        }
        var out: [CaptureBundle] = []
        for case let url as URL in walker {
            guard !url.lastPathComponent.hasPrefix("._"),
                  let values = try? url.resourceValues(forKeys: Set(keys)), values.isRegularFile == true else { continue }
            let relative = String(url.standardizedFileURL.path.dropFirst(root.path.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            out.append(CaptureBundle(id: relative, kind: .single,
                                     members: [.init(relativePath: relative, role: .primary, bytes: Int64(values.fileSize ?? 0))]))
        }
        return out.sorted { $0.id < $1.id }
    }
}
