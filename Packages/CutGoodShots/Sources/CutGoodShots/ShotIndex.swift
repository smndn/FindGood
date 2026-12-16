import CutGoodCore
import Foundation

/// A clip split into the shots an editor would use, each framed and, for B-roll, described in the shot
/// language (docs/SHOT_LANGUAGE.md). Found videos are cut at their real edit points; long takes, and long
/// shots in found videos, become their good windows. The code half (`ShotFinder`) is free and redone when
/// `version` changes; the AI half (`ShotDescriber`) is kept in `described` and redone only when its prompt
/// version changes. Stored as `shotIndex` in the record and sidecar (additive to `findgood.clip.v2`).
public struct ShotIndex: Codable, Equatable, Sendable {
    /// `ShotFinder.version` when the shots were found.
    public var version: Int
    public var at: Date
    /// How the cut points were found: `ffmpeg` (every frame), `frames` (sampled, no ffmpeg installed) or
    /// `take` (own footage, one continuous take split into windows).
    public var method: String
    /// Every cut point found, in seconds, before short and unusable shots were left out.
    public var cuts: [Double]
    public var picture: Picture
    /// The usable pieces, in time order: shots, and windows in place of long shots.
    public var shots: [Shot]
    /// The AI pass: who described the shots and with which prompt. Nil until it ran.
    public var described: Described?
    /// A copy with the small logos painted out (`ShotCleaner`), beside the original; nil when there is none.
    public var cleaned: Cleaned?

    public init(version: Int, at: Date = Date(), method: String, cuts: [Double], picture: Picture, shots: [Shot], described: Described? = nil) {
        self.version = version; self.at = at; self.method = method; self.cuts = cuts; self.picture = picture
        self.shots = shots; self.described = described
    }

    /// The picture as a whole, from all its shots.
    public struct Picture: Codable, Equatable, Sendable {
        /// Width over height of the frame as displayed.
        public var aspect: Double
        /// The picture inside any black bars (a 4:3 film pillarboxed in 16:9).
        public var active: FrameRect
        /// Logo bugs and wordmarks that sit on every shot.
        public var bugs: [FrameRect]
        /// Share of shots with captions burned in: high on a news site's re-cut.
        public var captioned: Double
        /// Small, solid logos that can be painted out (`ShotCleaner`), as found, with a little margin: tighter than their
        /// `bugs`, which crops keep clear of. Nil or empty: nothing to paint.
        public var marks: [FrameRect]?
        public init(aspect: Double, active: FrameRect, bugs: [FrameRect], captioned: Double, marks: [FrameRect]? = nil) {
            self.aspect = aspect; self.active = active; self.bugs = bugs; self.captioned = captioned; self.marks = marks
        }
    }

    /// The copy with the logos painted out: its path in the library, which marks it painted, and when.
    public struct Cleaned: Codable, Equatable, Sendable {
        public var relativePath: String
        public var marks: [FrameRect]
        public var at: Date
        public init(relativePath: String, marks: [FrameRect], at: Date = Date()) { self.relativePath = relativePath; self.marks = marks; self.at = at }
    }

    public struct Described: Codable, Equatable, Sendable {
        public var model: String
        public var promptVersion: String
        public var at: Date
        public init(model: String, promptVersion: String, at: Date = Date()) { self.model = model; self.promptVersion = promptVersion; self.at = at }
    }

    public struct Shot: Codable, Equatable, Sendable {
        /// Stable within the clip for the same `version`: `s7` for a shot, `s7w2` for its second window.
        public var id: String
        public var start: Double
        public var end: Double
        /// What the code saw: short, black, frozen, title, view-change (a soft cut or whip inside), repeat
        /// (the same picture as an earlier shot of this clip).
        public var flags: [String]
        /// Apple's aesthetics score, −1…1, median over the shot. Compare within a clip or era only.
        public var looks: Double
        /// Laplacian variance at 320 px: higher is sharper.
        public var sharp: Double
        /// Mean feature-print distance a second apart: near 0 locked off, high for fast movement.
        public var motion: Double
        /// `ShotMath.differenceHash` of the middle frame, hex, for finding the same picture elsewhere.
        public var hash: String
        /// Another shot (`<clip id>#<shot id>`) showing the same picture, when one was found.
        public var sameAs: String?
        /// Caption bands to keep out of a crop.
        public var captions: [FrameRect]
        /// The largest face, as a share of the frame.
        public var face: Double
        /// What draws the eye (Vision saliency), kept inside crops.
        public var subject: FrameRect?
        public var framing: Framing
        /// From the AI's triage of the whole clip: broll, talking, graphic, title or unusable. The code sets
        /// unusable for black, short and frozen shots; nil until triaged.
        public var use: String?
        /// The AI's description, for B-roll shots.
        public var about: About?

        public var duration: Double { end - start }
        /// Black, too short or a title card: never worth describing or offering.
        public var codeUnusable: Bool { flags.contains("black") || flags.contains("short") || flags.contains("title") }
        public var isBroll: Bool { use == ShotLanguage.Use.broll.rawValue }

        public init(id: String, start: Double, end: Double, flags: [String] = [], looks: Double = 0, sharp: Double = 0, motion: Double = 0,
                    hash: String = "", sameAs: String? = nil, captions: [FrameRect] = [], face: Double = 0, subject: FrameRect? = nil,
                    framing: Framing = Framing(), use: String? = nil, about: About? = nil) {
            self.id = id; self.start = start; self.end = end; self.flags = flags; self.looks = looks; self.sharp = sharp
            self.motion = motion; self.hash = hash; self.sameAs = sameAs; self.captions = captions; self.face = face
            self.subject = subject; self.framing = framing; self.use = use; self.about = about
        }
    }

    /// Ways to frame a shot clear of its bugs and captions; each keeps a share of the picture.
    public struct Framing: Codable, Equatable, Sendable {
        /// The largest clean rectangle from 1.2:1 to 2.4:1: the default, since overlays sit over the timelapse.
        public var any: Crop?
        /// The picture's own shape.
        public var keep: Crop?
        /// Fills 16:9.
        public var fill: Crop?
        /// 9:16, for Shorts.
        public var vertical: Crop?
        /// Every bug on it can be painted out (`Picture.marks`), so the cleaned copy needs no crop for them.
        public var paintOut: Bool
        /// On the cleaned copy (`ShotIndex.cleaned`): the largest clean rectangle keeping clear of only what painting
        /// can't remove (captions, wordmarks, big logos, bars). Nil without marks.
        public var clean: Crop?
        public init(any: Crop? = nil, keep: Crop? = nil, fill: Crop? = nil, vertical: Crop? = nil, paintOut: Bool = false, clean: Crop? = nil) {
            self.any = any; self.keep = keep; self.fill = fill; self.vertical = vertical; self.paintOut = paintOut; self.clean = clean
        }
        /// Whether any crop is needed at all: false when `any` is the whole frame. Black bars count: an overlay sits
        /// over the time-lapse, so a pillarboxed film is cut to its picture.
        public var crops: Bool { any.map { $0.rect.area < 0.99 } ?? false }
        /// The crop to show it with: on the cleaned copy `clean`, else `any`; nil when it shows the whole frame.
        public func offered(cleaned: Bool) -> FrameRect? {
            let crop = cleaned ? (clean ?? any) : any
            return crop.flatMap { $0.rect.area < 0.99 ? $0.rect : nil }
        }
    }

    public struct Crop: Codable, Equatable, Sendable {
        public var rect: FrameRect
        /// Width over height of the cropped picture, in pixels.
        public var aspect: Double
        /// Share of the active picture kept.
        public var keeps: Double
        public init(rect: FrameRect, aspect: Double, keeps: Double) { self.rect = rect; self.aspect = aspect; self.keeps = keeps }
    }

    /// The AI's reading of one B-roll shot, in the shot language.
    public struct About: Codable, Equatable, Sendable {
        public var description: String
        public var subjects: [Subject]
        public var view: String
        public var action: String
        public var size: String
        public var motion: String
        public var role: String
        public var render: String
        public var era: Era?
        public var problems: [String]
        public var quality: Int
        public var mood: String?
        public var search: [String]
        public init(description: String, subjects: [Subject] = [], view: String = "other", action: String = "none", size: String = "wide",
                    motion: String = "static", role: String = "cutaway", render: String = "live-action", era: Era? = nil,
                    problems: [String] = [], quality: Int = 3, mood: String? = nil, search: [String] = []) {
            self.description = description; self.subjects = subjects; self.view = view; self.action = action; self.size = size
            self.motion = motion; self.role = role; self.render = render; self.era = era; self.problems = problems
            self.quality = quality; self.mood = mood; self.search = search
        }
    }

    public struct Subject: Codable, Equatable, Sendable {
        public var type: String
        /// The canonical name from the shared list (`ShotNames`), or the AI's own when the list has none.
        public var name: String
        /// seen, likely or guess.
        public var sure: String
        public var evidence: String?
        /// A livery, an era of a brand, a registration: what makes this one of its kind.
        public var variant: String?
        /// The name was not in the shared list.
        public var new: Bool?
        public init(type: String, name: String, sure: String, evidence: String? = nil, variant: String? = nil, new: Bool? = nil) {
            self.type = type; self.name = name; self.sure = sure; self.evidence = evidence; self.variant = variant; self.new = new
        }
    }

    public struct Era: Codable, Equatable, Sendable {
        public var from: Int
        public var to: Int
        public var evidence: String?
        public init(from: Int, to: Int, evidence: String? = nil) { self.from = from; self.to = to; self.evidence = evidence }
    }

    /// The shots worth offering: B-roll once triaged, or every code-usable shot before that.
    public var offerable: [Shot] {
        shots.filter { !$0.codeUnusable && ($0.use == nil || $0.isBroll) && $0.sameAs == nil }
    }

    /// The shot covering `time`, preferring the one whose middle is nearest.
    public func shot(at time: Double) -> Shot? {
        shots.filter { $0.start <= time && time < $0.end }.min { abs(($0.start + $0.end) / 2 - time) < abs(($1.start + $1.end) / 2 - time) }
    }

    /// The offerable shot overlapping `start...end` the most, for snapping a checker's moment to real cut points.
    public func best(overlapping start: Double, _ end: Double) -> Shot? {
        offerable.map { (shot: $0, overlap: max(0, min(end, $0.end) - max(start, $0.start))) }
            .filter { $0.overlap > 0 }
            .max { $0.overlap < $1.overlap }?.shot
    }
}
