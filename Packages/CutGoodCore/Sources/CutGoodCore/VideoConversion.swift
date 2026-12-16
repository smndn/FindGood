import Foundation
#if os(macOS)
import AVFoundation
#endif

// Any video Simon drops, in any container (docs/OWN_MEDIA.md, "Extras"): what AVFoundation can't play
// (.mkv, .webm, .avi, .mts…) is made an MP4 with the Homebrew FFmpeg that local export already uses
// (`LocalVideoExport`), before it is stored. A remux when the picture is H.264 or HEVC (seconds, even for
// hours), the sound alone re-encoded when only it is odd, and a whole re-encode on the Mac's hardware
// encoder otherwise. The plan is a pure function of ffprobe's report, so it is tested without FFmpeg.

public enum VideoConversion {
    /// What to say when FFmpeg isn't on this Mac.
    public static let missingFFmpeg = "Converting this kind of video needs FFmpeg, which isn’t on this Mac. Install it with Homebrew (brew install ffmpeg) and drop it again."
}
