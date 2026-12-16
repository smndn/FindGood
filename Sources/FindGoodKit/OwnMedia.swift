import Foundation
import CoreServices
import Vision
import CutGoodCore

/// Your own files in an Overlay library (docs/OWN_MEDIA.md): what you drop or paste in CutGood lands in
/// `Yours/` or `Memes/` inside the attached Overlay library, and FindGood takes it in on its own: a record
/// with its fingerprint id, contact sheet, transcript when it has sound, the AI's description and the words
/// on the picture, shelved by its folder. Nothing is ever tagged by hand.
///
///     <overlay>/Yours/clip.mp4            shelf "yours": offered by hunts like any found clip
///     <overlay>/Memes/that-face.gif       shelf "meme": never offered by a hunt
///
/// CutGood finds a clip by its library's name and its path in it, so a file is always taken in where it
/// is: the record follows the file, never the other way round.
public enum OwnMedia {
    public static let yoursFolder = "Yours"
    public static let memesFolder = "Memes"
    /// Pictures taken in as stills. A GIF is a still here: its first frame is its sheet.
    public static let stillExtensions: Set<String> = ["jpg", "jpeg", "png", "heic", "gif", "webp", "tif", "tiff"]
    /// A file changed this recently may still be being copied in: it waits for the next look.
    public static let settleSeconds: TimeInterval = 3

    /// The shelf of a path in the library ("Memes/that-face.gif" is a meme); nil outside both folders.
    public static func shelf(ofRelativePath path: String) -> String? {
        let first = path.split(separator: "/").first.map(String.init)?.lowercased()
        if first == memesFolder.lowercased() { return ClipRecord.Shelf.meme }
        if first == yoursFolder.lowercased() { return ClipRecord.Shelf.yours }
        return nil
    }

    /// The folder a shelf's files go in: `Memes` for "meme", else `Yours`.
    public static func folder(for shelf: String) -> String { shelf == ClipRecord.Shelf.meme ? memesFolder : yoursFolder }

    /// The web link in pasted text (`https://…`, surrounding spaces trimmed); nil when it isn't one link.
    public static func link(in text: String?) -> String? {
        guard let text = text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.contains(where: \.isWhitespace),
              let url = URL(string: text), ["http", "https"].contains(url.scheme?.lowercased() ?? ""), url.host?.contains(".") == true else { return nil }
        return text
    }

    public static func isStill(_ url: URL) -> Bool { stillExtensions.contains(url.pathExtension.lowercased()) }

    static func isMedia(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        return SourceScan.videoExtensions.contains(ext) || stillExtensions.contains(ext)
    }

    /// Every picture and video in `Yours/` and `Memes/`, at any depth, with the library as its root.
    /// Hidden files, AppleDouble files and FindGood's own sidecars are left out.
    public static func files(in library: Library) -> [SourceFile] {
        let root = library.root
        let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]
        var files: [SourceFile] = []
        for folder in [yoursFolder, memesFolder] {
            let top = root.appendingPathComponent(folder, isDirectory: true)
            guard let walker = FileManager.default.enumerator(at: top, includingPropertiesForKeys: keys,
                                                              options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { continue }
            for case let url as URL in walker {
                guard isMedia(url), !url.lastPathComponent.hasPrefix("._"), !ShotCleaner.isCleanedCopy(url),
                      let values = try? url.resourceValues(forKeys: Set(keys)), values.isRegularFile == true else { continue }
                let relative = url.standardizedFileURL.path.dropFirst(root.path.count).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                files.append(SourceFile(url: url, source: .init(root: root.path, relativePath: relative, byteSize: Int64(values.fileSize ?? 0),
                                                                  modified: values.contentModificationDate ?? .distantPast)))
            }
        }
        return files.sorted { $0.source.relativePath < $1.source.relativePath }
    }

    /// One file to take in, and why.
    public struct Pending: Equatable, Sendable {
        public enum Why: Equatable, Sendable {
            /// No record anywhere for these bytes.
            case new
            /// Its record was for the same bytes at another path (moved in Finder, or between the folders).
            case moved(from: String)
            /// Its record is at this path, but on the other shelf.
            case reshelved
            /// Its record has no description yet (a link saved before it was described, an AI that was away).
            case undescribed
        }
        public var file: SourceFile
        public var shelf: String
        /// The record's id when it is known (every case but a file whose fingerprint wasn't worked out).
        public var id: String?
        public var why: Why
    }

    /// What in `Yours/` and `Memes/` needs taking in, given the library's records. A file is matched to its
    /// record by its path first (free), and only an unknown path is fingerprinted (3 MB read). `unsettled`
    /// is true when a file was left for a later look because it changed in the last few seconds.
    /// Records that couldn't be read (`problem`) aren't tried again here; `tried` leaves out ids already
    /// tried and failed in this session.
    public static func pending(in library: Library, records: [ClipRecord], tried: Set<String> = [], now: Date = Date())
        -> (pending: [Pending], unsettled: Bool) {
        var byPath: [String: ClipRecord] = [:], byId: [String: ClipRecord] = [:]
        for record in records {
            byId[record.id] = record
            if let path = record.library?.relativePath { byPath[path] = record }
        }
        var memory = Memory()
        let found = pending(files(in: library), library: library, byPath: { byPath[$0] }, byId: { byId[$0] }, tried: tried, now: now, memory: &memory)
        return (found.pending, found.unsettled)
    }

    /// What a take-in remembers between looks, so a look that finds nothing new costs next to nothing and never
    /// does the same work twice: fingerprints by path, size and time, and files dated in the future by the size
    /// last seen (a file is settled once its size holds still, whatever its date says).
    public struct Memory: Sendable {
        struct Print: Sendable { var size: Int64; var modified: Date; var id: String }
        var prints: [String: Print] = [:]
        /// Files dated ahead of this Mac's clock: the size seen, and since when.
        var dated: [String: (size: Int64, since: Date)] = [:]
        /// Looks in a row each unsettled file has waited for.
        var waits: [String: Int] = [:]
        /// Fingerprints worked out (diagnostics), and copies of a file already in the library at another own path.
        public internal(set) var fingerprinted = 0
        public internal(set) var duplicates: Set<String> = []
        public init() {}

        func knownId(_ file: SourceFile) -> String? {
            guard let print = prints[file.source.relativePath], print.size == file.source.byteSize, print.modified == file.source.modified else { return nil }
            return print.id
        }
    }

    /// A file's own time can't be trusted when it is ahead of this Mac's clock (a camera's wrong date, a copy that kept
    /// its source's): beyond this, only its size says whether it is still arriving.
    static let clockSlack: TimeInterval = 2

    /// How long to wait before looking again at files still arriving, after `waits` looks in a row found them so: a
    /// few seconds at first, backing off to a minute for a file that never stops changing.
    public static func retryDelay(waits: Int) -> TimeInterval {
        min(60, (settleSeconds + 1) * pow(2, Double(max(0, waits - 1) / 5)))
    }

    /// The decision behind `pending(in:records:tried:now:)`, for any way of finding records by path and by id.
    /// A copy of a file already in the library at another own path (`Yours/` or `Memes/`) is a duplicate: the record
    /// stays where it is and the copy is left alone, so the two never take the record from each other. Two new copies
    /// of the same bytes found in one look: the first by path is taken in. `waits` is the most looks in a row any file
    /// has been left for later (for `retryDelay`).
    static func pending(_ files: [SourceFile], library: Library, byPath: (String) -> ClipRecord?, byId: (String) throws -> ClipRecord?,
                        tried: Set<String>, now: Date, memory: inout Memory) -> (pending: [Pending], unsettled: Bool, waits: Int) {
        var pending: [Pending] = [], unsettled = false, mostWaits = 0
        var idsThisLook = Set<String>()
        var stillHere = Set<String>()
        for file in files {
            let path = file.source.relativePath
            guard let shelf = shelf(ofRelativePath: path) else { continue }
            stillHere.insert(path)
            let age = now.timeIntervalSince(file.source.modified)
            var arriving = false
            if age < -clockSlack {
                // Dated ahead of the clock: settled once the same size has been seen for `settleSeconds`.
                if let seen = memory.dated[path], seen.size == file.source.byteSize { arriving = now.timeIntervalSince(seen.since) < settleSeconds }
                else { memory.dated[path] = (file.source.byteSize, now); arriving = true }
            } else if age < settleSeconds {
                arriving = true
            }
            if arriving {
                let waits = memory.waits[path, default: 0] + 1
                memory.waits[path] = waits
                mostWaits = max(mostWaits, waits)
                unsettled = true
                continue
            }
            memory.waits[path] = nil
            if let record = byPath(path), record.source.byteSize == file.source.byteSize {
                guard !tried.contains(record.id) else { continue }
                if record.shelf != shelf { pending.append(Pending(file: file, shelf: shelf, id: record.id, why: .reshelved)) }
                else if record.classification == nil, record.problem == nil { pending.append(Pending(file: file, shelf: shelf, id: record.id, why: .undescribed)) }
                memory.duplicates.remove(path)
                continue
            }
            let id: String
            if let known = memory.knownId(file) { id = known }
            else {
                guard let print = try? Fingerprint.id(of: file.url, byteSize: file.source.byteSize) else { continue }
                memory.fingerprinted += 1
                memory.prints[path] = .init(size: file.source.byteSize, modified: file.source.modified, id: print)
                id = print
            }
            guard !tried.contains(id) else { continue }
            guard idsThisLook.insert(id).inserted else { memory.duplicates.insert(path); continue }
            let record = try? byId(id)
            if let record, let old = record.library?.relativePath, old != path {
                let oldURL = library.root.appendingPathComponent(old)
                let oldSize = (try? oldURL.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init)
                if let oldSize {
                    if OwnMedia.shelf(ofRelativePath: old) != nil, oldSize == record.source.byteSize {
                        // The same bytes at another own path, still there: the record stays with it.
                        memory.duplicates.insert(path)
                        continue
                    }
                    // A found clip's bytes dropped in as your own: the record follows the copy.
                    pending.append(Pending(file: file, shelf: shelf, id: id, why: .new))
                } else {
                    pending.append(Pending(file: file, shelf: shelf, id: id, why: .moved(from: old)))
                }
            } else {
                pending.append(Pending(file: file, shelf: shelf, id: id, why: record == nil ? .new : .undescribed))
            }
            memory.duplicates.remove(path)
        }
        // Forget files that are gone.
        memory.prints = memory.prints.filter { stillHere.contains($0.key) }
        memory.dated = memory.dated.filter { stillHere.contains($0.key) }
        memory.waits = memory.waits.filter { stillHere.contains($0.key) }
        memory.duplicates.formIntersection(stillHere)
        return (pending, unsettled, mostWaits)
    }

    /// The words written on the picture, read from the contact sheet on this Mac (Vision), with the sheet's
    /// own time stamps left out; nil when nothing was read.
    public static func screenText(_ sheets: [URL]) -> String? {
        var lines: [String] = [], seen = Set<String>()
        for url in sheets {
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.usesLanguageCorrection = true
            guard (try? VNImageRequestHandler(url: url).perform([request])) != nil else { continue }
            for observation in request.results ?? [] {
                guard let best = observation.topCandidates(1).first, best.confidence >= 0.5 else { continue }
                let text = best.string.trimmingCharacters(in: .whitespacesAndNewlines)
                guard isWords(text), seen.insert(text.lowercased()).inserted else { continue }
                lines.append(text)
            }
        }
        guard !lines.isEmpty else { return nil }
        let joined = lines.joined(separator: " / ")
        return joined.count > 600 ? String(joined.prefix(600)) : joined
    }

    /// Words, not a frame's stamped time ("0:03", "1:02:03.5") or a stray mark.
    static func isWords(_ text: String) -> Bool {
        guard text.count >= 2 else { return false }
        if text.range(of: #"^[\d:.,\s]+$"#, options: .regularExpression) != nil { return false }
        return text.contains { $0.isLetter }
    }

    // MARK: Taking one file in

    /// Asks the AI about a clip's contact sheet; tests put a stub here.
    public typealias Ask = @Sendable (_ record: ClipRecord, _ sheets: [URL], _ brief: Brief) async throws -> ClipRecord.Classification

    /// Takes one file in: its record (found or new) moved to where the file is now and shelved by its folder,
    /// the free local work (media, facts, contact sheet, transcript when a voice is heard; a still's picture is
    /// its own sheet), the words on the picture, and the AI's description when `ask` is given. Saved after each
    /// step, sidecar included, so a failure keeps what was learned.
    public static func takeIn(_ item: Pending, library: Library, ask: Ask?, locale: Locale?, step: (String) -> Void = { _ in }) async throws -> ClipRecord {
        try await takeIn(item, library: library, ask: ask, locale: locale, readWords: true, step: step).record
    }

    /// `readWords` false leaves out reading the words on the picture when it was read before (this session) and held
    /// none. `changed` is false when the record ends as it began (nothing was written).
    static func takeIn(_ item: Pending, library: Library, ask: Ask?, locale: Locale?, readWords: Bool,
                       step: (String) -> Void = { _ in }) async throws -> (record: ClipRecord, changed: Bool, wordsRead: Bool) {
        let file = item.file
        let id = try item.id ?? Fingerprint.id(of: file.url, byteSize: file.source.byteSize)
        let existing = try library.record(id)
        var wordsRead = false
        let record = try await takeIn(item, id: id, existing: existing, library: library, ask: ask, locale: locale, readWords: readWords,
                                      wordsRead: &wordsRead, step: step)
        return (record, record != existing, wordsRead)
    }

    private static func takeIn(_ item: Pending, id: String, existing: ClipRecord?, library: Library, ask: Ask?, locale: Locale?, readWords: Bool,
                               wordsRead: inout Bool, step: (String) -> Void) async throws -> ClipRecord {
        let file = item.file
        var record = existing ?? ClipRecord(id: id, source: file.source)
        // Each save is this take-in's change to the record as it last read or saved it: what others saved meanwhile stays.
        var read = existing
        if case .moved(let old) = item.why, old != file.source.relativePath {
            // The sidecar stayed behind when the file was moved in Finder.
            let oldSidecar = library.root.appendingPathComponent(old + ".findgood.json")
            if !FileManager.default.fileExists(atPath: library.root.appendingPathComponent(old).path) { try? FileManager.default.removeItem(at: oldSidecar) }
        }
        record.schema = ClipRecord.currentSchema
        record.source = file.source
        let copiedAt = record.library?.relativePath == file.source.relativePath ? record.library?.copiedAt : nil
        record.library = ClipRecord.LibraryCopy(relativePath: file.source.relativePath, copiedAt: copiedAt ?? Date())
        record.shelf = item.shelf
        try library.prepare()
        record = try library.save(record, changedFrom: read); read = record
        if item.why == .reshelved, record.classification != nil { return record }

        let brief = library.savedBrief()
        if isStill(file.url) {
            let sheetThere = FileManager.default.fileExists(atPath: library.sheetURL(id).path)
            if record.media == nil || record.sheet == nil || !sheetThere {
                step("Drawing its picture")
                record.media = try FoundCheck.stillSheet(file.url, to: library.sheetURL(id))
                record.sheet = FoundCheck.stillLayout()
                record = try library.save(record, changedFrom: read); read = record
            }
        } else {
            var options = Pipeline.Options()
            options.localOnly = true
            options.preScreen = false
            options.sheetPlan = .paged
            options.transcribe = locale != nil
            (record, _) = try await Pipeline(library: library, options: options).process(file, brief: brief, ai: nil, locale: locale, knownId: id, step: step)
            read = record
            // The folder is a shelf, not a camera.
            record.facts?.camera = ""
            record.shelf = item.shelf
        }
        if record.screenText == nil, record.sheet != nil, readWords {
            step("Reading the words on it")
            record.screenText = screenText(library.sheetURLs(record))
            wordsRead = true
        }
        record = try library.save(record, changedFrom: read); read = record
        guard let ask, record.classification == nil else { return record }
        step("Describing it")
        var classification = try await ask(record, library.sheetURLs(record), brief)
        if let duration = record.media?.durationSeconds, duration > 0 { classification = HouseRules.apply(classification, duration: duration) }
        record.classification = classification
        record.problem = nil
        record = try library.save(record, changedFrom: read); read = record
        return record
    }

    /// The classifier as Settings has it (the same AI that describes B-roll), with its backup at a usage
    /// limit; nil when neither CLI is installed and signed in.
    public static func classifierAsk(_ settings: FindGoodSettings = FindGoodSettings()) async -> Ask? {
        var options = Pipeline.Options()
        settings.applyClassifier(to: &options)
        var clients: [AIClient] = []
        if let installation = await CodexVision.detect(options.cli), installation.isReady {
            clients.append(AIClient(installation: installation, options: options.codex))
        }
        if let fallback = options.fallback, fallback.cli != options.cli, let other = await CodexVision.detect(fallback.cli), other.isReady {
            clients.append(AIClient(installation: other, options: fallback.options))
        }
        guard !clients.isEmpty else { return nil }
        let pool = clients
        return { record, sheets, brief in
            var lastLimit: Error?
            for ai in pool {
                do {
                    let (reply, usage) = try await ai.perform(try Classifier.task(record: record, sheets: sheets, brief: brief))
                    return Classifier.classification(reply, ai: ai, brief: brief, usage: usage)
                } catch CodexVisionError.rateLimited(let detail) {
                    lastLimit = CodexVisionError.rateLimited(detail)
                }
            }
            throw lastLimit ?? CodexVisionError.notInstalled
        }
    }
}

