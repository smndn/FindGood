import Foundation

// A new-flow beat's made options (docs/OVERLAY_PIPELINE.md, "Picking the best"): for kinds Simon
// ticked, the run makes every one (animation, map, chart), each to the clip's length, and the judge
// puts the best on the timeline. The rest stay the clip's alternatives, kept in `overlay.json` as
// `madeOptions` (by beat id), so the timeline can swap to one or re-time it.

/// One animation, map or chart made for a beat as an option.
public struct OverlayMadeOption: Codable, Equatable, Sendable {
    /// `.animation`, `.map` or `.chart` (never `.footage`).
    public var kind: BeatKind
    public var animation: OverlayState.MadeAnimation
    /// Why it was made or how it was judged, in a line ("Made because you ticked Map."); nil when nothing was said.
    public var reason: String?
}
