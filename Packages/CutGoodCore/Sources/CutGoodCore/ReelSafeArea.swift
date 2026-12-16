import Foundation
import CoreGraphics

/// Where a vertical reel is safe from the platforms' own buttons, names and descriptions: the one
/// definition every part of a reel reads (captions, made animations through their jobs, graphics on
/// the worker's stage, overlay placement, the visual check's sheets and brief). As fractions of the
/// frame, from its edges.
///
/// It is the union of TikTok, Instagram Reels and YouTube Shorts on a 1080×1920 frame, with a little
/// margin. Their published guides disagree (TikTok about 90 to 160 px at the top, 330 to 480 px at the
/// bottom and 65 to 120 px at the sides; Instagram 250 to 270 px at the top and 250 to 670 px at the
/// bottom; Shorts 140 to 290 px at the top, 380 to 670 px at the bottom and 190 to 200 px on the
/// right), and Simon's own TikTok screenshot of the four-hour-wall reel (2026-10-02) showed the button
/// column about 14% wide down the right from about 42% to 87% of the height, over two cards, and the
/// description starting about 84% down. So: the top 14% (269 px), the bottom 25% (480 px), the right
/// 16% (173 px: the button column with room) and 6% on the left (65 px). Text, cards, key numbers,
/// logos, faces and the key parts of drawings stay inside the box, x 65 to 907 and y 269 to 1440;
/// the background (paper, a map's texture, footage) still runs to every edge.
///
/// Captions sit in the band 60% to 73% (y 1152 to 1402), centred at 66.5%, above where the
/// description starts, and are never wider than the box: centred on it, a line never runs under the
/// button column. Drawings keep what matters out of the band.
///
/// The worker's half is `VERTICAL_SAFE_AREA` in apps/graphics/src/kit/brand-kit.ts: keep the two in step.
///
/// Checked again on 2026-11-09 against the platforms' 2026 layouts (organic posts, 1080×1920): TikTok's measured
/// margins are about 220 px top, 480 bottom, 60 left and a 140 px button column (dynapictures.com, revid.ai);
/// Instagram's organic Reels about 250 to 300 top, 420 to 450 bottom, 50 to 60 left and 130 to 230 right
/// (kreatli.com, filmscribe.ai). This box covers all of them. Meta's own figure is for ads: 14% top, 35% bottom
/// (672 px) and 6% a side, so a reel run as an ad keeps its words above 1248 px, which the default captions band
/// does not; that's a choice for ads, not for posts.
public enum ReelSafeArea {
    public static let top = 0.14
    public static let bottom = 0.25
    public static let left = 0.06
    public static let right = 0.16
    /// The captions' band, from the top of the frame.
    public static let captionsTop = 0.60
    public static let captionsBottom = 0.73
    /// Simon's low line for captions placed by hand (2026-10-31): a caption whose bottom edge sits on it is 240 px above
    /// the foot of a 1920-tall frame (12.5%). That's his choice, and lower than where the platforms' descriptions start
    /// (`bottom`, 25%), so a caption there can sit over a description's first lines. The editor draws it as a guide
    /// that a dragged caption catches on, not as a limit: a caption may go anywhere on the frame.
    public static let captionsLowest = 0.875
    /// Where the platforms' descriptions start, from the top of the frame: the box's foot.
    public static var descriptionsTop: Double { 1 - bottom }

    /// The band's middle: where a caption line is centred by default.
    public static var captionsCenterY: Double { (captionsTop + captionsBottom) / 2 }
    /// The box's width, and its centre across: what a caption line is centred on and kept inside.
    public static var width: Double { 1 - left - right }
    public static var centerX: Double { left + width / 2 }

    /// As an animation job carries it (`AnimationBrand.SafeArea`): the worker tells the agent, and its
    /// stage keeps to, the same box.
    public static var animation: AnimationBrand.SafeArea {
        AnimationBrand.SafeArea(top: top, bottom: bottom, left: left, right: right, captions: .init(top: captionsTop, bottom: captionsBottom))
    }
}
