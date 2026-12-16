import CutGoodCore
import CutGoodShots
import Foundation

extension ShotCleaner {
    /// Where the cleaned copy of `url` goes.
    public static func cleanedURL(for url: URL) -> URL {
        let ext = url.pathExtension.isEmpty ? "mp4" : url.pathExtension
        return url.deletingPathExtension().appendingPathExtension("clean").appendingPathExtension(ext)
    }

    /// A cleaned copy (`<name>.clean.<ext>`): never a clip of its own, so scans leave it out.
    public static func isCleanedCopy(_ url: URL) -> Bool { url.deletingPathExtension().pathExtension.lowercased() == "clean" }

    /// Whether `record` should get a cleaned copy now: marks found, and no current copy of them.
    public static func due(_ record: ClipRecord, file: URL) -> Bool {
        guard let index = record.shotIndex, let marks = index.picture.marks, !marks.isEmpty else { return false }
        guard let cleaned = index.cleaned else { return true }
        return cleaned.marks != marks || !FileManager.default.fileExists(atPath: cleanedURL(for: file).path)
    }

    /// Writes the cleaned copy of `url` (`width`×`height` as shown) with `marks` painted out, and returns it.
    public static func clean(_ url: URL, marks: [FrameRect], width: Int, height: Int) async throws -> URL {
        guard let ffmpeg = FFmpeg.executable else { throw FindGoodError.invalid("Painting a logo out needs ffmpeg (brew install ffmpeg).") }
        guard width > 8, height > 8, !marks.isEmpty else { throw FindGoodError.invalid("Nothing to paint out.") }
        let out = cleanedURL(for: url)
        let partial = out.deletingLastPathComponent().appendingPathComponent(".\(out.lastPathComponent).part.\(out.pathExtension)")
        try? FileManager.default.removeItem(at: partial)
        let filters = filter(marks, width: width, height: height)
        let arguments = ["-nostdin", "-hide_banner", "-v", "error", "-y", "-i", url.path, "-map", "0:v:0", "-map", "0:a?",
                         "-vf", filters, "-c:v", "hevc_videotoolbox", "-q:v", "65", "-tag:v", "hvc1", "-c:a", "copy", partial.path]
        let result = try await Downloads.run(ffmpeg, arguments, timeout: 3600)
        guard result.status == 0, FileManager.default.fileExists(atPath: partial.path) else {
            try? FileManager.default.removeItem(at: partial)
            throw FindGoodError.invalid("ffmpeg could not paint the logo out: \(AIClient.tail(result.stderr))")
        }
        try? FileManager.default.removeItem(at: out)
        try FileManager.default.moveItem(at: partial, to: out)
        return out
    }

    /// ffmpeg's `delogo` for each mark, in whole pixels kept inside the frame (it needs a pixel of picture round each).
    static func filter(_ marks: [FrameRect], width: Int, height: Int) -> String {
        marks.map { m in
            let x = max(1, min(width - 3, Int((m.x * Double(width)).rounded(.down))))
            let y = max(1, min(height - 3, Int((m.y * Double(height)).rounded(.down))))
            let w = max(2, min(width - 1 - x, Int((m.w * Double(width)).rounded(.up))))
            let h = max(2, min(height - 1 - y, Int((m.h * Double(height)).rounded(.up))))
            return "delogo=x=\(x):y=\(y):w=\(w):h=\(h)"
        }.joined(separator: ",")
    }
}
