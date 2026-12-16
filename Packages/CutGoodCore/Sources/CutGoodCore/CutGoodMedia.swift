import Foundation
import CryptoKit
import Darwin

// Collecting a video's media into its folder (VIDEO_PROJECT_PHASE5_7.md, "The video folder and
// collecting"; VIDEO_PROJECT_DESIGN.md §8). The video folder is the root of the shoot, on its footage
// drive; everything the video uses from outside it is copied, whole, into:
//
//   <video folder>/CutGood Media/
//     Voiceover/  B-roll/  Overlay/  Animations/  Music/
//     Final Cut/               the exported project files
//     collected.json           cutgood.collected.v1: identity → where the copy is
//
// A copy is named `<name> <12 hex>.<ext>`: a FindGood clip's fingerprint, or a file's sha256. A file
// already at that name with the same identity is reused; a different one gets `… 2.ext`, `… 3.ext`.
// Nothing is ever overwritten, and a copy only takes its name once it has been checked, so a
// half-written file never has one. Nothing inside the video folder is collected (the footage, a
// sponsor read's takes): it is used where it is.

public enum CutGoodMedia {
    public static let folderName = "CutGood Media"
}
