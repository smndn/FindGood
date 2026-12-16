import Foundation

/// Next adds sidecars under Found/next-* without editing FindGood's catalog. These readers let
/// the curator discover them and fold in append-only usage notes before its next indexing pass.
public enum NextLibrarySidecars {
    public static let receiptSuffix = ".next-library.json"

    public struct Receipt: Codable, Sendable {
        public var schema = "cutgood.next.library.v1"
        public var id: String
        public var relativePath: String
        public var fetched: Date
        public var projectId: String
        public var project: String
        public var originalPath: String
        public var status = "candidate"
        public var indexing = "pending"
        public var wordsIndexing: String?
        public init(id: String, relativePath: String, fetched: Date, projectId: String, project: String, originalPath: String) {
            self.id = id; self.relativePath = relativePath; self.fetched = fetched
            self.projectId = projectId; self.project = project; self.originalPath = originalPath
        }
    }

    public struct Use: Codable, Sendable {
        public var id: String
        public var projectId: String
        public var project: String
        public var at: Date
        public init(id: String, projectId: String, project: String, at: Date = Date()) {
            self.id = id; self.projectId = projectId; self.project = project; self.at = at
        }
    }

    public static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601; return decoder
    }

    /// A direct file inside a Next folder (`Found/next-…`, or `Found/Recordings` for long recordings), with no traversal
    /// or symlink escape.
    public static func safeFile(_ relative: String, root: URL) -> URL? {
        safeFile(relative, root: root, canonicalRoot: root.resolvingSymlinksInPath().standardizedFileURL.path)
    }

    /// As `safeFile(_:root:)`, with the root's real path worked out once by the caller.
    static func safeFile(_ relative: String, root: URL, canonicalRoot: String) -> URL? {
        let parts = relative.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[0] == "Found", isNextFolder(parts[1]),
              parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else { return nil }
        let file = root.appendingPathComponent(relative).standardizedFileURL
        guard file.resolvingSymlinksInPath().path == canonicalRoot + "/" + relative else { return nil }
        return file
    }

    /// A folder in `Found/` that Next files into.
    static func isNextFolder(_ name: Substring) -> Bool { (name.hasPrefix("next-") && name.count > 5) || name == "Recordings" }

    public static func folders(in root: URL) -> [URL] {
        let found = root.appendingPathComponent("Found")
        guard found.resolvingSymlinksInPath().path == root.resolvingSymlinksInPath().path + "/Found" else { return [] }
        return ((try? FileManager.default.contentsOfDirectory(at: found, includingPropertiesForKeys: [.isDirectoryKey])) ?? []).filter {
            isNextFolder(Substring($0.lastPathComponent)) && $0.resolvingSymlinksInPath().path == found.resolvingSymlinksInPath().path + "/" + $0.lastPathComponent
                && (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
        }
    }

    public static func receipts(in root: URL) -> [Receipt] {
        scan(root).flatMap { $0.receipts.map(\.receipt) }
    }

    /// Every Next folder read in one pass each (`scan`): its receipts, decoded and checked as `receipts(in:)` checks
    /// them, and the usage notes in it grouped by the file they're about. Listing a folder once, rather than once per
    /// receipt, keeps a folder of a thousand finds from costing a million directory entries.
    public struct Folder: Sendable {
        public struct Item: Sendable {
            public var receipt: Receipt
            /// The receipt's own time and size, and its file's.
            public var modified: Date?
            public var size: Int
        }
        public var url: URL
        /// The folder's modification date when it was listed (a note or receipt added or removed changes it).
        public var modified: Date?
        public var receipts: [Item]
        /// File name → the notes beside it (`<file>.next-use-*.json`), each with its time and size, unread.
        public var notes: [String: [Note]]

        public struct Note: Sendable, Hashable {
            public var url: URL
            public var modified: Date?
            public var size: Int
        }

        /// The usage notes about `receipt`'s file, read (only those for its id count).
        public func uses(_ receipt: Receipt) -> [Use] {
            let name = (receipt.relativePath as NSString).lastPathComponent
            let decoder = NextLibrarySidecars.decoder()
            return (notes[name] ?? []).compactMap { note in
                guard let data = try? Data(contentsOf: note.url), let use = try? decoder.decode(Use.self, from: data), use.id == receipt.id else { return nil }
                return use
            }
        }
    }

    /// Each Next folder, listed once. See `Folder`. `reusing` hands back, unread, any folder in it whose modification date
    /// is the one it was scanned at (a folder's date moves whenever a receipt or note is added, renamed or removed) and
    /// older than `slack` (a change in the same tick of the file system's clock wouldn't move it: 2 s on exFAT).
    public static func scan(_ root: URL, reusing previous: [Folder] = [], slack: TimeInterval = 2.5) -> [Folder] {
        let canonicalRoot = root.resolvingSymlinksInPath().standardizedFileURL.path
        let decoder = decoder()
        let kept = Dictionary(previous.map { ($0.url.path, $0) }, uniquingKeysWith: { a, _ in a })
        return folders(in: root).map { folder in
            if let old = kept[folder.path], let date = old.modified,
               date == (try? folder.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate),
               abs(date.timeIntervalSinceNow) > slack { return old }
            return autoreleasepool {
                let keys: [URLResourceKey] = [.contentModificationDateKey, .fileSizeKey, .isSymbolicLinkKey]
                let listed = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys)) ?? []
                let modified = try? folder.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
                var notes: [String: [Folder.Note]] = [:], receiptURLs: [(URL, URLResourceValues?)] = []
                for url in listed {
                    let name = url.lastPathComponent
                    if name.hasSuffix(receiptSuffix) { receiptURLs.append((url, try? url.resourceValues(forKeys: Set(keys)))); continue }
                    if url.pathExtension == "json", name.contains(".next-use-") {
                        let values = try? url.resourceValues(forKeys: Set(keys))
                        let note = Folder.Note(url: url, modified: values?.contentModificationDate, size: values?.fileSize ?? -1)
                        // Filed under every name it could be about (`<file>.next-use-…`), as `uses(_:root:)` matches by prefix.
                        var from = name.startIndex
                        while let range = name.range(of: ".next-use-", range: from..<name.endIndex) {
                            notes[String(name[..<range.lowerBound]), default: []].append(note)
                            from = name.index(after: range.lowerBound)
                        }
                    }
                }
                let folderName = folder.lastPathComponent
                var receipts: [Folder.Item] = []
                for (url, values) in receiptURLs {
                    // The receipt itself may not be a link elsewhere; its file must be the one beside it, really in this folder.
                    guard values?.isSymbolicLink != true, let data = try? Data(contentsOf: url),
                          let receipt = try? decoder.decode(Receipt.self, from: data), receipt.schema == "cutgood.next.library.v1" else { continue }
                    let fileName = String(url.lastPathComponent.dropLast(receiptSuffix.count))
                    guard receipt.relativePath == "Found/\(folderName)/\(fileName)",
                          let file = safeFile(receipt.relativePath, root: root, canonicalRoot: canonicalRoot),
                          FileManager.default.fileExists(atPath: file.path) else { continue }
                    receipts.append(.init(receipt: receipt, modified: values?.contentModificationDate, size: values?.fileSize ?? -1))
                }
                return Folder(url: folder, modified: modified, receipts: receipts, notes: notes)
            }
        }
    }

    public static func uses(_ receipt: Receipt, root: URL) -> [Use] {
        guard let file = safeFile(receipt.relativePath, root: root) else { return [] }
        let decoder = decoder()
        return ((try? FileManager.default.contentsOfDirectory(at: file.deletingLastPathComponent(), includingPropertiesForKeys: nil)) ?? []).compactMap { url in
            guard url.lastPathComponent.hasPrefix(file.lastPathComponent + ".next-use-"), url.pathExtension == "json",
                  let data = try? Data(contentsOf: url), let use = try? decoder.decode(Use.self, from: data), use.id == receipt.id else { return nil }
            return use
        }
    }

    /// Keep FindGood's newer classification and review when it has already catalogued this item.
    public static func record(_ receipt: Receipt, root: URL, catalogued: Data? = nil) -> Data? {
        record(receipt, root: root, catalogued: catalogued, uses: nil)
    }

    /// As `record(_:root:catalogued:)`, with the notes already read (`Folder.uses`); nil reads them.
    public static func record(_ receipt: Receipt, root: URL, catalogued: Data?, uses known: [Use]?) -> Data? {
        guard let file = safeFile(receipt.relativePath, root: root),
              let data = catalogued ?? (try? Data(contentsOf: URL(fileURLWithPath: file.path + ".findgood.json"))),
              var object = try? JSONSerialization.jsonObject(with: data) as? [String: Any], object["id"] as? String == receipt.id else { return nil }
        var usage = object["usage"] as? [[String: Any]] ?? []
        let notes = known ?? uses(receipt, root: root)
        let stamp = ISO8601DateFormatter()
        for use in notes where !usage.contains(where: { $0["projectId"] as? String == use.projectId || $0["project"] as? String == use.project }) {
            usage.append(["project": use.project, "projectId": use.projectId, "at": stamp.string(from: use.at)])
        }
        object["usage"] = usage
        var next = object["next"] as? [String: Any] ?? [:]
        next["status"] = usage.isEmpty ? "candidate" : "used"
        next["projectId"] = receipt.projectId; next["project"] = receipt.project
        next["indexing"] = object["shotIndex"] == nil ? receipt.indexing : "indexed"
        if let status = receipt.wordsIndexing { next["wordsIndexing"] = object["transcript"] == nil ? status : "indexed" }
        object["next"] = next
        return try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    }

    /// Folder times change when Next adds a sidecar or usage note, including in another process.
    public static func changeStamp(in root: URL) -> Date? {
        ([root.appendingPathComponent("Found")] + folders(in: root)).compactMap {
            try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        }.max()
    }
}
