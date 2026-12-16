import Foundation

/// A conflict the home base refused to resolve silently: Simon decides which value stands.
/// Stored in `.findgood/needs-a-look.json`.
public struct NeedsALookItem: Codable, Equatable, Identifiable, Sendable {
    public enum Field: String, Codable, Sendable { case review, rating }

    public var id: String
    public var libraryId: String
    public var clipId: String
    public var field: Field
    /// What the master currently holds ("keep", "reject", "4", or nil when unset).
    public var masterValue: String?
    /// What the mirror asked to set.
    public var mirrorValue: String?
    public var fromDevice: String
    public var entrySeq: Int
    public var entryStamp: VaultStamp
    public var entryBaseRev: Int?
    public var masterRev: Int
    /// Plain-English explanation of why this needs Simon's attention.
    public var reason: String
    public var createdAt: Date

    public init(
        id: String = VaultID.make("nal"),
        libraryId: String,
        clipId: String,
        field: Field,
        masterValue: String?,
        mirrorValue: String?,
        fromDevice: String,
        entrySeq: Int,
        entryStamp: VaultStamp,
        entryBaseRev: Int?,
        masterRev: Int,
        reason: String,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.libraryId = libraryId
        self.clipId = clipId
        self.field = field
        self.masterValue = masterValue
        self.mirrorValue = mirrorValue
        self.fromDevice = fromDevice
        self.entrySeq = entrySeq
        self.entryStamp = entryStamp
        self.entryBaseRev = entryBaseRev
        self.masterRev = masterRev
        self.reason = reason
        self.createdAt = createdAt
    }
}

/// On-disk envelope for `.findgood/needs-a-look.json`.
public struct NeedsALookList: Codable, Equatable, Sendable {
    public static let currentSchema = "findgood.needs-a-look.v1"

    public var schema: String
    public var items: [NeedsALookItem]

    public init(items: [NeedsALookItem] = []) {
        self.schema = Self.currentSchema
        self.items = items
    }
}

/// A journal entry the base refused to apply (for example, evicting the only verified copy).
public struct RefusedEntry: Codable, Equatable, Sendable {
    public var seq: Int
    public var clipId: String
    public var reason: String

    public init(seq: Int, clipId: String, reason: String) {
        self.seq = seq
        self.clipId = clipId
        self.reason = reason
    }
}

/// A delete request from a mirror, queued for Simon to confirm on the base. Never deletes automatically.
public struct DeleteRequest: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var libraryId: String
    public var clipId: String
    public var fromDevice: String
    public var entrySeq: Int
    public var stamp: VaultStamp
    public var reason: String?
    public var requestedAt: Date

    public init(
        id: String = VaultID.make("del"),
        libraryId: String,
        clipId: String,
        fromDevice: String,
        entrySeq: Int,
        stamp: VaultStamp,
        reason: String?,
        requestedAt: Date = Date()
    ) {
        self.id = id
        self.libraryId = libraryId
        self.clipId = clipId
        self.fromDevice = fromDevice
        self.entrySeq = entrySeq
        self.stamp = stamp
        self.reason = reason
        self.requestedAt = requestedAt
    }
}

/// On-disk envelope for `.findgood/mirror/pending-deletes.json`.
public struct PendingDeleteList: Codable, Equatable, Sendable {
    public static let currentSchema = "findgood.pending-deletes.v1"

    public var schema: String
    public var requests: [DeleteRequest]

    public init(requests: [DeleteRequest] = []) {
        self.schema = Self.currentSchema
        self.requests = requests
    }
}

/// Outcome of applying a batch of journal entries on the home base (`POST /v1/journal` or `DirectTransport`).
public struct ApplyResult: Codable, Equatable, Sendable {
    /// Highest sequence number processed for the sending device.
    public var acknowledgedSeq: Int
    /// Sequence numbers newly applied in this call.
    public var applied: [Int]
    /// Sequence numbers already processed earlier (idempotent no-ops).
    public var skippedDuplicates: [Int]
    /// New items routed to `.findgood/needs-a-look.json` instead of being applied.
    public var needsALook: [NeedsALookItem]
    /// Entries refused (with plain-English reasons).
    public var refused: [RefusedEntry]
    /// Delete requests newly queued (never deleted).
    public var pendingDeletes: [DeleteRequest]
    /// Highest base revision seen after applying this batch.
    public var newRev: Int

    public init(
        acknowledgedSeq: Int = 0,
        applied: [Int] = [],
        skippedDuplicates: [Int] = [],
        needsALook: [NeedsALookItem] = [],
        refused: [RefusedEntry] = [],
        pendingDeletes: [DeleteRequest] = [],
        newRev: Int = 0
    ) {
        self.acknowledgedSeq = acknowledgedSeq
        self.applied = applied
        self.skippedDuplicates = skippedDuplicates
        self.needsALook = needsALook
        self.refused = refused
        self.pendingDeletes = pendingDeletes
        self.newRev = newRev
    }
}

/// Base-side merge engine for mirror journal entries (docs/VAULT.md, "Mirror sync").
/// The home base's HTTP service (`JournalApplying`, `POST /v1/journal`) and `DirectTransport` both call
/// `apply(entries:from:mirrorLocationId:) -> ApplyResult`. Every change it saves goes through the store's `commit`, so
/// each changed record gets the library's next revision as it is written.
public final class JournalApplier: @unchecked Sendable {
    public let store: MirrorRecordStore
    public let needsALookURL: URL
    public let pendingDeletesURL: URL
    public let stateURL: URL
    /// The library on the base, when the applier was made for one: its `locations.json` adds its master locations.
    public let library: Library?
    /// Location IDs given as master locations (never renamed or evicted by a mirror journal). The library's
    /// `locations.json` adds its own (`effectiveMasterLocationIds`).
    public let masterLocationIds: Set<String>
    /// Optional mapping from device ID (`dev_…`) to that mirror's `VaultLocation.id` (`loc_…`).
    public let deviceLocations: [String: String]

    /// The given master locations and the library's (`locations.json`, role `master`).
    public var effectiveMasterLocationIds: Set<String> {
        let registered = (try? library?.locations())?.locations.filter { $0.role == .master }.map(\.id) ?? []
        return masterLocationIds.union(registered)
    }

    /// Locations no mirror's journal may add to, rename, evict from or claim as its own: the master locations, and every
    /// place `locations.json` lists that isn't a mirror drive (a backup such as Google Drive, the base itself).
    public var protectedLocationIds: Set<String> { protectedLocationIds(masters: effectiveMasterLocationIds) }

    private func protectedLocationIds(masters: Set<String>) -> Set<String> {
        let registry = (try? library?.locations())?.locations ?? []
        return masters.union(registry.filter { $0.role != .mirror || $0.kind != .volume }.map(\.id))
    }

    /// The location a device's journal speaks for: the one the base maps it to, else the one its batch names, never a
    /// protected one and never one the base maps to another device. Nil when there is none: then the device can rename,
    /// evict or add nothing.
    ///
    /// It is only ever a location id (`loc_` and 26 letters and digits, `VaultID`): never a folder, and never turned
    /// into one here. The base finds a place's folder only through its own `locations.json`.
    private func ownLocation(of deviceId: String, claimed: String?, protected: Set<String>) -> String? {
        if let mapped = deviceLocations[deviceId] { return protected.contains(mapped) || !Self.isLocationId(mapped) ? nil : mapped }
        guard let claimed, Self.isLocationId(claimed), !protected.contains(claimed),
              !deviceLocations.contains(where: { $0.key != deviceId && $0.value == claimed }) else { return nil }
        return claimed
    }

    /// A location id as FindGood makes them (`VaultID.make("loc")`).
    static func isLocationId(_ id: String) -> Bool { VaultID.isValid(id, prefix: "loc") }

    /// The `source.root` of a clip the base knows only from a mirror's `addClip`: names the mirror's location, and is
    /// no path (it doesn't start with "/"), so nothing on the base is ever read through it. `markArrived` gives the
    /// clip the filed file as its source once its trip arrives.
    static func roadRoot(_ locationId: String) -> String { "mirror:" + locationId }

    /// Who made a change the applier knows of: a mirror's device id (`dev_…`), or this for the base itself (Simon in
    /// FindGood, a classifier run, anything not from a journal, including a change the applier only noticed).
    static let baseWriter = "base"

    private let lock = NSLock()
    /// `applier-state.json.lock`, beside the state: held (`flock`) for every change, so the app on the base and
    /// `findgood serve` (or the CLI) applying at once never lose each other's seqs or merge notes.
    private var stateLockURL: URL { stateURL.appendingPathExtension("lock") }

    /// `body` holding this process's lock and the state file's `flock`. Never call it from inside a catalogue lock
    /// (`Library.update`): the applier takes the state's lock first, then the catalogue's.
    private func exclusively<T>(_ body: () throws -> T) throws -> T {
        try lock.withLock { try MirrorFileLock.withLock(stateLockURL, body) }
    }

    /// Test hook: runs before each of the applier's files is written.
    var beforeSave: ((URL) throws -> Void)?

    private struct ClipMergeMeta: Codable, Equatable {
        var tagAddedAt: [String: VaultStamp] = [:]
        var tagRemovedAt: [String: VaultStamp] = [:]
        var reviewStamp: VaultStamp?
        var reviewChangedAtRev: Int?
        var hasSeenReview: Bool = false
        var lastReviewDecision: ClipRecord.Review.Decision?
        var ratingStamp: VaultStamp?
        var ratingChangedAtRev: Int?
        var hasSeenRating: Bool = false
        var lastRating: Int?
        /// The last revision each writer changed the review at (`baseWriter` or a device id). Absent in older state: then
        /// `reviewChangedAtRev` counts as a change by someone else.
        var reviewWriters: [String: Int]?
        var ratingWriters: [String: Int]?
        /// The tags as the applier last saw or left them (nil until it first does), so a tag the base added since is noticed.
        var knownTags: [String]?
        /// The revision each current tag was added at (0: there before any mirror's revision), and by whom.
        var tagAddedRev: [String: Int]?
        var tagAddedBy: [String: String]?

        mutating func noteReview(changedAt rev: Int, by writer: String) {
            var writers = reviewWriters ?? reviewChangedAtRev.map { [JournalApplier.baseWriter: $0] } ?? [:]
            writers[writer] = max(writers[writer] ?? 0, rev)
            reviewWriters = writers
            reviewChangedAtRev = rev
        }

        mutating func noteRating(changedAt rev: Int, by writer: String) {
            var writers = ratingWriters ?? ratingChangedAtRev.map { [JournalApplier.baseWriter: $0] } ?? [:]
            writers[writer] = max(writers[writer] ?? 0, rev)
            ratingWriters = writers
            ratingChangedAtRev = rev
        }

        /// Someone other than `device` changed the review after `baseRev`: what the device saw is out of date.
        func reviewChanged(after baseRev: Int, byOtherThan device: String) -> Bool {
            guard let writers = reviewWriters else { return (reviewChangedAtRev ?? 0) > baseRev }
            return writers.contains { $0.key != device && $0.value > baseRev }
        }

        func ratingChanged(after baseRev: Int, byOtherThan device: String) -> Bool {
            guard let writers = ratingWriters else { return (ratingChangedAtRev ?? 0) > baseRev }
            return writers.contains { $0.key != device && $0.value > baseRev }
        }

        /// Who set the review as it stands (the latest writer), when the applier knows.
        var lastReviewWriter: String? { reviewWriters?.max { $0.value < $1.value }?.key }
    }

    /// What the base has taken from one journal: the seqs applied (or refused, or skipped) and the highest one.
    private struct JournalProgress: Codable, Equatable {
        var deviceId: String
        var appliedSeqs: [Int] = []
        var acknowledgedSeq: Int = 0
    }

    /// `applier-state.json`. Since v2, seqs are kept per journal (`journals`, by `<deviceId>/<journalId>`): two journals
    /// from one Mac (a second or re-made mirror drive, a Migration Assistant copy) are two journals, and neither's
    /// entries are ever taken for the other's. A v1 file's per-device seqs stay in `appliedSeqs` / `acknowledgedSeq`
    /// until the journal they came from syncs again (`continuesDevice`), and keep serving callers that name no journal.
    private struct ApplierState: Codable, Equatable {
        var schema = "findgood.applier-state.v2"
        var journals: [String: JournalProgress] = [:]
        /// Seqs by device id, from before journals had ids.
        var appliedSeqs: [String: [Int]] = [:]
        var acknowledgedSeq: [String: Int] = [:]
        var clips: [String: ClipMergeMeta] = [:]

        init() {}

        private enum CodingKeys: String, CodingKey { case schema, journals, appliedSeqs, acknowledgedSeq, clips }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            schema = "findgood.applier-state.v2"
            journals = try c.decodeIfPresent([String: JournalProgress].self, forKey: .journals) ?? [:]
            appliedSeqs = try c.decodeIfPresent([String: [Int]].self, forKey: .appliedSeqs) ?? [:]
            acknowledgedSeq = try c.decodeIfPresent([String: Int].self, forKey: .acknowledgedSeq) ?? [:]
            clips = try c.decodeIfPresent([String: ClipMergeMeta].self, forKey: .clips) ?? [:]
        }

        /// The key a journal's progress is kept under: its device and its own id, so neither alone can stand for another's.
        static func key(device: String, journal: String) -> String { device + "/" + journal }
    }

    public init(
        library: Library,
        store: MirrorRecordStore? = nil,
        masterLocationIds: Set<String> = [],
        deviceLocations: [String: String] = [:]
    ) {
        self.store = store ?? FileMirrorRecordStore(library: library)
        self.library = library
        self.needsALookURL = library.workspace.appendingPathComponent("needs-a-look.json")
        let mirrorDir = library.workspace.appendingPathComponent("mirror", isDirectory: true)
        self.pendingDeletesURL = mirrorDir.appendingPathComponent("pending-deletes.json")
        self.stateURL = mirrorDir.appendingPathComponent("applier-state.json")
        self.masterLocationIds = masterLocationIds
        self.deviceLocations = deviceLocations
        self.store.noteMasterLocations(effectiveMasterLocationIds)
    }

    public init(
        store: MirrorRecordStore,
        workspace: URL,
        masterLocationIds: Set<String> = [],
        deviceLocations: [String: String] = [:]
    ) {
        self.store = store
        self.library = nil
        self.needsALookURL = workspace.appendingPathComponent("needs-a-look.json")
        let mirrorDir = workspace.appendingPathComponent("mirror", isDirectory: true)
        self.pendingDeletesURL = mirrorDir.appendingPathComponent("pending-deletes.json")
        self.stateURL = mirrorDir.appendingPathComponent("applier-state.json")
        self.masterLocationIds = masterLocationIds
        self.deviceLocations = deviceLocations
        self.store.noteMasterLocations(masterLocationIds)
    }

    /// Applies mirror journal entries in sequence order. Applying the same entries twice changes nothing.
    /// `mirrorLocationId` is the sending mirror's own location (a rename changes only its path there; an eviction or a
    /// new clip is only ever about its copy there). `deviceLocations`, when it maps the device, decides instead.
    ///
    /// `journal` is the mirror journal's own id (`MirrorJournal.identity`): a seq is a duplicate only of the same
    /// journal's (from the same device), so a second journal on one Mac starting again at 1 is never swallowed. Without
    /// one (in-process callers from before journal ids), seqs are counted per device as they were. `continuesDevice`: the
    /// journal was kept before journals had ids, so its first batch takes the device's old seqs as its own.
    ///
    /// The effects are saved before the record of what was applied: Needs a look and delete requests first, then
    /// `applier-state.json`. A stop between them leaves entries to be applied again (Needs a look for one already
    /// applied, at worst), never applied entries whose effects were lost.
    public func apply(entries: [JournalEntry], from deviceId: String, journal: String? = nil, continuesDevice: Bool = false,
                      mirrorLocationId: String? = nil) throws -> ApplyResult {
        let masters = effectiveMasterLocationIds
        store.noteMasterLocations(masters)
        let protected = protectedLocationIds(masters: masters)
        let own = ownLocation(of: deviceId, claimed: mirrorLocationId, protected: protected)
        return try exclusively {
            var state = try loadStateLocked()
            var needsALookList = try loadNeedsALookLocked()
            var pendingDeletesList = try loadPendingDeletesLocked()
            var stateDirty = false
            var progress: JournalProgress
            /// The device's seqs from before journals had ids. They may have been another of the device's journals'
            /// (two mirror drives each counted from 1), so this journal doesn't take them as its own (its later entries
            /// under those numbers would be skipped for ever). It starts its own count, and an entry it sends again
            /// under one of those numbers is applied again (the merges are stamped, so that is harmless), all but a
            /// delete request (one lost is safe; one brought back after it was resolved is not).
            var inherited: Set<Int> = []
            if let journal {
                let key = ApplierState.key(device: deviceId, journal: journal)
                if let known = state.journals[key] {
                    progress = known
                } else if continuesDevice, let old = state.appliedSeqs[deviceId] {
                    // The journal the device kept before journals had ids: it carries on from the seqs it had then, once.
                    inherited = Set(old)
                    progress = JournalProgress(deviceId: deviceId)
                    state.appliedSeqs[deviceId] = nil
                    state.acknowledgedSeq[deviceId] = nil
                    stateDirty = true
                } else {
                    progress = JournalProgress(deviceId: deviceId)
                }
            } else {
                progress = JournalProgress(deviceId: deviceId, appliedSeqs: state.appliedSeqs[deviceId] ?? [], acknowledgedSeq: state.acknowledgedSeq[deviceId] ?? 0)
            }
            var seenSet = Set(progress.appliedSeqs)
            var ackSeq = progress.acknowledgedSeq
            var result = ApplyResult(acknowledgedSeq: ackSeq)

            var needsALookDirty = false
            var pendingDeletesDirty = false

            let ordered = entries.sorted { ($0.seq, $0.stamp) < ($1.seq, $1.stamp) }

            for entry in ordered {
                if inherited.contains(entry.seq), !seenSet.contains(entry.seq), case .requestDelete = entry.op {
                    result.skippedDuplicates.append(entry.seq)
                    seenSet.insert(entry.seq)
                    ackSeq = max(ackSeq, entry.seq)
                    stateDirty = true
                    continue
                }
                if seenSet.contains(entry.seq) {
                    result.skippedDuplicates.append(entry.seq)
                    ackSeq = max(ackSeq, entry.seq)
                    continue
                }

                // A clip id names a catalogue file: one that could lead out of the catalogue is never used.
                guard MirrorPaths.isClipId(entry.clipId) else {
                    result.refused.append(RefusedEntry(seq: entry.seq, clipId: entry.clipId, reason: "\"\(entry.clipId)\" isn't a clip id."))
                    seenSet.insert(entry.seq)
                    ackSeq = max(ackSeq, entry.seq)
                    stateDirty = true
                    continue
                }

                switch entry.op {
                case .addTags(let tags):
                    try applyAddTags(tags, entry: entry, from: deviceId, state: &state, result: &result)
                case .removeTags(let tags):
                    try applyRemoveTags(tags, entry: entry, from: deviceId, state: &state, result: &result)
                case .setReview(let decision):
                    try applySetReview(
                        decision,
                        entry: entry,
                        from: deviceId,
                        state: &state,
                        needsALookList: &needsALookList,
                        needsALookDirty: &needsALookDirty,
                        result: &result
                    )
                case .setRating(let rating):
                    try applySetRating(
                        rating,
                        entry: entry,
                        from: deviceId,
                        state: &state,
                        needsALookList: &needsALookList,
                        needsALookDirty: &needsALookDirty,
                        result: &result
                    )
                case .renameLocal(let fromPath, let toPath):
                    try applyRenameLocal(from: fromPath, to: toPath, entry: entry, own: own, result: &result)
                case .evictLocal(let locationId):
                    try applyEvictLocal(locationId: locationId, entry: entry, own: own, protected: protected, result: &result)
                case .requestDelete(let reason):
                    let request = DeleteRequest(
                        libraryId: entry.libraryId,
                        clipId: entry.clipId,
                        fromDevice: deviceId,
                        entrySeq: entry.seq,
                        stamp: entry.stamp,
                        reason: reason,
                        requestedAt: Date(timeIntervalSince1970: Double(entry.stamp.ms) / 1000.0)
                    )
                    pendingDeletesList.requests.append(request)
                    pendingDeletesDirty = true
                    result.pendingDeletes.append(request)
                    result.applied.append(entry.seq)
                case .addClip(let location):
                    try applyAddClip(location, entry: entry, own: own, result: &result)
                }

                seenSet.insert(entry.seq)
                ackSeq = max(ackSeq, entry.seq)
                stateDirty = true
            }

            // Effects first; what counts as applied last.
            if needsALookDirty {
                try saveNeedsALookLocked(needsALookList)
            }
            if pendingDeletesDirty {
                try savePendingDeletesLocked(pendingDeletesList)
            }
            if stateDirty {
                progress.appliedSeqs = seenSet.sorted()
                progress.acknowledgedSeq = ackSeq
                if let journal {
                    state.journals[ApplierState.key(device: deviceId, journal: journal)] = progress
                } else {
                    state.appliedSeqs[deviceId] = progress.appliedSeqs
                    state.acknowledgedSeq[deviceId] = ackSeq
                }
                try saveStateLocked(state)
            }

            result.acknowledgedSeq = ackSeq
            result.newRev = try store.latestRev()
            return result
        }
    }

    // MARK: - Master-side edit hooks (so the applier knows when the base itself edited a field)

    /// Records a review change made directly on the home base, bumping `rev` and tracking its stamp.
    @discardableResult
    public func recordMasterReview(
        clipId: String,
        decision: ClipRecord.Review.Decision?,
        stamp: VaultStamp
    ) throws -> VaultClipRecord {
        try exclusively {
            guard var clip = try store.get(clipId: clipId) else {
                throw FindGoodError.invalid("Clip \(clipId) was not found.")
            }
            let read = clip
            var state = try loadStateLocked()
            var meta = state.clips[clipId] ?? ClipMergeMeta()
            snapshotUnseenFields(from: clip, baseRev: nil, into: &meta)
            let stampDate = Date(timeIntervalSince1970: Double(stamp.ms) / 1000.0)
            clip.record.review = decision.map { ClipRecord.Review(decision: $0, at: stampDate) }
            clip = try store.commit(clip, changedFrom: read)
            meta.reviewStamp = stamp
            meta.noteReview(changedAt: clip.rev, by: Self.baseWriter)
            meta.hasSeenReview = true
            meta.lastReviewDecision = decision
            state.clips[clipId] = meta
            try saveStateLocked(state)
            return clip
        }
    }

    /// Records a rating change made directly on the home base, bumping `rev` and tracking its stamp.
    @discardableResult
    public func recordMasterRating(
        clipId: String,
        rating: Int?,
        stamp: VaultStamp
    ) throws -> VaultClipRecord {
        try exclusively {
            if let rating, !(1...5).contains(rating) {
                throw FindGoodError.invalid("Rating must be between 1 and 5.")
            }
            guard var clip = try store.get(clipId: clipId) else {
                throw FindGoodError.invalid("Clip \(clipId) was not found.")
            }
            let read = clip
            var state = try loadStateLocked()
            var meta = state.clips[clipId] ?? ClipMergeMeta()
            snapshotUnseenFields(from: clip, baseRev: nil, into: &meta)
            clip.record.rating = rating
            clip = try store.commit(clip, changedFrom: read)
            meta.ratingStamp = stamp
            meta.noteRating(changedAt: clip.rev, by: Self.baseWriter)
            meta.hasSeenRating = true
            meta.lastRating = rating
            state.clips[clipId] = meta
            try saveStateLocked(state)
            return clip
        }
    }

    /// Records tags added or removed directly on the home base so concurrent mirror removals know what existed.
    @discardableResult
    public func recordMasterTags(
        clipId: String,
        added: [String] = [],
        removed: [String] = [],
        stamp: VaultStamp
    ) throws -> VaultClipRecord {
        try exclusively {
            guard var clip = try store.get(clipId: clipId) else {
                throw FindGoodError.invalid("Clip \(clipId) was not found.")
            }
            let read = clip
            var state = try loadStateLocked()
            var meta = state.clips[clipId] ?? ClipMergeMeta()
            snapshotUnseenFields(from: clip, baseRev: nil, into: &meta)
            var tags = clip.effectiveTags
            var newlyAdded: [String] = []
            for raw in added {
                let tag = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !tag.isEmpty else { continue }
                meta.tagAddedAt[tag] = maxStamp(meta.tagAddedAt[tag], stamp)
                if !tags.contains(tag) { tags.append(tag); newlyAdded.append(tag) }
            }
            for raw in removed {
                let tag = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !tag.isEmpty else { continue }
                meta.tagRemovedAt[tag] = maxStamp(meta.tagRemovedAt[tag], stamp)
                tags.removeAll { $0 == tag }
            }
            setTags(tags, on: &clip)
            clip = try store.commit(clip, changedFrom: read)
            noteTags(newlyAdded, addedAt: clip.rev, by: Self.baseWriter, now: clip, into: &meta)
            state.clips[clipId] = meta
            try saveStateLocked(state)
            return clip
        }
    }

    /// Records an arrival receipt on the base: adds the verified master location, which ends `onlyCopy`. With
    /// `masterRoot` (where the master is on the base), a clip the base knew only from a mirror's `addClip` takes the
    /// filed file as its source.
    @discardableResult
    public func markArrived(clipId: String, masterLocation: ClipLocation, masterRoot: URL? = nil) throws -> VaultClipRecord {
        store.noteMasterLocations([masterLocation.at])
        return try exclusively {
            guard var clip = try store.get(clipId: clipId) else {
                throw FindGoodError.invalid("Clip \(clipId) was not found.")
            }
            let read = clip
            upsertLocation(masterLocation, in: &clip.locations)
            if clip.sha256 == nil { clip.sha256 = masterLocation.sha256 }
            if masterLocation.isVerifiedOriginal, let hash = masterLocation.sha256, clip.sha256 == nil || clip.sha256 == hash {
                clip.onlyCopy = false
                if let masterRoot, !clip.record.source.root.hasPrefix("/"), let path = masterLocation.path ?? Optional(clip.record.source.relativePath) {
                    clip.record.source = ClipRecord.Source(root: masterRoot.standardizedFileURL.path, relativePath: path,
                                                           byteSize: masterLocation.bytes ?? clip.record.source.byteSize, modified: clip.record.source.modified)
                    if path == clip.record.source.relativePath, let at = clip.locations.firstIndex(where: { $0.at == masterLocation.at && $0.role == .original }) {
                        clip.locations[at].path = nil
                    }
                }
            }
            return try store.commit(clip, changedFrom: read)
        }
    }

    // MARK: - Reading & resolving review queues

    public func loadNeedsALook() throws -> [NeedsALookItem] {
        try lock.withLock { try loadNeedsALookLocked().items }
    }

    public func loadPendingDeletes() throws -> [DeleteRequest] {
        try lock.withLock { try loadPendingDeletesLocked().requests }
    }

    /// Resolves a pending delete request under the applier's lock (the one `apply` writes the list under), so a request
    /// arriving meanwhile is never lost and a resolved one never comes back. `act` runs first with the request (Keep:
    /// nothing; Delete: the checks and the Trash); when it throws, the request stays.
    public func resolvePendingDelete(id: String, _ act: (DeleteRequest) throws -> Void) throws {
        try exclusively {
            var list = try loadPendingDeletesLocked()
            guard let index = list.requests.firstIndex(where: { $0.id == id }) else { return }
            try act(list.requests[index])
            list.requests.remove(at: index)
            try savePendingDeletesLocked(list)
        }
    }

    /// Resolves a **Needs a look** item: `keepMirror = true` applies the mirror's value; `false` keeps the master's.
    public func resolveNeedsALook(id: String, keepMirror: Bool, at stamp: VaultStamp) throws {
        try exclusively {
            var list = try loadNeedsALookLocked()
            guard let index = list.items.firstIndex(where: { $0.id == id }) else { return }
            let item = list.items.remove(at: index)
            if keepMirror, var clip = try store.get(clipId: item.clipId) {
                let read = clip
                var state = try loadStateLocked()
                var meta = state.clips[item.clipId] ?? ClipMergeMeta()
                switch item.field {
                case .review:
                    let decision = item.mirrorValue.flatMap(ClipRecord.Review.Decision.init(rawValue:))
                    let date = Date(timeIntervalSince1970: Double(stamp.ms) / 1000.0)
                    clip.record.review = decision.map { ClipRecord.Review(decision: $0, at: date) }
                    clip = try store.commit(clip, changedFrom: read)
                    meta.reviewStamp = stamp
                    meta.noteReview(changedAt: clip.rev, by: Self.baseWriter)
                    meta.hasSeenReview = true
                    meta.lastReviewDecision = decision
                case .rating:
                    let rating = item.mirrorValue.flatMap(Int.init)
                    clip.record.rating = rating
                    clip = try store.commit(clip, changedFrom: read)
                    meta.ratingStamp = stamp
                    meta.noteRating(changedAt: clip.rev, by: Self.baseWriter)
                    meta.hasSeenRating = true
                    meta.lastRating = rating
                }
                state.clips[item.clipId] = meta
                try saveStateLocked(state)
            }
            try saveNeedsALookLocked(list)
        }
    }

    // MARK: - Operation Handlers

    private func applyAddTags(
        _ rawTags: [String],
        entry: JournalEntry,
        from deviceId: String,
        state: inout ApplierState,
        result: inout ApplyResult
    ) throws {
        guard var clip = try store.get(clipId: entry.clipId) else {
            result.refused.append(RefusedEntry(seq: entry.seq, clipId: entry.clipId, reason: "Clip \(entry.clipId) was not found in the catalogue."))
            return
        }
        let read = clip
        var meta = state.clips[entry.clipId] ?? ClipMergeMeta()
        snapshotUnseenFields(from: clip, baseRev: entry.baseRev, into: &meta)
        var tags = clip.effectiveTags
        var newlyAdded: [String] = []

        for raw in rawTags {
            let tag = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !tag.isEmpty else { continue }
            if let removedAt = meta.tagRemovedAt[tag], removedAt > entry.stamp {
                // A newer removal already won over this add.
                continue
            }
            meta.tagAddedAt[tag] = maxStamp(meta.tagAddedAt[tag], entry.stamp)
            if !tags.contains(tag) {
                tags.append(tag)
                newlyAdded.append(tag)
            }
        }

        if !newlyAdded.isEmpty {
            setTags(tags, on: &clip)
            clip = try store.commit(clip, changedFrom: read)
        }
        noteTags(newlyAdded, addedAt: clip.rev, by: deviceId, now: clip, into: &meta)
        state.clips[entry.clipId] = meta
        result.applied.append(entry.seq)
    }

    /// A removal only removes what the mirror saw: a tag added after the entry's `baseRev` by anyone else (the base, or
    /// another mirror) stays, and so does one whose add is stamped after the removal. Tags kept for the first reason are
    /// reported (`refused`, with the tags named), so the mirror can remove them again once it has synced.
    private func applyRemoveTags(
        _ rawTags: [String],
        entry: JournalEntry,
        from deviceId: String,
        state: inout ApplierState,
        result: inout ApplyResult
    ) throws {
        guard var clip = try store.get(clipId: entry.clipId) else {
            result.refused.append(RefusedEntry(seq: entry.seq, clipId: entry.clipId, reason: "Clip \(entry.clipId) was not found in the catalogue."))
            return
        }
        let read = clip
        var meta = state.clips[entry.clipId] ?? ClipMergeMeta()
        snapshotUnseenFields(from: clip, baseRev: entry.baseRev, into: &meta)
        var tags = clip.effectiveTags
        var changed = false
        var unseen: [String] = []
        let epochStamp = VaultStamp(ms: 0, counter: 0, device: "")

        for raw in rawTags {
            let tag = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !tag.isEmpty else { continue }
            // A removal only removes tags that existed when the entry was made.
            let addedAt = meta.tagAddedAt[tag] ?? epochStamp
            if addedAt > entry.stamp {
                continue
            }
            if tags.contains(tag), let addedRev = meta.tagAddedRev?[tag], meta.tagAddedBy?[tag] != deviceId, addedRev > (entry.baseRev ?? 0) {
                unseen.append(tag)
                continue
            }
            meta.tagRemovedAt[tag] = maxStamp(meta.tagRemovedAt[tag], entry.stamp)
            let before = tags.count
            tags.removeAll { $0 == tag }
            if tags.count != before {
                changed = true
                meta.tagAddedRev?[tag] = nil
                meta.tagAddedBy?[tag] = nil
            }
        }

        if changed {
            setTags(tags, on: &clip)
            clip = try store.commit(clip, changedFrom: read)
        }
        meta.knownTags = clip.effectiveTags
        state.clips[entry.clipId] = meta
        result.applied.append(entry.seq)
        if !unseen.isEmpty {
            result.refused.append(RefusedEntry(seq: entry.seq, clipId: entry.clipId, reason:
                "Kept \(unseen.joined(separator: ", ")): added after this mirror last synced, so it never saw them. Sync, then remove them again."))
        }
    }

    private func applySetReview(
        _ rawDecision: String?,
        entry: JournalEntry,
        from deviceId: String,
        state: inout ApplierState,
        needsALookList: inout NeedsALookList,
        needsALookDirty: inout Bool,
        result: inout ApplyResult
    ) throws {
        guard var clip = try store.get(clipId: entry.clipId) else {
            result.refused.append(RefusedEntry(seq: entry.seq, clipId: entry.clipId, reason: "Clip \(entry.clipId) was not found in the catalogue."))
            return
        }
        let read = clip

        let incoming: ClipRecord.Review.Decision?
        if let rawDecision {
            guard let parsed = ClipRecord.Review.Decision(rawValue: rawDecision) else {
                result.refused.append(RefusedEntry(seq: entry.seq, clipId: entry.clipId, reason: "Unknown review decision '\(rawDecision)'."))
                return
            }
            incoming = parsed
        } else {
            incoming = nil
        }

        var meta = state.clips[entry.clipId] ?? ClipMergeMeta()
        if !meta.hasSeenRating {
            if let baseRev = entry.baseRev, clip.rev > baseRev, clip.record.rating != nil {
                meta.noteRating(changedAt: clip.rev, by: Self.baseWriter)
            }
            meta.hasSeenRating = true
            meta.lastRating = clip.record.rating
        }
        let currentDecision = clip.record.review?.decision

        // Notice direct master changes made outside recordMasterReview.
        if meta.hasSeenReview {
            if currentDecision != meta.lastReviewDecision {
                meta.noteReview(changedAt: clip.rev, by: Self.baseWriter)
                meta.lastReviewDecision = currentDecision
            }
        } else if let baseRev = entry.baseRev, clip.rev > baseRev, currentDecision != nil {
            meta.noteReview(changedAt: clip.rev, by: Self.baseWriter)
        }

        // The value standing is this mirror's own (its earlier entry): changing its mind is no disagreement.
        let currentIsOwn = meta.hasSeenReview && meta.lastReviewWriter == deviceId
        let isKeepVsReject = !currentIsOwn && ((currentDecision == .keep && incoming == .reject)
            || (currentDecision == .reject && incoming == .keep))
        // Only someone else's change since the mirror's revision counts against it, never its own earlier entries.
        let masterChangedAfterBase = entry.baseRev.map { meta.reviewChanged(after: $0, byOtherThan: deviceId) } ?? false

        if isKeepVsReject || (masterChangedAfterBase && currentDecision != incoming) {
            let reason = isKeepVsReject
                ? "Master and mirror disagree (keep vs reject)."
                : "Review changed on the base after this mirror last synced."
            let item = NeedsALookItem(
                libraryId: entry.libraryId,
                clipId: entry.clipId,
                field: .review,
                masterValue: currentDecision?.rawValue,
                mirrorValue: incoming?.rawValue,
                fromDevice: deviceId,
                entrySeq: entry.seq,
                entryStamp: entry.stamp,
                entryBaseRev: entry.baseRev,
                masterRev: clip.rev,
                reason: reason,
                createdAt: Date(timeIntervalSince1970: Double(entry.stamp.ms) / 1000.0)
            )
            needsALookList.items.append(item)
            needsALookDirty = true
            result.needsALook.append(item)
            state.clips[entry.clipId] = meta
            return
        }

        // Latest stamp wins.
        if let existingStamp = meta.reviewStamp, entry.stamp < existingStamp {
            state.clips[entry.clipId] = meta
            result.applied.append(entry.seq)
            return
        }

        let stampDate = Date(timeIntervalSince1970: Double(entry.stamp.ms) / 1000.0)
        clip.record.review = incoming.map { ClipRecord.Review(decision: $0, at: stampDate) }
        meta.reviewStamp = entry.stamp
        meta.hasSeenReview = true
        meta.lastReviewDecision = incoming

        if currentDecision != incoming {
            clip = try store.commit(clip, changedFrom: read)
            meta.noteReview(changedAt: clip.rev, by: deviceId)
        }
        state.clips[entry.clipId] = meta
        result.applied.append(entry.seq)
    }

    private func applySetRating(
        _ incoming: Int?,
        entry: JournalEntry,
        from deviceId: String,
        state: inout ApplierState,
        needsALookList: inout NeedsALookList,
        needsALookDirty: inout Bool,
        result: inout ApplyResult
    ) throws {
        if let incoming, !(1...5).contains(incoming) {
            result.refused.append(RefusedEntry(seq: entry.seq, clipId: entry.clipId, reason: "Rating \(incoming) is out of range (must be 1 to 5)."))
            return
        }
        guard var clip = try store.get(clipId: entry.clipId) else {
            result.refused.append(RefusedEntry(seq: entry.seq, clipId: entry.clipId, reason: "Clip \(entry.clipId) was not found in the catalogue."))
            return
        }
        let read = clip

        var meta = state.clips[entry.clipId] ?? ClipMergeMeta()
        if !meta.hasSeenReview {
            if let baseRev = entry.baseRev, clip.rev > baseRev, clip.record.review != nil {
                meta.noteReview(changedAt: clip.rev, by: Self.baseWriter)
            }
            meta.hasSeenReview = true
            meta.lastReviewDecision = clip.record.review?.decision
        }
        let currentRating = clip.record.rating

        if meta.hasSeenRating {
            if currentRating != meta.lastRating {
                meta.noteRating(changedAt: clip.rev, by: Self.baseWriter)
                meta.lastRating = currentRating
            }
        } else if let baseRev = entry.baseRev, clip.rev > baseRev, currentRating != nil {
            meta.noteRating(changedAt: clip.rev, by: Self.baseWriter)
        }

        // Only someone else's change since the mirror's revision counts against it, never its own earlier entries.
        let masterChangedAfterBase = entry.baseRev.map { meta.ratingChanged(after: $0, byOtherThan: deviceId) } ?? false

        if masterChangedAfterBase && currentRating != incoming {
            let item = NeedsALookItem(
                libraryId: entry.libraryId,
                clipId: entry.clipId,
                field: .rating,
                masterValue: currentRating.map(String.init),
                mirrorValue: incoming.map(String.init),
                fromDevice: deviceId,
                entrySeq: entry.seq,
                entryStamp: entry.stamp,
                entryBaseRev: entry.baseRev,
                masterRev: clip.rev,
                reason: "Rating changed on the base after this mirror last synced.",
                createdAt: Date(timeIntervalSince1970: Double(entry.stamp.ms) / 1000.0)
            )
            needsALookList.items.append(item)
            needsALookDirty = true
            result.needsALook.append(item)
            state.clips[entry.clipId] = meta
            return
        }

        if let existingStamp = meta.ratingStamp, entry.stamp < existingStamp {
            state.clips[entry.clipId] = meta
            result.applied.append(entry.seq)
            return
        }

        clip.record.rating = incoming
        meta.ratingStamp = entry.stamp
        meta.hasSeenRating = true
        meta.lastRating = incoming

        if currentRating != incoming {
            clip = try store.commit(clip, changedFrom: read)
            meta.noteRating(changedAt: clip.rev, by: deviceId)
        }
        state.clips[entry.clipId] = meta
        result.applied.append(entry.seq)
    }

    /// Renames the mirror's own copy only (`own`): the path must be a footage path inside its folder.
    private func applyRenameLocal(
        from oldPath: String,
        to newPath: String,
        entry: JournalEntry,
        own: String?,
        result: inout ApplyResult
    ) throws {
        guard var clip = try store.get(clipId: entry.clipId) else {
            result.refused.append(RefusedEntry(seq: entry.seq, clipId: entry.clipId, reason: "Clip \(entry.clipId) was not found in the catalogue."))
            return
        }
        let read = clip

        guard MirrorPaths.isMediaPath(newPath) else {
            result.refused.append(RefusedEntry(seq: entry.seq, clipId: entry.clipId, reason: "\(newPath) isn't a footage path inside the mirror's folder."))
            return
        }
        guard let own else {
            result.refused.append(RefusedEntry(seq: entry.seq, clipId: entry.clipId, reason: "FindGood can't tell which drive this mirror is, so it renames nothing there."))
            return
        }
        guard let idx = clip.locations.firstIndex(where: { $0.at == own && $0.role == .original }) else {
            result.refused.append(RefusedEntry(seq: entry.seq, clipId: entry.clipId, reason: "This mirror has no copy of clip \(entry.clipId) at \(oldPath) to rename."))
            return
        }

        // Only the mirror location's path changes; master location and clip source path stay untouched.
        if clip.locations[idx].path != newPath {
            clip.locations[idx].path = newPath
            clip = try store.commit(clip, changedFrom: read)
        }
        result.applied.append(entry.seq)
    }

    /// Removes the mirror's own copy (`own`) from the record, and only when a place that counts (the master or a backup)
    /// holds a verified original with the same SHA-256.
    private func applyEvictLocal(
        locationId: String,
        entry: JournalEntry,
        own: String?,
        protected: Set<String>,
        result: inout ApplyResult
    ) throws {
        guard var clip = try store.get(clipId: entry.clipId) else {
            result.refused.append(RefusedEntry(seq: entry.seq, clipId: entry.clipId, reason: "Clip \(entry.clipId) was not found in the catalogue."))
            return
        }
        let read = clip
        if protected.contains(locationId) {
            result.refused.append(RefusedEntry(seq: entry.seq, clipId: entry.clipId, reason: "Cannot evict from master location \(locationId) (the master, a backup or the base)."))
            return
        }
        guard Self.isLocationId(locationId) else {
            result.refused.append(RefusedEntry(seq: entry.seq, clipId: entry.clipId, reason: "\(locationId.prefix(80)) isn't a location id."))
            return
        }
        guard let own, locationId == own else {
            result.refused.append(RefusedEntry(seq: entry.seq, clipId: entry.clipId, reason: "A mirror can only evict its own copy, and \(locationId) isn't this mirror's."))
            return
        }

        let expectedHash = clip.locations.first(where: { $0.at == locationId && $0.role == .original })?.sha256 ?? clip.sha256
        guard let expectedHash, !expectedHash.isEmpty else {
            result.refused.append(RefusedEntry(seq: entry.seq, clipId: entry.clipId, reason: "Refused eviction from \(locationId): no SHA-256 hash on record to verify another copy."))
            return
        }

        let hasVerifiedBackup = clip.locations.contains { loc in
            loc.at != locationId && loc.isVerifiedOriginal && loc.sha256 == expectedHash
        }
        guard hasVerifiedBackup, !clip.onlyCopy else {
            result.refused.append(RefusedEntry(seq: entry.seq, clipId: entry.clipId, reason: "Refused eviction from \(locationId): no other location holds a verified original with matching SHA-256."))
            return
        }

        let before = clip.locations.count
        clip.locations.removeAll { $0.at == locationId }
        if clip.locations.count != before {
            clip = try store.commit(clip, changedFrom: read)
        }
        result.applied.append(entry.seq)
    }

    /// A clip the mirror met on the road: only ever its own copy (`own`), never a master, backup or another mirror's.
    /// It never ends "only copy" (only the base's arrival or verify does), and never gives an existing record its hash.
    /// A new record's source is `roadRoot` (no path on the base): the base serves nothing for it until it arrives.
    private func applyAddClip(
        _ location: ClipLocation,
        entry: JournalEntry,
        own: String?,
        result: inout ApplyResult
    ) throws {
        guard let own else {
            result.refused.append(RefusedEntry(seq: entry.seq, clipId: entry.clipId, reason: "FindGood can't tell which drive this mirror is, so it takes no new clip from it."))
            return
        }
        guard location.at == own else {
            result.refused.append(RefusedEntry(seq: entry.seq, clipId: entry.clipId, reason: "A mirror can only add its own copy, and \(location.at) isn't this mirror's."))
            return
        }
        guard location.path.map(MirrorPaths.isMediaPath) ?? true else {
            result.refused.append(RefusedEntry(seq: entry.seq, clipId: entry.clipId, reason: "\(location.path ?? "") isn't a footage path inside the mirror's folder."))
            return
        }
        let stampDate = Date(timeIntervalSince1970: Double(entry.stamp.ms) / 1000.0)
        if var existing = try store.get(clipId: entry.clipId) {
            let read = existing
            upsertLocation(location, in: &existing.locations)
            try store.commit(existing, changedFrom: read)
        } else {
            let source = ClipRecord.Source(
                root: Self.roadRoot(location.at),
                relativePath: location.path ?? entry.clipId,
                byteSize: location.bytes ?? 0,
                modified: location.verified ?? stampDate
            )
            let record = ClipRecord(id: entry.clipId, source: source)
            let newClip = VaultClipRecord(
                record: record,
                sha256: location.sha256,
                locations: [location],
                onlyCopy: true
            )
            // Made new: laid over one that appeared meanwhile, keeping what it has.
            try store.commit(newClip, changedFrom: VaultClipRecord?.none)
        }
        result.applied.append(entry.seq)
    }

    // MARK: - Helpers

    /// Captures the clip's current `review` and `rating` before another operation (like tagging) bumps `clip.rev`,
    /// so a later entry from the same batch against the same `baseRev` doesn't mistake that rev bump for a master edit.
    /// Notices tags the base added since the applier last saw the clip too (`observeTags`).
    private func snapshotUnseenFields(from clip: VaultClipRecord, baseRev: Int?, into meta: inout ClipMergeMeta) {
        if !meta.hasSeenReview {
            if let baseRev, clip.rev > baseRev, clip.record.review != nil {
                meta.noteReview(changedAt: clip.rev, by: Self.baseWriter)
            }
            meta.hasSeenReview = true
            meta.lastReviewDecision = clip.record.review?.decision
        }
        if !meta.hasSeenRating {
            if let baseRev, clip.rev > baseRev, clip.record.rating != nil {
                meta.noteRating(changedAt: clip.rev, by: Self.baseWriter)
            }
            meta.hasSeenRating = true
            meta.lastRating = clip.record.rating
        }
        observeTags(clip, baseRev: baseRev, into: &meta)
    }

    /// Notes when each current tag was added and by whom, for tags added outside the journal (the app, a classifier
    /// run): a tag not there when the applier last saw the clip was added by the base, at the clip's revision now (or
    /// earlier, which only makes FindGood keep it more often). The first time the applier sees a clip, a clip changed
    /// after `baseRev` may have gained any of its tags since: they count as added now; otherwise they were all there.
    private func observeTags(_ clip: VaultClipRecord, baseRev: Int?, into meta: inout ClipMergeMeta) {
        let current = clip.effectiveTags
        var addedRev = meta.tagAddedRev ?? [:], addedBy = meta.tagAddedBy ?? [:]
        if let known = meta.knownTags {
            for tag in current where !known.contains(tag) {
                addedRev[tag] = clip.rev
                addedBy[tag] = Self.baseWriter
            }
        } else {
            let unseen = clip.rev > (baseRev ?? 0)
            for tag in current where addedRev[tag] == nil {
                addedRev[tag] = unseen ? clip.rev : 0
                addedBy[tag] = Self.baseWriter
            }
        }
        addedRev = addedRev.filter { current.contains($0.key) }
        addedBy = addedBy.filter { current.contains($0.key) }
        meta.tagAddedRev = addedRev
        meta.tagAddedBy = addedBy
        meta.knownTags = current
    }

    /// Records tags just added by `writer` at revision `rev`, and the clip's tags as now saved.
    private func noteTags(_ added: [String], addedAt rev: Int, by writer: String, now clip: VaultClipRecord, into meta: inout ClipMergeMeta) {
        var addedRev = meta.tagAddedRev ?? [:], addedBy = meta.tagAddedBy ?? [:]
        for tag in added {
            addedRev[tag] = rev
            addedBy[tag] = writer
        }
        meta.tagAddedRev = addedRev
        meta.tagAddedBy = addedBy
        meta.knownTags = clip.effectiveTags
    }

    private func setTags(_ tags: [String], on clip: inout VaultClipRecord) {
        if clip.record.classification != nil {
            clip.record.classification?.tags = tags
        } else {
            clip.extraTags = tags
        }
    }

    private func upsertLocation(_ location: ClipLocation, in locations: inout [ClipLocation]) {
        if let idx = locations.firstIndex(where: { $0.at == location.at && $0.role == location.role }) {
            locations[idx] = location
        } else {
            locations.append(location)
        }
    }

    private func maxStamp(_ a: VaultStamp?, _ b: VaultStamp) -> VaultStamp {
        guard let a else { return b }
        return a > b ? a : b
    }

    private func loadStateLocked() throws -> ApplierState {
        guard FileManager.default.fileExists(atPath: stateURL.path) else { return ApplierState() }
        let data = try Data(contentsOf: stateURL)
        return try FileIO.decoder.decode(ApplierState.self, from: data)
    }

    private func saveStateLocked(_ state: ApplierState) throws {
        let data = try FileIO.encoder.encode(state)
        try beforeSave?(stateURL)
        try FileIO.writeIfChanged(data, to: stateURL)
    }

    private func loadNeedsALookLocked() throws -> NeedsALookList {
        guard FileManager.default.fileExists(atPath: needsALookURL.path) else { return NeedsALookList() }
        let data = try Data(contentsOf: needsALookURL)
        return try FileIO.decoder.decode(NeedsALookList.self, from: data)
    }

    private func saveNeedsALookLocked(_ list: NeedsALookList) throws {
        let data = try FileIO.encoder.encode(list)
        try beforeSave?(needsALookURL)
        try FileIO.writeIfChanged(data, to: needsALookURL)
    }

    private func loadPendingDeletesLocked() throws -> PendingDeleteList {
        guard FileManager.default.fileExists(atPath: pendingDeletesURL.path) else { return PendingDeleteList() }
        let data = try Data(contentsOf: pendingDeletesURL)
        return try FileIO.decoder.decode(PendingDeleteList.self, from: data)
    }

    private func savePendingDeletesLocked(_ list: PendingDeleteList) throws {
        let data = try FileIO.encoder.encode(list)
        try beforeSave?(pendingDeletesURL)
        try FileIO.writeIfChanged(data, to: pendingDeletesURL)
    }
}

// MARK: - The home base's `POST /v1/journal`

extension JournalApplier: JournalApplying {
    /// A mirror's batch, applied to this library. Answers what was taken (the mirror drops its lines up to
    /// `appliedThrough`), what waits for Simon, and what was refused.
    public func apply(_ batch: VaultJournalBatch, from token: VaultTokens.Token) async throws -> VaultJournalResult {
        guard token.allows(.mirror) else {
            throw VaultError.forbidden("“\(token.name)” can't send a mirror's journal: that needs the mirror scope, which only FindGood on a paired Mac has.")
        }
        let journal = try VaultJournals.journalId(of: batch)
        let result = try apply(entries: batch.entries, from: batch.deviceId, journal: journal, continuesDevice: batch.continuesDevice ?? false,
                               mirrorLocationId: batch.locationId)
        return VaultJournalResult(appliedThrough: result.acknowledgedSeq, needsALook: result.needsALook.map(\.entrySeq), rev: result.newRev,
                                  applied: result.applied, refused: result.refused)
    }
}

/// The base's journal endpoint for every library it serves: a batch's entries go to the applier for their library
/// (`JournalEntry.libraryId`). Entries for a library this base doesn't have are refused, never applied elsewhere.
///
/// With `tokens` (the home base's), each paired device keeps to its own mirror drive: the first batch a token sends
/// naming a drive binds the token to it (`VaultTokens.claimLocation`), and from then on its batches rename, evict and
/// add only there, whatever drive or device id they name; a drive another token holds is never taken. An admin moves a
/// token to another drive with `VaultTokens.rebind`.
public final class VaultJournals: JournalApplying, @unchecked Sendable {
    public let appliers: [String: JournalApplier]
    public let tokens: VaultTokens?

    /// One applier per library, by `LibraryInfo.id`.
    public init(appliers: [String: JournalApplier], tokens: VaultTokens? = nil) { self.appliers = appliers; self.tokens = tokens }

    public func apply(_ batch: VaultJournalBatch, from token: VaultTokens.Token) async throws -> VaultJournalResult {
        guard batch.entries.allSatisfy({ IngestReceiver.isSafeId($0.libraryId) }), IngestReceiver.isSafeId(batch.deviceId) else {
            throw VaultError.badRequest("A journal batch needs a device id and library ids (letters, digits, _ and -).")
        }
        // Ratings, reviews and tags are Simon's: only his own Macs' mirrors decide them, never an app that files footage in.
        guard token.allows(.mirror) else {
            throw VaultError.forbidden("“\(token.name)” can't send a mirror's journal: that needs the mirror scope, which only FindGood on a paired Mac has.")
        }
        let journal = try Self.journalId(of: batch)
        // One token, one Mac: the device id its first journal named.
        if let tokens, case .refused(let why) = try tokens.claimDevice(batch.deviceId, for: token.id) {
            throw VaultError.forbidden(why)
        }
        let (drive, notYours) = try ownDrive(claimed: batch.locationId, token: token)
        var appliedThrough = 0, rev = 0
        var needsALook: [Int] = [], applied: [Int] = [], refused: [RefusedEntry] = []
        for (libraryId, entries) in Dictionary(grouping: batch.entries, by: \.libraryId).sorted(by: { $0.key < $1.key }) {
            guard let applier = appliers[libraryId] else {
                refused += entries.map { RefusedEntry(seq: $0.seq, clipId: $0.clipId, reason: "This base has no library \(libraryId).") }
                appliedThrough = max(appliedThrough, entries.map(\.seq).max() ?? 0)
                continue
            }
            let result = try applier.apply(entries: entries, from: batch.deviceId, journal: journal, continuesDevice: batch.continuesDevice ?? false,
                                           mirrorLocationId: drive)
            appliedThrough = max(appliedThrough, result.acknowledgedSeq)
            rev = max(rev, result.newRev)
            needsALook += result.needsALook.map(\.entrySeq)
            applied += result.applied
            // A drive change refused because the drive isn't this device's: say so, not "can't tell which drive".
            let touchesADrive = Set(entries.filter { Self.touchesADrive($0.op) }.map(\.seq))
            refused += result.refused.map { entry in
                guard let notYours, touchesADrive.contains(entry.seq) else { return entry }
                return RefusedEntry(seq: entry.seq, clipId: entry.clipId, reason: notYours)
            }
        }
        return VaultJournalResult(appliedThrough: appliedThrough, needsALook: needsALook.sorted(), rev: rev, applied: applied.sorted(), refused: refused)
    }

    /// The batch's journal id (`jnl_…`): seqs are counted per journal, so a batch without one can't be taken safely.
    static func journalId(of batch: VaultJournalBatch) throws -> String {
        guard let id = batch.journalId, VaultID.isValid(id, prefix: "jnl") else {
            throw VaultError.badRequest("This journal has no id (FindGood on that Mac is older than the base's). Update it, then sync again.")
        }
        return id
    }

    /// The drive a batch speaks for, and why not when it names one that isn't the token's. Without `tokens`, the one it
    /// names. A master, backup or base location is never bound (the applier refuses it anyway).
    private func ownDrive(claimed: String?, token: VaultTokens.Token) throws -> (String?, String?) {
        guard let tokens else { return (claimed, nil) }
        let wanted = claimed?.trimmingCharacters(in: .whitespacesAndNewlines).vaultNonEmpty
        guard let wanted else {
            // Named none: the token's own drive, when it has one.
            return (tokens.list().first { $0.id == token.id }?.locationId, nil)
        }
        // Only a well-formed location id is ever bound to a token (a path or a made-up name never is).
        guard JournalApplier.isLocationId(wanted) else { return (nil, "\(wanted.prefix(80)) isn't a drive id (loc_…).") }
        if appliers.values.contains(where: { $0.protectedLocationIds.contains(wanted) }) { return (wanted, nil) }
        switch try tokens.claimLocation(wanted, for: token.id) {
        case .bound(let drive): return (drive, nil)
        case .refused(let why): return (nil, why)
        }
    }

    /// Entries that change what a mirror drive holds: only ever on the device's own drive.
    static func touchesADrive(_ op: JournalEntry.Op) -> Bool {
        switch op {
        case .renameLocal, .evictLocal, .addClip: true
        default: false
        }
    }
}
