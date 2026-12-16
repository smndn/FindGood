import Foundation

/// A montage as the whole-video Final Cut document places it: one compound clip, built from this
/// value by the handoff builder (Phase 5.3). Everything is already decided here; the builder only
/// turns frames into its time strings and sources into its assets.
///
/// Inside the compound, on its own timeline at `rate` with frame 0 at the music's in point:
///
/// - **The spine** holds the picks, one clip each, back to back from frame 0 to `frameCount` with
///   no gap: `clips[k].offsetFrame` is the sum of the lengths before it, and each length is
///   frame-exact on its beat (`MontageState.timeline`, from `BeatGrid.frameSpans`). A clip starts
///   `sourceStartUs` into its own media (on its own frame grid the builder rounds down to a frame).
///   Its own sound is kept in the clip but silent under the music: at `clipMutedDB` (−96 dB, Final
///   Cut's silence) on `clipAudioRole`, so it can be brought up in Final Cut.
/// - **The music** is connected underneath the spine (lane −1) at frame 0, for the whole compound:
///   `music.sourceStartUs` into the file (the in point), `frameCount` frames long, at 0 dB on
///   `musicAudioRole`, fading out over its last `music.fadeOutFrames` (one second) to the out point.
///   No fade in: a montage starts on its music.
///
/// The music's file is the copy in the video package (`musicRelativePath`, relative to the
/// package); at send it is collected into `CutGood Media/Music` under `music.sha256`
/// (`MontageStore.collectItem`), and the builder points the asset there.
public struct MontageCompound: Equatable, Sendable {
    /// The clips' own sound: silent under the music, kept in the clip at Final Cut's lowest level
    /// (−96 dB, `adjust-volume`'s silence) so it can be brought up there (VIDEO_PROJECT_PHASE5_7.md,
    /// decisions; confirmed by Simon 2026-09-30). Playback leaves the clips' sound out altogether.
    public static let clipMutedDB: Double = -96

    public struct Music: Equatable, Sendable {
        /// Relative to the video package: `montage/<segmentId>/music/<file>`.
        public var relativePath: String
        public var sha256: String
        /// The name it was dragged in with, for the event's clip name.
        public var name: String
        /// Where the compound's frame 0 is in the file: the music's in point.
        public var sourceStartUs: Int64
        /// Connected below the spine.
        public var lane: Int
        public var offsetFrame: Int64
        public var frameCount: Int64
        public var gainDB: Double
        public var audioRole: String
        /// A linear fade to silence over the last this many frames, ending at `frameCount`.
        public var fadeOutFrames: Int64
    }

    public struct Clip: Equatable, Sendable {
        public var pickId: String
        public var source: MontageSource
        /// Where it starts in its own media.
        public var sourceStartUs: Int64
        /// On the compound's spine.
        public var offsetFrame: Int64
        public var frameCount: Int64
        public var endFrame: Int64 { offsetFrame + frameCount }
        /// Applied to its own sound, when it has any.
        public var gainDB: Double
        public var audioRole: String
    }

    /// The compound's name: the segment's title.
    public var name: String
    public var segmentId: String
    public var rate: RationalRate
    /// The compound's length: the frame nearest the music's out point.
    public var frameCount: Int64
    public var music: Music
    /// In playing order, contiguous from frame 0 to `frameCount`.
    public var clips: [Clip]

    /// The spine covers the compound exactly, and the fade fits the music.
    public func validate() throws {
        try rate.validate()
        try Contract.require(frameCount > 0 && !clips.isEmpty, "The montage is empty.")
        var next: Int64 = 0
        for clip in clips {
            try Contract.require(clip.offsetFrame == next && clip.frameCount > 0 && clip.sourceStartUs >= 0, "The montage's clips do not follow on.")
            next = clip.endFrame
        }
        try Contract.require(next == frameCount, "The montage's clips do not fill its music.")
        try Contract.require(music.offsetFrame == 0 && music.frameCount == frameCount && (0...frameCount).contains(music.fadeOutFrames),
                             "The montage's music does not fit it.")
    }
}
