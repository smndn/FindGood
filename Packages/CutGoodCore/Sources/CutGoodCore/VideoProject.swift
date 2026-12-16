import Foundation

// The video project, `cutgood.video.v1` (VIDEO_PROJECT_DESIGN.md §3, §7). One `video.json` per
// video, inside `<Name>.cutgoodvideo/` in the app's `Videos` folder on this Mac. A video is the
// root: it orders segments, holds the scripts they read, and references what it does not own.
// Footage stays on its drive with its facts in the shoot's `.cuttingroom` sidecar; an on-camera
// segment points at a section of the shoot's editor outline (`EditorAgent.Session`), or at a scene
// of a cut with no outline (`CutAssembly`), and never copies either. The Good Junk
// production and the CutGood (API) project are optional links, at most one of each: a video can
// exist with neither, and unlinking one deletes nothing on either side. A reel cut from a video is a
// video project too, of the type "Reel", linked back to it (`reelOrigin`, Reel.swift).
//
// Everything here is plain data. Every operation returns a new, validated value, as
// `CutAssembly` does, so a history can snapshot the whole video as one undo step.

/// A video type: a name and an aspect ratio, nothing else (§3 "Video types").
public struct VideoFormat: Codable, Equatable, Hashable, Sendable {
    public var name: String
    public var aspectWidth: Int
    public var aspectHeight: Int
    public init(name: String, aspectWidth: Int, aspectHeight: Int) {
        self.name = name; self.aspectWidth = aspectWidth; self.aspectHeight = aspectHeight
    }
    public static let youTube = VideoFormat(name: "YouTube", aspectWidth: 16, aspectHeight: 9)
    public func validate() throws {
        try Contract.require(!name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && name.count <= 100, "Name the video type (up to 100 characters).")
        try Contract.require((1...10_000).contains(aspectWidth) && (1...10_000).contains(aspectHeight), "Invalid aspect ratio.")
    }
}

/// A shoot whose footage this video uses. The shoot's own data stays in its sidecar on the drive
/// (and this Mac's shadow copy); the video keeps only enough to name it and find it again with
/// the drive unplugged: its id, its name, and where its root was last seen.
public struct VideoFootageSource: Codable, Equatable, Sendable, Identifiable {
    /// `Shoot.shootId`, the same key as the Cutting Room's index.
    public var shootId: UUID
    /// The shoot's name when last seen, for the footage strip while the drive is absent.
    public var name: String
    /// Bookmark, volume and path, as `Shoot.root`; resolved with `ShootStore.resolveRoot`.
    public var root: ShootRoot
    /// The cut the board follows; nil until the video was first reconciled with one. A shoot can
    /// hold several cuts (`Shoot.cutIds`); the video follows this one, whichever is current there.
    public var cutId: String?
    public var addedAt: Date
    public var id: UUID { shootId }
    public init(shootId: UUID, name: String, root: ShootRoot, cutId: String? = nil, addedAt: Date = Date()) {
        self.shootId = shootId; self.name = name; self.root = root; self.cutId = cutId; self.addedAt = addedAt
    }
    /// The source for a shoot as read or saved; `root` defaults to the shoot's own record.
    public init(shoot: Shoot, root: ShootRoot? = nil, cutId: String? = nil, addedAt: Date = Date()) {
        self.init(shootId: shoot.shootId, name: shoot.name, root: root ?? shoot.root, cutId: cutId, addedAt: addedAt)
    }
    public func validate() throws {
        try Contract.require(!name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && name.count <= 200, "Invalid footage source name.")
        try Contract.require(cutId.map(Contract.identifier) ?? true, "Invalid footage source cut id.")
    }
}

/// An on-camera block: one scene of a shoot, by a key that survives re-cutting.
///
/// With an editor outline (`EditorAgent.Session`) the key is a section id: chapter-sized, stable
/// across re-cuts, reorders and cut switches, and present before the section is cut. Without one
/// (older shoots cut by hand or by the rough-cut planner) the key is a scene of the cut, as the
/// take browser groups it: `takeGroupID ?? CutSegment.id`. The block follows the key, so choosing
/// another take inside the segment never touches the board.
public struct OnCameraSegmentContent: Codable, Equatable, Sendable {
    /// What `sceneId` names.
    public enum Kind: String, Codable, Sendable {
        /// `EditorAgent.Section.id`.
        case section
        /// A take group of the cut, `takeGroupID ?? CutSegment.id`; only meaningful in `cutId`.
        case scene
    }
    public var shootId: UUID
    public var kind: Kind
    /// The cut its takes are in; nil for a section with no cut yet. Required for a plain scene.
    public var cutId: String?
    /// The section id, or the scene's key in the cut.
    public var sceneId: String
    /// The section or scene title when last reconciled; a block title still equal to it follows renames.
    public var sceneTitle: String
    /// The cut's `CutSegment.id`s that belong to it when last reconciled, in cut order: a
    /// section's parts and their takes, or a scene's takes. Empty for a section not cut yet.
    /// Lets a plain scene's block follow it when the key changes.
    public var takeIds: [String]
    /// The section or scene is gone. The block stays, badged, until the user removes it.
    public var missing: Bool
    public init(shootId: UUID, kind: Kind = .scene, cutId: String?, sceneId: String, sceneTitle: String, takeIds: [String], missing: Bool = false) {
        self.shootId = shootId; self.kind = kind; self.cutId = cutId; self.sceneId = sceneId; self.sceneTitle = sceneTitle
        self.takeIds = takeIds; self.missing = missing
    }
    enum CodingKeys: String, CodingKey { case shootId, kind, cutId, sceneId, sceneTitle, takeIds, missing }
    /// Blocks written before sections were keys have no `kind`: they are scenes.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        shootId = try c.decode(UUID.self, forKey: .shootId)
        kind = try c.decodeIfPresent(Kind.self, forKey: .kind) ?? .scene
        cutId = try c.decodeIfPresent(String.self, forKey: .cutId)
        sceneId = try c.decode(String.self, forKey: .sceneId)
        sceneTitle = try c.decodeIfPresent(String.self, forKey: .sceneTitle) ?? ""
        takeIds = try c.decodeIfPresent([String].self, forKey: .takeIds) ?? []
        missing = try c.decodeIfPresent(Bool.self, forKey: .missing) ?? false
    }
    /// The block's identity on the board: a section is itself in any cut; a scene only in its cut.
    var boardKey: String { kind == .section ? "section/\(sceneId)" : "scene/\(cutId ?? "")/\(sceneId)" }
    public func validate() throws {
        try Contract.require(Contract.identifier(sceneId) && (cutId.map(Contract.identifier) ?? true), "Invalid on-camera scene reference.")
        try Contract.require(kind == .section || cutId != nil, "A scene of a cut needs its cut.")
        try Contract.require(sceneTitle.count <= 200, "Invalid scene title.")
        try Contract.require(takeIds.count <= CutAssembly.segmentLimit && takeIds.allSatisfy(Contract.identifier), "Invalid on-camera takes.")
    }
}

/// One recording a scripted segment reads from: a take package (or dragged-in audio) inside the
/// video's `recordings/` folder, by its path relative to the video package.
public struct VideoRecording: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    /// `recordings/VO 1.cutgood`, `/`-separated, inside the package.
    public var relativePath: String
    public var addedAt: Date
    public init(id: String = UUID().uuidString, relativePath: String, addedAt: Date = Date()) {
        self.id = id; self.relativePath = relativePath; self.addedAt = addedAt
    }
    public func validate() throws {
        try Contract.require(Contract.identifier(id), "Invalid recording id.")
        let parts = relativePath.split(separator: "/", omittingEmptySubsequences: false)
        try Contract.require(parts.count >= 2 && parts[0] == Substring(VideoPackageFolder.recordings.rawValue) && relativePath.count <= 1_024
                             && !parts.contains { $0.isEmpty || $0 == "." || $0 == ".." }, "A recording must sit inside the video’s recordings folder.")
    }
}

/// A scripted segment: voiceover (audio base) or a sponsor read (camera base). Beat sheets and
/// overlay placements get their own references later (Phase 3); both ids are reserved here as
/// opaque optional keys so adding them needs no schema change.
public struct ScriptedSegmentContent: Codable, Equatable, Sendable {
    public static let recordingLimit = 100
    /// A sponsor read's takes: the section of a shoot's outline it is (`EditorAgent.Section` with
    /// `scripted` set). The takes are camera clips in the shoot folder, never copied, so they are
    /// not `recordings` (which sit inside the package); the section holds the cut.
    public struct CameraTakes: Codable, Equatable, Sendable {
        /// A footage source of the video.
        public var shootId: UUID
        /// `EditorAgent.Section.id`.
        public var sectionId: String
        /// The section is gone. The block stays, badged, until the user removes it, as an
        /// on-camera block does.
        public var missing: Bool
        public init(shootId: UUID, sectionId: String, missing: Bool = false) {
            self.shootId = shootId; self.sectionId = sectionId; self.missing = missing
        }
        enum CodingKeys: String, CodingKey { case shootId, sectionId, missing }
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            shootId = try c.decode(UUID.self, forKey: .shootId)
            sectionId = try c.decode(String.self, forKey: .sectionId)
            missing = try c.decodeIfPresent(Bool.self, forKey: .missing) ?? false
        }
    }
    /// `VideoScript.id`; nil for a block added before its script.
    public var scriptId: String?
    /// In playing order; a voiceover may be several files. Empty for a sponsor read with `camera`.
    public var recordings: [VideoRecording]
    /// On by default for voiceover, off for a sponsor read (§4).
    public var overlay: Bool
    public var beatSheetId: String?
    public var placementId: String?
    /// A sponsor read's camera takes; nil for a voiceover, and for a sponsor read not yet given a section.
    public var camera: CameraTakes?
    public init(scriptId: String? = nil, recordings: [VideoRecording] = [], overlay: Bool, beatSheetId: String? = nil, placementId: String? = nil,
                camera: CameraTakes? = nil) {
        self.scriptId = scriptId; self.recordings = recordings; self.overlay = overlay; self.beatSheetId = beatSheetId; self.placementId = placementId
        self.camera = camera
    }
    public func validate() throws {
        try Contract.require(scriptId.map(Contract.identifier) ?? true, "Invalid script reference.")
        try Contract.require(recordings.count <= Self.recordingLimit, "Up to \(Self.recordingLimit) recordings in a segment.")
        for recording in recordings { try recording.validate() }
        try Contract.require((beatSheetId.map(Contract.identifier) ?? true) && (placementId.map(Contract.identifier) ?? true), "Invalid beat sheet or placement reference.")
        if let camera {
            try Contract.require(Contract.identifier(camera.sectionId), "Invalid sponsor read section.")
            try Contract.require(recordings.isEmpty, "A sponsor read reads from camera takes or recordings, not both.")
        }
    }
}

/// A montage block holds nothing in `video.json`: its music, beats and picks are its own state,
/// `montage/<segmentId>/montage.json` (`MontageState`, `MontageStore`).
public struct MontageSegmentContent: Codable, Equatable, Sendable {
    public init() {}
}

/// What a segment is and what it points at. A type this version does not know (written by a
/// newer CutGood) keeps its raw type string and raw content and is written back unchanged.
public enum VideoSegmentContent: Equatable, Sendable {
    case onCamera(OnCameraSegmentContent)
    case voiceover(ScriptedSegmentContent)
    case scriptedCamera(ScriptedSegmentContent)
    case montage(MontageSegmentContent)
    /// A reel's one block: its parts (Reel.swift).
    case reel(ReelSegmentContent)
    case unknown(type: String, content: JSONValue?)

    public var type: VideoSegmentType {
        switch self {
        case .onCamera: .onCamera
        case .voiceover: .voiceover
        case .scriptedCamera: .scriptedCamera
        case .montage: .montage
        case .reel: .reel
        case let .unknown(type, _): .unknown(type)
        }
    }
    public var scripted: ScriptedSegmentContent? {
        switch self { case let .voiceover(c), let .scriptedCamera(c): c; default: nil }
    }
    public var onCamera: OnCameraSegmentContent? { if case let .onCamera(c) = self { return c }; return nil }
    public var reel: ReelSegmentContent? { if case let .reel(c) = self { return c }; return nil }
    /// A sponsor read's camera takes.
    public var camera: ScriptedSegmentContent.CameraTakes? { if case let .scriptedCamera(c) = self { return c.camera }; return nil }
}

/// The segment type as written in `type`.
public enum VideoSegmentType: Equatable, Hashable, Sendable {
    case onCamera, voiceover, scriptedCamera, montage, reel
    case unknown(String)
    public static let known: [VideoSegmentType] = [.onCamera, .voiceover, .scriptedCamera, .montage, .reel]
    public init(rawValue: String) {
        self = Self.known.first { $0.rawValue == rawValue } ?? .unknown(rawValue)
    }
    public var rawValue: String {
        switch self {
        case .onCamera: "onCamera"
        case .voiceover: "voiceover"
        case .scriptedCamera: "scriptedCamera"
        case .montage: "montage"
        case .reel: "reel"
        case let .unknown(raw): raw
        }
    }
    public var label: String {
        switch self {
        case .onCamera: "On camera"
        case .voiceover: "Voiceover"
        case .scriptedCamera: "Sponsor read"
        case .montage: "Montage"
        case .reel: "Reel"
        case .unknown: "Needs a newer CutGood"
        }
    }
}

/// One block on the board.
public struct VideoSegment: Codable, Equatable, Sendable, Identifiable {
    public static let defaultTitle = "Untitled segment"
    public var id: String
    public var title: String
    public var content: VideoSegmentContent
    public var type: VideoSegmentType { content.type }
    public init(id: String = UUID().uuidString, title: String, content: VideoSegmentContent) {
        self.id = id; self.title = title; self.content = content
    }
    /// A new voiceover block: overlay on.
    public static func voiceover(id: String = UUID().uuidString, title: String = "Voiceover", scriptId: String? = nil) -> VideoSegment {
        VideoSegment(id: id, title: title, content: .voiceover(ScriptedSegmentContent(scriptId: scriptId, overlay: true)))
    }
    public static func montage(id: String = UUID().uuidString, title: String = "Montage") -> VideoSegment {
        VideoSegment(id: id, title: title, content: .montage(MontageSegmentContent()))
    }

    enum CodingKeys: String, CodingKey { case id, type, title, content }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        title = try c.decode(String.self, forKey: .title)
        switch VideoSegmentType(rawValue: try c.decode(String.self, forKey: .type)) {
        case .onCamera: content = .onCamera(try c.decode(OnCameraSegmentContent.self, forKey: .content))
        case .voiceover: content = .voiceover(try c.decode(ScriptedSegmentContent.self, forKey: .content))
        case .scriptedCamera: content = .scriptedCamera(try c.decode(ScriptedSegmentContent.self, forKey: .content))
        case .montage: content = .montage(try c.decodeIfPresent(MontageSegmentContent.self, forKey: .content) ?? MontageSegmentContent())
        case .reel: content = .reel(try c.decodeIfPresent(ReelSegmentContent.self, forKey: .content) ?? ReelSegmentContent())
        case let .unknown(raw): content = .unknown(type: raw, content: try c.decodeIfPresent(JSONValue.self, forKey: .content))
        }
    }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id); try c.encode(title, forKey: .title); try c.encode(type.rawValue, forKey: .type)
        switch content {
        case let .onCamera(value): try c.encode(value, forKey: .content)
        case let .voiceover(value), let .scriptedCamera(value): try c.encode(value, forKey: .content)
        case let .montage(value): try c.encode(value, forKey: .content)
        case let .reel(value): try c.encode(value, forKey: .content)
        case let .unknown(_, value): try c.encodeIfPresent(value, forKey: .content)
        }
    }

    public func validate() throws {
        try Contract.require(Contract.identifier(id), "Invalid segment id.")
        try Contract.require(!title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && title.count <= 200, "Name the segment (up to 200 characters).")
        switch content {
        case let .onCamera(value): try value.validate()
        case let .voiceover(value):
            try value.validate()
            try Contract.require(value.camera == nil, "A voiceover has no camera takes.")
        case let .scriptedCamera(value): try value.validate()
        case .montage: break
        case let .reel(value): try value.validate()
        case let .unknown(type, _):
            try Contract.require(Contract.identifier(type), "Invalid segment type.")
        }
    }
}

/// Where a script came from.
public enum VideoScriptSource: Codable, Equatable, Sendable {
    /// Typed or pasted into CutGood.
    case pasted
    /// A frozen version of a Good Junk production segment (`GJSegmentVersion.n`), as WriteGood sent it.
    case goodJunk(productionId: String, segmentId: String, version: Int)

    enum CodingKeys: String, CodingKey { case kind, productionId, segmentId, version }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        switch try c.decode(String.self, forKey: .kind) {
        case "pasted": self = .pasted
        case "goodJunk":
            self = .goodJunk(productionId: try c.decode(String.self, forKey: .productionId), segmentId: try c.decode(String.self, forKey: .segmentId),
                             version: try c.decode(Int.self, forKey: .version))
        default: throw CoreError.invalid("This script’s source needs a newer CutGood.")
        }
    }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .pasted: try c.encode("pasted", forKey: .kind)
        case let .goodJunk(productionId, segmentId, version):
            try c.encode("goodJunk", forKey: .kind); try c.encode(productionId, forKey: .productionId)
            try c.encode(segmentId, forKey: .segmentId); try c.encode(version, forKey: .version)
        }
    }
    public func validate() throws {
        if case let .goodJunk(productionId, segmentId, version) = self {
            try Contract.require(Contract.identifier(productionId) && Contract.identifier(segmentId) && version >= 1, "Invalid Good Junk script source.")
        }
    }
}

/// A script attached to the video. Kept inline in `video.json`: scripts are small text, and one
/// atomic, revision-checked write keeps them consistent with the segments that read them.
public struct VideoScript: Codable, Equatable, Sendable, Identifiable {
    public static let textLimit = 200_000
    public var id: String
    public var title: String
    /// Markdown, as Good Junk stores it.
    public var text: String
    public var source: VideoScriptSource
    public var addedAt: Date
    public init(id: String = UUID().uuidString, title: String, text: String, source: VideoScriptSource = .pasted, addedAt: Date = Date()) {
        self.id = id; self.title = title; self.text = text; self.source = source; self.addedAt = addedAt
    }
    public func validate() throws {
        try Contract.require(Contract.identifier(id), "Invalid script id.")
        try Contract.require(!title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && title.count <= 200, "Name the script (up to 200 characters).")
        try Contract.require(text.count <= Self.textLimit, "Scripts are limited to \(Self.textLimit) characters.")
        try source.validate()
    }
}

/// The Good Junk production this video is linked to: the shared record WriteGood writes into.
public struct VideoProductionLink: Codable, Equatable, Sendable {
    public var productionId: String
    public var organizationId: String
    /// The production's title when linked, shown while Good Junk is unreachable.
    public var title: String
    public init(productionId: String, organizationId: String, title: String) {
        self.productionId = productionId; self.organizationId = organizationId; self.title = title
    }
    public func validate() throws {
        try Contract.require(Contract.identifier(productionId) && Contract.identifier(organizationId) && title.count <= 200, "Invalid linked production.")
    }
}

/// One board-sized unit of a shoot's footage, in the order its source gives: a section of the
/// editor's outline, or a scene of a cut with no outline.
public struct VideoCutScene: Equatable, Sendable, Identifiable {
    /// The section id, or the scene's key in the cut.
    public var id: String
    public var kind: OnCameraSegmentContent.Kind
    public var title: String
    /// `CutSegment.id`s in cut order; empty for a section not cut yet.
    public var takeIds: [String]
    /// A section read to a script (`EditorAgent.Section.scripted`): its block is a sponsor read
    /// (`scriptedCamera` with `camera`), never an on-camera block.
    public var scripted: Bool
    /// The sponsor read's `VideoScript.id`, for a block made for it; nil when not scripted.
    public var scriptId: String?
    public init(id: String, kind: OnCameraSegmentContent.Kind, title: String, takeIds: [String], scripted: Bool = false, scriptId: String? = nil) {
        self.id = id; self.kind = kind; self.title = title; self.takeIds = takeIds; self.scripted = scripted; self.scriptId = scriptId
    }

    /// One scene per section of the outline, in outline order, keyed by the section id and titled
    /// with its title (not its numbered label: the number is its position). Its takes are the cut's
    /// segments in that section's part groups; none when it is not cut or there is no cut.
    /// Segments of the cut that belong to no section of the outline are not scenes here. A
    /// section with a script (`scripted`) is a sponsor read.
    public static func scenes(in session: EditorAgent.Session, cut: CutAssembly?) -> [VideoCutScene] {
        var takes: [String: [String]] = [:]
        for segment in cut?.segments ?? [] {
            if let section = EditorAgent.sectionID(ofGroup: segment.takeGroupID) { takes[section, default: []].append(segment.id) }
        }
        var seen = Set<String>()
        return session.sections.compactMap { section in
            guard seen.insert(section.id).inserted else { return nil }
            return VideoCutScene(id: section.id, kind: .section, title: section.title, takeIds: takes[section.id] ?? [],
                                 scripted: section.scripted != nil, scriptId: section.scripted?.scriptId)
        }
    }

    /// Scenes in the order their first segment appears in the cut. Segments in a section's part
    /// groups (`EditorAgent.partGroup`) are one scene per section, keyed by the section id; any
    /// other segment groups as the take browser does (`CutWorkspaceModel.takeGroups`), by
    /// `takeGroupID ?? CutSegment.id`. A section's title comes from its parts' numbered label
    /// with the number taken off; prefer `scenes(in:cut:)` with the session when there is one.
    public static func scenes(in cut: CutAssembly) -> [VideoCutScene] {
        var scenes: [VideoCutScene] = [], index: [String: Int] = [:]
        for segment in cut.segments {
            let section = EditorAgent.sectionID(ofGroup: segment.takeGroupID)
            let kind: OnCameraSegmentContent.Kind = section == nil ? .scene : .section
            let id = section ?? segment.takeGroupID ?? segment.id
            let key = "\(kind.rawValue)/\(id)"
            if let at = index[key] { scenes[at].takeIds.append(segment.id); continue }
            index[key] = scenes.count
            let title = section == nil ? segment.sceneTitle ?? segment.title : unnumbered(segment.sceneTitle ?? segment.title)
            scenes.append(VideoCutScene(id: id, kind: kind, title: title, takeIds: [segment.id]))
        }
        return scenes
    }

    /// `03 Food review` → `Food review`: undoes `EditorAgent.Section.label`.
    static func unnumbered(_ label: String) -> String {
        guard let range = label.range(of: "^[0-9]{2,} ", options: .regularExpression), range.upperBound < label.endIndex else { return label }
        return String(label[range.upperBound...])
    }
}

/// What reconciling does with a block whose section or scene is no longer in the source.
public enum VideoVanishedBlocks: Sendable {
    /// Keep it in place, marked missing, to come back if the section or scene does. For when the
    /// source may be incomplete or temporary: a cut switched, a cut read without its outline, a
    /// shoot read from an old snapshot.
    case markMissing
    /// Take it off the board. For when the user removed the section on purpose: deleted or merged
    /// it in the editor, or replaced the outline, reconciled against that saved session.
    case remove
}

/// What reconciling a video with a shoot's sections or cut changed.
public struct VideoReconciliation: Equatable, Sendable {
    public var video: VideoProject
    /// Blocks made for sections or scenes new to the board.
    public var addedSegmentIds: [String]
    /// Blocks marked missing on this pass.
    public var missingSegmentIds: [String]
    /// Blocks taken off the board on this pass (`.remove`).
    public var removedSegmentIds: [String]
    /// Missing blocks whose section or scene came back.
    public var restoredSegmentIds: [String]
    /// On-camera blocks that became sponsor reads on this pass: their section is now read to a script.
    public var convertedSegmentIds: [String]
}

/// `video.json`.
public struct VideoProject: Codable, Equatable, Sendable, Identifiable {
    public static let schemaVersion = "cutgood.video.v1"
    public static let segmentLimit = 500
    public static let scriptLimit = 200
    public static let footageLimit = 50

    public var schemaVersion: String
    public var id: String
    public var name: String
    /// Bumped by the store on every save; a save whose on-disk revision is newer is refused.
    public var revision: Int
    public var createdAt: Date
    public var modifiedAt: Date
    public var modifiedBy: String?
    public var format: VideoFormat
    public var footage: [VideoFootageSource]
    /// Board order.
    public var segments: [VideoSegment]
    public var scripts: [VideoScript]
    public var production: VideoProductionLink?
    /// The CutGood project its recordings and transcripts are filed in, as a shoot's.
    public var project: ShootProjectLink?
    /// A reel's link to the video it was cut from (Reel.swift); nil for a video. Not written when nil.
    public var reelOrigin: ReelOrigin?

    public init(id: String = UUID().uuidString, name: String, format: VideoFormat = .youTube, revision: Int = 0,
                createdAt: Date = Date(), modifiedAt: Date = Date(), modifiedBy: String? = nil, footage: [VideoFootageSource] = [],
                segments: [VideoSegment] = [], scripts: [VideoScript] = [], production: VideoProductionLink? = nil, project: ShootProjectLink? = nil,
                reelOrigin: ReelOrigin? = nil) {
        self.schemaVersion = VideoProject.schemaVersion; self.id = id; self.name = name; self.format = format; self.revision = revision
        self.createdAt = createdAt; self.modifiedAt = modifiedAt; self.modifiedBy = modifiedBy; self.footage = footage
        self.segments = segments; self.scripts = scripts; self.production = production; self.project = project; self.reelOrigin = reelOrigin
    }

    enum CodingKeys: String, CodingKey {
        case schemaVersion, id, name, revision, createdAt, modifiedAt, modifiedBy, format, footage, segments, scripts, production, project, reelOrigin
    }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try c.decode(String.self, forKey: .schemaVersion)
        try Contract.require(schemaVersion == Self.schemaVersion, "This video was written by a newer CutGood.")
        id = try c.decode(String.self, forKey: .id); name = try c.decode(String.self, forKey: .name)
        revision = try c.decode(Int.self, forKey: .revision)
        createdAt = try c.decode(Date.self, forKey: .createdAt); modifiedAt = try c.decode(Date.self, forKey: .modifiedAt)
        modifiedBy = try c.decodeIfPresent(String.self, forKey: .modifiedBy)
        format = try c.decode(VideoFormat.self, forKey: .format)
        footage = try c.decodeIfPresent([VideoFootageSource].self, forKey: .footage) ?? []
        segments = try c.decodeIfPresent([VideoSegment].self, forKey: .segments) ?? []
        scripts = try c.decodeIfPresent([VideoScript].self, forKey: .scripts) ?? []
        production = try c.decodeIfPresent(VideoProductionLink.self, forKey: .production)
        project = try c.decodeIfPresent(ShootProjectLink.self, forKey: .project)
        reelOrigin = try c.decodeIfPresent(ReelOrigin.self, forKey: .reelOrigin)
        try validate()
    }

    // MARK: Reading

    public func segment(_ id: String) -> VideoSegment? { segments.first { $0.id == id } }
    public func script(_ id: String) -> VideoScript? { scripts.first { $0.id == id } }
    public func footageSource(_ shootId: UUID) -> VideoFootageSource? { footage.first { $0.shootId == shootId } }

    public func validate() throws {
        try Contract.require(schemaVersion == VideoProject.schemaVersion, "Unsupported video version.")
        try Contract.require(Contract.identifier(id), "Invalid video id.")
        try Contract.require(!name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && name.count <= 200, "Name the video (up to 200 characters).")
        try Contract.require(revision >= 0, "Invalid video revision.")
        try Contract.require(modifiedBy.map { $0.count <= 256 } ?? true, "Invalid video author.")
        try format.validate()
        try Contract.require(footage.count <= Self.footageLimit, "Up to \(Self.footageLimit) shoots in a video.")
        try Contract.require(segments.count <= Self.segmentLimit, "Up to \(Self.segmentLimit) segments in a video.")
        try Contract.require(scripts.count <= Self.scriptLimit, "Up to \(Self.scriptLimit) scripts in a video.")
        try Contract.require(Set(footage.map(\.shootId)).count == footage.count, "Duplicate footage sources.")
        try Contract.require(Set(segments.map(\.id)).count == segments.count, "Duplicate segment ids.")
        try Contract.require(Set(scripts.map(\.id)).count == scripts.count, "Duplicate script ids.")
        for source in footage { try source.validate() }
        for script in scripts { try script.validate() }
        let recordings = segments.flatMap { $0.content.scripted?.recordings ?? [] }
        try Contract.require(Set(recordings.map(\.id)).count == recordings.count, "Duplicate recording ids.")
        try Contract.require(Set(recordings.map(\.relativePath)).count == recordings.count, "A recording is used by more than one segment.")
        let shootIds = Set(footage.map(\.shootId)), scriptIds = Set(scripts.map(\.id))
        var scenes = Set<String>()
        for segment in segments {
            try segment.validate()
            if let onCamera = segment.content.onCamera {
                try Contract.require(shootIds.contains(onCamera.shootId), "“\(segment.title)” shows footage from a shoot that is not attached to this video.")
                let key = "\(onCamera.shootId.uuidString)/\(onCamera.boardKey)"
                try Contract.require(scenes.insert(key).inserted, "A scene is on the board twice.")
            }
            if let camera = segment.content.camera {
                try Contract.require(shootIds.contains(camera.shootId), "“\(segment.title)” reads takes from a shoot that is not attached to this video.")
                let key = "\(camera.shootId.uuidString)/\(Self.cameraKey(camera.sectionId))"
                try Contract.require(scenes.insert(key).inserted, "A sponsor read is on the board twice.")
            }
            if let scriptId = segment.content.scripted?.scriptId {
                try Contract.require(scriptIds.contains(scriptId), "“\(segment.title)” reads from a script that is not attached to this video.")
            }
            if let reel = segment.content.reel {
                try Contract.require(reel.parts.allSatisfy { $0.source.shootIds.allSatisfy(shootIds.contains) },
                                     "“\(segment.title)” shows footage from a shoot that is not attached to this video.")
            }
        }
        try production?.validate()
        try reelOrigin?.validate()
        if let project {
            try Contract.require(!project.organizationId.isEmpty && !project.projectId.isEmpty && project.name.count <= 200, "Invalid linked project.")
        }
    }

    // MARK: The video

    // MARK: Segments

    // MARK: Scripts

    public func attachingScript(_ script: VideoScript) throws -> VideoProject {
        try Contract.require(self.script(script.id) == nil, "That script is already attached.")
        return try changing { $0.scripts.append(script) }
    }

    // MARK: Recordings

    // MARK: Footage

    public func attachingFootage(_ source: VideoFootageSource) throws -> VideoProject {
        try Contract.require(footageSource(source.shootId) == nil, "“\(source.name)” is already in this video.")
        return try changing { $0.footage.append(source) }
    }

    // MARK: Links

    // MARK: Reconciling with a shoot

    /// Bring the board up to date with a shoot's footage: `scenes` in their source's order, from
    /// the editor's outline (`VideoCutScene.scenes(in:cut:)`) or, with no outline, from a cut
    /// (`VideoCutScene.scenes(in:)`). `cutId` is the cut their takes are in; plain scenes need one.
    ///
    /// Each section or scene has one on-camera block, except a section read to a script
    /// (`VideoCutScene.scripted`), whose block is its sponsor read (`scriptedCamera` whose `camera`
    /// names the section) and never an on-camera block. An on-camera block of a section that is
    /// now read to a script becomes its sponsor read in place, keeping its id, title and place,
    /// when the board has no sponsor read for it yet. Existing blocks keep their place in the
    /// user's order, and scripted and other blocks are never moved. A block whose section or scene
    /// is not in `scenes` (a sponsor read's section included) is handled as `vanished` says: kept
    /// and marked missing (restored if it comes back), or removed. The board should pass `.remove`
    /// only when reconciling against a saved outline after the user deleted or merged a section or
    /// replaced the outline, and `.markMissing` otherwise (a cut switched or read without its
    /// outline, an old snapshot).
    ///
    /// New blocks are placed by one of two rules:
    /// - While any block of this shoot still matches, a new one goes right after the block of the
    ///   nearest section before it in the source, else right before the block of the nearest one
    ///   after it, else at the end of the board.
    /// - When none matches (a whole new outline, another cut) but old blocks of this shoot were on
    ///   the board, the new blocks take the old ones' places in order: the first new block where
    ///   the first old one was, the second where the second was, and any beyond after the last.
    ///   Scripted blocks between the old ones stay between the same ordinal neighbours. The match
    ///   is by position only; what the old block was about is not considered.
    ///
    /// Running it again with the same scenes changes nothing.
    public func reconciling(shootId: UUID, cutId: String?, scenes: [VideoCutScene], vanished: VideoVanishedBlocks = .markMissing,
                            makeID: () -> String = { UUID().uuidString }) throws -> VideoReconciliation {
        guard let sourceIndex = footage.firstIndex(where: { $0.shootId == shootId }) else {
            throw CoreError.invalid("Add the shoot to this video before bringing in its footage.")
        }
        try Contract.require(cutId != nil || scenes.allSatisfy { $0.kind == .section }, "Scenes of a cut need the cut’s id.")
        try Contract.require(scenes.allSatisfy { !$0.scripted || $0.kind == .section }, "Only a section of the outline is read to a script.")
        var next = self
        if let cutId { next.footage[sourceIndex].cutId = cutId }
        func key(_ scene: VideoCutScene) -> String {
            scene.scripted ? Self.cameraKey(scene.id)
                : OnCameraSegmentContent(shootId: shootId, kind: scene.kind, cutId: cutId, sceneId: scene.id, sceneTitle: "", takeIds: []).boardKey
        }
        /// The key of a block of this shoot: an on-camera block's, or a sponsor read's.
        func blockKey(_ segment: VideoSegment) -> String? {
            if let block = segment.content.onCamera { return block.shootId == shootId ? block.boardKey : nil }
            if let camera = segment.content.camera { return camera.shootId == shootId ? Self.cameraKey(camera.sectionId) : nil }
            return nil
        }
        /// A sponsor read's content for a scripted section; its script only when the video has it.
        func sponsorRead(_ scene: VideoCutScene) -> ScriptedSegmentContent {
            ScriptedSegmentContent(scriptId: scene.scriptId.flatMap { next.script($0) == nil ? nil : $0 }, overlay: false,
                                   camera: .init(shootId: shootId, sectionId: scene.id))
        }
        var seenKeys = Set<String>()
        let scenes = scenes.filter { seenKeys.insert(key($0)).inserted }
        var claimed: [String: String] = [:] // scene key → block id
        var added: [String] = [], missing: [String] = [], restored: [String] = [], vanishedIds: [String] = [], converted: [String] = []

        // Blocks by their key first; then a plain scene's block may follow its takes to a new key.
        var unmatched: [Int] = []
        for (i, segment) in next.segments.enumerated() {
            guard let blockKey = blockKey(segment) else { continue }
            if seenKeys.contains(blockKey), claimed[blockKey] == nil { claimed[blockKey] = segment.id } else { unmatched.append(i) }
        }
        // A section now read to a script: its on-camera block becomes its sponsor read, when it has none.
        unmatched = unmatched.filter { i in
            guard let block = next.segments[i].content.onCamera, block.kind == .section,
                  let scene = scenes.first(where: { $0.scripted && $0.id == block.sceneId }), claimed[key(scene)] == nil else { return true }
            let id = next.segments[i].id, title = String(scene.title.prefix(200))
            if next.segments[i].title == block.sceneTitle, !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { next.segments[i].title = title }
            let content = sponsorRead(scene)
            next.segments[i].content = .scriptedCamera(content)
            if block.missing { restored.append(id) }
            claimed[key(scene)] = id; converted.append(id)
            return false
        }
        for i in unmatched {
            let id = next.segments[i].id
            if case .scriptedCamera(var content) = next.segments[i].content, var camera = content.camera {
                vanishedIds.append(id)
                guard vanished == .markMissing else { continue }
                if !camera.missing { missing.append(id) }
                camera.missing = true; content.camera = camera
                next.segments[i].content = .scriptedCamera(content)
                continue
            }
            let block = next.segments[i].content.onCamera!, takes = Set(block.takeIds)
            if block.kind == .scene, block.cutId == cutId, !takes.isEmpty,
               let follow = scenes.filter({ $0.kind == .scene && claimed[key($0)] == nil && !takes.isDisjoint(with: $0.takeIds) })
                .max(by: { takes.intersection($0.takeIds).count < takes.intersection($1.takeIds).count }) {
                claimed[key(follow)] = id; continue
            }
            vanishedIds.append(id)
            guard vanished == .markMissing else { continue }
            if !block.missing { missing.append(id) }
            var gone = block; gone.missing = true
            next.segments[i].content = .onCamera(gone)
        }

        // Matched blocks take the current key, title and takes; a sponsor read only comes back.
        for scene in scenes {
            guard let blockId = claimed[key(scene)], let i = next.segments.firstIndex(where: { $0.id == blockId }) else { continue }
            if scene.scripted {
                guard case .scriptedCamera(var content) = next.segments[i].content, var camera = content.camera, camera.missing else { continue }
                restored.append(blockId)
                camera.missing = false; content.camera = camera
                next.segments[i].content = .scriptedCamera(content)
                continue
            }
            let old = next.segments[i].content.onCamera!
            if old.missing { restored.append(blockId) }
            let title = String(scene.title.prefix(200))
            if next.segments[i].title == old.sceneTitle, !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { next.segments[i].title = title }
            next.segments[i].content = .onCamera(OnCameraSegmentContent(shootId: shootId, kind: scene.kind, cutId: cutId, sceneId: scene.id,
                                                                        sceneTitle: title, takeIds: scene.takeIds))
        }

        // New sections, in source order.
        let refill = claimed.isEmpty && !vanishedIds.isEmpty
        var lastAdded: String?
        func index(of id: String?) -> Int? { id.flatMap { id in next.segments.firstIndex { $0.id == id } } }
        for (position, scene) in scenes.enumerated() where claimed[key(scene)] == nil {
            let title = String(scene.title.prefix(200))
            let blockTitle = title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? VideoSegment.defaultTitle : title
            let block = scene.scripted
                ? VideoSegment(id: makeID(), title: blockTitle, content: .scriptedCamera(sponsorRead(scene)))
                : VideoSegment(id: makeID(), title: blockTitle,
                               content: .onCamera(OnCameraSegmentContent(shootId: shootId, kind: scene.kind, cutId: cutId, sceneId: scene.id,
                                                                         sceneTitle: title, takeIds: scene.takeIds)))
            let at: Int
            if refill {
                let slot = added.count < vanishedIds.count ? vanishedIds[added.count] : lastAdded
                at = (index(of: slot) ?? next.segments.count - 1) + 1
            } else {
                let before = scenes[..<position].reversed().lazy.compactMap { index(of: claimed[key($0)]) }.first
                let after = scenes[(position + 1)...].lazy.compactMap { index(of: claimed[key($0)]) }.first
                at = before.map { $0 + 1 } ?? after ?? next.segments.count
            }
            next.segments.insert(block, at: at)
            claimed[key(scene)] = block.id; added.append(block.id); lastAdded = block.id
        }
        if vanished == .remove { next.segments.removeAll { vanishedIds.contains($0.id) } }
        try next.validate()
        return VideoReconciliation(video: next, addedSegmentIds: added, missingSegmentIds: missing,
                                   removedSegmentIds: vanished == .remove ? vanishedIds : [], restoredSegmentIds: restored,
                                   convertedSegmentIds: converted)
    }

    /// Reconcile with the editor's outline: one block per section, cut or not. `cut` is the
    /// sections cut (`session.cutId`) when it is at hand.
    public func reconciling(shootId: UUID, session: EditorAgent.Session, cut: CutAssembly?, vanished: VideoVanishedBlocks = .markMissing,
                            makeID: () -> String = { UUID().uuidString }) throws -> VideoReconciliation {
        try reconciling(shootId: shootId, cutId: cut?.id ?? session.cutId, scenes: VideoCutScene.scenes(in: session, cut: cut),
                        vanished: vanished, makeID: makeID)
    }

    // MARK: Reading the order back

    // MARK: Private

    private func changing(_ change: (inout VideoProject) throws -> Void) throws -> VideoProject {
        var next = self; try change(&next)
        try next.validate(); return next
    }

    /// A sponsor read's identity on the board, beside `OnCameraSegmentContent.boardKey`.
    static func cameraKey(_ sectionId: String) -> String { "camera/\(sectionId)" }
}
