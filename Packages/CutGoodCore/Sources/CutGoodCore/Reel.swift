import Foundation

// A reel (SHORTS_PLAN.md §3): a short vertical video cut from a long-form one. It is a video project
// of its own, the same `video.json` at the video type "Reel" (9:16), kept inside its parent's package
// (`<Video>.cutgoodvideo/Reels/<Reel>.cutgoodvideo/`, `ReelStore`) and linked back to it
// (`VideoProject.reelOrigin`). Its board holds one segment of type `reel`, whose content is here: an
// ordered list of parts, each a stretch of one source with its own words, framing and overlay.
//
// A copy, not a view. Making a reel (`ReelBuilder`) copies what it uses of the parent's cut: the
// stretches of source, the words and their times, the overlay items and their picks. The long-form
// can change afterwards without changing the reel, and the reverse. Media is still referenced where
// it is: camera files on their drive, found through the shoot as an on-camera block's cut finds
// them; the voiceover's recordings and made animations in the parent's package; found clips in
// their FindGood libraries.
//
// Overlay is kept here, in `video.json`, as a plain list of items on each part (`ReelOverlayItem`),
// not as an `overlay.json` (`OverlayState`) of the reel's own. An `OverlayState` is beats, hunts,
// options and picks that `Placement` lays out again on every build, by the channel's shot pacing and
// the gap rules, over one voiceover's master transcript and cut. A reel has neither one master nor
// one cut: it joins stretches of several segments, camera and voiceover, whose beat ids collide, and
// its items must stop exactly at a part's edges. Laying the beats out again on the reel would move
// items from where the long-form had them, and a made animation sits in the parent's package, which
// an `OverlayState` cannot point into. So the builder lays the parent's overlay out once, as the
// Overlay tab does, and keeps the result: each item with what it shows, its times on its part, the
// words it covers, and its beat's other options so a picker can still offer them. Each item gives
// the Overlay tab's own `OverlayItem` (`overlayItem(partStartUs:rate:…)`), so the overlay's resolver and
// compositor can play it as they are.
//
// Every time is in microseconds. A part's times (its words, its items) run from its own start; the
// reel's (`ReelSegmentContent.words`, `.items`, `ReelShots`) from the reel's.
//
// Everything here is plain data. Every operation returns a new, validated value, as `VideoProject`
// does, so a history can snapshot the whole reel as one undo step.

extension VideoFormat {
    /// A reel, a TikTok or a Short: one vertical cut for every platform (SHORTS_PLAN.md §2), sent to
    /// Final Cut at 1080×1920 (`sequenceSize`).
    public static let reel = VideoFormat(name: "Reel", aspectWidth: 9, aspectHeight: 16)
}

/// Where a reel came from: the video it was cut from, and why (the candidate the finder proposed,
/// SHORTS_PLAN.md §4), so the reel remembers why it exists. The video's name is kept as it was, for
/// the Reels group while the parent cannot be read.
public struct ReelOrigin: Codable, Equatable, Sendable {
    /// `VideoProject.id` of the parent.
    public var videoId: String
    public var videoName: String
    /// The candidate's title, its hook line and why it stands alone; empty for a reel made by hand.
    public var title: String
    public var hook: String
    public var reason: String
    public func validate() throws {
        try Contract.require(Contract.identifier(videoId), "Invalid reel parent.")
        try Contract.require(!videoName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && videoName.count <= 200, "Invalid reel parent name.")
        try Contract.require(title.count <= 200 && hook.count <= 2_000 && reason.count <= 4_000, "The reel's title, hook or reason is too long.")
    }
}

// MARK: - Sources

/// A camera part's source: one stretch of one camera file, named as an on-camera block's cut names
/// it (`CutSegmentClip`: the shoot clip, and the range's identity of its file), so it resolves the same
/// way: the shoot through the reel's `footage`, then `Shoot.clip(clipId)?.source`.
public struct ReelCameraSource: Codable, Equatable, Hashable, Sendable {
    /// A footage source of the reel (copied from the parent's).
    public var shootId: UUID
    /// `ShootClip.id`.
    public var clipId: String
    /// `ReferencedSource.id`, `.fingerprint` and `.durationUs`: what a `SourceRange` of the file carries.
    public var assetId: String
    public var sourceSha256: String
    public var sourceDurationUs: Int64
    /// The picture's upright size (`ReferencedSource.displaySize`), for framing with the drive away.
    public var width: Int
    public var height: Int
    /// Within the file.
    public var startUs: Int64
    public var endUs: Int64
    public var durationUs: Int64 { endUs - startUs }
    public func validate() throws {
        try Contract.require(Contract.identifier(clipId) && !assetId.isEmpty && assetId.count <= 128 && Contract.hash(sourceSha256), "Invalid camera part source.")
        try Contract.require(sourceDurationUs > 0 && startUs >= 0 && endUs > startUs && endUs <= sourceDurationUs, "Invalid camera part bounds.")
        try Contract.require(width >= 0 && height >= 0, "Invalid camera part size.")
    }
}

/// One stretch of one voiceover recording, by its package in the parent video, on the recording's
/// own samples: what `VoiceoverStitch.pieces(of:plan:)` gives the Final Cut send. A recording's
/// package stays when the long-form re-joins or re-cuts its voiceover (its master WAV does not), so
/// the reel's sound is found again whatever the long-form does next.
public struct ReelSoundStretch: Codable, Equatable, Hashable, Sendable {
    /// `VideoRecording.id` in the parent.
    public var recordingId: String
    /// `recordings/<segment id>/<n> <title>.cutgood`, inside the parent's package.
    public var relativePath: String
    /// The recording's WAV when the reel was made (`VoiceoverPiece.recordingSha256`).
    public var recordingSha256: String
    /// Within the recording.
    public var startUs: Int64
    public var endUs: Int64
    public var durationUs: Int64 { endUs - startUs }
    /// The recording as the parent video lists it, to open with `VoiceoverTake(recording:videoPackage:)`.
    public var recording: VideoRecording { VideoRecording(id: recordingId, relativePath: relativePath) }
    public func validate() throws {
        try Contract.require(Contract.identifier(recordingId) && Contract.hash(recordingSha256), "Invalid voiceover part recording.")
        try recording.validate()
        try Contract.require(startUs >= 0 && endUs > startUs && endUs <= Contract.maxSafeInteger, "Invalid voiceover part bounds.")
    }
}

/// The time-lapse under a voiceover part (`OverlayBed`): a shoot clip, from where it plays at the
/// part's start, looping from its beginning when it runs out, as the long-form's does.
public struct ReelBed: Codable, Equatable, Hashable, Sendable {
    public var shootId: UUID
    /// `ShootClip.id`.
    public var clipId: String
    public var clipDurationUs: Int64
    /// The picture's upright size, 0 when not known.
    public var width: Int
    public var height: Int
    /// Where in the clip it plays from.
    public var startUs: Int64
    public func validate() throws {
        try Contract.require(Contract.identifier(clipId) && clipDurationUs > 0 && startUs >= 0 && startUs < clipDurationUs && width >= 0 && height >= 0,
                             "Invalid time-lapse under a voiceover part.")
    }
}

/// A voiceover part's source: a stretch of a voiceover segment's cut, as the recordings' stretches it
/// plays, back to back. Its joins are the cut's own; the part's words are timed on this sound.
public struct ReelVoiceoverSource: Codable, Equatable, Sendable {
    public static let stretchLimit = 500
    /// The parent's voiceover segment.
    public var segmentId: String
    /// Where the stretch started in that segment's cut when the reel was made: where it came from, and
    /// for captions, whether two parts' words follow on.
    public var cutStartUs: Int64
    /// In playing order.
    public var stretches: [ReelSoundStretch]
    /// The time-lapse under it; nil: black.
    public var bed: ReelBed?
    public var durationUs: Int64 { stretches.reduce(0) { $0 + $1.durationUs } }
    public func validate() throws {
        try Contract.require(Contract.identifier(segmentId) && cutStartUs >= 0, "Invalid voiceover part source.")
        try Contract.require(!stretches.isEmpty && stretches.count <= Self.stretchLimit, "A voiceover part needs its sound.")
        for stretch in stretches { try stretch.validate() }
        try bed?.validate()
    }
}

/// What a part plays.
public enum ReelPartSource: Equatable, Sendable, Codable {
    case camera(ReelCameraSource)
    case voiceover(ReelVoiceoverSource)

    public var durationUs: Int64 {
        switch self {
        case .camera(let camera): camera.durationUs
        case .voiceover(let voiceover): voiceover.durationUs
        }
    }
    /// The shoots it needs: the camera file's, or the time-lapse's.
    public var shootIds: [UUID] {
        switch self {
        case .camera(let camera): [camera.shootId]
        case .voiceover(let voiceover): voiceover.bed.map { [$0.shootId] } ?? []
        }
    }

    enum CodingKeys: String, CodingKey { case kind, camera, voiceover }
    /// `{"kind": "camera", "camera": {…}}` or `{"kind": "voiceover", "voiceover": {…}}`.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        switch try c.decode(String.self, forKey: .kind) {
        case "camera": self = .camera(try c.decode(ReelCameraSource.self, forKey: .camera))
        case "voiceover": self = .voiceover(try c.decode(ReelVoiceoverSource.self, forKey: .voiceover))
        default: throw CoreError.invalid("This reel has a part a newer CutGood made.")
        }
    }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .camera(let camera): try c.encode("camera", forKey: .kind); try c.encode(camera, forKey: .camera)
        case .voiceover(let voiceover): try c.encode("voiceover", forKey: .kind); try c.encode(voiceover, forKey: .voiceover)
        }
    }
    public func validate() throws {
        switch self {
        case .camera(let camera): try camera.validate()
        case .voiceover(let voiceover): try voiceover.validate()
        }
    }
}

// MARK: - Words and overlay

/// A word a part says, timed on the part. Its id is the one it had in the parent's cut (a camera
/// word `<placement id>:<transcript word id>`, a voiceover word the master transcript's), unique in
/// its part, so the finder's ranges and the overlay's anchors name it.
public struct ReelWord: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var text: String
    public var startUs: Int64
    public var endUs: Int64
}

/// Where an overlay item sits on the vertical frame (Simon, 2026-10-02: full width, the time-lapse
/// above and below; the long-form's 85% rule, `OverlayScale`, does not apply). Fractions of the frame.
public struct ReelItemPlacement: Codable, Equatable, Hashable, Sendable {
    public static let sizeRange: ClosedRange<Double> = 0.1...3

    /// The item's width, as a fraction of the frame's.
    public var size: Double
    /// Its centre, from the frame's top left, as fractions of the frame's width and height.
    public var centerX: Double
    public var centerY: Double
    /// Its box's shape, width over height; nil: the picture's own. Another shape crops the picture to
    /// it by the item's framing (`ReelGeometry.item`).
    public var aspect: Double?
    public func validate() throws {
        try Contract.require(size.isFinite && Self.sizeRange.contains(size) && centerX.isFinite && centerY.isFinite && (-1...2).contains(centerX) && (-1...2).contains(centerY)
                             && (aspect.map { $0.isFinite && (0.1...10).contains($0) } ?? true), "Invalid overlay item size or position.")
    }
}

/// A found clip an overlay item shows: the fields of `PlacedClip` that find and play it.
public struct ReelFoundClip: Codable, Equatable, Hashable, Sendable {
    public var clipId: String
    public var libraryName: String?
    /// broll | overlay
    public var libraryKind: String
    public var relativePath: String?
    public var title: String
    public var isStill: Bool
    /// Where in the clip the item starts, in seconds (0 for a still).
    public var sourceStart: Double
    /// The clip's own length, when known.
    public var sourceDuration: Double?
    public func validate() throws {
        func key(_ value: String) -> Bool { !value.isEmpty && value.utf8.count <= 200 && !value.contains(where: \.isNewline) }
        let parts = relativePath?.split(separator: "/", omittingEmptySubsequences: false) ?? []
        try Contract.require(key(clipId) && ["broll", "overlay"].contains(libraryKind) && (libraryName.map(key) ?? true) && title.count <= 500
                             && (relativePath.map { !$0.isEmpty && !$0.hasPrefix("/") } ?? true) && !parts.contains("..")
                             && sourceStart.isFinite && sourceStart >= 0 && (sourceDuration.map { $0.isFinite && $0 >= 0 } ?? true), "Invalid found clip on the reel.")
    }
}

/// The animation file a made item plays: the long-form's (`OverlayState.MadeAnimation`, in the
/// parent's package), or one made for the reel at 1080×1920 (in the reel's own `animations/`).
public struct ReelMadeAnimation: Codable, Equatable, Hashable, Sendable {
    /// `AnimationIndex.id`.
    public var animationId: String
    public var version: Int
    /// `animations/<animation id>/v2/video.mp4`, from the package it is in.
    public var path: String
    public var sha256: String?
    /// In the parent video's package; false: in the reel's.
    public var inParent: Bool
    /// Where in the animation this item starts, nil from its start. An animation made for a stretch of
    /// the reel that runs across a join between parts is placed as one item per part, each going on
    /// from where the one before stopped (`ReelAnimationsPlacing`).
    public var startUs: Int64?
    public func validate() throws {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        try Contract.require(Contract.identifier(animationId) && version >= 1 && path.hasPrefix(VideoPackageFolder.animations.rawValue + "/")
                             && !parts.contains("..") && !parts.contains("") && path.utf8.count <= 1_024
                             && (sha256.map { Contract.hash($0.lowercased()) } ?? true) && (startUs ?? 0) >= 0, "Invalid made animation on the reel.")
    }
}

/// One overlay item on a part: what it shows, from when to when on its part, and where on the frame.
public struct ReelOverlayItem: Codable, Equatable, Sendable, Identifiable {
    public static let optionLimit = 30
    public enum Kind: String, Codable, Sendable {
        /// Found footage or a still (`clip`).
        case found
        /// A map, graphic or animation (`animation`; nil until one is made).
        case made
    }
    /// Unique in the reel: the beat's id, a later shot's `<beat id>-shot<n>`, or `gap:<gap key>`, as
    /// the long-form's Overlay tab names it, with `~2` added where two parts' items share one.
    public var id: String
    public var kind: Kind
    /// The long-form's beat it came from; nil for a clip chosen for a gap.
    public var beatId: String?
    /// What should be on screen (the beat's `see`).
    public var label: String
    /// On its part; `endUs` exclusive.
    public var startUs: Int64
    public var endUs: Int64
    /// The part's words it covers, so an editor can keep it on them; nil when it covers none.
    public var anchor: OverlayWordAnchor?
    public var clip: ReelFoundClip?
    public var animation: ReelMadeAnimation?
    public var placement: ReelItemPlacement
    /// How its picture fills its box; nil: the whole picture (`ReelGeometry.item`). Never `.stack`.
    public var framing: ReelFraming?
    /// The beat's options, best first, as the long-form had them: what a picker offers instead.
    public var options: [GJHuntResult]?
    /// Asked to be remade as a vertical animation at 1080×1920 (SHORTS_PLAN.md §6), and why: the
    /// visual check found text in it that no crop or size can make readable on a phone. The
    /// animation package acts on it; nil: not asked.
    public var remakeVertical: String?

    public func validate(partDurationUs: Int64, wordIds: Set<String>) throws {
        func key(_ value: String) -> Bool { !value.isEmpty && value.utf8.count <= 200 && !value.contains(where: \.isNewline) }
        try Contract.require(key(id) && (beatId.map(key) ?? true) && label.count <= 2_000, "Invalid overlay item on the reel.")
        try Contract.require(startUs >= 0 && endUs > startUs && endUs <= partDurationUs, "An overlay item runs outside its part.")
        switch kind {
        case .found:
            guard let clip else { throw CoreError.invalid("A found overlay item needs its clip.") }
            try clip.validate()
            try Contract.require(animation == nil, "A found overlay item has no animation.")
        case .made:
            try animation?.validate()
            try Contract.require(clip == nil, "A made overlay item has no found clip.")
        }
        if let anchor {
            try Contract.require(wordIds.contains(anchor.firstWordId) && wordIds.contains(anchor.lastWordId), "An overlay item is anchored to words its part does not say.")
        }
        try placement.validate()
        try framing?.validate()
        try Contract.require(framing != .stack, "An overlay item's picture cannot be stacked.")
        try Contract.require((options?.count ?? 0) <= Self.optionLimit && (options ?? []).allSatisfy { key($0.clip_id) }, "Invalid options on a reel overlay item.")
        try Contract.require(remakeVertical.map { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && $0.count <= 500 } ?? true,
                             "Say in a sentence why an overlay item should be remade vertical.")
    }
}

// MARK: - Parts

/// One stretch of one source, in playing order: a camera clip's range, or a range of a voiceover's
/// cut with the overlay over it.
public struct ReelPart: Codable, Equatable, Sendable, Identifiable {
    public static let wordLimit = 10_000
    public static let itemLimit = 200

    public var id: String
    /// The parent's segment it was cut from, and its title then: where a part came from, for the
    /// editor and the finder.
    public var segmentId: String
    public var segmentTitle: String
    public var source: ReelPartSource
    /// In playing order, timed on the part.
    public var words: [ReelWord]
    public var framing: ReelFraming
    /// In time order, never overlapping, timed on the part.
    public var overlay: [ReelOverlayItem]

    public var durationUs: Int64 { source.durationUs }

    public func validate() throws {
        try Contract.require(Contract.identifier(id) && Contract.identifier(segmentId) && segmentTitle.count <= 200, "Invalid reel part.")
        try source.validate()
        let duration = durationUs
        try Contract.require(duration > 0, "A reel part needs something to play.")
        try Contract.require(words.count <= Self.wordLimit && Set(words.map(\.id)).count == words.count, "A reel part's words need distinct ids.")
        var previous: Int64 = 0
        for word in words {
            try Contract.require(!word.id.isEmpty && word.id.utf8.count <= 200 && word.text.count <= 500, "Invalid word on a reel part.")
            try Contract.require(word.startUs >= previous && word.endUs >= word.startUs && word.endUs <= duration, "A reel part's words must be in order, inside it.")
            previous = word.startUs
        }
        try framing.validate()
        try Contract.require(overlay.count <= Self.itemLimit, "Up to \(Self.itemLimit) overlay items on a part.")
        let ids = Set(words.map(\.id))
        var end: Int64 = 0
        for item in overlay {
            try item.validate(partDurationUs: duration, wordIds: ids)
            try Contract.require(item.startUs >= end, "A reel part's overlay items must be in order and not overlap.")
            end = item.endUs
        }
    }
}

// MARK: - The reel segment

/// A `reel` block: the parts in playing order and the captions over them.
public struct ReelSegmentContent: Codable, Equatable, Sendable {
    public static let partLimit = 200

    public var parts: [ReelPart]
    public var captions: ReelCaptions
    public init(parts: [ReelPart] = [], captions: ReelCaptions = ReelCaptions()) { self.parts = parts; self.captions = captions }

    enum CodingKeys: String, CodingKey { case parts, captions }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        parts = try c.decodeIfPresent([ReelPart].self, forKey: .parts) ?? []
        captions = try c.decodeIfPresent(ReelCaptions.self, forKey: .captions) ?? ReelCaptions()
    }

    // MARK: Reading

    public func validate() throws {
        try Contract.require(parts.count <= Self.partLimit, "Up to \(Self.partLimit) parts in a reel.")
        try Contract.require(Set(parts.map(\.id)).count == parts.count, "A reel's parts need distinct ids.")
        for part in parts { try part.validate() }
        let items = parts.flatMap { $0.overlay.map(\.id) }
        try Contract.require(Set(items).count == items.count, "A reel's overlay items need distinct ids.")
        try captions.validate()
    }

    // MARK: Changing

    // MARK: Private
}
