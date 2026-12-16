import Foundation
import CoreGraphics

// How a picture fills a vertical frame (SHORTS_PLAN.md §2, §3): footage shot square or upright, and
// the 360 camera's square frame, crops to vertical; 16:9 crops on its subject where that works, else
// shows full width over a blown-up, blurred copy of itself; or the overlay sits in the top of the
// frame with the speaker or the time-lapse below. Every part has a framing, and an overlay item's
// picture may have one inside its own box.
//
// The geometry is pure, so the viewer, the visual check's frames and the export (one compositor,
// §7) and the Final Cut send (§8, as transforms and crops) all draw the same picture from it.
// Rectangles are in pixels with the origin at the top left, y down, as a frame is read: a source
// rectangle in the picture's upright pixels (`ReferencedSource.displaySize`), a destination
// rectangle on the canvas (1080×1920 for a reel, `VideoFormat.sequenceSize`).

/// How a part's picture (or an overlay item's) fills its frame.
public enum ReelFraming: Equatable, Hashable, Sendable, Codable {
    /// Fill the frame with part of the picture: its centre at `centerX`, `centerY` (fractions of the
    /// picture from its top left; clamped so the frame never runs off the picture), at `zoom` (1: the
    /// least that fills the frame).
    case crop(centerX: Double, centerY: Double, zoom: Double)
    /// The whole picture, full width, over an enlarged, blurred copy of itself filling the frame.
    case blur
    /// The overlay item in the top of the frame (`ReelGeometry.stackSplit`), the picture filling the
    /// rest below it. Only for a part.
    case stack

    public static let centred = ReelFraming.crop(centerX: 0.5, centerY: 0.5, zoom: 1)
    public static let zoomRange: ClosedRange<Double> = 1...8

    public var name: String {
        switch self {
        case .crop: "crop"
        case .blur: "blur"
        case .stack: "stack"
        }
    }

    enum CodingKeys: String, CodingKey { case mode, centerX, centerY, zoom }
    /// `{"mode": "crop", "centerX": 0.5, "centerY": 0.4, "zoom": 1.2}`, `{"mode": "blur"}`, `{"mode": "stack"}`.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        switch try c.decode(String.self, forKey: .mode) {
        case "crop":
            self = .crop(centerX: try c.decodeIfPresent(Double.self, forKey: .centerX) ?? 0.5, centerY: try c.decodeIfPresent(Double.self, forKey: .centerY) ?? 0.5,
                         zoom: try c.decodeIfPresent(Double.self, forKey: .zoom) ?? 1)
        case "stack": self = .stack
        // A mode a newer CutGood added shows the whole picture.
        default: self = .blur
        }
    }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(name, forKey: .mode)
        if case let .crop(x, y, zoom) = self {
            try c.encode(x, forKey: .centerX); try c.encode(y, forKey: .centerY); try c.encode(zoom, forKey: .zoom)
        }
    }

    public func validate() throws {
        if case let .crop(x, y, zoom) = self {
            try Contract.require(x.isFinite && y.isFinite && (0...1).contains(x) && (0...1).contains(y) && zoom.isFinite && Self.zoomRange.contains(zoom),
                                 "Invalid crop: its centre is a fraction of the picture and its zoom 1 to 8.")
        }
    }
}

/// One picture drawn: what of the source, and where on the canvas.
public struct ReelDraw: Equatable, Sendable {
    /// In the source's upright pixels.
    public var source: CGRect
    /// On the canvas.
    public var destination: CGRect
    public init(source: CGRect, destination: CGRect) { self.source = source; self.destination = destination }
}
