import Foundation
import CutGoodCore

/// Options FindGood sent to CutGood and has thrown out since: a stock library's watermark seen on a
/// second look, a stock library's own site, an uploader blocked since, or Simon's own reject in
/// FindGood. Each is withdrawn from the hunts it was sent for (`GoodJunkWorker.sweepSent`), so
/// CutGood drops it from the beat's options and from a pick.
///
/// What was sent, and for which production, segment and beat, is `foundFor` in each clip's sidecar on
/// the Overlay drive. A withdrawal Good Junk took is noted there (`FoundFor.withdrawn`), so it survives
/// a relaunch and is sent once; one that couldn't be sent is tried again on the next sweep.
public enum Withdrawals {
    /// What Simon turned down in FindGood, as CutGood says it.
    public static let rejectedReason = "Turned down in FindGood"

    /// One option to withdraw.
    public struct Pending: Equatable, Sendable {
        public var productionId: String
        public var segmentId: String
        public var beatId: String
        public var clipId: String
        public var reason: String
    }

    /// Who published the clip, as the source list judges it.
    static func identity(_ origin: ClipRecord.Origin) -> SourceList.Identity {
        SourceList.Identity(url: origin.url, title: origin.title, channel: origin.channel ?? origin.publisher, channelId: origin.channelId,
                            handle: origin.handle, verified: origin.verified, sourceKind: origin.sourceKind)
    }

    /// Why this clip shouldn't be offered any more, in plain words; nil while it stands. `candidate`
    /// is the clip in the project it was sent from, when that's known.
    public static func reason(_ record: ClipRecord, sources: SourceList, candidate: Candidate? = nil) -> String? {
        if record.classification?.issues.contains(FoundCheck.stockWatermark) == true { return FoundCheck.stockReason }
        if let blocked = candidate?.blocked { return blocked }
        if let origin = record.origin, let blocked = sources.blocked(identity(origin)) { return blocked }
        if record.review?.decision == .reject || candidate?.decision == .reject { return rejectedReason }
        return nil
    }

    /// The options to withdraw: every beat a clip was sent for (and not withdrawn from yet) whose clip
    /// is thrown out now. `candidate` finds the clip in the project of a production's segment.
    public static func pending(_ records: [ClipRecord], sources: SourceList,
                               candidate: (_ productionId: String, _ segmentId: String, _ recordId: String) -> Candidate?) -> [Pending] {
        var out: [Pending] = []
        for record in records {
            for entry in record.foundFor ?? [] where entry.withdrawn == nil {
                guard let why = reason(record, sources: sources, candidate: candidate(entry.productionId, entry.segmentId, record.id)) else { continue }
                out.append(Pending(productionId: entry.productionId, segmentId: entry.segmentId, beatId: entry.beatId, clipId: record.id, reason: why))
            }
        }
        return out
    }

    /// Clips sent to CutGood, still standing, whose check is from an earlier found check than today's:
    /// the ones to check again, most recently sent first, at most `limit`. Only those `canRecheck`
    /// (their project has them, checked) are counted, so one that can't be checked never holds up
    /// the rest.
    public static func toRecheck(_ records: [ClipRecord], sources: SourceList, limit: Int, canRecheck: (ClipRecord) -> Bool) -> [ClipRecord] {
        guard limit > 0 else { return [] }
        let stale = records.filter { record in
            guard let check = record.classification, FoundCheck.needsRecheck(check.promptVersion), record.library != nil,
                  let sent = record.foundFor, sent.contains(where: { $0.withdrawn == nil }) else { return false }
            return reason(record, sources: sources) == nil
        }
        func last(_ r: ClipRecord) -> Date { r.foundFor?.map(\.at).max() ?? .distantPast }
        var picked: [ClipRecord] = []
        for record in stale.sorted(by: { (last($0), $1.id) > (last($1), $0.id) }) where picked.count < limit {
            if canRecheck(record) { picked.append(record) }
        }
        return picked
    }

    /// The record with these options noted as withdrawn, at `date`.
    public static func marked(_ record: ClipRecord, _ done: [Pending], at date: Date = Date()) -> ClipRecord {
        var record = record
        guard var list = record.foundFor else { return record }
        for index in list.indices {
            guard let match = done.first(where: { $0.clipId == record.id && $0.productionId == list[index].productionId
                                                    && $0.segmentId == list[index].segmentId && $0.beatId == list[index].beatId }) else { continue }
            list[index].withdrawn = date
            list[index].withdrawnReason = match.reason
        }
        record.foundFor = list
        return record
    }
}
