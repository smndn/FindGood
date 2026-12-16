import Foundation
import CutGoodCore

/// A long recording of Simon's own on CutGood's Extras page (docs/OWN_MEDIA.md, "Extras"): CutGood keeps it whole in
/// the Overlay library's `Yours/Extras/` and FindGood takes it in as one file, as it does anything in `Yours/`. CutGood
/// marks the clips in it, never cutting the file: `<file>.clips.json` beside it (`ExtrasClips`, CutGood's own; FindGood
/// only reads it). Those clips are the recording's shots here, as they are in CutGood's Quick Find: search finds the
/// clip that says or shows the words, and the Search window lists them, so a recording of an hour looks cut up rather
/// than one long clip. FindGood's own shot finder leaves such a file alone (`ShotIndexer`), so the two never fight.
public enum ExtrasShots {
    /// The clips file beside `record`'s file in its library; nil when it isn't one of Simon's own files in `Yours/` or a
    /// long found recording CutGood Next keeps in `Found/Recordings/` (only those can have one, so nothing else is ever
    /// looked for). `root` is its library's folder; without one,
    /// the folder it was taken in from (`source.root`: FindGood takes an own file in with its library as the root,
    /// `OwnMedia.files`).
    public static func url(_ record: ClipRecord, root: URL? = nil) -> URL? {
        guard let relative = record.library?.relativePath,
              OwnMedia.shelf(ofRelativePath: relative) == ClipRecord.Shelf.yours || relative.hasPrefix(ExtrasClips.foundFolder + "/") else { return nil }
        let folder = root ?? URL(fileURLWithPath: record.source.root, isDirectory: true)
        return ExtrasClips.url(beside: folder.appendingPathComponent(relative))
    }

    /// Whether CutGood has marked clips in `record`'s file (its clips file is there), without reading them.
    public static func has(_ record: ClipRecord, root: URL? = nil) -> Bool {
        url(record, root: root).map { FileManager.default.fileExists(atPath: $0.path) } ?? false
    }

    /// The clips as `record`'s shots, in order: each described by its words, else by what's seen in it, and found
    /// by both; nil when it has none. Quality and framing are the recording's own (the AI looked at it whole).
    public static func spans(_ record: ClipRecord, root: URL? = nil) -> [ClipRecord.ShotSpan]? {
        guard let url = url(record, root: root), let entry = cache.read(url), !entry.clips.scenes.isEmpty else { return nil }
        let c = record.classification
        return entry.clips.scenes.map { scene in
            let said = scene.words.trimmingCharacters(in: .whitespacesAndNewlines)
            return ClipRecord.ShotSpan(start: scene.start, end: scene.end, description: said.isEmpty ? (scene.description ?? scene.labels.joined(separator: ", ")) : said,
                                       subjects: scene.labels, size: c?.shot.type ?? "wide", motion: c?.shot.motion ?? "static",
                                       role: "cutaway", quality: c?.quality ?? 3, hero: false)
        }
    }

    /// Every clip's words and labels, lower case, for search; empty when it has none.
    public static func text(_ record: ClipRecord, root: URL? = nil) -> String {
        guard let url = url(record, root: root) else { return "" }
        return cache.read(url)?.text ?? ""
    }

    // MARK: Kept

    struct Entry {
        var modified: Date
        var size: Int
        var clips: ExtrasClips
        var text: String
    }

    static let cache = Cache()

    /// Clips files as last read, by path, with the change date and size they were read at.
    final class Cache: @unchecked Sendable {
        private let lock = NSLock()
        private var entries: [String: Entry] = [:]
        /// Files read (tests).
        private(set) var reads = 0

        /// The clips file at `url` as it is now: the kept read while it's unchanged, else read again. Nil when
        /// there's none there, or it can't be read.
        func read(_ url: URL) -> Entry? {
            let path = url.path
            guard let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey]),
                  let modified = values.contentModificationDate else {
                lock.withLock { entries[path] = nil }
                return nil
            }
            let size = values.fileSize ?? -1
            if let kept = lock.withLock({ entries[path] }), kept.modified == modified, kept.size == size { return kept }
            guard let clips = (try? Data(contentsOf: url)).flatMap(ExtrasClips.decode) else {
                lock.withLock { entries[path] = nil; reads += 1 }
                return nil
            }
            let entry = Entry(modified: modified, size: size, clips: clips, text: clips.scenes.map(\.searchText).joined(separator: " "))
            lock.withLock { entries[path] = entry; reads += 1 }
            return entry
        }
    }
}
