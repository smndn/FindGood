import AVFoundation
import Foundation
import CryptoKit

// Building a video's handoff from its project (VIDEO_PROJECT_PHASE5_7.md, WP 5.3): the board in
// order, each block's cut from the shoot's Sections cut or its voiceover, the overlay from each
// block's `overlay.json`, and what has to be collected into `CutGood Media/` first. Pure: the Mac
// reads the files, probes the media and runs the collect (`MediaCollection`), then calls these.
//
// The send, in order (what WP 5.4's Assemble does):
//
//   1. For each voiceover, its cut as `HandoffVoiceover` (recordings with their sha256 and name).
//   2. For each block with overlay, `HandoffOverlayPick.picks(segmentId:state:cutUs:package:)` from
//      its `overlay.json`: a made pick carries the animation its beat records (`OverlayMade`), if it
//      has one. For each montage, `MontageState.exportCompound(name:rate: HandoffVideo.rate)` from
//      its `montage.json`.
//   3. Collect: `HandoffVoiceover.collectItems()`, each pick's `collectItem(libraries:)` (found
//      footage, and a made pick's animation into `Animations/`), each montage's
//      music (`MontageStore.collectItem`) and FindGood picks (`HandoffMontage.collectItems`);
//      `MediaCollection.plan(items:folder:)`, the checklist, then `MediaCollection.run`.
//   4. `voiceover.collected(result.files)`; probe each collected overlay file and make its item,
//      `pick.item(file:media:)`; probe each montage's music and clips (`HandoffMontage.clipKey`).
//   5. `HandoffVideo.make(from:folder:footage:voiceovers:overlay:montages:)`, then `Handoff.makeVideo` with
//      `HandoffOptions.video(name:sentAt:editsOnly:)`, written into `CutGood Media/Final Cut/`
//      (`HandoffExport.write(handoff:to: CutGoodMedia.finalCutFolder(in:), baseName: options.projectName)`).

/// One thing picked to go over a block, from its `overlay.json` (VIDEO_PROJECT_PHASE3.md), before its
/// file is collected and probed: a beat's chosen option (else its best), a clip chosen for a gap, or
/// a map, graphic or animation the beat asks for.
public struct HandoffOverlayPick: Equatable, Sendable {
    public enum Source: Equatable, Sendable {
        /// Found footage or a still in a FindGood library.
        case found(PlacedClip)
        /// Made in CutGood: its file when there is one (an animation's chosen version), else a titled placeholder.
        case made(Beat.Want)
        /// A moment's sound effect on its word (`OverlayMoments`): its own audio clip on `effects`.
        case sound(OverlayMoments.Placed)
    }
    /// Unique in the block: the beat's id, or the gap's slot id.
    public var id: String
    public var beatId: String?
    /// On the block's cut.
    public var startUs: Int64
    public var endUs: Int64
    /// What should be on screen (the beat's `see`), or the words over a gap.
    public var see: String
    public var source: Source
    /// The key its file is collected under: `overlay:<segment id>/<id>`.
    public var collectKey: String
    /// A made pick's animation, as its `overlay.json` records it (`OverlayMade`), and where that file
    /// is; nil for found footage, and for a made beat with no animation yet (a titled placeholder).
    public var animation: OverlayState.MadeAnimation?
    public var animationFile: URL?
    /// A motion graphic (Phase 8): its render, collected into `CutGood Media/Graphics/` and placed full
    /// frame on its own lane above the overlay (`MotionGraphicsExport`); nil for everything else.
    public var graphic: GraphicRender?
    public struct GraphicRender: Equatable, Sendable {
        public var file: URL
        public var sha256: String?
        public var title: String
    }
    /// A made pick's sound effects (`OverlayMade.sounds`): each collected beside the animation and
    /// placed as its own clip on `effects` (`soundCollectItems`, `item(file:media:files:)`).
    public var sounds: [AnimationSounds.Placed] = []
    /// The key its size is kept under (`OverlayScale.key`): the beat's id, or `gap:<gap key>`.
    public var scaleKey: String = ""
    /// The size the editor set for it (`OverlayState.scales`); nil: the rule's, from its file
    /// (`OverlayScale.rule`), once it is probed.
    public var scale: Double?
    /// Its connected-clip lane, from 1 (an edited overlay's layer + 1, `OverlayEditExport`); nil: by
    /// kind, found footage and stills on 1, made animations and placeholders on 2.
    public var lane: Int? = nil
    /// A made animation sped up or slowed down to fill its clip (`OverlayEdit.Clip.playbackSpeed`): the
    /// whole animation plays over the clip. 1: from its start at its own speed.
    public var speed: Double = 1
    /// Left for Final Cut, with Simon's note (`OverlayEdit.Clip.leaveForFinalCut`); nil for the rest.
    public var leaveForFinalCut: String? = nil
    /// Whether found footage's own sound is heard (`OverlayEdit.Clip.playsSound`): at 0 dB on `effects`, else at
    /// −96 dB there, so it can still be turned up in Final Cut. Nil (the old flow): as it was, at 0 dB.
    public var sound: Bool? = nil
    /// A file of Simon's own kept with the video (`OverlayOwnMedia.Shelf.project`): where it is in the package.
    /// Collected as a file into `CutGood Media/`, never looked for in a library.
    public var projectFile: URL? = nil
}
