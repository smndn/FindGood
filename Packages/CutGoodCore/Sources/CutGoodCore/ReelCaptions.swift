import Foundation

// Captions on a reel (SHORTS_PLAN.md §3, §7): burned into the picture on a CutGood export. The
// settings and the line layout are the iPhone app's (`ios/CutGoodCore/…/Captions.swift`), copied and
// adapted: the two cores are separate packages with the same name, so the Mac core keeps its own
// copy. The style, size, word and line types keep the iPhone's names so its `CaptionRenderer` can be
// brought across as it is; the settings are the reel's own (`ReelCaptions`): a free vertical position
// instead of three fixed ones, and on unless turned off.
//
// The words come from the reel's own transcript (`ReelSegmentContent.words`), so a part moved or
// taken out is in the next layout with nothing else to keep in step.

/// How the words look. Highlight is a reel's own: Simon's on-screen face with the word being said lit
/// (`CaptionRenderer`).
public enum CaptionStyle: String, Codable, CaseIterable, Identifiable, Sendable {
    /// Avenir Next bold italic, upper case, white with a dark outline.
    case bold
    /// Bold, with the word being spoken lit in the channel's highlight (violet) as it is said.
    case highlight
    /// Clean white text on a soft dark rounded backing.
    case plain
    /// Avenir Next bold italic, upper case, in dark ink with no outline, the word being spoken in the
    /// ballpoint blue and underlined: for a reel retold in animations on white paper, where white
    /// words are weak. An Animated reel's captions (`ReelCaptions.forAnimated`).
    case ink

    public var id: String { rawValue }
    public var displayName: String {
        switch self {
        case .bold: "Bold"
        case .highlight: "Highlight"
        case .plain: "Plain"
        case .ink: "Ink"
        }
    }
}

/// Text size relative to the canvas's short side, so a caption reads the same on any shape.
public enum CaptionSize: String, Codable, CaseIterable, Identifiable, Sendable {
    case small, medium, large

    public var id: String { rawValue }
    /// Font size as a fraction of the canvas's short side.
    public var fontFraction: Double {
        switch self {
        case .small: 0.05
        case .medium: 0.064
        case .large: 0.08
        }
    }
}

/// A reel's captions: on or off, how they look and where the line sits.
public struct ReelCaptions: Codable, Equatable, Sendable {
    /// The middle of the captions' band (`ReelSafeArea`), above where the platforms' descriptions start.
    public static var standardCenterY: Double { ReelSafeArea.captionsCenterY }
    /// Where the line's centre may go: clear of the top and bottom edges.
    public static let centerRange: ClosedRange<Double> = 0.05...0.95

    public var isOn: Bool
    public var style: CaptionStyle
    public var size: CaptionSize
    /// The line's vertical centre, as a fraction of the frame's height from the top.
    public var centerY: Double

    public init(isOn: Bool = true, style: CaptionStyle = .highlight, size: CaptionSize = .medium, centerY: Double = standardCenterY) {
        self.isOn = isOn; self.style = style; self.size = size; self.centerY = centerY
    }

    enum CodingKeys: String, CodingKey { case isOn, style, size, centerY }
    /// A style or size this build does not know (from a newer one) falls back to the default rather
    /// than refusing the reel.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = ReelCaptions()
        isOn = (try? c.decodeIfPresent(Bool.self, forKey: .isOn)) ?? defaults.isOn
        style = (try? c.decodeIfPresent(CaptionStyle.self, forKey: .style)) ?? defaults.style
        size = (try? c.decodeIfPresent(CaptionSize.self, forKey: .size)) ?? defaults.size
        centerY = (try? c.decodeIfPresent(Double.self, forKey: .centerY)) ?? defaults.centerY
    }

    public func validate() throws {
        try Contract.require(centerY.isFinite && Self.centerRange.contains(centerY), "The captions must sit inside the frame.")
    }
}

/// One word on a caption line, on the reel's clock.
public struct CaptionWord: Equatable, Sendable {
    /// The word's text, with any punctuation token that followed it glued on.
    public var text: String
    public var startUs: Int64
    public var endUs: Int64
    public init(text: String, startUs: Int64, endUs: Int64) { self.text = text; self.startUs = startUs; self.endUs = endUs }
}

/// One caption on screen: a few words, shown from `startUs` to `endUs`. Lines never overlap and are
/// in time order.
public struct CaptionLine: Equatable, Sendable {
    public var words: [CaptionWord]
    public var startUs: Int64
    public var endUs: Int64
    public init(words: [CaptionWord], startUs: Int64, endUs: Int64) { self.words = words; self.startUs = startUs; self.endUs = endUs }
}
