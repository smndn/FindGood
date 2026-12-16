import Foundation

// The Cutting Room's rough cut, `cutgood.cut.v1` (CUTTING_ROOM_PLAN.md §6.1), stored as
// `cuts/<cutId>.json` in the shoot sidecar. Segments are user-ordered; each segment holds
// placements of shoot clips; each placement carries its own single-asset `EditDocument`
// so `removing(wordIDs:from:)`, `restoring(interval:into:)` and the trimmer keep their
// one-source assumptions. The combined document for playback and handoff is derived,
// never stored. Every operation returns a new, validated value so `CutHistory` can
// snapshot the whole assembly as one undo step.

/// The transcript a placement's word edits were made against.
public struct CutTranscriptPin: Codable, Equatable, Hashable, Sendable {
    public var transcriptId: String
    public var transcriptSha256: String
    public init(transcriptId: String, transcriptSha256: String) { self.transcriptId = transcriptId; self.transcriptSha256 = transcriptSha256 }
    public func validate() throws {
        try Contract.require(Contract.identifier(transcriptId) && Contract.hash(transcriptSha256), "Invalid transcript pin.")
    }
}

/// One placement of a shoot clip in a segment. The same clip may be placed more than
/// once; `id` is unique per placement and prefixes its ranges in the combined document.
public struct CutSegmentClip: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    /// `ShootClip.id`.
    public var clipId: String
    /// Single asset: every range's `assetId` is the clip's `ReferencedSource.id`.
    public var edit: EditDocument
    public var transcriptPin: CutTranscriptPin?
    /// Why the placement is there, for the Cut tab: "Tightened: −38 s, 2 retakes",
    /// "B-roll: wing view at sunset". Written by `RoughCutPlanner`; absent in older cuts.
    public var note: String?
    public static let noteLimit = 2_000
    public init(id: String = UUID().uuidString, clipId: String, edit: EditDocument, transcriptPin: CutTranscriptPin? = nil, note: String? = nil) {
        self.id = id; self.clipId = clipId; self.edit = edit; self.transcriptPin = transcriptPin; self.note = note
    }
    /// A placement that plays the whole source, with a fresh range id.
    public init(id: String = UUID().uuidString, clipId: String, source: ReferencedSource, transcriptPin: CutTranscriptPin? = nil, note: String? = nil) {
        self.init(id: id, clipId: clipId, edit: EditDocument(ranges: [source.fullRange]), transcriptPin: transcriptPin, note: note)
    }
    /// Running time after cuts.
    public var durationUs: Int64 { edit.durationUs }
    public func validate() throws {
        // `:` separates the placement from the range in combined ids, so it may not appear here.
        try Contract.require(Contract.identifier(id) && !id.contains(":"), "Invalid placement id.")
        try Contract.require(Contract.identifier(clipId), "Invalid placement clip id.")
        try edit.validate()
        try Contract.require(!edit.ranges.isEmpty, "A placement needs at least one range.")
        let first = edit.ranges[0]
        try Contract.require(edit.ranges.allSatisfy { $0.assetId == first.assetId && $0.sourceSha256 == first.sourceSha256 && $0.sourceDurationUs == first.sourceDurationUs },
                             "A placement edits one clip only.")
        try transcriptPin?.validate()
        try Contract.require((note?.count ?? 0) <= Self.noteLimit, "Placement note is too long.")
    }
}

/// A titled group of placements. `.capture` keeps placements as shot; the first manual
/// move inside the segment switches it to `.manual` until reset.
public struct CutSegment: Codable, Equatable, Sendable, Identifiable {
    public enum Ordering: String, Codable, CaseIterable, Sendable { case capture, manual }
    public static let defaultTitle = "Untitled segment"
    public var id: String
    public var title: String
    public var notes: String
    public var ordering: Ordering
    public var clips: [CutSegmentClip]
    /// Takes with the same group ID are alternatives for the same scene.
    public var takeGroupID: String?
    public var sceneTitle: String?
    public var takeNumber: Int?
    public var isPreferredTake: Bool
    /// Source clips near this take in capture time, offered for review but not inserted.
    public var nearbyClipIDs: [String]
    /// Room opened after a kept range of its clips, black or a freeze frame (`VoiceoverHold` with
    /// `afterRangeId` and `picture`; docs/OWN_MEDIA.md, "Holds"). Not written when empty, so a cut
    /// with none is the file it always was; one after a range no longer here is left out.
    public var holds: [VoiceoverHold] = []
    public init(id: String = UUID().uuidString, title: String = CutSegment.defaultTitle, notes: String = "", ordering: Ordering = .capture, clips: [CutSegmentClip] = [],
                takeGroupID: String? = nil, sceneTitle: String? = nil, takeNumber: Int? = nil, isPreferredTake: Bool = false, nearbyClipIDs: [String] = []) {
        self.id = id; self.title = title; self.notes = notes; self.ordering = ordering; self.clips = clips
        self.takeGroupID = takeGroupID; self.sceneTitle = sceneTitle; self.takeNumber = takeNumber
        self.isPreferredTake = isPreferredTake; self.nearbyClipIDs = nearbyClipIDs
    }
    enum CodingKeys: String, CodingKey { case id, title, notes, ordering, clips, takeGroupID, sceneTitle, takeNumber, isPreferredTake, nearbyClipIDs, holds }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        title = try c.decode(String.self, forKey: .title)
        notes = try c.decode(String.self, forKey: .notes)
        ordering = try c.decode(Ordering.self, forKey: .ordering)
        clips = try c.decode([CutSegmentClip].self, forKey: .clips)
        takeGroupID = try c.decodeIfPresent(String.self, forKey: .takeGroupID)
        sceneTitle = try c.decodeIfPresent(String.self, forKey: .sceneTitle)
        takeNumber = try c.decodeIfPresent(Int.self, forKey: .takeNumber)
        isPreferredTake = try c.decodeIfPresent(Bool.self, forKey: .isPreferredTake) ?? false
        nearbyClipIDs = try c.decodeIfPresent([String].self, forKey: .nearbyClipIDs) ?? []
        holds = try c.decodeIfPresent([VoiceoverHold].self, forKey: .holds) ?? []
    }
    /// As the synthesized encoding wrote it before holds, and `holds` only when there are some.
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id); try c.encode(title, forKey: .title); try c.encode(notes, forKey: .notes)
        try c.encode(ordering, forKey: .ordering); try c.encode(clips, forKey: .clips)
        try c.encodeIfPresent(takeGroupID, forKey: .takeGroupID); try c.encodeIfPresent(sceneTitle, forKey: .sceneTitle)
        try c.encodeIfPresent(takeNumber, forKey: .takeNumber); try c.encode(isPreferredTake, forKey: .isPreferredTake)
        try c.encode(nearbyClipIDs, forKey: .nearbyClipIDs)
        if !holds.isEmpty { try c.encode(holds, forKey: .holds) }
    }
    /// Its holds that come after one of its kept ranges now, by that range's combined id.
    public var placedHolds: [String: [VoiceoverHold]] {
        let ids = Set(clips.flatMap { clip in clip.edit.ranges.map { CutAssembly.combinedRangeID(placementID: clip.id, rangeID: $0.id) } })
        return Dictionary(grouping: holds.filter { $0.afterRangeId.map(ids.contains) ?? false }, by: { $0.afterRangeId! })
    }
    public var durationUs: Int64 { clips.reduce(0) { $0 + $1.durationUs } }
    public var rangeCount: Int { clips.reduce(0) { $0 + $1.edit.ranges.count } }
    public func validate() throws {
        try Contract.require(Contract.identifier(id), "Invalid segment id.")
        try Contract.require(!title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && title.count <= 200, "Name the segment (up to 200 characters).")
        try Contract.require(notes.count <= 20_000, "Segment notes are too long.")
        try Contract.require(takeGroupID == nil || Contract.identifier(takeGroupID!), "Invalid take group ID.")
        try Contract.require(sceneTitle == nil || (!sceneTitle!.isEmpty && sceneTitle!.count <= 200), "Invalid scene title.")
        try Contract.require(takeNumber == nil || takeNumber! > 0, "Invalid take number.")
        try Contract.require(nearbyClipIDs.count <= 500 && nearbyClipIDs.allSatisfy(Contract.identifier), "Invalid nearby clips.")
        for clip in clips { try clip.validate() }
        try Contract.require(holds.count <= VoiceoverHold.limit && Set(holds.map(\.id)).count == holds.count && holds.allSatisfy { $0.afterRangeId != nil },
                             "Invalid holds in the segment.")
        for hold in holds { try hold.validate() }
    }
}

/// `cuts/<cutId>.json`.
public struct CutAssembly: Codable, Equatable, Sendable, Identifiable {
    public static let schemaVersion = "cutgood.cut.v1"
    /// The most edit ranges a whole cut may hold, only a sanity check: a tight 40-minute cut is
    /// 3,000 to 5,000. The combined document is derived, never stored or sent, so it takes this cap
    /// and not the edit contract's 500; each placement's own edit keeps the contract's cap.
    public static let rangeLimit = 20_000
    /// `rangeLimit` as the messages write it.
    public static let rangeLimitText = "20,000"
    public static let rangeLimitMessage = "A cut can hold up to \(rangeLimitText) kept pieces of footage, and this one would hold more. Put some of it in another cut."
    public static let segmentLimit = 500

    public var schemaVersion: String
    public var id: String
    public var name: String
    /// Bumped by the store on every save, as `Shoot.revision`; operations leave it alone.
    public var revision: Int
    /// User order.
    public var segments: [CutSegment]

    public init(id: String = UUID().uuidString, name: String = "Rough cut", revision: Int = 0, segments: [CutSegment] = []) {
        self.schemaVersion = CutAssembly.schemaVersion; self.id = id; self.name = name; self.revision = revision; self.segments = segments
    }
    enum CodingKeys: String, CodingKey { case schemaVersion, id, name, revision, segments }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try c.decode(String.self, forKey: .schemaVersion); id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name); revision = try c.decode(Int.self, forKey: .revision)
        segments = try c.decode([CutSegment].self, forKey: .segments)
        try validate()
    }

    // MARK: Reading

    public var rangeCount: Int { segments.reduce(0) { $0 + $1.rangeCount } }

    public func validate() throws {
        try Contract.require(schemaVersion == CutAssembly.schemaVersion, "Unsupported cut version.")
        try Contract.require(Contract.identifier(id), "Invalid cut id.")
        try Contract.require(!name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && name.count <= 200, "Invalid cut name.")
        try Contract.require(revision >= 0 && segments.count <= CutAssembly.segmentLimit, "Invalid cut revision or segment count.")
        try Contract.require(rangeCount <= CutAssembly.rangeLimit, CutAssembly.rangeLimitMessage)
        try Contract.require(Set(segments.map(\.id)).count == segments.count, "Duplicate segment ids.")
        let placementIDs = segments.flatMap { $0.clips.map(\.id) }
        try Contract.require(Set(placementIDs).count == placementIDs.count, "Duplicate placement ids.")
        for segment in segments { try segment.validate() }
        try combinedDocument().validate()
    }

    // MARK: Combined document (§6.1)

    /// The id a placement's range carries in the combined document.
    public static func combinedRangeID(placementID: String, rangeID: String) -> String { "\(placementID):\(rangeID)" }

    /// Every placement's ranges in segment order then clip order, ids prefixed with the
    /// placement id so the timeline can map a range back to its placement.
    public func combinedDocument() throws -> EditDocument {
        let ranges = segments.flatMap { segment in
            segment.clips.flatMap { placement in
                placement.edit.ranges.map { range -> SourceRange in
                    var copy = range; copy.id = Self.combinedRangeID(placementID: placement.id, rangeID: range.id); return copy
                }
            }
        }
        try Contract.require(ranges.count <= CutAssembly.rangeLimit, CutAssembly.rangeLimitMessage)
        let document = EditDocument(ranges: ranges, rangeLimit: CutAssembly.rangeLimit); try document.validate(); return document
    }

    // MARK: Segments

    // MARK: Placements

    // MARK: Private
}

extension ReferencedSource {
    /// The whole file, with a fresh range id.
    public var fullRange: SourceRange { SourceRange(assetId: id, sourceSha256: fingerprint, sourceDurationUs: durationUs, startUs: 0, endUs: durationUs) }
}

// MARK: - Holds on an on-camera section (docs/OWN_MEDIA.md, "Holds")
