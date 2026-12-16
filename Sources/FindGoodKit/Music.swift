import Foundation
import AVFoundation
import CoreMedia

/// The Music library (MUSIC_LIBRARY.md, sections 2 to 4): CutGood files every music track it makes in a
/// library of kind `music`, under `Made/<YYYY-MM>/`, with its note beside it saying how the track was made,
/// what was heard in it and which videos used it. FindGood takes each file in on its own: a record with the
/// same fingerprint id as any clip, the sound's length and codec, the note's `music` section, and its uses as
/// `usage`. Nothing is asked of an AI: what a track sounds like comes from the note. A Music library is never
/// footage: classifying, sheets, shot indexing, hunts and pruning all leave it out.
///
///     <music>/.findgood/library.json                                    {"kind": "music", "name": "Music"}
///     <music>/Made/2026-10/2026-10-31 light and curious · Lyria 3.5 · 1a2b3c4d.mp3
///     <music>/Made/2026-10/….mp3.cutgood.json                           CutGood's note: FindGood only reads it
///     <music>/Made/2026-10/….mp3.findgood.json                          FindGood's record
public enum MusicTracks {
    public static let madeFolder = "Made"
    public static let audioExtensions: Set<String> = ["mp3", "wav", "m4a", "aac", "aif", "aiff", "caf", "flac"]
    public static let noteSuffix = ".cutgood.json"
    /// A file (or note) changed this recently may still be being written: it waits for the next look.
    public static let settleSeconds: TimeInterval = 3

    public static func isAudio(_ url: URL) -> Bool { audioExtensions.contains(url.pathExtension.lowercased()) }

    /// CutGood's note for a track: `<file>.cutgood.json` beside it (`<name>.cutgood.json` reads too); nil when
    /// there is none.
    public static func noteURL(for audio: URL) -> URL? {
        let beside = audio.deletingLastPathComponent()
        for name in [audio.lastPathComponent + noteSuffix, audio.deletingPathExtension().lastPathComponent + noteSuffix] {
            let url = beside.appendingPathComponent(name)
            if FileManager.default.fileExists(atPath: url.path) { return url }
        }
        return nil
    }

    /// The note's time and size as it is now; nil when it can't be read.
    static func stamp(_ note: URL) -> ClipRecord.Music.NoteRead? {
        guard let values = try? note.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey]),
              let modified = values.contentModificationDate else { return nil }
        return .init(modified: modified, bytes: Int64(values.fileSize ?? 0))
    }

    /// Every sound file under `Made/`, at any depth, with the library as its root. Hidden files and AppleDouble
    /// files are left out.
    public static func files(in library: Library) -> [SourceFile] {
        let root = library.root
        let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]
        let top = root.appendingPathComponent(madeFolder, isDirectory: true)
        guard let walker = FileManager.default.enumerator(at: top, includingPropertiesForKeys: keys,
                                                          options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return [] }
        var files: [SourceFile] = []
        for case let url as URL in walker {
            guard isAudio(url), !url.lastPathComponent.hasPrefix("._"),
                  let values = try? url.resourceValues(forKeys: Set(keys)), values.isRegularFile == true else { continue }
            let relative = url.standardizedFileURL.path.dropFirst(root.path.count).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            files.append(SourceFile(url: url, source: .init(root: root.path, relativePath: relative, byteSize: Int64(values.fileSize ?? 0),
                                                              modified: values.contentModificationDate ?? .distantPast)))
        }
        return files.sorted { $0.source.relativePath < $1.source.relativePath }
    }

    /// The time and size of everything under `Made/` a look reads (tracks, CutGood's notes, FindGood's sidecars), by
    /// path: when none of it changed, neither did what needs taking in.
    static func stamps(in library: Library) -> [(String, FileStamp)] {
        let top = library.root.appendingPathComponent(madeFolder, isDirectory: true)
        let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]
        guard let walker = FileManager.default.enumerator(at: top, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return [] }
        var stamps: [(String, FileStamp)] = []
        for case let url as URL in walker {
            guard let values = try? url.resourceValues(forKeys: Set(keys)), values.isRegularFile == true else { continue }
            stamps.append((url.path, FileStamp(modified: values.contentModificationDate, size: values.fileSize)))
        }
        return stamps.sorted { $0.0 < $1.0 }
    }

    /// One file to take in, and why.
    public struct Pending: Equatable, Sendable {
        public enum Why: Equatable, Sendable {
            /// No record for these bytes, or one without what a track's record holds.
            case new
            /// Its record was for the same bytes at another path (moved in Finder).
            case moved(from: String)
            /// Its note is new or changed since it was read (a new use, say).
            case note
        }
        public var file: SourceFile
        /// The record's id when it is known.
        public var id: String?
        public var why: Why
    }

    /// What in `Made/` needs taking in, given the library's records. A file is matched to its record by its path
    /// first (free), and only an unknown path is fingerprinted (3 MB read). `unsettled` is true when a file or its
    /// note was left for a later look because it changed in the last few seconds. `tried` leaves out ids already
    /// tried and failed in this session.
    public static func pending(in library: Library, records: [ClipRecord], tried: Set<String> = [], now: Date = Date())
        -> (pending: [Pending], unsettled: Bool) {
        var memory = OwnMedia.Memory()
        let found = pending(in: library, records: records, tried: tried, now: now, memory: &memory)
        return (found.pending, found.unsettled)
    }

    /// As `pending(in:records:tried:now:)`, remembering between looks (`OwnMedia.Memory`): a file or note dated ahead of
    /// this Mac's clock is settled once its size holds still, and fingerprints aren't worked out twice.
    static func pending(in library: Library, records: [ClipRecord], tried: Set<String>, now: Date, memory: inout OwnMedia.Memory)
        -> (pending: [Pending], unsettled: Bool, waits: Int) {
        var byPath: [String: ClipRecord] = [:], byId: [String: ClipRecord] = [:]
        for record in records {
            byId[record.id] = record
            if let path = record.library?.relativePath { byPath[path] = record }
        }
        var pending: [Pending] = [], unsettled = false, mostWaits = 0
        var stillHere = Set<String>()
        for file in files(in: library) {
            let path = file.source.relativePath
            stillHere.insert(path)
            let note = noteURL(for: file.url).flatMap(stamp)
            // Arriving: written in the last few seconds; or dated ahead of the clock and its size (with its note's) not yet
            // seen to hold still for that long.
            var arriving = false
            let newest = max(file.source.modified, note?.modified ?? .distantPast)
            let age = now.timeIntervalSince(newest)
            if age < -OwnMedia.clockSlack {
                let size = file.source.byteSize &* 1_000_003 &+ (note?.bytes ?? -1)
                if let seen = memory.dated[path], seen.size == size { arriving = now.timeIntervalSince(seen.since) < settleSeconds }
                else { memory.dated[path] = (size, now); arriving = true }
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
            if let record = byPath[file.source.relativePath], record.source.byteSize == file.source.byteSize {
                guard !tried.contains(record.id) else { continue }
                if record.music == nil || record.media == nil {
                    pending.append(Pending(file: file, id: record.id, why: .new))
                } else if let note, !(record.music?.noteRead.map { $0.same(note) } ?? false) {
                    pending.append(Pending(file: file, id: record.id, why: .note))
                }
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
            if let record = byId[id], let old = record.library?.relativePath, old != file.source.relativePath {
                if !FileManager.default.fileExists(atPath: library.root.appendingPathComponent(old).path) {
                    pending.append(Pending(file: file, id: id, why: .moved(from: old)))
                } else if record.source.byteSize == file.source.byteSize, let size = try? library.root.appendingPathComponent(old).resourceValues(forKeys: [.fileSizeKey]).fileSize,
                          Int64(size) == record.source.byteSize {
                    // The same track twice: the record stays with the one it has, and the copy is left alone (taking it in
                    // would move the record back and forth between them on every look).
                    memory.duplicates.insert(path)
                } else {
                    pending.append(Pending(file: file, id: id, why: .new))
                }
            } else {
                pending.append(Pending(file: file, id: id, why: .new))
            }
        }
        memory.prints = memory.prints.filter { stillHere.contains($0.key) }
        memory.dated = memory.dated.filter { stillHere.contains($0.key) }
        memory.waits = memory.waits.filter { stillHere.contains($0.key) }
        memory.duplicates.formIntersection(stillHere)
        return (pending, unsettled, mostWaits)
    }

    /// Takes one track in: its record (found or new) moved to where the file is, the sound's length and codec,
    /// and the `music` section and `usage` from CutGood's note when there is one. The note is only ever read. A
    /// file without a note keeps what its record already held (an empty `music` for a new one). Saved with its
    /// sidecar beside the file.
    public static func takeIn(_ item: Pending, library: Library) async throws -> ClipRecord {
        try await takeInChanged(item, library: library).record
    }

    /// As `takeIn`, and whether the record changed (nothing is written when it didn't).
    static func takeInChanged(_ item: Pending, library: Library) async throws -> (record: ClipRecord, changed: Bool) {
        let file = item.file
        let id = try item.id ?? Fingerprint.id(of: file.url, byteSize: file.source.byteSize)
        let existing = try library.record(id)
        let record = try await takeIn(item, id: id, existing: existing, library: library)
        return (record, record != existing)
    }

    private static func takeIn(_ item: Pending, id: String, existing: ClipRecord?, library: Library) async throws -> ClipRecord {
        let file = item.file
        var record = existing ?? ClipRecord(id: id, source: file.source)
        if case .moved(let old) = item.why, old != file.source.relativePath,
           !FileManager.default.fileExists(atPath: library.root.appendingPathComponent(old).path) {
            // The sidecar stayed behind when the file was moved in Finder.
            try? FileManager.default.removeItem(at: library.root.appendingPathComponent(old + ".findgood.json"))
        }
        let sameFile = record.library?.relativePath == file.source.relativePath && record.source.byteSize == file.source.byteSize
        record.schema = ClipRecord.currentSchema
        record.source = file.source
        record.library = ClipRecord.LibraryCopy(relativePath: file.source.relativePath, copiedAt: sameFile ? record.library?.copiedAt ?? Date() : Date())
        if record.media == nil || !sameFile { record.media = try await probe(file.url) }
        var music = record.music ?? ClipRecord.Music()
        if let url = noteURL(for: file.url), let stamp = stamp(url) {
            do {
                let note = try MusicNote.read(url)
                music = note.music(read: stamp)
                record.usage = note.usage
                record.problem = nil
            } catch {
                // Read again once CutGood writes it anew.
                music.noteRead = stamp
                record.problem = "CutGood's note couldn't be read: \(error.localizedDescription)"
            }
        }
        record.music = music
        try library.prepare()
        return try library.save(record, changedFrom: existing)
    }

    /// A sound file's length and codec ("mp3", "aac", "pcm"…). Throws when it has no sound that plays.
    public static func probe(_ url: URL) async throws -> ClipRecord.Media {
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else {
            throw FindGoodError.invalid("\(url.lastPathComponent) has no sound.")
        }
        let duration = try await asset.load(.duration)
        let formats = try await track.load(.formatDescriptions)
        var media = ClipRecord.Media(durationSeconds: duration.seconds.isFinite ? duration.seconds : 0, width: 0, height: 0)
        guard media.durationSeconds > 0 else { throw FindGoodError.invalid("\(url.lastPathComponent) has no sound that plays.") }
        media.codec = formats.first.map { codecName(CMFormatDescriptionGetMediaSubType($0)) }
        return media
    }

    /// The codec as a word: `.mp3` is "mp3", `lpcm` "pcm".
    static func codecName(_ code: FourCharCode) -> String {
        let raw = MediaProbe.fourCC(code)
        switch raw {
        case "lpcm": return "pcm"
        default: return raw.trimmingCharacters(in: CharacterSet(charactersIn: ". ")).lowercased()
        }
    }

    /// The library's tracks whose files are still there, newest first.
    public static func present(_ records: [ClipRecord], in library: Library) -> [ClipRecord] {
        let paths = Set(files(in: library).map(\.source.relativePath))
        return records.filter { $0.isMusic && $0.library.map { paths.contains($0.relativePath) } == true }.sorted { made($0) > made($1) }
    }

    /// When a track was made: the note's date, else the file's.
    public static func made(_ record: ClipRecord) -> Date { record.music?.made ?? record.source.modified }

    /// The file of a track in its library.
    public static func fileURL(_ record: ClipRecord, in library: Library) -> URL? {
        record.library.map { library.root.appendingPathComponent($0.relativePath) }
    }
}

extension ClipRecord {
    /// A track in the Music library as CutGood's note tells it (`cutgood.music-note.v1`): how it was made and for
    /// which video, what CutGood measured, and what Good Junk heard. Any field may be missing; a track dropped
    /// in by hand has none.
    public struct Music: Codable, Equatable, Sendable {
        public var takeId: String?
        public var goodJunkId: String?
        /// "lyria", and the name to show ("Lyria 3.5").
        public var provider: String?
        public var providerName: String?
        public var model: String?
        public var made: Date?
        /// What was asked for: the vibe in a few words, why, the prompt sent, and what to leave out.
        public var vibe: String?
        public var why: String?
        public var prompt: String?
        public var exclude: String?
        public var madeFor: MadeFor?
        public var measured: Measured?
        /// What it sounds like, heard by Good Junk's listener; nil when it wasn't heard.
        public var heard: Heard?
        /// CutGood's note as last read (its time and size), so a changed note is read again.
        public var noteRead: NoteRead?

        public init() {}

        /// Who made it, to show: the provider's name.
        public var maker: String? { (providerName ?? provider).flatMap { $0.isEmpty ? nil : $0 } }
        /// Beats a minute, when CutGood's beat tracker measured them.
        public var tempo: Double? { measured?.tempoBPM.flatMap { $0 > 0 ? $0 : nil } }

        private enum CodingKeys: String, CodingKey {
            case takeId, goodJunkId, provider, providerName, model, made, vibe, why, prompt, exclude, madeFor, measured, heard, noteRead
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            takeId = c.loose(.takeId); goodJunkId = c.loose(.goodJunkId)
            provider = c.loose(.provider); providerName = c.loose(.providerName); model = c.loose(.model)
            made = c.loose(.made)
            vibe = c.loose(.vibe); why = c.loose(.why); prompt = c.loose(.prompt); exclude = c.words(.exclude)
            madeFor = c.loose(.madeFor); measured = c.loose(.measured); heard = c.loose(.heard)
            noteRead = c.loose(.noteRead)
        }

        /// The video and segment it was made for, and the stretch of it.
        public struct MadeFor: Codable, Equatable, Sendable {
            public var videoId: String?
            public var videoTitle: String?
            public var segmentId: String?
            public var segmentTitle: String?
            public var fromSeconds: Double?
            public var toSeconds: Double?

            private enum CodingKeys: String, CodingKey { case videoId, videoTitle, segmentId, segmentTitle, fromSeconds, toSeconds }

            public init(from decoder: Decoder) throws {
                let c = try decoder.container(keyedBy: CodingKeys.self)
                videoId = c.loose(.videoId); videoTitle = c.loose(.videoTitle); segmentId = c.loose(.segmentId)
                segmentTitle = c.loose(.segmentTitle); fromSeconds = c.loose(.fromSeconds); toSeconds = c.loose(.toSeconds)
            }
        }

        /// CutGood's own beat tracker's numbers, never the listener's guess.
        public struct Measured: Codable, Equatable, Sendable {
            public var seconds: Double?
            public var tempoBPM: Double?
            public var beats: Int?
            public var bars: Int?

            private enum CodingKeys: String, CodingKey { case seconds, tempoBPM, beats, bars }

            public init(from decoder: Decoder) throws {
                let c = try decoder.container(keyedBy: CodingKeys.self)
                seconds = c.loose(.seconds); tempoBPM = c.loose(.tempoBPM); beats = c.loose(.beats); bars = c.loose(.bars)
            }
        }

        /// What the listener heard, in plain words, for finding a track by how it sounds.
        public struct Heard: Codable, Equatable, Sendable {
            public var description: String?
            public var instruments: [String]?
            public var mood: [String]?
            /// low, medium or high; sparse, medium or busy.
            public var energy: String?
            public var density: String?
            public var hasDrums: Bool?
            public var hasVocals: Bool?
            /// What happens over time, with rough times.
            public var changes: String?
            public var goodFor: [String]?
            public var weakSpots: [String]?
            public var model: String?
            /// When it was heard, as the server wrote it.
            public var at: String?

            private enum CodingKeys: String, CodingKey {
                case description, instruments, mood, energy, density, hasDrums, hasVocals, changes, goodFor, weakSpots, model, at
            }

            public init(from decoder: Decoder) throws {
                let c = try decoder.container(keyedBy: CodingKeys.self)
                description = c.loose(.description); instruments = c.list(.instruments); mood = c.list(.mood)
                energy = c.loose(.energy); density = c.loose(.density); hasDrums = c.loose(.hasDrums); hasVocals = c.loose(.hasVocals)
                changes = c.loose(.changes); goodFor = c.list(.goodFor); weakSpots = c.list(.weakSpots); model = c.loose(.model); at = c.loose(.at)
            }
        }

        public struct NoteRead: Codable, Equatable, Sendable {
            public var modified: Date
            public var bytes: Int64
            /// The same note: the same size, and the same time to the second (records keep whole seconds).
            func same(_ other: NoteRead) -> Bool { bytes == other.bytes && abs(modified.timeIntervalSince(other.modified)) < 1 }
        }
    }
}

/// CutGood's note beside a track (`<file>.cutgood.json`, `cutgood.music-note.v1`). CutGood owns it and FindGood
/// only reads it. A field of a shape this build doesn't expect reads as missing, so a newer CutGood never stops a
/// take-in.
public struct MusicNote: Decodable, Equatable, Sendable {
    public var schema: String?
    public var takeId: String?
    public var goodJunkId: String?
    public var provider: String?
    public var providerName: String?
    public var model: String?
    public var made: Date?
    public var vibe: String?
    public var why: String?
    public var prompt: String?
    public var exclude: String?
    public var madeFor: ClipRecord.Music.MadeFor?
    public var measured: ClipRecord.Music.Measured?
    public var heard: ClipRecord.Music.Heard?
    /// Each video and segment that used the track ("sent" to Final Cut), once each, oldest first.
    public var uses: [Use]

    public struct Use: Decodable, Equatable, Sendable {
        public var videoId: String?
        public var videoTitle: String?
        public var segmentId: String?
        public var segmentTitle: String?
        public var at: Date?
        public var how: String?

        private enum CodingKeys: String, CodingKey { case videoId, videoTitle, segmentId, segmentTitle, at, how }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            videoId = c.loose(.videoId); videoTitle = c.loose(.videoTitle); segmentId = c.loose(.segmentId)
            segmentTitle = c.loose(.segmentTitle); at = c.loose(.at); how = c.loose(.how)
        }
    }

    private enum CodingKeys: String, CodingKey {
        case schema, takeId, goodJunkId, provider, providerName, model, made, vibe, why, prompt, exclude, madeFor, measured, heard, uses
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        schema = c.loose(.schema)
        guard schema?.hasPrefix("cutgood.music-note") ?? false else {
            throw FindGoodError.invalid("it isn't a CutGood music note (\(schema ?? "no schema"))")
        }
        takeId = c.loose(.takeId); goodJunkId = c.loose(.goodJunkId)
        provider = c.loose(.provider); providerName = c.loose(.providerName); model = c.loose(.model)
        made = c.loose(.made)
        vibe = c.loose(.vibe); why = c.loose(.why); prompt = c.loose(.prompt); exclude = c.words(.exclude)
        madeFor = c.loose(.madeFor); measured = c.loose(.measured); heard = c.loose(.heard)
        uses = c.loose(.uses) ?? []
    }

    /// Reads ISO dates with or without fractions of a second.
    static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let text = try decoder.singleValueContainer().decode(String.self)
            let whole = ISO8601DateFormatter(), fractional = ISO8601DateFormatter()
            fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            guard let date = whole.date(from: text) ?? fractional.date(from: text) else {
                throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Not an ISO date: \(text)"))
            }
            return date
        }
        return decoder
    }()

    public static func read(_ url: URL) throws -> MusicNote {
        try decoder.decode(MusicNote.self, from: Data(contentsOf: url))
    }

    /// The record's `music` section: everything the note says about the track but its uses.
    public func music(read: ClipRecord.Music.NoteRead?) -> ClipRecord.Music {
        var music = ClipRecord.Music()
        music.takeId = takeId; music.goodJunkId = goodJunkId
        music.provider = provider; music.providerName = providerName; music.model = model
        music.made = made
        music.vibe = vibe; music.why = why; music.prompt = prompt; music.exclude = exclude
        music.madeFor = madeFor; music.measured = measured; music.heard = heard
        music.noteRead = read
        return music
    }

    /// The uses as the record's `usage`, oldest first; nil when it was never used.
    public var usage: [ClipRecord.Usage]? {
        let list = uses.map { use in
            ClipRecord.Usage(project: use.videoTitle ?? use.videoId ?? "A video", at: use.at ?? made ?? .distantPast,
                             videoId: use.videoId, segmentId: use.segmentId, segmentTitle: use.segmentTitle, how: use.how)
        }
        .sorted { $0.at < $1.at }
        return list.isEmpty ? nil : list
    }
}

extension KeyedDecodingContainer {
    /// The value, or nil when it's missing, null or of another shape.
    func loose<T: Decodable>(_ key: Key) -> T? { (try? decodeIfPresent(T.self, forKey: key)) ?? nil }

    /// A list of words; one word on its own reads as a list of one.
    func list(_ key: Key) -> [String]? {
        if let list: [String] = loose(key) { return list }
        return (loose(key) as String?).map { [$0] }
    }

    /// Words; a list of them reads joined with commas.
    func words(_ key: Key) -> String? {
        if let text: String = loose(key) { return text }
        return list(key).map { $0.joined(separator: ", ") }
    }
}

// MARK: Searching

/// What the Music tab is looking for: words, and whether used, and who made it.
public struct MusicQuery: Equatable, Sendable {
    public enum Use: String, CaseIterable, Sendable { case any, used, unused }
    public var text = ""
    public var use: Use = .any
    /// Who made it (`Music.maker`); nil for anyone.
    public var maker: String?

    public init(text: String = "", use: Use = .any, maker: String? = nil) { self.text = text; self.use = use; self.maker = maker }

    public var isEmpty: Bool { text.trimmingCharacters(in: .whitespaces).isEmpty && use == .any && maker == nil }
}

/// Finding a track by how it sounds: every word must appear in what was heard (description, mood, instruments,
/// what it's good for), what was asked for (vibe, prompt), or the videos it was made for and used in.
public enum MusicSearch {
    /// Everything a word may match, lowercased.
    public static func text(_ record: ClipRecord) -> String {
        var parts: [String] = [record.source.filename]
        if let music = record.music {
            if let heard = music.heard {
                parts += [heard.description ?? ""] + (heard.mood ?? []) + (heard.instruments ?? []) + (heard.goodFor ?? [])
            }
            parts += [music.vibe ?? "", music.prompt ?? "", music.madeFor?.videoTitle ?? "", music.madeFor?.segmentTitle ?? ""]
        }
        parts += (record.usage ?? []).flatMap { [$0.project, $0.segmentTitle ?? ""] }
        return parts.joined(separator: " ").lowercased()
    }

    public static func isUsed(_ record: ClipRecord) -> Bool { !(record.usage ?? []).isEmpty }

    /// The tracks passing the filters and holding every word, newest first. `text` may hand back a cached `text(record)`.
    public static func filter(_ records: [ClipRecord], _ query: MusicQuery, text: ((ClipRecord) -> String)? = nil) -> [ClipRecord] {
        let words = ClipSearch.words(query.text)
        return records.filter { record in
            guard record.isMusic else { return false }
            switch query.use {
            case .any: break
            case .used: if !isUsed(record) { return false }
            case .unused: if isUsed(record) { return false }
            }
            if let maker = query.maker, record.music?.maker != maker { return false }
            guard !words.isEmpty else { return true }
            let haystack = text?(record) ?? Self.text(record)
            return words.allSatisfy { haystack.contains($0) }
        }
        .sorted { MusicTracks.made($0) > MusicTracks.made($1) }
    }

    /// Who made the tracks, with how many each, most first.
    public static func makers(_ records: [ClipRecord]) -> [(name: String, count: Int)] {
        var counts: [String: Int] = [:]
        for record in records { if let maker = record.music?.maker { counts[maker, default: 0] += 1 } }
        return counts.map { ($0.key, $0.value) }.sorted { $0.count != $1.count ? $0.count > $1.count : $0.name < $1.name }
    }

    /// The videos that used a track, each once, in the order they first did.
    public static func videos(_ record: ClipRecord) -> [String] {
        var seen = Set<String>(), titles: [String] = []
        for use in record.usage ?? [] where seen.insert(use.videoId ?? use.project).inserted { titles.append(use.project) }
        return titles
    }
}

// MARK: Taking tracks in

/// The Music library's take-in queue: one file at a time, never asking an AI. `look` scans `Made/` and queues
/// what needs taking in; a file still being written is looked at again a few seconds later.
public actor MusicTakeIn {
    public enum Event: Sendable {
        /// What it is doing, in plain words ("Taking in 3 tracks…"); nil when it has nothing to do.
        case status(String?)
        /// A record taken in (or moved, or with a changed note), as now saved.
        case done(ClipRecord, library: URL)
        case failed(String, reason: String)
    }

    private let events: @Sendable (Event) -> Void
    private var queue: [(library: Library, item: MusicTracks.Pending)] = []
    private var queued: Set<String> = []
    private var running = false
    private var tried: Set<String> = []
    private var retry: Task<Void, Never>?
    private var looking = false
    private var lookAgain: (library: Library, trigger: LookTrigger)?
    private var memory = OwnMedia.Memory()
    private var lastLook: (root: URL, signature: Int)?
    private var status: String?
    public private(set) var stats = LookStats()

    public init(events: @escaping @Sendable (Event) -> Void = { _ in }) { self.events = events }

    /// True while anything is queued or being taken in.
    public var busy: Bool { running || !queue.isEmpty }

    /// Scans the library's `Made/` and queues what needs taking in. Only ever a Music library.
    public func look(_ library: Library) async { await look(library, because: .asked) }

    /// Scans `Made/` and queues what needs taking in; asked while a look runs, it is merged into one more look after it.
    public func look(_ library: Library, because trigger: LookTrigger) async {
        stats.asked[trigger, default: 0] += 1
        if looking {
            stats.merged += 1
            lookAgain = (library, lookAgain?.trigger ?? trigger)
            return
        }
        looking = true
        var next: (library: Library, trigger: LookTrigger)? = (library, trigger)
        while let current = next {
            lookAgain = nil
            await run(current.library, because: current.trigger)
            next = lookAgain
        }
        looking = false
        pump()
    }

    /// Waits until nothing is queued, running, looking or due another look (tests, and the command line).
    public func settle() async {
        while true {
            if let waiting = retry {
                await waiting.value
                if retry == waiting { retry = nil }
                continue
            }
            if !busy, !looking { return }
            try? await Task.sleep(for: .milliseconds(50))
        }
    }

    private func run(_ library: Library, because trigger: LookTrigger) async {
        retry?.cancel(); retry = nil
        guard FileManager.default.fileExists(atPath: library.root.path), library.info()?.kind == .music else { lastLook = nil; return }
        let state = (memory: memory, tried: tried, last: lastLook?.root == library.root ? lastLook?.signature : nil)
        let found = await Task.detached(priority: .utility) { () -> (signature: Int, result: (pending: [MusicTracks.Pending], unsettled: Bool, waits: Int, memory: OwnMedia.Memory)?, cpu: TimeInterval) in
            let start = LookClock.thread()
            return autoreleasepool {
                var hasher = Hasher()
                hasher.combine(state.tried.count)
                for (path, stamp) in MusicTracks.stamps(in: library) { hasher.combine(path); hasher.combine(stamp) }
                let signature = hasher.finalize()
                if let last = state.last, last == signature { return (signature, nil, LookClock.thread() - start) }
                var memory = state.memory
                let found = MusicTracks.pending(in: library, records: library.loadRecords(), tried: state.tried, now: Date(), memory: &memory)
                return (signature, (found.pending, found.unsettled, found.waits, memory), LookClock.thread() - start)
            }
        }.value
        stats.looks += 1
        stats.lookCPU += found.cpu
        stats.lastLookCPU = found.cpu
        stats.lastTrigger = trigger
        if trigger == .retry { stats.retries += 1 }
        guard let result = found.result else {
            stats.unchanged += 1
            takeInLog.debug("music look (\(trigger.rawValue, privacy: .public)): unchanged, \(found.cpu * 1000, format: .fixed(precision: 2)) ms")
            return
        }
        memory = result.memory
        stats.fingerprints = memory.fingerprinted
        stats.duplicates = memory.duplicates.count
        lastLook = result.unsettled ? nil : (library.root, found.signature)
        for item in result.pending where queued.insert(item.file.source.relativePath).inserted {
            queue.append((library, item))
        }
        takeInLog.debug("music look (\(trigger.rawValue, privacy: .public)): \(result.pending.count) to take in, \(found.cpu * 1000, format: .fixed(precision: 2)) ms")
        if result.unsettled {
            let delay = OwnMedia.retryDelay(waits: result.waits)
            retry = Task { [weak self] in
                try? await Task.sleep(for: .seconds(delay))
                guard !Task.isCancelled else { return }
                await self?.look(library, because: .retry)
            }
        }
        pump()
    }

    /// Sent only when it changes.
    private func say(_ words: String?) {
        guard words != status else { return }
        status = words
        events(.status(words))
    }

    private func pump() {
        guard !running else { return }
        guard !queue.isEmpty else { if !looking { say(nil) }; return }
        let next = queue.removeFirst()
        running = true
        let left = queue.count + 1
        say(left == 1 ? "Taking in one track…" : "Taking in \(left) tracks…")
        Task { await self.work(next.library, next.item) }
    }

    private func work(_ library: Library, _ item: MusicTracks.Pending) async {
        do {
            let taken = try await MusicTracks.takeInChanged(item, library: library)
            if taken.changed {
                stats.takenIn += 1
                events(.done(taken.record, library: library.root))
            } else {
                stats.unchangedTakeIns += 1
            }
        } catch {
            if let id = item.id { tried.insert(id) }
            events(.failed(item.file.source.filename, reason: error.localizedDescription))
        }
        queued.remove(item.file.source.relativePath)
        running = false
        pump()
    }
}
