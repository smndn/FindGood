import CutGoodCore
import Foundation

/// Paints a video's small, solid logos out (docs/SHOT_LANGUAGE.md §7): ffmpeg's `delogo` fills each mark from the
/// pixels round it, on every frame, into a copy beside the original (`<name>.clean.<ext>`), encoded by the Mac's
/// own HEVC encoder, the sound copied. The original is kept; options and Quick Find use the copy, cropped only for
/// what painting can't remove. Paint smears see-through letters, so wordmarks and big logos are cropped instead.
public enum ShotCleaner {
    /// A logo this share of the frame or bigger is cropped away, not painted.
    public static let largest = 0.02
    /// Painted a little beyond the logo as found: its soft edge.
    static let margin = 0.012

    /// The box to paint for a logo found by its still pixels: 0.6 of its size again on every side (at least `margin`).
    /// The still pixels are the logo's steadiest part, often short of its edge; paint stopping inside the logo smears
    /// its border's colour across the patch (the Mint "m" left blue streaks), while a box past its edge leaves only a
    /// soft patch of the picture round it.
    public static func paintBox(_ found: FrameRect) -> FrameRect {
        let dx = max(margin, found.w * 0.6), dy = max(margin, found.h * 0.6)
        let x0 = max(0, found.x - dx), y0 = max(0, found.y - dy)
        return FrameRect(x: x0, y: y0, w: min(1, found.maxX + dx) - x0, h: min(1, found.maxY + dy) - y0)
    }

}
