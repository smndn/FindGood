import Foundation

/// A motion graphic (VIDEO_PROJECT_PHASE8.md): a template of the animation kit and its parameters,
/// `cutgood.graphic.v1`, mirroring `apps/graphics/src/kit/graphic-spec.ts`. Rendered by the
/// animation worker with no agent (an `AnimationJob` with `graphic`), with alpha, painted with the
/// brand kit. Times are frames of the graphic's own clip: it enters at `in`, starts leaving at `out`.
public struct MotionGraphic: Codable, Equatable, Hashable, Sendable {
    public static let format = "cutgood.graphic.v1"

    public enum Template: String, Codable, CaseIterable, Sendable {
        case kineticText = "kinetic-text"
        case qrCard = "qr-card"
        case logoBug = "logo-bug"
        case disclaimerBar = "disclaimer-bar"
        case lowerThird = "lower-third"
        case callout

        var needsText: Bool { [.kineticText, .disclaimerBar, .lowerThird, .callout].contains(self) }
        var needsAsset: Bool { self == .qrCard || self == .logoBug }
        /// The template's own position and moves when a graphic gives none (`TEMPLATE_DEFAULTS`).
        public var defaults: (width: Double, anchor: Anchor, enter: Move, exit: Move) {
            switch self {
            case .kineticText: (0.8, .center, Move(.slide, side: .right), Move(.fade))
            case .qrCard: (0.18, .right, Move(.slide, side: .right), Move(.slide, side: .right))
            case .logoBug: (0.1, .topRight, Move(.fade), Move(.fade))
            case .disclaimerBar: (0.9, .bottom, Move(.fade), Move(.fade))
            case .lowerThird: (0.36, .bottomLeft, Move(.wipe, side: .left), Move(.wipe, side: .left))
            case .callout: (0.22, .topLeft, Move(.pop), Move(.fade))
            }
        }
    }

    public enum Anchor: String, Codable, CaseIterable, Sendable {
        case topLeft = "top-left", top, topRight = "top-right", left, center, right, bottomLeft = "bottom-left", bottom, bottomRight = "bottom-right"
    }
    public enum Side: String, Codable, CaseIterable, Sendable { case left, right, top, bottom }

    public struct Move: Codable, Equatable, Hashable, Sendable {
        public enum Kind: String, Codable, CaseIterable, Sendable { case slide, fade, pop, wipe, type, none }
        public var kind: Kind
        public var side: Side?
        public var seconds: Double?
        public init(_ kind: Kind, side: Side? = nil, seconds: Double? = nil) { self.kind = kind; self.side = side; self.seconds = seconds }
        enum CodingKeys: String, CodingKey { case kind, side, seconds }
        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(kind, forKey: .kind); try c.encodeIfPresent(side, forKey: .side); try c.encodeIfPresent(seconds, forKey: .seconds)
        }
        /// Frames it takes at `fps` (`type` by the text's length), as `moveFrames` in the kit.
        public func frames(fps: Int, textLength: Int = 0) -> Int {
            if kind == .none { return 0 }
            let defaults: [Kind: Double] = [.slide: 0.6, .fade: 0.4, .pop: 0.5, .wipe: 0.6, .type: 0.8]
            let s = seconds ?? (kind == .type ? min(2, max(0.4, Double(textLength) * 0.035)) : defaults[kind] ?? 0.5)
            return max(1, Int((s * Double(fps)).rounded()))
        }
    }

    public struct Point: Codable, Equatable, Hashable, Sendable {
        public var x: Double
        public var y: Double
    }

    public struct Position: Codable, Equatable, Hashable, Sendable {
        public var anchor: Anchor?
        /// Its centre, overriding the anchor: fractions of the frame.
        public var x: Double?
        public var y: Double?
        public var width: Double?
        public init(anchor: Anchor? = nil, x: Double? = nil, y: Double? = nil, width: Double? = nil) { self.anchor = anchor; self.x = x; self.y = y; self.width = width }
        enum CodingKeys: String, CodingKey { case anchor, x, y, width }
        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encodeIfPresent(anchor, forKey: .anchor); try c.encodeIfPresent(x, forKey: .x); try c.encodeIfPresent(y, forKey: .y); try c.encodeIfPresent(width, forKey: .width)
        }
    }

    public struct Change: Codable, Equatable, Hashable, Sendable {
        public enum Kind: String, Codable, Sendable { case grow, moveTo = "move-to", growAndMove = "grow-and-move" }
        public var at: Int
        public var kind: Kind
        public var scale: Double?
        public var to: Point?
        public var seconds: Double?
        enum CodingKeys: String, CodingKey { case at, kind, scale, to, seconds }
        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(at, forKey: .at); try c.encode(kind, forKey: .kind); try c.encodeIfPresent(scale, forKey: .scale)
            try c.encodeIfPresent(to, forKey: .to); try c.encodeIfPresent(seconds, forKey: .seconds)
        }
    }

    public var format: String
    public var template: Template
    public var text: String
    public var subtext: String
    /// A picture of the job's, by name: the QR code, the logo.
    public var asset: String?
    public var position: Position
    public var target: Point?
    public var size: Double?
    public var `in`: Int
    public var out: Int
    public var enter: Move?
    public var exit: Move?
    public var change: Change?
    public var color: String?

    enum CodingKeys: String, CodingKey { case format, template, text, subtext, asset, position, target, size, `in`, out, enter, exit, change, color }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        format = try c.decode(String.self, forKey: .format)
        try AnimationJob.requireFormat(format, Self.format, family: "cutgood.graphic.", noun: "motion graphic")
        template = try c.decode(Template.self, forKey: .template)
        text = try c.decodeIfPresent(String.self, forKey: .text) ?? ""; subtext = try c.decodeIfPresent(String.self, forKey: .subtext) ?? ""
        asset = try c.decodeIfPresent(String.self, forKey: .asset)
        position = try c.decodeIfPresent(Position.self, forKey: .position) ?? Position()
        target = try c.decodeIfPresent(Point.self, forKey: .target); size = try c.decodeIfPresent(Double.self, forKey: .size)
        self.in = try c.decode(Int.self, forKey: .in); out = try c.decode(Int.self, forKey: .out)
        enter = try c.decodeIfPresent(Move.self, forKey: .enter); exit = try c.decodeIfPresent(Move.self, forKey: .exit)
        change = try c.decodeIfPresent(Change.self, forKey: .change); color = try c.decodeIfPresent(String.self, forKey: .color)
        try validate()
    }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(format, forKey: .format); try c.encode(template, forKey: .template); try c.encode(text, forKey: .text); try c.encode(subtext, forKey: .subtext)
        try c.encodeIfPresent(asset, forKey: .asset); try c.encode(position, forKey: .position); try c.encodeIfPresent(target, forKey: .target)
        try c.encodeIfPresent(size, forKey: .size); try c.encode(self.in, forKey: .in); try c.encode(out, forKey: .out)
        try c.encodeIfPresent(enter, forKey: .enter); try c.encodeIfPresent(exit, forKey: .exit); try c.encodeIfPresent(change, forKey: .change)
        try c.encodeIfPresent(color, forKey: .color)
    }

    /// The same rules as the kit's `graphicSchema`, in the same words.
    public func validate() throws {
        let unit = { (v: Double) in (0...1).contains(v) }
        try Contract.require(text.count <= 600 && subtext.count <= 200 && (asset?.count ?? 0) <= 120, "The graphic's text is too long.")
        try Contract.require(`in` >= 0 && out >= 1, "Invalid in or out.")
        try Contract.require(out > `in`, "out (\(out)) must be after in (\(`in`)).")
        if template.needsText { try Contract.require(!text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "A \(template.rawValue) needs its text.") }
        if template.needsAsset { try Contract.require(asset?.isEmpty == false, "A \(template.rawValue) needs its picture (asset).") }
        if template == .callout { try Contract.require(target != nil, "A callout needs the point it reaches (target).") }
        for v in [position.x, position.y, target?.x, target?.y, change?.to?.x, change?.to?.y].compactMap({ $0 }) { try Contract.require(unit(v), "Positions are fractions of the frame, 0 to 1.") }
        if let w = position.width { try Contract.require((0.03...1).contains(w), "A width is 0.03 to 1 of the frame.") }
        if let size { try Contract.require((12...400).contains(size), "A text size is 12 to 400.") }
        for move in [enter, exit].compactMap({ $0 }) { if let s = move.seconds { try Contract.require((0...5).contains(s), "A move lasts up to 5 seconds.") } }
        if let change {
            try Contract.require(change.at > `in` && change.at < out, "A change at frame \(change.at) must be between in (\(`in`)) and out (\(out)).")
            if change.kind != .grow { try Contract.require(change.to != nil, "Moving needs where to (to).") }
            if let s = change.scale { try Contract.require((0.25...4).contains(s), "A change's scale is 0.25 to 4.") }
        }
        if let color { try Contract.require(AnimationJob.role(color), "Invalid colour role “\(color)”.") }
    }

    public var moves: (enter: Move, exit: Move) {
        let d = template.defaults
        return (enter ?? d.enter, exit ?? d.exit)
    }

    /// Frames its clip needs: until its exit has played (`graphicLength`).
    public func length(fps: Int) -> Int { out + moves.exit.frames(fps: fps, textLength: text.count) }
}
