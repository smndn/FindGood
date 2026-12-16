import Foundation
import CryptoKit

/// Lossless JSON-shaped provider/provenance values. Unknown metadata is preserved, not repurposed as timing.
public enum JSONValue: Codable, Equatable, Sendable {
    case null, bool(Bool), number(Double), string(String), array([JSONValue]), object([String: JSONValue])
    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let v = try? c.decode(Bool.self) { self = .bool(v) }
        else if let v = try? c.decode(String.self) { self = .string(v) }
        else if let v = try? c.decode(Double.self) { self = .number(v) }
        else if let v = try? c.decode([JSONValue].self) { self = .array(v) }
        else { self = .object(try c.decode([String: JSONValue].self)) }
    }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .null: try c.encodeNil()
        case .bool(let v): try c.encode(v)
        case .number(let v): try c.encode(v)
        case .string(let v): try c.encode(v)
        case .array(let v): try c.encode(v)
        case .object(let v): try c.encode(v)
        }
    }
}
public struct TranscriptWord: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var text: String
    public var startUs: Int64?
    public var endUs: Int64?
    public var sourceIndex: Int
    public var sourceStartSeconds: Double?
    public var sourceEndSeconds: Double?
    public var speaker: String?
    public var confidence: Double?
    public var type: String?
    public var flags: [String]
    public init(id: String, text: String, startUs: Int64?, endUs: Int64?, sourceIndex: Int, flags: [String] = []) {
        self.id = id; self.text = text; self.startUs = startUs; self.endUs = endUs; self.sourceIndex = sourceIndex; self.flags = flags
    }
    public var interval: TimeIntervalUs? {
        guard let startUs, let endUs, startUs >= 0, endUs > startUs else { return nil }
        return TimeIntervalUs(startUs: startUs, endUs: endUs)
    }
    /// ElevenLabs returns the space between two words as its own timed token.
    /// It is kept in the stored transcript, but it is not a word to show or edit.
    public var isSpacing: Bool { type == "spacing" || text.allSatisfy(\.isWhitespace) }
}
public enum ScriptAIEditStyle: String, Codable, CaseIterable, Identifiable, Sendable {
    case conservative
    case cleanNatural = "clean-natural"
    case tightEnergetic = "tight-energetic"
    case socialHighRetention = "social-high-retention"
    public var id: String { rawValue }
}
/// How closely an AI edit should cut the take to the attached script.
public enum ScriptAIAdherence: String, Codable, CaseIterable, Identifiable, Sendable {
    case strict, balanced, loose
    public var id: String { rawValue }
}

public struct TranscriptionSettings: Codable, Equatable, Sendable {
    public var language: String
    public var vocabulary: [String]
}
public struct TranscriptTiming: Codable, Equatable, Sendable {
    public var unit: String
    public var origin: String
    public var flags: [String]
}
public struct Transcript: Codable, Equatable, Sendable {
    public var schemaVersion: String
    public var transcriptId: String
    public var jobId: String
    public var assetId: String
    public var projectId: String
    public var sourceSha256: String
    public var provider: String
    public var model: String
    public var settings: TranscriptionSettings
    public var text: String
    public var transcriptSha256: String
    public var words: [TranscriptWord]
    public var timing: TranscriptTiming
    public var providerRequestId: String?
    public var provenance: [String: JSONValue]
    public var rawResponseKey: String?
    public var createdAt: String
    public func validate(source: LocalSource) throws {
        try Contract.require(schemaVersion == "cutgood.engine.transcript.v1" && timing.unit == "microseconds" && timing.origin == (source.video == nil ? "source-audio-start" : "source-video-start"), "Unsupported transcript version or timing origin.")
        try Contract.require(Contract.identifier(transcriptId) && Contract.identifier(assetId) && Contract.identifier(projectId), "Invalid transcript identity.")
        try Contract.require(sourceSha256 == source.sha256 && SHA256.hash(data: Data(text.utf8)).hex == transcriptSha256, "Transcript content/source identity mismatch.")
        try Contract.require(provenance["durationUs"] == .number(Double(source.durationUs)), "Transcript duration does not match this media.")
        try Contract.require(words.count <= 200_000 && Set(words.map(\.id)).count == words.count, "Invalid transcript word identities.")
        for word in words {
            try Contract.require(!word.id.isEmpty && word.id.utf8.count <= 160 && word.sourceIndex >= 0, "Invalid transcript word.")
            // The actual normalizer preserves a single known bound when the other is missing.
            // Retain that evidence, but interval stays nil and the word cannot be cut.
            if let start = word.startUs, let end = word.endUs {
                try Contract.require(start >= 0 && end >= start && end <= source.durationUs, "Word timing is outside the source.")
            }
        }
    }
}

public struct LocalSource: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var filename: String
    public var relativePath: String
    public var sha256: String
    public var byteSize: Int64
    public var durationUs: Int64
    public var sampleRateHz: Int64
    public var channels: UInt32
    public var frameCount: Int64
    public var video: VideoMetadata? = nil
    public var fullRange: SourceRange { SourceRange(assetId: id, sourceSha256: sha256, sourceDurationUs: durationUs, startUs: 0, endUs: durationUs) }
}
public struct LocalProject: Codable, Equatable, Sendable {
    public var schemaVersion = "cutgood.local-project.v1"
    public var id: String
    public var name: String
    public var source: LocalSource
    public var transcript: Transcript?
    public var demoWords: [TranscriptWord]?
    public var isDemo: Bool
    public var edit: EditDocument
    public var revision: Int
    /// Optional server identities. Local media remains authoritative and is
    /// verified before use; these values connect transcript/edit metadata only.
    public var remote: RemoteProjectBinding?
    public var transcriptionAttempt: TranscriptionAttempt?
    public var sync: EditSyncState?
    public var videoCloud: VideoCloudState?
    /// Explicit take metadata. Absent in legacy packages; `resolvedTake` derives it.
    public var take: TakeMetadata?
    /// Chosen output canvas for the Timeline Editor. Local framing only: it never
    /// changes retained ranges, the exported source frame or the cloud edit.
    public var visualComposition: VisualComposition? = nil
    /// Stored metadata, or the legacy derivation for packages written before takes existed.
    public var resolvedTake: TakeMetadata {
        if let take { return take }
        let origin: TakeOrigin = isDemo ? .demo : remote?.editId != nil ? .cloud : source.filename.hasPrefix("Recording-") ? .recorded : .imported
        return TakeMetadata(kind: source.video == nil ? .audio : .video, origin: origin)
    }
    /// The cloud project this take belongs to, from filing, transcription or a reopened edit.
    public var filedProjectId: String? { remote?.projectId ?? transcriptionAttempt?.projectId ?? videoCloud?.projectId }
    /// File an unfiled take into a cloud project. Filing is a local binding only; it
    /// uploads nothing. A take already bound to another project is never re-filed, because
    /// its transcript, attempts and saved edits belong to that project.
    public mutating func fileInto(project projectId: String) throws {
        try Contract.require(Contract.identifier(projectId), "Choose a cloud project to file this take into.")
        try Contract.require(!isDemo, "Demo takes stay on this Mac and cannot be filed.")
        if let bound = filedProjectId {
            try Contract.require(bound == projectId, "This take is already filed in another project. Re-filing would detach its transcript and saved edits; save a project copy instead.")
            return
        }
        remote = RemoteProjectBinding(projectId: projectId)
        revision += 1
    }
    public mutating func rename(to newName: String) throws {
        let clean = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        try Contract.require(!clean.isEmpty && clean.count <= TakeMetadata.nameLimit && !clean.contains(where: \.isNewline), "Enter a take name of up to \(TakeMetadata.nameLimit) characters.")
        guard clean != name else { return }
        name = clean; revision += 1
    }
    public init(name: String, source: LocalSource, isDemo: Bool = false, demoWords: [TranscriptWord]? = nil) {
        id = UUID().uuidString; self.name = name; self.source = source; self.isDemo = isDemo; self.demoWords = demoWords
        edit = EditDocument(ranges: [source.fullRange]); revision = 1
    }
    public func validate() throws {
        try Contract.require(schemaVersion == "cutgood.local-project.v1" && Contract.identifier(id), "Unsupported local project.")
        try source.fullRange.validate()
        try Contract.require(source.relativePath == "Media/\(source.id).\(URL(fileURLWithPath: source.relativePath).pathExtension)" && !source.relativePath.contains(".."), "Unsafe local media path.")
        if let video = source.video {
            try video.validate()
            try Contract.require(source.byteSize > 0 && source.durationUs > 0 && source.durationUs <= AudioService.maximumDurationUs && source.frameCount == 0, "Invalid local video metadata.")
            try Contract.require(video.audioStartUs == nil ? (source.sampleRateHz == 0 && source.channels == 0) : (source.sampleRateHz > 0 && source.sampleRateHz <= 192_000 && (1...2).contains(source.channels)), "Invalid video audio measurements.")
            try Contract.require(transcriptionAttempt == nil && (videoCloud != nil || (remote?.isFilingOnly != false && sync == nil)), "Video cloud work requires a separate immutable WAV identity.")
            if let videoCloud { try videoCloud.validate(video: source); try Contract.require(transcript == nil, "Keep the immutable audio transcript separate from local video transcripts.") }
        } else {
        try Contract.require(videoCloud == nil, "Audio project cannot carry video lineage.")
        try Contract.require(source.byteSize > 0 && source.frameCount > 0 && source.sampleRateHz > 0 && source.sampleRateHz <= 768_000 && source.channels > 0 && source.channels <= 64, "Invalid local audio metadata.")
        }
        try Contract.require(isDemo || demoWords == nil, "Synthetic words are permitted only in an explicit demo project.")
        if let transcript { try transcript.validate(source: source); try Contract.require(transcript.assetId == source.id, "Transcript asset mismatch.") }
        if let transcriptionAttempt { try transcriptionAttempt.validate(source: source) }
        if let visualComposition { try visualComposition.validate() }
        if let take { try take.validate(source: source, isDemo: isDemo) }
        if let remote, remote.isFilingOnly {
            // Filed but not yet transcribed or saved: only the project identity is bound.
            try Contract.require(Contract.identifier(remote.projectId) && !isDemo && sync == nil, "Invalid take filing.")
            try Contract.require((transcriptionAttempt?.projectId ?? remote.projectId) == remote.projectId && (videoCloud?.projectId ?? remote.projectId) == remote.projectId, "Take filing conflicts with its saved transcription project.")
        } else if let remote {
            try Contract.require(Contract.identifier(remote.projectId) && remote.assetId == (videoCloud?.assetId ?? source.id) && (remote.transcriptId == nil || remote.transcriptId == (videoCloud?.transcript ?? transcript)?.transcriptId), "Remote binding identity mismatch.")
            try Contract.require((remote.editId == nil && remote.editRevision == nil) || (remote.editId.map(Contract.identifier) == true && remote.editRevision.map { $0 > 0 && $0 <= Contract.maxSafeInteger } == true), "Incomplete remote revision binding.")
        }
        if let pending = sync?.pending {
            try pending.validate()
            try Contract.require(remote?.projectId == pending.projectId && remote?.editId == pending.editId && (remote?.editRevision ?? 0) == pending.expectedRevision, "Pending save binding mismatch.")
        }
        if let saved = sync?.savedDocument { try saved.validate() }
        for conflict in sync?.conflicts ?? [] { try conflict.validate() }
        try edit.validate()
        for range in edit.ranges {
            try Contract.require(range.assetId == source.id && range.sourceSha256 == source.sha256 && range.sourceDurationUs == source.durationUs, "Edit source identity mismatch.")
            try Contract.require(range.correctionRevision == nil, "Correction overlays are deferred in this client.")
            if let pin = range.transcriptId { try Contract.require(pin == (videoCloud?.transcript ?? transcript)?.transcriptId && range.transcriptSha256 == (videoCloud?.transcript ?? transcript)?.transcriptSha256, "Edit transcript pin mismatch.") }
        }
    }
}
public struct RemoteProjectBinding: Codable, Equatable, Sendable {
    public var projectId: String
    public var assetId: String?
    public var transcriptId: String?
    public var editId: String?
    public var editRevision: Int64?
    public init(projectId: String, assetId: String? = nil, transcriptId: String? = nil,
                editId: String? = nil, editRevision: Int64? = nil) {
        self.projectId = projectId; self.assetId = assetId; self.transcriptId = transcriptId
        self.editId = editId; self.editRevision = editRevision
    }
    /// True for a take filed into a project that has no server asset, transcript or edit yet.
    public var isFilingOnly: Bool { assetId == nil && transcriptId == nil && editId == nil && editRevision == nil }
}

public enum TakeKind: String, Codable, CaseIterable, Sendable {
    case audio, video
}
public enum TakeOrigin: String, Codable, CaseIterable, Sendable {
    case imported, recorded, cloud, demo
}
/// Local-only take metadata stored in `project.json`. Kind and origin are explicit;
/// tags and notes are optional on decode so a v1 writer may omit them.
public struct TakeMetadata: Codable, Equatable, Sendable {
    public static let nameLimit = 160
    public static let tagLimit = 16
    public static let tagLengthLimit = 40
    public static let notesLimit = 4_000
    public var kind: TakeKind
    public var origin: TakeOrigin
    public var tags: [String]
    public var notes: String
    public init(kind: TakeKind, origin: TakeOrigin, tags: [String] = [], notes: String = "") {
        self.kind = kind; self.origin = origin; self.tags = tags; self.notes = notes
    }
    enum CodingKeys: String, CodingKey { case kind, origin, tags, notes }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        kind = try c.decode(TakeKind.self, forKey: .kind); origin = try c.decode(TakeOrigin.self, forKey: .origin)
        tags = try c.decodeIfPresent([String].self, forKey: .tags) ?? []
        notes = try c.decodeIfPresent(String.self, forKey: .notes) ?? ""
    }
    /// Trimmed, non-empty, single-line, case-insensitively unique tags in their given order.
    public static func cleanTags(_ tags: [String]) throws -> [String] {
        var seen = Set<String>(), result: [String] = []
        for tag in tags {
            let clean = tag.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !clean.isEmpty else { continue }
            try Contract.require(clean.count <= tagLengthLimit && !clean.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }), "Tags must be single-line and up to \(tagLengthLimit) characters.")
            if seen.insert(clean.lowercased()).inserted { result.append(clean) }
        }
        try Contract.require(result.count <= tagLimit, "A take can have up to \(tagLimit) tags.")
        return result
    }
    public static func cleanNotes(_ notes: String) throws -> String {
        let clean = notes.trimmingCharacters(in: .whitespacesAndNewlines)
        try Contract.require(clean.count <= notesLimit && !clean.contains("\u{0}"), "Take notes must be up to \(notesLimit) characters.")
        return clean
    }
    public func validate(source: LocalSource, isDemo: Bool) throws {
        try Contract.require(kind == (source.video == nil ? .audio : .video), "Take kind does not match its original media.")
        try Contract.require((origin == .demo) == isDemo, "Only the explicit demo fixture is a demo take.")
        let cleanTags = try Self.cleanTags(tags), cleanNotes = try Self.cleanNotes(notes)
        try Contract.require(cleanTags == tags && cleanNotes == notes, "Invalid take tags or notes.")
    }
}
extension SHA256.Digest { var hex: String { map { String(format: "%02x", $0) }.joined() } }
