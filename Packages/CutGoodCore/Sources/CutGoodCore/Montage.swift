import Foundation

// A montage segment (VIDEO_PROJECT_PHASE5_7.md, "Montage"): music, its beat grid, and the clips cut to
// it. On disk inside `<Name>.cutgoodvideo/`:
//
//   montage/<segmentId>/montage.json   cutgood.montage.v1 (this file)
//   montage/<segmentId>/music/<name> <12 hex>.<ext>   the music, copied in when it was dragged in
//
// Written apart from `video.json`, like a voiceover's own state, so planning and analysis never race
// the board's saves. The music is copied into the package, so the montage plays and re-plans with no
// drive attached; a send collects it into the video folder's `CutGood Media/Music` (`MontageStore`).
//
// The picks are an ordered list, each so many beats long. Their places on the music follow from the
// beat grid: the first pick starts at the music's in point and runs to the beat its length reaches;
// every later pick starts on a beat; the last pick runs on to the music's out point. Beats are counted
// from the montage's first cut beat (the first beat of the chosen density at or after the in point),
// so a first pick that starts before it also carries the pickup. Nothing is stored in seconds or
// frames: a correction to the grid, a new in or out point or another frame rate moves every cut with
// the beats, and frames are taken from absolute beat times (`BeatGrid.frameSpans`), so nothing drifts.

/// Where a pick's clip comes from: the video's shoot (never copied), or a FindGood library.
public enum MontageSource: Codable, Hashable, Sendable {
    /// A clip of a shoot the video uses: its `ShootClip.id`.
    case shoot(shootId: UUID, clipId: String)
    /// A FindGood clip (B-roll or overlay): its fingerprint id, and where it sat in its library.
    case library(clipId: String, libraryKind: String, libraryName: String, relativePath: String)

    enum CodingKeys: String, CodingKey { case kind, shootId, clipId, libraryKind, libraryName, relativePath }
    /// `{"kind": "shoot", "shootId", "clipId"}` or `{"kind": "library", "clipId", "libraryKind", "libraryName", "relativePath"}`.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        switch try c.decode(String.self, forKey: .kind) {
        case "shoot": self = .shoot(shootId: try c.decode(UUID.self, forKey: .shootId), clipId: try c.decode(String.self, forKey: .clipId))
        case "library":
            self = .library(clipId: try c.decode(String.self, forKey: .clipId), libraryKind: try c.decode(String.self, forKey: .libraryKind),
                            libraryName: try c.decodeIfPresent(String.self, forKey: .libraryName) ?? "",
                            relativePath: try c.decode(String.self, forKey: .relativePath))
        case let other: throw CoreError.invalid("A montage clip from “\(other)” needs a newer CutGood.")
        }
    }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case let .shoot(shootId, clipId):
            try c.encode("shoot", forKey: .kind); try c.encode(shootId, forKey: .shootId); try c.encode(clipId, forKey: .clipId)
        case let .library(clipId, libraryKind, libraryName, relativePath):
            try c.encode("library", forKey: .kind); try c.encode(clipId, forKey: .clipId); try c.encode(libraryKind, forKey: .libraryKind)
            try c.encode(libraryName, forKey: .libraryName); try c.encode(relativePath, forKey: .relativePath)
        }
    }
}
