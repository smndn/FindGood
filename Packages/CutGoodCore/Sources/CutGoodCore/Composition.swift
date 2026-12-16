import Foundation

/// The output canvas is deliberately separate from source media geometry and
/// from the transcript-driven retained ranges. It describes how a visual render
/// should frame the edit without changing what was cut from the source. Raw
/// values match the iPhone client so a composition survives a shared package.
public enum CanvasAspect: String, Codable, CaseIterable, Identifiable, Sendable {
    case vertical = "9:16"
    case landscape = "16:9"
    case square = "1:1"
    case classic = "4:3"

    public var id: String { rawValue }
}

/// Fit always preserves the whole source frame and leaves unused canvas space
/// available for future backgrounds. Fill covers the canvas and may crop the
/// source frame in the preview. Neither option modifies or pads the source asset.
public enum SourceContentMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case fit
    case fill
    public var id: String { rawValue }
}

/// The solid paint behind a fitted source picture. Semantic composition
/// metadata rather than a baked pixel value, with raw values and colours shared
/// with the iPhone client so a package keeps its chosen background on either
/// device. It has no effect when the source fills the canvas. On the Mac it
/// paints the preview only: export keeps the source frame in this version.
public enum CanvasBackground: String, Codable, CaseIterable, Identifiable, Sendable {
    case black
    case ivory
    case lime
    case orange

    public var id: String { rawValue }
}

/// Local-only visual framing for the Timeline Editor. It never enters the cloud
/// edit document and never alters retained ranges or the exported source frame.
public struct VisualComposition: Codable, Equatable, Sendable {
    public static let currentFormatVersion = "cutgood.visual-composition.v1"
    /// Accepted on decode so a package written by the iPhone client still opens.
    public static let knownFormatVersions: Set<String> = [currentFormatVersion, "cutgood.iphone.visual-composition.v1"]
    public var formatVersion: String
    public var canvasAspect: CanvasAspect
    public var sourceContentMode: SourceContentMode
    public var background: CanvasBackground

    public init(canvasAspect: CanvasAspect, sourceContentMode: SourceContentMode = .fit, background: CanvasBackground = .black) {
        formatVersion = Self.currentFormatVersion
        self.canvasAspect = canvasAspect
        self.sourceContentMode = sourceContentMode
        self.background = background
    }
    private enum CodingKeys: String, CodingKey {
        case formatVersion, canvasAspect, sourceContentMode, background
    }
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        formatVersion = try values.decode(String.self, forKey: .formatVersion)
        canvasAspect = try values.decode(CanvasAspect.self, forKey: .canvasAspect)
        sourceContentMode = try values.decode(SourceContentMode.self, forKey: .sourceContentMode)
        // Packages written before backgrounds existed (Mac and iPhone alike)
        // rendered spare canvas black, so decoding them to black is lossless.
        background = try values.decodeIfPresent(CanvasBackground.self, forKey: .background) ?? .black
    }
    public func validate() throws {
        try Contract.require(Self.knownFormatVersions.contains(formatVersion), "Unsupported visual composition version.")
    }
}
