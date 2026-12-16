import Foundation
import CryptoKit
import Darwin

// Where made animations are kept, and how their versions work (VIDEO_PROJECT_PHASE6.md §2 and §5):
//
//   <root>/<animationId>/
//     index.json          cutgood.animation-index.v1: the beat it belongs to, the versions, the
//                         chosen one, the conversation so far and the attachments
//     v1/, v2/, …         each a worker's `result/` folder, moved in whole
//     attachments/        pictures the owner attached, kept once by sha256
//
// Two roots. Inside a video package (`<video>.cutgoodvideo/animations/`), and, until beats live in
// a video package, `<app library>/Animations/<productionId>/`, a sibling of the take library,
// `CuttingRoom` and `Videos` so `CUTGOOD_LIBRARY_DIR` isolates it. `AnimationStore.move` takes an
// animation from the second to the first when Phase 3 adopts the beat.
//
// Job folders (`job.json` + `inputs/`) are written to `<app library>/AnimationJobs/<jobId>/`; the
// worker writes its `result/` there, and `addVersion` moves it into the animation.

/// `index.json`: one animation, the beat it was made for and every version made so far.
public struct AnimationIndex: Codable, Equatable, Sendable, Identifiable {
    public static let format = "cutgood.animation-index.v1"

    /// The beat it belongs to. Beat ids like `B004` are reassigned when beats are made again, so
    /// the fingerprint of the words and what should be seen is what really says which beat it is.
    public struct BeatRef: Codable, Equatable, Sendable {
        public var videoId: String?
        public var productionId: String?
        public var segmentId: String?
        public var beatId: String?
        /// `AnimationJob.beatFingerprint(words:see:)` of `words` and `see`.
        public var fingerprint: String
        public var want: AnimationJob.Want
        /// The beat's words and what should be seen, as they were when the animation was made
        /// (or last reattached): the brief every job carries.
        public var words: String
        public var see: String
        public init(videoId: String? = nil, productionId: String? = nil, segmentId: String? = nil, beatId: String? = nil,
                    want: AnimationJob.Want = .animation, words: String, see: String) {
            self.videoId = videoId; self.productionId = productionId; self.segmentId = segmentId; self.beatId = beatId
            self.want = want; self.words = words; self.see = see
            self.fingerprint = AnimationJob.beatFingerprint(words: words, see: see)
        }
    }

    /// One delivered (or failed) job: the worker's `result/` folder, kept as `v<n>/`.
    public struct Version: Codable, Equatable, Sendable, Identifiable {
        /// The folder is `v<n>`.
        public var n: Int
        /// The job's round of notes.
        public var round: Int
        public var jobId: String
        /// When the worker finished (the result's `createdAt`).
        public var madeAt: String
        /// When it was added here.
        public var addedAt: String
        public var ended: AnimationResult.Ended
        /// The worker's round the video is from; nil when nothing was delivered.
        public var deliveredRound: Int?
        /// Paths relative to the animation's folder (`v2/video.mp4`); nil when nothing was delivered.
        public var video: String?
        public var poster: String?
        public var strip: String?
        public var summary: String
        public var error: String?
        public var id: Int { n }
        public var folder: String { "v\(n)" }
        /// Only a version with a video can be chosen.
        public var hasVideo: Bool { video != nil }
    }

    /// A picture the owner attached to the conversation, kept once in `attachments/`.
    public struct Attachment: Codable, Equatable, Sendable, Identifiable {
        public var name: String
        public var sha256: String
        /// `attachments/<sha256>.<ext>`, relative to the animation's folder.
        public var file: String
        public var mediaType: String
        public var bytes: Int
        public var note: String?
        public var addedAt: String
        public var id: String { sha256 }
        /// `png`, `jpg`…: the job's input is `inputs/<sha256>.<ext>`.
        public var ext: String { (file as NSString).pathExtension }
    }

    /// What the agent said it saw and changed in one of its own rounds inside a job.
    public struct AgentRound: Codable, Equatable, Sendable {
        public var n: Int
        public var good: Bool
        public var seen: [String]
        public var changed: [String]
    }

    /// One turn of the conversation: the owner's notes for a round, or what the agent made in one.
    public struct Entry: Codable, Equatable, Sendable {
        public var from: AnimationJob.Message.From
        /// The round of notes it belongs to.
        public var round: Int
        public var at: String
        public var text: String
        /// The agent's own rounds inside that job, for an agent entry.
        public var rounds: [AgentRound]?
    }

    public var format: String
    public var id: String
    public var name: String
    public var beat: BeatRef
    /// The owner's brief in his own words, beside the beat's words and what should be seen.
    public var brief: String
    public var versions: [Version]
    /// The version used in the video; nil until one is chosen.
    public var chosen: Int?
    public var conversation: [Entry]
    public var attachments: [Attachment]
    /// The owner's choices for the sound cues, by cue id (`AnimationSounds`): which sound, its level, or
    /// none. Nil (and absent) until one is made; a cue without a choice plays the agent's pick.
    public var soundChoices: [String: SoundChoice]?
    public struct SoundChoice: Codable, Equatable, Sendable {
        /// The library id of the sound chosen among the cue's; nil: the agent's pick.
        public var sound: String?
        /// dB; nil: the cue's own level.
        public var level: Double?
        /// Left out of the video.
        public var off: Bool
    }
    /// Made by the owner on the Animations page rather than for a beat (Simon, 2026-10-06): never
    /// matched to a beat, so it plays over nothing until he takes it into Final Cut himself. Nil (and
    /// absent) for an animation made for a beat.
    public var mine: Bool?
    /// The animation and version this one was copied from, when it is a copy.
    public var copiedFrom: CopiedFrom?
    public struct CopiedFrom: Codable, Equatable, Sendable {
        public var animationId: String
        public var name: String
        /// The version copied, as the original numbers it.
        public var version: Int?
    }
    public var revision: Int
    public var createdAt: String
    public var modifiedAt: String

    public init(id: String, name: String, beat: BeatRef, brief: String = "", createdAt: String) {
        self.format = Self.format; self.id = id; self.name = name; self.beat = beat; self.brief = brief
        self.versions = []; self.chosen = nil; self.conversation = []; self.attachments = []
        self.revision = 0; self.createdAt = createdAt; self.modifiedAt = createdAt
    }

    public func version(_ n: Int) -> Version? { versions.first { $0.n == n } }
    public var chosenVersion: Version? { chosen.flatMap(version) }
    /// The round of notes the next job is: one more than the last version's.
    public var nextRound: Int { (versions.map(\.round).max() ?? 0) + 1 }
    /// The owner's notes recorded for a round, oldest first.
    public func notes(round: Int) -> [String] { conversation.filter { $0.from == .simon && $0.round == round }.map(\.text) }

    public func validate() throws {
        try AnimationJob.requireFormat(format, Self.format, family: "cutgood.animation-index.", noun: "animation index")
        try Contract.require(Contract.identifier(id), "Invalid animation id.")
        for value in [beat.videoId, beat.productionId, beat.segmentId, beat.beatId].compactMap({ $0 }) {
            try Contract.require(Contract.identifier(value), "Invalid beat reference “\(value)”.")
        }
        try Contract.require(Contract.hash(beat.fingerprint), "The beat fingerprint must be a sha256.")
        try Contract.require(!name.isEmpty && name.count <= 200, "Name the animation (up to 200 characters).")
        try Contract.require(Set(versions.map(\.n)).count == versions.count && versions.allSatisfy { $0.n >= 1 }, "Invalid versions.")
        if let chosen { try Contract.require(version(chosen)?.hasVideo == true, "The chosen version has no video.") }
        try Contract.require(revision >= 0, "Invalid revision.")
    }
}

/// One animation folder whose `index.json` read and validated.
public struct AnimationEntry: Equatable, Sendable, Identifiable {
    public var folder: URL
    public var index: AnimationIndex
    public var id: String { index.id }
    public init(folder: URL, index: AnimationIndex) { self.folder = folder; self.index = index }
    public func folder(of version: AnimationIndex.Version) -> URL { folder.appendingPathComponent(version.folder, isDirectory: true) }
}

public enum AnimationStoreError: LocalizedError, Equatable {
    /// The index on disk is newer than the one being saved.
    case staleRevision(onDisk: Int, loaded: Int)
    /// No animation with that id in this store.
    case noAnimation
    case alreadyExists(String)
    case noSuchVersion(Int)
    /// That version has no video, so it cannot be used.
    case noVideo(Int)
    public var errorDescription: String? {
        switch self {
        case .staleRevision: "This animation was changed in another window. Reopen it to see the latest."
        case .noAnimation: "This animation is no longer here."
        case let .alreadyExists(id): "An animation “\(id)” is already here."
        case let .noSuchVersion(n): "There is no version \(n)."
        case let .noVideo(n): "Version \(n) has no video to use."
        }
    }
}

/// Copies of a store share one gate, so two writes cannot both commit the same revision.
private final class AnimationStoreGate: @unchecked Sendable {
    let lock = NSRecursiveLock()
}

public struct AnimationStore: Sendable {
    private let gate = AnimationStoreGate()
    public static let indexName = "index.json"
    public static let indexByteLimit = 8 * 1024 * 1024

    /// The folder that holds animation folders. Created on the first `create`, never by reading.
    public var root: URL
    /// The clock, so tests can pin the times written into `index.json`.
    public var now: @Sendable () -> Date
    public init(root: URL, now: @escaping @Sendable () -> Date = { Date() }) { self.root = root; self.now = now }

    // MARK: Where

    public func folder(for id: String) -> URL { root.appendingPathComponent(id, isDirectory: true) }

    // MARK: Create, open, list

    /// A new animation for a beat reference (or a one-off with no beat: give only words and see).
    /// `mine`: the owner's own, made on the Animations page, never matched to a beat.
    public func create(_ beat: AnimationIndex.BeatRef, name: String, brief: String = "", mine: Bool = false, id: String = AnimationStore.newId()) throws -> AnimationEntry {
        gate.lock.lock(); defer { gate.lock.unlock() }
        let folder = folder(for: id)
        guard !FileManager.default.fileExists(atPath: folder.path) else { throw AnimationStoreError.alreadyExists(id) }
        var index = AnimationIndex(id: id, name: name, beat: beat, brief: brief, createdAt: stamp())
        index.mine = mine ? true : nil
        index.revision = 1
        try index.validate()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        do { try Self.writeIndex(index, in: folder) } catch { try? FileManager.default.removeItem(at: folder); throw error }
        return AnimationEntry(folder: folder, index: index)
    }

    public func open(_ id: String) throws -> AnimationEntry {
        gate.lock.lock(); defer { gate.lock.unlock() }
        guard Contract.identifier(id), let index = try Self.readIndex(in: folder(for: id)) else { throw AnimationStoreError.noAnimation }
        return AnimationEntry(folder: folder(for: id), index: index)
    }

    // MARK: Changing an animation

    /// Add a version from a finished job's `result/` folder. `animation.json` must validate, belong
    /// to this animation and name files that are there; otherwise nothing moves and the job folder
    /// is left as it was. The folder is moved, not copied. The agent's rounds join the
    /// conversation, and the first version with a video is chosen when none is.
    public func addVersion(fromResult result: URL, to index: AnimationIndex) throws -> AnimationIndex {
        gate.lock.lock(); defer { gate.lock.unlock() }
        try requireCurrent(index.id, index.revision)
        let made = try Self.readResult(in: result)
        try Contract.require(made.animationId == index.id, "This result belongs to another animation (“\(made.animationId)”).")
        let folder = folder(for: index.id)
        let n = max(index.versions.map(\.n).max() ?? 0, Self.versionFoldersOnDisk(in: folder).max() ?? 0) + 1
        let target = folder.appendingPathComponent("v\(n)", isDirectory: true)
        try FileManager.default.moveItem(at: result, to: target)
        let at = stamp()
        var next = index
        let prefix = "v\(n)/"
        next.versions.append(AnimationIndex.Version(n: n, round: made.round, jobId: made.jobId, madeAt: made.createdAt, addedAt: at, ended: made.ended,
                                                    deliveredRound: made.deliveredRound, video: made.video.map { prefix + $0.file },
                                                    poster: made.poster.map { prefix + $0.file }, strip: made.strip.map { prefix + $0.file },
                                                    summary: made.summary, error: made.error))
        let text = made.summary.isEmpty ? (made.error ?? "Nothing was delivered.") : made.summary
        next.conversation.append(AnimationIndex.Entry(from: .agent, round: made.round, at: at, text: text,
                                                      rounds: made.rounds.map { AnimationIndex.AgentRound(n: $0.n, good: $0.good, seen: $0.seen, changed: $0.changed) }))
        if next.chosen == nil, made.video != nil { next.chosen = n }
        next.revision += 1; next.modifiedAt = at
        do {
            try next.validate()
            try Self.writeIndex(next, in: folder)
        } catch {
            try? FileManager.default.moveItem(at: target, to: result)
            throw error
        }
        return next
    }

    // MARK: Building the next job

    /// Round 1: the beat's words and what should be seen, the owner's brief (with any notes he
    /// left before the first build), no previous round.
    public func firstJob(for index: AnimationIndex, attachments: [AnimationIndex.Attachment]? = nil, data: AnimationJob.DataSet = AnimationJob.DataSet(),
                         brand: AnimationJob.BrandSnapshot, canvas: AnimationJob.Canvas, timing: AnimationJob.Timing = .free,
                         engine: AnimationJob.Engine = AnimationJob.Engine(), limits: AnimationJob.Limits = AnimationJob.Limits(),
                         output: AnimationJob.Output = .auto, assets: AnimationAssetPick = AnimationAssetPick(), jobId: String? = nil) throws -> (job: AnimationJob, inputs: [URL]) {
        try Contract.require(index.versions.isEmpty, "This animation already has versions: the next round starts from one of them.")
        let early = index.notes(round: 1)
        let brief = ([index.brief] + early).filter { !$0.isEmpty }.joined(separator: "\n\n")
        return try job(for: index, round: 1, brief: brief, notes: "", conversation: [], previous: nil, attachments: attachments, data: data,
                       brand: brand, canvas: canvas, timing: timing, engine: engine, limits: limits, output: output, assets: assets, jobId: jobId)
    }

    /// The next round of notes: round = the last version's round + 1; `previous` is the chosen
    /// version's source, inline, and its log (`from` picks another version; with none chosen, the
    /// latest with a video; with no video at all, the round is a rebuild from the brief). `notes`
    /// nil means the notes recorded for this round. The conversation is everything said before it.
    public func nextJob(for index: AnimationIndex, notes: String? = nil, attachments: [AnimationIndex.Attachment]? = nil,
                        data: AnimationJob.DataSet = AnimationJob.DataSet(), brand: AnimationJob.BrandSnapshot, canvas: AnimationJob.Canvas,
                        timing: AnimationJob.Timing = .free, engine: AnimationJob.Engine = AnimationJob.Engine(),
                        limits: AnimationJob.Limits = AnimationJob.Limits(), output: AnimationJob.Output = .auto,
                        from version: Int? = nil, assets: AnimationAssetPick = AnimationAssetPick(), retime: AnimationRetime? = nil,
                        jobId: String? = nil) throws -> (job: AnimationJob, inputs: [URL]) {
        let round = index.nextRound
        try Contract.require(retime == nil || round > 1, "There is no version with a video to retime.")
        guard round > 1 else {
            return try firstJob(for: index, attachments: attachments, data: data, brand: brand, canvas: canvas, timing: timing,
                                engine: engine, limits: limits, output: output, assets: assets, jobId: jobId)
        }
        let base: AnimationIndex.Version?
        if let version {
            guard let found = index.version(version) else { throw AnimationStoreError.noSuchVersion(version) }
            guard found.hasVideo else { throw AnimationStoreError.noVideo(version) }
            base = found
        } else {
            base = index.chosenVersion ?? index.versions.last(where: \.hasVideo)
        }
        let previous = try base.map { try self.previous(from: $0, of: index) }
        // A retime renders a version's code with new scene timings: it needs that code, and no notes go with it.
        if retime != nil { try Contract.require(previous != nil, "There is no version with a video to retime.") }
        let said = index.conversation.filter { $0.round < round }.suffix(200).map { entry in
            AnimationJob.Message(from: entry.from, round: entry.round, text: Self.clip(Self.messageText(entry), 8_000))
        }
        return try job(for: index, round: round, brief: index.brief, notes: retime != nil ? "" : notes ?? index.notes(round: round).joined(separator: "\n\n"),
                       conversation: Array(said), previous: previous, attachments: attachments, data: data, brand: brand, canvas: canvas,
                       timing: timing, engine: engine, limits: limits, output: output, assets: assets, retime: retime, jobId: jobId)
    }

    /// A version's source files (from its `source/` folder, as its `animation.json` lists them) and
    /// its log, within the contract's caps. Files of other kinds (a picture the agent made, say)
    /// are left out and named in the log; a source over 512 KB is refused.
    public func previous(from version: AnimationIndex.Version, of index: AnimationIndex) throws -> AnimationJob.Previous {
        let folder = folder(for: index.id).appendingPathComponent(version.folder, isDirectory: true)
        let made = try Self.readResult(in: folder)
        guard let source = made.source else { throw AnimationStoreError.noVideo(version.n) }
        var files: [String: String] = [:], left: [String] = [], total = 0
        for file in source.files {
            let ext = (file.path as NSString).pathExtension.lowercased()
            guard AnimationJob.sourceExtensions.contains(ext) else { left.append(file.path); continue }
            let data = try Data(contentsOf: folder.appendingPathComponent("source", isDirectory: true).appendingPathComponent(file.path))
            guard let text = String(data: data, encoding: .utf8) else { throw CoreError.invalid("Version \(version.n)’s \(file.path) is not text, so it cannot travel with the next round.") }
            files[file.path] = text; total += data.count
        }
        try Contract.require(!files.isEmpty, "Version \(version.n) has no source files the next round can start from.")
        try Contract.require(total <= AnimationJob.maxPreviousBytes,
                             "Version \(version.n)’s source is \(Self.kilobytes(total)); a round can carry \(Self.kilobytes(AnimationJob.maxPreviousBytes)). Rebuild from the brief instead.")
        var log = "Round \(made.round) of notes (version \(version.n)), ended \(made.ended.rawValue). \(made.summary)"
        for round in made.rounds {
            log += "\nAgent round \(round.n)\(round.good ? "" : " (not good)"): seen: \(round.seen.joined(separator: " ")) changed: \(round.changed.joined(separator: " "))"
        }
        if !left.isEmpty { log += "\nNot carried (not source text): \(left.joined(separator: ", "))." }
        return AnimationJob.Previous(round: made.round, files: files, log: Self.clipBytes(log, AnimationJob.maxPreviousLogBytes))
    }

    /// Write a job folder: `<jobsRoot>/<jobId>/job.json` and `inputs/<sha256>.<ext>` for each input
    /// (the attachment and asset files `firstJob`/`nextJob` returned). The job is validated first.
    @discardableResult
    public static func writeJob(_ job: AnimationJob, inputs: [URL], in jobsRoot: URL) throws -> URL {
        try job.validate()
        let folder = jobsRoot.appendingPathComponent(job.jobId, isDirectory: true)
        guard !FileManager.default.fileExists(atPath: folder.path) else { throw CoreError.invalid("A job “\(job.jobId)” already exists.") }
        let data = try job.encoded()
        try Contract.require(data.count <= AnimationJob.maxJobBytes, "job.json would be larger than 2 MB.")
        let inputsFolder = folder.appendingPathComponent("inputs", isDirectory: true)
        try FileManager.default.createDirectory(at: inputsFolder, withIntermediateDirectories: true)
        do {
            for input in inputs {
                let target = inputsFolder.appendingPathComponent(input.lastPathComponent)
                if !FileManager.default.fileExists(atPath: target.path) { try FileManager.default.copyItem(at: input, to: target) }
            }
            try writeAtomically(data, to: folder.appendingPathComponent("job.json"), directory: folder)
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
        return folder
    }

    private func job(for index: AnimationIndex, round: Int, brief: String, notes: String, conversation: [AnimationJob.Message], previous: AnimationJob.Previous?,
                     attachments chosen: [AnimationIndex.Attachment]?, data: AnimationJob.DataSet, brand: AnimationJob.BrandSnapshot,
                     canvas: AnimationJob.Canvas, timing: AnimationJob.Timing, engine: AnimationJob.Engine, limits: AnimationJob.Limits,
                     output: AnimationJob.Output, assets: AnimationAssetPick, retime: AnimationRetime? = nil, jobId: String?) throws -> (job: AnimationJob, inputs: [URL]) {
        let attachments = chosen ?? index.attachments
        try Contract.require(assets.assets.count <= AnimationAssetLibrary.maxPerJob, "A round can carry up to 64 assets; pick fewer.")
        try Contract.require(attachments.count <= 32, "A round can carry up to 32 attachments; choose fewer.")
        var inputs: [URL] = []
        let folder = folder(for: index.id)
        let carried = try attachments.map { attachment -> AnimationJob.Attachment in
            let url = folder.appendingPathComponent(attachment.file)
            try Contract.require(FileManager.default.fileExists(atPath: url.path), "The attachment “\(attachment.name)” is missing from the animation’s folder.")
            if !inputs.contains(url) { inputs.append(url) }
            return AnimationJob.Attachment(name: attachment.name,
                                           file: AnimationJob.InputFile(sha256: attachment.sha256, path: "inputs/\(attachment.sha256).\(attachment.ext)",
                                                                        mediaType: attachment.mediaType, bytes: attachment.bytes),
                                           note: attachment.note)
        }
        let beat = index.beat
        let subject = AnimationJob.Subject(videoId: beat.videoId, productionId: beat.productionId, segmentId: beat.segmentId, beatId: beat.beatId,
                                           beatFingerprint: beat.fingerprint, want: beat.want)
        let job = AnimationJob(jobId: jobId ?? Self.newJobId(animationId: index.id, round: round), animationId: index.id, round: round,
                               createdAt: Self.jobTime(now()), subject: subject,
                               brief: AnimationJob.Brief(narration: beat.words, see: beat.see, brief: brief), data: data, canvas: canvas,
                               timing: timing, brand: brand, assets: assets.assets, attachments: carried, conversation: conversation, notes: notes, previous: previous,
                               retime: retime, engine: engine, limits: limits, output: output)
        try job.validate()
        for file in assets.files where !inputs.contains(file) { inputs.append(file) }
        return (job, inputs)
    }

    // MARK: Reading and writing

    /// Decode and validate `index.json` in an animation folder; nil when there is none.
    public static func readIndex(in folder: URL) throws -> AnimationIndex? {
        let url = folder.appendingPathComponent(indexName)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let values = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey])
        try Contract.require(values.isRegularFile == true && values.isSymbolicLink != true, "The animation index is missing.")
        let size = values.fileSize ?? 0
        try Contract.require(size > 0 && size <= indexByteLimit, "The animation index is missing or larger than 8 MB.")
        let data = try Data(contentsOf: url)
        struct Header: Decodable { var format: String }
        let format = try JSONDecoder().decode(Header.self, from: data).format
        try AnimationJob.requireFormat(format, AnimationIndex.format, family: "cutgood.animation-index.", noun: "animation index")
        let index = try JSONDecoder().decode(AnimationIndex.self, from: data)
        try index.validate()
        return index
    }

    /// `animation.json` in a result folder, validated, with the files it names checked on disk.
    public static func readResult(in folder: URL) throws -> AnimationResult {
        let url = folder.appendingPathComponent("animation.json")
        guard FileManager.default.fileExists(atPath: url.path) else { throw CoreError.invalid("The result has no animation.json.") }
        let made = try AnimationResult.decode(Data(contentsOf: url))
        var named = [made.video?.file, made.poster?.file, made.strip?.file].compactMap { $0 }
        named += made.source.map { source in source.files.map { "source/" + $0.path } } ?? []
        for file in named {
            try Contract.require(FileManager.default.fileExists(atPath: folder.appendingPathComponent(file).path), "The result names \(file), which is not there.")
        }
        return made
    }

    /// Pretty, sorted and with plain slashes, so `index.json` diffs and reads well.
    public static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]; return encoder
    }

    static func writeIndex(_ index: AnimationIndex, in folder: URL) throws {
        let data = try encoder().encode(index)
        try Contract.require(data.count <= indexByteLimit, "The animation index would be larger than 8 MB.")
        try writeAtomically(data, to: folder.appendingPathComponent(indexName), directory: folder)
    }

    /// `ShootStore`'s write: atomic replace, flush the file, then fsync the directory entry.
    static func writeAtomically(_ data: Data, to url: URL, directory: URL) throws {
        try data.write(to: url, options: .atomic)
        let file = try FileHandle(forWritingTo: url)
        defer { try? file.close() }
        try file.synchronize()
        let descriptor = Darwin.open(directory.path, O_RDONLY)
        guard descriptor >= 0 else { throw POSIXError(.EIO) }
        defer { Darwin.close(descriptor) }
        guard Darwin.fsync(descriptor) == 0 else { throw POSIXError(.EIO) }
    }

    /// Refuse a write made from an index older than the one on disk.
    private func requireCurrent(_ id: String, _ loaded: Int) throws {
        guard let onDisk = try Self.readIndex(in: folder(for: id)) else { throw AnimationStoreError.noAnimation }
        guard onDisk.revision <= loaded else { throw AnimationStoreError.staleRevision(onDisk: onDisk.revision, loaded: loaded) }
    }

    private static func versionFoldersOnDisk(in folder: URL) -> [Int] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).compactMap { name in
            name.hasPrefix("v") ? Int(name.dropFirst()) : nil
        }
    }

    // MARK: Small helpers

    public static func newId() -> String { "anim-" + UUID().uuidString.lowercased() }
    static func newJobId(animationId: String, round: Int) -> String {
        "\(animationId.prefix(96))-r\(round)-\(UUID().uuidString.lowercased().prefix(8))"
    }

    /// Times in `index.json`: UTC, so the file reads the same on any Mac.
    func stamp() -> String {
        let formatter = ISO8601DateFormatter(); formatter.timeZone = TimeZone(identifier: "UTC")
        return formatter.string(from: now())
    }
    /// A job's `createdAt`: ISO 8601 with this Mac's offset.
    static func jobTime(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter(); formatter.timeZone = .current
        return formatter.string(from: date)
    }

    /// How a conversation entry reads in a job: an agent entry says what it saw and changed.
    static func messageText(_ entry: AnimationIndex.Entry) -> String {
        guard entry.from == .agent, let rounds = entry.rounds, !rounds.isEmpty else { return entry.text }
        let lines = rounds.map { round -> String in
            var parts: [String] = []
            if !round.seen.isEmpty { parts.append("seen: " + round.seen.joined(separator: " ")) }
            if !round.changed.isEmpty { parts.append("changed: " + round.changed.joined(separator: " ")) }
            return "Round \(round.n): " + (parts.isEmpty ? "no notes." : parts.joined(separator: "; "))
        }
        return ([entry.text] + lines).joined(separator: "\n")
    }

    static func clip(_ text: String, _ characters: Int) -> String { text.count <= characters ? text : String(text.prefix(characters - 1)) + "…" }
    static func clipBytes(_ text: String, _ bytes: Int) -> String {
        guard text.utf8.count > bytes else { return text }
        var out = ""
        for character in text {
            if out.utf8.count + String(character).utf8.count > bytes - 3 { break }
            out.append(character)
        }
        return out + "…"
    }
    static func kilobytes(_ bytes: Int) -> String { "\((bytes + 1023) / 1024) KB" }

    static func sha256(of file: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var hash = SHA256()
        while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty { hash.update(data: chunk) }
        return hash.finalize().hex
    }
}
