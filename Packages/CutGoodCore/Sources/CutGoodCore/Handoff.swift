import AVFoundation
import Foundation

// The Final Cut handoff document, `cutgood.handoff.v1` (CUTTING_ROOM_PLAN.md §7.1).
// Rational arithmetic happens before this document exists: every time here is
// already an FCPXML string (`N/Ds` or `0s`), so `FCPXMLWriter` is a pure serializer
// Existing combined-project documents remain compatible with the v1 golden pairs in
// `tests/conformance/handoff-v1/`. The optional `takes` extension is written only by
// the Mac exporter; no TypeScript handoff writer exists in this repository.

/// Choices the user makes on the Handoff tab. Kept in the document so "Rewrite for
/// this Mac" regenerates exactly what was exported.
public struct HandoffOptions: Codable, Equatable, Sendable {
    public enum CutPresentation: String, Codable, CaseIterable, Sendable {
        case combinedProject
        case separateTakes
        case preferredTakes
        /// One compound per section (segments sharing a scene title), its parts' takes in the
        /// edit in order; each alternative take beside it as its own compound.
        case sections
        /// The whole video (VIDEO_PROJECT_PHASE5_7.md, "One project"): one compound per block of the
        /// board, and a project whose spine holds each as a `<ref-clip>`, in board order
        /// (`Handoff.makeVideo`).
        case video
        /// The video's segments (2026-10-07): one project per block of the board, flat, in one event, and
        /// no compounds (`Handoff.makeVideo`). An on-camera block's camera clips are its project's main
        /// storyline; a voiceover or a montage is a gap the block's length with its sound underneath (a
        /// voiceover's pieces each connected on its own, a montage's music) and its pictures above (a
        /// montage's in a connected storyline). Sends before it are `video`, still read.
        case segments
        /// A video's reels (SHORTS_PLAN.md §8): one vertical project per reel in the event `Reels`, each
        /// flat on its own timeline, and no compounds (`Handoff.makeReels`).
        case reels
    }
    /// Whether Final Cut gets a sub-role per camera. Whether it creates sub-roles on
    /// import is unverified (plan §10.3); `.dialogue` is the fallback, with the camera
    /// carried as a keyword instead.
    public enum RoleStyle: String, Codable, CaseIterable, Sendable {
        /// `audioRole="dialogue.A-Cam"`.
        case cameraSubrole
        /// `audioRole="dialogue"`.
        case dialogue
    }
    public var roleStyle: RoleStyle
    /// Leave out the event's clips and keywords and write only the project, for when
    /// importing into an event that already holds the files makes duplicates (§7.4).
    public var projectOnly: Bool
    public var eventName: String
    public var projectName: String
    public var cutPresentation: CutPresentation
    /// A square clip in a landscape project is scaled to fill its width (178% in 16:9), as
    /// the creator would do by hand in Final Cut. On unless the shoot turns it off.
    public var fillSquareClips = true
    /// Added to each compound's name (`01 Intro · 2026-09-30 14.05`), so a second send into the same
    /// event names none the same as the first's: Final Cut would otherwise offer to replace the first
    /// send's compounds, changing its project. Nil (and absent from the JSON) for none. The reels' send
    /// adds it to each reel's project name instead (`Lounge reel 2026-10-02 14.40`), for the same reason.
    public var compoundSuffix: String?
    /// The reels' send only: how a reel's captions reach Final Cut. Nil (and absent from the JSON) for
    /// any other send.
    public var reelCaptions: ReelCaptionsInFinalCut?
    public init(roleStyle: RoleStyle = .cameraSubrole, projectOnly: Bool = false, eventName: String, projectName: String,
                cutPresentation: CutPresentation = .combinedProject) {
        self.roleStyle = roleStyle; self.projectOnly = projectOnly; self.eventName = eventName; self.projectName = projectName
        self.cutPresentation = cutPresentation
    }
    /// The event is named after the shoot with a `(CutGood)` suffix, so choosing an
    /// existing event on import lands the clips there and a new event is obviously ours.
    public init(shootName: String, roleStyle: RoleStyle = .cameraSubrole, projectOnly: Bool = false,
                cutPresentation: CutPresentation = .combinedProject) {
        self.init(roleStyle: roleStyle, projectOnly: projectOnly, eventName: "\(shootName) (CutGood)",
                  projectName: "\(shootName) rough cut (CutGood)", cutPresentation: cutPresentation)
    }
    private enum CodingKeys: String, CodingKey { case roleStyle, projectOnly, eventName, projectName, cutPresentation, fillSquareClips, compoundSuffix, reelCaptions }
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        roleStyle = try values.decode(RoleStyle.self, forKey: .roleStyle)
        projectOnly = try values.decode(Bool.self, forKey: .projectOnly)
        eventName = try values.decode(String.self, forKey: .eventName)
        projectName = try values.decode(String.self, forKey: .projectName)
        cutPresentation = try values.decodeIfPresent(CutPresentation.self, forKey: .cutPresentation) ?? .combinedProject
        fillSquareClips = try values.decodeIfPresent(Bool.self, forKey: .fillSquareClips) ?? true
        compoundSuffix = try values.decodeIfPresent(String.self, forKey: .compoundSuffix)
        reelCaptions = try values.decodeIfPresent(ReelCaptionsInFinalCut.self, forKey: .reelCaptions)
    }
    /// The `audioRole` for a clip from `camera`. A `.` would start a further sub-role
    /// level, so it becomes `-`.
    public func audioRole(camera: String) -> String {
        let name = camera.replacingOccurrences(of: ".", with: "-").split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return roleStyle == .dialogue || name.isEmpty ? "dialogue" : "dialogue.\(name)"
    }
}

/// How an asset-clip's timecode is shown. Drop-frame only when the camera wrote it so.
public enum HandoffTimecodeFormat: String, Codable, Sendable {
    case ndf = "NDF", df = "DF"
}

/// A `<format>` resource. `name` is present only for a Final Cut preset.
public struct HandoffFormat: Codable, Equatable, Sendable {
    public var id: String
    public var width: Int
    public var height: Int
    /// One frame, e.g. `1001/30000s`; nil for a still's format (`FFVideoFormatRateUndefined`), which has none.
    public var frameDuration: String?
    public var name: String?
    /// On the sequence's format, so Final Cut does not pick the project's colour space itself, and on
    /// an HDR file's format (`Handoff.conformingHDR`). Other clip formats leave it out (Rec. 709).
    public var colorSpace: String?
    /// Rec. 709 SDR, the space most cameras record in; HDR clips get Final Cut's standard tone mapping.
    public static let rec709 = "1-1-1 (Rec. 709)"
    public init(id: String, width: Int, height: Int, frameDuration: String?, name: String? = nil, colorSpace: String? = nil) {
        self.id = id; self.width = width; self.height = height; self.frameDuration = frameDuration; self.name = name; self.colorSpace = colorSpace
    }
    /// A format for `rate` at this size, named when Final Cut has a preset for it.
    public init(id: String, width: Int, height: Int, rate: RationalRate, colorSpace: String? = nil) {
        self.init(id: id, width: width, height: height, frameDuration: FrameRate.frameDurationString(rate),
                  name: FrameRate.standardFormatName(width: width, height: height, rate: rate), colorSpace: colorSpace)
    }
    /// A still picture's format: its size, no frame rate, as Final Cut writes one.
    public static let stillName = "FFVideoFormatRateUndefined"
    public static func still(id: String, width: Int, height: Int) -> HandoffFormat {
        HandoffFormat(id: id, width: width, height: height, frameDuration: nil, name: stillName)
    }
}

/// An `<effect>` resource: a stock Final Cut title an overlay placeholder is made of.
public struct HandoffEffect: Codable, Equatable, Sendable {
    public var id: String
    public var name: String
    public var uid: String
    public init(id: String, name: String, uid: String) { self.id = id; self.name = name; self.uid = uid }
    /// Basic Title, for an overlay placeholder.
    public static func basicTitle(id: String) -> HandoffEffect {
        HandoffEffect(id: id, name: "Basic Title", uid: ".../Titles.localized/Bumper:Opener.localized/Basic Title.localized/Basic Title.moti")
    }
    public static let greenScreenKeyerName = "Green Screen Keyer"
    /// Final Cut's own Keyer (Effects › Keying › Keyer), for a clip with a colour keyed out of it (a green-screen meme),
    /// with the name and uid Simon's own Final Cut exports write for it (JetstarJapan, 2026-08). Final Cut keeps its
    /// settings in an archived blob of its own, so it goes bare: the Keyer finds the screen's colour itself.
    public static func greenScreenKeyer(id: String) -> HandoffEffect {
        HandoffEffect(id: id, name: greenScreenKeyerName, uid: "FxPlug:41122549-B8A6-470E-94DA-211294D20B62")
    }
}

/// A video effect on a clip (`<filter-video>`) of an `<effect>` resource, with its parameters.
public struct HandoffFilter: Codable, Equatable, Sendable {
    /// A parameter, named and keyed as Final Cut's own export writes it: Final Cut finds a Motion
    /// effect's parameter by its `key`, and ignores one given only by name (tried 2026-10-02).
    public struct Param: Codable, Equatable, Sendable {
        public var name: String
        public var key: String?
        public var value: String
    }
    /// The effect's id.
    public var ref: String
    public var name: String
    public var params: [Param]
    public init(ref: String, name: String, params: [Param] = []) { self.ref = ref; self.name = name; self.params = params }

    /// Final Cut's Keyer on a clip, bare (`HandoffEffect.greenScreenKeyer`).
    public static func greenScreenKeyer(ref: String) -> HandoffFilter {
        HandoffFilter(ref: ref, name: HandoffEffect.greenScreenKeyerName)
    }
}

/// Where a picture sits on the frame, as Final Cut's own adjustments, so it stays adjustable there
/// (a reel's framing, `ReelFinalCut`). The units, measured by importing into Final Cut 12.3 on a
/// 1080×1920 project (2026-10-02):
///
/// - `conform`: how Final Cut first fits the picture to the project (`adjust-conform`): `fit` (its
///   default) shows all of it, `fill` covers the frame.
/// - `scale`: on top of that, both axes (`1.2` showed 120%).
/// - `position`: `x y` in hundredths of the project's height, from its centre, y up (`50 0` showed
///   X 960 px on a 1920-high frame; `-20 10` showed −384 px, 192 px).
/// - `trim`: what is hidden at each edge (`adjust-crop mode="trim"`), in hundredths of the picture's
///   own height for every edge, left and right too; the picture stays where it is.
public struct HandoffTransform: Codable, Equatable, Sendable {
    public enum Conform: String, Codable, Sendable { case fit, fill }
    public struct Trim: Codable, Equatable, Sendable {
        public var left: String
        public var top: String
        public var right: String
        public var bottom: String
        public init(left: String, top: String, right: String, bottom: String) { self.left = left; self.top = top; self.right = right; self.bottom = bottom }
    }
    /// Nil (and absent from the JSON): Final Cut's default, fit.
    public var conform: Conform?
    /// Nil: centred.
    public var position: String?
    /// Nil: 100%.
    public var scale: String?
    /// The point of it that sits at `position` (`adjust-transform anchor`), `x y` in the same units, in its own
    /// frame before it is scaled or turned. Nil: its centre.
    public var anchor: String?
    /// Nil: nothing hidden.
    public var trim: Trim?
    /// Its width and height scales ("-1.2 1.2" mirrored), when they differ; wins over `scale`. Nil: `scale` both ways.
    public var scaleXY: String?
    /// Degrees, anticlockwise as Final Cut turns. Nil: upright.
    public var rotation: String?
    /// How solid it is (`adjust-blend`'s amount, 0 to 1). Nil: solid.
    public var opacity: String?
    /// How these change as it plays: keyframes in the clip's own time. Nil: they hold.
    public var keyframes: HandoffKeyframes?
    public init(conform: Conform? = nil, position: String? = nil, scale: String? = nil, trim: Trim? = nil, scaleXY: String? = nil,
                rotation: String? = nil, opacity: String? = nil, keyframes: HandoffKeyframes? = nil) {
        self.conform = conform; self.position = position; self.scale = scale; self.trim = trim
        self.scaleXY = scaleXY; self.rotation = rotation; self.opacity = opacity; self.keyframes = keyframes
    }
    /// Nothing to write: Final Cut's defaults.
    public var isEmpty: Bool {
        conform == nil && position == nil && anchor == nil && scale == nil && trim == nil && scaleXY == nil && rotation == nil && opacity == nil
            && (keyframes?.isEmpty ?? true)
    }
    /// What `adjust-transform`'s scale attribute says: both ways, or `scaleXY`.
    var scaleAttribute: String? { scaleXY ?? scale.map { "\($0) \($0)" } }
}

/// A picture's adjustments changing as it plays (a move): each parameter's keyframes, as Final Cut writes them inside
/// the adjustment's `param`. Times are in the clip's own time, from its `start`. Nil or empty: that one holds.
public struct HandoffKeyframes: Codable, Equatable, Sendable {
    /// `adjust-transform`'s, values "x y".
    public var position: [HandoffKeyframe]?
    public var scale: [HandoffKeyframe]?
    public var rotation: [HandoffKeyframe]?
    /// `adjust-crop`'s trim-rect edges.
    public var trimLeft: [HandoffKeyframe]?
    public var trimTop: [HandoffKeyframe]?
    public var trimRight: [HandoffKeyframe]?
    public var trimBottom: [HandoffKeyframe]?
    /// `adjust-blend`'s amount.
    public var opacity: [HandoffKeyframe]?
    public init(position: [HandoffKeyframe]? = nil, scale: [HandoffKeyframe]? = nil, rotation: [HandoffKeyframe]? = nil,
                trimLeft: [HandoffKeyframe]? = nil, trimTop: [HandoffKeyframe]? = nil, trimRight: [HandoffKeyframe]? = nil,
                trimBottom: [HandoffKeyframe]? = nil, opacity: [HandoffKeyframe]? = nil) {
        self.position = position; self.scale = scale; self.rotation = rotation; self.trimLeft = trimLeft; self.trimTop = trimTop
        self.trimRight = trimRight; self.trimBottom = trimBottom; self.opacity = opacity
    }
    public var isEmpty: Bool { [position, scale, rotation, trimLeft, trimTop, trimRight, trimBottom, opacity].allSatisfy { $0?.isEmpty ?? true } }
    var transforms: Bool { [position, scale, rotation].contains { !($0?.isEmpty ?? true) } }
    var trims: Bool { [trimLeft, trimTop, trimRight, trimBottom].contains { !($0?.isEmpty ?? true) } }
}

/// One keyframe: when (in the clip's own time), the value there, and how it moves on (`interp`: linear, ease, easeIn,
/// easeOut; `curve`: linear or smooth). Nil leaves them to the DTD's defaults.
public struct HandoffKeyframe: Codable, Equatable, Sendable {
    public var time: String
    public var value: String
    public var interp: String?
    public var curve: String?
    public init(time: String, value: String, interp: String? = nil, curve: String? = nil) {
        self.time = time; self.value = value; self.interp = interp; self.curve = curve
    }
}

/// A title's or caption's text style (`<text-style>`); nil fields are left out.
public struct HandoffTextStyle: Codable, Equatable, Sendable {
    public var font: String
    public var fontSize: String
    public var fontFace: String?
    public var fontColor: String
    public var backgroundColor: String?
    public var strokeColor: String?
    public var strokeWidth: String?
    public var alignment: String?
    /// A soft shadow under the text (`shadowColor` "0 0 0 0.6", `shadowOffset` distance and angle "6 315",
    /// `shadowBlurRadius`); nil (and absent) for none. CutGood Next's on-screen titles have one.
    public var shadowColor: String?
    public var shadowOffset: String?
    public var shadowBlurRadius: String?
    public init(font: String, fontSize: String, fontFace: String? = nil, fontColor: String = "1 1 1 1", backgroundColor: String? = nil,
                strokeColor: String? = nil, strokeWidth: String? = nil, alignment: String? = nil,
                shadowColor: String? = nil, shadowOffset: String? = nil, shadowBlurRadius: String? = nil) {
        self.font = font; self.fontSize = fontSize; self.fontFace = fontFace; self.fontColor = fontColor; self.backgroundColor = backgroundColor
        self.strokeColor = strokeColor; self.strokeWidth = strokeWidth; self.alignment = alignment
        self.shadowColor = shadowColor; self.shadowOffset = shadowOffset; self.shadowBlurRadius = shadowBlurRadius
    }
    /// An overlay placeholder's: Helvetica Neue 60, white, centred.
    public static let placeholder = HandoffTextStyle(font: "Helvetica Neue", fontSize: "60", alignment: "center")
    /// A caption's, as Final Cut writes an iTT caption: its system font, white on black.
    public static let caption = HandoffTextStyle(font: ".AppleSystemUIFont", fontSize: "13", fontFace: "Regular", backgroundColor: "0 0 0 1")
}

/// A stretch of a title's text in a style of its own (`<text-style ref>` inside `<text>`), its style's id unique in
/// the document.
public struct HandoffTextRun: Codable, Equatable, Sendable {
    public var text: String
    public var styleId: String
    public var style: HandoffTextStyle
    public init(text: String, styleId: String, style: HandoffTextStyle) { self.text = text; self.styleId = styleId; self.style = style }
}

/// A keyword range on a clip, in the clip's own (source, absolute timecode) time.
public struct HandoffKeyword: Codable, Equatable, Sendable {
    public var start: String
    public var duration: String
    public var value: String
    public init(start: String, duration: String, value: String) { self.start = start; self.duration = duration; self.value = value }
}

/// A folder in the event's sidebar holding keyword collections (`<collection-folder>`), so the
/// browser reads as a few folders, Segments, Kind, Story, Subject and Camera, rather than one long
/// list. Each keyword is in one folder at most; a keyword in none stays at the event's top level.
public struct HandoffCollectionFolder: Codable, Equatable, Sendable {
    public var name: String
    /// The keyword collections in it, in sidebar order.
    public var keywords: [String]
    public init(name: String, keywords: [String]) { self.name = name; self.keywords = keywords }
}

/// A marker on a clip, in the clip's own time. Duration is one frame.
public struct HandoffMarker: Codable, Equatable, Sendable {
    public var start: String
    public var duration: String
    public var value: String
    public var note: String?
    /// Final Cut's to-do marker (red until ticked): `"0"`; nil for a plain marker. Absent in older documents.
    public var completed: String?
    public init(start: String, duration: String, value: String, note: String? = nil, completed: String? = nil) {
        self.start = start; self.duration = duration; self.value = value; self.note = note; self.completed = completed
    }
}

/// One camera file, or one rendered voiceover: an `<asset>` resource and, unless the handoff
/// is project-only, one full-length `<asset-clip>` in the event carrying the keywords and markers.
public struct HandoffAsset: Codable, Equatable, Sendable {
    public var id: String
    public var name: String
    /// Absolute, percent-encoded `file:///…` URI. Written on `<media-rep>`, never on `<asset>`.
    public var src: String
    /// Nil for an audio-only file (a voiceover): it has no picture, so no `<format>`, and the
    /// attribute is left out, as `PlacementFCPXML` writes its voiceover.
    public var formatId: String?
    /// The embedded start timecode on the file's grid, `0s` without timecode. An audio-only
    /// asset has no grid of its own and starts at `0s`.
    public var start: String
    public var duration: String
    public var hasVideo: Bool
    public var hasAudio: Bool
    /// From the probe; nil when the clip has no audio.
    public var audioSources: Int?
    public var audioChannels: Int?
    /// Final Cut's label (`48k`); nil when there is no audio or no label for the rate.
    public var audioRate: String?
    public var tcFormat: HandoffTimecodeFormat
    /// Nil for a clip without audio.
    public var audioRole: String?
    /// The shoot clip this came from, for notes and relinking; `voiceover:<segment id>/<recording
    /// id>` for a voiceover's recording (`HandoffVoiceover`). Not written to FCPXML.
    public var clipId: String
    public var fingerprint: String
    public var relativePath: String
    public var volumeUUID: String?
    public var keywords: [HandoffKeyword]
    public var markers: [HandoffMarker]
    /// The event clip's `<note>`: what Codex saw in it (`FootageKeywords.description`). Absent
    /// in documents written before notes existed.
    public var note: String?
    /// Its picture's HDR curve, found in the file when the export is written (`Handoff.conformingHDR`);
    /// nil (and absent) for standard range or no picture.
    public var hdr: HandoffHDR?
    public init(id: String, name: String, src: String, formatId: String?, start: String, duration: String, hasVideo: Bool = true,
                hasAudio: Bool, audioSources: Int? = nil, audioChannels: Int? = nil, audioRate: String? = nil,
                tcFormat: HandoffTimecodeFormat = .ndf, audioRole: String? = nil, clipId: String, fingerprint: String,
                relativePath: String, volumeUUID: String? = nil, keywords: [HandoffKeyword] = [], markers: [HandoffMarker] = [],
                note: String? = nil) {
        self.id = id; self.name = name; self.src = src; self.formatId = formatId; self.start = start; self.duration = duration
        self.hasVideo = hasVideo; self.hasAudio = hasAudio; self.audioSources = audioSources; self.audioChannels = audioChannels
        self.audioRate = audioRate; self.tcFormat = tcFormat; self.audioRole = audioRole; self.clipId = clipId
        self.fingerprint = fingerprint; self.relativePath = relativePath; self.volumeUUID = volumeUUID
        self.keywords = keywords; self.markers = markers; self.note = note
    }
    /// A voiceover's recording rather than a camera file: there is no shoot clip to check it
    /// against, and its `relativePath` is from the shoot's root (see `HandoffVoiceover`).
    public var isVoiceover: Bool { clipId.hasPrefix(HandoffVoiceover.clipIdPrefix) }
    /// A made animation copied into the shoot's exports (`HandoffOverlayItem.animationClipIdPrefix`):
    /// like a recording, its `relativePath` is from the shoot's root.
    public var isAnimation: Bool { clipId.hasPrefix(HandoffOverlayItem.animationClipIdPrefix) }
    /// A still picture: a video asset without a length, as Final Cut writes one. It has no event clip.
    public var isStill: Bool { hasVideo && !hasAudio && duration == "0s" }
}

/// An item connected to a spine clip, above it (`lane` 1, 2, …): a clip of an asset, a still
/// (`<video>`), or a title. `offset` is in the parent clip's own time, where the item begins; `start`
/// is in the item's own media (`0s` for a still or a title); `duration` is on the sequence's grid.
public struct HandoffConnected: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable {
        /// `<asset-clip>`: found footage, or a made animation.
        case clip
        /// `<video>`: a still picture.
        case still
        /// `<title>` of an effect: an overlay placeholder, its text written in it.
        case title
        /// `<caption>`: a line of a reel's captions in Final Cut's caption lane, its text written in it,
        /// on `role` (`iTT?captionFormat=ITT.en`). No `ref`, picture, sound or markers.
        case caption
    }
    public var kind: Kind
    /// An asset's id, or for a title its effect's.
    public var ref: String
    public var lane: Int
    public var offset: String
    public var name: String
    public var start: String
    public var duration: String
    /// A clip's asset's format; nil for a still or a title.
    public var formatId: String?
    /// Written on a clip (`NDF`); nil for a still or a title.
    public var tcFormat: HandoffTimecodeFormat?
    public var audioRole: String?
    /// A title's text, and its text style's id (unique in the document).
    public var text: String?
    public var textStyleId: String?
    /// In the item's own time.
    public var markers: [HandoffMarker]
    /// Its sound's level (`adjust-volume`'s amount, `-96dB`); nil (and absent from the JSON) for 0 dB.
    public var volume: String?
    /// Editable clip gain in the clip’s own time.
    public var volumeKeyframe: HandoffKeyframe?
    /// A linear fade to silence over its last this long, ending at its end; nil (and absent) for none.
    /// A montage's music has one (one second, `MontageCompound.musicFadeOutUs`).
    public var fadeIn: String?
    public var fadeOut: String?
    /// Final Cut's `adjust-transform` scale, both axes (`0.85`), once the picture is fitted into the
    /// frame; nil (and absent) for 100%. Every overlay item has one (`OverlayScale`).
    public var scale: String?
    /// Where its picture sits on a reel's frame (`HandoffTransform`); nil (and absent) for none. Never
    /// with `scale`, which it replaces.
    public var transform: HandoffTransform?
    /// Video effects on it (a reel's blurred background); nil (and absent) for none.
    public var filters: [HandoffFilter]?
    /// A clip played faster or slower (`<timeMap>`): each point a time in the clip and the time in its
    /// file played then, straight lines between; nil (and absent) for its own speed. A made animation
    /// sped up to fill its clip has two: the clip's start on the file's, its end on the file's end.
    public var timeMap: [HandoffTimePoint]?
    /// A clip's picture only (`srcEnable="video"`): the second copy of a reel's blurred part, whose
    /// sound the first already plays. Nil (and absent) for both.
    public var videoOnly: Bool?
    /// A sound lane uses only a movie’s audio in Final Cut.
    public var audioOnly: Bool?
    /// Off in Final Cut (`enabled="0"`): there, greyed, silent, its level kept, turned back on with V. Nil (and
    /// absent): on. A sound file's clip under the mix as heard (`MixAsHeard` in apps/next).
    public var enabled: Bool?
    /// Its sound turned off in Final Cut, its picture still on: `<audio-channel-source srcCh="1, 2" enabled="0">` over
    /// its file's channels 1 to this (all of them: the asset's `audioChannels`), as Final Cut writes a disabled
    /// component under Clip ▸ Expand Audio Components. Its level, fades and keyframes stay, so turning the component
    /// back on (V) plays it as it was. Nil (and absent): its sound on. A movie's clip under the mix as heard.
    public var audioOffChannels: Int?
    /// A title's or caption's own text style; nil (and absent): a placeholder's, or a caption's.
    public var textStyle: HandoffTextStyle?
    /// A title whose words aren't all in one style (CutGood Next's highlight word, a lower third's smaller second
    /// line): its text as runs, each in its own style, in place of `text`'s one style. Nil (and absent) for one style.
    public var textRuns: [HandoffTextRun]?
    /// A still's slow push-in (Final Cut's own Ken Burns, `adjust-crop mode="pan"`): from the whole picture to
    /// this rect over the clip, in hundredths of the picture's height hidden at each edge (`stillPushIn`). Nil
    /// (and absent) for none.
    public var pushIn: HandoffTransform.Trim?
    /// An overlay still's slow zoom (Simon, 10 October 2026): its size from `from` to `to` over the clip, as two
    /// keyframes of its scale, in place of `scale`; stills take turns pushing in and pulling out (`stillZoom`). Nil
    /// (and absent) for none.
    public var zoom: HandoffZoom?
    /// A caption's role (`iTT?captionFormat=ITT.en`) and where its text sits (`top`, `bottom`).
    public var role: String?
    public var placement: String?
    /// A clip of an HDR file: Final Cut's automatic Color Conform to the project's standard range
    /// (`Handoff.conformingHDR`). Nil (and absent) for anything else.
    public var colorConform: HandoffHDR?
    public init(kind: Kind, ref: String, lane: Int, offset: String, name: String, start: String = "0s", duration: String, formatId: String? = nil,
                tcFormat: HandoffTimecodeFormat? = nil, audioRole: String? = nil, text: String? = nil, textStyleId: String? = nil, markers: [HandoffMarker] = []) {
        self.kind = kind; self.ref = ref; self.lane = lane; self.offset = offset; self.name = name; self.start = start; self.duration = duration
        self.formatId = formatId; self.tcFormat = tcFormat; self.audioRole = audioRole; self.text = text; self.textStyleId = textStyleId; self.markers = markers
    }
}

extension HandoffConnected {
    /// How far a placed still pushes in over its clip: 8% (the preview's `OverlayPushIn.amount`).
    public static let pushInAmount = 0.08

    /// An overlay still's slow zoom around its size: from 3 points under to 1 over (82% to 86% at the standard 85%),
    /// or back the other way when it pulls out. The overlay's stills take turns, so one pushing in is followed by one
    /// pulling out.
    public static func stillZoom(scale: Double, pushIn: Bool) -> HandoffZoom {
        let small = OverlayScale.rounded(max(0.05, scale - 0.03)), big = OverlayScale.rounded(scale + 0.01)
        return pushIn ? HandoffZoom(from: small, to: big) : HandoffZoom(from: big, to: small)
    }

    /// The push-in's end rect for a `width`×`height` still: the same share hidden at each edge, so the picture
    /// keeps its shape (`pushInAmount` in all, half at each side), in hundredths of its height.
    public static func stillPushIn(width: Int, height: Int) -> HandoffTransform.Trim {
        let aspect = width > 0 && height > 0 ? Double(width) / Double(height) : 16.0 / 9.0
        let side = pushInAmount * 100 / 2
        func text(_ value: Double) -> String { String(format: "%.2f", value) }
        return HandoffTransform.Trim(left: text(side * aspect), top: text(side), right: text(side * aspect), bottom: text(side))
    }
}

/// A point of a clip's `timeMap`: `time` in the clip (as its `start` and `duration` count), `value` the
/// time in its file shown then.
public struct HandoffTimePoint: Codable, Equatable, Sendable {
    public var time: String
    public var value: String
    public init(time: String, value: String) { self.time = time; self.value = value }
}

/// One `<asset-clip>` on the project's spine. Its name and `tcFormat` come from the asset.
public struct HandoffSpineClip: Codable, Equatable, Sendable {
    public var assetId: String
    /// On the sequence grid.
    public var offset: String
    /// On the asset's grid, absolute: asset start plus the kept range's start. An audio-only
    /// asset has no frame grid: its clips start on the sample (`HandoffPlanning.voiceoverPiece`).
    public var start: String
    /// On the sequence grid.
    public var duration: String
    /// The asset's; nil for an audio-only asset.
    public var formatId: String?
    public var audioRole: String?
    public var keywords: [HandoffKeyword]
    public var markers: [HandoffMarker]
    /// Final Cut's `adjust-transform` scale, e.g. `1.7778` for a square clip filling 16:9; nil leaves it at 100%.
    public var scale: String?
    /// How long its sound fades in at its start and out at its end (`adjust-volume`'s fade
    /// handles); nil for none. Only a voiceover's pieces have them, where one joins the next.
    public var fadeIn: String?
    public var fadeOut: String?
    /// Items connected above it, in order; nil (and absent from the JSON) for none. A voiceover's
    /// pieces in the sections export have them, a compound's ref-clip in the video's (its overlay), and
    /// a montage's first clip its music, underneath (lane −1).
    public var connected: [HandoffConnected]?
    /// Its sound's level (`adjust-volume`'s amount, `-96dB`); nil (and absent from the JSON) for 0 dB.
    /// A montage's clips have their own sound turned down under the music.
    public var volume: String?
    /// Editable clip gain in the clip’s own time.
    public var volumeKeyframe: HandoffKeyframe?
    /// A gap's name in the timeline; nil (and absent from the JSON) for anything else.
    public var gapName: String?
    /// Where its picture sits on a reel's frame (`HandoffTransform`); nil (and absent) for none. Never
    /// with `scale`, which it replaces.
    public var transform: HandoffTransform?
    /// Video effects on it (a reel's blurred background); nil (and absent) for none.
    public var filters: [HandoffFilter]?
    /// A clip of an HDR file: Final Cut's automatic Color Conform to the project's standard range
    /// (`Handoff.conformingHDR`). Nil (and absent) for anything else.
    public var colorConform: HandoffHDR?
    /// Connected storylines (`<spine lane="…">`) hanging off it, after its connected items; nil (and
    /// absent from the JSON) for none. Only a gap has them: a segment's voiceover pieces or a montage's
    /// clips, back to back as they would be on a spine, so they move together in Final Cut, or written
    /// one by one (`HandoffStoryline.loose`) so each moves on its own.
    public var storylines: [HandoffStoryline]?
    /// Played faster or slower (`<timeMap>`), as a connected clip's (`HandoffConnected.timeMap`): each
    /// point a time in the clip, as its `start` and `duration` count, and the time in its file played
    /// then, straight lines between. Nil (and absent from the JSON) for its own speed. CutGood Next's
    /// spine clips with a speed have one (apps/next, `TimelineFCPXML`); today's sends never do.
    public var timeMap: [HandoffTimePoint]?
    /// Off in Final Cut (`enabled="0"`), as `HandoffConnected.enabled`. Nil (and absent): on.
    public var enabled: Bool?
    /// Its sound alone off in Final Cut, as `HandoffConnected.audioOffChannels`. Nil (and absent): on.
    public var audioOffChannels: Int?
    /// What it is. Nil (and absent from the JSON): an `<asset-clip>` of the asset `assetId`.
    public var kind: Kind?
    public enum Kind: String, Codable, Sendable {
        /// A `<ref-clip>` of the compound (`HandoffTake`) whose id is in `assetId`: a block's compound on
        /// the video's project, or the inner compound its overlay is connected to. It starts on a whole
        /// frame of the compound, so what is connected to it sits on frames both in its own time and in
        /// the sequence's (`Handoff.makeVideo`). No format, role, scale or fades.
        case refClip = "ref-clip"
        /// A `<gap>`, whole frames long: holds a montage pick's place when its clip is missing or
        /// shorter than its beats, so every later cut stays on its beat. No asset (`assetId` empty),
        /// format, role, scale, volume or fades; it may carry markers and connected items.
        case gap
    }
    public var isRefClip: Bool { kind == .refClip }
    public var isGap: Bool { kind == .gap }
    /// A `<gap>` named `name`, `duration` long, at `offset`.
    public static func gap(offset: String, duration: String, name: String) -> HandoffSpineClip {
        var clip = HandoffSpineClip(assetId: "", offset: offset, start: "0s", duration: duration, formatId: nil)
        clip.kind = .gap
        clip.gapName = name
        return clip
    }
    public init(assetId: String, offset: String, start: String, duration: String, formatId: String?, audioRole: String? = nil,
                keywords: [HandoffKeyword] = [], markers: [HandoffMarker] = []) {
        self.assetId = assetId; self.offset = offset; self.start = start; self.duration = duration; self.formatId = formatId
        self.audioRole = audioRole; self.keywords = keywords; self.markers = markers
    }
}

/// A connected storyline: a `<spine>` in a lane of its parent, from `offset` in the parent's time,
/// holding clips back to back from its own time 0 as a sequence's spine does (offsets from `0s`).
public struct HandoffStoryline: Codable, Equatable, Sendable {
    public var lane: Int
    public var offset: String
    public var name: String?
    public var spine: [HandoffSpineClip]
    /// Written as its clips connected one by one in its lane, each where it would sit in the storyline,
    /// rather than as a `<spine>`: so each moves on its own in Final Cut and nothing ripples. Its gaps
    /// are left out. A segment's voiceover pieces. Nil (and absent): a storyline.
    public var loose: Bool?
    public init(lane: Int, offset: String, name: String? = nil, spine: [HandoffSpineClip], loose: Bool? = nil) {
        self.lane = lane; self.offset = offset; self.name = name; self.spine = spine; self.loose = loose
    }
}

/// An HDR picture's curve: an iPhone's HLG, or PQ (HDR10, Dolby Vision's base). The projects are
/// standard range (Rec. 709), so Final Cut tone maps a clip of one with its Color Conform, set to
/// Automatic as it sets a clip it imports itself (`adjust-colorConform`, FCPXML 1.11). Without it an
/// imported clip's conform is None and its picture comes out washed out and too bright.
public enum HandoffHDR: String, Codable, Sendable {
    case hlg, pq

    /// The curve of the file's picture, from its first video track's format; nil for standard range,
    /// no picture, or a file that can't be read.
    public static func of(_ url: URL) -> HandoffHDR? {
        let asset = AVURLAsset(url: url)
        for track in asset.tracks(withMediaType: .video) {
            for description in track.formatDescriptions {
                let extensions = (CMFormatDescriptionGetExtensions(description as! CMFormatDescription) as NSDictionary?) ?? NSDictionary()
                let transfer = extensions[kCMFormatDescriptionExtension_TransferFunction] as? String ?? ""
                if transfer.contains("HLG") { return .hlg }
                if transfer.contains("2084") { return .pq }
            }
        }
        return nil
    }

    /// Final Cut's conversion for it into a standard-range project.
    public var conformType: String { self == .hlg ? "conformHLGtoSDR" : "conformPQtoSDR" }

    /// Its colour space as Final Cut writes it on the file's format.
    public var colorSpace: String { self == .hlg ? "9-18-9 (Rec. 2020 HLG)" : "9-16-9 (Rec. 2020 PQ)" }
}

extension Handoff {
    /// The document with its HDR files found (`HandoffHDR.of`, each video file read once) and every
    /// clip of one, on a spine, in a storyline or connected, set to conform to standard range.
    /// `FCPXMLWriter.write` does this; `probe` is for tests.
    public func conformingHDR(_ probe: (URL) -> HandoffHDR? = HandoffHDR.of) -> Handoff {
        var copy = self, found: [String: HandoffHDR] = [:]
        for index in copy.assets.indices where copy.assets[index].hasVideo && !copy.assets[index].isStill {
            guard let url = URL(string: copy.assets[index].src), url.isFileURL else { continue }
            copy.assets[index].hdr = probe(url)
            if let hdr = copy.assets[index].hdr { found[copy.assets[index].id] = hdr }
        }
        guard !found.isEmpty else { return copy }
        // Final Cut takes a clip's colour from its format, not the file: without its HDR space there
        // it reads the file as Rec. 709 and the conform does nothing. Each HDR file gets a copy of its
        // format saying so, as Final Cut's own exports do, and its clips name that copy.
        var hdrFormat: [String: String] = [:]
        for index in copy.assets.indices {
            guard let hdr = copy.assets[index].hdr, let formatId = copy.assets[index].formatId,
                  var format = copy.formats.first(where: { $0.id == formatId }) else { continue }
            format.id = "\(formatId)-\(hdr.rawValue)"
            format.colorSpace = hdr.colorSpace
            if !copy.formats.contains(where: { $0.id == format.id }) { copy.formats.append(format) }
            copy.assets[index].formatId = format.id
            hdrFormat[copy.assets[index].id] = format.id
        }
        func mark(_ spine: inout [HandoffSpineClip]) {
            for index in spine.indices {
                if spine[index].kind == nil {
                    spine[index].colorConform = found[spine[index].assetId]
                    if let format = hdrFormat[spine[index].assetId] { spine[index].formatId = format }
                }
                if var connected = spine[index].connected {
                    for item in connected.indices where connected[item].kind == .clip {
                        connected[item].colorConform = found[connected[item].ref]
                        if let format = hdrFormat[connected[item].ref] { connected[item].formatId = format }
                    }
                    spine[index].connected = connected
                }
                if var storylines = spine[index].storylines {
                    for line in storylines.indices { mark(&storylines[line].spine) }
                    spine[index].storylines = storylines
                }
            }
        }
        if copy.sequence != nil { mark(&copy.sequence!.spine) }
        for index in copy.takes.indices { mark(&copy.takes[index].sequence.spine) }
        if var projects = copy.projects {
            for index in projects.indices { mark(&projects[index].sequence.spine) }
            copy.projects = projects
        }
        return copy
    }
}

/// The project's `<sequence>`.
public struct HandoffSequence: Codable, Equatable, Sendable {
    public var formatId: String
    public var tcStart: String
    public var tcFormat: HandoffTimecodeFormat
    public var audioLayout: String
    public var audioRate: String
    public var spine: [HandoffSpineClip]
    public init(formatId: String, tcStart: String = "0s", tcFormat: HandoffTimecodeFormat = .ndf, audioLayout: String = "stereo",
                audioRate: String = "48k", spine: [HandoffSpineClip]) {
        self.formatId = formatId; self.tcStart = tcStart; self.tcFormat = tcFormat; self.audioLayout = audioLayout
        self.audioRate = audioRate; self.spine = spine
    }
}

/// One more `<project>` in the event, after the document's `sequence`: a reel of the reels' send
/// (`Handoff.makeReels`), each with its own name.
public struct HandoffProject: Codable, Equatable, Sendable {
    public var name: String
    public var sequence: HandoffSequence
    public init(name: String, sequence: HandoffSequence) { self.name = name; self.sequence = sequence }
}

/// An independently editable browser compound clip, one per cleaned take.
public struct HandoffTake: Codable, Equatable, Sendable {
    public var id: String
    public var segmentId: String
    public var name: String
    public var sequence: HandoffSequence
    /// Held only inside another compound (a block's cut, under its overlay: `Handoff.makeVideo`), so it
    /// gets no clip of its own in the event. Nil (and absent from the JSON) otherwise.
    public var nested: Bool?
    public init(id: String, segmentId: String, name: String, sequence: HandoffSequence) {
        self.id = id; self.segmentId = segmentId; self.name = name; self.sequence = sequence
    }
    /// Its length: its spine's clips back to back.
    public var duration: RationalTime {
        sequence.spine.reduce(RationalTime.zero) { total, clip in RationalTime(fcpxml: clip.duration).flatMap { total.adding($0) } ?? total }
    }
}

/// A voiceover segment of the video, for the sections presentation (VIDEO_PROJECT_PHASE2.md §6):
/// its original recordings, whole, and the pieces of them its cut keeps, in playing order. Each
/// recording becomes an audio-only asset (and a clip in the event); the voiceover becomes one
/// more compound, named by its number on the board like the on-camera sections ("03 Why this
/// route"), holding one audio clip per piece, back to back. The rest of each recording is the
/// clip's handle, so a cut can be loosened or a piece dropped in Final Cut. Not stored in the
/// document; the builder turns it into assets and a take.
///
/// The Mac copies each recording into the shoot's `exports/Voiceover/` first (the folder
/// `ShootStore.writableDirectory(.exports, at:)` gives, then `exportFolder`), so the asset's
/// `relativePath` is under the shoot's root and "Rewrite for this Mac" can point it at where
/// the root is now, as it does camera files.
public struct HandoffVoiceover: Equatable, Sendable {
    /// A recording asset's `clipId` is this, the voiceover's id, `/` and the recording's id.
    public static let clipIdPrefix = "voiceover:"

    /// One original recording, a WAV in the shoot's `exports/Voiceover/`.
    public struct Recording: Equatable, Sendable {
        public var id: String
        public var file: URL
        /// The file's length; with the rate it gives the asset's length in samples.
        public var durationUs: Int64
        public var sampleRate: Int
        public var channels: Int
        /// Its bytes' sha256 and its take's name, for collecting it into the video's
        /// `CutGood Media/Voiceover/` (`HandoffVoiceover.collectItems`); not written to the document.
        public var sha256: String?
        public var name: String?
        public init(id: String, file: URL, durationUs: Int64, sampleRate: Int, channels: Int, sha256: String? = nil, name: String? = nil) {
            self.id = id; self.file = file; self.durationUs = durationUs; self.sampleRate = sampleRate; self.channels = channels
            self.sha256 = sha256; self.name = name
        }
    }
    /// A kept stretch of one recording, microseconds from the recording's start.
    public struct Piece: Equatable, Sendable {
        public var recordingId: String
        public var startUs: Int64
        public var endUs: Int64
        public init(recordingId: String, startUs: Int64, endUs: Int64) { self.recordingId = recordingId; self.startUs = startUs; self.endUs = endUs }
    }
    /// Room in the voice (`VoiceoverHold`, placed by `VoiceoverHoldMap`): a `<gap>` named "Hold" between
    /// the pieces, `durationUs` long rounded to whole frames, at `atUs` on the cut (before any hold).
    public struct Hold: Equatable, Sendable {
        public var atUs: Int64
        public var durationUs: Int64
        public init(atUs: Int64, durationUs: Int64) { self.atUs = atUs; self.durationUs = durationUs }
    }

    /// The board segment's id: the take's `segmentId`, and part of each recording's `clipId`.
    public var id: String
    /// Its place on the board, 1-based, the number the on-camera sections carry in their names.
    public var number: Int
    public var title: String
    public var recordings: [Recording]
    /// In playing order.
    public var pieces: [Piece]
    /// What goes over it, times on its cut: the pieces' kept lengths back to back.
    public var overlay: [HandoffOverlayItem]
    /// The time-lapse under its overlay (`OverlayBed`): a camera file of the video's footage, from
    /// `startUs`, looped when it has to be; nil for none. Only the video's project places it
    /// (`Handoff.makeVideo`), on lane 1 of the voiceover's compound, the overlay above it.
    public var bed: OverlayBed?
    /// Its holds, in order on the cut; with them the overlay's times are on the cut with the holds in
    /// (`OverlayWordClock`). None: the compound is its pieces back to back, as it always was.
    public var holds: [Hold]
    public init(id: String, number: Int, title: String, recordings: [Recording], pieces: [Piece], overlay: [HandoffOverlayItem] = [], bed: OverlayBed? = nil,
                holds: [Hold] = []) {
        self.id = id; self.number = number; self.title = title; self.recordings = recordings; self.pieces = pieces; self.overlay = overlay; self.bed = bed
        self.holds = holds
    }
    /// `03 Why this route`, as the board labels a section (`EditorAgent.Section.label`).
    public var name: String { EditorAgent.Section.label(number: number, title: HandoffPlanning.clean(title)) }
}

/// One item over a voiceover (VIDEO_PROJECT_PHASE3.md §5): found footage or a still on lane 1, a made
/// animation or a placeholder for one on lane 2, each a connected clip in the voiceover's compound,
/// anchored on the piece its words are in (`OverlayAnchor`). Not stored in the document.
///
/// - Found footage and stills point at the file where it is, on its FindGood library's drive: an
///   absolute `src`, `clipId` `findgood:<clip id>`. Phase 5 collects them onto the editing drive.
/// - A made animation is copied by the Mac into the shoot's `exports/Animations/` first
///   (`animationFolder`, beside `exports/Voiceover/`), so its `relativePath` is from the shoot's root
///   and "Rewrite for this Mac" can move it with the root; `clipId` `animation:<voiceover id>/<id>`.
/// - A placeholder has no file: a Basic Title with its text.
public struct HandoffOverlayItem: Equatable, Sendable {
    public static let foundClipIdPrefix = "findgood:"
    public static let animationClipIdPrefix = "animation:"
    /// A made animation's sound effect: `sound:<voiceover id>/<item id>/<cue id>`.
    public static let soundClipIdPrefix = "sound:"

    /// A made animation's sound effect (docs/ANIMATION_TIMING_AND_SOUND.md): its own audio clip on the
    /// `effects` role under the animation, at its time and level, so it can be moved, turned down or
    /// deleted in Final Cut. Its file is collected beside the animation.
    public struct Sound: Equatable, Sendable {
        /// The cue's id, unique in the item.
        public var id: String
        public var file: URL
        /// From the item's start.
        public var offsetUs: Int64
        public var durationUs: Int64
        public var sampleRate: Int
        public var channels: Int
        /// dB.
        public var level: Double
        /// The clip's name: `Pop · the 1990 bar lands`.
        public var name: String
        public init(id: String, file: URL, offsetUs: Int64, durationUs: Int64, sampleRate: Int, channels: Int, level: Double, name: String) {
            self.id = id; self.file = file; self.offsetUs = offsetUs; self.durationUs = durationUs; self.sampleRate = sampleRate
            self.channels = channels; self.level = level; self.name = name
        }
    }

    /// `sound`: a moment's sound effect (`OverlayMoments`), audio only, its one `Sound` at its start,
    /// on a lane under the picture; no media, no marker.
    public enum Kind: String, Sendable { case footage, still, made, placeholder, sound }
    /// What the Mac probed of the file.
    public struct Media: Equatable, Sendable {
        public var width: Int
        public var height: Int
        /// Nil for a still.
        public var rate: RationalRate?
        /// The file's length in its own frames; 0 for a still.
        public var frames: Int64
        /// Nil when it has no sound (a made animation never has).
        public var audioChannels: Int?
        public var audioSampleRate: Int?
        public init(width: Int, height: Int, rate: RationalRate?, frames: Int64, audioChannels: Int? = nil, audioSampleRate: Int? = nil) {
            self.width = width; self.height = height; self.rate = rate; self.frames = frames; self.audioChannels = audioChannels; self.audioSampleRate = audioSampleRate
        }
        /// A still picture of this size.
        public static func still(width: Int, height: Int) -> Media { Media(width: width, height: height, rate: nil, frames: 0) }
        public var isStill: Bool { rate == nil }
    }
    /// Unique among the voiceover's items: part of an animation's `clipId` and a title's style id.
    public var id: String
    public var kind: Kind
    /// On the voiceover's cut.
    public var startUs: Int64
    public var endUs: Int64
    /// Nil for a placeholder.
    public var file: URL?
    public var media: Media?
    /// Where in the file it starts (found footage); a made animation plays from its start.
    public var sourceStartUs: Int64
    /// 1 for footage and stills, 2 for made animations and placeholders.
    public var lane: Int
    /// The clip's name in the timeline, and a placeholder's text.
    public var label: String
    /// The asset's name in the browser; nil: the file's name.
    public var assetName: String?
    /// FindGood's clip id for found footage and stills.
    public var foundClipId: String?
    /// The beat it stands for: a marker on the voiceover where it starts, its label the note.
    public var beatId: String?
    /// Its size on the picture once fitted into the frame (`OverlayScale`): the editor's, else the
    /// rule's (85%, or 60% for found footage or a still whose picture is poor).
    public var scale: Double
    /// A made animation's sound effects; empty for everything else.
    public var sounds: [Sound] = []
    /// A made animation sped up or slowed down to fill its clip: the whole animation over the clip, a
    /// Final Cut retime (`timeMap`), its sound effects at their times sped up as well. 1: played from its
    /// start at its own speed, cut off at the clip's end.
    public var speed: Double = 1
    /// Left for Simon to do in Final Cut, with his note (`OverlayEdit.Clip.leaveForFinalCut`): its
    /// marker is a to-do named `LEAVE FOR FCP: <note>`, and a placeholder's title reads the same.
    public var leaveForFinalCut: String? = nil
    /// Found footage's own sound level in dB (`HandoffOverlayPick.sound`): −96 when it is off; nil at 0 dB.
    public var volumeDB: Double? = nil
    /// Found footage shown clear of a logo bug or captions (`OverlayEdit.Found.crop`): a trim in Final Cut, with the
    /// scale and position that draw it as the preview does (`OverlayCrop.transform`). Nil shows all of it.
    public var crop: OverlayCrop? = nil
    public init(id: String, kind: Kind, startUs: Int64, endUs: Int64, file: URL? = nil, media: Media? = nil, sourceStartUs: Int64 = 0, lane: Int? = nil,
                label: String, assetName: String? = nil, foundClipId: String? = nil, beatId: String? = nil, scale: Double? = nil) {
        self.id = id; self.kind = kind; self.startUs = startUs; self.endUs = endUs; self.file = file; self.media = media
        self.sourceStartUs = sourceStartUs; self.lane = lane ?? (kind == .footage || kind == .still ? 1 : 2); self.label = label
        self.assetName = assetName; self.foundClipId = foundClipId; self.beatId = beatId
        self.scale = scale ?? OverlayScale.rule(found: kind == .footage || kind == .still, width: media?.width, height: media?.height)
    }
}

/// Something the Handoff tab tells the user; never written to FCPXML.
public struct HandoffNote: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, CaseIterable, Sendable {
        /// Variable frame rate: times were floored on the nominal grid; check in Final Cut.
        case vfr
        /// No embedded timecode; the asset starts at `0s`.
        case noTimecode = "no-timecode"
        /// The file's bytes changed since it was probed; left out.
        case changed
        /// The file could not be found; left out.
        case offline
        /// Never probed, so there is no rate, size or fingerprint to write; left out.
        case unprobed
        /// Something of the video left out of its project (a block not cut yet, overlay whose file is
        /// not collected): `clipId` is the board segment's id, or the overlay item's.
        case leftOut = "left-out"
    }
    public var kind: Kind
    public var clipId: String
    public var text: String
    public init(kind: Kind, clipId: String, text: String) { self.kind = kind; self.clipId = clipId; self.text = text }
}

/// `cutgood.handoff.v1`.
public struct Handoff: Codable, Equatable, Sendable {
    public static let schemaVersion = "cutgood.handoff.v1"
    public var schemaVersion: String
    public var shootName: String
    /// ISO 8601, UTC. A string so the JSON is the same in every language.
    public var generatedAt: String
    /// `cutgood-mac/<version>`.
    public var generator: String
    public var options: HandoffOptions
    /// Resource ids are shared by formats and assets (`r1`, `r2`, …).
    public var formats: [HandoffFormat]
    /// Titles for overlay placeholders; nil (and absent from the JSON) for none.
    public var effects: [HandoffEffect]?
    public var assets: [HandoffAsset]
    /// Nil for an event-only handoff (no cut yet).
    public var sequence: HandoffSequence?
    /// Absent from handoffs created before take exports were added.
    public var takes: [HandoffTake]
    /// The reels' send: a project per reel, in the order given. Nil (and absent from the JSON) for
    /// every other send.
    public var projects: [HandoffProject]?
    public var notes: [HandoffNote]
    /// The event's collection folders; nil (and absent from the JSON) for none. Written only with the
    /// event's clips: an edits-only send leaves the first send's folders as they are.
    public var collections: [HandoffCollectionFolder]?

    public init(shootName: String, generatedAt: String, generator: String, options: HandoffOptions, formats: [HandoffFormat],
                assets: [HandoffAsset], sequence: HandoffSequence? = nil, takes: [HandoffTake] = [], notes: [HandoffNote] = [],
                effects: [HandoffEffect]? = nil, projects: [HandoffProject]? = nil, collections: [HandoffCollectionFolder]? = nil) {
        self.schemaVersion = Handoff.schemaVersion; self.shootName = shootName; self.generatedAt = generatedAt
        self.generator = generator; self.options = options; self.formats = formats; self.effects = effects; self.assets = assets
        self.sequence = sequence; self.takes = takes; self.notes = notes; self.projects = projects; self.collections = collections
    }

    private enum CodingKeys: String, CodingKey { case schemaVersion, shootName, generatedAt, generator, options, formats, effects, assets, sequence, takes, projects, notes, collections }
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try values.decode(String.self, forKey: .schemaVersion)
        shootName = try values.decode(String.self, forKey: .shootName)
        generatedAt = try values.decode(String.self, forKey: .generatedAt)
        generator = try values.decode(String.self, forKey: .generator)
        options = try values.decode(HandoffOptions.self, forKey: .options)
        formats = try values.decode([HandoffFormat].self, forKey: .formats)
        effects = try values.decodeIfPresent([HandoffEffect].self, forKey: .effects)
        assets = try values.decode([HandoffAsset].self, forKey: .assets)
        sequence = try values.decodeIfPresent(HandoffSequence.self, forKey: .sequence)
        takes = try values.decodeIfPresent([HandoffTake].self, forKey: .takes) ?? []
        projects = try values.decodeIfPresent([HandoffProject].self, forKey: .projects)
        notes = try values.decode([HandoffNote].self, forKey: .notes)
        collections = try values.decodeIfPresent([HandoffCollectionFolder].self, forKey: .collections)
    }

    public static func decode(_ data: Data) throws -> Handoff {
        let handoff = try JSONDecoder().decode(Handoff.self, from: data)
        try handoff.validate()
        return handoff
    }
    /// Sorted keys, so two exports of the same cut are byte-identical on disk.
    public func encoded() throws -> Data {
        try validate()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(self)
    }

    public func format(_ id: String) -> HandoffFormat? { formats.first { $0.id == id } }
    public func asset(_ id: String) -> HandoffAsset? { assets.first { $0.id == id } }
    public func effect(_ id: String) -> HandoffEffect? { effects?.first { $0.id == id } }

    /// Everything Final Cut has rejected before, checked before a byte is written: time
    /// grammar, grid alignment, references, a gapless spine and ranges inside their clips.
    public func validate() throws {
        try Contract.require(schemaVersion == Handoff.schemaVersion, "Unsupported handoff version.")
        try Contract.require(!options.eventName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "The handoff needs an event name.")
        let projects = self.projects ?? []
        try Contract.require(!assets.isEmpty || sequence != nil || !takes.isEmpty || !projects.isEmpty, "The handoff has no clips.")
        try Contract.require(!options.projectOnly || sequence != nil || !takes.isEmpty || !projects.isEmpty, "A project-only handoff needs a cut.")
        let ids = formats.map(\.id) + (effects ?? []).map(\.id) + assets.map(\.id) + takes.map(\.id)
        try Contract.require(ids.allSatisfy(Contract.identifier) && Set(ids).count == ids.count, "Handoff resource ids must be unique.")
        let folders = collections ?? [], collected = folders.flatMap(\.keywords)
        try Contract.require(folders.allSatisfy { !$0.name.isEmpty } && Set(folders.map(\.name)).count == folders.count
                             && collected.allSatisfy { !$0.isEmpty } && Set(collected).count == collected.count,
                             "Each collection folder needs its own name, and each keyword one folder.")

        var frame: [String: RationalTime] = [:], stills = Set<String>()
        for format in formats {
            try Contract.require(format.width > 0 && format.height > 0 && format.width <= 16_384 && format.height <= 16_384, "Invalid handoff format size.")
            guard let frameDuration = format.frameDuration else {
                try Contract.require(format.name == HandoffFormat.stillName, "Invalid handoff frame duration.")
                stills.insert(format.id); continue
            }
            let duration = try Self.time(frameDuration)
            try Contract.require(duration > .zero, "Invalid handoff frame duration.")
            frame[format.id] = duration
        }
        for effect in effects ?? [] {
            try Contract.require(!effect.name.isEmpty && !effect.uid.isEmpty, "Handoff effect is missing its name.")
        }
        for asset in assets {
            try Contract.require(!asset.name.isEmpty && !asset.clipId.isEmpty, "Handoff asset is missing its name.")
            try Contract.require(Self.isFileURI(asset.src), "Handoff media must be an absolute, percent-encoded file URL.")
            // Audio only: no format and no picture. Its times are checked on the sequence grid
            // where a spine clip uses it; the asset itself only needs well-formed times.
            let grid: RationalTime?
            if let formatId = asset.formatId, stills.contains(formatId) {
                // A still: a picture with no length and no sound.
                try Contract.require(asset.isStill && asset.start == "0s" && asset.keywords.isEmpty && asset.markers.isEmpty, "Invalid handoff still.")
                continue
            } else if let formatId = asset.formatId {
                guard let found = frame[formatId] else { throw CoreError.invalid("Handoff asset refers to an unknown format.") }
                grid = found
            } else {
                try Contract.require(!asset.hasVideo && asset.hasAudio, "A handoff asset without a format must be audio only.")
                grid = nil
            }
            let start = try Self.time(asset.start, grid: grid), duration = try Self.time(asset.duration, grid: grid)
            try Contract.require(duration > .zero, "Handoff asset has no duration.")
            try Contract.require(asset.hasVideo || asset.hasAudio, "Handoff asset has neither video nor audio.")
            if asset.hasAudio {
                try Contract.require(asset.audioSources.map { $0 > 0 } ?? true && asset.audioChannels.map { (1...64).contains($0) } ?? true, "Invalid handoff audio layout.")
            } else {
                try Contract.require(asset.audioSources == nil && asset.audioChannels == nil && asset.audioRate == nil && asset.audioRole == nil, "Audio attributes on a clip without audio.")
            }
            if let rate = asset.audioRate { try Contract.require(FrameRate.audioRateLabels.contains(rate), "Unsupported handoff audio rate.") }
            if let role = asset.audioRole { try Self.checkRole(role) }
            try Self.checkItems(asset.keywords, asset.markers, clipStart: start, clipEnd: start.adding(duration))
            if let note = asset.note { try Contract.require(!note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && note.count <= 5_000, "Invalid handoff clip note.") }
        }
        switch options.cutPresentation {
        case .combinedProject: try Contract.require(takes.isEmpty, "Combined handoffs cannot contain separate takes.")
        case .video: try Contract.require(sequence != nil && !takes.isEmpty, "A video's handoff needs its project and its compounds.")
        case .segments: try Contract.require(sequence == nil && takes.isEmpty && !projects.isEmpty, "A video's segments are a project each and no compounds.")
        case .reels: try Contract.require(sequence == nil && takes.isEmpty && !projects.isEmpty, "A reels' handoff holds a project per reel and nothing else.")
        default: try Contract.require(sequence == nil, "Take handoffs cannot contain a combined project.")
        }
        try Contract.require([.reels, .segments].contains(options.cutPresentation) || self.projects == nil,
                             "Only the reels' and the segments' handoffs hold projects of their own.")
        // A compound may hold another only when that one comes before it, so none holds itself.
        var earlier: [String: RationalTime] = [:]
        for take in takes {
            try Contract.require(!take.segmentId.isEmpty && !take.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                                 "Handoff take needs a name and segment id.")
            try Contract.require(!take.sequence.spine.isEmpty, "Handoff take has an empty edit.")
            try validateSequence(take.sequence, frame: frame, takes: earlier)
            earlier[take.id] = take.duration
        }
        let nested = Set(takes.filter { $0.nested == true }.map(\.id))
        let held = Set(takes.flatMap { $0.sequence.spine.filter(\.isRefClip).map(\.assetId) })
        try Contract.require(nested.isSubset(of: held), "A nested compound must be held by another.")
        if let sequence {
            try validateSequence(sequence, frame: frame, takes: earlier)
            try Contract.require(Set(sequence.spine.filter(\.isRefClip).map(\.assetId)).isDisjoint(with: nested), "The project holds a nested compound.")
        }
        for project in projects {
            try Contract.require(!project.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !project.sequence.spine.isEmpty,
                                 "Each project in the handoff needs a name and something to play.")
            try validateSequence(project.sequence, frame: frame, takes: earlier)
        }
        // Text style ids are the document's XML ids: unique, and never a resource's.
        var styles = Set(ids)
        func withStorylines(_ spine: [HandoffSpineClip]) -> [HandoffSpineClip] {
            spine.flatMap { [$0] + withStorylines(($0.storylines ?? []).flatMap(\.spine)) }
        }
        for item in withStorylines((sequence?.spine ?? []) + takes.flatMap(\.sequence.spine) + projects.flatMap(\.sequence.spine)) {
            for connected in item.connected ?? [] where connected.kind == .title || connected.kind == .caption {
                try Contract.require(styles.insert(connected.textStyleId ?? "").inserted, "Handoff title styles must be unique.")
                // A title in runs defines each run's style instead, once in that title.
                for id in Set((connected.textRuns ?? []).map(\.styleId)) {
                    try Contract.require(styles.insert(id).inserted, "Handoff title styles must be unique.")
                }
            }
        }
    }

    /// `takes`: the compounds a ref-clip here may hold, with their lengths.
    private func validateSequence(_ sequence: HandoffSequence, frame: [String: RationalTime], takes: [String: RationalTime]) throws {
        guard let sequenceGrid = frame[sequence.formatId] else { throw CoreError.invalid("Handoff sequence refers to an unknown format.") }
        try Contract.require(sequence.tcStart == "0s" || FrameRate.isTimeString(sequence.tcStart), "Invalid handoff time.")
        try Contract.require(["mono", "stereo", "surround"].contains(sequence.audioLayout), "Unsupported handoff audio layout.")
        try Contract.require(FrameRate.audioRateLabels.contains(sequence.audioRate), "Unsupported handoff audio rate.")
        try validateSpine(sequence.spine, sequenceGrid: sequenceGrid, frame: frame, takes: takes)
    }

    /// A spine, a sequence's or a connected storyline's: back to back from 0s, each clip checked.
    /// A clip's sound off (`audioOffChannels`) covers channels its file has; `asset` nil: the clip plays no sound.
    private static func checkAudioOff(_ channels: Int?, asset: HandoffAsset?) throws {
        guard let channels else { return }
        try Contract.require(asset.map { $0.hasAudio && (1...($0.audioChannels ?? 64)).contains(channels) } ?? false,
                             "A clip's sound turned off needs that many sound channels.")
    }

    private func validateSpine(_ spine: [HandoffSpineClip], sequenceGrid: RationalTime, frame: [String: RationalTime], takes: [String: RationalTime]) throws {
        var cursor = RationalTime.zero
        for clip in spine {
            try Contract.require(clip.isGap || clip.storylines == nil, "Only a gap holds connected storylines.")
            if clip.isGap {
                let offset = try Self.time(clip.offset, grid: sequenceGrid), duration = try Self.time(clip.duration, grid: sequenceGrid)
                try Contract.require(offset == cursor, "Handoff spine has a gap or an overlap.")
                try Contract.require(duration > .zero && clip.start == "0s" && clip.assetId.isEmpty && clip.formatId == nil && clip.audioRole == nil
                                     && clip.scale == nil && clip.fadeIn == nil && clip.fadeOut == nil && clip.volume == nil && clip.keywords.isEmpty
                                     && clip.transform == nil && clip.filters == nil && clip.timeMap == nil && clip.audioOffChannels == nil
                                     && !(clip.gapName ?? "").isEmpty, "A handoff gap takes only a name, markers, connected items and storylines.")
                try Self.checkItems([], clip.markers, clipStart: .zero, clipEnd: duration)
                if let connected = clip.connected {
                    try Contract.require(!connected.isEmpty, "Handoff connected items are empty.")
                    for item in connected {
                        try validateConnected(item, parentStart: .zero, parentEnd: duration, sequenceGrid: sequenceGrid, frame: frame)
                        // A gap's time is the project's from 0: an item on it sits on its frames.
                        try Self.requireOnFrames(item, of: sequenceGrid)
                    }
                }
                if let storylines = clip.storylines {
                    try Contract.require(!storylines.isEmpty, "Handoff connected storylines are empty.")
                    for storyline in storylines {
                        let offset = try Self.time(storyline.offset, grid: sequenceGrid)
                        try Contract.require(storyline.lane != 0 && offset >= .zero && offset < duration && !storyline.spine.isEmpty
                                             && (storyline.name.map { !$0.isEmpty } ?? true), "Handoff connected storyline lies outside its gap.")
                        try validateSpine(storyline.spine, sequenceGrid: sequenceGrid, frame: frame, takes: takes)
                    }
                }
                guard let next = cursor.adding(duration) else { throw CoreError.invalid("Handoff spine is too long.") }
                cursor = next
                continue
            }
            try Contract.require(clip.gapName == nil, "Only a gap has a gap's name.")
            if clip.isRefClip {
                try validateRefClip(clip, at: cursor, sequenceGrid: sequenceGrid, frame: frame, takes: takes)
                guard let next = cursor.adding(try Self.time(clip.duration)) else { throw CoreError.invalid("Handoff spine is too long.") }
                cursor = next
                continue
            }
            guard let asset = asset(clip.assetId) else { throw CoreError.invalid("Handoff spine refers to an unknown clip.") }
            try Contract.require(clip.formatId == asset.formatId, "Handoff spine clip and asset formats disagree.")
            let offset = try Self.time(clip.offset, grid: sequenceGrid), duration = try Self.time(clip.duration, grid: sequenceGrid)
            // An audio-only clip may start between frames (on the sample); where it sits and how
            // long it plays are still whole sequence frames.
            let start = try Self.time(clip.start, grid: asset.formatId.map { frame[$0]! })
            try Contract.require(offset == cursor, "Handoff spine has a gap or an overlap.")
            try Contract.require(duration > .zero, "Handoff spine clip has no duration.")
            let assetStart = try Self.time(asset.start), assetEnd = assetStart.adding(try Self.time(asset.duration))
            let clipEnd = start.adding(duration)
            if let timeMap = clip.timeMap {
                // Played faster or slower: the clip lies within its time map, and the map within its media, never going back.
                let points = try timeMap.map { (time: try Self.time($0.time), value: try Self.time($0.value)) }
                try Contract.require(points.count >= 2 && zip(points, points.dropFirst()).allSatisfy { $0.time < $1.time && $0.value <= $1.value },
                                     "Handoff time map is not in order.")
                try Contract.require(clipEnd != nil && assetEnd != nil && points.first!.time <= start && clipEnd! <= points.last!.time
                                     && points.first!.value >= assetStart && points.last!.value <= assetEnd!, "Handoff spine clip runs outside its media.")
            } else {
                try Contract.require(start >= assetStart && clipEnd != nil && assetEnd != nil && clipEnd! <= assetEnd!, "Handoff spine clip runs outside its media.")
            }
            if let role = clip.audioRole {
                try Contract.require(asset.hasAudio, "Audio role on a clip without audio.")
                try Self.checkRole(role)
            }
            if let volume = clip.volume { try Contract.require(asset.hasAudio && Self.isVolume(volume), "Invalid handoff volume.") }
            try Self.checkAudioOff(clip.audioOffChannels, asset: asset)
            try checkPicture(clip.transform, filters: clip.filters, scale: clip.scale, hasVideo: asset.hasVideo)
            try Self.checkItems(clip.keywords, clip.markers, clipStart: start, clipEnd: clipEnd)
            if clip.fadeIn != nil || clip.fadeOut != nil {
                let fadeIn = try clip.fadeIn.map { try Self.time($0) } ?? .zero, fadeOut = try clip.fadeOut.map { try Self.time($0) } ?? .zero
                let both = fadeIn.adding(fadeOut)
                try Contract.require(asset.hasAudio && (clip.fadeIn == nil || fadeIn > .zero) && (clip.fadeOut == nil || fadeOut > .zero)
                                     && both != nil && both! <= duration, "Handoff fades do not fit their clip.")
            }
            if let connected = clip.connected {
                try Contract.require(!connected.isEmpty, "Handoff connected items are empty.")
                // A clip's own time runs on its file's frames (a camera clip's format), or on the project's for a sound
                // or a retimed clip. What hangs on it sits on one of those frames, or Final Cut warns "The item is not
                // on an edit frame boundary". A voiceover take's piece starts on a sample, so nothing on it can be on
                // its frames (OverlayAnchor.swift): it isn't held to this.
                // A camera clip at another rate than the project: a picture on it goes on a whole project frame from
                // the clip's start, which is between the clip's own frames (Simon's 25p import of 29.97 and 30p DJI
                // clips, 2026-11-29: the 12 pictures on their clip's own frames warned; the sounds there didn't).
                let own = clip.timeMap == nil ? asset.formatId.flatMap { frame[$0] } ?? sequenceGrid : sequenceGrid
                let onFrames = start.isMultiple(of: own)
                for item in connected {
                    try validateConnected(item, parentStart: start, parentEnd: clipEnd!, sequenceGrid: sequenceGrid, frame: frame)
                    if own != sequenceGrid {
                        if shows(item) { try Self.requireOnFrames(item, from: start, of: sequenceGrid) }
                    } else if onFrames { try Self.requireOnFrames(item, of: own) }
                }
            }
            guard let next = cursor.adding(duration) else { throw CoreError.invalid("Handoff spine is too long.") }
            cursor = next
        }
    }

    /// A compound on a spine: an earlier compound, from a whole frame of it and inside it, where the
    /// spine has reached, whole frames long; nothing an asset clip alone may carry.
    private func validateRefClip(_ clip: HandoffSpineClip, at cursor: RationalTime, sequenceGrid: RationalTime, frame: [String: RationalTime],
                                 takes: [String: RationalTime]) throws {
        guard let length = takes[clip.assetId] else { throw CoreError.invalid("Handoff spine refers to an unknown or later compound.") }
        let offset = try Self.time(clip.offset, grid: sequenceGrid), start = try Self.time(clip.start, grid: sequenceGrid)
        let duration = try Self.time(clip.duration, grid: sequenceGrid), end = start.adding(duration)
        try Contract.require(offset == cursor, "Handoff spine has a gap or an overlap.")
        try Contract.require(duration > .zero && end != nil && end! <= length, "Handoff compound clip runs outside its compound.")
        try Contract.require(clip.formatId == nil && clip.audioRole == nil && clip.scale == nil && clip.fadeIn == nil && clip.fadeOut == nil
                             && clip.volume == nil && clip.transform == nil && clip.filters == nil && clip.timeMap == nil && clip.audioOffChannels == nil,
                             "A compound clip takes no format, role, scale, volume or fade.")
        try Self.checkItems(clip.keywords, clip.markers, clipStart: start, clipEnd: end)
        if let connected = clip.connected {
            try Contract.require(!connected.isEmpty, "Handoff connected items are empty.")
            for item in connected {
                try validateConnected(item, parentStart: start, parentEnd: end!, sequenceGrid: sequenceGrid, frame: frame)
                // On a compound the item sits on its frames: no "not on an edit frame boundary" in Final Cut.
                try Self.requireOnFrames(item, of: sequenceGrid)
            }
        }
    }

    /// A connected item: what it refers to exists and matches its kind, it begins inside its parent,
    /// plays whole sequence frames, and a clip stays inside its media.
    private func validateConnected(_ item: HandoffConnected, parentStart: RationalTime, parentEnd: RationalTime, sequenceGrid: RationalTime,
                                   frame: [String: RationalTime]) throws {
        let offset = try Self.time(item.offset), duration = try Self.time(item.duration, grid: sequenceGrid)
        try Contract.require(item.lane != 0 && duration > .zero && offset >= parentStart && offset < parentEnd && !item.name.isEmpty,
                             "Handoff connected item lies outside its clip.")
        let start = try Self.time(item.start)
        try Contract.require((item.kind == .title || item.kind == .caption) || item.textStyle == nil, "Only a title or a caption has a text style.")
        try Contract.require(item.kind == .caption || (item.role == nil && item.placement == nil), "Only a caption has a caption role.")
        try Contract.require(item.kind == .clip || item.audioOnly == nil, "Only a clip can be its sound alone.")
        try Contract.require(item.kind == .clip || item.videoOnly == nil, "Only a clip can be its picture alone.")
        switch item.kind {
        case .title:
            try Contract.require(effect(item.ref) != nil && item.formatId == nil && item.start == "0s", "Handoff title refers to an unknown effect.")
            try Contract.require(!(item.text ?? "").isEmpty && Contract.identifier(item.textStyleId ?? ""), "Handoff title needs its text.")
            try Contract.require(item.transform.map { $0.conform == nil && $0.trim == nil } ?? true, "A handoff title is only moved and scaled.")
        case .caption:
            // Text in Final Cut's caption lane: nothing to draw, play or mark.
            try Contract.require(item.ref.isEmpty && item.formatId == nil && item.start == "0s" && item.audioRole == nil && item.markers.isEmpty
                                 && item.scale == nil && item.transform == nil && item.filters == nil, "A handoff caption holds only its text.")
            try Contract.require(!(item.text ?? "").isEmpty && Contract.identifier(item.textStyleId ?? ""), "Handoff caption needs its text.")
            try Contract.require(Self.isCaptionRole(item.role ?? "") && (item.placement.map { ["top", "bottom"].contains($0) } ?? true), "Invalid handoff caption role.")
        case .still:
            guard let asset = asset(item.ref) else { throw CoreError.invalid("Handoff connected item refers to an unknown clip.") }
            try Contract.require(asset.isStill && item.formatId == nil && item.start == "0s", "Handoff still refers to a clip that is not one.")
        case .clip:
            guard let asset = asset(item.ref) else { throw CoreError.invalid("Handoff connected item refers to an unknown clip.") }
            try Contract.require(!asset.isStill && item.formatId == asset.formatId, "Handoff connected clip and asset formats disagree.")
            _ = try Self.time(item.start, grid: asset.formatId.flatMap { frame[$0] })
            let assetStart = try Self.time(asset.start), assetEnd = assetStart.adding(try Self.time(asset.duration)), end = start.adding(duration)
            if let timeMap = item.timeMap {
                // Played faster or slower: the clip lies within its time map, and the map within its media, never going back.
                let points = try timeMap.map { (time: try Self.time($0.time), value: try Self.time($0.value)) }
                try Contract.require(points.count >= 2 && zip(points, points.dropFirst()).allSatisfy { $0.time < $1.time && $0.value <= $1.value },
                                     "Handoff time map is not in order.")
                try Contract.require(end != nil && assetEnd != nil && points.first!.time <= start && end! <= points.last!.time
                                     && points.first!.value >= assetStart && points.last!.value <= assetEnd!, "Handoff connected clip runs outside its media.")
            } else {
                try Contract.require(start >= assetStart && end != nil && assetEnd != nil && end! <= assetEnd!, "Handoff connected clip runs outside its media.")
            }
            if let role = item.audioRole {
                try Contract.require(asset.hasAudio, "Audio role on a clip without audio.")
                try Self.checkRole(role)
            }
            if let volume = item.volume { try Contract.require(asset.hasAudio && Self.isVolume(volume), "Invalid handoff volume.") }
            try Self.checkAudioOff(item.audioOffChannels, asset: item.videoOnly == true ? nil : asset)
            if item.fadeIn != nil || item.fadeOut != nil {
                let fadeIn = try item.fadeIn.map { try Self.time($0) } ?? .zero
                let fadeOut = try item.fadeOut.map { try Self.time($0) } ?? .zero
                let both = fadeIn.adding(fadeOut)
                try Contract.require(asset.hasAudio && (item.fadeIn == nil || fadeIn > .zero)
                    && (item.fadeOut == nil || fadeOut > .zero) && both.map({ $0 <= duration }) == true,
                    "Handoff fades do not fit their clip.")
            }
            if item.audioOnly != nil { try Contract.require(item.audioOnly == true && asset.hasAudio && item.videoOnly != true, "A sound-only clip needs audio.") }
            if item.videoOnly != nil { try Contract.require(item.videoOnly == true && asset.hasVideo && item.audioRole == nil && item.volume == nil, "A clip's picture alone needs a picture.") }
        }
        try Contract.require(item.kind == .clip || (item.volume == nil && item.fadeIn == nil && item.fadeOut == nil), "Only a clip has a volume or a fade.")
        try Contract.require(item.kind == .clip || item.timeMap == nil, "Only a clip plays faster or slower.")
        try Contract.require(item.kind == .clip || item.audioOffChannels == nil, "Only a clip's sound can be turned off.")
        if let scale = item.scale {
            try Contract.require(Double(scale).map { $0 > 0 && $0.isFinite && OverlayScale.fcpxml($0) == scale } ?? false, "Invalid handoff scale.")
        }
        if let zoom = item.zoom {
            try Contract.require(item.kind == .still && item.scale == nil && item.transform == nil && item.pushIn == nil
                                 && [zoom.from, zoom.to].allSatisfy { $0 > 0 && $0.isFinite }, "Invalid handoff zoom.")
        }
        if item.kind != .caption { try checkPicture(item.transform, filters: item.filters, scale: item.scale, hasVideo: true) }
        try Self.checkItems([], item.markers, clipStart: start, clipEnd: start.adding(duration))
    }

    /// A picture's adjustments: numbers Final Cut reads, in place of `scale` and never with it, and
    /// effects that are the document's.
    private func checkPicture(_ transform: HandoffTransform?, filters: [HandoffFilter]?, scale: String?, hasVideo: Bool) throws {
        func numbers(_ text: String, count: Int) -> [Double]? {
            let values = text.split(separator: " ", omittingEmptySubsequences: false).map { Double($0) }
            return values.count == count && values.allSatisfy({ $0?.isFinite == true }) ? values.map { $0! } : nil
        }
        if let transform {
            try Contract.require(hasVideo && scale == nil && !transform.isEmpty, "A handoff transform needs a picture and replaces its scale.")
            if let position = transform.position { try Contract.require(numbers(position, count: 2) != nil, "Invalid handoff position.") }
            if let value = transform.scale { try Contract.require(numbers(value, count: 1).map { $0[0] > 0 } ?? false, "Invalid handoff scale.") }
            if let trim = transform.trim {
                let edges = [trim.left, trim.top, trim.right, trim.bottom].compactMap { numbers($0, count: 1)?[0] }
                try Contract.require(edges.count == 4 && edges.allSatisfy { $0 >= 0 }, "Invalid handoff trim.")
            }
            if let value = transform.scaleXY { try Contract.require(numbers(value, count: 2).map { $0.allSatisfy { $0 != 0 } } ?? false, "Invalid handoff scale.") }
            if let value = transform.rotation { try Contract.require(numbers(value, count: 1) != nil, "Invalid handoff rotation.") }
            if let value = transform.opacity { try Contract.require(numbers(value, count: 1).map { (0...1).contains($0[0]) } ?? false, "Invalid handoff opacity.") }
            if let keys = transform.keyframes {
                let all: [([HandoffKeyframe]?, Int)] = [(keys.position, 2), (keys.scale, 2), (keys.rotation, 1), (keys.trimLeft, 1), (keys.trimTop, 1),
                                                        (keys.trimRight, 1), (keys.trimBottom, 1), (keys.opacity, 1)]
                for (frames, count) in all {
                    for frame in frames ?? [] {
                        try Contract.require(FrameRate.isTimeString(frame.time) && numbers(frame.value, count: count) != nil
                                             && [nil, "linear", "ease", "easeIn", "easeOut"].contains(frame.interp)
                                             && [nil, "linear", "smooth"].contains(frame.curve), "Invalid handoff keyframe.")
                    }
                }
            }
        }
        if let filters {
            try Contract.require(hasVideo && !filters.isEmpty, "Handoff effects need a picture.")
            for filter in filters {
                try Contract.require(effect(filter.ref) != nil && !filter.name.isEmpty && filter.params.allSatisfy { !$0.name.isEmpty && !$0.value.isEmpty },
                                     "Handoff effect refers to an unknown effect.")
            }
        }
    }

    /// `iTT?captionFormat=ITT.en`: Final Cut's caption roles, a format and a language.
    static func isCaptionRole(_ role: String) -> Bool {
        role.range(of: "^(iTT|SRT|CEA-608)\\?captionFormat=[A-Za-z0-9-]+\\.[A-Za-z-]+$", options: .regularExpression) != nil
    }

    /// A connected item at a whole frame of its parent's own time (`frame` long), said so a person can act on it.
    static func requireOnFrames(_ item: HandoffConnected, of frame: RationalTime) throws {
        guard let offset = RationalTime(fcpxml: item.offset), offset.isMultiple(of: frame) else {
            throw CoreError.invalid("“\(item.name)” sits between two frames of the clip under it (at \(item.offset)), "
                                    + "so Final Cut would say it isn't on an edit frame boundary.")
        }
    }

    /// A connected item a whole number of project frames after its parent's start, so it sits on a project frame.
    static func requireOnFrames(_ item: HandoffConnected, from start: RationalTime, of frame: RationalTime) throws {
        guard let offset = RationalTime(fcpxml: item.offset), let into = offset.adding(RationalTime(num: -start.num, den: start.den)),
              into.isMultiple(of: frame) else {
            throw CoreError.invalid("“\(item.name)” sits between two frames of the project (at \(item.offset) on its clip), "
                                    + "so Final Cut would say it isn't on an edit frame boundary.")
        }
    }

    /// A connected item Final Cut shows: a title, a caption, a still, or a clip with its picture.
    func shows(_ item: HandoffConnected) -> Bool {
        item.kind != .clip || (item.audioOnly != true && asset(item.ref)?.hasVideo == true)
    }

    static func time(_ text: String, grid: RationalTime? = nil) throws -> RationalTime {
        guard FrameRate.isTimeString(text), let time = RationalTime(fcpxml: text) else { throw CoreError.invalid("Invalid handoff time.") }
        if let grid { try Contract.require(time.isMultiple(of: grid), "Handoff time is off the frame grid.") }
        return time
    }
    /// Final Cut's three audio roles, or one sub-role of one: `dialogue.A-Cam`, `effects`, `music`. Overlay
    /// footage's own sound is `effects`, as the overlay export has always written it; a montage's music
    /// (Phase 7.4) is `music`.
    static let audioRoles = ["dialogue", "effects", "music"]
    /// `-96dB`, `6dB`, `-6.5dB`: an `adjust-volume` amount, from −96 dB to +12 dB.
    static func isVolume(_ text: String) -> Bool {
        guard text.range(of: "^-?[0-9]{1,2}(\\.[0-9])?dB$", options: .regularExpression) != nil, let value = Double(text.dropLast(2)) else { return false }
        return (-96...12).contains(value)
    }
    /// A level in decibels as `adjust-volume` writes it, to a tenth: `-96dB`, `-6.5dB`; nil for 0 dB.
    public static func volume(dB: Double) -> String? {
        let tenths = (dB * 10).rounded()
        guard tenths != 0, tenths.isFinite else { return nil }
        return tenths.truncatingRemainder(dividingBy: 10) == 0 ? "\(Int(tenths / 10))dB" : String(format: "%.1fdB", tenths / 10)
    }
    static func checkRole(_ role: String) throws {
        let parts = role.split(separator: ".", omittingEmptySubsequences: false)
        try Contract.require(audioRoles.contains(String(parts[0])) && (parts.count == 1 || (parts.count == 2 && !parts[1].isEmpty)),
                             "Invalid handoff audio role.")
    }
    static func checkItems(_ keywords: [HandoffKeyword], _ markers: [HandoffMarker], clipStart: RationalTime, clipEnd: RationalTime?) throws {
        guard let clipEnd else { throw CoreError.invalid("Handoff clip is too long.") }
        for keyword in keywords {
            let start = try time(keyword.start), end = start.adding(try time(keyword.duration))
            try Contract.require(!keyword.value.isEmpty && start >= clipStart && end != nil && end! <= clipEnd && end! > start, "Handoff keyword runs outside its clip.")
        }
        for marker in markers {
            let start = try time(marker.start), duration = try time(marker.duration)
            try Contract.require(!marker.value.isEmpty && start >= clipStart && start < clipEnd && duration > .zero, "Handoff marker lies outside its clip.")
        }
    }
    /// `file:///` then only unreserved characters, `/` and `%XX` escapes.
    static func isFileURI(_ src: String) -> Bool {
        src.range(of: "^file:///(?:[A-Za-z0-9._~/-]|%[0-9A-F]{2})+$", options: .regularExpression) != nil
    }
}

// MARK: Planning helpers for the builder

/// The frame arithmetic that turns a cut into handoff times (§7.2), a port of
/// FirstCutPro's `_plan_segments` and `build_library_fcpxml`. The builder
/// (`Handoff.make`) feeds these from the shoot and the cut; they know nothing of either.
public enum HandoffPlanning {
    /// At most this many sentence markers per clip, so Final Cut's index stays usable.
    public static let markerCap = 250
    /// Marker text is cut to this many characters, ellipsis included.
    public static let markerTextLimit = 200

    /// One kept range, quantized. Source values are on the source grid relative to the
    /// file's first frame; offset and spine values are on the sequence grid.
    public struct PlannedRange: Equatable, Sendable {
        public var sourceStartFrame: Int64
        public var sourceFrames: Int64
        public var offsetFrames: Int64
        public var spineFrames: Int64
        public init(sourceStartFrame: Int64, sourceFrames: Int64, offsetFrames: Int64, spineFrames: Int64) {
            self.sourceStartFrame = sourceStartFrame; self.sourceFrames = sourceFrames; self.offsetFrames = offsetFrames; self.spineFrames = spineFrames
        }
    }

    /// Clamps each range to the file, floors both ends on the source grid, drops it under
    /// one frame, floors its length onto the sequence grid, drops it under one frame, and
    /// lays it at the running offset. Flooring the length (not the end) keeps the spine
    /// gapless and never plays a frame past the kept range.
    public static func planRanges(_ ranges: [TimeIntervalUs], sourceDurationUs: Int64, sourceRate: RationalRate, sequenceRate: RationalRate,
                                  startingAt offsetFrames: Int64 = 0) -> (ranges: [PlannedRange], endOffsetFrames: Int64) {
        var planned: [PlannedRange] = [], offset = offsetFrames
        let duration = max(sourceDurationUs, 0)
        for range in ranges {
            let startUs = min(max(range.startUs, 0), duration), endUs = min(max(range.endUs, 0), duration)
            let startFrame = FrameRate.floorFrames(us: startUs, rate: sourceRate)
            let sourceFrames = FrameRate.floorFrames(us: endUs, rate: sourceRate) - startFrame
            guard sourceFrames >= 1 else { continue }
            let spineFrames = FrameRate.sequenceFrames(sourceFrames: sourceFrames, source: sourceRate, sequence: sequenceRate)
            guard spineFrames >= 1 else { continue }
            planned.append(PlannedRange(sourceStartFrame: startFrame, sourceFrames: sourceFrames, offsetFrames: offset, spineFrames: spineFrames))
            offset += spineFrames
        }
        return (planned, offset)
    }

    /// A recording's length in whole samples, rounded to the nearest.
    public static func samples(us: Int64, sampleRate: Int) -> Int64 {
        (2 * max(us, 0) * Int64(max(sampleRate, 0)) + 1_000_000) / 2_000_000
    }

    /// The fade out and in on each side of a cut between two voiceover pieces: half the render's
    /// crossfade (`JoinPass.crossfadeUs`), so Final Cut plays each join as the Mac does. `1/200s`.
    public static let voiceoverFade = RationalTime(num: JoinPass.crossfadeUs / 2, den: 1_000_000).description

    /// One kept piece of a voiceover recording, placed: `start` in the recording's time, `frames`
    /// its length on the sequence grid.
    public struct PlannedPiece: Equatable, Sendable {
        public var start: String
        public var frames: Int64
        public init(start: String, frames: Int64) { self.start = start; self.frames = frames }
    }

    /// Where one kept piece of an audio-only recording goes on a compound's spine. Final Cut keeps
    /// a clip's in point between frames (to about a hundredth of a frame; checked on import,
    /// 2026-09-30) but snaps where a clip sits and how long it plays to whole frames, flooring the
    /// length and slipping a one-frame gap in behind. So the piece starts on its first sample
    /// (floored, `N/<rate>s`) and plays whole frames, rounded up: never a kept sample lost, and at
    /// most one frame of what follows it in the recording. A piece that would then run past the
    /// end of the recording starts earlier by the difference instead. Nil when nothing is left.
    public static func voiceoverPiece(startUs: Int64, endUs: Int64, recordingSamples: Int64, sampleRate: Int, sequenceRate: RationalRate) -> PlannedPiece? {
        let rate = sequenceRate.reduced, hz = Int64(sampleRate)
        guard hz > 0, recordingSamples > 0, rate.num > 0, rate.den > 0 else { return nil }
        let first = min(max(FrameRate.mulDivFloor(startUs, hz, 1_000_000), 0), recordingSamples)
        let last = min(max(-FrameRate.mulDivFloor(-endUs, hz, 1_000_000), 0), recordingSamples)
        guard last > first else { return nil }
        // In units of 1/(hz·num) s: a sample is `num` of them, a frame `den·hz`.
        let sample = rate.num, frame = rate.den * hz
        var frames = -FrameRate.mulDivFloor(-(last - first), sample, frame)
        var start = first * sample
        let end = recordingSamples * sample
        if start + frames * frame > end {
            start = end - frames * frame
            if start < 0 { frames = end / frame; start = 0 }
        }
        guard frames >= 1 else { return nil }
        let text = start % sample == 0 ? FrameRate.timeString(frames: start / sample, rate: RationalRate(num: hz, den: 1))
            : RationalTime(num: start, den: hz * rate.num).description
        return PlannedPiece(start: text, frames: frames)
    }

    /// One placement of a clip in the cut.
    public struct Placement: Sendable {
        public var assetId: String
        public var formatId: String
        public var sourceRate: RationalRate
        public var sourceDurationUs: Int64
        /// The asset's start timecode in source frames (0 without timecode).
        public var assetStartFrames: Int64
        public var audioRole: String?
        /// Kept source ranges, microseconds from the file's first frame, in play order.
        public var ranges: [TimeIntervalUs]
        /// Extra keywords on each spine clip, after the segment's name.
        public var keywords: [String]
        /// Final Cut's `adjust-transform` scale for every spine clip of this placement.
        public var scale: String?
        public init(assetId: String, formatId: String, sourceRate: RationalRate, sourceDurationUs: Int64, assetStartFrames: Int64 = 0,
                    audioRole: String? = nil, ranges: [TimeIntervalUs], keywords: [String] = []) {
            self.assetId = assetId; self.formatId = formatId; self.sourceRate = sourceRate; self.sourceDurationUs = sourceDurationUs
            self.assetStartFrames = assetStartFrames; self.audioRole = audioRole; self.ranges = ranges; self.keywords = keywords
        }
    }
    /// A named run of placements. The name becomes a keyword on each of its spine clips
    /// and one `Segment: …` marker on its first.
    public struct Segment: Sendable {
        public var name: String?
        public var placements: [Placement]
        public init(name: String? = nil, placements: [Placement]) { self.name = name; self.placements = placements }
    }

    /// The spine for these segments, one `asset-clip` per surviving range, gapless from `0s`.
    public static func spine(_ segments: [Segment], sequenceRate: RationalRate) -> [HandoffSpineClip] {
        var clips: [HandoffSpineClip] = [], offset: Int64 = 0
        for segment in segments {
            let name = segment.name.map(clean) ?? ""
            var marked = name.isEmpty
            for placement in segment.placements {
                let plan = planRanges(placement.ranges, sourceDurationUs: placement.sourceDurationUs, sourceRate: placement.sourceRate,
                                      sequenceRate: sequenceRate, startingAt: offset)
                offset = plan.endOffsetFrames
                for range in plan.ranges {
                    let start = FrameRate.timeString(frames: placement.assetStartFrames + range.sourceStartFrame, rate: placement.sourceRate)
                    let duration = FrameRate.timeString(frames: range.spineFrames, rate: sequenceRate)
                    var clip = HandoffSpineClip(assetId: placement.assetId, offset: FrameRate.timeString(frames: range.offsetFrames, rate: sequenceRate),
                                                start: start, duration: duration, formatId: placement.formatId, audioRole: placement.audioRole)
                    clip.keywords = keywords([name] + placement.keywords, start: start, duration: duration)
                    clip.scale = placement.scale
                    if !marked {
                        clip.markers = [HandoffMarker(start: start, duration: FrameRate.frameDurationString(placement.sourceRate), value: truncated("Segment: \(name)"))]
                        marked = true
                    }
                    clips.append(clip)
                }
            }
        }
        return clips
    }

    /// Full-range keywords, trimmed, empty ones dropped, duplicates kept once in first-seen
    /// order (`build_library_fcpxml`). `start` is the clip's own absolute start: a keyword
    /// starting before its clip's start is invalid, so `0s` is only right for `0s` clips.
    public static func keywords(_ values: [String], start: String, duration: String) -> [HandoffKeyword] {
        var seen = Set<String>(), result: [HandoffKeyword] = []
        for value in values.map(clean) where !value.isEmpty && seen.insert(value).inserted {
            result.append(HandoffKeyword(start: start, duration: duration, value: value))
        }
        return result
    }

    /// One marker per transcript sentence (§7.3): at the sentence's first word floored on
    /// the source grid, one frame long, text cut to 200 characters, at most 250 per clip.
    /// Sentences outside the clip's frames or with no text are skipped. Times are
    /// microseconds from the file's first frame; `clipStartFrames` is the asset start.
    public static func sentenceMarkers(_ sentences: [(startUs: Int64, text: String)], clipStartFrames: Int64, clipDurationFrames: Int64,
                                       rate: RationalRate) -> [HandoffMarker] {
        let oneFrame = FrameRate.frameDurationString(rate)
        let placed = sentences.enumerated().compactMap { index, sentence -> (frame: Int64, index: Int, text: String)? in
            let frame = FrameRate.floorFrames(us: sentence.startUs, rate: rate), text = clean(sentence.text)
            guard frame >= 0, frame < clipDurationFrames, !text.isEmpty else { return nil }
            return (frame, index, text)
        }
        return placed.sorted { ($0.frame, $0.index) < ($1.frame, $1.index) }.prefix(markerCap).map {
            HandoffMarker(start: FrameRate.timeString(frames: clipStartFrames + $0.frame, rate: rate), duration: oneFrame, value: truncated($0.text))
        }
    }

    /// `text` in at most `markerTextLimit` characters, ending in `…` when cut.
    public static func truncated(_ text: String, limit: Int = markerTextLimit) -> String {
        guard text.count > limit else { return text }
        let head = String(text.prefix(limit - 1)).trimmingCharacters(in: .whitespaces)
        return head + "…"
    }

    /// Whitespace runs, including newlines, become one space; ends are trimmed.
    static func clean(_ text: String) -> String {
        text.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).joined(separator: " ")
    }

    /// `file:///…` for an absolute POSIX path with every byte outside `A–Z a–z 0–9 - . _ ~ /`
    /// percent-encoded as UTF-8, matching Python's `Path.as_uri()`, which Final Cut accepts.
    public static func fileURI(absolutePath path: String) -> String {
        let safe = Set("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~/".utf8)
        var encoded = ""
        for byte in path.utf8 {
            if safe.contains(byte) { encoded.unicodeScalars.append(Unicode.Scalar(byte)) } else { encoded += String(format: "%%%02X", byte) }
        }
        return "file://" + (encoded.hasPrefix("/") ? encoded : "/" + encoded)
    }
}

/// A still's size animated over its clip (`HandoffConnected.zoom`): Final Cut's own scale, keyframed at the clip's start
/// and end, so it can be changed there.
public struct HandoffZoom: Codable, Equatable, Sendable {
    public var from: Double
    public var to: Double
    public init(from: Double, to: Double) { self.from = from; self.to = to }
}
