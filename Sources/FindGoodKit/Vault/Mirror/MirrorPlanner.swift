import Foundation

/// What a mirror should copy onto its drive and what is no longer wanted there.
public struct MirrorPlan: Equatable, Sendable {
    /// Clips not yet on the mirror to copy over, best value first.
    public var toAdd: [VaultClipRecord]
    /// Clips currently on the mirror that are no longer wanted and have another verified original elsewhere.
    public var toEvict: [VaultClipRecord]
    /// Clips already on the mirror that remain wanted under the rule and budget.
    public var kept: [VaultClipRecord]
    /// Clips on the mirror that do not match the rule or budget, but MUST NOT be evicted because this mirror holds the only verified copy.
    public var protectedOnlyCopy: [VaultClipRecord]
    /// Total bytes planned to remain on the mirror after executing this plan.
    public var plannedBytes: Int64
    public var bytesToAdd: Int64
    public var bytesToEvict: Int64

    public init(
        toAdd: [VaultClipRecord] = [],
        toEvict: [VaultClipRecord] = [],
        kept: [VaultClipRecord] = [],
        protectedOnlyCopy: [VaultClipRecord] = [],
        plannedBytes: Int64 = 0,
        bytesToAdd: Int64 = 0,
        bytesToEvict: Int64 = 0
    ) {
        self.toAdd = toAdd
        self.toEvict = toEvict
        self.kept = kept
        self.protectedOnlyCopy = protectedOnlyCopy
        self.plannedBytes = plannedBytes
        self.bytesToAdd = bytesToAdd
        self.bytesToEvict = bytesToEvict
    }
}

/// Plans which clips belong on a mirror drive from a `MirrorRule` and caller-supplied filter.
/// Picks best value first (kept, higher quality, shorter clips first), stops within the byte budget,
/// and never plans to remove a clip whose only verified copy is on this mirror.
public struct MirrorPlanner: Sendable {
    public init() {}

    /// Computes additions and evictions for `mirrorLocationId`.
    /// - Parameters:
    ///   - rule: Saved mirror rule (trips, include time-lapses, byte budget).
    ///   - records: Every clip record known for this library.
    ///   - mirrorLocationId: This mirror's `VaultLocation.id`.
    ///   - heldClips: Clips currently stored on this mirror drive (merged with `record.locations`).
    ///   - filter: Caller-supplied predicate for `rule.query` (no query language parser here).
    public func plan(
        rule: MirrorRule,
        records: [VaultClipRecord],
        mirrorLocationId: String,
        heldClips: [String: HeldClip] = [:],
        filter: (ClipRecord) -> Bool = { _ in true }
    ) -> MirrorPlan {
        // Identify which clips are currently held on this mirror and which are protected only-copies.
        var heldIds = Set<String>()
        var protectedIds = Set<String>()

        for clip in records {
            let held = heldClips[clip.id]
            let hasMirrorLoc = clip.locations.contains { $0.at == mirrorLocationId && $0.role == .original }
            guard held != nil || hasMirrorLoc else { continue }
            heldIds.insert(clip.id)

            let expectedHash = held?.sha256
                ?? clip.locations.first(where: { $0.at == mirrorLocationId && $0.role == .original })?.sha256
                ?? clip.sha256
            let onlyCopy = clip.onlyCopy
                || (held?.onlyCopy ?? false)
                || !clip.hasOtherVerifiedOriginal(excluding: mirrorLocationId, matching: expectedHash)
            if onlyCopy {
                protectedIds.insert(clip.id)
            }
        }

        // Partition clips by eligibility under the rule + caller filter.
        var eligible: [VaultClipRecord] = []
        var ineligibleHeld: [VaultClipRecord] = []

        for clip in records {
            let isEligible = matchesRule(clip.record, rule: rule) && filter(clip.record)
            if isEligible {
                eligible.append(clip)
            } else if heldIds.contains(clip.id) {
                ineligibleHeld.append(clip)
            }
        }

        // Protected only-copy clips cannot be evicted, so their bytes always count against the budget first.
        var usedBytes: Int64 = 0
        var kept: [VaultClipRecord] = []
        var protectedOnlyCopy: [VaultClipRecord] = []
        var toEvict: [VaultClipRecord] = []

        for clip in ineligibleHeld.sorted(by: { $0.id < $1.id }) {
            let size = effectiveBytes(for: clip, mirrorLocationId: mirrorLocationId, heldClips: heldClips)
            if protectedIds.contains(clip.id) {
                protectedOnlyCopy.append(clip)
                usedBytes += size
            } else {
                toEvict.append(clip)
            }
        }

        // Eligible protected only-copy clips also stay unconditionally and reserve their bytes.
        var protectedEligibleIds = Set<String>()
        for clip in eligible where protectedIds.contains(clip.id) {
            protectedEligibleIds.insert(clip.id)
            kept.append(clip)
            usedBytes += effectiveBytes(for: clip, mirrorLocationId: mirrorLocationId, heldClips: heldClips)
        }

        // Rank remaining eligible clips best value first: kept, higher quality, shorter clips first.
        let ranked = eligible
            .filter { !protectedEligibleIds.contains($0.id) }
            .sorted(by: isBetterValue(_:_:))

        var toAdd: [VaultClipRecord] = []
        for clip in ranked {
            let size = effectiveBytes(for: clip, mirrorLocationId: mirrorLocationId, heldClips: heldClips)
            let fits: Bool
            if let budget = rule.budgetBytes {
                fits = usedBytes + size <= budget
            } else {
                fits = true
            }

            if fits {
                usedBytes += size
                if heldIds.contains(clip.id) {
                    kept.append(clip)
                } else {
                    toAdd.append(clip)
                }
            } else if heldIds.contains(clip.id) {
                // Held, not an only-copy, and crowded out by higher-value clips under the budget.
                toEvict.append(clip)
            }
        }

        let bytesToAdd = toAdd.reduce(Int64(0)) { $0 + effectiveBytes(for: $1, mirrorLocationId: mirrorLocationId, heldClips: heldClips) }
        let bytesToEvict = toEvict.reduce(Int64(0)) { $0 + effectiveBytes(for: $1, mirrorLocationId: mirrorLocationId, heldClips: heldClips) }

        return MirrorPlan(
            toAdd: toAdd,
            toEvict: toEvict,
            kept: kept,
            protectedOnlyCopy: protectedOnlyCopy,
            plannedBytes: usedBytes,
            bytesToAdd: bytesToAdd,
            bytesToEvict: bytesToEvict
        )
    }

    // MARK: - Rule matching & ranking

    private func matchesRule(_ record: ClipRecord, rule: MirrorRule) -> Bool {
        if record.isMusic { return false }
        if record.review?.decision == .reject { return false }

        if !rule.includeTimelapses {
            if let kind = record.classification?.kind, kind == .timelapse || kind == .timelapseSource {
                return false
            }
        }

        if !rule.trips.isEmpty {
            guard matchesAnyTrip(record, trips: rule.trips) else { return false }
        }

        return true
    }

    private func matchesAnyTrip(_ record: ClipRecord, trips: [String]) -> Bool {
        let rel = record.source.relativePath
        let folders = record.source.folders
        let tripName = folders.prefix(2).joined(separator: " / ")
        let tripPrefix = folders.prefix(2).joined(separator: "/")

        for rawTrip in trips {
            let trimmed = rawTrip.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            if tripName == trimmed { return true }

            let normalized = trimmed
                .replacingOccurrences(of: " / ", with: "/")
                .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            if normalized.isEmpty { continue }
            if rel.hasPrefix(normalized + "/") || tripPrefix == normalized || folders.first == normalized {
                return true
            }
        }
        return false
    }

    /// Best value first: kept before unreviewed, higher quality before lower, shorter duration/size before longer.
    private func isBetterValue(_ a: VaultClipRecord, _ b: VaultClipRecord) -> Bool {
        let aKept = a.record.keeps
        let bKept = b.record.keeps
        if aKept != bKept { return aKept }

        let aQuality = a.record.classification?.quality ?? a.record.rating ?? 0
        let bQuality = b.record.classification?.quality ?? b.record.rating ?? 0
        if aQuality != bQuality { return aQuality > bQuality }

        let aScore = a.record.classification?.score ?? Double(a.record.rating ?? 0)
        let bScore = b.record.classification?.score ?? Double(b.record.rating ?? 0)
        if aScore != bScore { return aScore > bScore }

        let aDuration = a.record.media?.durationSeconds ?? Double.greatestFiniteMagnitude
        let bDuration = b.record.media?.durationSeconds ?? Double.greatestFiniteMagnitude
        if aDuration != bDuration { return aDuration < bDuration }

        let aBytes = a.byteSize()
        let bBytes = b.byteSize()
        if aBytes != bBytes { return aBytes < bBytes }

        return a.id < b.id
    }

    private func effectiveBytes(for clip: VaultClipRecord, mirrorLocationId: String, heldClips: [String: HeldClip]) -> Int64 {
        if let held = heldClips[clip.id] { return held.bytes }
        return clip.byteSize(at: mirrorLocationId)
    }
}
