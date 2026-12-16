import Foundation

// The shoot sidecar schema, `cutgood.shoot.v1` (CUTTING_ROOM_PLAN.md §2.2). One
// `shoot.json` per shoot, inside `<Shoot Name>.cuttingroom/` at the shoot root.
// Transcripts, analysis and cuts live in their own files beside it, so this
// manifest stays small. Everything here is plain data: probing, analysis, storage
// and the UI live in their own files and only read and write these types.

/// A camera file referenced in place on the shoot drive. Never copied, never hashed
/// whole: identity is the size plus a head-and-tail fingerprint (§2.3).
public struct ReferencedSource: Codable, Equatable, Hashable, Sendable {
    /// 2 added the capture time; a source probed at 1 has only that read again (`VideoProbe.captureTime`).
    public static let probeVersion = 2
    /// Stable for the life of the shoot; used as `SourceRange.assetId`.
    public var id: String
    /// Relative to the shoot root, `/`-separated.
    public var relativePath: String
    public var byteSize: Int64
    /// `sha256(byteSize ‖ first 1 MiB ‖ last 1 MiB)`, 64 lowercase hex characters.
    public var fingerprint: String
    public var durationUs: Int64
    public var frameRate: RationalRate
    public var isVariableFrameRate: Bool
    public var width: Int
    public var height: Int
    /// `CGAffineTransform` as `[a, b, c, d, tx, ty]`.
    public var transform: [Double]
    public var isSquare: Bool { let size = displaySize; return abs(size.width - size.height) <= max(size.width, size.height) / 50 }
    public var timecodeStart: TimecodeStart?
    public var audio: AudioLayout?
    /// Four-character codec code of the video track, e.g. `apcn`, `hvc1`, `avc1`.
    public var codec: String?
    public var probedAt: Date
    public var probeVersion: Int
    /// When recording started, from the file's metadata (`CaptureTime`); nil when it had none,
    /// and in sources probed before version 2. On the camera's own clock: `ShootClock` corrects it.
    public var capturedAt: Date?
    public var captureTimeSource: CaptureTimeSource?
    /// The zone the camera reported with `capturedAt`, minutes east of UTC.
    public var captureUTCOffsetMinutes: Int?

    public init(id: String, relativePath: String, byteSize: Int64, fingerprint: String, durationUs: Int64,
                frameRate: RationalRate, isVariableFrameRate: Bool, width: Int, height: Int,
                transform: [Double] = [1, 0, 0, 1, 0, 0], timecodeStart: TimecodeStart? = nil, audio: AudioLayout? = nil,
                codec: String? = nil, probedAt: Date = Date(), probeVersion: Int = ReferencedSource.probeVersion,
                capture: CaptureTimeReading? = nil) {
        self.id = id; self.relativePath = relativePath; self.byteSize = byteSize; self.fingerprint = fingerprint
        self.durationUs = durationUs; self.frameRate = frameRate; self.isVariableFrameRate = isVariableFrameRate
        self.width = width; self.height = height; self.transform = transform; self.timecodeStart = timecodeStart
        self.audio = audio; self.codec = codec; self.probedAt = probedAt; self.probeVersion = probeVersion
        setCapture(capture)
    }

    /// Record a capture-time reading (nil clears it).
    public mutating func setCapture(_ reading: CaptureTimeReading?) {
        capturedAt = reading?.date; captureTimeSource = reading?.source; captureUTCOffsetMinutes = reading?.utcOffsetMinutes
    }

    /// Picture size after the rotation in `transform`.
    public var displaySize: (width: Int, height: Int) {
        guard transform.count == 6, abs(transform[1]) > 0.5 else { return (width, height) }
        return (height, width)
    }

    public func validate() throws {
        try Contract.require(!id.isEmpty && id.count <= 128, "Invalid source id.")
        try Contract.require(!relativePath.isEmpty && !relativePath.hasPrefix("/") && !relativePath.split(separator: "/").contains(".."), "Invalid source path.")
        try Contract.require(byteSize > 0, "Invalid source size.")
        try Contract.require(Contract.hash(fingerprint), "Invalid source fingerprint.")
        try Contract.require(durationUs > 0, "Invalid source duration.")
        try frameRate.validate()
        try Contract.require(width > 0 && height > 0 && width <= 16_384 && height <= 16_384, "Invalid source dimensions.")
        try Contract.require(transform.count == 6 && transform.allSatisfy(\.isFinite), "Invalid source transform.")
        if let audio { try audio.validate() }
    }
}

/// The first audio track: its rate, channels and where its content sits in the clip.
public struct AudioLayout: Codable, Equatable, Hashable, Sendable {
    public var sampleRateHz: Int
    public var channels: Int
    public var startUs: Int64
    public var durationUs: Int64
    public init(sampleRateHz: Int, channels: Int, startUs: Int64, durationUs: Int64) {
        self.sampleRateHz = sampleRateHz; self.channels = channels; self.startUs = startUs; self.durationUs = durationUs
    }
    public func validate() throws {
        try Contract.require(sampleRateHz > 0 && sampleRateHz <= 384_000 && (1...64).contains(channels) && startUs >= 0 && durationUs > 0, "Invalid audio layout.")
    }
}

/// The result of the local speech-presence pass (§3.5). No audio leaves the Mac.
public struct SpeechPresenceSummary: Codable, Equatable, Sendable {
    /// Share of analysed windows that sound like speech, 0…1.
    public var share: Double
    /// Longest unbroken run of speech windows.
    public var longestRunUs: Int64
    public var windowCount: Int
    public var windowUs: Int64
    public var analysedAt: Date
}

/// What a clip is, for sorting and for the handoff's keywords (§5.2).
public enum ClipKind: String, Codable, CaseIterable, Identifiable, Sendable {
    case talkingToCamera, talkingOffCamera, bRoll, montage, mixed
    public var id: String { rawValue }
    public var label: String {
        switch self {
        case .talkingToCamera: "Talking to camera"
        case .talkingOffCamera: "Talking off camera"
        case .bRoll: "B-roll"
        case .montage: "Montage / time-lapse"
        case .mixed: "Mixed"
        }
    }
}

/// Every signal the classifier read, kept so a decision can be explained (§5.1).
public struct ClassificationSignals: Codable, Equatable, Sendable {
    public var hasAudio: Bool
    public var durationUs: Int64
    public var speechShare: Double?
    public var longestSpeechRunUs: Int64?
    public var words: Int?
    public var wpm: Double?
    public var voicedRatio: Double?
    public var speakerCount: Int?
    public var audioEventShare: Double?
    public var sceneChangeRate: Double?
    public init(hasAudio: Bool, durationUs: Int64, speechShare: Double? = nil, longestSpeechRunUs: Int64? = nil, words: Int? = nil,
                wpm: Double? = nil, voicedRatio: Double? = nil, speakerCount: Int? = nil, audioEventShare: Double? = nil, sceneChangeRate: Double? = nil) {
        self.hasAudio = hasAudio; self.durationUs = durationUs; self.speechShare = speechShare; self.longestSpeechRunUs = longestSpeechRunUs
        self.words = words; self.wpm = wpm; self.voicedRatio = voicedRatio; self.speakerCount = speakerCount
        self.audioEventShare = audioEventShare; self.sceneChangeRate = sceneChangeRate
    }
}

/// A classification plus the user's override, which re-analysis never replaces (§5.4).
public struct ClipClassification: Codable, Equatable, Sendable {
    /// What decided the kind when it was not the sound rule alone.
    public enum Basis: String, Codable, Sendable {
        /// Codex looked at the contact sheet.
        case pictures
        /// Codex was unsure and the transcript settled talking versus B-roll.
        case picturesAndTranscript
    }
    public var kind: ClipKind
    /// 0…1; below 0.25 the clip is listed under Needs review.
    public var confidence: Double
    /// Decided before a transcript existed.
    public var provisional: Bool
    public var signals: ClassificationSignals
    public var thresholdsVersion: String
    public var override: ClipKind?
    public var overriddenAt: Date?
    /// Nil for the sound rule alone, as in every shoot sorted before the pictures were looked at.
    public var basis: Basis?
    public init(kind: ClipKind, confidence: Double, provisional: Bool, signals: ClassificationSignals, thresholdsVersion: String,
                override: ClipKind? = nil, overriddenAt: Date? = nil, basis: Basis? = nil) {
        self.kind = kind; self.confidence = confidence; self.provisional = provisional; self.signals = signals
        self.thresholdsVersion = thresholdsVersion; self.override = override; self.overriddenAt = overriddenAt; self.basis = basis
    }
    /// The only kind the cut and the handoff read.
    public var effectiveKind: ClipKind { override ?? kind }
}

/// Where a clip's transcript lives. Clips over the upload limit are transcribed in
/// chunks; each chunk's words are shifted by its offset when projected onto the clip.
public struct ShootTranscriptRef: Codable, Equatable, Sendable {
    public struct Chunk: Codable, Equatable, Sendable {
        public var chunkIndex: Int
        public var offsetUs: Int64
        public var transcriptId: String
        public var transcriptSha256: String
        public init(chunkIndex: Int, offsetUs: Int64, transcriptId: String, transcriptSha256: String) {
            self.chunkIndex = chunkIndex; self.offsetUs = offsetUs; self.transcriptId = transcriptId; self.transcriptSha256 = transcriptSha256
        }
    }
    public var chunks: [Chunk]
    /// The revision of the local alignment applied to these words (`analysis/<clipId>.alignment.json`),
    /// nil until the aligner has run. A new transcript comes with nil, so it is aligned again.
    public var alignment: String?
    public init(chunks: [Chunk], alignment: String? = nil) { self.chunks = chunks; self.alignment = alignment }
}

/// Per-clip cloud transcription progress (§4.4). Persisted so a quit or crash resumes.
public struct ShootTranscriptionState: Codable, Equatable, Sendable {
    public enum Phase: String, Codable, CaseIterable, Sendable {
        case notProposed, proposed, queued, extracting, registering, uploading, submitted, polling, transcribed, failed, uncertain, paused
    }
    public var phase: Phase
    public var errorCode: String?
    public var message: String?
    public var updatedAt: Date?
    public init(phase: Phase = .notProposed, errorCode: String? = nil, message: String? = nil, updatedAt: Date? = nil) {
        self.phase = phase; self.errorCode = errorCode; self.message = message; self.updatedAt = updatedAt
    }
}

/// Sorts clips as shot: the capture time from the file's metadata, corrected to the reference
/// camera's clock (`ShootClock`); then, for clips without one, embedded timecode, then the file
/// date (corrected too when its camera has an offset), then the name. A shoot probed before
/// capture times were read sorts exactly as it did.
public struct CaptureOrderKey: Comparable, Sendable {
    /// From metadata: `correctedCaptureAt` when it came from `capturedAt`, else `capturedAt`.
    public var captured: Date?
    public var timecodeUs: Int64?
    /// The file date, corrected when its camera has an offset.
    public var modified: Date?
    public var filename: String
    public init(captured: Date? = nil, timecodeUs: Int64?, modified: Date?, filename: String) {
        self.captured = captured; self.timecodeUs = timecodeUs; self.modified = modified; self.filename = filename
    }
    public static func < (a: Self, b: Self) -> Bool {
        if let order = compare(a.captured, b.captured) { return order }
        if let order = compare(a.timecodeUs, b.timecodeUs) { return order }
        if let order = compare(a.modified, b.modified) { return order }
        return a.filename.localizedStandardCompare(b.filename) == .orderedAscending
    }
    /// Present before absent; nil when neither decides.
    private static func compare<T: Comparable>(_ a: T?, _ b: T?) -> Bool? {
        switch (a, b) {
        case let (x?, y?) where x != y: return x < y
        case (_?, nil): return true
        case (nil, _?): return false
        default: return nil
        }
    }
}

/// One camera: a top-level folder of the shoot, or the files at its root.
public struct CameraGroup: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: String
    public var name: String
    /// Empty for files at the shoot root.
    public var relativePath: String
    public var sortOrder: Int
    public init(id: String, name: String, relativePath: String, sortOrder: Int) {
        self.id = id; self.name = name; self.relativePath = relativePath; self.sortOrder = sortOrder
    }
}

/// One clip of the shoot. `source` is nil until the clip has been probed.
public struct ShootClip: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var cameraId: String
    public var relativePath: String
    public var filename: String
    public var byteSize: Int64
    public var modifiedAt: Date?
    public var source: ReferencedSource?
    /// Why probing failed (unreadable, not video AVFoundation can open); the clip stays listed.
    public var probeError: String?
    public var speech: SpeechPresenceSummary?
    public var classification: ClipClassification?
    public var transcriptRef: ShootTranscriptRef?
    public var transcription: ShootTranscriptionState
    /// What Codex saw in the clip's contact sheet; nil until it looked (and in older shoots,
    /// whose `shoot.json` has no such key).
    public var vision: ClipVision?
    /// `capturedAt` (or the file date) moved onto the reference camera's clock by the camera's
    /// applied offset; nil when no offset applies. Kept by `ShootStory.refresh`.
    public var correctedCaptureAt: Date?
    /// The story phase the clip belongs to (`Boarding`, `Hotel`) and its 1-based place in the
    /// shoot; nil until `ShootStory.refresh` placed it. Kept by `ShootStory.refresh`.
    public var phase: String?
    public var phaseOrder: Int?
    /// Your answer to "is it a time-lapse?", set on the Footage page when the AI got it wrong; nil
    /// leaves it to the pictures (`vision.timelapse`). Re-analysis never changes it. Absent in
    /// older shoots.
    public var timelapseOverride: Bool?
    public init(id: String, cameraId: String, relativePath: String, filename: String, byteSize: Int64, modifiedAt: Date?,
                source: ReferencedSource? = nil, probeError: String? = nil, speech: SpeechPresenceSummary? = nil,
                classification: ClipClassification? = nil, transcriptRef: ShootTranscriptRef? = nil,
                transcription: ShootTranscriptionState = ShootTranscriptionState(), vision: ClipVision? = nil) {
        self.id = id; self.cameraId = cameraId; self.relativePath = relativePath; self.filename = filename; self.byteSize = byteSize
        self.modifiedAt = modifiedAt; self.source = source; self.probeError = probeError; self.speech = speech
        self.classification = classification; self.transcriptRef = transcriptRef; self.transcription = transcription; self.vision = vision
    }
    public var durationUs: Int64? { source?.durationUs }
    public var hasAudio: Bool? { source.map { $0.audio != nil } }
    public var effectiveKind: ClipKind? { classification?.effectiveKind }
    /// A time-lapse or hyperlapse: your answer when you gave one, else what the pictures showed.
    /// The time-lapse under each voiceover (`OverlayBeds`) and Final Cut's kind keyword read this.
    public var isTimelapse: Bool { timelapseOverride ?? vision?.timelapse ?? false }
    /// The camera's own capture time: the file's metadata, else its file date.
    public var rawCaptureTime: Date? { source?.capturedAt ?? modifiedAt }
    /// When the clip was filmed on the shoot's true clock: corrected, else raw.
    public var captureTime: Date? { correctedCaptureAt ?? rawCaptureTime }
    public var captureOrderKey: CaptureOrderKey {
        let timecodeUs = source.flatMap { source in
            source.timecodeStart.map { $0.frames * 1_000_000 * source.frameRate.den / source.frameRate.num }
        }
        let fromMetadata = source?.capturedAt != nil
        return CaptureOrderKey(captured: fromMetadata ? captureTime : nil, timecodeUs: timecodeUs,
                               modified: fromMetadata ? modifiedAt : captureTime, filename: filename)
    }
    /// `02 Boarding`: the phase numbered so Final Cut's keyword list sorts in story order.
    public var phaseKeyword: String? {
        guard let phase, let phaseOrder, !phase.isEmpty else { return nil }
        return String(format: "%02d ", phaseOrder) + phase
    }
}

/// Where the shoot's folder is: a bookmark first, then the volume and path it was last seen at.
public struct ShootRoot: Codable, Equatable, Sendable {
    public var volumeUUID: String?
    public var volumeName: String?
    public var rootBookmark: Data?
    public var rootPathHint: String
    public init(volumeUUID: String? = nil, volumeName: String? = nil, rootBookmark: Data? = nil, rootPathHint: String) {
        self.volumeUUID = volumeUUID; self.volumeName = volumeName; self.rootBookmark = rootBookmark; self.rootPathHint = rootPathHint
    }
}

/// The Edit project a shoot is attached to: its transcripts are filed there, whichever
/// project Edit's sidebar has selected. Kept in `shoot.json`, so every Mac sees the same link.
public struct ShootProjectLink: Codable, Equatable, Sendable {
    public var organizationId: String
    public var projectId: String
    /// The project's name when it was linked, shown while the account's lists load.
    public var name: String
    public init(organizationId: String, projectId: String, name: String) {
        self.organizationId = organizationId; self.projectId = projectId; self.name = name
    }
}

/// How the shoot's footage fits a landscape (16:9) video.
public struct ShootFraming: Codable, Equatable, Sendable {
    /// The editor leaves out clips taller than they are wide.
    public var skipVertical: Bool
    /// Square clips (a 360 or action camera exported 1:1) are scaled to fill the frame's
    /// width in the handoff, 178% in 16:9.
    public var fillSquare: Bool
    public init(skipVertical: Bool = true, fillSquare: Bool = true) { self.skipVertical = skipVertical; self.fillSquare = fillSquare }
    public static let standard = ShootFraming()
}

/// `shoot.json`.
public struct Shoot: Codable, Equatable, Sendable, Identifiable {
    public static let schemaVersion = "cutgood.shoot.v1"
    public static let clipLimit = ShootScanner.clipLimit
    public enum Storage: String, Codable, Sendable { case sidecar, shadowed }

    public var schemaVersion: String
    public var shootId: UUID
    public var name: String
    /// Bumped by every save; a save whose on-disk revision is newer than the one loaded is refused.
    public var revision: Int
    public var createdAt: Date
    public var modifiedAt: Date
    public var modifiedBy: String?
    public var root: ShootRoot
    public var cameras: [CameraGroup]
    public var clips: [ShootClip]
    public var thresholdsVersion: String
    /// Ordered; v1 keeps one cut.
    public var cutIds: [String]
    public var storage: Storage
    /// The camera whose clock the shoot trusts, when the user chose one; nil lets
    /// `ShootClock.referenceCamera` decide (the iPhone 17 Pro Max, else the camera with zones).
    public var referenceCameraId: String?
    /// Per camera id, how far its clock is from the reference camera's (`ShootClock`).
    public var clockOffsets: [String: CameraClockOffset]?
    /// The Edit project this shoot's transcripts go into; nil until one is linked.
    public var project: ShootProjectLink?
    /// How footage fits the video's frame; nil (older shoots) is `ShootFraming.standard`.
    public var framing: ShootFraming?

    public var id: UUID { shootId }

    public init(shootId: UUID = UUID(), name: String, revision: Int = 0, createdAt: Date = Date(), modifiedAt: Date = Date(),
                modifiedBy: String? = nil, root: ShootRoot, cameras: [CameraGroup] = [], clips: [ShootClip] = [],
                thresholdsVersion: String, cutIds: [String] = [], storage: Storage = .sidecar) {
        self.schemaVersion = Shoot.schemaVersion; self.shootId = shootId; self.name = name; self.revision = revision
        self.createdAt = createdAt; self.modifiedAt = modifiedAt; self.modifiedBy = modifiedBy; self.root = root
        self.cameras = cameras; self.clips = clips; self.thresholdsVersion = thresholdsVersion; self.cutIds = cutIds; self.storage = storage
    }

    public func clip(_ id: String) -> ShootClip? { clips.first { $0.id == id } }
    public func camera(_ id: String) -> CameraGroup? { cameras.first { $0.id == id } }

    public func validate() throws {
        try Contract.require(schemaVersion == Shoot.schemaVersion, "Unsupported shoot version.")
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        try Contract.require(!trimmed.isEmpty && name.count <= 200, "Invalid shoot name.")
        try Contract.require(revision >= 0 && clips.count <= Shoot.clipLimit, "Invalid shoot revision or clip count.")
        try Contract.require(Set(cameras.map(\.id)).count == cameras.count, "Duplicate camera ids.")
        try Contract.require(Set(clips.map(\.id)).count == clips.count, "Duplicate clip ids.")
        try Contract.require(Set(clips.map(\.relativePath)).count == clips.count, "Duplicate clip paths.")
        let cameraIds = Set(cameras.map(\.id))
        for clip in clips {
            try Contract.require(cameraIds.contains(clip.cameraId), "Clip refers to an unknown camera.")
            try Contract.require(!clip.relativePath.isEmpty && !clip.relativePath.hasPrefix("/") && !clip.relativePath.split(separator: "/").contains(".."), "Invalid clip path.")
            if let source = clip.source {
                try source.validate()
                try Contract.require(source.relativePath == clip.relativePath, "Clip and source paths disagree.")
            }
        }
        try Contract.require(Set(cutIds).count == cutIds.count, "Duplicate cut ids.")
        if let project {
            try Contract.require(!project.organizationId.isEmpty && !project.projectId.isEmpty && project.name.count <= 200, "Invalid linked project.")
        }
        for offset in (clockOffsets ?? [:]).values {
            try Contract.require(abs(offset.minutes) <= ShootClock.manualLimitMinutes, "Invalid camera clock offset.")
        }
    }
}
