import Foundation
import AVFoundation
import CoreGraphics
import CoreText
import ImageIO

/// How big and how many contact sheets a clip gets. Claude's vision reads up to 2,576 px on
/// the long edge (about one token per 28×28 px), so a sheet up to that size loses nothing
/// to downscaling; beyond it, more detail means more sheets.
public enum SheetPlan: String, Codable, CaseIterable, Sendable {
    /// One sheet, 1,920 px wide (2,304 at 30 frames).
    case standard
    /// One sheet at 2,560 px: the same frames, each about a quarter bigger.
    case wide
    /// As `wide`, and clips of 10 minutes or more get two sheets: 60 frames.
    case paged
}

/// FindGood's contact sheet: frames through the clip, each stamped with its time in the clip,
/// tiled into one or more JPEGs the model reads. Longer clips get more frames so a 20-minute
/// clip is not judged on 16 glimpses; cells take the clip's own shape, so vertical and
/// square video fill their cells instead of sitting in black bars.
public struct SheetLayout: Equatable, Sendable {
    /// Part of every sheet: a new layout draws the sheets again. 2: frames follow picture changes.
    public static let version = 2

    /// All frames, over every page.
    public var frames: Int
    public var pages: Int
    public var columns: Int
    public var rows: Int
    public var cellWidth: Int
    public var cellHeight: Int
    public var perPage: Int { columns * rows }

    /// Under 4 s: 4 frames. Under 15 s: 9. Under a minute: 16. Under 5 minutes: 20. Longer: 30
    /// (60 on two pages from 10 minutes, with `paged`).
    public init(durationSeconds: Double, width: Int, height: Int, plan: SheetPlan = .standard) {
        let pages = plan == .paged && durationSeconds >= 600 ? 2 : 1
        let perPage = durationSeconds < 4 ? 4 : durationSeconds < 15 ? 9 : durationSeconds < 60 ? 16 : durationSeconds < 300 ? 20 : 30
        let aspect = width > 0 && height > 0 ? Double(width) / Double(height) : 16.0 / 9
        // The grid whose overall shape is nearest 16:9, fewest empty cells breaking ties.
        let best = (1...perPage).min { a, b in
            func cost(_ columns: Int) -> (Double, Int) {
                let rows = (perPage + columns - 1) / columns
                return (abs(log(Double(columns) / Double(rows) * aspect / (16.0 / 9))), columns * rows - perPage)
            }
            return cost(a) < cost(b)
        }!
        let sheetWidth = plan != .standard && perPage >= 20 ? 2560 : perPage >= 30 ? 2304 : 1920
        frames = perPage * pages
        self.pages = pages
        columns = best
        rows = (perPage + best - 1) / best
        cellWidth = sheetWidth / best
        // Never taller than the vision limit: very tall cells (vertical video) shrink to fit.
        cellHeight = min(Int((Double(cellWidth) / aspect).rounded()), 2560 / rows)
    }

    /// The middle of each of `frames` equal spans, so no frame is the black head or cut-off tail.
    public func times(durationSeconds: Double) -> [Double] {
        (0..<frames).map { durationSeconds * (Double($0) + 0.5) / Double(frames) }
    }

    /// Frames that follow the picture: one just after each change the local pass found (up to
    /// half the sheet), the rest filling the widest gaps. Every distinct shot gets a frame, and a
    /// long unchanging stretch does not eat the sheet. Without changes, the even spacing above.
    public func times(durationSeconds: Double, changes: [Double]) -> [Double] {
        let usable = changes.filter { $0 > 0.5 && $0 < durationSeconds - 0.5 }
        guard !usable.isEmpty, durationSeconds > 2 else { return times(durationSeconds: durationSeconds) }
        // Changes spread over the clip rather than bunched: keep every n-th when there are too many.
        let budget = frames / 2
        let step = max(1, Int((Double(usable.count) / Double(budget)).rounded(.up)))
        var chosen = stride(from: 0, to: usable.count, by: step).map { min(durationSeconds - 0.25, usable[$0] + 0.6) }
        while chosen.count < frames {
            let edges = [0.0] + chosen.sorted() + [durationSeconds]
            var widest = (gap: 0.0, at: 0.0)
            for (a, b) in zip(edges, edges.dropFirst()) where b - a > widest.gap { widest = (b - a, (a + b) / 2) }
            guard widest.gap > 0.2 else { break }
            chosen.append(widest.at)
        }
        return chosen.sorted()
    }
}

public enum ContactSheetMaker {
    static let quality = 0.72

    /// Draws the sheets (`outputs[0]` for page 1, and so on) and returns their layout and frame
    /// times. `changes` are the local pass's picture changes, which the frames follow.
    public static func make(url: URL, media: ClipRecord.Media, changes: [Double] = [], plan: SheetPlan = .standard,
                            outputs: (Int) -> URL) async throws -> ClipRecord.Sheet {
        let layout = SheetLayout(durationSeconds: media.durationSeconds, width: media.width, height: media.height, plan: plan)
        let times = layout.times(durationSeconds: media.durationSeconds, changes: changes)
        let generator = AVAssetImageGenerator(asset: Capture360.asset(url))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: layout.cellWidth * 2, height: layout.cellHeight * 2)
        // A keyframe near the moment is as good as the moment, and long-GOP 4K decodes far
        // fewer frames to reach it. Short clips are sampled tightly, long ones loosely.
        let slack = CMTime(seconds: min(0.5, media.durationSeconds / Double(layout.frames) / 4), preferredTimescale: 600)
        generator.requestedTimeToleranceBefore = slack
        generator.requestedTimeToleranceAfter = slack

        var frames: [CGImage?] = []
        for time in times {
            try Task.checkCancellation()
            frames.append(try? await generator.image(at: CMTime(seconds: time, preferredTimescale: 600)).image)
        }
        guard frames.contains(where: { $0 != nil }) else {
            try Task.checkCancellation()
            if ["lrv", "insv"].contains(url.pathExtension.lowercased()) { throw Capture360.NoPictures() }
            throw FindGoodError.invalid("No frame of \(url.lastPathComponent) could be read.")
        }
        for page in 0..<layout.pages {
            let range = page * layout.perPage..<min(frames.count, (page + 1) * layout.perPage)
            guard let image = draw(Array(frames[range]), times: Array(times[range]), layout: layout) else {
                throw FindGoodError.invalid("The contact sheet could not be drawn.")
            }
            try write(image, to: outputs(page + 1))
        }
        return ClipRecord.Sheet(layoutVersion: SheetLayout.version, columns: layout.columns, rows: layout.rows, timesSeconds: times,
                                pages: layout.pages, plan: plan)
    }

    /// Left to right, top to bottom, each frame filling its cell, its time in the top-left
    /// corner. A frame that would not decode is left black with its time still shown.
    static func draw(_ frames: [CGImage?], times: [Double], layout: SheetLayout) -> CGImage? {
        let gap = 4
        let width = layout.columns * layout.cellWidth, height = layout.rows * layout.cellHeight
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        context.interpolationQuality = .high
        context.setFillColor(CGColor(gray: 0.08, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let font = CTFontCreateWithName("Menlo-Bold" as CFString, max(14, CGFloat(layout.cellWidth) / 18), nil)
        for (index, frame) in frames.enumerated() where index < layout.perPage {
            let column = index % layout.columns, row = index / layout.columns
            // Core Graphics counts rows from the bottom; the sheet reads from the top.
            let cell = CGRect(x: column * layout.cellWidth, y: height - (row + 1) * layout.cellHeight,
                              width: layout.cellWidth, height: layout.cellHeight).insetBy(dx: CGFloat(gap) / 2, dy: CGFloat(gap) / 2)
            if let frame {
                let scale = min(cell.width / CGFloat(frame.width), cell.height / CGFloat(frame.height))
                let size = CGSize(width: CGFloat(frame.width) * scale, height: CGFloat(frame.height) * scale)
                context.draw(frame, in: CGRect(x: cell.midX - size.width / 2, y: cell.midY - size.height / 2, width: size.width, height: size.height))
            }
            label(timecode(times[index]), in: cell, font: font, context: context)
        }
        return context.makeImage()
    }

    static func label(_ text: String, in cell: CGRect, font: CTFont, context: CGContext) {
        let attributes: [CFString: Any] = [kCTFontAttributeName: font, kCTForegroundColorAttributeName: CGColor(gray: 1, alpha: 1)]
        let line = CTLineCreateWithAttributedString(CFAttributedStringCreate(nil, text as CFString, attributes as CFDictionary))
        // Typographic bounds, not image bounds: those are measured from the context's current
        // text position, which each draw moves, so every label after the first drifted off.
        var ascent: CGFloat = 0, descent: CGFloat = 0
        let width = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, nil))
        let pad: CGFloat = 5
        let box = CGRect(x: cell.minX, y: cell.maxY - ascent - descent - pad * 2, width: width + pad * 2, height: ascent + descent + pad * 2)
        context.setFillColor(CGColor(gray: 0, alpha: 0.72))
        context.fill(box)
        context.textPosition = CGPoint(x: box.minX + pad, y: box.minY + pad + descent)
        CTLineDraw(line, context)
    }

    /// `0:07.5` under a minute, `4:12` under an hour, `1:02:03` beyond.
    public static func timecode(_ seconds: Double) -> String {
        let whole = Int(seconds)
        if seconds < 60 { return String(format: "0:%04.1f", seconds) }
        if whole < 3600 { return String(format: "%d:%02d", whole / 60, whole % 60) }
        return String(format: "%d:%02d:%02d", whole / 3600, whole / 60 % 60, whole % 60)
    }

    static func write(_ image: CGImage, to output: URL) throws {
        try FileManager.default.createDirectory(at: output.deletingLastPathComponent(), withIntermediateDirectories: true)
        let scratch = output.deletingLastPathComponent().appendingPathComponent(".\(output.lastPathComponent).\(UUID().uuidString).tmp")
        defer { try? FileManager.default.removeItem(at: scratch) }
        guard let destination = CGImageDestinationCreateWithURL(scratch as CFURL, "public.jpeg" as CFString, 1, nil) else {
            throw FindGoodError.invalid("The contact sheet could not be written.")
        }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw FindGoodError.invalid("The contact sheet could not be written.") }
        _ = try FileManager.default.replaceItemAt(output, withItemAt: scratch)
    }
}
