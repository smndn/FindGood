import Foundation

// Which animation file a made beat plays (VIDEO_PROJECT_PHASE3.md §5, "made animations on the
// second lane"). A made beat (a map, graphic or animation) is made in the animation sheet; its
// animations live in the video package (`animations/<id>/`, `AnimationStore`), each with versions
// and the one chosen for the video. What the beat plays is recorded in its `overlay.json`
// (`OverlayState.made`) whenever the sheet, opened for the beat, finishes a render or is told
// which version to use: the Overlay tab's picture (`OverlayPlayback.plan`'s `made:`) and the Final
// Cut send (`HandoffOverlayPick.picks`' `made:`, collected into `CutGood Media/Animations/`) read
// that record, and never guess among the animations on disk.
//
// A record belongs to the beat's words and picture as they were when it was made: once the beat is
// edited it no longer applies (its fingerprint differs), and the beat is a titled placeholder again
// until its animation is kept for the new words.

public enum OverlayMade {
    /// The sounds a recorded animation plays (`AnimationSounds`): its version's sound cues at their
    /// times, with the owner's choices from its animation's `index.json`. Empty when the version has
    /// none, or its folder cannot be read. For the Final Cut send: each is its own audio clip on the
    /// effects role, under the animation.
    public static func sounds(for record: OverlayState.MadeAnimation, package: URL) -> [AnimationSounds.Placed] {
        let version = package.appendingPathComponent(record.path).deletingLastPathComponent()
        let animation = version.deletingLastPathComponent()
        guard version.lastPathComponent == "v\(record.version)", let index = try? AnimationStore.readIndex(in: animation),
              index.id == record.animationId, let stored = index.version(record.version) else { return [] }
        return AnimationSounds.placed(version: stored, of: AnimationEntry(folder: animation, index: index))
    }
}
