import Foundation
import CryptoKit

// The animation job and its result (VIDEO_PROJECT_PHASE6.md §2, docs/ANIMATION_JOB_CONTRACT.md):
// `job.json` (`cutgood.animation-job.v1`), which CutGood writes into a job folder beside
// `inputs/<sha256>.<ext>`, and `animation.json` (`cutgood.animation.v1`), which the animation worker
// writes into its result folder. The worker's half is `apps/animate/src/job.ts`; both halves read
// the same fixtures in `apps/animate/fixtures/`.
//
// Reading is forward-compatible: unknown fields are ignored (and not kept). An unknown `format` is
// refused, because a newer job may ask for something this build cannot do. Decoding validates, so a
// value that exists is a valid one.

/// A Flight Formula style kit as a job carries it (`cutgood.animation-brand.v1`): colours and fonts by
/// role, the background, the source line setting, the style in words and the house rules.
/// The shape is defined beside the kit that paints with it, `apps/graphics/src/kit/brand-kit.ts`.
public struct AnimationBrand: Codable, Equatable, Sendable {
    public static let format = "cutgood.animation-brand.v1"
    public static let requiredColorRoles = ["background", "text", "muted", "emphasis"]
    public static let textRoles = ["value", "label", "note", "source"]

    public struct Color: Codable, Equatable, Sendable {
        public var role: String
        public var hex: String
        public var name: String?
        /// What it is for, in words.
        public var use: String?
    }
    public struct Font: Codable, Equatable, Sendable {
        public enum Source: String, Codable, Sendable { case bundled, uploaded, system }
        public var role: String
        /// CSS family name; a system font is used by this name with nothing loaded.
        public var family: String
        public var weight: Int
        public var style: String
        public var source: Source
        /// Uploaded fonts only: `inputs/<sha256>.<ttf|otf|woff|woff2>`.
        public var file: String?
        /// Smallest size for the role, in pixels on a canvas 1080 pixels on its short side.
        public var minSize: Double?
        public init(role: String, family: String, weight: Int, style: String = "normal", source: Source, file: String? = nil, minSize: Double? = nil) {
            self.role = role; self.family = family; self.weight = weight; self.style = style; self.source = source; self.file = file; self.minSize = minSize
        }
        enum CodingKeys: String, CodingKey { case role, family, weight, style, source, file, minSize }
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            role = try c.decode(String.self, forKey: .role); family = try c.decode(String.self, forKey: .family)
            weight = try c.decode(Int.self, forKey: .weight); style = try c.decodeIfPresent(String.self, forKey: .style) ?? "normal"
            source = try c.decode(Source.self, forKey: .source); file = try c.decodeIfPresent(String.self, forKey: .file)
            minSize = try c.decodeIfPresent(Double.self, forKey: .minSize)
        }
    }
    /// Whether animations carry a small source line (the kit's `<Source>`). A channel setting.
    public struct SourceLine: Codable, Equatable, Sendable {
        public var show: Bool
        /// `center` or `left`.
        public var align: String
        public init(show: Bool = true, align: String = "center") { self.show = show; self.align = align }
        enum CodingKeys: String, CodingKey { case show, align }
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            show = try c.decode(Bool.self, forKey: .show); align = try c.decodeIfPresent(String.self, forKey: .align) ?? "center"
        }
    }

    /// Where a vertical frame is covered, as fractions of the frame: Reels, Shorts and TikTok put their
    /// own buttons and descriptions over the top, the bottom and the right edge, and the reel's captions
    /// sit in a band above the bottom. Text and key content stay out of all of them.
    public struct SafeArea: Codable, Equatable, Sendable {
        /// The captions' band, from the top of the frame.
        public struct Band: Codable, Equatable, Sendable {
            public var top: Double
            public var bottom: Double
            public init(top: Double, bottom: Double) { self.top = top; self.bottom = bottom }
        }
        public var top: Double
        public var bottom: Double
        public var left: Double
        public var right: Double
        public var captions: Band?
        public init(top: Double, bottom: Double, left: Double, right: Double, captions: Band? = nil) {
            self.top = top; self.bottom = bottom; self.left = left; self.right = right; self.captions = captions
        }
        /// When a style or job gives none: the platforms' safe area, `ReelSafeArea` (`VERTICAL_SAFE_AREA`
        /// in brand-kit.ts).
        public static var vertical: SafeArea { ReelSafeArea.animation }

        public func validate() throws {
            try Contract.require([top, bottom, left, right].allSatisfy { (0...0.5).contains($0) } && top + bottom < 1 && left + right < 1, "The safe area leaves nothing of the frame.")
            if let captions { try Contract.require((0...1).contains(captions.top) && (0...1).contains(captions.bottom) && captions.top < captions.bottom, "The captions band must start above where it ends.") }
        }
    }

    /// The channel's styles for reels: one look for every animation of a reel, so beats made separately
    /// cut together (docs/SHORTS_PLAN.md, section 6). A job carries the chosen one, resolved, as its `style`.
    public struct ShortStyle: Codable, Equatable, Sendable {
        public struct Preset: Codable, Equatable, Sendable {
            /// `ballpoint`.
            public var id: String
            public var name: String
            /// The medium, paper, ink, line quality, colour use and type.
            public var look: String
            /// Projection and framing; how coasts, cities and routes are drawn.
            public var map: String
            /// The card a fact sits on.
            public var cards: String
            /// How things draw on, and the pace of a reel.
            public var motion: String
            /// `SafeArea.vertical` when nil.
            public var safeArea: SafeArea?
            public var notes: String
            public init(id: String, name: String, look: String, map: String = "", cards: String = "", motion: String = "", safeArea: SafeArea? = nil, notes: String = "") {
                self.id = id; self.name = name; self.look = look; self.map = map; self.cards = cards; self.motion = motion; self.safeArea = safeArea; self.notes = notes
            }
            enum CodingKeys: String, CodingKey { case id, name, look, map, cards, motion, safeArea, notes }
            public init(from decoder: Decoder) throws {
                let c = try decoder.container(keyedBy: CodingKeys.self)
                id = try c.decode(String.self, forKey: .id); name = try c.decode(String.self, forKey: .name); look = try c.decode(String.self, forKey: .look)
                map = try c.decodeIfPresent(String.self, forKey: .map) ?? ""; cards = try c.decodeIfPresent(String.self, forKey: .cards) ?? ""
                motion = try c.decodeIfPresent(String.self, forKey: .motion) ?? ""; safeArea = try c.decodeIfPresent(SafeArea.self, forKey: .safeArea)
                notes = try c.decodeIfPresent(String.self, forKey: .notes) ?? ""
            }
            /// The preset as one text, its parts under plain headings in a fixed order: the same text as
            /// `shortStyleText` in brand-kit.ts (both are checked against `reel-master.job.json`).
            public var text: String {
                [("Look", look), ("Maps", map), ("Cards", cards), ("Motion", motion), ("Notes", notes)]
                    .map { ($0.0, $0.1.trimmingCharacters(in: .whitespacesAndNewlines)) }
                    .filter { !$0.1.isEmpty }
                    .map { "\($0.0): \($0.1)" }
                    .joined(separator: "\n\n")
            }
            public func validate() throws {
                try Contract.require(AnimationJob.role(id), "Invalid short style id “\(id)”.")
                try Contract.require(!name.isEmpty && name.count <= 80, "Name the short style (up to 80 characters).")
                try Contract.require(!look.isEmpty && look.count <= 3_000 && map.count <= 3_000 && cards.count <= 2_000 && motion.count <= 2_000 && notes.count <= 2_000,
                                     "Short style “\(name)” is too long.")
                try safeArea?.validate()
            }
        }
        /// The preset a reel gets unless it chooses another (`default` in JSON).
        public var defaultPreset: String
        public var presets: [Preset]
        enum CodingKeys: String, CodingKey { case defaultPreset = "default", presets }

        public func preset(_ id: String) -> Preset? { presets.first { $0.id == id } }

        public func validate() throws {
            try Contract.require((1...12).contains(presets.count), "A kit has 1 to 12 short styles.")
            for preset in presets { try preset.validate() }
            try Contract.require(Set(presets.map(\.id)).count == presets.count, "Each short style id may appear once.")
            try Contract.require(preset(defaultPreset) != nil, "The default short style “\(defaultPreset)” is not among the presets.")
        }
    }

    public var format: String
    public var name: String
    public var colors: [Color]
    public var fonts: [Font]
    /// `transparent` or `#rrggbb`.
    public var background: String
    public var sourceLine: SourceLine
    public var style: String
    /// Plain sentences: "No titles and no kicker lines: the voiceover is already saying it."
    public var rules: [String]
    /// The channel's styles for reels; nil when it has none.
    public var shortStyle: ShortStyle?

    enum CodingKeys: String, CodingKey { case format, name, colors, fonts, background, sourceLine, style, rules, shortStyle }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        format = try c.decode(String.self, forKey: .format)
        try Contract.require(format == Self.format, "Unsupported brand kit format “\(format)”.")
        name = try c.decode(String.self, forKey: .name)
        colors = try c.decode([Color].self, forKey: .colors); fonts = try c.decode([Font].self, forKey: .fonts)
        background = try c.decode(String.self, forKey: .background)
        sourceLine = try c.decodeIfPresent(SourceLine.self, forKey: .sourceLine) ?? SourceLine()
        style = try c.decodeIfPresent(String.self, forKey: .style) ?? ""
        rules = try c.decodeIfPresent([String].self, forKey: .rules) ?? []
        shortStyle = try c.decodeIfPresent(ShortStyle.self, forKey: .shortStyle)
        try validate()
    }

    public func color(_ role: String) -> String? { colors.first { $0.role == role }?.hex }
    public func font(_ role: String) -> Font? { fonts.first { $0.role == role } }

    public func validate() throws {
        try Contract.require(format == Self.format, "Unsupported brand kit format “\(format)”.")
        try Contract.require(!name.isEmpty && name.count <= 80, "Name the brand kit (up to 80 characters).")
        try Contract.require((1...24).contains(colors.count) && (1...16).contains(fonts.count), "A brand kit has 1 to 24 colours and 1 to 16 fonts.")
        for color in colors {
            try Contract.require(AnimationJob.role(color.role), "Invalid colour role “\(color.role)”.")
            try Contract.require(AnimationJob.hexColor(color.hex), "Colour “\(color.role)” must be like #7c3aed.")
            try Contract.require((color.name?.count ?? 0) <= 60 && (color.use?.count ?? 0) <= 300, "Colour “\(color.role)” has too long a description.")
        }
        for font in fonts {
            try Contract.require(AnimationJob.role(font.role), "Invalid font role “\(font.role)”.")
            try Contract.require(font.family.range(of: "^[A-Za-z0-9 _-]{1,64}$", options: .regularExpression) != nil, "Font “\(font.role)” must name a plain family.")
            try Contract.require((100...900).contains(font.weight) && ["normal", "italic"].contains(font.style), "Font “\(font.role)” has an invalid weight or style.")
            try Contract.require(font.minSize.map { (8...400).contains($0) } ?? true, "Font “\(font.role)” has an invalid smallest size.")
            if font.source == .uploaded {
                try Contract.require(font.file?.range(of: "^inputs/[a-f0-9]{64}\\.(ttf|otf|woff|woff2)$", options: .regularExpression) != nil, "Font “\(font.role)”: an uploaded font needs its file in inputs/.")
            } else {
                try Contract.require(font.file == nil, "Font “\(font.role)”: only uploaded fonts carry a file.")
            }
        }
        try Contract.require(Set(colors.map(\.role)).count == colors.count, "Each colour role may appear once.")
        try Contract.require(Set(fonts.map(\.role)).count == fonts.count, "Each font role may appear once.")
        for role in Self.requiredColorRoles { try Contract.require(color(role) != nil, "The kit needs a “\(role)” colour.") }
        for role in Self.textRoles { try Contract.require(font(role) != nil, "The kit needs a “\(role)” font.") }
        try Contract.require(background == "transparent" || AnimationJob.hexColor(background), "The kit background must be transparent or a colour.")
        try Contract.require(["center", "left"].contains(sourceLine.align), "The source line is centred or left-aligned.")
        try Contract.require(style.count <= 2_000, "The style is limited to 2,000 characters.")
        try Contract.require(rules.count <= 40 && rules.allSatisfy { !$0.isEmpty && $0.count <= 300 }, "Up to 40 rules of up to 300 characters.")
        try shortStyle?.validate()
    }
}

/// `job.json`: everything the animation worker needs for one round of notes.
public struct AnimationJob: Codable, Equatable, Sendable {
    public static let format = "cutgood.animation-job.v1"
    public static let defaultFps = 30
    public static let defaultMaxMinutes = 20
    public static let maxMinutes = 30
    public static let maxSide = 3840
    public static let maxPixels = 3840 * 2160
    public static let maxSeconds = 120
    public static let maxJobBytes = 2 * 1024 * 1024
    public static let maxPreviousBytes = 512 * 1024
    public static let maxPreviousFiles = 200
    public static let maxPreviousLogBytes = 64 * 1024
    public static let maxInputBytes = 100 * 1024 * 1024
    public static let maxInputsTotalBytes = 500 * 1024 * 1024
    public static let inputExtensions: Set<String> = ["png", "jpg", "jpeg", "webp", "gif", "svg", "heic", "mp4", "mov", "m4v", "ttf", "otf", "woff", "woff2", "json", "csv", "txt", "pdf"]
    public static let sourceExtensions: Set<String> = ["ts", "tsx", "json", "css", "md", "txt", "svg", "html"]

    public enum Want: String, Codable, Sendable { case animation, map, graphic }
    public enum Output: String, Codable, Sendable {
        case auto, h264
        case hevcAlpha = "hevc-alpha"
        case prores4444 = "prores-4444"
    }

    /// What the animation is for. Only the fingerprint is required, so a one-off needs no beat.
    public struct Subject: Codable, Equatable, Sendable {
        public var videoId: String?
        public var productionId: String?
        public var segmentId: String?
        public var beatId: String?
        /// `AnimationJob.beatFingerprint(words:see:)`: a changed beat is noticed.
        public var beatFingerprint: String
        public var want: Want
        public init(videoId: String? = nil, productionId: String? = nil, segmentId: String? = nil, beatId: String? = nil, beatFingerprint: String, want: Want) {
            self.videoId = videoId; self.productionId = productionId; self.segmentId = segmentId; self.beatId = beatId
            self.beatFingerprint = beatFingerprint; self.want = want
        }
    }
    public struct Brief: Codable, Equatable, Sendable {
        public var narration: String
        public var see: String
        public var brief: String
        /// Every word of the beat's stretch with when it is said, in seconds from the animation's
        /// start, so the animator sees the whole sentence's timing and not only the cue words.
        /// Empty when not known; then it is left out of `job.json`.
        public var spoken: [SpokenWord]
        /// The spoken words' times are estimated at 150 words a minute: there is no voiceover yet.
        public var spokenEstimated: Bool?
        public init(narration: String = "", see: String = "", brief: String = "", spoken: [SpokenWord] = [], spokenEstimated: Bool? = nil) {
            self.narration = narration; self.see = see; self.brief = brief; self.spoken = spoken; self.spokenEstimated = spokenEstimated
        }
        enum CodingKeys: String, CodingKey { case narration, see, brief, spoken, spokenEstimated }
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            narration = try c.decodeIfPresent(String.self, forKey: .narration) ?? ""
            see = try c.decodeIfPresent(String.self, forKey: .see) ?? ""
            brief = try c.decodeIfPresent(String.self, forKey: .brief) ?? ""
            spoken = try c.decodeIfPresent([SpokenWord].self, forKey: .spoken) ?? []
            spokenEstimated = try c.decodeIfPresent(Bool.self, forKey: .spokenEstimated)
        }
        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(narration, forKey: .narration); try c.encode(see, forKey: .see); try c.encode(brief, forKey: .brief)
            if !spoken.isEmpty { try c.encode(spoken, forKey: .spoken) }
            if spokenEstimated == true, !spoken.isEmpty { try c.encode(true, forKey: .spokenEstimated) }
        }
    }
    /// A word of the voiceover and when it is said, in seconds from the animation's start.
    public struct SpokenWord: Codable, Equatable, Sendable {
        public var word: String
        public var seconds: Double
    }
    /// At most this many spoken words go in a brief (two minutes at 150 a minute is 300).
    public static let maxSpokenWords = 600
    public struct Source: Codable, Equatable, Sendable {
        public var title: String
        public var url: String?
        public var note: String?
    }
    public struct Table: Codable, Equatable, Sendable {
        public var name: String
        public var columns: [String]
        /// Cells are strings, numbers or null.
        public var rows: [[JSONValue]]
        public var unit: String?
        public var source: Source
    }
    public struct Place: Codable, Equatable, Sendable {
        public var name: String
        public var lat: Double
        public var lon: Double
        public var iata: String?
    }
    public struct Fact: Codable, Equatable, Sendable {
        public var text: String
        public var source: Source
    }
    /// What the agent draws: it does not look anything up.
    public struct DataSet: Codable, Equatable, Sendable {
        public var tables: [Table]
        public var places: [Place]
        public var facts: [Fact]
        public init(tables: [Table] = [], places: [Place] = [], facts: [Fact] = []) { self.tables = tables; self.places = places; self.facts = facts }
        enum CodingKeys: String, CodingKey { case tables, places, facts }
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            tables = try c.decodeIfPresent([Table].self, forKey: .tables) ?? []
            places = try c.decodeIfPresent([Place].self, forKey: .places) ?? []
            facts = try c.decodeIfPresent([Fact].self, forKey: .facts) ?? []
        }
    }
    public enum Background: Equatable, Sendable, Codable {
        case transparent, kit
        case color(String)
        public init(from decoder: Decoder) throws {
            let value = try decoder.singleValueContainer().decode(String.self)
            switch value {
            case "transparent": self = .transparent
            case "kit": self = .kit
            default: self = .color(value)
            }
        }
        public func encode(to encoder: Encoder) throws {
            var c = encoder.singleValueContainer()
            switch self {
            case .transparent: try c.encode("transparent")
            case .kit: try c.encode("kit")
            case .color(let hex): try c.encode(hex)
            }
        }
    }
    public struct Canvas: Codable, Equatable, Sendable {
        public var width: Int
        public var height: Int
        public var fps: Int
        public var targetFrames: Int
        public var background: Background
        public init(width: Int, height: Int, fps: Int = AnimationJob.defaultFps, targetFrames: Int, background: Background = .kit) {
            self.width = width; self.height = height; self.fps = fps; self.targetFrames = targetFrames; self.background = background
        }
        enum CodingKeys: String, CodingKey { case width, height, fps, targetFrames, background }
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            width = try c.decode(Int.self, forKey: .width); height = try c.decode(Int.self, forKey: .height)
            fps = try c.decodeIfPresent(Int.self, forKey: .fps) ?? AnimationJob.defaultFps
            targetFrames = try c.decode(Int.self, forKey: .targetFrames)
            background = try c.decodeIfPresent(Background.self, forKey: .background) ?? .kit
        }
    }
    public struct Cue: Codable, Equatable, Sendable {
        public var name: String
        /// The narration word it lands on.
        public var word: String
        public var frame: Int
        /// The same moment in seconds from the animation's start (frame / fps), so the animator can
        /// reason in time too. Nil in jobs made before it was sent.
        public var seconds: Double?
        /// Its time is estimated at 150 words a minute: the voiceover is not recorded yet.
        public var estimated: Bool?
    }
    /// `free`, or `cued` with named moments on the voiceover.
    public enum Timing: Equatable, Sendable, Codable {
        case free
        case cued([Cue])
        enum CodingKeys: String, CodingKey { case mode, cues }
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            switch try c.decode(String.self, forKey: .mode) {
            case "free": self = .free
            case "cued": self = .cued(try c.decode([Cue].self, forKey: .cues))
            case let mode: throw CoreError.invalid("Unknown timing mode “\(mode)”.")
            }
        }
        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            switch self {
            case .free: try c.encode("free", forKey: .mode)
            case .cued(let cues): try c.encode("cued", forKey: .mode); try c.encode(cues, forKey: .cues)
            }
        }
    }
    public struct BrandSnapshot: Codable, Equatable, Sendable {
        /// The API kit version it was resolved from; nil for a stand-in kit file.
        public var version: Int?
        public var kit: AnimationBrand
        public init(version: Int?, kit: AnimationBrand) { self.version = version; self.kit = kit }
        enum CodingKeys: String, CodingKey { case version, kit }
        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(version, forKey: .version); try c.encode(kit, forKey: .kit)
        }
    }
    /// A file in the job's `inputs/`, named by its content hash.
    public struct InputFile: Codable, Equatable, Sendable {
        public var sha256: String
        /// Exactly `inputs/<sha256>.<ext>`.
        public var path: String
        public var mediaType: String
        public var bytes: Int
        public init(sha256: String, path: String, mediaType: String, bytes: Int) { self.sha256 = sha256; self.path = path; self.mediaType = mediaType; self.bytes = bytes }
    }
    public struct Asset: Codable, Equatable, Sendable {
        public enum Kind: String, Codable, Sendable { case cutout, logo, icon, meme, artwork, other }
        public var name: String
        public var kind: Kind
        public var file: InputFile
        public var description: String?
        public var tags: [String]
        public var transparent: Bool
        public var origin: String?
        public var licence: String?
        enum CodingKeys: String, CodingKey { case name, kind, file, description, tags, transparent, origin, licence }
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            name = try c.decode(String.self, forKey: .name); kind = try c.decode(Kind.self, forKey: .kind)
            file = try c.decode(InputFile.self, forKey: .file); description = try c.decodeIfPresent(String.self, forKey: .description)
            tags = try c.decodeIfPresent([String].self, forKey: .tags) ?? []
            transparent = try c.decodeIfPresent(Bool.self, forKey: .transparent) ?? false
            origin = try c.decodeIfPresent(String.self, forKey: .origin); licence = try c.decodeIfPresent(String.self, forKey: .licence)
        }
    }
    /// A picture brought in through the conversation: nothing is ever fetched while rendering.
    public struct Attachment: Codable, Equatable, Sendable {
        public var name: String
        public var file: InputFile
        public var note: String?
        public init(name: String, file: InputFile, note: String? = nil) { self.name = name; self.file = file; self.note = note }
    }
    public struct Message: Codable, Equatable, Sendable {
        public enum From: String, Codable, Sendable { case simon, agent }
        public var from: From
        public var round: Int
        public var text: String
        public init(from: From, round: Int, text: String) { self.from = from; self.round = round; self.text = text }
    }
    /// The last round's source, inline, so the worker keeps nothing between rounds.
    public struct Previous: Codable, Equatable, Sendable {
        public var round: Int
        /// Workspace-relative path to file text.
        public var files: [String: String]
        public var log: String
        public init(round: Int, files: [String: String], log: String = "") { self.round = round; self.files = files; self.log = log }
        enum CodingKeys: String, CodingKey { case round, files, log }
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            round = try c.decode(Int.self, forKey: .round); files = try c.decode([String: String].self, forKey: .files)
            log = try c.decodeIfPresent(String.self, forKey: .log) ?? ""
        }
    }
    public struct Engine: Codable, Equatable, Sendable {
        public enum CLI: String, Codable, Sendable { case claude, codex }
        /// The animation library that makes the job. `animate`: the Remotion worker in
        /// apps/animate. `dreamMachine`: apps/dream-machine, an HTML scene the AI makes its own
        /// way (HyperFrames). `toybox`: lo-fi Three.js scenes. All deliver the same result; a worker older than a library
        /// ignores the field and makes the job with `animate`.
        public enum Library: String, Codable, Sendable, CaseIterable {
            case animate
            case dreamMachine = "dream-machine"
            case blender
            case toybox
            /// A name this version doesn't know (a newer library) reads as Animate.
            public init(from decoder: Decoder) throws {
                self = Library(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .animate
            }
        }
        public var library: Library
        public var cli: CLI
        public var model: String?
        public var effort: String?
        public init(library: Library = .animate, cli: CLI = .claude, model: String? = nil, effort: String? = nil) {
            self.library = library; self.cli = cli; self.model = model; self.effort = effort
        }
        enum CodingKeys: String, CodingKey { case library, cli, model, effort }
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            library = try c.decodeIfPresent(Library.self, forKey: .library) ?? .animate
            cli = try c.decodeIfPresent(CLI.self, forKey: .cli) ?? .claude
            model = try c.decodeIfPresent(String.self, forKey: .model); effort = try c.decodeIfPresent(String.self, forKey: .effort)
        }
    }
    /// The selected animation look, for a main video or a reel's beat:
    /// `text` replaces the channel's long-form look in what the agent is told; `safeArea` is where a
    /// vertical frame is covered (`SafeArea.vertical` when nil). Every beat of a reel carries the same.
    public struct Style: Codable, Equatable, Sendable {
        public struct LibraryReference: Codable, Equatable, Sendable {
            public var itemId: String
            public var version: Int
            public init(itemId: String, version: Int) { self.itemId = itemId; self.version = version }
            enum CodingKeys: String, CodingKey { case itemId = "item_id", version }
        }
        public var library: LibraryReference?
        public static let maxText = 12_000
        public var name: String
        public var text: String
        public var safeArea: AnimationBrand.SafeArea?
        public init(name: String, text: String, safeArea: AnimationBrand.SafeArea? = nil) { self.name = name; self.text = text; self.safeArea = safeArea }
        /// A preset of the kit's short styles as a job carries it (`styleFromPreset` in job.ts).
        public init(preset: AnimationBrand.ShortStyle.Preset) { self.init(name: preset.name, text: preset.text, safeArea: preset.safeArea) }
    }
    /// The beats of one reel, made to cut together: the busiest beat is made first (`master`); the others
    /// (`derived`) start from its scene and change only what they show. Beats with the same master can
    /// run at the same time.
    public struct Series: Codable, Equatable, Sendable {
        public static let maxBeats = 100
        public static let maxMasterPictures = 64
        public enum Role: String, Codable, Sendable { case master, derived }
        /// This beat's place in the reel: beat `n` of `of`.
        public struct Beat: Codable, Equatable, Sendable {
            public var n: Int
            public var of: Int
            public init(n: Int, of: Int) { self.n = n; self.of = of }
        }
        /// A picture of the master's scene (an image it made), put back at `path` in the derived beat's scene.
        public struct Picture: Codable, Equatable, Sendable {
            /// Where it was in the master's scene: `assets/plane.png`.
            public var path: String
            public var file: InputFile
        }
        /// The master a derived beat starts from: its source inline (like `Previous.files`), the pictures it
        /// used, and a still of it to compare against.
        public struct Master: Codable, Equatable, Sendable {
            public var animationId: String
            /// The master's round of notes the source is from.
            public var round: Int
            /// Path to file text: Dream Machine's `index.html` and `BRIEF.md`, or Animate's `src/…`.
            public var files: [String: String]
            public var pictures: [Picture]
            /// Its poster, in `inputs/`.
            public var poster: InputFile?
            enum CodingKeys: String, CodingKey { case animationId, round, files, pictures, poster }
            public init(from decoder: Decoder) throws {
                let c = try decoder.container(keyedBy: CodingKeys.self)
                animationId = try c.decode(String.self, forKey: .animationId); round = try c.decode(Int.self, forKey: .round)
                files = try c.decode([String: String].self, forKey: .files)
                pictures = try c.decodeIfPresent([Picture].self, forKey: .pictures) ?? []
                poster = try c.decodeIfPresent(InputFile.self, forKey: .poster)
            }
            /// Every input it names, for the job folder's `inputs/`.
            public var inputs: [InputFile] { pictures.map(\.file) + (poster.map { [$0] } ?? []) }
        }
        /// Shared by every beat of the reel.
        public var id: String
        public var role: Role
        public var beat: Beat?
        /// A derived beat's master; nil for the master itself.
        public var master: Master?
        /// The last frame of the beat before, as the viewer sees it at the cut (in `inputs/`): this beat's
        /// first frame must be exactly this picture. Nil for the reel's first beat, or one after footage.
        public var opening: InputFile?
        /// The first frame of the beat after, when it is already made: this beat's last frame must be exactly it.
        public var closing: InputFile?
        /// True: footage plays between the beat `opening` is from and this one, so it is not a cut between
        /// them: the drawing picks up where it was left, and the cut in from footage lands on it.
        public var resumes: Bool?
        /// Every input the series names: the master's pictures and still, the opening and closing frames.
        public var inputs: [InputFile] { (master?.inputs ?? []) + [opening, closing].compactMap { $0 } }
    }

    /// Time is the only limit: the last good round when it runs out is the result.
    public struct Limits: Codable, Equatable, Sendable {
        public var maxMinutes: Int
        public init(maxMinutes: Int = AnimationJob.defaultMaxMinutes) { self.maxMinutes = maxMinutes }
        enum CodingKeys: String, CodingKey { case maxMinutes }
        public init(from decoder: Decoder) throws {
            maxMinutes = try decoder.container(keyedBy: CodingKeys.self).decodeIfPresent(Int.self, forKey: .maxMinutes) ?? AnimationJob.defaultMaxMinutes
        }
    }

    public var format: String
    public var jobId: String
    public var animationId: String
    /// 1 for the first build; each round of notes adds one.
    public var round: Int
    /// ISO 8601 with an offset, kept as written.
    public var createdAt: String
    public var subject: Subject
    public var brief: Brief
    public var data: DataSet
    public var canvas: Canvas
    public var timing: Timing
    public var brand: BrandSnapshot
    public var assets: [Asset]
    public var attachments: [Attachment]
    public var conversation: [Message]
    /// This round's notes; empty on a first build.
    public var notes: String
    public var previous: Previous?
    /// The owner's retime: when given, no agent runs; the worker renders `previous` with it.
    public var retime: AnimationRetime?
    /// A motion graphic (Phase 8): when given, no agent runs; the worker renders the kit's template.
    public var graphic: MotionGraphic?
    /// A reel's short style, resolved; nil for the channel's long-form look. A worker older than reels ignores it.
    public var style: Style?
    /// The reel this beat belongs to, and whether it is the master or derived from it. Ignored by older workers.
    public var series: Series?
    public var engine: Engine
    public var limits: Limits
    public var output: Output

    public init(jobId: String, animationId: String, round: Int = 1, createdAt: String, subject: Subject, brief: Brief, data: DataSet = DataSet(), canvas: Canvas,
                timing: Timing = .free, brand: BrandSnapshot, assets: [Asset] = [], attachments: [Attachment] = [], conversation: [Message] = [],
                notes: String = "", previous: Previous? = nil, retime: AnimationRetime? = nil, graphic: MotionGraphic? = nil, style: Style? = nil, series: Series? = nil,
                engine: Engine = Engine(), limits: Limits = Limits(), output: Output = .auto) {
        self.format = Self.format; self.jobId = jobId; self.animationId = animationId; self.round = round; self.createdAt = createdAt
        self.subject = subject; self.brief = brief; self.data = data; self.canvas = canvas; self.timing = timing; self.brand = brand
        self.assets = assets; self.attachments = attachments; self.conversation = conversation; self.notes = notes; self.previous = previous
        self.retime = retime; self.graphic = graphic; self.style = style; self.series = series; self.engine = engine; self.limits = limits; self.output = output
    }

    enum CodingKeys: String, CodingKey {
        case format, jobId, animationId, round, createdAt, subject, brief, data, canvas, timing, brand, assets, attachments, conversation, notes, previous, retime, graphic, style, series, engine, limits, output
    }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        format = try c.decode(String.self, forKey: .format)
        try Self.requireFormat(format, Self.format, family: "cutgood.animation-job.", noun: "animation job")
        jobId = try c.decode(String.self, forKey: .jobId); animationId = try c.decode(String.self, forKey: .animationId)
        round = try c.decode(Int.self, forKey: .round); createdAt = try c.decode(String.self, forKey: .createdAt)
        subject = try c.decode(Subject.self, forKey: .subject); brief = try c.decode(Brief.self, forKey: .brief)
        data = try c.decodeIfPresent(DataSet.self, forKey: .data) ?? DataSet()
        canvas = try c.decode(Canvas.self, forKey: .canvas)
        timing = try c.decodeIfPresent(Timing.self, forKey: .timing) ?? .free
        brand = try c.decode(BrandSnapshot.self, forKey: .brand)
        assets = try c.decodeIfPresent([Asset].self, forKey: .assets) ?? []
        attachments = try c.decodeIfPresent([Attachment].self, forKey: .attachments) ?? []
        conversation = try c.decodeIfPresent([Message].self, forKey: .conversation) ?? []
        notes = try c.decodeIfPresent(String.self, forKey: .notes) ?? ""
        previous = try c.decodeIfPresent(Previous.self, forKey: .previous)
        retime = try c.decodeIfPresent(AnimationRetime.self, forKey: .retime)
        graphic = try c.decodeIfPresent(MotionGraphic.self, forKey: .graphic)
        style = try c.decodeIfPresent(Style.self, forKey: .style)
        series = try c.decodeIfPresent(Series.self, forKey: .series)
        engine = try c.decodeIfPresent(Engine.self, forKey: .engine) ?? Engine()
        limits = try c.decodeIfPresent(Limits.self, forKey: .limits) ?? Limits()
        output = try c.decodeIfPresent(Output.self, forKey: .output) ?? .auto
        try validate()
    }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(format, forKey: .format); try c.encode(jobId, forKey: .jobId); try c.encode(animationId, forKey: .animationId)
        try c.encode(round, forKey: .round); try c.encode(createdAt, forKey: .createdAt); try c.encode(subject, forKey: .subject)
        try c.encode(brief, forKey: .brief); try c.encode(data, forKey: .data); try c.encode(canvas, forKey: .canvas); try c.encode(timing, forKey: .timing)
        try c.encode(brand, forKey: .brand); try c.encode(assets, forKey: .assets); try c.encode(attachments, forKey: .attachments)
        try c.encode(conversation, forKey: .conversation); try c.encode(notes, forKey: .notes); try c.encode(previous, forKey: .previous)
        try c.encodeIfPresent(retime, forKey: .retime)
        try c.encodeIfPresent(graphic, forKey: .graphic)
        try c.encodeIfPresent(style, forKey: .style); try c.encodeIfPresent(series, forKey: .series)
        try c.encode(engine, forKey: .engine); try c.encode(limits, forKey: .limits); try c.encode(output, forKey: .output)
    }

    /// Reads `job.json`, refusing one over 2 MB.
    public static func decode(_ data: Data) throws -> AnimationJob {
        try Contract.require(data.count <= maxJobBytes, "job.json is larger than 2 MB.")
        return try JSONDecoder().decode(AnimationJob.self, from: data)
    }
    public func encoded() throws -> Data {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(self)
    }

    // MARK: Reading

    /// The background drawn on: `kit` resolves to the kit's own.
    public var resolvedBackground: String {
        switch canvas.background {
        case .transparent: "transparent"
        case .kit: brand.kit.background
        case .color(let hex): hex
        }
    }
    /// sha256 (hex) of a beat's words and what should be seen, joined by a newline.
    public static func beatFingerprint(words: String, see: String) -> String {
        SHA256.hash(data: Data("\(words)\n\(see)".utf8)).map { String(format: "%02x", $0) }.joined()
    }

    // MARK: Validation

    public func validate() throws {
        try Self.requireFormat(format, Self.format, family: "cutgood.animation-job.", noun: "animation job")
        try Contract.require(Contract.identifier(jobId) && Contract.identifier(animationId), "Invalid job or animation id.")
        try Contract.require((1...1_000).contains(round), "Invalid round.")
        try Contract.require(Self.timestamp(createdAt), "Invalid job time “\(createdAt)”.")
        for id in [subject.videoId, subject.productionId, subject.segmentId, subject.beatId].compactMap({ $0 }) {
            try Contract.require(Contract.identifier(id), "Invalid subject id “\(id)”.")
        }
        try Contract.require(Contract.hash(subject.beatFingerprint), "The beat fingerprint must be a sha256.")
        try Contract.require(brief.narration.count <= 4_000 && brief.see.count <= 2_000 && brief.brief.count <= 8_000, "The brief is too long.")
        try Contract.require(brief.spoken.count <= Self.maxSpokenWords && brief.spoken.allSatisfy { !$0.word.isEmpty && $0.word.count <= 100 && $0.seconds.isFinite && $0.seconds >= 0 },
                             "The spoken words are limited to \(Self.maxSpokenWords), each with a time.")
        try Contract.require(!(brief.narration + brief.see + brief.brief).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                             "The brief is empty: give the narration, what should be seen, or a brief.")
        try validateData()
        try validateCanvas()
        if case .cued(let cues) = timing {
            try Contract.require((1...100).contains(cues.count), "Cued timing needs 1 to 100 cues.")
            try Contract.require(Set(cues.map(\.name)).count == cues.count, "Each cue name may appear once.")
            for cue in cues {
                try Contract.require(cue.name.range(of: "^[a-z][a-z0-9-]{0,47}$", options: .regularExpression) != nil && !cue.word.isEmpty && cue.word.count <= 100, "Invalid cue “\(cue.name)”.")
                try Contract.require(cue.frame >= 0 && cue.frame < canvas.targetFrames, "Cue “\(cue.name)” at frame \(cue.frame) is after the last frame (\(canvas.targetFrames - 1)).")
                try Contract.require(cue.seconds.map { $0.isFinite && $0 >= 0 } ?? true, "Cue “\(cue.name)” has an invalid time.")
            }
        }
        try Contract.require(brand.version.map { $0 >= 1 } ?? true, "Invalid brand kit version.")
        try brand.kit.validate()
        try Contract.require(assets.count <= 64 && attachments.count <= 32, "Up to 64 assets and 32 attachments.")
        for asset in assets {
            try Contract.require(!asset.name.isEmpty && asset.name.count <= 120 && asset.tags.count <= 20, "Invalid asset “\(asset.name)”.")
            try Self.validateInput(asset.file)
        }
        for attachment in attachments {
            try Contract.require(!attachment.name.isEmpty && attachment.name.count <= 120, "Invalid attachment “\(attachment.name)”.")
            try Self.validateInput(attachment.file)
        }
        try validateReel()
        var sizes: [String: Int] = [:]
        for file in assets.map(\.file) + attachments.map(\.file) + (series?.inputs ?? []) { sizes[file.sha256] = file.bytes }
        try Contract.require(sizes.values.reduce(0, +) <= Self.maxInputsTotalBytes, "The inputs total more than 500 MB.")
        try Contract.require(conversation.count <= 200 && conversation.allSatisfy { $0.round >= 1 && !$0.text.isEmpty && $0.text.count <= 8_000 }, "Invalid conversation.")
        try Contract.require(notes.count <= 8_000, "The notes are limited to 8,000 characters.")
        if let previous {
            try Contract.require(round > 1, "Round 1 has no previous round.")
            try Contract.require(previous.round >= 1 && previous.round < round, "The previous round must be before round \(round).")
            try Contract.require(!previous.files.isEmpty && previous.files.count <= Self.maxPreviousFiles, "The previous round carries 1 to \(Self.maxPreviousFiles) files.")
            try Self.validateSourceFiles(previous.files, owner: "The previous round’s")
            try Contract.require(previous.log.utf8.count <= Self.maxPreviousLogBytes, "The previous round’s log is larger than 64 KB.")
        }
        try Contract.require(retime == nil || previous != nil, "A retime renders the previous round’s source, so it needs previous.")
        if let graphic {
            try graphic.validate()
            try Contract.require(retime == nil, "A job is a graphic or a retime, not both.")
            let needs = graphic.length(fps: canvas.fps)
            try Contract.require(needs <= canvas.targetFrames, "The graphic needs \(needs) frames (until its exit has played); the canvas has \(canvas.targetFrames).")
            if let asset = graphic.asset {
                try Contract.require((assets.map(\.name) + attachments.map(\.name)).contains { $0.lowercased() == asset.lowercased() },
                                     "The graphic's picture “\(asset)” is not among the job's assets or attachments.")
            }
        }
        try Contract.require(engine.model.map { $0.range(of: "^[A-Za-z0-9._:\\[\\]-]{1,64}$", options: .regularExpression) != nil } ?? true, "Invalid model name.")
        try Contract.require(engine.effort.map { $0.range(of: "^[a-z]{1,16}$", options: .regularExpression) != nil } ?? true, "Invalid effort level.")
        try Contract.require((1...Self.maxMinutes).contains(limits.maxMinutes), "A job may run for 1 to \(Self.maxMinutes) minutes.")
        try Contract.require(!(output == .h264 && resolvedBackground == "transparent"), "H.264 has no alpha channel: a transparent background needs hevc-alpha or prores-4444.")
    }

    /// The short style and the series: a derived beat has its master, the master has none.
    private func validateReel() throws {
        if let style {
            try Contract.require(!style.name.isEmpty && style.name.count <= 80, "Name the short style (up to 80 characters).")
            try Contract.require(!style.text.isEmpty && style.text.count <= Style.maxText, "The short style's text is 1 to \(Style.maxText) characters.")
            try style.safeArea?.validate()
        }
        guard let series else { return }
        try Contract.require(Contract.identifier(series.id), "Invalid series id “\(series.id)”.")
        for frame in [series.opening, series.closing].compactMap({ $0 }) { try Self.validateInput(frame) }
        if let beat = series.beat {
            try Contract.require(beat.n >= 1 && (1...Series.maxBeats).contains(beat.of), "A reel has 1 to \(Series.maxBeats) beats.")
            try Contract.require(beat.n <= beat.of, "Beat \(beat.n) of \(beat.of) is past the last beat.")
        }
        switch (series.role, series.master) {
        case (.derived, nil): throw CoreError.invalid("A derived beat needs its master’s scene to start from.")
        case (.master, .some): throw CoreError.invalid("The master beat is not derived from another.")
        default: break
        }
        guard let master = series.master else { return }
        try Contract.require(Contract.identifier(master.animationId) && (1...1_000).contains(master.round), "Invalid master animation or round.")
        try Self.validateSourceFiles(master.files, owner: "The master’s")
        try Contract.require(master.pictures.count <= Series.maxMasterPictures, "A master carries up to \(Series.maxMasterPictures) pictures.")
        for picture in master.pictures {
            if let reason = Self.unsafePathReason(picture.path) { throw CoreError.invalid("Path “\(picture.path)” \(reason).") }
        }
        for file in master.inputs { try Self.validateInput(file) }
    }

    /// Source text carried inline (`previous.files`, `series.master.files`): 1 to 200 safe paths, 512 KB in all.
    static func validateSourceFiles(_ files: [String: String], owner: String) throws {
        try Contract.require(!files.isEmpty && files.count <= maxPreviousFiles, "\(owner) source carries 1 to \(maxPreviousFiles) files.")
        for path in files.keys.sorted() {
            if let reason = unsafePathReason(path) { throw CoreError.invalid("Path “\(path)” \(reason).") }
            try Contract.require(sourceExtensions.contains(String(path.split(separator: ".").last ?? "")), "Path “\(path)” is not a source file.")
        }
        let total = files.values.reduce(0) { $0 + $1.utf8.count }
        try Contract.require(total <= maxPreviousBytes, "\(owner) files are \(total) bytes; the limit is \(maxPreviousBytes) (512 KB).")
    }

    private func validateCanvas() throws {
        for (side, value) in [("width", canvas.width), ("height", canvas.height)] {
            try Contract.require((16...Self.maxSide).contains(value), "Canvas \(side) \(value) must be 16 to \(Self.maxSide).")
            try Contract.require(value % 2 == 0, "Canvas \(side) \(value) must be even.")
        }
        try Contract.require(canvas.width * canvas.height <= Self.maxPixels, "Canvas \(canvas.width)×\(canvas.height) is larger than 3840×2160.")
        try Contract.require((12...60).contains(canvas.fps), "Canvas frame rate must be 12 to 60.")
        try Contract.require(canvas.targetFrames >= 1 && canvas.targetFrames <= canvas.fps * Self.maxSeconds, "\(canvas.targetFrames) frames at \(canvas.fps) fps is longer than \(Self.maxSeconds) s.")
        if case .color(let hex) = canvas.background { try Contract.require(Self.hexColor(hex), "The canvas background must be transparent, kit or a colour.") }
    }

    private func validateData() throws {
        try Contract.require(data.tables.count <= 20 && data.places.count <= 200 && data.facts.count <= 50, "Too much data: up to 20 tables, 200 places and 50 facts.")
        for table in data.tables {
            try Contract.require(!table.name.isEmpty && table.name.count <= 120, "Invalid table name.")
            try Contract.require((1...50).contains(table.columns.count) && table.rows.count <= 2_000, "Table “\(table.name)” has too many columns or rows.")
            for (i, row) in table.rows.enumerated() {
                try Contract.require(row.count == table.columns.count, "Row \(i + 1) of “\(table.name)” has \(row.count) cells for \(table.columns.count) columns.")
                for cell in row {
                    switch cell {
                    case .null, .number: break
                    case .string(let text): try Contract.require(text.count <= 200, "A cell of “\(table.name)” is too long.")
                    default: throw CoreError.invalid("A cell of “\(table.name)” must be a string, a number or null.")
                    }
                }
            }
            try Self.validateSource(table.source)
        }
        for place in data.places {
            try Contract.require(!place.name.isEmpty && (-90...90).contains(place.lat) && (-180...180).contains(place.lon), "Invalid place “\(place.name)”.")
            try Contract.require(place.iata.map { $0.range(of: "^[A-Z]{3}$", options: .regularExpression) != nil } ?? true, "Invalid IATA code for “\(place.name)”.")
        }
        for fact in data.facts {
            try Contract.require(!fact.text.isEmpty && fact.text.count <= 1_000, "Invalid fact.")
            try Self.validateSource(fact.source)
        }
    }

    static func validateSource(_ source: Source) throws {
        try Contract.require(!source.title.isEmpty && source.title.count <= 300, "Every table and fact needs a source title.")
        try Contract.require(source.url.map { $0.count <= 2_000 && $0.range(of: "^https?://\\S+$", options: .regularExpression) != nil } ?? true, "A source URL must be http or https.")
        try Contract.require((source.note?.count ?? 0) <= 2_000, "A source note is limited to 2,000 characters.")
    }

    static func validateInput(_ file: InputFile) throws {
        if let reason = unsafePathReason(file.path, under: "inputs") { throw CoreError.invalid("Path “\(file.path)” \(reason).") }
        try Contract.require(Contract.hash(file.sha256), "An input’s sha256 must be lower-case hex.")
        let name = file.path.dropFirst("inputs/".count)
        let parts = name.split(separator: ".", maxSplits: 1)
        try Contract.require(parts.count == 2 && parts[0] == Substring(file.sha256), "Path “\(file.path)” must be inputs/<sha256>.<ext> with this file’s sha256.")
        try Contract.require(inputExtensions.contains(String(parts[1])), "Path “\(file.path)”: .\(parts[1]) is not an accepted input type.")
        try Contract.require(file.mediaType.range(of: "^[a-z]+/[a-z0-9.+-]+$", options: .regularExpression) != nil, "Invalid media type “\(file.mediaType)”.")
        try Contract.require(file.bytes >= 1 && file.bytes <= maxInputBytes, "An input must be 1 byte to 100 MB.")
    }

    /// Why a relative path is unsafe, or nil when it is fine: never absolute, never a drive letter or `~`,
    /// never `..`, `.` or an empty segment, never a backslash or control character, inside `under/` when given.
    public static func unsafePathReason(_ path: String, under: String? = nil) -> String? {
        guard !path.isEmpty, path.count <= 256 else { return "must be 1 to 256 characters" }
        if path.unicodeScalars.contains(where: { $0.value < 0x20 || $0 == "\\" }) { return "must not contain a backslash or control characters" }
        if path.hasPrefix("/") || path.hasPrefix("~") || path.range(of: "^[A-Za-z]:", options: .regularExpression) != nil { return "must be relative, not absolute" }
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        if parts.contains("..") { return "must not contain “..”" }
        if parts.contains(where: { $0.isEmpty || $0 == "." }) { return "must not contain empty or “.” segments" }
        if let under, parts.count < 2 || parts[0] != Substring(under) { return "must be inside \(under)/" }
        return nil
    }

    static func requireFormat(_ format: String, _ expected: String, family: String, noun: String) throws {
        guard format != expected else { return }
        if format.hasPrefix(family) { throw CoreError.invalid("Unsupported \(noun) format “\(format)”: it was written by a newer CutGood.") }
        throw CoreError.invalid("Not an \(noun): format is “\(format)”.")
    }
    static func role(_ value: String) -> Bool { value.range(of: "^[a-z][a-z0-9-]{0,31}$", options: .regularExpression) != nil }
    static func hexColor(_ value: String) -> Bool { value.range(of: "^#[0-9a-fA-F]{6}$", options: .regularExpression) != nil }
    static func timestamp(_ value: String) -> Bool {
        let formatter = ISO8601DateFormatter()
        if formatter.date(from: value) != nil { return true }
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.date(from: value) != nil
    }
}

/// `animation.json`: what the worker made for one job. The video is the agent's last good round.
public struct AnimationResult: Codable, Equatable, Sendable {
    public static let format = "cutgood.animation.v1"

    public enum Ended: String, Codable, Sendable { case finished, timeLimit, cancelled, failed }

    public struct MadeBy: Codable, Equatable, Sendable {
        /// Absent from results written before there was a choice of library (Animate).
        public var library: AnimationJob.Engine.Library?
        public var cli: AnimationJob.Engine.CLI
        public var model: String?
        public var effort: String?
        /// The kit's version, `KIT_VERSION` in apps/graphics/src/kit.
        public var kit: String
        public var brandVersion: Int?
        enum CodingKeys: String, CodingKey { case library, cli, model, effort, kit, brandVersion }
        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encodeIfPresent(library, forKey: .library); try c.encode(cli, forKey: .cli); try c.encodeIfPresent(model, forKey: .model); try c.encodeIfPresent(effort, forKey: .effort)
            try c.encode(kit, forKey: .kit); try c.encode(brandVersion, forKey: .brandVersion)
        }
    }
    /// The worker's measurements of the file.
    public struct Video: Codable, Equatable, Sendable {
        public enum Format: String, Codable, Sendable {
            case h264
            case hevcAlpha = "hevc-alpha"
            case prores4444 = "prores-4444"
        }
        public var file: String
        public var format: Format
        public var width: Int
        public var height: Int
        public var fps: Int
        public var frames: Int
        public var alpha: Bool
        public var bytes: Int
        public var sha256: String
    }
    public struct Poster: Codable, Equatable, Sendable { public var file: String; public var frame: Int }
    public struct Strip: Codable, Equatable, Sendable { public var file: String; public var frames: [Int] }
    public struct SourceFile: Codable, Equatable, Sendable { public var path: String; public var sha256: String; public var bytes: Int }
    public struct Source: Codable, Equatable, Sendable {
        /// Relative to `source/`.
        public var entry: String
        public var compositionId: String
        public var files: [SourceFile]
    }
    /// One of the agent's rounds inside the job. Good: it rendered and passed the worker's checks.
    public struct Round: Codable, Equatable, Sendable {
        public var n: Int
        public var good: Bool
        public var frames: [Int]
        /// `stills/r<n>/f<frame>.png`.
        public var stills: [String]
        public var seen: [String]
        public var changed: [String]
        enum CodingKeys: String, CodingKey { case n, good, frames, stills, seen, changed }
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            n = try c.decode(Int.self, forKey: .n); good = try c.decode(Bool.self, forKey: .good)
            frames = try c.decodeIfPresent([Int].self, forKey: .frames) ?? []; stills = try c.decodeIfPresent([String].self, forKey: .stills) ?? []
            seen = try c.decodeIfPresent([String].self, forKey: .seen) ?? []; changed = try c.decodeIfPresent([String].self, forKey: .changed) ?? []
        }
    }
    public struct CheckIssue: Codable, Equatable, Sendable {
        public var frame: Int
        /// `overlap`, `outside-safe` or `small-text`.
        public var kind: String
        public var boxes: [String]
        public var message: String
    }
    public struct Checks: Codable, Equatable, Sendable { public var frames: [Int]; public var issues: [CheckIssue] }
    public struct ProposedAsset: Codable, Equatable, Sendable {
        public var name: String
        /// `icon`, `artwork` or `other`.
        public var kind: String
        /// `proposed/…`.
        public var file: String
        public var description: String?
    }
    public struct Usage: Codable, Equatable, Sendable { public var minutes: Double; public var renders: Int }

    public var format: String
    public var animationId: String
    public var jobId: String
    /// The job's round of notes.
    public var round: Int
    public var createdAt: String
    public var ended: Ended
    /// The agent round the video is from (the last good one); nil when none was good.
    public var deliveredRound: Int?
    public var error: String?
    public var madeBy: MadeBy
    public var video: Video?
    public var poster: Poster?
    public var strip: Strip?
    public var source: Source?
    public var summary: String
    public var rounds: [Round]
    public var checks: Checks?
    public var proposedAssets: [ProposedAsset]
    public var usage: Usage
    /// The owner's retime was rendered, with no agent.
    public var retimed: Bool
    /// The delivered source's scenes and sound cues, the sounds' files filled in; nil for code without them.
    public var timings: AnimationTimings?
    /// The retime the video was rendered with.
    public var retime: AnimationRetime?
    /// Why some picked sounds have no file.
    public var soundsError: String?
    /// The live preview, `preview/index.html`, when it built.
    public var preview: Preview?
    /// The motion graphic rendered, when the job was one.
    public var graphic: MotionGraphic?
    public struct Preview: Codable, Equatable, Sendable { public var file: String; public var bytes: Int }

    enum CodingKeys: String, CodingKey {
        case format, animationId, jobId, round, createdAt, ended, deliveredRound, error, madeBy, video, poster, strip, source, summary, rounds, checks, proposedAssets, usage
        case retimed, timings, retime, soundsError, preview, graphic
    }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        format = try c.decode(String.self, forKey: .format)
        try AnimationJob.requireFormat(format, Self.format, family: "cutgood.animation.", noun: "animation result")
        animationId = try c.decode(String.self, forKey: .animationId); jobId = try c.decode(String.self, forKey: .jobId)
        round = try c.decode(Int.self, forKey: .round); createdAt = try c.decode(String.self, forKey: .createdAt)
        ended = try c.decode(Ended.self, forKey: .ended); deliveredRound = try c.decodeIfPresent(Int.self, forKey: .deliveredRound)
        error = try c.decodeIfPresent(String.self, forKey: .error); madeBy = try c.decode(MadeBy.self, forKey: .madeBy)
        video = try c.decodeIfPresent(Video.self, forKey: .video); poster = try c.decodeIfPresent(Poster.self, forKey: .poster)
        strip = try c.decodeIfPresent(Strip.self, forKey: .strip); source = try c.decodeIfPresent(Source.self, forKey: .source)
        summary = try c.decode(String.self, forKey: .summary)
        rounds = try c.decodeIfPresent([Round].self, forKey: .rounds) ?? []
        checks = try c.decodeIfPresent(Checks.self, forKey: .checks)
        proposedAssets = try c.decodeIfPresent([ProposedAsset].self, forKey: .proposedAssets) ?? []
        usage = try c.decode(Usage.self, forKey: .usage)
        retimed = try c.decodeIfPresent(Bool.self, forKey: .retimed) ?? false
        timings = try c.decodeIfPresent(AnimationTimings.self, forKey: .timings)
        retime = try c.decodeIfPresent(AnimationRetime.self, forKey: .retime)
        soundsError = try c.decodeIfPresent(String.self, forKey: .soundsError)
        preview = try c.decodeIfPresent(Preview.self, forKey: .preview)
        graphic = try c.decodeIfPresent(MotionGraphic.self, forKey: .graphic)
        try validate()
    }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(format, forKey: .format); try c.encode(animationId, forKey: .animationId); try c.encode(jobId, forKey: .jobId)
        try c.encode(round, forKey: .round); try c.encode(createdAt, forKey: .createdAt); try c.encode(ended, forKey: .ended)
        try c.encode(deliveredRound, forKey: .deliveredRound); try c.encodeIfPresent(error, forKey: .error); try c.encode(madeBy, forKey: .madeBy)
        try c.encode(video, forKey: .video); try c.encode(poster, forKey: .poster); try c.encode(strip, forKey: .strip); try c.encode(source, forKey: .source)
        try c.encode(summary, forKey: .summary); try c.encode(rounds, forKey: .rounds); try c.encode(checks, forKey: .checks)
        try c.encode(proposedAssets, forKey: .proposedAssets); try c.encode(usage, forKey: .usage)
        try c.encode(retimed, forKey: .retimed); try c.encodeIfPresent(timings, forKey: .timings); try c.encodeIfPresent(retime, forKey: .retime)
        try c.encodeIfPresent(soundsError, forKey: .soundsError); try c.encodeIfPresent(preview, forKey: .preview)
        try c.encodeIfPresent(graphic, forKey: .graphic)
    }

    public static func decode(_ data: Data) throws -> AnimationResult { try JSONDecoder().decode(AnimationResult.self, from: data) }

    /// The last round that rendered and passed the worker's checks.
    public var lastGoodRound: Round? { rounds.last { $0.good } }

    public func validate() throws {
        try AnimationJob.requireFormat(format, Self.format, family: "cutgood.animation.", noun: "animation result")
        try Contract.require(Contract.identifier(animationId) && Contract.identifier(jobId), "Invalid job or animation id.")
        try Contract.require((1...1_000).contains(round), "Invalid round.")
        try Contract.require(AnimationJob.timestamp(createdAt), "Invalid result time “\(createdAt)”.")
        try Contract.require(summary.count <= 4_000 && (error?.count ?? 0) <= 2_000, "The summary or error is too long.")
        try Contract.require(rounds.count <= 100, "Up to 100 rounds.")
        for (i, round) in rounds.enumerated() {
            try Contract.require(round.n == i + 1, "Rounds must be numbered 1, 2, 3… in order.")
            for still in round.stills {
                try Contract.require(still.range(of: "^stills/r\(round.n)/f(0|[1-9][0-9]*)\\.png$", options: .regularExpression) != nil, "“\(still)” does not belong to round \(round.n).")
            }
        }
        try Contract.require(deliveredRound == lastGoodRound?.n,
                             lastGoodRound.map { "The delivered round must be the last good round (\($0.n))." } ?? "No round was good, so nothing can be delivered.")
        try Contract.require(ended != .finished || deliveredRound != nil, "A finished job delivers a good round.")
        let parts: [(String, Bool)] = [("video", video != nil), ("poster", poster != nil), ("strip", strip != nil), ("source", source != nil), ("checks", checks != nil)]
        for (name, present) in parts {
            try Contract.require(present == (deliveredRound != nil), deliveredRound != nil ? "A delivered video needs its \(name)." : "\(name) is given but no round was delivered.")
        }
        if let video {
            try Contract.require((video.format == .prores4444) == (video.file == "video.mov") && ["video.mp4", "video.mov"].contains(video.file), "\(video.format.rawValue) is written to \(video.format == .prores4444 ? "video.mov" : "video.mp4").")
            try Contract.require(!(video.format == .h264 && video.alpha), "H.264 cannot carry alpha.")
            try Contract.require(!(video.format == .hevcAlpha && !video.alpha), "hevc-alpha must carry alpha.")
            try Contract.require((16...AnimationJob.maxSide).contains(video.width) && (16...AnimationJob.maxSide).contains(video.height) && (12...60).contains(video.fps)
                                 && video.frames >= 1 && video.bytes >= 1 && Contract.hash(video.sha256), "Invalid video facts.")
            let last = video.frames - 1
            if let poster { try Contract.require(poster.file == "poster.png" && (0...last).contains(poster.frame), "Poster frame \(poster.frame) is after the last frame (\(last)).") }
            if let strip { try Contract.require(strip.file == "strip.png" && (1...100).contains(strip.frames.count) && strip.frames.allSatisfy { (0...last).contains($0) }, "A strip frame is after the last frame.") }
        }
        if let source {
            try Contract.require(source.compositionId.range(of: "^[A-Za-z0-9-]{1,64}$", options: .regularExpression) != nil, "Invalid composition id.")
            try Contract.require((1...AnimationJob.maxPreviousFiles).contains(source.files.count), "The source has 1 to \(AnimationJob.maxPreviousFiles) files.")
            for file in source.files {
                if let reason = AnimationJob.unsafePathReason(file.path) { throw CoreError.invalid("Path “\(file.path)” \(reason).") }
                try Contract.require(Contract.hash(file.sha256) && file.bytes >= 0, "Invalid source file “\(file.path)”.")
            }
            try Contract.require(source.files.contains { $0.path == source.entry }, "The entry \(source.entry) is not among the source files.")
        }
        if let checks {
            try Contract.require(checks.frames.count <= 100 && checks.issues.count <= 200
                                 && checks.issues.allSatisfy { ["overlap", "outside-safe", "small-text"].contains($0.kind) }, "Invalid checks.")
        }
        try Contract.require(proposedAssets.count <= 20, "Up to 20 proposed assets.")
        for asset in proposedAssets {
            try Contract.require(["icon", "artwork", "other"].contains(asset.kind) && AnimationJob.unsafePathReason(asset.file, under: "proposed") == nil, "Invalid proposed asset “\(asset.name)”.")
        }
        try Contract.require(usage.minutes >= 0 && usage.renders >= 0, "Invalid usage.")
        if let timings { try timings.validate(totalFrames: video?.frames) }
        try Contract.require(deliveredRound != nil || (timings == nil && preview == nil), "Timings or a preview are given but no round was delivered.")
        if let preview { try Contract.require(preview.file == "preview/index.html" && preview.bytes >= 1, "Invalid preview.") }
        try Contract.require((soundsError?.count ?? 0) <= 2_000, "The sounds error is too long.")
    }
}

/// Landscape animation looks. These carry no reel safe area or phone layout rules. The paper looks
/// (2026-10-18) are the Flight Formula short styles (`apps/animate/kits/flight-formula.json`) drawn
/// for a main video's wide canvas; paper cut-out is the channel's chosen one.
public enum MainVideoLook: String, Codable, CaseIterable, Sendable {
    case brand
    case paperCutout = "paper-cutout"
    case pencil
    case ballpoint
    case ballpointPlus = "ballpoint-plus"
    case feltTip = "felt-tip"

    public var title: String {
        switch self {
        case .brand: "Brand style"
        case .paperCutout: "Paper cut-out, stop-motion"
        case .pencil: "Pencil sketch on paper"
        case .ballpoint: "Ballpoint on realistic paper"
        case .ballpointPlus: "Ballpoint, red pen and highlighter"
        case .feltTip: "Felt-tip markers"
        }
    }

    /// What it is drawn with: the paper, the lines or pieces, the colours and the fonts.
    private var medium: String? {
        switch self {
        case .brand: nil
        case .pencil:
            "Graphite pencil on realistic off-white drawing paper. Visible paper tooth, fine fibers, slight natural mottling and a soft edge vignette; keep the texture fixed to the page. Sketch with varied pressure, light construction lines, firm dark graphite outlines, cross-hatching and gently smudged shading. Use Patrick Hand for neat handwritten labels. A restrained terracotta coloured-pencil accent may identify the route or key fact. No flat vector fills, neon, glossy surfaces or digital glow."
        case .ballpoint:
            "Blue ballpoint pen on realistic warm-white uncoated paper. Show subtle paper fibers, fine grain, faint natural imperfections and slight ink absorption; keep the paper texture fixed to the page, never flickering or crawling. Confident blue-ink lines with small pressure variations and occasional overlapping strokes; shade with sparse pen hatching, not solid digital fills. Use Caveat for legible handwritten labels. This should look like an actual ink drawing on a photographed or scanned sheet, not a smooth white canvas or a notebook with ruled lines."
        case .ballpointPlus:
            "Blue ballpoint pen (ink #24305e, one line weight of about 4 px, slightly wobbly, boiling at about 8 fps) on a plain white sheet (#fdfdfb) with the faintest grain. Two more things from the same pencil case, each used once per animation for the point: a red ballpoint (#d62f2f) for the one line that matters (the route, the bar that wins, the arrow) and a yellow highlighter (#ffe14d at about 75%, multiplied into the paper, a flat chisel swipe with slightly ragged ends) swiped once behind the key number or name. Sparse hatching, simple shapes, lots of clean white; nothing scribbled over or crossed out. All text handwritten in the same blue ink in Caveat. No other colours, gradients, shadows or glow."
        case .feltTip:
            "Fat felt-tip markers on plain white paper: black chisel-marker outlines #141414 (9 to 11 px, rounded ends, slightly wobbly, boiling at about 8 fps), colour scribbled in by hand as parallel diagonal strokes 14 to 18 px wide with small gaps and the odd stroke past the outline, never a flat fill. Palette, each with a job: hot pink #ff2e7e for the one line that matters, yellow #ffd43b for pins and the hero object, mint #8fe3c0 for land and context, orange #ff9f43 for the place or thing the story is about. A card is a yellow sticky note (#ffe45c) tilted 3 to 5 degrees with a soft shadow. Lettering is big hand-printed capitals in black marker: Patrick Hand in capitals, thickened with a 3 to 4 px stroke on the glyphs. Bold and cheerful, never chaotic: at most four colours on screen."
        case .paperCutout:
            "Stop-motion paper craft shot from above on a table: every shape is a piece cut from coloured construction paper or card, laid on a background sheet and nudged by hand. The background sheet fills the frame: deep sea-blue construction paper #3b7fa8 with fibres and mottle (SceneKit.paper plus a SceneKit.cardStock tile multiplied in). The sheet is always a strong cool colour so the warm pieces pop against it: a non-map animation may use navy #23395b or deep teal #1f5f66 instead, never a cream, white or pale sheet (cream is for pieces). Each piece is its own SVG group with a cardStock texture multiplied in and a real drop shadow (feDropShadow in userSpaceOnUse; one lamp top-left, so every shadow falls down and right: flat pieces dx 3, dy 6, blur 4, opacity 0.35, colour #0d1f2c; pieces raised on foam such as a plane, a cloud or a card being placed dx 7, dy 14, blur 6). Edges are scissor-cut (resample the outline every 6 to 7 px and nudge each point by a seeded 1 to 1.5 px); cards and label scraps are torn (ragged 4 to 6 px). Pieces overlap with 4 to 6 px offsets so the paper beneath peeks out. Palette, each with a job: sea blue #3b7fa8 (the sheet; navy #23395b or deep teal #1f5f66 off maps), leaf green #8cc084 for land and context, sunflower #f4c95d for the place or thing the story is about, cream #fffaf0 and oat #efe6d2 for planes, clouds and cards, tomato #e63946 for pins and the one number or bar that matters, thread red #c81d25 for routes, ink #1d1d1d for text only; extra series sky #9cc9e3, clay #d98b5f, plum #7d5a8c. Text is Space Grotesk 700 printed on its own torn cream scrap, never straight on the sheet. No outline strokes, gradients, glow, bevels or 3D: the shadows give the depth."
        }
    }

    /// How maps are made in it; nil: the shared wording.
    private var maps: String? {
        switch self {
        case .paperCutout:
            "Maps: Use the supplied coordinates and real bundled map geometry (d3.geoMercator), framed tight on the route so it is the picture and the land runs off the edges; leave out Antarctica, tiny islands and borders. The land is one merged leaf-green cut-out, the story's countries a sunflower piece laid on top offset (-4, -4); a few cream paper clouds drift over open sea. Places are tomato paper map pins (a disc about 40 px with a white highlight). A route is a red thread about 11 px wide with a twist and its own thin shadow, pulled from pin to pin as a gentle arc, a cream paper airliner riding its tip. Charts are paper too: bars are strips of card cut to height on a cream baseline strip (the one that matters tomato), counts are rows of small cut figures, a share is a paper disc with a wedge cut out."
        default: nil
        }
    }

    /// How it moves; nil: the shared wording.
    private var motion: String? {
        switch self {
        case .paperCutout:
            "Motion: Stop motion at 12 fps: sample everything on SceneKit.stepped(t, 12), never tweened at 30 fps. Use judgement and give each thing as much movement as its part in the story calls for: what the beat is about moves fully and clearly on the steps; clouds and planes jiggle slightly (about a pixel, a few times a second, a plane as one piece); the sheet, the land, routes, pins, bars, cards and labels hold still once placed. Nothing shakes just to look handmade, and there is no whole-frame flicker. Pieces arrive by hand: they slide the last 40 to 60 px into place over 5 steps, overshoot a little for one step and settle as the shadow tightens; pins are pushed in (110%, 104%, 100%); threads are pulled; bars grow from their baseline in steps; a card arrives last. Small life by swapping 2 or 3 cut versions every 2 steps (a propeller, a flag). Pieces leave by being lifted (the shadow grows) and slid off the nearest edge. Calm documentary pacing matched to the voiceover: the opening already shows the subject, completed facts hold long enough to read, and the camera is a fixed overhead camera."
        default: nil
        }
    }

    public var style: AnimationJob.Style? {
        guard let medium else { return nil }
        let maps = self.maps ?? "Maps: Use the supplied coordinates and real bundled map geometry. Frame the places and route in the wide canvas. Draw coastlines in the chosen medium; reveal a route from origin to destination, with legible city labels and a simple hand-drawn marker. Charts and objects use the same pencil or pen, not a separate modern graphic style."
        let motion = self.motion ?? "Motion: Calm documentary pacing matched to the voiceover. Lines draw on naturally; pencil shading or pen hatching builds stroke by stroke. The opening already shows enough to recognise the subject. Hold completed facts long enough to read. A very subtle line boil is optional; paper and labels remain stable. No fast short-form cuts, bouncing, flashing, or unnecessary page turns. A camera move, if needed, is one slow move over the whole page."
        return AnimationJob.Style(name: title, text: """
        Look: \(medium)

        Layout: This is a main-video animation, composed for the job's actual landscape canvas, not a vertical short. Paper fills the entire frame. Use wide, balanced layouts with one clear focal point and generous space around labels. At 1920×1080 use labels around 40–56 px, key names 64–80 px and important numbers 96–128 px; scale proportionally for the actual canvas. Never put text over a route, drawing or hatching. Do not reserve a reel captions band or phone-platform button areas.

        \(maps)

        \(motion)

        Rules: Only show facts, names and numbers supplied in the job. Follow the brief for what to label; do not invent titles, hooks or extra narration. These directions set the medium, fonts, colours and paper background; the channel's factual and editorial rules still apply.
        """)
    }
}

// MARK: - The job's log and its time

extension AnimationJob {
    /// The key of one job's log in `ProcessLogs`: every worker event, upload, claim and retry, with its time.
    public static func logKey(_ jobId: String) -> String { "animation:\(jobId)" }

    /// An ISO 8601 time (with or without fractions of a second) as a date; nil when it can't be read.
    public static func date(_ value: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        if let date = formatter.date(from: value) { return date }
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.date(from: value)
    }
}
