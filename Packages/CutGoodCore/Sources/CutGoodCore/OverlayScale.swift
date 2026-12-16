import Foundation

// How big each overlay item is on the picture (Simon, 2026-09-30): the voiceover plays over a
// time-lapse he shot on the trip (`OverlayBed`), and what is laid over it sits ON TOP of the
// time-lapse, scaled down and centred, so the time-lapse shows around it. "We're always in the moment."
//
// Every item (found footage, stills, made animations, placeholders) is 85% of the frame by default;
// a found item whose picture is poor is 60%, so its softness shows less. The picture is first fitted
// into the frame, as Final Cut conforms a clip of another size ("Fit"), then scaled about the centre:
// the Overlay tab's picture (`OverlayCompositor`) and the Final Cut send (`adjust-transform scale` on
// the connected item) do the same, so what plays is what Final Cut gets.
//
// "Poor" is decided from the media alone: a picture whose short side is under 720 pixels. An archive
// film that is SD or smaller (480 or 576 lines) is under 720 by definition, so the archive's own
// origin is not needed to catch it; an archive film scaled up to HD before it reached FindGood is
// judged by its pixels like anything else.
//
// The editor can set any item's size in the Overlay tab (85%, 60%, 100%, or a size of their own):
// kept in `overlay.json` (`OverlayState.scales`) by the item's key, and for found footage by the clip
// it was set for, so a new pick goes back to the rule.

public enum OverlayScale {
    /// Every overlay item, by default.
    public static let standard = 0.85
    /// A found item whose picture is poor (`isPoor`).
    public static let poorPicture = 0.60
    /// A picture whose short side is under this many pixels is poor.
    public static let poorShortSide = 720
    /// What a size of the editor's own may be.
    public static let customRange: ClosedRange<Double> = 0.10...2.00

    /// Whether a picture this size is poor: its short side under `poorShortSide`.
    public static func isPoor(width: Int, height: Int) -> Bool {
        width > 0 && height > 0 && min(width, height) < poorShortSide
    }

    /// The size the rule gives: 60% for found footage or a still whose picture is poor, else 85%.
    /// `found` is false for made animations and placeholders; an unknown size is not poor.
    public static func rule(found: Bool, width: Int?, height: Int?) -> Double {
        guard found, let width, let height else { return standard }
        return isPoor(width: width, height: height) ? poorPicture : standard
    }

    /// Whether `scale` can be kept: finite, within `customRange`.
    public static func isValid(_ scale: Double) -> Bool { scale.isFinite && customRange.contains(scale) }

    /// A size rounded to what is kept and written: to a ten-thousandth.
    public static func rounded(_ scale: Double) -> Double { (scale * 10_000).rounded() / 10_000 }

    /// `adjust-transform`'s scale for one axis: `0.85`, `0.6`, `1.25`; nil for 100% (the default).
    public static func fcpxml(_ scale: Double) -> String? {
        let value = rounded(scale)
        guard value != 1 else { return nil }
        var text = String(format: "%.4f", value)
        while text.hasSuffix("0") { text.removeLast() }
        if text.hasSuffix(".") { text.removeLast() }
        return text
    }

    /// The key an item's size is kept under: its beat's id, or `gap:<gap key>` for a clip chosen for a
    /// gap (`Placement.gapKey`), which is also the Overlay tab's item id (`OverlayItem.id`).
    public static func key(beatId: String?, gapKey: String?) -> String {
        beatId ?? "gap:" + (gapKey ?? "")
    }
}

extension OverlayState {
    /// A size the editor set for one item (`OverlayScale`): for found footage, the clip it was set
    /// for; a different pick goes back to the rule.
    public struct ScaleChoice: Codable, Equatable, Sendable {
        public var scale: Double
        /// The found clip it was set for; nil for a made animation or placeholder.
        public var clipId: String?
    }

    /// The size the editor set for the item under `key` showing `clipId`; nil: the rule decides.
    public func scaleOverride(key: String, clipId: String?) -> Double? {
        guard let choice = scales[key], choice.clipId == nil || choice.clipId == clipId else { return nil }
        return choice.scale
    }
}
