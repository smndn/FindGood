import Foundation

// The time-lapse under a voiceover (Simon, 2026-09-30): his voiceover explainers play over a
// time-lapse he shot on the trip, the camera out of the airport window, and what is laid over the
// voiceover sits on top of it, scaled down (`OverlayScale`), so the time-lapse shows around it.
//
// Each voiceover of a video with footage gets a suggested bed: one of the shoot's time-lapses (a clip
// Codex saw as a time-lapse, `ClipVision.timelapse`), whole, from a sensible point, long enough to
// cover the voiceover. The suggestion (`OverlayBeds.suggest`), best first:
//
//   1. the right shape: landscape for a landscape video, upright for an upright one;
//   2. long enough to cover the voiceover without looping (when none is, the longest, so it loops least);
//   3. from the voiceover's place in the trip: filmed between the on-camera blocks either side of it
//      on the board (the voiceover explains what comes next, so a time-lapse from just before the
//      next block is where Simon is);
//   4. at the same stage of the trip (`TripStage`: the gate, the lounge…) as those blocks;
//   5. nearest before the next on-camera block, in the shoot's capture order;
//   6. the longest.
//
// It starts where the stretch the voiceover needs sits in the middle of the clip, away from the
// camera being set up and picked up. Only when no time-lapse is long enough does it loop: it plays
// to its end and starts again from its beginning, as often as it has to (the page says so).
//
// The editor can pick another time-lapse or turn it off ("No time-lapse") on the voiceover's
// Overlay tab: kept in `overlay/<segment id>/bed.json` (`OverlayBedChoice`), beside `overlay.json`
// and apart from it, so a voiceover with no beats yet can have one and the overlay's own work never
// sees it. With no choice kept, the suggestion is used; with no time-lapse in the shoot, or no
// footage, there is no bed. Its own sound is never heard: left out of the picture, and at −96 dB on
// `effects` in Final Cut (`HandoffVoiceover.bed`), where it sits under the overlay in the
// voiceover's compound, on lane 1.

/// A voiceover's time-lapse as it plays: which clip, from where. Looped only when it has to be.
public struct OverlayBed: Equatable, Sendable {
    /// The shoot clip.
    public var clipId: String
    /// Where in the clip it starts, microseconds.
    public var startUs: Int64
    /// The clip's length.
    public var clipDurationUs: Int64
    /// The suggestion, not a clip the editor picked.
    public var suggested: Bool

    public init(clipId: String, startUs: Int64, clipDurationUs: Int64, suggested: Bool) {
        self.clipId = clipId; self.startUs = max(0, min(startUs, max(0, clipDurationUs - 1))); self.clipDurationUs = clipDurationUs; self.suggested = suggested
    }
}
