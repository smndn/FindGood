import Foundation
import CryptoKit
import CoreGraphics
import CoreImage
import ImageIO
import UniformTypeIdentifiers
import Vision

// The asset library (VIDEO_PROJECT_PHASE6.md §6, WP13): things to put in an animation, per channel,
// on the Mac: cut-out people, logos, icons, memes, aircraft and cabin artwork. An animation refers
// to an asset by name ("the top of the bar is Simon's head"). The assets a job uses travel inside
// the job (`assets`, the file in `inputs/`), so the worker never needs the library.
//
//     ~/Library/Application Support/CutGood/Assets/<orgId>/
//       library.json          cutgood.asset-library.v1
//       files/<sha256>.<ext>  the pictures, named by content so the job's inputs/ name them the same
//       thumbs/<sha256>.png   small pictures for the lists
//
// Icons the agent generates join only when the owner keeps them (`approve`), so they are the same
// in every video. Memes and news photographs say where they came from and their licence; whether to
// use one is the owner's call.

/// The assets a job carries, and their files for its `inputs/`.
public struct AnimationAssetPick: Equatable, Sendable {
    public var assets: [AnimationJob.Asset]
    public var files: [URL]
    public init(assets: [AnimationJob.Asset] = [], files: [URL] = []) { self.assets = assets; self.files = files }
}

/// Copies of a library share one gate, so two writes cannot lose each other's change.
private final class AnimationAssetGate: @unchecked Sendable {
    let lock = NSRecursiveLock()
}

public struct AnimationAssetLibrary: Sendable {
    /// The most a job carries (`AnimationJob.assets`).
    public static let maxPerJob = 64

    private let gate = AnimationAssetGate()
    public let root: URL
    public var now: @Sendable () -> Date

    // MARK: Reading

    // MARK: Adding

    // MARK: Changing

    // MARK: Cut-outs

    // MARK: Pictures

    // MARK: On disk

    // MARK: Words
}
