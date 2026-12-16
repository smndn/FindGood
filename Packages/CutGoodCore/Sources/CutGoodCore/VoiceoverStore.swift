import Foundation
import AVFoundation
import CryptoKit
import Darwin

// A voiceover segment on disk, inside `<Name>.cutgoodvideo/` (VIDEO_PROJECT_PHASE2.md §2):
//
//   recordings/<segmentId>/
//     <n> <title>.cutgood/     one package per recording, with its own transcript
//     originals/<file>         dragged-in audio as it came, when it had to be converted
//     Voiceover.cutgood/       the master: the joined WAV, the edit, the AI cut's record
//     voiceover.json           cutgood.voiceover.v1: the pieces, the cut's phase and settings
//   cache/voiceover-<segmentId>-<editHash>.wav   the rendered cut (rebuildable)
//
// `video.json` stays the one place that says which recordings exist and in what order;
// `voiceover.json` is written apart from it so background work never races the board's saves.

/// `voiceover.json`.
public struct VoiceoverState: Codable, Equatable, Sendable {
    public static let schemaVersion = "cutgood.voiceover.v1"

    /// The master package and the WAV it was joined into.
    public struct Master: Codable, Equatable, Sendable {
        /// `recordings/<segmentId>/Voiceover.cutgood`, relative to the video package.
        public var relativePath: String
        public var sourceSha256: String
        public init(relativePath: String, sourceSha256: String) { self.relativePath = relativePath; self.sourceSha256 = sourceSha256 }
    }

    /// Where the script cut is.
    public enum Phase: String, Codable, CaseIterable, Sendable {
        case waiting, transcribing, cutting, ready, checked, failed
    }

    /// The script cut's record.
    public struct Cut: Codable, Equatable, Sendable {
        public var phase: Phase
        /// The script text the cut was made to (`VoiceoverStore.scriptHash`); nil before one.
        public var scriptSha256: String?
        /// When the phase last changed.
        public var at: Date?
        public var engine: String?
        public var model: String?
        /// What to tell the user: why it failed, or what it is waiting for.
        public var message: String?
        /// The master's edit before the last cut, for Put Back the Previous Cut.
        public var previousEdit: EditDocument?
        /// The recordings the cut was made over (`VideoRecording.id`); a recording joined since is
        /// not cut yet. Nil before a cut.
        public var recordingIds: [String]?
        /// The AI's word cut with its joins moved into the quiet, before pacing: a new pacing is
        /// made from it without asking the AI again. Nil before a cut.
        public var wordEdit: EditDocument?
        /// The cut's length, for the board.
        public var durationUs: Int64?
        /// What the check against the script found in the kept words; nil when it did not run (no
        /// script, or before a cut), empty when it found nothing.
        public var flags: [VoiceoverFlag]?
        /// The pacing rule the cut was paced with (`VoiceoverPacing.rule`); nil for one older than
        /// the rule's number.
        public var pacingRule: Int?
        /// What Opus saw at the joins, looking at their spectrograms (`SpectrogramCheck`): kept
        /// while its join is (`SpectrogramCheck.stillAtJoins`), in with the check's flags. Nil
        /// before a look.
        public var heard: [VoiceoverFlag]?
        public init(phase: Phase = .waiting, scriptSha256: String? = nil, at: Date? = nil, engine: String? = nil, model: String? = nil,
                    message: String? = nil, previousEdit: EditDocument? = nil, recordingIds: [String]? = nil, wordEdit: EditDocument? = nil,
                    durationUs: Int64? = nil, flags: [VoiceoverFlag]? = nil) {
            self.phase = phase; self.scriptSha256 = scriptSha256; self.at = at; self.engine = engine; self.model = model
            self.message = message; self.previousEdit = previousEdit; self.recordingIds = recordingIds; self.wordEdit = wordEdit
            self.durationUs = durationUs; self.flags = flags
        }
        enum CodingKeys: String, CodingKey { case phase, scriptSha256, at, engine, model, message, previousEdit, recordingIds, wordEdit, durationUs, flags, pacingRule, heard }
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            phase = try c.decode(Phase.self, forKey: .phase)
            scriptSha256 = try c.decodeIfPresent(String.self, forKey: .scriptSha256)
            at = try c.decodeIfPresent(Date.self, forKey: .at)
            engine = try c.decodeIfPresent(String.self, forKey: .engine); model = try c.decodeIfPresent(String.self, forKey: .model)
            message = try c.decodeIfPresent(String.self, forKey: .message)
            previousEdit = try c.decodeIfPresent(EditDocument.self, forKey: .previousEdit)
            recordingIds = try c.decodeIfPresent([String].self, forKey: .recordingIds)
            wordEdit = try c.decodeIfPresent(EditDocument.self, forKey: .wordEdit)
            durationUs = try c.decodeIfPresent(Int64.self, forKey: .durationUs)
            flags = try c.decodeIfPresent([VoiceoverFlag].self, forKey: .flags)
            pacingRule = try c.decodeIfPresent(Int.self, forKey: .pacingRule)
            heard = try c.decodeIfPresent([VoiceoverFlag].self, forKey: .heard)
        }
    }

    /// How the script cut runs.
    public struct Settings: Codable, Equatable, Sendable {
        public var adherence: ScriptAIAdherence
        public var style: ScriptAIEditStyle
        /// How the silences are paced after the AI cut.
        public var pacing: VoiceoverPacing
        /// The editor's notes for the AI cut ("keep the aside about the lounge"); nil is none.
        public var notes: String?
        public init(adherence: ScriptAIAdherence = .strict, style: ScriptAIEditStyle = .cleanNatural, pacing: VoiceoverPacing = .standard,
                    notes: String? = nil) {
            self.adherence = adherence; self.style = style; self.pacing = pacing; self.notes = notes
        }
        /// `tightPacing` is how the first version stored pacing, on or off: still read, as tight
        /// or natural, and no longer written.
        enum CodingKeys: String, CodingKey { case adherence, style, pacing, notes, tightPacing }
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            let defaults = Settings()
            adherence = try c.decodeIfPresent(ScriptAIAdherence.self, forKey: .adherence) ?? defaults.adherence
            style = try c.decodeIfPresent(ScriptAIEditStyle.self, forKey: .style) ?? defaults.style
            // A pacing a newer CutGood added reads as the standard one.
            if let stored = try? c.decodeIfPresent(String.self, forKey: .pacing) {
                pacing = VoiceoverPacing(rawValue: stored) ?? .standard
            } else if let tight = try c.decodeIfPresent(Bool.self, forKey: .tightPacing) {
                pacing = tight ? .tight : .natural
            } else {
                pacing = defaults.pacing
            }
            notes = try c.decodeIfPresent(String.self, forKey: .notes)
        }
        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(adherence, forKey: .adherence); try c.encode(style, forKey: .style)
            try c.encode(pacing, forKey: .pacing); try c.encodeIfPresent(notes, forKey: .notes)
        }
    }

    public var schemaVersion: String
    public var segmentId: String
    /// Nil until the recordings were first joined.
    public var master: Master?
    /// The master's join, in playing order; empty with no master.
    public var pieces: [VoiceoverPiece]
    public var cut: Cut
    public var settings: Settings
    /// Pickups placed in the master, in the order they were placed (`VoiceoverStitch.plan(_:pickups:)`
    /// places them again in this order). Not written when empty.
    public var pickups: [VoiceoverPickup]
    /// Flags he said are fine ("It’s Fine"), by `VoiceoverFlag.key`: kept through every check and
    /// every cut, so the same flag found again stays dismissed. Not written when empty.
    public var dismissedFlags: [String]
    /// Room opened in the voice for a picture to play with no speech (`VoiceoverHold`), in the order
    /// they were opened. His, like the settings: kept through every cut. Not written when empty, so a
    /// voiceover with none is the file it always was.
    public var holds: [VoiceoverHold]

    public init(segmentId: String, master: Master? = nil, pieces: [VoiceoverPiece] = [], cut: Cut = Cut(), settings: Settings = Settings(),
                pickups: [VoiceoverPickup] = [], dismissedFlags: [String] = [], holds: [VoiceoverHold] = []) {
        schemaVersion = Self.schemaVersion; self.segmentId = segmentId; self.master = master; self.pieces = pieces
        self.cut = cut; self.settings = settings; self.pickups = pickups; self.dismissedFlags = dismissedFlags; self.holds = holds
    }
    public var plan: VoiceoverPlan { VoiceoverPlan(pieces: pieces) }

    enum CodingKeys: String, CodingKey { case schemaVersion, segmentId, master, pieces, cut, settings, pickups, dismissedFlags, holds }
    /// Fields this version does not know are ignored, so a newer CutGood's additions do not stop
    /// an older one reading the cut.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try c.decode(String.self, forKey: .schemaVersion)
        try Contract.require(schemaVersion == Self.schemaVersion, "This voiceover was written by a newer CutGood.")
        segmentId = try c.decode(String.self, forKey: .segmentId)
        master = try c.decodeIfPresent(Master.self, forKey: .master)
        pieces = try c.decodeIfPresent([VoiceoverPiece].self, forKey: .pieces) ?? []
        cut = try c.decodeIfPresent(Cut.self, forKey: .cut) ?? Cut()
        settings = try c.decodeIfPresent(Settings.self, forKey: .settings) ?? Settings()
        pickups = try c.decodeIfPresent([VoiceoverPickup].self, forKey: .pickups) ?? []
        dismissedFlags = try c.decodeIfPresent([String].self, forKey: .dismissedFlags) ?? []
        holds = try c.decodeIfPresent([VoiceoverHold].self, forKey: .holds) ?? []
        try validate()
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(schemaVersion, forKey: .schemaVersion); try c.encode(segmentId, forKey: .segmentId)
        try c.encodeIfPresent(master, forKey: .master); try c.encode(pieces, forKey: .pieces)
        try c.encode(cut, forKey: .cut); try c.encode(settings, forKey: .settings)
        if !pickups.isEmpty { try c.encode(pickups, forKey: .pickups) }
        if !dismissedFlags.isEmpty { try c.encode(dismissedFlags, forKey: .dismissedFlags) }
        if !holds.isEmpty { try c.encode(holds, forKey: .holds) }
    }

    public func validate() throws {
        try Contract.require(schemaVersion == Self.schemaVersion, "Unsupported voiceover version.")
        try Contract.require(Contract.identifier(segmentId), "Invalid voiceover segment id.")
        if let master {
            try Contract.require(master.relativePath == VoiceoverStore.relativeMasterPath(segmentId: segmentId), "The voiceover master must sit in its segment’s folder.")
            try Contract.require(Contract.hash(master.sourceSha256), "Invalid voiceover master identity.")
            try plan.validate()
        } else {
            try Contract.require(pieces.isEmpty, "Voiceover pieces need their master.")
        }
        try Contract.require(cut.scriptSha256.map(Contract.hash) ?? true, "Invalid script identity on the cut.")
        try Contract.require((cut.engine?.count ?? 0) <= 200 && (cut.model?.count ?? 0) <= 200 && (cut.message?.count ?? 0) <= 2_000, "Invalid cut record.")
        try cut.previousEdit?.validate()
        try cut.wordEdit?.validate()
        try Contract.require((cut.recordingIds ?? []).allSatisfy(Contract.identifier) && (cut.recordingIds?.count ?? 0) <= ScriptedSegmentContent.recordingLimit,
                             "Invalid recordings on the cut.")
        try Contract.require((cut.durationUs ?? 0) >= 0 && (cut.flags?.count ?? 0) <= VoiceoverFlag.limit, "Invalid cut record.")
        for flag in cut.flags ?? [] { try flag.validate() }
        try Contract.require((cut.heard?.count ?? 0) <= VoiceoverFlag.limit, "Invalid cut record.")
        for flag in cut.heard ?? [] { try flag.validate() }
        try Contract.require((settings.notes?.count ?? 0) <= VoiceoverFlag.textLimit, "The cutting notes are too long.")
        try Contract.require(pickups.count <= VoiceoverPickup.limit && Set(pickups.map(\.id)).count == pickups.count, "Invalid pickups on the voiceover.")
        for pickup in pickups { try pickup.validate() }
        try Contract.require(dismissedFlags.count <= VoiceoverFlag.limit && dismissedFlags.allSatisfy { $0.utf8.count <= 64 }, "Invalid dismissed flags.")
        try Contract.require(holds.count <= VoiceoverHold.limit && Set(holds.map(\.id)).count == holds.count, "Invalid holds in the voice.")
        for hold in holds { try hold.validate() }
    }
}

/// One thing the check against the script found in a cut's kept words, for the person to listen
/// to or record again (VIDEO_PROJECT_PHASE2.md §4, "Flags and pickups").
public struct VoiceoverFlag: Codable, Equatable, Sendable {
    public static let limit = 2_000
    public static let textLimit = 4_000

    public enum Kind: String, Codable, Sendable {
        /// A figure, date or name said differently from the script, or a meaning turned round.
        case wrongFact
        /// A script line, or part of one, with no kept reading.
        case missing
        /// A figure or name the script has that is not said there, or one it doesn't have: listen.
        case unclear
        /// A kept word lasting longer than `VoiceoverFlag.longWordUs`: a restart the transcript
        /// wrote as one word, or a long pause. Listen.
        case longWord
        /// A join that still sounds hard after the join pass (`JoinPass.inspect`): a click, sound
        /// cut off, or a jump in level. Listen to this join.
        case join
    }

    /// A kept word longer than this is flagged. Measured on a real read (2026-09-30): every kept
    /// word over 1.5 s hid a restart the transcript merged into it, or a long pause.
    public static let longWordUs: Int64 = 1_500_000

    public var kind: Kind
    /// The script sentence.
    public var line: String
    /// What the kept words say there; empty when nothing there was kept.
    public var said: String
    /// For a fact, the script's and what was said; for a missing part, its words.
    public var detail: String
    /// The master's word it is at (`TranscriptWord.id`), when there is one.
    public var wordId: String?
    /// Where it is in the master, in microseconds.
    public var atUs: Int64?
    /// The master's kept words said in its place, in order: what a pickup of just the flagged
    /// words replaces. Nil when not known (a join, or a flag saved before pickups).
    public var wordIds: [String]?
    /// The script's words it is about ("two point four"): what a pickup of just the flagged words
    /// reads. Nil when not known.
    public var words: String?

    public init(kind: Kind, line: String, said: String, detail: String, wordId: String? = nil, atUs: Int64? = nil,
                wordIds: [String]? = nil, words: String? = nil) {
        self.kind = kind; self.line = line; self.said = said; self.detail = detail; self.wordId = wordId; self.atUs = atUs
        self.wordIds = wordIds; self.words = words
    }
    /// A flag from the check against the script.
    public init(_ flag: ScriptCheck.Flag) {
        let kind: Kind
        switch flag.kind {
        case .wrongFact: kind = .wrongFact
        case .missing: kind = .missing
        case .unclear: kind = .unclear
        }
        self.init(kind: kind, line: flag.line, said: flag.said, detail: flag.detail, wordId: flag.wordID, atUs: flag.atUs,
                  wordIds: flag.wordIDs, words: flag.words)
    }

    enum CodingKeys: String, CodingKey { case kind, line, said, detail, wordId, atUs, wordIds, words }
    /// A kind a newer CutGood added reads as one to listen to.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        kind = Kind(rawValue: try c.decode(String.self, forKey: .kind)) ?? .unclear
        line = try c.decodeIfPresent(String.self, forKey: .line) ?? ""
        said = try c.decodeIfPresent(String.self, forKey: .said) ?? ""
        detail = try c.decodeIfPresent(String.self, forKey: .detail) ?? ""
        wordId = try c.decodeIfPresent(String.self, forKey: .wordId)
        atUs = try c.decodeIfPresent(Int64.self, forKey: .atUs)
        wordIds = try c.decodeIfPresent([String].self, forKey: .wordIds)
        words = try c.decodeIfPresent(String.self, forKey: .words)
    }

    public func validate() throws {
        try Contract.require(line.count <= Self.textLimit && said.count <= Self.textLimit && detail.count <= Self.textLimit
                             && (wordId?.utf8.count ?? 0) <= 160 && (atUs ?? 0) >= 0, "Invalid flag on the cut.")
        try Contract.require((words?.count ?? 0) <= Self.textLimit && (wordIds?.count ?? 0) <= 2_000 && (wordIds ?? []).allSatisfy { $0.utf8.count <= 160 },
                             "Invalid flag on the cut.")
    }

    /// The flags for `kept`, the words a cut keeps in order, against `script` (`ScriptReading.spoken`):
    /// `ScriptCheck`'s, and every kept word longer than `longWordUs`, at the script line it falls
    /// in. Texts are cut short to fit; at most `limit`, in time order.
    public static func check(script: String, kept: [TranscriptWord]) -> [VoiceoverFlag] {
        var flags = ScriptCheck.flags(script: script, kept: kept).map(VoiceoverFlag.init)
        let lines = ScriptCheck.lines(script: script, kept: kept)
        for word in kept where !word.isSpacing {
            if MissedSpeech.isMark(word), word.type == "audio_event", let start = word.startUs {
                let line = lines.last { ($0.atUs ?? .max) <= start }?.line ?? lines.first?.line ?? ""
                flags.append(VoiceoverFlag(kind: .unclear, line: line, said: word.text,
                                           detail: "Speech the transcript missed is kept here: listen, and strike it if it’s a slip", wordId: word.id, atUs: start))
                continue
            }
            guard let start = word.startUs, let end = word.endUs, end - start > longWordUs else { continue }
            let line = lines.last { ($0.atUs ?? .max) <= start }?.line ?? lines.first?.line ?? ""
            let seconds = String(format: "%.1f", Double(end - start) / 1_000_000)
            let text = word.text.trimmingCharacters(in: .whitespaces)
            flags.append(VoiceoverFlag(kind: .longWord, line: line, said: text,
                                       detail: "“\(text)” lasts \(seconds) s: listen for a restart or a long pause", wordId: word.id, atUs: start))
        }
        func short(_ text: String) -> String { text.count <= textLimit ? text : String(text.prefix(textLimit - 1)) + "…" }
        return flags.sorted { ($0.atUs ?? -1) < ($1.atUs ?? -1) }.prefix(limit).map { flag in
            var copy = flag; copy.line = short(flag.line); copy.said = short(flag.said); copy.detail = short(flag.detail)
            copy.words = flag.words.map(short); copy.wordIds = flag.wordIds.map { Array($0.prefix(2_000)) }
            return copy
        }
    }
}

public enum VoiceoverStore {
    public static let stateName = "voiceover.json"
    public static let masterPackageName = "Voiceover.cutgood"
    public static let originalsName = "originals"
    public static let stateByteLimit = 32 * 1024 * 1024

    // MARK: Paths

    /// `recordings/<segmentId>`, relative to the video package.
    public static func relativeFolder(segmentId: String) -> String { "\(VideoPackageFolder.recordings.rawValue)/\(segmentId)" }
    public static func relativeMasterPath(segmentId: String) -> String { "\(relativeFolder(segmentId: segmentId))/\(masterPackageName)" }
    public static func folder(segmentId: String, in videoPackage: URL) -> URL {
        videoPackage.appendingPathComponent(relativeFolder(segmentId: segmentId), isDirectory: true)
    }
    public static func masterPackage(segmentId: String, in videoPackage: URL) -> URL {
        videoPackage.appendingPathComponent(relativeMasterPath(segmentId: segmentId), isDirectory: true)
    }
    public static func stateURL(segmentId: String, in videoPackage: URL) -> URL {
        folder(segmentId: segmentId, in: videoPackage).appendingPathComponent(stateName)
    }

    /// `<n> <title>.cutgood`: the title with anything a file name cannot hold replaced.
    public static func recordingPackageName(number: Int, title: String) -> String {
        var base = title.trimmingCharacters(in: .whitespacesAndNewlines)
            .map { "/:\\\0".contains($0) || $0.isNewline ? "-" : String($0) }.joined()
        while base.hasPrefix(".") { base.removeFirst() }
        base = String(base.prefix(100)).trimmingCharacters(in: .whitespaces)
        return "\(number) \(base.isEmpty ? "Recording" : base).\(TakeLibrary.packageExtension)"
    }

    /// The number the next recording package takes in a segment's folder: one past the highest.
    public static func nextRecordingNumber(in segmentFolder: URL) -> Int {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: segmentFolder.path)) ?? []
        let numbers = names.filter { $0.hasSuffix(".\(TakeLibrary.packageExtension)") && $0 != masterPackageName }
            .compactMap { Int($0.prefix { $0.isNumber }) }
        return (numbers.max() ?? 0) + 1
    }

    // MARK: Hashes

    /// What the edit plays, not what its ranges are called: the source and the kept times.
    public static func editHash(_ edit: EditDocument) -> String {
        let lines = edit.ranges.map { "\($0.sourceSha256) \($0.startUs) \($0.endUs)" }.joined(separator: "\n")
        return String(SHA256.hash(data: Data(lines.utf8)).hex.prefix(16))
    }

    // MARK: Reading and writing

    /// Decode and validate `voiceover.json`; nil when there is none.
    public static func read(segmentId: String, in videoPackage: URL) throws -> VoiceoverState? {
        let url = stateURL(segmentId: segmentId, in: videoPackage)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let values = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey])
        try Contract.require(values.isRegularFile == true && values.isSymbolicLink != true, "The voiceover record is missing.")
        let size = values.fileSize ?? 0
        try Contract.require(size > 0 && size <= stateByteLimit, "The voiceover record is missing or exceeds 32 MiB.")
        let state = try decoder().decode(VoiceoverState.self, from: Data(contentsOf: url))
        try Contract.require(state.segmentId == segmentId, "This voiceover record belongs to another segment.")
        return state
    }

    /// Write `voiceover.json` atomically, sorted keys, fsynced, creating the segment's folder.
    public static func write(_ state: VoiceoverState, in videoPackage: URL) throws {
        try state.validate()
        let data = try encoder().encode(state)
        try Contract.require(data.count <= stateByteLimit, "The voiceover record would exceed 32 MiB.")
        let folder = folder(segmentId: state.segmentId, in: videoPackage)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent(stateName)
        // `ProjectStore.save`'s write: atomic replace, flush the file, then fsync the directory entry.
        try data.write(to: url, options: .atomic)
        let file = try FileHandle(forWritingTo: url)
        defer { try? file.close() }
        try file.synchronize()
        let descriptor = Darwin.open(folder.path, O_RDONLY)
        guard descriptor >= 0 else { throw POSIXError(.EIO) }
        defer { Darwin.close(descriptor) }
        guard Darwin.fsync(descriptor) == 0 else { throw POSIXError(.EIO) }
    }

    /// Pretty, sorted, plain slashes and ISO dates, so `voiceover.json` diffs and reads well.
    public static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }
    public static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601; return decoder
    }

    // MARK: The master

    /// Open the master package and check it is the one `state` names.
    public static func openMaster(_ state: VoiceoverState, in videoPackage: URL) throws -> VoiceoverMaster {
        guard let master = state.master else { throw CoreError.invalid("The recordings have not been joined yet.") }
        let project = try TakeLibrary.readManifest(at: videoPackage.appendingPathComponent(master.relativePath, isDirectory: true))
        try Contract.require(project.source.sha256 == master.sourceSha256 && project.source.durationUs == state.plan.durationUs,
                             "The joined voiceover changed since it was recorded here. Join the recordings again.")
        return VoiceoverMaster(project: project, plan: state.plan, holds: state.holds)
    }
}
