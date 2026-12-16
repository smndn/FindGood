import Foundation
import CoreGraphics

// A video's reels in Final Cut (SHORTS_PLAN.md §8). Pure, like `Handoff.makeVideo`: the shoot, the
// collected files and their probes come in already read; `FCPXMLWriter` serializes.
//
// What Final Cut gets, for a video with two reels:
//
//   event "Reels"                                in the library the import is pointed at: the video's own
//     project "Lounge reel 2026-10-02 14.40"     1080×1920, 30 fps
//     project "Why the 747 2026-10-02 14.40"
//
// Final Cut asks which library an XML goes into every time (its "Open Library" sheet lists the open
// and recent libraries; the library's `location` in the file does not choose it, tried 2026-10-02),
// as it does for the long-form's send. The event is the file's: `Reels`, made the first time and
// added to after. Project only: the event holds the reels, not a browser clip per file.
//
// Each reel is flat on its own timeline, with no compounds, so it is fine-edited as it is:
//
//   spine          each part in playing order
//     camera part    the camera file's stretch, in place in the video folder, with its own sound
//     voiceover part the recordings' stretches it plays, from `CutGood Media/Voiceover/`, a clip each
//   above a part
//     lane 1         a voiceover part's time-lapse, looped by further clips when it runs out, silent
//                    (−96 dB on `effects`, so it can be brought up)
//     next lane      a blurred part's second copy: its picture alone, fitted to the width
//     next two       found footage and stills; made animations (or a titled placeholder)
//     top            the captions
//
// Framing is Final Cut's own adjustments, so it stays adjustable there (`ReelFinalCut.transform`, the
// units in `HandoffTransform`):
//
//   crop   Spatial Conform Fill, then the crop's zoom as scale and its centre as position
//   blur   the picture twice: underneath filling the frame with Final Cut's Gaussian blur on it, on
//          top fitted to the width
//   stack  the picture filling the lower half (trimmed to it), the overlay fitted in the upper half
//
// An overlay item is its box on the frame (`ReelItemPlacement`: full width by default, the long-form's
// 85% does not apply), trimmed to the box's shape when its framing crops the picture.
//
// No import warnings. Final Cut warns "The item is not on an edit frame boundary" for a connected
// item off its parent's own frames (2026-10-02: a clip at a whole project frame on a 29.97 fps camera
// clip warned; at the camera clip's own frame it did not). So:
//
//   - a voiceover part's clips start on whole frames of their recordings: in at the frame at or before
//     the first kept sample, out at the frame after the last (up to a frame more sound either side,
//     under the 5 ms fades the joins have, as the long-form's pieces already end), and what is
//     connected to them sits on whole frames of them. Imported with a time-lapse and a title on such
//     pieces 2026-10-02: no warning;
//   - on a camera clip, an item sits on the clip's own frame nearest its project frame.
//
// Captions go as Final Cut's own (`ReelCaptionsInFinalCut`): iTT captions in its caption lane, which
// it took on any frame with no warning (2026-10-02), or titles in the reel's caption style.

/// How a reel's captions reach Final Cut.
public enum ReelCaptionsInFinalCut: String, Codable, CaseIterable, Sendable {
    /// Final Cut's own captions (iTT, English) in its caption lane: edited in its caption editor,
    /// switched on and off by their role, shared burned in or as a file. Final Cut draws them in its
    /// own caption style, small and plain, not the reel's.
    case captions
    /// A Basic Title per line in the reel's caption style (Avenir Next, white with a dark outline, at
    /// the captions' height): edited as any title, and part of the picture.
    case titles
}

// MARK: - Collecting

// MARK: - Framing as Final Cut's adjustments

/// A reel's framing (`ReelGeometry`) as Final Cut's own adjustments. Pure maths, tested on 16:9,
/// square and vertical pictures; the units are `HandoffTransform`'s, measured in Final Cut.
public enum ReelFinalCut {
    /// The reel's frame: 1080×1920.
    public static var canvas: CGSize {
        let size = VideoFormat.reel.sequenceSize
        return CGSize(width: size.width, height: size.height)
    }

    /// The adjustments that draw `draw` of a `source`-sized picture on a `canvas`-sized frame, once Final
    /// Cut has conformed it by `conform`; nil where Final Cut's defaults draw it (fit, nothing moved).
    ///
    /// With `f` the conform's own scale (fill: the larger of the frame's and the picture's width and
    /// height ratios, fit: the smaller) and `k` the scale `draw` asks for (its destination's width over
    /// its source's), the scale is `k / f`. The whole picture's centre lands at the destination's centre
    /// moved by how far the source's centre is from the picture's, times `k`; its position is that
    /// from the frame's centre in hundredths of the frame's height, y up. Where the destination does
    /// not cover the frame, what lies outside its source is trimmed, in hundredths of the picture's height.
    public static func transform(_ draw: ReelDraw, source: CGSize, canvas: CGSize = canvas, conform: HandoffTransform.Conform) -> HandoffTransform? {
        var result = HandoffTransform(conform: conform == .fill ? .fill : nil)
        guard source.width > 0, source.height > 0, canvas.width > 0, canvas.height > 0, draw.source.width > 0, draw.source.height > 0 else {
            return result.isEmpty ? nil : result
        }
        let fill = max(canvas.width / source.width, canvas.height / source.height), fit = min(canvas.width / source.width, canvas.height / source.height)
        let k = draw.destination.width / draw.source.width
        let scale = k / (conform == .fill ? fill : fit)
        let centreX = draw.destination.midX + (source.width / 2 - draw.source.midX) * k
        let centreY = draw.destination.midY + (source.height / 2 - draw.source.midY) * k
        let unit = canvas.height / 100
        let x = Double((centreX - canvas.width / 2) / unit), y = Double(-(centreY - canvas.height / 2) / unit)
        if number(x) != "0" || number(y) != "0" { result.position = "\(number(x)) \(number(y))" }
        if number(Double(scale)) != "1" { result.scale = number(Double(scale)) }
        let covers = draw.destination.minX <= 0.5 && draw.destination.minY <= 0.5
            && draw.destination.maxX >= canvas.width - 0.5 && draw.destination.maxY >= canvas.height - 0.5
        let whole = draw.source.minX <= 0.5 && draw.source.minY <= 0.5 && draw.source.maxX >= source.width - 0.5 && draw.source.maxY >= source.height - 0.5
        if !covers && !whole {
            func edge(_ pixels: CGFloat) -> String { number(Double(max(0, pixels) / source.height * 100)) }
            result.trim = HandoffTransform.Trim(left: edge(draw.source.minX), top: edge(draw.source.minY),
                                                right: edge(source.width - draw.source.maxX), bottom: edge(source.height - draw.source.maxY))
        }
        return result.isEmpty ? nil : result
    }

    /// A number as Final Cut's adjustments take it: to four decimals, no trailing zeros, never `-0`.
    public static func number(_ value: Double) -> String {
        let rounded = (value * 10_000).rounded() / 10_000
        guard rounded != 0, rounded.isFinite else { return "0" }
        var text = String(format: "%.4f", rounded)
        while text.hasSuffix("0") { text.removeLast() }
        if text.hasSuffix(".") { text.removeLast() }
        return text
    }

    /// A caption line as a title: the reel's caption style in Final Cut's own text, Avenir Next italic
    /// in white with a dark outline, at the captions' size (`CaptionSize`, a share of the frame's short
    /// side, in Final Cut's points: a Basic Title's 80 drew about 1.45 times as tall on a 1080-wide
    /// frame, 2026-10-02).
    public static func captionStyle(_ captions: ReelCaptions, canvas: CGSize = canvas) -> HandoffTextStyle {
        let size = Int((captions.size.fontFraction * Double(min(canvas.width, canvas.height)) / 1.45).rounded())
        switch captions.style {
        case .bold, .highlight:
            return HandoffTextStyle(font: "Avenir Next", fontSize: "\(size)", fontFace: "Heavy Italic", strokeColor: "0 0 0 1", strokeWidth: "-4", alignment: "center")
        case .plain:
            return HandoffTextStyle(font: "Avenir Next", fontSize: "\(size)", fontFace: "Demi Bold", backgroundColor: "0 0 0 0.6", alignment: "center")
        case .ink:
            return HandoffTextStyle(font: "Avenir Next", fontSize: "\(size)", fontFace: "Heavy Italic", fontColor: "0.09 0.09 0.11 1", alignment: "center")
        }
    }

    /// Where a title sits for captions centred `centerY` down the frame and across the safe box
    /// (`ReelSafeArea.centerX`, left of the platforms' buttons): its position in hundredths of the height.
    public static func captionPosition(_ captions: ReelCaptions, canvas: CGSize = canvas) -> String {
        "\(number((ReelSafeArea.centerX - 0.5) * Double(canvas.width / canvas.height) * 100)) \(number((0.5 - captions.centerY) * 100))"
    }
}

// MARK: - Options

// MARK: - The document

// MARK: - One reel's timeline
