import Foundation

/// What can go from the Overlay drive (GoodJunk repo, DESIGN.md section 7). Pruning used to be "after
/// each video"; now a found clip is only offered for pruning when it was rejected, or never used in a
/// finished video and not found for any recent production. Clips kept or rated 4–5 always stay, so it
/// never touches what Simon has chosen. Pruning moves files to the Trash; nothing is deleted outright.
public enum Pruning {
    public struct Policy: Sendable {
        /// Found for a production within this many months keeps a clip.
        public var months: Int = 6
        /// Found for one of the last this-many productions keeps a clip.
        public var productions: Int = 5
        public init(months: Int = 6, productions: Int = 5) { self.months = months; self.productions = productions }
    }

    public struct Candidate: Sendable, Equatable {
        public var record: ClipRecord
        public var reason: String
    }

    /// Found clips that could go, with why. Your own footage (no `origin`) and music tracks are never offered.
    public static func candidates(_ records: [ClipRecord], policy: Policy = Policy(), now: Date = Date()) -> [Candidate] {
        let cutoff = Calendar.current.date(byAdding: .month, value: -policy.months, to: now) ?? now
        // The most recent productions anything was found for, newest first.
        let recent = Set(records.flatMap { $0.foundFor ?? [] }
            .reduce(into: [String: Date]()) { latest, entry in latest[entry.productionId] = max(latest[entry.productionId] ?? .distantPast, entry.at) }
            .sorted { $0.value > $1.value }.prefix(policy.productions).map(\.key))
        var out: [Candidate] = []
        for record in records where record.origin != nil && record.library != nil && !record.isMusic {
            if record.review?.decision == .keep || (record.rating ?? 0) >= 4 { continue }
            if record.review?.decision == .reject { out.append(Candidate(record: record, reason: "rejected")); continue }
            if !(record.usage ?? []).isEmpty { continue }
            let found = record.foundFor ?? []
            if found.contains(where: { $0.at >= cutoff || recent.contains($0.productionId) }) { continue }
            // Fetched recently for a hunt that hasn't been offered anywhere yet: give it time.
            if let fetched = record.origin?.fetched, fetched >= cutoff { continue }
            out.append(Candidate(record: record, reason: found.isEmpty ? "never used or offered" : "not used or found for a recent production"))
        }
        return out
    }

    /// Moves a clip, its sidecar and its catalog entry to the Trash. Returns the bytes freed.
    @discardableResult
    public static func trash(_ record: ClipRecord, in library: Library) throws -> Int64 {
        guard let copy = record.library else { return 0 }
        let file = library.root.appendingPathComponent(copy.relativePath)
        let painted = record.shotIndex?.cleaned.map { library.root.appendingPathComponent($0.relativePath) }
        for url in [file, URL(fileURLWithPath: file.path + ".findgood.json"), library.recordURL(record.id)] + (painted.map { [$0] } ?? [])
            where FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.trashItem(at: url, resultingItemURL: nil)
        }
        return record.source.byteSize
    }
}
