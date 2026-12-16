import CutGoodCore
import Foundation

/// Runs the shot index over a library (docs/SHOT_LANGUAGE.md): for each video clip, finds its shots on this
/// Mac (`ShotFinder`) when it has none from this version, marks pictures already seen in other clips, then,
/// with an AI, sorts and describes them (`ShotDescriber`). Every step is saved, so a stopped run carries on
/// where it left off; the newest clips go first. Clips whose file is on a drive that isn't plugged in wait.
/// A recording CutGood has marked clips in (an Extras recording, `ExtrasShots`) is left alone: those are its shots.
public struct ShotIndexer: Sendable {
    public var library: Library
    /// Clips worked on at once: each decodes video and runs Vision, so fewer than the classifier.
    public var jobs = 3

    public init(library: Library) { self.library = library }

    public enum Event: Sendable {
        case scanned(clips: Int)
        case step(id: String, title: String, what: String)
        case finished(ClipRecord, index: Int, of: Int)
        case failed(id: String, title: String, reason: String, index: Int, of: Int)
        /// The AI hit its usage limit; the run stopped and can be run again later.
        case paused(String)
        case switched(to: String, reason: String)
    }

    /// The describer as Settings has it (`FindGoodSettings.shots`), with its backup while "use the other subscription"
    /// is on; nil when neither CLI is installed and signed in.
    public static func clients(_ settings: FindGoodSettings = FindGoodSettings()) async -> (ai: AIClient, fallback: AIClient?)? {
        guard let pool = try? await FindRun.pool(settings.shots, settings.useFallback ? settings.backup(.shots) : nil, web: false) else { return nil }
        return (await pool.current, await pool.fallbackClient)
    }

    /// Where a clip's file is: its library copy, else where FindGood found it.
    public func fileURL(_ record: ClipRecord) -> URL {
        if let copy = record.library { return library.root.appendingPathComponent(copy.relativePath) }
        return URL(fileURLWithPath: record.source.root).appendingPathComponent(record.source.relativePath)
    }

    /// Whether `record` is a video the index covers: not a still or a meme, opened, and long enough.
    public static func covers(_ record: ClipRecord) -> Bool {
        guard let media = record.media, media.codec != "still", media.durationSeconds >= 1.5, !record.isMeme, !record.isMusic else { return false }
        return record.review?.decision != .reject
    }

    /// Whether `record` needs the free pass.
    public static func needsFinding(_ record: ClipRecord) -> Bool { covers(record) && record.shotIndex?.version != ShotFinder.version }

    /// Indexes `ids` (all covered clips when nil), describing with `ai` when given.
    public func run(ids: Set<String>? = nil, ai: AIClient?, fallback: AIClient? = nil, events: @escaping @Sendable (Event) -> Void) async throws {
        try library.refuseIfMusic("index shots in")
        try library.prepare()
        try RunLock.take(library, what: "indexing shots")
        defer { RunLock.release(library) }
        let own = library.info()?.kind != .overlay
        let records = library.loadRecords()
            .filter { Self.covers($0) && (ids?.contains($0.id) ?? true) && !ExtrasShots.has($0, root: library.root) }
            .filter { Self.needsFinding($0) || (ai != nil && ShotDescriber.needsAI($0)) || (!own && $0.library != nil && FFmpeg.executable != nil
                && ShotCleaner.due($0, file: fileURL($0))) }
            .sorted { ($0.origin?.fetched ?? $0.source.modified) > ($1.origin?.fetched ?? $1.source.modified) }
        events(.scanned(clips: records.count))
        let seen = Seen(library.loadRecords())
        let pool = ai.map { AIPool(primary: $0, fallback: fallback) }
        let total = records.count
        try await withThrowingTaskGroup(of: Void.self) { group in
            var next = 0
            func add() {
                guard next < total else { return }
                let position = next, record = records[position]
                next += 1
                group.addTask {
                    let title = record.origin?.title ?? record.source.filename
                    do {
                        var current = record
                        while true {
                            let client = await pool?.current
                            do {
                                current = try await index(current, own: own, ai: client, seen: seen) { events(.step(id: record.id, title: title, what: $0)) }
                                events(.finished(current, index: position + 1, of: total))
                                break
                            } catch CodexVisionError.rateLimited(let detail) {
                                guard let client, let moved = await pool?.exhausted(client) else { throw PipelineStop.rateLimited(detail) }
                                if moved.switched { events(.switched(to: moved.client.installation.cli.displayName + " " + moved.client.modelLabel, reason: detail)) }
                                if let saved = try? library.record(record.id) { current = saved }
                            }
                        }
                    } catch let error as PipelineStop {
                        throw error
                    } catch is CancellationError {
                        throw CancellationError()
                    } catch {
                        events(.failed(id: record.id, title: title, reason: error.localizedDescription, index: position + 1, of: total))
                    }
                }
            }
            for _ in 0..<min(max(1, jobs), total) { add() }
            do {
                while try await group.next() != nil { add() }
            } catch PipelineStop.rateLimited(let detail) {
                group.cancelAll()
                events(.paused(detail))
            }
        }
    }

    /// One clip: the free pass if due, then the AI pass if asked for. Saves after each.
    public func index(_ record: ClipRecord, own: Bool, ai: AIClient?, seen: Seen? = nil, step: (String) -> Void = { _ in }) async throws -> ClipRecord {
        var record = record
        // Saved as changes to the record as given: what others saved during a long find or clean is kept.
        var read = record
        let url = fileURL(record)
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw FindGoodError.invalid("Its file isn't here (\(url.deletingLastPathComponent().lastPathComponent)): plug in its drive and index again.")
        }
        if Self.needsFinding(record), let media = record.media {
            step("Finding its shots")
            let result = try await ShotFinder.find(url: url, media: media, own: own, coarseChanges: record.facts?.visual?.changes ?? [])
            var index = Self.carryOver(from: record.shotIndex, to: result.index)
            ShotPrints.save(result.prints, id: record.id, in: library)
            if let seen { index = await seen.marked(index, clip: record.id, prints: result.prints, library: library) }
            record.shotIndex = index
            record = try library.save(record, changedFrom: read)
            read = record
        }
        if !own, record.library != nil, ShotCleaner.due(record, file: url), FFmpeg.executable != nil {
            step("Painting its logo out")
            record = try await Self.clean(record, file: url, library: library)
            record = try library.save(record, changedFrom: read)
            read = record
        }
        if let ai, ShotDescriber.needsAI(record) {
            _ = try await ShotDescriber.run(&record, url: url, library: library, ai: ai, own: own, step: step)
        }
        return record
    }

    /// `record` with a copy of its file beside it, the small logos painted out (`ShotCleaner`); as it was when painting fails.
    public static func clean(_ record: ClipRecord, file: URL, library: Library) async throws -> ClipRecord {
        guard var index = record.shotIndex, let marks = index.picture.marks, let media = record.media else { return record }
        var record = record
        let out = try await ShotCleaner.clean(file, marks: marks, width: media.width, height: media.height)
        let root = library.root.standardizedFileURL.path
        guard out.standardizedFileURL.path.hasPrefix(root + "/") else { return record }
        index.cleaned = ShotIndex.Cleaned(relativePath: String(out.standardizedFileURL.path.dropFirst(root.count + 1)), marks: marks)
        record.shotIndex = index
        return record
    }

    /// The AI's work on shots that are still there (same id, edges within 0.2 s), so finding shots again
    /// with a new `ShotFinder.version` doesn't throw descriptions away.
    static func carryOver(from old: ShotIndex?, to new: ShotIndex) -> ShotIndex {
        guard let old else { return new }
        var index = new
        for i in index.shots.indices {
            guard let match = old.shots.first(where: { $0.id == index.shots[i].id && abs($0.start - index.shots[i].start) < 0.2
                && abs($0.end - index.shots[i].end) < 0.2 }) else { continue }
            if index.shots[i].use == nil { index.shots[i].use = match.use }
            index.shots[i].about = match.about
        }
        index.described = old.described
        index.cleaned = old.cleaned
        return index
    }

    /// Every shot already indexed in the library, to mark a clip's shots that show the same picture as
    /// another clip's (a re-upload, a stock shot in two news edits). Hashes narrow it; feature prints decide.
    public actor Seen {
        private var hashes: [(clip: String, shot: String, hash: UInt64)] = []

        public init(_ records: [ClipRecord]) {
            for record in records {
                for shot in record.shotIndex?.shots ?? [] {
                    if let hash = UInt64(shot.hash, radix: 16) { hashes.append((record.id, shot.id, hash)) }
                }
            }
        }

        func marked(_ index: ShotIndex, clip: String, prints: [String: [Float]], library: Library) -> ShotIndex {
            var index = index
            var cache: [String: [String: [Float]]] = [:]
            for i in index.shots.indices where index.shots[i].sameAs == nil {
                guard let hash = UInt64(index.shots[i].hash, radix: 16) else { continue }
                for other in hashes where other.clip != clip && ShotMath.hamming(other.hash, hash) <= ShotMath.hashNear {
                    let theirs = cache[other.clip] ?? ShotPrints.load(id: other.clip, in: library)
                    cache[other.clip] = theirs
                    if ShotMath.same(hashA: hash, printA: prints[index.shots[i].id], hashB: other.hash, printB: theirs[other.shot]) {
                        index.shots[i].sameAs = "\(other.clip)#\(other.shot)"
                        if !index.shots[i].flags.contains("repeat") { index.shots[i].flags.append("repeat") }
                        break
                    }
                }
            }
            hashes.removeAll { $0.clip == clip }
            for shot in index.shots { if let hash = UInt64(shot.hash, radix: 16) { hashes.append((clip, shot.id, hash)) } }
            return index
        }
    }
}

/// Feature prints of each clip's shots, kept beside the catalog rather than in the record: 768 numbers a
/// shot would make sidecars large. Only used to confirm that two shots are the same picture.
public enum ShotPrints {
    static func url(_ id: String, in library: Library) -> URL {
        library.workspace.appendingPathComponent("prints", isDirectory: true).appendingPathComponent("\(id).json")
    }

    static func save(_ prints: [String: [Float]], id: String, in library: Library) {
        let url = url(id, in: library)
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(prints) { try? data.write(to: url, options: .atomic) }
    }

    static func load(id: String, in library: Library) -> [String: [Float]] {
        (try? Data(contentsOf: url(id, in: library))).flatMap { try? JSONDecoder().decode([String: [Float]].self, from: $0) } ?? [:]
    }
}
