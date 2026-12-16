import Foundation

// Pickups (VIDEO_PROJECT_PHASE2.md §4, "Flags and pickups"): a line re-recorded into its place in
// the voiceover, or a correct reading of a flagged line found elsewhere in the recordings put there.
//
// The AI only removes, and the master plays its recordings in the order they are joined, so a
// pickup is placed by CutGood: the recording it replaces is split around the stretch it replaces
// (the sentence's kept words, or just the flagged ones), and the pickup's piece goes between. Each
// split is in the middle of the pause beside the stretch, and the pickup keeps a quarter second
// of its own quiet each side, so a natural pause stays on both sides; pacing then tightens it as
// it does every pause. The cut runs again over a recorded pickup, so its own stumbles go too.
//
// A pickup is saved by where it goes in the recordings (`VoiceoverPoint`), not in the master:
// `VoiceoverStitch.plan(_:pickups:)` joins the recordings and puts each pickup in again, in the
// order they were placed, so the master can always be joined again from `video.json` and
// `voiceover.json`, whatever was added or moved since.

/// A place in one recording: where a pickup's stretch begins or ends.
public struct VoiceoverPoint: Codable, Equatable, Hashable, Sendable {
    /// `VideoRecording.id`.
    public var recordingId: String
    /// Within the recording, on its samples.
    public var us: Int64
    /// The pickup whose piece the place is in (a pickup of a pickup); nil in a recording's own piece.
    public var pickupId: String?
    public init(recordingId: String, us: Int64, pickupId: String? = nil) { self.recordingId = recordingId; self.us = us; self.pickupId = pickupId }
}

/// How much of a flagged line a pickup records.
public enum VoiceoverPickupScope: String, Codable, CaseIterable, Sendable {
    /// The whole sentence: the default, because a single word dropped in rarely sounds natural.
    case sentence
    /// Just the flagged words.
    case words
}

/// A stretch of audio put in place of a stretch of the master, saved in `voiceover.json`.
public struct VoiceoverPickup: Codable, Equatable, Sendable {
    public static let limit = 500

    public enum Source: String, Codable, Sendable {
        /// Recorded for this place: its recording is in the voiceover only to be put here.
        case recorded
        /// A correct reading of the line, found elsewhere in the recordings by the cut.
        case reading
    }

    public var id: String
    public var source: Source
    /// `VideoRecording.id` of the audio put in.
    public var recordingId: String
    public var recordingSha256: String
    /// The stretch of that recording put in; nil until a recorded pickup is transcribed.
    public var startUs: Int64?
    public var endUs: Int64?
    /// The stretch it replaces, in the recordings: from `from` to `to`. The same place for a line
    /// that had no kept reading: the pickup goes in there and nothing is replaced.
    public var from: VoiceoverPoint
    public var to: VoiceoverPoint
    public var scope: VoiceoverPickupScope
    /// The script sentence.
    public var line: String
    /// What it reads: the sentence, or the flagged words.
    public var text: String
    /// The cut has been over its words (a reading needs none).
    public var cut: Bool

    public init(id: String = UUID().uuidString, source: Source, recordingId: String, recordingSha256: String, startUs: Int64? = nil, endUs: Int64? = nil,
                from: VoiceoverPoint, to: VoiceoverPoint, scope: VoiceoverPickupScope, line: String, text: String, cut: Bool) {
        self.id = id; self.source = source; self.recordingId = recordingId; self.recordingSha256 = recordingSha256
        self.startUs = startUs; self.endUs = endUs; self.from = from; self.to = to; self.scope = scope
        self.line = line; self.text = text; self.cut = cut
    }

    public func validate() throws {
        try Contract.require(Contract.identifier(id) && Contract.identifier(recordingId) && Contract.hash(recordingSha256)
                             && Contract.identifier(from.recordingId) && Contract.identifier(to.recordingId), "Invalid pickup.")
        try Contract.require((startUs == nil) == (endUs == nil) && (startUs ?? 0) >= 0 && (endUs ?? 1) > (startUs ?? 0)
                             && from.us >= 0 && to.us >= 0, "Invalid pickup bounds.")
        try Contract.require(line.count <= VoiceoverFlag.textLimit && text.count <= VoiceoverFlag.textLimit, "Invalid pickup text.")
    }
}

// MARK: - Placing pickups in the join

extension VoiceoverPlan {
    /// The pieces with master frames `a..<b` replaced by `insert` (with `a == b`, `insert` goes in
    /// at `a` and nothing is replaced). Pieces are cut on samples; offsets follow.
    func splicing(from a: Int64, to b: Int64, insert: VoiceoverPiece) -> VoiceoverPlan {
        var left: [VoiceoverPiece] = [], right: [VoiceoverPiece] = []
        var start: Int64 = 0
        for piece in pieces {
            let pieceStart = Self.frame(piece.startUs), end = start + piece.frameCount
            if start < a {
                var part = piece; part.endUs = Self.microseconds(pieceStart + min(end, a) - start); left.append(part)
            }
            if end > b {
                var part = piece; part.startUs = Self.microseconds(pieceStart + max(start, b) - start); right.append(part)
            }
            start = end
        }
        var result = left + [insert] + right, frames: Int64 = 0
        for index in result.indices { result[index].offsetUs = Self.microseconds(frames); frames += result[index].frameCount }
        return VoiceoverPlan(pieces: result)
    }

    /// The master frame of `point`: in the piece of its recording (and pickup) that holds it,
    /// preferring the start of a piece for a stretch's start and the end for its end. Nil when
    /// the recording is not joined, or no piece of it reaches there.
    func masterFrame(of point: VoiceoverPoint, end: Bool) -> Int64? {
        let frame = Self.frame(point.us)
        var start: Int64 = 0
        var best: (frame: Int64, score: Int)?
        for piece in pieces {
            defer { start += piece.frameCount }
            guard piece.recordingId == point.recordingId else { continue }
            let pieceStart = Self.frame(piece.startUs), pieceEnd = Self.frame(piece.endUs)
            guard frame >= pieceStart && frame <= pieceEnd else { continue }
            let score = (piece.pickupId == point.pickupId ? 2 : 0) + ((end ? frame > pieceStart : frame < pieceEnd) ? 1 : 0)
            if best == nil || score > best!.score { best = (start + frame - pieceStart, score) }
        }
        return best?.frame
    }
}

extension VoiceoverStitch {
    /// The pieces of `new` (by index) a pickup put in since `old`: they come into the cut whole
    /// (`remap`'s `whole`), as a newly joined recording does.
    public static func placed(since old: VoiceoverPlan, in new: VoiceoverPlan) -> Set<Int> {
        Set(new.pieces.indices.filter { q in new.pieces[q].pickupId != nil && !old.pieces.contains { $0.sameStretch(as: new.pieces[q]) } })
    }

    /// The recordings joined as `plan(_:)` joins them, with each pickup put in its place in the
    /// order given. A recorded pickup's recording plays only where it is put. A pickup that can't
    /// be put in (its stretch not known yet, its recording changed, or the recording it goes into
    /// no longer joined or its stretch now backwards) is left out; a recorded one whose stretch is
    /// known then plays whole after the rest, so nothing he recorded is lost.
    public static func plan(_ takes: [VoiceoverTake], pickups: [VoiceoverPickup]) throws -> VoiceoverPlan {
        let recorded = Set(pickups.filter { $0.source == .recorded }.map(\.recordingId))
        let own = takes.filter { !recorded.contains($0.recordingId) }
        let byId = Dictionary(takes.map { ($0.recordingId, $0) }, uniquingKeysWith: { first, _ in first })
        guard !pickups.isEmpty else { return try plan(takes) }
        try Contract.require(Set(takes.map(\.recordingId)).count == takes.count, "A recording is in this voiceover twice.")
        var plan = own.isEmpty ? VoiceoverPlan(pieces: []) : try self.plan(own)
        var unplaced: [VoiceoverTake] = []
        for pickup in pickups {
            // Not transcribed yet: it waits.
            guard let take = byId[pickup.recordingId], let startUs = pickup.startUs, let endUs = pickup.endUs else { continue }
            let insert = VoiceoverPiece(recordingId: pickup.recordingId, recordingSha256: pickup.recordingSha256, startUs: startUs, endUs: endUs,
                                        offsetUs: 0, pickupId: pickup.id)
            guard take.source.sha256 == pickup.recordingSha256, endUs <= take.source.durationUs, insert.frameCount > 0,
                  let a = plan.masterFrame(of: pickup.from, end: false), let b = plan.masterFrame(of: pickup.to, end: true), a <= b else {
                if pickup.source == .recorded, !unplaced.contains(where: { $0.recordingId == take.recordingId }) { unplaced.append(take) }
                continue
            }
            plan = plan.splicing(from: a, to: b, insert: insert)
        }
        for take in unplaced {
            let piece = VoiceoverPiece(recordingId: take.recordingId, recordingSha256: take.source.sha256, startUs: 0, endUs: take.source.durationUs,
                                       offsetUs: VoiceoverPlan.microseconds(plan.frameCount))
            plan = VoiceoverPlan(pieces: plan.pieces + [piece])
        }
        try plan.validate()
        try Contract.require(plan.frameCount <= RecordingFormat.maximumFrames, "Together these recordings are too long for one voiceover.")
        return plan
    }
}

// MARK: - A correct reading, found by the check
