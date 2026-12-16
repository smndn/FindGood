import Foundation
import AVFoundation
import CryptoKit

// A voiceover segment's recordings as one master take (VIDEO_PROJECT_PHASE2.md §1, §2). Each
// recording is its own `.cutgood` package with its own transcript; the master joins them into one
// 48 kHz mono PCM16 WAV, with one transcript made from theirs, so the take editor, the script cut,
// tight pacing and WAV export all work on it unchanged.
//
// The join is a list of pieces of recordings, in playing order: whole recordings, split where a
// pickup was put in (VoiceoverPickup.swift). Recordings share one format (`RecordingFormat`), so
// joining is a copy of their frames, and every microsecond time here is an exact sample at 48 kHz.

/// One stretch of one recording, placed in the master.
public struct VoiceoverPiece: Codable, Equatable, Hashable, Sendable {
    /// `VideoRecording.id`.
    public var recordingId: String
    /// The recording's WAV when it was joined; a piece of a changed file is not the same piece.
    public var recordingSha256: String
    /// Within the recording.
    public var startUs: Int64
    public var endUs: Int64
    /// Where it begins in the master.
    public var offsetUs: Int64
    /// The pickup that put it here (`VoiceoverPickup.id`); nil for a recording in its own place.
    public var pickupId: String?
    public init(recordingId: String, recordingSha256: String, startUs: Int64, endUs: Int64, offsetUs: Int64, pickupId: String? = nil) {
        self.recordingId = recordingId; self.recordingSha256 = recordingSha256
        self.startUs = startUs; self.endUs = endUs; self.offsetUs = offsetUs; self.pickupId = pickupId
    }
    /// Frames of the recording this piece copies.
    public var frameCount: Int64 { VoiceoverPlan.frame(endUs) - VoiceoverPlan.frame(startUs) }
    func sameRecording(as other: VoiceoverPiece) -> Bool { recordingId == other.recordingId && recordingSha256 == other.recordingSha256 }
    /// The same stretch of the same recording.
    func sameStretch(as other: VoiceoverPiece) -> Bool { sameRecording(as: other) && startUs == other.startUs && endUs == other.endUs }
    public func validate() throws {
        try Contract.require(Contract.identifier(recordingId) && Contract.hash(recordingSha256) && (pickupId.map(Contract.identifier) ?? true),
                             "Invalid voiceover piece.")
        try Contract.require(startUs >= 0 && endUs > startUs && offsetUs >= 0 && endUs <= Contract.maxSafeInteger, "Invalid voiceover piece bounds.")
    }
}

/// The pieces of the master, in playing order, back to back.
public struct VoiceoverPlan: Codable, Equatable, Sendable {
    public static let sampleRate = Int64(RecordingFormat.sampleRate)
    public var pieces: [VoiceoverPiece]
    public init(pieces: [VoiceoverPiece]) { self.pieces = pieces }

    static func frame(_ us: Int64) -> Int64 { AudioService.frame(us: us, sampleRate: sampleRate) }
    static func microseconds(_ frames: Int64) -> Int64 { AudioService.microseconds(frames: frames, sampleRate: sampleRate) }

    public var frameCount: Int64 { pieces.reduce(0) { $0 + $1.frameCount } }
    /// The master's length, as `AudioService.inspect` measures the joined WAV.
    public var durationUs: Int64 { Self.microseconds(frameCount) }
    /// Where piece `index` ends in the master: where the next begins.
    public func masterEndUs(ofPiece index: Int) -> Int64 {
        index + 1 < pieces.count ? pieces[index + 1].offsetUs : durationUs
    }
    /// Where master frames `frames` come from: for each piece they touch, in order, the piece and
    /// the recording's frames. Never outside a piece.
    func recordingFrames(ofMasterFrames frames: Range<Int64>) -> [(piece: Int, frames: Range<Int64>)] {
        var result: [(piece: Int, frames: Range<Int64>)] = [], pieceStart: Int64 = 0
        for (index, piece) in pieces.enumerated() {
            let pieceEnd = pieceStart + piece.frameCount
            let low = max(frames.lowerBound, pieceStart), high = min(frames.upperBound, pieceEnd)
            if low < high {
                let shift = Self.frame(piece.startUs) - pieceStart
                result.append((index, (low + shift)..<(high + shift)))
            }
            pieceStart = pieceEnd
        }
        return result
    }
    public func validate() throws {
        try Contract.require(!pieces.isEmpty, "Add a recording first.")
        try Contract.require(pieces.count <= ScriptedSegmentContent.recordingLimit * 10, "Too many voiceover pieces.")
        var frames: Int64 = 0
        for piece in pieces {
            try piece.validate()
            try Contract.require(Self.frame(piece.offsetUs) == frames && piece.offsetUs == Self.microseconds(frames), "The voiceover pieces do not join end to end.")
            try Contract.require(piece.frameCount > 0, "A voiceover piece is shorter than one sample.")
            frames += piece.frameCount
        }
    }
}

/// One kept stretch of one recording, for an export that references the recordings themselves.
public struct VoiceoverExportPiece: Codable, Equatable, Hashable, Sendable {
    /// `VideoRecording.id`.
    public var recordingId: String
    /// Within the recording, on its samples (`AudioService.frame(us:sampleRate:)` at 48 kHz).
    public var startUs: Int64
    public var endUs: Int64
    public init(recordingId: String, startUs: Int64, endUs: Int64) { self.recordingId = recordingId; self.startUs = startUs; self.endUs = endUs }
}

/// A recording ready to join: its id on the video, its WAV, and its transcript when it has one.
public struct VoiceoverTake: Sendable {
    public var recordingId: String
    public var name: String
    public var source: LocalSource
    public var mediaURL: URL
    public var transcript: Transcript?
    public init(recordingId: String, name: String, source: LocalSource, mediaURL: URL, transcript: Transcript?) {
        self.recordingId = recordingId; self.name = name; self.source = source; self.mediaURL = mediaURL; self.transcript = transcript
    }
    /// Read a recording's package inside the video package. Media is not hashed here. The
    /// transcript is the cloud one with the local aligner's result applied, when there is one for
    /// it (`VoiceoverAligner`): re-timed words and what the transcription missed.
    public init(recording: VideoRecording, videoPackage: URL) throws {
        try recording.validate()
        let directory = videoPackage.appendingPathComponent(recording.relativePath, isDirectory: true)
        let project = try TakeLibrary.readManifest(at: directory)
        let transcript = project.transcript.map { VoiceoverAligner.applied(VoiceoverAligner.read(inPackage: directory), to: $0) ?? $0 }
        self.init(recordingId: recording.id, name: project.name, source: project.source,
                  mediaURL: directory.appendingPathComponent(project.source.relativePath), transcript: transcript)
    }
}

/// The master package and the plan it was joined from.
public struct VoiceoverMaster: Equatable, Sendable {
    public var project: LocalProject
    public var plan: VoiceoverPlan
    /// The holds opened in its voice (`VoiceoverState.holds`), as `VoiceoverStore.openMaster` read them.
    public var holds: [VoiceoverHold]
    public init(project: LocalProject, plan: VoiceoverPlan, holds: [VoiceoverHold] = []) { self.project = project; self.plan = plan; self.holds = holds }
}

// MARK: - Holds

/// Room opened in the voice at a word boundary, so a picture (a meme) can play with no speech
/// (docs/OWN_MEDIA.md, "Holds"). Kept in `voiceover.json` beside the cut, never in the master's edit
/// (`cutgood.edit.v1` takes no extra fields): the edit, its words and their ids stay as they are, so a
/// hold can be opened after the voiceover is locked without touching its beats. Silence in the voice;
/// everything after it plays later by its length (`VoiceoverHoldMap`).
public struct VoiceoverHold: Codable, Equatable, Hashable, Sendable, Identifiable {
    public static let limit = 200
    /// Lengths snap to this, and are at least this.
    public static let stepUs: Int64 = 100_000
    public static let longestUs: Int64 = 60_000_000

    /// What an on-camera hold shows (A-roll): black, or the last frame before it held. Nil for a voiceover's.
    public enum Picture: String, Codable, Sendable { case black, freeze }

    public var id: String
    /// The master transcript's word it comes after (`TranscriptWord.id`); nil before the first word.
    public var afterWordId: String?
    public var durationUs: Int64
    public var picture: Picture?
    /// An on-camera segment's hold (`CutSegment.holds`): the kept range of its clips it comes after,
    /// by its combined id (`CutAssembly.combinedRangeID`); nil (and absent) for a voiceover's.
    public var afterRangeId: String?

    public init(id: String = "hold-" + UUID().uuidString.prefix(8).lowercased(), afterWordId: String?, durationUs: Int64, picture: Picture? = nil,
                afterRangeId: String? = nil) {
        self.id = id; self.afterWordId = afterWordId; self.durationUs = Self.snapped(durationUs); self.picture = picture; self.afterRangeId = afterRangeId
    }

    /// `us` on the 0.1 s grid, from 0.1 s to a minute.
    public static func snapped(_ us: Int64) -> Int64 {
        let steps = (Double(us) / Double(stepUs)).rounded()
        return min(longestUs, max(stepUs, Int64(steps) * stepUs))
    }

    enum CodingKeys: String, CodingKey { case id, afterWordId, durationUs, picture, afterRangeId }
    /// A picture a newer CutGood added reads as black.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        afterWordId = try c.decodeIfPresent(String.self, forKey: .afterWordId)
        durationUs = try c.decode(Int64.self, forKey: .durationUs)
        picture = try c.decodeIfPresent(String.self, forKey: .picture).map { Picture(rawValue: $0) ?? .black }
        afterRangeId = try c.decodeIfPresent(String.self, forKey: .afterRangeId)
    }

    public func validate() throws {
        try Contract.require(Contract.identifier(id) && (afterWordId?.utf8.count ?? 0) <= 160 && afterWordId?.isEmpty != true
                             && (afterRangeId?.utf8.count ?? 0) <= 300 && afterRangeId?.isEmpty != true
                             && durationUs >= Self.stepUs && durationUs <= Self.longestUs, "Invalid hold in the voice.")
    }
}

/// The one time map of a voiceover's holds: where each opens on its cut, and how a time on the cut moves
/// once they are in. Playback (the render, `VoiceoverStore.holdCut`), the overlay's word clock
/// (`OverlayWordClock`, and through it the overlay timeline, beats, captions and graphics) and the Final
/// Cut send (`HandoffVoiceover.holds`) all go through it, so they agree.
///
/// A hold after word X opens halfway through the pause between X and the next word the cut plays (on
/// X's end when there is no pause), so the breath around it is kept on both sides; after the cut's last
/// word, at the cut's end; with no word (`afterWordId` nil), at its start. A hold on a word the cut no
/// longer plays is left out (kept in the file, and back if the word is). Holds at one place play in
/// their list order.
public struct VoiceoverHoldMap: Equatable, Sendable {
    public struct Placed: Equatable, Sendable {
        public var id: String
        public var afterWordId: String?
        /// Where it opens on the cut, before any hold.
        public var atUs: Int64
        /// Where it starts once the holds before it are in.
        public var heldStartUs: Int64
        public var durationUs: Int64
        public var heldEndUs: Int64 { heldStartUs + durationUs }
    }

    /// In playing order.
    public let placed: [Placed]
    public let cutDurationUs: Int64

    /// `holds` on the cut `edit` makes of `transcript`.
    public init(holds: [VoiceoverHold], transcript: [TranscriptWord], edit: EditDocument) {
        var ids: [Int64: String] = [:]
        for word in transcript where !word.isSpacing {
            guard let start = word.startUs, let end = word.endUs, end > start, ids[start] == nil else { continue }
            ids[start] = word.id
        }
        self.init(holds: holds, edited: EditedTranscript.words(transcript.filter { !$0.isSpacing }, edit: edit), wordAt: ids,
                  cutDurationUs: EditedTranscript.durationUs(edit))
    }

    /// `edited`: the cut's words in playing order, before any hold; `wordAt`: master word ids by master start.
    init(holds: [VoiceoverHold], edited: [EditedWord], wordAt: [Int64: String], cutDurationUs: Int64) {
        self.cutDurationUs = cutDurationUs
        guard !holds.isEmpty else { placed = []; return }
        var index: [String: Int] = [:]
        for (i, word) in edited.enumerated() { if let id = wordAt[word.sourceStartUs], index[id] == nil { index[id] = i } }
        var found: [(order: Int, hold: VoiceoverHold, atUs: Int64)] = []
        for (order, hold) in holds.enumerated() where hold.durationUs > 0 {
            guard let after = hold.afterWordId else { found.append((order, hold, 0)); continue }
            guard let i = index[after] else { continue }
            let end = edited[i].endUs
            let at = i + 1 < edited.count ? max(end, end + (edited[i + 1].startUs - end) / 2) : cutDurationUs
            found.append((order, hold, min(max(0, at), cutDurationUs)))
        }
        found.sort { ($0.atUs, $0.order) < ($1.atUs, $1.order) }
        var shift: Int64 = 0
        placed = found.map { entry in
            defer { shift += entry.hold.durationUs }
            return Placed(id: entry.hold.id, afterWordId: entry.hold.afterWordId, atUs: entry.atUs, heldStartUs: entry.atUs + shift, durationUs: entry.hold.durationUs)
        }
    }

    public var isEmpty: Bool { placed.isEmpty }
    /// How long the holds are together.
    public var totalUs: Int64 { placed.reduce(0) { $0 + $1.durationUs } }
    /// The cut's length with its holds in.
    public var durationUs: Int64 { cutDurationUs + totalUs }

    /// A time on the cut once the holds are in: later by every hold opening at or before it. An `end`
    /// (a word's end) at a hold's place stays before it.
    public func held(_ us: Int64, isEnd: Bool = false) -> Int64 {
        var shift: Int64 = 0
        for hold in placed {
            guard isEnd ? hold.atUs < us : hold.atUs <= us else { break }
            shift += hold.durationUs
        }
        return us + shift
    }
}

public enum VoiceoverStitch {
    public static let provider = "cutgood-stitch"
    public static let masterName = "Voiceover"
    /// The canvas a master keeps so the take editor never asks for one: it has no picture.
    public static let composition = VisualComposition(canvasAspect: .landscape, sourceContentMode: .fit, background: .black)

    // MARK: Plan

    /// Whole recordings, back to back, in the order given.
    public static func plan(_ takes: [VoiceoverTake]) throws -> VoiceoverPlan {
        try Contract.require(!takes.isEmpty, "Add a recording first.")
        try Contract.require(Set(takes.map(\.recordingId)).count == takes.count, "A recording is in this voiceover twice.")
        var pieces: [VoiceoverPiece] = [], frames: Int64 = 0
        for take in takes {
            try requireFormat(take.source, name: take.name)
            let piece = VoiceoverPiece(recordingId: take.recordingId, recordingSha256: take.source.sha256, startUs: 0,
                                       endUs: take.source.durationUs, offsetUs: VoiceoverPlan.microseconds(frames))
            try Contract.require(piece.frameCount == take.source.frameCount, "“\(take.name)” is not a whole number of samples long.")
            pieces.append(piece); frames += piece.frameCount
        }
        let plan = VoiceoverPlan(pieces: pieces)
        try plan.validate()
        try Contract.require(plan.frameCount <= RecordingFormat.maximumFrames, "Together these recordings are too long for one voiceover.")
        return plan
    }

    // MARK: Render

    /// Join the pieces' frames into one 48 kHz mono PCM16 WAV at `url` (which must not exist).
    /// A copy, sample for sample: a recording in any other format is refused. Returns its frames.
    @discardableResult
    public static func render(_ plan: VoiceoverPlan, takes: [VoiceoverTake], to url: URL) throws -> Int64 {
        try plan.validate()
        try Contract.require(!FileManager.default.fileExists(atPath: url.path), "The joined voiceover already exists.")
        let byId = Dictionary(takes.map { ($0.recordingId, $0) }, uniquingKeysWith: { first, _ in first })
        var inputs: [String: AVAudioFile] = [:]
        for piece in plan.pieces where inputs[piece.recordingId] == nil {
            guard let take = byId[piece.recordingId] else { throw CoreError.invalid("A recording in this voiceover is missing.") }
            try Contract.require(take.source.sha256 == piece.recordingSha256, "“\(take.name)” changed since it was added. Join the recordings again.")
            try requireFormat(take.source, name: take.name)
            try AudioService.verify(take.source, at: take.mediaURL)
            let file = try AVAudioFile(forReading: take.mediaURL, commonFormat: .pcmFormatInt16, interleaved: true)
            let settings = file.fileFormat.settings
            try Contract.require(file.fileFormat.sampleRate == RecordingFormat.sampleRate && file.fileFormat.channelCount == RecordingFormat.channels
                                 && (settings[AVLinearPCMBitDepthKey] as? Int) == RecordingFormat.bitDepth && (settings[AVLinearPCMIsFloatKey] as? Bool) != true,
                                 formatMessage(take.name))
            inputs[piece.recordingId] = file
        }
        var succeeded = false
        defer { if !succeeded { try? FileManager.default.removeItem(at: url) } }
        var total: Int64 = 0
        do {
            let output = try AVAudioFile(forWriting: url, settings: RecordingFormat.fileSettings, commonFormat: .pcmFormatInt16, interleaved: true)
            for piece in plan.pieces {
                try Task.checkCancellation()
                let input = inputs[piece.recordingId]!
                let start = VoiceoverPlan.frame(piece.startUs), end = VoiceoverPlan.frame(piece.endUs)
                try Contract.require(start >= 0 && end <= input.length && end > start, "A voiceover piece runs past the end of its recording.")
                guard let buffer = AVAudioPCMBuffer(pcmFormat: input.processingFormat, frameCapacity: 16_384) else { throw CoreError.invalid("Cannot allocate audio buffer.") }
                input.framePosition = start
                var remaining = end - start
                while remaining > 0 {
                    try input.read(into: buffer, frameCount: AVAudioFrameCount(min(remaining, 16_384)))
                    try Contract.require(buffer.frameLength > 0, "Unexpected end of a recording.")
                    try output.write(from: buffer); remaining -= Int64(buffer.frameLength)
                }
                total += end - start
            }
        }
        let written = try AVAudioFile(forReading: url).length
        try Contract.require(total == plan.frameCount && written == total, "The joined voiceover is not the expected length.")
        succeeded = true
        return total
    }

    // MARK: Transcript

    /// The master's transcript, from each recording's own: word ids become `r<k>-<id>` (k is the
    /// piece's place, from 1), times move by the piece's offset, and the provenance says what was
    /// joined. Passes `Transcript.validate(source: master)`.
    public static func transcript(_ plan: VoiceoverPlan, transcripts: [String: Transcript], master: LocalSource, date: Date = Date()) throws -> Transcript {
        try plan.validate()
        try Contract.require(master.durationUs == plan.durationUs && master.video == nil, "The joined voiceover does not match its recordings.")
        var words: [TranscriptWord] = [], texts: [String] = [], pieceRecords: [JSONValue] = []
        var languages: [String] = [], vocabulary: [String] = [], models: [String] = [], flags: [String] = []
        for (index, piece) in plan.pieces.enumerated() {
            let k = index + 1
            guard let recording = transcripts[piece.recordingId] else { throw CoreError.invalid("Recording \(k) is not transcribed yet.") }
            try Contract.require(recording.sourceSha256 == piece.recordingSha256, "Recording \(k) changed since it was transcribed.")
            let whole = piece.startUs == 0 && recording.provenance["durationUs"] == .number(Double(piece.endUs))
            let span = plan.masterEndUs(ofPiece: index) - piece.offsetUs
            let shift = piece.offsetUs - piece.startUs
            var pieceWords: [TranscriptWord] = []
            for word in recording.words {
                let anchor = word.startUs ?? word.endUs
                if let anchor {
                    guard anchor >= piece.startUs && (anchor < piece.endUs || (anchor == piece.endUs && whole)) else { continue }
                } else if piece.startUs != 0 { continue } // an untimed word goes with the recording's first piece
                var next = word
                let id = "r\(k)-\(word.id)"
                try Contract.require(id.utf8.count <= 160, "A word in recording \(k) has an id too long to join.")
                next.id = id
                next.sourceIndex = words.count + pieceWords.count
                func place(_ us: Int64?) -> Int64? { us.map { min(max($0, piece.startUs), piece.endUs) - piece.startUs }.map { min($0, span) + piece.offsetUs } }
                next.startUs = place(word.startUs); next.endUs = place(word.endUs)
                let seconds = Double(shift) / 1_000_000
                next.sourceStartSeconds = word.sourceStartSeconds.map { $0 + seconds }
                next.sourceEndSeconds = word.sourceEndSeconds.map { $0 + seconds }
                pieceWords.append(next)
            }
            words += pieceWords
            let text = whole ? recording.text : pieceWords.filter { !$0.isSpacing }.map(\.text).joined(separator: " ")
            texts.append(text.trimmingCharacters(in: .whitespacesAndNewlines))
            if !languages.contains(recording.settings.language) { languages.append(recording.settings.language) }
            for term in recording.settings.vocabulary where !vocabulary.contains(term) { vocabulary.append(term) }
            if !models.contains(recording.model) { models.append(recording.model) }
            for flag in recording.timing.flags where !flags.contains(flag) { flags.append(flag) }
            pieceRecords.append(.object([
                "recordingId": .string(piece.recordingId), "recordingSha256": .string(piece.recordingSha256),
                "transcriptId": .string(recording.transcriptId), "transcriptSha256": .string(recording.transcriptSha256),
                "provider": .string(recording.provider), "model": .string(recording.model),
                "startUs": .number(Double(piece.startUs)), "endUs": .number(Double(piece.endUs)), "offsetUs": .number(Double(piece.offsetUs)),
                "alignment": recording.provenance["alignment"] ?? .null,
            ]))
        }
        let first = transcripts[plan.pieces[0].recordingId]!
        let text = texts.joined(separator: "\n\n")
        let textSha = SHA256.hash(data: Data(text.utf8)).hex
        let identity = SHA256.hash(data: Data("\(master.sha256)\n\(textSha)".utf8)).hex
        let transcript = Transcript(
            schemaVersion: "cutgood.engine.transcript.v1", transcriptId: "stitch-\(identity.prefix(32))", jobId: provider,
            assetId: master.id, projectId: first.projectId, sourceSha256: master.sha256, provider: provider,
            model: models.count == 1 ? models[0] : models.joined(separator: "+"),
            settings: TranscriptionSettings(language: languages.first ?? first.settings.language, vocabulary: vocabulary),
            text: text, transcriptSha256: textSha, words: words,
            timing: TranscriptTiming(unit: "microseconds", origin: "source-audio-start", flags: flags + (flags.contains("stitched") ? [] : ["stitched"])),
            providerRequestId: nil,
            provenance: ["durationUs": .number(Double(master.durationUs)), "stitched": .bool(true), "method": .string(provider),
                         "pieces": .array(pieceRecords)],
            rawResponseKey: nil, createdAt: iso8601(date))
        try transcript.validate(source: master)
        return transcript
    }

    // MARK: Remap an edit

    /// Carry an edit on the old master over to a new one. Kept audio is found again by recording
    /// and sample: a recording still joined keeps its cuts, one no longer joined loses its ranges,
    /// a newly joined one comes in whole, and a reordered one moves with its offset. Ranges play in
    /// the new order of the recordings, keeping their order within one; ranges that now touch are
    /// joined. Boundaries land on samples, so the new master plays the same samples as the old.
    /// More than 500 ranges is refused.
    ///
    /// A recording can be in the master more than once (a correct reading placed where its line
    /// is, `VoiceoverPickup.Source.reading`): kept audio of an old piece goes to the new piece that
    /// is the same stretch of it, else to the new pieces it was split into (a pickup put in), never
    /// to a piece that is another old piece still there. `whole` are new pieces (by index) that
    /// come in whole, as a newly joined recording does.
    public static func remap(_ edit: EditDocument, from old: VoiceoverPlan, to new: VoiceoverPlan, newSource: LocalSource,
                             transcript: Transcript? = nil, whole: Set<Int> = []) throws -> EditDocument {
        try edit.validate(); try old.validate(); try new.validate()
        try Contract.require(newSource.durationUs == new.durationUs && newSource.video == nil, "The joined voiceover does not match its recordings.")
        if let transcript { try Contract.require(transcript.sourceSha256 == newSource.sha256, "The transcript is for another voiceover.") }
        struct Part { var id: String?; var piece: Int; var start: Int64; var end: Int64 }
        var parts: [Part] = []
        for range in edit.ranges {
            try Contract.require(range.sourceDurationUs == old.durationUs, "This cut is for another version of the voiceover.")
            var first = true
            for kept in old.recordingFrames(ofMasterFrames: VoiceoverPlan.frame(range.startUs)..<VoiceoverPlan.frame(range.endUs)) {
                let oldPiece = old.pieces[kept.piece]
                let candidates = new.pieces.indices.filter { new.pieces[$0].sameRecording(as: oldPiece) }
                let targets = candidates.first { new.pieces[$0].sameStretch(as: oldPiece) }.map { [$0] }
                    ?? candidates.filter { q in !old.pieces.contains { $0.sameStretch(as: new.pieces[q]) } }
                for q in targets where !whole.contains(q) {
                    let newPiece = new.pieces[q]
                    let pieceStart = VoiceoverPlan.frame(newPiece.startUs), pieceEnd = VoiceoverPlan.frame(newPiece.endUs)
                    let a = max(kept.frames.lowerBound, pieceStart), b = min(kept.frames.upperBound, pieceEnd)
                    guard a < b else { continue }
                    let shift = VoiceoverPlan.frame(newPiece.offsetUs) - pieceStart
                    parts.append(Part(id: first ? range.id : nil, piece: q, start: a + shift, end: b + shift)); first = false
                }
            }
        }
        for (q, newPiece) in new.pieces.enumerated() where whole.contains(q) || !old.pieces.contains(where: { $0.sameRecording(as: newPiece) }) {
            let start = VoiceoverPlan.frame(newPiece.offsetUs)
            parts.append(Part(id: nil, piece: q, start: start, end: start + newPiece.frameCount))
        }
        // Stable: within one piece, the edit's own order.
        parts = parts.enumerated().sorted { ($0.element.piece, $0.offset) < ($1.element.piece, $1.offset) }.map(\.element)
        var ranges: [SourceRange] = [], lastEnd: Int64?, usedIds = Set<String>()
        for part in parts {
            if lastEnd == part.start, var last = ranges.last {
                last.endUs = VoiceoverPlan.microseconds(part.end); ranges[ranges.count - 1] = last; lastEnd = part.end; continue
            }
            let id = part.id.flatMap { usedIds.insert($0).inserted ? $0 : nil } ?? UUID().uuidString
            usedIds.insert(id)
            ranges.append(SourceRange(id: id, assetId: newSource.id, sourceSha256: newSource.sha256, sourceDurationUs: newSource.durationUs,
                                      startUs: VoiceoverPlan.microseconds(part.start), endUs: VoiceoverPlan.microseconds(part.end),
                                      transcriptId: transcript?.transcriptId, transcriptSha256: transcript?.transcriptSha256))
            lastEnd = part.end
        }
        try Contract.require(ranges.count <= EditDocument.contractRangeLimit,
                             "This cut would be in \(ranges.count) pieces; a voiceover holds up to \(EditDocument.contractRangeLimit). Cut Again to start from the whole recordings.")
        let result = EditDocument(ranges: ranges)
        try result.validate()
        return result
    }

    // MARK: Back to the recordings

    // MARK: The master package

    /// Join `takes` into the master package at `directory` (`Voiceover.cutgood`): the WAV, the joined
    /// transcript when every recording has one, and the edit. With `previous` (the master as it was
    /// and its plan), the package keeps its identity and name and its edit is carried over with
    /// `remap`; the old WAV is removed once the new manifest is saved. `pickups` are put in their
    /// places (`plan(_:pickups:)`); one put in since `previous` comes in whole.
    public static func buildMaster(from takes: [VoiceoverTake], pickups: [VoiceoverPickup] = [], at directory: URL, previous: VoiceoverMaster? = nil,
                                   name: String = masterName, date: Date = Date()) throws -> VoiceoverMaster {
        let joined = try plan(takes, pickups: pickups)
        let media = directory.appendingPathComponent("Media", isDirectory: true)
        try FileManager.default.createDirectory(at: media, withIntermediateDirectories: true)
        let id = UUID().uuidString
        let file = media.appendingPathComponent("\(id).wav")
        var saved = false
        defer { if !saved { try? FileManager.default.removeItem(at: file) } }
        try render(joined, takes: takes, to: file)
        var source = try AudioService.inspect(file, id: id)
        source.filename = "\(name).wav"
        let transcripts = Dictionary(takes.compactMap { take in take.transcript.map { (take.recordingId, $0) } }, uniquingKeysWith: { a, _ in a })
        var transcript = try transcripts.count == takes.count ? self.transcript(joined, transcripts: transcripts, master: source, date: date) : nil
        if var marked = transcript {
            // Speech the transcripts missed, heard in the joined audio, becomes marks the cut can remove.
            let peaks = try AudioService.peaks(file, bins: max(1, Int((source.durationUs + JoinSnapping.binUs - 1) / JoinSnapping.binUs)))
            marked.words = MissedSpeech.marking(marked.words, peaks: peaks, durationUs: source.durationUs)
            marked.provenance["missedSpeech"] = .string(MissedSpeech.version)
            try marked.validate(source: source)
            transcript = marked
        }
        var project: LocalProject
        if let previous {
            project = previous.project
            project.source = source
            project.transcript = transcript
            project.remote = nil; project.transcriptionAttempt = nil; project.sync = nil
            project.edit = try remap(previous.project.edit, from: previous.plan, to: joined, newSource: source, transcript: transcript,
                                     whole: placed(since: previous.plan, in: joined))
            project.revision += 1
        } else {
            project = LocalProject(name: name, source: source)
            project.transcript = transcript
            project.edit.ranges = project.edit.ranges.map { range in
                var pinned = range; pinned.transcriptId = transcript?.transcriptId; pinned.transcriptSha256 = transcript?.transcriptSha256; return pinned
            }
        }
        project.take = TakeMetadata(kind: .audio, origin: .recorded, tags: project.take?.tags ?? [], notes: project.take?.notes ?? "")
        project.visualComposition = composition
        try project.validate()
        try ProjectStore.save(project, at: directory)
        saved = true
        if let previous, previous.project.source.relativePath != project.source.relativePath {
            try? FileManager.default.removeItem(at: directory.appendingPathComponent(previous.project.source.relativePath))
        }
        return VoiceoverMaster(project: project, plan: joined)
    }

    // MARK: Private

    static func formatMessage(_ name: String) -> String { "“\(name)” is not 48 kHz mono 16-bit audio, so it can’t be joined. Bring it in again." }

    private static func requireFormat(_ source: LocalSource, name: String) throws {
        try Contract.require(source.video == nil && source.sampleRateHz == VoiceoverPlan.sampleRate && source.channels == RecordingFormat.channels,
                             formatMessage(name))
    }

    static func iso8601(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter(); formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.string(from: date)
    }
}
