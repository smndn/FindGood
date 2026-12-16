import CoreGraphics
import Foundation

/// A new-flow segment's overlay timeline (docs/OVERLAY_PIPELINE.md): the clips over the voice,
/// laid out once by the run (`OverlayEditSeed`) and from then on changed only by Simon's edits.
/// Kept in `overlay/<segmentId>/edit.json`. The beat sheet, options and results stay in
/// `overlay.json`; they say why a clip is there and supply its alternatives, never its timing.
public struct OverlayEdit: Codable, Equatable, Sendable {
    public static let schema = "cutgood.overlay-edit.v1"

    /// Where a clip edge sits: on a word (its start for a clip's start, its end for a clip's end)
    /// plus an offset, so clips follow their words if the cut changes. `atUs` is where it was on the
    /// cut when last written: what's used when the word has gone (and the clip is flagged).
    public struct Edge: Codable, Equatable, Hashable, Sendable {
        public var wordId: String?
        public var offsetUs: Int64
        public var atUs: Int64
        public init(wordId: String?, offsetUs: Int64 = 0, atUs: Int64) { self.wordId = wordId; self.offsetUs = offsetUs; self.atUs = atUs }
    }

    /// A found clip, as `PlacedClip` holds it.
    public struct Found: Codable, Equatable, Sendable {
        public var clipId: String
        public var libraryName: String?
        /// broll | overlay | project. `project` is a file of Simon's own kept in the video package for this
        /// video only (docs/OWN_MEDIA.md, "Just this video"): `relativePath` is inside the package
        /// (`media/…`), and no library holds it.
        public var libraryKind: String
        /// In a library: its path there; for `project`, its path in the video package.
        public var relativePath: String?
        public var title: String
        public var isStill: Bool
        public var sourceDuration: Double?
        public var fit: String?
        public var thumbKey: String?
        /// A small photo FindGood made bigger: "Upscaled 2.5× from 640×480"; nil (and absent) for one as found.
        public var upscaled: String? = nil
        /// A photo from a site of its own: the page it is on and the site ("airliners.net"); nil (and absent) otherwise.
        public var sourcePage: String? = nil
        public var sourceSite: String? = nil
        /// Where a clip of Simon's own sits in the Overlay library (docs/OWN_MEDIA.md): "meme" for one under
        /// `Memes/`, "yours" under `Yours/`; nil (and absent) for found footage and older files.
        public var shelf: String? = nil
        /// Whether its file has sound, when known (a dropped file is probed); nil when not known.
        public var hasSound: Bool? = nil
        /// The part of its picture shown, clear of a logo bug or captions (FindGood's shot index,
        /// docs/SHOT_LANGUAGE.md); nil (and absent) shows all of it. Footage only.
        public var crop: OverlayCrop? = nil
        /// The indexed shot it is (`s7`, `s7w2`): the used-shot list counts shots, not files. Nil (and absent) when
        /// it came from a clip without a shot index.
        public var shotId: String? = nil
        public init(clipId: String, libraryName: String?, libraryKind: String, relativePath: String?, title: String, isStill: Bool,
                    sourceDuration: Double?, fit: String?, thumbKey: String?) {
            self.clipId = clipId; self.libraryName = libraryName; self.libraryKind = libraryKind; self.relativePath = relativePath
            self.title = title; self.isStill = isStill; self.sourceDuration = sourceDuration; self.fit = fit; self.thumbKey = thumbKey
        }
    }

    public enum Source: Codable, Equatable, Sendable {
        /// Found footage or a still.
        case found(Found)
        /// An animation made in CutGood: `animation` once one is rendered for this clip, nil while it's
        /// being made (a titled placeholder). `want` is what kind of made picture it is.
        case made(want: Beat.Want, animation: OverlayState.MadeAnimation?)
    }

    public struct Clip: Codable, Equatable, Identifiable, Sendable {
        public var id: String
        /// The beat it came from (its alternatives, searches and words); nil for one Simon added.
        public var beatId: String?
        /// 0 is the bottom layer; a higher lane sits above and wins where clips overlap.
        public var lane: Int
        public var start: Edge
        public var end: Edge
        public var source: Source
        /// Where in the source to start, in seconds (found footage).
        public var sourceStart: Double
        /// Size on the picture, 1 = full (as `OverlayState.scales`).
        public var scale: Double
        /// What should be on screen (the beat's `see`).
        public var see: String
        /// Set when the clip's length differs from its animation's by more than speeding it up or slowing it
        /// down covers (`OverlayEditOps.speed`, 0.8×…2×): offer Quick re-time / Reanimate.
        public var animationStale: Bool
        /// How long the clip was when its animation was rendered for it (`OverlayEditOps` compares it
        /// with the clip's length for `animationStale`); nil until known, then the clip's length at
        /// the first edit. Absent in older files.
        public var animationUs: Int64?
        /// Left for Simon to do in Final Cut, with his short note (it may be empty); nil for the rest.
        /// In the Final Cut send it is a to-do marker `LEAVE FOR FCP: <note>` (`OverlayEditExport`). Absent in older files.
        public var leaveForFinalCut: String?
        /// Whether its own sound plays (docs/OWN_MEDIA.md, "Sound"): in the preview, and in the Final Cut send
        /// at 0 dB on the effects role (off: −96 dB). Nil is the default for its kind (`playsSound`). Absent in older files.
        public var sound: Bool?
        public init(id: String, beatId: String?, lane: Int, start: Edge, end: Edge, source: Source, sourceStart: Double = 0,
                    scale: Double = 1, see: String, animationStale: Bool = false, animationUs: Int64? = nil, leaveForFinalCut: String? = nil,
                    sound: Bool? = nil) {
            self.id = id; self.beatId = beatId; self.lane = lane; self.start = start; self.end = end; self.source = source
            self.sourceStart = sourceStart; self.scale = scale; self.see = see; self.animationStale = animationStale
            self.animationUs = animationUs; self.leaveForFinalCut = leaveForFinalCut; self.sound = sound
        }
        public var durationUs: Int64 { max(0, end.atUs - start.atUs) }
    }

    public var schemaVersion: String = Self.schema
    public var segmentId: String
    /// The cut it was laid out on (`OverlayState.Reconcile.editHash`).
    public var editHash: String?
    public var clips: [Clip]
    public init(segmentId: String, editHash: String?, clips: [Clip]) { self.segmentId = segmentId; self.editHash = editHash; self.clips = clips }

    public func validate() throws {
        try Contract.require(schemaVersion == Self.schema, "This overlay timeline was saved by a newer CutGood.")
        try Contract.require(!segmentId.isEmpty, "The overlay timeline has no segment.")
        try Contract.require(Set(clips.map(\.id)).count == clips.count, "Two overlay clips share an id.")
    }
}

/// Reading and writing `overlay/<segmentId>/edit.json`.
public enum OverlayEditStore {
    public static let name = "edit.json"
    public static let byteLimit = 16 * 1024 * 1024

    public static func url(segmentId: String, in videoPackage: URL) -> URL {
        OverlayStore.folder(segmentId: segmentId, in: videoPackage).appendingPathComponent(name)
    }

    public static func read(segmentId: String, in videoPackage: URL) throws -> OverlayEdit? {
        let url = url(segmentId: segmentId, in: videoPackage)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let data = try Data(contentsOf: url)
        try Contract.require(!data.isEmpty && data.count <= byteLimit, "The overlay timeline is missing or too big.")
        let edit = try VoiceoverStore.decoder().decode(OverlayEdit.self, from: data)
        try edit.validate()
        try Contract.require(edit.segmentId == segmentId, "This overlay timeline belongs to another segment.")
        return edit
    }

    public static func write(_ edit: OverlayEdit, in videoPackage: URL) throws {
        try edit.validate()
        try OverlayFiles.write(try OverlayStore.encoder().encode(edit), name: name, segmentId: edit.segmentId, in: videoPackage, limit: byteLimit)
    }
}

/// The part of a found clip's picture shown, as fractions of its frame from the top left: clear of a logo
/// bug or burned-in captions (FindGood's shot index, docs/SHOT_LANGUAGE.md). Any shape: an overlay sits over
/// the time-lapse at its size (`OverlayScale`), so nothing fills round it. In the preview it is cut out and
/// fitted like the whole picture would be; in Final Cut it is a trim with the scale and position that draw it
/// the same (`transform`), so it can be undone there.
public struct OverlayCrop: Codable, Equatable, Hashable, Sendable {
    public var x: Double
    public var y: Double
    public var w: Double
    public var h: Double

    /// Nil unless it lies inside the frame and keeps at least a fifth of each side.
    public init?(x: Double, y: Double, w: Double, h: Double) {
        guard [x, y, w, h].allSatisfy(\.isFinite), x >= -0.001, y >= -0.001, w >= 0.2, h >= 0.2, x + w <= 1.001, y + h <= 1.001 else { return nil }
        self.x = max(0, x); self.y = max(0, y); self.w = min(w, 1 - max(0, x)); self.h = min(h, 1 - max(0, y))
    }

    /// From FindGood's `meta.crop`: "x y w h".
    public init?(meta text: String) {
        let parts = text.split(whereSeparator: { $0 == " " || $0 == "," }).compactMap { Double($0) }
        guard parts.count == 4 else { return nil }
        self.init(x: parts[0], y: parts[1], w: parts[2], h: parts[3])
    }

    /// The whole picture, near enough: nothing to cut.
    public var isWhole: Bool { w >= 0.995 && h >= 0.995 }

    /// Final Cut's adjustments that show this crop of a `picture`-sized clip fitted into a `canvas`-sized
    /// project at `scale`, centred, as the preview draws it: a trim, and the scale and position that make the
    /// trimmed picture fill its fit.
    public func transform(picture: CGSize, canvas: CGSize, scale: Double) -> HandoffTransform? {
        guard picture.width > 0, picture.height > 0, canvas.width > 0, canvas.height > 0, !isWhole else { return nil }
        let source = CGRect(x: x * picture.width, y: y * picture.height, width: w * picture.width, height: h * picture.height)
        let k = min(canvas.width / source.width, canvas.height / source.height) * CGFloat(scale)
        let destination = CGRect(x: (canvas.width - source.width * k) / 2, y: (canvas.height - source.height * k) / 2,
                                 width: source.width * k, height: source.height * k)
        return ReelFinalCut.transform(ReelDraw(source: source, destination: destination), source: picture, canvas: canvas, conform: .fit)
    }
}
