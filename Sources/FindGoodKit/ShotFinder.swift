@_exported import CutGoodShots
import Foundation

extension ShotFinder {
    public static func find(url: URL, media: ClipRecord.Media, own: Bool, coarseChanges: [Double] = []) async throws -> Result {
        try await find(url: url, media: ShotMedia(durationSeconds: media.durationSeconds, width: media.width, height: media.height),
                       own: own, coarseChanges: coarseChanges)
    }
}
